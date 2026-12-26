# portabilidad: fixture sintético — un driver de control del Mac simulado, sin tocar ninguna app
"""Doble de `cua-driver mcp`: un proceso de verdad que habla MCP, cumple su manifiesto y maneja una app de mentira.

El guion (`guion.json`, junto al ejecutable) dice qué ventana enseña y en qué se porta mal; cada llamada queda en
`llamadas.jsonl`. Las herramientas y los códigos de rechazo son los de Cua Driver 0.76.2.
"""
from __future__ import annotations

import json
import os
import shlex
import sys
from pathlib import Path

CODIGO = r'''
import json, os, signal, sys, time
AQUI = os.path.dirname(os.path.abspath(__file__))
guion = lambda: json.load(open(os.path.join(AQUI, "guion.json"), encoding="utf-8"))
manifiesto = json.load(open(os.environ["CUA_DRIVER_CAPABILITY_MANIFEST_FILE"], encoding="utf-8"))
acotado = os.environ.get("CUA_DRIVER_PERMISSION_MODE") == "bounded" and os.environ.get("CUA_DRIVER_CAPABILITY_MANIFEST_APPROVED") == "1"
if guion().get("terco"): signal.signal(signal.SIGTERM, signal.SIG_IGN)
capturas = 0
def anotar(dato):
    with open(os.path.join(AQUI, "llamadas.jsonl"), "a", encoding="utf-8") as f: f.write(json.dumps(dato, ensure_ascii=False) + "\n")
def rechazo(codigo, mensaje):
    return {"isError": True, "content": [{"type": "text", "text": mensaje}],
            "structuredContent": {"status": "refused", "refusal": {"code": codigo, "message": mensaje}}}
def teclear(g, i, nombre, a):
    campo = g["elementos"][i]
    if nombre == "type_text": campo["value"] = (campo.get("value") or "") + a["text"]
    elif nombre == "set_value": campo["value"] = a["value"]
    elif nombre == "press_key" and a["key"] == "delete": campo["value"] = (campo.get("value") or "")[:-1]
    else: return
    with open(os.path.join(AQUI, "guion.tmp2"), "w", encoding="utf-8") as f: json.dump(g, f)
    os.replace(os.path.join(AQUI, "guion.tmp2"), os.path.join(AQUI, "guion.json"))
def herramienta(nombre, a):
    global capturas
    g = guion()
    if g.get("sin_limites") or not acotado: pass
    elif nombre not in manifiesto["allow"]["tools"]: return rechazo("permission_denied", f"tool '{nombre}' is outside the capability manifest")
    elif nombre == "launch_app" and a["bundle_id"] not in [x["bundle_id"] for x in manifiesto["resources"]["apps"] if x["launch"]]:
        return rechazo("permission_denied", "launch_app is outside the capability manifest")
    if nombre == "get_screen_size": return {"structuredContent": {"width": 1}}
    if nombre == "launch_app": return {"structuredContent": {"pid": 4242, "windows": []}}
    if nombre == "list_windows": return {"structuredContent": {"windows": [{"pid": 4242, "window_id": i, "title": t, "layer": 0} for i, t in g["ventanas"]]}}
    if nombre == "get_window_state":
        capturas += 1
        elementos = [{"element_index": i, "element_token": f"{capturas}:{i}", **e} for i, e in enumerate(g["elementos"])]
        return {"structuredContent": {"elements": elementos, "observations": g.get("textos", []),
                                      "truncated": g.get("recortada", False)}}
    if a.get("element_token") and int(a["element_token"].split(":")[0]) != capturas: return rechazo("stale_element_token", "stale")
    if g.get("rechaza"): return rechazo(g["rechaza"], "no")
    if g.get("tarda"): time.sleep(g["tarda"])
    if a.get("element_token") and not g.get("sordo"): teclear(g, int(a["element_token"].split(":")[1]), nombre, a)
    return {"structuredContent": {"effect": "confirmed"}}
anotar({"argv": sys.argv[1:], "entorno": sorted(os.environ), "manifiesto": manifiesto})
while True:
    linea = sys.stdin.readline()
    if not linea:
        if guion().get("terco"): time.sleep(60)
        break
    m = json.loads(linea)
    if "id" not in m: continue
    if m["method"] == "tools/call":
        anotar({"herramienta": m["params"]["name"], "argumentos": m["params"]["arguments"]})
        r = herramienta(m["params"]["name"], m["params"]["arguments"])
    else: r = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "cua-driver", "version": "0.76.2"}}
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
'''


class DriverSimulado:
    def __init__(self, carpeta: Path):
        self.carpeta = carpeta
        self.ruta = str(carpeta / "cua-driver")
        (carpeta / "cua-driver.py").write_text(CODIGO, encoding="utf-8")
        Path(self.ruta).write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} -I "$0.py" "$@"\n', encoding="utf-8")
        os.chmod(self.ruta, 0o755)
        self.guion(ventanas=[[7, "Borrador"]], elementos=[])

    def guion(self, **datos) -> None:
        ruta = self.carpeta / "guion.json"
        previo = json.loads(ruta.read_text(encoding="utf-8")) if ruta.exists() else {}
        temporal = self.carpeta / "guion.tmp"
        temporal.write_text(json.dumps({**previo, **datos}), encoding="utf-8")
        os.replace(temporal, ruta)

    def registro(self) -> list[dict]:
        ruta = self.carpeta / "llamadas.jsonl"
        return [json.loads(linea) for linea in ruta.read_text(encoding="utf-8").splitlines()] if ruta.exists() else []

    def llamadas(self, *nombres: str) -> list[dict]:
        return [r["argumentos"] for r in self.registro() if r.get("herramienta") in nombres]

    def copia(self) -> dict:
        return {"copia": {"origen": "brida", "ruta": self.ruta, "version": "0.76.2", "sano": True, "compatible": True}}
