"""Pruebas de comportamiento: revisión ociosa del Centro de salud.

Cargan el `modelos-vigilante` del borrador, no el instalado. No sondean la máquina real: el almacenamiento, el
catálogo, los avisos y los procesos se inyectan. Fijan el intervalo, el reposo, el plazo sin acumular hilos, la
persistencia 0600, que las entradas existentes del vigilante no se tocan y que la falta del dominio
`centro_salud` no rompe la pasada.
"""

# fmt: off
from __future__ import annotations

import contextlib
import copy
import json
import os
import shutil
import stat
import tempfile
import threading
import time
import unittest
import importlib.util
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

from gestor_modelos import rutas
from gestor_modelos.pruebas import casos_deteccion as banco

RUTA = Path(__file__).resolve().parents[2] / "bin" / "modelos-vigilante"
AHORA = 1_800_000_000.0
CAPTURADO = "2027-01-15T08:00:00Z"


class SaludOciosaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Una casa vacía basta para cargar el script y su modelos-control sin tocar la real.
        casa = tempfile.mkdtemp(prefix="salud-b2-home-", dir=rutas.NVME_PRUEBAS)
        anterior = os.environ.get("HOME")
        os.environ["HOME"] = casa
        try:
            _cargador = SourceFileLoader("modelos_vigilante_salud_b2", str(RUTA))
            cls.vg = importlib.util.module_from_spec(
                importlib.util.spec_from_loader("modelos_vigilante_salud_b2", _cargador))
            _cargador.exec_module(cls.vg)
        finally:
            if anterior is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = anterior
            shutil.rmtree(casa, ignore_errors=True)

    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = tempfile.mkdtemp(prefix="salud-b2-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        for nombre, valor in (("DIR", self.dir), ("log", lambda *_: None), ("notificar", lambda *_: None)):
            parche = mock.patch.object(self.vg, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.vg._COLGADOS.clear()
        self.addCleanup(self.vg._COLGADOS.clear)
        for nombre, valor in (("_trabajos_vivos", lambda: 0), ("_descargas_activas", lambda: 0),
                              ("_pruebas_pesadas_en_curso", lambda: False)):
            parche = mock.patch.object(self.vg, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _datos(self):
        estado = {"ultima": AHORA - 30, "avisos": {}}
        catalogo = {"modelo-1": {"propio": True, "servicio": "ai.prueba", "puerto": 1, "motor": "mlx"}}
        almacen = {"troncal": {"estado": "conectado"},
                   "inventario": {"almacenamientos": [{"id": "interno", "papeles": ["troncal"], "tipo": "interno",
                                                      "libre_bytes": 50, "total_bytes": 100}]},
                   "disco": {"conectado": True, "libre_gib": 50, "total_gib": 100}}
        return estado, catalogo, almacen, {"modelos": [], "sueltos": [], "wired_gib": 0}

    def _cache(self, estado="al_dia", instalado=True, modelos=None):
        if not rutas.aislado():
            self.skipTest("GESTOR_PRUEBA aislado requerido para no escribir el estado real")
        from gestor_modelos import actualizaciones
        os.makedirs(os.path.dirname(actualizaciones.CACHE), exist_ok=True)
        if modelos is None:
            modelos = [{"id": "modelo-1", "estado": estado}]
            if instalado:
                modelos[0]["instalado"] = {"repo": "org/modelo", "revision": "abc"}
        with open(actualizaciones.CACHE, "w", encoding="utf-8") as f:
            json.dump({"ts": AHORA, "modelos": modelos}, f)

    def _ruta_salud(self):
        return os.path.join(self.dir, "salud.json")

    def _leer(self):
        with open(self._ruta_salud(), encoding="utf-8") as f:
            return json.load(f)

    def test_persiste_y_respeta_el_intervalo(self):
        self._cache()
        est, cat, almacen, e = self._datos()
        datos = self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA)
        self.assertEqual((datos["puntuacion"], datos["cobertura"], datos["estado"]), (100, 1.0, "ok"))
        self.assertEqual(stat.S_IMODE(os.stat(self._ruta_salud()).st_mode), 0o600)
        primera = self._leer()
        self.assertEqual((primera["capturado"], primera["proxima_comprobacion"]), (CAPTURADO, "2027-01-15T08:15:00Z"))
        self.assertIsNone(self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA + 60))
        self.assertEqual(self._leer()["capturado"], CAPTURADO)
        self.assertEqual(self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA + 901)["capturado"],
                         "2027-01-15T08:15:01Z")

    def _pesos(self, **archivos):
        carpeta = tempfile.mkdtemp(dir=self.dir)
        for nombre, cuerpo in archivos.items():
            with open(os.path.join(carpeta, nombre), "wb") as f:
                f.write(cuerpo)
        return carpeta

    def _modelos_traidos(self):
        """Los de un Mac con tres modelos puestos a mano: uno en una carpeta con índice, uno con varios motores y otro
        repartido en partes. Ninguno dice de qué repositorio viene."""
        mlx = self._pesos(**{"model-00001-of-00002.safetensors": banco.safetensors("a"), "model-00002-of-00002.safetensors": banco.safetensors("b"),
                             "config.json": banco.CHAT.encode()})
        with open(os.path.join(mlx, "model.safetensors.index.json"), "w", encoding="utf-8") as f:
            json.dump({"weight_map": {"a": "model-00001-of-00002.safetensors", "b": "model-00002-of-00002.safetensors"}}, f)
        gguf = self._pesos(**{"glimmer.gguf": banco.gguf(), "mmproj.gguf": banco.gguf("clip", "mmproj")})
        partes = self._pesos(**{f"qwen-0000{i + 1}-of-00002.gguf": banco.gguf(trozo=(i, 2), tensores=3) for i in range(2)})
        return {"mistral": {"motor": "mlx-serve", "ruta": mlx},
                "glimmer": {"motor_elegido": "splash", "motores": {
                    "llamacpp": {"pesos": "/no/existe.gguf"},
                    "splash": {"pesos": os.path.join(gguf, "glimmer.gguf"), "mmproj": os.path.join(gguf, "mmproj.gguf")}}},
                "qwen": {"motor": "splash", "motores": {"splash": {"pesos": os.path.join(partes, "qwen-00001-of-00002.gguf")}}}}

    def _salud_de(self, catalogo, **cache):
        from gestor_modelos import centro_salud
        self._cache(modelos=[{"id": i, "estado": "sin_origen", "instalado": None} for i in catalogo], **cache)
        [comprobacion] = self.vg._checks_modelos(centro_salud, catalogo, AHORA)
        return comprobacion

    def test_un_modelo_sin_origen_se_comprueba_por_sus_archivos(self):
        catalogo = self._modelos_traidos()
        self.assertEqual(self._salud_de(catalogo)["estado"], "correcto")

    def test_a_un_modelo_sin_origen_le_falta_una_parte_o_esta_vacia(self):
        catalogo = self._modelos_traidos()
        os.remove(catalogo["qwen"]["motores"]["splash"]["pesos"].replace("00001-of", "00002-of"))
        falta = self._salud_de(catalogo)
        self.assertEqual((falta["estado"], falta["causa"]["codigo"], falta["evidencias"][0]["valor"]),
                         ("critico", "modelo_ausente", "Qwen"))
        solo = {"mistral": self._modelos_traidos()["mistral"]}
        open(os.path.join(solo["mistral"]["ruta"], "model-00002-of-00002.safetensors"), "wb").close()
        self.assertEqual(self._salud_de(solo)["estado"], "critico")

    def test_solo_queda_por_comprobar_lo_que_no_se_puede_mirar(self):
        self.assertEqual(self._salud_de({"daemon": {"motor": "ollama"}})["estado"], "desconocido")
        with mock.patch.object(rutas, "volumen_caido", return_value="no está conectado"):
            self.assertEqual(self._salud_de({"uno": {"motor": "mlx-serve", "ruta": "/Volumes/X/uno"}})["estado"], "desconocido")

    def _contraste(self, **datos):
        """El último contraste entre lo que dice Brida y lo que hay en el Mac."""
        from gestor_modelos import cuadre_deteccion as cd
        self.addCleanup(Path(cd.ARCHIVO).unlink, missing_ok=True)
        os.makedirs(os.path.dirname(cd.ARCHIVO), exist_ok=True)
        Path(cd.ARCHIVO).write_text(json.dumps({"capturado": time.time(), "diferencias": [], **datos}), encoding="utf-8")
        return cd

    def test_lo_que_brida_dice_y_no_es_baja_la_salud_sin_pasar_del_peso_de_su_apartado(self):
        from gestor_modelos import centro_salud
        self._contraste(estado="cuadra")
        self.assertEqual([(c["estado"], c["peso"]) for c in self.vg._checks_deteccion(centro_salud)], [("correcto", 5)])
        falsa = {"que": "modelo_instalado", "de": "org/Uno\x1b[31m", "brida": True, "mac": False}
        self._contraste(estado="distinto", diferencias=[falsa])
        [c] = self.vg._checks_deteccion(centro_salud)
        self.assertEqual((c["estado"], c["causa"]["codigo"], c["evidencias"][0]["valor"]), ("aviso", "deteccion_distinta", "Uno[31m"))
        todas = self.vg._comprobaciones_salud(centro_salud, {"ultima": time.time(), "avisos": {}}, {}, {"modelos": [], "sueltos": []}, None,
                                              True, time.time())
        self.assertEqual(sum(c["peso"] for c in todas if c["categoria"] == "backend"), 15)
        self._contraste(estado="distinto", diferencias=[falsa], capturado=time.time() - 30 * 86400)
        self.assertEqual(self.vg._checks_deteccion(centro_salud), [], "de hace un mes no se afirma nada")

    def test_se_contrasta_con_el_mac_cuando_deja_de_cambiar_y_una_sola_vez(self):
        cd = self._contraste(estado="cuadra", firma="otra")
        est, lanzadas = {"avisos": {}}, []
        def pasar(firma):
            with mock.patch.object(cd, "firma", return_value=firma):
                self.vg.vigilar_deteccion(est, lanzar=lambda: lanzadas.append(firma))
        pasar("copiando")
        pasar("copiado")
        self.assertEqual(lanzadas, [], "mientras algo cambia se espera")
        pasar("copiado")
        pasar("copiado")
        self.assertEqual(lanzadas, ["copiado"])
        self._contraste(estado="cuadra", firma="copiado")
        pasar("copiado")
        self.assertEqual(lanzadas, ["copiado"], "ya está mirado")

    def test_lo_que_no_se_corrige_se_dice_y_se_deja_de_decir_al_cuadrar(self):
        est, dichos, quitados = {"avisos": {}}, [], []
        with mock.patch.object(self.vg, "avisar", lambda _e, clave, texto, *a, **k: dichos.append((clave, texto))), \
                mock.patch.object(self.vg, "quitar_aviso", lambda _e, clave, *a, **k: quitados.append(clave)):
            self._contraste(estado="distinto", diferencias=[{"que": "modelo_instalado", "de": "org/Uno", "brida": True, "mac": False}])
            self.vg.vigilar_deteccion(est, lanzar=lambda: None)
            self.assertEqual(([c for c, _ in dichos], quitados), (["deteccion"], []))
            self.assertIn("Uno", dichos[0][1])
            self._contraste(estado="cuadra")
            self.vg.vigilar_deteccion(est, lanzar=lambda: None)
        self.assertEqual((len(dichos), quitados), (1, ["deteccion"]))

    def test_reposo_bloquea_modelo_proceso_y_trabajo(self):
        self.assertEqual(self.vg.motivo_no_reposo(
            {"modelos": [{"activo": True, "trabajando": False}], "sueltos": []}), "")
        for mutacion, motivo in (({"modelos": [{"trabajando": True}]}, "modelo_trabajando"),
                                 ({"sueltos": [{}]}, "proceso_suelto")):
            e = {"modelos": [], "sueltos": [], **mutacion}
            self.assertEqual(self.vg.motivo_no_reposo(e), motivo)
        with mock.patch.object(self.vg, "_trabajos_vivos", return_value=1), \
                mock.patch.object(self.vg, "_descargas_activas", return_value=0), \
                mock.patch.object(self.vg, "_pruebas_pesadas_en_curso", return_value=False):
            self.assertEqual(self.vg.motivo_no_reposo({"modelos": [], "sueltos": []}), "trabajo_en_curso")
        with mock.patch.object(self.vg, "_trabajos_vivos", side_effect=OSError):
            self.assertEqual(self.vg.motivo_no_reposo({"modelos": [], "sueltos": []}), "sin_estado")

    def test_plazo_no_deja_un_segundo_worker(self):
        llamadas, liberar = [], threading.Event()
        self.addCleanup(liberar.set)

        def lento(*_args, **_kwargs):
            llamadas.append(1)
            liberar.wait(30)
            return None

        lento.__name__ = "calcular_salud_lento"
        est, cat, almacen, e = self._datos()
        with mock.patch.object(self.vg, "PLAZO_SALUD_S", 0.05), mock.patch.object(self.vg, "calcular_salud", lento):
            for _ in range(2):
                self.assertEqual(self._aplazada(est, cat, e, almacen), "plazo")
            self.assertEqual(len(llamadas), 1)
        self.assertFalse(os.path.exists(self._ruta_salud()))

    def test_comprobaciones_reflejan_hechos_y_critico_no_se_oculta(self):
        self._cache("ausente")
        est, cat, almacen, e = self._datos()
        almacen["troncal"] = {"estado": "sin_verificar"}
        almacen["inventario"]["almacenamientos"][0].update({"libre_bytes": 3, "total_bytes": 100})
        est["avisos"] = {"binario:modelo-1": {"texto": "falta /ruta/privada"}}
        datos = self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA)
        self.assertEqual(datos["estado"], "critico")
        codigos = {c["causa"]["codigo"] for c in datos["comprobaciones"] if c["causa"]}
        self.assertEqual(codigos, {"volumen_sin_verificar", "espacio_critico", "modelo_incompatible", "modelo_ausente"})
        texto = json.dumps(datos, ensure_ascii=False)
        for prohibido in ("/Users", "/Volumes", "/private", "~/", "/ruta/privada"):
            self.assertNotIn(prohibido, texto)

    def test_motores_no_ocultan_el_critico_de_otro(self):
        est, _cat, almacen, e = self._datos()
        cat = {"a-motor": {"propio": True}, "modelo-1": {"propio": True}}
        self._cache(modelos=[{"id": "a-motor", "estado": "al_dia", "instalado": {}},
                             {"id": "modelo-1", "estado": "al_dia", "instalado": {}}])
        est["avisos"] = {"caida:a-motor": {"texto": "cerrado"},
                         "colgado:modelo-1": {"texto": "no responde"}}
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        motor = next(c for c in datos["comprobaciones"] if c["categoria"] == "motores")
        self.assertEqual((motor["estado"], motor["causa"]["codigo"]), ("critico", "motor_colgado"))
        self.assertEqual(datos["estado"], "critico")

    def test_modelos_no_ocultan_el_ausente_de_otro(self):
        est, _cat, almacen, e = self._datos()
        cat = {"a-modelo": {}, "modelo-1": {}}
        self._cache(modelos=[{"id": "a-modelo", "estado": "desconocido", "instalado": {}},
                             {"id": "modelo-1", "estado": "ausente", "instalado": {}}])
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        modelo = next(c for c in datos["comprobaciones"] if c["categoria"] == "modelos")
        self.assertEqual((modelo["estado"], modelo["causa"]["codigo"]), ("critico", "modelo_ausente"))
        self.assertEqual(datos["estado"], "critico")

    def test_sin_almacenamiento_la_cobertura_baja(self):
        est, cat, _almacen, e = self._datos()
        datos = self.vg.calcular_salud(est, cat, e, None, False, ahora=AHORA, forzar=True)
        self.assertLess(datos["cobertura"], 1.0)
        estados = {c["categoria"]: c["estado"] for c in datos["comprobaciones"]}
        self.assertEqual((estados["almacenamiento"], estados["espacio"]), ("desconocido", "desconocido"))

    def test_no_altera_el_estado_existente_ni_escribe_sin_permiso(self):
        est, cat, almacen, e = self._datos()
        est["avisos"]["previo"] = {"texto": "no tocar"}
        copia = copy.deepcopy(est)
        self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        self.assertEqual(est, copia)
        self.assertFalse(os.path.exists(self._ruta_salud()))

    def test_reparables_apuntan_al_asistente(self):
        from gestor_modelos import asistente_reparacion
        self._cache("ausente")
        est, cat, almacen, e = self._datos()
        est["avisos"] = {"colgado:modelo-1": {"texto": "no responde"}}
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        for comprobacion in datos["comprobaciones"]:
            if comprobacion["reparable"]:
                self.assertIn(comprobacion["causa"]["codigo"], asistente_reparacion.DIAGNOSTICOS)
        modelo = next(c for c in datos["comprobaciones"] if c["categoria"] == "modelos")
        self.assertFalse(modelo["reparable"])
        est["avisos"] = {"binario:modelo-1": {"texto": "falta"}}
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        motor = next(c for c in datos["comprobaciones"] if c["categoria"] == "motores")
        self.assertEqual(motor["causa"]["codigo"], "modelo_incompatible")
        self.assertTrue(motor["reparable"])

    def test_modelo_ocioso_no_bloquea_la_revision(self):
        self._cache()
        est, cat, almacen, _e = self._datos()
        datos = self.vg.revisar_salud(est, cat, {"modelos": [{"activo": True, "trabajando": False}],
                                                 "sueltos": []}, almacen, True, ahora=AHORA)
        self.assertIsNotNone(datos)

    def test_sin_origen_no_es_correcto(self):
        self._cache("sin_origen", instalado=False)
        est, cat, almacen, e = self._datos()
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        modelo = next(c for c in datos["comprobaciones"] if c["categoria"] == "modelos")
        self.assertEqual(modelo["estado"], "desconocido")
        self.assertLess(datos["cobertura"], 1.0)

    def test_troncal_sin_respuesta_se_distingue(self):
        est, cat, almacen, e = self._datos()
        almacen["troncal"] = {"estado": "no_conectado", "motivo": "no responde"}
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        codigos = {c["causa"]["codigo"] for c in datos["comprobaciones"] if c["causa"]}
        self.assertIn("volumen_sin_respuesta", codigos)
        almacen["troncal"] = {"estado": "no_conectado", "motivo": None}
        datos = self.vg.calcular_salud(est, cat, e, almacen, True, ahora=AHORA, forzar=True)
        codigos = {c["causa"]["codigo"] for c in datos["comprobaciones"] if c["causa"]}
        self.assertIn("volumen_no_conectado", codigos)

    def test_revision_aplazada_no_penaliza_como_aviso(self):
        est, cat, e = self._datos()[0], self._datos()[1], self._datos()[3]
        datos = self.vg.calcular_salud(est, cat, e, None, False, ahora=AHORA, forzar=True)
        backend = next(c for c in datos["comprobaciones"] if c["categoria"] == "backend")
        self.assertEqual(backend["estado"], "desconocido")

    def test_reloj_atrasado_no_para_la_revision(self):
        self._cache()
        os.makedirs(self.dir, exist_ok=True)
        with open(self._ruta_salud(), "w", encoding="utf-8") as f:
            json.dump({"version_contrato": 1,
                       "proxima_comprobacion": self.vg._iso_salud(AHORA + 5 * 3600)}, f)
        est, cat, almacen, e = self._datos()
        datos = self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA)
        self.assertIsNotNone(datos)
        self.assertEqual(datos["capturado"], CAPTURADO)

    def test_fallo_de_escritura_no_tumba(self):
        self._cache()
        est, cat, almacen, e = self._datos()
        with mock.patch.object(self.vg, "_guardar_salud", side_effect=OSError("sin disco")):
            self.assertEqual(self._aplazada(est, cat, e, almacen), "sin_guardar")
        self.assertFalse(os.path.exists(self._ruta_salud()))

    def _aplazada(self, est, cat, e, almacen, **opciones) -> str:
        with self.assertRaises(self.vg.SaludAplazada) as error:
            self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA, **opciones)
        return error.exception.codigo

    def test_una_revision_pedida_con_trabajo_en_marcha_se_hace_en_la_primera_pasada_en_reposo(self):
        self._cache()
        est, cat, almacen, e = self._datos()
        self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA)
        self.vg.guardar_json(self.vg._peticion_salud(), {"pedida": AHORA})
        ocupado = {**e, "modelos": [{"trabajando": True}]}
        with self.assertRaises(self.vg.SaludAplazada) as error:
            self.vg.revisar_salud(est, cat, ocupado, almacen, True, ahora=AHORA + 60)
        self.assertEqual(error.exception.codigo, "modelo_trabajando")
        # En reposo no espera a los 15 minutos, y atendida la petición se vuelve al intervalo.
        self.assertEqual(self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA + 120)["capturado"],
                         "2027-01-15T08:02:00Z")
        self.assertIsNone(self.vg.revisar_salud(est, cat, e, almacen, True, ahora=AHORA + 180))

    def _ahora(self, *, estado, candado=None):
        """`salud_ahora` con la máquina inyectada: devuelve su respuesta y los servicios que miró."""
        import harness_mantenimiento
        _est, cat, almacen, _e = self._datos()
        self._cache()
        vistos = []
        with mock.patch.multiple(self.vg, ESTADO=os.path.join(self.dir, "vigilante.json"), ESPERA_SALUD_S=0.0,
                                 pasada_servicios=lambda est, _cat: vistos.append(sorted(est)),
                                 revisar_almacenamiento=lambda _cat: almacen), \
                mock.patch.multiple(self.vg.mc, catalogo=lambda: cat, estado=lambda: estado), \
                mock.patch.object(self.vg.rutas, "volumen_caido", return_value=None), \
                mock.patch.object(harness_mantenimiento, "candado",
                                  lambda _n: contextlib.nullcontext(candado is None or None)):
            return self.vg.salud_ahora(), vistos

    def test_comprobar_ahora_vuelve_a_mirar_los_servicios_y_deja_una_fecha_nueva(self):
        self.vg._guardar_salud({"version_contrato": 1, "capturado": CAPTURADO,
                                "proxima_comprobacion": self.vg._iso_salud(time.time() + 600)})
        antes = self.vg._iso_salud(time.time())
        respuesta, vistos = self._ahora(estado={"modelos": [], "sueltos": []})
        self.assertEqual((respuesta, len(vistos)), ({"adelantada": True}, 1))
        self.assertGreaterEqual(self._leer()["capturado"], antes)
        self.assertFalse(os.path.exists(self.vg._peticion_salud()))

    def test_comprobar_ahora_con_un_modelo_trabajando_no_molesta_y_queda_pedida(self):
        respuesta, vistos = self._ahora(estado={"modelos": [{"trabajando": True}], "sueltos": []})
        self.assertEqual((respuesta, vistos), ({"adelantada": False, "codigo": "modelo_trabajando"}, []))
        self.assertTrue(os.path.exists(self.vg._peticion_salud()))
        self.assertFalse(os.path.exists(self._ruta_salud()))

    def test_comprobar_ahora_durante_una_pasada_queda_pedida(self):
        respuesta, _ = self._ahora(estado={"modelos": [], "sueltos": []}, candado="ocupado")
        self.assertEqual(respuesta, {"adelantada": False, "codigo": "pasada_en_curso"})
        self.assertTrue(os.path.exists(self.vg._peticion_salud()))

    def test_comprobar_ahora_sin_el_disco_del_estado_dice_la_causa_y_no_escribe(self):
        with mock.patch.object(self.vg.rutas, "volumen_caido", return_value="Datos no está conectado."):
            self.assertEqual(self.vg.salud_ahora(),
                             {"adelantada": False, "codigo": "volumen", "causa": "Datos no está conectado."})
        self.assertEqual(os.listdir(self.dir), [])

    def test_replace_fallido_no_deja_temporal(self):
        def falla(*_args, **_kwargs):
            raise OSError("sin disco")
        with mock.patch.object(self.vg.os, "replace", side_effect=falla):
            with self.assertRaises(OSError):
                self.vg._guardar_salud({"n": 1})
        self.assertEqual([n for n in os.listdir(self.dir) if n.startswith("salud.json")], [])

    def test_temporal_unico_y_0600_en_el_reemplazo(self):
        nombres, modos = [], []
        abrir, reemplazar = os.open, os.replace

        def espia_abrir(ruta, flags, mode=0o777, *args, **kwargs):
            nombres.append(ruta)
            return abrir(ruta, flags, mode, *args, **kwargs)

        def espia_reemplazar(origen, destino):
            modos.append(stat.S_IMODE(os.stat(origen).st_mode))
            return reemplazar(origen, destino)

        with mock.patch.object(self.vg.os, "open", side_effect=espia_abrir), \
                mock.patch.object(self.vg.os, "replace", side_effect=espia_reemplazar):
            self.vg._guardar_salud({"n": 1})
            self.vg._guardar_salud({"n": 2})
        self.assertEqual(len(nombres), 2)
        self.assertNotEqual(nombres[0], nombres[1])
        self.assertEqual(modos, [0o600, 0o600])


if __name__ == "__main__":
    unittest.main()
# fmt: on
