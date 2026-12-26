# portabilidad: fixture sintético — la app, la clave y las herramientas de Apple son dobles
"""Archivos de una publicación (entrega.sh) y envío a Apple (notarizar.sh), sin red ni llavero."""

import base64
import hashlib
import importlib.util
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
GUIONES = RAIZ / "App" / "scripts"
CLAVE = base64.b64encode(bytes(range(32))).decode()


class ConCarpeta(unittest.TestCase):
    def setUp(self):
        self.raiz = Path(tempfile.mkdtemp(prefix="brida-entrega-"))
        self.addCleanup(shutil.rmtree, self.raiz)
        self.entorno = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.raiz / "casa"), "TMPDIR": str(self.raiz)}
        (self.raiz / "casa").mkdir()

    def correr(self, *orden):
        return subprocess.run([str(o) for o in orden], env=self.entorno, capture_output=True, text=True, timeout=120)

    def bien(self, *orden):
        fin = self.correr(*orden)
        self.assertEqual(fin.returncode, 0, fin.stdout + fin.stderr)
        return fin.stdout.strip()

    def mal(self, motivo, *orden):
        fin = self.correr(*orden)
        self.assertNotEqual(fin.returncode, 0, fin.stdout)
        self.assertIn(motivo, fin.stderr)


class Entrega(ConCarpeta):
    def setUp(self):
        """Los guiones reales junto a un inventario mínimo: la puerta de licencias se ejecuta de verdad."""
        super().setUp()
        self.guiones = self.raiz / "proyecto/App/scripts"
        self.guiones.mkdir(parents=True)
        for nombre in ("entrega.sh", "firma-publicacion.swift", "licencias.py"):
            shutil.copy(GUIONES / nombre, self.guiones)
        recursos = self.raiz / "proyecto/App/Sources/GestorModelos/Resources"
        recursos.mkdir(parents=True)
        (self.raiz / "proyecto/App/licencias").mkdir()
        (self.raiz / "proyecto/App/licencias/declarados.json").write_text(json.dumps({
            "ruedas": {}, "componentes": [], "propios": [],
            "paquete": {"ejecutables": ["Contents/MacOS/Brida"], "site_packages": [],
                        "propios": ["Contents/Info.plist", "Contents/_CodeSignature/*", "Contents/Resources/*.*",
                                    "Contents/Resources/Novedades/*"]}}))
        (recursos / "terceros.json").write_text(json.dumps({"textos": {}, "componentes": [
            {"nombre": "anyio", "tipo": "python", "version": "1.0", "licencia": "MIT", "declara": "MIT",
             "origen": "https://pypi.org/project/anyio/", "textos": []}]}))

    def app(self, clave=CLAVE, repositorio="proyecto/brida", version="1.4.0", identificador="app.ejemplo.brida",
            carpeta="origen", requisito=None, novedades=None, **datos):
        app = self.raiz / carpeta / "Brida.app"
        shutil.rmtree(app, ignore_errors=True)
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/Resources").mkdir()
        shutil.copy("/usr/bin/true", app / "Contents/MacOS/Brida")
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "Brida", "CFBundleIdentifier": identificador,
            "CFBundleShortVersionString": version, "BridaPublicacionesRepositorio": repositorio,
            "BridaPublicacionesClavePublica": clave, **datos}))
        (app / "Contents/Resources/Novedades").mkdir()
        for idioma in ("es", "en", "zh-Hans"):
            (app / f"Contents/Resources/Novedades/{idioma}.md").write_text(
                (novedades or {}).get(idioma, f"# {version}\n\n- Algo nuevo.\n"))
        for nombre in ("LICENSE", "NOTICE", "LICENCIAS-DE-TERCEROS.txt", "sbom.cdx.json"):
            (app / "Contents/Resources" / nombre).write_text("{}\n")
        ficha = app / "Contents/Resources/python/lib/python3.15/site-packages/anyio-1.0.dist-info"
        ficha.mkdir(parents=True)
        (ficha / "METADATA").write_text("Name: anyio\nVersion: 1.0\nLicense-Expression: MIT\n\n")
        (ficha / "RECORD").write_text("anyio-1.0.dist-info/METADATA,,\nanyio-1.0.dist-info/RECORD,,\n")
        self.bien("/usr/bin/codesign", "--force", "--sign", "-", *([f"-r={requisito}"] if requisito else []), app)
        return app

    def entrega(self, *resto):
        return [self.guiones / "entrega.sh", resto[0], "--salida", self.raiz / "salida", *resto[1:]]

    def test_recorrido_con_clave_del_proyecto(self):
        privada = self.raiz / "clave"
        firmador = ["/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift"]
        publica = self.bien(*firmador, "crear", privada)
        self.assertEqual(privada.stat().st_mode & 0o777, 0o600)
        self.mal("no se sobrescribe", *firmador, "crear", privada)

        self.bien(*self.entrega("crear", "--app", self.app(clave=publica)))
        self.mal("indica --clave-privada", *self.entrega("sellar"))
        otra = self.raiz / "otra"
        self.bien(*firmador, "crear", otra)
        self.mal("no es la pareja", *self.entrega("sellar", "--clave-privada", otra, "--primera"))
        self.bien(*self.entrega("sellar", "--clave-privada", privada, "--primera"))

        salida = self.raiz / "salida"
        self.assertEqual({r.name for r in salida.iterdir()}, {
            "Brida-1.4.0.zip", "Brida-1.4.0.zip.sig", "Brida-1.4.0.dmg", "Brida-1.4.0.cdx.json", "SHA256SUMS"})
        sumas = dict(reversed(linea.split("  ")) for linea in (salida / "SHA256SUMS").read_text().splitlines())
        zip_ = salida / "Brida-1.4.0.zip"
        self.assertEqual(sumas[zip_.name], hashlib.sha256(zip_.read_bytes()).hexdigest())

        lista = (salida / "SHA256SUMS").read_text()
        (salida / "SHA256SUMS").write_text("".join(
            linea for linea in lista.splitlines(keepends=True) if not linea.endswith("  Brida-1.4.0.zip\n")))
        self.mal("Brida-1.4.0.zip no está en SHA256SUMS", *self.entrega("comprobar"))
        (salida / "SHA256SUMS").write_text(lista)

        firma = salida / "Brida-1.4.0.zip.sig"
        firma.unlink()
        self.bien("/bin/sh", "-c", f"cd '{salida}' && rm SHA256SUMS && shasum -a 256 Brida-* > SHA256SUMS")
        self.mal("falta Brida-1.4.0.zip.sig", *self.entrega("comprobar"))
        firma.write_text(self.bien(*firmador, "firmar", otra, zip_))
        self.bien("/bin/sh", "-c", f"cd '{salida}' && rm SHA256SUMS && shasum -a 256 Brida-* > SHA256SUMS")
        self.mal("no corresponde a la clave", *self.entrega("comprobar"))
        with zip_.open("ab") as archivo:
            archivo.write(b"x")
        self.mal("alguna suma no coincide", *self.entrega("comprobar"))

    def test_el_zip_y_el_dmg_llevan_la_misma_app(self):
        privada = self.raiz / "clave"
        firmador = ["/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift"]
        publica = self.bien(*firmador, "crear", privada)
        self.bien(*self.entrega("crear", "--app", self.app(clave=publica)))
        salida = self.raiz / "salida"
        dmg = (salida / "Brida-1.4.0.dmg").rename(self.raiz / "primero.dmg")
        shutil.rmtree(salida)
        app = self.app(clave=publica)
        (app / "Contents/Resources/NOTICE").write_text("otra compilación")
        self.bien("/usr/bin/codesign", "--force", "--sign", "-", app)
        self.bien(*self.entrega("crear", "--app", app))
        shutil.copy(dmg, salida / "Brida-1.4.0.dmg")
        self.mal("aplicaciones distintas", *self.entrega("sellar", "--clave-privada", privada, "--primera"))

    def test_no_se_sella_una_version_que_las_copias_instaladas_rechazarian(self):
        privada = self.raiz / "clave"
        publica = self.bien("/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift", "crear", privada)
        self.bien(*self.entrega("crear", "--app", self.app(clave=publica)))
        sellar = self.entrega("sellar", "--clave-privada", privada)
        self.mal("o --primera si no hay ninguna", *sellar)
        con_certificado = 'designated => identifier "app.ejemplo.brida" and certificate leaf = H"' + "0" * 40 + '"'
        for motivo, datos in (
            ("no es mayor", {"version": "1.4.0"}),
            ("no es mayor", {"version": "1.10"}),
            ("otra clave pública", {"version": "1.3.0", "clave": CLAVE}),
            ("otro identificador", {"version": "1.3.0", "identificador": "app.ejemplo.otra"}),
            ("otro certificado", {"version": "1.3.0", "requisito": con_certificado}),
        ):
            with self.subTest(motivo, **datos):
                self.mal(motivo, *sellar, "--anterior", self.app(**{"clave": publica, "carpeta": "anterior", **datos}))
        self.assertFalse((self.raiz / "salida/Brida-1.4.0.zip.sig").exists())

        anterior = self.app(clave=publica, version="1.4.0-beta", carpeta="anterior")
        paquete = self.raiz / "Brida-1.4.0-beta.zip"
        self.bien("/usr/bin/ditto", "-c", "-k", "--keepParent", anterior, paquete)
        self.bien(*sellar, "--anterior", paquete)

    def test_la_guarda_de_datos_personales_frena_la_firma(self):
        privada = self.raiz / "clave"
        publica = self.bien("/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift", "crear", privada)
        self.bien(*self.entrega("crear", "--app", self.app(clave=publica)))
        guarda = self.raiz / "proyecto/entrega/scripts/guardia-paquete.py"
        guarda.parent.mkdir(parents=True)
        guarda.write_text("import sys\nsys.exit(1)\n")
        self.mal("lleva datos personales", *self.entrega("sellar", "--clave-privada", privada, "--primera"))
        self.assertFalse((self.raiz / "salida/Brida-1.4.0.zip.sig").exists())
        guarda.write_text("")
        self.bien(*self.entrega("sellar", "--clave-privada", privada, "--primera"))
        guarda.write_text("import sys\nsys.exit(1)\n")
        self.mal("lleva datos personales", *self.entrega("comprobar"))

    def test_no_se_empaqueta_una_version_que_el_actualizador_no_entiende(self):
        for version in ("", "uno", "1..2", "1.2.x", "1.2.3.4.5.6.7"):
            with self.subTest(version):
                self.mal("no la entendería el actualizador", *self.entrega("crear", "--app", self.app(version=version)))

    def test_no_se_publica_una_app_con_algo_sin_licencia(self):
        app = self.app()
        shutil.copy("/usr/bin/true", app / "Contents/Resources/ajena.dylib")
        self.bien("/usr/bin/codesign", "--force", "--sign", "-", app)
        fin = self.correr(*self.entrega("crear", "--app", app))
        self.assertIn("binario sin entrada: Contents/Resources/ajena.dylib", fin.stderr)
        self.assertIn("lleva algo sin su licencia", fin.stderr)
        self.assertFalse((self.raiz / "salida").exists())

    def test_no_se_publica_una_app_que_no_sabe_actualizarse_o_sin_licencias(self):
        self.mal("no sabe de qué repositorio sale", *self.entrega("crear", "--app", self.app(repositorio="")))
        self.mal("no podría comprobar sus actualizaciones", *self.entrega("crear", "--app", self.app(clave="")))
        app = self.app()
        (app / "Contents/Resources/LICENCIAS-DE-TERCEROS.txt").unlink()
        self.bien("/usr/bin/codesign", "--force", "--sign", "-", app)
        self.mal("le falta LICENCIAS-DE-TERCEROS.txt", *self.entrega("crear", "--app", app))
        app = self.app()
        (app / "Contents/Resources/LICENSE").write_text("cambiada")
        self.mal("no es válida", *self.entrega("crear", "--app", app))

    def test_no_se_publica_sin_las_novedades_de_esa_version_en_los_tres_idiomas(self):
        for idioma, texto, motivo in (("en", "# 1.3.0\n\n- Old.\n", "las novedades en «en» no son las de la 1.4.0"),
                                      ("zh-Hans", "", "las novedades en «zh-Hans» no son"),
                                      ("es", "# 1.4.0\n\n", "las novedades en «es» están vacías")):
            with self.subTest(idioma):
                self.mal(motivo, *self.entrega("crear", "--app", self.app(novedades={idioma: texto})))

    def test_no_se_publica_una_copia_que_busca_sus_versiones_en_un_servidor_de_pruebas(self):
        app = self.app(BridaPruebaActualizacion={"servidor": "http://127.0.0.1:1", "reposo": 1})
        self.mal("servidor de pruebas", *self.entrega("crear", "--app", app))

    def test_el_certificado_del_proyecto_hace_de_todas_las_versiones_la_misma_app(self):
        """Con él, la versión siguiente cumple el requisito de la anterior, que es lo que mira macOS para conservar los permisos.
        Sin certificado no, y `sellar` lo avisa."""
        carpeta, guion = self.raiz / "certificado", GUIONES / "certificado-proyecto.sh"
        huella = self.bien("/bin/sh", guion, "crear", carpeta).rsplit("SHA-1: ", 1)[1]
        self.assertEqual({r.name: oct(r.stat().st_mode & 0o077) for r in carpeta.iterdir() if r.name == "contrasena"},
                         {"contrasena": "0o0"})
        self.assertFalse([r.name for r in carpeta.iterdir() if r.suffix in (".p12", ".cnf") or r.name == "clave.pem"])
        self.assertEqual(self.bien("/bin/sh", guion, "comprobar", carpeta).rsplit("SHA-1: ", 1)[1], huella)
        self.mal("no se sobrescribe", "/bin/sh", guion, "crear", carpeta)

        def firmada(version, donde):
            app = self.app(clave=self.publica, version=version, carpeta=donde,
                           BridaIdentidadFirma={"tipo": "proyecto", "valor": huella.lower()})
            self.bien("/usr/bin/codesign", "--force", "--sign", huella, "--keychain", carpeta / "firma.keychain-db",
                      "--timestamp=none", app)
            return app
        privada = self.raiz / "clave"
        self.publica = self.bien("/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift", "crear", privada)
        anterior, nueva = firmada("1.3.0", "anterior"), firmada("1.4.0", "origen")
        requisito = self.correr("/usr/bin/codesign", "-d", "-r-", anterior).stdout.split("designated => ")[1].strip()
        self.bien("/usr/bin/codesign", "--verify", f"-R={requisito}", nueva)
        self.bien(*self.entrega("crear", "--app", nueva))
        sellar = self.entrega("sellar", "--clave-privada", privada, "--anterior")
        self.assertNotIn("AVISO", self.bien(*sellar, anterior))
        self.assertIn("volverá a pedir a cada persona los permisos",
                      self.bien(*sellar, self.app(clave=self.publica, version="1.3.0", carpeta="anterior")))

        shutil.rmtree(self.raiz / "salida")
        self.bien(*self.entrega("crear", "--app", self.app(clave=self.publica)))
        self.mal("otro certificado", *sellar, firmada("1.3.0", "anterior"))

    def test_la_clave_del_certificado_no_queda_en_un_repositorio_ni_a_medias(self):
        guion = GUIONES / "certificado-proyecto.sh"
        (self.raiz / "repositorio/.git").mkdir(parents=True)
        self.mal("dentro del repositorio", "/bin/sh", guion, "crear", self.raiz / "repositorio/otra/certificado")
        self.assertEqual([r.name for r in (self.raiz / "repositorio").iterdir()], [".git"])

        roto = self.raiz / "certificado-proyecto.sh"
        roto.write_text(guion.read_text(encoding="utf-8").replace("/usr/bin/openssl pkcs12", "/usr/bin/false pkcs12"), encoding="utf-8")
        self.mal("no se pudo crear el certificado", "/bin/sh", roto, "crear", self.raiz / "a-medias")
        self.assertFalse((self.raiz / "a-medias").exists())

    def test_una_clave_legible_por_otros_no_se_usa(self):
        privada = self.raiz / "clave"
        firmador = ["/usr/bin/xcrun", "swift", GUIONES / "firma-publicacion.swift"]
        self.bien(*firmador, "crear", privada)
        privada.chmod(0o644)
        self.mal("la puede leer otra cuenta", *firmador, "publica", privada)


class GuardianDelPaquete(unittest.TestCase):
    def test_del_terminal_solo_se_mira_lo_que_deja_este_mac(self):
        spec = importlib.util.spec_from_file_location("guardia_paquete", RAIZ / "entrega/scripts/guardia-paquete.py")
        guardian = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = guardian
        self.addCleanup(sys.modules.pop, spec.name)
        spec.loader.exec_module(guardian)
        patrones = guardian.Patrones((), (re.compile("cuentadeaqui"),))

        def halla(archivo: str, texto: str) -> set[str]:
            terceros = guardian.es_componente_de_terceros(f"Brida.app/Contents/{archivo}")
            return guardian.categorias_de_texto(texto, patrones, terceros, correos_publicos=False)

        autoria = "autora@fuentes-ajenas.com /Users/autora/guion"
        for pieza in ("Frameworks/libbrida_terminal.dylib", "Helpers/brida-terminal-sesion"):
            self.assertEqual(halla(pieza, autoria), set(), pieza)
            self.assertEqual(halla(pieza, "/Users/cuentadeaqui/proyecto"), {"identidad-local"}, pieza)
        self.assertEqual(halla("Helpers/brida", autoria), {"correo", "ruta-usuario"})


class VentanaDePrueba(ConCarpeta):
    def test_no_se_distribuye_una_app_que_abre_cualquier_programa(self):
        self.entorno |= {"EMPAQUETAR_VALIDAR": "1", "BUNDLE_ID": "app.ejemplo.brida", "BRIDA_TERMINAL_INTERNO": "1",
                         "APP": str(self.raiz / "Brida.app"), "BRIDA_BUILDS": str(self.raiz / "b"), "BRIDA_TMP": str(self.raiz / "t")}
        for firma in ("proyecto", "distribucion"):
            self.entorno["FIRMA"] = firma
            self.mal("no para distribuir", "/bin/sh", RAIZ / "App/empaquetar.sh")
        self.entorno["BRIDA_TERMINAL_INTERNO"] = "0"
        self.bien("/bin/sh", RAIZ / "App/empaquetar.sh")


class PuertaDeLicencias(unittest.TestCase):
    def test_empaquetar_la_pasa_antes_de_compilar_y_antes_de_firmar(self):
        lineas = (RAIZ / "App/empaquetar.sh").read_text(encoding="utf-8").splitlines()
        guion = '/usr/bin/python3 -I -B "$ROOT/scripts/licencias.py"'
        comprobar = lineas.index(f'CARGO="$CARGO" {guion} comprobar || exit 1')
        verificar = lineas.index(f'{guion} verificar-app "$APP" || exit 1')
        self.assertLess(comprobar, next(i for i, linea in enumerate(lineas) if '"$CARGO" build' in linea))
        self.assertLess(verificar, lineas.index('firma_bundle "$APP"'))
        # Después de comprobar el paquete solo se añade el manifiesto propio.
        copias = [linea for linea in lineas[verificar:] if re.match(r"\s*(?:cp|ditto|rsync|install)\b.*\$APP/", linea)]
        self.assertEqual(copias, [])


def en_cada_idioma(nombre: str) -> list[Path]:
    """README.md, README.en.md…: en el repositorio público el que no lleva idioma en el nombre es el inglés."""
    documentos = [p for p in sorted(RAIZ.glob(f"{nombre}*.md")) if re.fullmatch(rf"{nombre}(\.(es|en|zh-Hans))?\.md", p.name)]
    assert len(documentos) == 3, documentos
    return documentos


class OrdenDeEmpaquetar(ConCarpeta):
    def test_la_orden_de_los_documentos_la_acepta_el_guion(self):
        """Se ejecuta tal cual está escrita, solo hasta validar las opciones: sin compilar ni firmar."""
        documentos = [str(p.relative_to(RAIZ)) for p in
                      [*en_cada_idioma("README"), *en_cada_idioma("CONTRIBUTING"), RAIZ / "docs/PUBLICAR.md"]]
        for documento in documentos:
            texto = (RAIZ / documento).read_text(encoding="utf-8").replace("\\\n", " ")
            ordenes = re.findall(r"env (CONFIG=.*?) sh App/empaquetar\.sh", texto)
            self.assertTrue(ordenes, documento)
            for orden in ordenes:
                opciones = dict(re.findall(r'(\w+)=("[^"]*"|\S+)', orden))
                fin = subprocess.run(["sh", str(RAIZ / "App" / "empaquetar.sh")], capture_output=True, text=True, timeout=120,
                                     env=self.entorno | {"EMPAQUETAR_VALIDAR": "1", "BRIDA_DATA_ROOT": str(self.raiz)}
                                     | {k: CLAVE if v.startswith('"$(') else v for k, v in opciones.items()})
                self.assertEqual(fin.returncode, 0, documento + ": " + fin.stderr)


class MemoriaQuePideCadaCosa(unittest.TestCase):
    """Lo que un Mac puede hacer se lee antes de descargar Brida: las cifras son las del catálogo de la puesta en marcha."""

    @classmethod
    def setUpClass(cls):
        catalogo = json.loads((RAIZ / "backend/gestor_modelos/autoaprovision_catalogo.json").read_text(encoding="utf-8"))
        cls.minima = {}
        for candidato in catalogo["candidatos"]:
            for uso in candidato["modalidades"]:
                cls.minima[uso] = min(candidato["memoria_minima_gib"], cls.minima.get(uso, 10**6))

    def test_los_leeme_dicen_donde_empieza_el_video(self):
        frases = ("Para crear vídeo hace falta un Mac con {} GB", "Creating video needs a Mac with {} GB", "生成视频需要内存不低于 {} GB")
        leemes = [p.read_text(encoding="utf-8") for p in en_cada_idioma("README")]
        for frase in frases:
            self.assertEqual(sum(frase.format(self.minima["video"]) in texto for texto in leemes), 1, frase)

    def test_la_guia_de_instalacion_dice_desde_cuanto_funciona_cada_uso(self):
        [fila] = re.findall(r"^\| Memoria \| (.*) \|$", (RAIZ / "docs/INSTALL.es.md").read_text(encoding="utf-8"), re.M)
        desde = {usos: int(gb) for gb, usos in re.findall(r"[Dd]esde (\d+) GB[:,]? (.*?)(?:[.;]|$)", fila)}
        basicos = [self.minima[u] for u in ("chat", "vlm", "imagen", "tts", "clonacion", "stt")]
        self.assertEqual(desde, {"conversar, entender y crear imágenes, voz y transcribir": max(basicos),
                                 "también 3D a partir de una imagen": self.minima["3d"], "música": self.minima["musica"], "vídeo": self.minima["video"]})


class Notarizar(ConCarpeta):
    FIRMA = ("CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1\n"
             "Authority=Developer ID Application: Ejemplo (ABCDE12345)\nTimestamp=1 Jan 2026\n")

    def setUp(self):
        super().setUp()
        self.dobles = self.raiz / "dobles"
        self.dobles.mkdir()
        self.registro = self.raiz / "llamadas"
        self.entorno["PATH"] = f"{self.dobles}:{self.entorno['PATH']}"
        self.app = self.raiz / "Brida.app"
        self.app.mkdir()
        self.firmada(self.FIRMA)
        self.apple("Accepted")

    def doble(self, nombre, cuerpo):
        ruta = self.dobles / nombre
        ruta.write_text("#!/bin/sh\n" + cuerpo)
        ruta.chmod(0o755)

    def firmada(self, texto):
        self.doble("codesign", f"cat >&2 <<'F'\n{texto}F\n")

    def apple(self, estado):
        self.doble("xcrun", f"""echo "$*" >> '{self.registro}'
case "$2" in submit) echo '{{"id":"1-2-3","status":"{estado}"}}' ;; log) echo 'motivo de Apple' ;; esac\n""")

    def notarizar(self, *resto):
        return [GUIONES / "notarizar.sh", *resto]

    def test_sin_perfil_o_sin_confirmacion_no_envia_nada(self):
        self.mal("--perfil", *self.notarizar(self.app, "--enviar-a-apple"))
        self.mal("--enviar-a-apple", *self.notarizar(self.app, "--perfil", "brida"))
        self.assertFalse(self.registro.exists())

    def test_una_firma_que_apple_rechazaria_no_se_envia(self):
        completa = [self.app, "--perfil", "brida", "--enviar-a-apple"]
        self.firmada("Signature=adhoc\n")
        self.mal("Developer ID", *self.notarizar(*completa))
        self.firmada(self.FIRMA.replace("Timestamp=", "Signed Time="))
        self.mal("sello de tiempo", *self.notarizar(*completa))
        self.firmada(self.FIRMA.replace("(runtime)", "(none)"))
        self.mal("hardened runtime", *self.notarizar(*completa))
        self.assertFalse(self.registro.exists())

    def test_envia_espera_y_grapa(self):
        self.bien(*self.notarizar(self.app, "--perfil", "brida", "--enviar-a-apple"))
        envio, grapa, valida = self.registro.read_text().splitlines()
        self.assertRegex(envio, r"^notarytool submit \S+/Brida\.zip --keychain-profile brida --wait")
        self.assertEqual(grapa, f"stapler staple {self.app}")
        self.assertEqual(valida, f"stapler validate {self.app}")

    def test_un_rechazo_ensena_los_motivos_y_no_grapa(self):
        self.apple("Invalid")
        self.mal("motivo de Apple", *self.notarizar(self.app, "--perfil", "brida", "--enviar-a-apple"))
        self.assertNotIn("stapler", self.registro.read_text())


if __name__ == "__main__":
    unittest.main()
