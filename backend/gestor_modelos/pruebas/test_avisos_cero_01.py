"""Reparar antes de avisar, retirada automática de avisos y cero avisos visibles.

Cada prueba
comprueba los efectos observables de la regla que cubre —estado del vigilante, catálogo, historial, cola
de descargas, enlaces `actual`— a través de la interfaz pública de los módulos (vigilar,
reparar_o_avisar_binario, revisar_avisos, modelos_perdidos, avisos.clasificar/importar,
contexto_admitido/ejecutar_caso, qwegn-actualizar), nunca por almacenamiento interno. Todo corre bajo
HOME aislado y directorios de estado sandbox; los montajes /Volumes nunca se crean ni se montan: el
ausente es el de la guarda de volumen y el «vivo» se simula con la tabla de montajes; la configuración
de almacenamientos se controla por su variable documentada; y las descargas se encolan sin bajar nada.
"""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import shutil
import sys
import tempfile
import time
import types
import unittest
import importlib.util
from importlib.machinery import SourceFileLoader
from unittest import mock

from gestor_modelos import rutas

LIB = os.environ.get("GESTOR_LIB") or os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

PRUEBAS = os.environ.get("GESTOR_PRUEBA")
if not PRUEBAS or not os.path.isdir(PRUEBAS) or not rutas.aislado():
    raise SystemExit("test_avisos_cero_01 exige GESTOR_PRUEBA aislado (runner de la suite)")

from gestor_modelos import almacenamiento_config  # noqa: E402
from gestor_modelos import averias_motor  # noqa: E402
from gestor_modelos import avisos as ciclo_avisos  # noqa: E402
from gestor_modelos import comparativa_motores as cm  # noqa: E402
from gestor_modelos import descargas  # noqa: E402
from gestor_modelos import motores_prueba  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

# Montaje que ya no existe: nunca se crea ni se monta. Las rutas bajo él están muertas.
VOLUMEN_MUERTO = f"/Volumes/BRIDA-PRUEBA-MUERTA-{os.getpid()}"

# Montaje que se simula con la tabla de montajes (nunca se crea ni se monta): sus rutas son «vivas» para
# la guarda de volumen, y sus archivos faltantes se confirman en pasadas seguidas antes de actuar.
VOLUMEN_VIVO = f"/Volumes/BRIDA-PRUEBA-VIVO-{os.getpid()}"


def _cargar_vigilante():
    """Carga el vigilante del borrador (o el que indique GESTOR_VIGILANTE), no el instalado."""
    ruta = os.environ.get("GESTOR_VIGILANTE") or os.path.join(LIB, "bin", "modelos-vigilante")
    _cargador = SourceFileLoader("modelos_vigilante_cero01", ruta)
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("modelos_vigilante_cero01", _cargador))
    _cargador.exec_module(modulo)
    return modulo


def _binario_falso(directorio: str, nombre: str, version: str = "1.2.3", codigo: int = 0) -> str:
    """Binario de prueba: `--version` responde con `version` y sale con `codigo`."""
    os.makedirs(directorio, exist_ok=True)
    ruta = os.path.join(directorio, nombre)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nif [ "$1" = "--version" ]; then echo %s; fi\nexit %d\n' % (version, codigo))
    os.chmod(ruta, 0o755)
    return ruta


def _runtime(home: str, motor: str, versiones: list[tuple[str, int]], relativo: str,
             actual: str | None = None, enfriar: bool = True) -> str:
    """Árbol de runtime de prueba: `<home>/AI/runtimes/<motor>/<versión>/<relativo>`.

    `enfriar` deja la raíz con mtime antiguo: una raíz recién tocada parece una actualización en curso
    (`actualizacion_en_curso`) y el vigilante esperaría la siguiente pasada."""
    raiz = os.path.join(home, "AI", "runtimes", motor)
    os.makedirs(raiz, exist_ok=True)   # la raíz existe aunque no haya versiones instaladas
    for version, codigo in versiones:
        _binario_falso(os.path.join(raiz, version), relativo, version, codigo)
    if actual is not None:
        enlace = os.path.join(raiz, "actual")
        if os.path.lexists(enlace):
            os.unlink(enlace)
        os.symlink(actual, enlace)
    if enfriar:
        viejo = time.time() - 1000
        os.utime(raiz, (viejo, viejo))
    return raiz


def _leer(ruta: str):
    """Lee un JSON sin dejar el fichero abierto (la suite avisa de los ficheros sin cerrar)."""
    with open(ruta, encoding="utf-8") as f:
        return json.load(f)


class BaseCero01(unittest.TestCase):
    """HOME aislado con el CLI del borrador + estado sandbox por prueba."""

    @classmethod
    def setUpClass(cls):
        cls.home = tempfile.mkdtemp(prefix="home-cero01-", dir=PRUEBAS)
        cls.addClassCleanup(shutil.rmtree, cls.home, True)
        previo = os.environ.get("HOME")
        os.environ["HOME"] = cls.home
        try:
            cls.vg = _cargar_vigilante()
        finally:
            if previo is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = previo

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="cero01-", dir=PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.home = tempfile.mkdtemp(prefix="home-cero01-", dir=PRUEBAS)
        self.addCleanup(shutil.rmtree, self.home, True)
        self.runtimes = os.path.join(self.home, "AI", "runtimes")
        for parche in (
            mock.patch.object(self.vg, "DIR", self.dir),
            mock.patch.object(self.vg, "ESTADO", os.path.join(self.dir, "vigilante.json")),
            mock.patch.object(self.vg, "VERSIONES", os.path.join(self.dir, "versiones.json")),
            mock.patch.object(self.vg, "DETECTADOS", os.path.join(self.dir, "detectados.json")),
            mock.patch.object(self.vg, "LOG", os.path.join(self.dir, "vigilante.log")),
            mock.patch.object(self.vg, "LOCK_HARNESS", os.path.join(self.home, "locks")),
            mock.patch.object(self.vg.rutas, "RUNTIMES", self.runtimes),
            mock.patch.object(self.vg.rutas, "RUNTIMES_DEDICADOS", self.runtimes),
            mock.patch.object(self.vg.rutas, "NVME", os.path.join(self.dir, "__nvme__", "AI")),
            mock.patch.object(self.vg, "HUB", os.path.join(self.dir, "__nvme__", "AI", "huggingface", "hub")),
            mock.patch.object(self.vg, "notificar"),
            mock.patch.object(self.vg, "log"),
            mock.patch.object(self.vg, "quieto_s", return_value=0.0),
            mock.patch.object(self.vg.mc, "nombre_dicho", side_effect=lambda ident: ident),
            mock.patch.object(self.vg.mc, "servidores", return_value=[]),
            mock.patch.object(self.vg.mc, "estado",
                              return_value={"modelos": [], "sueltos": [], "wired_gib": 0}),
            mock.patch.object(self.vg.mc, "catalogo", return_value={}),
            # La cola de descargas es un estado compartido del proceso: se aísla por prueba para que
            # encolar/cola de un test no se derramen sobre el siguiente.
            mock.patch.object(descargas, "COLA", os.path.join(self.dir, "descargas.json")),
            mock.patch.object(descargas, "ESCRITURA", os.path.join(self.dir, "descargas.lock")),
            mock.patch.object(descargas, "REGISTRO", os.path.join(self.dir, "descargas.log")),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def est(self) -> dict:
        ruta = self.vg.ESTADO
        if not os.path.isfile(ruta):
            return {}
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)


class TestEscaleraBinario(BaseCero01):
    """Reparar antes de avisar: reenlazar `actual`, derivar rutas muertas, reinstalar por `motor instalar`,
    avisar al final."""

    def test_reenlaza_a_la_mas_reciente_que_pasa_humo_y_retira_el_aviso(self):
        raiz = _runtime(self.home, "mlx-serve", [("26.11.4", 0), ("26.12.2", 0)], "mlx-serve")
        spec = {"motor": "mlx-serve", "binario": f"{raiz}/actual/mlx-serve"}
        est = {"avisos": {"binario:qwen05b": {"texto": "viejo"}}}
        self.vg.reparar_o_avisar_binario(est, "qwen05b", spec)
        self.assertEqual(os.readlink(os.path.join(raiz, "actual")), "26.12.2")
        self.assertEqual(est["avisos"], {})   # reparado: no queda aviso
        self.assertFalse(os.path.lexists(os.path.join(raiz, ".actual.tmp")))

    def test_si_la_mas_reciente_falla_el_humo_reenlaza_a_la_anterior(self):
        raiz = _runtime(self.home, "llamacpp", [("b9", 0), ("b10", 1)], "llama-server", actual="b10")
        spec = {"motor": "llamacpp", "binario": f"{raiz}/actual/llama-server"}
        self.vg.reparar_o_avisar_binario({}, "ternary-bonsai", spec)
        self.assertEqual(os.readlink(os.path.join(raiz, "actual")), "b9")
        self.assertEqual(os.readlink(os.path.join(raiz, "anterior")), "b10")   # la vuelta atrás queda

    def test_actualizacion_en_curso_no_avisa_y_no_reenlaza(self):
        raiz = _runtime(self.home, "llamacpp", [("b9", 0)], "llama-server", enfriar=False)
        est = {"avisos": {}}
        self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                         {"motor": "llamacpp", "binario": f"{raiz}/actual/llama-server"})
        self.assertEqual(est["avisos"], {})
        self.assertFalse(os.path.lexists(os.path.join(raiz, "actual")))

    def test_candado_tomado_es_actualizacion_en_curso(self):
        raiz = _runtime(self.home, "llamacpp", [("b9", 0)], "llama-server")
        ruta = rutas.estado("actualizaciones-elementos.lock")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "a").close()
        fd = os.open(ruta, os.O_RDONLY)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            est = {"avisos": {}}
            self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                             {"motor": "llamacpp", "binario": f"{raiz}/actual/llama-server"})
            self.assertEqual(est["avisos"], {})
            self.assertFalse(os.path.lexists(os.path.join(raiz, "actual")))
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_candado_ausente_no_se_crea(self):
        ruta = os.path.join(self.home, "locks", "no-existe.lock")
        self.assertFalse(self.vg._candado_tomado(ruta))
        self.assertFalse(os.path.exists(ruta))   # sondeo sin bloquear: nunca crea el fichero

    def test_ruta_muerta_se_deriva_reparar_rutas_y_retira_el_aviso(self):
        est = {"avisos": {"binario:ternary-bonsai": {"texto": "x"}}}
        self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                         {"motor": "llamacpp",
                                          "binario": f"{VOLUMEN_MUERTO}/AI/runtimes/llamacpp-prism/llama-server"})
        self.assertEqual(est["avisos"], {})   # lo debe `reparar-rutas`: su aviso lleva causa y acción
        self.assertTrue(any("reparar-rutas" in str(c) for c in self.vg.log.call_args_list))

    def test_ruta_muerta_sin_reparar_rutas_avisa_con_causa_y_accion(self):
        with mock.patch.object(self.vg, "_derivar_reparar_rutas", return_value=False):   # la operación no existe: cae la rama de aviso
            est = {"avisos": {}}
            self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                             {"motor": "llamacpp",
                                              "binario": f"{VOLUMEN_MUERTO}/AI/runtimes/llamacpp-prism/llama-server"})
        aviso = est["avisos"]["binario:ternary-bonsai"]
        self.assertEqual(aviso["accion"], "arreglar:modelo_incompatible:ternary-bonsai")   # la acción de un clic del Asistente
        self.assertIn("volumen que ya no existe", aviso["texto"])

    def test_binario_en_volumen_desmontado_no_se_deriva_ni_se_retira_el_aviso(self):
        """Un binario de un volumen declarado que no está montado lo lleva la rama de volumen
        ausente: no se deriva a reparar-rutas y el aviso no se retira."""
        config = {"version": 1, "troncal": {"uuid": "red:smbfs://localhost/vivo",
                                            "ruta": VOLUMEN_VIVO, "nombre": os.path.basename(VOLUMEN_VIVO)}}
        with open(os.path.join(self.dir, "almacenamiento.json"), "w", encoding="utf-8") as f:
            json.dump(config, f, ensure_ascii=False)
        est = {"avisos": {"binario:ternary-bonsai": {"texto": "x"}}}
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(self.dir, "almacenamiento.json")}), \
                mock.patch.object(self.vg, "_volumen_montado", return_value=False), \
                mock.patch.object(self.vg, "_derivar_reparar_rutas") as derivar:
            self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                             {"motor": "llamacpp",
                                              "binario": f"{VOLUMEN_VIVO}/AI/runtimes/llamacpp-prism/llama-server"})
        derivar.assert_not_called()
        self.assertEqual(est["avisos"], {"binario:ternary-bonsai": {"texto": "x"}})   # el aviso se conserva

    def test_sin_version_lanza_b9_y_no_avisa(self):
        raiz = _runtime(self.home, "qwegn", [], "qwg")
        lanzados: list[str] = []
        spec = {"motor": "qwegn", "binario": f"{raiz}/actual/qwg"}
        est = {"avisos": {}}
        self.vg.reparar_o_avisar_binario(est, "sensenova", spec, lanzar_b9=lambda m: lanzados.append(m))
        self.assertEqual(lanzados, ["qwegn"])
        self.assertEqual(est["avisos"], {})   # Brida lo está reparando: no se pide nada
        registro = est["reinstalaciones"]["qwegn"]
        self.assertEqual(registro["intentos"], 1)   # intentos y fecha por motor
        self.assertAlmostEqual(registro["fecha"], time.time(), delta=5)
        self.vg.reparar_o_avisar_binario(est, "sensenova", spec, lanzar_b9=lambda m: lanzados.append(m))
        self.assertEqual(lanzados, ["qwegn"])   # nunca dos veces en una hora

    def test_lanzado_y_ventana_pasada_sin_version_se_avisa(self):
        """Tras un intento y pasada la ventana, si sigue sin versión, `motor instalar` no
        lo reinstaló."""
        raiz = _runtime(self.home, "qwegn", [], "qwg")
        lanzados: list[str] = []
        spec = {"motor": "qwegn", "binario": f"{raiz}/actual/qwg"}
        est = {"avisos": {}}
        self.vg.reparar_o_avisar_binario(est, "sensenova", spec, lanzar_b9=lambda m: lanzados.append(m))
        self.assertEqual(lanzados, ["qwegn"])
        self.assertEqual(est["avisos"], {})   # Brida lo está reparando
        est["reinstalaciones"]["qwegn"]["fecha"] = time.time() - self.vg.REINTENTO_B9_S - 1   # la ventana pasó
        self.vg.reparar_o_avisar_binario(est, "sensenova", spec, lanzar_b9=lambda m: lanzados.append(m))
        self.assertEqual(lanzados, ["qwegn"])   # el aviso es la última salida: no se lanza otra vez
        aviso = est["avisos"]["binario:sensenova"]
        self.assertIn("no he podido reinstalar qwegn", aviso["texto"])
        self.assertEqual(aviso["accion"], "arreglar:modelo_incompatible:sensenova")   # la acción de reintentar

    def test_relink_es_atomico_y_actual_nunca_queda_ausente(self):
        """`actual` se reemplaza de forma atómica; nunca queda ausente ni se borra sin reemplazo."""
        raiz = _runtime(self.home, "llamacpp", [("b9", 0), ("b10", 0)], "llama-server", actual="b9")
        actual = os.path.join(raiz, "actual")
        tmp = os.path.join(raiz, ".actual.tmp")
        replace_llamadas: list[tuple[str, str]] = []
        unlink_llamadas: list[str] = []
        real_replace, real_unlink = os.replace, os.unlink

        def espiar_replace(src, dst, *args, **kwargs):
            if os.fspath(dst) == actual:
                self.assertTrue(os.path.islink(actual) and os.readlink(actual) == "b9")
            replace_llamadas.append((os.fspath(src), os.fspath(dst)))
            return real_replace(src, dst, *args, **kwargs)

        def espiar_unlink(ruta, *args, **kwargs):
            unlink_llamadas.append(os.fspath(ruta))
            return real_unlink(ruta, *args, **kwargs)

        with mock.patch.object(os, "replace", espiar_replace), mock.patch.object(os, "unlink", espiar_unlink):
            self.vg._relink(raiz, "b10")
        self.assertIn((tmp, actual), replace_llamadas)   # el reemplazo atómico ocurrió
        self.assertNotIn(actual, unlink_llamadas)        # `actual` nunca se borra sin ser reemplazado
        self.assertEqual(os.readlink(actual), "b10")
        self.assertEqual(os.readlink(os.path.join(raiz, "anterior")), "b9")

    def test_falla_avisa_con_causa_y_accion(self):
        raiz = _runtime(self.home, "qwegn", [], "qwg")

        def falla(motor):
            raise RuntimeError("no hay propuesta de instalación")

        est = {"avisos": {}}
        for reinstalable, accion in ((True, "arreglar:dependencia_faltante:qwegn"),
                                     (False, "arreglar:modelo_incompatible:sensenova")):
            with self.subTest(accion), mock.patch.object(averias_motor, "reinstalable", return_value=reinstalable):
                self.vg.reparar_o_avisar_binario(est, "sensenova",
                                                 {"motor": "qwegn", "binario": f"{raiz}/actual/qwg"}, lanzar_b9=falla)
                aviso = est["avisos"]["binario:sensenova"]
                self.assertIn("Brida no pudo reinstalarlo", aviso["texto"])
                self.assertEqual(aviso["accion"], accion)

    def test_el_clic_del_aviso_apunta_al_identificador_del_diagnostico(self):
        from gestor_modelos import asistente_reparacion as ar
        est = {"avisos": {}}
        with mock.patch.object(averias_motor, "reinstalable", return_value=False):
            self.vg._avisar_falta(est, "org/mi modelo", {"motor": "propio"}, "no está")
        instancia = ar._instancia("modelo_incompatible", "org/mi modelo", {}, {})
        self.assertEqual(est["avisos"]["binario:org/mi modelo"]["accion"], f"arreglar:{instancia['id']}")
        self.assertEqual(instancia["aviso"]["accion"], f"arreglar:{instancia['id']}")

    def test_la_caida_lleva_el_clic_de_su_causa_si_se_conoce(self):
        from gestor_modelos import asistente_reparacion
        for causa, esperada in (("arreglar:puerto_ocupado:m", "arreglar:puerto_ocupado:m"), (None, None),
                                ("arreglar:motor_caido:m", None)):   # reiniciarlo ya lo intentó el vigilante
            with self.subTest(causa), mock.patch.object(asistente_reparacion, "accion_de_modelo", return_value=causa):
                self.assertEqual(self.vg.accion_de_caida("m"), esperada)
        with mock.patch.object(asistente_reparacion, "accion_de_modelo", side_effect=OSError("x")):
            self.assertIsNone(self.vg.accion_de_caida("m"))

    def test_versiones_existentes_ninguna_pasa_el_humo_avisa(self):
        raiz = _runtime(self.home, "llamacpp", [("b9", 1)], "llama-server")
        lanzados: list[str] = []
        est = {"avisos": {}}
        self.vg.reparar_o_avisar_binario(est, "ternary-bonsai",
                                         {"motor": "llamacpp", "binario": f"{raiz}/actual/llama-server"},
                                         lanzar_b9=lambda m: lanzados.append(m))
        aviso = est["avisos"]["binario:ternary-bonsai"]
        self.assertIn("ninguna versión instalada pasa la prueba de humo", aviso["texto"])
        self.assertEqual(lanzados, [])   # hay versiones: `motor instalar` no toca

    def test_motor_sin_registro_deriva_la_raiz_del_binario(self):
        raiz = _runtime(self.home, "motor-inexistente", [("v1", 0)], "motor-inexistente")
        self.vg.reparar_o_avisar_binario({}, "m",
                                          {"motor": "motor-inexistente", "binario": f"{raiz}/actual/motor-inexistente"})
        self.assertEqual(os.readlink(os.path.join(raiz, "actual")), "v1")

    def test_prueba_humo_es_un_arranque_en_seco(self):
        ok = _binario_falso(self.dir, "llama-server", "8.2.0", 0)
        estado, detalle = self.vg.prueba_humo("llamacpp", ok)
        self.assertEqual(estado, "ok")
        self.assertIn("8.2.0", detalle)
        roto = _binario_falso(self.dir, "llama-server-roto", "8.2.0", 1)
        self.assertEqual(self.vg.prueba_humo("llamacpp", roto)[0], "fallo")


class TestRetiradaAvisos(BaseCero01):
    """Ningún aviso sobrevive a su causa: cada pasada recomprueba los activos y retira los resueltos."""

    def test_caduca_retirado(self):
        est = {"avisos": {"comparativa:aplazada:x:1": {"texto": "t", "caduca": time.time() - 10}}}
        self.vg.revisar_avisos(est, {})
        self.assertEqual(est["avisos"], {})

    def test_modelo_fuera_del_catalogo_retirado(self):
        est = {"avisos": {"binario:fuera": {"texto": "t"}, "caida:fuera": {"texto": "t"},
                          "colgado:fuera": {"texto": "t"}, "binario:vivo": {"texto": "t"}}}
        self.vg.revisar_avisos(est, {"vivo": {}})
        self.assertEqual(est["avisos"], {"binario:vivo": {"texto": "t"}})   # el sujeto vivo se conserva

    def test_ajuste_automatico_viejo_va_al_historial(self):
        est = {"avisos": {"comparativa:revertido:qwen05b:1": {"texto": "vuelta a omlx con 32K", "desde": 100}}}
        self.vg.revisar_avisos(est, {})
        self.assertEqual(est["avisos"], {})
        historial = est.get("historial_avisos") or []
        self.assertEqual(len(historial), 1)
        self.assertEqual(historial[0]["severidad"], "info")
        self.assertIn("vuelta a omlx con 32K", historial[0]["texto"])

    def test_depurar_guardados_limpia_el_estado_en_disco(self):
        from gestor_modelos import guardia_agentes
        ruta = rutas.estado("vigilante.json")
        catalogo = os.path.expanduser("~/.minimax/modelos-locales.json")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        os.makedirs(os.path.dirname(catalogo), exist_ok=True)
        previos = {r: open(r, encoding="utf-8").read() if os.path.exists(r) else None for r in (ruta, catalogo)}

        def escribir(destino, datos):
            with open(destino, "w", encoding="utf-8") as archivo:
                archivo.write(datos)

        def restaurar():
            for destino, texto in previos.items():
                if texto is not None:
                    escribir(destino, texto)
                elif os.path.exists(destino):
                    os.remove(destino)

        self.addCleanup(restaurar)
        avisos = {"binario:fuera": {"texto": "t"}, "binario:vivo": {"texto": "t"}, "agentes": {"texto": "env"},
                  "comparativa:revertido:fuera:1": {"texto": "vuelta", "desde": 1}}
        escribir(ruta, json.dumps({"avisos": avisos, "ultima": 5}))
        escribir(catalogo, "roto")
        self.assertEqual(ciclo_avisos.depurar_guardados(), [])   # sin catálogo no se retira nada
        escribir(catalogo, json.dumps({"modelos": {"vivo": {}}}))
        with mock.patch.object(guardia_agentes, "revisar", return_value=[{"label": "x"}]):
            self.assertEqual({r["clave"] for r in ciclo_avisos.depurar_guardados()},
                             {"binario:fuera", "comparativa:revertido:fuera:1"})
        with mock.patch.object(guardia_agentes, "revisar", return_value=[]):
            self.assertEqual([r["clave"] for r in ciclo_avisos.depurar_guardados()], ["agentes"])
        with open(ruta, encoding="utf-8") as archivo:
            est = json.load(archivo)
        self.assertEqual((set(est["avisos"]), est["ultima"]), ({"binario:vivo"}, 5))
        self.assertEqual(len(est["historial_avisos"]), 1)

    def test_avisos_que_piden_algo_se_conservan(self):
        est = {"avisos": {"volumen-prueba": {"texto": "troncal"}, "agentes": {"texto": "agentes"},
                          "caida:x": {"texto": "c"}}}
        self.vg.revisar_avisos(est, {"x": {}})
        self.assertEqual(set(est["avisos"]), {"volumen-prueba", "agentes", "caida:x"})


class TestAjustesAutomaticos(BaseCero01):
    """Los ajustes automáticos que ya ocurrieron son resultados, no avisos: van al Historial."""

    def test_revertido_cambio_e_inestable_son_info(self):
        for clave in ("comparativa:revertido:x:1", "comparativa:cambio:x:1", "comparativa:inestable:x:1"):
            self.assertEqual(ciclo_avisos.clasificar(clave, {"texto": "t"})["severidad"], "info")

    def test_importar_ajuste_va_al_historial_y_no_queda_en_avisos(self):
        est = {"avisos": {}}
        ciclo_avisos.importar(est, "comparativa:revertido:qwen05b:1",
                              {"texto": "qwen2.5-0.5b-instruct-4bit: vuelta a omlx con 32K"})
        self.assertEqual(est["avisos"], {})
        self.assertEqual(est["historial_avisos"][0]["severidad"], "info")
        self.assertIn("vuelta a omlx con 32K", est["historial_avisos"][0]["texto"])

    def test_aplazada_sigue_aviso_con_caduca(self):
        normalizado = ciclo_avisos.clasificar("comparativa:aplazada:x:1", {"texto": "t", "desde": 100})
        self.assertEqual(normalizado["severidad"], "aviso")
        self.assertEqual(normalizado["caduca"], 100 + ciclo_avisos.CADUCIDAD_APLAZADO)

    def test_programada_resultado_sesion_sigue_info(self):
        for clave in ("comparativa:programada:x", "comparativa:resultado:x", "pruebas_pesadas:sesion:x"):
            self.assertEqual(ciclo_avisos.clasificar(clave, {"texto": "t"})["severidad"], "info")

    def test_aviso_con_accion_conserva_su_accion(self):
        normalizado = ciclo_avisos.clasificar("binario:x", {"texto": "t", "accion": "arreglar:x"})
        self.assertEqual(normalizado["severidad"], "aviso")
        self.assertEqual(normalizado["accion"], "arreglar:x")


class TestPlanificador(BaseCero01):
    """El planificador no propone un contexto que no se admite: sin cambio, sin vuelta atrás, sin aviso."""

    def setUp(self):
        super().setUp()
        for nombre, ruta in (("COLA", os.path.join(self.dir, "cm-cola.json")),
                             ("AUDIT", os.path.join(self.dir, "cm-audit.jsonl")),
                             ("LOG", os.path.join(self.dir, "cm.log"))):
            parche = mock.patch.object(cm, nombre, ruta)
            parche.start()
            self.addCleanup(parche.stop)

    def test_contexto_admitido_recorta_al_mayor_que_cabe(self):
        prever = lambda entrada: {"estado": "ok", "evaluaciones": [
            {"contexto": 16384, "veredicto": "no_cabe", "supera_maximo": True},
            {"contexto": 4096, "veredicto": "cabe"}]}
        self.assertEqual(cm.contexto_admitido("qwen05b", {"contexto_max": 32768}, "omlx", 16384,
                                              prever_fn=prever), 4096)

    def test_contexto_admitido_none_si_ninguno_cabe(self):
        prever = lambda entrada: {"estado": "ok", "evaluaciones": [{"contexto": 16384, "veredicto": "no_cabe"}]}
        self.assertIsNone(cm.contexto_admitido("qwen05b", {"contexto_max": 32768}, "omlx", 16384,
                                               prever_fn=prever))

    def test_contexto_admitido_none_si_la_guardia_no_responde(self):
        # Falla cerrada: sin veredicto no se propone cambio (ni se revierte ni se avisa).
        self.assertIsNone(cm.contexto_admitido("qwen05b", {"contexto_max": 32768}, "omlx", 16384,
                                               prever_fn=lambda e: {"estado": "error"}))

    def test_contexto_admitido_none_sin_ficha(self):
        self.assertIsNone(cm.contexto_admitido("qwen05b", {}, "omlx", 16384,
                                               prever_fn=lambda e: {"estado": "ok", "evaluaciones": []}))

    def _mediciones(self):
        def medir(ident, spec, motor, **kw):
            prefill = 2000 if motor == "omlx" else 100
            decode = 120 if motor == "omlx" else 8
            return {"motor": motor, "estado": "medido", "estable": True, "motivo": "",
                    "celdas": {
                        "prefill@4096": {"prefill_tok_s": prefill * 4, "disponible_gib": 80, "contexto": 4096},
                        "decode@4096": {"decode_tok_s": decode * 4, "disponible_gib": 80, "contexto": 4096},
                        "prefill@16384": {"prefill_tok_s": prefill, "disponible_gib": 80, "contexto": 16384},
                        "decode@16384": {"decode_tok_s": decode, "disponible_gib": 80, "contexto": 16384}},
                    "memoria": {"por_contexto": {}}, "vision": {}}
        return medir

    def _caso(self):
        # Sin un programa identificado, lo medido no cuenta como prueba y el planificador no cambia de motor.
        identidad = mock.patch.object(cm.evidencia_motores, "identidad", return_value={"binario": "b", "modelo": "m"})
        identidad.start()
        self.addCleanup(identidad.stop)
        catalog = {"inkling-2-mini": {"motor": "mtplx", "motor_elegido": "mtplx", "contexto": 32768,
                                      "contexto_max": 32768, "motores": {"mtplx": {}, "omlx": {}}}}
        caso = {"clave": "comparativa:inkling-2-mini", "modelo": "inkling-2-mini",
                "motores": ["mtplx", "omlx"], "limite_s": 3600}
        return catalog, caso

    def test_ejecutar_caso_no_aplica_si_el_contexto_no_se_admite(self):
        catalog, caso = self._caso()
        aplicados: list = []
        resultado = cm.ejecutar_caso(caso, catalog=catalog, medir_fn=self._mediciones(),
                                     aplicar_fn=lambda i, m, c, a: aplicados.append((i, m, c)) or {"estado": "aplicado"},
                                     chats_fn=lambda: [], contexto_fn=lambda i, s, m, p: None,
                                     avisar_fn=lambda c, t: None)
        self.assertEqual(aplicados, [])   # el motor queda como estaba: nada que revertir
        self.assertIn("no se admite en este Mac", resultado["resumen"])
        self.assertIsNone(resultado["metricas"]["contexto_admitido"])

    def test_ejecutar_caso_aplica_si_el_contexto_se_admite(self):
        catalog, caso = self._caso()
        aplicados: list = []
        resultado = cm.ejecutar_caso(caso, catalog=catalog, medir_fn=self._mediciones(),
                                     aplicar_fn=lambda i, m, c, a: aplicados.append((i, m, c, a["motor"])) or {"estado": "aplicado"},
                                     chats_fn=lambda: [], contexto_fn=lambda i, s, m, p: 16384,
                                     avisar_fn=lambda c, t: None)
        self.assertEqual(aplicados, [("inkling-2-mini", "omlx", 16384, "mtplx")])
        self.assertEqual(resultado["metricas"]["aplicacion"]["estado"], "aplicado")


class TestQwegn(BaseCero01):
    """qwegn-actualizar: retención en toda salida, enlace de la versión que al menos arranca en seco y
    su prueba pendiente completada en la pasada siguiente (veta y vuelta atrás si falla)."""

    def setUp(self):
        super().setUp()
        # `harness_mantenimiento` no está en backend/ (es un paquete externo): se inyecta un doble para
        # cargar `qwegn-actualizar`; su `candado` solo se usa en `__main__`, pero tiene que existir.
        @contextlib.contextmanager
        def _candado(_nombre):
            yield True
        fake = types.SimpleNamespace(candado=_candado, edad_actualizaciones_h=lambda: 24)
        with mock.patch.dict(sys.modules, {"harness_mantenimiento": fake}):
            _cargador = SourceFileLoader(
                "qwegn_actualizar_cero01", os.path.join(LIB, "bin", "qwegn-actualizar"))
            self.qw = importlib.util.module_from_spec(
                importlib.util.spec_from_loader("qwegn_actualizar_cero01", _cargador))
            _cargador.exec_module(self.qw)
        self.raiz = os.path.join(self.home, "AI", "runtimes", "qwegn")
        os.makedirs(self.raiz, exist_ok=True)
        for parche in (
            mock.patch.object(self.qw, "RAIZ", self.raiz),
            mock.patch.object(self.qw, "VETOS", os.path.join(self.raiz, ".vetadas.json")),
            mock.patch.object(self.qw, "PENDIENTE", os.path.join(self.raiz, ".prueba-pendiente.json")),
            mock.patch.object(self.qw, "LOG", os.path.join(self.dir, "qwegn.log")),
            mock.patch.object(self.qw, "modelos_con_motor", lambda _motor: [("m", {})]),
            mock.patch.object(motores_prueba, "ESTADO", os.path.join(self.dir, "estado.json")),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def _version(self, version: str) -> None:
        _binario_falso(os.path.join(self.raiz, version), "qwg", version, 0)
        with open(os.path.join(self.raiz, version, "ORIGEN.txt"), "w", encoding="utf-8") as f:   # la puso Brida
            f.write(f"Qwegn {version} compilado desde el código fuente (commit {'a' * 40}) el 2026-12-01 con prueba.\n")

    def test_limpieza_conserva_actual_y_anterior(self):
        for v in ("0.48.3", "0.49.0", "0.50.0", "0.51.0"):
            self._version(v)
        os.symlink("0.50.0", os.path.join(self.raiz, "actual"))
        os.symlink("0.49.0", os.path.join(self.raiz, "anterior"))
        self.qw.limpiar()
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.48.3")))
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.51.0")))
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.50.0")))
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.49.0")))

    def test_limpieza_sin_actual_conserva_la_compilada_mas_reciente(self):
        for v in ("0.48.3", "0.50.0", "0.51.0"):
            self._version(v)
        self.qw.limpiar()
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.51.0")))   # la que el vigilante reenlazará
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.48.3")))
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.50.0")))

    def test_enlazar_si_arranca_enlaza_cuando_el_binario_arranca(self):
        destino = os.path.join(self.raiz, "0.51.0")
        self._version("0.51.0")
        self.assertTrue(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.51.0")
        self.assertEqual(self.qw.pendiente(), "0.51.0")   # queda «pendiente de prueba»
        with open(os.path.join(self.dir, "estado.json"), encoding="utf-8") as f:
            self.assertIn("qwegn", json.load(f))   # la prueba queda anotada como pendiente

    def test_enlazar_si_arranca_no_enlaza_cuando_falla(self):
        destino = os.path.join(self.raiz, "0.51.0")
        os.makedirs(destino, exist_ok=True)
        ruta = os.path.join(destino, "qwg")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 1\n")
        os.chmod(ruta, 0o755)
        self.assertFalse(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))

    def test_segunda_pasada_ejecuta_la_prueba_pendiente_y_si_pasa_se_desmarca(self):
        """La segunda pasada ejecuta `probar()` sobre la versión enlazada con la prueba aplazada."""
        destino = os.path.join(self.raiz, "0.51.0")
        self._version("0.51.0")
        self.assertTrue(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        with mock.patch.object(self.qw, "probar", return_value=("ok", "generó 12 tok/s")):
            self.qw.prueba_pendiente()
        self.assertIsNone(self.qw.pendiente())
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.51.0")
        self.assertNotIn("0.51.0", self.qw.vetadas())

    def test_segunda_pasada_si_falla_veta_y_retira_el_enlace(self):
        destino = os.path.join(self.raiz, "0.51.0")
        self._version("0.51.0")
        self.assertTrue(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        with mock.patch.object(self.qw, "probar", return_value=("fallo", "no generó tokens")):
            self.qw.prueba_pendiente()
        self.assertIn("0.51.0", self.qw.vetadas())
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))   # sin anterior: se retira el enlace
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.51.0")))    # vetada: se borra la versión
        self.assertIsNone(self.qw.pendiente())

    def test_segunda_pasada_si_falla_vuelve_a_la_anterior(self):
        self._version("0.50.0")
        self._version("0.51.0")
        os.symlink("0.50.0", os.path.join(self.raiz, "anterior"))
        self.qw.apuntar("actual", "0.51.0")
        self.qw.marcar_pendiente("0.51.0")
        with mock.patch.object(self.qw, "probar", return_value=("fallo", "no generó tokens")):
            self.qw.prueba_pendiente()
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.50.0")
        self.assertIn("0.51.0", self.qw.vetadas())
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.51.0")))

    def test_segunda_pasada_sigue_aplazada_se_reintenta_en_la_siguiente(self):
        destino = os.path.join(self.raiz, "0.51.0")
        self._version("0.51.0")
        self.assertTrue(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        with mock.patch.object(self.qw, "probar", return_value=("aplazada", "sin memoria libre")):
            self.qw.prueba_pendiente()
        self.assertEqual(self.qw.pendiente(), "0.51.0")   # sigue pendiente: se reintenta luego
        self.assertTrue(os.path.lexists(os.path.join(self.raiz, "actual")))

    def test_main_ejecuta_la_prueba_pendiente_antes_de_consultar_releases(self):
        """El marcador se ejecuta en la pasada siguiente, antes de consultar releases."""
        destino = os.path.join(self.raiz, "0.51.0")
        self._version("0.51.0")
        self.assertTrue(self.qw.enlazar_si_arranca(destino, "0.51.0"))
        with mock.patch.object(self.qw, "probar", return_value=("ok", "generó")) as probar, \
                mock.patch.object(self.qw, "api", side_effect=RuntimeError("sin red")):
            with self.assertRaises(RuntimeError):
                self.qw.main()
        probar.assert_called_once_with("qwegn", os.path.join(self.raiz, "actual", "qwg"))

    def test_marcador_viejo_se_retira_solo(self):
        """Si el enlace cambió, el marcador viejo se retira sin ejecutar la prueba."""
        self._version("0.50.0")
        self._version("0.51.0")
        self.qw.apuntar("actual", "0.51.0")
        self.qw.marcar_pendiente("0.50.0")
        with mock.patch.object(self.qw, "probar") as probar:
            self.qw.prueba_pendiente()
        probar.assert_not_called()
        self.assertIsNone(self.qw.pendiente())
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.51.0")

    def test_main_con_anterior_y_prueba_pendiente_fallo_no_cuelga_el_enlace_ni_pierde_el_respaldo(self):
        """Tras una prueba pendiente en «fallo» y una release nueva, main() releee el enlace en
        disco: ningún enlace colgante, la versión de respaldo se retiene y el estado anota la versión real."""
        for v in ("0.50.0", "0.51.0", "0.52.0"):
            self._version(v)
        os.symlink("0.50.0", os.path.join(self.raiz, "anterior"))
        self.qw.apuntar("actual", "0.51.0")
        self.qw.marcar_pendiente("0.51.0")
        with mock.patch.object(self.qw, "probar", side_effect=[("fallo", "no generó"), ("ok", "generó")]), \
                mock.patch.object(self.qw, "api", return_value=[{"tag_name": "0.52.0", "draft": False, "published_at": "2026-01-01T00:00:00Z",
                                                                "prerelease": False}]), \
                mock.patch.object(self.qw, "compilar", return_value=os.path.join(self.raiz, "0.52.0")), \
                parches_motores.parchear_motores('solo_manual', return_value=None):
            self.qw.main()
        self.assertEqual(os.readlink(os.path.join(self.raiz, "anterior")), "0.50.0")   # vuelta atrás real
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.50.0")))               # el respaldo se retiene
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.52.0")
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.52.0")))
        self.assertIn("0.51.0", self.qw.vetadas())
        instalada = _leer(os.path.join(self.dir, "estado.json")).get("qwegn", {}).get("instalada")
        self.assertNotEqual(instalada, "0.51.0")   # el estado no anota la versión vetada y borrada

    def test_main_sin_anterior_y_prueba_pendiente_fallo_no_cuelga_el_enlace(self):
        """Sin anterior, tras un fallo pendiente y una release nueva, no vuelve a colgar un enlace."""
        for v in ("0.51.0", "0.52.0"):
            self._version(v)
        self.qw.apuntar("actual", "0.51.0")
        self.qw.marcar_pendiente("0.51.0")
        with mock.patch.object(self.qw, "probar", side_effect=[("fallo", "no generó"), ("ok", "generó")]), \
                mock.patch.object(self.qw, "api", return_value=[{"tag_name": "0.52.0", "draft": False, "published_at": "2026-01-01T00:00:00Z",
                                                                "prerelease": False}]), \
                mock.patch.object(self.qw, "compilar", return_value=os.path.join(self.raiz, "0.52.0")), \
                parches_motores.parchear_motores('solo_manual', return_value=None):
            self.qw.main()
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "anterior")))   # no se fabrica un anterior colgante
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.52.0")
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.52.0")))
        self.assertIn("0.51.0", self.qw.vetadas())
        instalada = _leer(os.path.join(self.dir, "estado.json")).get("qwegn", {}).get("instalada")
        self.assertNotEqual(instalada, "0.51.0")

    def test_main_con_actual_la_prueba_aplazada_conserva_la_compilada_y_se_prueba_en_la_siguiente(self):
        """Con `actual` enlazado y la prueba aplazada, la versión recién compilada no se borra en la
        pasada: sigue en disco, `actual` no cambia y la versión vieja se retira. La pasada siguiente
        prueba esa misma carpeta sin recompilar y, si pasa, queda enlazada."""
        self._version("0.50.0")
        self._version("0.49.0")                       # la versión vieja de más
        self.qw.apuntar("actual", "0.50.0")

        def compilar_doble(tag, version):             # la compilación deja la carpeta con el binario
            destino = os.path.join(self.raiz, version)
            self._version(version)
            return destino

        # Pasada 1: la prueba se aplaza (sin memoria libre); la versión nueva queda en disco.
        with mock.patch.object(self.qw, "compilar", side_effect=compilar_doble), \
                mock.patch.object(self.qw, "probar", return_value=("aplazada", "sin memoria libre")), \
                mock.patch.object(self.qw, "api", return_value=[{"tag_name": "0.51.0", "draft": False, "published_at": "2026-01-01T00:00:00Z",
                                                                "prerelease": False}]), \
                parches_motores.parchear_motores('solo_manual', return_value=None):
            self.qw.main()
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.51.0")))           # la compilada sigue en disco
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.50.0")  # actual no cambia
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "0.49.0")))         # la vieja se borra

        # Pasada 2: el compilar real encuentra la carpeta y no recompila; la prueba pasa y enlaza.
        with mock.patch.object(self.qw, "probar", return_value=("ok", "generó 12 tok/s")), \
                mock.patch.object(self.qw, "api", return_value=[{"tag_name": "0.51.0", "draft": False, "published_at": "2026-01-01T00:00:00Z",
                                                                "prerelease": False}]), \
                mock.patch.object(self.qw, "commit_del_tag") as commit_del_tag, \
                parches_motores.parchear_motores('solo_manual', return_value=None):
            self.qw.main()
        commit_del_tag.assert_not_called()            # se prueba la misma carpeta, sin volver a compilar
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), "0.51.0")
        self.assertEqual(os.readlink(os.path.join(self.raiz, "anterior")), "0.50.0")
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "0.50.0")))           # el respaldo se retiene

    def test_prueba_pendiente_no_borra_un_enlace_que_sale_de_la_raiz(self):
        """El enlace `actual` no se borra a ciegas: si apunta fuera de RAIZ, la veta anota pero
        no borra nada fuera de la raíz."""
        fuera = os.path.normpath(os.path.join(self.raiz, "..", "FUERA-NO-TOCAR"))
        os.makedirs(fuera, exist_ok=True)
        _binario_falso(fuera, "qwg", "9.9.9", 0)   # contenido que debe sobrevivir
        os.symlink("../FUERA-NO-TOCAR", os.path.join(self.raiz, "actual"))
        self.qw.marcar_pendiente("../FUERA-NO-TOCAR")
        with mock.patch.object(self.qw, "probar", return_value=("fallo", "no generó")):
            self.qw.prueba_pendiente()
        self.assertIn("../FUERA-NO-TOCAR", self.qw.vetadas())   # la veta se anota igual
        self.assertTrue(os.path.isdir(fuera))                   # nada fuera de RAIZ se borra
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))   # el enlace malo se retira

    def test_etiqueta_no_simple_no_se_compila_ni_se_borra(self):
        """Una etiqueta de release que no es un nombre de versión simple no se compila, así que
        los rmtree de compilar y de la rama de fallo no salen de RAIZ."""
        with mock.patch.object(self.qw, "api", return_value=[{"tag_name": "../NO-PROCESAR", "draft": False, "published_at": "2026-01-01T00:00:00Z",
                                                              "prerelease": False}]), \
                mock.patch.object(self.qw, "compilar") as compilar, \
                mock.patch.object(self.qw, "probar", return_value=("ok", "x")):
            self.qw.main()
        compilar.assert_not_called()


class TestModelosPerdidos(BaseCero01):
    """Modelos a los que se les perdieron los archivos. Un volumen desmontado no es pérdida: se espera la
    reconexión; solo con el volumen montado y el archivo faltante en pasadas seguidas se actúa (`planificar` o
    salida)."""

    def setUp(self):
        super().setUp()
        self.cat_file = os.path.join(self.dir, "catalogo.json")
        parche = mock.patch.object(self.vg.mc, "CATALOGO", self.cat_file)
        parche.start()
        self.addCleanup(parche.stop)
        # La configuración de almacenamientos se controla por su variable documentada: nunca se lee la real.
        parche = mock.patch.dict(os.environ,
                                 {"BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(self.dir, "almacenamiento.json")})
        parche.start()
        self.addCleanup(parche.stop)

    def _cat(self, modelos: dict) -> None:
        with open(self.cat_file, "w", encoding="utf-8") as f:
            json.dump({"modelos": modelos}, f, ensure_ascii=False)

    def _configurar_volumen(self, punto: str) -> None:
        """Declara el volumen en la configuración de almacenamientos (brida-red lo mantiene montado)."""
        config = {"version": 1, "troncal": {"uuid": f"red:smbfs://localhost/{os.path.basename(punto).lower()}",
                                            "ruta": punto, "nombre": os.path.basename(punto)}}
        with open(os.path.join(self.dir, "almacenamiento.json"), "w", encoding="utf-8") as f:
            json.dump(config, f, ensure_ascii=False)

    @contextlib.contextmanager
    def _montado(self):
        """Simula el volumen en la tabla de montajes (nunca se crea ni se monta)."""
        with mock.patch.object(self.vg, "_volumen_montado", return_value=True):
            yield

    def test_volumen_ausente_no_toca_nada(self):
        """Volumen ausente → no se retira nada ni se encola descarga (la sonda real: el montaje nunca existió);
        sin mecanismo también se cuenta la pasada, pero el volumen ausente no es pérdida."""
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        est = {"avisos": {}}
        res = self.vg.modelos_perdidos(est, modelos)
        self.assertEqual(res, {"restaurando": [], "salen": []})
        self.assertIn("ternary-bonsai", _leer(self.cat_file)["modelos"])
        self.assertEqual(len(descargas.cola()), 0)
        self.assertEqual(est.get("avisos"), {})   # 1 pasada: aún no se avisa
        self.assertIn(os.path.basename(VOLUMEN_MUERTO), est.get("volmenes_sin_montar") or {})

    def test_volumen_sin_mecanismo_cuenta_y_avisar_conecta_el_disco(self):
        """Un volumen sin mecanismo de reconexión también se cuenta y se avisa al 3.º intento,
        con el nombre real del volumen y la acción «Conecta el disco …»; el aviso se retira solo cuando
        el volumen vuelve."""
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        est = {"avisos": {}}
        nombre = os.path.basename(VOLUMEN_MUERTO)
        with mock.patch.object(self.vg, "_volumen_montado", return_value=False):
            self.vg.modelos_perdidos(est, modelos)   # pasada 1
            self.vg.modelos_perdidos(est, modelos)   # pasada 2
            self.assertEqual(est.get("avisos"), {})  # aún no se avisa: se espera
            self.vg.modelos_perdidos(est, modelos)   # pasada 3: se avisa
        aviso = est["avisos"][f"volumen:{nombre}"]
        self.assertIn(nombre, aviso["texto"])                 # el nombre real del volumen
        self.assertIn("Conecta el disco", aviso["texto"])     # la acción útil
        self.assertIn("ternary-bonsai", _leer(self.cat_file)["modelos"])   # catálogo y cola sin cambios
        self.assertEqual(len(descargas.cola()), 0)
        # el aviso se retira solo cuando el volumen vuelve
        with mock.patch.object(self.vg, "_volumen_montado", return_value=True), \
                mock.patch.object(almacenamiento_config, "inaccesible", return_value=True):
            self.vg.modelos_perdidos(est, modelos)
        self.assertNotIn(f"volumen:{nombre}", est.get("avisos") or {})

    def test_volumen_declarado_sin_montar_reconecta_y_avisar_al_tercer_intento(self):
        self._configurar_volumen(VOLUMEN_VIVO)
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        lanzados: list[str] = []
        est = {"avisos": {}}
        with mock.patch.object(self.vg, "_volumen_montado", return_value=False):
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos, reconectar_fn=lambda r: lanzados.append(r) or True)
                self.assertEqual(res, {"restaurando": [], "salen": []})
                self.assertEqual(est["avisos"], {})   # aún no se avisa: se espera la reconexión
            self.vg.modelos_perdidos(est, modelos, reconectar_fn=lambda r: lanzados.append(r) or True)
            self.vg.modelos_perdidos(est, modelos, reconectar_fn=lambda r: lanzados.append(r) or True)
        self.assertEqual(lanzados, [f"{VOLUMEN_VIVO}/AI/modelos/o.gguf"] * 4)   # intenta reconectar cada pasada
        aviso = est["avisos"][f"volumen:{os.path.basename(VOLUMEN_VIVO)}"]
        self.assertIn(os.path.basename(VOLUMEN_VIVO), aviso["texto"])   # el nombre real del volumen
        self.assertIn("ternary-bonsai", _leer(self.cat_file)["modelos"])   # catálogo y cola sin cambios
        self.assertEqual(len(descargas.cola()), 0)

    def test_volumen_montado_solo_casa_el_punto_del_volumen(self):
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": "/Volumes/BRIDA-PRUEBA-VIVA", "tipo": "smbfs", "origen": "//host/recurso"}]
        with mock.patch.object(almacenamiento_config, "montajes", return_value=tabla):
            self.assertTrue(self.vg._volumen_montado("/Volumes/BRIDA-PRUEBA-VIVA"))
            self.assertFalse(self.vg._volumen_montado("/Volumes/BRIDA-PRUEBA-AUSENTE"))

    def test_volumen_montado_e_inaccesible_no_se_toca(self):
        """El almacenamiento no responde: ni se afirma que falte ni se actúa (guarda inaccesible())."""
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        est = {"avisos": {}}
        with mock.patch.object(self.vg, "_volumen_montado", return_value=True), \
                mock.patch.object(almacenamiento_config, "inaccesible", return_value=True):
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos)
                self.assertEqual(res, {"restaurando": [], "salen": []})
        self.assertEqual(len(descargas.cola()), 0)
        self.assertIn("ternary-bonsai", _leer(self.cat_file)["modelos"])
        self.assertEqual(est, {"avisos": {}})

    def test_dos_modelos_en_el_mismo_volumen_cuentan_una_pasada(self):
        """El volumen cuenta una vez por pasada, aunque varios modelos cuelguen de él."""
        self._configurar_volumen(VOLUMEN_VIVO)
        modelos = {"a": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/a.gguf"},
                   "b": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/b.gguf"}}
        self._cat(modelos)
        est = {"avisos": {}}
        with mock.patch.object(self.vg, "_volumen_montado", return_value=False):
            self.vg.modelos_perdidos(est, modelos)
            self.vg.modelos_perdidos(est, modelos)
            self.assertEqual(est["avisos"], {})   # 2 pasadas: aún no se avisa (una cuenta por pasada)
            self.vg.modelos_perdidos(est, modelos)
        self.assertIn(f"volumen:{os.path.basename(VOLUMEN_VIVO)}", est["avisos"])

    def test_descargable_se_encola_y_no_sale_del_inventario(self):
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        encolados: list[str] = []
        est = {"avisos": {}}
        with self._montado():
            primera = self.vg.modelos_perdidos(est, modelos, encolar_fn=lambda i, s: encolados.append(i))
            self.assertEqual(primera["restaurando"], [])   # se confirma la ausencia: sin actuar todavía
            segunda = self.vg.modelos_perdidos(est, modelos, encolar_fn=lambda i, s: encolados.append(i))
        self.assertEqual(segunda["restaurando"], ["ternary-bonsai"])
        self.assertEqual(encolados, ["ternary-bonsai"])
        self.assertEqual(segunda["salen"], [])
        self.assertIn("ternary-bonsai", _leer(self.cat_file)["modelos"])

    def test_encola_con_entrada_hf_y_lanza_el_trabajador(self):
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        est = {"avisos": {}}
        with self._montado(), mock.patch("gestor_modelos.descargas.lanzar_trabajador") as lanzar:
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos)   # encolar real (sin bajar nada)
        self.assertEqual(res["restaurando"], ["ternary-bonsai"])
        cola = descargas.cola()
        self.assertEqual(len(cola), 1)
        entrada = cola[0]["entrada"]
        self.assertEqual((entrada["origen"], entrada["repo"], entrada["revision"], entrada["actualiza"]),
                         ("hf", "prismml/o", "c1", "ternary-bonsai"))
        lanzar.assert_called_once()

    def test_ya_en_cola_no_se_encola_dos_veces(self):
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        descargas.encolar({"origen": "hf", "repo": "prismml/o", "actualiza": "ternary-bonsai"}, {})
        est = {"avisos": {}}
        with self._montado():
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos)
        self.assertEqual(res["restaurando"], [])
        self.assertEqual(len(descargas.cola()), 1)

    def test_sin_fuente_sale_del_inventario_con_explicacion(self):
        modelos = {"hy-mt3": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/hy.gguf"}}
        self._cat(modelos)
        est = {"avisos": {}, "historial_avisos": []}
        with self._montado():
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos)
        self.assertEqual(res["salen"], ["hy-mt3"])
        self.assertEqual(res["restaurando"], [])
        self.assertNotIn("hy-mt3", _leer(self.cat_file)["modelos"])
        retirados = _leer(os.path.join(self.vg.DIR, "modelos-retirados.json"))
        self.assertEqual(retirados[0]["id"], "hy-mt3")   # copia restaurable
        self.assertIn("fuente no es descargable", est["historial_avisos"][0]["texto"])
        self.assertEqual(est["avisos"], {})   # nada de esto es un aviso

    def test_antiguo_no_se_repobla_y_sale_del_inventario(self):
        modelos = {"qwen05b": {"propio": True, "antiguo": True,
                               "pesos": f"{VOLUMEN_VIVO}/AI/modelos/q.gguf",
                               "origen_descarga": {"repo": "Qwen/q", "commit": "c"}}}
        self._cat(modelos)
        est = {"avisos": {}, "historial_avisos": []}
        with self._montado():
            for _ in range(2):
                res = self.vg.modelos_perdidos(est, modelos)
        self.assertEqual(res["salen"], ["qwen05b"])
        self.assertEqual(res["restaurando"], [])   # antiguo: no se repuebla aunque tenga fuente
        self.assertEqual(len(descargas.cola()), 0)
        self.assertIn("sale del inventario activo", est["historial_avisos"][0]["texto"])
        self.assertNotIn("sustituto", est["historial_avisos"][0]["texto"])   # el sustituto lo propone el radar luego

    def test_archivo_que_vuelve_no_acusa_nada(self):
        modelos = {"ternary-bonsai": {"propio": True, "pesos": f"{VOLUMEN_VIVO}/AI/modelos/o.gguf",
                                  "origen_descarga": {"repo": "prismml/o", "commit": "c1"}}}
        self._cat(modelos)
        est = {"avisos": {}}
        encolados: list[str] = []
        pesos = modelos["ternary-bonsai"]["pesos"]
        with self._montado():
            self.vg.modelos_perdidos(est, modelos, encolar_fn=lambda i, s: encolados.append(i))   # falta
            with mock.patch.object(os.path, "exists", side_effect=lambda r: os.fspath(r) == pesos):
                self.vg.modelos_perdidos(est, modelos, encolar_fn=lambda i, s: encolados.append(i))   # vuelve
            res = self.vg.modelos_perdidos(est, modelos, encolar_fn=lambda i, s: encolados.append(i))   # falta de nuevo
        self.assertEqual(res["restaurando"], [])   # la cuenta se reinició: una sola ausencia no actúa
        self.assertEqual(encolados, [])

    def test_ruta_viva_no_se_toca(self):
        modelos = {"vivo": {"propio": True, "pesos": f"{self.home}/AI/modelos/vivo.gguf",
                            "origen_descarga": {"repo": "r/r", "commit": "c"}}}
        self._cat(modelos)
        res = self.vg.modelos_perdidos({"avisos": {}}, modelos)
        self.assertEqual(res, {"restaurando": [], "salen": []})
        self.assertIn("vivo", _leer(self.cat_file)["modelos"])

    def test_quitar_es_atomico_y_deja_copia_restaurable(self):
        modelos = {"hy-mt3": {"propio": True, "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/hy.gguf"}}
        self._cat(modelos)
        self.assertTrue(self.vg._quitar_del_inventario("hy-mt3", "motivo de prueba"))
        datos = _leer(self.cat_file)
        self.assertNotIn("hy-mt3", datos["modelos"])
        self.assertFalse(os.path.lexists(self.cat_file + ".tmp"))   # el temporal quedó reemplazado
        retirados = _leer(os.path.join(self.vg.DIR, "modelos-retirados.json"))
        self.assertEqual(retirados[0]["entrada"], modelos["hy-mt3"])


class TestPasadaCompleta(BaseCero01):
    """Aceptación: los 6 avisos de la captura → cero avisos visibles, cada caso reparado o pasado a Actividad."""

    def _fixture(self):
        self.detecciones = []
        modelos = {
            "ternary-bonsai-2.5-27b": {
                "propio": True, "motor": "llamacpp", "servicio": "ai.ejemplo.ternary-bonsai", "puerto": 18101,
                "binario": f"{VOLUMEN_MUERTO}/AI/runtimes/llamacpp-prism/llama-server",
                "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/ternary-bonsai-2.5.gguf",
                "origen_descarga": {"repo": "prismml/ternary-bonsai-2.5-gguf", "commit": "c1"}},
            "qwen2.5-0.5b-instruct-4bit": {
                "propio": True, "motor": "mlx-serve", "servicio": "ai.ejemplo.qwen05b", "puerto": 18102,
                "binario": f"{self.home}/AI/runtimes/mlx-serve/actual/mlx-serve",
                "pesos": f"{self.home}/AI/modelos/qwen05b-4bit.gguf"},
            "hy-mt3-30b-a3b": {
                "propio": True, "motor": "llamacpp", "servicio": "ai.ejemplo.hyMt3", "puerto": 18103,
                "binario": f"{self.home}/AI/runtimes/llamacpp/actual/llama-server",
                "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/hy-mt3.gguf"},
            "sensenova-loop-9b": {
                "propio": True, "motor": "qwegn", "servicio": "ai.ejemplo.sensenova", "puerto": 18104,
                "binario": f"{self.home}/AI/runtimes/qwegn/actual/qwg",
                "pesos": f"{self.home}/AI/modelos/sensenova.gguf"},
            "inkling-2-mini": {
                "propio": True, "motor": "mtplx", "servicio": "ai.ejemplo.inkling", "puerto": 18105,
                "binario": "", "pesos": f"{VOLUMEN_MUERTO}/AI/modelos/inkling-2-mini",
                "origen_descarga": {"repo": "dnhkng/Inkling-2-mini-gguf", "commit": "c2"}},
        }
        self.cat_file = os.path.join(self.dir, "catalogo.json")
        with open(self.cat_file, "w", encoding="utf-8") as f:
            json.dump({"modelos": modelos}, f, ensure_ascii=False)
        ahora = time.time()
        # Los 4 avisos «binario» de la captura, ya en el estado del vigilante.
        self.vg_dir = self.dir
        with open(self.vg.ESTADO, "w", encoding="utf-8") as f:
            json.dump({"version_avisos": 1, "avisos": {
                "binario:ternary-bonsai-2.5-27b": {"texto": "Falta el motor llamacpp de Ternary Bonsai",
                                                           "desde": ahora, "accion": "arreglar:ternary-bonsai-2.5-27b"},
                "binario:qwen2.5-0.5b-instruct-4bit": {"texto": "Falta el motor mlx-serve de Qwen2.5 0.5B",
                                                        "desde": ahora, "accion": "arreglar:qwen2.5-0.5b-instruct-4bit"},
                "binario:hy-mt3-30b-a3b": {"texto": "Falta el motor llamacpp de Hy Mt3",
                                           "desde": ahora, "accion": "arreglar:hy-mt3-30b-a3b"},
                "binario:sensenova-loop-9b": {"texto": "Falta el motor qwegn de SenseNova Loop 9B",
                                              "desde": ahora, "accion": "arreglar:sensenova-loop-9b"},
            }}, f, ensure_ascii=False)
        # Los 2 avisos «vuelta a» los produce la comparativa (cola de avisos del productor).
        cm_avisos = os.path.join(self.dir, "comparativa-avisos.json")
        with open(cm_avisos, "w", encoding="utf-8") as f:
            json.dump({
                "revertido:qwen2.5-0.5b-instruct-4bit:17": {
                    "texto": "qwen2.5-0.5b-instruct-4bit: vuelta a omlx con 32K (no admite 16384 tokens en este Mac)",
                    "fecha": ahora},
                "revertido:inkling-2-mini:23": {"texto": "inkling-2-mini: vuelta a mtplx con 256K", "fecha": ahora},
            }, f, ensure_ascii=False)
        # Runtimes de prueba: mlx-serve y qwegn sin `actual` (-versiones instaladas), llamacpp con `actual`.
        _runtime(self.home, "mlx-serve", [("26.11.4", 0), ("26.12.2", 0)], "mlx-serve")
        _runtime(self.home, "llamacpp", [("b10", 0)], "llama-server", actual="b10")
        _runtime(self.home, "qwegn", [("0.48.3", 0), ("0.49.0", 0), ("0.50.0", 0), ("0.51.0", 0)], "qwg")
        return modelos

    def _pasada(self, modelos):
        for parche in (
            mock.patch.object(self.vg.mc, "CATALOGO", self.cat_file),
            mock.patch.object(self.vg.mc, "catalogo",
                              side_effect=lambda: _leer(self.cat_file)["modelos"]),
            mock.patch.object(self.vg, "launchd", return_value=(None, None)),
            mock.patch.object(self.vg, "revisar_almacenamiento", return_value={
                "troncal": None, "nombre": None, "inventario": None, "disco": None,
                "versiones": None, "hub_accesible": True}),
            mock.patch.object(self.vg, "revisar_salud"),
            mock.patch.object(self.vg, "_lanzar_deteccion", side_effect=lambda: self.detecciones.append(1)),
            mock.patch.object(self.vg, "vigilar_documentos"),
            mock.patch.object(self.vg, "extras_v2"),
            mock.patch.object(self.vg, "extras_uso"),
            mock.patch.object(self.vg, "vigilar_splash"),
            mock.patch.object(self.vg, "vigilar_pruebas_pesadas"),
            mock.patch.object(self.vg, "recortar_registros"),
            mock.patch.object(self.vg, "detectar_hf", return_value=[]),
            mock.patch("gestor_modelos.guardia_agentes.revisar", return_value=[]),
            mock.patch("gestor_modelos.servicios_externos.inventariar", return_value=None),
            mock.patch("gestor_modelos.descargas.lanzar_trabajador"),
            # Diagnóstico de permiso fijado: sin él la pasada consultaría el equipo real.
            mock.patch("gestor_modelos.acceso_almacenamiento.diagnosticar_permiso", return_value={"ok": True}),
            mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(self.dir, "almacenamiento.json")}),
            mock.patch.object(cm, "COLA", os.path.join(self.dir, "cm-cola.json")),
            mock.patch.object(cm, "AVISOS", os.path.join(self.dir, "comparativa-avisos.json")),
            mock.patch.object(cm, "CAMBIOS", os.path.join(self.dir, "cm-cambios.json")),
            mock.patch.object(cm, "AUDIT", os.path.join(self.dir, "cm-audit.jsonl")),
            mock.patch.object(cm, "LOG", os.path.join(self.dir, "cm.log")),
        ):
            parche.start()
            self.addCleanup(parche.stop)
        self.vg.vigilar()   # el reparar_rutas real: vigilar_rutas_pass lo usa
        return self.est()

    def test_seis_casos_de_la_captura_cero_avisos(self):
        modelos = self._fixture()
        est = self._pasada(modelos)
        self.assertEqual(est.get("avisos"), {})   # cero avisos visibles: el distintivo «N avisos» marca 0
        historial = [h.get("texto", "") for h in (est.get("historial_avisos") or [])]
        self.assertTrue(any("vuelta a omlx con 32K" in t for t in historial))
        self.assertTrue(any("vuelta a mtplx con 256K" in t for t in historial))
        # Reparados: `actual` reenlazado a la versión que pasa la prueba de humo.
        self.assertEqual(os.readlink(os.path.join(self.runtimes, "mlx-serve", "actual")), "26.12.2")
        self.assertEqual(os.readlink(os.path.join(self.runtimes, "qwegn", "actual")), "0.51.0")
        # Rutas muertas derivadas a `reparar-rutas` (delegación registrada).
        self.assertTrue(any("reparar-rutas" in str(c) for c in self.vg.log.call_args_list))
        # Pesos en un volumen desmontado: no es pérdida → ni re-descarga ni salida.
        restaurando = sorted(t["entrada"].get("actualiza") for t in descargas.cola()
                             if (t["entrada"] or {}).get("actualiza"))
        self.assertEqual(restaurando, [])
        cat = _leer(self.cat_file)["modelos"]
        self.assertEqual(set(cat), set(modelos))   # catálogo sin cambios: el volumen manda

    def test_el_aviso_de_permiso_sale_cuando_falta(self):
        """Con el diagnóstico en falta, el aviso `acceso:permiso` sí aparece (y se retira al conceder)."""
        est = {"avisos": {}}
        with mock.patch("gestor_modelos.acceso_almacenamiento.diagnosticar_permiso",
                        return_value={"ok": False, "codigo": "falta_auxiliar", "mensaje": "Falta permiso"}):
            self.vg.vigilar_permiso_auxiliar(est, None)
        self.assertNotIn("accion", est["avisos"]["acceso:permiso"], "sin el auxiliar no hay permiso que dar")
        with mock.patch("gestor_modelos.acceso_almacenamiento.diagnosticar_permiso",
                        return_value={"ok": True}):
            self.vg.vigilar_permiso_auxiliar(est, None)
        self.assertNotIn("acceso:permiso", est["avisos"])

    def test_segunda_pasada_no_cambia_nada(self):
        modelos = self._fixture()
        est1 = self._pasada(modelos)
        est2 = self._pasada(modelos)
        nombre = os.path.basename(VOLUMEN_MUERTO)
        # el volumen desmontado se cuenta una pasada por pasada (seguimiento, no trabajo repetido).
        self.assertEqual(est1["volmenes_sin_montar"][nombre]["pasadas"], 1)
        self.assertEqual(est2["volmenes_sin_montar"][nombre]["pasadas"], 2)
        # El contraste con el Mac espera a que la firma deje de cambiar: se pide una sola vez, en la segunda pasada.
        self.assertNotIn("deteccion_pedida", est1)
        self.assertEqual(est2["deteccion_firma"], est1["deteccion_firma"])
        self.assertEqual(est2["deteccion_pedida"], est2["deteccion_firma"])
        lanzada, pedida = est2.pop("deteccion_lanzada"), est2.pop("deteccion_pedida")
        for datos in (est1, est2):
            datos.pop("ultima", None)
            datos.pop("volmenes_sin_montar", None)   # contador de seguimiento, ya verificado arriba
        self.assertEqual(est1, est2)   # idempotente: nada se repite, nada se acumula
        self.assertEqual(est2.get("avisos"), {})
        self.assertEqual(self.detecciones, [1], "se lanza una sola vez")
        # La tercera pasada ya no la vuelve a pedir ni gasta otro intento.
        est3 = self._pasada(modelos)
        self.assertEqual((est3["deteccion_pedida"], est3["deteccion_lanzada"]), (pedida, lanzada))
        self.assertEqual(self.detecciones, [1])


if __name__ == "__main__":
    unittest.main()