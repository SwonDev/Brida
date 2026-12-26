"""El destino REAL de los runtimes decide siempre, no la clase del motor.

Los motores solo en discos internos o externos de este Mac, nunca en red; en el volumen de datos van los datos. Con
DatosPrueba por SMB (troncal de red) `RUNTIMES_DEDICADOS` es `~/AI/runtimes`, así que las guardas que preguntaban
`en_nvme()` o `nvme_montado()` a secas rechazaban motores que sí se podían instalar y arrancar.

La decisión vive en UNA función (`motores.destino_instalable`, con `destino_runtime_disponible` por motor). Esta
prueba cubre las guardas que quedaban fuera de `motores.py`, y los cuatro casos obligatorios.
"""
from __future__ import annotations

import contextlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import (almacenamiento_config as ac, autopiloto, instalar_motor, lanzador_rapid_mlx, migracion,
                            motores, rutas)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

DEDICADO = "un-motor-dedicado"
RED = "red:smbfs://192.0.2.10/DatosPrueba"
ENTRADA = {"nombre": "Motor dedicado de prueba", "gestion": "registro", "clase": "runtime_dedicado",
           "binario": ".venv/bin/python", "origen": {"tipo": "pypi", "paquete": "prueba-dedicado"}}
GIB = 1024 ** 3


def _statfs(tipo: str, punto: str, origen: str):
    datos = ac._StatFS()
    datos.f_fstypename = tipo.encode("ascii")
    datos.f_mntonname = os.fsencode(punto)
    datos.f_mntfromname = os.fsencode(origen)
    return datos


class _RedSimulada:
    """Montaje de red simulado (tabla del núcleo doblada): ninguna prueba abre 192.0.2.10 por la red real.

    `tipo` fija el sistema de archivos de red y con él la forma del origen y el puerto de la sonda: `smbfs`
    (`//usuario@host/recurso`, puerto 445) o `nfs` (`host:/recurso`, puerto 2049).
    """

    def montaje_de_red(self, *, responde: bool = True, tipo: str = "smbfs"):
        """`(montaje, raiz)` con el montaje de red simulado sobre una carpeta del sandbox."""
        origen = "//u@192.0.2.10/DatosPrueba" if tipo == "smbfs" else "192.0.2.10:/DatosPrueba"
        identidad = RED if tipo == "smbfs" else f"red:{tipo}://192.0.2.10/DatosPrueba"
        self.sondeos: list[tuple[str, int]] = []
        self.base_red = Path(tempfile.mkdtemp(prefix="rm-fix-red-", dir=os.environ["GESTOR_PRUEBA"])).resolve()
        self.addCleanup(lambda: shutil.rmtree(self.base_red, ignore_errors=True))
        self.montaje = self.base_red / "DatosPrueba"
        self.raiz_red = self.montaje / "AI"
        self.raiz_red.mkdir(parents=True, exist_ok=True)
        tabla = [
            {"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
            {"punto": str(self.montaje), "tipo": tipo, "origen": origen},
        ]
        from pathlib import Path as _P
        is_mount_real = _P.is_mount

        def _responde(host, puerto, plazo=1.0):
            self.sondeos.append((host, puerto))
            return responde

        parches = (
            mock.patch.object(ac, "montajes", return_value=tabla),
            mock.patch.object(ac, "_GETFSSTAT", object()),
            mock.patch.object(_P, "is_mount",
                              new=lambda p: str(p) == str(self.montaje) or is_mount_real(p)),
            mock.patch.object(ac, "_leer_statfs",
                              return_value=_statfs(tipo, str(self.montaje), origen)),
            mock.patch.object(ac, "_uuid_del_volumen", return_value=identidad),
            mock.patch.object(ac, "verificar_token_red", return_value=None),
            mock.patch.object(ac, "_responde", _responde),
            mock.patch.object(ac, "cargar", return_value={
                "version": 1, "protegerDiscoInterno": False, "adicionales": [],
                "troncal": {"nombre": "DatosPrueba", "ruta": str(self.montaje), "uuid": identidad}}),
        )
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        return self.montaje, self.raiz_red


class _Base(_RedSimulada, unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        ac._vaciar_cache()
        ac._CACHE_SONDEO.clear()
        ac._CACHE_MONTAJES[:] = [None, None]
        self.addCleanup(ac._vaciar_cache)
        self.addCleanup(ac._CACHE_SONDEO.clear)
        self.addCleanup(lambda: ac._CACHE_MONTAJES.__setitem__(slice(None), [None, None]))
        self.dir = tempfile.mkdtemp(prefix="rm-fix-guardas-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.mac = os.path.join(self.dir, "mac", "runtimes")
        self.volumen = os.path.join(self.dir, "volumen")
        self.en_volumen = os.path.join(self.volumen, "runtimes")
        os.makedirs(self.mac)
        os.makedirs(self.en_volumen)
        self.entrada = dict(ENTRADA)

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def _entorno(self, dedicados: str, *, montado: bool):
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(rutas, "RUNTIMES_DEDICADOS", dedicados)
        self.parchear(rutas, "NVME", os.path.join(self.volumen, "AI"))
        self.parchear(motores, "nvme_montado", lambda: montado)


class DestinoGuardasFueraDeMotoresTests(_Base):
    """Autopiloto, Rapid-MLX, adaptadores y temporales del humo preguntan por el destino real."""

    def test_destino_instalable_es_la_unica_decision(self):
        """`destino_runtime_disponible` y `destino_instalable` comparten veredicto para la misma carpeta."""
        self._entorno(self.mac, montado=False)
        carpeta = motores.carpeta(DEDICADO)
        self.assertEqual(motores.destino_runtime_disponible(DEDICADO), motores.destino_instalable(carpeta))

    def test_autopiloto_preparar_con_el_volumen_caido_y_el_motor_en_el_mac(self):
        """Antes `plan` bloqueaba CUALQUIER objetivo si el volumen no estaba montado (autopiloto.py:375)."""
        self._entorno(self.mac, montado=False)
        prop = {"estado": "preparado", "motor": DEDICADO, "version": "1.0.0", "commit_esperado": None,
                "sha256_esperado": "a" * 64, "artefacto": "x.whl", "bytes_artefacto": 0,
                "destino": {"ruta": os.path.join(self.mac, DEDICADO)}, "dependencias": {}}
        medidas = []

        def disco(ruta):
            medidas.append(ruta)
            return type("U", (), {"free": 900 * GIB})()

        with mock.patch("shutil.disk_usage", disco):
            p = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "runtime_dedicado", "id": DEDICADO}},
                                b9=lambda ident: dict(prop))
        self.assertEqual([b["codigo"] for b in p["bloqueos"]], [], p)
        volumen = next(x for x in p["precondiciones"] if x["codigo"] == "volumen")
        self.assertTrue(volumen["cumple"], volumen)
        # El espacio se mide en el disco del destino, no en el volumen (que no está montado).
        self.assertEqual(medidas, [self.mac])

    def test_autopiloto_preparar_sigue_bloqueando_si_el_destino_esta_en_el_volumen(self):
        """El caso negativo se conserva: destino dentro del volumen y sin volumen → bloqueado."""
        self._entorno(self.en_volumen, montado=False)
        prop = {"estado": "preparado", "motor": DEDICADO, "version": "1.0.0", "commit_esperado": None,
                "sha256_esperado": "a" * 64, "artefacto": "x.whl", "bytes_artefacto": 0,
                "destino": {"ruta": os.path.join(self.en_volumen, DEDICADO)}, "dependencias": {}}
        with mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * GIB})()):
            p = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "runtime_dedicado", "id": DEDICADO}},
                                b9=lambda ident: dict(prop))
        self.assertIn("volumen_no_montado", [b["codigo"] for b in p["bloqueos"]], p)

    def test_autopiloto_diagnostico_no_bloquea_un_motor_del_mac(self):
        """`_diag_motor` (autopiloto.py:460) usaba `en_nvme and not nvme_montado`: falso bloqueo con troncal de red."""
        self._entorno(self.mac, montado=False)
        carpeta = os.path.join(self.mac, DEDICADO)
        ejecutable = os.path.join(carpeta, "1.0.0", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable))
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.symlink("1.0.0", os.path.join(carpeta, "actual"))
        ev: list = []
        estado, causa, _ = autopiloto._diag_motor(DEDICADO, ev)
        self.assertNotEqual((estado, (causa or {}).get("codigo")), ("bloqueado", "volumen_no_montado"), causa)

    def test_rapid_mlx_arranca_su_sesion_junto_al_runtime_del_mac(self):
        """`raiz_sesion` (lanzador_rapid_mlx.py:59) exigía el volumen; la sesión va con el runtime."""
        self._entorno(self.mac, montado=False)
        self.assertEqual(lanzador_rapid_mlx.raiz_sesion(),
                         os.path.join(self.mac, lanzador_rapid_mlx.MOTOR, "sesion"))

    def test_rapid_mlx_falla_cerrado_si_el_destino_esta_en_el_volumen_caido(self):
        self._entorno(self.en_volumen, montado=False)
        with self.assertRaises(rutas.SinNvme):
            lanzador_rapid_mlx.raiz_sesion()

    def test_entorno_del_adaptador_de_ollama_ya_no_exige_comprobar_el_volumen_a_mano(self):
        """El adaptador pregunta por SU destino (HOME/temporales junto al runtime), no por el volumen."""
        with mock.patch.object(ac, "identidad_raiz",
                               lambda ruta, **k: {"tipo": "local", "confianza": ac.LOCAL, "punto": "/",
                                                  "volumen": None, "declarado": False, "motivo": None}), \
                mock.patch.object(rutas, "exigir_nvme", side_effect=AssertionError("no debe exigir el volumen")):
            self.assertTrue(motores.destino_instalable(os.path.join(self.mac, "ollama-run")))

    def test_temporal_del_humo_no_depende_del_volumen_con_prueba_aislada(self):
        """`humo_motores._temporal` (humo_motores.py:117) usaba `NVME`; en el sandbox usa su propia carpeta."""
        from gestor_modelos import humo_motores
        temporal = humo_motores._temporal()
        self.addCleanup(shutil.rmtree, temporal, True)
        self.assertTrue(os.path.commonpath((os.path.realpath(temporal), os.path.realpath(rutas.PRUEBA)))
                        == os.path.realpath(rutas.PRUEBA))


class PlanMixtoDelAutopilotoTests(_Base):
    """El plan comprueba el destino de CADA elemento y mide el espacio por disco."""

    def _propuesta_motor(self) -> dict:
        return {"estado": "preparado", "motor": DEDICADO, "version": "1.0.0", "commit_esperado": None,
                "sha256_esperado": "a" * 64, "artefacto": "x.whl", "bytes_artefacto": 0,
                "destino": {"ruta": os.path.join(self.mac, DEDICADO)}, "dependencias": {}}

    def _b2(self, destino_pesos: str):
        def b2(entrada):
            return {"estado": "listo", "referencia": {"hf": {"repo": entrada["repo"], "revision": "a" * 40}},
                    "archivos": [{"ruta": "pesos.safetensors", "sha256": "b" * 64, "bytes": 50 * GIB,
                                  "principal": True}],
                    "destino": {"ruta": destino_pesos, "bytes_necesarios": 50 * GIB},
                    "motor": {"id": DEDICADO}, "plan_id": "p", "huella": "h"}
        return b2

    def _plan(self):
        return autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "modelo", "id": "hf:org/repo"}},
                               b2=self._b2(os.path.join(self.volumen, "AI", "huggingface", "hub")),
                               b9=lambda ident: self._propuesta_motor())

    def test_con_el_volumen_caido_y_pesos_pendientes_el_plan_queda_bloqueado(self):
        """Antes decía «listo» porque solo miraba los destinos de motor/entorno."""
        self._entorno(self.mac, montado=False)
        with mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * GIB})()):
            p = self._plan()
        self.assertEqual(p["estado"], "bloqueado", p["precondiciones"])
        self.assertIn("volumen_no_montado", [b["codigo"] for b in p["bloqueos"]], p["bloqueos"])
        volumen = next(x for x in p["precondiciones"] if x["codigo"] == "volumen")
        self.assertFalse(volumen["cumple"], volumen)

    def test_con_el_volumen_montado_el_espacio_se_mide_en_cada_disco(self):
        self._entorno(self.mac, montado=True)
        os.makedirs(os.path.join(self.volumen, "AI"), exist_ok=True)
        medidos = []

        def disco(ruta):
            medidos.append(ruta)
            free = 20 * GIB if os.path.normpath(ruta) == os.path.normpath(os.path.join(self.volumen, "AI")) \
                else 900 * GIB
            return type("U", (), {"free": free})()

        with mock.patch("shutil.disk_usage", disco):
            p = self._plan()
        # Se midieron los dos discos: el del runtime (el Mac) y el de los pesos (el volumen).
        self.assertIn(os.path.normpath(self.mac), [os.path.normpath(m) for m in medidos], medidos)
        self.assertIn(os.path.normpath(os.path.join(self.volumen, "AI")),
                      [os.path.normpath(m) for m in medidos], medidos)
        self.assertEqual(p["estado"], "bloqueado", p["precondiciones"])
        # El bloqueo es el del volumen (20 GiB < 50 GiB de pesos + 10 % + 20 GiB de reserva), no el del Mac.
        espacio = next(x for x in p["precondiciones"] if x["codigo"] == "espacio")
        self.assertFalse(espacio["cumple"], espacio)
        self.assertIn(os.path.join(self.volumen, "AI"), espacio["detalle"], espacio["detalle"])

    def test_con_el_volumen_montado_y_espacio_suficiente_el_plan_sale_listo(self):
        self._entorno(self.mac, montado=True)
        os.makedirs(os.path.join(self.volumen, "AI"), exist_ok=True)
        with mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * GIB})()):
            p = self._plan()
        self.assertEqual([b["codigo"] for b in p["bloqueos"]], [], p)
        self.assertTrue(all(x["cumple"] for x in p["precondiciones"]), p["precondiciones"])


class ClasificacionDeLaMigracionTests(_Base):
    """La migración informa del destino real, no de la clase del motor (migracion.py:265 y 733)."""

    def test_estado_ubicaciones_por_destino_real(self):
        self.parchear(rutas, "RUNTIMES", self.mac)
        self.parchear(rutas, "RUNTIMES_DEDICADOS", self.mac)
        self.parchear(motores, "en_nvme", lambda ident: True)   # la clase decía «nvme»; la ubicación real manda
        with mock.patch.object(migracion, "motores_de", lambda: [DEDICADO]), \
                parches_motores.parchear(motores, "ubicaciones", lambda: {}):
            # Con RUNTIMES_DEDICADOS en el Mac, el destino real es ~/AI/runtimes: no hay nada que migrar.
            self.assertEqual(migracion.estado_ubicaciones(), {DEDICADO: "nvme"})
        self.parchear(rutas, "RUNTIMES_DEDICADOS", self.en_volumen)
        with mock.patch.object(migracion, "motores_de", lambda: [DEDICADO]), \
                parches_motores.parchear(motores, "ubicaciones", lambda: {}):
            self.assertEqual(migracion.estado_ubicaciones(), {DEDICADO: "mac"})

    def test_migracion_completada_sin_troncal_de_red_se_informa_como_nvme(self):
        """Con `RUNTIMES` y `RUNTIMES_DEDICADOS` distintos, el motor ya migrado salía «mac» para siempre."""
        self.parchear(rutas, "RUNTIMES", self.mac)
        self.parchear(rutas, "RUNTIMES_DEDICADOS", self.en_volumen)
        anotadas = {DEDICADO: {"ubicacion": "nvme", "desde": "2026-12-08", "job_id": "j"}}
        with mock.patch.object(migracion, "motores_de", lambda: [DEDICADO]), \
                parches_motores.parchear(motores, "ubicaciones", lambda: anotadas):
            self.assertEqual(migracion.estado_ubicaciones(), {DEDICADO: "nvme"})
            elementos, bloqueos, avisos = migracion._elementos()
        self.assertEqual((elementos, bloqueos), ([], []), (elementos, bloqueos))
        self.assertEqual(len(avisos), 1, avisos)

    def test_migracion_no_avisa_de_faltante_cuando_origen_y_destino_coinciden(self):
        """Con troncal de red `origen()` y `destino()` son la misma carpeta: no hay migración pendiente."""
        self.parchear(rutas, "RUNTIMES", self.mac)
        self.parchear(rutas, "RUNTIMES_DEDICADOS", self.mac)
        with mock.patch.object(migracion, "motores_de", lambda: [DEDICADO]):
            elementos, bloqueos, avisos = migracion._elementos()
        self.assertEqual((elementos, bloqueos), ([], []), (elementos, bloqueos))
        self.assertEqual(len(avisos), 1, avisos)


class RutasDeLosAdaptadoresTests(unittest.TestCase):
    """El estado de oMLX y el daemon de Ollama van con su runtime; los pesos de Ollama son datos.

    En una prueba aislada `_p()` manda todo al sandbox (`GESTOR_PRUEBA`), así que la prueba evalúa la misma
    expresión con la raíz de pruebas desactivada, que es la forma real: con troncal de red la base es
    `RUNTIMES_DEDICADOS` y los pesos siguen en el volumen.
    """

    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)

    def _fuera_de_prueba(self, real: str, prueba: str) -> str:
        """`rutas._p(real, prueba)` como fuera de una prueba aislada: devuelve `real`."""
        with mock.patch.object(rutas, "PRUEBA", ""):
            return rutas._p(real, prueba)

    def test_omlx_root_va_con_el_runtime_y_no_con_el_volumen(self):
        raiz = self._fuera_de_prueba(os.path.join(rutas.RUNTIMES_DEDICADOS, "omlx-run"), "omlx")
        self.assertTrue(raiz.startswith(rutas.RUNTIMES_DEDICADOS + os.sep), raiz)

    def test_ollama_home_va_con_el_runtime_y_los_modelos_con_los_datos(self):
        raiz = self._fuera_de_prueba(os.path.join(rutas.RUNTIMES_DEDICADOS, "ollama-run"), "ollama")
        self.assertTrue(raiz.startswith(rutas.RUNTIMES_DEDICADOS + os.sep), raiz)
        self.assertEqual(rutas.OLLAMA_HOME, os.path.join(rutas.OLLAMA_ROOT, "home"))
        self.assertEqual(rutas.OLLAMA_TMP, os.path.join(rutas.OLLAMA_ROOT, "tmp"))
        datos = self._fuera_de_prueba(os.path.join(rutas.NVME, "ollama", "models"), "ollama/pesos")
        self.assertTrue(datos.startswith(rutas.NVME + os.sep), datos)
        # El humo de Ollama conserva su carpeta de datos (no se cambian esas guardas).
        humo = self._fuera_de_prueba(os.path.join(rutas.NVME, "ollama", "smoke"), "ollama/smoke")
        self.assertTrue(humo.startswith(rutas.NVME + os.sep), humo)

    def test_el_tope_de_la_cache_kv_de_omlx_es_20_gb_y_configurable(self):
        """20 GB por defecto, no 50, y configurable."""
        self.assertEqual(rutas.OMLX_CACHE_MAX_PREDETERMINADO, "20GB")
        self.assertTrue(rutas.OMLX_CACHE_MAX)
        self.assertNotEqual(rutas.OMLX_CACHE_MAX, "50GB")

    def test_el_inventario_de_limpieza_declara_la_cache_de_omlx(self):
        """La limpieza la purga: la caché de oMLX se declara con su tope para que no crezca sin
        control."""
        from gestor_modelos import almacenamiento
        cache = os.path.join(rutas.OMLX_SSD_CACHE, "un-modelo")
        os.makedirs(cache, exist_ok=True)
        self.addCleanup(shutil.rmtree, rutas.OMLX_SSD_CACHE, True)
        with open(os.path.join(cache, "bloque.bin"), "wb") as f:
            f.write(b"x" * 4096)
        with mock.patch.object(almacenamiento, "montado", lambda: True), \
                mock.patch.object(almacenamiento, "_recorrer", lambda *_a, **_k: ({}, [])), \
                mock.patch.object(almacenamiento, "_rutas_del_catalogo", lambda: []), \
                mock.patch.object(almacenamiento, "_textos_consumidores", lambda *_a, **_k: []), \
                mock.patch.object(almacenamiento, "_repos_hf", lambda *a, **k: ([], [], {})), \
                mock.patch.object(almacenamiento, "_carpetas_de", lambda *a, **k: []), \
                mock.patch.object(almacenamiento, "_ollama", lambda *a, **k: ([], [])), \
                mock.patch.object(almacenamiento.rutas, "scandir_nombres_acotado", lambda r, **k: ([], False)), \
                mock.patch.object(almacenamiento, "_volumen", lambda: {}):
            datos = almacenamiento.calcular()
        entradas = [c for c in datos["caches_runtime"] if "omlx" in c["ruta"]]
        self.assertEqual(len(entradas), 1, datos["caches_runtime"])
        self.assertEqual(entradas[0]["tope"], rutas.OMLX_CACHE_MAX)
        self.assertGreater(entradas[0]["bytes"], 0)
        # No entra en la propuesta de borrado: vive fuera del volumen y es caché viva.
        self.assertFalse(any("omlx" in e["ruta"] and e["tipo"] == "cache_runtime"
                             for e in datos["propuesta_limpieza"]["elementos"]))


class CasosObligatoriosDelMapaTests(_Base):
    """Los cuatro casos del mapa, con `rutas` simulado."""

    def _instalar(self):
        """Llega al instalador doble si la guarda deja pasar; nunca descarga ni ejecuta nada."""
        llamadas = []
        self.parchear(motores, "fase_motor", lambda *a, **k: contextlib.nullcontext())
        self.parchear(motores, "_instalar_en_etapa",
                      lambda ident, m, info, *a: llamadas.append(ident) or {"version": info["version"]})
        return motores.instalar(DEDICADO, lambda b: ("ok", "doble"),
                                {"version": "1.0.0", "asset": "x.whl", "sha256": "a" * 64}), llamadas

    def test_caso_1_troncal_de_red_con_el_volumen_montado_instala_en_el_mac(self):
        self._entorno(self.mac, montado=True)
        self.assertEqual(motores.carpeta(DEDICADO), os.path.join(self.mac, DEDICADO))
        resultado, llamadas = self._instalar()
        self.assertEqual((llamadas, resultado["version"]), ([DEDICADO], "1.0.0"))

    def test_caso_2_troncal_de_red_con_el_volumen_caido_tambien_instala_en_el_mac(self):
        """El fallo real de la restauración: con DatosPrueba montado pero sin confianza, se rechazaba el motor."""
        self._entorno(self.mac, montado=False)
        self.assertTrue(motores.destino_runtime_disponible(DEDICADO))
        resultado, llamadas = self._instalar()
        self.assertEqual((llamadas, resultado["version"]), ([DEDICADO], "1.0.0"))
        self.assertFalse(os.path.exists(os.path.join(self.volumen, "AI")), "no se tocó el volumen")

    def test_caso_3_volumen_local_desmontado_falla_cerrado_con_mensaje_correcto(self):
        self._entorno(self.en_volumen, montado=False)
        # El volumen se simula en una carpeta del temporal, que está en el disco del Mac.
        with mock.patch.object(ac, "almacen_en_este_mac", return_value=False), \
                self.assertRaises(motores.SinMotor) as c:
            self._instalar()
        self.assertIn("no está conectado", str(c.exception))
        self.assertNotIn("DiscoTrabajo", str(c.exception))

    def test_caso_4_destino_en_el_mac_sin_volumen_binario_encuentra_el_runtime(self):
        self._entorno(self.mac, montado=False)
        carpeta = os.path.join(self.mac, DEDICADO)
        ejecutable = os.path.join(carpeta, "1.0.0", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable))
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.symlink("1.0.0", os.path.join(carpeta, "actual"))
        estado = os.path.join(os.environ["GESTOR_PRUEBA"], "estado")
        os.makedirs(estado, exist_ok=True)
        with open(motores.INSTALADOS, "w", encoding="utf-8") as f:
            json.dump({DEDICADO: {"version": "1.0.0", "versiones": ["1.0.0"]}}, f)
        try:
            self.assertEqual(motores.binario(DEDICADO), os.path.join(carpeta, "actual", ".venv", "bin", "python"))
            self.assertEqual(motores.binario_activo(DEDICADO),
                             os.path.join(carpeta, "actual", ".venv", "bin", "python"))
        finally:
            with contextlib.suppress(OSError):
                os.unlink(motores.INSTALADOS)


class OllamaConLosPesosEnElVolumenTests(_Base):
    """Los modelos de Ollama acaban en el disco del Mac si `OLLAMA_MODELS` se compone sobre el runtime."""

    def test_entorno_con_raices_distintas_pone_los_modelos_en_los_datos(self):
        """Raíces DELIBERADAMENTE distintas: si la función compusiera `<OLLAMA_ROOT>/models`, esta prueba fallaría."""
        self.parchear(rutas, "OLLAMA_ROOT", os.path.join(self.mac, "ollama-run"))
        self.parchear(rutas, "OLLAMA_MODELS", os.path.join(self.volumen, "AI", "ollama", "models"))
        from gestor_modelos import adaptador_ollama
        entorno = adaptador_ollama.entorno_ollama(28870, 4096, 1)
        self.assertEqual(entorno["OLLAMA_MODELS"], rutas.OLLAMA_MODELS)
        self.assertNotEqual(entorno["OLLAMA_MODELS"], os.path.join(rutas.OLLAMA_ROOT, "models"))
        self.assertEqual(entorno["HOME"], os.path.join(rutas.OLLAMA_ROOT, "home"))
        self.assertEqual(entorno["TMPDIR"], os.path.join(rutas.OLLAMA_ROOT, "tmp"))

    def test_main_exige_el_volumen_para_los_pesos(self):
        """Sin el volumen no se arranca con un `models` local y vacío: falla cerrado y lo dice."""
        from gestor_modelos import adaptador_ollama
        with parches_motores.parchear(motores, "destino_instalable", lambda *a, **k: True), \
                mock.patch.object(rutas, "exigir_nvme",
                                  side_effect=rutas.SinNvme("el volumen de datos no está montado")):
            with self.assertRaises(SystemExit) as c:
                adaptador_ollama.main(["--puerto", "28870", "--binario", "/bin/echo", "--id", "x",
                                       "--modelo-ollama", "qwen2.5:0.5b"])
        self.assertIn("modelos", str(c.exception))
        self.assertIn("volumen de datos", str(c.exception))

    def test_con_sandbox_el_estado_y_los_pesos_van_al_sandbox(self):
        from gestor_modelos import adaptador_ollama
        sandbox = tempfile.mkdtemp(prefix="rm-fix-ollama-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, sandbox, True)
        entorno = adaptador_ollama.entorno_ollama(28870, 4096, 1, sandbox=sandbox)
        self.assertTrue(entorno["OLLAMA_MODELS"].startswith(os.path.realpath(sandbox)), entorno)
        self.assertTrue(entorno["HOME"].startswith(os.path.realpath(sandbox)), entorno)


class BienesRaicesDuplicadasTests(_Base):
    """`_destino_canonico` y `sin_respuesta` delegan en la función única, con sonda previa."""

    def test_destino_canonico_delega_en_la_funcion_unica(self):
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(motores, "en_nvme", lambda ident: True)
        rmod = type("R", (), {"RUNTIMES": self.mac, "RUNTIMES_DEDICADOS": self.mac,
                              "NVME": os.path.join(self.volumen, "AI")})()
        visto = []
        with parches_motores.parchear(motores, "destino_instalable",
                               lambda destino, **k: visto.append((destino, k.get("rmod"))) or True):
            destino = instalar_motor._destino_canonico(DEDICADO, rmod)
        self.assertEqual(destino, os.path.join(self.mac, DEDICADO))
        self.assertEqual(visto, [(destino, rmod)])

    def test_destino_canonico_falla_cerrado_si_la_funcion_dice_que_no(self):
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(motores, "en_nvme", lambda ident: True)
        rmod = type("R", (), {"RUNTIMES": self.mac, "RUNTIMES_DEDICADOS": self.mac,
                              "NVME": os.path.join(self.volumen, "AI")})()
        with parches_motores.parchear(motores, "destino_instalable", lambda destino, **k: False):
            self.assertIsNone(instalar_motor._destino_canonico(DEDICADO, rmod))

    def test_destino_canonico_no_toca_un_montaje_colgado(self):
        """La sonda va antes de cualquier `realpath`/`islink`: con el volumen colgado no se toca la ruta."""
        montaje, _ = self.montaje_de_red(responde=False)
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(motores, "en_nvme", lambda ident: True)
        colgado = str(montaje / "AI" / "runtimes")
        rmod = type("R", (), {"RUNTIMES": self.mac, "RUNTIMES_DEDICADOS": colgado,
                              "NVME": str(montaje / "AI")})()
        tocadas = []
        real_lstat, real_readlink, real_realpath = os.lstat, os.readlink, os.path.realpath

        def lstat(ruta, *a, **k):
            texto = os.fsdecode(os.fspath(ruta))
            if texto.startswith(str(montaje)):
                tocadas.append(("lstat", texto))
            return real_lstat(ruta, *a, **k)

        def readlink(ruta, *a, **k):
            texto = os.fsdecode(os.fspath(ruta))
            if texto.startswith(str(montaje)):
                tocadas.append(("readlink", texto))
            return real_readlink(ruta, *a, **k)

        def realpath(ruta, *a, **k):
            texto = os.fsdecode(os.fspath(ruta))
            if texto.startswith(str(montaje)):
                tocadas.append(("realpath", texto))
            return real_realpath(ruta, *a, **k)

        with mock.patch.object(os, "lstat", lstat), mock.patch.object(os, "readlink", readlink), \
                mock.patch.object(os.path, "realpath", realpath):
            self.assertIsNone(instalar_motor._destino_canonico(DEDICADO, rmod))
        self.assertEqual(tocadas, [], "se tocó el montaje colgado")

    def test_sin_respuesta_pregunta_por_el_destino_real_no_por_la_clase(self):
        """Con DatosPrueba colgado, un runtime que vive en el Mac NO está «sin respuesta»."""
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(motores, "en_nvme", lambda ident: True)   # la clase dice «nvme»
        self.parchear(motores, "carpeta", lambda ident: os.path.join(self.mac, ident))
        self.parchear(rutas, "NVME", os.path.join(self.volumen, "AI"))
        with parches_motores.parchear(motores, "resolver", lambda i: i):
            self.assertFalse(motores.sin_respuesta(DEDICADO))

    def test_con_el_modulo_real_de_rutas_manda_nvme_montado(self):
        """El `rmod` por omisión es el módulo real: un destino dentro del volumen y sin volumen NO se puede instalar.

        Este es el camino de `motor instalar` y de las guardas de producción (`rmod is rutas`), donde el volumen
        se decide con `nvme_montado()` y no con «la carpeta existe» (un volumen de red montado pero sin confianza
        no basta).
        """
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(motores, "en_nvme", lambda ident: True)
        self.parchear(rutas, "NVME", os.path.join(self.volumen, "AI"))
        self.parchear(rutas, "RUNTIMES_DEDICADOS", self.en_volumen)
        os.makedirs(os.path.join(self.volumen, "AI"), exist_ok=True)
        with parches_motores.parchear(motores, "nvme_montado", lambda: False):
            self.assertFalse(motores.destino_instalable(os.path.join(self.en_volumen, DEDICADO), rmod=rutas))
        with parches_motores.parchear(motores, "nvme_montado", lambda: True):
            self.assertTrue(motores.destino_instalable(os.path.join(self.en_volumen, DEDICADO), rmod=rutas))


class MontajesSimuladosTests(_Base):
    """Sonda previa en `adoptar_legado` y negativos de red para destinos que no son de un motor."""

    def _registro_para_adopcion(self):
        entrada = {"nombre": "Ollama de prueba", "gestion": "registro",
                   "clase": "runtime_dedicado", "binario": "ollama",
                   "origen": {"tipo": "github-release", "repo": "ollama/ollama",
                              "asset": r"^ollama-darwin\.tgz$", "verificacion": "digest"}}
        self.parchear(motores, "registro", lambda: {DEDICADO: entrada})

    def test_adoptar_legado_no_toca_un_montaje_colgado(self):
        """`islink`/`readlink` de «actual» hacen `lstat` sobre el primer tramo; la sonda va delante."""
        montaje, _ = self.montaje_de_red(responde=False)
        colgado = str(montaje / "AI" / "runtimes" / DEDICADO)
        self._registro_para_adopcion()
        self.parchear(rutas, "RUNTIMES_DEDICADOS", str(montaje / "AI" / "runtimes"))
        self.parchear(rutas, "NVME", str(montaje / "AI"))
        self.parchear(motores, "carpeta", lambda ident: colgado)
        tocadas = []
        real_lstat, real_readlink = os.lstat, os.readlink

        def lstat(ruta, *a, **k):
            texto = os.fsdecode(os.fspath(ruta))
            if texto.startswith(str(montaje)):
                tocadas.append(("lstat", texto))
            return real_lstat(ruta, *a, **k)

        def readlink(ruta, *a, **k):
            texto = os.fsdecode(os.fspath(ruta))
            if texto.startswith(str(montaje)):
                tocadas.append(("readlink", texto))
            return real_readlink(ruta, *a, **k)

        with mock.patch.object(os, "lstat", lstat), mock.patch.object(os, "readlink", readlink), \
                parches_motores.parchear(motores, "_verificador_cli", lambda ident: lambda *a: ("ok", "")):
            with self.assertRaises(motores.SinMotor):
                motores.adoptar_legado(DEDICADO)
            # `adoptar_legados` lo informa como aviso, sin tumbar la pasada.
            with self.assertRaises(motores.SinMotor):
                motores.adoptar_legado(DEDICADO)
        self.assertEqual(tocadas, [], "se tocó el montaje colgado al adoptar")

    def test_destino_instalable_rechaza_un_destino_de_adaptador_en_red(self):
        """Los destinos que no son de un motor (estado de oMLX, raíz de Ollama, sesión) también se rechazan."""
        montaje, raiz_red = self.montaje_de_red()
        for destino in (str(raiz_red / "omlx-run"), str(raiz_red / "ollama-run"),
                        str(raiz_red / "rapid-mlx" / "sesion")):
            os.makedirs(destino, exist_ok=True)
            self.assertFalse(motores.destino_instalable(destino), destino)
        self.assertFalse(motores.destino_instalable(str(raiz_red)), "la raíz del volumen tampoco")

    def test_destino_instalable_rechaza_un_destino_nfs_con_la_sonda_positiva(self):
        """El destino NFS se rechaza igual aunque su anfitrión responda por TCP (puerto 2049).

        La identidad llega a `verificada` —la sonda responde y el volumen declarado cuadra— y aun así no vale: los
        runtimes nunca van en red. Cubre la rama NFS de `almacenamiento_config` sin pasar por el mapeo de SMB.
        """
        montaje, raiz_red = self.montaje_de_red(tipo="nfs")
        destino = str(raiz_red / "runtimes" / DEDICADO)
        os.makedirs(destino, exist_ok=True)
        identidad = ac.identidad_raiz(destino)
        self.assertEqual(identidad["tipo"], "red", identidad)
        self.assertEqual(identidad["confianza"], ac.VERIFICADA, identidad)
        self.assertIn(("192.0.2.10", 2049), self.sondeos, "la sonda NFS no se hizo por su puerto")
        self.assertFalse(motores.destino_instalable(destino))
        # Y por un enlace local hacia el montaje NFS tampoco: se juzga por el destino real.
        enlace = os.path.join(self.mac, "enlace-a-nfs")
        os.symlink(montaje, enlace)
        self.assertFalse(motores.destino_instalable(os.path.join(enlace, "AI", "runtimes", DEDICADO)))

    def test_carpeta_inexistente_bajo_un_enlace_local_a_red_es_red(self):
        """Un enlace local hacia red no disfraza una carpeta que aún no existe."""
        montaje, _ = self.montaje_de_red()
        enlace = os.path.join(self.mac, "enlace-a-red")
        os.symlink(montaje, enlace)
        self.assertFalse(motores.destino_instalable(os.path.join(enlace, "nueva", "carpeta")))

    def test_carpeta_inexistente_local_si_se_puede_usar(self):
        """El positivo que da sentido a los negativos de red: una carpeta nueva del Mac es un destino válido."""
        self.assertTrue(motores.destino_instalable(os.path.join(self.mac, "todavia-no-existe")))

    def test_sondea_antes_de_clasificar_y_decide_el_volumen_con_la_ruta_resuelta(self):
        """La sonda explícita va primero y la clasificación recibe ESA ruta ya resuelta.

        `identidad_raiz` recorre la ruta otra vez por dentro (es el primitivo del almacenamiento y él mismo sonda
        antes de cada tramo), pero no hay contradicción: `INACCESIBLE` se decide en la primera sonda, antes de
        clasificar nada, y la decisión «dentro del volumen» usa la ruta resuelta, no el texto crudo.
        """
        self._entorno(self.mac, montado=True)
        destino = os.path.join(self.mac, DEDICADO)
        orden, identidades = [], []
        real = ac.real_de_la_ruta

        def una_vez(ruta, *a, **k):
            if os.path.normpath(os.fspath(ruta)) == os.path.normpath(destino):
                orden.append("sonda")
            return real(ruta, *a, **k)

        real_identidad = ac.identidad_raiz

        def identidad(ruta, *a, **k):
            orden.append("identidad")
            identidades.append(os.fspath(ruta))
            return real_identidad(ruta, *a, **k)

        with mock.patch.object(ac, "real_de_la_ruta", una_vez), \
                mock.patch.object(ac, "identidad_raiz", identidad):
            self.assertTrue(motores.destino_instalable(destino))
        self.assertEqual(orden[:2], ["sonda", "identidad"], orden)
        # La identidad se pide sobre la ruta YA resuelta, no sobre la cruda.
        self.assertEqual(identidades, [destino], identidades)

    def test_un_destino_inaccesible_se_descarta_antes_de_clasificarlo(self):
        """Si la sonda dice INACCESIBLE no se clasifica nada: no puede salir «verificada» e «inaccesible» a la vez."""
        self._entorno(self.mac, montado=True)
        with mock.patch.object(ac, "real_de_la_ruta",
                               lambda ruta, *a, **k: (ac.INACCESIBLE, os.fspath(ruta))), \
                mock.patch.object(ac, "identidad_raiz",
                                  lambda *a, **k: self.fail("no se clasifica un destino inaccesible")):
            self.assertFalse(motores.destino_instalable(os.path.join(self.mac, DEDICADO)))


class DireccionDeLosAdaptadoresTests(unittest.TestCase):
    """Los `main()` de oMLX y Ollama validan SU destino; el sandbox sigue teniendo su propia guarda."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")

    def test_omlx_con_sandbox_no_exige_el_volumen(self):
        from gestor_modelos import adaptador_omlx
        sandbox = tempfile.mkdtemp(prefix="rm-fix-omlx-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, sandbox, True)
        with mock.patch.object(rutas, "exigir_nvme",
                               side_effect=AssertionError("el sandbox no depende del volumen")):
            adaptador_omlx._sandbox_seguro(sandbox)   # no lanza: el sandbox manda

    def test_omlx_sin_sandbox_usa_el_destino_del_runtime(self):
        from gestor_modelos import adaptador_omlx
        visto = []
        with parches_motores.parchear(motores, "destino_instalable", lambda d: visto.append(d) or True), \
                mock.patch.object(rutas, "exigir_nvme",
                                  side_effect=AssertionError("la guarda ya no es por el volumen")):
            adaptador_omlx._exigir_destino(rutas.OMLX_ROOT, "oMLX")
        self.assertEqual(visto, [rutas.OMLX_ROOT])

    def test_ollama_sin_sandbox_usa_el_destino_del_runtime(self):
        from gestor_modelos import adaptador_ollama
        visto = []
        with parches_motores.parchear(motores, "destino_instalable", lambda d: visto.append(d) or True), \
                mock.patch.object(rutas, "exigir_nvme",
                                  side_effect=AssertionError("la guarda ya no es por el volumen")):
            adaptador_ollama._exigir_destino(rutas.OLLAMA_ROOT, "Ollama")
        self.assertEqual(visto, [rutas.OLLAMA_ROOT])

    def test_un_destino_no_disponible_falla_en_los_dos_adaptadores(self):
        from gestor_modelos import adaptador_ollama, adaptador_omlx
        with parches_motores.parchear(motores, "destino_instalable", lambda d: False):
            with self.assertRaises(SystemExit):
                adaptador_omlx._exigir_destino(rutas.OMLX_ROOT, "oMLX")
            with self.assertRaises(SystemExit):
                adaptador_ollama._exigir_destino(rutas.OLLAMA_ROOT, "Ollama")


_SHIM_GESTOR = '''"""Paquete `gestor_modelos` simulado para la prueba del wrapper.

Carga el paquete REAL y dobla solo lo que este proceso no puede ver: la tabla de montajes del núcleo,
la sonda TCP y las rutas. El wrapper ejecuta así la función única de verdad (`motores.destino_instalable`); la
simulación no sustituye la decisión.
"""
import json
import os
import sys
from pathlib import Path

# El wrapper arranca con `-I`, que ignora PYTHONDONTWRITEBYTECODE: sin esto el borrador se llenaría de __pycache__.
sys.dont_write_bytecode = True

_REAL = os.path.join(os.environ["RM_FIX_BACKEND_REAL"], "gestor_modelos")
__path__ = [_REAL]
with open(os.path.join(_REAL, "__init__.py"), encoding="utf-8") as _f:
    exec(compile(_f.read(), os.path.join(_REAL, "__init__.py"), "exec"), globals())

from gestor_modelos import almacenamiento_config as _ac, rutas as _rutas

with open(os.environ["RM_FIX_ESCENARIO"], encoding="utf-8") as _f:
    _esc = json.load(_f)

_rutas.RUNTIMES_DEDICADOS = _esc["runtimes"]
_rutas.NVME = _esc["nvme"]
_rutas.HF_HUB = _esc["hf"]

_tipo = _esc["tipo"]
if _tipo != "local":
    _montaje = _esc["montaje"]
    _tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
              {"punto": _montaje, "tipo": _tipo, "origen": _esc["origen"]}]
    _ac.montajes = lambda: _tabla
    _ac._GETFSSTAT = object()
    _is_mount_real = Path.is_mount
    Path.is_mount = lambda p: str(p) == _montaje or _is_mount_real(p)
    _datos = _ac._StatFS()
    _datos.f_fstypename = _tipo.encode("ascii")
    _datos.f_mntonname = os.fsencode(_montaje)
    _datos.f_mntfromname = os.fsencode(_esc["origen"])
    _ac._leer_statfs = lambda ruta: _datos
    _ac._uuid_del_volumen = lambda ruta: _esc["uuid"]
    _ac.verificar_token_red = lambda punto, identificador: None

    def _responde(host, puerto, plazo=1.0):
        with open(_esc["sonda"], "a", encoding="utf-8") as _registro:
            _registro.write(f"{host}:{puerto}\\n")
        return _esc["responde"]

    _ac._responde = _responde
    _ac.cargar = lambda: {"version": 1, "protegerDiscoInterno": False, "adicionales": [],
                          "troncal": {"nombre": "DatosPrueba", "ruta": _montaje, "uuid": _esc["uuid"]}}
'''

class MagnitudeAisladoTests(unittest.TestCase):
    """El wrapper `bin/magnitude-aislado` decide por la función única y rechaza ANTES de ejecutar el binario.

    El binario falso deja una marca: en los destinos rechazados la marca NO puede existir. Con el Python y el
    sistema de archivos simulados (`_SHIM_GESTOR`), el wrapper ejecuta el `motores.destino_instalable` real.
    """

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="rm-fix-magnitude-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.backend = str(Path(motores.__file__).resolve().parents[1])
        self.wrapper = os.path.join(self.backend, "bin", "magnitude-aislado")
        self.assertTrue(os.access(self.wrapper, os.X_OK), f"el wrapper no es ejecutable: {self.wrapper}")
        self.home = os.path.join(self.dir, "home")
        self.lib = os.path.join(self.home, ".local", "lib", "gestor_modelos")
        os.makedirs(self.lib)
        with open(os.path.join(self.lib, "__init__.py"), "w", encoding="utf-8") as f:
            f.write(_SHIM_GESTOR)
        self.estado = os.path.join(self.dir, "estado")
        os.makedirs(self.estado)
        self.nvme = os.path.join(self.dir, "datos", "AI")
        self.hf = os.path.join(self.dir, "datos", "hub")
        os.makedirs(self.nvme)
        os.makedirs(self.hf)
        self.marca = os.path.join(self.dir, "marca-ejecutado")
        self.sonda = os.path.join(self.dir, "sonda.log")

    def _escenario(self, tipo: str, *, responde: bool = True):
        if tipo == "local":
            montaje, runtimes = None, os.path.join(self.dir, "runtimes")
        else:
            montaje = os.path.join(self.dir, "montaje")
            runtimes = os.path.join(montaje, "AI", "runtimes")
        os.makedirs(runtimes, exist_ok=True)
        binario = os.path.join(runtimes, "magnitude", "cli", "actual", "magnitude")
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nprintf 'ejecutado\\n' > '" + self.marca + "'\necho magnitude-falso\n")
        os.chmod(binario, 0o755)
        escenario = {"tipo": tipo, "runtimes": runtimes, "nvme": self.nvme, "hf": self.hf,
                     "montaje": montaje, "sonda": self.sonda, "responde": responde,
                     "origen": {"smbfs": "//u@192.0.2.10/DatosPrueba", "nfs": "192.0.2.10:/DatosPrueba"}.get(tipo, ""),
                     "uuid": f"red:{tipo}://192.0.2.10/DatosPrueba"}
        ruta = os.path.join(self.dir, f"escenario-{tipo}-{len(os.listdir(self.dir))}.json")
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(escenario, f)
        return escenario, ruta

    def _ejecutar(self, ruta_escenario: str):
        env = entorno.entorno_aislado(sandbox=self.estado, HOME=self.home, GESTOR_LIB=os.path.dirname(self.lib),
                                      RM_FIX_BACKEND_REAL=self.backend,
                                      RM_FIX_ESCENARIO=ruta_escenario, PYTHONDONTWRITEBYTECODE="1")
        return subprocess.run([self.wrapper], env=env, capture_output=True, text=True, timeout=120)

    def _rechazado(self, tipo: str, **kw) -> None:
        escenario, ruta = self._escenario(tipo, **kw)
        r = self._ejecutar(ruta)
        self.assertEqual(r.returncode, 75, r.stdout + r.stderr)
        self.assertFalse(os.path.exists(self.marca), "se ejecutó el binario con un destino rechazado")
        self.assertIn(escenario["runtimes"], r.stderr)
        self.assertIn("no está disponible", r.stderr)

    def test_destino_local_arranca_el_binario(self):
        """El positivo: con el destino en el Mac, el wrapper llega a ejecutar el binario (y deja su marca)."""
        _, ruta = self._escenario("local")
        r = self._ejecutar(ruta)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(os.path.exists(self.marca), "el binario falso no llegó a ejecutarse")
        self.assertIn("magnitude-falso", r.stdout)

    def test_destino_smb_se_rechaza_sin_ejecutar_el_binario(self):
        self._rechazado("smbfs")

    def test_destino_nfs_se_rechaza_sin_ejecutar_el_binario(self):
        self._rechazado("nfs")
        with open(self.sonda, encoding="utf-8") as f:
            self.assertIn("192.0.2.10:2049", f.read())

    def test_montaje_inaccesible_se_rechaza_sin_ejecutar_el_binario(self):
        self._rechazado("smbfs", responde=False)


if __name__ == "__main__":
    unittest.main()
