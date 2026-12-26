"""Pruebas focales del componente Cua Driver.

El cua-driver real no se instala ni se sondea: cada prueba usa fixtures propios (scripts que responden
`--version` y Mach-O diminutos firmados ad hoc) y una descarga falsa que sirve bytes reales y devuelve sus
sumas reales, de modo que la verificación de suma, firma y humo corre de verdad. Nada toca la instalación del
usuario, `/Applications`, el llavero ni la red. El cliente bounded y su manifiesto son la unidad hija; aquí
no se prueban.
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from unittest import mock

from gestor_modelos import borrado_temporales
from gestor_modelos import cua_driver as cd
from gestor_modelos import motores, motores_entorno, rutas, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

CLANG = "/usr/bin/clang"
VERSION_PRUEBA = "0.74.0"     # no es el pin: se instala por checksums de la release (sin tocar SHA256_FIJADA)
VERSION_RENOVADA = "0.75.0"   # la última estable que devolvería el resolver en actualizar()
VERSION_ANTIGUA = "0.27.0"    # < MIN_COMPATIBLE (0.28.0): detectar la debe rechazar
VERSION_USUARIO = "0.52.0"    # copia sana del usuario (compatible)

_DIR_FIXTURES = ""
_FIRMADOS: dict[str, str] = {}
_DIR_FIXTURES_SIGSTORE = os.path.join(os.path.dirname(__file__), "fixtures")


def _fixture(nombre: str) -> bytes:
    """Fixture grabado del directorio de pruebas: materiales sigstore reales de la release fiel 0.73.7."""
    with open(os.path.join(_DIR_FIXTURES_SIGSTORE, nombre), "rb") as f:
        return f.read()


def _verificacion_fixture(bundle, version, digest_hex, bundle_ruta, trust_config=None):
    """Doble de prueba de la verificación de origen: escribe el bundle reconstruido y verifica (sin red ni CLI)."""
    with open(bundle_ruta, "w", encoding="utf-8") as fh:
        json.dump(bundle, fh)


def _verificacion_fallida(bundle, version, digest_hex, bundle_ruta, trust_config=None):
    """Doble de prueba: la verificación de origen falla, como haría el CLI con un bundle falseado."""
    raise cd.ErrorCua("origen", "la firma no verifica (fixture de prueba)")



def setUpModule():
    global _DIR_FIXTURES
    _DIR_FIXTURES = tempfile.mkdtemp(prefix="cua-fixtures-", dir=rutas.PRUEBA or None)


def tearDownModule():
    shutil.rmtree(_DIR_FIXTURES, ignore_errors=True)


def _binario_firmado(version: str) -> str:
    """Mach-O diminuto que reporta `version` y pasa `codesign --verify --strict` (firma ad hoc). Cache por versión."""
    if version in _FIRMADOS:
        return _FIRMADOS[version]
    if not os.path.exists(CLANG):
        raise unittest.SkipTest("clang no disponible: no se puede compilar el fixture firmado")
    fuente = ("#include <stdio.h>\n#include <string.h>\n"
              f"int main(int c, char**v) {{ if (c > 1 && strcmp(v[1], \"--version\") == 0) "
              f"{{ printf(\"cua-driver {version}\\n\"); return 0; }} return 1; }}\n")
    src = os.path.join(_DIR_FIXTURES, f"mini-{version}.c")
    destino = os.path.join(_DIR_FIXTURES, f"cua-driver-{version}")
    with open(src, "w", encoding="utf-8") as f:
        f.write(fuente)
    subprocess.run([CLANG, "-O0", "-o", destino, src], check=True, capture_output=True)
    subprocess.run(["codesign", "-s", "-", destino], check=True, capture_output=True)
    _FIRMADOS[version] = destino
    return destino


def _script_driver(version: str, grabador: str = "") -> str:
    """Script que responde `--version` (detectar/probar_version no verifican firma). Con `grabador`, vuelca su
    entorno a esa ruta antes de responder: así se comprueba la telemetría apagada que recibe el hijo."""
    ruta = os.path.join(_DIR_FIXTURES, f"driver-script-{version}" + ("-grab" if grabador else ""))
    volcado = f'printenv > "{grabador}"\n' if grabador else ""
    cuerpo = ("#!/bin/sh\n" + volcado +
              f'if [ "$1" = "--version" ]; then echo "cua-driver {version}"; exit 0; fi\nexit 1\n')
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(cuerpo)
    os.chmod(ruta, 0o755)
    return ruta


def _script_roto() -> str:
    """Script que no responde versión (exit 1): detectar lo marca insano."""
    ruta = os.path.join(_DIR_FIXTURES, "driver-script-roto")
    with open(ruta, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 1\n")
    os.chmod(ruta, 0o755)
    return ruta


def _tarball(version: str, binario: str, decoy_app: bool = False, malicioso: bool = False) -> bytes:
    """Tarball gzip con `cua-driver` bajo el directorio de la release (como el real). Opcional: la CuaDriver.app
    decoy y entradas maliciosas (`..` y absolutas) que la extracción segura debe ignorar."""
    with open(binario, "rb") as f:
        datos = f.read()
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as t:
        info = tarfile.TarInfo(name=f"cua-driver-rs-{version}-darwin-arm64/cua-driver")
        info.size, info.mode = len(datos), 0o755
        t.addfile(info, io.BytesIO(datos))
        if decoy_app:
            info2 = tarfile.TarInfo(name="CuaDriver.app/Contents/MacOS/cua-driver")
            info2.size, info2.mode = len(datos), 0o755
            t.addfile(info2, io.BytesIO(datos))
        if malicioso:
            evil = b"#!/bin/sh\nexit 1\n"
            for nombre in ("../../escape/cua-driver", "/tmp/absoluto/cua-driver"):
                info3 = tarfile.TarInfo(name=nombre)
                info3.size, info3.mode = len(evil), 0o755
                t.addfile(info3, io.BytesIO(evil))
    return buf.getvalue()


class DescargaFalsa:
    """Descarga falsa que sirve fixtures reales y devuelve sus sumas reales: la comparación de suma, la firma y
    el humo se ejecutan de verdad. Extrae la versión del tag del URL y sirve el tarball firmado de esa versión,
    y un checksums.txt con la suma real del artefacto (para versiones que no son el pin)."""

    def __init__(self, **fixtures):
        self.fixtures = fixtures   # version -> kwargs de _tarball (binario, decoy_app, malicioso)
        self._tarballs: dict[str, bytes] = {}

    def _version(self, url: str) -> str:
        tag = url.split("/download/")[1].split("/")[0]
        return tag.removeprefix("cua-driver-rs-v")

    def _servir(self, version: str) -> bytes:
        if version not in self._tarballs:
            kw = dict(self.fixtures.get(version, {}))
            binario = kw.pop("binario", None) or _binario_firmado(version)
            self._tarballs[version] = _tarball(version, binario, **kw)
        return self._tarballs[version]

    def __call__(self, url: str, destino: str) -> str:
        if "rekor.sigstore.dev" in url:
            datos = _fixture("rekor-entry.json")
        elif url.endswith(".sigstore.json"):
            datos = _fixture("cosign-0.73.7.sigstore.json")
        else:
            version = self._version(url)
            if url.endswith("checksums.txt"):
                suma = hashlib.sha256(self._servir(version)).hexdigest()
                datos = f"{suma}  {cd.ASSET.format(v=version)}\n".encode("utf-8")
            else:
                datos = self._servir(version)
        with open(destino, "wb") as f:
            f.write(datos)
        return hashlib.sha256(datos).hexdigest()


class CuaDriverTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="cua-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        # Aislamiento: ni el cua-driver real del PATH ni /Applications/CuaDriver.app se resuelven.
        self._fix_env("PATH", "/usr/bin:/bin")
        parche_apps = mock.patch.object(cd, "_APP_USUARIO_DEFAULT", ())
        parche_apps.start()
        self.addCleanup(parche_apps.stop)
        self.runtimes = os.path.join(self.tmp, "runtimes")
        os.makedirs(self.runtimes)
        parche_rt = mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.runtimes)
        parche_rt.start()
        self.addCleanup(parche_rt.stop)
        self.estado = os.path.join(self.tmp, "estado")
        os.makedirs(self.estado)
        parche_estado = mock.patch.object(rutas, "ESTADO", self.estado)
        parche_estado.start()
        self.addCleanup(parche_estado.stop)

    def _fix_env(self, clave: str, valor: str):
        viejo = os.environ.get(clave)
        os.environ[clave] = valor

        def _restore():
            if viejo is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = viejo

        self.addCleanup(_restore)

    def _instalar(self, version: str, *, verificar=None, **kw):
        """Instala con la descarga falsa; la verificación de origen se controla con un doble (sin red ni CLI)."""
        if verificar is None:
            verificar = _verificacion_fixture
        with mock.patch.object(cd, "_verificar_sigstore", verificar):
            return cd.instalar(version, descargar=DescargaFalsa(**{version: kw}))

    # ── Detectar / instalar / verificar / actualizar / reparar / retirar ──────────────────────────

    def test_detectar_rechaza_version_antigua(self):
        antigua = _script_driver(VERSION_ANTIGUA)
        d = cd.detectar(aplicaciones=[antigua])
        self.assertTrue(d["instalar"])
        self.assertIsNone(d["copia"])

    def test_detectar_rechaza_copia_rota(self):
        d = cd.detectar(aplicaciones=[_script_roto()])
        self.assertTrue(d["instalar"])
        self.assertIsNone(d["copia"])

    def test_detectar_reutiliza_copia_sana_del_usuario(self):
        sana = _script_driver(VERSION_USUARIO)
        d = cd.detectar(aplicaciones=[sana])
        self.assertFalse(d["instalar"])
        self.assertEqual(d["copia"]["origen"], "usuario")
        self.assertEqual(d["copia"]["version"], VERSION_USUARIO)

    def test_detectar_prefiere_copia_usuario_sobre_propia(self):
        """Con copia propia y de usuario sanas a la vez, gana la del usuario."""
        self._instalar(VERSION_PRUEBA)                        # copia propia sana (brida)
        sana_usuario = _script_driver(VERSION_USUARIO)
        parche = mock.patch.object(cd, "_APP_USUARIO_DEFAULT", (sana_usuario,))
        parche.start()
        self.addCleanup(parche.stop)
        d = cd.detectar()
        self.assertEqual(d["copia"]["origen"], "usuario")

    def test_instala_y_queda_sana(self):
        """Caso principal: de «no hay nada» a «componente propio sano y detectable», con firma y humo reales."""
        self.assertTrue(cd.detectar()["instalar"])                    # estado roto inicial: nada instalado
        r = self._instalar(VERSION_PRUEBA)
        self.assertEqual(r["estado"], "instalado")
        self.assertEqual(r["version"], VERSION_PRUEBA)
        self.assertTrue(cd.verificar()["sano"])                       # existe, firma verifica, versión coincide
        d = cd.detectar()
        self.assertFalse(d["instalar"])
        self.assertEqual(d["copia"]["origen"], "brida")
        self.assertEqual(d["copia"]["version"], VERSION_PRUEBA)

    def test_instalar_rechaza_suma_erronea(self):
        def basura(url, destino):
            datos = b"tarball cualquiera que no coincide con la suma fijada de la release"
            with open(destino, "wb") as f:
                f.write(datos)
            return hashlib.sha256(datos).hexdigest()

        with self.assertRaises(cd.ErrorCua) as ctx:
            cd.instalar(cd.VERSION_FIJADA, descargar=basura)
        self.assertEqual(ctx.exception.codigo, "suma")
        self.assertIsNone(util.leer_json(rutas.estado(cd._RUTA_COMPONENTE), None))
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), f"{cd.VERSION_FIJADA}.incoming")))

    def test_instalar_rechaza_firma_invalida(self):
        no_firmado = _script_driver(VERSION_PRUEBA)                   # un script no verifica con codesign
        with self.assertRaises(cd.ErrorCua) as ctx:
            self._instalar(VERSION_PRUEBA, binario=no_firmado)
        self.assertEqual(ctx.exception.codigo, "firma")
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), VERSION_PRUEBA)))

    def test_extraccion_segura_ignora_rutas_peligrosas(self):
        binario = _binario_firmado(VERSION_PRUEBA)
        tar = os.path.join(self.tmp, "asset.tar.gz")
        with open(tar, "wb") as f:
            f.write(_tarball(VERSION_PRUEBA, binario, decoy_app=True, malicioso=True))
        carpeta = os.path.join(self.tmp, "destino")
        ruta = cd._extraer_binario(tar, carpeta)
        self.assertEqual(os.path.dirname(ruta), carpeta)              # nada fuera de la carpeta destino
        self.assertEqual(os.path.basename(ruta), "cua-driver")
        self.assertNotIn(".app", ruta)                                # el decoy CuaDriver.app no se eligió
        self.assertEqual(open(ruta, "rb").read(), open(binario, "rb").read())
        self.assertFalse(os.path.exists("/tmp/absoluto"))             # la entrada absoluta no se escribió

    def test_actualizar_reutiliza_copia_usuario_sin_tocarla(self):
        copia_usuario = _script_driver(VERSION_USUARIO)
        parche = mock.patch.object(cd, "_APP_USUARIO_DEFAULT", (copia_usuario,))
        parche.start()
        self.addCleanup(parche.stop)
        r = cd.actualizar(resolver=lambda: VERSION_RENOVADA)
        self.assertEqual(r["estado"], "al-dia")
        self.assertEqual(r["version"], VERSION_USUARIO)
        self.assertEqual(cd.probar_version(copia_usuario), VERSION_USUARIO)   # la copia del usuario intacta

    def test_actualizar_renueva_a_ultima_estable(self):
        self._instalar(VERSION_PRUEBA)
        parche = mock.patch.object(cd, "_descargar_compartido", DescargaFalsa(**{VERSION_RENOVADA: {}}))
        parche.start()
        self.addCleanup(parche.stop)
        parche_verif = mock.patch.object(cd, "_verificar_sigstore", _verificacion_fixture)
        parche_verif.start()
        self.addCleanup(parche_verif.stop)
        r = cd.actualizar(resolver=lambda: VERSION_RENOVADA)
        self.assertEqual(r["estado"], "instalado")
        self.assertEqual(r["version"], VERSION_RENOVADA)
        self.assertTrue(cd.verificar()["sano"])
        self.assertEqual(cd.detectar()["copia"]["version"], VERSION_RENOVADA)

    def test_actualizar_al_dia_sin_nueva_estable(self):
        self._instalar(VERSION_PRUEBA)
        r = cd.actualizar(resolver=lambda: None)
        self.assertEqual(r["estado"], "al-dia")
        self.assertEqual(r["version"], VERSION_PRUEBA)
        self.assertTrue(cd.verificar()["sano"])

    def test_ultima_estable_rechaza_un_nightly(self):
        """El canal de referencia es dist-tags.latest de npm y nunca un nightly.
        Una versión con sufijo -nightly no pasa la validación de _VERSION; una versión limpia sí se devuelve."""
        def _respuesta(version):
            return io.BytesIO(json.dumps({"version": version}).encode())
        with mock.patch("urllib.request.urlopen",
                        lambda req, timeout=0: _respuesta("0.74.2-nightly.20261209.48228463778")):
            self.assertIsNone(cd._ultima_estable())
        with mock.patch("urllib.request.urlopen", lambda req, timeout=0: _respuesta("0.73.7")):
            self.assertEqual(cd._ultima_estable(), "0.73.7")

    def test_reparar_reinstala_copia_rota(self):
        self._instalar(VERSION_PRUEBA)
        ruta = util.leer_json(rutas.estado(cd._RUTA_COMPONENTE))["ruta"]
        shutil.copyfile(_script_driver(VERSION_PRUEBA), ruta)         # la rompe: ya no verifica la firma
        os.chmod(ruta, 0o755)
        self.assertFalse(cd.verificar()["sano"])
        parche = mock.patch.object(cd, "_descargar_compartido", DescargaFalsa(**{VERSION_PRUEBA: {}}))
        parche.start()
        self.addCleanup(parche.stop)
        parche_verif = mock.patch.object(cd, "_verificar_sigstore", _verificacion_fixture)
        parche_verif.start()
        self.addCleanup(parche_verif.stop)
        r = cd.reparar()
        self.assertEqual(r["estado"], "instalado")
        self.assertTrue(cd.verificar()["sano"])

    def test_reparar_copia_sana_da_al_dia(self):
        """Si la copia propia ya está sana, reparar no reinstala y da «al-día»."""
        self._instalar(VERSION_PRUEBA)
        self.assertEqual(cd.reparar()["estado"], "al-dia")

    def test_retirar_solo_borra_lo_de_brida(self):
        self._instalar(VERSION_PRUEBA)
        vecino = os.path.join(self.runtimes, "otro-runtime")          # runtime ajeno: debe sobrevivir
        os.makedirs(vecino)
        with open(os.path.join(vecino, "binario"), "w", encoding="utf-8") as f:
            f.write("ajeno")
        util.guardar_json(rutas.estado(cd._RUTA_SESION), {"pid": 1, "driver": "x"})
        r = cd.retirar()
        self.assertEqual(r["estado"], "retirado")
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), VERSION_PRUEBA)))
        self.assertTrue(os.path.exists(os.path.join(vecino, "binario")))
        self.assertIsNone(util.leer_json(rutas.estado(cd._RUTA_COMPONENTE), None))
        self.assertIsNone(util.leer_json(rutas.estado(cd._RUTA_SESION), None))

    # ── Arranque directo, sin daemon ni app ────────────────────────────────────────────────────────

    def test_retirar_no_deja_residuos_de_cua_driver(self):
        """Tras retirar no quedan el cerrojo ni la caché uv; ningún `cua-driver*` en el estado."""
        self._instalar(VERSION_PRUEBA)
        os.makedirs(os.path.join(self.estado, "cua-driver", "uv"), exist_ok=True)  # simula la caché uv
        cd.retirar()
        restos = [n for n in os.listdir(self.estado) if "cua-driver" in n]
        self.assertEqual(restos, [])

    def test_argv_sesion_usa_direct_y_anfitrion(self):
        sin_anfitrion = cd.argv_sesion("/ruta/cua-driver")
        self.assertEqual(sin_anfitrion, ["/ruta/cua-driver", "mcp", "--direct"])
        con_anfitrion = cd.argv_sesion("/ruta/cua-driver", "ai.prueba.anfitrion")
        self.assertEqual(con_anfitrion, ["/ruta/cua-driver", "mcp", "--direct",
                                         "--host-bundle-id", "ai.prueba.anfitrion"])

    def test_instalar_ignora_el_decoy_app(self):
        """El tarball trae la CuaDriver.app de la release; la instalación deja el binario (y el bundle de
        origen), pero nunca la .app decoy."""
        self._instalar(VERSION_PRUEBA, decoy_app=True)
        contenido = os.listdir(os.path.join(cd._raiz(), VERSION_PRUEBA))
        self.assertIn("cua-driver", contenido)
        self.assertFalse(any(".app" in nombre for nombre in contenido))

    # ── Telemetría apagada, sin secretos, sin tocar la configuración del usuario ───────────────────

    def test_entorno_driver_sin_telemetria_ni_secretos(self):
        self._fix_env("GH_TOKEN", "no-debe-pasar")
        self._fix_env("DO_NOT_TRACK", "0")                            # aunque venga activada, el componente la apaga
        env = cd.entorno_driver()
        self.assertEqual(env["DO_NOT_TRACK"], "1")
        self.assertEqual(env["CUA_TELEMETRY"], "0")
        self.assertNotIn("GH_TOKEN", env)
        self.assertIn("PATH", env)

    def test_la_sonda_lleva_telemetria_apagada(self):
        grabador = os.path.join(self.tmp, "entorno-registrado.txt")
        self._fix_env("GH_TOKEN", "no-debe-llegar-al-hijo")
        ruta = _script_driver(VERSION_USUARIO, grabador=grabador)
        self.assertEqual(cd.probar_version(ruta), VERSION_USUARIO)
        registrado = open(grabador, encoding="utf-8").read()
        self.assertIn("DO_NOT_TRACK=1", registrado)
        self.assertIn("CUA_TELEMETRY=0", registrado)
        self.assertNotIn("GH_TOKEN", registrado)

    def test_no_toca_la_configuracion_de_cua_home(self):
        cua_home = os.path.join(self.tmp, "cua-home")
        os.makedirs(cua_home)
        config = os.path.join(cua_home, "config.toml")
        contenido = b"telemetry = true   # preferencia de la maquina; el componente no la escribe\n"
        with open(config, "wb") as f:
            f.write(contenido)
        self._fix_env("CUA_HOME", cua_home)
        self._instalar(VERSION_PRUEBA)
        with open(config, "rb") as f:
            self.assertEqual(f.read(), contenido)

    # ── Estado honrado y accionable ────────────────────────────────────────────────────────────────

    def test_estado_sin_instalar(self):
        e = cd.estado(permisos=lambda: True)
        self.assertEqual(e["estado"], "sin_instalar")
        self.assertEqual(e["acciones"], ["instalar"])

    def test_estado_sin_permisos(self):
        self._instalar(VERSION_PRUEBA)
        e = cd.estado(permisos=lambda: False)
        self.assertEqual(e["estado"], "sin_permisos")
        self.assertEqual(e["acciones"], ["pedir-permisos"])

    def test_estado_lista(self):
        self._instalar(VERSION_PRUEBA)
        e = cd.estado(permisos=lambda: True)
        self.assertEqual(e["estado"], "lista")
        self.assertEqual(e["acciones"], [])

    def test_permisos_concedidos_es_solo_lectura(self):
        """La comprobación real de permisos es de solo lectura: devuelve bool sin diálogo ni excepción."""
        self.assertIsInstance(cd.permisos_concedidos(), bool)

    def test_estado_rota(self):
        self._instalar(VERSION_PRUEBA)
        ruta = util.leer_json(rutas.estado(cd._RUTA_COMPONENTE))["ruta"]
        shutil.copyfile(_script_driver(VERSION_PRUEBA), ruta)         # reporta versión pero no verifica la firma
        os.chmod(ruta, 0o755)
        e = cd.estado(permisos=lambda: True)
        self.assertEqual(e["estado"], "rota")
        self.assertEqual(e["acciones"], ["reparar"])

    def test_estado_rota_si_la_copia_propia_no_responde(self):
        """Si la copia propia de Brida no responde a `--version`, estado es «rota» con reparar, no «sin_instalar»."""
        util.guardar_json(rutas.estado(cd._RUTA_COMPONENTE), {
            "version_contrato": cd.VERSION_CONTRATO, "version": VERSION_PRUEBA,
            "ruta": _script_roto(), "sha256": "ab" * 32, "bundle": None, "instalado": "2026-01-01T00:00:00Z"})
        e = cd.estado(permisos=lambda: True)
        self.assertEqual(e["estado"], "rota")
        self.assertEqual(e["acciones"], ["reparar"])

    def test_estado_trabajando_solo_con_sesion_viva(self):
        driver = "/bin/sleep"
        vivo = subprocess.Popen([driver, "30"])
        self.addCleanup(vivo.kill)
        util.guardar_json(rutas.estado(cd._RUTA_SESION), {"pid": vivo.pid, "driver": driver})
        e = cd.estado(permisos=lambda: True)
        self.assertEqual(e["estado"], "trabajando")
        self.assertEqual(e["sesion"]["pid"], vivo.pid)
        self.assertEqual(e["acciones"], ["cancelar"])
        muerto = subprocess.Popen([driver, "30"])                     # proceso que ya murió: sesión rancia
        muerto.kill()
        muerto.wait()
        util.guardar_json(rutas.estado(cd._RUTA_SESION), {"pid": muerto.pid, "driver": driver})
        self.assertNotEqual(cd.estado(permisos=lambda: True)["estado"], "trabajando")

    def test_estado_sesion_con_pid_ajeno_no_es_trabajando(self):
        """Un PID que os.kill no puede consultar (otro usuario, p. ej. launchd) no se da por vivo."""
        util.guardar_json(rutas.estado(cd._RUTA_SESION), {"pid": 1, "driver": "cua-driver"})
        self.assertNotEqual(cd.estado(permisos=lambda: True)["estado"], "trabajando")

    def test_estado_sesion_con_driver_ajeno_no_es_trabajando(self):
        """Un proceso vivo cuyo command NO contiene el driver registrado no es «trabajando»."""
        vivo = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(vivo.kill)
        util.guardar_json(rutas.estado(cd._RUTA_SESION), {"pid": vivo.pid, "driver": "cua-driver-ajeno"})
        self.assertNotEqual(cd.estado(permisos=lambda: True)["estado"], "trabajando")

    def test_pid_sesion_falso_si_ps_falla(self):
        """Si `ps` no puede confirmar el comando, la sesión no se da por viva (falla cerrado)."""
        with mock.patch.object(cd.os, "kill"), \
                mock.patch.object(cd.subprocess, "run", side_effect=OSError("ps no disponible")):
            self.assertFalse(cd._pid_sesion(4242, "cua-driver"))

    # ── Origen verificado con sigstore ────────────────────────────────────────────────────────────

    def test_instalar_no_fijada_verifica_origen_y_guarda_bundle(self):
        """Una versión no fijada verifica su origen con sigstore y guarda el bundle junto al binario."""
        self._instalar(VERSION_PRUEBA)
        est = util.leer_json(rutas.estado(cd._RUTA_COMPONENTE))
        self.assertIsNotNone(est["bundle"])
        self.assertTrue(os.path.isfile(est["bundle"]))
        self.assertEqual(os.path.dirname(est["bundle"]), os.path.join(cd._raiz(), VERSION_PRUEBA))

    def test_instalar_falla_cerrado_si_el_origen_no_verifica(self):
        """Si la verificación de origen falla, la instalación falla cerrada: sin copia, sin registro, sin staging."""
        with self.assertRaises(cd.ErrorCua) as ctx:
            self._instalar(VERSION_PRUEBA, verificar=_verificacion_fallida)
        self.assertEqual(ctx.exception.codigo, "origen")
        self.assertIsNone(util.leer_json(rutas.estado(cd._RUTA_COMPONENTE), None))
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), VERSION_PRUEBA)))
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), f"{VERSION_PRUEBA}.incoming")))

    def test_instalar_falla_cerrado_si_rekor_no_responde(self):
        """Si Rekor no responde (sin red), la instalación falla cerrada con código «origen», no con URLError."""
        import urllib.error
        falsa = DescargaFalsa(**{VERSION_PRUEBA: {}})

        def descargar(url, destino):
            if "rekor.sigstore.dev" in url:
                raise urllib.error.URLError("sin red")
            return falsa(url, destino)

        with mock.patch.object(cd, "_verificar_sigstore", _verificacion_fixture), \
                self.assertRaises(cd.ErrorCua) as ctx:
            cd.instalar(VERSION_PRUEBA, descargar=descargar)
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_instalar_falla_cerrado_si_la_descarga_no_arranca(self):
        """Si la descarga del artefacto falla (sin red), la instalación falla cerrada con motivo propio, no
        con URLError: el CLI imprime el motivo y no «error interno»."""
        import urllib.error

        def descargar(url, destino):
            raise urllib.error.URLError("sin red")

        with self.assertRaises(cd.ErrorCua) as ctx:
            cd.instalar(VERSION_PRUEBA, descargar=descargar)
        self.assertEqual(ctx.exception.codigo, "artefacto")
        self.assertIsNone(util.leer_json(rutas.estado(cd._RUTA_COMPONENTE), None))
        self.assertFalse(os.path.exists(os.path.join(cd._raiz(), f"{VERSION_PRUEBA}.incoming")))

    def test_instalar_fijada_no_verifica_origen(self):
        """El pin usa su suma SHA256 fijada y no pasa por la verificación de origen sigstore."""
        binario = _binario_firmado(cd.VERSION_FIJADA)
        tar = _tarball(cd.VERSION_FIJADA, binario)
        suma = hashlib.sha256(tar).hexdigest()

        def descargar(url, destino):
            with open(destino, "wb") as f:
                f.write(tar)
            return suma

        origen = mock.Mock()
        with mock.patch.object(cd, "SHA256_FIJADA", suma), \
                mock.patch.object(cd, "_origen_verificado", origen):
            r = cd.instalar(cd.VERSION_FIJADA, descargar=descargar)
        self.assertEqual(r["estado"], "instalado")
        origen.assert_not_called()
        est = util.leer_json(rutas.estado(cd._RUTA_COMPONENTE))
        self.assertIsNone(est["bundle"])

    def test_origen_verificado_limpia_el_cosign_y_la_entrada_de_rekor(self):
        """Tras reconstruir el bundle, el cosign y la entrada de Rekor no quedan como residuo del destino."""
        self._instalar(VERSION_PRUEBA)
        contenido = os.listdir(os.path.join(cd._raiz(), VERSION_PRUEBA))
        self.assertEqual(sorted(contenido), ["bundle.sigstore.json", "cua-driver"])

    def test_verificar_sigstore_falla_cerrado_si_el_cli_rechaza(self):
        """Un código de salida del CLI distinto de cero se convierte en fallo cerrado de origen."""
        bundle_ruta = os.path.join(self.tmp, "bundle.json")
        with parches_motores.parchear(motores, "_uvx", lambda: "/usr/bin/sigstore-falso"), \
                mock.patch.object(cd.subprocess, "run",
                               return_value=mock.Mock(returncode=1, stderr="firma inválida", stdout="")):
            with self.assertRaises(cd.ErrorCua) as ctx:
                cd._verificar_sigstore({"mediaType": "x"}, VERSION_PRUEBA, "ab" * 32, bundle_ruta)
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_verificar_sigstore_falla_cerrado_si_el_cli_no_arranca(self):
        """Si el CLI sigstore ni siquiera arranca, la verificación de origen falla cerrada."""
        bundle_ruta = os.path.join(self.tmp, "bundle.json")
        with parches_motores.parchear(motores, "_uvx", lambda: "/usr/bin/sigstore-falso"), \
                mock.patch.object(cd.subprocess, "run", side_effect=OSError("uvx no disponible")):
            with self.assertRaises(cd.ErrorCua) as ctx:
                cd._verificar_sigstore({"mediaType": "x"}, VERSION_PRUEBA, "ab" * 32, bundle_ruta)
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_verificar_sigstore_no_pasa_credenciales_al_cli(self):
        """El CLI sigstore solo recibe el entorno de instalación, sin GH_TOKEN ni HF_TOKEN heredados."""
        bundle_ruta = os.path.join(self.tmp, "bundle.json")
        visto: dict = {}

        def _run(orden, **kw):
            assert kw.get("env") is not None, "el CLI sigstore debe recibir un entorno explícito"
            visto.update(kw.get("env") or {})
            return mock.Mock(returncode=0, stderr="", stdout="")

        self._fix_env("GH_TOKEN", "ghp_TOKEN_FALSO_PARA_PRUEBA")
        self._fix_env("HF_TOKEN", "hf_TOKEN_FALSO_PARA_PRUEBA")
        with parches_motores.parchear(motores, "_uvx", lambda: "/usr/bin/sigstore-falso"), \
                mock.patch.object(cd.subprocess, "run", _run):
            cd._verificar_sigstore({"mediaType": "x"}, VERSION_PRUEBA, "ab" * 32, bundle_ruta)
        self.assertNotIn("GH_TOKEN", visto)
        self.assertNotIn("HF_TOKEN", visto)

    def test_verificar_sigstore_en_linea_por_defecto(self):
        """Decisión 1: la producción verifica en línea; la orden no lleva --offline. El modo offline es
        solo de las pruebas y ninguna ruta de producción lo activa."""
        bundle_ruta = os.path.join(self.tmp, "bundle.json")
        orden: list = []

        def _run(cmd, **kw):
            orden.extend(cmd)
            return mock.Mock(returncode=0, stderr="", stdout="")

        with parches_motores.parchear(motores, "_uvx", lambda: "/usr/bin/sigstore-falso"), \
                mock.patch.object(cd.subprocess, "run", _run):
            cd._verificar_sigstore({"mediaType": "x"}, VERSION_PRUEBA, "ab" * 32, bundle_ruta)
        self.assertNotIn("--offline", orden)
        self.assertIn("verify", orden)

    # ── Descargador compartido ──────────────────────────────────────────────────────

    def test_descarga_compartida_con_sha_none_calcula_sin_comparar(self):
        """motores._descargar con sha256=None calcula la suma y la devuelve sin comparar."""
        datos = b"cua-driver de prueba" * 1000
        destino = os.path.join(self.tmp, "artifact.bin")
        with mock.patch("urllib.request.urlopen", lambda req, timeout=0: io.BytesIO(datos)):
            suma = motores._descargar("https://example.invalid/artifact", destino, None, 0)
        self.assertEqual(suma, hashlib.sha256(datos).hexdigest())
        with open(destino, "rb") as f:
            self.assertEqual(f.read(), datos)

    def test_descarga_compartida_con_sha_rechaza_distinto(self):
        """Con sha256 dado, un digest distinto sigue rechazado: el contrato de siempre."""
        datos = b"otros bytes de prueba"
        destino = os.path.join(self.tmp, "artifact2.bin")
        with mock.patch("urllib.request.urlopen", lambda req, timeout=0: io.BytesIO(datos)):
            with self.assertRaises(motores.SinMotor):
                motores._descargar("https://example.invalid/artifact", destino, "f" * 64, 0)

    def test_descarga_compartida_con_sha_vacio_rechaza(self):
        """Una cadena vacía no es «sin comprobación» (eso es None); un sha256 vacío es un error y se rechaza."""
        datos = b"cua-driver de prueba"
        destino = os.path.join(self.tmp, "artifact3.bin")
        with mock.patch("urllib.request.urlopen", lambda req, timeout=0: io.BytesIO(datos)):
            with self.assertRaises(motores.SinMotor):
                motores._descargar("https://example.invalid/artifact", destino, "", 0)

    # ── Sin residuo de checksums ni del paquete ───────────────────────────────────────────────────

    def test_instalar_no_deja_checksums_ni_residuo_del_paquete(self):
        """La instalación no escribe checksums.txt ni deja el tarball/paquete como residuo."""
        self._instalar(VERSION_PRUEBA)
        contenido = os.listdir(os.path.join(cd._raiz(), VERSION_PRUEBA))
        self.assertNotIn("checksums.txt", contenido)
        self.assertFalse(any(nombre.endswith(".tar.gz") for nombre in contenido))
        self.assertFalse(any("checksums" in nombre for nombre in os.listdir(self.estado)))


_SHA256_RAIZ_EMPAQUETADA = "6494e21ea73fa7ee769f85f57d5a3e6a08725eae1e38c755fc3517c9e6bc0b66"
_SHA256_RAIZ_CODIGO = (
    "import sigstore,os,hashlib;"
    "p=os.path.join(os.path.dirname(sigstore.__file__),'_store');"
    "c=[os.path.join(p,d,'trusted_root.json') for d in os.listdir(p)"
    " if 'tuf-repo-cdn.sigstore.dev' in d and os.path.isfile(os.path.join(p,d,'trusted_root.json'))];"
    "print(hashlib.sha256(open(c[0],'rb').read()).hexdigest() if c else '')"
)


def _sha256_raiz_empaquetada() -> str:
    """sha256 del `_store/trusted_root.json` que empaqueta sigstore==4.6.0 (la raíz que usa --offline)."""
    r = subprocess.run([motores._uvx(), "--from", cd.SIGSTORE_V, "python", "-c", _SHA256_RAIZ_CODIGO],
                       capture_output=True, text=True, timeout=120)
    return r.stdout.strip()


class OrigenRealTests(unittest.TestCase):
    """La verificación de origen con el CLI sigstore real rechaza bundles falseados. Usa el bundle grabado de la
    release fiel (0.73.7) y su suma real. Verifica SIN RED (--offline) con la raíz que empaqueta
    sigstore==4.6.0 y una caché uv caliente (se calienta una vez con red); sin uvx o con caché fría se salta
    con motivo (nunca un falso verde). Las mutaciones (inclusionProof alterada, identidad ajena, suma distinta)
    fallan cerrado con código «origen»."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="cua-origen-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.estado = os.path.join(self.tmp, "estado")
        os.makedirs(self.estado)
        parche = mock.patch.object(rutas, "ESTADO", self.estado)
        parche.start()
        self.addCleanup(parche.stop)
        # La caché uv es persistente bajo BRIDA_TMP (fuera del sandbox efímero), así que uvx --offline resuelve
        # sigstore de la caché sin red. Se calienta una vez con red.
        self.raiz_cache = os.path.join(rutas.BRIDA_TMP, "pruebas-gestor", "uv-origen")
        uv = os.path.join(self.raiz_cache, "uv")
        raiz_preexistente = os.path.lexists(self.raiz_cache)
        uv_preexistente = os.path.lexists(uv)
        os.makedirs(uv, exist_ok=True)
        if not raiz_preexistente:
            self.addCleanup(borrado_temporales.borrar_carpeta_vacia, self.raiz_cache,
                            os.path.abspath(rutas.BRIDA_TMP))
        if not uv_preexistente:
            self.addCleanup(borrado_temporales.borrar_carpeta_vacia, uv, self.raiz_cache)
        parche_raiz = mock.patch.object(motores_entorno, "_RAIZ_CACHE", self.raiz_cache)
        parche_raiz.start()
        self.addCleanup(parche_raiz.stop)

    @staticmethod
    def _materiales_listos() -> str | None:
        """None si la verificación offline puede correr; si no, el motivo del salto. Necesita el uvx del CLI sigstore
        Y una caché uv caliente con sigstore==4.6.0 (la raíz viaja empaquetada, así que --offline no requiere
        red). Con caché fría se salta con motivo: hay que calentar la caché una vez con red."""
        try:
            uvx = motores._uvx()
        except Exception:
            return "sin uvx: la verificación offline necesita el CLI sigstore"
        raiz = getattr(motores_entorno, "_RAIZ_CACHE", None)
        if not raiz:
            return "sin caché uv persistente"
        cache_uv = os.path.join(raiz, "uv")
        if not os.path.isdir(cache_uv) or not os.listdir(cache_uv):
            return "caché uv fría: ejecuta una vez con red"
        entorno = {**motores.entorno_instalacion(raiz), "UV_CACHE_DIR": cache_uv}
        try:
            r = subprocess.run([uvx, "--offline", "--from", cd.SIGSTORE_V, "sigstore", "--version"],
                               capture_output=True, text=True, timeout=180, env=entorno)
        except Exception:
            return "caché uv fría: ejecuta una vez con red"
        if r.returncode != 0:
            return "caché uv fría: ejecuta una vez con red"
        return None

    def _bundle(self) -> dict:
        return json.loads(_fixture("bundle-fiel-v0.1.json").decode("utf-8"))

    def _verificar(self, bundle: dict, version: str, digest: str) -> None:
        cd._verificar_sigstore(bundle, version, digest, os.path.join(self.tmp, "bundle.json"), offline=True)

    def test_bundle_fiel_verifica(self):
        motivo = self._materiales_listos()
        if motivo:
            self.skipTest(motivo)
        self._verificar(self._bundle(), cd.VERSION_FIJADA, cd.SHA256_FIJADA)   # no lanza: origen válido

    def test_mutacion_inclusion_proof_falla_cerrado(self):
        motivo = self._materiales_listos()
        if motivo:
            self.skipTest(motivo)
        import base64
        bundle = self._bundle()
        bundle["verificationMaterial"]["tlogEntries"][0]["inclusionProof"]["rootHash"] = \
            base64.b64encode(b"raiz-falsa-para-la-mutacion").decode()
        with self.assertRaises(cd.ErrorCua) as ctx:
            self._verificar(bundle, cd.VERSION_FIJADA, cd.SHA256_FIJADA)
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_mutacion_identidad_ajena_falla_cerrado(self):
        motivo = self._materiales_listos()
        if motivo:
            self.skipTest(motivo)
        with self.assertRaises(cd.ErrorCua) as ctx:
            self._verificar(self._bundle(), "0.99.0", cd.SHA256_FIJADA)   # identidad de workflow que no firma
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_mutacion_suma_distinta_falla_cerrado(self):
        motivo = self._materiales_listos()
        if motivo:
            self.skipTest(motivo)
        with self.assertRaises(cd.ErrorCua) as ctx:
            self._verificar(self._bundle(), cd.VERSION_FIJADA, "0" * 64)
        self.assertEqual(ctx.exception.codigo, "origen")

    def test_raiz_empaquetada_de_sigstore_no_cambia(self):
        """La raíz que empaqueta sigstore==4.6.0 no debe cambiar sin revisarse: si su sha256 difiere del
        anotado, una subida de sigstore pasó desapercibida y la prueba falla a propósito."""
        motivo = self._materiales_listos()
        if motivo:
            self.skipTest(motivo)
        sha = _sha256_raiz_empaquetada()
        self.assertEqual(sha, _SHA256_RAIZ_EMPAQUETADA,
                         "el sha256 de la raíz empaquetada de sigstore cambió; revisa la subida a conciencia y "
                         "actualiza esta constante")




if __name__ == "__main__":
    unittest.main()