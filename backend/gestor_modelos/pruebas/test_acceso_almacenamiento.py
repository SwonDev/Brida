"""Pruebas integrales de limpieza de almacenamiento fijo, auxiliar de acceso, Ollama/LM Studio y fuente única.

Cubre:
1. Auxiliar «Acceso almacenamiento.app» y constante única `rutas.ACCESO`: migración idempotente,
   recarga con rollback de LaunchAgents sin tocar el agente de índice de proyectos, retirada del
   heredado solo cuando queda sin uso, creación reproducible desde C, aviso de permiso de volúmenes
   y retirada de `en-nvme`.
2. Ollama y LM Studio sin veto: Ollama entra en el índice de inventario de `busqueda_semantica`,
   `almacenamiento.TIPOS`, los filtros de `explorar` e `instalar_motor` reflejan la política real.
3. Fuente única de verdad del almacenamiento: `almacenamiento_config` manda sobre `rutas.env`;
   `modalidades` y `gguf_locales` resuelven desde Brida ignorando un `rutas.env` desfasado; cambiar
   el almacenamiento en Brida actualiza rutas de descarga, rutas de lectura y regenera `rutas.env`
   atómicamente (con rollback ante fallo).

Todas las pruebas corren en directorios temporales aislados: nunca tocan el HOME real, la Brida
instalada, launchctl real ni el llavero.
"""

from __future__ import annotations

import contextlib
import fnmatch
import http.server
import importlib.machinery
import importlib.util
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import (  # noqa: E402
    acceso_almacenamiento,
    almacenamiento,
    almacenamiento_config,
    asistente_reparacion,
    busqueda_semantica,
    descargas,
    explorar,
    firmas,
    gguf_locales,
    identidad,
    instalar_motor,
    modalidades,
    motores,
    motores_prueba,
    primera_ejecucion,
    reparar_rutas,
    rutas,
)

_PREFIJO_AI = rutas.ETIQUETA_HEREDADA
_AGENTE_INDICE = identidad.anterior("agente_indice")
_APP_HEREDADA = rutas.ACCESO_APP_ANTERIOR
_BIN_HEREDADO = rutas.ACCESO_EJECUTABLE_ANTERIOR

def _cargar_script_bin(nombre: str):
    ruta = os.path.join(LIB, "bin", nombre)
    cargador = importlib.machinery.SourceFileLoader(f"bin_{nombre.replace('-', '_')}_test", ruta)
    spec = importlib.util.spec_from_loader(cargador.name, cargador)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class _LaunchctlFalso:
    """Doble de `launchctl` con estado real: mantiene qué etiquetas están cargadas y lee los plists en disco."""

    def __init__(
        self,
        cargados: set[str] | None = None,
        *,
        fallar_bootout: set[str] | None = None,
        fallar_bootstrap=None,
        transitorios_bootstrap: dict[str, list[int]] | None = None,
    ):
        self.cargados: set[str] = set(cargados or ())
        self.fallar_bootout: set[str] = set(fallar_bootout or ())
        self.fallar_bootstrap = fallar_bootstrap
        self.transitorios_bootstrap: dict[str, list[int]] = {
            k: list(v) for k, v in (transitorios_bootstrap or {}).items()
        }
        self.llamadas: list[list[str]] = []

    def __call__(self, args: list[str]) -> subprocess.CompletedProcess:
        self.llamadas.append(list(args))
        cmd = args[0]
        if cmd == "print":
            etiqueta = args[1].split("/", 2)[-1]
            rc = 0 if etiqueta in self.cargados else 113
            return subprocess.CompletedProcess(["launchctl", *args], rc, "", "" if rc == 0 else "no cargado")
        if cmd == "bootout":
            etiqueta = args[1].split("/", 2)[-1]
            if etiqueta in self.fallar_bootout:
                return subprocess.CompletedProcess(["launchctl", *args], 1, "", "bootout fallido simulado")
            self.cargados.discard(etiqueta)
            return subprocess.CompletedProcess(["launchctl", *args], 0, "", "")
        if cmd == "bootstrap":
            ruta_plist = Path(args[2])
            datos = plistlib.loads(ruta_plist.read_bytes())
            etiqueta = str(datos.get("Label") or ruta_plist.stem)
            cola = self.transitorios_bootstrap.get(etiqueta)
            if cola:
                codigo = cola.pop(0)
                return subprocess.CompletedProcess(["launchctl", *args], codigo, "", f"error transitorio {codigo}")
            if callable(self.fallar_bootstrap) and self.fallar_bootstrap(etiqueta, ruta_plist):
                return subprocess.CompletedProcess(["launchctl", *args], 5, "", "bootstrap fallido simulado")
            self.cargados.add(etiqueta)
            return subprocess.CompletedProcess(["launchctl", *args], 0, "", "")
        return subprocess.CompletedProcess(["launchctl", *args], 0, "", "")


class TestAuxiliarAccesoAlmacenamiento(unittest.TestCase):
    """Punto 1 + decisión: Acceso almacenamiento.app, migración idempotente y retirada de en-nvme."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="auxiliar-acceso-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.home = self.tmp / "home"
        self.apps = self.home / "Applications"
        self.agentes = self.home / "Library" / "LaunchAgents"
        self.apps.mkdir(parents=True)
        self.agentes.mkdir(parents=True)

    def _crear_bundle_heredado(self) -> Path:
        app = self.apps / _APP_HEREDADA
        macos = app / "Contents" / "MacOS"
        macos.mkdir(parents=True)
        ejec = macos / _BIN_HEREDADO
        ejec.write_text("#!/bin/sh\nexec \"$@\"\n", encoding="utf-8")
        os.chmod(ejec, 0o755)
        (app / "Contents" / "_CodeSignature").mkdir()
        (app / "Contents" / "_CodeSignature" / "CodeResources").write_text("vieja", encoding="utf-8")
        info = {
            "CFBundleIdentifier": f"{_PREFIJO_AI}.{_BIN_HEREDADO}",
            "CFBundleName": _APP_HEREDADA.removesuffix(".app"),
            "CFBundleExecutable": _BIN_HEREDADO,
            "CFBundlePackageType": "APPL",
            "LSBackgroundOnly": True,
        }
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_XML))
        return app

    def _escribir_plist(self, etiqueta: str, program_args: list[str]) -> Path:
        ruta = self.agentes / f"{etiqueta}.plist"
        datos = {"Label": etiqueta, "ProgramArguments": program_args, "RunAtLoad": False}
        ruta.write_bytes(plistlib.dumps(datos, fmt=plistlib.FMT_XML))
        return ruta

    def test_constante_unica_y_retirada_de_en_nvme(self):
        self.assertTrue(rutas.ACCESO.endswith("/Applications/Acceso almacenamiento.app/Contents/MacOS/acceso-almacenamiento"))
        self.assertFalse(hasattr(rutas, "ACCESO_APP"), "no debe quedar constante muerta ACCESO_APP en rutas")
        rutas_datos = firmas._rutas_datos()
        self.assertNotIn("ACCESO_APP", rutas_datos)
        self.assertFalse(
            any("Acceso almacenamiento.app" in str(v) for v in rutas_datos.values()),
            f"firmas._rutas_datos() no debe incluir el bundle del auxiliar: {rutas_datos}",
        )
        self.assertEqual(motores_prueba.ACCESO, rutas.ACCESO)
        self.assertFalse(os.path.exists(os.path.join(LIB, "bin", "en-nvme")))
        src_serv = Path(LIB, "bin", "modelos-servicios").read_text(encoding="utf-8")
        self.assertIn("LANZADOR = rutas.ACCESO", src_serv)
        src_ctrl = Path(LIB, "bin", "modelos-control").read_text(encoding="utf-8")
        self.assertNotIn("en-nvme", src_ctrl)
        src_rep = Path(asistente_reparacion.__file__).read_text(encoding="utf-8")
        self.assertNotIn('orden_propia("en-nvme")', src_rep)

    def test_el_auxiliar_ya_instalado_conserva_su_identificador_y_con_el_su_permiso(self):
        app = Path(acceso_almacenamiento.crear_desde_cero(
            acceso_almacenamiento.ruta_bundle(str(self.home)),
            compilar=lambda _fuente, destino: Path(destino).write_text("#!/bin/sh\n", encoding="utf-8"),
            firmar=lambda _app: None))
        plist = app / "Contents" / "Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info["CFBundleIdentifier"] = rutas.ACCESO_BUNDLE_ID_ANTERIOR
        plist.write_bytes(plistlib.dumps(info))
        antes = plist.read_bytes()
        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home), launchagents_dir=str(self.agentes), firmar=lambda _app: self.fail("no se rehace"),
            ejecutar_launchctl=_LaunchctlFalso(cargados=set()), uid=501, esperar=lambda _s: None)
        self.assertEqual((res["accion"], plist.read_bytes()), ("ya_existente", antes))

    def test_migracion_completa_idempotente_y_sin_tocar_indice(self):
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        bin_nuevo = acceso_almacenamiento.ruta_ejecutable(str(self.home))

        etiqueta_modelo = f"{rutas.ETIQUETA}.modelo.chat"
        p_brida = self._escribir_plist("org.ejemplo.brida-red", [bin_viejo, "/usr/local/bin/brida-red"])
        p_modelo = self._escribir_plist(etiqueta_modelo, [bin_viejo, "/usr/local/bin/mcode-servidor"])
        p_indice = self._escribir_plist(_AGENTE_INDICE, ["/bin/bash", "/usr/local/bin/indice.sh"])
        bytes_indice_antes = p_indice.read_bytes()

        lctl = _LaunchctlFalso(cargados={"org.ejemplo.brida-red", etiqueta_modelo})
        firmados: list[str] = []

        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda p: firmados.append(p),
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["accion"], "migrado")
        self.assertTrue(res["viejo_retirado"])
        self.assertFalse(viejo.exists())
        self.assertEqual(len(firmados), 1)
        self.assertIsNotNone(res["aviso_permiso"])
        self.assertIn("Acceso almacenamiento", res["aviso_permiso"])

        # Verificar Info.plist y ejecutable del nuevo bundle.
        nuevo_app = Path(res["ruta_app"])
        info = plistlib.loads((nuevo_app / "Contents" / "Info.plist").read_bytes())
        self.assertEqual(info["CFBundleName"], "Acceso almacenamiento")
        self.assertEqual(info["CFBundleIdentifier"], rutas.ACCESO_BUNDLE_ID)
        self.assertEqual(info["CFBundleExecutable"], "acceso-almacenamiento")
        self.assertTrue(os.access(bin_nuevo, os.X_OK))

        # Verificar agentes migrados y recargados; el índice de proyectos queda intacto.
        self.assertEqual(plistlib.loads(p_brida.read_bytes())["ProgramArguments"][0], bin_nuevo)
        self.assertEqual(plistlib.loads(p_modelo.read_bytes())["ProgramArguments"][0], bin_nuevo)
        self.assertEqual(p_indice.read_bytes(), bytes_indice_antes)
        self.assertNotIn(_AGENTE_INDICE, res["agentes"]["migrados"])
        self.assertFalse(any(_AGENTE_INDICE in " ".join(c) for c in lctl.llamadas))
        self.assertIn("org.ejemplo.brida-red", res["agentes"]["recargados"])
        self.assertIn(etiqueta_modelo, res["agentes"]["recargados"])

        # Segunda pasada: 100 % idempotente (no firma, no migra, no llama launchctl).
        lctl.llamadas.clear()
        firmados.clear()
        res2 = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda p: firmados.append(p),
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res2["accion"], "ya_existente")
        self.assertEqual(firmados, [])
        self.assertEqual(lctl.llamadas, [])
        self.assertIsNone(res2["aviso_permiso"])

    def test_no_retira_el_viejo_si_un_agente_ajeno_o_fallido_sigue_usandolo(self):
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        # Agente externo (fuera de los prefijos gestionados) que sigue apuntando al viejo.
        self._escribir_plist("org.externo.tarea", [bin_viejo, "/bin/true"])
        # Agente gestionado cuya recarga falla: debe hacer rollback del plist y conservar el viejo.
        p_fallo = self._escribir_plist("org.ejemplo.fallo", [bin_viejo, "/bin/true"])
        bytes_antes = p_fallo.read_bytes()

        lctl = _LaunchctlFalso(
            cargados={"org.ejemplo.fallo"},
            fallar_bootstrap=lambda et, ruta: et == "org.ejemplo.fallo" and ruta.read_bytes() != bytes_antes,
        )

        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res["estado"], "parcial")
        self.assertFalse(res["viejo_retirado"])
        self.assertTrue(viejo.exists(), "No debe borrar el bundle heredado mientras alguien lo use")
        self.assertEqual(p_fallo.read_bytes(), bytes_antes, "Debe restaurar el plist tras fallar la recarga")
        self.assertIn("org.ejemplo.fallo", lctl.cargados, "El rollback debe dejar recargado el plist anterior")
        self.assertIn("org.externo.tarea", res["agentes"]["en_uso_por"])
        self.assertIn("org.ejemplo.fallo", res["agentes"]["en_uso_por"])

        # Incluso sin errores (retirando el agente fallido), el agente externo impide retirar el bundle heredado.
        p_fallo.unlink()
        res_sin_errores = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res_sin_errores["estado"], "ok")
        self.assertFalse(res_sin_errores["viejo_retirado"])
        self.assertTrue(viejo.exists(), "Un agente externo que aún apunta al heredado impide retirarlo")
        self.assertIn("org.externo.tarea", res_sin_errores["agentes"]["en_uso_por"])

    def test_no_arranca_agentes_parados_ni_con_parada_deliberada(self):
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        bin_nuevo = acceso_almacenamiento.ruta_ejecutable(str(self.home))

        et_parado = f"{rutas.ETIQUETA}.modelo.parado"
        et_deliberado = f"{rutas.ETIQUETA}.modelo.deliberado"
        p_parado = self._escribir_plist(et_parado, [bin_viejo, "/usr/local/bin/mcode-servidor"])
        p_deliberado = self._escribir_plist(et_deliberado, [bin_viejo, "/usr/local/bin/mcode-servidor"])

        # et_parado no está en cargados (`print` devuelve 113); et_deliberado tiene parada deliberada.
        lctl = _LaunchctlFalso(cargados={et_deliberado})
        rutas.marcar_parada_deliberada(et_deliberado)
        self.addCleanup(rutas.olvidar_parada_deliberada, et_deliberado)

        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(plistlib.loads(p_parado.read_bytes())["ProgramArguments"][0], bin_nuevo)
        self.assertEqual(plistlib.loads(p_deliberado.read_bytes())["ProgramArguments"][0], bin_nuevo)
        self.assertEqual(res["agentes"]["recargados"], [])
        self.assertIn(et_parado, res["agentes"]["migrados"])
        self.assertIn(et_deliberado, res["agentes"]["migrados"])
        self.assertFalse(any(c[0] in ("bootout", "bootstrap") for c in lctl.llamadas), lctl.llamadas)
        self.assertNotIn(et_parado, lctl.cargados)

    def test_rollback_sin_bootout_extra_si_falla_bootout_y_reintento_transitorio_bootstrap(self):
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        bin_nuevo = acceso_almacenamiento.ruta_ejecutable(str(self.home))

        p_baja_falla = self._escribir_plist("org.ejemplo.baja-falla", [bin_viejo, "/bin/true"])
        bytes_baja = p_baja_falla.read_bytes()
        p_transitorio = self._escribir_plist("org.ejemplo.transitorio", [bin_viejo, "/bin/true"])

        lctl = _LaunchctlFalso(
            cargados={"org.ejemplo.baja-falla", "org.ejemplo.transitorio"},
            fallar_bootout={"org.ejemplo.baja-falla"},
            transitorios_bootstrap={"org.ejemplo.transitorio": [5, 37]},
        )
        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        # 1. Cuando bootout falla, se restaura el plist sin llamar bootstrap ni un segundo bootout.
        self.assertEqual(p_baja_falla.read_bytes(), bytes_baja)
        cmds_baja = [c[0] for c in lctl.llamadas if any("org.ejemplo.baja-falla" in a for a in c)]
        self.assertEqual(cmds_baja.count("bootout"), 1, cmds_baja)
        self.assertEqual(cmds_baja.count("bootstrap"), 0, cmds_baja)
        # 2. Cuando bootstrap devuelve códigos transitorios 5 y 37, reintenta y logra recargar.
        self.assertIn("org.ejemplo.transitorio", res["agentes"]["recargados"])
        self.assertEqual(plistlib.loads(p_transitorio.read_bytes())["ProgramArguments"][0], bin_nuevo)
        cmds_tr = [c[0] for c in lctl.llamadas if any("org.ejemplo.transitorio" in a for a in c)]
        self.assertEqual(cmds_tr.count("bootstrap"), 3, cmds_tr)

    def test_pospone_modelo_ocupado_y_modelos_servicios_no_lo_mata(self):
        # 1) Servidor HTTP real en loopback simulando un modelo con una petición en vuelo (`/health`).
        estado_salud = {"en_vuelo": 1, "kv": {"activas": 0}}

        class _SaludHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                cuerpo = json.dumps(estado_salud).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

            def log_message(self, *args):
                return

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _SaludHandler)
        puerto = srv.server_address[1]
        hilo = threading.Thread(target=srv.serve_forever, daemon=True)
        hilo.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)

        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        bin_nuevo = acceso_almacenamiento.ruta_ejecutable(str(self.home))

        et_modelo = f"{rutas.ETIQUETA}.modelo.qwen"
        p_modelo = self._escribir_plist(
            et_modelo,
            [bin_viejo, "/usr/local/bin/mcode-servidor", "--servir-modelo", "qwen", "--puerto", str(puerto)],
        )
        bytes_modelo = p_modelo.read_bytes()
        lctl = _LaunchctlFalso(cargados={et_modelo})

        # Con el modelo ocupado: no se hace bootout, se pospone y se conserva el bundle heredado.
        res_ocupado = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res_ocupado["estado"], "ok")
        self.assertIn(et_modelo, res_ocupado["agentes"]["pospuestos"])
        self.assertEqual(p_modelo.read_bytes(), bytes_modelo)
        self.assertEqual(lctl.llamadas, [])
        self.assertFalse(res_ocupado["viejo_retirado"])
        self.assertTrue(viejo.exists())

        # Al quedar ocioso: la segunda pasada migra, recarga y retira el bundle heredado.
        estado_salud["en_vuelo"] = 0
        res_ocioso = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
        )
        self.assertEqual(res_ocioso["estado"], "ok")
        self.assertIn(et_modelo, res_ocioso["agentes"]["recargados"])
        self.assertEqual(plistlib.loads(p_modelo.read_bytes())["ProgramArguments"][0], bin_nuevo)
        self.assertTrue(res_ocioso["viejo_retirado"])
        self.assertFalse(viejo.exists())

        # 2) Integración real con `modelos-servicios`: no hace bootout al modelo ocupado y no retira el viejo
        #    mientras quede una recarga pendiente.
        viejo2 = self._crear_bundle_heredado()
        bin_viejo2 = str(viejo2 / "Contents" / "MacOS" / _BIN_HEREDADO)
        shutil.rmtree(acceso_almacenamiento.ruta_bundle(str(self.home)), ignore_errors=True)
        self._escribir_plist("org.ejemplo.brida-red", [bin_viejo2, "/usr/local/bin/brida-red"])
        p_mod2 = self._escribir_plist(
            et_modelo,
            [bin_viejo2, f"{self.home}/.local/bin/mcode-servidor", "--servir-modelo", "qwen", "--puerto", str(puerto)],
        )
        catalogo_tmp = self.tmp / "catalogo-serv.json"
        catalogo_tmp.write_text(json.dumps({"modelos": {"qwen": {"motor": "llamacpp", "puerto": puerto}}}), encoding="utf-8")
        servicios_tmp = self.tmp / "servicios.json"
        logs_tmp = self.tmp / "logs-serv"
        logs_tmp.mkdir()
        lctl_serv = _LaunchctlFalso(cargados={"org.ejemplo.brida-red", et_modelo})

        ms = _cargar_script_bin("modelos-servicios")

        def subproc_falso(cmd, *args, **kwargs):
            if cmd and cmd[0] == "launchctl":
                res_l = lctl_serv(cmd[1:])
                return subprocess.CompletedProcess(cmd, res_l.returncode, res_l.stdout.encode(), res_l.stderr.encode())
            return subprocess.CompletedProcess(cmd, 0, b"", b"")

        with mock.patch.object(ms, "H", str(self.home)), \
                mock.patch.object(ms, "UID", 501), \
                mock.patch.object(ms, "CATALOGO", str(catalogo_tmp)), \
                mock.patch.object(ms, "SERVICIOS", str(servicios_tmp)), \
                mock.patch.object(ms, "LOGS", str(logs_tmp)), \
                mock.patch.object(ms, "AGENTES", str(self.agentes)), \
                mock.patch.object(ms, "LANZADOR", bin_nuevo), \
                mock.patch.object(rutas, "ACCESO", bin_nuevo), \
                mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.object(rutas, "migrar_agente", return_value=None), \
                mock.patch.object(acceso_almacenamiento, "_compilar_por_defecto",
                                  side_effect=lambda _c, destino: Path(destino).write_text("#!/bin/sh\n", encoding="utf-8")), \
                mock.patch.object(acceso_almacenamiento, "_firmar_por_defecto", return_value=None), \
                mock.patch.object(acceso_almacenamiento, "_launchctl_por_defecto", side_effect=lctl_serv), \
                mock.patch.object(acceso_almacenamiento, "ESPERA_SALIDA_S", 0.0), \
                mock.patch.object(acceso_almacenamiento, "ESPERA_BOOTSTRAP_S", 0.0), \
                mock.patch.object(ms, "ESPERA_SALIDA_S", 0.0), \
                mock.patch.object(ms, "ESPERA_BOOTSTRAP_S", 0.0), \
                mock.patch.object(ms.subprocess, "run", side_effect=subproc_falso), \
                mock.patch.object(sys, "argv", ["modelos-servicios"]):
            with mock.patch.object(ms, "_en_uso", return_value=True):
                self.assertEqual(ms.main(), 0)
            # No hubo bootout al modelo ocupado y el bundle heredado sigue vivo mientras hay pendiente.
            self.assertFalse(
                any(c[0] == "bootout" and et_modelo in c[1] for c in lctl_serv.llamadas),
                lctl_serv.llamadas,
            )
            self.assertTrue(viejo2.exists(), "No debe retirar el auxiliar heredado con recargas de modelos pendientes")
            self.assertEqual(plistlib.loads(p_mod2.read_bytes())["ProgramArguments"][0], bin_nuevo)

            # Segunda pasada ociosa: recarga el modelo y retira el auxiliar heredado.
            with mock.patch.object(ms, "_en_uso", return_value=False):
                self.assertEqual(ms.main(), 0)
            self.assertTrue(
                any(c[0] == "bootout" and et_modelo in c[1] for c in lctl_serv.llamadas),
                lctl_serv.llamadas,
            )
            self.assertFalse(viejo2.exists(), "Al completarse las recargas pendientes, debe retirar el heredado")

    def test_no_hace_bootout_si_el_servicio_se_ocupa_entre_la_comprobacion_y_el_cerrojo(self):
        # Ventana de carrera: el servicio se ocupa entre la comprobación inicial de «ocupado» y la
        # toma del cerrojo. La comprobación se repite dentro del cerrojo, así el plist no se escribe
        # y no hay bootout de un servicio ocupado; la pasada siguiente, ocioso, migra con normalidad.
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)

        et_modelo = f"{rutas.ETIQUETA}.modelo.carrera"
        p_modelo = self._escribir_plist(
            et_modelo,
            [bin_viejo, "/usr/local/bin/mcode-servidor", "--servir-modelo", "carrera", "--puerto", "9999"],
        )
        bytes_modelo = p_modelo.read_bytes()

        llamadas = {"n": 0}

        def ocupado_falso(etiqueta, datos):
            # Primera llamada (fuera del cerrojo): ocioso. Segunda (dentro del cerrojo): el servicio
            # recibió una petición justo antes del cerrojo, así que está ocupado.
            llamadas["n"] += 1
            return llamadas["n"] >= 2

        lctl = _LaunchctlFalso(cargados={et_modelo})
        res = acceso_almacenamiento.migrar_launchagents(
            str(self.agentes),
            acceso_almacenamiento.ruta_ejecutable_heredado(str(self.home)),
            acceso_almacenamiento.ruta_ejecutable(str(self.home)),
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
            esta_ocupado=ocupado_falso,
        )
        self.assertIn(et_modelo, res["pospuestos"])
        self.assertEqual(res["migrados"], [])
        self.assertEqual(p_modelo.read_bytes(), bytes_modelo, "El plist no debe cambiarse")
        self.assertEqual(lctl.llamadas, [], "No debe haber bootout/bootstrap de un servicio ocupado")
        self.assertEqual(llamadas["n"], 2, "Debe comprobar ocupado fuera y dentro del cerrojo")

        # Segunda pasada: el servicio queda ocioso y la migración se completa.
        res2 = acceso_almacenamiento.migrar_launchagents(
            str(self.agentes),
            acceso_almacenamiento.ruta_ejecutable_heredado(str(self.home)),
            acceso_almacenamiento.ruta_ejecutable(str(self.home)),
            ejecutar_launchctl=lctl,
            uid=501,
            esperar=lambda _s: None,
            esta_ocupado=lambda _etiqueta, _datos: False,
        )
        self.assertIn(et_modelo, res2["recargados"])
        self.assertEqual(
            plistlib.loads(p_modelo.read_bytes())["ProgramArguments"][0],
            acceso_almacenamiento.ruta_ejecutable(str(self.home)),
        )

    def test_no_toca_agente_indice_aunque_apunte_al_auxiliar_heredado(self):
        viejo = self._crear_bundle_heredado()
        bin_viejo = str(viejo / "Contents" / "MacOS" / _BIN_HEREDADO)
        p_indice = self._escribir_plist(_AGENTE_INDICE, [bin_viejo, "/usr/local/bin/indice.sh"])
        bytes_antes = p_indice.read_bytes()
        llamadas: list[list[str]] = []

        def lctl(args: list[str]) -> subprocess.CompletedProcess:
            llamadas.append(list(args))
            return subprocess.CompletedProcess(["launchctl", *args], 0, "", "")

        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            firmar=lambda _p: None,
            ejecutar_launchctl=lctl,
            uid=501,
        )
        self.assertEqual(p_indice.read_bytes(), bytes_antes)
        self.assertIn(_AGENTE_INDICE, res["agentes"]["omitidos"])
        self.assertIn(_AGENTE_INDICE, res["agentes"]["en_uso_por"])
        self.assertFalse(res["viejo_retirado"])
        self.assertTrue(viejo.exists())
        self.assertEqual(llamadas, [])

    def test_creacion_desde_cero_compila_un_programa_que_solo_abre_brida(self):
        res = acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            ejecutar_launchctl=lambda a: subprocess.CompletedProcess(["launchctl", *a], 0, "", ""),
            uid=501,
        )
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["accion"], "creado")
        self.assertIsNotNone(res["aviso_permiso"])
        ejec = res["ejecutable"]
        self.assertTrue(os.path.isfile(ejec) and os.access(ejec, os.X_OK))
        ajena = subprocess.run([ejec, "/bin/echo", "brida-ok"], capture_output=True, text=True, timeout=10)
        self.assertEqual((ajena.returncode, ajena.stdout), (77, ""))
        sin_args = subprocess.run([ejec], capture_output=True, text=True, timeout=10)
        self.assertEqual(sin_args.returncode, 64)

    def test_el_auxiliar_anterior_vale_hasta_que_se_migre(self):
        casa = str(self.home)
        self.assertEqual(rutas.acceso_instalado(casa), rutas.acceso(casa), "sin ninguno se espera el vigente")
        anterior, vigente = Path(rutas.acceso_anterior(casa)), Path(rutas.acceso(casa))
        anterior.parent.mkdir(parents=True, exist_ok=True)
        anterior.write_text("#!/bin/sh\nexec \"$@\"\n", encoding="utf-8")
        anterior.chmod(0o755)
        self.assertEqual(rutas.acceso_instalado(casa), str(anterior))
        self.assertTrue(acceso_almacenamiento.diagnosticar_permiso(home=casa)["ok"],
                        "un auxiliar anterior que funciona no es un aviso")
        vigente.parent.mkdir(parents=True, exist_ok=True)
        vigente.write_text("", encoding="utf-8")
        self.assertEqual(rutas.acceso_instalado(casa), str(vigente), "migrado, manda el vigente")

    def test_diagnostico_permiso_y_aviso_en_vigilante(self):
        diag_falta = acceso_almacenamiento.diagnosticar_permiso(home=str(self.home))
        self.assertFalse(diag_falta["ok"])
        self.assertEqual(diag_falta["codigo"], "falta_auxiliar")

        # Crear auxiliar válido y simular falta de permiso de volúmenes (PermissionError).
        acceso_almacenamiento.asegurar_auxiliar(
            home=str(self.home),
            launchagents_dir=str(self.agentes),
            compilar=lambda _src, dst: Path(dst).write_text("#!/bin/sh\nexec \"$@\"\n", encoding="utf-8"),
            firmar=lambda _p: None,
            ejecutar_launchctl=lambda a: subprocess.CompletedProcess(["launchctl", *a], 0, "", ""),
        )
        vol = self.tmp / "vol-prueba"
        vol.mkdir()

        def deniega(_ruta: str) -> str:
            raise PermissionError(1, "Operation not permitted")

        diag_perm = acceso_almacenamiento.diagnosticar_permiso(str(vol), home=str(self.home), sonda=deniega)
        self.assertFalse(diag_perm["ok"])
        self.assertEqual(diag_perm["codigo"], "permiso_volumenes")
        self.assertIn("Acceso almacenamiento", diag_perm["mensaje"])

        # Conexión real con modelos-vigilante.vigilar_permiso_auxiliar (contrato real de estado_troncal:
        # `raiz`/`punto`, nunca `ruta`, y sin suplantar `diagnosticar_permiso`).
        with mock.patch.dict(os.environ, {"HOME": str(self.home)}):
            vg = _cargar_script_bin("modelos-vigilante")

        rutas_sondadas: list[str] = []

        def sonda_denegada(ruta_objetivo: str) -> str:
            rutas_sondadas.append(ruta_objetivo)
            return rutas.NO

        def sonda_permitida(ruta_objetivo: str) -> str:
            rutas_sondadas.append(ruta_objetivo)
            return rutas.SI

        est: dict = {"avisos": {}}
        troncal_conectado = {"estado": "conectado", "raiz": vol, "punto": vol, "motivo": None}
        with mock.patch.object(vg, "H", str(self.home)), \
                mock.patch.object(vg, "notificar", return_value=None), \
                mock.patch.object(rutas, "sonda_lectura", side_effect=sonda_denegada):
            vg.vigilar_permiso_auxiliar(est, troncal_conectado)
        self.assertEqual(rutas_sondadas, [str(vol)], "vigilar_permiso_auxiliar debe sondear la raíz real del troncal")
        self.assertIn("acceso:permiso", est["avisos"])
        self.assertIn("Acceso almacenamiento", est["avisos"]["acceso:permiso"]["texto"])
        self.assertEqual(est["avisos"]["acceso:permiso"]["accion"], "permiso-discos")

        # Caso volumen de red con EPERM en `.brida-volumen`: estado `sin_verificar` y `raiz=None`, `punto=Path`.
        rutas_sondadas.clear()
        est_red: dict = {"avisos": {}}
        troncal_sin_verificar = {"estado": "sin_verificar", "raiz": None, "punto": vol, "motivo": "sin permiso"}
        with mock.patch.object(vg, "H", str(self.home)), \
                mock.patch.object(vg, "notificar", return_value=None), \
                mock.patch.object(rutas, "sonda_lectura", side_effect=sonda_denegada):
            vg.vigilar_permiso_auxiliar(est_red, troncal_sin_verificar)
        self.assertEqual(rutas_sondadas, [str(vol)])
        self.assertIn("acceso:permiso", est_red["avisos"])

        # Cuando macOS concede permiso, la sonda devuelve OK y el aviso se retira.
        rutas_sondadas.clear()
        with mock.patch.object(vg, "H", str(self.home)), \
                mock.patch.object(vg, "notificar", return_value=None), \
                mock.patch.object(rutas, "sonda_lectura", side_effect=sonda_permitida):
            vg.vigilar_permiso_auxiliar(est, troncal_conectado)
        self.assertEqual(rutas_sondadas, [str(vol)])
        self.assertNotIn("acceso:permiso", est["avisos"])

    def test_aislado_falla_cerrado_sin_home_explicito(self):
        with mock.patch.object(rutas, "aislado", lambda: True):
            with self.assertRaises(acceso_almacenamiento.ErrorAuxiliar):
                acceso_almacenamiento.asegurar_auxiliar()


class TestOllamaYLMStudioSinVeto(unittest.TestCase):
    """Ollama entra en el índice de inventario y no quedan exclusiones falsas de Ollama ni LM Studio."""

    def test_ollama_entra_en_indice_de_inventario_y_busqueda(self):
        docs = busqueda_semantica._doc_inventario()
        ids = {d["id"] for d in docs}
        self.assertIn("motor-ollama", ids)
        doc_ollama = next(d for d in docs if d["id"] == "motor-ollama")
        self.assertEqual(doc_ollama["ambito"], "inventario")
        self.assertIn("ollama", doc_ollama["texto"].lower())

        # Búsqueda textual de extremo a extremo sobre el ámbito inventario (sin servicio de embeddings).
        with mock.patch.object(busqueda_semantica, "_url_servicio", lambda: ""):
            res = busqueda_semantica.buscar({
                "consulta": "ollama",
                "ambitos": ["inventario"],
                "limite": 20,
            })
        self.assertIsNone(res["error"], res)
        self.assertEqual(res["modo"], "texto")
        encontrados = [r["id"] for r in res["resultados"]]
        self.assertIn("motor-ollama", encontrados)

    def test_almacenamiento_explorar_e_instalador_sin_veto_falso(self):
        self.assertEqual(almacenamiento.TIPOS["lmstudio"], "LM Studio (externo)")
        self.assertNotIn("no se usa", almacenamiento.TIPOS["lmstudio"].lower())

        req = explorar.validar({
            "version_contrato": 1,
            "proveedor": "hf",
            "operacion": "buscar",
            "filtros_hf": {"apps": ["ollama", "lmstudio"]},
        })
        self.assertEqual(req["fh"]["apps"], ["ollama", "lmstudio"])

        # LM Studio no se instala desde el registro por ser app externa (no por veto falso).
        sal_lm = instalar_motor.propuesta("lmstudio", catalogo={"lmstudio": {"nombre": "LM Studio", "gestion": "registro"}})
        self.assertEqual(sal_lm["estado"], "error")
        self.assertNotIn("excluido por el usuario", sal_lm["error"]["mensaje"].lower())
        self.assertIn("externa", sal_lm["error"]["mensaje"].lower())

        # Ollama CLI oficial sí se propone; una variante .app se rechaza por ser la app, no el motor.
        base_rt = Path(tempfile.mkdtemp(prefix="rt-ollama-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, base_rt, True)
        nvme_rt = base_rt / "nvme"
        runtimes_rt = base_rt / "runtimes"
        dedicados_rt = nvme_rt / "runtimes"
        for d in (nvme_rt, runtimes_rt, dedicados_rt):
            d.mkdir(parents=True, exist_ok=True)
        entrada_cli = dict(motores.registro()["ollama"])
        rmod = type("R", (), {"RUNTIMES": str(runtimes_rt), "RUNTIMES_DEDICADOS": str(dedicados_rt), "NVME": str(nvme_rt)})()
        release = {
            "version": "v0.40.18",
            "asset": "ollama-darwin.tgz",
            "tipo": "github-release",
            "url": "https://github.com/ollama/ollama/releases/download/v0.40.18/ollama-darwin.tgz",
            "sha256": "a" * 64,
            "tam": 180_000_000,
        }
        prop = instalar_motor.propuesta("ollama", catalogo={"ollama": entrada_cli},
                                        fuente=lambda _id: dict(release), rutas_mod=rmod)
        self.assertEqual(prop["estado"], "preparado", prop)


class TestFuenteUnicaAlmacenamiento(unittest.TestCase):
    """almacenamiento_config manda; modalidades y gguf_locales ignoran rutas.env; cambiar actualiza todo."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="fuente-unica-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.home = self.tmp / "home"
        self.cfg_dir = self.home / ".config" / "brida"
        self.cfg_path = self.cfg_dir / "almacenamiento.json"
        self.raices_path = self.cfg_dir / "raices.json"
        self.rutas_env_path = self.home / ".config" / "modelos-locales" / "rutas.env"
        self.vol_a = self.tmp / "vol-a"
        self.vol_b = self.tmp / "vol-b"
        self.vol_viejo = self.tmp / "vol-viejo"
        for vol in (self.vol_a, self.vol_b, self.vol_viejo):
            (vol / "AI" / "huggingface" / "hub").mkdir(parents=True)
            (vol / "AI" / "llama.cpp").mkdir(parents=True)
            (vol / "AI" / "models").mkdir(parents=True)
            (vol / "AI" / "generaciones").mkdir(parents=True)
        # Guardar estado original del módulo `rutas` para restaurarlo en cleanup.
        self._snapshot_rutas = {
            clave: getattr(rutas, clave)
            for clave in (
                "NVME", "ESTADO", "RUNTIMES", "RUNTIMES_DEDICADOS", "HF_HUB", "GENERACIONES",
                "IMAGEN", "COMFYUI", "DEDICADOS_EN_MAC", "RAICES_ERROR", "ESTADO_PARTIDO",
                "CATALOGO_IMAGEN", "LOG_SPLASH", "LOG_COMPARATIVA", "DIR_PROPIO", "PRUEBA",
                "OLLAMA_ROOT", "OLLAMA_MODELS", "OLLAMA_HOME", "OLLAMA_TMP", "OLLAMA_SMOKE",
                "OMLX_ROOT", "OMLX_BASE", "OMLX_SERVE", "OMLX_SSD_CACHE", "OMLX_TMP", "OMLX_SMOKE",
                "SUSHI_ROOT", "SUSHI_HOME", "SUSHI_SERVE", "SUSHI_SMOKE",
                "UZU_ROOT", "UZU_HOME", "UZU_SERVE",
            )
        }
        self.addCleanup(self._restaurar_rutas)

    def _restaurar_rutas(self):
        for clave, valor in self._snapshot_rutas.items():
            setattr(rutas, clave, valor)

    def test_modalidades_y_gguf_locales_ignoran_rutas_env_y_siguen_almacenamiento_config(self):
        # Escribir un rutas.env desfasado apuntando a vol_viejo y un GGUF cebo allí.
        self.rutas_env_path.parent.mkdir(parents=True, exist_ok=True)
        self.rutas_env_path.write_text(
            f'export HF_HUB_CACHE="{self.vol_viejo}/AI/huggingface/hub"\n'
            f'export LLAMA_CACHE="{self.vol_viejo}/AI/llama.cpp"\n'
            f'export MODELOS_LOCALES="{self.vol_viejo}/AI/models"\n',
            encoding="utf-8",
        )
        (self.vol_viejo / "AI" / "llama.cpp" / "cebo-viejo.gguf").write_bytes(b"viejo")
        (self.vol_a / "AI" / "llama.cpp" / "modelo-a.gguf").write_bytes(b"actual-a")

        # Configurar Brida apuntando a vol_a.
        self.cfg_dir.mkdir(parents=True, exist_ok=True)
        self.cfg_path.write_text(json.dumps({
            "version": 1,
            "troncal": {"uuid": "vol-a-id", "nombre": "DiscoA", "ruta": str(self.vol_a)},
            "adicionales": [],
            "protegerDiscoInterno": False,
        }), encoding="utf-8")

        cat_mod = self.tmp / "modalidades.json"
        cat_mod.write_text(json.dumps({
            "_config": {"ref_audio_carpeta": "$MODELOS_LOCALES/../generaciones"},
            "tts": {"motor": "mlx-audio", "ruta": "$HF_HUB_CACHE/modelo-tts", "pesos": "${LLAMA_CACHE}/voz.gguf"},
        }), encoding="utf-8")

        entorno_aislado = {
            "HOME": str(self.home),
            "BRIDA_ALMACENAMIENTO_CONFIG": str(self.cfg_path),
            "BRIDA_CONFIG_DIR": str(self.cfg_dir),
            "LMSTUDIO_HOME": str(self.tmp / "sin-lmstudio"),
        }
        with mock.patch.dict(os.environ, entorno_aislado, clear=False), \
                mock.patch.object(rutas, "aislado", lambda: False):
            # Eliminar posibles variables heredadas en el entorno del test.
            for k in ("HF_HUB_CACHE", "LLAMA_CACHE", "MODELOS_LOCALES", "MODELS_DIRECTORY"):
                os.environ.pop(k, None)
            leido = modalidades.leer_catalogo(str(cat_mod))
            self.assertEqual(leido["tts"]["ruta"], f"{self.vol_a}/AI/huggingface/hub/modelo-tts")
            self.assertEqual(leido["tts"]["pesos"], f"{self.vol_a}/AI/llama.cpp/voz.gguf")
            self.assertEqual(modalidades.ref_audio_carpeta(str(cat_mod)),
                             os.path.realpath(f"{self.vol_a}/AI/generaciones"))

            raices_gguf, _ = gguf_locales._rutas_configuradas()
            rutas_resueltas = {r for _, r in raices_gguf}
            self.assertIn(os.path.realpath(f"{self.vol_a}/AI/llama.cpp"), rutas_resueltas)
            self.assertNotIn(os.path.realpath(f"{self.vol_viejo}/AI/llama.cpp"), rutas_resueltas)
            explorado = gguf_locales.explorar(raices_gguf)
            nombres = [m["nombre"] for m in explorado["modelos"]]
            self.assertIn("modelo-a.gguf", nombres)
            self.assertNotIn("cebo-viejo.gguf", nombres)

    def _simular_volumenes_montados(self, mapa: dict[Path, str]) -> contextlib.ExitStack:
        """Contexto de prueba que hace que carpetas temporales bajo `tmp` actúen como puntos de montaje reales."""
        reales = {os.path.realpath(p): uid for p, uid in mapa.items()}
        ismount_real = os.path.ismount
        uuid_real = almacenamiento_config._uuid_del_volumen

        def _ismount(ruta) -> bool:
            if os.path.realpath(os.fspath(ruta)) in reales:
                return True
            return ismount_real(ruta)

        def _uuid_vol(p: Path) -> str | None:
            pr = Path(os.path.realpath(p))
            for raiz_s, uid in reales.items():
                raiz_v = Path(raiz_s)
                if pr == raiz_v or raiz_v in pr.parents:
                    return uid
            return uuid_real(p)

        montajes_reales = almacenamiento_config.montajes()
        montajes_sim = list(montajes_reales) + [
            {"punto": raiz_s, "tipo": "apfs", "origen": f"/dev/disk-prueba-{idx}", "red": False, "flags": 0}
            for idx, raiz_s in enumerate(reales, 1)
        ]

        stack = contextlib.ExitStack()
        almacenamiento_config._vaciar_cache()
        stack.callback(almacenamiento_config._vaciar_cache)
        stack.enter_context(mock.patch.object(almacenamiento_config, "montajes", return_value=montajes_sim))
        stack.enter_context(mock.patch.object(os.path, "ismount", side_effect=_ismount))
        stack.enter_context(mock.patch.object(Path, "is_mount", lambda p: _ismount(p)))
        stack.enter_context(mock.patch.object(almacenamiento_config, "_uuid_del_volumen", side_effect=_uuid_vol))
        return stack

    def _raices_para(self, vol: Path) -> dict[str, str]:
        raices = {
            "nvme": str(vol / "AI"),
            "hf_hub": str(vol / "AI" / "huggingface" / "hub"),
            "runtimes": str(self.tmp / "runtimes"),
            "generaciones": str(vol / "AI" / "generaciones"),
            "estado": str(self.tmp / "estado"),
        }
        for ruta in raices.values():
            Path(ruta).mkdir(parents=True, exist_ok=True)
        return raices

    def test_cambiar_almacenamiento_actualiza_descargas_lectura_y_rutas_env(self):
        # Vía real conectada a producción (`primera_ejecucion.guardar`) con `almacenamiento.json` preexistente
        # apuntando a vol_a: al cambiar a vol_b se actualizan los 3 archivos juntos sin split-brain.
        self.cfg_dir.mkdir(parents=True, exist_ok=True)
        self.cfg_path.write_text(json.dumps({
            "version": 1,
            "troncal": {"uuid": "uuid-a", "nombre": "DiscoA", "ruta": str(self.vol_a)},
            "adicionales": [],
            "protegerDiscoInterno": False,
        }), encoding="utf-8")
        self.rutas_env_path.parent.mkdir(parents=True, exist_ok=True)
        self.rutas_env_path.write_text(
            '# Comentario del usuario\nexport VARIABLE_PROPIA="conservar"\n'
            f'export HF_HUB_CACHE="{self.vol_viejo}/AI/huggingface/hub"  # nota\n',
            encoding="utf-8",
        )
        (self.vol_a / "AI" / "llama.cpp" / "en-a.gguf").write_bytes(b"a")
        (self.vol_b / "AI" / "llama.cpp" / "en-b.gguf").write_bytes(b"b")
        cat_mod = self.tmp / "modalidades-cambio.json"
        cat_mod.write_text(json.dumps({
            "ocr": {"motor": "mlx-vlm", "ruta": "$HF_HUB_CACHE/modelo-ocr"},
        }), encoding="utf-8")

        raices_a = self._raices_para(self.vol_a)
        raices_b = self._raices_para(self.vol_b)
        lctl = _LaunchctlFalso()

        entorno_aislado = {
            "HOME": str(self.home),
            "BRIDA_ALMACENAMIENTO_CONFIG": str(self.cfg_path),
            "BRIDA_CONFIG_DIR": str(self.cfg_dir),
            "LMSTUDIO_HOME": str(self.tmp / "sin-lmstudio"),
        }
        with self._simular_volumenes_montados({self.vol_a: "uuid-a", self.vol_b: "uuid-b"}), \
                mock.patch.dict(os.environ, entorno_aislado, clear=False), \
                mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.object(rutas, "protege_disco_interno", lambda: False), \
                mock.patch.object(acceso_almacenamiento, "_compilar_por_defecto",
                                  side_effect=lambda _s, dst: Path(dst).write_text("#!/bin/sh\nexec \"$@\"\n", encoding="utf-8")), \
                mock.patch.object(acceso_almacenamiento, "_firmar_por_defecto", return_value=None), \
                mock.patch.object(acceso_almacenamiento, "_launchctl_por_defecto", side_effect=lctl):
            for k in ("HF_HUB_CACHE", "LLAMA_CACHE", "MODELOS_LOCALES", "MODELS_DIRECTORY"):
                os.environ.pop(k, None)

            # 1. Guardar vol_a mediante primera_ejecucion.guardar().
            sal_a = primera_ejecucion.guardar(
                {"confirmado": True, "raices": raices_a},
                ruta_config=str(self.raices_path),
                ruta_rutas_env=str(self.rutas_env_path),
                home_auxiliar=str(self.home),
            )
            self.assertEqual(sal_a["estado"], "ok", sal_a)
            self.assertEqual(rutas.HF_HUB, f"{self.vol_a}/AI/huggingface/hub")
            self.assertEqual(rutas.IMAGEN, f"{self.vol_a}/AI/imagen")
            self.assertEqual(rutas.carpeta_models(), f"{self.vol_a}/AI/models")
            self.assertEqual(modalidades.leer_catalogo(str(cat_mod))["ocr"]["ruta"],
                             f"{self.vol_a}/AI/huggingface/hub/modelo-ocr")
            env_txt_a = self.rutas_env_path.read_text(encoding="utf-8")
            self.assertIn(f'export HF_HUB_CACHE="{self.vol_a}/AI/huggingface/hub"  # nota', env_txt_a)
            self.assertIn('export VARIABLE_PROPIA="conservar"', env_txt_a)
            self.assertEqual(stat.S_IMODE(self.rutas_env_path.stat().st_mode), 0o600)

            # 2. Cambiar a vol_b mediante primera_ejecucion.guardar() con almacenamiento.json preexistente:
            #    almacenamiento.json, raices.json, rutas.env, descargas y lectura cambian juntos (sin split-brain).
            sal_b = primera_ejecucion.guardar(
                {"confirmado": True, "raices": raices_b},
                ruta_config=str(self.raices_path),
                ruta_rutas_env=str(self.rutas_env_path),
                home_auxiliar=str(self.home),
            )
            self.assertEqual(sal_b["estado"], "ok", sal_b)
            cfg_b = json.loads(self.cfg_path.read_text(encoding="utf-8"))
            self.assertEqual(cfg_b["troncal"]["ruta"], str(self.vol_b))
            # Rutas de descarga actualizadas:
            self.assertEqual(rutas.HF_HUB, f"{self.vol_b}/AI/huggingface/hub")
            self.assertEqual(rutas.IMAGEN, f"{self.vol_b}/AI/imagen")
            self.assertEqual(rutas.OLLAMA_MODELS, f"{self.vol_b}/AI/ollama/models")
            _, destino_vis, _ = descargas.resumen_hf({"repo": "org/m", "clasificacion": {"formato": "audio-mlx", "tipo": "audio"}})
            self.assertIn("vol-b/AI/huggingface/hub", destino_vis)
            # Rutas de lectura actualizadas (sin split-brain con almacenamiento.json):
            self.assertEqual(rutas.carpeta_models(), f"{self.vol_b}/AI/models")
            self.assertEqual(modalidades.leer_catalogo(str(cat_mod))["ocr"]["ruta"],
                             f"{self.vol_b}/AI/huggingface/hub/modelo-ocr")
            raices_gguf, _ = gguf_locales._rutas_configuradas()
            nombres_b = [m["nombre"] for m in gguf_locales.explorar(raices_gguf)["modelos"]]
            self.assertIn("en-b.gguf", nombres_b)
            self.assertNotIn("en-a.gguf", nombres_b)
            # rutas.env regenerado al nuevo volumen preservando el contenido del usuario:
            env_txt_b = self.rutas_env_path.read_text(encoding="utf-8")
            self.assertIn(f'export HF_HUB_CACHE="{self.vol_b}/AI/huggingface/hub"  # nota', env_txt_b)
            self.assertIn(f'export LLAMA_CACHE="{self.vol_b}/AI/llama.cpp"', env_txt_b)
            self.assertIn(f'export MODELOS_LOCALES="{self.vol_b}/AI/models"', env_txt_b)
            self.assertIn('export VARIABLE_PROPIA="conservar"', env_txt_b)

    def test_cambiar_de_almacen_conserva_motores_y_modelos_de_este_mac(self):
        casa = str(self.home)
        propia, motores = f"{casa}/cache-propia/hub", f"{casa}/AI/runtimes"
        red, interno = f"{self.vol_a}/AI", f"{casa}/Brida/AI"
        for carpeta in (propia, f"{motores}/llamacpp", interno):
            os.makedirs(carpeta)
        self.raices_path.parent.mkdir(parents=True, exist_ok=True)

        def cambiar(previas, nvme):
            self.raices_path.write_text(json.dumps(previas), encoding="utf-8")
            almacenamiento_config.cambiar_almacenamiento(
                {"nvme": nvme}, config_path=self.cfg_path, raices_path=self.raices_path,
                rutas_env_path=self.rutas_env_path, home=self.home, sincronizar_modulo_rutas=False)
            return json.loads(self.raices_path.read_text(encoding="utf-8"))

        por_defecto = {red: motores, interno: f"{interno}/runtimes"}
        with mock.patch.object(rutas, "runtimes_por_defecto", lambda b, _casa=None: por_defecto[b]):
            # De la red al disco del Mac: la caché propia y los motores siguen; las salidas de la red, no.
            nuevas = cambiar({"nvme": red, "hf_hub": propia, "generaciones": f"{red}/generaciones"}, interno)
            self.assertEqual(nuevas, {"nvme": interno, "hf_hub": propia, "runtimes": motores})
            self.assertIn(f'export HF_HUB_CACHE="{propia}"', self.rutas_env_path.read_text(encoding="utf-8"))
            self.assertEqual(json.loads(self.cfg_path.read_text(encoding="utf-8"))["troncal"]["ruta"], "/")
            # Y a la inversa.
            os.rename(motores, f"{interno}/runtimes")
            self.assertEqual(cambiar({"nvme": interno}, red), {"nvme": red, "runtimes": f"{interno}/runtimes"})
            # Sin motores que perder se usa la carpeta por defecto del almacén nuevo, sin fijarla.
            shutil.rmtree(f"{interno}/runtimes")
            self.assertEqual(cambiar({"nvme": interno}, red), {"nvme": red})

    def test_una_carpeta_de_la_casa_es_el_disco_del_mac(self):
        volumen = almacenamiento_config._volumen_desde_raiz_modelos
        self.assertEqual(volumen(f"{self.home}/AI", self.home), "/")
        self.assertEqual(volumen("/Volumes/Datos/AI", self.home), "/Volumes/Datos")

    def test_rollback_si_falla_la_escritura_de_rutas_env(self):
        # Estado inicial válido en vol_a con los tres archivos.
        raices_a = self._raices_para(self.vol_a)
        raices_b = self._raices_para(self.vol_b)
        almacenamiento_config.cambiar_almacenamiento(
            raices_a,
            config_path=self.cfg_path, raices_path=self.raices_path, rutas_env_path=self.rutas_env_path,
            home=self.home, actualizar_almacenamiento=True, sincronizar_modulo_rutas=False,
        )
        cfg_antes = self.cfg_path.read_bytes()
        raices_antes = self.raices_path.read_bytes()
        env_antes = self.rutas_env_path.read_bytes()

        # Simular un fallo de E/S justo al escribir el tercer archivo (rutas.env).
        original = almacenamiento_config._escribir_atomico_0600

        def falla_en_env(destino: Path, contenido: bytes) -> None:
            if destino == self.rutas_env_path:
                raise OSError("disco lleno simulado")
            original(destino, contenido)

        with mock.patch.object(almacenamiento_config, "_escribir_atomico_0600", side_effect=falla_en_env):
            with self.assertRaises(OSError):
                almacenamiento_config.cambiar_almacenamiento(
                    raices_b,
                    config_path=self.cfg_path, raices_path=self.raices_path, rutas_env_path=self.rutas_env_path,
                    home=self.home, actualizar_almacenamiento=True, sincronizar_modulo_rutas=False,
                )

        # Rollback completo: los tres archivos quedan exactamente como antes.
        self.assertEqual(self.cfg_path.read_bytes(), cfg_antes)
        self.assertEqual(self.raices_path.read_bytes(), raices_antes)
        self.assertEqual(self.rutas_env_path.read_bytes(), env_antes)

    def test_rutas_recargar_recalcula_catalogo_imagen_y_logs(self):
        raices_a = self._raices_para(self.vol_a)
        self.raices_path.parent.mkdir(parents=True, exist_ok=True)
        self.raices_path.write_text(json.dumps(raices_a), encoding="utf-8")
        nuevo_dir_propio = str(self.tmp / "dir-propio-recargado")
        os.makedirs(nuevo_dir_propio, exist_ok=True)
        with mock.patch.object(rutas, "PRUEBA", ""), \
                mock.patch.object(rutas, "DIR_PROPIO", nuevo_dir_propio):
            rutas.recargar(config_path=str(self.raices_path), forzar=True)
            self.assertEqual(rutas.CATALOGO_IMAGEN, os.path.join(nuevo_dir_propio, "modelos-imagen.json"))
            self.assertEqual(rutas.LOG_SPLASH, os.path.join(nuevo_dir_propio, "splash-automatico.log"))
            self.assertEqual(rutas.LOG_COMPARATIVA, os.path.join(nuevo_dir_propio, "comparativa-motores.log"))

    def test_reparar_rutas_prioriza_almacenamiento_config_sobre_rutas_env_desfasado(self):
        # Caso Repro 4: almacenamiento.json y raices apuntan a vol_a (sano), pero rutas.env está desfasado
        # hacia /Volumes/DiscoDesaparecido; modalidades y mlx-entornos deben expandirse desde Brida.
        modelo_ok = self.vol_a / "AI" / "huggingface" / "hub" / "modelo-ok"
        modelo_ok.mkdir(parents=True, exist_ok=True)
        entorno_ok = self.vol_a / "AI" / "huggingface" / "hub" / "entorno-ok"
        entorno_ok.mkdir(parents=True, exist_ok=True)

        cat_mod = self.tmp / "rep-modalidades.json"
        cat_mod.write_text(json.dumps({
            "tts": {"motor": "mlx-audio", "ruta": "$HF_HUB_CACHE/modelo-ok"},
        }), encoding="utf-8")
        mlx_ent = self.tmp / "rep-mlx-entornos.json"
        mlx_ent.write_text(json.dumps({
            "tts": {"ruta": "$HF_HUB_CACHE/entorno-ok"},
        }), encoding="utf-8")
        self.rutas_env_path.parent.mkdir(parents=True, exist_ok=True)
        self.rutas_env_path.write_text(
            'export HF_HUB_CACHE="/Volumes/DiscoDesaparecido/AI/huggingface/hub"\n',
            encoding="utf-8",
        )
        la_dir = self.tmp / "rep-la"
        la_dir.mkdir()
        raices_a = self._raices_para(self.vol_a)
        cfg_a = {
            "version": 1,
            "troncal": {"uuid": "uuid-a", "nombre": "DiscoA", "ruta": str(self.vol_a)},
            "adicionales": [],
            "protegerDiscoInterno": False,
        }
        with self._simular_volumenes_montados({self.vol_a: "uuid-a"}), \
                mock.patch.object(reparar_rutas, "_casa", return_value=str(self.home)):
            diag = reparar_rutas.diagnosticar(
                catalogo_modalidades=str(cat_mod),
                mlx_entornos=str(mlx_ent),
                rutas_env=str(self.rutas_env_path),
                launchagents_dir=str(la_dir),
                raices=raices_a,
                config_almacenamiento=cfg_a,
            )
        self.assertEqual(diag["estado"], "ok")
        self.assertEqual(diag["recuento"][reparar_rutas.MUERTA_VOLUMEN], 0, diag["muertas"])
        rutas_mod = [r["ruta"] for r in diag["rutas"] if r["origen"].startswith("modalidades")]
        self.assertIn(str(modelo_ok), rutas_mod)

        # Respaldo: si no hay configuración de Brida ni raices, cae a rutas.env.
        with mock.patch.object(reparar_rutas, "_casa", return_value=str(self.home)):
            diag_respaldo = reparar_rutas.diagnosticar(
                catalogo_modalidades=str(cat_mod),
                mlx_entornos=str(mlx_ent),
                rutas_env=str(self.rutas_env_path),
                launchagents_dir=str(la_dir),
                raices={},
                config_almacenamiento={},
            )
        self.assertGreater(diag_respaldo["recuento"][reparar_rutas.MUERTA_VOLUMEN], 0)

    def test_primera_ejecucion_guardar_regenera_rutas_env_y_asegura_auxiliar(self):
        raices = {
            "nvme": str(self.vol_a / "AI"),
            "hf_hub": str(self.vol_a / "AI" / "huggingface" / "hub"),
            "runtimes": str(self.tmp / "runtimes"),
            "generaciones": str(self.vol_a / "AI" / "generaciones"),
            "estado": str(self.tmp / "estado"),
        }
        for ruta in raices.values():
            Path(ruta).mkdir(parents=True, exist_ok=True)
        with mock.patch.object(acceso_almacenamiento, "_compilar_por_defecto",
                               side_effect=lambda _s, dst: Path(dst).write_text("#!/bin/sh\nexec \"$@\"\n", encoding="utf-8")), \
                mock.patch.object(acceso_almacenamiento, "_firmar_por_defecto", return_value=None), \
                mock.patch.object(acceso_almacenamiento, "_launchctl_por_defecto",
                                  return_value=subprocess.CompletedProcess(["launchctl"], 0, "", "")), \
                mock.patch.object(rutas, "protege_disco_interno", lambda: False):
            sal = primera_ejecucion.guardar(
                {"confirmado": True, "raices": raices},
                ruta_config=str(self.raices_path),
                ruta_rutas_env=str(self.rutas_env_path),
                home_auxiliar=str(self.home),
            )
        self.assertEqual(sal["estado"], "ok", sal)
        self.assertTrue(self.rutas_env_path.is_file())
        self.assertIn(f'export HF_HUB_CACHE="{self.vol_a}/AI/huggingface/hub"',
                      self.rutas_env_path.read_text(encoding="utf-8"))
        self.assertTrue(os.path.isfile(acceso_almacenamiento.ruta_ejecutable(str(self.home))))
        self.assertTrue(any(a.get("aviso") == "permiso_volumenes" for a in sal["avisos"]))

    def test_primera_ejecucion_guardar_revierte_raices_si_falla_rutas_env(self):
        raices_a = {
            "nvme": str(self.vol_a / "AI"),
            "hf_hub": str(self.vol_a / "AI" / "huggingface" / "hub"),
            "runtimes": str(self.tmp / "runtimes"),
            "generaciones": str(self.vol_a / "AI" / "generaciones"),
            "estado": str(self.tmp / "estado"),
        }
        raices_b = {
            "nvme": str(self.vol_b / "AI"),
            "hf_hub": str(self.vol_b / "AI" / "huggingface" / "hub"),
            "runtimes": str(self.tmp / "runtimes"),
            "generaciones": str(self.vol_b / "AI" / "generaciones"),
            "estado": str(self.tmp / "estado"),
        }
        for ruta in (*raices_a.values(), *raices_b.values()):
            Path(ruta).mkdir(parents=True, exist_ok=True)
        with mock.patch.object(rutas, "protege_disco_interno", lambda: False):
            sal_a = primera_ejecucion.guardar(
                {"confirmado": True, "raices": raices_a},
                ruta_config=str(self.raices_path),
                ruta_rutas_env=str(self.rutas_env_path),
            )
            self.assertEqual(sal_a["estado"], "ok", sal_a)
            raices_antes = self.raices_path.read_bytes()
            env_antes = self.rutas_env_path.read_bytes()

            real_escribir = almacenamiento_config._escribir_atomico_0600

            def _fallar_env(destino, contenido):
                if Path(destino) == self.rutas_env_path:
                    raise OSError("disco de rutas.env lleno")
                return real_escribir(destino, contenido)

            with mock.patch.object(almacenamiento_config, "_escribir_atomico_0600", side_effect=_fallar_env):
                sal_b = primera_ejecucion.guardar(
                    {"confirmado": True, "raices": raices_b},
                    ruta_config=str(self.raices_path),
                    ruta_rutas_env=str(self.rutas_env_path),
                )
        self.assertEqual(sal_b["estado"], "error")
        self.assertEqual(self.raices_path.read_bytes(), raices_antes)
        self.assertEqual(self.rutas_env_path.read_bytes(), env_antes)


if __name__ == "__main__":
    unittest.main()
