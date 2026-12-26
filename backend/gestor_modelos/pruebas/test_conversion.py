"""Conversión y cuantización reversible en el estado aislado.

Ninguna prueba ejecuta una conversión real de más de 2 GB: el original es un GGUF
diminuto construido aquí y las órdenes se sustituyen por dobles que escriben ese
mismo modelo pequeño. El trabajo se comprueba con la carga simulada del fixture.
"""

from __future__ import annotations

import errno
import hashlib
import io
import json
import os
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import conversion_modelos as cv, pesos_en_uso, rutas, trabajos, util  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402

GIB = 1024**3
# Solo evita que la suite se cuelgue: ningún resultado depende de cuánto tarde un hilo.
PLAZO = 30
SONDA_CERROJO = """
import fcntl, sys
with open(sys.argv[1], "a") as f:
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(3)
"""
HERRAMIENTAS = {
    "python": "python3",
    "convertidor": "convertir.py",
    "cuantizador": "llama-quantize",
}


def _sha(ruta: str) -> str:
    with open(ruta, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def _leer(ruta: str) -> bytes:
    with open(ruta, "rb") as f:
        return f.read()


def _cadena(texto: str) -> bytes:
    b = texto.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def _gguf(arquitectura: str = "qwen3") -> bytes:
    metas = [
        _cadena("general.architecture") + struct.pack("<I", 8) + _cadena(arquitectura),
        _cadena("general.name") + struct.pack("<I", 8) + _cadena("modelo-minimo"),
        _cadena("general.file_type") + struct.pack("<I", 4) + struct.pack("<I", 14),
        _cadena("qwen3.context_length")
        + struct.pack("<I", 4)
        + struct.pack("<I", 4096),
    ]
    return b"GGUF" + struct.pack("<IQQ", 3, 4, len(metas)) + b"".join(metas)


class _Proceso:
    def __init__(self, codigo: int = 0, error: str = ""):
        self.returncode = codigo
        self.stderr = error
        self.stdout = ""


class _TrabajosSinSerial:
    """Delega en `trabajo` pero no envía señales: el trabajo se ejecuta en este mismo
    proceso."""

    def __init__(self, modulo):
        self._modulo = modulo

    def __getattr__(self, nombre):
        return getattr(self._modulo, nombre)

    def cancelar(self, tid):
        return self._modulo.actualizar(tid, estado="cancelado")


class _CancelacionEnLaCarrera:
    """Simula el `cancelar` que cae entre la lectura del estado y la publicación del pid."""

    def __init__(self, modulo, jid):
        self._modulo = modulo
        self._jid = jid
        self.lecturas = 0

    def __getattr__(self, nombre):
        return getattr(self._modulo, nombre)

    def leer(self, tid):
        t = self._modulo.leer(tid)
        if tid == self._jid and (t or {}).get("estado") == "preparado":
            self.lecturas += 1
            if self.lecturas == 1:
                self._modulo.actualizar(tid, estado="cancelado")
        return t


class _Subprocesso:
    """Doble de `subprocess`: escribe el fixture diminuto en la salida de cada orden."""

    def __init__(self, *, al_orden=None, codigo: int = 0):
        self.ordenes: list[list[str]] = []
        self.al_orden = al_orden
        self.codigo = codigo

    def run(self, orden, **_):
        self.ordenes.append(list(orden))
        if self.al_orden is not None:
            self.al_orden(orden)
        if self.codigo:
            return _Proceso(self.codigo, "la herramienta simulada falló")
        if "--outfile" in orden:
            ruta = orden[orden.index("--outfile") + 1]
            with open(ruta, "wb") as f:
                f.write(_gguf())
        elif "--allow-requantize" in orden:
            with open(orden[3], "wb") as f:
                f.write(_gguf())
        elif "--mlx-path" in orden:
            ruta = orden[orden.index("--mlx-path") + 1]
            os.makedirs(ruta, exist_ok=True)
            util.guardar_json(
                os.path.join(ruta, "config.json"), {"model_type": "qwen3"}
            )
            with open(os.path.join(ruta, "pesos.safetensors"), "wb") as f:
                f.write(b"safetensor-minimo")
        else:
            with open(orden[2], "wb") as f:
                f.write(_gguf())
        return _Proceso()


class TestConversionR5_03(unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se toca el estado real")
        self.raiz = tempfile.mkdtemp(prefix="r5-03-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.origen = os.path.join(self.raiz, "modelo-minimo.gguf")
        with open(self.origen, "wb") as f:
            f.write(_gguf())
        self.original = _sha(self.origen)
        self.datos = {
            "version_contrato": 1,
            "origen": self.origen,
            "formato": "gguf",
            "cuantizacion": "q4_k_m",
            "arquitectura": "qwen3",
            "procedencia": "fixture-local",
            "licencia": "apache-2.0",
            "parametros": 1000,
        }
        self.libre = {"libre_gib": 96.0, "libre_bytes": 90 * GIB}
        # Clave de prueba registrada y firma en cada confirmación, para que la
        # conversión use la firma real.
        from gestor_modelos import firmas
        self._firmas = firmas
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)

    def _conf(self, accion: str, huella: str) -> dict:
        """Confirmación firmada (patrón Clave/firma) para `accion` y su huella."""
        return _firma_clave.confirmacion(self._firmas, self.clave, accion, huella)

    def _plan(self, **cambios):
        datos = {**self.datos, **cambios}
        return cv.planificar(
            datos,
            libre_gib=self.libre["libre_gib"],
            libre_bytes=self.libre["libre_bytes"],
        )

    def _parchear(self, parche):
        sustituto = parche.start()
        self.addCleanup(parche.stop)
        return sustituto

    def _observar_turnos(self, al_soltar=lambda: None):
        """`esperando` salta cuando un hilo encuentra tomado un cerrojo; `resuelto`, además, cuando termina."""
        esperando, resuelto = threading.Event(), threading.Event()

        class Observado:
            def __init__(self):
                self.real = threading.Lock()

            def acquire(self):
                if not self.real.acquire(blocking=False):
                    esperando.set()
                    resuelto.set()
                    self.real.acquire()

            def release(self):
                al_soltar()
                self.real.release()

        class Turno(util._Turno):
            def __init__(self):
                super().__init__()
                self.cerrojo = Observado()

        self._parchear(mock.patch.object(util, "_Turno", Turno))
        return esperando, resuelto

    def _en_otro_hilo(self, accion, resuelto):
        resultados = []

        def correr():
            try:
                resultados.append(accion())
            finally:
                resuelto.set()

        hilo = threading.Thread(target=correr, daemon=True)
        hilo.start()
        # Se une antes de retirar los parches y la carpeta, también si la prueba falla.
        self.addCleanup(hilo.join, PLAZO)
        return hilo, resultados

    def test_raiz_de_modelos_en_produccion_es_la_raiz_ai(self):
        with mock.patch.object(rutas, "aislado", return_value=False):
            self.assertEqual(cv.raiz_modelos(), os.path.realpath(rutas.NVME))
            herramientas = cv.herramientas_de("mlx")
        # La raíz detectada es la de producción; el árbol de herramientas solo se comprueba
        # si esa raíz está montada (con un volumen ajeno con `AI/`, la detección da un
        # placeholder).
        if not os.path.isdir(os.path.join(rutas.NVME, "uv-tools")):
            return
        for clave in ("mlx_lm", "generador"):
            valor = herramientas[clave]
            if valor:
                self.assertTrue(os.path.isabs(valor), (clave, valor))
                self.assertTrue(valor.startswith(rutas.NVME), (clave, valor))

    def test_catalogo_cerrado(self):
        catalogo = cv.formatos()
        self.assertEqual(catalogo["version_contrato"], 1)
        self.assertIsNone(catalogo["error"])
        self.assertEqual(set(catalogo["formatos"]), {"gguf", "mlx"})
        self.assertIn("q4_k_m", catalogo["formatos"]["gguf"]["cuantizaciones"])
        self.assertIn("4bit", catalogo["formatos"]["mlx"]["cuantizaciones"])

    def test_plan_previo_con_memoria_disco_y_destino_junto_al_original(self):
        plan = self._plan()
        self.assertEqual(plan["estado"], "preparado")
        self.assertEqual(plan["version_contrato"], 1)
        self.assertIsNone(plan["error"])
        self.assertEqual(
            plan["destino"], os.path.join(self.raiz, "modelo-minimo-q4-k-m.gguf")
        )
        self.assertEqual(plan["compatibilidad"]["motor"], "llamacpp")
        self.assertGreaterEqual(plan["memoria_prevista_gib"], 1.5)
        self.assertGreater(plan["espacio_previsto_bytes"], 2 * GIB)
        self.assertEqual(plan["espacio_temporal_bytes"], plan["espacio_previsto_bytes"])
        self.assertEqual(plan["temporal_carpeta"], self.raiz)
        self.assertTrue(plan["confirmacion"]["huella"].startswith("sha256:"))
        self.assertEqual(len(plan["efectos"]), 2)
        self.assertTrue(all(len(x) <= 110 for x in plan["efectos"]))
        self.assertEqual(_sha(self.origen), self.original)

    def test_dependencia_gguf_del_convertidor(self):
        repo = os.path.join(self.raiz, "repo")
        os.makedirs(os.path.join(repo, "gguf-py", "gguf"))
        convertidor = os.path.join(repo, "convert_hf_to_gguf.py")
        with open(convertidor, "w", encoding="utf-8"):
            pass
        self.assertEqual(cv._gguf_py_de(convertidor), os.path.join(repo, "gguf-py"))
        tercero = os.path.join(self.raiz, "tercero")
        os.makedirs(os.path.join(tercero, "converter"))
        os.makedirs(os.path.join(tercero, "gguf"))
        convertidor = os.path.join(tercero, "converter", "convert_hf_to_gguf.py")
        with open(convertidor, "w", encoding="utf-8"):
            pass
        self.assertEqual(cv._gguf_py_de(convertidor), tercero)
        self.assertEqual(cv._gguf_py_de(os.path.join(self.raiz, "nada.py")), "")

    def test_el_python_de_conversion_se_prueba_aislado_del_cwd(self):
        # Incidente real: con cwd=<raíz AI>, un `torch/` suelto en el cwd hacía que el
        # sondeo aceptara un venv sin torch; el convertidor (script) luego fallaba.
        raiz = tempfile.mkdtemp(prefix="r5-03-python-", dir=self.raiz)
        falso = os.path.join(raiz, "runtimes", "falso", "v1", ".venv", "bin", "python3")
        os.makedirs(os.path.dirname(falso), exist_ok=True)
        with open(falso, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\n[ "$1" = "-I" ] && exit 0\nexit 1\n')
        os.chmod(falso, 0o755)
        cv._python_para_convertir.cache_clear()
        self.addCleanup(cv._python_para_convertir.cache_clear)
        with mock.patch.object(cv.sys, "executable", "/no/existe/python3"):
            elegido = cv._python_para_convertir(raiz)
        self.assertEqual(elegido, falso)

    def test_medir_y_hashear_siguen_enlaces_solo_dentro_de_la_raiz(self):
        destino = os.path.join(self.raiz, "pesos.safetensors")
        with open(destino, "wb") as f:
            f.write(b"pesos-reales")
        origen = os.path.join(self.raiz, "modelo-enlazado")
        os.makedirs(origen)
        os.symlink(destino, os.path.join(origen, "modelos.safetensors"))
        os.symlink("/etc/hosts", os.path.join(origen, "fuera.txt"))
        self.assertEqual(cv._tamano(origen), (len(b"pesos-reales"), 1))
        self.assertEqual(
            cv._hash_carpeta(origen),
            hashlib.sha256(b"modelos.safetensors" + b"pesos-reales").hexdigest(),
        )
        enlace_suelto = os.path.join(self.raiz, "enlace.gguf")
        os.symlink(destino, enlace_suelto)
        self.assertEqual(cv._tamano(enlace_suelto), (len(b"pesos-reales"), 1))

    def test_arquitectura_no_soportada_no_crea_archivo(self):
        plan = self._plan(arquitectura="arquitectura-rara")
        self.assertEqual(
            (plan["estado"], plan["error"]["codigo"]),
            ("error", "arquitectura_no_soportada"),
        )
        self.assertIsNone(plan["destino"])
        self.assertEqual(len(os.listdir(self.raiz)), 1)

    def test_planificar_no_acepta_la_confirmacion(self):
        plan = self._plan(confirmacion={"confirmado": True, "huella": "x"})
        self.assertEqual((plan["estado"], plan["error"]["codigo"]), ("error", "entrada"))

    def test_ram_y_disco_segun_regla(self):
        sin_ram = cv.planificar(self.datos, libre_gib=1.0, libre_bytes=90 * GIB)
        self.assertEqual(sin_ram["estado"], "sin_memoria")
        self.assertIn("15 %", sin_ram["error"]["detalle"])
        sin_disco = cv.planificar(self.datos, libre_gib=96.0, libre_bytes=1024)
        self.assertEqual(sin_disco["estado"], "sin_espacio")

    def test_destino_ocupado_nunca_se_sobrescribe(self):
        destino = os.path.join(self.raiz, "modelo-minimo-q4-k-m.gguf")
        with open(destino, "wb") as f:
            f.write(b"otro modelo")
        plan = self._plan()
        self.assertEqual(plan["error"]["codigo"], "destino_ocupado")
        self.assertEqual(_leer(destino), b"otro modelo")

    def test_trabajo_valida_publica_y_guarda_manifiesto(self):
        lanzados = []
        aceptado = cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lanzados.append,
        )
        self.assertEqual((aceptado["estado"], len(lanzados)), ("aceptado", 1))
        self.assertEqual(aceptado["version_contrato"], 1)
        self.assertIsNone(aceptado["error"])
        jid = aceptado["job_id"]
        sp = _Subprocesso()
        cargas = []
        sal = cv.ejecutar_trabajo(
            jid,
            subprocess_mod=sp,
            herramientas=HERRAMIENTAS,
            cargar=lambda r: cargas.append(r) or {"estado": "ok"},
        )
        self.assertEqual(sal["estado"], "completado", sal)
        self.assertEqual(len(sp.ordenes), 1)
        self.assertEqual(sp.ordenes[0][-1], "Q4_K_M")
        self.assertEqual(sp.ordenes[0][1], "--allow-requantize")
        self.assertEqual(len(cargas), 1)
        estado = cv.estado(jid)
        self.assertEqual((estado["estado"], estado["progreso"]), ("completado", 1))
        self.assertEqual(estado["cancelable"], False)
        self.assertEqual(estado["version_contrato"], 1)
        self.assertIsNone(estado["error"])
        self.assertEqual(estado["validacion"]["carga"]["estado"], "ok")
        self.assertEqual(
            estado["revertir_huella"],
            cv._huella(
                {
                    "accion": "conversion.revertir",
                    "job_id": jid,
                    "destino": aceptado["destino"],
                }
            ),
        )
        manifiesto = aceptado["destino"] + "." + cv.MANIFIESTO
        datos = util.leer_json(manifiesto, None)
        self.assertEqual(datos["hash_origen"], self.original)
        self.assertEqual(datos["hash_destino"], hashlib.sha256(_gguf()).hexdigest())
        self.assertEqual(datos["licencia"], "apache-2.0")
        self.assertEqual(datos["procedencia"], "fixture-local")
        self.assertEqual(datos["parametros"], 1000)
        self.assertEqual(_sha(self.origen), self.original)
        self.assertFalse(
            any(n.startswith(".convertir-") for n in os.listdir(self.raiz))
        )

    def test_cancelacion_limpia_solo_temporales(self):
        aceptado = cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )
        jid = aceptado["job_id"]

        tm = _TrabajosSinSerial(trabajos)

        def cancelar_al_orden(_):
            tm.cancelar(jid)

        sal = cv.ejecutar_trabajo(
            jid,
            trabajos_mod=tm,
            subprocess_mod=_Subprocesso(al_orden=cancelar_al_orden),
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertFalse(os.path.exists(aceptado["destino"]))
        self.assertFalse(
            any(n.startswith(".convertir-") for n in os.listdir(self.raiz))
        )
        self.assertEqual(_sha(self.origen), self.original)

    def test_cancelacion_tras_fallo_del_paso_limpia_temporales(self):
        aceptado = cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )
        jid = aceptado["job_id"]
        tm = _TrabajosSinSerial(trabajos)
        sal = cv.ejecutar_trabajo(
            jid,
            trabajos_mod=tm,
            subprocess_mod=_Subprocesso(
                al_orden=lambda _: tm.cancelar(jid), codigo=1
            ),
            herramientas=HERRAMIENTAS,
        )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertFalse(os.path.exists(aceptado["destino"]))
        self.assertFalse(
            any(n.startswith(".convertir-") for n in os.listdir(self.raiz))
        )
        self.assertEqual(_sha(self.origen), self.original)

    def test_hf_a_gguf_en_dos_pasos(self):
        origen = os.path.join(self.raiz, "modelo-hf")
        os.makedirs(origen)
        util.guardar_json(os.path.join(origen, "config.json"), {"model_type": "qwen3"})
        with open(os.path.join(origen, "pesos.safetensors"), "wb") as f:
            f.write(b"pesos")
        datos = {**self.datos, "origen": origen}
        datos.pop("arquitectura")  # se infiere del config.json de la carpeta HF
        plan = cv.planificar(datos, libre_gib=96.0, libre_bytes=90 * GIB)
        self.assertEqual(plan["estado"], "preparado")
        self.assertEqual(plan["arquitectura"], "qwen3")
        self.assertEqual(
            plan["destino"], os.path.join(self.raiz, "modelo-hf-q4-k-m.gguf")
        )
        sp = _Subprocesso()
        aceptado = cv.ejecutar(
            {**datos,
             "confirmacion": self._conf("conversion.ejecutar", plan["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )
        salida = cv.ejecutar_trabajo(
            aceptado["job_id"],
            subprocess_mod=sp,
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        self.assertEqual(salida["estado"], "completado", salida)
        self.assertEqual(len(sp.ordenes), 2)
        self.assertIn("--outfile", sp.ordenes[0])
        self.assertEqual(sp.ordenes[1][-1], "Q4_K_M")
        self.assertEqual(_sha(self.origen), self.original)
        manifiesto = util.leer_json(aceptado["destino"] + "." + cv.MANIFIESTO, None)
        self.assertEqual(manifiesto["hash_origen"], cv._hash_carpeta(origen))

    def test_destino_que_aparece_durante_el_trabajo_no_se_pisa(self):
        aceptado = cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )
        destino = aceptado["destino"]

        def crear_destino(_):
            with open(destino, "wb") as f:
                f.write(b"modelo de otra copia")

        sal = cv.ejecutar_trabajo(
            aceptado["job_id"],
            subprocess_mod=_Subprocesso(al_orden=crear_destino),
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(_leer(destino), b"modelo de otra copia")
        self.assertFalse(os.path.exists(destino + "." + cv.MANIFIESTO))
        self.assertFalse(
            any(n.startswith(".convertir-") for n in os.listdir(self.raiz))
        )

    def test_carga_real_solo_si_es_diminuto(self):
        with mock.patch.object(
            cv.subprocess, "run", return_value=_Proceso()
        ) as ejecutado:
            carga = cv._cargar_modelo(
                self.origen, "gguf", herramientas={"cargador": "llama-cli"}
            )
        self.assertEqual((carga["estado"], carga["motor"]), ("ok", "llama.cpp"))
        self.assertIn(self.origen, ejecutado.call_args.args[0])
        with mock.patch.object(cv, "MAX_FIXTURE_BYTES", 1):
            omitida = cv._cargar_modelo(
                self.origen, "gguf", herramientas={"cargador": "llama-cli"}
            )
        self.assertEqual(omitida["estado"], "omitida")
        sin_cargador = cv._cargar_modelo(
            self.origen, "gguf", herramientas={"cargador": ""}
        )
        self.assertEqual(sin_cargador["estado"], "fallido")

    def test_revertir_solo_resultado_tras_confirmacion(self):
        aceptado = cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )
        jid = aceptado["job_id"]
        cv.ejecutar_trabajo(
            jid,
            subprocess_mod=_Subprocesso(),
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        destino = aceptado["destino"]
        huella = cv._huella(
            {"accion": "conversion.revertir", "job_id": jid, "destino": destino}
        )
        mal = cv.revertir(
            {
                "version_contrato": 1,
                "job_id": jid,
                "confirmacion": {"confirmado": True, "huella": "otra"},
            }
        )
        self.assertEqual(mal["error"]["codigo"], "confirmacion")
        with mock.patch.object(pesos_en_uso, "leer", side_effect=OSError(5, "no responde")):
            en_uso = cv.revertir({"version_contrato": 1, "job_id": jid, "confirmacion": self._conf("conversion.revertir", huella)})
        self.assertEqual(en_uso["error"]["codigo"], "en_uso")
        self.assertTrue(os.path.exists(destino))
        self.assertTrue(os.path.exists(destino))
        revertido = cv.revertir(
            {
                "version_contrato": 1,
                "job_id": jid,
                "confirmacion": self._conf("conversion.revertir", huella),
            }
        )
        self.assertEqual(revertido["estado"], "revertido")
        self.assertEqual(revertido["version_contrato"], 1)
        self.assertIsNone(revertido["error"])
        self.assertFalse(os.path.exists(destino))
        self.assertFalse(os.path.exists(destino + "." + cv.MANIFIESTO))
        self.assertEqual(_sha(self.origen), self.original)
        otra = cv.revertir(
            {
                "version_contrato": 1,
                "job_id": jid,
                "confirmacion": {"confirmado": True, "huella": huella},
            }
        )
        self.assertEqual(otra["estado"], "no_disponible")

    def test_validacion_y_carga_del_fixture(self):
        self.assertEqual(
            cv.validar_resultado(
                os.path.join(self.raiz, "no-existe.gguf"), "gguf", "qwen3"
            )["estado"],
            "fallido",
        )
        ruta = os.path.join(self.raiz, "salida.gguf")
        with open(ruta, "wb") as f:
            f.write(_gguf("otra"))
        sal = cv.validar_resultado(
            ruta, "gguf", "qwen3", cargar=lambda _: {"estado": "ok"}
        )
        self.assertEqual(sal["error"]["codigo"], "estructura")
        with open(ruta, "wb") as f:
            f.write(_gguf())
        sal = cv.validar_resultado(
            ruta, "gguf", "qwen3", cargar=lambda _: {"estado": "ok"}
        )
        self.assertEqual((sal["estado"], sal["carga"]["estado"]), ("ok", "ok"))

    def test_mlx_conserva_el_punto_del_nombre_de_la_carpeta(self):
        origen = os.path.join(self.raiz, "qwen3-1.7b")
        os.makedirs(origen)
        util.guardar_json(os.path.join(origen, "config.json"), {"model_type": "qwen3"})
        plan = cv.planificar(
            {"version_contrato": 1, "origen": origen, "formato": "mlx", "cuantizacion": "8bit"},
            libre_gib=96.0,
            libre_bytes=90 * GIB,
        )
        self.assertEqual(plan["destino"], os.path.join(self.raiz, "qwen3-1.7b-8bit"))

    def test_mlx_cuantizado_y_ordenes(self):
        origen = os.path.join(self.raiz, "modelo-mlx")
        os.makedirs(origen)
        util.guardar_json(os.path.join(origen, "config.json"), {"model_type": "qwen3"})
        datos = {
            "version_contrato": 1,
            "origen": origen,
            "formato": "mlx",
            "cuantizacion": "4bit",
        }
        plan = cv.planificar(datos, libre_gib=96.0, libre_bytes=90 * GIB)
        self.assertEqual(plan["estado"], "preparado")
        self.assertEqual(plan["destino"], os.path.join(self.raiz, "modelo-mlx-4bit"))
        self.assertEqual(plan["compatibilidad"]["motor"], "omlx")
        orden = cv.ordenes(datos, self.raiz, herramientas={"mlx_lm": "mlx_lm.convert"})[
            0
        ]
        self.assertIn("--q-bits", orden)
        self.assertEqual(orden[orden.index("--q-bits") + 1], "4")
        with tempfile.TemporaryDirectory(dir=self.raiz) as salida:
            util.guardar_json(
                os.path.join(salida, "config.json"), {"model_type": "qwen3"}
            )
            with open(os.path.join(salida, "pesos.safetensors"), "wb") as f:
                f.write(b"pesos")
            comprobacion = cv.validar_resultado(
                salida, "mlx", "qwen3", cargar=lambda _: {"estado": "ok"}
            )
            self.assertEqual(comprobacion["estado"], "ok")

    def test_cli_lee_json_y_rechaza_orden_desconocida(self):
        with mock.patch("sys.stdin", io.StringIO(json.dumps(self.datos))):
            with mock.patch("sys.stdout", io.StringIO()) as salida:
                codigo = cv.cli(["planificar"])
        self.assertEqual(codigo, 0)
        self.assertEqual(json.loads(salida.getvalue())["estado"], "preparado")
        self.assertEqual(cv.cli(["no-existe"]), 2)
        self.assertEqual(cv.cli([]), 2)

    def test_cli_formatos_y_limite_de_entrada(self):
        catalogo = cv.formatos()
        with mock.patch("sys.stdout", io.StringIO()) as salida:
            self.assertEqual(cv.cli(["formatos"]), 0)
        respuesta = json.loads(salida.getvalue())
        self.assertEqual(respuesta["version_contrato"], 1)
        self.assertIsNone(respuesta["error"])
        self.assertEqual(respuesta["formatos"].keys(), catalogo["formatos"].keys())
        with mock.patch("sys.stdin", io.StringIO("x" * (cv.MAX_STDIN + 1))):
            with mock.patch("sys.stdout", io.StringIO()) as exceso:
                self.assertEqual(cv.cli(["planificar"]), 2)
        self.assertEqual(json.loads(exceso.getvalue())["error"]["codigo"], "entrada")


    # ── Memoria cerrada, carreras y limpieza ─────────────────────

    def _aceptar(self):
        return cv.ejecutar(
            {**self.datos,
             "confirmacion": self._conf("conversion.ejecutar",
                                        self._plan()["confirmacion"]["huella"])},
            lanzar=lambda _: None,
        )

    def test_memoria_no_medible_falla_cerrada(self):
        with mock.patch.object(
            cv.procesos, "memoria_disponible", return_value=None
        ) as medida:
            plan = cv.planificar(self.datos, libre_bytes=90 * GIB)
        medida.assert_called_once()
        self.assertNotEqual(plan["estado"], "preparado")
        self.assertEqual(plan["error"]["codigo"], "memoria_no_medida")
        self.assertFalse(os.path.exists(plan["destino"]))
        self.assertEqual(_sha(self.origen), self.original)

    def test_huella_cubre_procedencia_licencia_y_parametros(self):
        huellas = {
            self._plan(**cambio)["confirmacion"]["huella"]
            for cambio in (
                {},
                {"procedencia": "otra-procedencia"},
                {"licencia": "mit"},
                {"parametros": 2000},
            )
        }
        self.assertEqual(len(huellas), 4)
        plan = self._plan()
        self.assertEqual(plan["procedencia"], "fixture-local")
        self.assertEqual(plan["licencia"], "apache-2.0")
        self.assertEqual(plan["parametros"], 1000)

    def test_parametros_y_textos_fuera_de_limite_se_rechazan(self):
        for cambio in (
            {"parametros": "x" * 5000},
            {"parametros": -5},
            {"parametros": True},
            {"licencia": "x" * 500},
            {"procedencia": "ñ" * 500},
            {"licencia": 12},
        ):
            plan = self._plan(**cambio)
            self.assertEqual(
                (plan["estado"], plan["error"]["codigo"]),
                ("error", "entrada"),
                cambio,
            )

    def test_cancelacion_entre_la_lectura_y_el_inicio_no_se_pierde(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        tm = _CancelacionEnLaCarrera(trabajos, jid)
        sp = _Subprocesso()
        sal = cv.ejecutar_trabajo(
            jid,
            trabajos_mod=tm,
            subprocess_mod=sp,
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertEqual(tm.lecturas, 1)
        self.assertEqual(sp.ordenes, [])
        self.assertFalse(os.path.exists(aceptado["destino"]))
        self.assertFalse(os.path.exists(aceptado["destino"] + "." + cv.MANIFIESTO))
        self.assertEqual(trabajos.leer(jid)["estado"], "cancelado")
        self.assertEqual(_sha(self.origen), self.original)

    def test_publicacion_atomica_ante_cancelacion_tardia(self):
        self.addCleanup(cv._PUBLICADOS.clear)
        previos = {}
        for nombre in ("SIGTERM", "SIGINT"):
            senal = getattr(signal, nombre, None)
            if senal is not None:
                previos[senal] = signal.getsignal(senal)
        self.addCleanup(lambda: [signal.signal(s, h) for s, h in previos.items()])
        cv._preparar_senales()
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        destino = aceptado["destino"]
        real_replace = os.replace
        disparada = []

        def espia(src, dst):
            if not disparada and os.path.abspath(str(dst)) == destino:
                disparada.append(dst)
                os.kill(os.getpid(), signal.SIGTERM)
            return real_replace(src, dst)

        with mock.patch.object(cv.os, "replace", side_effect=espia):
            sal = cv.ejecutar_trabajo(
                jid,
                subprocess_mod=_Subprocesso(),
                herramientas=HERRAMIENTAS,
                cargar=lambda r: {"estado": "ok"},
            )
        self.assertTrue(disparada)
        self.assertEqual(sal["estado"], "completado", sal)
        self.assertTrue(os.path.exists(destino))
        self.assertTrue(os.path.exists(destino + "." + cv.MANIFIESTO))
        self.assertEqual(cv.estado(jid)["estado"], "completado")
        self.assertEqual(_sha(self.origen), self.original)

    def test_worker_muerto_el_estado_retira_su_temporal(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        meta = dict(trabajos.leer(jid)["meta"])
        temporal = os.path.join(self.raiz, f".convertir-{jid[:8]}-muerto")
        os.makedirs(temporal)
        with open(os.path.join(temporal, "salida.gguf"), "wb") as f:
            f.write(_gguf())
        trabajos.actualizar(
            jid,
            estado="en_curso",
            pid=None,
            inicio=None,
            meta={**meta, "temporal": temporal},
        )
        e = cv.estado(jid)
        self.assertEqual(e["estado"], "fallido")
        self.assertFalse(e["cancelable"])
        self.assertEqual(e["error"]["codigo"], "interrumpido")
        self.assertEqual(trabajos.leer(jid)["estado"], "fallido")
        self.assertFalse(os.path.exists(temporal))
        # Un trabajo muerto no puede bloquear su destino: se puede volver a lanzar.
        self.assertEqual(self._aceptar()["estado"], "aceptado")
        self.assertEqual(_sha(self.origen), self.original)

    def test_estado_espera_el_cerrojo_antes_de_marcar_fallido_o_limpiar(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        meta = dict(trabajos.leer(jid)["meta"])
        temporal = os.path.join(self.raiz, f".convertir-{jid[:8]}-carrera")
        os.makedirs(temporal)
        trabajos.actualizar(
            jid,
            estado="en_curso",
            pid=12345,
            inicio=1,
            meta={**meta, "temporal": temporal},
        )
        self._parchear(mock.patch.object(cv.trabajos, "vivo", return_value=False))
        esperando, resuelto = self._observar_turnos()

        with cv._cerrojo_trabajo(jid):
            hilo, respuestas = self._en_otro_hilo(lambda: cv.estado(jid), resuelto)
            self.assertTrue(resuelto.wait(PLAZO))
            self.assertTrue(esperando.is_set(), "estado debe esperar el cerrojo del trabajo")
            trabajos.actualizar(jid, estado="completado")
        hilo.join(PLAZO)

        self.assertFalse(hilo.is_alive())
        self.assertEqual(respuestas[0]["estado"], "completado")
        self.assertTrue(os.path.isdir(temporal), "una lectura obsoleta no debe retirar el temporal")

    def test_conversion_limpia_solo_su_cache_hf_y_preserva_el_inventario_previo(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        hf = os.path.join(self.raiz, "cache", "huggingface")
        compartida = os.path.join(hf, "hub", "models--ajeno")
        os.makedirs(compartida)
        with open(os.path.join(compartida, "snapshot.bin"), "wb") as f:
            f.write(b"cache ajena")
        inventario_previo = sorted(os.listdir(hf))

        class ProcesoConCache(_Subprocesso):
            def run(self, orden, **kw):
                with open(os.path.join(kw["env"]["HF_HOME"], "creada-por-trabajo"), "wb") as f:
                    f.write(b"cache propia")
                return super().run(orden, **kw)

        with mock.patch.object(cv, "raiz_modelos", return_value=self.raiz):
            salida = cv.ejecutar_trabajo(
                jid,
                subprocess_mod=ProcesoConCache(),
                herramientas=HERRAMIENTAS,
                cargar=lambda _: {"estado": "ok"},
            )
        self.assertEqual(salida["estado"], "completado")
        self.assertTrue(set(inventario_previo).issubset(os.listdir(hf)))
        self.assertFalse(os.path.exists(os.path.join(hf, "conversion", jid)))
        self.assertEqual(_leer(os.path.join(compartida, "snapshot.bin")), b"cache ajena")

    def test_cache_hf_preexistente_no_se_reclama_ni_se_borra(self):
        jid = "cach-previa"
        cache = os.path.join(self.raiz, "cache", "huggingface", "conversion", jid)
        os.makedirs(cache)
        sentinel = os.path.join(cache, "ajena.bin")
        with open(sentinel, "wb") as f:
            f.write(b"ajena")
        with mock.patch.object(cv, "raiz_modelos", return_value=self.raiz):
            reservada, propia = cv._cache_hf_de_trabajo(jid)
            self.assertEqual(reservada, cache)
            self.assertFalse(propia)
            self.assertFalse(cv._retirar_cache_hf_de_trabajo(jid, reservada, propia))
        self.assertEqual(_leer(sentinel), b"ajena")

    def test_resto_de_un_intento_anterior_se_retira_al_arrancar(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        viejo = os.path.join(self.raiz, f".convertir-{jid[:8]}-viejo")
        os.makedirs(viejo)
        with open(os.path.join(viejo, "salida.gguf"), "wb") as f:
            f.write(b"resto")
        sal = cv.ejecutar_trabajo(
            jid,
            subprocess_mod=_Subprocesso(),
            herramientas=HERRAMIENTAS,
            cargar=lambda r: {"estado": "ok"},
        )
        self.assertEqual(sal["estado"], "completado")
        self.assertFalse(os.path.exists(viejo))
        self.assertTrue(os.path.exists(aceptado["destino"]))

    def test_manifiesto_sin_resultado_no_queda_huerfano(self):
        aceptado = self._aceptar()
        jid = aceptado["job_id"]
        destino = aceptado["destino"]
        manifiesto = destino + "." + cv.MANIFIESTO
        util.guardar_json(manifiesto, {"job_id": jid, "destino": destino})
        trabajos.actualizar(jid, estado="fallido")
        cv.estado(jid)
        self.assertFalse(os.path.exists(manifiesto))
        self.assertFalse(os.path.exists(destino))

    def test_id_inexistente_devuelve_contrato_y_codigo_dos(self):
        e = cv.estado("no-existe")
        self.assertIsInstance(e, dict)
        self.assertEqual(e["version_contrato"], 1)
        self.assertEqual(e["estado"], "no_disponible")
        self.assertEqual(e["error"]["codigo"], "no_encontrado")
        c = cv.cancelar("no-existe")
        self.assertEqual(c["error"]["codigo"], "no_encontrado")
        with mock.patch("sys.stdout", io.StringIO()) as salida:
            self.assertEqual(cv.cli(["estado", "no-existe"]), 2)
        self.assertEqual(json.loads(salida.getvalue())["error"]["codigo"], "no_encontrado")
        with mock.patch("sys.stdout", io.StringIO()) as salida:
            self.assertEqual(cv.cli(["cancelar", "no-existe"]), 2)
        self.assertEqual(json.loads(salida.getvalue())["error"]["codigo"], "no_encontrado")

    def test_dos_ejecuciones_al_mismo_destino_se_rechazan(self):
        primero = self._aceptar()
        self.assertEqual(primero["estado"], "aceptado")
        segundo = self._aceptar()
        self.assertEqual(segundo["error"]["codigo"], "destino_en_curso")
        self.assertIsNone(segundo["job_id"])
        activos = [
            t
            for t in trabajos.listar()
            if (t.get("meta") or {}).get("destino") == primero["destino"]
        ]
        self.assertEqual(len(activos), 1)

    def test_la_ram_de_los_trabajos_activos_se_suma(self):
        trabajos.registrar(
            cv.TIPO_TRABAJO,
            {
                "destino": os.path.join(self.raiz, "otro-destino.gguf"),
                "origen": self.origen,
                "formato": "gguf",
                "cuantizacion": "q4_k_m",
                "arquitectura": "qwen3",
                "memoria_prevista_gib": 3.0,
            },
        )
        with mock.patch.object(
            cv.procesos, "memoria_disponible", return_value={"disponible_gib": 4.0}
        ):
            rechazado = self._aceptar()
        self.assertEqual(rechazado["estado"], "sin_memoria")
        self.assertEqual(rechazado["error"]["codigo"], "sin_memoria")
        self.assertIsNone(rechazado["job_id"])
        self.assertFalse(os.path.exists(self._plan()["destino"]))

    def test_la_cancelacion_espera_a_que_termine_la_publicacion(self):
        aceptado = self._aceptar()
        jid, destino = aceptado["job_id"], aceptado["destino"]
        self.addCleanup(cv._PUBLICADOS.discard, jid)
        esperando, resuelto = self._observar_turnos()
        real_replace = os.replace
        observado = []

        def cancelar():
            return cv.cancelar(jid, trabajos_mod=_TrabajosSinSerial(trabajos))

        def espia(src, dst):
            if not observado and os.path.abspath(str(dst)) == destino:
                hilo, respuestas = self._en_otro_hilo(cancelar, resuelto)
                resuelto.wait(PLAZO)
                observado.append((esperando.is_set(), hilo, respuestas))
            return real_replace(src, dst)

        with mock.patch.object(cv.os, "replace", side_effect=espia):
            sal = cv.ejecutar_trabajo(
                jid,
                subprocess_mod=_Subprocesso(),
                herramientas=HERRAMIENTAS,
                cargar=lambda r: {"estado": "ok"},
            )
        espero, hilo, respuestas = observado[0]
        hilo.join(PLAZO)
        self.assertTrue(espero, "cancelar debe esperar mientras se publica")
        self.assertEqual(sal["estado"], "completado", sal)
        self.assertEqual(respuestas[0]["error"]["codigo"], "terminal")

    def test_el_cerrojo_del_trabajo_es_exclusivo(self):
        jid = "abcdef12"
        esperando, resuelto = self._observar_turnos()
        # En SMB `flock` se concede a todos los descriptores del mismo proceso y cerrar cualquiera lo
        # libera: sin efecto aquí, la exclusión entre hilos no puede apoyarse en él ni abrir otro.
        self._parchear(mock.patch("fcntl.flock"))
        aperturas = self._parchear(mock.patch.object(util.os, "open", wraps=os.open))
        entrado = threading.Event()

        def segundo():
            with cv._cerrojo_trabajo(jid):
                entrado.set()

        with cv._cerrojo_trabajo(jid):
            hilo, _ = self._en_otro_hilo(segundo, resuelto)
            self.assertTrue(resuelto.wait(PLAZO))
            self.assertFalse(
                entrado.is_set(),
                "el cerrojo debe impedir que la cancelación entre mientras se publica",
            )
            self.assertTrue(esperando.is_set())
            self.assertEqual(aperturas.call_count, 1, "quien espera no debe abrir el cerrojo")
        hilo.join(PLAZO)
        self.assertTrue(entrado.is_set())
        self.assertEqual(util._TURNOS, {})

    def test_el_descriptor_se_cierra_antes_de_soltar_el_turno(self):
        # En SMB, cerrar un descriptor libera el cerrojo de todo el proceso: si el turno se soltara
        # antes, quien entra perdería el suyo cuando cierre el anterior.
        orden = []
        self._observar_turnos(al_soltar=lambda: orden.append("soltar"))
        flock = self._parchear(mock.patch("fcntl.flock"))
        cerrar_real = os.close

        def cerrar(fd):
            cerrar_real(fd)
            orden.append("cerrar")

        self._parchear(mock.patch.object(util.os, "close", side_effect=cerrar))
        with cv._cerrojo_trabajo("abcdef12"):
            pass
        with self.assertRaises(RuntimeError):
            with cv._cerrojo_trabajo("abcdef12"):
                raise RuntimeError("fallo dentro del bloque")
        flock.side_effect = OSError(errno.EIO, "volumen de red")
        with self.assertRaises(OSError):
            with cv._cerrojo_trabajo("abcdef12"):
                self.fail("no debe entrar sin el cerrojo")
        self.assertEqual(orden, ["cerrar", "soltar"] * 3)

    def test_el_turno_se_conserva_mientras_alguien_lo_espera(self):
        jid = "abcdef12"
        esperando, resuelto = self._observar_turnos()
        self._parchear(mock.patch("fcntl.flock"))
        segundo_dentro, soltar_segundo, tercero_dentro = (threading.Event() for _ in range(3))

        def segundo():
            with cv._cerrojo_trabajo(jid):
                resuelto.set()  # antes de `segundo_dentro`: así el `clear` posterior no compite con él
                segundo_dentro.set()
                soltar_segundo.wait(PLAZO)

        def tercero():
            with cv._cerrojo_trabajo(jid):
                tercero_dentro.set()

        try:
            with cv._cerrojo_trabajo(jid):
                hilo_segundo, _ = self._en_otro_hilo(segundo, resuelto)
                self.assertTrue(resuelto.wait(PLAZO))
                self.assertTrue(esperando.is_set())
            self.assertTrue(segundo_dentro.wait(PLAZO))
            esperando.clear()
            resuelto.clear()
            hilo_tercero, _ = self._en_otro_hilo(tercero, resuelto)
            self.assertTrue(resuelto.wait(PLAZO))
            self.assertFalse(tercero_dentro.is_set(), "el tercero entró con el segundo dentro")
            self.assertTrue(esperando.is_set())
        finally:
            soltar_segundo.set()
        hilo_segundo.join(PLAZO)
        hilo_tercero.join(PLAZO)
        self.assertTrue(tercero_dentro.is_set())
        self.assertEqual(util._TURNOS, {})

    def test_el_cerrojo_del_trabajo_excluye_a_otro_proceso(self):
        jid = "abcdef12"

        def sondear():
            orden = [sys.executable, "-I", "-c", SONDA_CERROJO, cv._ruta_cerrojo(jid)]
            return subprocess.run(orden, timeout=PLAZO).returncode

        with cv._cerrojo_trabajo(jid):
            self.assertEqual(sondear(), 3, "otro proceso no debe obtener el cerrojo tomado")
        self.assertEqual(sondear(), 0)

    def test_un_fallo_de_flock_no_deja_el_turno_tomado(self):
        abiertos = []
        abrir_real = os.open

        def abrir(*args, **kwargs):
            fd = abrir_real(*args, **kwargs)
            abiertos.append(fd)
            return fd

        self._parchear(mock.patch.object(util.os, "open", side_effect=abrir))
        with mock.patch("fcntl.flock", side_effect=OSError(errno.EIO, "volumen de red")):
            with self.assertRaises(OSError):
                with cv._cerrojo_trabajo("abcdef12"):
                    self.fail("no debe entrar sin el cerrojo")
        self.assertEqual(len(abiertos), 1, "se debe abrir un descriptor para el cerrojo")
        with self.assertRaises(OSError, msg="el descriptor no puede quedar abierto"):
            os.fstat(abiertos[0])
        self.assertEqual(util._TURNOS, {})

    def test_el_hijo_de_un_fork_no_hereda_turnos_tomados(self):
        with cv._cerrojo_trabajo("abcdef12"):
            hijo = os.fork()
            if hijo == 0:
                os._exit(1 if util._TURNOS else 0)
            _, estado_hijo = os.waitpid(hijo, 0)
            self.assertEqual(os.waitstatus_to_exitcode(estado_hijo), 0)
            self.assertEqual(len(util._TURNOS), 1)


if __name__ == "__main__":
    unittest.main()
