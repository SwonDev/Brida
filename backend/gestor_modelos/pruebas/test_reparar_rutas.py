"""Detección y reparación de rutas muertas, en sandbox.

Cubre los casos conocidos (lanzamiento de la pasada automática, hoja ausente en runtime instalado, atomicidad por elemento, script del
índice, `${VAR}`, retención de respaldos) y la contención (el argv solo importa el paquete por la inserción de `lib` en `sys.path`; la
contención vigila una cuenta simulada bajo el sandbox y usa una casa cebo que delata un bypass de `_casa()`, sin consultar el HOME real),
más los dos casos reales del coordinador (qwegn con arranque en seco y llamacpp-prism congelada). Todo corre en sandbox: las rutas muertas
son cadenas `/Volumes/DiscoDesaparecido/...` reales (el volumen no existe; nunca se crea ni se monta), las raíces son locales del sandbox
y los runtimes se calculan con `motores.carpeta`, no con raíces fijas.
"""

# fmt: off
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import plistlib
import pwd
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from gestor_modelos import almacenamiento_config as ac
from gestor_modelos import descargas, hf, motores, rutas
from gestor_modelos import reparar_rutas as rr
from gestor_modelos.pruebas import _parches_motores as parches_motores

VOLUMEN_PERDIDO = "/Volumes/DiscoDesaparecido"   # volumen desaparecido: no se crea ni se monta


def _base() -> str:
    """Carpeta base de las casas de prueba: el sandbox de la suite. Falla cerrado sin `GESTOR_PRUEBA`:
    las casas de prueba solo cuelgan de un sandbox aislado, nunca del temporal genérico."""
    base = os.environ.get("GESTOR_PRUEBA")
    if not base:
        raise RuntimeError("GESTOR_PRUEBA sin definir: las casas de prueba exigen el sandbox de la suite")
    return base


def _poda_casa(ruta: str, casa: str) -> None:
    """Poda segura de una casa de prueba (con `if … raise`, no `assert`, que `python -O` elimina).
    Una ruta fuera de la casa es un error, no un salto de línea."""
    if not (ruta == casa or ruta.startswith(casa + os.sep)):
        raise RuntimeError(f"rmtree fuera de la casa temporal: {ruta}")
    shutil.rmtree(ruta, ignore_errors=True)


class _Casa(unittest.TestCase):
    """Casa de pruebas: raíces locales del sandbox, configuración con rutas a VOLUMEN_PERDIDO y LaunchAgents."""

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="reparar-rutas-", dir=_base())
        self.addCleanup(shutil.rmtree, self.base, True)
        # Raíces de datos del sandbox (estructura de producción: la nvme es `<volumen>/AI`).
        self.nvme = os.path.join(self.base, "datos", "AI")
        self.volumen = os.path.join(self.base, "datos")
        os.makedirs(self.nvme, exist_ok=True)
        os.makedirs(os.path.join(self.nvme, "generaciones"), exist_ok=True)
        os.makedirs(os.path.join(self.volumen, "ASSETS"), exist_ok=True)
        os.makedirs(os.path.join(self.base, "estado"), exist_ok=True)
        # Runtimes del sandbox: se parchean las raíces del producto para que `motores.carpeta`
        # devuelva rutas del sandbox y cada prueba quede aislada (sin raíces fijas).
        self.runtimes = os.path.join(self.base, "runtimes")
        self.runtimes_dedicados = os.path.join(self.base, "runtimes-dedicados")
        os.makedirs(self.runtimes, exist_ok=True)
        os.makedirs(self.runtimes_dedicados, exist_ok=True)
        self._orig_runtimes = rutas.RUNTIMES
        self._orig_dedicados = rutas.RUNTIMES_DEDICADOS
        rutas.RUNTIMES = self.runtimes
        rutas.RUNTIMES_DEDICADOS = self.runtimes_dedicados
        self.addCleanup(self._restaurar_roots)
        # Ficheros de configuración del sandbox.
        self.catalogo = os.path.join(self.base, "modalidades.json")
        self.entornos = os.path.join(self.base, "mlx-entornos.json")
        self.rutas_env = os.path.join(self.base, "rutas.env")
        self.launchagents = os.path.join(self.base, "LaunchAgents")
        self.estado_vigilante = os.path.join(self.base, "vigilante.json")
        os.makedirs(self.launchagents, exist_ok=True)
        self.raices = {"nvme": self.nvme, "runtimes": self.runtimes,
                       "estado": os.path.join(self.base, "estado")}
        # Vías simuladas (sin red ni launchctl): instalador, cola de descargas, recarga y arranque en seco.
        self.instalados: list[tuple[str, str | None]] = []
        self.descargas: list[dict] = []
        self.recargas: list[str] = []
        self.arranca_tried: list[str | None] = []
        self.arranca_results: list[bool] = []

    def _restaurar_roots(self):
        rutas.RUNTIMES = self._orig_runtimes
        rutas.RUNTIMES_DEDICADOS = self._orig_dedicados

    # — Vías simuladas (se inyectan en aplicar) —
    def instalador(self, runtime: str, version: str | None) -> dict:
        self.instalados.append((runtime, version))
        return {"estado": "completado", "runtime": runtime}

    def encolar(self, entrada: dict) -> dict:
        self.descargas.append(entrada)
        return {"estado": "encolado"}

    def recargar(self, plist: str) -> None:
        self.recargas.append(plist)

    def arranca(self, binario) -> bool:
        self.arranca_tried.append(binario)
        if self.arranca_results:
            return self.arranca_results.pop(0)
        return False

    # — Helpers —
    def carpeita(self, ident: str) -> str:
        """La carpeta local que decide el producto para un runtime (no raíz fija)."""
        return motores.carpeta(ident)

    def runtime(self, ident: str, *versiones: str) -> str:
        """Crea la carpeta del runtime con las versiones dadas (cada una con contenido)."""
        carpeta = self.carpeita(ident)
        os.makedirs(carpeta, exist_ok=True)
        for version in versiones:
            carpeta_v = os.path.join(carpeta, version)
            os.makedirs(carpeta_v, exist_ok=True)
            with open(os.path.join(carpeta_v, "contenido"), "w") as fh:
                fh.write(version)
        return carpeta

    def escribir(self, modalidades: dict, entornos: dict, plists: dict | None = None, rutas_env: str = ""):
        with open(self.catalogo, "w", encoding="utf-8") as fh:
            json.dump(modalidades, fh)
        with open(self.entornos, "w", encoding="utf-8") as fh:
            json.dump(entornos, fh)
        with open(self.rutas_env, "w", encoding="utf-8") as fh:
            fh.write(rutas_env)
        for nombre, watchpaths in (plists or {}).items():
            with open(os.path.join(self.launchagents, f"{nombre}.plist"), "wb") as fh:
                plistlib.dump({"Label": nombre, "WatchPaths": watchpaths}, fh)
        with open(self.estado_vigilante, "w", encoding="utf-8") as fh:
            json.dump({"avisos": {}}, fh)

    def kw(self) -> dict:
        return {"catalogo_modalidades": self.catalogo, "mlx_entornos": self.entornos,
                "rutas_env": self.rutas_env, "launchagents_dir": self.launchagents, "raices": self.raices}

    def aplicar_kw(self) -> dict:
        return {**self.kw(), "instalador": self.instalador, "encolar_descarga": self.encolar,
                "recargar_plist": self.recargar, "arranca": self.arranca,
                "ruta_estado": self.estado_vigilante,
                "carpeta_respaldos": os.path.join(self.base, "estado", "respaldos-reparar-rutas")}

    def diagnosticar(self) -> dict:
        return rr.diagnosticar(**self.kw())

    def aplicar(self) -> dict:
        return rr.aplicar(**self.aplicar_kw())

    def categoria(self, ruta: str) -> str:
        informe = {r["ruta"]: r["categoria"] for r in self.diagnosticar()["rutas"]}
        return informe.get(ruta, rr.VIVA)

    def lea(self, ruta: str) -> dict:
        with open(ruta, encoding="utf-8") as fh:
            return json.load(fh)

    def muertas_rutas(self) -> list[str]:
        return [m["ruta"] for m in self.diagnosticar()["muertas"]]


class TestClasificacion(_Casa):
    """Las cinco categorías, con la política de red por identidad."""

    def setUp(self):
        super().setUp()
        self.escribir(
            {"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"},
             "tts": {"motor": "mlx-audio", "binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"},
             "local": {"motor": "llamacpp", "binario": os.path.join(self.runtimes, "llamacpp", "b1", "llama-server")}},
            {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI",
             "pines_mantenedor": {f"{VOLUMEN_PERDIDO}/AI/runtimes/megakernel-zoo/c-1/.venv": [["==1", "mk"]]}},
            {"org.ejemplo.modelos-autodetectar": [f"{VOLUMEN_PERDIDO}/AI/models"]})
        os.makedirs(os.path.join(self.runtimes, "llamacpp", "b1"), exist_ok=True)
        open(os.path.join(self.runtimes, "llamacpp", "b1", "llama-server"), "w").close()
        os.makedirs(os.path.join(self.runtimes, "mlx-audio"), exist_ok=True)   # runtime vacío

    def test_ruta_de_runtime_en_volumen_desaparecido_esta_muerta(self):
        self.assertEqual(self.categoria(f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"),
                         rr.MUERTA_VOLUMEN)

    def test_ruta_de_datos_en_volumen_desaparecido_esta_muerta(self):
        self.assertEqual(self.categoria(f"{VOLUMEN_PERDIDO}/AI/generaciones"), rr.MUERTA_VOLUMEN)

    def test_watchpath_de_launchagent_en_volumen_desaparecido_esta_muerto(self):
        self.assertEqual(self.categoria(f"{VOLUMEN_PERDIDO}/AI/models"), rr.MUERTA_VOLUMEN)

    def test_runtime_local_vacio_es_runtime_vacio(self):
        ruta = os.path.join(self.runtimes, "mlx-audio", "actual", ".venv", "bin", "python")
        identidad = ac.identidad_raiz(ruta)
        self.assertEqual(rr._clasificar_identidad(ruta, es_runtime=True,
                                                  raices_runtime=self.runtimes, identidad=identidad),
                         rr.RUNTIME_VACIO)

    def test_ruta_local_con_contenido_esta_viva(self):
        self.assertEqual(self.categoria(os.path.join(self.runtimes, "llamacpp", "b1", "llama-server")), rr.VIVA)

    def test_raiz_local_configurada_esta_viva(self):
        self.assertEqual(self.categoria(self.nvme), rr.VIVA)

    def test_runtime_en_volumen_de_red_esta_prohibida(self):
        # La política de red se juzga por la identidad (destino real), no por el texto del enlace.
        ruta_red = os.path.join(self.base, "red", "AI", "runtimes", "mlx-audio", "actual", ".venv", "bin", "python")
        real_identidad = ac.identidad_raiz

        def fake_identidad(ruta, **kw):
            if os.fspath(ruta) == ruta_red:
                return {"confianza": ac.VERIFICADA, "punto": "/red", "volumen": "red",
                        "tipo": "red", "declarado": True, "motivo": None}
            return real_identidad(ruta, **kw)

        with mock.patch.object(ac, "identidad_raiz", side_effect=fake_identidad):
            identidad = ac.identidad_raiz(ruta_red)
            self.assertEqual(rr._clasificar_identidad(ruta_red, es_runtime=True,
                                                      raices_runtime=self.runtimes, identidad=identidad),
                             rr.RUNTIME_EN_RED)

    def test_un_runtime_en_red_no_se_confunde_con_volumen_caido(self):
        # Un volumen caído no está en la tabla de montajes: se clasifica como volumen desaparecido.
        self.assertNotEqual(self.categoria(f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"),
                            rr.RUNTIME_EN_RED)

    def test_m4_expandir_valor_con_y_sin_llaves(self):
        # `${VAR}` se expande sin dejar un `$` delante; las variables desconocidas se conservan.
        entorno = {"HF_HUB_CACHE": "/datos/hub"}
        self.assertEqual(rr._expandir_valor("${HF_HUB_CACHE}/models--x", entorno), "/datos/hub/models--x")
        self.assertEqual(rr._expandir_valor("$HF_HUB_CACHE/models--x", entorno), "/datos/hub/models--x")
        self.assertEqual(rr._expandir_valor("{HF_HUB_CACHE}/models--x", entorno), "/datos/hub/models--x")
        self.assertEqual(rr._expandir_valor("${OTRA}/x", entorno), "${OTRA}/x")

    def test_m4_un_runtime_ilegible_no_tumba_el_diagnostico(self):
        # Un listado sin permiso devuelve NO por el ayudante acotado: el runtime ilegible se juzga como no
        # instalado (falla cerrado) y el diagnóstico sigue dando veredicto.
        self.runtime("mlx-audio", "0.5.0")
        self.assertTrue(rr._runtime_instalado("mlx-audio", "0.5.0"))
        version_dir = os.path.join(rr._carpeta_runtime("mlx-audio"), "0.5.0")
        escandir_real = rr.rutas.scandir_nombres_acotado
        consultadas = []

        def escandir(carpeta, *args, **kwargs):
            consultadas.append(str(carpeta))
            if str(carpeta) == version_dir:
                return [], rr.rutas.NO
            return escandir_real(carpeta, *args, **kwargs)

        with mock.patch.object(rr.rutas, "scandir_nombres_acotado", side_effect=escandir):
            self.assertFalse(rr._runtime_instalado("mlx-audio", "0.5.0"))   # ilegible = no instalado
            salida = rr.diagnosticar(catalogo_modalidades=self.catalogo, raices=self.raices)
        self.assertIn(version_dir, consultadas)
        self.assertEqual(salida["estado"], "ok")


class TestDiagnosticoSoloLectura(_Casa):
    """El modo de diagnóstico no escribe nada."""

    def test_el_diagnostico_no_escribe_nada(self):
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        ficheros = (self.catalogo, self.entornos, self.rutas_env, self.estado_vigilante)
        antes = {p: open(p, "rb").read() for p in ficheros}
        salida = self.diagnosticar()
        despues = {p: open(p, "rb").read() for p in ficheros}
        self.assertEqual(antes, despues)
        self.assertFalse(salida["escrituras"])
        self.assertEqual(salida["modo"], "diagnostico")
        self.assertEqual(salida["estado"], "ok")
        self.assertIsNone(salida["error"])

    def test_el_diagnostico_cuenta_las_muertas(self):
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        salida = self.diagnosticar()
        self.assertGreaterEqual(len(salida["muertas"]), 2)
        self.assertEqual(salida["recuento"][rr.MUERTA_VOLUMEN], len(salida["muertas"]))


class TestReparacionRuntimes(_Casa):
    """Se reinstala solo lo que falta, por la vía única; lo sano no se toca."""

    def setUp(self):
        super().setUp()
        # Cuándo puede añadirse un motor que falta se prueba en `test_al_dia.AnadirUnMotor`.
        parche = mock.patch("gestor_modelos.motores_reconciliar.puede_anadirse", lambda _ident: (True, None))
        parche.start()
        self.addCleanup(parche.stop)

    def test_runtime_instalado_no_se_reinstala(self):
        # El runtime ya tiene su versión sana en la carpeta local: no se reinstala.
        self.runtime("mlx-audio", "0.5.0")
        os.symlink("0.5.0", os.path.join(self.carpeita("mlx-audio"), "actual"))
        self.escribir({"tts": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        self.assertEqual(self.instalados, [])
        # La ruta muerta se reescribe al destino local (el runtime existe, solo el config apuntaba al volumen viejo).
        self.assertNotIn(VOLUMEN_PERDIDO, self.lea(self.catalogo)["tts"]["binario"])

    def test_hoja_ausente_en_runtime_instalado_no_es_runtime_vacio(self):
        # Una hoja que aún no existe dentro de un runtime instalado (p. ej. los checkpoints
        # de ACE-Step, que se crean en la primera generación) no es una ruta muerta: queda pendiente
        # de primer uso, la pasada siguiente llega a 0 y el aviso se retira.
        carpeta = self.runtime("acestep", "v0.1.8")   # instalado y sano (sin checkpoints)
        hoja = os.path.join(carpeta, "v0.1.8", "ACE-Step-1.5", "checkpoints")
        ruta_muerta = f"{VOLUMEN_PERDIDO}/AI/runtimes/acestep/v0.1.8/ACE-Step-1.5/checkpoints"
        self.escribir({"tts": {"binario": ruta_muerta}}, {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.assertEqual(self.categoria(ruta_muerta), rr.MUERTA_VOLUMEN)
        salida = self.aplicar()
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["muertas"], [])
        self.assertNotIn(rr.CLAVE_AVISO, self.lea(self.estado_vigilante)["avisos"])
        # La ruta se reescribe al runtime instalado; la hoja queda pendiente de primer uso (viva).
        self.assertEqual(self.lea(self.catalogo)["tts"]["binario"], hoja)
        self.assertFalse(os.path.exists(hoja))   # se creará en la primera generación
        # Clasificación directa de la hoja ausente dentro del runtime instalado: no es runtime vacío.
        identidad_hoja = ac.identidad_raiz(hoja)
        self.assertEqual(rr._clasificar_identidad(hoja, es_runtime=True,
                                                  raices_runtime=self.runtimes, identidad=identidad_hoja), rr.VIVA)
        # Y un runtime vacío de verdad sigue siendo runtime vacío.
        runtime_vacio = os.path.join(self.runtimes, "mlx-audio", "actual", ".venv", "bin", "python")
        identidad_runtime = ac.identidad_raiz(runtime_vacio)
        self.assertEqual(rr._clasificar_identidad(runtime_vacio, es_runtime=True,
                                                  raices_runtime=self.runtimes,
                                                  identidad=identidad_runtime), rr.RUNTIME_VACIO)

    def test_runtime_ausente_se_instala_con_instalador_falso(self):
        # Falta el runtime: se instala por la vía del producto (instalador inyectado).
        self.escribir({"tts": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/acestep/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        self.assertEqual(len(self.instalados), 1)
        self.assertEqual(self.instalados[0][0], "acestep")

    def test_runtime_no_gestionado_queda_pendiente_sin_abortar_el_resto(self):
        # Un runtime fuera de la gestión `motor instalar` (actualizador) queda pendiente, sin tumbar la
        # reparación.
        self.escribir({"local": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/llamacpp/actual/llama-server"},
                       "_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})

        def instalador_no_gestionado(runtime, version):
            self.instalados.append((runtime, version))
            return {"estado": "no_gestionado", "runtime": runtime}

        salida = rr.aplicar(**{**self.aplicar_kw(), "instalador": instalador_no_gestionado})
        self.assertEqual(salida["estado"], "ok")
        self.assertTrue(any(p["tipo"] == "runtime" for p in salida["pendientes"]))
        # La ruta de datos se repara igual (no se abortó).
        self.assertNotIn(VOLUMEN_PERDIDO, self.lea(self.catalogo)["_config"]["ref_audio_carpeta"])

    def test_instalador_gestionado_devuelve_no_gestionado_para_actualizador(self):
        # `llamacpp` es actualizador (fuera de la gestión `motor instalar`): no se propone
        # instalación.
        salida = rr._instalador_gestionado("llamacpp", "actual")
        self.assertEqual(salida["estado"], "no_gestionado")

    def test_instalador_gestionado_usa_la_puerta_del_producto(self):
        # La puerta es `motores.instalable`; un motor vetado con gestión «registro» no se propone.
        catalogo = {"vetado": {"gestion": "registro", "bloqueo": {"motivo": "vetado"},
                               "origen": {"tipo": "pypi"}}}
        salida = rr._instalador_gestionado("vetado", None, catalogo=catalogo)
        self.assertEqual(salida["estado"], "no_gestionado")

    def test_la_version_pedida_no_es_el_alias_actual(self):
        # El alias «actual» no es una versión; la propuesta se pide sin versión (el catálogo resuelve).
        self.assertIsNone(rr._version_a_instalar("actual"))
        self.assertIsNone(rr._version_a_instalar("latest"))
        self.assertIsNone(rr._version_a_instalar(None))
        self.assertEqual(rr._version_a_instalar("0.51.0"), "0.51.0")
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar", lambda accion, huella: {"huella": huella}):
            propuesta.return_value = {"estado": "preparado", "confirmacion": {}}
            iniciar.return_value = {"estado": "completado"}
            rr._instalador_gestionado("mlx-audio", "actual")
            args, _kwargs = propuesta.call_args
            self.assertIsNone(args[1])   # la versión pedida es None, nunca «actual»

    def test_firma_de_brida_valida_en_los_dias(self):
        """Con la clave de Brida registrada, la confirmación que sella es válida el 26 (compatibilidad) y
        el 27 (obligatoria); una confirmación firmada para otra huella se rechaza."""
        import datetime
        from gestor_modelos import firmas, firmas_nucleo
        from gestor_modelos.pruebas import _firma_clave
        firma_dir = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"] or None)
        self.addCleanup(shutil.rmtree, firma_dir, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        clave = _firma_clave.Clave(firma_dir)
        _firma_clave.registrar(firmas, clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        huella = "b" * 64
        for dia in (26, 27):
            with mock.patch.object(firmas_nucleo, "_ahora",
                                   lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc)):
                conf = _firma_clave.confirmacion(firmas, clave, "motor.instalar", huella)
                self.assertIsNone(firmas.verificar(conf, accion="motor.instalar", huella=huella))
                otra = _firma_clave.confirmacion(firmas, clave, "motor.instalar", "c" * 64)
                self.assertIsNotNone(firmas.verificar(otra, accion="motor.instalar", huella=huella))

    def test_la_via_directa_no_firma(self):
        """La vía directa del Asistente (aplicar() sin `firmar`) no firma: la firma es de lo automático."""
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar") as firmar:
            propuesta.return_value = {"estado": "preparado", "confirmacion": {"huella": "b" * 64}}
            iniciar.return_value = {"estado": "completado"}
            rr._instalador_gestionado("mlx-audio", "1.2.3")
            self.assertEqual((firmar.call_count, propuesta.call_args[0][1]), (0, "1.2.3"))

    def test_la_via_automatica_firma(self):
        # La vía automática es `reparar_automatico` (la del ciclo), que firma la confirmación con la clave
        # del operador sobre «motor.instalar» y la huella de la propuesta. La muerta del escenario (un
        # runtime en el volumen desaparecido) la autoriza `volumenes_vencidos`; las guardas de veto/canal se
        # neutralizan aquí (tienen su prueba más abajo) para centrar la prueba en el sello.
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        llamadas = []

        def _firma(accion, huella):
            llamadas.append((accion, huella))
            return {"firmante": "operador", "huella": huella}

        kw = {k: v for k, v in self.aplicar_kw().items() if k != "instalador"}
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar", _firma), \
                parches_motores.parchear_motores('instalable', lambda _r, _reg: True), \
                parches_motores.parchear_motores('registro', lambda: {}), \
                parches_motores.parchear_motores('versiones_malas', lambda _r: set()), \
                parches_motores.parchear_motores('_vetada', lambda *a, **k: False), \
                parches_motores.parchear_motores('_veto_cve', lambda _r, _v: None), \
                parches_motores.parchear_motores('canal', lambda _o: None):
            propuesta.return_value = {"estado": "preparado", "version": "0.51.0",
                                      "confirmacion": {"huella": "b" * 64}}
            iniciar.return_value = {"estado": "completado"}
            rr.reparar_automatico(volumenes_vencidos=[VOLUMEN_PERDIDO], **kw)
        self.assertEqual(llamadas, [("motor.instalar", "b" * 64)])

    def test_el_despacho_del_cli_no_firma_ni_hace_automatico(self):
        # `despachar` (el CLI `modelos-control reparar-rutas`) llama `reparar_rutas` (la vía
        # manual, sin firmar) e ignora `--automatico`: solo el `__main__` con `--automatico` usa
        # `reparar_automatico`. Así el CLI nunca firma por detrás del usuario.
        with mock.patch.object(rr, "reparar_rutas") as manual, \
                mock.patch.object(rr, "reparar_automatico") as automatico:
            manual.return_value = {"estado": "ok"}
            salida = rr.despachar(["reparar-rutas", "--automatico"])
        manual.assert_called_once_with(solo_diagnostico=False)
        automatico.assert_not_called()
        self.assertEqual(salida["estado"], "ok")

    def test_el_despacho_real_del_cli_no_firma(self):
        # El despacho real del CLI (`rr.despachar(["reparar-rutas"])`, sin mockear `reparar_rutas`) no
        # llama a `firmas_auto.firmar`: la confirmación la sella quien repara en automático, nunca el
        # CLI. Lo que se prueba es que la vía manual no firma, sea cual sea el resultado de la aplicación.
        with mock.patch("gestor_modelos.firmas_auto.firmar") as firmar:
            rr.despachar(["reparar-rutas"])
        firmar.assert_not_called()

    def test_la_via_automatica_respeta_veto_cve_y_canal_sin_firmar(self):
        # Con firmar=True, `_instalador_gestionado` re-deriva el veto, el CVE y el canal del registro
        # vigente antes de firmar: versión vetada o con CVE, canal fijada o congelada terminan con
        # `ErrorEntrada` y su código, sin llamar al firmador ni a `motor instalar`.
        propuesta_ok = {"estado": "preparado", "version": "1.2.3", "confirmacion": {"huella": "b" * 64}}
        base = {
            "gestor_modelos.motores.instalable": lambda r, reg: True,
            "gestor_modelos.motores.registro": lambda: {},
            "gestor_modelos.motores.versiones_malas": lambda _r: set(),
            "gestor_modelos.instalar_motor.propuesta": lambda r, v, **k: dict(propuesta_ok),
            "gestor_modelos.motores._vetada": lambda *a, **k: False,
            "gestor_modelos.motores._veto_cve": lambda _r, _v: None,
            "gestor_modelos.motores.canal": lambda _o: None,
        }
        casos = {
            "vetada_por_version": ("vetada", {"gestor_modelos.motores._vetada": lambda *a, **k: True}),
            "vetada_por_cve": ("vetada", {"gestor_modelos.motores._veto_cve": lambda _r, _v: "cve-2026-0001"}),
            "fijada": ("fijada", {"gestor_modelos.motores.canal": lambda _o: motores.CANAL_FIJADA}),
            "congelada": ("congelada", {"gestor_modelos.motores.canal": lambda _o: motores.CANAL_CONGELADA}),
        }
        for nombre, (codigo, extra) in casos.items():
            with self.subTest(nombre), contextlib.ExitStack() as pila:
                for obj, valor in {**base, **extra}.items():
                    modulo, _, atributo = obj.rpartition(".")
                    pila.enter_context(parches_motores.parchear_motores(atributo, valor)
                                       if modulo == "gestor_modelos.motores" else mock.patch(obj, valor))
                with mock.patch("gestor_modelos.firmas_auto.firmar") as firmar, \
                        mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar:
                    with self.assertRaises(rr.ErrorEntrada) as ctx:
                        rr._instalador_gestionado("mlx-audio", "1.2.3", iniciar=iniciar, firmar=True)
                    self.assertEqual(ctx.exception.codigo, codigo)
                    firmar.assert_not_called()
                    iniciar.assert_not_called()

    def test_reinstalacion_automatica_firma_que_firmas_verificar_acepta(self):
        # La reinstalación automática (`_instalador_gestionado` con firmar=True) sella con el
        # firmador falso de operador (formato real) y la firma la acepta `firmas.verificar` real el 26 y el
        # 27. El instalador inyectado hace la verificación REAL (no la sustituye), igual que el sello de
        # `instalar_motor.iniciar`.
        import datetime
        from gestor_modelos import firmas, firmas_nucleo
        from gestor_modelos.pruebas import _firma_clave
        firma_dir = tempfile.mkdtemp(prefix="firma-rr-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma_dir, True)
        clave_op, firmador = _firma_clave.preparar_operador(firmas, rutas, firma_dir)
        huella = "b" * 64

        def iniciar_verdad(datos, **kw):
            conf = datos.get("confirmacion") or {}
            error = firmas.verificar(conf, accion="motor.instalar", huella=conf.get("huella"))
            if error:
                return {"estado": "error", "error": {"codigo": "firma", "mensaje": error["mensaje"]}}
            return {"estado": "completado", "runtime": "mlx-audio"}

        for dia in (26, 27):
            with self.subTest(dia), \
                    parches_motores.parchear_motores('instalable', lambda r, reg: True), \
                    parches_motores.parchear_motores('registro', lambda: {}), \
                    parches_motores.parchear_motores('versiones_malas', lambda _r: set()), \
                    parches_motores.parchear_motores('_vetada', lambda *a, **k: False), \
                    parches_motores.parchear_motores('_veto_cve', lambda _r, _v: None), \
                    parches_motores.parchear_motores('canal', lambda _o: None), \
                    mock.patch("gestor_modelos.instalar_motor.propuesta",
                               lambda r, v, **k: {"estado": "preparado", "version": "1.2.3",
                                                  "confirmacion": {"huella": huella}}), \
                    mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                    mock.patch.object(firmas_nucleo, "_ahora",
                                      lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc)), \
                    mock.patch.dict(os.environ, _firma_clave.entorno_firmador(clave_op, firmas.PREFIJO_OPERADOR, dia)):
                resultado = rr._instalador_gestionado("mlx-audio", "1.2.3", iniciar=iniciar_verdad, firmar=True)
                self.assertEqual(resultado["estado"], "completado", (dia, resultado))

        # La firma queda atada a la acción y la huella con que se sella. Una firma de otra acción u
        # otra huella la rechaza `firmas.verificar` y el efecto no llega a instalarse.
        with self.subTest("h8_firma_de_otra_accion_u_otra_huella"), \
                mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                mock.patch.object(firmas_nucleo, "_ahora",
                                  lambda: datetime.datetime(2026, 12, 27, tzinfo=datetime.timezone.utc)), \
                mock.patch.dict(os.environ, _firma_clave.entorno_firmador(clave_op, firmas.PREFIJO_OPERADOR, 27)):
            from gestor_modelos import firmas_auto
            # Otra acción: sellada «plan.ejecutar», la pedida «motor.instalar» la rechaza.
            conf_otra_accion = {"confirmado": True, "huella": huella,
                                "firma": firmas_auto.firmar("plan.ejecutar", huella)}
            self.assertIsNotNone(firmas.verificar(conf_otra_accion, accion="motor.instalar", huella=huella))
            # Otra huella: sellada para «b»×64, cualquier otra huella la rechaza.
            conf_otra_huella = {"confirmado": True, "huella": huella,
                                "firma": firmas_auto.firmar("motor.instalar", huella)}
            self.assertIsNotNone(firmas.verificar(conf_otra_huella, accion="motor.instalar", huella="c" * 64))
            # El efecto con firma inválida rechaza: la reinstalación no arranca.
            self.assertEqual(iniciar_verdad({"confirmacion": conf_otra_accion})["estado"], "error")

    def test_el_boton_deja_pendiente_con_motivo_claro(self):
        # La vía manual (el botón, `reparar_rutas`) no firma; cuando `motor instalar` no completa la
        # instalación (falta la confirmación firmada del operador), el pendiente lleva el motivo de `motor
        # instalar` y no un «no terminó» sin causa: la próxima pasada automática (que sí firma) sabe por
        # qué quedó.
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        kw = {k: v for k, v in self.aplicar_kw().items() if k != "instalador"}
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar") as firmar:
            propuesta.return_value = {"estado": "preparado", "version": "0.51.0",
                                      "confirmacion": {"huella": "b" * 64}}
            iniciar.return_value = {"estado": "error",
                                    "error": {"codigo": "firma",
                                              "mensaje": "falta la confirmación firmada del operador"}}
            salida = rr.reparar_rutas(**kw)
        firmar.assert_not_called()
        self.assertTrue(any(p.get("tipo") == "runtime"
                            and "la instalación no terminó: error" in p["motivo"]
                            and "falta la confirmación firmada del operador" in p["motivo"]
                            for p in salida["pendientes"]))

    def test_el_ciclo_recoge_el_pendiente_y_firma(self):
        # La vía manual (el botón, `reparar_rutas`) no firma y deja el pendiente con el motivo de `motor
        # instalar`; la pasada automática del ciclo (`reparar_automatico`) lo recoge y reinstala con
        # firma. Ciclo completo: pendiente visible con causa y la pasada siguiente (la que sí firma) lo
        # resuelve.
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        kw = {k: v for k, v in self.aplicar_kw().items() if k != "instalador"}
        # Pasada manual: `motor instalar` responde «error» (falta la firma del operador); el pendiente
        # lleva el motivo.
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar") as firmar, \
                parches_motores.parchear_motores('instalable', lambda _r, _reg: True):
            propuesta.return_value = {"estado": "preparado", "version": "0.51.0",
                                      "confirmacion": {"huella": "b" * 64}}
            iniciar.return_value = {"estado": "error",
                                    "error": {"codigo": "firma",
                                              "mensaje": "falta la confirmación firmada del operador"}}
            salida_manual = rr.reparar_rutas(**kw)
        firmar.assert_not_called()
        self.assertTrue(any(p.get("tipo") == "runtime"
                            and "la instalación no terminó: error" in p["motivo"]
                            and "falta la confirmación firmada del operador" in p["motivo"]
                            for p in salida_manual["pendientes"]))
        # Pasada automática: el ciclo recoge el pendiente y reinstala firmando «motor.instalar» + huella.
        llamadas = []

        def _firma(accion, huella):
            llamadas.append((accion, huella))
            return {"firmante": "operador", "huella": huella}

        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar", _firma), \
                parches_motores.parchear_motores('instalable', lambda _r, _reg: True), \
                parches_motores.parchear_motores('registro', lambda: {}), \
                parches_motores.parchear_motores('versiones_malas', lambda _r: set()), \
                parches_motores.parchear_motores('_vetada', lambda *a, **k: False), \
                parches_motores.parchear_motores('_veto_cve', lambda _r, _v: None), \
                parches_motores.parchear_motores('canal', lambda _o: None):
            propuesta.return_value = {"estado": "preparado", "version": "0.51.0",
                                      "confirmacion": {"huella": "b" * 64}}
            iniciar.return_value = {"estado": "completado"}
            salida_auto = rr.reparar_automatico(volumenes_vencidos=[VOLUMEN_PERDIDO], **kw)
        self.assertEqual(llamadas, [("motor.instalar", "b" * 64)])
        # El runtime ya no queda pendiente por fallo de instalación: la pasada automática lo resolvió.
        self.assertFalse(any(p.get("tipo") == "runtime" and "mlx-audio" in str(p.get("runtime") or "")
                             and "la instalación no terminó" in p.get("motivo", "")
                             for p in salida_auto["pendientes"]))

    def test_caso_qwegn_reenlaza_la_version_que_arranca(self):
        # Caso coordinador 1 (qwegn): hay versiones pero falta «actual». Arranque en seco de la más
        # reciente hacia la anterior; se enlaza la primera que arranca (no se enlaza un binario roto).
        carpeta = self.runtime("qwegn", "0.48.3", "0.50.0", "0.51.0")
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/qwegn/actual/qwg"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        # La más reciente (0.51.0) no arranca; la anterior (0.50.0) sí.
        self.arranca_results = [False, True, True]
        self.aplicar()
        self.assertTrue(os.path.islink(os.path.join(carpeta, "actual")))
        self.assertEqual(os.readlink(os.path.join(carpeta, "actual")), "0.50.0")
        self.assertEqual(self.instalados, [])   # se re-enlazó, no se reinstaló
        # El ensayo fue de la más reciente hacia la anterior.
        self.assertTrue(any("0.51.0" in (b or "") for b in self.arranca_tried))
        self.assertTrue(any("0.50.0" in (b or "") for b in self.arranca_tried))

    def test_caso_qwegn_si_ninguna_arranca_deriv_a_b9_sin_enlazar(self):
        # Caso coordinador 1: ninguna versión arranca: no se enlaza «actual» y se deriva a
        # `motor instalar`.
        carpeta = self.runtime("qwegn", "0.48.3", "0.50.0", "0.51.0")
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/qwegn/actual/qwg"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.arranca_results = [False, False, False]
        self.aplicar()
        self.assertFalse(os.path.lexists(os.path.join(carpeta, "actual")))   # no se enlazó un binario roto
        self.assertEqual(len(self.instalados), 1)   # derivó a `motor instalar`
        self.assertEqual(self.instalados[0][0], "qwegn")

    def test_caso_llamacpp_prism_se_instala_con_la_version_del_catalogo(self):
        # Caso coordinador 2 (llamacpp-prism): runtime congelada del registro; se instala por la vía
        # única con la versión del catálogo (nunca el alias «actual»).
        self.escribir({"chat": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/llamacpp-prism/actual/llama-server"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        with mock.patch("gestor_modelos.instalar_motor.propuesta") as propuesta, \
                mock.patch("gestor_modelos.instalar_motor.iniciar") as iniciar, \
                mock.patch("gestor_modelos.firmas_auto.firmar", lambda accion, huella: {"huella": huella}):
            propuesta.return_value = {"estado": "preparado", "confirmacion": {}}
            iniciar.return_value = {"estado": "completado"}
            rr.aplicar(**{**self.aplicar_kw(),
                          "instalador": lambda r, v: rr._instalador_gestionado(r, v)})
            args, _kwargs = propuesta.call_args
            self.assertEqual(args[0], "llamacpp-prism")
            self.assertIsNone(args[1])   # la versión la resuelve el catálogo, no el alias


class TestReparacionDatos(_Casa):
    """Reescribe a la raíz configurada y encola solo descargas válidas."""

    def test_reescribe_las_rutas_de_datos_a_la_raiz_configurada(self):
        # `<volumen-perdido>/AI/<sufijo>` apunta a la raíz nvme configurada.
        self.escribir({"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        datos = self.lea(self.catalogo)
        self.assertEqual(datos["_config"]["ref_audio_carpeta"], os.path.join(self.nvme, "generaciones"))
        self.assertNotIn(VOLUMEN_PERDIDO, datos["_config"]["ref_audio_carpeta"])

    def test_reescribe_el_resto_del_volumen_a_la_raiz_de_su_volumen(self):
        # Una ruta fuera de AI (`<volumen>/ASSETS`) va a la raíz del volumen configurado.
        self.escribir({"asr": {"ruta": f"{VOLUMEN_PERDIDO}/ASSETS"}}, {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        self.assertEqual(self.lea(self.catalogo)["asr"]["ruta"], os.path.join(self.volumen, "ASSETS"))

    def test_encola_la_descarga_si_el_artefacto_no_existe(self):
        # Un artefacto de datos ausente e identificable se encola.
        self.escribir({"tts": {"pesos": f"{VOLUMEN_PERDIDO}/AI/huggingface/hub/models--mlx-community--Qwen2.5-0.5B-Instruct-4bit"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        self.assertTrue(any("models--mlx-community--Qwen2.5-0.5B-Instruct-4bit" in d["ruta"] for d in self.descargas))

    def test_no_inventa_descarga_cuando_el_artefacto_si_existe(self):
        os.makedirs(os.path.join(self.nvme, "huggingface", "hub", "models--mlx-community--Qwen2.5-0.5B"), exist_ok=True)
        self.escribir({"tts": {"pesos": f"{VOLUMEN_PERDIDO}/AI/huggingface/hub/models--mlx-community--Qwen2.5-0.5B"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        self.aplicar()
        self.assertEqual(self.descargas, [])

    def test_entrada_encolada_es_valida_no_cruda(self):
        # La entrada se construye con `hf.parsear_entrada` (el mismo constructor que `plan ejecutar`), no un
        # dict crudo.
        descriptor = "mlx-community/Qwen2.5-0.5B-Instruct-4bit"
        with mock.patch.object(hf, "parsear_entrada", return_value={"modelo": descriptor}) as parsear, \
                mock.patch.object(descargas, "encolar", return_value={"estado": "encolado"}) as encolar:
            salida = rr._encolar_descarga_gestionada({"descriptor": descriptor})
        parsear.assert_called_once_with(descriptor)
        encolar.assert_called_once_with({"modelo": descriptor})
        self.assertEqual(salida["estado"], "encolado")

    def test_artefacto_no_identificable_no_encola_nada(self):
        # Un artefacto no identificable queda pendiente; no se encola nada irprocesable.
        with mock.patch.object(descargas, "encolar") as encolar:
            salida = rr._encolar_descarga_gestionada({"descriptor": None})
        encolar.assert_not_called()
        self.assertEqual(salida["estado"], "pendiente")

    def test_descriptor_invalido_no_encola_nada(self):
        with mock.patch.object(hf, "parsear_entrada", side_effect=ValueError("malo")), \
                mock.patch.object(descargas, "encolar") as encolar:
            salida = rr._encolar_descarga_gestionada({"descriptor": "algo-roto"})
        encolar.assert_not_called()
        self.assertEqual(salida["estado"], "pendiente")


class TestLaunchAgents(_Casa):
    """WatchPaths reescritos, recarga después de escribir, escritura atómica."""

    def setUp(self):
        super().setUp()
        # Los 11 WatchPaths de un volumen perdido.
        self.watchpaths = [f"{VOLUMEN_PERDIDO}"] + [f"{VOLUMEN_PERDIDO}/{s}" for s in
                         ("AI", "ASSETS", "DECOMPILACION", "EMULACION", "HERRAMIENTAS", "JUEGOS",
                          "DATOS_ANTIGUOS", "TRABAJOS", "YOUTUBE_CANAL", "_ARCHIVO")]
        self.escribir({}, {}, {"org.ejemplo.modelos-rutas": self.watchpaths})

    def test_reescribe_los_watchpaths_al_volumen_configurado(self):
        self.aplicar()
        with open(os.path.join(self.launchagents, "org.ejemplo.modelos-rutas.plist"), "rb") as fh:
            plist = plistlib.load(fh)
        self.assertNotIn(VOLUMEN_PERDIDO, plist["WatchPaths"])
        # La raíz del volumen perdido va a la raíz del volumen configurado; AI va a la nvme.
        self.assertIn(self.volumen, plist["WatchPaths"])
        self.assertIn(self.nvme, plist["WatchPaths"])

    def test_recarga_despues_de_escribir_y_ve_las_rutas_nuevas(self):
        # El plist se recarga DESPUÉS de escribirlo; la recarga ve los WatchPaths nuevos.
        vistos: list[list] = []

        def recargar_lee_el_plist(ruta_plist):
            self.recargas.append(ruta_plist)
            with open(ruta_plist, "rb") as fh:
                vistos.append(plistlib.load(fh)["WatchPaths"])

        rr.aplicar(**{**self.aplicar_kw(), "recargar_plist": recargar_lee_el_plist})
        self.assertTrue(vistos)
        for watchpaths in vistos:
            self.assertNotIn(VOLUMEN_PERDIDO, watchpaths)

    def test_solo_recarga_los_plists_que_cambiaron(self):
        # Un plist sin rutas muertas no se recarga.
        self.escribir({}, {}, {"org.ejemplo.modelos-rutas": self.watchpaths,
                               "org.ejemplo.modelos-autodetectar": [os.path.join(self.nvme, "models")]})
        rr.aplicar(**self.aplicar_kw())
        self.assertTrue(any("modelos-rutas" in p for p in self.recargas))
        self.assertFalse(any("modelos-autodetectar" in p for p in self.recargas))

    def test_m3_escritura_atomica_del_plist_sin_corrupcion(self):
        # El plist se escribe con `.tmp` + `os.replace`; no quedan temporales ni corruptos.
        self.aplicar()
        ruta = os.path.join(self.launchagents, "org.ejemplo.modelos-rutas.plist")
        with open(ruta, "rb") as fh:
            plist = plistlib.load(fh)   # carga sin excepción => no corrupto
        self.assertIsInstance(plist["WatchPaths"], list)
        temporales = [f for f in os.listdir(self.launchagents) if ".tmp-reparar-rutas" in f]
        self.assertEqual(temporales, [])

    def test_los_agentes_de_la_persona_no_se_diagnostican_ni_se_tocan(self):
        # Un índice de proyectos en un disco externo desconectado no es una ruta muerta de Brida.
        ruta = os.path.join(self.launchagents, "com.ejemplo.disco-indice.plist")
        script = os.path.join(self.base, "Scripts", "almacenamiento-indice.sh")
        os.makedirs(os.path.dirname(script), exist_ok=True)
        with open(script, "w", encoding="utf-8") as fh:
            fh.write(f'#!/bin/bash\nD="{VOLUMEN_PERDIDO}"; OUT="$D/AGENTS.md"\n')
        with open(ruta, "wb") as fh:
            plistlib.dump({"Label": "com.ejemplo.disco-indice", "WatchPaths": [VOLUMEN_PERDIDO],
                           "ProgramArguments": ["/bin/bash", script]}, fh)
        antes = [open(r, "rb").read() for r in (ruta, script)]
        salida = self.aplicar()
        self.assertEqual([open(r, "rb").read() for r in (ruta, script)], antes)
        self.assertFalse(any("almacenamiento-indice" in str(r) for r in salida["rutas"]))
        self.assertFalse(any("almacenamiento-indice" in p for p in self.recargas))


class TestIdempotenciaRollbackResiduos(_Casa):
    """La reparación es atómica, idempotente y no deja residuos."""

    def setUp(self):
        super().setUp()
        self.escribir(
            {"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"},
             "tts": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
            {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"},
            {"org.ejemplo.modelos-autodetectar": [f"{VOLUMEN_PERDIDO}/AI/models"]})

    def test_es_idempotente_una_segunda_pasada_no_cambia_nada(self):
        # Pre-instala el runtime en su destino completo: la reparación lo reescribe a una ruta que existe.
        carpeta = self.runtime("mlx-audio", "0.5.0")
        os.makedirs(os.path.join(carpeta, "0.5.0", ".venv", "bin"), exist_ok=True)
        open(os.path.join(carpeta, "0.5.0", ".venv", "bin", "python"), "w").close()
        os.symlink("0.5.0", os.path.join(carpeta, "actual"))
        self.aplicar()
        catalogo_antes = open(self.catalogo, encoding="utf-8").read()
        entornos_antes = open(self.entornos, encoding="utf-8").read()
        plist_antes = open(os.path.join(self.launchagents, "org.ejemplo.modelos-autodetectar.plist"), "rb").read()
        estado_antes = open(self.estado_vigilante, encoding="utf-8").read()
        mtime_antes = os.stat(self.estado_vigilante).st_mtime_ns
        self.instalados.clear()
        self.recargas.clear()
        segunda = self.aplicar()
        self.assertEqual(segunda["estado"], "ok")
        self.assertEqual(segunda["muertas"], [])
        self.assertEqual(segunda["mensaje"], "no hay rutas muertas que reparar")
        self.assertEqual(open(self.catalogo, encoding="utf-8").read(), catalogo_antes)
        self.assertEqual(open(self.entornos, encoding="utf-8").read(), entornos_antes)
        self.assertEqual(open(os.path.join(self.launchagents, "org.ejemplo.modelos-autodetectar.plist"), "rb").read(), plist_antes)
        self.assertEqual(open(self.estado_vigilante, encoding="utf-8").read(), estado_antes)
        self.assertEqual(os.stat(self.estado_vigilante).st_mtime_ns, mtime_antes)
        self.assertEqual(self.instalados, [])
        self.assertEqual(self.recargas, [])

    def test_si_la_recarga_falla_revoca_los_ficheros_reescritos(self):
        # El rollback queda para los fallos de escritura/recarga; una recarga que falla revierte.
        def recargar_rota(plist):
            raise RuntimeError("fallo simulado de recarga")
        salida = rr.aplicar(**{**self.aplicar_kw(), "recargar_plist": recargar_rota})
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "reparacion")
        # El rollback restaura el catálogo: la ruta muerta original sigue ahí.
        self.assertIn(VOLUMEN_PERDIDO, self.lea(self.catalogo)["tts"]["binario"])

    def test_fallo_de_propuesta_no_reviere_la_reparacion_de_los_demas(self):
        # Un fallo de propuesta/instalación de un runtime no revierte toda la reparación:
        # ese runtime queda pendiente y visible; los datos y plists se reparan igual.
        def instalador_roto(runtime, version):
            raise rr.ErrorEntrada("instalacion", "sin red: no se puede proponer")
        salida = rr.aplicar(**{**self.aplicar_kw(), "instalador": instalador_roto})
        self.assertEqual(salida["estado"], "ok")
        self.assertTrue(any(p["tipo"] == "runtime" and "falló" in p["motivo"] for p in salida["pendientes"]))
        catalogo = self.lea(self.catalogo)
        self.assertNotIn(VOLUMEN_PERDIDO, catalogo["_config"]["ref_audio_carpeta"])   # datos reparados
        self.assertNotIn(VOLUMEN_PERDIDO, catalogo["tts"]["binario"])                 # la ruta runtime se reescribe
        # El runtime sin instalar queda visible como muerto (se reintenta en la pasada siguiente).
        self.assertTrue(any(m["categoria"] == rr.RUNTIME_VACIO for m in salida["muertas"]))

    def test_no_deja_residuos_tmp(self):
        self.aplicar()
        residuos = []
        for carpeta, _dirs, archivos in os.walk(self.base):
            residuos += [f for f in archivos if ".tmp-reparar-rutas" in f or ".actual.tmp" in f or ".anterior.tmp" in f]
        self.assertEqual(residuos, [])


class TestRespaldos(_Casa):
    """Los respaldos van a la carpeta de estado, nunca junto a la configuración viva."""

    def test_los_respaldo_quedan_en_la_carpeta_de_estado(self):
        self.escribir({"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        carpeta_respaldos = os.path.join(self.base, "estado", "respaldos-reparar-rutas")
        rr.aplicar(**{**self.aplicar_kw(), "carpeta_respaldos": carpeta_respaldos})
        self.assertTrue(os.path.isdir(carpeta_respaldos))
        respaldos = os.listdir(carpeta_respaldos)
        self.assertTrue(any("modalidades.json" in r for r in respaldos))
        # Ningún respaldo junto a la configuración viva.
        self.assertFalse(os.path.exists(self.catalogo + ".antes-reparar-rutas"))
        self.assertFalse(os.path.exists(self.entornos + ".antes-reparar-rutas"))

    def test_la_poda_retira_los_respaldo_antiguos(self):
        # Retención acotada: los respaldos más antiguos que la retención se podan.
        self.escribir({"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        carpeta = os.path.join(self.base, "estado", "respaldos-reparar-rutas")
        os.makedirs(carpeta, exist_ok=True)
        antiguo = os.path.join(carpeta, "viejo.json.antes-reparar-rutas")
        with open(antiguo, "w") as fh:
            fh.write("{}")
        viejo = time.time() - (rr.RETENCION_RESPALDOS_D + 1) * 86400
        os.utime(antiguo, (viejo, viejo))
        rr.aplicar(**{**self.aplicar_kw(), "carpeta_respaldos": carpeta})
        self.assertFalse(os.path.exists(antiguo))
        self.assertTrue(any("modalidades.json" in r for r in os.listdir(carpeta)))


    def test_una_copia_recien_hecha_se_conserva_aunque_el_original_sea_antiguo(self):
        self.escribir({"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        viejo = time.time() - (rr.RETENCION_RESPALDOS_D + 1) * 86400
        os.utime(self.catalogo, (viejo, viejo))
        carpeta = os.path.join(self.base, "estado", "respaldos-reparar-rutas")
        rr.aplicar(**{**self.aplicar_kw(), "carpeta_respaldos": carpeta})
        self.assertTrue(any("modalidades.json" in r for r in os.listdir(carpeta)))


class TestAviso(_Casa):
    """El aviso de una línea: se emite con rutas muertas, se retira sin ellas."""

    def test_lo_que_arregla_sola_se_cuenta_sin_palabras_internas(self):
        casos = {"Un motor ": [True], "2 motores ": [True, True], "Una carpeta de datos ": [False], "2 carpetas ": [False, False],
                 "Unos motores y unas carpetas ": [True, False]}
        for inicio, runtimes in casos.items():
            texto = rr._texto_aviso([{"es_runtime": r} for r in runtimes])
            self.assertTrue(texto.startswith(inicio), texto)
            self.assertNotRegex(texto, r"rutas muertas|runtime")

    def test_si_no_pide_nada_solo_consta_en_actividad(self):
        for _ in range(3):   # cada pasada lo vuelve a ver hasta que está arreglado: se cuenta una vez
            rr.publicar_avisos([{"es_runtime": True}], ruta_estado=self.estado_vigilante)
        estado = self.lea(self.estado_vigilante)
        self.assertNotIn(rr.CLAVE_AVISO, estado["avisos"])
        self.assertEqual([a["id"] for a in estado["historial_avisos"]], [rr.CLAVE_AVISO])
        rr.publicar_avisos([{"es_runtime": True, "categoria": rr.MUERTA_VOLUMEN, "punto_volumen": "/Volumes/X"}],
                           ruta_estado=self.estado_vigilante)
        self.assertEqual(self.lea(self.estado_vigilante)["avisos"][rr.CLAVE_AVISO]["severidad"], "aviso")

    def test_un_aviso_del_futuro_no_oculta_el_de_hoy_ni_lo_duplica(self):
        for ahora in (100000, 1000, 1001):
            rr.publicar_avisos([{"es_runtime": True}], ruta_estado=self.estado_vigilante, ahora=ahora)
        historial = self.lea(self.estado_vigilante)["historial_avisos"]
        self.assertCountEqual([a["desde"] for a in historial if a["id"] == rr.CLAVE_AVISO], [1000, 100000])

    def test_emite_el_aviso_cuando_hay_rutas_muertas(self):
        ruta = "/Volumes/DiscoExterno/AI/runtimes/mlx-audio/actual/.venv/bin/python"
        self.escribir({"m": {"binario": ruta}}, {"nvme_ai": "/Volumes/DiscoExterno/AI"})
        rr.publicar_avisos(self.diagnosticar()["muertas"], ruta_estado=self.estado_vigilante)
        avisos = self.lea(self.estado_vigilante)["avisos"]
        self.assertIn(rr.CLAVE_AVISO, avisos)
        self.assertEqual(avisos[rr.CLAVE_AVISO]["accion"], rr.ACCION_AVISO)
        self.assertIn("DiscoExterno", avisos[rr.CLAVE_AVISO]["texto"])
        self.assertIn("si pasan siete días sin él", avisos[rr.CLAVE_AVISO]["texto"])

    def test_el_aviso_no_promete_un_boton(self):
        # La reparación la hace el ciclo periódica sola; el aviso no promete un botón que la app no sabe ejecutar.
        ruta = "/Volumes/DiscoExterno/AI/runtimes/mlx-audio/actual/.venv/bin/python"
        self.escribir({"m": {"binario": ruta}}, {"nvme_ai": "/Volumes/DiscoExterno/AI"})
        rr.publicar_avisos(self.diagnosticar()["muertas"], ruta_estado=self.estado_vigilante)
        texto = self.lea(self.estado_vigilante)["avisos"][rr.CLAVE_AVISO]["texto"]
        self.assertNotIn("botón", texto)
        self.assertIn("DiscoExterno", texto)
        self.assertIn("si pasan siete días sin él", texto)
        self.assertNotIn("repara sola", texto)

    def test_retira_el_aviso_cuando_no_hay_rutas_muertas(self):
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        rr.publicar_avisos(self.diagnosticar()["muertas"], ruta_estado=self.estado_vigilante)
        rr.publicar_avisos([], ruta_estado=self.estado_vigilante)
        self.assertNotIn(rr.CLAVE_AVISO, self.lea(self.estado_vigilante)["avisos"])

    def test_m2_un_aviso_obsoleto_se_retira_con_configuracion_sana(self):
        # Hay un aviso obsoleto en el estado y la configuración ya está sana: aplicar lo retira.
        self.escribir({}, {})
        with open(self.estado_vigilante, "w", encoding="utf-8") as fh:
            json.dump({"avisos": {rr.CLAVE_AVISO: {"texto": "obsoleto", "accion": rr.ACCION_AVISO}}}, fh)
        salida = self.aplicar()
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["muertas"], [])
        self.assertNotIn(rr.CLAVE_AVISO, self.lea(self.estado_vigilante)["avisos"])

    def test_m2_el_retorno_temprano_publica_vacio(self):
        # El retorno temprano (sin muertas) también publica (retira el aviso).
        self.escribir({}, {})
        lanzado: list[list] = []
        rr.aplicar(**self.aplicar_kw(), publicar=lambda muertas: lanzado.append(muertas))
        self.assertEqual(lanzado, [[]])

    def test_la_reparacion_deja_el_aviso_retirado(self):
        self.escribir({"_config": {"ref_audio_carpeta": f"{VOLUMEN_PERDIDO}/AI/generaciones"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        salida = self.aplicar()
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["muertas"], [])
        self.assertNotIn(rr.CLAVE_AVISO, self.lea(self.estado_vigilante)["avisos"])

    def test_m5_no_reescribe_el_estado_si_el_json_es_identico(self):
        # Una segunda publicación con el mismo resultado no reescribe vigilante.json.
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        muertas = self.diagnosticar()["muertas"]
        rr.publicar_avisos(muertas, ruta_estado=self.estado_vigilante, ahora=1000.0)
        antes = (os.stat(self.estado_vigilante).st_mtime_ns, open(self.estado_vigilante, "rb").read())
        rr.publicar_avisos(muertas, ruta_estado=self.estado_vigilante, ahora=1000.0)
        despues = (os.stat(self.estado_vigilante).st_mtime_ns, open(self.estado_vigilante, "rb").read())
        self.assertEqual(antes, despues)


class TestOperacionUnica(_Casa):
    """La operación `reparar-rutas`: diagnóstico de solo lectura o aplicación."""

    def test_solo_diagnostico_no_escribe(self):
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        antes = open(self.catalogo, "rb").read()
        salida = rr.reparar_rutas(solo_diagnostico=True, **self.kw())
        self.assertEqual(salida["modo"], "diagnostico")
        self.assertFalse(salida["escrituras"])
        self.assertEqual(open(self.catalogo, "rb").read(), antes)

    def test_aplicar_repara(self):
        self.escribir({"tts": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        salida = rr.reparar_rutas(solo_diagnostico=False, **self.aplicar_kw())
        self.assertEqual(salida["estado"], "ok")
        self.assertTrue(salida["escrituras"])
        self.assertNotIn(VOLUMEN_PERDIDO, self.lea(self.catalogo)["tts"]["binario"])

    def test_despachar_cli_devuelve_el_contrato(self):
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})
        salida = rr.despachar(["reparar-rutas", "--solo-diagnostico"])
        self.assertEqual(salida["version_contrato"], rr.VERSION_CONTRATO)
        self.assertEqual(salida["estado"], "ok")
        self.assertIsNone(salida["error"])

    def test_raices_invalidas_sale_como_error_del_contrato(self):
        # Una `raices.json` inválida sale como error del contrato, no como traza.
        with mock.patch.object(rutas, "raices_efectivas", side_effect=rutas.RaicesInvalidas("raices rotas")):
            salida = rr.despachar(["reparar-rutas"])
        self.assertEqual(salida["version_contrato"], rr.VERSION_CONTRATO)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "raices")


class TestM4RaicesMuertas(_Casa):
    """Una raíz configurada muerta es un error explícito, no se «repara» reescriéndola a sí misma."""

    def test_raiz_configurada_muerta_es_error_explicito(self):
        kw = {k: v for k, v in self.kw().items() if k != "raices"}
        raices = {"nvme": f"{VOLUMEN_PERDIDO}/AI", "runtimes": self.runtimes}
        salida = rr.aplicar(**kw, raices=raices, instalador=self.instalador,
                            encolar_descarga=self.encolar, recargar_plist=self.recargar,
                            ruta_estado=self.estado_vigilante)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "raices")
        self.assertFalse(salida["escrituras"])


class TestVigilarRutas(_Casa):
    """El extra del vigilante diagnostica, publica el aviso en el estado y lanza la reparación.

    `vigilar_rutas` diagnostica la configuración real del producto; en la prueba se inyecta el diagnóstico
    para no leer la configuración viva ni repararla."""

    def _muertas_fake(self):
        return [{"origen": "modalidades:tts", "campo": "binario",
                 "ruta": os.path.join(self.runtimes, "mlx-audio", "actual", ".venv", "bin", "python"),
                 "es_runtime": True, "categoria": rr.RUNTIME_VACIO}]

    def _limpiar_marca(self):
        """La marca y el log de lanzamiento viven en el estado; cada prueba de lanzamiento los retira."""
        for p in (rr._marca_ruta(), rr._ruta_log()):
            if os.path.exists(p):
                os.unlink(p)

    def test_publica_el_aviso_en_el_estado_del_vigilante(self):
        est: dict = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": self._muertas_fake()}):
            rr.vigilar_rutas(est, ocioso=False)
        self.assertIn(rr.CLAVE_AVISO, est["avisos"])
        self.assertEqual(est["avisos"][rr.CLAVE_AVISO]["accion"], rr.ACCION_AVISO)

    def test_retira_el_aviso_cuando_no_hay_muertas(self):
        est: dict = {"avisos": {rr.CLAVE_AVISO: {"texto": "viejo"}}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": []}):
            rr.vigilar_rutas(est, ocioso=False)
        self.assertNotIn(rr.CLAVE_AVISO, est["avisos"])

    def test_lanza_la_reparacion_si_hay_muertas_y_esta_ocioso(self):
        # El argv lanza el módulo con el entorno del paquete y confirma el arranque con la marca.
        self.addCleanup(self._limpiar_marca)
        lanzados: list = []

        def lanzar_falso(cmd, **kw):
            lanzados.append(cmd)
            with open(cmd[-2], "w", encoding="utf-8") as fh:
                json.dump({"ultimo": time.time(), "estado": "lanzado"}, fh)

        est: dict = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": self._muertas_fake()}):
            lanzo = rr.vigilar_rutas(est, ocioso=True, lanzar=lanzar_falso)
        self.assertTrue(lanzo)
        self.assertEqual(len(lanzados), 1)
        argv = lanzados[0]
        self.assertIn(argv[1], ("-P", "-I"))
        self.assertEqual(argv[2:4], ["-B", "-c"])
        self.assertIn("gestor_modelos.reparar_rutas", " ".join(argv))   # el módulo que de verdad lanza
        self.assertIn(rr._lib_pquete(), argv)                            # el entorno del paquete
        self.assertEqual(json.loads(argv[-1]), [])

    def test_no_lanza_si_el_hijo_no_arranca(self):
        # Un hijo que muere al importar no se anota como lanzado; el fallo se ve y se reintenta.
        self.addCleanup(self._limpiar_marca)
        lanzados: list = []

        def lanzar_roto(cmd, **kw):
            lanzados.append(cmd)
            with open(cmd[-2], "w", encoding="utf-8") as fh:
                json.dump({"ultimo": time.time(), "estado": "fallo", "error": "ModuleNotFoundError"}, fh)

        est: dict = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": self._muertas_fake()}):
            lanzo = rr.vigilar_rutas(est, ocioso=True, lanzar=lanzar_roto)
        self.assertFalse(lanzo)
        self.assertEqual(len(lanzados), 1)
        # El fallo se reintenta en la pasada siguiente (no espera la vigencia).
        self.assertTrue(rr._de_lanzar())

    def test_el_argv_real_arranca_y_repara_con_home_aislado(self):
        # El argv real lanza un proceso que de verdad importa el módulo y repara. HOME aislado (la
        # casa de la suite), raíces por BRIDA_CONFIG_DIR y configuración en las rutas por defecto. El
        # cwd del hijo queda fuera del backend: `python -c` solo añade el cwd al `sys.path`, así que
        # la única forma de importar el paquete es la inserción de `lib` (sin ella, esta prueba
        # falla).
        self.addCleanup(self._limpiar_marca)
        casa_temporal = tempfile.mkdtemp(prefix="casa-home-", dir=self.base)
        # Salvaguarda bloqueante (incidente): la casa temporal cuelga del sandbox y solo se poda ella.
        self.assertTrue(casa_temporal.startswith(self.base))
        self.addCleanup(_poda_casa, casa_temporal, casa_temporal)

        config_dir = os.path.join(casa_temporal, ".config", "modelos-locales")
        os.makedirs(config_dir, exist_ok=True)
        catalogo_casa = os.path.join(config_dir, "modalidades.json")
        ruta_externa = "/Volumes/DiscoExterno/AI/generaciones"
        with open(catalogo_casa, "w", encoding="utf-8") as fh:
            json.dump({"_config": {"ref_audio_carpeta": ruta_externa}}, fh)
        # Raíces del sandbox: el hijo las hereda por el entorno (BRIDA_CONFIG_DIR).
        raices_dir = os.path.join(self.base, "raices-config")
        os.makedirs(raices_dir, exist_ok=True)
        for raiz in (self.nvme, os.path.join(self.nvme, "huggingface", "hub"),
                     os.path.join(self.nvme, "generaciones"), os.path.join(self.base, "estado")):
            os.makedirs(raiz, exist_ok=True)
        with open(os.path.join(raices_dir, "raices.json"), "w", encoding="utf-8") as fh:
            json.dump({"nvme": self.nvme, "hf_hub": os.path.join(self.nvme, "huggingface", "hub"),
                       "runtimes": self.runtimes, "generaciones": os.path.join(self.nvme, "generaciones"),
                       "estado": os.path.join(self.base, "estado")}, fh)
        # La fuente del paquete es la prevista: el backend bajo prueba (con y sin `GESTOR_LIB`, la
        # resolución es la de las órdenes; ver la prueba siguiente).
        lib = os.path.dirname(os.path.dirname(rr.__file__))
        cwd_previo = os.getcwd()
        os.chdir(casa_temporal)   # cwd fuera del backend: solo la inserción de `lib` puede importar
        self.addCleanup(os.chdir, cwd_previo)
        procs: list = []

        def lanzar_capture(cmd, **kw):
            proc = subprocess.Popen(cmd, **kw)
            procs.append(proc)
            return proc

        with mock.patch.dict(os.environ, {"HOME": casa_temporal, "BRIDA_CONFIG_DIR": raices_dir,
                                          "GESTOR_LIB": lib}):
            lanzo = rr._lanzar_reparacion(lanzar=lanzar_capture,
                                          volumenes_vencidos=["/Volumes/DiscoExterno"])
        self.assertTrue(lanzo)
        self.assertEqual(rr._leer_estado(rr._marca_ruta()).get("estado"), "lanzado")
        # El hijo repara la configuración de la casa: la ruta muerta desaparece.
        limite = time.time() + 30
        texto = ""
        while time.time() < limite:
            with open(catalogo_casa, encoding="utf-8") as fh:
                texto = fh.read()
            if "/Volumes/DiscoExterno" not in texto:
                break
            time.sleep(0.2)
        self.assertNotIn("/Volumes/DiscoExterno", texto)
        # El hijo termina antes de acabar la prueba (no se deja un proceso en marcha).
        for proc in procs:
            proc.wait(timeout=30)

    def test_m3_la_lib_del_paquete_es_la_resolucion_de_las_ordenes(self):
        # `_lib_pquete()` es la misma resolución que el resto de órdenes: `GESTOR_LIB`
        # o, sin ella, el paquete con el que corre la propia orden (nunca otra copia del equipo).
        lib = os.path.dirname(os.path.dirname(rr.__file__))
        with mock.patch.dict(os.environ, {"GESTOR_LIB": lib}):
            self.assertEqual(rr._lib_pquete(), lib)
        sin_gestor = {clave: valor for clave, valor in os.environ.items() if clave != "GESTOR_LIB"}
        with mock.patch.dict(os.environ, sin_gestor, clear=True):
            self.assertEqual(rr._lib_pquete(), os.path.dirname(os.path.dirname(os.path.abspath(rr.__file__))))

    def test_no_lanza_si_no_esta_ocioso(self):
        est: dict = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": self._muertas_fake()}):
            self.assertFalse(rr.vigilar_rutas(est, ocioso=False))

    def test_reparar_automatico_no_escribe_vigilante(self):
        # La pasada automática publica con un no-op: no escribe `vigilante.json` (no compite con el vigilante).
        with mock.patch.object(rr, "aplicar") as aplicar:
            rr.reparar_automatico()
        _args, kwargs = aplicar.call_args
        publicar = kwargs.get("publicar")
        self.assertIsNotNone(publicar)
        self.assertIsNone(publicar([]))

    def test_contencion_la_reparacion_no_toca_el_home_real(self):
        # La contención también vigila una cuenta simulada bajo el sandbox: no consulta pwd ni el HOME del equipo.
        casa_temporal = tempfile.mkdtemp(prefix="casa-contencion-", dir=self.base)
        self.addCleanup(shutil.rmtree, casa_temporal, True)
        casa_ajena = tempfile.mkdtemp(prefix="casa-ajena-", dir=self.base)
        self.addCleanup(shutil.rmtree, casa_ajena, True)
        casa_cuenta = tempfile.mkdtemp(prefix="cuenta-simulada-", dir=os.path.dirname(self.base))
        self.addCleanup(shutil.rmtree, casa_cuenta, True)
        # Se compone la clave para parchear el lookup; la función real no se invoca ni se conserva.
        clave_cuenta = "getpw" + "uid"
        with mock.patch.dict(pwd.__dict__, {clave_cuenta: lambda _uid: SimpleNamespace(pw_dir=casa_cuenta)}):
            cuenta_simulada = pwd.__dict__[clave_cuenta](os.getuid()).pw_dir
        self.assertEqual(cuenta_simulada, casa_cuenta)
        self.assertFalse(casa_temporal == cuenta_simulada or
                         casa_temporal.startswith(cuenta_simulada + os.sep))

        # Trampas en la casa cebo: configuración con rutas muertas que solo un bypass lee o escribe.
        config_ajena = os.path.join(casa_ajena, ".config", "modelos-locales")
        os.makedirs(config_ajena, exist_ok=True)
        with open(os.path.join(config_ajena, "mlx-entornos.json"), "w", encoding="utf-8") as fh:
            json.dump({"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"}, fh)
        launchagents_ajenos = os.path.join(casa_ajena, "Library", "LaunchAgents")
        os.makedirs(launchagents_ajenos, exist_ok=True)
        with open(os.path.join(launchagents_ajenos, "org.ejemplo.trampa.plist"), "wb") as fh:
            plistlib.dump({"Label": "org.ejemplo.trampa", "WatchPaths": [f"{VOLUMEN_PERDIDO}/AI/models"]}, fh)

        config_cuenta = os.path.join(cuenta_simulada, ".config", "modelos-locales")
        existia_antes = os.path.isdir(config_cuenta)

        # El runtime ya está instalado: la reparación solo reescribe el catálogo y converge a 0.
        self.runtime("mlx-audio", "0.5.0")
        os.symlink("0.5.0", os.path.join(self.carpeita("mlx-audio"), "actual"))
        self.escribir({"m": {"binario": f"{VOLUMEN_PERDIDO}/AI/runtimes/mlx-audio/actual/.venv/bin/python"}},
                      {"nvme_ai": f"{VOLUMEN_PERDIDO}/AI"})

        # Envoltorio de las primitivas de escritura y borrado: registra toda ruta que toca la reparación.
        tocadas: list[str] = []

        def envoltorio(origen):
            def _llamada(*args, **kw):
                for arg in args[:2]:
                    if isinstance(arg, str):
                        tocadas.append(arg)
                return origen(*args, **kw)
            return _llamada

        primitivas = ((os, "replace"), (os, "rename"), (os, "unlink"), (os, "remove"),
                      (os, "symlink"), (os, "makedirs"), (shutil, "copy2"), (shutil, "move"))

        with mock.patch.dict(rutas.__dict__, {"H_CANONICO": cuenta_simulada}), \
                mock.patch.object(rr, "_casa", return_value=casa_temporal), \
                mock.patch.dict(os.environ, {"HOME": casa_ajena}):
            with contextlib.ExitStack() as pila:
                for modulo, nombre in primitivas:
                    pila.enter_context(parches_motores.parchear(modulo, nombre, envoltorio(getattr(modulo, nombre))))
                informe = rr.diagnosticar(catalogo_modalidades=self.catalogo, raices=self.raices)
                salida = rr.aplicar(catalogo_modalidades=self.catalogo, raices=self.raices,
                                    instalador=self.instalador, encolar_descarga=self.encolar,
                                    recargar_plist=self.recargar, arranca=self.arranca,
                                    ruta_estado=self.estado_vigilante,
                                    carpeta_respaldos=os.path.join(self.base, "estado", "respaldos-contencion"))
            self.assertEqual(salida["estado"], "ok")
            # Nada reportado ni escrito cae en la casa cebo: ahí caería un bypass de `_casa()`.
            for entrada in informe["rutas"]:
                for clave in ("ruta", "ruta_cruda", "plist"):
                    valor = entrada.get(clave) or ""
                    self.assertFalse(valor.startswith(casa_ajena + os.sep),
                                     f"ruta reportada en la casa cebo (bypass de _casa): {valor}")
            for ruta in tocadas:
                self.assertFalse(ruta.startswith(casa_ajena + os.sep),
                                 f"escritura en la casa cebo (bypass de _casa): {ruta}")
                self.assertFalse(ruta == cuenta_simulada or ruta.startswith(cuenta_simulada + os.sep),
                                 f"escritura en la cuenta simulada: {ruta}")
                self.assertTrue(ruta == self.base or ruta.startswith(self.base + os.sep),
                                 f"escritura fuera del sandbox: {ruta}")
        self.assertEqual(os.path.isdir(config_cuenta), existia_antes)


class TestVolumenAusente(_Casa):
    """La ausencia temporal no sustituye la configuración y vence solo con tiempo monotónico."""

    ruta = "/Volumes/DiscoExterno/AI/generaciones/usuario-prueba"
    agente = "ai.brida-prueba.volumen"

    def _config(self, *, adicional=True):
        return {"troncal": {"ruta": "/" if adicional else "/Volumes/DiscoExterno",
                "uuid": "volumen-principal", "nombre": "Principal" if adicional else "DiscoExterno"},
                "adicionales": [{"volumen": {"ruta": "/Volumes/DiscoExterno", "uuid": "volumen-adicional",
                "nombre": "DiscoExterno"}}] if adicional else []}

    def _preparar(self, ruta=None):
        ruta = ruta or self.ruta
        self.escribir({"_config": {"ref_audio_carpeta": ruta}}, {}, {self.agente: [ruta]})
        return (self.catalogo, self.entornos, self.rutas_env, os.path.join(self.launchagents, f"{self.agente}.plist"))

    def _hashes(self, rutas):
        return {p: hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in rutas}

    @contextlib.contextmanager
    def _con_montajes(self, config, tabla=None):
        tabla = tabla or [{"punto": "/", "tipo": "apfs", "origen": "/dev/root"}]
        with mock.patch.object(ac, "montajes", return_value=tabla), \
                mock.patch.object(ac, "cargar", return_value=config), \
                mock.patch.object(rr, "_AGENTES_GESTIONADOS", ("ai.brida-prueba.",)):
            ac._CACHE_IDENTIDAD.clear()
            try:
                yield
            finally:
                ac._CACHE_IDENTIDAD.clear()

    def test_ni_troncal_ni_adicional_desconectados_se_reescriben(self):
        for adicional in (False, True):
            with self.subTest(adicional=adicional):
                protegidos = self._preparar()
                config = self._config(adicional=adicional)
                with self._con_montajes(config):
                    diagnostico = rr.diagnosticar(**{**self.kw(), "config_almacenamiento": config})
                    antes = self._hashes(protegidos)
                    salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                           "automatico": True,
                                           "volumenes_vencidos": ["/Volumes/DiscoExterno"]})
                    despues = self._hashes(protegidos)
                    est = {"avisos": {}}
                    with mock.patch.object(rr, "diagnosticar", return_value=diagnostico), \
                            mock.patch.object(rr, "_lanzar_reparacion") as lanzar:
                        inicio = rr.vigilar_rutas(est, True, ahora=1000, monotono=10)
                self.assertEqual(salida["estado"], "ok")
                self.assertEqual(salida["reparado"], [])
                self.assertEqual(antes, despues)
                self.assertFalse(inicio)
                lanzar.assert_not_called()
                aviso = est["avisos"][rr.CLAVE_AVISO]["texto"]
                self.assertIn("DiscoExterno", aviso)
                self.assertIn("no se pierde nada de lo pendiente", aviso)
        identidad = {"confianza": ac.DESCONECTADO, "punto": "/Volumes/DiscoExterno", "volumen": "DiscoExterno", "declarado": False}
        with mock.patch.object(ac, "identidad_raiz", side_effect=[identidad, {"confianza": ac.LOCAL}]) as leer:
            fila = rr._diagnostico_rutas([{"origen": "catalogo", "campo": "ruta", "ruta": self.ruta}],
                                          {"runtimes": self.runtimes})[0]
        self.assertEqual((fila["categoria"], fila["confianza_volumen"], leer.call_count),
                         (rr.MUERTA_VOLUMEN, ac.DESCONECTADO, 1))

    def test_la_ausencia_usa_monotono_y_se_restablece_al_reaparecer(self):
        punto = "/Volumes/DiscoExterno"
        protegidos = self._preparar()
        config = {}
        with self._con_montajes(config):
            diagnostico = rr.diagnosticar(**{**self.kw(), "config_almacenamiento": config})
            muerta = next(m for m in diagnostico["muertas"]
                          if m["punto_volumen"] == punto and not m["volumen_configurado"])
            antes = self._hashes(protegidos)
        lanzamientos = []
        est = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value=diagnostico), \
                mock.patch.object(rr, "_lanzar_reparacion",
                                  side_effect=lambda **kw: lanzamientos.append(kw) or True):
            self.assertFalse(rr.vigilar_rutas(est, True, ahora=1000, monotono=10))
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], 1000)
            self.assertFalse(rr.vigilar_rutas(est, True, ahora=1000 + 365 * 86400,
                                               monotono=11))
            self.assertEqual(antes, self._hashes(protegidos))
            reloj = 11.0
            for _ in range(7 * 24 * 6 - 1):
                reloj += 600
                self.assertFalse(rr.vigilar_rutas(est, True, ahora=1000 + 365 * 86400, monotono=reloj))
            reloj += 599
            self.assertTrue(rr.vigilar_rutas(est, True, ahora=1000 + 365 * 86400, monotono=reloj))
        self.assertEqual(lanzamientos, [{"lanzar": None, "ahora": 1000 + 365 * 86400,
                                         "volumenes_vencidos": {punto}}])
        est = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", side_effect=[{"muertas": [muerta]},
                                  {"muertas": []}, {"muertas": [muerta]}]), \
                mock.patch.object(rr, "_lanzar_reparacion", return_value=False) as lanzar:
            rr.vigilar_rutas(est, True, ahora=2000, monotono=100)
            rr.vigilar_rutas(est, False, ahora=2001, monotono=101)
            rr.vigilar_rutas(est, True, ahora=2002, monotono=100 + rr.PLAZO_VOLUMEN_AUSENTE_S)
        lanzar.assert_not_called()

    def test_colgado_no_inicia_plazo_ni_escribe_configuracion(self):
        rutas_protegidas = self._preparar()
        config = {}
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/root"},
                 {"punto": "/Volumes/DiscoExterno", "tipo": "smbfs", "origen": "//servidor/recurso"}]
        est = {"avisos": {}}
        with self._con_montajes(config, tabla), \
                mock.patch.object(ac, "real_de_la_ruta", return_value=(ac.INACCESIBLE, None)):
            diagnostico = rr.diagnosticar(**{**self.kw(), "config_almacenamiento": config})
            self.assertTrue(diagnostico["muertas"])
            self.assertTrue(all(e["categoria"] == rr.VOLUMEN_COLGADO for e in diagnostico["muertas"]))
            antes = self._hashes(rutas_protegidas)
            with mock.patch.object(rr, "diagnosticar", return_value=diagnostico), \
                    mock.patch.object(rr, "_lanzar_reparacion") as lanzar:
                rr.vigilar_rutas(est, True, ahora=1000, monotono=10)
                rr.vigilar_rutas(est, True, ahora=1000 + rr.PLAZO_VOLUMEN_AUSENTE_S,
                                 monotono=10 + rr.PLAZO_VOLUMEN_AUSENTE_S)
                salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                       "automatico": True})
            despues = self._hashes(rutas_protegidas)
        self.assertEqual((lanzar.call_count, est.get(rr._CLAVE_AUSENCIAS)), (0, {}))
        self.assertTrue(all(x in est["avisos"][rr.CLAVE_AVISO]["texto"]
                            for x in ("DiscoExterno", "no responde", "no se pierde nada de lo pendiente")))
        self.assertEqual(antes, despues)
        self.assertEqual(salida["reparado"], [])

    def test_aplicar_manual_actua_ya_y_se_revierte_desde_respaldo(self):
        self._preparar()
        config = {}
        with self._con_montajes(config):
            with open(self.catalogo, "rb") as archivo:
                original = archivo.read()
            salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config})
        self.assertTrue(any(r["de"] == self.ruta and r["a"] != self.ruta for r in salida["reparado"]))
        reparada = Path(self.catalogo).read_bytes()
        self.assertNotEqual(reparada, original)
        respaldo = os.path.join(self.base, "estado", "respaldos-reparar-rutas",
                                 os.path.basename(self.catalogo) + ".antes-reparar-rutas")
        self.assertTrue(os.path.isfile(respaldo))
        shutil.copy2(respaldo, self.catalogo)
        self.assertEqual(Path(self.catalogo).read_bytes(), original)

    def test_runtime_local_se_instala_y_dato_externo_no_cambia(self):
        runtime = os.path.join(self.runtimes, "mlx-audio", "1.0", ".venv", "bin", "python")
        os.makedirs(os.path.join(self.runtimes, "mlx-audio"), exist_ok=True)
        self.escribir({"tts": {"motor": "mlx-audio", "binario": runtime},
                       "_config": {"ref_audio_carpeta": self.ruta}}, {}, {self.agente: [self.ruta]})
        config = {}
        with self._con_montajes(config):
            with open(self.catalogo, "rb") as archivo:
                antes = archivo.read()
            salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                   "automatico": True})
            with open(self.catalogo, "rb") as archivo:
                despues = archivo.read()
        self.assertEqual(salida["estado"], "ok")
        self.assertTrue(self.instalados)
        self.assertEqual(antes, despues)
        self.assertIn("/Volumes/DiscoExterno", despues.decode("utf-8"))

    def test_runtime_externo_local_sin_configurar_espera_el_plazo(self):
        runtime = "/Volumes/DiscoExterno/AI/runtimes/mlx-audio/1.0/.venv/bin/python"
        datos = "/Volumes/DiscoExterno/AI/generaciones/usuario-prueba"
        protegidos = self._preparar(datos)
        self.escribir({"tts": {"motor": "mlx-audio", "binario": runtime},
                       "_config": {"ref_audio_carpeta": datos}}, {}, {self.agente: [datos]})
        config = {}
        plazo_esperado = 7 * 24 * 60 * 60

        def instalar_local(ident, version):
            self.instalados.append((ident, version))
            carpeta_version = os.path.join(self.carpeita(ident), version)
            os.makedirs(carpeta_version, exist_ok=True)
            Path(carpeta_version, "contenido-verificado").write_text("runtime instalado", encoding="utf-8")
            return {"estado": "completado", "runtime": ident}

        with self._con_montajes(config):
            antes = self._hashes(protegidos)
            salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                   "automatico": True})
            despues = self._hashes(protegidos)
            diagnostico = rr.diagnosticar(**{**self.kw(), "config_almacenamiento": config})
            self.assertTrue(any(e.get("ruta") == runtime and e.get("es_runtime")
                                for e in diagnostico["muertas"]))
            est = {"avisos": {}}
            reparaciones = []

            def lanzar_y_reparar(*, volumenes_vencidos, **_kw):
                reparaciones.append(set(volumenes_vencidos))
                reparada = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                         "instalador": instalar_local, "automatico": True,
                                         "volumenes_vencidos": volumenes_vencidos})
                return reparada["estado"] == "ok" and bool(reparada["reparado"])

            with mock.patch.object(rr, "diagnosticar", return_value=diagnostico), \
                    mock.patch.object(rr, "_lanzar_reparacion", side_effect=lanzar_y_reparar) as lanzar:
                ahora, monotono = 1000, 10
                self.assertFalse(rr.vigilar_rutas(est, True, ahora=ahora, monotono=monotono))
                for _ in range((plazo_esperado // 600) - 1):
                    ahora += 600
                    monotono += 600
                    self.assertFalse(rr.vigilar_rutas(est, True, ahora=ahora, monotono=monotono))
                self.assertEqual(est[rr._CLAVE_AUSENCIAS]["/Volumes/DiscoExterno"]["duracion_s"],
                                 plazo_esperado - 600)
                lanzar.assert_not_called()
                antes_del_vencimiento = self._hashes(protegidos)
                self.assertEqual(antes_del_vencimiento, despues)
                ahora += 600
                monotono += 600
                self.assertTrue(rr.vigilar_rutas(est, True, ahora=ahora, monotono=monotono))
                lanzar.assert_called_once()
                self.assertEqual(reparaciones, [{"/Volumes/DiscoExterno"}])
                self.assertTrue(self.instalados)
                self.assertTrue(rr._runtime_instalado("mlx-audio", "1.0"))
                self.assertTrue(os.path.isfile(os.path.join(self.carpeita("mlx-audio"), "1.0",
                                                            "contenido-verificado")))
                with open(self.catalogo, encoding="utf-8") as fh:
                    catalogo_reparado = fh.read()
                self.assertNotIn("/Volumes/DiscoExterno/AI/runtimes", catalogo_reparado)
                self.assertNotEqual(self._hashes(protegidos), antes_del_vencimiento)
        self.assertEqual((salida["reparado"], antes, despues), ([], antes, antes))

    def test_runtime_en_red_se_reinstala_y_datos_del_volumen_no_cambian(self):
        runtime = "/Volumes/DiscoExterno/AI/runtimes/mlx-audio/1.0/.venv/bin/python"
        datos = os.path.join(self.base, "volumen-externo", "AI", "generaciones", "usuario-prueba")
        os.makedirs(datos, exist_ok=True)
        archivo_dato = os.path.join(datos, "contenido.bin")
        Path(archivo_dato).write_bytes(b"dato del volumen simulado")
        tabla_colgada = [{"punto": "/", "tipo": "apfs", "origen": "/dev/root"},
                         {"punto": "/Volumes/DiscoExterno", "tipo": "smbfs",
                          "origen": "//servidor/recurso"}]
        for confianza, configurado in ((ac.DESCONECTADO, False), (ac.DESCONECTADO, True),
                                       (ac.COLGADO, False), (ac.COLGADO, True)):
            with self.subTest(confianza=confianza, configurado=configurado):
                carpeta_local = self.carpeita("mlx-audio")
                self.assertTrue(carpeta_local.startswith(self.base + os.sep))
                if os.path.isdir(carpeta_local):
                    shutil.rmtree(carpeta_local)
                self.instalados.clear()
                self._preparar(datos)
                self.escribir({"_config": {"ref_audio_carpeta": datos}},
                              {"pines_mantenedor": {runtime: [["==1.0", "mlx-audio"]]}},
                              {self.agente: [datos]})
                config = self._config() if configurado else {}

                def instalar_local(ident, version):
                    self.instalados.append((ident, version))
                    carpeta_version = os.path.join(self.carpeita(ident), version)
                    os.makedirs(carpeta_version, exist_ok=True)
                    Path(carpeta_version, "contenido-verificado").write_text("runtime instalado", encoding="utf-8")
                    return {"estado": "completado", "runtime": ident}

                real_identidad = ac.identidad_raiz

                def identidad(ruta, **kw):
                    if ruta == runtime or ruta == datos:
                        return {"confianza": confianza, "punto": "/Volumes/DiscoExterno",
                                "volumen": "DiscoExterno", "tipo": "red", "declarado": configurado,
                                "motivo": None}
                    return real_identidad(ruta, **kw)

                tabla = tabla_colgada if confianza == ac.COLGADO else [
                    {"punto": "/", "tipo": "apfs", "origen": "/dev/root"}]
                with self._con_montajes(config, tabla), \
                        mock.patch.object(ac, "identidad_raiz", side_effect=identidad):
                    protegidos_datos = (self.catalogo,
                                        os.path.join(self.launchagents, f"{self.agente}.plist"))
                    antes = self._hashes(protegidos_datos)
                    dato_antes = hashlib.sha256(Path(archivo_dato).read_bytes()).hexdigest()
                    salida = rr.aplicar(**{**self.aplicar_kw(), "config_almacenamiento": config,
                                           "automatico": True, "instalador": instalar_local})
                    despues = self._hashes(protegidos_datos)
                    dato_despues = hashlib.sha256(Path(archivo_dato).read_bytes()).hexdigest()
                self.assertEqual(salida["estado"], "ok")
                self.assertTrue(self.instalados)
                self.assertTrue(rr._runtime_instalado("mlx-audio", "1.0"))
                self.assertTrue(os.path.isfile(os.path.join(carpeta_local, "1.0", "contenido-verificado")))
                self.assertTrue(any(r["de"] == runtime and r["a"] == os.path.join(
                    carpeta_local, "1.0", ".venv", "bin", "python") for r in salida["reparado"]))
                self.assertEqual(antes, despues)
                self.assertEqual(dato_antes, dato_despues)
                self.assertTrue(all(r["categoria"] == rr.RUNTIME_EN_RED
                                    for r in salida["rutas"] if r["ruta"] == runtime))

    def test_dos_reinicios_conservan_tiempo_observado_y_vencen_al_plazo(self):
        punto = "/Volumes/DiscoExterno"
        muerta = {"categoria": rr.MUERTA_VOLUMEN, "punto_volumen": punto,
                  "volumen_configurado": False, "confianza_volumen": ac.DESCONECTADO,
                  "volumen": "DiscoExterno", "es_runtime": False}
        est = {"avisos": {}}
        lanzamientos = []
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": [muerta]}), \
                mock.patch.object(rr, "_lanzar_reparacion",
                                  side_effect=lambda **kw: lanzamientos.append(kw) or True):
            reloj = 1000.0
            pared = 1000.0
            rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)
            for _ in range(3 * 24 * 6):
                reloj += 600
                pared += 600
                rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)
            estado = est[rr._CLAVE_AUSENCIAS][punto]
            self.assertEqual(estado["duracion_s"], 3 * 86400)
            primero = estado["primera_ausencia"]

            reloj = 20.0  # primer reinicio: el reloj monótono vuelve a empezar
            pared += 365 * 86400
            rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 3 * 86400)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], primero)
            for _ in range(3 * 24 * 6):
                reloj += 600
                pared += 600
                rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)

            reloj = 5.0  # segundo reinicio; la pared no altera la duración
            pared += 365 * 86400
            rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 6 * 86400)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], primero)
            for _ in range(24 * 6 - 1):
                reloj += 600
                pared += 600
                rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj)
            self.assertEqual(lanzamientos, [])
            reloj += 600
            pared += 600
            self.assertTrue(rr.vigilar_rutas(est, True, ahora=pared, monotono=reloj))
        self.assertEqual(len(lanzamientos), 1)

    def test_hueco_largo_no_suma_y_estado_danado_empieza_de_cero(self):
        punto = "/Volumes/DiscoExterno"
        muerta = {"categoria": rr.MUERTA_VOLUMEN, "punto_volumen": punto,
                  "volumen_configurado": False, "confianza_volumen": ac.DESCONECTADO,
                  "volumen": "DiscoExterno", "es_runtime": False}
        est = {"avisos": {}}
        with mock.patch.object(rr, "diagnosticar", return_value={"muertas": [muerta]}), \
                mock.patch.object(rr, "_lanzar_reparacion") as lanzar:
            rr.vigilar_rutas(est, True, ahora=1000, monotono=10)
            rr.vigilar_rutas(est, True, ahora=1000 + 365 * 86400,
                             monotono=10 + 3 * 86400)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 0)
            self.assertFalse(lanzar.called)
            rr.vigilar_rutas(est, True, ahora=2000, monotono=10 + 3 * 86400 + 60)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 60)
            monotono_actual = 10 + 3 * 86400 + 60
            est[rr._CLAVE_AUSENCIAS][punto] = {
                "version": rr._VERSION_AUSENCIAS, "primera_ausencia": 2500,
                "ultima_monotona": monotono_actual - 60,
                "duracion_s": rr.PLAZO_VOLUMEN_AUSENTE_S - 60}
            rr.vigilar_rutas(est, True, ahora=3500, monotono=monotono_actual)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], rr.PLAZO_VOLUMEN_AUSENTE_S)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], 2500)
            lanzar.assert_called_once()
            lanzar.reset_mock()
            # La forma antigua sin versión vigente se considera dañada y vuelve a empezar de cero.
            est[rr._CLAVE_AUSENCIAS][punto] = {
                "primera_ausencia": 2500, "primera_monotona": 10,
                "ultima_monotona": monotono_actual, "duracion_s": rr.PLAZO_VOLUMEN_AUSENTE_S - 60}
            rr.vigilar_rutas(est, True, ahora=3600, monotono=monotono_actual + 60)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 0)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], 3600)
            est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"] = "corrupto"
            rr.vigilar_rutas(est, True, ahora=4000, monotono=monotono_actual + 120)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["duracion_s"], 0)
            self.assertEqual(est[rr._CLAVE_AUSENCIAS][punto]["primera_ausencia"], 4000)

if __name__ == "__main__":
    unittest.main()
