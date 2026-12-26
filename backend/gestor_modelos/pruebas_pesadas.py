"""Pruebas pesadas automáticas: las que no caben con un chat grande cargado.

Qué hace: el vigilante (`modelos-vigilante`, cada minuto; ningún LaunchAgent nuevo) mira las pruebas que quedan
pendientes en `PLAN` y, solo si la máquina está de verdad ociosa, lanza este módulo en un proceso aparte
(`--ejecutar`). El proceso aparte guarda la orden de los chats, los para si están ociosos, corre los casos con su
límite de tiempo y su guardia de memoria, y **siempre** —al terminar, al fallar o al recibir TERM— recarga Inkling
(8811) y Ternary Bonsai (8818) al contexto que tenían (262.144 tokens), comprobando que responden. Registra cada
resultado en `pruebas-pesadas.jsonl` y en `pruebas-pesadas.md`, y avisa con una notificación de macOS que el vigilante
recoge para el menú.

Ventana ociosa: la biblioteca montada, sin procesos de agente gastando CPU,
sin generaciones ni descargas, sin peticiones a los dos chats en los últimos 15 min (60 min fuera de la madrugada),
chats cargados pero sin trabajar, y memoria libre para el caso con un 15 % de margen (`memoria_de_arranque`): sobre
la subida medida si hay medición registrada y sobre lo que pide el plan si no; el que no cabe se aplaza con su motivo.
Si algo no se cumple, se espera a la siguiente pasada; nunca se corta un chat que esté trabajando ni se desplaza a
nadie.

`PLAN` define los 5 casos fijos de una sola vez: `magnitude` (benchmark corto 1K/8K de Qwen3.8 Flash Next Q2_0),
`wan14b` (Wan 2.2 A14B texto a vídeo a 10 pasos), `wan5b` (Wan 2.2 TI2V-5B texto a vídeo en galería), `h3video`
(MiniMax H3 texto a vídeo con audio en galería) e `idol3d` (IDOL de imagen a Gaussian Splat 3D en galería). Cada caso
queda hecho cuando su resultado es final; añadir otro caso lo rearma y las subidas medidas son la guardia de memoria.

`plan_vivo()` combina esos 5 casos fijos de `PLAN` con las comparativas de motores pendientes que programa
`comparativa_motores.casos()` (por separado del plan fijo; si el módulo de comparativas no está disponible, devuelve
únicamente `PLAN`).

Uso, desde la carpeta que contiene el paquete (el vigilante lo lanza con `PYTHONPATH`):
  python3 -m gestor_modelos.pruebas_pesadas --en-seco   # decide y muestra, sin tocar nada
  python3 -m gestor_modelos.pruebas_pesadas --ejecutar   # la ventana de verdad (lo lanza el vigilante)
  python3 -m gestor_modelos.pruebas_pesadas --rescatar   # devuelve los chats de una ventana que murió
  python3 -m gestor_modelos.pruebas_pesadas --ver        # estado y últimos resultados

Llavero: la firma de operador se pide SIEMPRE al binario canónico
`~/.local/libexec/gestor-modelos/operador`, y solo con el HOME real del usuario. Con un HOME aislado
(copia privada del backend, pruebas) el caso queda «sin firma» en vez de abrir el diálogo de contraseña
del llavero de Inicio de sesión: el binario copiado no satisface la ACL del elemento.
"""

from __future__ import annotations

import contextlib
import json
import math
import os
import pwd
import re
import signal

from . import cantidades, registro_puertos, rutas, util
from .almacenamiento_config import aviso_sin_almacen
from .idioma_frases import para_la_persona
from .tabla_procesos import salida_ps
import subprocess
import sys
import time

H = os.path.expanduser("~")
# El operador solo existe en la instalación canónica del usuario. Una copia
# privada del backend (HOME aislado) lleva un binario ad hoc cuya ruta y cdhash
# no satisfacen la ACL del elemento del llavero: securityd abriría el diálogo
# «quiere usar la información confidencial…» pidiendo la contraseña de Inicio
# de sesión. Por eso nunca se resuelve desde `H`.
H_CANONICO = pwd.getpwuid(os.getuid()).pw_dir
DIR = rutas.ESTADO   # el estado declarado en raices.json o el que ya existe; nunca una ruta literal
ESTADO = rutas.estado("pruebas-pesadas.json")
RESULTADOS = rutas.estado("pruebas-pesadas.jsonl")
INFORME = rutas.estado("pruebas-pesadas.md")
AVISOS = rutas.estado("pruebas-pesadas-avisos.json")
MUESTRAS = rutas.estado("pruebas-pesadas-agentes.json")
INTENTOS = rutas.estado("pruebas-pesadas-intentos.json")
CERRADURA = rutas.estado("pruebas-pesadas.lock")
SALIDA_RUNNER = rutas.estado("pruebas-pesadas-runner.log")
LOG = rutas.ruta_propia_aislada("pruebas-pesadas.log")
MC = rutas.orden_propia("modelos-control")
OPERADOR = f"{H_CANONICO}/.local/libexec/gestor-modelos/operador"
NVME = rutas.NVME


def _nvme_montado() -> bool:
    """La raíz de datos existe y responde (un recurso de red caído cuenta como no montado, sin quedarse colgado)."""
    from .almacenamiento_config import inaccesible
    return not inaccesible(NVME) and os.path.isdir(NVME)


CHATS = ("inkling-2-mini", "ternary-bonsai-2.5-27b")
CONTEXTO = 262144
MADRUGADA = (0, 7)                 # preferiblemente de madrugada
OCIOSO_MIN_DENTRO = 15             # sin uso de los chats durante X minutos dentro de la madrugada
OCIOSO_MIN_FUERA = 60              # fuera de ella, se exige el cuádruple
FACTOR_ARRANQUE = 1.15             # margen de memoria libre para arrancar un caso
UMBRAL_CPU_S = 3.0                 # CPU acumulada por agente entre dos muestras: por encima, está trabajando
MAX_INTENTOS = 2                   # por caso y ventana; después se avisa y se deja de insistir
ESPERA_REINTENTO_S = 6 * 3600      # entre intentos fallidos
PRESUPUESTO_S = 5 * 3600           # tope de la sesión entera (con tope individual de hasta 2 h por caso)
ESPERA_ANOTAR_S = 1800             # no repetir el mismo motivo en el registro más de una vez cada media hora
MUESTRA_S = 3.0                    # cada cuánto se mira memoria y estado del trabajo
REINTENTOS_RECARGA = 3
ESPERA_SALUD_RECARGA = 20
TIMEOUT_RESPUESTA_RECARGA = 15
PAUSA_RECARGA = 2


# Casos pendientes de `componentes`. `subida_gib` es la memoria cableada que hay que tener libre; `pico_gib` es el
# pico absoluto medido y se guarda para el informe. `subida_medida` marca que esa subida sale de una medición
# registrada (ver `fuente`) y no de una estimación.
PLAN = {
    "magnitude": {
        "nombre": "Qwen3.8 Flash Next Q2_0 con Magnitude (benchmark corto)",
        "clase": "benchmark",
        "modelo": "qwen3.8-flash-next", "motor": "magnitude",
        "peticion": {"medidas": ["ttft", "prefill", "decode", "memoria"],
                     "longitudes_prompt": [1024, 8192], "profundidades_generacion": [0]},
        "pico_gib": 85.5, "subida_gib": 80.9, "subida_medida": True, "margen_gib": 8.0, "limite_s": 7200,
        "fuente": "Medida propia: pico 85,5 GB con 4,6 antes (subida 80,9); el benchmark de "
                  "32K se canceló a 0/4 medidas. Este repite con 1K/8K y decode 0, como pidió el traspaso."},
    "wan14b": {
        "nombre": "Wan 2.2 A14B texto a vídeo a 10 pasos (fp8, dos modelos)",
        "clase": "generacion",
        "tipo": "video", "modo": "txt2vid", "plantilla": "wan22-14b-t2v",
        "modelo": "diffusion_models/huggingface/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors",
        "prompt": "Olas suaves rompiendo en una playa al atardecer, cámara lenta, luz dorada",
        # Ventana pesada: 10 pasos (5 de ruido alto y 5 de bajo) y 49 fotogramas en vez de los 81 del flujo oficial.
        # Una generación gastó 74 min en 5 pasos de 10 con 81 fotogramas; con 49 el trabajo baja un 40 % y los 10
        # pasos caben en el límite de 2 h. La geometría se anota en el informe para no comparar peras con manzanas.
        "parametros": {"ancho": 640, "alto": 640, "fotogramas": 49, "seed": 20261127, "pasos": 10, "pasos_alto": 5},
        "pico_gib": 98.4, "subida_gib": 94.4, "subida_medida": True, "margen_gib": 8.0, "limite_s": 7200,
        "fuente": "Medida propia: pico 98,4 GB con 4,0 antes (subida 94,4) en el paso 5/10 de "
                  "20 con 81 fotogramas; con 10 pasos y 49 fotogramas cabría en la ventana. El pico no incluyó el "
                  "VAE: el margen lo cubre."},
    "wan5b": {
        "nombre": "Wan 2.2 TI2V-5B texto a vídeo guardado en galería",
        "clase": "generacion",
        "tipo": "video", "modo": "txt2vid", "plantilla": "wan22-5b-t2v",
        "modelo": "diffusion_models/huggingface/wan2.2_ti2v_5B_fp16.safetensors",
        "prompt": "Olas suaves rompiendo en una playa al atardecer, cámara lenta, luz dorada",
        "parametros": {"ancho": 1280, "alto": 704, "fotogramas": 49, "pasos": 20, "guia": 5.0,
                       "seed": 20261126},
        "pico_gib": 61.0, "subida_gib": 55.5, "subida_medida": True, "margen_gib": 8.0, "limite_s": 3600,
        "fuente": "Medida propia: generado en 378 s (49 fotogramas, salida efímera, 59,6 GB de "
                  "pico). Repetida en reposo: 381,9 s, 20 pasos y 49 fotogramas, pico "
                  "61,0 GB desde 6,2 GB (subida 54,8 GB). Se conserva la subida estimada de 55,5 GB como "
                  "máximo entre mediciones. Guarda la salida en la galería, para verificar el producto y no solo el "
                  "backend.",
    },
    "h3video": {
        "nombre": "MiniMax H3 texto a vídeo con audio (int8, guardado en galería)",
        "clase": "generacion",
        "tipo": "video", "modo": "txt2vid", "plantilla": "h3-t2v",
        "modelo": "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors",
        "prompt": "Olas suaves rompiendo en una playa al atardecer, cámara lenta, luz dorada",
        "parametros": {"ancho": 832, "alto": 480, "fotogramas": 124, "pasos": 20, "seed": 20261127},
        "pico_gib": 90.5, "subida_gib": 84.0, "margen_gib": 8.0, "limite_s": 7200,
        "fuente": "Medida propia en reposo: de H3 solo se había medido su modo imagen (24,8 GB de "
                  "subida); el vídeo no se había generado nunca. La familia h3-video de generar.py estima 84,0 GB "
                  "de subida para 832×480×124 con 50,22 GB de pesos en MPS, y se toma el extremo alto; el pico "
                  "absoluto es esa subida sobre los 6,5 GB en reposo.",
    },
    "idol3d": {
        "nombre": "IDOL de imagen a Gaussian Splat 3D guardado en galería",
        "clase": "generacion",
        "tipo": "3d", "modo": "img2splat", "motor_id": "idol-sdk", "plantilla": "idol-splat",
        "entradas": [{"rol": "imagen",
                      "ruta": "imagen/2026-11-26/ca1194aa/salida_00001_.png"}],
        "parametros": {"modo_entrada": "real", "pasos": 10, "gaussianos": 65536, "cfg": 3.0, "seed": 9182},
        # Medido en la ventana pesada: 25,5 GiB de subida cableada durante la carga (base 23,3 → pico 48,8) frente a
        # los 14 previstos; se deja 32 para cubrir los pasos y el VAE, que esa carga no pagó.
        "pico_gib": 48.8, "subida_gib": 32.0, "subida_medida": True, "margen_gib": 8.0, "limite_s": 3600,
        "fuente": "Medida propia en reposo: 25,5 GB de subida cableada al cargar y pico "
                  "absoluto 48,8 (el plan anterior pedía 14,0 y la guardia lo canceló: estaba mal calibrado). La "
                  "referencia daba 39,2 GB Metal / 14 GB cableados y una puerta de 40 GB. Este caso produce el .ply en "
                  "galería.",
    },
}
ORDEN = ("magnitude", "wan14b", "wan5b", "h3video", "idol3d")


def resolver_entradas(entradas: list[dict], *, raiz: str | None = None) -> list[dict]:
    """Resuelve las rutas relativas de `entradas` bajo la raíz de generaciones, impidiendo escapes."""
    if raiz is None:
        from . import rutas
        raiz = rutas.GENERACIONES
    raiz_real = os.path.realpath(raiz)
    resueltas = []
    for entrada in entradas:
        ruta = str(entrada.get("ruta") or "")
        if ruta and not os.path.isabs(ruta):
            candidata = os.path.normpath(os.path.join(raiz_real, ruta))
            if os.path.commonpath([candidata, raiz_real]) != raiz_real or candidata == raiz_real:
                raise ValueError(f"entrada fuera de la raíz de generaciones: {ruta}")
            ruta = candidata
        resueltas.append({**entrada, "ruta": ruta})
    return resueltas


def plan_vivo() -> dict:
    """El plan fijo de `componentes` más las comparativas de motores que haya programado el mantenedor.

    Se importa aquí (y no arriba) porque `comparativa_motores` importa este módulo al ejecutar un caso;
    cualquier fallo deja el plan fijo, que es lo que ya funcionaba."""
    try:
        from . import comparativa_motores
        return {**PLAN, **comparativa_motores.casos()}
    except Exception:   # noqa: BLE001 — sin comparativas se sigue con el plan de siempre
        return dict(PLAN)


# ── utilidades de estado y avisos (sin secretos: rutas, cifras y decisiones) ──────────────────────────────────


def log(msg: str) -> None:
    linea = f"[{time.strftime('%F %T')}] {msg}"
    print(linea, flush=True)
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        if os.path.isfile(LOG) and os.path.getsize(LOG) > 2 * 1024 * 1024:
            os.replace(LOG, LOG + ".1")
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(linea + "\n")
    except OSError:
        pass


def leer(ruta: str, defecto):
    try:
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return defecto


def guardar(ruta: str, datos) -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    tmp = ruta + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=1)
    os.replace(tmp, ruta)


def avisar(clave: str, texto: str) -> None:
    """Notificación una sola vez por clave; el vigilante la recoge para el menú."""
    pendientes = leer(AVISOS, {})
    if clave in pendientes:
        return
    pendientes[clave] = {"texto": texto[:400], "fecha": time.time()}
    guardar(AVISOS, pendientes)
    try:   # el texto va como argumento, nunca dentro del código de AppleScript
        subprocess.run(["osascript", "-e", "on run argv", "-e",
                        "display notification (item 1 of argv) with title (item 2 of argv)", "-e", "end run",
                        para_la_persona(texto)[:220], para_la_persona("Pruebas pesadas / modelos locales")],
                       capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        pass


def avisos_pendientes() -> dict:
    return leer(AVISOS, {})


def confirmar_aviso(clave: str) -> None:
    pendientes = leer(AVISOS, {})
    if clave in pendientes:
        pendientes.pop(clave)
        guardar(AVISOS, pendientes)


# ── decisiones (puras: se prueban con datos simulados, sin tocar la máquina) ──────────────────────────────────


def en_madrugada(ahora: float | None = None) -> bool:
    return MADRUGADA[0] <= time.localtime(ahora if ahora is not None else time.time()).tm_hour < MADRUGADA[1]


def ocioso_minimo(ahora: float | None = None) -> int:
    return OCIOSO_MIN_DENTRO if en_madrugada(ahora) else OCIOSO_MIN_FUERA


def memoria_requerida(caso: dict) -> float:
    """Lo que la guardia debe dejar libre: la subida medida más el margen del caso (el VAE y el sistema)."""
    return round(float(caso["subida_gib"]) + float(caso["margen_gib"]), 1)


def memoria_de_arranque(caso: dict) -> float:
    """Memoria libre mínima para arrancar. El margen de `FACTOR_ARRANQUE` va sobre la subida medida si el caso tiene
    medición registrada (`subida_medida`) y sobre lo que pide si no la tiene; nunca menos de lo que pide. Redondeada
    hacia arriba a la décima (la resolución de las lecturas)."""
    pide = memoria_requerida(caso)
    base = float(caso["subida_gib"]) if caso.get("subida_medida") else pide
    return max(math.ceil(round(base * FACTOR_ARRANQUE * 10, 6)) / 10, pide)


def memoria_suficiente(caso: dict, memoria: dict) -> tuple[bool, str]:
    """Dos comprobaciones: lo que el sistema puede entregar sin swap y lo que queda bajo el techo del cableado.
    `liberable_gib` es lo que ocupaban los chats y se recuperará al pararlos: la decisión se toma con eso ya libre.
    (La huella de un chat es de archivo y Metal, no cableada: se suma a lo disponible, no se resta del wired.)"""
    requiere = memoria_de_arranque(caso)
    extra_pct = round((FACTOR_ARRANQUE - 1) * 100)
    detalle = (f"; {extra_pct} % sobre {cantidades.cifra(caso['subida_gib'])} de subida medida" if caso.get("subida_medida")
               else f" + {extra_pct} %")
    pide = f"hacen falta {cantidades.memoria(requiere)} de memoria libre ({cantidades.cifra(memoria_requerida(caso))} del plan{detalle})"
    liberable = float(memoria.get("liberable_gib") or 0)
    disponible = memoria.get("disponible_gib")
    if disponible is None:
        return False, "no se pudo medir la memoria libre"
    entregable = round(float(disponible) + liberable, 1)
    if entregable < requiere:
        extra = f" (con los {liberable:.1f} de los chats)" if liberable else ""
        return False, f"{pide} y el sistema puede entregar {cantidades.memoria(entregable)}{extra}"
    total, wired, margen = memoria.get("total_gib"), memoria.get("wired_gib"), memoria.get("margen_gib")
    if total is not None and wired is not None:
        libre = round(float(total) - float(wired) - float(margen if margen is not None else 8.0), 1)
        if libre < requiere:
            return False, f"{pide} y quedan {cantidades.memoria(max(libre, 0))} bajo el techo"
    return True, ""


def ventana(memoria: dict, *, ahora: float | None = None, montado: bool = True,
            agentes: int = 0, ultima_peticion: float | None = None, chats_trabajando=(),
            generando: int = 0, casos=None, plan=None) -> dict:
    """¿Se puede abrir la ventana ahora? Devuelve el motivo exacto del no.
    `casos`: los pendientes, en orden; basta con que quepa uno (cada caso se vuelve a medir antes de arrancar).
    `solo_memoria` marca el no que es únicamente por falta de memoria."""
    plan = plan or PLAN
    datos = {"memoria": memoria, "minutos_sin_uso": None, "ocioso_minimo": ocioso_minimo(ahora)}
    if not montado:
        return {"ok": False, "motivo": aviso_sin_almacen(), **datos}
    if agentes:
        return {"ok": False, "motivo": f"hay {agentes} proceso(s) de agente trabajando", **datos}
    if generando:
        return {"ok": False, "motivo": f"hay {generando} proceso(s) de generación o descarga", **datos}
    if chats_trabajando:
        return {"ok": False, "motivo": "los chats están trabajando: " + ", ".join(chats_trabajando), **datos}
    if ultima_peticion:
        minutos = round(((ahora if ahora is not None else time.time()) - float(ultima_peticion)) / 60, 1)
        datos["minutos_sin_uso"] = minutos
        if util.reciente(ultima_peticion, datos["ocioso_minimo"] * 60, ahora):
            return {"ok": False, "motivo": f"hubo uso de un chat hace {minutos:.0f} min "
                                           f"(<{datos['ocioso_minimo']} exige {'la madrugada' if en_madrugada(ahora) else 'el día'})",
                    **datos}
    candidatos = [plan[c] for c in casos] if casos else [_unico_caso(ahora, plan)]
    medidas = [memoria_suficiente(c, memoria) for c in candidatos]
    if not any(ok for ok, _motivo in medidas):
        return {"ok": False, "motivo": medidas[0][1], "solo_memoria": True, **datos}
    return {"ok": True, "motivo": "máquina ociosa", **datos}


def _unico_caso(ahora: float | None, plan: dict | None = None) -> dict:
    """El caso más exigente del plan: la ventana se decide antes de saber cuál toca (los dos caben o no)."""
    return max((plan or PLAN).values(), key=lambda c: memoria_requerida(c))


def _hecho(estado: dict, clave: str, plan: dict) -> dict:
    """Lo que consta de un caso. Un encargo nuevo con la misma clave empieza de cero."""
    h = (estado.get("hechos") or {}).get(clave) or {}
    return h if h.get("encargo") == (plan.get(clave) or {}).get("encargo") else {}


def agotados(estado: dict, plan: dict | None = None) -> list[str]:
    """Casos que ya no se van a reintentar y no llegaron a un resultado final: se avisa una vez y se deja."""
    plan = plan or PLAN
    salida = []
    for clave in [*ORDEN, *[k for k in plan if k not in ORDEN]]:
        h = _hecho(estado, clave, plan)
        if h.get("estado") in (None, "completado", "medido", "descartado"):
            continue
        if int(h.get("intentos") or 0) >= MAX_INTENTOS:
            salida.append(clave)
    return salida


def elegir(estado: dict, ahora: float | None = None, plan: dict | None = None) -> list[str]:
    """Los casos que quedan por hacer, en orden. Un caso con resultado final no vuelve; uno fallido se reintenta
    (como mucho `MAX_INTENTOS` y con `ESPERA_REINTENTO_S` entre intentos). Uno aplazado porque la máquina se ocupó
    vuelve en cuanto está ociosa, salvo que pida `esperar`."""
    plan = plan or PLAN
    ahora = time.time() if ahora is None else ahora
    salida = []
    for clave in [*ORDEN, *[k for k in plan if k not in ORDEN]]:
        if clave not in plan:
            continue
        h = _hecho(estado, clave, plan)
        if h.get("estado") in ("completado", "medido", "descartado"):
            continue
        if int(h.get("intentos") or 0) >= MAX_INTENTOS:
            continue
        ultimo = float(h.get("ultimo") or 0)
        sin_espera = h.get("estado") in (None, "en_curso", "aplazado") and not h.get("esperar")
        if ultimo and not sin_espera and util.reciente(ultimo, ESPERA_REINTENTO_S, ahora):
            continue
        salida.append(clave)
    return salida


def debe_cancelar(caso: dict, muestra: dict) -> tuple[bool, str]:
    """Guardia de un caso en marcha: tiempo, memoria fuera del plan y presión alta sostenida."""
    if float(muestra.get("segundos") or 0) > float(caso["limite_s"]):
        return True, f"límite de tiempo ({int(caso['limite_s'] / 60)} min)"
    base, wired = muestra.get("base_gib"), muestra.get("wired_gib")
    if base is not None and wired is not None:
        subida = float(wired) - float(base)
        tope = float(caso["subida_gib"]) + float(caso["margen_gib"])
        if subida > tope:
            return True, f"memoria cableada {cantidades.memoria(subida)} por encima del plan ({cantidades.cifra(tope)})"
    if int(muestra.get("presion") or 1) >= 2:
        return True, f"presión de memoria {muestra['presion']}"
    return False, ""


def resumen_sesion(salida: dict) -> str:
    """Texto de la notificación: resultado por caso y estado de la recarga."""
    partes = []
    for r in salida.get("casos") or []:
        pico = r.get("wired_pico_gib")
        partes.append(f"{r['caso']}: {r.get('resultado')}"
                      + (f" (pico {cantidades.memoria(pico)})" if isinstance(pico, (int, float)) else "")
                      + (f", {r['motivo']}" if r.get("motivo") else ""))
    if salida.get("abortado"):
        partes.append("ventana cerrada: " + str(salida["abortado"]))
    recarga = salida.get("recarga") or {}
    if recarga.get("chats"):
        estados = ", ".join(
            f"{c['id']} {c.get('estado')}" + (f" ({c['motivo']})" if c.get("motivo") else "")
            for c in recarga["chats"]
        )
        partes.append("chats: " + estados)
    if not recarga.get("ok", True):
        partes.insert(0, "recarga de chats incompleta")
    return "; ".join(partes)[:380] or "pruebas pesadas: nada que hacer"


# ── lectura de la máquina (todo inyectable para las pruebas) ──────────────────────────────────────────────────


def _get(url: str, timeout: float = 3):
    import urllib.request
    with urllib.request.urlopen(url, timeout=timeout) as r:
        return json.loads(r.read() or b"null")


def mc(*args: str, entrada: dict | None = None, timeout: int = 600) -> dict:
    r = subprocess.run([MC, *args], input=json.dumps(entrada) if entrada is not None else None, capture_output=True,
                       text=True, timeout=timeout)
    try:
        datos = json.loads(r.stdout)
        return datos if isinstance(datos, dict) else {"error": {"codigo": "cli", "mensaje": "salida inesperada"}}
    except ValueError:
        return {"error": {"codigo": "cli", "mensaje": (r.stderr or r.stdout)[-300:]}}


def servicios_chat(catalogo: dict | None = None) -> list[dict]:
    """Los dos chats compartidos del catálogo, con su servicio y su puerto."""
    from . import memoria as _memoria
    cat = catalogo if catalogo is not None else _memoria.catalogo()
    salida = []
    for ident in CHATS:
        srv = (cat.get(ident) or {}).get("compartido") or {}
        if srv.get("servicio") and srv.get("puerto"):
            salida.append({"id": ident, "servicio": srv["servicio"], "puerto": int(srv["puerto"])})
    return salida


def chat_ocioso(servicio: dict, get=_get) -> bool:
    """Como el gestor: ningún slot procesando y ninguna petición en vuelo."""
    try:
        slots = get(f"http://127.0.0.1:{servicio['puerto']}/slots")
        if isinstance(slots, list) and any(isinstance(x, dict) and x.get("is_processing") for x in slots):
            return False
    except Exception:   # noqa: BLE001 — sin /slots (mtplx) se miran las peticiones en vuelo
        pass
    try:
        salud = get(f"http://127.0.0.1:{servicio['puerto']}/health")
    except Exception:   # noqa: BLE001
        salud = None
    if isinstance(salud, dict) and (salud.get("active_requests") or salud.get("en_vuelo")):
        return False
    try:
        with open(f"{H}/.config/modelos-locales/instancias.json", encoding="utf-8") as f:
            instancias = json.load(f) or {}
    except (OSError, ValueError):
        instancias = {}
    for datos in (instancias.values() if isinstance(instancias, dict) else []):
        try:
            h = get(f"http://127.0.0.1:{int(datos['puerto'])}/health")
        except Exception:   # noqa: BLE001
            continue
        if isinstance(h, dict) and h.get("modelo") == servicio["id"] and int(h.get("en_vuelo") or 0) > 0:
            return False
        # Un chat por su servidor dedicado no cambia el modelo de la instancia.
        if util.en_vuelo_dedicado(h, servicio["id"]):
            return False
    return True


def chats_trabajando(get=_get) -> list[str]:
    """Los chats que ahora responden (cargados) y están trabajando."""
    salida = []
    for servicio in servicios_chat():
        try:
            get(f"http://127.0.0.1:{servicio['puerto']}/health", 1.5)
        except Exception:   # noqa: BLE001 — apagado: nada que esperar
            continue
        if not chat_ocioso(servicio, get):
            salida.append(servicio["id"])
    return salida


def ultima_peticion(modelos=CHATS, ruta: str | None = None) -> tuple[float | None, str | None]:
    """La petición más reciente a los chats en `peticiones.jsonl` (solo ts y modelo: no se lee texto)."""
    ruta = ruta or rutas.estado("peticiones.jsonl")
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            lineas = f.readlines()[-800:]
    except OSError:
        return None, None
    ultima, cual = None, None
    for linea in lineas:
        try:
            fila = json.loads(linea)
        except ValueError:
            continue
        if fila.get("modelo") in modelos:
            ts = float(fila.get("ts") or 0)
            if ultima is None or ts > ultima:
                ultima, cual = ts, fila.get("modelo")
    return ultima, cual


def memoria_actual() -> dict:
    from . import memoria as _memoria
    from . import procesos
    from .comparativa_motores import memoria_disponible   # la misma lectura que usa la comparativa al cargar un motor
    presion = procesos.presion_memoria()
    try:
        margen = _memoria.margen_sistema_gib(presion)
    except Exception:   # noqa: BLE001
        margen = 8.0
    try:   # lo que devolverán los chats al pararlos: la ventana se decide con eso ya libre
        vivo = _memoria.en_vivo()
        liberable = round(sum(float((vivo.get("modelos") or {}).get(i, {}).get("huella_gib") or 0)
                              for i in CHATS), 1)
    except Exception:   # noqa: BLE001
        liberable = 0.0
    return {"total_gib": procesos.ram_total_gib(), "wired_gib": procesos.wired_gib(), "presion": presion,
            "margen_gib": margen, "liberable_gib": liberable, **memoria_disponible()}


def _ps() -> list[tuple[int, int, float, str]]:
    """(pid, ppid, segundos de CPU, orden) de todos los procesos; nunca devuelve el orden hacia fuera."""
    salida = salida_ps(["ps", "-axo", "pid=,ppid=,time=,command="])
    filas = []
    for linea in salida.splitlines():
        partes = linea.split(None, 3)
        if len(partes) != 4:
            continue
        try:
            pid, ppid = int(partes[0]), int(partes[1])
            m, _, resto = partes[2].rpartition(":")
            h, _, m = m.rpartition(":")
            cpu = (int(h) if h else 0) * 3600 + int(m or 0) * 60 + float(resto)
        except ValueError:
            continue
        filas.append((pid, ppid, cpu, partes[3]))
    return filas


CLIS_AGENTE = re.compile(r"(?<![\w.-])(claude|codex|omp|deepseek|dsh|gentle-shell|gemini|opencode|"
                         r"command-code|cmdc-deepseek|hermes)(?![\w.-])", re.I)


def agentes_muestrear(filas: list | None = None) -> dict[int, float]:
    """CPU acumulada (propia y de sus hijos) de cada proceso de agente. Las apps de /Applications no cuentan: son
    interfaces, no workers."""
    filas = _ps() if filas is None else filas
    hijos, cpu = {}, {}
    for pid, ppid, segundos, _orden in filas:
        hijos.setdefault(ppid, []).append(pid)
        cpu[pid] = segundos
    salida = {}
    for pid, _ppid, _segundos, orden in filas:
        if "/Applications/" in orden or not CLIS_AGENTE.search(orden):
            continue
        total, pila = 0.0, [pid]
        while pila:
            x = pila.pop()
            total += cpu.get(x, 0.0)
            pila.extend(hijos.get(x, []))
        salida[pid] = total
    return salida


def agentes_trabajando(previo: dict, actual: dict, umbral: float = UMBRAL_CPU_S) -> dict:
    """Los que gastaron CPU desde la muestra anterior (o acaban de aparecer). `previo` son cuentas de la pasada
    anterior, con el pid como clave en texto."""
    antes = {int(k): float(v) for k, v in (previo or {}).items()}
    salida = {}
    for pid, cpu in actual.items():
        if pid not in antes:
            salida[pid] = None          # recién aparecido: puede estar arrancando, se cuenta como trabajo
        elif cpu - antes[pid] >= umbral:
            salida[pid] = round(cpu - antes[pid], 1)
    return salida


def guardia_actividad(*, muestrear=None, trabajando=None) -> callable:
    """Callable para la guardia de un caso en marcha: True si apareció trabajo ajeno (un agente que gasta CPU).
    Toma una muestra de referencia al crearse: lo que ya estaba ocioso no cuenta."""
    muestrear = muestrear or agentes_muestrear
    trabajando = trabajando or agentes_trabajando
    estado = {"previo": muestrear()}

    def revisar() -> bool:
        actual = muestrear()
        aparecio = bool(trabajando(estado["previo"], actual))
        estado["previo"] = actual
        return aparecio

    return revisar


def procesos_ocupados(filas: list | None = None) -> int:
    """Generaciones, benchmarks, descargas o ComfyUI en marcha (sin mirar sus argumentos)."""
    filas = _ps() if filas is None else filas
    patron = re.compile(r"modelos-generar|generar\.py|generar-recursos|comfyui|benchmark-ejecutar|"
                        r"modelos-descargas", re.I)
    propios = ("modelos-vigilante", "harness-mantenimiento", "gestor_modelos.pruebas_pesadas")
    return sum(1 for _pid, _ppid, _cpu, orden in filas
               if patron.search(orden) and not any(p in orden for p in propios))


# ── parar y recargar los chats ───────────────────────────────────────────────────────────────────────────────


def parar_chats(*, espera_s: int = 600, get=_get, ejecutar=subprocess.run, dormir=time.sleep,
                catalogo: dict | None = None) -> dict:
    """Para los chats cargados SOLO si están ociosos (espera hasta `espera_s`); devuelve los que paró para
    recargarlos. Nunca corta a uno que esté trabajando ni enciende uno que estuviera apagado: solo se devuelve al
    estado que tenía."""
    servicios = servicios_chat(catalogo)
    if not servicios:
        return {"ok": False, "parados": [], "motivo": "el catálogo no trae los dos chats compartidos"}
    limite = time.time() + espera_s
    while not all(chat_ocioso(s, get) for s in servicios):
        if time.time() > limite:
            return {"ok": False, "parados": [],
                    "motivo": "algún chat sigue trabajando tras la espera: no se corta nada"}
        log("esperando a que los chats terminen…")
        dormir(10)
    parados = []
    try:
        for servicio in servicios:
            try:
                get(f"http://127.0.0.1:{servicio['puerto']}/health", 2)
            except Exception as error:   # noqa: BLE001 — no estaba cargado: no hay nada que parar ni que devolver
                if not util.tarda(error):   # el que tarda sí lo está
                    continue
            log(f"paro {servicio['id']} ({servicio['servicio']})")
            parados.append(servicio)   # antes de pararlo: si se interrumpe, también hay que devolverlo
            ejecutar(["launchctl", "kill", "TERM", f"gui/{os.getuid()}/{servicio['servicio']}"],
                     capture_output=True, timeout=30)
            for _ in range(120):
                try:
                    get(f"http://127.0.0.1:{servicio['puerto']}/health", 2)
                except Exception as error:   # noqa: BLE001 — ya no responde: parado
                    if not util.tarda(error):
                        break
                dormir(0.5)
    except BaseException:   # TERM o fallo a medias: nadie más sabe aún qué se paró
        for servicio in parados:
            ejecutar(["launchctl", "kickstart", f"gui/{os.getuid()}/{servicio['servicio']}"],
                     capture_output=True, timeout=30)
        raise
    return {"ok": True, "parados": parados, "motivo": ""}


def _contexto_configurado(mc_fn=mc) -> dict:
    cap = mc_fn("capacidad", "--json")
    return {m["id"]: m for m in cap.get("modelos") or [] if m.get("id") in CHATS}


def _responde(puerto: int, modelo: str, timeout: int = TIMEOUT_RESPUESTA_RECARGA) -> dict:
    import urllib.request

    from gestor_modelos import carga
    cuerpo = json.dumps({"model": modelo, "messages": [{"role": "user", "content": "Di solo: OK"}],
                         "max_tokens": 8, "temperature": 0}).encode("utf-8")
    req = urllib.request.Request(f"http://127.0.0.1:{puerto}/v1/chat/completions", data=cuerpo,
                                 headers={"Content-Type": "application/json"}, method="POST")
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        datos = json.loads(r.read() or b"null")
    texto = carga.texto_generado(datos)
    return {"http": r.status, "responde": bool(texto), "texto": texto[:40],
            "segundos": round(time.time() - t0, 2)}


def recargar_chats(*, parados: list | None = None, get=_get, ejecutar=subprocess.run, mc_fn=mc,
                   dormir=time.sleep, responder=None, reintentos: int = REINTENTOS_RECARGA) -> dict:
    """Vuelve a encender los chats parados y comprueba que responden y que están a `CONTEXTO` tokens. Si el contexto
    configurado no fuera el de la ventana, lo fija antes de arrancar; si no se pudiera, se arranca igualmente y se
    avisa (mejor un chat cargado con otro contexto que ninguno)."""
    servicios = parados if parados is not None else servicios_chat()
    responder = responder or _responde
    salida = {"ok": True, "chats": [], "motivo": ""}
    if not servicios:
        salida.update(ok=False, motivo="no había chats que recargar")
        return salida
    for servicio in servicios:
        entrada = {"id": servicio["id"], "puerto": servicio["puerto"], "estado": "recargando"}
        try:
            antes = _contexto_configurado(mc_fn).get(servicio["id"]) or {}
            if int(antes.get("contexto_configurado") or 0) != CONTEXTO:
                log(f"{servicio['id']}: contexto {antes.get('contexto_configurado')} → {CONTEXTO}")
                mc_fn("contexto", servicio["id"], str(CONTEXTO))
        except Exception as error:   # noqa: BLE001
            entrada["aviso"] = f"no se pudo fijar el contexto: {type(error).__name__}"
        try:
            ejecutar(["launchctl", "kickstart", f"gui/{os.getuid()}/{servicio['servicio']}"],
                     capture_output=True, timeout=30)
        except Exception as error:   # noqa: BLE001
            entrada["aviso"] = f"no se pudo arrancar: {type(error).__name__}"
        ultimo_error = "el servicio no volvió a responder en /health"
        for intento in range(1, max(1, reintentos) + 1):
            saludable = False
            sondeos = max(1, int(ESPERA_SALUD_RECARGA / PAUSA_RECARGA))
            for sondeo in range(sondeos):
                servicio["puerto"] = registro_puertos.puerto_vigente(servicio["id"], servicio["puerto"])
                entrada["puerto"] = servicio["puerto"]
                try:
                    get(f"http://127.0.0.1:{servicio['puerto']}/health", 2)
                    saludable = True
                    break
                except Exception as error:   # noqa: BLE001
                    ultimo_error = f"/health: {type(error).__name__}"
                    if sondeo + 1 < sondeos:
                        dormir(PAUSA_RECARGA)
            if saludable:
                entrada["estado"] = "recargado"
                try:
                    comprobacion = responder(servicio["puerto"], servicio["id"])
                    entrada.update(comprobacion)
                    if comprobacion.get("responde"):
                        ultimo_error = ""
                        break
                    ultimo_error = "/v1/chat/completions no devolvió contenido en choices[0].message.content"
                except Exception as error:   # noqa: BLE001
                    entrada["responde"] = False
                    codigo = getattr(error, "code", None)
                    ultimo_error = (f"/v1/chat/completions respondió HTTP {codigo}"
                                    if isinstance(codigo, int)
                                    else f"/v1/chat/completions: {type(error).__name__}")
                if intento < reintentos:
                    log(f"{servicio['id']}: la comprobación de chat falló ({ultimo_error}); reintento {intento + 1}/{reintentos}")
            elif intento < reintentos:
                log(f"{servicio['id']}: {ultimo_error}; reintento {intento + 1}/{reintentos}")
            if intento < reintentos:
                dormir(PAUSA_RECARGA)
        try:
            ahora_configurado = (_contexto_configurado(mc_fn).get(servicio["id"]) or {})
            entrada["contexto"] = ahora_configurado.get("contexto_configurado")
            entrada["cargado"] = bool(ahora_configurado.get("cargado"))
        except Exception:   # noqa: BLE001
            entrada["contexto"] = None
        if not entrada.get("responde"):
            # Espera aproximada: una ventana de salud por comprobación más la pausa entre comprobaciones.
            espera_s = max(1, reintentos) * ESPERA_SALUD_RECARGA + (max(1, reintentos) - 1) * PAUSA_RECARGA
            entrada.update(estado=f"no respondió tras {max(1, reintentos)} comprobaciones (≈{espera_s} s)",
                           motivo=ultimo_error)
            salida["ok"] = False
            avisar(f"recarga:{servicio['id']}", f"El chat {servicio['id']} no volvió a responder: {ultimo_error}. Use «Recargar».")
        else:
            entrada["estado"] = "recargado"
            confirmar_aviso(f"recarga:{servicio['id']}")
        salida["chats"].append(entrada)
    if not salida["ok"]:
        salida["motivo"] = "; ".join(
            f"{c['id']}: no volvió a responder ({c.get('motivo') or c.get('estado')})"
            for c in salida["chats"] if not c.get("responde")
        )
    _guardar_estado_recargas(salida["chats"])
    return salida


def recargar_chat(ident: str, **opciones) -> dict:
    """Recarga desde el menú un chat conocido y devuelve el diagnóstico de su comprobación."""
    if ident not in CHATS:
        return {"ok": False, "chats": [], "motivo": "chat desconocido"}
    servicio = next((chat for chat in servicios_chat() if chat["id"] == ident), None)
    if not servicio:
        return {"ok": False, "chats": [], "motivo": f"no hay configuración para {ident}"}
    return recargar_chats(parados=[servicio], **opciones)


def _guardar_estado_recargas(chats: list[dict]) -> None:
    estado = leer(ESTADO, {})
    recargas = estado.setdefault("recargas", {})
    for chat in chats:
        recargas[chat["id"]] = {
            "ok": bool(chat.get("responde")), "fecha": time.time(), "motivo": chat.get("motivo") or "",
        }
    guardar(ESTADO, estado)


# ── correr un caso (generación o benchmark) con guardia de memoria y de tiempo ────────────────────────────────


def _cancelar(jid: str, mc_fn=mc) -> dict:
    try:
        return mc_fn("trabajo", "cancelar", jid, "--json")
    except Exception as error:   # noqa: BLE001
        return {"error": {"codigo": "cli", "mensaje": type(error).__name__}}


def _cancelar_y_esperar(jid: str, mc_fn, dormir, intervalo: float) -> dict:
    """Cancela el trabajo y espera (20 sondeos) a que el motor cierre limpio; devuelve su último estado."""
    _cancelar(jid, mc_fn)
    estado = {}
    for _ in range(20):
        estado = mc_fn("trabajo", "estado", jid, "--json") or {}
        if estado.get("estado") in ("completado", "fallido", "cancelado"):
            break
        dormir(intervalo)
    return estado


@contextlib.contextmanager
def _sin_huerfanos(jid: str, mc_fn, dormir):
    """Si el seguimiento se interrumpe (TERM, Ctrl+C o un error), el trabajo no se queda ocupando memoria."""
    try:
        yield
    except BaseException:
        with contextlib.suppress(Exception):
            _cancelar_y_esperar(jid, mc_fn, dormir, MUESTRA_S)
        raise


def _seguir(jid: str, caso: dict, base: float | None, *, mc_fn=mc, wired_fn=None, dormir=time.sleep,
            reloj=time.monotonic, agente_fn=None, intervalo=None) -> dict:
    """Sigue el trabajo hasta el final, muestreando la memoria cableada. Devuelve el estado y el pico."""
    from . import procesos
    wired_fn = wired_fn or procesos.wired_gib
    intervalo = intervalo or MUESTRA_S
    t0 = reloj()
    pico = base or 0.0
    motivo = ""
    estado = {}
    vueltas = 0
    presion_previa = procesos.presion_memoria()
    while True:
        estado = mc_fn("trabajo", "estado", jid, "--json") or {}
        wired = wired_fn()
        if wired is not None:
            pico = max(pico, wired)
        if estado.get("estado") in ("completado", "fallido", "cancelado"):
            break
        presion = procesos.presion_memoria()
        # La presión solo cancela si se sostiene: un pico de una muestra no condena la medida.
        sostenida = presion if (presion or 1) >= 2 and (presion_previa or 1) >= 2 else 1
        presion_previa = presion
        cancelar, motivo = debe_cancelar(caso, {"segundos": reloj() - t0, "base_gib": base, "wired_gib": wired,
                                                "presion": sostenida})
        if not cancelar and agente_fn is not None and vueltas % 5 == 0 and agente_fn():
            cancelar, motivo = True, "apareció trabajo ajeno (agente o worker): se libera la máquina"
        if cancelar:
            log(f"{jid}: {motivo}; lo cancelo")
            estado = _cancelar_y_esperar(jid, mc_fn, dormir, intervalo)
            break
        vueltas += 1
        dormir(intervalo)
    return {"estado": estado.get("estado"), "error": estado.get("error"), "aplazado": estado.get("aplazado"),
            "metricas": estado.get("metricas"), "benchmark": estado.get("resultado"),
            "salidas": [s.get("ruta") for s in estado.get("salidas") or []],
            "duracion_s": round(reloj() - t0, 1), "wired_antes_gib": base, "wired_pico_gib": round(pico, 1) if pico else None,
            "wired_subida_gib": round(pico - base, 1) if base is not None and pico else None,
            "motivo": motivo}


def _lo_que_falta(comp: dict) -> str:
    """Las piezas que faltan, por su archivo o su papel, o el error de la consulta."""
    piezas = [str(f.get("nombre") or f.get("rol")) for f in comp.get("faltan") or [] if isinstance(f, dict)]
    error = comp.get("error")
    causa = error.get("mensaje") if isinstance(error, dict) else error
    return "faltan: " + ", ".join(piezas) if piezas else str(causa or "no se pudieron comprobar los componentes")


def correr_caso(clave: str, caso: dict, *, mc_fn=mc, wired_fn=None, dormir=time.sleep, reloj=time.monotonic,
                firmar=None, agente_fn=None) -> dict:
    """Lanza el caso y lo sigue. Devuelve el resultado ya clasificado (completado, cancelado, aplazado, rechazada…)."""
    if caso.get("clase") == "comparativa":
        from . import comparativa_motores
        return comparativa_motores.ejecutar_caso(caso)
    res = {"caso": clave, "nombre": caso["nombre"], "clase": caso["clase"],
           "limite_s": caso["limite_s"], "pico_medido_gib": caso["pico_gib"]}
    from . import procesos
    wired_fn = wired_fn or procesos.wired_gib
    if caso["clase"] == "generacion":
        peticion = {"version_contrato": 1, "tipo": caso["tipo"], "modo": caso["modo"],
                    "motor_id": caso.get("motor_id", "comfyui"),
                    "plantilla": {"id": caso["plantilla"], "version": 1},
                    "parametros": caso["parametros"], "efimero": bool(caso.get("efimero", False)),
                    "origen": "operador"}
        if caso.get("modelo"):
            comp = mc_fn("generar", "componentes", "--json-stdin", entrada={
                "version_contrato": 1, "modelo": caso["modelo"],
                "plantilla": {"id": caso["plantilla"], "version": 1}})
            if comp.get("estado") != "completo":
                return {**res, "resultado": "sin componentes",
                        "motivo": _lo_que_falta(comp)}
            rec = next((r for r in mc_fn("generar-recursos", "--json").get("recursos") or []
                        if r.get("id") == caso["modelo"]), None)
            if not rec:
                return {**res, "resultado": "sin modelo", "motivo": "el modelo no está instalado"}
            peticion["modelo"] = {"id": caso["modelo"], "sha256": rec["sha256"]}
            peticion["prompt"] = caso["prompt"]
        if caso.get("entradas"):
            peticion["entradas"] = resolver_entradas(caso["entradas"])
        base = wired_fn()
        salida = mc_fn("generar", "--json-stdin", entrada=peticion)
        if not salida.get("job_id"):
            return {**res, "resultado": "rechazada", "motivo": str(salida.get("error"))[:200]}
        res["job_id"] = jid = salida["job_id"]
        with _sin_huerfanos(jid, mc_fn, dormir):
            seguimiento = _seguir(jid, caso, base, mc_fn=mc_fn, wired_fn=wired_fn, dormir=dormir, reloj=reloj,
                                  agente_fn=agente_fn)
        res.update(seguimiento)
        if seguimiento["estado"] == "completado":
            res["resultado"] = "completado" if seguimiento["salidas"] else "sin salida"
        elif _aplazado_por_entorno(seguimiento):
            res["resultado"] = "aplazado"
        elif "límite de tiempo" in str(seguimiento.get("motivo") or "").lower():
            res["resultado"] = "timeout"
        else:
            res["resultado"] = "aplazado" if seguimiento["aplazado"] else seguimiento["estado"]
        return res
    # benchmark de chat: previsión, firma de operador y trabajo
    entrada = {"version_contrato": 1, "modelo_id": caso["modelo"], "motor": caso["motor"], **caso["peticion"]}
    previo = mc_fn("benchmark-ejecutar", "--json-stdin", entrada=entrada)
    huella = (previo.get("confirmacion") or {}).get("huella")
    res["prevision"] = previo.get("prevision")
    if not huella:
        return {**res, "resultado": "rechazada", "motivo": str(previo.get("error"))[:200]}
    firmar = firmar or _firmar_operador
    conf = firmar(huella)
    if not isinstance(conf, dict) or conf.get("error"):
        return {**res, "resultado": "sin firma", "motivo": str((conf or {}).get("error"))[:200]}
    base = wired_fn()
    salida = mc_fn("benchmark-ejecutar", "--json-stdin", entrada={**entrada, "confirmacion": conf})
    if not salida.get("job_id"):
        return {**res, "resultado": "rechazada", "motivo": str(salida.get("error"))[:200]}
    res["job_id"] = jid = salida["job_id"]
    with _sin_huerfanos(jid, mc_fn, dormir):
        seguimiento = _seguir(jid, caso, base, mc_fn=mc_fn, wired_fn=wired_fn, dormir=dormir, reloj=reloj,
                              agente_fn=agente_fn, intervalo=5.0)
    res.update(seguimiento)
    if seguimiento["estado"] == "completado" and not seguimiento["aplazado"]:
        res["resultado"] = "medido"
    elif _aplazado_por_entorno(seguimiento):
        res["resultado"] = "aplazado"
    elif "límite de tiempo" in str(seguimiento.get("motivo") or "").lower():
        res["resultado"] = "timeout"
    else:
        res["resultado"] = "aplazado" if seguimiento["aplazado"] else seguimiento["estado"]
    return res


def _aplazado_por_entorno(seguimiento: dict) -> bool:
    from . import avisos

    return bool(seguimiento.get("aplazado")) or avisos.es_causa_de_entorno(seguimiento.get("motivo") or "")


def _firmar_operador(huella: str) -> dict:
    # Con HOME aislado (copia privada del backend o pruebas) no se toca el
    # llavero real: el binario copiado no satisface la ACL y macOS pediría la
    # contraseña del llavero de Inicio de sesión. Se informa y el caso queda
    # «sin firma»; la ventana canónica sigue firmando con normalidad.
    if os.path.realpath(H) != os.path.realpath(H_CANONICO):
        return {"error": {"codigo": "firma",
                          "mensaje": "operador no disponible con HOME aislado: usa la instalación canónica"}}
    if not os.access(OPERADOR, os.X_OK):
        return {"error": {"codigo": "firma",
                          "mensaje": "falta el operador canónico en ~/.local/libexec/gestor-modelos"}}
    try:
        r = subprocess.run([OPERADOR, "firmar", "benchmark.ejecutar", huella], capture_output=True, text=True,
                           timeout=120)
        return json.loads(r.stdout)
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        return {"error": {"codigo": "firma", "mensaje": type(error).__name__}}


# ── registro, informe y sesión completa ──────────────────────────────────────────────────────────────────────


def registrar(clave: str, resultado: dict) -> None:
    from . import avisos

    estado = leer(ESTADO, {})
    h = estado.setdefault("hechos", {}).setdefault(clave, {})
    if h.get("encargo") != resultado.get("encargo"):
        h.clear()
        h["encargo"] = resultado.get("encargo")
    intentos = int(h.get("intentos") or 0)
    estado_caso = str(resultado.get("resultado") or "").lower()
    causa_ambiental = avisos.es_causa_de_entorno(resultado.get("motivo") or "")
    fallo_propio = estado_caso in ("fallido", "crash", "timeout", "error") and not causa_ambiental
    h.update({"intentos": intentos + int(fallo_propio), "ultimo": time.time(),
              "estado": resultado.get("resultado"), "job_id": resultado.get("job_id"),
              "duracion_s": resultado.get("duracion_s"), "wired_pico_gib": resultado.get("wired_pico_gib"),
              "motivo": resultado.get("motivo"), "esperar": bool(resultado.get("esperar"))})
    if resultado.get("resumen"):
        h["resumen"] = resultado.get("resumen")
    guardar(ESTADO, estado)
    try:
        os.makedirs(DIR, exist_ok=True)
        with open(RESULTADOS, "a", encoding="utf-8") as f:
            f.write(json.dumps({"fecha": time.strftime("%F %T"), **resultado}, ensure_ascii=False) + "\n")
    except OSError:
        pass


def _actualizar_caso(caso: str, *, estado_nuevo: str, ruta: str | None = None) -> bool:
    if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,120}", str(caso or "")):
        return False
    ruta = ruta or ESTADO
    estado = leer(ruta, {})
    hecho = (estado.get("hechos") or {}).get(caso)
    if not isinstance(hecho, dict):
        return False
    hecho.update(estado=estado_nuevo, ultimo=0, motivo="")
    if estado_nuevo == "pendiente":
        hecho["intentos"] = 0
    guardar(ruta, estado)
    return True


def reintentar(caso: str, *, ruta: str | None = None, ruta_avisos: str | None = None) -> bool:
    """Restablece el contador para reintentar el caso en la siguiente ventana ociosa."""
    actualizado = _actualizar_caso(caso, estado_nuevo="pendiente", ruta=ruta)
    if actualizado:
        avisos = leer(ruta_avisos or AVISOS, {})
        avisos.pop(f"agotado:{caso}", None)
        guardar(ruta_avisos or AVISOS, avisos)
    return actualizado


def descartar(caso: str, *, ruta: str | None = None, ruta_avisos: str | None = None) -> bool:
    """Retira el caso agotado de la cola automática sin borrar su resultado histórico."""
    actualizado = _actualizar_caso(caso, estado_nuevo="descartado", ruta=ruta)
    if actualizado:
        avisos = leer(ruta_avisos or AVISOS, {})
        avisos.pop(f"agotado:{caso}", None)
        guardar(ruta_avisos or AVISOS, avisos)
    return actualizado


def escribir_informe(salida: dict) -> None:
    filas = ["| Caso | Resultado | Duración (s) | Pico (GB) | Subida (GB) | Motivo |", "|---|---|---:|---:|---:|---|"]
    for r in salida.get("casos") or []:
        filas.append(f"| {r['nombre']} | {r.get('resultado')} | {r.get('duracion_s', '—')} | "
                     f"{r.get('wired_pico_gib', '—')} | {r.get('wired_subida_gib', '—')} | {r.get('motivo') or '—'} |")
    recarga = salida.get("recarga") or {}
    chats = "; ".join(f"{c['id']} ({c['puerto']}): {c.get('estado')}, contexto {c.get('contexto')}, "
                      f"responde {c.get('responde')}" for c in recarga.get("chats") or [])
    texto = "\n".join([
        f"# Pruebas pesadas · ventana del {salida.get('inicio')}", "",
        "Automáticas: las lanza el vigilante solo con la máquina ociosa. `subida` es la memoria cableada sobre la que "
        "había; los picos medidos son la guardia.", "", *filas, "",
        f"- Chats parados: {', '.join(s['id'] for s in salida.get('parados') or []) or '—'}",
        f"- Recarga: {chats or '—'}",
        f"- Ventana: {salida.get('abortado') or 'completa'}", "",
        "Detalle completo en `pruebas-pesadas.jsonl`.", ""])
    try:
        with open(INFORME, "a", encoding="utf-8") as f:
            f.write(texto + "\n")
    except OSError:
        pass


def ejecutar_plan(*, claves=None, parar=None, correr=None, recargar=None, ventana_fn=None,
                  reloj=time.monotonic, agente_fn=None, registrar_fn=None, avisar_fn=None,
                  informe_fn=None) -> dict:
    """Una sesión: decide qué queda, para los chats, corre los casos uno a uno y SIEMPRE recarga al final."""
    estado = leer(ESTADO, {})
    plan = plan_vivo()
    claves = list(claves if claves is not None else elegir(estado, plan=plan))
    salida = {"inicio": time.strftime("%F %T"), "casos": [], "recarga": {}, "abortado": None, "parados": []}
    if not claves:
        salida["abortado"] = "nada pendiente"
        return salida
    parar = parar or parar_chats
    correr = correr or (lambda clave, caso: correr_caso(clave, caso, agente_fn=agente_fn))
    recargar = recargar or recargar_chats
    ventana_fn = ventana_fn or (lambda clave: _ventana_ahora([clave], plan=plan))
    registrar_fn = registrar_fn or registrar
    avisar_fn = avisar_fn or avisar
    informe_fn = informe_fn or escribir_informe
    parados = []
    try:
        parada = parar()
        parados = parada.get("parados") or []
        salida["parados"] = parados
        if parados:
            _anotar_parados(parados)
        if not parada.get("ok"):
            salida["abortado"] = parada.get("motivo") or "no se pudo abrir la ventana"
            return salida
        t0 = reloj()
        for clave in claves:
            decision = ventana_fn(clave)
            if not decision.get("ok") and not decision.get("solo_memoria"):
                salida["abortado"] = decision.get("motivo")
                break
            log(f"→ {plan[clave]['nombre']}")
            if decision.get("ok"):
                resultado = correr(clave, plan[clave])
            else:   # no cabe con el margen: se aplaza este caso y se prueba el siguiente
                resultado = {"caso": clave, "nombre": plan[clave]["nombre"], "resultado": "aplazado",
                             "motivo": decision["motivo"]}
                log("  " + decision["motivo"])
            if plan[clave].get("encargo"):   # el que se ha ejecutado: puede haber ya otro en la cola con esta clave
                resultado = {**resultado, "encargo": plan[clave]["encargo"]}
            salida["casos"].append(resultado)
            registrar_fn(clave, resultado)
            log(f"  {resultado.get('resultado')} · {resultado.get('duracion_s')} s · pico "
                f"{cantidades.memoria(resultado.get('wired_pico_gib'))}")
            if resultado.get("cancelada"):
                salida["abortado"] = "la persona cargó un modelo"
                break
            if reloj() - t0 > PRESUPUESTO_S:
                salida["abortado"] = "presupuesto de la ventana agotado"
                break
        return salida
    finally:
        if parados:
            log("→ recargo los chats…")
            salida["recarga"] = recargar(parados=parados)
            if not salida["recarga"].get("ok"):
                log("⚠️ la recarga de chats no quedó completa: " + str(salida["recarga"].get("motivo")))
        informe_fn(salida)
        avisar_fn(f"sesion:{salida['inicio']}", resumen_sesion(salida))


def _ventana_ahora(casos=None, plan: dict | None = None) -> dict:
    ultima, _cual = ultima_peticion()
    return ventana(memoria_actual(), montado=_nvme_montado(),
                   agentes=0, ultima_peticion=ultima, chats_trabajando=chats_trabajando(),
                   generando=procesos_ocupados(), casos=casos, plan=plan)


def _anotar_parados(parados: list) -> None:
    """Deja en el estado qué chats se pararon: si el proceso muere de golpe, otro puede devolverlos a su sitio."""
    estado = leer(ESTADO, {})
    run = estado.get("en_curso") or {}
    if run:
        guardar(ESTADO, {**estado, "en_curso": {**run, "parados": [s["id"] for s in parados]}})


def pendiente_de_rescate(estado: dict | None = None) -> list[dict]:
    """Los chats que dejó parados una ventana que ya no vive (SIGKILL, reinicio): hay que devolverlos."""
    e = leer(ESTADO, {}) if estado is None else estado
    run = e.get("en_curso") or {}
    if not run or en_curso(e):
        return []
    ids = set(run.get("parados") or [])
    return [s for s in servicios_chat() if s["id"] in ids]


def rescatar(*, recargar=None, avisar_fn=None) -> dict:
    """Devuelve a su sitio los chats de una ventana que murió sin recargar y limpia su marca."""
    estado = leer(ESTADO, {})
    if en_curso(estado):
        return {"ok": True, "chats": [], "motivo": "la ventana sigue viva"}
    parados = pendiente_de_rescate(estado)
    estado.pop("en_curso", None)
    guardar(ESTADO, estado)
    if not parados:
        return {"ok": True, "chats": [], "motivo": "no había chats que devolver"}
    log("la ventana anterior murió sin recargar; devuelvo los chats a su sitio")
    resultado = (recargar or recargar_chats)(parados=parados)
    (avisar_fn or avisar)("rescate:" + ",".join(s["id"] for s in parados),
                          "Pruebas pesadas: la ventana anterior murió sin recargar; "
                          + ("chats devueltos a 262K" if resultado.get("ok") else
                             "la recarga no quedó completa: " + str(resultado.get("motivo"))))
    return resultado


# ── ganchos del vigilante ───────────────────────────────────────────────────────────────────────────────────


def en_curso(estado: dict | None = None) -> bool:
    from . import procesos
    e = leer(ESTADO, {}) if estado is None else estado
    run = e.get("en_curso") or {}
    return bool(run.get("pid")) and procesos.vivo(int(run["pid"]))


def ocupado() -> bool:
    """¿Hay una ventana o un rescate con la cerradura tomada? Evita lanzar uno nuevo cada minuto."""
    os.makedirs(DIR, exist_ok=True)
    with util.cerrojo(CERRADURA, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        return not cerrojo.adquirido


def lanzar_runner(*, python=None, modo: str = "--ejecutar") -> int | None:
    """Lanza la ventana (o su rescate) en un proceso aparte: el vigilante no se queda esperando dos horas."""
    os.makedirs(DIR, exist_ok=True)
    python = python or sys.executable
    orden = rutas.orden_python("gestor_modelos.pruebas_pesadas", modo, interprete=python)
    entorno = {**os.environ, "PYTHONPATH": os.path.dirname(os.path.dirname(os.path.realpath(rutas.__file__)))}
    try:
        registro = open(SALIDA_RUNNER, "ab")
        try:
            p = subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=registro, stderr=registro,
                                 start_new_session=True, cwd=rutas.cwd_seguro(), env=entorno)
        finally:
            registro.close()
        return p.pid
    except (OSError, RuntimeError) as error:   # RuntimeError: cwd_seguro rechaza un BRIDA_TMP inseguro
        log(f"no pude lanzar la ventana: {type(error).__name__}")
        return None


def _repetido(motivo: str, ahora: float | None = None) -> bool:
    """El mismo motivo no se anota en el registro más de una vez cada media hora: el vigilante pasa cada minuto."""
    ahora = time.time() if ahora is None else ahora
    previo = leer(INTENTOS, {})
    if previo.get("motivo") == motivo and util.reciente(previo.get("fecha"), ESPERA_ANOTAR_S, ahora):
        return True
    guardar(INTENTOS, {"motivo": motivo, "fecha": ahora})
    return False


def quizas(*, lanzar=None, ahora: float | None = None) -> str:
    """Una pasada del vigilante: ¿toca lanzar? Devuelve el motivo (para el registro) o "" si no hay nada que hacer."""
    estado = leer(ESTADO, {})
    if en_curso(estado) or ocupado():
        return ""
    if pendiente_de_rescate(estado):
        pid = (lanzar or lanzar_runner)(modo="--rescatar")
        motivo = ("la ventana anterior murió sin recargar los chats; lanzo el rescate"
                  + (f" (pid {pid})" if pid else " y no se pudo lanzar"))
        return "" if _repetido(motivo, ahora) else motivo
    if estado.get("en_curso"):
        estado.pop("en_curso", None)
        guardar(ESTADO, estado)
    plan = plan_vivo()
    for clave in agotados(estado, plan):
        h = _hecho(estado, clave, plan)
        avisar(f"agotado:{clave}", f"«{plan[clave]['nombre']}» no se completó tras {h.get('intentos')} intentos "
                                   f"({h.get('motivo') or 'sin detalle'}); no se reintenta solo. Revisar a mano.")
    pendientes = elegir(estado, ahora, plan)
    if not pendientes:
        return ""
    ultima, cual = ultima_peticion()
    muestras = leer(MUESTRAS, {})
    actual = agentes_muestrear()
    trabajando = agentes_trabajando(muestras, actual)
    if {str(pid): round(cpu, 2) for pid, cpu in actual.items()} != muestras:
        guardar(MUESTRAS, {str(pid): round(cpu, 2) for pid, cpu in actual.items()})
    decision = ventana(memoria_actual(), ahora=ahora, montado=_nvme_montado(),
                       agentes=len(trabajando), ultima_peticion=ultima, chats_trabajando=chats_trabajando(),
                       generando=procesos_ocupados(), casos=pendientes, plan=plan)
    if not decision["ok"]:
        motivo = "espero ventana ociosa: " + decision["motivo"] + (f" (última petición: {cual})" if cual else "")
        # Las cifras de memoria cambian en cada pasada: para no repetir el registro, es siempre el mismo motivo.
        return "" if _repetido("memoria" if decision.get("solo_memoria") else motivo, ahora) else motivo
    pid = (lanzar or lanzar_runner)()
    if not pid:
        return "la ventana estaba lista pero no se pudo lanzar"
    return f"lanzo la ventana ({', '.join(pendientes)}) con pid {pid}: {decision['motivo']}"


# ── línea de órdenes ───────────────────────────────────────────────────────────────────────────────────────


def _formatear_hora(ts) -> str:
    try:
        valor = float(ts)
    except (TypeError, ValueError):
        return ""
    if valor <= 0:
        return ""
    return time.strftime("%F %T", time.localtime(valor))


def _texto_resultado(hecho: dict) -> str:
    partes = []
    dur = hecho.get("duracion_s")
    if isinstance(dur, (int, float)) and dur > 0:
        partes.append(f"{dur:.1f} s")
    pico = hecho.get("wired_pico_gib")
    if isinstance(pico, (int, float)) and pico > 0:
        partes.append(f"pico {cantidades.memoria(pico)}")
    resumen = str(hecho.get("resumen") or "").strip()
    motivo = str(hecho.get("motivo") or "").strip()
    if resumen:
        partes.append(resumen)
    elif motivo:
        partes.append(motivo)
    return " · ".join(partes)


def resumen_estado(estado: dict | None = None, plan: dict | None = None) -> list[dict]:
    """Devuelve cada caso con clave, nombre, origen, estado, hora y resultado."""
    estado = leer(ESTADO, {}) if estado is None else estado
    plan = plan_vivo() if plan is None else plan
    hechos = estado.get("hechos") or {}
    claves = list(ORDEN)
    for clave in plan:
        if clave not in claves:
            claves.append(clave)
    for clave in hechos:
        if clave not in claves:
            claves.append(clave)
    en_curso_casos = set((estado.get("en_curso") or {}).get("casos") or []) if en_curso(estado) else set()
    filas = []
    for clave in claves:
        definicion = plan.get(clave) or {}
        hecho = _hecho(estado, clave, plan) if clave in plan else hechos.get(clave) or {}
        origen = "plan_fijo" if clave in PLAN else "comparativa"
        nombre = definicion.get("nombre") or hecho.get("nombre") or clave
        estado_caso = "en_curso" if clave in en_curso_casos else str(hecho.get("estado") or "pendiente")
        filas.append({
            "caso": clave,
            "nombre": nombre,
            "origen": origen,
            "estado": estado_caso,
            "hora": _formatear_hora(hecho.get("ultimo")),
            "resultado": _texto_resultado(hecho),
            "intentos": int(hecho.get("intentos") or 0),
            "duracion_s": hecho.get("duracion_s"),
            "wired_pico_gib": hecho.get("wired_pico_gib"),
        })
    return filas


def _estado_legible() -> str:
    estado = leer(ESTADO, {})
    plan = plan_vivo()
    lineas = ["Pruebas pesadas pendientes: " + (", ".join(elegir(estado, plan=plan)) or "ninguna")]
    for fila in resumen_estado(estado, plan=plan):
        if fila["caso"] in (estado.get("hechos") or {}) or fila["estado"] == "en_curso":
            hora = f" · {fila['hora']}" if fila["hora"] else ""
            res = f" · {fila['resultado']}" if fila["resultado"] else ""
            lineas.append(f"  {fila['caso']}: {fila['estado']}{hora} · intentos {fila['intentos']}{res}")
    if en_curso(estado):
        lineas.append("  en curso ahora: " + json.dumps(estado.get("en_curso"), ensure_ascii=False))
    return "\n".join(lineas)


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if "--ver" in argv:
        print(_estado_legible())
        return 0
    if "--en-seco" in argv:
        plan = plan_vivo()
        ultima, cual = ultima_peticion()
        memoria = memoria_actual()
        trabajando = agentes_trabajando(leer(MUESTRAS, {}), agentes_muestrear())
        pendientes = elegir(leer(ESTADO, {}), plan=plan)
        decision = ventana(memoria, montado=_nvme_montado(),
                           agentes=len(trabajando), ultima_peticion=ultima, chats_trabajando=chats_trabajando(),
                           generando=procesos_ocupados(), casos=pendientes, plan=plan)
        print(_estado_legible())
        hace = f"hace {round((time.time() - ultima) / 60)} min" if ultima else "sin datos"
        print(f"Agentes trabajando: {len(trabajando)} · última petición: {cual or '—'} ({hace})")
        print(f"Memoria: {json.dumps(memoria, ensure_ascii=False)}")
        print(f"Ventana: {'sí' if decision['ok'] else 'no'} — {decision['motivo']}")
        for clave in pendientes:
            caso = plan[clave]
            print(f"  {clave}: pide {cantidades.memoria(memoria_requerida(caso))}, arranca con {cantidades.cifra(memoria_de_arranque(caso))} libres"
                  f"{' (subida medida)' if caso.get('subida_medida') else ' (sin medición)'}"
                  f" · límite {caso['limite_s'] // 60} min")
        return 0
    if "--ejecutar" not in argv and "--rescatar" not in argv:
        print(__doc__)
        return 2
    os.makedirs(DIR, exist_ok=True)
    cerrojo = util.cerrojo(CERRADURA, no_bloqueante=True, plazo_s=0.05)
    cerrojo.__enter__()
    if not cerrojo.adquirido:
        log("ya hay una ventana de pruebas pesadas en marcha: no hago nada")
        return 3
    try:
        if "--rescatar" in argv:
            resultado = rescatar()
            print("rescate: " + (resultado.get("motivo") or "hecho"))
            return 0 if resultado.get("ok") else 1
        estado = leer(ESTADO, {})
        if en_curso(estado):
            log("la ventana anterior sigue viva: no hago nada")
            return 3
        if pendiente_de_rescate(estado):
            log("la ventana anterior murió sin recargar los chats: hay que rescatarla antes")
            return 3
        claves = elegir(estado, plan=plan_vivo())
        if not claves:
            log("nada pendiente")
            return 0
        decision = _ventana_ahora(claves, plan=plan_vivo())
        if not decision["ok"]:
            log("no abro la ventana: " + decision["motivo"])
            return 4
        guardar(ESTADO, {**estado, "en_curso": {"pid": os.getpid(), "inicio": time.time(), "casos": claves}})
        anterior = signal.getsignal(signal.SIGTERM)

        def _terminar(_signum, _frame):
            signal.signal(signal.SIGTERM, lambda *_: None)   # un segundo TERM no corta la limpieza
            raise SystemExit(143)

        signal.signal(signal.SIGTERM, _terminar)
        try:
            salida = ejecutar_plan(claves=claves, agente_fn=guardia_actividad())
        finally:
            signal.signal(signal.SIGTERM, anterior)
            limpio = leer(ESTADO, {})
            limpio.pop("en_curso", None)
            guardar(ESTADO, limpio)
        print(resumen_sesion(salida))
        return 0 if all(r.get("resultado") in ("completado", "medido") for r in salida.get("casos") or []) else 1
    finally:
        cerrojo.__exit__(None, None, None)


if __name__ == "__main__":
    raise SystemExit(main())
