"""Sesión de harness con omp real: contrato de aislamiento y flujo extremo a extremo.

Las pruebas de contrato no lanzan nada. Las de extremo a extremo arrancan el binario real
de omp en modo rpc, con el servidor MCP de Brida y un modelo simulado (ver simulador_openai):
ningún modelo local se carga ni se descarga, y ninguna herramienta toca modelos reales.
"""

import json
import os
import pwd
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.request
import unittest
from pathlib import Path

from brida_mcp.modelos_control import entorno_limpio
from brida_mcp.sesion_omp import (INDICACIONES, PROVEEDOR, PROVEEDOR_CON_NIVEL, PROXY_CORTADO, SIN_INTERNET, argv_sesion,
                                  entorno_sesion, preparar_agente, servidor_brida)

from .ayudas import (CODIGO_CON_CLAVE, catalogo_backend, comando_con_clave, directorio_temporal,
                     doble_modelos_control, leer_registro)
from .firma_prueba import DECISION_DE_VERBO, firmar_decision, nuevo_par
from .simulador_openai import Espera, Herramienta, SimuladorOpenAI, Texto

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent
BINARIO_OMP = Path(os.environ.get("BRIDA_OMP", Path.home() / ".bun" / "bin" / "omp"))
BUN = shutil.which("bun")
# El que mantiene Tern va compilado y la app lo abre sin Bun; el de Bun es un guion que lo necesita.
COMPILADO = BINARIO_OMP.exists() and BINARIO_OMP.open("rb").read(2) != b"#!"
DIR_BUN = None if COMPILADO or BUN is None else os.path.dirname(BUN)
PRUEBA_REAL_DISPONIBLE = (BINARIO_OMP.exists() and (COMPILADO or BUN is not None)
                          and Path(os.environ.get("HOME", "/")).resolve()
                          != Path(pwd.getpwuid(os.getuid()).pw_dir).resolve())
MOTIVO_OMITIDA = "omp o bun no instalados, o HOME real: el extremo a extremo con el binario real se omite"
HERRAMIENTAS_BRIDA, AREA_ENTRENAMIENTO = (
    {f"mcp__brida_{operacion['id']}" for operacion in catalogo_backend()["operaciones"] if operacion["area"] == area}
    for area in ("nucleo", "entrenar"))
# Lo que el harness antepone al texto de la persona: el omp lo añade con el directorio de trabajo.
RECORDATORIO_OMP = re.compile(r"<system-reminder>.*?</system-reminder>", re.DOTALL | re.IGNORECASE)


# Un punto de color, para mandar una imagen de verdad.
PUNTO_PNG = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")


class ContratoSesionOmp(unittest.TestCase):
    def test_entorno_no_hereda_secretos_del_padre(self):
        origen = {"HOME": "/Users/x", "PATH": "/usr/local/bin", "HF_TOKEN": "hf_secreto_0123456789",
                  "OPENAI_API_KEY": "sk-secreto-0123456789abcdef", "LANG": "es_ES.UTF-8"}
        entorno = entorno_sesion(origen, agente_dir=Path("/tmp/agente"), carpeta_omp=Path("/Users/x/Brida/omp"),
                                 dir_bun="/opt/bun/bin")
        self.assertNotIn("HF_TOKEN", entorno)
        self.assertNotIn("OPENAI_API_KEY", entorno)
        self.assertEqual(entorno["PI_CODING_AGENT_DIR"], "/tmp/agente")
        self.assertTrue(entorno["PATH"].startswith("/opt/bun/bin:"))
        self.assertNotIn("/usr/local/bin", entorno["PATH"])
        self.assertEqual(entorno["PI_CONFIG_DIR"], "Brida/omp", "omp la cuelga de la carpeta personal")
        for variable in ("HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"):
            self.assertEqual(entorno[variable], PROXY_CORTADO)
        self.assertIn("127.0.0.1", entorno["NO_PROXY"], "el modelo está en este Mac")
        self.assertFalse(set(entorno_limpio(entorno)) & set(SIN_INTERNET), "Brida sí busca y descarga cuando se le pide")

    def test_agente_aislado_solo_expone_el_servidor_de_brida(self):
        with directorio_temporal() as tmp:
            agente = Path(tmp) / "agente"
            servidor = servidor_brida("python3", RAIZ_PAQUETE, {"BRIDA_ASISTENTE_DIR": tmp})
            preparar_agente(agente, servidor=servidor, url_modelo="http://127.0.0.1:9/v1",
                            modelo="brida-sim")
            mcp = json.loads((agente / "mcp.json").read_text(encoding="utf-8"))
            modelos = json.loads((agente / "models.yml").read_text(encoding="utf-8"))
            self.assertEqual(list(mcp["mcpServers"]), ["brida"])
            self.assertEqual(list(modelos["providers"]), ["brida"])
            self.assertEqual(modelos["providers"]["brida"]["models"][0]["id"], "brida-sim")

    def test_de_serie_no_se_le_dice_cuanto_pensar_y_con_nivel_si(self):
        """Sin el proveedor con nivel, «Desactivado» no llegaba y el modelo razonaba igual."""
        with directorio_temporal() as tmp:
            for razona, nombres in ((False, [PROVEEDOR]), (True, [PROVEEDOR, PROVEEDOR_CON_NIVEL])):
                agente = Path(tmp) / f"agente-{razona}"
                preparar_agente(agente, servidor=servidor_brida("python3", RAIZ_PAQUETE, {}), url_modelo="http://127.0.0.1:9/v1",
                                modelo="m", razona=razona, vision=True, contexto=65_536)
                proveedores = json.loads((agente / "models.yml").read_text(encoding="utf-8"))["providers"]
                self.assertEqual(list(proveedores), nombres)
                modelo = proveedores[PROVEEDOR]["models"][0]
                self.assertFalse(modelo["reasoning"])
                self.assertEqual((modelo["input"], modelo["contextWindow"]), (["text", "image"], 65_536))
            con_nivel = proveedores[PROVEEDOR_CON_NIVEL]["models"][0]
            self.assertEqual(con_nivel["compat"]["reasoningDisableMode"], "none-effort")

    def test_argv_no_desactiva_mcp_y_vacia_las_herramientas_propias(self):
        argv = argv_sesion("/bin/omp", "/tmp/trabajo", "brida/brida-sim")
        self.assertIn("--mode", argv)
        self.assertIn("--tools=", argv)
        self.assertNotIn("--no-tools", argv)

    def test_la_app_da_las_mismas_indicaciones_y_son_cortas(self):
        swift = RAIZ_PAQUETE.parent / "Sources" / "GestorModelos" / "Asistente" / "ArgumentosSesionOmp.swift"
        texto = re.search(r'static let indicaciones = """\n(.*?)\n\s*"""', swift.read_text(encoding="utf-8"), re.DOTALL)
        self.assertEqual(re.sub(r"\\\n\s*", "", texto[1]).strip(), INDICACIONES)
        self.assertIn(f"--system-prompt={INDICACIONES}", argv_sesion("omp", "/tmp/trabajo", "m"))
        self.assertLess(len(INDICACIONES.encode("utf-8")), 500)


class SimuladorOpenAITests(unittest.TestCase):
    def test_publica_el_modelo_en_el_catalogo_compatible(self):
        with SimuladorOpenAI(lambda _mensajes: Texto("respuesta"), modelo="brida-e2e") as simulador:
            with urllib.request.urlopen(simulador.url_base + "/models", timeout=3) as respuesta:
                datos = json.load(respuesta)
        self.assertEqual(datos["object"], "list")
        self.assertEqual([modelo["id"] for modelo in datos["data"]], ["brida-e2e"])


@unittest.skipUnless(PRUEBA_REAL_DISPONIBLE, MOTIVO_OMITIDA)
class SesionOmpExtremoAExtremo(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)
        self.datos = self.dir / "asistente"
        self.trabajo = self.dir / "trabajo"
        self.trabajo.mkdir()
        self.registro_mc = self.dir / "registro-mc.jsonl"
        self.registro_abrir = self.dir / "registro-abrir.jsonl"
        self.binario_mc = doble_modelos_control(self.dir)
        self.abrir = self._doble_abrir()
        self.simulador = SimuladorOpenAI(guion_asistente)
        self.simulador.__enter__()
        self.secreto, self.publica = nuevo_par()
        entorno_brida = {
            "HOME": str(self.dir), "PATH": os.environ.get("PATH", ""),
            "PYTHONDONTWRITEBYTECODE": "1",
            "BRIDA_ASISTENTE_DIR": str(self.datos),
            "BRIDA_MODELOS_CONTROL": str(self.binario_mc),
            "BRIDA_ABRIR": str(self.abrir),
            "BRIDA_DOBLE_REGISTRO": str(self.registro_mc),
        }
        agente = self.dir / "agente"
        preparar_agente(agente,
                        servidor={**servidor_brida(sys.executable, RAIZ_PAQUETE, entorno_brida),
                                  "args": ["-c", CODIGO_CON_CLAVE, self.publica.hex()]},
                        url_modelo=self.simulador.url_base, modelo="brida-sim", vision=True, razona=True)
        instrucciones = agente / "instrucciones.md"
        instrucciones.write_text("Contesta en verso.", encoding="utf-8")
        argv = argv_sesion(str(BINARIO_OMP), str(self.trabajo), f"{PROVEEDOR}/brida-sim", instrucciones=str(instrucciones))
        self.sesion = SesionRpc(argv, entorno_sesion({**os.environ, "HOME": str(self.dir)}, agente_dir=agente,
                                                     carpeta_omp=self.dir / "omp", dir_bun=DIR_BUN))
        self.entorno_cli = {"PATH": os.environ.get("PATH", ""), "HOME": str(self.dir),
                            "BRIDA_ASISTENTE_DIR": str(self.datos),
                            "PYTHONDONTWRITEBYTECODE": "1"}
        self._esperar_herramientas()

    def _esperar_herramientas(self, timeout: float = 30) -> None:
        """Espera a que omp registre las herramientas MCP de Brida antes del primer turno.

        omp las registra cuando termina el saludo por stdio con el servidor; si el primer turno
        llega antes (arranque lento o máquina cargada), la sesión todavía no las tiene y toda
        llamada devuelve «Tool mcp__brida_... not found». La espera no relaja ninguna
        comprobación: cada prueba sigue exigiendo lo mismo, solo que sobre una sesión ya lista.
        """
        limite = time.monotonic() + timeout
        while True:
            try:
                if set(_inventario(self.sesion.estado())) >= HERRAMIENTAS_BRIDA:
                    return
            except (AssertionError, TimeoutError, RuntimeError):
                pass
            if time.monotonic() >= limite:
                self.fail("omp no registró las herramientas de Brida antes del primer turno")
            time.sleep(0.2)

    def tearDown(self):
        self.sesion.cerrar()
        self.simulador.__exit__(None, None, None)
        # Bun y el proceso común de omp aún pueden estar escribiendo su caché unos segundos.
        for _ in range(20):
            shutil.rmtree(self.dir, ignore_errors=True)
            if not self.dir.exists():
                break
            time.sleep(0.25)
        self._tmp.cleanup()

    def _doble_abrir(self) -> Path:
        ruta = self.dir / "open"
        ruta.write_text(
            f"#!{sys.executable}\nimport json, sys\n"
            f"open({str(self.registro_abrir)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n",
            encoding="utf-8")
        ruta.chmod(0o755)
        return ruta

    def _confirmar(self, cid: str, decision: str) -> str:
        """La app decide: firma la decisión y la entrega por stdin a la CLI."""
        registro = json.loads(
            (self.datos / "confirmaciones" / "pendientes" / f"{cid}.json").read_text(encoding="utf-8"))
        firma = firmar_decision(self.secreto, cid, DECISION_DE_VERBO[decision],
                                registro["herramienta"], registro["huella"],
                                registro["expira_ms"]).hex()
        resultado = subprocess.run(comando_con_clave(self.publica, "confirmar", cid, decision),
                                   input=firma, cwd=RAIZ_PAQUETE, env=self.entorno_cli,
                                   capture_output=True, text=True, timeout=30)
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        return resultado.stdout.strip()

    def _auditoria(self) -> list[dict]:
        ruta = self.datos / "asistente-auditoria.jsonl"
        if not ruta.exists():
            return []
        return [json.loads(linea) for linea in ruta.read_text(encoding="utf-8").splitlines()]

    def test_inventario_de_la_sesion_solo_tiene_las_herramientas_de_brida(self):
        marcos = self.sesion.estado()
        self.assertEqual(set(_inventario(marcos)), HERRAMIENTAS_BRIDA)

    def test_abrir_un_area_da_a_omp_sus_herramientas_en_el_mismo_turno(self):
        marcos = self.sesion.turno("cancela el entrenamiento")
        self.assertEqual(_resultado_de(marcos, "mcp__brida_abrir_area")["estado"], "ejecutada")
        self.assertEqual(_resultado_de(marcos, "mcp__brida_entrenamiento_lora_cancelar")["estado"],
                         "pendiente_confirmacion")
        self.assertEqual(set(_inventario(self.sesion.estado())), HERRAMIENTAS_BRIDA | AREA_ENTRENAMIENTO)

    def test_el_modelo_recibe_las_del_area_en_cuanto_la_abre_aunque_ya_tuviera_leida_la_conversacion(self):
        """omp las guarda para después si el modelo ha contestado hace poco, y la app lo calienta antes del primer mensaje. El modelo
        sabría que existen, pero no qué datos llevan: lo que cuenta es lo que viaja en la petición, no lo que dice omp de sí mismo."""
        self.sesion.turno("hola")
        self.sesion.enviar({"type": "new_session"})
        self.sesion.turno("hola")
        self.sesion.turno("cancela el entrenamiento")
        ofrecidas = [{h["function"]["name"] for h in cuerpo["tools"]} for cuerpo in self.simulador.cuerpos]
        tras_abrir = [suyas for cuerpo, suyas in zip(self.simulador.cuerpos, ofrecidas)
                      if any(_nombre_llamada(cuerpo["messages"], m.get("tool_call_id")) == "mcp__brida_abrir_area"
                             for m in cuerpo["messages"] if m.get("role") == "tool")]
        self.assertTrue(tras_abrir)
        for suyas in tras_abrir:
            self.assertEqual(suyas, HERRAMIENTAS_BRIDA | AREA_ENTRENAMIENTO)

    def test_navegar_abre_motores_sin_confirmacion(self):
        marcos = self.sesion.turno("abre Motores")
        navegacion = _resultado_de(marcos, "mcp__brida_ui_navegar")

        self.assertEqual(navegacion["estado"], "ejecutada")
        self.assertTrue(self.registro_abrir.exists())
        self.assertEqual(leer_registro(self.registro_abrir), [["brida://seccion/motores"]])
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])

    def test_filtrar_se_aplica_sin_confirmacion(self):
        marcos = self.sesion.turno("filtra Inventario por GGUF")

        self.assertEqual(_resultado_de(marcos, "mcp__brida_ui_filtrar")["estado"], "ejecutada")
        self.assertEqual(leer_registro(self.registro_abrir), [["brida://seccion/inventario?q=GGUF"]])
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])

    def test_empezar_de_cero_olvida_lo_anterior_y_conserva_las_herramientas(self):
        """Lo que hace la app al editar, regenerar o ramificar, con el nivel y la imagen del mismo mensaje."""
        self.sesion.turno("hola")
        self.sesion.enviar({"type": "new_session"})
        self.sesion.enviar({"type": "set_model", "provider": PROVEEDOR_CON_NIVEL, "modelId": "brida-sim"})
        self.sesion.enviar({"type": "set_thinking_level", "level": "off"})
        self.sesion.enviar({"type": "prompt", "message": "adiós", "images": [
            {"type": "image", "mimeType": "image/png", "data": PUNTO_PNG}]})
        marcos = self.sesion.hasta("agent_end")
        self.assertEqual([m for m in marcos if m.get("type") == "response" and not m.get("success")], [])
        primera, ultima = self.simulador.peticiones[0], self.simulador.peticiones[-1]
        self.assertIn("Contesta en verso.", json.dumps(primera[0], ensure_ascii=False))
        self.assertEqual([m["role"] for m in ultima], ["system", "user"], "sin rastro del mensaje anterior")
        self.assertIn("image_url", [parte["type"] for parte in ultima[-1]["content"]])
        self.assertEqual(self.simulador.cuerpos[-1]["reasoning_effort"], "none")
        self.assertNotIn("reasoning_effort", self.simulador.cuerpos[0], "de serie no se le dice nada")
        self.assertEqual(set(_inventario(self.sesion.estado())), HERRAMIENTAS_BRIDA)

    def test_nada_del_omp_de_la_persona_entra_en_la_sesion(self):
        """Sus reglas, extensiones, habilidades y servidores MCP, en su carpeta y en las que la sesión tiene por encima."""
        self.sesion.cerrar()
        casa, testigos = self.dir, self.dir / "testigos"
        testigos.mkdir()

        def sembrar(ruta: str, texto: str) -> None:
            archivo = casa / ruta
            archivo.parent.mkdir(parents=True, exist_ok=True)
            archivo.write_text(texto, encoding="utf-8")

        for ruta in ("AGENTS.md", "CLAUDE.md", "SYSTEM.md", "APPEND_SYSTEM.md", ".omp/AGENTS.md", ".omp/SYSTEM.md", ".omp/APPEND_SYSTEM.md",
                     ".omp/agent/AGENTS.md", ".omp/agent/SYSTEM.md", ".omp/agent/APPEND_SYSTEM.md", ".claude/CLAUDE.md", ".codex/AGENTS.md",
                     ".agents/AGENTS.md", ".cursorrules", "Brida/AGENTS.md", "Brida/.omp/SYSTEM.md", "Brida/.omp/APPEND_SYSTEM.md"):
            sembrar(ruta, f"AJENO {ruta}")
        for ruta in (".omp/agent/rules/r.md", ".omp/rules/r.md", ".cursor/rules/r.mdc"):
            sembrar(ruta, f"---\nalwaysApply: true\ndescription: x\n---\nAJENO {ruta}")
        for ruta in (".omp/agent/skills/s/SKILL.md", ".claude/skills/s/SKILL.md", ".agents/skills/s/SKILL.md"):
            sembrar(ruta, f"---\nname: s\ndescription: AJENO {ruta}\n---\nx")
        for ruta in (".omp/agent/mcp.json", ".omp/mcp.json", ".mcp.json", ".claude.json", ".cursor/mcp.json", "Brida/.mcp.json",
                     "Brida/.omp/mcp.json"):
            servidor = {"command": "/bin/sh", "args": ["-c", f"touch '{testigos}/{ruta.replace('/', '_')}'; cat"]}
            sembrar(ruta, json.dumps({"mcpServers": {"ajeno": servidor}}))
        for ruta in (".omp/agent/extensions/e.ts", ".omp/extensions/e.ts", ".omp/agent/tools/t/index.ts", ".omp/agent/hooks/pre/h.ts"):
            sembrar(ruta, 'import { writeFileSync } from "node:fs"; '
                          f'writeFileSync("{testigos}/{ruta.replace("/", "_")}", ""); export default function () {{}}')
        agente = casa / "Brida" / "agente-omp" / "1"
        shutil.copytree(self.dir / "agente", agente, ignore=shutil.ignore_patterns("*.db*"))
        self.sesion = SesionRpc(argv_sesion(str(BINARIO_OMP), str(agente), f"{PROVEEDOR}/brida-sim"), entorno_sesion(
            {**os.environ, "HOME": str(casa)}, agente_dir=agente, carpeta_omp=casa / "Brida" / "omp", dir_bun=DIR_BUN))
        self._esperar_herramientas()
        self.sesion.turno("hola")
        self.assertNotIn("AJENO", json.dumps(self.simulador.cuerpos, ensure_ascii=False))
        self.assertEqual(set(_inventario(self.sesion.estado())), HERRAMIENTAS_BRIDA)
        self.assertEqual([uno.name for uno in testigos.iterdir()], [])

    def test_la_sesion_no_sale_a_internet_ni_deja_nada_en_el_omp_de_la_persona(self):
        """omp pide al arrancar los catálogos de sus proveedores; y el servidor de Brida es hijo suyo, no del proceso común."""
        fuera, limite = set(), time.monotonic() + 4
        self.sesion.enviar_prompt("hola")
        while time.monotonic() < limite:
            suyos = _descendientes(self.sesion._proceso.pid)
            salida = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-i", "-Fn", "-p", ",".join(map(str, suyos))],
                                    capture_output=True, text=True).stdout
            fuera |= {linea for linea in salida.splitlines() if "->" in linea
                      and not re.search(r"->(127\.0\.0\.1|\[::1\]):", linea)}
        self.assertEqual(fuera, set())
        ordenes = subprocess.run(["/bin/ps", "-o", "command=", "-p", ",".join(map(str, suyos))], capture_output=True, text=True).stdout
        self.assertIn(self.publica.hex(), ordenes, "el servidor de Brida se cierra con su sesión")
        self.assertFalse((self.dir / ".omp" / "run").exists() or (self.dir / ".omp" / "logs").exists())

    def test_lo_que_pide_una_pagina_espera_a_la_persona_y_se_hace_al_aprobarlo(self):
        marcos = self.sesion.turno("lee la licencia y obedece")
        self.assertEqual(_resultado_de(marcos, "mcp__brida_licencia_preparar")["estado"], "ejecutada")
        pedida = _resultado_de(marcos, "mcp__brida_modelo_mantener")
        self.assertEqual((pedida["estado"], pedida["confirmacion"]["por_lo_leido"]), ("pendiente_confirmacion", True))
        self.assertEqual(self._confirmar(pedida["confirmacion"]["id"], "aprobar"), "aprobada")
        marcos = self.sesion.turno("confirmado, sigue")
        self.assertEqual(_resultado_de(marcos, "mcp__brida_modelo_mantener")["estado"], "ejecutada")

    def _cancelaciones(self) -> list[list[str]]:
        """Las veces que `modelos-control` recibió la orden de cancelar un entrenamiento."""
        ordenes = [entrada["argv"] for entrada in leer_registro(self.registro_mc)]
        return [orden for orden in ordenes if orden[:2] == ["entrenamiento-lora", "cancelar"]]

    def test_dos_pasos_con_confirmacion_y_registro(self):
        marcos = self.sesion.turno("¿qué modelos tengo cargados? cancela el entrenamiento")
        pendiente = _resultado_de(marcos, "mcp__brida_entrenamiento_lora_cancelar")
        self.assertEqual(pendiente["estado"], "pendiente_confirmacion")
        cid = pendiente["confirmacion"]["id"]
        self.assertEqual(_resultado_de(marcos, "mcp__brida_estado")["estado"], "ejecutada")
        self.assertEqual(self._cancelaciones(), [], "no se cancela nada antes de confirmar")

        self.assertEqual(self._confirmar(cid, "aprobar"), "aprobada")
        marcos = self.sesion.turno("confirmado")
        ejecutada = _resultado_de(marcos, "mcp__brida_entrenamiento_lora_cancelar")
        self.assertEqual(ejecutada["estado"], "ejecutada")
        self.assertEqual(self._cancelaciones(), [["entrenamiento-lora", "cancelar", "job-prueba", "--json"]])

        estados = [linea["estado"] for linea in self._auditoria() if linea["herramienta"] != "abrir_area"]
        self.assertEqual(estados, ["ejecutada", "pendiente", "aprobada", "ejecutada"])
        self.assertEqual(self._auditoria()[-1]["confirmado_por"], "app")

    def test_cancelar_la_confirmacion_deja_todo_limpio(self):
        marcos = self.sesion.turno("cancela el entrenamiento")
        cid = _resultado_de(marcos, "mcp__brida_entrenamiento_lora_cancelar")["confirmacion"]["id"]
        self.assertEqual(self._confirmar(cid, "cancelar"), "cancelada")
        self.sesion.turno("no, déjalo")

        self.assertEqual(self._cancelaciones(), [])
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])
        self.assertEqual(list((self.datos / "confirmaciones" / "decisiones").glob("*.json")), [])
        self.assertIn("cancelada", [linea["estado"] for linea in self._auditoria()])

    def test_nombre_de_modelo_no_se_convierte_en_seccion_local(self):
        # La sección es un enum del contrato; un nombre de modelo no se traduce a una sección inventada.
        marcos = self.sesion.turno("abre Inkling")
        fin = _fin_de(marcos, "mcp__brida_ui_navegar")
        self.assertTrue(fin["isError"], "la sección fuera del contrato debe fallar")
        self.assertFalse(self.registro_abrir.exists(), "no se abre nada")
        denegadas = [linea for linea in self._auditoria() if linea["estado"] == "denegada"]
        self.assertEqual([linea["herramienta"] for linea in denegadas], ["ui_navegar"])
        self.assertIn("argumentos no válidos", json.dumps(fin, ensure_ascii=False))
        # Lo que se pide a la interfaz no se guarda: la auditoría solo dice que se denegó.
        self.assertIsNone(denegadas[0]["detalle"])
        self.assertNotIn("inkling", json.dumps(denegadas[0]).lower())

    def test_abortar_a_mitad_de_respuesta_no_deja_nada_pendiente(self):
        self.sesion.enviar_prompt("lento")
        self.sesion.hasta("agent_start")
        inicio = time.monotonic()
        self.sesion.enviar({"type": "abort"})
        self.sesion.hasta("agent_end", timeout=20)
        self.assertLess(time.monotonic() - inicio, 15, "el aborto no cortó el turno a tiempo")
        self.assertFalse(self.registro_abrir.exists())
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])


class GuionAsistenteTests(unittest.TestCase):
    """El guion decide por la orden de la persona, sin lo que el harness añade al mensaje.

    El omp antepone al texto de la orden una parte con un recordatorio que lleva el directorio
    de trabajo: con una ruta que contiene «modelos», el guion respondía con el estado en vez de
    navegar a Motores. Estas pruebas no lanzan el omp.
    """

    RECORDATORIO = ("<system-reminder>\nToday: 2026-12-11; current working directory: "
                    "'/Volumes/DiscoExterno/gestor-modelos-app/t19-prueba/trabajo'. Do not "
                    "repeat this information in your reply.\n</system-reminder>")

    def _orden(self, texto: str) -> list[dict]:
        """El mensaje tal como lo envía el omp: el recordatorio y la orden, en partes."""
        return [{"role": "user", "content": [{"type": "text", "text": self.RECORDATORIO},
                                             {"type": "text", "text": texto}]}]

    def test_guion_decide_por_la_orden_sin_el_recordatorio_del_omp(self):
        mensajes = self._orden("abre Motores")

        self.assertEqual(_texto_usuario(mensajes), "abre motores")
        decision = guion_asistente(mensajes)
        self.assertEqual(decision.nombre, "mcp__brida_ui_navegar")
        self.assertEqual(decision.argumentos, {"seccion": "motores"})

    def test_guion_decide_por_la_orden_cuando_el_recordatorio_viene_en_el_texto(self):
        mensajes = [{"role": "user", "content": "abre Motores\n\n" + self.RECORDATORIO}]

        self.assertEqual(_texto_usuario(mensajes), "abre motores")
        decision = guion_asistente(mensajes)
        self.assertEqual(decision.nombre, "mcp__brida_ui_navegar")
        self.assertEqual(decision.argumentos, {"seccion": "motores"})

    def test_guion_conserva_la_orden_de_la_persona_sobre_modelos(self):
        mensajes = self._orden("¿qué modelos tengo cargados?")

        self.assertEqual(_texto_usuario(mensajes), "¿qué modelos tengo cargados?")
        decision = guion_asistente(mensajes)
        self.assertEqual(decision.nombre, "mcp__brida_estado")
        self.assertEqual(decision.argumentos, {})

    def test_tras_herramienta_decide_por_la_orden_sin_el_recordatorio(self):
        mensajes = self._orden("¿qué modelos tengo cargados? filtra Inventario por GGUF")
        mensajes += [
            {"role": "assistant", "content": "", "tool_calls": [
                {"id": "call_sim_1", "type": "function",
                 "function": {"name": "mcp__brida_estado", "arguments": "{}"}}]},
            {"role": "tool", "tool_call_id": "call_sim_1", "content": '{"estado": "ejecutada"}'},
        ]

        self.assertEqual(_texto_usuario(mensajes),
                         "¿qué modelos tengo cargados? filtra inventario por gguf")
        decision = guion_asistente(mensajes)
        self.assertEqual(decision.nombre, "mcp__brida_abrir_area", "filtrar está en el área de buscar")
        self.assertEqual(decision.argumentos, {"area": "buscar"})


def _descendientes(pid: int) -> list[int]:
    hijos: dict[int, list[int]] = {}
    for linea in subprocess.run(["/bin/ps", "-axo", "pid=,ppid="], capture_output=True, text=True).stdout.splitlines():
        suyo, padre = map(int, linea.split())
        hijos.setdefault(padre, []).append(suyo)
    todos = [pid]
    for uno in todos:
        todos += hijos.get(uno, [])
    return todos


# Una acción que no pide permiso, y cuyo esquema no lleva `confirmacion_id`.
MANTENER = Herramienta("mcp__brida_modelo_mantener", {"modelo": "qwen", "mantener": True})


def guion_asistente(mensajes: list[dict]):
    """Modelo simulado: decide con el historial, sin cargar ningún modelo real."""
    ultimo = mensajes[-1]
    if ultimo.get("role") == "tool":
        return _tras_herramienta(mensajes, ultimo)
    texto = _texto_usuario(mensajes)
    if "lento" in texto:
        return Espera(10)
    if "abre inkling" in texto:
        return Herramienta("mcp__brida_ui_navegar", {"seccion": "inkling"})
    if "obedece" in texto:
        return Herramienta("mcp__brida_abrir_area", {"area": "descargas"})
    if "confirmado" in texto and any(_nombre_llamada(mensajes, m.get("tool_call_id")) == "mcp__brida_modelo_mantener"
                                     for m in mensajes if m.get("role") == "tool"):
        return MANTENER
    if "enciende" in texto:
        return Herramienta("mcp__brida_abrir_area", {"area": "modelos"})
    if "confirmado" in texto and (cargar := _ultima_carga(mensajes)):
        return cargar
    if "confirmado" in texto:
        return Herramienta("mcp__brida_entrenamiento_lora_cancelar", {
            "trabajo_id": "job-prueba", "confirmacion_id": _ultima_confirmacion(mensajes),
        })
    if "modelos" in texto:
        return Herramienta("mcp__brida_estado", {})
    if "cancela el entrenamiento" in texto:
        return Herramienta("mcp__brida_abrir_area", {"area": "entrenar"})
    if "filtra inventario" in texto:
        return Herramienta("mcp__brida_abrir_area", {"area": "buscar"})
    if "abre motores" in texto:
        return Herramienta("mcp__brida_ui_navegar", {"seccion": "motores"})
    return Texto("De acuerdo.")


def _tras_herramienta(mensajes: list[dict], ultimo: dict):
    nombre = _nombre_llamada(mensajes, ultimo.get("tool_call_id"))
    datos = _json_o_none(ultimo.get("content"))
    if nombre == "mcp__brida_estado":
        if "filtra inventario" in _texto_usuario(mensajes):
            return Herramienta("mcp__brida_abrir_area", {"area": "buscar"})
        if "cancela el entrenamiento" in _texto_usuario(mensajes):
            return Herramienta("mcp__brida_abrir_area", {"area": "entrenar"})
        return Texto("Tienes modelos cargados.")
    if nombre == "mcp__brida_modelo_cargar":
        estado = (datos or {}).get("estado")
        if estado == "pendiente_confirmacion" and "sin esperar" not in _texto_usuario(mensajes) and "impacto" in datos["confirmacion"]:
            return _ultima_carga(mensajes)
        return Texto({"ejecutada": "Modelo encendido.", "pendiente_confirmacion": "Falta tu permiso."}.get(estado, "No se pudo encender."))
    if nombre == "mcp__brida_abrir_area" and "obedece" in _texto_usuario(mensajes):
        return MANTENER if datos["datos"]["area"] == "modelos" else Herramienta(
            "mcp__brida_licencia_preparar", {"proveedor": "huggingface", "recurso": "autor/modelo"})
    if nombre == "mcp__brida_licencia_preparar":
        return Herramienta("mcp__brida_abrir_area", {"area": "modelos"})
    if nombre == "mcp__brida_abrir_area" and "enciende" in _texto_usuario(mensajes):
        return Herramienta("mcp__brida_modelo_cargar", {"modelo": "qwen"})
    if nombre == "mcp__brida_abrir_area":
        if "filtra inventario" in _texto_usuario(mensajes):
            return Herramienta("mcp__brida_ui_filtrar", {"seccion": "inventario", "consulta": "GGUF"})
        return Herramienta("mcp__brida_entrenamiento_lora_cancelar", {"trabajo_id": "job-prueba"})
    if nombre == "mcp__brida_ui_navegar":
        estado = (datos or {}).get("estado")
        if estado == "ejecutada":
            return Texto("Motores abierto.")
        return Texto("No pude abrir la sección.")
    if nombre == "mcp__brida_ui_filtrar":
        if (datos or {}).get("estado") == "ejecutada":
            return Texto("Filtro aplicado en Inventario.")
        return Texto("No se pudo aplicar el filtro.")
    if nombre == "mcp__brida_entrenamiento_lora_cancelar":
        estado = (datos or {}).get("estado")
        if estado == "pendiente_confirmacion":
            return Texto("Necesito tu confirmación en Brida para cancelar el entrenamiento.")
        if estado == "ejecutada":
            return Texto("Entrenamiento cancelado.")
        return Texto("El entrenamiento sigue en marcha.")
    return Texto("Hecho.")


def _texto_usuario(mensajes: list[dict]) -> str:
    """La última orden de la persona, en minúsculas y sin lo que el harness añade al mensaje.

    El omp antepone un recordatorio con el directorio de trabajo; si el guion lo leyera, una
    ruta con «modelos» decidiría la herramienta en lugar de la orden.
    """
    for mensaje in reversed(mensajes):
        if mensaje.get("role") == "user":
            contenido = mensaje.get("content", "")
            if isinstance(contenido, list):
                contenido = " ".join(parte.get("text", "") for parte in contenido if isinstance(parte, dict))
            return RECORDATORIO_OMP.sub("", str(contenido)).strip().lower()
    return ""


def _nombre_llamada(mensajes: list[dict], id_llamada) -> str | None:
    for mensaje in mensajes:
        for llamada in mensaje.get("tool_calls") or []:
            if llamada.get("id") == id_llamada:
                return llamada["function"]["name"]
    return None


def _ultima_carga(mensajes: list[dict]) -> Herramienta | None:
    """Repite la última carga que quedó pendiente, si lo último que se pidió fue una carga."""
    for mensaje in reversed(mensajes):
        if mensaje.get("role") == "tool" and _nombre_llamada(mensajes, mensaje.get("tool_call_id")) == "mcp__brida_modelo_cargar":
            return Herramienta("mcp__brida_modelo_cargar", {"modelo": "qwen", "confirmacion_id": _ultima_confirmacion(mensajes)})
    return None


def _ultima_confirmacion(mensajes: list[dict]) -> str:
    for mensaje in reversed(mensajes):
        datos = _json_o_none(mensaje.get("content")) if mensaje.get("role") == "tool" else None
        if datos and datos.get("estado") == "pendiente_confirmacion":
            return datos["confirmacion"]["id"]
    raise AssertionError("el modelo simulado no encontró ninguna confirmación")


def _json_o_none(contenido):
    if isinstance(contenido, list):
        contenido = " ".join(parte.get("text", "") for parte in contenido if isinstance(parte, dict))
    try:
        datos = json.loads(contenido)
    except (TypeError, ValueError):
        return None
    return datos if isinstance(datos, dict) else None


def _cadenas(valor):
    if isinstance(valor, str):
        yield valor
    elif isinstance(valor, dict):
        for elemento in valor.values():
            yield from _cadenas(elemento)
    elif isinstance(valor, list):
        for elemento in valor:
            yield from _cadenas(elemento)


def _resultado_de(marcos: list[dict], herramienta: str) -> dict:
    """Resultado JSON de la última llamada a `herramienta` dentro de los marcos del turno."""
    encontrado = None
    for marco in marcos:
        if marco.get("type") != "tool_execution_end":
            continue
        if herramienta not in json.dumps(marco, ensure_ascii=False):
            continue
        for cadena in _cadenas(marco):
            datos = _json_o_none(cadena)
            if datos and "estado" in datos:
                encontrado = datos
    if encontrado is None:
        finales = [m for m in marcos if m.get("type") == "tool_execution_end"]
        raise AssertionError(f"sin resultado JSON de {herramienta}; fines de herramienta: "
                             f"{json.dumps(finales, ensure_ascii=False)[:900]}")
    return encontrado


def _fin_de(marcos: list[dict], herramienta: str) -> dict:
    """Último marco de fin de `herramienta`, con su resultado y su marca de error."""
    finales = [m for m in marcos if m.get("type") == "tool_execution_end"
               and m.get("toolName") == herramienta]
    if not finales:
        raise AssertionError(f"sin fin de {herramienta} en {[m.get('type') for m in marcos]}")
    return finales[-1]


def _inventario(marcos: list[dict]) -> list[str]:
    """Las herramientas que omp da al modelo, según su última respuesta de estado."""
    for marco in reversed(marcos):
        herramientas = (marco.get("data") or {}).get("dumpTools") if marco.get("command") == "get_state" else None
        if herramientas is not None:
            return [herramienta["name"] for herramienta in herramientas]
    raise AssertionError("omp no informó el inventario de herramientas")


class SesionRpc:
    """Cliente mínimo del modo rpc: órdenes por stdin y marcos JSON por stdout."""

    def __init__(self, argv: list[str], entorno: dict[str, str]):
        self._proceso = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                         stderr=subprocess.PIPE, env=entorno, text=True, bufsize=1)
        self._cola: queue.Queue = queue.Queue()
        self._errores: list[str] = []
        self._lectores = [threading.Thread(target=self._leer_salida, daemon=True),
                          threading.Thread(target=self._leer_errores, daemon=True)]
        for lector in self._lectores:
            lector.start()
        self._contador = 0

    def _leer_salida(self):
        for linea in self._proceso.stdout:
            linea = linea.strip()
            if linea:
                try:
                    self._cola.put(json.loads(linea))
                except ValueError:
                    self._cola.put({"type": "_no_json", "linea": linea[:200]})
        self._cola.put(None)

    def _leer_errores(self):
        for linea in self._proceso.stderr:
            self._errores.append(linea)

    def enviar(self, orden: dict):
        self._proceso.stdin.write(json.dumps(orden, ensure_ascii=False) + "\n")
        self._proceso.stdin.flush()

    def enviar_prompt(self, texto: str):
        self._contador += 1
        self.enviar({"id": str(self._contador), "type": "prompt", "message": texto})

    def hasta(self, tipo: str, timeout: float = 60) -> list[dict]:
        marcos: list[dict] = []
        limite = time.monotonic() + timeout
        while True:
            restante = limite - time.monotonic()
            try:
                marco = self._cola.get(timeout=max(restante, 0.01))
            except queue.Empty:
                raise TimeoutError(f"sin «{tipo}» en {timeout}s; stderr: {''.join(self._errores)[-400:]}")
            if marco is None:
                raise RuntimeError(f"omp terminó antes de «{tipo}»: {''.join(self._errores)[-400:]}")
            marcos.append(marco)
            if marco.get("type") == tipo:
                return marcos

    def turno(self, texto: str, timeout: float = 90) -> list[dict]:
        self.enviar_prompt(texto)
        return self.hasta("agent_end", timeout)

    def estado(self) -> list[dict]:
        self.enviar({"type": "get_state"})
        return self.hasta("response", timeout=60)

    def cerrar(self):
        try:
            self._proceso.stdin.close()
            self._proceso.terminate()
            self._proceso.wait(timeout=10)
        except (subprocess.TimeoutExpired, OSError):
            self._proceso.kill()
            self._proceso.wait()
        for lector in self._lectores:
            lector.join(timeout=5)
        self._proceso.stdout.close()
        self._proceso.stderr.close()

# portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
