"""Pruebas de la carga por modelo (`modelo` con ejecución confirmada y firmada).

Se ejecutan en un subproceso con `GESTOR_PRUEBA` (registro de trabajos y de firmas aislados) y NUNCA invocan
`modelos-control`: el motor real se sustituye por un doble (`ejecutar=`), y las lecturas de estado y capacidad se
sustituyen por `diagnostico` inyectado. Así se comprueba el contrato, la guardia y la verificación de firma sin
tocar la memoria ni los servicios del Mac.
"""

from __future__ import annotations

import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
PREFIJO_SPKI = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")


def exigir_aislado():
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: se escribiría el estado real")


def limpiar_trabajos_creados(prueba):
    """Borra en la limpieza de la prueba los trabajos creados durante ella: cada prueba
    deja la carpeta de trabajos como la encontró, para que una corrida suelta no herede
    trabajos de una ejecución anterior."""
    dir_trabajos = rutas.estado("trabajos")
    antes = set(os.listdir(dir_trabajos)) if os.path.isdir(dir_trabajos) else set()

    def borrar():
        if not os.path.isdir(dir_trabajos):
            return
        for nombre in os.listdir(dir_trabajos):
            if nombre not in antes:
                os.unlink(os.path.join(dir_trabajos, nombre))

    prueba.addCleanup(borrar)


def clave_falsa() -> str:
    """SPKI DER de 91 bytes con el prefijo P-256: vale para registrar la clave, no para firmar."""
    return base64.b64encode(PREFIJO_SPKI + bytes(range(64))).decode()


def diagnostico_falso(*, ident="qwen2.5-0.5b-instruct-4bit", cargado=False, en_vuelo=0, sesiones=0, cabe=True,
                      contexto=32768, max_ahora=32768, max_absoluto=32768, motivo=None, liberables=None,
                      bloqueos=None, avisos=None, usuarios=None):
    return {
        "modelo": ident, "en_catalogo": True, "nombre": ident, "motor": "omlx",
        "servicio": f"org.ejemplo.modelo.{ident}", "puerto": 8817,
        "cargado": cargado, "usuarios": list(usuarios or []), "en_vuelo": en_vuelo, "sesiones": sesiones,
        "contexto_configurado": contexto, "contexto_maximo_modelo": max_ahora,
        "contexto_max_ahora": max_ahora, "contexto_max_absoluto": max_absoluto,
        "contexto": contexto, "contexto_origen": "elegido", "necesita_gib": 2.69,
        "cabe_ahora": cabe, "motivo": motivo, "memoria": {"total_gib": 128, "wired_gib": 5.2},
        "liberables": list(liberables or []), "bloqueos": list(bloqueos or []),
        "avisos": list(avisos or []), "error": None,
    }


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # El sandbox del subproceso se captura y se borra al terminar; antes se fugaba bajo NVME_PRUEBAS.
        carpeta = tempfile.mkdtemp(prefix="gestor-carga-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, carpeta, True)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_carga_modelos", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env={**os.environ, **entorno.entorno_aislado(sandbox=carpeta),
                 "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"},
        )
        self.assertEqual(r.returncode, 0, r.stderr[-4000:] + r.stdout[-4000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPreparacion(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga

        self.carga = carga
        self._diag = carga.diagnostico
        self.addCleanup(setattr, carga, "diagnostico", self._diag)
        limpiar_trabajos_creados(self)

    def test_candidatos_lru_protegen_uso_sesiones_y_pines(self):
        candidatos = self.carga.candidatos_liberacion([
            {"id": "reciente", "ultimo_uso": 20},
            {"id": "objetivo", "ultimo_uso": 1},
            {"id": "antiguo", "ultimo_uso": 5},
            {"id": "sin-medida"},
            {"id": "sesion", "sesiones": 1},
            {"id": "peticion", "en_vuelo": 1},
            {"id": "cliente", "usuarios": ["omp"]},
            {"id": "fijado", "fijado": True},
        ], "objetivo")
        self.assertEqual([m["id"] for m in candidatos], ["antiguo", "reciente", "sin-medida"])

    def test_ultimo_uso_lee_solo_la_medida_aislada_y_valida_ids(self):
        from gestor_modelos import retencion

        carpeta = os.path.join(os.environ["GESTOR_PRUEBA"], "uso")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "modelo-a.json"), "w", encoding="utf-8") as f:
            f.write('{"1":{"ts":12},"2":{"ts":31},"3":{"ts":"ahora"}}')
        self.assertEqual(retencion.ultimo_uso("modelo-a"), 31)
        self.assertIsNone(retencion.ultimo_uso("../fuera"))

    def test_diagnostico_previsualiza_el_contexto_pedido_con_guardia_real(self):
        from gestor_modelos import sondas

        guardadas = (self.carga._catalogo, self.carga._fila, self.carga._activo, self.carga._cargados,
                     sondas.prevision_para_carga)
        self.addCleanup(lambda: (setattr(self.carga, "_catalogo", guardadas[0]),
                                 setattr(self.carga, "_fila", guardadas[1]),
                                 setattr(self.carga, "_activo", guardadas[2]),
                                 setattr(self.carga, "_cargados", guardadas[3]),
                                 setattr(sondas, "prevision_para_carga", guardadas[4])))
        self.carga._catalogo = lambda: {"modelo-a": {"motor": "omlx"}}
        self.carga._fila = lambda ident: {"contexto_configurado": 8192, "contexto_maximo_modelo": 32768,
                                          "contexto_max_ahora": 8192, "contexto_max_absoluto": 32768,
                                          "cabe_ahora": True, "memoria": {}}
        self.carga._activo = lambda ident: {"activo": False, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: []
        vistos = []

        def prevision(ident, motor, contexto):
            vistos.append((ident, motor, contexto))
            return {"error": None, "arranque_bloqueado": {"bloqueado": False},
                    "evaluaciones": [{"contexto": contexto, "cabe_ahora": True, "puede_cargar": True,
                                      "motivo": None, "origen": "estimado"}]}

        sondas.prevision_para_carga = prevision
        diagnostico = self.carga.diagnostico("modelo-a", 16384)
        self.assertEqual(vistos, [("modelo-a", "omlx", 16384)])
        self.assertEqual(diagnostico["prevision"]["contexto"], 16384)
        self.assertIs(diagnostico["cabe_ahora"], True)
        sondas.prevision_para_carga = lambda *a: {
            "error": None, "arranque_bloqueado": {"bloqueado": True, "motivo": "megakernel exige un equipo vacío"},
            "evaluaciones": [{"contexto": 8192, "cabe_ahora": True, "puede_cargar": False}]}
        bloqueado = self.carga.diagnostico("modelo-a")
        self.assertIs(bloqueado["cabe_ahora"], True)
        self.assertEqual(bloqueado["bloqueos"][0]["codigo"], "motor")
        self.assertIn("megakernel", bloqueado["bloqueos"][0]["mensaje"])
        sondas.prevision_para_carga = lambda *a: {"error": None, "evaluaciones": []}
        self.assertEqual(self.carga.diagnostico("modelo-a")["bloqueos"][0]["codigo"], "memoria")
        with mock.patch.object(self.carga.codigo_modelo, "motivo", lambda ident, spec: f"{ident} trae su propio código"):
            self.assertEqual(self.carga.diagnostico("modelo-a")["bloqueos"],
                             [{"codigo": "motor", "mensaje": "modelo-a trae su propio código"}])

    def test_un_modelo_parado_cuenta_entero_aunque_la_guardia_vea_sitio(self):
        """Lo visto con Mistral en llama.cpp: parado, la guardia lee 32 GiB fijados y hay 82,8 ocupados."""
        def sin_sitio(ocupada: float, **fila) -> str | None:
            return self.carga._sin_sitio_al_volver(
                "glimmer", {"memoria": {"wired_gib": ocupada}, **fila},
                {"wired_gib": 32.0, "techo_wired_gib": 85.3, "techo_resultante_gib": 104.0}, {"pedira_gib": 40.4})
        self.assertIn("82,8 GB", sin_sitio(82.8) or "")
        self.assertIn("86 GB", sin_sitio(86.0) or "")
        for cabe in (sin_sitio(60.0), sin_sitio(32.5), sin_sitio(82.8, cargado=True)):
            self.assertIsNone(cabe)

    def test_liberar_sigue_disponible_si_no_se_puede_medir_memoria(self):
        from gestor_modelos import sondas

        originales = (self.carga._catalogo, self.carga._fila, self.carga._activo, self.carga._cargados)
        self.addCleanup(lambda: (setattr(self.carga, "_catalogo", originales[0]),
                                 setattr(self.carga, "_fila", originales[1]),
                                 setattr(self.carga, "_activo", originales[2]),
                                 setattr(self.carga, "_cargados", originales[3])))
        self.carga._catalogo = lambda: {"modelo-a": {"motor": "omlx"}}
        self.carga._fila = lambda _ident: {"error": "sin medida"}
        self.carga._activo = lambda _ident: {"activo": True, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: []

        with mock.patch.object(sondas, "prevision_para_carga", side_effect=AssertionError("no aplica a liberar")):
            salida = self.carga.preparar("liberar", "modelo-a")

        self.assertEqual(salida["estado"], "preparado")
        self.assertIsNone(salida["diagnostico"]["cabe_ahora"])
        self.assertEqual(salida["diagnostico"]["bloqueos"], [])

    def test_descarga_automatica_sigue_lru_y_mide_tras_cada_modelo(self):
        mediciones = [False, False, True]
        pasos_ejecutados = []
        candidatos = [{"id": "reciente", "ultimo_uso": 20}, {"id": "antiguo", "ultimo_uso": 5}]
        diagnostico = lambda ident, contexto=None: {"cabe_ahora": mediciones.pop(0)}
        liberar = lambda ident, fila, paso, *, automatico=False: (
            pasos_ejecutados.append((ident, automatico)) or {"efectos": [f"liberado {ident}"]})
        originales = (self.carga.diagnostico, self.carga._cargados, self.carga._liberar)
        self.addCleanup(lambda: (setattr(self.carga, "diagnostico", originales[0]),
                                 setattr(self.carga, "_cargados", originales[1]),
                                 setattr(self.carga, "_liberar", originales[2])))
        self.carga.diagnostico = diagnostico
        self.carga._cargados = lambda: candidatos
        self.carga._liberar = liberar

        efectos = self.carga._liberar_para_caber(
            "objetivo", {"contexto": 16384, "contexto_origen": "pedido"}, lambda **_: None)

        self.assertEqual(pasos_ejecutados, [("antiguo", True), ("reciente", True)])
        self.assertEqual(efectos, ["liberado antiguo", "liberado reciente"])

    def test_descarga_automatica_no_desancla_pin_ni_sesiones(self):
        guardadas = self.carga._activo
        self.carga._activo = lambda _ident: {"activo": True, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.addCleanup(setattr, self.carga, "_activo", guardadas)
        with mock.patch("gestor_modelos.retencion.de", return_value={"mantener": True}), \
                mock.patch.object(self.carga, "_orden") as orden:
            r = self.carga._liberar("fijado", {"nombre": "Fijado"}, lambda **_: None, automatico=True)
        self.assertEqual(r["error"]["codigo"], "fijado")
        orden.assert_not_called()

        self.carga._activo = lambda _ident: {"activo": True, "en_vuelo": 1, "sesiones": 1, "usuarios": ["omp"]}
        with mock.patch.object(self.carga, "_orden") as orden:
            r = self.carga._liberar("ocupado", {"nombre": "Ocupado"}, lambda **_: None, automatico=True)
        self.assertEqual(r["error"]["codigo"], "en-uso")
        orden.assert_not_called()

    def test_pin_impide_descarga_por_inactividad_y_guardia_memoria(self):
        import ast
        from gestor_modelos import retencion

        plazo = entorno.nodo_servidor("_plazo", metodo=True)
        espacio = {"sys": sys, "H": os.path.expanduser("~"), "LIB": LIB, "retencion": retencion}
        exec(compile(ast.Module([plazo], []), "mcode-servidor", "exec"), espacio)

        class GestorFalso:
            backend_modelo = "modelo-a"

        with mock.patch.object(retencion, "de", return_value={"mantener": True}):
            self.assertIsNone(espacio["_plazo"](GestorFalso(), 30))
            cargados = [{"id": "modelo-a", "ultimo_uso": 1, "fijado": True}]
            self.assertEqual(self.carga.candidatos_liberacion(cargados, "objetivo"), [])
            with mock.patch.object(self.carga, "_cargados", return_value=cargados), \
                    mock.patch.object(self.carga, "diagnostico", return_value={"cabe_ahora": False}), \
                    mock.patch.object(self.carga, "_liberar") as liberar:
                with self.assertRaises(self.carga._Fallo):
                    self.carga._liberar_para_caber("objetivo", {}, lambda **_: None)
                liberar.assert_not_called()

            activo = {"activo": True, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
            with mock.patch.object(self.carga, "_activo", return_value=activo), \
                    mock.patch.object(self.carga, "_wired", return_value=0.0), \
                    mock.patch.object(self.carga, "_orden") as orden:
                salida = self.carga._liberar("modelo-a", {"nombre": "Modelo de prueba"},
                                              lambda **_: None, automatico=True)
            self.assertEqual(salida["error"]["codigo"], "fijado")
            orden.assert_not_called()

    def test_descarga_justa_el_recien_cargado_sin_uso_no_es_el_mas_antiguo(self):
        """La referencia es lo más reciente entre último uso y hora de carga; la hora de carga
        sale del trabajo completado, y sin ninguna referencia el modelo va el último."""
        from gestor_modelos import estado, rutas

        carpeta = os.path.join(os.environ["GESTOR_PRUEBA"], "uso")
        os.makedirs(carpeta, exist_ok=True)
        for nombre, ts in (("antiguo", 1000), ("reciente", 1200)):
            with open(os.path.join(carpeta, f"{nombre}.json"), "w", encoding="utf-8") as f:
                f.write(json.dumps({"1": {"ts": ts}}))

        # Trabajo completado de cargar «recien-cargado» a las 1100, con reloj fijo de la fixture.
        dir_trabajos = rutas.estado("trabajos")
        os.makedirs(dir_trabajos, exist_ok=True)
        with open(os.path.join(dir_trabajos, "trabajo-fijo.json"), "w", encoding="utf-8") as f:
            json.dump({"id": "trabajo-fijo", "tipo": self.carga.TIPO, "estado": "completado",
                       "pid": None, "inicio": None, "creado": 1050, "actualizado": 1100, "mensaje": "",
                       "meta": {"accion": "cargar", "modelo": "recien-cargado"}}, f)

        modelos = [{"id": i, "nombre": i, "activo": True, "ram_gib": 1.0}
                   for i in ("antiguo", "reciente", "recien-cargado", "sin-referencia")]
        guardada = self.carga._uso
        self.addCleanup(setattr, self.carga, "_uso", guardada)
        self.carga._uso = lambda ident: {"usuarios": [], "en_vuelo": 0, "sesiones": 0}
        with mock.patch.object(estado, "estado_menu", return_value={"modelos": modelos}):
            cargados = self.carga._cargados()
        self.assertEqual([m["id"] for m in cargados],
                         ["antiguo", "recien-cargado", "reciente", "sin-referencia"])
        recien = next(m for m in cargados if m["id"] == "recien-cargado")
        self.assertEqual(recien["hora_carga"], 1100)
        candidatos = self.carga.candidatos_liberacion(cargados, "objetivo")
        self.assertEqual([m["id"] for m in candidatos],
                         ["antiguo", "recien-cargado", "reciente", "sin-referencia"])

    def test_liberar_despues_de_cargar_deja_la_hora_de_carga_desconocida(self):
        """Una liberación completada después del último cargar invalida esa hora: el modelo recién
        cargado por otra vía no hereda una hora de carga vieja."""
        from gestor_modelos import estado, rutas

        dir_trabajos = rutas.estado("trabajos")
        os.makedirs(dir_trabajos, exist_ok=True)
        for tid, accion, cuando in (("t-carga", "cargar", 100), ("t-libera", "liberar", 200)):
            with open(os.path.join(dir_trabajos, f"{tid}.json"), "w", encoding="utf-8") as f:
                json.dump({"id": tid, "tipo": self.carga.TIPO, "estado": "completado", "pid": None,
                           "inicio": None, "creado": cuando - 10, "actualizado": cuando, "mensaje": "",
                           "meta": {"accion": accion, "modelo": "modelo-liberado"}}, f)
        modelos = [{"id": "modelo-liberado", "nombre": "modelo-liberado", "activo": True, "ram_gib": 1.0}]
        guardada = self.carga._uso
        self.addCleanup(setattr, self.carga, "_uso", guardada)
        self.carga._uso = lambda ident: {"usuarios": [], "en_vuelo": 0, "sesiones": 0}
        with mock.patch.object(estado, "estado_menu", return_value={"modelos": modelos}):
            cargados = self.carga._cargados()
        self.assertIsNone(cargados[0]["hora_carga"])
        self.assertIsNone(cargados[0]["ultimo_uso"])

    def test_ultimo_uso_danado_se_anota_y_se_trata_como_desconocido(self):
        from gestor_modelos import retencion

        carpeta = os.path.join(os.environ["GESTOR_PRUEBA"], "uso")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "modelo-a.json"), "w", encoding="utf-8") as f:
            f.write("{roto")
        self.assertIsNone(retencion.ultimo_uso("modelo-a"))
        ruta_log = rutas.estado("retencion.log")
        self.assertTrue(os.path.isfile(ruta_log), "el registro dañado debe quedar anotado en el log")
        lineas = open(ruta_log, encoding="utf-8").read().splitlines()
        self.assertEqual(len(lineas), 1)
        self.assertIn("modelo-a", lineas[0])
        self.assertIn("no se pudo leer", lineas[0])
        # Un modelo sin registro no es una avería: no se anota nada.
        self.assertIsNone(retencion.ultimo_uso("modelo-sin-registro"))
        self.assertEqual(len(open(ruta_log, encoding="utf-8").read().splitlines()), 1)

    def test_uso_danado_con_log_no_escribible_no_tumba_la_guardia(self):
        """Un registro de uso dañado y un log no escribible no tumban la guardia."""
        from gestor_modelos import estado, retencion, rutas

        carpeta = os.path.join(os.environ["GESTOR_PRUEBA"], "uso")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "modelo-a.json"), "w", encoding="utf-8") as f:
            f.write("{roto")
        # El registro de retención no se puede escribir: su ruta cuelga de un fichero regular.
        bloqueo = os.path.join(os.environ["GESTOR_PRUEBA"], "bloqueo-retencion")
        with open(bloqueo, "w", encoding="utf-8") as f:
            f.write("")

        guardados = (estado.estado_menu, self.carga._uso, self.carga._carga_recientes)
        self.addCleanup(lambda: (setattr(estado, "estado_menu", guardados[0]),
                                 setattr(self.carga, "_uso", guardados[1]),
                                 setattr(self.carga, "_carga_recientes", guardados[2])))
        estado.estado_menu = lambda: {"modelos": [
            {"id": "modelo-a", "activo": True, "nombre": "modelo-a", "ram_gib": 2.0}]}
        self.carga._uso = lambda _ident: {"usuarios": [], "en_vuelo": 0, "sesiones": 0}
        self.carga._carga_recientes = lambda: {}

        with mock.patch.object(rutas, "estado", lambda nombre: os.path.join(bloqueo, nombre)):
            self.assertIsNone(retencion.ultimo_uso("modelo-a"))  # el aviso no tumba la guardia
            cargados = self.carga._cargados()  # completa aunque el log no se pueda escribir
        self.assertEqual([m["id"] for m in cargados], ["modelo-a"])
        self.assertIsNone(cargados[0]["ultimo_uso"])

    def test_uso_danado_en_liberacion_automatica_se_anota_una_sola_vez(self):
        """La liberación automática anota el registro de uso dañado una sola línea por
        modelo, aunque `_cargados()` se lea en varias vueltas del bucle."""
        from gestor_modelos import estado

        carpeta = os.path.join(os.environ["GESTOR_PRUEBA"], "uso")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "danado-a8.json"), "w", encoding="utf-8") as f:
            f.write("{roto")

        guardados = (estado.estado_menu, self.carga._uso, self.carga._carga_recientes,
                     self.carga.diagnostico, self.carga._liberar)
        self.addCleanup(lambda: (setattr(estado, "estado_menu", guardados[0]),
                                 setattr(self.carga, "_uso", guardados[1]),
                                 setattr(self.carga, "_carga_recientes", guardados[2]),
                                 setattr(self.carga, "diagnostico", guardados[3]),
                                 setattr(self.carga, "_liberar", guardados[4])))

        estado.estado_menu = lambda: {"modelos": [
            {"id": "objetivo", "activo": True, "nombre": "objetivo", "ram_gib": 2.0},
            {"id": "danado-a8", "activo": True, "nombre": "danado-a8", "ram_gib": 2.0}]}
        self.carga._uso = lambda _ident: {"usuarios": [], "en_vuelo": 0, "sesiones": 0}
        self.carga._carga_recientes = lambda: {}
        self.carga.diagnostico = lambda i, contexto=None, **_: {"cabe_ahora": False, "motivo": "no cabe"}
        self.carga._liberar = lambda ident, cand, paso, *, automatico=False: {"efectos": [f"«{ident}» parado"]}

        with self.assertRaises(self.carga._Fallo):
            self.carga._liberar_para_caber("objetivo", {"contexto": 16384, "contexto_origen": "pedido"},
                                           lambda **_: None)

        ruta_log = rutas.estado("retencion.log")
        lineas = open(ruta_log, encoding="utf-8").read().splitlines() if os.path.isfile(ruta_log) else []
        self.assertEqual(len([l for l in lineas if "danado-a8" in l]), 1)

    def test_diagnostico_no_declara_cabe_sin_medida(self):
        """Negativo: sin medida no se declara que cabe (ni None como True)."""
        from gestor_modelos import sondas

        guardadas = (self.carga._catalogo, self.carga._fila, self.carga._activo, self.carga._cargados)
        self.addCleanup(lambda: (setattr(self.carga, "_catalogo", guardadas[0]),
                                 setattr(self.carga, "_fila", guardadas[1]),
                                 setattr(self.carga, "_activo", guardadas[2]),
                                 setattr(self.carga, "_cargados", guardadas[3])))
        self.carga._catalogo = lambda: {"modelo-a": {"motor": "omlx"}}
        self.carga._fila = lambda ident: {"contexto_configurado": 8192, "contexto_maximo_modelo": 32768,
                                          "contexto_max_ahora": 8192, "contexto_max_absoluto": 32768,
                                          "memoria": {}}
        self.carga._activo = lambda ident: {"activo": False, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: []
        guardada = sondas.prevision_para_carga
        self.addCleanup(setattr, sondas, "prevision_para_carga", guardada)
        sondas.prevision_para_carga = lambda *a: {
            "error": None, "arranque_bloqueado": {"bloqueado": False},
            "evaluaciones": [{"contexto": 8192, "cabe_ahora": None, "puede_cargar": True}]}
        diag = self.carga.diagnostico("modelo-a")
        self.assertEqual(diag["bloqueos"][0]["codigo"], "memoria")
        self.assertIsNot(diag.get("cabe_ahora"), True)

    def test_descarga_automatica_sin_medida_no_descarga_nada(self):
        """Negativo: sin medida la descarga automática se detiene y no libera nada."""
        guardadas = (self.carga.diagnostico, self.carga._cargados, self.carga._liberar)
        self.addCleanup(lambda: (setattr(self.carga, "diagnostico", guardadas[0]),
                                 setattr(self.carga, "_cargados", guardadas[1]),
                                 setattr(self.carga, "_liberar", guardadas[2])))
        self.carga.diagnostico = lambda ident, contexto=None: {"cabe_ahora": None}
        self.carga._cargados = lambda: [{"id": "ocioso", "ultimo_uso": 5}]
        llamadas = []
        self.carga._liberar = lambda ident, fila, paso, *, automatico=False: llamadas.append(ident) or {}
        with self.assertRaises(self.carga._Fallo) as fallo:
            self.carga._liberar_para_caber("objetivo", {"contexto": 16384, "contexto_origen": "pedido"},
                                           lambda **_: None)
        self.assertEqual(llamadas, [])
        self.assertEqual(fallo.exception.error["codigo"], "memoria")
        self.assertIn("no se puede medir", fallo.exception.error["mensaje"])

    def test_liberar_rechaza_sesiones_sin_peticiones_en_vuelo(self):
        """Una sesión abierta sin petición en vuelo también impide liberar (gate de `_liberar`)."""
        guardada = self.carga._activo
        self.addCleanup(setattr, self.carga, "_activo", guardada)
        self.carga._activo = lambda ident: {"activo": True, "en_vuelo": 0, "sesiones": 1, "usuarios": ["omp"],
                                            "programas": [{"programa": "omp", "contesta": False}]}
        with mock.patch.object(self.carga, "_orden") as orden:
            for automatico in (False, True):
                r = self.carga._liberar("modelo-a", {"nombre": "Modelo de prueba"},
                                        lambda **_: None, automatico=automatico)
                self.assertEqual(r["error"]["codigo"], "en-uso")
                orden.assert_not_called()

    def preparar(self, *args, diag=None, **kwargs):
        self.carga.diagnostico = lambda ident, contexto=None, **_: diag or diagnostico_falso()
        return self.carga.preparar(*args, **kwargs)

    def _ficha(self, **otro) -> dict:
        """Un Mac de 128 GB con 76,4 en uso: quedan 19,6 y el modelo pide 71,7."""
        return {"contexto_configurado": 8192, "contexto_maximo_modelo": 32768, "contexto_max_ahora": None,
                "contexto_max_absoluto": 32768, "necesita_gib": 71.7, "motivo": "necesita 71,7 GB y quedan 19,6 bajo el techo",
                "memoria": {"techo_gib": 104.0, "wired_gib": 76.4, "reservas": {"sistema_gib": 8.0}}, **otro}

    def _mundo(self, cargados: list[dict]):
        """Lo que hay encendido, con peticiones que van acabando, y lo que se apaga en `self.parados`."""
        from gestor_modelos import memoria, retencion, sondas
        self.parados, self.hechos, por_id = [], [], {c["id"]: c for c in cargados}

        def cabe(*_a, **_k) -> bool:
            return 19.6 + sum(por_id[p]["gib"] for p in self.parados) >= 71.7

        def activo(ident):
            m = por_id.get(ident) or {}
            vivas = m.get("respuestas") or []
            return {"activo": ident in por_id and ident not in self.parados, "propio": True, "usuarios": m.get("usuarios") or [],
                    "sesiones": m.get("sesiones") or 0, "en_vuelo": vivas.pop(0) if vivas else 0}

        def orden(argv, timeout=0):
            self.hechos.append(tuple(argv))
            if argv[1] in por_id:
                self.parados.append(argv[1])
            return mock.Mock(stdout="", stderr="", returncode=0)
        fichas = {**{i: {"motor": "splash", "nombre": i.title()} for i in por_id}, "grande": {"motor": "omlx", "nombre": "Mistral"}}
        for objetivo, nombre, valor in (
                (self.carga, "_catalogo", lambda: fichas), (memoria, "catalogo", lambda: fichas),
                (self.carga, "_fila", lambda ident: self._ficha()), (self.carga, "_activo", activo),
                (self.carga, "salud_instancias", dict), (self.carga, "_orden", orden), (self.carga, "_wired", lambda: None),
                (self.carga, "_cargados", lambda: [c for c in cargados if c["id"] not in self.parados]),
                (self.carga.time, "sleep", lambda s: None), (retencion, "ultimo_uso", lambda i: (por_id.get(i) or {}).get("ultimo_uso")),
                (retencion, "de", lambda i: {"mantener": (por_id.get(i) or {}).get("fijado", False)}),
                (sondas, "prevision_para_carga", lambda i, m, c: {"error": None, "arranque_bloqueado": {}, "evaluaciones": [
                    {"contexto": c, "cabe_ahora": cabe(), "puede_cargar": cabe(), "motivo": self._ficha()["motivo"]}]})):
            parche = mock.patch.object(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    @staticmethod
    def _encendido(ident, gib, **otro) -> dict:
        return {"id": ident, "nombre": ident.title(), "gib": gib, "usuarios": ["mcode"], "sesiones": 1, "en_vuelo": 0, "fijado": False,
                "ultimo_uso": 5, "hora_carga": None, **otro}

    def test_para_hacer_sitio_se_dice_que_se_apaga_y_que_se_pierde(self):
        """Un modelo que un programa tiene abierto y no está contestando se puede apagar: es lo que pasa cuando otro lo pide."""
        self._mundo([self._encendido("qwen", 60.0, en_vuelo=2), self._encendido("pequeno", 3.0, ultimo_uso=1)])
        sal = self.carga.preparar("cargar", "grande")
        self.assertEqual((sal["estado"], [m["id"] for m in sal["apagar"]]), ("preparado", ["qwen"]), "el pequeño no hace falta")
        self.assertIn("Se apagará Qwen y quedarán libres 60 GB", " ".join(sal["efectos"]))
        self.assertIn("Brida espera a que acabe", " ".join(sal["efectos"]))
        sin_nadie = self.carga._huella("cargar", "grande", 8192)
        self.assertNotEqual(sal["confirmacion"]["huella"], sin_nadie, "se confirma también lo que se apaga")

    def test_si_no_cabe_por_lo_que_ocupa_uno_parado_se_ofrece_apagar_ese(self):
        """Uno pequeño entra bajo el techo final, pero lo ya ocupado pasa del límite: basta con apagar uno, y se dice."""
        from gestor_modelos import sondas
        self._mundo([self._encendido("qwen", 60.0)])
        ficha = self._ficha(necesita_gib=5.0, memoria={"techo_gib": 104.0, "wired_gib": 88.0, "reservas": {"sistema_gib": 8.0}})
        prevision = {"error": None, "arranque_bloqueado": {}, "wired_gib": 32.0, "techo_wired_gib": 85.3, "techo_resultante_gib": 104.0,
                     "evaluaciones": [{"contexto": 8192, "pedira_gib": 5.0, "cabe_ahora": True, "puede_cargar": True, "motivo": None}]}
        with mock.patch.object(self.carga, "_fila", lambda ident: ficha), \
                mock.patch.object(sondas, "prevision_para_carga", lambda *a: prevision):
            sal = self.carga.preparar("cargar", "grande")
        self.assertEqual((sal["estado"], [m["id"] for m in sal["apagar"]], sal["error"]), ("preparado", ["qwen"], None))

    def test_a_otro_contexto_tambien_cuenta_lo_que_ocupara_uno_en_reposo(self):
        """La guardia ve sitio porque el otro ha soltado sus pesos. Se dice que hay que apagarlo y cuánto llegaría a ocupar."""
        from gestor_modelos import sondas
        self._mundo([{**self._encendido("qwen", 0.9), "al_usar_gib": 36.0, "en_reposo": True}])
        prevision = {"error": None, "arranque_bloqueado": {}, "wired_gib": 4.0, "techo_wired_gib": 85.3, "techo_resultante_gib": 104.0,
                     "evaluaciones": [{"contexto": 4096, "pedira_gib": 60.0, "cabe_ahora": True, "puede_cargar": True, "motivo": None}]}
        for quedan, apagar in ((56.0, ["qwen"]), (70.0, [])):
            ficha = self._ficha(necesita_gib=60.0, cabe_ahora=True, apagar=[], motivo=None, memoria={
                "techo_gib": 104.0, "wired_gib": 4.1, "quedan_para_modelos_gib": quedan, "reservas": {"sistema_gib": 8.0}})
            with self.subTest(quedan), mock.patch.object(self.carga, "_fila", lambda ident, ficha=ficha: dict(ficha)), \
                    mock.patch.object(sondas, "prevision_para_carga", lambda *a: prevision):
                sal = self.carga.preparar("cargar", "grande", 4096)
                self.assertEqual((sal["estado"], [m["id"] for m in sal["apagar"]]), ("preparado", apagar))
        frase = self.carga._frase_se_apaga({"nombre": "Qwen", "gib": 0.9, "al_usar_gib": 36.0, "en_reposo": True})
        self.assertIn("en reposo ocupa 0,9 GB, pero al contestar puede llegar a 36 GB", frase)

    def test_se_ofrece_apagar_el_mismo_que_nombra_el_inventario(self):
        """Parados ocupan poco y la guardia ve sitio, pero tienen reservado el suyo: Brida apagaría uno sin haberlo dicho."""
        from gestor_modelos import sondas
        self._mundo([self._encendido("qwen", 1.4), self._encendido("pequeno", 1.0)])
        prevision = {"error": None, "arranque_bloqueado": {}, "wired_gib": 6.0, "techo_wired_gib": 85.3, "techo_resultante_gib": 104.0,
                     "evaluaciones": [{"contexto": 8192, "pedira_gib": 60.0, "cabe_ahora": True, "puede_cargar": True, "motivo": None}]}
        memoria = {"techo_gib": 104.0, "wired_gib": 6.0, "reservas": {"sistema_gib": 8.0}}
        for apagar, cabe in ((["qwen"], False), ([], True)):
            ficha = self._ficha(necesita_gib=60.0, cabe_ahora=cabe, apagar=apagar, motivo="no hay sitio", memoria=memoria)
            with self.subTest(apagar), mock.patch.object(self.carga, "_fila", lambda ident, ficha=ficha: dict(ficha)), \
                    mock.patch.object(sondas, "prevision_para_carga", lambda *a: prevision):
                sal = self.carga.preparar("cargar", "grande")
                self.assertEqual((sal["estado"], [m["id"] for m in sal["apagar"]], sal["diagnostico"]["cabe_ahora"]),
                                 ("preparado", apagar, cabe))

    def test_lo_que_la_persona_mantiene_encendido_no_se_ofrece(self):
        self._mundo([self._encendido("qwen", 60.0, fijado=True)])
        sal = self.carga.preparar("cargar", "grande")
        self.assertEqual((sal["estado"], sal["apagar"]), ("fallo", []))

    def test_la_barra_de_menus_apaga_solo_lo_que_la_persona_acepto(self):
        self._mundo([self._encendido("qwen", 60.0)])
        impide, apagados = self.carga.apagar_para_encender("grande", ["otro"])
        self.assertIn("Qwen", impide)
        self.assertEqual((apagados, self.parados), ([], []), "con uno sin aceptar no se apaga ninguno")
        impide, apagados = self.carga.apagar_para_encender("grande", ["qwen"])
        self.assertEqual((impide, [m["id"] for m in apagados], self.parados), (None, ["qwen"], ["qwen"]))

    def test_la_barra_de_menus_de_principio_a_fin(self):
        """Las dos órdenes que da la barra, por el CLI entero: qué se apagaría y, al aceptarlo, apagarlo y cargar."""
        import contextlib
        import importlib.machinery
        import importlib.util
        import io
        cargador = importlib.machinery.SourceFileLoader("control_carga", str(Path(__file__).parents[2] / "bin/modelos-control"))
        control = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(control)
        self._mundo([self._encendido("qwen", 60.0)])
        encendidos = []

        def orden(*argv) -> tuple[int, str]:
            salida = io.StringIO()
            with mock.patch.object(sys, "argv", ["modelos-control", *argv]), mock.patch.object(control, "_puerta", lambda: None), \
                    mock.patch.object(control, "catalogo", lambda: {"grande": {"propio": True, "puerto": 9001}}), \
                    mock.patch.object(control, "cargar", encendidos.append), contextlib.redirect_stdout(salida):
                return control.main() or 0, salida.getvalue()
        codigo, texto = orden("modelo", "cargar", "grande", "--json")
        self.assertEqual((codigo, [m["id"] for m in json.loads(texto)["apagar"]]), (0, ["qwen"]))
        self.assertEqual((self.parados, encendidos), ([], []), "preguntar no hace nada")
        self.assertEqual(orden("cargar", "grande", "--apagando", "otro")[0], 1)
        self.assertEqual((self.parados, encendidos), ([], []))
        with mock.patch.object(control, "servicio_activo", lambda spec: True):
            self.assertEqual(orden("cargar", "grande", "--apagando", "qwen"), (0, ""))
        self.assertEqual((self.parados, encendidos), (["qwen"], ["grande"]))
        # Y si no llega a encenderse, el que se apagó vuelve.
        self.parados.clear()
        with mock.patch.object(control, "servicio_activo", lambda spec: False), \
                mock.patch.object(self.carga, "_cargar", lambda ident, d, paso: self.parados.remove(ident) or {"estado": "aplicado"}):
            codigo, texto = orden("cargar", "grande", "--apagando", "qwen")
        self.assertEqual((codigo, self.parados), (1, []))
        self.assertIn("Qwen está encendido otra vez", texto)
        # Uno que al arrancar cambia de puerto está encendido: no se deshace la carga.
        with mock.patch.object(control, "servicio_activo", lambda spec: spec["puerto"] == 9002), \
                mock.patch.object(control.registro_puertos, "puerto_vigente", lambda ident, puerto: 9002):
            self.assertEqual(orden("cargar", "grande", "--apagando", "qwen"), (0, ""))
        self.assertEqual(self.parados, ["qwen"])

    def test_al_confirmar_espera_a_que_acabe_apaga_y_carga(self):
        self._mundo([self._encendido("qwen", 60.0, respuestas=[1, 1])])
        d, pasos = self.carga.diagnostico("grande"), []
        self.assertEqual([m["id"] for m in d["apagar"]], ["qwen"])
        self.carga._catalogo()   # el doble de `_activo` gasta una respuesta por consulta
        efectos = self.carga._liberar_para_caber("grande", d, lambda **c: pasos.append(c.get("paso")), acordados=["qwen"])
        self.assertEqual((self.parados, len(efectos)), (["qwen"], 1))
        self.assertIn("esperando a que Qwen termine de contestar", pasos)

    def test_si_no_acaba_no_se_le_corta(self):
        self._mundo([self._encendido("qwen", 60.0, respuestas=[1] * 50)])
        with mock.patch.object(self.carga, "ESPERA_A_QUE_ACABE_S", 0), self.assertRaises(self.carga._Fallo) as fallo:
            self.carga._liberar_para_caber("grande", {}, lambda **_: None, acordados=["qwen"])
        self.assertEqual((fallo.exception.error["codigo"], self.parados), ("en-uso", []))

    def _confirmada(self, cargar, *, aceptados=("qwen",), encender=None) -> tuple[dict, list[str]]:
        """Lo que hace el trabajo de cargar «grande» con esos modelos aceptados: su registro al acabar y qué se ha encendido.
        `cargar` responde al encender «grande» y `encender`, al volver a encender los demás."""
        from gestor_modelos import trabajos
        encendidos = []

        def cargar_uno(ident, d, paso):
            encendidos.append(ident)
            self.hechos.append(("cargar", ident))
            if ident == "grande":
                return cargar()
            r = encender(ident) if encender else {"estado": "aplicado"}
            if not r.get("error"):
                self.parados.remove(ident)
            return r
        d = self.carga.diagnostico("grande")
        meta = {"accion": "cargar", "modelo": "grande", "contexto_origen": "elegido", "apagar": list(aceptados)}
        jid = trabajos.registrar(self.carga.TIPO, meta)["id"]
        self.assertFalse(d["bloqueos"])
        with mock.patch.object(self.carga, "_cargar", cargar_uno), mock.patch.object(self.carga, "_muralla_carga", lambda *a, **k: None), \
                mock.patch.object(self.carga, "_degradar_trabajo", lambda *a, **k: None):
            self.carga.ejecutar_trabajo(jid)
        return trabajos.leer(jid), encendidos

    def test_si_el_segundo_no_arranca_vuelve_a_encenderse_el_que_se_apago(self):
        def revienta():
            raise ValueError("algo imprevisto")
        for nombre, cargar in (("no arranca", lambda: {"error": {"codigo": "timeout", "mensaje": "no terminó de arrancar"}}),
                               ("no cabe", lambda: {"error": {"codigo": "memoria", "mensaje": "no cabe"}}),
                               ("imprevisto", revienta)):
            with self.subTest(nombre):
                self._mundo([self._encendido("qwen", 60.0)])
                t, encendidos = self._confirmada(cargar)
                self.assertEqual((t["estado"], encendidos, self.parados), ("fallido", ["grande", "qwen"], []))
                self.assertIn("Qwen está encendido otra vez", t["meta"]["error"]["mensaje"])
                # Al agotar su plazo puede seguir cargando sin contestar todavía: se para antes, o no cabrían los dos.
                self.assertEqual(self.hechos, [("descargar", "qwen"), ("cargar", "grande"), ("descargar", "grande"), ("cargar", "qwen")])

    def test_si_arranca_no_se_enciende_nada_mas(self):
        self._mundo([self._encendido("qwen", 60.0)])
        t, encendidos = self._confirmada(lambda: {"estado": "aplicado", "efectos": []})
        self.assertEqual((t["estado"], encendidos, self.parados), ("completado", ["grande"], ["qwen"]))

    def test_si_tampoco_vuelve_el_primero_se_dice(self):
        self._mundo([self._encendido("qwen", 60.0)])
        t, _ = self._confirmada(lambda: {"error": {"codigo": "timeout", "mensaje": "no terminó de arrancar"}},
                                encender=lambda _i: {"error": {"codigo": "memoria", "mensaje": "x"}})
        self.assertIn("Tampoco se ha podido volver a encender Qwen", t["meta"]["error"]["mensaje"])

    def test_el_que_arranco_y_no_responde_se_para_antes_de_volver_al_otro(self):
        self._mundo([self._encendido("qwen", 60.0), self._encendido("grande", 0, sesiones=0, usuarios=[])])
        self.parados.append("grande")

        def sin_respuesta():
            self.parados.remove("grande")   # quedó encendido, ocupando su memoria
            return {"error": {"codigo": "sin-respuesta", "mensaje": "arrancó pero no respondió"}}
        _, encendidos = self._confirmada(sin_respuesta)
        self.assertEqual((encendidos, self.parados), (["grande", "qwen"], ["grande"]))

    def test_nadie_apaga_un_modelo_en_uso_que_la_persona_no_acepto(self):
        """Quien carga sin preguntar (un diagnóstico, una reparación) o acepta otro: no se apaga ninguno, ni el aceptado."""
        for aceptados in ((), ("otro",)):
            with self.subTest(aceptados=aceptados):
                self._mundo([self._encendido("qwen", 60.0), self._encendido("otro", 3.0)])
                t, encendidos = self._confirmada(lambda: {"estado": "aplicado"}, aceptados=aceptados)
                self.assertEqual((t["estado"], encendidos, self.parados), ("fallido", [], []))
        self.assertIn("Qwen", t["meta"]["error"]["mensaje"])
        # Con uno que nadie usa y que basta, sigue pudiendo cargar, aunque el que está en uso sea más antiguo.
        self._mundo([self._encendido("qwen", 60.0, ultimo_uso=1), self._encendido("ocioso", 55.0, usuarios=[], sesiones=0, ultimo_uso=9)])
        t, encendidos = self._confirmada(lambda: {"estado": "aplicado"}, aceptados=())
        self.assertEqual((t["estado"], encendidos, self.parados), ("completado", ["grande"], ["ocioso"]))
        with mock.patch.object(self.carga, "_lanzar_trabajador", lambda jid: mock.Mock(pid=1)):
            from gestor_modelos import trabajos
            solo = self.carga.iniciar("cargar", "grande", self.carga.diagnostico("grande"))
            self.assertEqual(trabajos.leer(solo["job_id"])["meta"]["apagar"], [])

    def test_con_dos_que_apagar_se_espera_a_los_dos_antes_de_tocar_ninguno(self):
        for por_la_barra in (True, False):
            with self.subTest(por_la_barra=por_la_barra):
                self._mundo([self._encendido("uno", 30.0), self._encendido("dos", 30.0, respuestas=[1] * 90)])
                with mock.patch.object(self.carga, "ESPERA_A_QUE_ACABE_S", 0):
                    if por_la_barra:
                        self.assertIn("sigue contestando", self.carga.apagar_para_encender("grande", ["uno", "dos"])[0])
                    else:
                        self._confirmada(lambda: {"estado": "aplicado"}, aceptados=("uno", "dos"))
                self.assertEqual(self.parados, [])

    def test_con_el_motor_bloqueado_no_se_ofrece_apagar_a_nadie(self):
        self._mundo([self._encendido("qwen", 60.0)])
        with mock.patch("gestor_modelos.estado._motores_bloqueados", lambda: {"omlx": "vetado"}):
            sal = self.carga.preparar("cargar", "grande")
        self.assertEqual((sal["estado"], sal["error"]["mensaje"]), ("fallo", "vetado"))

    def test_lo_fijado_despues_de_aceptarlo_no_se_apaga(self):
        self._mundo([self._encendido("qwen", 60.0, fijado=True)])
        self.assertEqual(self.carga.apagar_acordado("qwen")["error"]["codigo"], "fijado")
        self.assertEqual(self.parados, [])

    def test_lo_que_se_apaga_seguro_no_se_repite_como_posible(self):
        self._mundo([self._encendido("qwen", 60.0, usuarios=[], sesiones=0), self._encendido("pequeno", 3.0, usuarios=[], sesiones=0,
                                                                                              ultimo_uso=9)])
        sal = self.carga.preparar("cargar", "grande")
        self.assertEqual(([m["id"] for m in sal["apagar"]], [m["id"] for m in sal["liberables"]]), (["qwen"], ["pequeno"]))

    def test_quien_habla_con_el_motor_sin_pasar_por_el_gestor_tambien_cuenta(self):
        """Splash o MLX no dicen si están contestando: lo dice que alguien siga conectado a su puerto."""
        from gestor_modelos import procesos
        libre = {"activo": True, "propio": True, "puerto": 9911, "usuarios": [], "sesiones": 0, "en_vuelo": 0}
        for ranuras, conectado, esperado in ((None, True, True), (None, False, False), ([{"is_processing": True}], False, True),
                                             ([{"is_processing": False}], True, False)):
            with self.subTest(ranuras=ranuras, conectado=conectado), mock.patch.object(self.carga, "_activo", lambda i: libre), \
                    mock.patch.object(self.carga, "_get", lambda p, r, espera=3.0: ranuras if r == "/slots" else {"status": "ok"}), \
                    mock.patch.object(procesos, "con_clientes", lambda p: conectado and p == 9911):
                self.assertEqual(self.carga.contestando("qwen"), esperado)

    def _en_uso(self, carga, *, conectado=False):
        """«modelo-a» con ese uso, y lo que se apaga de verdad en `self.ordenes`. `carga` se puede cambiar entre medias."""
        from gestor_modelos import procesos
        self.ordenes, self.sueltan = [], mock.Mock(return_value=True)
        base = {"activo": True, "propio": True, "puerto": 9911, "usuarios": [], "programas": [], "sesiones": 0, "en_vuelo": 0}

        def orden(argv, timeout=0):
            self.ordenes.append(argv)
            carga["activo"] = False
            return mock.Mock(stdout="", stderr="", returncode=0)
        for objetivo, nombre, valor in (
                (self.carga, "_activo", lambda i: {**base, **carga}), (self.carga, "_get", lambda *a, **k: None),
                (self.carga, "_cargados", lambda: []), (self.carga, "_wired", lambda: None), (self.carga, "_orden", orden),
                (self.carga, "_catalogo", lambda: {"modelo-a": {"nombre": "Modelo de prueba"}}),
                (self.carga, "_lo_sueltan", self.sueltan), (procesos, "con_clientes", lambda p: conectado)):
            parche = mock.patch.object(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        parche = mock.patch("gestor_modelos.estado.nombre_dicho", lambda i: "Modelo de prueba")
        parche.start()
        self.addCleanup(parche.stop)

    OMP_CONTESTA = {"usuarios": ["omp"], "programas": [{"programa": "omp", "contesta": True}], "en_vuelo": 2, "sesiones": 1}
    HERMES_ABIERTO = {"usuarios": ["programar"], "programas": [{"programa": "programar", "contesta": False}], "sesiones": 1}

    def test_parar_uno_en_uso_dice_a_quien_se_corta_y_no_para_nada(self):
        juntos = {"usuarios": ["omp", "programar"], "en_vuelo": 1, "sesiones": 2,
                  "programas": self.OMP_CONTESTA["programas"] + self.HERMES_ABIERTO["programas"]}
        recibe, abierto = "{} está recibiendo una respuesta.", "{} lo tiene abierto, sin pedir nada ahora."
        casos = (
            (self.OMP_CONTESTA, False, [recibe.format("OMP")], "Lo que esté a medias se corta."),
            (self.HERMES_ABIERTO, False, [abierto.format("Hermes")], "Si se vuelve a usar, tendrá que cargarse otra vez."),
            (juntos, False, [recibe.format("OMP"), abierto.format("Hermes")], "Lo que esté a medias se corta."),
            ({}, True, [recibe.format("Un programa")], "Lo que esté a medias se corta."),
            # Hermes no ha pedido nada: quien recibe la respuesta habla con el motor directamente.
            (self.HERMES_ABIERTO, True, [recibe.format("Un programa"), abierto.format("Hermes")], "Lo que esté a medias se corta."),
            ({}, False, [], None),
        )
        for carga, conectado, frases, consecuencia in casos:
            with self.subTest(frases=frases):
                self._en_uso(dict(carga), conectado=conectado)
                sal = self.carga.preparar("liberar", "modelo-a")
                self.assertEqual((sal["estado"], sal["error"]), ("preparado", None))
                self.assertEqual([p["mensaje"] for p in sal["confirmacion"]["interrumpir"]], frases)
                self.assertEqual(sal["consecuencia"], consecuencia)
                self.assertEqual(sal["pierden"], frases + ([consecuencia] if consecuencia else []))
                self.assertEqual(self.ordenes, [])

    def test_un_motor_colgado_tambien_se_puede_parar(self):
        """Sigue en su puerto y no dice su salud: no está listo para usarse, pero ocupa memoria. El de otro programa no se toca."""
        from gestor_modelos import procesos
        for escucha, suyo, conectado, para in ((True, True, False, True), (True, True, True, True), (False, True, False, False),
                                               (True, False, False, False)):
            with self.subTest(escucha=escucha, suyo=suyo, conectado=conectado):
                self._en_uso({"activo": False}, conectado=conectado)
                with mock.patch.object(procesos, "escucha", lambda p: escucha and not self.ordenes), \
                        mock.patch.object(self.carga.registro_puertos, "es_su_servidor", lambda *a, **k: (suyo, None)):
                    sal = self.carga.preparar("liberar", "modelo-a")
                    self.assertEqual(sal["error"] and sal["error"]["codigo"], None if para else "no-cargado")
                    cortes = sal["confirmacion"]["interrumpir"]
                    self.assertEqual([c["contesta"] for c in cortes], [True] if conectado else [])
                    r = self.carga._liberar("modelo-a", {}, lambda **_: None, interrumpir=cortes)
                    self.assertEqual((r["estado"], self.ordenes), ("aplicado", [["descargar", "modelo-a"]] if para else []))
                    self.ordenes.clear()
                    self.carga._liberar("modelo-a", {}, lambda **_: None, automatico=True)
                    self.assertEqual(self.ordenes, [], "lo que Brida hace sola sigue mirando solo lo que está encendido")

    def test_el_permiso_cambia_la_huella_y_sin_nadie_es_la_de_siempre(self):
        huellas = set()
        for carga in ({}, self.OMP_CONTESTA, self.HERMES_ABIERTO, {**self.OMP_CONTESTA, "programas": [{"programa": "omp", "contesta": False}],
                                                                   "en_vuelo": 0}):
            self._en_uso(dict(carga))
            huellas.add(self.carga.preparar("liberar", "modelo-a")["confirmacion"]["huella"])
        self.assertEqual(len(huellas), 4)
        self.assertIn(self.carga._huella("liberar", "modelo-a", None), huellas)

    def test_al_parar_solo_se_corta_a_quien_se_acepto(self):
        """La última mirada, justo antes de apagarlo: es la que cierra la carrera."""
        omp, omp_abierto, hermes = ([{"programa": quien, "contesta": contesta}] for quien, contesta in
                                    (("omp", True), ("omp", False), ("programar", False)))
        for carga, permiso, para in (
                (self.OMP_CONTESTA, (), False), (self.OMP_CONTESTA, omp_abierto, False), (self.OMP_CONTESTA, hermes, False),
                (self.OMP_CONTESTA, omp, True), (self.HERMES_ABIERTO, (), False), (self.HERMES_ABIERTO, omp, False),
                (self.HERMES_ABIERTO, hermes, True), ({}, omp, True), ({}, (), True)):
            with self.subTest(carga=carga.get("programas"), permiso=permiso):
                self._en_uso(dict(carga))
                r = self.carga._liberar("modelo-a", {}, lambda **_: None, interrumpir=permiso)
                self.assertEqual((r.get("error") or {}).get("codigo"), None if para else "en-uso")
                self.assertEqual(self.ordenes, [["descargar", "modelo-a"]] if para else [])

    def test_el_que_solo_lo_tenia_abierto_y_pide_algo_en_ese_instante_no_se_corta(self):
        """Entre la última mirada y apagarlo decide el programa, con su cerrojo. Al que se aceptó cortar no se le pregunta."""
        self._en_uso(dict(self.HERMES_ABIERTO))
        self.sueltan.return_value = False
        r = self.carga._liberar("modelo-a", {}, lambda **_: None, interrumpir=[{"programa": "programar", "contesta": False}])
        self.assertEqual((r["error"]["codigo"], self.ordenes), ("en-uso", []))
        self.assertIn("está contestando a Hermes", r["error"]["mensaje"])
        self.sueltan.assert_called_once_with("modelo-a", salvo=[])
        self._en_uso(dict(self.OMP_CONTESTA))
        self.carga._liberar("modelo-a", {}, lambda **_: None, interrumpir=[{"programa": "omp", "contesta": True}])
        self.sueltan.assert_called_once_with("modelo-a", salvo=["omp"])

    def test_lo_que_brida_hace_sola_no_corta_aunque_llegue_un_permiso(self):
        for carga in (self.OMP_CONTESTA, self.HERMES_ABIERTO):
            with self.subTest(carga["programas"]):
                self._en_uso(dict(carga))
                r = self.carga._liberar("modelo-a", {}, lambda **_: None, automatico=True, interrumpir=carga["programas"])
                self.assertEqual((r["error"]["codigo"], self.ordenes), ("en-uso", []))

    def test_reiniciar_lo_que_contesta_tambien_lo_dice_y_cargar_no_habla_de_parar(self):
        """El diagnóstico entero, el de «Reiniciar» y «Cargar», sabe lo mismo que el de «Parar»."""
        self._mundo([self._encendido("qwen", 60.0)])
        carga = {"activo": True, "propio": True, "puerto": 9911, "usuarios": [], "programas": [], "sesiones": 0, "en_vuelo": 0}
        with mock.patch.object(self.carga, "_activo", lambda i: carga), \
                mock.patch.object(self.carga, "contestando", lambda i, c=None: True):
            reiniciar, cargar = self.carga.preparar("reiniciar", "grande"), self.carga.preparar("cargar", "grande")
        self.assertEqual([p["mensaje"] for p in reiniciar["confirmacion"]["interrumpir"]], ["Un programa está recibiendo una respuesta."])
        self.assertEqual((cargar["confirmacion"]["interrumpir"], cargar["consecuencia"]), ([], None))

    def test_al_reiniciar_tampoco_se_apaga_otro_en_uso_que_la_persona_no_acepto(self):
        """La pregunta dice que Qwen se apaga. Si aparece después, el trabajo se niega antes de tocar nada."""
        self._mundo([self._encendido("qwen", 60.0)])
        sal = self.carga.preparar("reiniciar", "grande")
        self.assertIn("Se apagará Qwen", " ".join(sal["pierden"]))
        d = self.carga.diagnostico("grande")
        for acordados, estado in (((), "fallido"), (["qwen"], "completado")):
            with self.subTest(acordados), mock.patch.object(self.carga, "_lanzar_trabajador", lambda jid: mock.Mock(pid=1)), \
                    mock.patch.object(self.carga, "_cargar", lambda *a: {"estado": "aplicado", "efectos": []}), \
                    mock.patch.object(self.carga, "_muralla_carga", lambda **k: None):
                trabajo = self.carga.iniciar("reiniciar", "grande", d, acordados=acordados)
                self.assertEqual(self.carga.ejecutar_trabajo(trabajo["job_id"])["estado"], estado)
                if estado == "fallido":
                    self.assertEqual((self.carga.estado(trabajo["job_id"])["error"]["codigo"], self.hechos), ("en-uso", []))

    def test_quien_lo_usa_se_lee_programa_a_programa(self):
        from gestor_modelos import util
        salud = {"omp": (1, {"modelo": "qwen", "sesiones": 1, "en_vuelo": 0}), "mcode": (2, {"modelo": "qwen", "sesiones": 1, "en_vuelo": 1}),
                 "programar": (3, {"modelo": "qwen", "sesiones": 0, "en_vuelo": 0}), "dsh": (4, {"modelo": "otro", "sesiones": 3})}
        uso = self.carga._uso("qwen", salud)
        self.assertEqual(util.respuestas_de(salud["mcode"][1], "qwen"), 1)
        self.assertEqual(uso["programas"], [{"programa": "omp", "contesta": False}, {"programa": "mcode", "contesta": True}])
        self.assertEqual(uso["usuarios"], ["omp", "mcode", "programar"])

    def test_al_programa_se_le_pide_que_lo_suelte_solo_si_esta_ocioso(self):
        """Contesta que lo ha soltado, que está contestando (409) o nada a tiempo, que también puede ser que esté contestando."""
        import threading
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        pedidos, contesta, soltar = [], {"codigo": 200}, threading.Event()

        class Programa(BaseHTTPRequestHandler):
            def do_POST(self):
                pedidos.append(self.path)
                if contesta["codigo"] is None:
                    soltar.wait(10)
                    return
                self.send_response(contesta["codigo"])
                self.send_header("Content-Length", "2")
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, *_a):
                pass
        servidor = ThreadingHTTPServer(("127.0.0.1", 0), Programa)
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        self.addCleanup(soltar.set)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        puerto = servidor.server_address[1]
        salud = {"suyo": (puerto, {"modelo": "qwen"}), "de otro": (puerto, {"modelo": "otro"}), "sin salud": (puerto, None)}
        with mock.patch.object(self.carga, "salud_instancias", lambda: salud), mock.patch.object(self.carga, "ESPERA_A_QUE_SUELTE_S", 0.3):
            for codigo, suelto in ((200, True), (409, False), (None, False)):
                contesta["codigo"] = codigo
                with self.subTest(codigo):
                    pedidos.clear()
                    self.assertEqual(self.carga._lo_sueltan("qwen"), suelto)
                    self.assertEqual(pedidos, ["/descargar?si_ocioso=1"], "solo al que lo tiene cargado")
                    self.assertTrue(self.carga._lo_sueltan("qwen", salvo=["suyo"]))
                    self.assertEqual(len(pedidos), 1, "al que se aceptó cortar no se le pregunta")
            servidor.shutdown()
            servidor.server_close()
            self.assertTrue(self.carga._lo_sueltan("qwen"), "un programa que ya no está no lo retiene")

    def test_un_programa_que_empieza_a_contestar_justo_entonces_no_se_corta(self):
        """El programa lo decide con su cerrojo: si ya está contestando otra vez, dice que no y se le sigue esperando."""
        self._mundo([self._encendido("qwen", 60.0)])
        negativas = [False, False, True]
        with mock.patch.object(self.carga, "_lo_sueltan", lambda ident: negativas.pop(0)):
            self.assertIsNone(self.carga.apagar_acordado("qwen", espera_s=60).get("error"))
        self.assertEqual((negativas, self.parados), ([], ["qwen"]))
        with mock.patch.object(self.carga, "_lo_sueltan", lambda ident: False):
            self._mundo([self._encendido("qwen", 60.0)])
            self.assertEqual(self.carga.apagar_acordado("qwen", espera_s=0)["error"]["codigo"], "en-uso")
            self.assertEqual(self.parados, [])

    def test_se_apagan_los_menos_posibles_empezando_por_los_que_nadie_usa(self):
        from gestor_modelos import memoria
        self._mundo([self._encendido("viejo", 10.0, ultimo_uso=1), self._encendido("medio", 30.0, ultimo_uso=2),
                     self._encendido("nuevo", 40.0, ultimo_uso=9)])
        ocupan = {"viejo": 10.0, "medio": 30.0, "nuevo": 40.0}
        for falta, esperado in ((5, ["viejo"]), (25, ["medio"]), (40, ["viejo", "medio"]), (75, ["viejo", "medio", "nuevo"]), (90, [])):
            with self.subTest(falta):
                self.assertEqual(memoria.que_apagar("grande", ocupan, memoria.liberan(ocupan, falta)), esperado)

    def test_preparar_no_ejecuta_ni_registra_trabajo(self):
        from gestor_modelos import trabajos

        antes = [t["id"] for t in trabajos.listar() if t.get("tipo") == "carga_modelo"]
        llamadas = []
        sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                            ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "preparado")
        self.assertEqual(sal["accion"], "cargar")
        self.assertTrue(sal["requiere_confirmacion"])
        self.assertIs(sal["propagacion_remota"], False)
        self.assertEqual(len(sal["confirmacion"]["huella"]), 64)
        self.assertIs(sal["confirmacion"]["confirmado"], False)
        self.assertIsNone(sal["error"])
        despues = [t["id"] for t in trabajos.listar() if t.get("tipo") == "carga_modelo"]
        self.assertEqual([j for j in despues if j not in antes], [])

    def test_la_huella_liga_accion_modelo_y_contexto(self):
        h1 = self.preparar("cargar", "modelo-a")["confirmacion"]["huella"]
        h2 = self.preparar("liberar", "modelo-a")["confirmacion"]["huella"]
        h3 = self.preparar("cargar", "modelo-b")["confirmacion"]["huella"]
        self.assertEqual(len({h1, h2, h3}), 3)

    def test_catalogo_desconocido_explica(self):
        sal = self.carga.preparar("cargar", "no-existe", ejecutar=lambda *a: None)
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "catalogo")
        self.assertIn("no está en el catálogo", sal["error"]["mensaje"])

    def test_accion_desconocida_no_hace_nada(self):
        sal = self.carga.preparar("sincronizar", "modelo-a", ejecutar=lambda *a: None)
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "parametros")

    def test_no_cabe_explica_por_que_y_no_lanza(self):
        diag = diagnostico_falso(cabe=False, max_ahora=None, max_absoluto=None,
                                 motivo="necesita 101.71 GB y quedan 90.8 bajo el techo",
                                 bloqueos=[{"codigo": "memoria", "mensaje": "No cabe: necesita 101.71 GB…"}])
        llamadas = []
        sal = self.preparar("cargar", "hy4-flash", diag=diag, ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "memoria")
        self.assertIn("No cabe", sal["error"]["mensaje"])

    def test_liberar_sin_carga_es_fallo_claro(self):
        sal = self.preparar("liberar", "qwen2.5-0.5b-instruct-4bit", diag=diagnostico_falso(cargado=False))
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "no-cargado")
        self.assertIn("no está cargado", sal["error"]["mensaje"])

    def test_volumen_bloqueado_rechaza_la_carga_confirmada_con_error_claro(self):
        """La orden que usa la interfaz (`carga.preparar`, acción de la app) responde dentro del plazo con el error
        accionable y no lanza ni registra el trabajo cuando el volumen no responde a `open()`."""
        from gestor_modelos import firmas_almacen
        import time

        huella = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit")["confirmacion"]["huella"]
        llamadas = []
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "CODIGO_ABRIR", "import time; time.sleep(30)"):
            inicio = time.monotonic()
            sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                                confirmacion={"confirmado": True, "huella": huella},
                                ejecutar=lambda *a: llamadas.append(a))
        self.assertLess(time.monotonic() - inicio, firmas_almacen.PLAZO_VOLUMEN_S + 2.0)
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "firma")
        self.assertIn("no responde", sal["error"]["mensaje"])
        self.assertIn("macOS pide el permiso", sal["error"]["mensaje"])

    def test_sin_confirmacion_ligada_no_ejecuta(self):
        llamadas = []
        sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                            confirmacion={"confirmado": True, "huella": "otra"},
                            ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "confirmacion")

    def test_sin_firma_obligatoria_no_ejecuta(self):
        from gestor_modelos import firmas

        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        firmas.registrar({"version_contrato": 1, "clave_publica": clave_falsa()})
        huella = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit")["confirmacion"]["huella"]
        llamadas = []
        sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                            confirmacion={"confirmado": True, "huella": huella},
                            ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "firma")
        self.assertIn("firma", sal["error"]["mensaje"])

    def test_firma_invalida_se_rechaza(self):
        from gestor_modelos import firmas

        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        firmas.registrar({"version_contrato": 1, "clave_publica": clave_falsa()})
        huella = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit")["confirmacion"]["huella"]
        llamadas = []
        sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                            confirmacion={"confirmado": True, "huella": huella,
                                          "firma": {"algoritmo": "ecdsa-p256-sha256",
                                                    "fecha": "2026-11-27T00:00:00Z",
                                                    "nonce": "nonce-invalido-0001",
                                                    "valor": base64.b64encode(b"0" * 70).decode()}},
                            ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(llamadas, [])
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "firma")

    def test_limpieza_de_firma_retira_el_estado(self):
        import datetime
        from gestor_modelos import firmas

        self.assertFalse(
            os.path.exists(rutas.estado_firmas(firmas.ESTADO)),
            "la prueba debe partir sin firma registrada en el estado aislado",
        )
        for nombre in ("test_sin_firma_obligatoria_no_ejecuta", "test_firma_invalida_se_rechaza"):
            resultado = unittest.TestResult()
            TestPreparacion(nombre).run(resultado)
            self.assertTrue(resultado.wasSuccessful(), f"{nombre} falló: {resultado.failures}{resultado.errors}")
            self.assertFalse(
                os.path.exists(rutas.estado_firmas(firmas.ESTADO)),
                f"{nombre} dejó {rutas.estado_firmas(firmas.ESTADO)}",
            )
            self.assertFalse(
                os.path.exists(rutas.estado_firmas(firmas.NONCES)),
                f"{nombre} dejó {rutas.estado_firmas(firmas.NONCES)}",
            )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEjecucionConDoble(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga, firmas, rutas

        self.carga = carga
        self._firmas = firmas
        self._diag = carga.diagnostico
        self.addCleanup(setattr, carga, "diagnostico", self._diag)
        limpiar_trabajos_creados(self)
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)

    def _conf(self, preparada):
        """Confirmación firmada (patrón Clave/firma) para la acción de carga `modelo.<accion>`."""
        return _firma_clave.confirmacion(self._firmas, self.clave, f"modelo.{preparada['accion']}",
                                         preparada["confirmacion"]["huella"])

    def confirmar(self, accion, ident, ejecutar, diag=None):
        self.carga.diagnostico = lambda i, contexto=None, **_: diag or diagnostico_falso(ident=ident)
        preparada = self.carga.preparar(accion, ident)
        self.assertIsNone(preparada["error"], preparada.get("error"))
        return self.carga.preparar(accion, ident,
                                   confirmacion=self._conf(preparada),
                                   ejecutar=ejecutar)

    def test_cargar_completa_con_resultado_comprobado(self):
        vistos = []

        def motor(accion, d, paso):
            vistos.append((accion, d["modelo"], d["contexto"]))
            paso(fase="encendiendo", paso="encendiendo el servicio", hechos=1)
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"], "cargado": True,
                    "contexto": d["contexto"], "respuesta_s": 0.4,
                    "efectos": ["«qwen» cargado y respondiendo en el puerto 8817"]}

        sal = self.confirmar("cargar", "qwen2.5-0.5b-instruct-4bit", motor)
        self.assertEqual(vistos, [("cargar", "qwen2.5-0.5b-instruct-4bit", 32768)])
        self.assertEqual(sal["estado"], "aceptado")
        job = sal["job_id"]
        estado = self.carga.estado(job)
        self.assertEqual(estado["tipo"], "carga_modelo")
        self.assertEqual(estado["estado"], "completado")
        self.assertEqual(estado["progreso"]["hechos"], 3)
        self.assertEqual(estado["resultado"]["contexto"], 32768)
        self.assertTrue(estado["resultado"]["cargado"])
        self.assertIsNone(estado["error"])
        # El trabajo aparece en el estado vivo por modelo.
        self.assertIn("qwen2.5-0.5b-instruct-4bit",
                      [m["id"] for m in self.carga.resumen()["modelos"]])

    def test_liberar_es_del_modelo_pedido_y_solo_de_ese(self):
        vistos = []

        def motor(accion, d, paso):
            vistos.append((accion, d["modelo"]))
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"], "cargado": False,
                    "liberado_gib": 2.7, "efectos": ["«qwen» parado; la memoria cableada bajó 2.7 GB"]}

        diag = diagnostico_falso(cargado=True)
        sal = self.confirmar("liberar", "qwen2.5-0.5b-instruct-4bit", motor, diag=diag)
        self.assertEqual(vistos, [("liberar", "qwen2.5-0.5b-instruct-4bit")])
        estado = self.carga.estado(sal["job_id"])
        self.assertEqual(estado["estado"], "completado")
        self.assertEqual(estado["resultado"]["liberado_gib"], 2.7)

    def test_trabajo_de_liberar_revalida_sin_medicion_de_memoria(self):
        from types import SimpleNamespace
        from gestor_modelos import sondas

        estado_carga = {"activo": True}
        originales = (self.carga._catalogo, self.carga._fila, self.carga._activo,
                      self.carga._cargados, self.carga._liberar)

        def activo(_ident):
            return {"activo": estado_carga["activo"], "en_vuelo": 0, "sesiones": 0, "usuarios": []}

        def liberar(_ident, _diagnostico, _paso, *, interrumpir=()):
            estado_carga["activo"] = False
            return {"efectos": ["memoria liberada"]}

        self.addCleanup(lambda: (setattr(self.carga, "_catalogo", originales[0]),
                                 setattr(self.carga, "_fila", originales[1]),
                                 setattr(self.carga, "_activo", originales[2]),
                                 setattr(self.carga, "_cargados", originales[3]),
                                 setattr(self.carga, "_liberar", originales[4])))
        self.carga._catalogo = lambda: {"modelo-a": {"motor": "omlx"}}
        self.carga._fila = lambda _ident: {"error": "sin medida"}
        self.carga._activo = activo
        self.carga._cargados = lambda: []
        self.carga._liberar = liberar

        with mock.patch.object(sondas, "prevision_para_carga",
                               side_effect=AssertionError("no aplica a liberar")):
            preparada = self.carga.preparar("liberar", "modelo-a")
            aceptada = self.carga.preparar(
                "liberar", "modelo-a",
                confirmacion=self._conf(preparada),
                lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
            final = self.carga.ejecutar_trabajo(aceptada["job_id"])

        self.assertEqual(aceptada["estado"], "aceptado")
        self.assertEqual(final["estado"], "completado")
        self.assertFalse(estado_carga["activo"])

    OMP, OMP_ABIERTO = {"programa": "omp", "contesta": True}, {"programa": "omp", "contesta": False}

    def _uso_que_cambia(self, *programas):
        """«modelo-a» encendido con ese uso; cambiarlo es cambiar `self.uso`. Lo que se para queda en `self.parados`."""
        self.uso, self.parados = list(programas), []

        def activo(_ident):
            return {"activo": not self.parados, "propio": False, "usuarios": [p["programa"] for p in self.uso], "programas": self.uso,
                    "sesiones": len(self.uso), "en_vuelo": sum(p["contesta"] for p in self.uso)}

        def orden(argv, timeout=0):
            self.parados.append(argv[1])
            return mock.Mock(stdout="", stderr="", returncode=0)
        for nombre, valor in (("_catalogo", lambda: {"modelo-a": {"motor": "omlx", "nombre": "Modelo de prueba"}}), ("_activo", activo),
                              ("_cargados", lambda: []), ("_wired", lambda: None), ("_orden", orden), ("salud_instancias", dict)):
            parche = mock.patch.object(self.carga, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _responder_si(self, preparada, **otro):
        """El sí de la persona a lo que se le enseñó, firmado. `otro` cambia algo después de firmar."""
        confirmacion = {**self._conf(preparada), "interrumpir": preparada["confirmacion"]["interrumpir"], **otro}
        return self.carga.preparar("liberar", "modelo-a", confirmacion=confirmacion,
                                   lanzar=lambda _jid: mock.Mock(pid=os.getpid()))

    def test_lo_que_se_acepta_cortar_se_corta(self):
        self._uso_que_cambia(self.OMP)
        aceptada = self._responder_si(self.carga.preparar("liberar", "modelo-a"))
        self.assertEqual(aceptada["estado"], "aceptado", aceptada.get("error"))
        self.assertEqual(self.carga.ejecutar_trabajo(aceptada["job_id"])["estado"], "completado")
        self.assertEqual(self.parados, ["modelo-a"])

    def test_si_ya_ha_acabado_de_contestar_el_si_sigue_valiendo(self):
        for despues in ([self.OMP_ABIERTO], []):
            with self.subTest(despues):
                self._uso_que_cambia(self.OMP)
                preparada = self.carga.preparar("liberar", "modelo-a")
                self.uso = despues
                aceptada = self._responder_si(preparada)
                self.carga.ejecutar_trabajo(aceptada["job_id"])
                self.assertEqual(self.parados, ["modelo-a"])

    def test_si_empieza_a_contestar_entre_la_pregunta_y_el_clic_no_se_corta_y_se_vuelve_a_preguntar(self):
        otro = {"programa": "programar", "contesta": True}
        for antes, ahora in (([], [self.OMP]), ([], [self.OMP_ABIERTO]), ([self.OMP_ABIERTO], [self.OMP]),
                             ([self.OMP], [self.OMP, otro])):
            with self.subTest(antes=antes, ahora=ahora):
                self._uso_que_cambia(*antes)
                preparada = self.carga.preparar("liberar", "modelo-a")
                self.uso = ahora
                sal = self._responder_si(preparada)
                self.assertEqual((sal["estado"], sal["error"]["codigo"], self.parados), ("fallo", "en-uso", []))
                self.assertNotIn("job_id", sal)
                # La respuesta trae ya la pregunta nueva, y el sí a esa sí vale.
                self.assertEqual(self._responder_si(sal)["estado"], "aceptado")

    def test_si_empieza_a_contestar_despues_del_clic_el_trabajo_tampoco_lo_corta(self):
        for antes, ahora in (([], [self.OMP]), ([self.OMP_ABIERTO], [self.OMP])):
            with self.subTest(antes=antes):
                self._uso_que_cambia(*antes)
                aceptada = self._responder_si(self.carga.preparar("liberar", "modelo-a"))
                self.assertEqual(aceptada["estado"], "aceptado")
                self.uso = ahora
                self.assertEqual(self.carga.ejecutar_trabajo(aceptada["job_id"])["estado"], "fallido")
                self.assertEqual((self.carga.estado(aceptada["job_id"])["error"]["codigo"], self.parados), ("en-uso", []))

    def test_un_permiso_que_no_es_el_firmado_no_vale(self):
        self._uso_que_cambia(self.OMP_ABIERTO)
        preparada = self.carga.preparar("liberar", "modelo-a")
        self.uso = [self.OMP]
        self.assertEqual(self._responder_si(preparada, interrumpir=[self.OMP])["error"]["codigo"], "confirmacion")
        for raro in (True, "omp", [True], [{"programa": "omp"}], [{"programa": 3, "contesta": True}]):
            with self.subTest(raro):
                self.assertEqual(self._responder_si(preparada, interrumpir=raro)["error"]["codigo"], "en-uso")
        self.assertEqual(self.parados, [])

    def test_la_barra_para_por_el_mismo_camino_y_vuelve_cuando_ha_acabado(self):
        hechos = []

        def lanzar(jid):
            hechos.append(self.carga.ejecutar_trabajo(jid)["estado"])
            return mock.Mock(pid=os.getpid())
        self._uso_que_cambia(self.OMP)
        preparada = self.carga.preparar("liberar", "modelo-a")["confirmacion"]
        sí = {"confirmado": True, "huella": preparada["huella"], "interrumpir": preparada["interrumpir"]}
        for falta in (None, {}, {**sí, "interrumpir": []}, {**sí, "confirmado": False}, {**sí, "huella": "0" * 64}):
            with self.subTest(falta=falta):
                self.assertIn(self.carga.parar_desde_la_barra("modelo-a", falta)["error"]["codigo"], ("en-uso", "confirmacion"))
        self.assertEqual(self.parados, [])
        with mock.patch.object(self.carga.time, "sleep"), mock.patch.object(self.carga, "_lanzar_trabajador", lanzar), \
                mock.patch("gestor_modelos.trabajos.iniciar"):
            fin = self.carga.parar_desde_la_barra("modelo-a", sí)
        self.assertEqual((fin["estado"], fin["error"], self.parados, hechos), ("completado", None, ["modelo-a"], ["completado"]))
        self.assertEqual(self.carga.preparar("liberar", "modelo-a", confirmacion=sí)["error"]["codigo"], "no-cargado")

    def test_las_dos_ordenes_de_la_barra_por_el_cli_entero(self):
        import contextlib
        import importlib.machinery
        import importlib.util
        import io
        cargador = importlib.machinery.SourceFileLoader("control_quitar", str(Path(__file__).parents[2] / "bin/modelos-control"))
        control = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(control)
        self._uso_que_cambia(self.OMP_ABIERTO)

        def orden(*argv, entrada="") -> tuple[int, dict]:
            salida = io.StringIO()
            with mock.patch.object(sys, "argv", ["modelos-control", *argv]), mock.patch.object(control, "_puerta", lambda: None), \
                    mock.patch.object(sys, "stdin", io.StringIO(entrada)), contextlib.redirect_stdout(salida), \
                    mock.patch.object(self.carga, "_lanzar_trabajador", lambda jid: self.carga.ejecutar_trabajo(jid) and mock.Mock(pid=1)), \
                    mock.patch("gestor_modelos.trabajos.iniciar"):
                return control.main() or 0, json.loads(salida.getvalue())

        def quitar(pregunta: dict) -> tuple[int, dict]:
            permiso = {"confirmado": True, **{c: pregunta["confirmacion"][c] for c in ("huella", "interrumpir")}}
            return orden("descargar", "modelo-a", "--json-stdin", entrada=json.dumps({"confirmacion": permiso}))
        codigo, pregunta = orden("modelo", "liberar", "modelo-a", "--json")
        self.assertEqual((codigo, pregunta["error"]), (0, None))
        for entrada in ("", "[]", "no es json", '{"confirmacion": true}'):
            with self.subTest(entrada):
                self.assertEqual(orden("descargar", "modelo-a", "--json-stdin", entrada=entrada)[0], 1)
        self.uso = [self.OMP]
        codigo, negada = quitar(pregunta)
        self.assertEqual((codigo, negada["error"]["codigo"], self.parados), (1, "en-uso", []))
        codigo, hecha = quitar(orden("modelo", "liberar", "modelo-a", "--json")[1])
        self.assertEqual((codigo, hecha["estado"], self.parados), (0, "completado", ["modelo-a"]))

    def test_sin_la_firma_de_brida_la_orden_de_la_app_no_para_nada(self):
        self._uso_que_cambia(self.OMP)
        preparada = self.carga.preparar("liberar", "modelo-a")["confirmacion"]
        sal = self.carga.preparar("liberar", "modelo-a", confirmacion={
            "confirmado": True, "huella": preparada["huella"], "interrumpir": preparada["interrumpir"]})
        self.assertEqual((sal["error"]["codigo"], self.parados), ("firma", []))

    def test_reiniciar_hace_las_dos_cosas_en_orden(self):
        vistos = []

        def motor(accion, d, paso):
            vistos.append(accion)
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"],
                    "efectos": [f"{accion} hecho"]}

        sal = self.confirmar("reiniciar", "qwen2.5-0.5b-instruct-4bit", motor,
                             diag=diagnostico_falso(cargado=True))
        self.assertEqual(vistos, ["reiniciar"])
        estado = self.carga.estado(sal["job_id"])
        self.assertEqual(estado["estado"], "completado")
        self.assertEqual([e for e in estado["resultado"]["efectos"]], ["reiniciar hecho"])

    def test_un_fallo_del_motor_deja_error_y_efectos(self):
        def motor(accion, d, paso):
            raise self.carga._Fallo({"codigo": "memoria", "mensaje": "no cupo al encender"})

        sal = self.confirmar("cargar", "qwen2.5-0.5b-instruct-4bit", motor)
        estado = self.carga.estado(sal["job_id"])
        self.assertEqual(estado["estado"], "fallido")
        self.assertEqual(estado["error"]["codigo"], "memoria")
        self.assertIn("no cupo", estado["error"]["mensaje"])

    def test_fallo_a_mitad_de_la_descarga_automatica_lleva_los_efectos(self):
        """Si la descarga automática falla a mitad, el resultado del trabajo conserva los
        efectos ya producidos (el modelo ya descargado) junto con el error."""
        import contextlib
        from types import SimpleNamespace

        originales = (self.carga._activo, self.carga._cargados, self.carga._liberar,
                      self.carga._muralla_carga, self.carga._reserva_generacion)
        self.addCleanup(lambda: (setattr(self.carga, "_activo", originales[0]),
                                 setattr(self.carga, "_cargados", originales[1]),
                                 setattr(self.carga, "_liberar", originales[2]),
                                 setattr(self.carga, "_muralla_carga", originales[3]),
                                 setattr(self.carga, "_reserva_generacion", originales[4])))

        # Dos candidatos ociosos: el primero se descarga y el segundo falla con el motor.
        def liberar(ident, _candidato, _paso, *, automatico=False):
            if ident == "ocioso-1":
                return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                        "efectos": ["«ocioso-1» parado"]}
            return {"error": {"codigo": "motor", "mensaje": "el motor no pudo descargar a ocioso-2"}}

        self.carga._activo = lambda _ident: {"activo": False, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: [
            {"id": "ocioso-1", "nombre": "ocioso-1", "gib": 2.7, "usuarios": [], "sesiones": 0,
             "en_vuelo": 0, "fijado": False, "ultimo_uso": 1, "hora_carga": None},
            {"id": "ocioso-2", "nombre": "ocioso-2", "gib": 2.7, "usuarios": [], "sesiones": 0,
             "en_vuelo": 0, "fijado": False, "ultimo_uso": 2, "hora_carga": None},
        ]
        self.carga._liberar = liberar
        self.carga._muralla_carga = lambda *a, **k: None
        self.carga._reserva_generacion = lambda espera_s=None: contextlib.nullcontext()
        self.carga.diagnostico = lambda i, contexto=None, **_: diagnostico_falso(ident=i, cabe=False)

        preparada = self.carga.preparar("cargar", "modelo-a")
        self.assertIsNone(preparada["error"], preparada.get("error"))
        aceptada = self.carga.preparar("cargar", "modelo-a",
                                       confirmacion=self._conf(preparada),
                                       lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
        self.assertEqual(aceptada["estado"], "aceptado")
        final = self.carga.ejecutar_trabajo(aceptada["job_id"])

        self.assertEqual(final["estado"], "fallido")
        estado = self.carga.estado(aceptada["job_id"])
        self.assertEqual(estado["estado"], "fallido")
        self.assertEqual(estado["error"]["codigo"], "motor")
        self.assertEqual(estado["efectos"], ["«ocioso-1» parado"])
        self.assertEqual(estado["resultado"]["estado"], "fallo")

    def test_fallo_al_cargar_tras_liberar_conserva_los_efectos(self):
        """Si la carga falla después de que _liberar_para_caber ya liberó un modelo, el
        resultado del trabajo lleva los efectos de esa liberación junto con el error."""
        import contextlib
        from types import SimpleNamespace

        originales = (self.carga._activo, self.carga._cargados, self.carga._liberar,
                      self.carga._cargar, self.carga._muralla_carga, self.carga._reserva_generacion)
        self.addCleanup(lambda: (setattr(self.carga, "_activo", originales[0]),
                                 setattr(self.carga, "_cargados", originales[1]),
                                 setattr(self.carga, "_liberar", originales[2]),
                                 setattr(self.carga, "_cargar", originales[3]),
                                 setattr(self.carga, "_muralla_carga", originales[4]),
                                 setattr(self.carga, "_reserva_generacion", originales[5])))

        liberado = {"valor": False}

        def liberar(ident, _candidato, _paso, *, automatico=False):
            liberado["valor"] = True
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                    "efectos": [f"«{ident}» parado"]}

        def cargar(_ident, _d, _paso):
            return {"error": {"codigo": "motor", "mensaje": "el motor no pudo arrancar"}}

        self.carga._activo = lambda _ident: {"activo": liberado["valor"], "en_vuelo": 0,
                                             "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: [
            {"id": "ocioso-1", "nombre": "ocioso-1", "gib": 2.7, "usuarios": [], "sesiones": 0,
             "en_vuelo": 0, "fijado": False, "ultimo_uso": 1, "hora_carga": None},
        ]
        self.carga._liberar = liberar
        self.carga._cargar = cargar
        self.carga._muralla_carga = lambda *a, **k: None
        self.carga._reserva_generacion = lambda espera_s=None: contextlib.nullcontext()
        self.carga.diagnostico = lambda i, contexto=None, **_: diagnostico_falso(
            ident=i, cabe=liberado["valor"])

        preparada = self.carga.preparar("cargar", "modelo-a")
        self.assertIsNone(preparada["error"], preparada.get("error"))
        aceptada = self.carga.preparar("cargar", "modelo-a",
                                       confirmacion=self._conf(preparada),
                                       lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
        self.assertEqual(aceptada["estado"], "aceptado")
        final = self.carga.ejecutar_trabajo(aceptada["job_id"])

        self.assertEqual(final["estado"], "fallido")
        estado = self.carga.estado(aceptada["job_id"])
        self.assertEqual(estado["estado"], "fallido")
        self.assertEqual(estado["error"]["codigo"], "motor")
        self.assertEqual(estado["efectos"], ["«ocioso-1» parado"])
        self.assertEqual(estado["resultado"]["estado"], "fallo")
        self.assertEqual(estado["resultado"]["efectos"], ["«ocioso-1» parado"])

    def test_fallo_al_reiniciar_tras_liberar_conserva_los_efectos(self):
        """Si el reinicio falla al cargar después de haber parado el modelo, el resultado del
        trabajo lleva el efecto de esa parada junto con el error."""
        import contextlib
        from types import SimpleNamespace

        originales = (self.carga._activo, self.carga._cargados, self.carga._liberar,
                      self.carga._cargar, self.carga._muralla_carga, self.carga._reserva_generacion)
        self.addCleanup(lambda: (setattr(self.carga, "_activo", originales[0]),
                                 setattr(self.carga, "_cargados", originales[1]),
                                 setattr(self.carga, "_liberar", originales[2]),
                                 setattr(self.carga, "_cargar", originales[3]),
                                 setattr(self.carga, "_muralla_carga", originales[4]),
                                 setattr(self.carga, "_reserva_generacion", originales[5])))

        def liberar(ident, _d, _paso, *, automatico=False, interrumpir=()):
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                    "efectos": [f"«{ident}» parado para reiniciar"]}

        def cargar(_ident, _d, _paso):
            return {"error": {"codigo": "motor", "mensaje": "el motor no pudo arrancar"}}

        self.carga._activo = lambda _ident: {"activo": False, "en_vuelo": 0, "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: []
        self.carga._liberar = liberar
        self.carga._cargar = cargar
        self.carga._muralla_carga = lambda *a, **k: None
        self.carga._reserva_generacion = lambda espera_s=None: contextlib.nullcontext()
        self.carga.diagnostico = lambda i, contexto=None, **_: diagnostico_falso(ident=i, cargado=True)

        preparada = self.carga.preparar("reiniciar", "modelo-a")
        self.assertIsNone(preparada["error"], preparada.get("error"))
        aceptada = self.carga.preparar("reiniciar", "modelo-a",
                                       confirmacion=self._conf(preparada),
                                       lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
        self.assertEqual(aceptada["estado"], "aceptado")
        final = self.carga.ejecutar_trabajo(aceptada["job_id"])

        self.assertEqual(final["estado"], "fallido")
        estado = self.carga.estado(aceptada["job_id"])
        self.assertEqual(estado["estado"], "fallido")
        self.assertEqual(estado["error"]["codigo"], "motor")
        self.assertEqual(estado["efectos"], ["«modelo-a» parado para reiniciar"])
        self.assertEqual(estado["resultado"]["estado"], "fallo")
        self.assertEqual(estado["resultado"]["efectos"], ["«modelo-a» parado para reiniciar"])

    def test_excepcion_no_controlada_tras_liberar_conserva_los_efectos(self):
        """Un fallo a mitad del trabajo: una excepción no controlada (la guardia excede
        su plazo) tras haber liberado un modelo deja el trabajo fallido y lleva los
        efectos ya producidos."""
        import contextlib
        import subprocess
        from types import SimpleNamespace

        originales = (self.carga._activo, self.carga._cargados, self.carga._liberar,
                      self.carga._muralla_carga, self.carga._reserva_generacion)
        self.addCleanup(lambda: (setattr(self.carga, "_activo", originales[0]),
                                 setattr(self.carga, "_cargados", originales[1]),
                                 setattr(self.carga, "_liberar", originales[2]),
                                 setattr(self.carga, "_muralla_carga", originales[3]),
                                 setattr(self.carga, "_reserva_generacion", originales[4])))

        liberado = {"valor": False}

        def liberar(ident, _candidato, _paso, *, automatico=False):
            liberado["valor"] = True
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                    "efectos": [f"«{ident}» parado"]}

        def diagnostico_con_plazo_vencido(i, contexto=None, **kw):
            if not liberado["valor"]:
                return diagnostico_falso(ident=i, cabe=False)
            raise subprocess.TimeoutExpired(cmd="guardia", timeout=60)

        self.carga._activo = lambda _ident: {"activo": liberado["valor"], "en_vuelo": 0,
                                             "sesiones": 0, "usuarios": []}
        self.carga._cargados = lambda: [
            {"id": "ocioso-1", "nombre": "ocioso-1", "gib": 2.7, "usuarios": [], "sesiones": 0,
             "en_vuelo": 0, "fijado": False, "ultimo_uso": 1, "hora_carga": None},
        ]
        self.carga._liberar = liberar
        self.carga._muralla_carga = lambda *a, **k: None
        self.carga._reserva_generacion = lambda espera_s=None: contextlib.nullcontext()
        self.carga.diagnostico = diagnostico_con_plazo_vencido

        preparada = self.carga.preparar("cargar", "modelo-a")
        self.assertIsNone(preparada["error"], preparada.get("error"))
        aceptada = self.carga.preparar("cargar", "modelo-a",
                                       confirmacion=self._conf(preparada),
                                       lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
        self.assertEqual(aceptada["estado"], "aceptado")
        final = self.carga.ejecutar_trabajo(aceptada["job_id"])

        self.assertEqual(final["estado"], "fallido")
        estado = self.carga.estado(aceptada["job_id"])
        self.assertEqual(estado["estado"], "fallido")
        self.assertEqual(estado["error"]["codigo"], "ejecucion")
        self.assertIn("TimeoutExpired", estado["error"]["mensaje"])
        self.assertEqual(estado["efectos"], ["«ocioso-1» parado"])
        self.assertEqual(estado["resultado"]["efectos"], ["«ocioso-1» parado"])

    def test_trabajo_de_otra_familia_no_lo_atiende_esta(self):
        from gestor_modelos import trabajos

        t = trabajos.registrar("benchmark", {"id": "otro-trabajo"})
        self.assertIsNone(self.carga.estado(t["id"]))
        self.assertIsNone(self.carga.cancelar(t["id"]))

    def test_cancelar_no_corta_una_carga_a_medias(self):
        def motor(accion, d, paso):
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"], "efectos": []}

        sal = self.confirmar("cargar", "qwen2.5-0.5b-instruct-4bit", motor)
        # Ya terminó: cancelar un trabajo terminal no devuelve nada.
        self.assertIsNone(self.carga.cancelar(sal["job_id"]))

    def test_resumen_solo_incluye_cargas_y_ordena_por_modelo(self):
        def motor(accion, d, paso):
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"], "efectos": []}

        self.confirmar("cargar", "modelo-a", motor)
        self.confirmar("cargar", "modelo-b", motor)
        r = self.carga.resumen()
        ids = [m["id"] for m in r["modelos"]]
        self.assertEqual(ids, sorted(ids))
        self.assertTrue({"modelo-a", "modelo-b"}.issubset(set(ids)))
        self.assertIs(r["red"]["usa"], False)
        self.assertIs(r["lee_llavero"], False)
        # Cuándo empezó cada trabajo: la franja lo usa para decir cuánto lleva la carga.
        for m in r["modelos"]:
            if m["id"] in ("modelo-a", "modelo-b"):
                self.assertIsInstance(m["inicio"], (int, float))
                self.assertGreater(m["inicio"], 0)

    def test_resumen_dice_por_que_fallo_con_un_codigo(self):
        def motor(accion, d, paso):
            if d["modelo"] == "modelo-b":
                return {"error": {"codigo": "timeout", "mensaje": "no terminó de arrancar a tiempo"}}
            return {"estado": "aplicado", "accion": accion, "modelo": d["modelo"], "efectos": []}

        self.confirmar("cargar", "modelo-a", motor)
        self.confirmar("cargar", "modelo-b", motor)
        codigos = {m["id"]: (m["estado"], m["codigo_error"]) for m in self.carga.resumen()["modelos"]}
        self.assertEqual(codigos["modelo-b"], ("fallido", "timeout"))
        self.assertIsNone(codigos["modelo-a"][1])


if __name__ == "__main__":
    unittest.main()
