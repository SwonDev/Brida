# portabilidad: fixture sintético — repositorio, modelos y catálogo inventados en una carpeta temporal
"""Un archivo de modelo dañado: se encuentra, se vuelve a bajar solo ese a una zona aparte, se comprueba y entonces
sustituye al malo. Si algo lo impide, el modelo queda byte a byte como estaba y se dice por qué.

El Hub es un servidor local (`_hub_de_mentira`) y los trabajos se ejecutan aquí mismo, sin procesos aparte."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos.pruebas import entorno  # noqa: E402


class TestReparacionPesosAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_reparacion_pesos", "-v"],
                           cwd=LIB, capture_output=True, text=True, timeout=180,
                           env={**os.environ, **entorno.entorno_aislado("gestor-pesos-"), "GESTOR_TEST_INTERNO": "1",
                                "PYTHONDONTWRITEBYTECODE": "1", "BRIDA_IDIOMA_ORDEN": "es"})
        self.assertEqual(r.returncode, 0, r.stderr[-4000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class ConModelo(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import autopiloto, espacio, reparacion_pesos, rutas, trabajos
        from gestor_modelos.pruebas._hub_de_mentira import TROZO, HubDeMentira
        self.ap, self.rp, self.rutas, self.trabajos = autopiloto, reparacion_pesos, rutas, trabajos
        shutil.rmtree(autopiloto._dir(), ignore_errors=True)
        for t in trabajos.listar():
            os.unlink(trabajos._ruta(t["id"]))
        self.raiz = tempfile.mkdtemp(prefix="hub-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.malo, self.sano = "model-00001.safetensors", "model-00002.safetensors"
        self.hub = HubDeMentira(self, self.raiz, "org/demo", {
            self.malo: os.urandom(5 * TROZO + 123), self.sano: os.urandom(TROZO)})
        self.catalogo = {"demo": {"ruta": self.hub.instantanea, "nombre": "Demo"}}
        self.usados: set[str] = set()
        self.espacio = mock.Mock(return_value={})
        for parche in (mock.patch.object(autopiloto, "_catalogo", lambda: self.catalogo),
                       mock.patch.object(autopiloto, "en_uso", lambda i: "está cargado" if i in self.usados else None),
                       mock.patch.object(espacio, "comprobar", self.espacio)):
            parche.start()
            self.addCleanup(parche.stop)

    def danar(self, *archivos: str) -> dict[str, bytes]:
        contenido = {a: self.hub.danar(a) for a in archivos or (self.malo,)}
        self.ap.verificar_integridad("demo", self.hub.instantanea)
        return contenido

    def reparar(self, **opciones) -> dict:
        return self.rp.reparar("demo", self.hub.instantanea, **opciones)

    def integridad(self) -> bool | None:
        return self.ap.integridad("demo", self.hub.instantanea)["ok"]

    @property
    def zona(self) -> str:
        return os.path.join(self.hub.carpeta, self.rp.ZONA)


class TestReparar(ConModelo):
    def test_solo_se_baja_y_se_cambia_el_archivo_danado(self):
        self.danar()
        antes = os.stat(self.hub.blob(self.sano))
        self.assertEqual(self.ap.modelos_danados(), {"demo": [os.path.join(self.hub.instantanea, self.malo)]})
        self.assertEqual(self.reparar()["reparados"], [self.malo])
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])
        self.assertEqual({a for a, _ in self.hub.servidos}, {self.malo})
        despues = os.stat(self.hub.blob(self.sano))
        self.assertEqual((antes.st_ino, antes.st_mtime_ns), (despues.st_ino, despues.st_mtime_ns))
        self.assertFalse(os.path.exists(self.zona))
        self.assertTrue(self.integridad())
        self.assertEqual(self.ap.modelos_danados(), {})
        self.assertTrue(self.ap.verificar_integridad("demo", self.hub.instantanea)["ok"])

    def test_un_corte_deja_el_modelo_igual_y_se_reanuda_por_donde_iba(self):
        danado = self.danar()[self.malo]
        self.hub.tramos_antes_de_cortar = 2
        with mock.patch.object(self._rangos(), "CONEXIONES", 1), self.assertRaises(self.rp.Aplazada) as cm:
            self.reparar()
        self.assertEqual(cm.exception.codigo, "cortada")
        self.assertEqual(self.hub.leer(self.malo), danado)
        primeros = list(self.hub.servidos)
        self.assertTrue(primeros)
        self.hub.tramos_antes_de_cortar, self.hub.servidos[:] = None, []
        self.reparar()
        self.assertFalse(set(primeros) & set(self.hub.servidos), "volvió a bajar tramos que ya tenía")
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])

    @staticmethod
    def _rangos():
        from gestor_modelos import rangos
        return rangos

    def test_en_uso_no_se_toca_ni_antes_ni_durante(self):
        danado = self.danar()[self.malo]
        self.usados.add("demo")
        with self.assertRaisesRegex(self.rp.Aplazada, "Demo se está usando"):
            self.reparar()
        self.assertEqual(self.hub.servidos, [])
        self.usados.clear()
        self.hub.al_servir = lambda archivo: self.usados.add("demo")   # alguien lo carga a media descarga
        with self.assertRaises(self.rp.Aplazada) as cm:
            self.reparar()
        self.assertEqual((cm.exception.codigo, self.hub.leer(self.malo)), ("en_uso", danado))
        self.usados.clear()
        self.hub.servidos.clear()
        self.reparar()   # lo bajado sirve: solo faltaba cambiarlo
        self.assertEqual(self.hub.servidos, [])
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])

    def test_el_tope_de_velocidad_vale_lo_mismo_que_en_una_descarga(self):
        from gestor_modelos import rutas
        rangos, bajar, tasas = self._rangos(), self._rangos().descargar_archivo, []

        def anota(*a, limitador=None, **k):
            tasas.append(limitador and limitador.tasa)
            return bajar(*a, **k)
        for mb, tasa in ((20, 20_000_000), (0, None)):
            rutas.guardar_ajuste("descarga_limite_mib_s", mb)
            with mock.patch.object(rangos, "descargar_archivo", anota):
                self.danar()
                self.reparar()
            self.assertEqual(tasas.pop(), tasa)

    def test_un_archivo_compartido_respeta_al_otro_modelo_que_lo_usa(self):
        self.catalogo["otro"] = {"ruta": self.hub.instantanea, "nombre": "Otro"}
        self.danar()
        self.usados.add("otro")
        with self.assertRaisesRegex(self.rp.Aplazada, "Otro se está usando"):
            self.reparar()

    def test_lo_que_impide_reparar_se_dice_y_no_cambia_nada(self):
        danado = self.danar()[self.malo]

        def licencia():
            self.hub.gated, self.hub.con_licencia = "manual", False

        def sin_red():
            self.hub._cerrar()

        casos = (("licencia", licencia, "https://huggingface.co/org/demo"),
                 ("sin_espacio", lambda: setattr(self.espacio, "side_effect", RuntimeError("faltan 3 GB")), "faltan 3 GB"),
                 ("sin_red", sin_red, "org/demo"))
        for codigo, provocar, frase in casos:
            with self.subTest(codigo=codigo):
                provocar()
                with self.assertRaises(self.rp.Aplazada) as cm:
                    self.reparar()
                self.assertEqual(cm.exception.codigo, codigo)
                self.assertIn(frase, str(cm.exception))
                self.hub.gated, self.hub.con_licencia, self.espacio.side_effect = False, True, None
        self.assertEqual((self.hub.servidos, self.hub.leer(self.malo)), ([], danado))

    def test_lo_que_se_va_a_bajar_es_el_archivo_entero_aunque_el_danado_este_cortado(self):
        entero = os.path.getsize(self.hub.blob(self.malo))
        os.truncate(self.hub.blob(self.malo), 10)
        archivo = os.path.join(self.hub.instantanea, self.malo)
        self.assertEqual(self.rp.bytes_publicados([archivo]), entero)
        self.assertIsNone(self.rp.bytes_publicados([os.path.join(self.raiz, "suelto.gguf")]))
        self.hub._cerrar()
        self.assertIsNone(self.rp.bytes_publicados([archivo]), "sin red no se sabe")

    def test_no_se_cambia_por_otro_contenido(self):
        from gestor_modelos import hf
        danado = self.danar()[self.malo]
        bueno, huella = self.hub.archivos[self.malo], self.hub.publicados[self.malo]
        self.hub.archivos[self.malo] = bytes(len(bueno))   # el servidor entrega algo que no es lo que publica
        with self.assertRaises(hf.ErrorIntegridad):
            self.reparar()
        self.assertEqual(self.hub.leer(self.malo), danado)
        self.hub.publicados[self.malo] = "d" * 64          # el repositorio ya publica otro archivo con ese nombre
        with self.assertRaises(self.rp.SinOrigen):
            self.reparar()
        self.hub.publicados[self.malo] = huella
        self.assertEqual(self.hub.leer(self.malo), danado)

    def test_un_blob_a_medio_escribir_en_la_zona_no_se_da_por_bueno(self):
        from gestor_modelos import hf
        self.danar()
        blob = os.path.join(hf._carpeta_repo(self.zona, "org/demo"), "blobs", self.hub.publicados[self.malo])
        os.makedirs(os.path.dirname(blob))
        with open(blob, "wb") as f:   # mismo tamaño, otro contenido
            f.write(bytes(len(self.hub.archivos[self.malo])))
        self.reparar()
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])

    def test_una_comprobacion_antigua_que_solo_guardo_el_nombre_tambien_sirve(self):
        from gestor_modelos import util
        self.danar()
        cache = util.leer_json(self.ap._dir("integridad.json"), {})
        cache["demo"]["distintos"] = [os.path.basename(self.malo)]
        util.guardar_json(self.ap._dir("integridad.json"), cache, 0o600)
        self.assertEqual(self.reparar()["reparados"], [self.malo])

    def test_un_archivo_que_no_viene_del_hub_no_ofrece_reparacion(self):
        suelto = os.path.join(self.raiz, "suelto.gguf")
        Path(suelto).write_bytes(b"x")
        self.assertIn("suelto.gguf", self.rp.motivo_sin_origen([suelto]))
        self.assertIsNone(self.rp.motivo_sin_origen([os.path.join(self.hub.instantanea, self.malo)]))


class TestAlmacenComun(ConModelo):
    """Dos repositorios con el mismo peso: en el disco hay un solo archivo, en el almacén común de la caché."""

    def setUp(self):
        super().setUp()
        from gestor_modelos.pruebas._cache_de_mentira import CacheDeMentira
        from gestor_modelos.pruebas._hub_de_mentira import TROZO, HubDeMentira
        self.raiz = tempfile.mkdtemp(prefix="comun-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.hub = HubDeMentira(self, self.raiz, "org/demo", {
            self.malo: os.urandom(3 * TROZO + 7), self.sano: os.urandom(TROZO)}, comun=True)
        self.cache = CacheDeMentira(self.raiz)
        self.peso = self.hub.archivos[self.malo]
        self.otro = self.cache.repo("org/otro", {"peso.safetensors": self.peso, "suyo.safetensors": b"solo del otro"})
        self.catalogo.update(demo={"ruta": self.hub.instantanea, "nombre": "Demo"}, otro={"ruta": self.otro, "nombre": "Otro"})
        self.comun = self.cache.comun(self.peso)

    def verificar(self) -> tuple[bool, bool]:
        return tuple(self.ap.verificar_integridad(i, self.catalogo[i]["ruta"])["ok"] for i in ("demo", "otro"))

    def ficha_antigua(self, ident: str, *distintos: str) -> None:
        """La que dejaba la comprobación cuando comparaba con el nombre del archivo del almacén común."""
        from gestor_modelos import util
        cache = util.leer_json(self.ap._dir("integridad.json"), {}) or {}
        cache[ident] = {"fecha": "2026-12-20T10:00:00Z", "ok": False, "con_referencia": 2, "distintos": list(distintos),
                        "firma": self.ap._firma_archivos(self.ap._archivos_modelo(self.catalogo[ident]["ruta"]))}
        util.guardar_json(self.ap._dir("integridad.json"), cache, 0o600)

    def test_un_modelo_sano_esta_sano(self):
        self.assertEqual(self.verificar(), (True, True))
        self.assertEqual(self.ap.modelos_danados(), {})
        self.assertIsNone(self.rp.motivo_sin_origen([os.path.join(self.hub.instantanea, self.malo)]))

    def test_reparar_uno_deja_bien_a_los_dos(self):
        self.hub.danar(self.malo)
        self.assertEqual(self.verificar(), (False, False))
        self.assertEqual(self.ap.archivos_danados("otro", self.otro), [os.path.join(self.otro, "peso.safetensors")])
        self.usados.add("otro")
        with self.assertRaisesRegex(self.rp.Aplazada, "Otro se está usando"):
            self.reparar()
        self.usados.clear()
        self.assertEqual(self.reparar()["reparados"], [self.malo])
        self.assertEqual(Path(self.comun).read_bytes(), self.peso)
        self.assertEqual(os.stat(self.comun).st_mode & 0o777, 0o444)
        for blob in (self.hub.blob(self.malo), self.cache.blob("org/otro", self.peso)):
            self.assertEqual(os.path.realpath(blob), self.comun)
        self.assertEqual([self.ap.integridad(i, self.catalogo[i]["ruta"])["ok"] for i in ("demo", "otro")], [True, True])
        self.assertEqual(self.ap.modelos_danados(), {})

    def test_si_el_otro_espera_otro_contenido_su_archivo_no_se_toca(self):
        ajeno = os.path.join(self.cache.carpeta("org/otro"), "blobs", "e" * 64)
        os.rename(self.cache.blob("org/otro", self.peso), ajeno)
        os.unlink(os.path.join(self.otro, "peso.safetensors"))
        os.symlink(f"../../blobs/{'e' * 64}", os.path.join(self.otro, "peso.safetensors"))
        danado = self.hub.danar(self.malo)
        self.ap.verificar_integridad("demo", self.hub.instantanea)
        self.reparar()
        self.assertEqual(self.hub.leer(self.malo), self.peso)
        self.assertEqual(Path(ajeno).read_bytes(), danado)
        self.assertTrue(self.integridad())

    def test_un_peso_que_falta_en_el_almacen_vuelve_a_su_sitio(self):
        self.verificar()
        self.hub.danar(self.malo)
        self.verificar()
        firmados = self.ap.archivos_danados("demo", self.hub.instantanea)
        shutil.rmtree(os.path.dirname(self.comun))
        with mock.patch.object(self.ap, "archivos_danados", lambda ident, ruta: firmados):
            self.reparar()
        self.assertEqual(Path(self.comun).read_bytes(), self.peso)

    def test_un_dano_anotado_con_el_nombre_equivocado_deja_de_valer(self):
        self.ficha_antigua("demo", self.malo, self.sano)
        self.assertEqual(self.ap.modelos_danados(), {})
        estado = self.ap.integridad("demo", self.hub.instantanea)
        self.assertEqual((estado["verificada"], estado["ok"], estado["fecha"]), (False, None, None))
        est = {"avisos": {"integridad:demo": 1}}
        quitar = mock.Mock(side_effect=lambda e, clave: e["avisos"].pop(clave))
        lanzar = mock.Mock()
        self.rp.vigilar(est, reposo=True, cargados={"otro"}, avisar=mock.Mock(), quitar_aviso=quitar, registrar=mock.Mock(),
                        lanzar=lanzar)
        self.assertEqual(est["avisos"], {})
        self.assertEqual(self.ap.trabajo_de_pesos("verificar_hash")["meta"]["objetivo"]["id"], "demo")

    def test_si_consta_el_sha256_calculado_se_usa_sin_releer_los_pesos(self):
        malo, sano = self.hub.blob(self.malo), self.hub.blob(self.sano)
        self.trabajos._sha_en_cache(malo, calcular=True)
        self.trabajos._sha_en_cache(sano, calcular=True)
        self.ficha_antigua("demo", self.malo, self.sano)
        with mock.patch("gestor_modelos.hf.sha256_archivo", side_effect=AssertionError("ha releído los pesos")):
            self.assertTrue(self.integridad())
        self.ficha_antigua("demo", *[self.malo] * 20)   # solo guardaban veinte: puede haber más
        self.assertIsNone(self.integridad())
        self.hub.danar(self.malo)
        self.trabajos._sha_en_cache(malo, calcular=True)
        self.ficha_antigua("demo", self.malo, self.sano)
        with mock.patch("gestor_modelos.hf.sha256_archivo", side_effect=AssertionError("ha releído los pesos")):
            self.assertEqual(self.ap.modelos_danados(), {"demo": [os.path.join(self.hub.instantanea, self.malo)]})


class TestVigilar(ConModelo):
    def setUp(self):
        super().setUp()
        self.est: dict = {}
        self.ahora = time.time()
        self.ajuste = mock.patch.object(self.rutas, "ajuste", side_effect=lambda c, _real=self.rutas.ajuste:
                                        self.solo if c == "reparar_modelos_solo" else _real(c))
        self.solo = True
        self.ajuste.start()
        self.addCleanup(self.ajuste.stop)
        self.lanzados: list[str] = []

    def pasada(self, *, reposo=True, cargados=(), ejecutar=True, pasan=60.0) -> None:
        self.ahora += pasan

        def lanzar(jid):
            self.lanzados.append(self.trabajos.leer(jid)["meta"]["pasos"][0]["accion"])
            if ejecutar:
                self.ap.ejecutar_trabajo(jid)

        def avisar(est, clave, texto, *, accion=None, caduca=None):
            est.setdefault("avisos", {})[clave] = {"texto": texto, "accion": accion}

        self.rp.vigilar(self.est, reposo=reposo, cargados=set(cargados), avisar=avisar, ahora=self.ahora, lanzar=lanzar,
                        quitar_aviso=lambda est, clave: est.get("avisos", {}).pop(clave, None), registrar=lambda _t: None)

    def test_en_reposo_encuentra_el_dano_y_lo_repara_sin_avisar(self):
        self.hub.danar(self.malo)
        self.pasada(reposo=False)
        self.assertEqual(self.lanzados, [], "con actividad no se comprueba nada")
        self.pasada()
        self.pasada()
        self.assertEqual(self.lanzados, ["verificar_hash", "reparar_archivos"])
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])
        self.pasada()
        self.assertEqual(self.est.get("avisos") or {}, {})

    def test_unos_pesos_borrados_no_se_vuelven_a_bajar_solos(self):
        os.unlink(self.hub.blob(self.malo))
        for _ in range(3):
            self.pasada(pasan=self.rp.TURNO_S + 60)
        self.assertEqual(self.lanzados, ["verificar_hash"])
        self.assertEqual(self.est["avisos"]["integridad:demo"]["accion"], "arreglar:modelo_corrupto:demo")
        self.assertEqual(self.reparar()["reparados"], [self.malo], "con el botón sí se recupera")

    def test_si_se_borran_todos_los_pesos_no_se_baja_ni_se_avisa(self):
        for archivo in (self.malo, self.sano):
            os.unlink(self.hub.blob(archivo))
        for _ in range(3):
            self.pasada(pasan=self.rp.TURNO_S + 60)
        self.assertNotIn("reparar_archivos", self.lanzados)
        self.assertEqual(self.est.get("avisos") or {}, {})

    def test_con_la_reparacion_apagada_avisa_con_su_boton_y_lo_retira_al_arreglarse(self):
        self.solo = False
        self.danar()
        self.pasada()
        aviso = self.est["avisos"]["integridad:demo"]
        self.assertEqual(aviso["accion"], "arreglar:modelo_corrupto:demo")
        self.assertIn("Demo tiene un archivo dañado", aviso["texto"])
        self.assertNotIn("reparar_archivos", self.lanzados)
        self.reparar()
        self.pasada()
        self.assertEqual(self.est["avisos"], {})

    def test_el_boton_del_aviso_abre_un_diagnostico_que_existe(self):
        from gestor_modelos import asistente_reparacion
        self.solo = False
        self.catalogo["org/mi demo"] = self.catalogo.pop("demo")
        self.hub.danar(self.malo)
        self.ap.verificar_integridad("org/mi demo", self.hub.instantanea)
        self.pasada()
        [instancia] = asistente_reparacion._detectar_corruptos(asistente_reparacion.Entorno(), self.ahora)
        self.assertEqual(self.est["avisos"]["integridad:org/mi demo"]["accion"], f"arreglar:{instancia['id']}")

    def test_si_no_puede_repararlo_avisa_con_el_motivo_y_lo_reintenta_mas_tarde(self):
        self.danar()
        self.usados.add("demo")
        self.pasada()
        self.assertNotIn("integridad:demo", self.est.get("avisos") or {})
        self.pasada()
        self.assertIn("se está usando", self.est["avisos"]["integridad:demo"]["texto"])
        self.assertEqual(self.lanzados.count("reparar_archivos"), 1, "no se insiste en cada pasada")
        self.usados.clear()
        self.pasada(pasan=self.rp.REINTENTO_BREVE_S + 60)
        self.pasada()
        self.assertEqual((self.est["avisos"], self.integridad()), ({}, True))

    def test_se_comprueba_un_modelo_por_turno_y_nunca_uno_cargado(self):
        self.catalogo["otro"] = {"ruta": self.hub.instantanea, "nombre": "Otro"}
        self.pasada(cargados={"demo"})
        self.assertEqual(self.ap.trabajo_de_pesos("verificar_hash")["meta"]["objetivo"]["id"], "otro")
        self.pasada()
        self.assertEqual(len(self.lanzados), 1, "el segundo espera a su turno")
        self.pasada(pasan=self.rp.TURNO_S + 1)
        self.assertEqual(self.ap.trabajo_de_pesos("verificar_hash")["meta"]["objetivo"]["id"], "demo")
        self.pasada(pasan=self.rp.TURNO_S + 1)
        self.assertEqual(len(self.lanzados), 2, "comprobados los dos, no se repiten hasta dentro de un mes")
        self.pasada(pasan=self.rp.VIGENCIA_S)
        self.assertEqual(len(self.lanzados), 3)

    @staticmethod
    def _sin_permiso(carpeta: str):
        real = open

        def abrir(archivo, *args, **kwargs):
            if str(archivo).startswith(carpeta):
                raise PermissionError(13, "Permission denied", archivo)
            return real(archivo, *args, **kwargs)

        return mock.patch("builtins.open", abrir)

    def test_un_modelo_que_no_se_puede_comprobar_no_deja_sin_turno_a_los_demas(self):
        cerrado, comprobados = os.path.join(self.raiz, "models--org--cerrado"), []
        shutil.copytree(self.hub.carpeta, cerrado, symlinks=True)
        # Le toca el primero: sin fecha y por delante en orden alfabético.
        self.catalogo["cerrado"] = {"ruta": self.hub.instantanea.replace(self.hub.carpeta, cerrado), "nombre": "Cerrado"}
        with self._sin_permiso(cerrado):
            for _ in range(4):
                self.pasada(pasan=self.rp.TURNO_S + 1)
                comprobados.append(self.ap.trabajo_de_pesos("verificar_hash")["meta"]["objetivo"]["id"])
        self.assertEqual(comprobados, ["cerrado", "demo", "cerrado", "cerrado"])
        self.assertTrue(self.integridad())

    def test_un_error_al_comprobar_conserva_lo_que_ya_se_sabia_del_modelo(self):
        self.danar()
        with self._sin_permiso(self.hub.carpeta), self.assertRaises(PermissionError):
            self.ap.verificar_integridad("demo", self.hub.instantanea)
        self.assertEqual(self.ap.modelos_danados(), {"demo": [os.path.join(self.hub.instantanea, self.malo)]})
        self.assertIn("demo", self.ap.comprobaciones_fallidas())
        self.reparar()
        self.ap.verificar_integridad("demo", self.hub.instantanea)
        self.assertEqual(self.ap.comprobaciones_fallidas(), {})

    def test_la_comprobacion_de_fondo_se_retira_si_hay_actividad_y_sigue_por_donde_iba(self):
        self.pasada(ejecutar=False)
        self.pasada(reposo=False, ejecutar=False)
        t = self.ap.trabajo_de_pesos("verificar_hash")
        self.assertTrue(t["meta"]["cancelacion_solicitada"])
        paradas = iter([False, True])   # termina el primer archivo y se corta en el segundo
        with self.assertRaises(self.ap._Cancelado):
            self.ap.verificar_integridad("demo", self.hub.instantanea, lambda: next(paradas, True))
        self.assertIsNone(self.integridad())
        with mock.patch("builtins.open", side_effect=open) as abrir:
            self.assertTrue(self.ap.verificar_integridad("demo", self.hub.instantanea)["ok"])
        leidos = [os.path.basename(str(c.args[0])) for c in abrir.call_args_list if "snapshots" in str(c.args[0])]
        self.assertEqual(leidos, [self.sano])

    def test_un_modelo_que_no_carga_por_un_archivo_ilegible_se_comprueba_enseguida(self):
        self.ap.verificar_integridad("demo", self.hub.instantanea)   # estaba bien hace un momento
        self.hub.danar(self.malo)
        ficha = self.hub.blob(self.malo)
        self.ap.sospechar("demo")
        self.pasada(reposo=False)
        self.assertEqual(self.lanzados, ["verificar_hash"])
        self.pasada(reposo=False)
        self.assertEqual(Path(ficha).read_bytes(), self.hub.archivos[self.malo])
        self.assertEqual(self.ap.sospechosos(), {})

    def test_un_sospechoso_que_no_se_puede_comprobar_se_intenta_una_vez(self):
        def borrar():
            shutil.rmtree(self.hub.carpeta)

        def quitar_del_catalogo():
            self.catalogo["otro"] = self.catalogo.pop("demo")

        for nombre, romper, intentos in (("sin permiso", lambda: None, 1), ("borrado del disco", borrar, 1),
                                         ("fuera del catálogo", quitar_del_catalogo, 0)):
            with self.subTest(nombre), self._sin_permiso(self.hub.carpeta):
                self.lanzados.clear()
                self.ap.sospechar("demo")
                romper()
                for _ in range(6):
                    self.pasada(reposo=False, pasan=self.rp.REINTENTO_BREVE_S + 1)
                self.assertEqual((len(self.lanzados), self.ap.sospechosos()), (intentos, {}))

    def test_un_sospechoso_que_solo_tiene_que_esperar_sigue_en_la_lista(self):
        self.ap.sospechar("demo")
        self.usados.add("demo")   # se carga justo después de lanzar la comprobación
        self.pasada(reposo=False)
        self.assertEqual((self.lanzados, list(self.ap.sospechosos())), (["verificar_hash"], ["demo"]))
        self.usados.clear()
        with mock.patch.object(self.rutas, "volumen_caido", return_value="el disco no está"):
            self.pasada(reposo=False, pasan=self.rp.REINTENTO_BREVE_S + 1)
        with mock.patch.object(self.ap, "_catalogo", dict):   # un catálogo que no se puede leer
            self.pasada(reposo=False, pasan=self.rp.REINTENTO_BREVE_S + 1)
        with self.assertRaises(self.ap._Cancelado):
            self.ap.verificar_integridad("demo", self.hub.instantanea, lambda: True)
        self.assertEqual((len(self.lanzados), list(self.ap.sospechosos())), (1, ["demo"]))
        self.pasada(reposo=False, pasan=self.rp.REINTENTO_BREVE_S + 1)
        self.assertEqual((len(self.lanzados), self.ap.sospechosos()), (2, {}))

    def test_un_sospechoso_que_no_se_descarga_se_avisa_hasta_que_se_comprueba(self):
        self.ap.sospechar("demo")
        self.pasada(cargados={"demo"})
        aviso = self.est["avisos"]["archivo_ilegible:demo"]
        self.assertEqual(aviso["texto"], "Demo no ha podido leer uno de sus archivos. Brida los comprobará cuando se "
                                         "descargue de la memoria.")
        self.assertNotIn("verificar_hash", self.lanzados)
        self.pasada()
        self.assertEqual(self.lanzados, ["verificar_hash"])
        self.pasada()
        self.assertEqual(self.est["avisos"], {})

    def test_reconoce_en_el_registro_que_el_motor_no_pudo_leer_sus_pesos(self):
        for linea in ("llama_model_load: error loading model: tensor 'blk.3.attn' data isn’t within the file bounds, "
                      "model is corrupted or incomplete",
                      "safetensors_rust.SafetensorError: Error while deserializing header: MetadataIncompleteBuffer",
                      "RuntimeError: [load_safetensors] Invalid json header length",
                      "gguf_init_from_file_impl: failed to read magic", "OSError: [Errno 5] Input/output error"):
            self.assertTrue(self.rp.archivo_ilegible(linea), linea)
        for linea in ("", "kIOGPUCommandBufferCallbackErrorOutOfMemory", "OSError: [Errno 48] Address already in use",
                      "ModuleNotFoundError: No module named 'mlx_lm'"):
            self.assertFalse(self.rp.archivo_ilegible(linea), linea)
        with mock.patch.object(self.ap, "_catalogo", dict):
            self.assertEqual(self.ap.modelos_danados(), {})

    def test_un_error_de_lectura_del_archivo_es_dano_y_el_de_su_disco_no(self):
        import errno
        real = open

        def abrir(ruta, *args, **kwargs):
            if str(ruta).endswith(self.malo):
                raise OSError(errno.EIO, "Input/output error")
            return real(ruta, *args, **kwargs)

        with mock.patch("builtins.open", abrir):
            self.assertEqual(self.ap.verificar_integridad("demo", self.hub.instantanea)["distintos"], [self.malo])
            fichas = Path(self.ap._dir("integridad.json"))
            antes = fichas.read_bytes()
            with mock.patch.object(self.rutas, "volumen_caido", return_value="el disco no está"), \
                    self.assertRaises(self.rutas.VolumenCaido):
                self.ap.verificar_integridad("demo", self.hub.instantanea)
            self.assertEqual(fichas.read_bytes(), antes, "sin el disco no se escribe lo que se sabía de los modelos")


if __name__ == "__main__":
    unittest.main()
