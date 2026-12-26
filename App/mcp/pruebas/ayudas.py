"""Ayudas de prueba: doble de modelos-control, reloj controlable y directorios temporales.

Ninguna prueba invoca el modelos-control real: el doble responde con salidas fijas
y deja un registro de cada llamada y de los nombres de las variables que recibió.
Sus variables llevan el prefijo BRIDA_ para sobrevivir al filtro de entorno.
"""

import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path

ESTADO_FIJO = {
    "wired_gib": 77.0,
    "ram_total_gib": 128,
    "sueltos": [],
    "modelos": [
        {
            "id": "inkling-2-mini",
            "nombre": "Inkling 2 Mini",
            "motor": "mtplx",
            "servidor_propio": True,
            "activo": True,
            "trabajando": True,
            "ram_gib": 73.9,
            "contexto": 262144,
            "vision": True,
            "usuarios": ["/Users/alguien/trabajo"],
            "motores_bloqueados": {},
        },
        {
            "id": "qwen3.5-0.8b",
            "nombre": "Qwen3.5 0.8B",
            "motor": "omlx",
            "servidor_propio": True,
            "activo": False,
            "trabajando": False,
            "ram_gib": None,
            "contexto": 262144,
            "vision": True,
            "usuarios": [],
            "motores_bloqueados": {},
        },
    ],
}

# Contratos fijos del verbo `reparar-rutas`: el doble responde con ellos.
REPARAR_FIJO = {
    "version_contrato": 1, "estado": "ok", "modo": "aplicar", "escrituras": True,
    "rutas": [], "muertas": [], "recuento": {}, "raices": {},
    "reparado": [{"origen": "modalidades:tts", "campo": "binario",
                  "de": "/Volumes/DiscoTrabajo/AI/runtimes/mlx-audio/actual/.venv/bin/python",
                  "a": "/Users/x/AI/runtimes/mlx-audio/actual/.venv/bin/python",
                  "categoria": "muerta_volumen_desaparecido"}],
    "descargas": [], "plists": [], "scripts": [], "pendientes": [],
    "aviso": None, "mensaje": "reparadas 1 rutas", "error": None,
}
DIAGNOSTICO_FIJO = {
    "version_contrato": 1, "estado": "ok", "modo": "diagnostico", "escrituras": False,
    "rutas": [], "muertas": [{"origen": "modalidades:tts", "campo": "binario",
                              "ruta": "/Volumes/DiscoTrabajo/AI/runtimes/mlx-audio/actual/.venv/bin/python",
                              "es_runtime": True, "categoria": "muerta_volumen_desaparecido"}],
    "recuento": {"muerta_volumen_desaparecido": 1, "runtime_vacio": 0, "runtime_en_red": 0, "viva": 0},
    "raices": {}, "error": None,
}

# Contrato fijo del verbo `entrenamiento-lora estado`: el doble responde con él.
ENTRENAMIENTO_FIJO = {
    "version_contrato": 1, "estado": "ok", "error": None,
    "recetas": [{
        "id": "krea2-raw-lora", "nombre": "Krea 2 Raw · LoRA q8",
        "base": {"repo": "krea/Krea-2-Raw", "gated": True,
                 "licencia": "LicenseRef-krea-2-community-license", "bytes_aprox": 35_700_000_000},
        "entrenador": {"nombre": "mflux", "version": "0.24.0",
                       "rueda_sha256": "682368f04a1b2b0871144a8d57b7f7866e84dd0fd2bc3a765d1d57918e21237e"},
        "perfil_dataset": "krea-2-raw",
        "qlora": {"quantize": 8, "rank": 16, "bloques": 28, "batch": 1, "max_resolution": 512,
                  "gradient_checkpointing": True, "optimizer": "AdamW", "learning_rate": 0.0002},
        "aplicacion": {"motor": "comfyui", "nodo": "LoraLoaderModelOnly", "plantilla": "krea2-txt2img",
                       "familia": "krea2"},
    }],
    "runtime": {"instalado": False, "version": None, "entrenador": False,
                "motivo": "el runtime MFLUX no está instalado"},
    "espacio": {"suficiente": True, "necesario_bytes": 63_107_068_493,
                "disponible_bytes": 496_265_768_960, "motivo": None},
    "memoria": {"estado": "sin_dato", "medicion": None, "nota": "sin dato en este Mac"},
    "trabajos": [], "adaptadores": [],
}

PLANTILLA_DOBLE = """#!{python}
import json, os, sys, time
with open(os.environ["BRIDA_DOBLE_REGISTRO"], "a", encoding="utf-8") as registro:
    registro.write(json.dumps({{"argv": sys.argv[1:], "entorno": sorted(os.environ)}}) + "\\n")
modo = os.environ.get("BRIDA_DOBLE_MODO", "ok")
if modo == "lento":
    time.sleep(30)
if modo == "excesiva":
    sys.stdout.write("x" * 50000)
    sys.exit(0)
if modo == "traza":
    print("Traceback (most recent call last):\\n  File \\"x.py\\", line 1\\nValueError: dato roto")
    sys.exit(1)
if sys.argv[1:] == ["estado-app", "--json"]:
    print({salida})
elif sys.argv[1:] == ["base", "estado", "--json"]:
    print(json.dumps({{"version_contrato": 1, "estado": "ok", "dependencias": [], "resumen": {{}}}}))
elif sys.argv[1:2] == ["dos-fases"]:
    recibido = json.loads(sys.stdin.read() or "{{}}")
    confirmacion = recibido.get("confirmacion")
    if confirmacion is None:
        print(json.dumps({{"efectos": ["carga " + parte for parte in sys.argv[2].split("|")], "confirmacion": {{"huella": "huella-" + sys.argv[2][:64]}}}}))
    else:
        print(json.dumps({{"estado": "aplicado", "recibido": json.dumps(confirmacion, sort_keys=True)}}))
elif sys.argv[1:] == ["recomendaciones", "--refrescar"]:
    if modo == "recomendaciones_largas":
        print("\\n".join(f"paso {{i}} " + "x" * 80 for i in range(60)) + "\\nResultado sk-ABCDEFGHIJKLMNOPQRSTUV")
    else:
        print("Buscando modelos para este Mac en segundo plano")
elif sys.argv[1:][:1] == ["reparar-rutas"]:
    if "--solo-diagnostico" in sys.argv[1:]:
        print({diagnostico})
    else:
        print({reparar})
elif sys.argv[1:2] == ["navegador-licencias"] and sys.argv[2:3] == ["abrir"]:
    if len(sys.argv) == 6 and sys.argv[5] == "--json":
        proveedor, recurso = sys.argv[3:5]
        print(json.dumps({{"error": None, "proveedor": proveedor, "recurso": recurso,
                          "url": "https://huggingface.co/" + recurso}}))
    else:
        print("orden desconocida", file=sys.stderr)
        sys.exit(2)
elif sys.argv[1:][:2] == ["entrenamiento-lora", "estado"]:
    print({entrenamiento})
elif sys.argv[1:2] == ["entrenamiento-lora"] and len(sys.argv) >= 3:
    verbo = sys.argv[2]
    if verbo == "planificar":
        falta_espacio = "No hay espacio para entrenar." if modo == "sin-espacio" else None
        motivos = ["falta el entrenador"] if modo == "sin-entrenador" else []
        print(json.dumps({{"listo": not (falta_espacio or motivos), "pasos": 200, "iteraciones": 4,
                          "motivos": motivos, "impedimento": falta_espacio,
                          "descarga": "El modelo base ya está en este Mac.", "error": None}}))
    elif verbo == "lanzar" or verbo in ("pausar", "reanudar", "cancelar"):
        print(json.dumps({{"trabajo_id": "job-prueba", "estado": "en_curso",
                          "motivo": "", "error": None}}))
    else:
        print("orden desconocida", file=sys.stderr)
        sys.exit(2)
elif sys.argv[1:2] == ["retencion"] and sys.argv[3:4] == ["mantener"] and sys.argv[4:] in (["on"], ["off"]):
    print(json.dumps({{"version_contrato": 1, "error": None,
                      "modelo": sys.argv[2], "retencion": {{"mantener": sys.argv[4] == "on"}}}}))
elif sys.argv[1:2] == ["puerto"] and sys.argv[3:] == ["auto", "--json"]:
    print(json.dumps({{"version_contrato": 1, "error": None, "modelo": sys.argv[2], "puerto": 8820,
                      "puerto_fijo": False, "ocupado_por": None}}))
elif sys.argv[1:2] == ["modelo-ejecucion"]:
    print(json.dumps({{"version_contrato": 1, "modelos": [], "total": 0, "trabajo": None, "error": None}}))
elif sys.argv[1:2] == ["mac-control"]:
    entrada = json.loads(sys.stdin.read()) if sys.argv[3:] == ["--json-stdin"] else {{}}
    print(json.dumps({{"version_contrato": 1, "error": None, **{{
        "estado": {{"estado": "listo", "acciones": []}},
        "app": {{"app": entrada.get("app"), "bundle_id": "com.ejemplo.app",
                **({{"impedimento": "Brida no maneja Terminal"}} if entrada.get("app") == "Terminal" else {{}})}},
        "abrir": {{"app": entrada.get("app"), "minutos": 60}},
        "ver": {{"app": "Correo", "ventana": {{"id": 7, "titulo": "Mensaje nuevo"}}, "textos": [], "total": 0, "siguiente": 0}},
        "previa": {{"app": "Correo", "ventana": "Mensaje nuevo", "accion": "Pulsar «Enviar»",
                   "motivo": "Envía algo a otra persona"}},
        "actuar": {{"hecho": "Escrito", "comprobado": True}},
        "confirmar": {{"hecho": "Pulsado «Enviar»", "comprobado": True}},
        "cerrar": {{"cerrada": True}}}}[sys.argv[2]]}}))
elif sys.argv[1:2] == ["eco"]:
    print(json.dumps({{"argv": sys.argv[2:], "entrada": sys.stdin.read(), "total": 3, "error": None,
                      "secreto": "no declarado"}}))
elif sys.argv[1:] == ["operaciones", "--json"]:
    print({catalogo})
elif modo == "todas":
    print("{{}}")
else:
    print("orden desconocida", file=sys.stderr)
    sys.exit(2)
"""


# Los títulos que muestra la app, generados del catálogo del backend.
HERRAMIENTAS_SWIFT = (Path(__file__).resolve().parents[2]
                      / "Sources/GestorModelosCore/Resources/herramientas-brida.json")


def nombres_reflejo_swift() -> list[str]:
    """Nombres de las herramientas que la app muestra en las preferencias de la persona."""
    return [herramienta["nombre"]
            for herramienta in json.loads(HERRAMIENTAS_SWIFT.read_text(encoding="utf-8"))["herramientas"]]


def directorio_temporal() -> tempfile.TemporaryDirectory:
    """Directorio desechable bajo BRIDA_TMP cuando existe; si no, el temporal del sistema."""
    raiz = os.environ.get("BRIDA_TMP")
    if raiz:
        os.makedirs(raiz, exist_ok=True)
    return tempfile.TemporaryDirectory(prefix="t19-", dir=raiz or None)


RAIZ_REPO = Path(__file__).resolve().parents[3]   # App/mcp/pruebas/ayudas.py → raíz del repo


def catalogo_backend() -> dict:
    """El catálogo real del backend (única fuente de verdad, VISION §6.1)."""
    backend = RAIZ_REPO / "backend"
    if str(backend) not in sys.path:
        sys.path.insert(0, str(backend))
    from gestor_modelos import catalogo_operaciones
    return catalogo_operaciones.catalogo_a_json()


def ejecucion_sintetica(**cambios) -> dict:
    return {"args": [], "stdin": None, "result": "json", "timeout_s": 30, "view": None, "prepare": None, **cambios}


def operacion_sintetica(id_: str, **cambios) -> dict:
    """Una operación del backend que Brida no tiene: solo existe porque el catálogo la declara."""
    textos = {idioma: f"Título {idioma}" for idioma in ("es", "en", "zh-Hans")}
    return {
        "id": id_, "version": 1, "description": "Operación de prueba.", "titles": textos,
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
        "outputSchema": {"type": "object", "additionalProperties": False, "properties": {
            "estado": {"type": "string"},
            "datos": {"type": "object", "additionalProperties": False,
                      "properties": {"argv": {"type": "array", "items": {"type": "string"}},
                                     "entrada": {"type": "string"}, "total": {"type": "integer"}}}}},
        "errors": ["ejecucion"], "risk": "lectura", "progress": "inmediato", "reversibility": "si",
        "owner": "backend.prueba", "area": "nucleo", "orden_cli": ["modelos-control", "eco"],
        "execution": ejecucion_sintetica(), **cambios,
    }


def aprobacion_sintetica(efecto: str, **cambios) -> dict:
    por_idioma = lambda texto: {idioma: texto for idioma in ("es", "en", "zh-Hans")}
    return {"reason": "destruye", "target": por_idioma("el objeto"), "effect": por_idioma(efecto),
            "unless": {}, "labels": {}, "preview": None, **cambios}


def con_operaciones(catalogo: dict, *operaciones: dict) -> dict:
    """El catálogo con operaciones añadidas, o sustituidas si ya estaban."""
    nuevas = {operacion["id"]: operacion for operacion in operaciones}
    base = [nuevas.pop(operacion["id"], operacion) for operacion in catalogo["operaciones"]]
    return {**catalogo, "operaciones": base + list(nuevas.values())}


def catalogo_con_filtro_confirmable() -> dict:
    """Un `ui_*` que pide confirmación, para comprobar que su texto no llega a la auditoría."""
    catalogo = catalogo_backend()
    filtrar = next(op for op in catalogo["operaciones"] if op["id"] == "ui_filtrar")
    return con_operaciones(catalogo, {**filtrar, "risk": "potencialmente_destructiva",
                                      "approval": aprobacion_sintetica("Filtra por «{consulta}»")})


def doble_modelos_control(directorio: Path, estado: dict | None = None,
                         reparar: dict | None = None, diagnostico: dict | None = None,
                         catalogo: dict | None = None,
                         entrenamiento: dict | None = None) -> Path:
    """Escribe el doble ejecutable de modelos-control y devuelve su ruta."""
    ruta = directorio / "modelos-control"
    salida = repr(json.dumps(ESTADO_FIJO if estado is None else estado, ensure_ascii=False))
    reparar_texto = repr(json.dumps(REPARAR_FIJO if reparar is None else reparar, ensure_ascii=False))
    diagnostico_texto = repr(json.dumps(DIAGNOSTICO_FIJO if diagnostico is None else diagnostico,
                                        ensure_ascii=False))
    catalogo_texto = repr(json.dumps(catalogo_backend() if catalogo is None else catalogo,
                                     ensure_ascii=False))
    entrenamiento_texto = repr(json.dumps(ENTRENAMIENTO_FIJO if entrenamiento is None else entrenamiento,
                                          ensure_ascii=False))
    ruta.write_text(PLANTILLA_DOBLE.format(python=sys.executable, salida=salida,
                                           reparar=reparar_texto, diagnostico=diagnostico_texto,
                                           catalogo=catalogo_texto,
                                           entrenamiento=entrenamiento_texto),
                    encoding="utf-8")
    ruta.chmod(ruta.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return ruta


def leer_registro(ruta: Path) -> list[dict]:
    if not ruta.exists():
        return []
    return [json.loads(linea) for linea in ruta.read_text(encoding="utf-8").splitlines()]


# Código de arranque: el servidor y la CLI reciben la clave pública de la app como argumento de
# prueba. En producción va fijada en brida_mcp.firma; aquí ningún fichero del usuario la sustituye.
CODIGO_CON_CLAVE = ("import sys; from brida_mcp.__main__ import main; "
                    "raise SystemExit(main(sys.argv[2:], bytes.fromhex(sys.argv[1])))")


def comando_con_clave(clave_publica: bytes, *argumentos: str) -> list[str]:
    return [sys.executable, "-c", CODIGO_CON_CLAVE, clave_publica.hex(), *argumentos]

# portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
