"""Fallback por hardware: contrato tipado, idempotencia, plazos y candidatos.

Pruebas de comportamiento: motivos con cifras distintas (el motivo ya es un código), concurrencia con
cerrojo y reserva, reversión comprobada (`ok` verdadero y falso), pesos reales mayores que los
declarados, contexto máximo del candidato, exclusión del motor que acaba de fallar, modalidad y
registro, excepciones sin propagar, estado corrupto, plazo de `aplicar`, auditoría e idempotencia
guardada.

La punta a punta usa el CLI real de la lib bajo prueba con HOME y estado aislados y el `aplicar` de
`comparativa_motores` de verdad: el CLI se resuelve con `entorno.binarios`, que cubre las dos
disposiciones (el `bin` cuelga de la lib en el repo y de su padre en la instalación), y una regresión
simula la disposición instalada dentro del propio test. El gancho de `carga.py` no se toca aquí.
"""

from __future__ import annotations

import contextlib
import io
import json
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402

from gestor_modelos import almacenamiento_config  # noqa: E402
from gestor_modelos import fallback_hardware as fh  # noqa: E402
from gestor_modelos import lmstudio, rutas  # noqa: E402
from gestor_modelos.pruebas.test_motor_lmstudio import _arbol, _ServidorFalso  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDENT = "modelo-de-prueba"

# Vetos CVE reales en su formato, copiados de `vetos-cve.json`. El de IDOL-SDK lleva `paquetes:
# {torch: 2.8.0}`: alcanza la identidad desnuda y la que siga fijando ese torch, y no la reparada
# `c-8db7003+t2.15`.
VETOS_CVE = {
    "comfyui": ["v0.47.0"],
    "idol-sdk": [
        {
            "version": "c-8db7003",
            "motivo": (
                "IDOL-SDK fija torch==2.8.0, afectado por CVE-2026-24747 (código con checkpoint "
                "malicioso; weights_only no mitiga) y CVE-2025-55551 (DoS en torch.linalg.lu). El veto es de "
                "la identidad con torch 2.8.0: la versión reparada es c-8db7003+t2.15 (torch "
                "2.15.0, sin avisos OSV) y esta entrada no la alcanza. Una identidad desnuda o con los mismos "
                "pines sigue bloqueada."
            ),
            "fecha": "2026-12-08T00:00:00Z",
            "backend": "cadena-suministro",
            "causa": "cve",
            "cve": ["CVE-2026-24747", "CVE-2025-55551"],
            "paquetes": {"torch": "2.8.0"},
        }
    ],
    "seed-vc": [
        {
            "version": "c-51383ef",
            "motivo": (
                "Seed-VC fija torch==2.8.0 (CVE-2026-24747, CVE-2025-55551) y transformers==4.46.3 "
                "(CVE-2024-11392, CVE-2024-11394, CVE-2025-6638); upstream archivado el 2025-04-20. Suspendido "
                "hasta un fork mantenido y torch>=2.15.0/transformers>=5.27.0 con lock reproducible."
            ),
            "fecha": "2026-12-08T00:00:00Z",
            "backend": "cadena-suministro",
            "causa": "cve",
            "cve": [
                "CVE-2026-24747",
                "CVE-2025-55551",
                "CVE-2024-11392",
                "CVE-2024-11394",
                "CVE-2025-6638",
            ],
            "paquetes": {"torch": "2.8.0", "transformers": "4.46.3"},
        }
    ],
}


def setUpModule():
    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: se escribiría el estado real")


def perfil_falso(**cambios) -> dict:
    perfil = {
        "ram_gib": 64.0,
        "chip": "Apple M3 Max",
        "ancho_banda_gbs": 400.0,
        "techo_wired_gib": 64.0,
        "techo_wired_actual_gib": 60.0,
        "wired_reposo_gib": 6.0,
    }
    perfil.update(cambios)
    return perfil


def aplicado(**extra) -> dict:
    return {"estado": "aplicado", "motor": "llamacpp", "contexto": 32768, "ok": True, **extra}


def con_gancho(lib: str) -> str:
    """`lib` delante del `PYTHONPATH` de la suite: ahí va el gancho que fija la memoria del Mac de las pruebas. Sin él, el CLI
    mide la de verdad y en un Mac pequeño dice que el contexto no cabe."""
    return os.pathsep.join(filter(None, (lib, os.environ.get("PYTHONPATH"))))


def cli_bajo_prueba(lib: str) -> str:
    """El CLI de la lib bajo prueba en su disposición: el `bin` cuelga de la lib (repo/borrador) o de
    su padre (instalada). `entorno.binarios` resuelve las dos disposiciones y `GESTOR_BIN` manda."""
    from gestor_modelos.pruebas import entorno
    return os.path.join(entorno.binarios(lib), "modelos-control")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="fallback-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.estado = os.path.join(self.tmp, "fallback-hardware.json")
        self.eventos = []
        self.parches = [
            mock.patch.object(fh, "_ruta_estado", lambda: self.estado),
            mock.patch.object(
                fh.comparativa_motores, "auditar", lambda evento, **campos: self.eventos.append((evento, campos))
            ),
        ]
        for parche in self.parches:
            parche.start()
        self.addCleanup(self._soltar)
        self.spec = self.spec_dos_motores()
        # `_origen_pin` lee el overrides.json desde la ruta global; se fija en el sandbox para que la
        # prueba no dependa de lo que escriban otras pruebas ni del estado real.
        os.makedirs(os.path.dirname(rutas.OVERRIDES), exist_ok=True)
        with open(rutas.OVERRIDES, "w", encoding="utf-8") as f:
            json.dump({}, f)

    def _soltar(self):
        for parche in reversed(self.parches):
            parche.stop()

    def binario(self, nombre="motor") -> str:
        ruta = os.path.join(self.tmp, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ruta, 0o755)
        return ruta

    def pesos(self, nombre="pesos.gguf", gib: float = 0.0) -> str:
        ruta = os.path.join(self.tmp, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            if gib:
                f.truncate(int(gib * 1024**3))
            else:
                f.write("GGUF")
        return ruta

    def motor(
        self,
        nombre: str,
        *,
        pesos_gib: float,
        kv: int = 32,
        contexto_max: int = 262144,
        ruta: str | None = None,
        binario: str | None = None,
    ) -> dict:
        return {
            "motor": nombre,
            "binario": binario or self.binario(f"bin-{nombre}"),
            "ruta": ruta or self.pesos(f"{nombre}.gguf"),
            "pesos_gib": pesos_gib,
            "kv_kib_por_token": kv,
            "contexto_max": contexto_max,
        }

    def spec_dos_motores(self, *, actual_pesos: float = 70.0, alt: dict | None = None) -> dict:
        omlx = self.motor("omlx", pesos_gib=actual_pesos)
        llamacpp = alt or self.motor("llamacpp", pesos_gib=0.5)
        return {
            "motor": "omlx",
            "motor_elegido": "omlx",
            "contexto": 32768,
            "contexto_max": 262144,
            "pesos_gib": actual_pesos,
            "kv_kib_por_token": 64,
            "binario": omlx["binario"],
            "ruta": omlx["ruta"],
            "motores": {"omlx": omlx, "llamacpp": llamacpp},
        }

    def spec_un_motor(self) -> dict:
        spec = self.spec_dos_motores()
        spec["motores"] = {"omlx": spec["motores"]["omlx"]}
        return spec

    def degradar(
        self,
        *,
        aplicar=None,
        spec=None,
        perfil=None,
        wired=10.0,
        plazo_s=0.0,
        codigo="motor_no_cabe",
        anterior=None,
        contexto=None,
        **extra,
    ):
        base = aplicar or (lambda *a, **k: aplicado())
        espia = base if isinstance(base, mock.Mock) else mock.Mock(side_effect=base)
        argumentos = {
            "spec": spec if spec is not None else self.spec,
            "perfil": perfil if perfil is not None else perfil_falso(),
            "wired_actual": wired,
            "plazo_s": plazo_s,
            "anterior": anterior,
            "contexto": contexto,
            "ahora": time.time(),
            "avisar_fn": lambda *a, **k: None,
            "responder": lambda _ident: {"ok": True},
        }
        argumentos.update(extra)
        with mock.patch.object(fh.comparativa_motores, "aplicar", espia):
            resultado = fh.degradar(IDENT, codigo, **argumentos)
        return resultado, espia


class TestCandidatos(Base):
    def candidato(self, spec, nombre, **kwargs):
        filas = fh.candidatos(IDENT, spec, perfil_falso(), wired_actual=10.0, **kwargs)
        return next((f for f in filas if f["motor"] == nombre), None)

    def test_elige_el_que_cabe_y_excluye_el_vigente(self):
        filas = fh.candidatos(IDENT, self.spec, perfil_falso(), wired_actual=10.0)
        motores = [f["motor"] for f in filas]
        self.assertNotIn("omlx", motores)
        elegido = next(f for f in filas if f["motor"] == "llamacpp")
        self.assertTrue(elegido["cabe"])
        self.assertEqual(elegido["contexto"], 32768)
        self.assertGreater(elegido["memoria_gib"], 0.5)
        self.assertEqual(elegido["techo_gib"], 64.0)

    def test_pesos_reales_mayores_que_los_declarados(self):
        """Un catálogo desfasado no puede elegir por debajo de lo que ocupa el archivo."""
        alt = self.motor("llamacpp", pesos_gib=2.0, ruta=self.pesos("grande.gguf", gib=30.0))
        fila = self.candidato(self.spec_dos_motores(alt=alt), "llamacpp")
        self.assertEqual(fila["pesos_gib"], 30.0)
        self.assertGreaterEqual(fila["memoria_gib"], 30.0)

    def test_no_pide_mas_contexto_del_que_admite_el_candidato(self):
        """Candidato con 32K y contexto actual 128K → se elige a 32K, no a 128K."""
        alt = self.motor("llamacpp", pesos_gib=0.5, kv=4, contexto_max=32768)
        spec = self.spec_dos_motores(alt=alt)
        spec["contexto"] = 131072
        fila = self.candidato(spec, "llamacpp")
        self.assertTrue(fila["cabe"])
        self.assertEqual(fila["contexto"], 32768)
        self.assertLessEqual(fila["contexto"], 32768)

    def test_excluye_el_motor_que_acaba_de_fallar(self):
        """El origen puede venir del llamador y no coincidir con el `spec`."""
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        spec["motores"]["mlx-serve"] = self.motor("mlx-serve", pesos_gib=0.5)
        filas = fh.candidatos(IDENT, spec, perfil_falso(), wired_actual=10.0, excluir={"llamacpp"})
        motores = [f["motor"] for f in filas]
        self.assertNotIn("llamacpp", motores)
        self.assertIn("mlx-serve", motores)

    def test_un_motor_no_registrado_se_descarta_con_motivo(self):
        """Un motor que no está instalado (fuera del registro de Brida) se descarta con su motivo."""
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        registro = dict(fh.motores.registro())
        registro.pop("llamacpp", None)
        with (parches_motores.parchear(fh.motores, "registro", return_value=registro),
              parches_motores.parchear(fh.motores, "resolver", lambda m: m)):
            fila = self.candidato(spec, "llamacpp")
        self.assertIsNotNone(fila)
        self.assertFalse(fila["cabe"])
        self.assertEqual(fila["motivo_descarte"], "el motor no está en el registro de Brida")

    def test_binario_en_volumen_caido_se_excluye_sin_tocar_los_pesos(self):
        alt = self.motor("llamacpp", pesos_gib=0.5, binario="/Volumes/caido/llama-server")
        spec = self.spec_dos_motores(alt=alt)
        real = almacenamiento_config.estado_ruta

        def sonda(ruta, **kwargs):
            if "caido" in str(ruta):
                return almacenamiento_config.INACCESIBLE, None
            return real(ruta, **kwargs)

        with mock.patch.object(fh.almacenamiento_config, "estado_ruta", side_effect=sonda):
            inicio = time.monotonic()
            fila = self.candidato(spec, "llamacpp")
            transcurrido = time.monotonic() - inicio
        self.assertFalse(fila["cabe"])
        self.assertIn("no responde", fila["motivo_descarte"])
        self.assertLess(transcurrido, 1.0)

    def test_motor_fuera_del_registro_no_se_acepta_por_el_path(self):
        """Un nombre que coincide con un ejecutable del PATH no es un motor."""
        spec = dict(self.spec)
        spec["motores"] = dict(self.spec["motores"])
        spec["motores"]["ls"] = self.motor("ls", pesos_gib=0.1)
        with mock.patch.object(fh.shutil, "which", return_value="/bin/ls"):
            fila = self.candidato(spec, "ls")
        self.assertFalse(fila["cabe"])
        self.assertIn("registro", fila["motivo_descarte"])

    def test_filtra_por_modalidad(self):
        """Un motor de música no sirve para un modelo de texto aunque esté enlazado."""
        spec = dict(self.spec)
        spec["motores"] = dict(self.spec["motores"])
        spec["motores"]["acestep"] = self.motor("acestep", pesos_gib=0.1)
        fila = self.candidato(spec, "acestep")
        self.assertFalse(fila["cabe"])
        self.assertIn("modalidad", fila["motivo_descarte"])

    def test_ollama_del_registro_por_su_binario(self):
        """Ollama sigue entrando: está en el registro y su binario es el declarado por él."""
        spec = dict(self.spec)
        spec["motores"] = dict(self.spec["motores"])
        spec["motores"]["ollama"] = {"modelo_ollama": "qwen3:8b", "pesos_gib": 6.0, "kv_kib_por_token": 32}
        with mock.patch.object(fh.shutil, "which", return_value="/usr/local/bin/ollama"):
            fila = self.candidato(spec, "ollama")
        self.assertTrue(fila["cabe"])
        self.assertEqual(fila["motor"], "ollama")

    def _spec_con_lmstudio(self):
        spec = dict(self.spec)
        spec["motores"] = dict(self.spec["motores"])
        spec["motores"]["lmstudio"] = self.motor("lmstudio", pesos_gib=0.5)
        return spec

    def test_lmstudio_externo_es_candidato_cuando_esta_instalado(self):
        """LM Studio es un motor soportado; detectado y con su servidor respondiendo
        (doble), el recomendador lo compara como a los demás y no se lo descarta por
        ser externo."""
        with _ServidorFalso(["modelo-de-prueba"]) as srv:
            raiz = os.path.join(self.tmp, "lmstudio-falsa")
            _arbol(raiz, puerto=srv.puerto)
            with mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
                fila = self.candidato(self._spec_con_lmstudio(), "lmstudio")
        self.assertIsNotNone(fila)
        self.assertIsNone(fila["motivo_descarte"])
        self.assertTrue(fila["cabe"])

    def test_lmstudio_instalado_sin_servidor_no_es_candidato(self):
        """La condición es detectado y su servidor respondiendo; sin servidor no puede
        servir nada y el motivo se informa."""
        raiz = os.path.join(self.tmp, "lmstudio-apagado")
        _arbol(raiz)  # puerto libre sin nadie escuchando: su servidor no responde
        with mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
            fila = self.candidato(self._spec_con_lmstudio(), "lmstudio")
        self.assertIsNotNone(fila)
        self.assertFalse(fila["cabe"])
        self.assertIn("servidor no responde", fila["motivo_descarte"] or "")

    def test_lmstudio_servidor_sin_modelos_sigue_es_candidato(self):
        """El servidor responde aunque no tenga modelos: entra como candidato medible."""
        with _ServidorFalso([]) as srv:
            raiz = os.path.join(self.tmp, "lmstudio-vacio")
            _arbol(raiz, puerto=srv.puerto)
            with mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
                fila = self.candidato(self._spec_con_lmstudio(), "lmstudio")
        self.assertIsNotNone(fila)
        self.assertIsNone(fila["motivo_descarte"])

    def test_lmstudio_gana_por_medicion_sin_prioridad_fija(self):
        """LM Studio entra como candidato medible y gana por medición; ninguna prioridad
        fija lo deja por debajo del resto, ni en la elección ni en su fila de
        `motores`."""
        with _ServidorFalso(["modelo-de-prueba"]) as srv:
            raiz = os.path.join(self.tmp, "lmstudio-ganador")
            _arbol(raiz, puerto=srv.puerto)
            spec = self._spec_con_lmstudio()
            spec["motores"]["lmstudio"]["tok_s_medido"] = 80.0
            spec["motores"]["llamacpp"]["tok_s_medido"] = 20.0
            with mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
                filas = fh.candidatos(IDENT, spec, perfil_falso(), wired_actual=10.0)
                fila = lmstudio.fila(lmstudio.estado(raiz=raiz))
        elegibles = [f for f in filas if f.get("cabe")]
        self.assertTrue(elegibles)
        self.assertEqual(elegibles[0]["motor"], "lmstudio")
        self.assertNotEqual(fila.get("prioridad"), "ultima")

    def test_sin_medicion_no_se_elige(self):
        filas = fh.candidatos(IDENT, self.spec, perfil_falso(), wired_actual=None)
        self.assertTrue(filas)
        self.assertTrue(all(not f["cabe"] for f in filas))
        self.assertIn("memoria del Mac", filas[0]["motivo_descarte"])

    def test_orden_por_velocidad_y_memoria(self):
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        spec["motores"]["llamacpp"]["tok_s_medido"] = 20.0
        spec["motores"]["mlx-serve"] = self.motor("mlx-serve", pesos_gib=0.4)
        spec["motores"]["mlx-serve"]["tok_s_medido"] = 30.0
        filas = [f for f in fh.candidatos(IDENT, spec, perfil_falso(), wired_actual=10.0) if f["cabe"]]
        self.assertEqual([f["motor"] for f in filas], ["mlx-serve", "llamacpp"])

    def test_motor_bloqueado_en_el_registro_no_es_candidato(self):
        registro = dict(fh.motores.registro())
        registro["llamacpp"] = {**registro.get("llamacpp", {}), "bloqueo": {"motivo": "CVE"}}
        with parches_motores.parchear(fh.motores, "registro", return_value=registro):
            fila = self.candidato(self.spec, "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertIn("bloqueado", fila["motivo_descarte"])

    def test_bloqueo_sin_cve_conserva_su_texto(self):
        """Un bloqueo que no procede de un veto por CVE conserva el texto de siempre."""
        registro = dict(fh.motores.registro())
        registro["llamacpp"] = {
            **registro.get("llamacpp", {}),
            "bloqueo": {"issue": "#735", "motivo": "espera la corrección del fabricante"},
        }
        with parches_motores.parchear(fh.motores, "registro", return_value=registro):
            fila = self.candidato(self.spec, "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertEqual(fila["motivo_descarte"], "el motor está bloqueado en el registro")

    def test_bloqueo_sin_cve_con_veto_activo_conserva_su_texto(self):
        """El bloqueo de otro origen conserva su texto aunque la versión activa esté vetada."""
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        registro = dict(fh.motores.registro())
        registro["llamacpp"] = {
            **registro.get("llamacpp", {}),
            "bloqueo": {"issue": "#735", "motivo": "espera la corrección del fabricante"},
        }
        with open(os.path.join(self.tmp, "malos.json"), "w", encoding="utf-8") as f:
            json.dump({"llamacpp": ["1.2.3"]}, f)
        with (
            parches_motores.parchear(fh.motores, "registro", return_value=registro),
            parches_motores.parchear(fh.motores, "version_instalada", return_value="1.2.3"),
            parches_motores.parchear(fh.motores, "MALOS", os.path.join(self.tmp, "malos.json")),
        ):
            fila = self.candidato(spec, "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertEqual(fila["motivo_descarte"], "el motor está bloqueado en el registro")

    def test_version_vetada_por_u7_no_es_candidata(self):
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        spec["modalidad"] = "3d"
        spec["motores"]["idol-sdk"] = self.motor("idol-sdk", pesos_gib=0.5)
        with (
            parches_motores.parchear(fh.motores, "version_instalada", return_value="c-8db7003"),
            parches_motores.parchear(fh.motores, "vetos", create=True, return_value={"c-8db7003": {"motivo": "CVE-DE-PRUEBA"}}),
            mock.patch.object(fh.util, "guardar_json") as guardar,
        ):
            fila = self.candidato(spec, "idol-sdk")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])
        guardar.assert_not_called()  # el pin no se toca

    def test_version_vetada_en_motores_malos_tampoco(self):
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        with open(os.path.join(self.tmp, "malos.json"), "w", encoding="utf-8") as f:
            json.dump({"llamacpp": ["1.2.3"]}, f)
        with (
            parches_motores.parchear(fh.motores, "version_instalada", return_value="1.2.3"),
            parches_motores.parchear(fh.motores, "MALOS", os.path.join(self.tmp, "malos.json")),
        ):
            fila = self.candidato(spec, "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])

    def test_si_los_vetos_de_u7_no_se_pueden_leer_no_es_candidato(self):
        """Con la API de vetos presente, un veto ilegible falla cerrado: no se arranca lo que podría estar
        vetado."""
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        with (
            parches_motores.parchear(fh.motores, "version_instalada", return_value="1.2.3"),
            parches_motores.parchear(fh.motores, "vetos", create=True, side_effect=RuntimeError("vetos ilegibles")),
        ):
            fila = self.candidato(spec, "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])

    def test_usa_la_ruta_real_para_medir_los_pesos(self):
        enlace = self.pesos("enlace.gguf", gib=0.1)
        real = self.pesos("real.gguf", gib=30.0)
        alt = self.motor("llamacpp", pesos_gib=1.0, ruta=enlace)
        spec = self.spec_dos_motores(alt=alt)
        original = almacenamiento_config.estado_ruta

        def sonda(ruta, **kwargs):
            if ruta == enlace:
                return almacenamiento_config.EXISTE, real
            return original(ruta, **kwargs)

        with mock.patch.object(fh.almacenamiento_config, "estado_ruta", side_effect=sonda):
            fila = self.candidato(spec, "llamacpp")
        self.assertEqual(fila["pesos_gib"], 30.0)


class TestVetosU7Reales(Base):
    """El fallback contra la interfaz real de vetos (sin `create=True`), con los CVE reales y el
    catálogo (`idol-sdk` con torch 2.15.0 y sufijo `t2.15`)."""

    def setUp(self):
        super().setUp()
        self.motores = fh.motores
        self.catalogo = os.path.join(self.tmp, "motores.json")
        with open(os.path.join(LIB, "gestor_modelos", "motores.json"), encoding="utf-8") as f:
            registro = json.load(f)
        idol = registro["idol-sdk"]["origen"]
        idol["requisitos_lista"] = [
            "torch==2.15.0" if linea == "torch==2.8.0" else linea for linea in idol["requisitos_lista"]
        ]
        idol["sufijo_version"] = "t2.15"  # el que declara para la identidad reparada
        for motor in ("acestep", "comfyui"):
            registro.setdefault(motor, {})
        with open(self.catalogo, "w", encoding="utf-8") as f:
            json.dump(registro, f)
        self.malos = os.path.join(self.tmp, "motores-malos.json")
        with open(self.malos, "w", encoding="utf-8") as f:
            json.dump(VETOS_CVE, f)
        self.instalados = os.path.join(self.tmp, "motores-instalados.json")
        with open(self.instalados, "w", encoding="utf-8") as f:
            json.dump({"idol-sdk": {"version": "c-8db7003+t2.15"}}, f)
        self.activas = {}
        nuevos = [
            parches_motores.parchear(self.motores, "REGISTRO", self.catalogo),
            parches_motores.parchear(self.motores, "MALOS", self.malos),
            parches_motores.parchear(self.motores, "INSTALADOS", self.instalados),
            parches_motores.parchear(self.motores, "MARCADOR_VETOS", os.path.join(self.tmp, "motores-vetos.creado")),
            parches_motores.parchear(
                self.motores, "version_instalada", side_effect=lambda motor: self.activas.get(self.motores.resolver(motor))
            ),
            parches_motores.parchear(fh, "motores", self.motores),
        ]
        for parche in nuevos:
            parche.start()
        self.parches.extend(nuevos)

    def fila(self, spec, motor):
        filas = fh.candidatos(IDENT, spec, perfil_falso(), wired_actual=10.0)
        return next((f for f in filas if f["motor"] == motor), None)

    def spec_con(self, *motores):
        """El motor vigente (omlx) más los nombrados, cada uno con su clave real en `motores`."""
        spec = self.spec_dos_motores()
        spec["motores"] = {"omlx": spec["motores"]["omlx"]}
        for motor in motores:
            spec["motores"][motor] = self.motor(motor, pesos_gib=0.5)
        return spec

    def olvidar(self):
        """Borra la idempotencia entre subcasos del mismo test (cada uno cambia la identidad activa)."""
        with contextlib.suppress(FileNotFoundError):
            os.remove(self.estado)

    def pin(self):
        with open(self.instalados, encoding="utf-8") as f:
            return f.read()

    def test_la_decision_real_de_u7_distingue_las_identidades_de_idol(self):
        """El catálogo temporal hace que la reparada quede libre y la vieja (o `+t2.8`) no."""
        malas = self.motores.versiones_malas("idol-sdk")
        self.assertTrue(self.motores._vetada("c-8db7003", malas, "idol-sdk"))
        self.assertFalse(self.motores._vetada("c-8db7003+t2.15", malas, "idol-sdk"))
        self.assertTrue(self.motores._vetada("c-8db7003+t2.8", malas, "idol-sdk"))
        self.assertTrue(self.motores._vetada("c-51383ef", self.motores.versiones_malas("seed-vc"), "seed-vc"))

    def test_seed_vc_vetado_por_cve_no_se_elige_y_el_motivo_es_el_veto(self):
        spec = self.spec_con("seed-vc", "acestep")
        spec["modalidad"] = "audio"
        spec["motores"]["seed-vc"]["tok_s_medido"] = 99.0  # ganaría si el veto no se consultara
        spec["motores"]["acestep"]["tok_s_medido"] = 10.0
        self.activas = {"seed-vc": "c-51383ef"}
        antes = self.pin()
        fila = self.fila(spec, "seed-vc")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])
        self.assertIn("c-51383ef", fila["motivo_descarte"])
        resultado, llamada = self.degradar(spec=spec, plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(llamada.call_args.args[1], "acestep")
        self.assertNotEqual(llamada.call_args.args[1], "seed-vc")
        self.assertEqual(self.pin(), antes)  # el pin no cambia

    def test_el_motivo_del_bloqueo_por_cve_nombra_el_veto_y_los_cve(self):
        """El motivo del bloqueo por CVE nombra el veto y los CVE, con o sin versión activa."""
        spec = self.spec_con("seed-vc")
        spec["modalidad"] = "audio"
        with open(self.malos, encoding="utf-8") as f:
            cves = json.load(f)["seed-vc"][0]["cve"]

        self.activas = {"seed-vc": "c-51383ef"}
        fila = self.fila(spec, "seed-vc")
        self.assertFalse(fila["cabe"])
        motivo = fila["motivo_descarte"]
        self.assertIn("vetada", motivo)
        self.assertIn("c-51383ef", motivo)
        self.assertNotIn("bloqueado en el registro", motivo)
        for cve in cves:
            self.assertIn(cve, motivo)

        self.activas = {}  # sin versión activa: el bloqueo se nombra sin versión
        fila = self.fila(spec, "seed-vc")
        self.assertFalse(fila["cabe"])
        motivo = fila["motivo_descarte"]
        self.assertIn("vetado por seguridad", motivo)
        self.assertNotIn("bloqueado en el registro", motivo)
        self.assertNotIn("c-51383ef", motivo)
        for cve in cves:
            self.assertIn(cve, motivo)

    def test_bloqueo_de_otro_origen_con_veto_cve_conserva_su_texto(self):
        """Un bloqueo sin datos CVE conserva su texto aunque la versión activa tenga veto por CVE."""
        with open(self.catalogo, encoding="utf-8") as f:
            registro = json.load(f)
        registro["seed-vc"]["bloqueo"] = {"issue": "#735", "motivo": "pánico del kernel"}
        with open(self.catalogo, "w", encoding="utf-8") as f:
            json.dump(registro, f, ensure_ascii=False)
        spec = self.spec_con("seed-vc")
        spec["modalidad"] = "audio"
        self.activas = {"seed-vc": "c-51383ef"}
        fila = self.fila(spec, "seed-vc")
        self.assertFalse(fila["cabe"])
        self.assertEqual(fila["motivo_descarte"], "el motor está bloqueado en el registro")

    def test_el_motivo_del_veto_sin_bloqueo_nombra_los_cve(self):
        """Un veto CVE sin bloqueo del registro también nombra los CVE en su motivo."""
        spec = self.spec_con("idol-sdk")
        spec["modalidad"] = "3d"
        self.activas = {"idol-sdk": "c-8db7003"}
        fila = self.fila(spec, "idol-sdk")
        self.assertFalse(fila["cabe"])
        motivo = fila["motivo_descarte"]
        self.assertIn("vetada", motivo)
        self.assertIn("c-8db7003", motivo)
        with open(self.malos, encoding="utf-8") as f:
            cves = json.load(f)["idol-sdk"][0]["cve"]
        for cve in cves:
            self.assertIn(cve, motivo)

    def test_idol_sdk_veta_la_identidad_antigua_y_deja_libre_la_reparada(self):
        spec = self.spec_con("idol-sdk", "comfyui")
        spec["modalidad"] = "3d"
        spec["motores"]["idol-sdk"]["tok_s_medido"] = 99.0  # ganaría si el veto no se consultara
        spec["motores"]["comfyui"]["tok_s_medido"] = 10.0
        antes = self.pin()

        self.activas = {"idol-sdk": "c-8db7003"}
        fila = self.fila(spec, "idol-sdk")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])
        self.assertIn("c-8db7003", fila["motivo_descarte"])
        resultado, llamada = self.degradar(spec=spec, plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(llamada.call_args.args[1], "comfyui")

        self.olvidar()
        self.activas = {"idol-sdk": "c-8db7003+t2.15"}
        sola = self.spec_con("idol-sdk")
        sola["modalidad"] = "3d"
        fila = self.fila(sola, "idol-sdk")
        self.assertTrue(fila["cabe"], fila)
        resultado, llamada = self.degradar(spec=sola, plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(llamada.call_args.args[1], "idol-sdk")

        self.olvidar()
        self.activas = {"idol-sdk": "c-8db7003+t2.8"}
        fila = self.fila(spec, "idol-sdk")
        self.assertFalse(fila["cabe"])
        self.assertIn("vetada", fila["motivo_descarte"])
        self.assertEqual(self.pin(), antes)


class TestVeredicto(unittest.TestCase):
    def test_texto_desde_el_codigo_sin_jerga(self):
        texto = fh.veredicto(
            IDENT, {"motor": "llamacpp", "contexto": 131072, "memoria_gib": 13.9, "techo_gib": 64.0}, "motor_no_cabe"
        )
        self.assertTrue(texto.startswith("Usé llama.cpp a 128K porque el motor elegido no cabía en memoria"), texto)
        self.assertIn("13,9 GB", texto)
        self.assertNotIn("wired", texto)
        self.assertNotIn("al encender", texto)
        self.assertTrue(texto.endswith("."))

    def test_codigo_de_vigilante_y_desconocido(self):
        self.assertIn(
            "se colgó varias veces",
            fh.veredicto(IDENT, {"motor": "llamacpp", "contexto": 32768}, "vigilante_reinicios"),
        )
        self.assertIn("falló", fh.veredicto(IDENT, {"motor": "llamacpp", "contexto": 32768}, "inventado"))

    def test_sale_en_el_idioma_de_la_app(self):
        cand = {"motor": "llamacpp", "contexto": 32768}
        for idioma, esperado in (("en", "I used llama.cpp at 32K because the chosen engine didn’t fit in memory."),
                                 ("zh-Hans", "已改用 llama.cpp（上下文 32K），因为所选引擎超出了可用内存。")):
            with self.subTest(idioma), mock.patch.object(fh.idioma, "resolver", lambda *_: idioma):
                self.assertEqual(fh.veredicto(IDENT, cand, "motor_no_cabe"), esperado)
                self.assertIn("13.9 GB", fh.veredicto(IDENT, {**cand, "memoria_gib": 13.9, "techo_gib": 64}, "manual"))


class TestContratoNuncaLanza(Base):
    def test_entradas_invalidas_devuelven_error_tipado(self):
        self.assertEqual(fh.degradar("", "motor_no_cabe")["codigo_error"], "ident_invalido")
        self.assertEqual(fh.degradar(IDENT, "inventado")["codigo_error"], "motivo_desconocido")
        with mock.patch.object(fh, "_spec_vigente", lambda ident: {}):
            self.assertEqual(fh.degradar(IDENT, "motor_no_cabe")["codigo_error"], "sin_modelo")
        self.assertEqual(
            fh.degradar(
                IDENT, "motor_no_cabe", anterior={"motor": "", "contexto": 0}, spec={"nombre": "sin motor"}, plazo_s=0
            )["codigo_error"],
            "sin_anterior",
        )
        self.assertEqual(
            fh.degradar(IDENT, "motor_no_cabe", perfil={"techo_wired_gib": 64}, spec=self.spec, plazo_s=0)[
                "codigo_error"
            ],
            "perfil_incompleto",
        )

    def test_una_excepcion_de_aplicar_no_se_propaga(self):
        def revienta(*a, **k):
            raise RuntimeError("motor roto")

        resultado, _ = self.degradar(aplicar=revienta)
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "aplicar_excepcion")
        self.assertIn("No se pudo cambiar de motor", resultado["veredicto"])

    def test_una_excepcion_al_calcular_candidatos_no_se_propaga(self):
        with mock.patch.object(fh, "candidatos", side_effect=KeyError("perfil roto")):
            resultado, _ = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "aplicar_excepcion")

    def test_estado_corrupto_devuelve_error_y_se_recupera_en_la_siguiente(self):
        with open(self.estado, "w", encoding="utf-8") as f:
            f.write("{no es json")
        resultado, llamada = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "estado_invalido")
        llamada.assert_not_called()
        self.assertTrue(any(n.startswith("fallback-hardware.json.corrupto-") for n in os.listdir(self.tmp)))
        self.assertIn("fallback-estado-corrupto", [e for e, _ in self.eventos])
        segundo, llamada = self.degradar()
        self.assertEqual(segundo["estado"], "degradado")
        llamada.assert_called_once()

    def test_estado_parseable_con_fecha_o_codigos_invalidos_no_lanza(self):
        with open(self.estado, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "degradaciones": {
                        "k": {"estado": "degradado", "fecha": "rota", "codigo_motivo": "inventado", "anterior": {}}
                    }
                },
                f,
            )
        resultado, llamada = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "estado_invalido")
        llamada.assert_not_called()
        with open(self.estado, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "degradaciones": {
                        "k": {"estado": "degradado", "fecha": time.time(), "codigo_motivo": "inventado", "anterior": {}}
                    }
                },
                f,
            )
        resultado, llamada = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "estado_invalido")
        llamada.assert_not_called()
        with open(self.estado, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "degradaciones": {
                        "k": {
                            "estado": "degradado",
                            "fecha": time.time(),
                            "codigo_motivo": "motor_no_cabe",
                            "anterior": {},
                            "veredicto": 42,
                        }
                    }
                },
                f,
            )
        resultado, llamada = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "estado_invalido")
        llamada.assert_not_called()


class TestIdempotenciaYConcurrencia(Base):
    def test_misma_clave_no_degrada_dos_veces_y_otro_codigo_si(self):
        primero, llamada = self.degradar()
        segundo, _ = self.degradar()
        self.assertFalse(primero["idempotente"])
        self.assertTrue(segundo["idempotente"])
        self.assertEqual(llamada.call_count, 1)
        tercero, llamada = self.degradar(codigo="motor_no_responde")
        self.assertFalse(tercero["idempotente"])
        self.assertEqual(llamada.call_count, 1)

    def test_concurrencia_solo_aplica_una_vez(self):
        contador = {"n": 0}
        cerrojo = threading.Lock()

        def lento(*a, **k):
            with cerrojo:
                contador["n"] += 1
            time.sleep(0.2)
            return aplicado()

        resultados = []

        def una():
            resultados.append(
                fh.degradar(
                    IDENT,
                    "motor_no_cabe",
                    spec=self.spec,
                    perfil=perfil_falso(),
                    wired_actual=10.0,
                    plazo_s=0,
                    ahora=time.time(),
                    avisar_fn=lambda *a, **k: None,
                )
            )

        with mock.patch.object(fh.comparativa_motores, "aplicar", lento):
            hilos = [threading.Thread(target=una) for _ in range(3)]
            for hilo in hilos:
                hilo.start()
            for hilo in hilos:
                hilo.join()
        self.assertEqual(contador["n"], 1, resultados)
        self.assertIn("degradado", [r["estado"] for r in resultados])
        self.assertTrue(all(r["estado"] in ("degradado", "error") for r in resultados))

    def test_un_error_no_bloquea_el_reintento(self):
        primero, _ = self.degradar(aplicar=lambda *a, **k: (_ for _ in ()).throw(RuntimeError("x")))
        self.assertEqual(primero["estado"], "error")
        segundo, llamada = self.degradar()
        self.assertEqual(segundo["estado"], "degradado")
        llamada.assert_called_once()

    def test_sin_alternativa_caduca_si_cambia_la_medicion(self):
        primero, _ = self.degradar(spec=self.spec_un_motor(), wired=10.0)
        self.assertEqual(primero["estado"], "sin_alternativa")
        segundo, llamada = self.degradar(wired=12.0)
        self.assertEqual(segundo["estado"], "degradado")
        llamada.assert_called_once()

    def test_una_medicion_ausente_no_bloquea_el_reintento(self):
        # Sin medición por ninguna de las dos fuentes: la de hardware.memoria_medida y el wired.
        with mock.patch.object(fh.procesos, "wired_gib", return_value=None), \
                mock.patch.object(fh.hardware, "memoria_medida", create=True, return_value={}):
            primero, _ = self.degradar(wired=None)
        self.assertEqual(primero["estado"], "sin_alternativa")
        segundo, llamada = self.degradar(wired=10.0)
        self.assertEqual(segundo["estado"], "degradado")
        llamada.assert_called_once()

    def test_sin_reserva_durable_no_se_aplica(self):
        with mock.patch.object(fh.util, "guardar_json", side_effect=OSError("sin estado")):
            resultado, llamada = self.degradar()
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "reserva")
        self.assertFalse(resultado["idempotencia_guardada"])
        llamada.assert_not_called()

    def test_memoria_actual_usa_la_medicion_unica_de_uap02(self):
        # Se simula su función con `create=True`, igual que la real.
        with mock.patch.object(
            fh.hardware, "memoria_medida", create=True, return_value={"total_gib": 64.0, "disponible_gib": 54.0}
        ):
            self.assertEqual(fh.memoria_actual(), 10.0)
        with (
            mock.patch.object(
                fh.hardware, "memoria_medida", create=True, return_value={"total_gib": 64.0, "disponible_gib": None}
            ),
            mock.patch.object(fh.procesos, "wired_gib", return_value=9.5),
        ):
            self.assertEqual(fh.memoria_actual(), 9.5)  # medición incompleta: se usa el wired
        with (
            mock.patch.object(fh.hardware, "memoria_medida", None, create=True),
            mock.patch.object(fh.procesos, "wired_gib", return_value=12.3),
        ):
            self.assertEqual(fh.memoria_actual(), 12.3)
        with (
            mock.patch.object(fh.hardware, "memoria_medida", create=True, side_effect=OSError("roto")),
            mock.patch.object(fh.procesos, "wired_gib", return_value=7.0),
        ):
            self.assertEqual(fh.memoria_actual(), 7.0)

    def test_degrada_nunca_elige_el_motor_de_anterior(self):
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        spec["motores"]["mlx-serve"] = self.motor("mlx-serve", pesos_gib=0.5)
        resultado, llamada = self.degradar(spec=spec, anterior={"motor": "llamacpp", "contexto": 32768})
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(llamada.call_args.args[1], "mlx-serve")
        self.assertNotEqual(llamada.call_args.args[1], "llamacpp")

    def test_degradar_no_arranca_un_motor_con_version_vetada(self):
        """Integración: la versión vetada ni se elige ni se lanza; se usa la sana."""
        spec = self.spec_dos_motores(alt=self.motor("llamacpp", pesos_gib=0.5))
        spec["motores"]["mlx-serve"] = self.motor("mlx-serve", pesos_gib=0.5)

        def version(motor):
            return "c-8db7003" if motor == "llamacpp" else None

        with (
            parches_motores.parchear(fh.motores, "version_instalada", side_effect=version),
            parches_motores.parchear(
                fh.motores,
                "vetos",
                create=True,
                side_effect=lambda ident: {"c-8db7003": {"motivo": "CVE"}} if ident == "llamacpp" else {},
            ),
        ):
            resultado, llamada = self.degradar(spec=spec, plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(llamada.call_args.args[1], "mlx-serve")

    def test_si_falla_solo_el_guardado_final_se_informa(self):
        llamadas = []

        def guardar(ruta, datos):
            llamadas.append(ruta)
            if len(llamadas) >= 2:
                raise OSError("sin estado")

        with mock.patch.object(fh.util, "guardar_json", side_effect=guardar):
            resultado, _ = self.degradar()
        self.assertEqual(resultado["estado"], "degradado")
        self.assertFalse(resultado["idempotencia_guardada"])

    def test_el_ttl_corto_se_impone_por_tiempo_no_solo_por_medicion(self):
        # 301 s en duro, no `fh.TTL_CORTO_S`: si el TTL sube a una hora, esta prueba tiene que fallar.
        primero, _ = self.degradar(spec=self.spec_un_motor(), wired=10.0, ahora=1000.0)
        self.assertEqual(primero["estado"], "sin_alternativa")
        segundo, llamada = self.degradar(wired=10.0, ahora=1301.0)
        self.assertEqual(segundo["estado"], "degradado")
        llamada.assert_called_once()


class TestReversion(Base):
    def test_vuelta_atras_comprobada(self):
        resultado, _ = self.degradar(aplicar=lambda *a, **k: {"estado": "revertido", "ok": True})
        self.assertEqual(resultado["estado"], "revertido")
        self.assertIn("se volvió a oMLX", resultado["veredicto"])
        self.assertEqual(resultado["motor"], "omlx")
        self.assertIsNone(resultado["memoria_gib"])
        self.assertEqual(resultado["intentado"]["motor"], "llamacpp")

    def test_vuelta_atras_no_confirmada_no_miente(self):
        resultado, _ = self.degradar(aplicar=lambda *a, **k: {"estado": "revertido", "ok": False})
        self.assertEqual(resultado["estado"], "reversion_incompleta")
        self.assertNotIn("volví a", resultado["veredicto"])
        self.assertIn("no se pudo confirmar", resultado["veredicto"])
        self.assertIsNone(resultado["motor"])
        self.assertEqual(resultado["intentado"]["motor"], "llamacpp")

    def test_sin_ok_se_trata_como_no_confirmada(self):
        resultado, _ = self.degradar(aplicar=lambda *a, **k: {"estado": "revertido"})
        self.assertEqual(resultado["estado"], "reversion_incompleta")


class TestPlazo(Base):
    def test_un_aplicar_colgado_se_corta_y_devuelve_plazo(self):
        def lento(*a, **k):
            time.sleep(10)
            return aplicado()

        inicio = time.monotonic()
        resultado, _ = self.degradar(aplicar=lento, plazo_s=0.4)
        transcurrido = time.monotonic() - inicio
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "plazo")
        self.assertLess(transcurrido, 4.0)

    def test_el_timeout_no_deja_subprocesos_vivos(self):
        pidfile = os.path.join(self.tmp, "hijo.pid")

        def lento(*a, **k):
            hijo = subprocess.Popen(["/bin/sleep", "60"])
            with open(pidfile, "w", encoding="utf-8") as f:
                f.write(str(hijo.pid))
            time.sleep(10)
            return aplicado()

        resultado, _ = self.degradar(aplicar=lento, plazo_s=0.5)
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(resultado["codigo_error"], "plazo")
        pid = None
        for _ in range(60):
            try:
                with open(pidfile, encoding="utf-8") as f:
                    pid = int(f.read().strip())
                break
            except (OSError, ValueError):
                time.sleep(0.05)
        self.assertIsNotNone(pid, "el hijo no llegó a lanzar el subprocess")
        for _ in range(60):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_el_plazo_cero_desactiva_el_hijo(self):
        resultado, llamada = self.degradar(plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        llamada.assert_called_once()


class TestAuditoria(Base):
    def setUp(self):
        super().setUp()
        self.parches.pop().stop()  # aquí se usa el auditar real, que escribe en AUDIT
        self.auditoria = os.path.join(self.tmp, "auditoria.jsonl")
        for parche in (
            mock.patch.object(fh.comparativa_motores, "DIR", self.tmp),
            mock.patch.object(fh.comparativa_motores, "AUDIT", self.auditoria),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def test_los_eventos_quedan_y_nada_contamina_stdout(self):
        salida = io.StringIO()
        with contextlib.redirect_stdout(salida):
            resultado, _ = self.degradar(plazo_s=0)
        self.assertEqual(resultado["estado"], "degradado")
        self.assertEqual(salida.getvalue(), "")
        with open(self.auditoria, encoding="utf-8") as f:
            eventos = [json.loads(x)["evento"] for x in f if x.strip()]
        self.assertIn("fallback-reserva", eventos)
        self.assertIn("fallback-aplicando", eventos)
        self.assertIn("fallback-degradado", eventos)


class TestPuntaAPuntaCLI(unittest.TestCase):
    """El módulo contra el CLI de verdad de la lib bajo prueba, en su disposición, con HOME y estado aislados."""

    IDENT = "modelo-cli"

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="fallback-e2e-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.home = os.path.join(self.tmp, "home")
        self.estado_dir = os.path.join(self.tmp, "estado")
        self.bin_dir = os.path.join(self.home, "ordenes")
        os.makedirs(os.path.join(self.home, ".minimax"))
        os.makedirs(self.bin_dir)
        os.makedirs(self.estado_dir)
        self.binario = self._binario()
        self.pesos_actual = self._archivo("omlx.gguf")
        self.pesos_alt = self._archivo("llama.gguf")
        os.makedirs(os.path.join(self.tmp, "cli"))
        self.cli = os.path.join(self.tmp, "cli", "modelos-control")
        os.symlink(cli_bajo_prueba(LIB), self.cli)  # como un enlace de ~/.local/bin
        self.spec = {
            "motor": "omlx",
            "motor_elegido": "omlx",
            "contexto": 131072,
            "contexto_max": 262144,
            "pesos_gib": 70.0,
            "kv_kib_por_token": 64,
            "binario": self.binario,
            "ruta": self.pesos_actual,
            "motores": {
                "omlx": {
                    "motor": "omlx",
                    "binario": self.binario,
                    "ruta": self.pesos_actual,
                    "pesos_gib": 70.0,
                    "kv_kib_por_token": 64,
                },
                "llamacpp": {
                    "motor": "llamacpp",
                    "binario": self.binario,
                    "ruta": self.pesos_alt,
                    "pesos_gib": 8.0,
                    "kv_kib_por_token": 32,
                },
            },
        }
        self.catalogo = os.path.join(self.estado_dir, "catalogo.json")
        self.catalogo_home = os.path.join(self.home, ".minimax", "modelos-locales.json")
        self.overrides = os.path.join(self.estado_dir, "overrides.json")
        for ruta in (self.catalogo, self.catalogo_home):
            with open(ruta, "w", encoding="utf-8") as f:
                json.dump({"modelos": {self.IDENT: self.spec}}, f, ensure_ascii=False)
        with open(self.overrides, "w", encoding="utf-8") as f:
            json.dump({}, f)
        self.sincronizaciones = os.path.join(self.home, "sincronizaciones.log")
        self._sincronizador()
        self.spec_file = os.path.join(self.tmp, "spec.json")
        with open(self.spec_file, "w", encoding="utf-8") as f:
            json.dump(self.spec, f, ensure_ascii=False)

    def _archivo(self, nombre: str) -> str:
        ruta = os.path.join(self.home, nombre)
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + b"\0" * 32)
        return ruta

    def _binario(self) -> str:
        ruta = os.path.join(self.home, "llama-server")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ruta, 0o755)
        return ruta

    def _sincronizador(self) -> None:
        ruta = os.path.join(self.bin_dir, "modelos-sincronizar")
        script = (
            "#!/bin/sh\n"
            f'echo sincronizado >> "{self.sincronizaciones}"\n'
            f'"{sys.executable}" - "{self.catalogo}" "{self.overrides}" <<\'PY\'\n'
            "import json, sys\n"
            "catalogo, overrides = sys.argv[1], sys.argv[2]\n"
            "with open(catalogo, encoding='utf-8') as f:\n"
            "    datos = json.load(f)\n"
            "modelos = datos.get('modelos', datos)\n"
            "with open(overrides, encoding='utf-8') as f:\n"
            "    cambios = json.load(f)\n"
            "for ident, valores in cambios.items():\n"
            "    entrada = modelos.get(ident)\n"
            "    if not isinstance(entrada, dict) or not isinstance(valores, dict):\n"
            "        continue\n"
            "    entrada.update(valores)\n"
            "    motores = entrada.get('motores')\n"
            "    if isinstance(motores, dict) and motores:\n"
            "        elegido = entrada.get('motor_elegido') or entrada.get('motor')\n"
            "        if elegido not in motores:\n"
            "            elegido = sorted(motores)[0]\n"
            "        entrada.update(motores[elegido])\n"
            "        entrada['motor_elegido'] = elegido\n"
            "with open(catalogo, 'w', encoding='utf-8') as f:\n"
            "    json.dump(datos, f, ensure_ascii=False)\n"
            "PY\n"
        )
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(ruta, 0o755)

    def _ejecutar(self, respuesta: str = "ok", lib: str | None = None, cli: str | None = None) -> dict:
        """La punta a punta completa. `lib` puede apuntar a otra disposición (p. ej. una instalación
        simulada); por defecto es la lib bajo prueba en la que corre el archivo."""
        lib = lib or LIB
        self.cli_usado = cli_bajo_prueba(lib)
        guion = os.path.join(self.tmp, "e2e.py")
        with open(guion, "w", encoding="utf-8") as f:
            f.write(
                "import json, os\n"
                "from gestor_modelos import comparativa_motores as cm\n"
                "from gestor_modelos import fallback_hardware as fh\n"
                "estado = os.environ['E2E_ESTADO']\n"
                "cm.CONTROL = os.environ['E2E_CLI']\n"
                "cm.CAMBIOS = os.path.join(estado, 'cambios-motor.json')\n"
                "cm.AVISOS = os.path.join(estado, 'avisos.json')\n"
                "cm.DIR = estado\n"
                "cm.AUDIT = os.path.join(estado, 'auditoria.jsonl')\n"
                "cm.LOG = os.path.join(estado, 'log.txt')\n"
                "cm.avisar = lambda *a, **k: None\n"
                "fh._ruta_estado = lambda: os.path.join(estado, 'fallback-hardware.json')\n"
                "with open(os.environ['E2E_SPEC'], encoding='utf-8') as f:\n"
                "    spec = json.load(f)\n"
                "perfil = {'ram_gib': 64.0, 'techo_wired_gib': 64.0, 'techo_wired_actual_gib': 60.0,\n"
                "          'wired_reposo_gib': 6.0, 'ancho_banda_gbs': 400.0}\n"
                "fallo = os.environ['E2E_RESPUESTA'] == 'fallo'\n"
                "resultado = fh.degradar(\n"
                "    os.environ['E2E_IDENT'], 'motor_no_cabe', spec=spec, perfil=perfil,\n"
                "    wired_base=6.0, wired_actual=10.0, contexto=131072, plazo_s=60,\n"
                "    control=cm.CONTROL,\n"
                "    responder=lambda _i: {'ok': not fallo, 'motivo': 'sin respuesta'},\n"
                "    avisar_fn=lambda *a, **k: None)\n"
                "print(json.dumps(resultado, ensure_ascii=False))\n"
            )
        env = dict(os.environ)
        env.update(
            {
                "HOME": self.home,
                "GESTOR_PRUEBA": self.estado_dir,
                "GESTOR_PRUEBA_RAIZ": entorno.volumen_de_sandbox(self.estado_dir),
                "GESTOR_LIB": lib,
                "GESTOR_BIN": self.bin_dir,
                "PYTHONPATH": con_gancho(lib),
                "PYTHONDONTWRITEBYTECODE": "1",
                "E2E_ESTADO": self.estado_dir,
                "E2E_SPEC": self.spec_file,
                "E2E_IDENT": self.IDENT,
                "E2E_CLI": cli or self.cli,
                "E2E_RESPUESTA": respuesta,
            }
        )
        env.pop("GESTOR_TEST_INTERNO", None)
        r = subprocess.run([sys.executable, guion], cwd=lib, capture_output=True, text=True, env=env, timeout=240)
        self.assertEqual(r.returncode, 0, f"{r.stdout[-1500:]}\n{r.stderr[-2500:]}")
        return json.loads(r.stdout.strip().splitlines()[-1])

    def prefijo_instalado(self) -> str:
        """Un prefijo de instalación dentro del tmp del test, como el real: la lib (enlazada a la bajo
        prueba) y el `bin` colgando de su padre. `<lib>/bin` no existe: ahí es donde cuelga el CLI."""
        pfx = os.path.join(self.tmp, "pfx-instalada")
        os.makedirs(os.path.join(pfx, ".local", "lib"))
        os.makedirs(os.path.join(pfx, ".local", "bin"))
        os.symlink(Path(__file__).resolve().parents[1], os.path.join(pfx, ".local", "lib", "gestor_modelos"))
        os.symlink(self.cli, os.path.join(pfx, ".local", "bin", "modelos-control"))
        return pfx

    def _leer(self, ruta: str) -> dict:
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)

    def _sincronizaciones(self) -> int:
        try:
            with open(self.sincronizaciones, encoding="utf-8") as f:
                return len([x for x in f if x.strip()])
        except OSError:
            return 0

    def _control(self, *args):
        """Invoca el CLI real del borrador en el HOME aislado (punta a punta)."""
        env = dict(os.environ)
        env.update({"HOME": self.home, "GESTOR_PRUEBA": self.estado_dir,
                    "GESTOR_PRUEBA_RAIZ": entorno.volumen_de_sandbox(self.estado_dir), "GESTOR_LIB": LIB,
                    "PYTHONPATH": con_gancho(LIB), "PYTHONDONTWRITEBYTECODE": "1"})
        env.pop("GESTOR_TEST_INTERNO", None)
        return subprocess.run([os.path.join(LIB, "bin", "modelos-control"), *args],
                              cwd=LIB, capture_output=True, text=True, env=env, timeout=120)

    def test_cambia_motor_y_contexto_y_la_segunda_llamada_es_idempotente(self):
        primero = self._ejecutar()
        self.assertEqual(primero["estado"], "degradado", primero)
        self.assertEqual(primero["codigo_motivo"], "motor_no_cabe")
        self.assertEqual(primero["motor"], "llamacpp")
        self.assertEqual(primero["contexto"], 131072)
        self.assertTrue(primero["veredicto"].startswith("Usé llama.cpp a 128K porque el motor elegido no cabía en memoria"), primero)
        self.assertEqual(self._leer(self.overrides)[self.IDENT]["motor_elegido"], "llamacpp")
        self.assertEqual(self._leer(self.catalogo)["modelos"][self.IDENT]["motor_elegido"], "llamacpp")
        sincronizaciones = self._sincronizaciones()
        self.assertEqual(sincronizaciones, 2)

        segundo = self._ejecutar()
        self.assertTrue(segundo["idempotente"], segundo)
        self.assertEqual(segundo["estado"], "degradado")
        self.assertEqual(self._sincronizaciones(), sincronizaciones)

    def test_si_no_responde_el_motor_efectivo_vuelve_al_anterior(self):
        resultado = self._ejecutar(respuesta="fallo")
        self.assertEqual(resultado["estado"], "revertido", resultado)
        self.assertIn("se volvió a oMLX", resultado["veredicto"])
        self.assertEqual(self._leer(self.overrides)[self.IDENT]["motor_elegido"], "omlx")
        self.assertEqual(self._leer(self.catalogo)["modelos"][self.IDENT]["motor_elegido"], "omlx")
        # la vuelta atrás es un cambio automático de Brida, no del usuario. El pin queda con
        # origen «auto» (no «usuario»), así la degradación futura no lo bloquea con «lo fijaste tú».
        self.assertEqual(fh._origen_pin(self.IDENT), "auto")

    def test_el_compare_and_swap_rechaza_un_esperado_distinto(self):
        # fijar_motor con esperado distinto del pin sale con código != 0 y no pisa el pin.
        r = self._control("motor", self.IDENT, "llamacpp", "pin-que-cambio", "auto")
        self.assertNotEqual(r.returncode, 0, f"debería rechazar el CAS: {r.stdout} {r.stderr}")
        self.assertIn("cambió desde el diagnóstico", r.stdout + r.stderr)
        # el pin no se escribió y el catálogo sigue con omlx
        self.assertIsNone(self._leer(self.overrides).get(self.IDENT, {}).get("motor_elegido"))
        self.assertEqual(self._leer(self.catalogo)["modelos"][self.IDENT]["motor_elegido"], "omlx")

    def test_aplicar_devuelve_sin_cambio_si_el_compare_and_swap_rechaza(self):
        # Si el CAS rechaza, aplicar devuelve «sin_cambio» (no «aplicado») y no pisa el pin.
        guion = os.path.join(self.tmp, "e2e-aplicar.py")
        with open(guion, "w", encoding="utf-8") as f:
            f.write(
                "import json, os\n"
                "from gestor_modelos import comparativa_motores as cm\n"
                "estado = os.environ['E2E_ESTADO']\n"
                "cm.CONTROL = os.environ['E2E_CLI']\n"
                "cm.CAMBIOS = os.path.join(estado, 'cambios-motor.json')\n"
                "cm.AVISOS = os.path.join(estado, 'avisos.json')\n"
                "cm.DIR = estado\n"
                "cm.AUDIT = os.path.join(estado, 'auditoria.jsonl')\n"
                "cm.LOG = os.path.join(estado, 'log.txt')\n"
                "cm.avisar = lambda *a, **k: None\n"
                "resultado = cm.aplicar(os.environ['E2E_IDENT'], 'llamacpp', 131072,\n"
                "                        {'motor': 'pin-que-cambio', 'contexto': 131072},\n"
                "                        control=cm.CONTROL, responder=lambda _i: {'ok': True})\n"
                "print(json.dumps(resultado, ensure_ascii=False))\n"
            )
        env = dict(os.environ)
        env.update({"HOME": self.home, "GESTOR_PRUEBA": self.estado_dir,
                    "GESTOR_PRUEBA_RAIZ": entorno.volumen_de_sandbox(self.estado_dir), "GESTOR_LIB": LIB,
                    "PYTHONPATH": con_gancho(LIB), "PYTHONDONTWRITEBYTECODE": "1",
                    "E2E_ESTADO": self.estado_dir, "E2E_IDENT": self.IDENT,
                    "E2E_CLI": os.path.join(LIB, "bin", "modelos-control")})
        env.pop("GESTOR_TEST_INTERNO", None)
        r = subprocess.run([sys.executable, guion], cwd=LIB, capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(r.returncode, 0, f"{r.stdout[-1500:]}\n{r.stderr[-2500:]}")
        resultado = json.loads(r.stdout.strip().splitlines()[-1])
        self.assertEqual(resultado["estado"], "sin_cambio", resultado)
        self.assertFalse(resultado["ok"])
        # el pin no cambió: no hay override de motor
        self.assertIsNone(self._leer(self.overrides).get(self.IDENT, {}).get("motor_elegido"))

    def test_fijar_motor_a_mano_retira_el_aviso_fallback(self):
        # Al fijar el motor a mano (origen «usuario») el aviso «fallback:» se retira. La reversión
        # automática va con origen «auto» y no lo retira: el fallback gestiona su propio aviso.
        estado_dir = os.path.join(self.estado_dir, "estado")
        os.makedirs(estado_dir, exist_ok=True)
        ruta_aviso = os.path.join(estado_dir, "vigilante.json")
        with open(ruta_aviso, "w", encoding="utf-8") as f:
            json.dump({"avisos": {"fallback:" + self.IDENT: {"texto": "Usé llama.cpp a 128K"}}}, f,
                      ensure_ascii=False)
        r = self._control("motor", self.IDENT, "llamacpp")  # len 3 → origen «usuario»
        self.assertEqual(r.returncode, 0, f"{r.stdout} {r.stderr}")
        with open(ruta_aviso, encoding="utf-8") as f:
            estado = json.load(f)
        self.assertNotIn("fallback:" + self.IDENT, estado.get("avisos") or {})

    def test_la_punta_a_punta_pasa_tambien_en_la_disposicion_instalada(self):
        """Regresión de la disposición instalada: el `bin` cuelga del padre de la lib y el CLI se
        resuelve allí. Si se fijara `<lib>/bin` no habría CLI, la vuelta atrás fallaría y todo
        terminaría en `reversion_incompleta` aunque el producto esté bien."""
        pfx = self.prefijo_instalado()
        with mock.patch.dict(os.environ):
            os.environ.pop("GESTOR_BIN", None)
            resultado = self._ejecutar(
                respuesta="fallo",
                lib=os.path.join(pfx, ".local", "lib"),
                cli=os.path.join(pfx, ".local", "bin", "modelos-control"),
            )
        self.assertTrue(self.cli_usado.startswith(pfx), self.cli_usado)
        self.assertTrue(os.path.isfile(self.cli_usado), self.cli_usado)
        self.assertEqual(resultado["estado"], "revertido", resultado)
        self.assertIn("se volvió a oMLX", resultado["veredicto"])
        self.assertEqual(self._leer(self.overrides)[self.IDENT]["motor_elegido"], "omlx")
        self.assertEqual(self._leer(self.catalogo)["modelos"][self.IDENT]["motor_elegido"], "omlx")


class TestEstadoAislado(unittest.TestCase):
    def test_el_estado_va_al_aislamiento(self):
        self.assertTrue(rutas.aislado())
        ruta = fh._ruta_estado()
        self.assertEqual(ruta, os.path.join(rutas.ESTADO, "fallback-hardware.json"))
        # En macOS `/tmp` apunta a `/private/tmp`: la ruta resuelta no empieza por `GESTOR_PRUEBA` sin
        # resolver. Se comparan ambos lados resueltos; la intención (el estado cae en el aislamiento) se
        # conserva.
        self.assertTrue(os.path.realpath(ruta).startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"])), ruta)


if __name__ == "__main__":
    unittest.main()
