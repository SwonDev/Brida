# portabilidad: fixture sintético — modelo y servidores MCP inventados
"""mcode y OMP buscan en internet con Exa, sin clave, y DuckDuckGo se retira sin tocar lo demás."""
from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
CATALOGO = {"inventado-9b": {"nombre": "Inventado 9B", "contexto": 32768, "ventana_harness": 32768, "compactar_en": 24576}}
OTRO = {"type": "stdio", "command": "/opt/otro", "args": ["--ñ"], "env": {"CLAVE": "se queda"}}
DUCK = {"command": "npx", "args": ["-y", "duckduckgo-mcp-server"]}
EXA = {"type": "http", "url": "https://mcp.exa.ai/mcp", "enabled": True}


class ConCasa(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.casa = Path(temporal.name)
        for carpeta in (".minimax", ".omp/agent"):
            (self.casa / carpeta).mkdir(parents=True)
        (self.casa / ".minimax/modelos-locales.json").write_text(json.dumps(CATALOGO), encoding="utf-8")

    def lanzar(self, orden: str, *argumentos: str, salida: int = 0, desde: Path | None = None) -> str:
        r = subprocess.run([os.path.join(LIB, "bin", orden), *argumentos], capture_output=True, text=True, timeout=60, cwd=desde,
                           env={**os.environ, "HOME": str(self.casa)})
        self.assertEqual(r.returncode, salida, r.stderr)
        return r.stdout + r.stderr


class TestMcode(ConCasa):
    def setUp(self):
        super().setUp()
        self.config, self.mcp = self.casa / ".minimax/config.yaml", self.casa / ".minimax/mcp.json"
        self.config.write_text("custom_provider:\nprovider:\n", encoding="utf-8")

    def servidores(self) -> dict:
        return json.loads(self.mcp.read_text(encoding="utf-8"))["mcpServers"]

    def al_dia(self) -> None:
        """Una configuración ya revisada, donde solo puede quedar algo que hacer en `mcp.json`."""
        self.lanzar("mcode-config")
        self.mcp.unlink()

    def test_al_apagar_el_buscador_de_mcode_entra_exa(self):
        self.assertIn("buscador Exa añadido", self.lanzar("mcode-config", "--ver"))
        self.assertEqual(sorted(p.name for p in self.config.parent.iterdir()), ["config.yaml", "modelos-locales.json"])
        self.assertIn("buscador Exa añadido", self.lanzar("mcode-config"))
        self.assertEqual(self.servidores(), {"exa": EXA})
        self.assertEqual(self.mcp.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.lanzar("mcode-config"), "")

    def test_duckduckgo_se_cambia_por_exa_y_lo_demas_se_queda(self):
        self.al_dia()
        for nombre, duck in (("duckduckgo", {}), ("busqueda", DUCK), ("busqueda", {"command": "uvx", "args": ["duckduckgo-mcp"]})):
            with self.subTest(duck):
                self.mcp.write_text(json.dumps({"extra": 1, "mcpServers": {"a": OTRO, nombre: duck, "z": OTRO}}), encoding="utf-8")
                antes = self.config.read_bytes()
                self.assertEqual(self.lanzar("mcode-config"), "  buscador DuckDuckGo retirado · buscador Exa añadido\n")
                self.assertEqual(list(self.servidores().items()), [("a", OTRO), ("z", OTRO), ("exa", EXA)])
                self.assertEqual(json.loads(self.mcp.read_text(encoding="utf-8"))["extra"], 1)
                self.assertEqual(self.config.read_bytes(), antes)
                self.assertEqual(self.lanzar("mcode-config"), "")

    def test_no_se_repite_exa_ni_se_enciende_lo_que_estaba_apagado(self):
        self.al_dia()
        propia = {"type": "http", "url": "https://mcp.exa.ai/mcp?tools=web_search_exa", "enabled": False}
        for antes, despues in (({"duckduckgo": DUCK, "mi-exa": propia}, {"mi-exa": propia}),
                               ({"duckduckgo": {**DUCK, "enabled": False}, "a": OTRO}, {"a": OTRO})):
            with self.subTest(antes=antes):
                self.mcp.write_text(json.dumps({"mcpServers": antes}), encoding="utf-8")
                self.assertEqual(self.lanzar("mcode-config"), "  buscador DuckDuckGo retirado\n")
                self.assertEqual(self.servidores(), despues)

    def test_quien_ya_tenia_el_buscador_apagado_recibe_exa_una_vez(self):
        self.lanzar("mcode-config")   # deja config.yaml como lo dejaba la versión anterior, que no apuntaba nada
        kagi = {"k": {"command": "uvx", "args": ["kagimcp"]}}
        for antes, dice, despues in ((None, "  buscador Exa añadido\n", {"exa": EXA}), (kagi, "", kagi)):
            with self.subTest(antes=antes):
                (self.config.parent / "brida-buscador").unlink()
                self.mcp.unlink(missing_ok=True)
                if antes:
                    self.mcp.write_text(json.dumps({"mcpServers": antes}), encoding="utf-8")
                self.assertEqual(self.lanzar("mcode-config"), dice)
                self.assertEqual(self.servidores(), despues)
                self.mcp.write_text('{"mcpServers": {}}', encoding="utf-8")   # la persona lo quita
                self.assertEqual(self.lanzar("mcode-config"), "")
                self.assertEqual(self.servidores(), {})

    def test_mcode_no_se_queda_sin_buscador(self):
        """Al apagar el de MiniMax entra Exa si no hay otro encendido; mencionar el navegador Brave no es buscar."""
        navegador = {"command": "npx", "args": ["@playwright/mcp", "--executable-path", "/Applications/Brave Browser.app/x"]}
        apagado = {"command": "npx", "args": ["tavily-mcp"], "enabled": False}
        brave = {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-brave-search"]}
        exa_apagada = {"url": "https://mcp.exa.ai/mcp", "enabled": False}
        for antes, despues in (({"duckduckgo": {**DUCK, "enabled": False}}, {"exa": EXA}),
                               ({"tavily": apagado}, {"tavily": apagado, "exa": EXA}),
                               ({"playwright": navegador}, {"playwright": navegador, "exa": EXA}),
                               ({"b": brave}, {"b": brave}), ({"mi-exa": exa_apagada}, {"mi-exa": exa_apagada})):
            with self.subTest(antes):
                self.config.write_text("custom_provider:\nprovider:\n", encoding="utf-8")
                (self.config.parent / "brida-buscador").unlink(missing_ok=True)
                self.mcp.write_text(json.dumps({"mcpServers": antes}), encoding="utf-8")
                self.lanzar("mcode-config")
                self.assertIn("webSearch: false", self.config.read_text(encoding="utf-8"))
                self.assertEqual(self.servidores(), despues)
                self.assertEqual(self.lanzar("mcode-config"), "")

    def test_si_mcp_json_falla_no_se_queda_sin_ningun_buscador(self):
        original = self.config.read_text(encoding="utf-8")
        self.mcp.write_text('{"mcpServers": {}}', encoding="utf-8")
        os.chflags(self.mcp, stat.UF_IMMUTABLE)
        self.addCleanup(lambda: self.mcp.exists() and os.chflags(self.mcp, 0))
        self.assertIn("no se pudo escribir", self.lanzar("mcode-config", salida=1))
        self.assertEqual(self.config.read_text(encoding="utf-8"), original)
        os.chflags(self.mcp, 0)
        self.assertIn("buscador Exa añadido", self.lanzar("mcode-config"))
        self.assertEqual(self.servidores(), {"exa": EXA})

    def test_con_mcp_json_ilegible_avisa_y_no_apaga_el_de_mcode(self):
        for texto in ('{"mcpServers": {},}', "[]", '{"mcpServers": []}'):
            with self.subTest(texto):
                self.config.write_text("custom_provider:\nprovider:\n", encoding="utf-8")
                self.mcp.write_text(texto, encoding="utf-8")
                self.assertIn("mcp.json no se entiende", self.lanzar("mcode-config"))
                self.assertEqual(self.mcp.read_text(encoding="utf-8"), texto)
                self.assertNotIn("webSearch", self.config.read_text(encoding="utf-8"))
        self.mcp.write_text('{"mcpServers": {}}', encoding="utf-8")
        self.assertIn("buscador Exa añadido", self.lanzar("mcode-config"))


# Un omp que guarda sus ajustes en `valores.json` y apunta cada llamada. Como el de verdad, al escribir cambia el `config.yml`
# global, y al leer mezcla encima el `.omp/config.yml` de la carpeta desde la que se lanza.
OMP = """#!{python}
import json, os, sys
carpeta = os.path.expanduser("~/.omp/agent/")
_, orden, clave = sys.argv[1:4]
valores = json.load(open(carpeta + "valores.json"))
open(carpeta + "llamadas", "a").write(orden + " " + clave + "\\n")
if not os.path.samefile(".", carpeta):
    open(carpeta + "fuera", "a").write(orden + " " + clave + "\\n")
if clave in valores.get("falla", []):
    sys.exit("roto")
if orden == "get":
    proyecto = json.load(open(".omp/config.yml")) if os.path.exists(".omp/config.yml") else {{}}
    print(json.dumps({{"key": clave, "value": {{**valores.get(clave, {{}}), **proyecto.get(clave, {{}})}}}}))
else:
    valores[clave] = json.loads(sys.argv[4])
    json.dump(valores, open(carpeta + "valores.json", "w"))
    open(carpeta + "config.yml", "a").write("# " + clave + "\\n")
"""
BASE = ("modelRoles:\n  default: local-mcode/inventado-9b\ncompaction:\n  reserveTokens: 8192\n  asyncEnabled: false\n"
        "  methodOrder:\n    - remote\n    - handoff\n    - shake\n    - soft\n")


class TestOmp(ConCasa):
    def setUp(self):
        super().setUp()
        self.agente = self.casa / ".omp/agent"
        self.agente.mkdir(parents=True, exist_ok=True)
        # Un OMP que lleva Brida: a los de la persona no se les cambia el buscador.
        self.agente.joinpath("models.yml").write_text("# Proveedores de modelos de omp — GENERADO por omp-modelos\n", encoding="utf-8")
        omp = self.casa / ".bun/bin/omp"
        omp.parent.mkdir(parents=True)
        omp.write_text(OMP.format(python=sys.executable), encoding="utf-8")
        omp.chmod(0o755)

    def pasar(self, web=None, relevos=None, **otros) -> tuple:
        """(buscador, relevo) tras una pasada, y comprueba que la segunda ya no llama a omp."""
        self.agente.joinpath("config.yml").write_text(BASE, encoding="utf-8")
        valores = {"modelRoles": {"smol": "x", **({"web": web} if web else {})}, "retry.fallbackChains": relevos or {}, **otros}
        self.agente.joinpath("valores.json").write_text(json.dumps(valores), encoding="utf-8")
        self.agente.joinpath("brida-buscador.sha256").unlink(missing_ok=True)
        self.lanzar("omp-modelos")
        self.agente.joinpath("llamadas").unlink(missing_ok=True)
        self.assertEqual(self.lanzar("omp-modelos"), "")
        self.assertFalse(self.agente.joinpath("llamadas").exists())
        quedan = json.loads(self.agente.joinpath("valores.json").read_text(encoding="utf-8"))
        self.assertEqual(quedan["modelRoles"]["smol"], "x")
        self.relevos = quedan["retry.fallbackChains"]
        return quedan["modelRoles"].get("web"), self.relevos.get("web")

    def test_sin_buscador_elegido_exa_y_sola(self):
        # Sin lista de relevo omp pone la suya, con DuckDuckGo: por eso se escribe una vacía.
        for web in (None, "web/duckduckgo", "web/exa"):
            with self.subTest(web):
                self.assertEqual(self.pasar(web), ("web/exa", []))
        self.assertEqual(self.pasar("web/exa", {"web": ["web/public"]}), ("web/exa", []))

    def test_lo_que_eligio_la_persona_conserva_su_orden(self):
        fabrica = ["web/brave", "web/exa", "web/duckduckgo", "web/kagi", "web/public"]
        for web, relevos, esperado in (
                ("web/kagi", {"web": fabrica}, ("web/kagi", ["web/brave", "web/exa", "web/kagi"])),
                ("web/duckduckgo,web/brave", None, ("web/brave", ["web/exa"])),
                (["web/brave", "web/duckduckgo:low"], {"web": []}, ("web/brave", [])),
                ("web/brave", {"web": "web/duckduckgo, web/kagi"}, ("web/brave", ["web/kagi"])),
                ("web/brave", {"web": ["web/duckduckgo"]}, ("web/brave", ["web/exa"])),
                ("web/public", {"web": ["web/public", "web/kagi"]}, ("web/public", ["web/kagi"]))):
            with self.subTest(web=web, relevos=relevos):
                self.assertEqual(self.pasar(web, relevos), esperado)
        self.pasar("web/exa", {"web/exa": ["web/duckduckgo", "web/kagi"], "a/*": ["b/*"]})
        self.assertEqual(self.relevos, {"web/exa": ["web/kagi"], "a/*": ["b/*"], "web": []})

    def test_los_ajustes_de_un_proyecto_no_pasan_a_los_globales(self):
        proyecto = self.casa / "proyecto"
        (proyecto / ".omp").mkdir(parents=True)
        propios = {"modelRoles": {"default": "proyecto/dos", "smol": "proyecto/dos", "web": "web/kagi"},
                   "retry.fallbackChains": {"x/*": ["y/*"], "web": ["web/brave"]}}
        (proyecto / ".omp/config.yml").write_text(json.dumps(propios), encoding="utf-8")
        globales = {"modelRoles": {"default": "global/uno", "smol": "global/uno"}, "retry.fallbackChains": {"a/*": ["b/*"]}}
        self.agente.joinpath("config.yml").write_text("modelRoles:\n  default: x\n", encoding="utf-8")   # sin compactación
        self.agente.joinpath("valores.json").write_text(json.dumps(globales), encoding="utf-8")
        self.lanzar("omp-modelos", desde=proyecto)
        quedan = json.loads(self.agente.joinpath("valores.json").read_text(encoding="utf-8"))
        self.assertEqual(quedan["modelRoles"], {**globales["modelRoles"], "web": "web/exa"})
        self.assertEqual(quedan["retry.fallbackChains"], {"a/*": ["b/*"], "web": []})
        self.assertIs(quedan["compaction.asyncEnabled"], False)
        self.assertFalse(self.agente.joinpath("fuera").exists(), "omp se ha lanzado fuera de su carpeta")

    def test_si_omp_falla_se_avisa_y_se_repite(self):
        for clave in ("modelRoles", "retry.fallbackChains"):
            with self.subTest(clave):
                self.agente.joinpath("config.yml").write_text(BASE, encoding="utf-8")
                self.agente.joinpath("valores.json").write_text(json.dumps({"falla": [clave]}), encoding="utf-8")
                for _ in range(2):
                    self.assertIn("omp no dice qué buscador usa", self.lanzar("omp-modelos"))
                self.assertFalse(self.agente.joinpath("brida-buscador.sha256").exists())

    def test_una_forma_de_model_roles_que_no_se_reconoce_no_se_rompe(self):
        self.casa.joinpath(".bun/bin/omp").unlink()
        resto = "compaction:\n  reserveTokens: 8192\n"
        for papeles in ("modelRoles: {smol: x}\n", "modelRoles:\n    smol: x\n", 'modelRoles:\n  "default": x\n', '"modelRoles":\n  smol: x\n'):
            with self.subTest(papeles):
                self.agente.joinpath("config.yml").write_text(papeles + resto, encoding="utf-8")
                self.lanzar("omp-modelos")
                self.assertEqual(self.agente.joinpath("config.yml").read_text(encoding="utf-8"), papeles + resto)


if __name__ == "__main__":
    unittest.main()
