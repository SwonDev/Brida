"""Comparativa automática de motores de chat.

Qué resuelve: cuando el mantenedor actualiza CUALQUIER motor de chat (oMLX, MTPLX, llama.cpp/PrismML,
MLX, Strata, Magnitude, Ollama…), no basta con que la versión nueva arranque: hay que medir si el motor
sigue siendo el mejor PARA CADA MODELO. Este módulo arma esa comparativa, la deja en la cola de
`pruebas_pesadas` (que solo la ejecuta en ventana ociosa, sin cortar a nadie), mide prefill y decode a
4K/16K/128K/262K, concurrencia 2 y 8, RAM por contexto y visión, elige el mejor motor y lo aplica con
vuelta atrás automática si el cambio no responde.

Cómo mide: arranca cada motor con `mcode-servidor --probar-spec` en un puerto de prueba (8890-8899),
que es la MISMA orden de arranque que usa el gestor (`comando_backend`), con su guardia de memoria. Nunca
toca los puertos 8810/8811 ni los servicios vivos. Para oMLX usa una base aislada en la biblioteca con
`mtp_enabled` (Lightning MTP) porque esas opciones viven en sus ajustes por modelo, no en la línea de
órdenes.

Cómo elige: puntuación ponderada (decode y prefill de referencia pesan 3; las celdas menores y
concurrencia, 1), normalizada por celda. Usa 128K como referencia salvo que el máximo del modelo sea
menor; entonces toma la mayor escala que sí admita. Una celda de referencia ausente o fallida deja el
resultado no concluyente con la causa registrada. Se exige que el motor actual no gane por menos del
10 %. La inestabilidad (guardia de memoria, errores) descalifica. Si el modelo tiene visión y el motor
actual responde a una imagen, el ganador también tiene que responder. El contexto aplicado es el MAYOR
medido con colchón (nunca uno fijo), limitado a la escalera del gestor (128K/256K/512K/1M).

Vuelta atrás: el cambio se anota en `cambios-motor.json` con el motor y contexto anteriores; la prueba de
humo posterior (respuesta + visión) y `modelos-vigilante` (servicio caído o sin responder durante la
ventana) lo deshacen con `modelos-control motor/contexto`.

CLI:
  python3.12 -m gestor_modelos.comparativa_motores --estado
  python3.12 -m gestor_modelos.comparativa_motores --tras-actualizaciones
  python3.12 -m gestor_modelos.comparativa_motores --comparar inkling-2-mini --motivo "oMLX 0.8.4"
  python3.12 -m gestor_modelos.comparativa_motores --plan
"""

from __future__ import annotations

import concurrent.futures
import contextlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
import urllib.error
import uuid

from gestor_modelos import (cantidades, causas_ajenas, evidencia_motores, motores_prueba, plantillas,
                            prueba_vision, rutas, util)
from gestor_modelos.almacenamiento_config import aviso_sin_almacen
from gestor_modelos.idioma_frases import para_la_persona
from gestor_modelos.tabla_procesos import salida_ps, salida_ps_pid


H = os.path.expanduser("~")
DIR = rutas.ESTADO
COLA = f"{DIR}/comparativas.json"
VERSIONES = f"{DIR}/versiones-motores.json"
CAMBIOS = f"{DIR}/cambios-motor.json"
AUDIT = f"{DIR}/comparativas.jsonl"
AVISOS = f"{DIR}/comparativa-avisos.json"
ESTADO_MOTORES = f"{DIR}/estado.json"
LOG = rutas.LOG_COMPARATIVA
CATALOGO = rutas.CATALOGO
OMLX_MODELOS = f"{H}/.omlx/model_settings.json"
CONTROL = rutas.orden_propia("modelos-control")
SERVIDOR = rutas.orden_propia("mcode-servidor")
NVME = rutas.NVME
RUNTIMES = f"{H}/AI/runtimes"
RUNTIMES_ELEGIDA = rutas.RUNTIMES_DEDICADOS
BASE_OMLX = f"{NVME}/omlx/benchmark"

CONTEXTOS = (4096, 16384, 131072, 262144)
SALIDA = {4096: 64, 16384: 64, 131072: 32, 262144: 32}
CONCURRENCIA = (2, 8)
CONCURRENCIA_CTX = 16384
CONCURRENCIA_SALIDA = 24
MARGEN_GIB = 10.0          # colchón al decidir la ventana
COLCHON_GIB = 8.0          # lo que debe quedar tras el contexto mayor para darlo por válido
MEJORA = 1.10              # un 10 % sobre el motor actual para cambiar (evita bailes por ruido)
CONTEXTO_MINIMO = 131072
ESPERA_S = 1200            # arranque en frío de un motor (llama.cpp con 262K es lento)
CELDA_S = 1800             # tope de una celda
ESPERA_SALIDA_S = 5        # lo que tarda en salir un motor al que se le ha cortado una petición
REPETIR_S = 6 * 3600       # entre dos pruebas de visión del mismo motor que no terminan
PLAZO_VISTAZO_S = 30   # enseñar una imagen al motor recién puesto, dentro del plazo de un relevo
TAMANOS = (131072, 262144, 524288, 1048576)
PESOS = {("prefill", 131072): 3.0, ("decode", 131072): 3.0, ("prefill", 4096): 1.0,
         ("decode", 4096): 1.0, ("decode", 16384): 1.0, ("conc", 2): 1.0, ("conc", 8): 1.0}
BASE_TEXTO = ("El motor de inferencia local reparte la carga entre la GPU y la memoria, mantiene el "
              "prefijo compartido y resume la conversación cuando el contexto crece. ")


# ── estado, registro y avisos (sin secretos: rutas, cifras y decisiones) ─────────────────────────────────────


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
    temporal = ruta + f".{os.getpid()}.tmp"
    with open(temporal, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=1)
    os.replace(temporal, ruta)


def detalle_error_medida(error: Exception) -> str:
    """Conserva la causa de transporte sin guardar URL, cuerpo ni texto arbitrario del servidor."""
    if isinstance(error, urllib.error.HTTPError):
        return f"HTTPError {error.code}"
    if isinstance(error, urllib.error.URLError):
        causa = error.reason
        codigo = getattr(causa, "errno", None)
        sufijo = f" errno {codigo}" if isinstance(codigo, int) else ""
        return f"URLError ({type(causa).__name__}{sufijo})"
    return type(error).__name__


def auditar(evento: str, **campos) -> None:
    try:
        os.makedirs(DIR, exist_ok=True)
        with open(AUDIT, "a", encoding="utf-8") as f:
            f.write(json.dumps({"fecha": time.strftime("%F %T"), "evento": evento, **campos},
                               ensure_ascii=False) + "\n")
    except OSError:
        pass


def avisar(clave: str, texto: str) -> None:
    """Notificación una sola vez por clave; el vigilante la recoge para el menú."""
    pendientes = leer(AVISOS, {})
    if clave in pendientes:
        return
    pendientes[clave] = {"texto": texto[:400], "fecha": time.time()}
    guardar(AVISOS, pendientes)
    try:
        subprocess.run(["osascript", "-e", "on run argv", "-e",
                        "display notification (item 1 of argv) with title (item 2 of argv)", "-e", "end run",
                        para_la_persona(texto)[:220], para_la_persona("Motores locales / comparativa")],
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


# ── versiones: qué motor cambió desde la última pasada ───────────────────────────────────────────────────────


def enlaces(raices=(RUNTIMES_ELEGIDA, RUNTIMES)) -> dict:
    """Versión activa según los enlaces `<raíz>/<motor>/actual` y el enlace `omlx`."""
    salida = {}
    for raiz in raices:
        try:
            nombres = os.listdir(raiz)
        except OSError:
            continue
        for nombre in nombres:
            ruta = os.path.join(raiz, nombre)
            actual = os.path.join(ruta, "actual")
            if os.path.islink(actual):
                salida[nombre] = os.path.basename(os.path.realpath(actual))
            elif nombre == "omlx" and os.path.islink(ruta):
                salida["omlx"] = os.path.basename(os.path.realpath(ruta)).removeprefix("omlx-")
    return salida


def versiones_actuales(estado: dict | None = None, enlaces_fn=enlaces) -> dict:
    """La versión instalada de cada motor: `estado.json` (lo escribe cada actualizador) y, encima, los
    enlaces reales de los runtimes, que son la fuente de verdad de lo que se ejecuta."""
    datos = leer(ESTADO_MOTORES, {}) if estado is None else estado
    salida = {}
    for motor, campos in (datos or {}).items():
        if isinstance(campos, dict) and campos.get("instalada"):
            salida[motor] = str(campos["instalada"])
    salida.update(enlaces_fn())
    return salida


def cambios(previas: dict, actuales: dict) -> dict:
    """Motores cuya versión instalada cambió (o que aparecen por primera vez) desde la pasada anterior."""
    return {motor: actuales[motor] for motor in actuales if previas.get(motor) != actuales[motor]}


def registrar_versiones(actuales: dict, ruta: str = VERSIONES) -> dict:
    previas = leer(ruta, {})
    anteriores = (previas.get("motores") or {}) if isinstance(previas, dict) else {}
    if actuales != anteriores:
        guardar(ruta, {"motores": actuales, "fecha": time.time()})
    return anteriores


# ── plan: motores candidatos y celdas que caben ──────────────────────────────────────────────────────────────


def catalogo(ruta: str = CATALOGO) -> dict:
    datos = leer(ruta, {}) or {}
    return {k: v for k, v in datos.get("modelos", datos).items() if isinstance(v, dict) and not v.get("ambiguo")}


def motores_candidatos(spec: dict, existe=os.path.isfile, *, bloqueados: bool = False) -> list[str]:
    """Motores que se pueden comparar para este modelo: tienen binario instalado, el registro no los bloquea ni
    los marca experimentales, este Mac cumple sus requisitos y el modelo declara sus pesos. El motor actual va
    primero. Con `bloqueados` entran también los que frena el registro: quien llama explica por qué los descarta."""
    from . import motores

    registro = motores.registro()
    actual = spec.get("motor_elegido") or spec.get("motor")
    salida = []
    for motor, sub in (spec.get("motores") or {}).items():
        sub = sub or {}
        ficha = registro.get(motor) or {}
        if sub.get("bloqueo") or sub.get("experimental") or ficha.get("experimental"):
            continue
        if not motores.cumple_requisitos(ficha) or (not bloqueados and motores.bloqueo_vigente(motor, ficha)):
            continue
        binario = os.path.expanduser(str(sub.get("binario") or ""))
        if binario and not existe(binario):
            continue
        if not (sub.get("ruta") or sub.get("pesos") or sub.get("modelo_ollama") or sub.get("modelo_hf")):
            continue
        salida.append(motor)
    return ([m for m in salida if m == actual] + sorted(m for m in salida if m != actual))


_MODALIDAD_MOTOR = {
    "acestep": {"musica"},
    "llamacpp": {"texto"}, "mlx-serve": {"texto"}, "omlx": {"texto"}, "mtplx": {"texto"},
    "ollama": {"texto"}, "qwegn": {"texto"}, "strata": {"texto"}, "magnitude": {"texto"},
    "rapid-mlx": {"texto"},   # MOTOR-RAPID: candidato de texto para Inkling 2 Mini en la ventana nocturna
    "vllm-mlx": {"texto"},
    "uzu": {"texto"},
}


def _modalidades(spec: dict, motor: str | None = None) -> set[str]:
    datos = (spec.get("motores") or {}).get(motor, {}) if motor else spec
    valores = datos.get("modalidades") or datos.get("modalidad") or datos.get("tipo")
    if isinstance(valores, str):
        valores = [valores]
    alias = {"chat": "texto", "llm": "texto", "text": "texto", "audio": "musica", "music": "musica"}
    return {alias.get(str(valor).lower(), str(valor).lower()) for valor in (valores or []) if isinstance(valor, str)}


def motor_corresponde(spec: dict, motor: str) -> bool:
    """No programa un motor de música para un chat de texto, aunque ambos aparezcan en el registro."""
    modalidades_modelo = _modalidades(spec) or {"texto"}
    modalidades_motor = _modalidades(spec, motor) or _MODALIDAD_MOTOR.get(motor, modalidades_modelo)
    return bool(modalidades_modelo & modalidades_motor)


def estimado_gib(spec: dict, contexto: int, concurrencia: int = 1) -> float:
    pesos = float(spec.get("pesos_gib") or 16)
    kv = float(spec.get("kv_kib_por_token") or 64) * contexto * concurrencia / 2 ** 20
    return round(pesos + kv + 4.0, 1)


def contexto_referencia(spec: dict) -> int:
    """128K es la referencia; si el modelo no llega, usa el mayor contexto disponible para él."""
    maximo = int(spec.get("contexto_max") or spec.get("contexto") or max(CONTEXTOS))
    candidatos = [contexto for contexto in CONTEXTOS if contexto <= min(maximo, CONTEXTO_MINIMO)]
    return max(candidatos, default=0)


def _pesos_modelo(contexto_max: int) -> dict[tuple[str, int], float]:
    referencia = contexto_referencia({"contexto_max": contexto_max})
    pesos = {
        clave: peso for clave, peso in PESOS.items()
        if (clave[0] == "conc" and clave[1] <= contexto_max)
        or (clave[0] != "conc" and clave[1] <= contexto_max and clave[1] < referencia)
    }
    if referencia:
        pesos[("prefill", referencia)] = 3.0
        pesos[("decode", referencia)] = 3.0
    return pesos


def celdas(spec: dict, contextos=CONTEXTOS, concurrencia=CONCURRENCIA, disponible_gib: float | None = None,
           colchon: float = COLCHON_GIB) -> list[dict]:
    """Celdas de la matriz que caben con el colchón pedido. `prefill@C` y `decode@C` por contexto;
    `concK@16384` por cada concurrencia. Cada celda lleva su estimación para el informe."""
    tope = int(spec.get("contexto_max") or spec.get("contexto") or max(CONTEXTOS))
    contextos = [c for c in contextos if c <= tope]
    concurrencia = list(concurrencia) if CONCURRENCIA_CTX <= tope else []
    salida = []
    for ctx in contextos:
        for tipo in ("prefill", "decode"):
            est = estimado_gib(spec, ctx, 1)
            salida.append({"tipo": tipo, "contexto": ctx, "concurrencia": 1,
                           "salida": 8 if tipo == "prefill" else SALIDA.get(ctx, 32),
                           "clave": f"{tipo}@{ctx}", "estimado_gib": est,
                           "cabe": disponible_gib is None or est + colchon <= disponible_gib})
    for k in concurrencia:
        est = estimado_gib(spec, CONCURRENCIA_CTX, k)
        salida.append({"tipo": "conc", "contexto": CONCURRENCIA_CTX, "concurrencia": k,
                       "salida": CONCURRENCIA_SALIDA, "clave": f"conc{k}@{CONCURRENCIA_CTX}",
                       "estimado_gib": est, "cabe": disponible_gib is None or est + colchon <= disponible_gib})
    return salida


def memoria_caso(spec: dict, contextos=CONTEXTOS) -> dict:
    """Lo que la ventana ociosa debe dejar libre: el peor motor COMPARABLE en el mayor de los contextos que se miden.
    Los experimentales o bloqueados no cuentan (megakernel pide 448 KiB/token y nunca entra en la matriz)."""
    motores = spec.get("motores") or {}
    contexto_max = max((c for c in contextos if c <= int(spec.get("contexto_max") or spec.get("contexto") or max(CONTEXTOS))),
                       default=max(contextos))
    peor = estimado_gib(spec, contexto_max)
    for motor in (motores_candidatos(spec) or [spec.get("motor_elegido") or spec.get("motor")]):
        peor = max(peor, estimado_gib({**spec, **(motores.get(motor) or {})}, contexto_max))
    return {"subida_gib": peor, "margen_gib": MARGEN_GIB, "pico_gib": peor}


def _versiones(spec: dict, motores) -> dict:
    return {m: prueba_vision.version_de(m, prueba_vision.propios(spec, m)) for m in motores}


@contextlib.contextmanager
def _cola(ruta: str | None):
    """La cola, para leerla y guardarla sin que otro proceso escriba en medio: la tocan el vigilante, la ventana de
    pruebas y las órdenes de la persona."""
    ruta = ruta or COLA
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with util.cerrojo(ruta + ".lock"):
        datos = leer(ruta, {}) or {}
        datos.setdefault("casos", {})
        datos.setdefault("descartes", {})
        antes = json.dumps(datos, sort_keys=True)
        for caso in datos["casos"].values():
            if caso.get("estado") == "pendiente":
                caso.setdefault("encargo", uuid.uuid4().hex)
        yield datos
        if json.dumps(datos, sort_keys=True) != antes:
            guardar(ruta, datos)


def _descartes(datos: dict, clave: str, spec: dict) -> dict:
    """Los motores cuya medida descartó la persona, con la versión que tenían. Un descarte guardado sin versiones vale
    para las de ahora."""
    descartes = datos["descartes"]
    caso = datos["casos"].get(clave) or {}
    if caso.get("estado") == "descartado" and clave not in descartes:
        descartes[clave] = caso.get("versiones") or _versiones(spec, caso.get("motores") or [])
    return descartes.get(clave) or {}


def _despues(previo: dict) -> str | None:
    """El motivo de la comparativa completa que espera a que acabe la prueba de imágenes, si la hay."""
    if previo.get("estado") != "pendiente":
        return None
    return previo.get("despues") if previo.get("solo_vision") else previo.get("motivo")


def _encolar(datos: dict, caso: dict) -> dict:
    """Un caso nuevo es un encargo distinto del anterior con la misma clave: lo que conste de aquel no le cuenta."""
    caso.update(clase="comparativa", encargo=uuid.uuid4().hex, estado="pendiente", motivo=caso["motivo"][:300])
    datos["casos"][caso["clave"]] = caso
    return caso


def programar(ident: str, motivo: str, *, catalog=None, ruta: str | None = None,
              ahora: float | None = None, pedida: bool = False, vision_hecha: dict | None = None) -> dict | None:
    """Encola (idempotente) la comparativa de un modelo. No toca nada más. Si la persona descartó una medida de este
    modelo, solo vuelve cuando cambia de versión un motor descartado o cuando ella la pide (`pedida`).
    `vision_hecha`: los motores, con su versión, a los que se acaba de hacer la prueba de imágenes."""
    catalog = catalog if catalog is not None else catalogo()
    spec = catalog.get(ident)
    if not spec:
        return None
    candidatos = motores_candidatos(spec)
    if len(candidatos) < 2:
        return None
    clave = f"comparativa:{ident}"
    versiones = _versiones(spec, candidatos)
    with _cola(ruta) as datos:
        previo = datos["casos"].get(clave) or {}
        if previo.get("estado") == "en_curso":
            return previo
        descartes = _descartes(datos, clave, spec)
        if pedida:
            datos["descartes"].pop(clave, None)
        elif descartes and descartes == _versiones(spec, descartes):
            return None
        if (previo.get("estado") == "pendiente" and not previo.get("solo_vision") and not pedida
                and previo.get("versiones") == versiones):
            return previo
        caso = _encolar(datos, {
            "clave": clave, "modelo": ident, "nombre": f"Comparativa de motores de {ident}", "motores": candidatos,
            "versiones": versiones, "contextos": list(CONTEXTOS), "concurrencia": list(CONCURRENCIA),
            "motivo": motivo, "limite_s": 5 * 3600, "fecha": ahora if ahora is not None else time.time(),
            "vision_hecha": vision_hecha or {}, **memoria_caso(spec)})
    auditar("programada", clave=clave, motores=candidatos, motivo=caso["motivo"])
    return caso


def programar_vision(*, catalog=None, ruta: str | None = None, ahora: float | None = None) -> list[str]:
    """Encola la prueba de visión de los modelos que ven imágenes y tienen algún motor sin probar en su versión actual.

    La llama el vigilante en cada pasada: una versión nueva o un modelo ya instalado se prueban sin que nadie lo pida.
    Solo carga cada motor y le hace las preguntas; no compara velocidades. Va antes que la comparativa completa, que
    pide mucha más memoria: si hay una pendiente, espera y se vuelve a encolar al cerrar esta. Lo que la persona descartó
    no vuelve hasta que cambie la versión de ese motor, y una prueba que no terminó espera `REPETIR_S`."""
    catalog = catalog if catalog is not None else catalogo()
    ahora = time.time() if ahora is None else ahora
    nuevos = []
    with _cola(ruta) as datos:
        for ident, spec in catalog.items():
            if not spec.get("vision"):
                continue
            clave = f"comparativa:{ident}"
            previo, descartes = datos["casos"].get(clave) or {}, _descartes(datos, clave, spec)
            versiones = {m: v for m, v in _versiones(spec, motores_candidatos(spec)).items()
                         if prueba_vision.pendiente(ident, spec, m) and descartes.get(m, "") != v}
            estado, corta = previo.get("estado"), previo.get("solo_vision")
            vistas = previo.get("vision_hecha" if estado == "pendiente" and not corta else "versiones") or {}
            conocidas = all(m in vistas and vistas[m] == v for m, v in versiones.items())
            desde = float(previo.get("terminado" if estado == "hecho" else "fecha") or 0)
            if not versiones or estado == "en_curso":
                continue
            # Una completa que no cabe puede esperar sin fin: tampoco ella retrasa más de `REPETIR_S` otro intento.
            if conocidas and ((estado == "pendiente" and corta) or (
                    estado in ("pendiente", "hecho") and util.reciente(desde, REPETIR_S, ahora))):
                continue
            _encolar(datos, {
                "clave": clave, "modelo": ident, "solo_vision": True, "nombre": f"Prueba de imágenes de {ident}",
                "motores": list(versiones), "versiones": versiones, "contextos": [CONTEXTOS[0]], "concurrencia": [],
                "motivo": "motor sin probar con imágenes", "limite_s": 3600, "fecha": ahora, "despues": _despues(previo),
                **memoria_caso(spec, CONTEXTOS[:1])})
            nuevos.append(clave)
    if nuevos:
        auditar("vision_programada", claves=nuevos)
    return nuevos


def casos(ruta: str | None = None) -> dict:
    """Las comparativas pendientes, con el formato que consume `pruebas_pesadas`."""
    datos = leer(ruta or COLA, {}) or {}
    return {clave: caso for clave, caso in (datos.get("casos") or {}).items()
            if caso.get("estado") == "pendiente" and caso.get("motores")}


def consumir(caso: dict, resultado: dict | None = None, ruta: str | None = None) -> None:
    """Da por hecho el caso medido. Si mientras tanto se encoló otro con la misma clave, ese sigue pendiente."""
    with _cola(ruta) as datos:
        guardado = datos["casos"].get(caso["clave"])
        if guardado and guardado.get("encargo") == caso.get("encargo"):
            guardado.update(estado="hecho", terminado=time.time(), decision=(resultado or {}).get("decision"),
                            resumen=(resultado or {}).get("resumen"))


def _caso_guardado(datos: dict, clave: str) -> dict | None:
    caso = datos["casos"].get(clave)
    return caso if isinstance(caso, dict) and caso.get("clase") == "comparativa" else None


def descartar_caso(clave: str, ruta: str | None = None) -> bool:
    """Retira una comparativa por petición explícita de la persona, con las versiones que descarta."""
    if not re.fullmatch(r"comparativa:[A-Za-z0-9_.-]{1,100}", str(clave or "")):
        return False
    with _cola(ruta) as datos:
        caso = _caso_guardado(datos, clave)
        if caso is None:
            return False
        spec = catalogo().get(caso.get("modelo")) or {}
        descartes = {**_descartes(datos, clave, spec),
                     **(caso.get("versiones") or _versiones(spec, caso.get("motores") or []))}
        datos["descartes"][clave] = descartes
        caso.update(estado="descartado", terminado=time.time(), motivo="descartada por la persona")
    return True


def reintentar_caso(clave: str, ruta: str | None = None) -> bool:
    """Devuelve a pendiente una comparativa agotada o descartada por petición explícita de la persona."""
    if not re.fullmatch(r"comparativa:[A-Za-z0-9_.-]{1,100}", str(clave or "")):
        return False
    with _cola(ruta) as datos:
        caso = _caso_guardado(datos, clave)
        if caso is None or caso.get("estado") == "en_curso":
            return False
        datos["descartes"].pop(clave, None)
        caso["estado"] = "pendiente"
        caso.pop("terminado", None)
    return True


def tras_actualizaciones(*, ahora: float | None = None, ruta_versiones: str | None = None,
                         ruta_cola: str | None = None, catalog=None, guardar_fn=None) -> dict:
    """Apunta las versiones, detecta motores cambiados y programa la comparativa de cada modelo que los use. La primera
    vez solo deja la línea base. La llama el vigilante en cada pasada.

    Un motor que el registro bloquea no se apunta: el día que deja de estarlo cuenta como nuevo y se compara, aunque
    llevara tiempo descargado. Sin el almacenamiento conectado no se mira nada: sus motores parecerían desinstalados."""
    from . import motores
    ruta_versiones, ruta_cola = ruta_versiones or VERSIONES, ruta_cola or COLA
    if not almacenamiento_conectado():
        return {"programadas": [], "motivo": aviso_sin_almacen(), "versiones": {}}
    actuales = {m: v for m, v in versiones_actuales().items() if not motores.bloqueo_vigente(m)}
    anteriores = registrar_versiones(actuales, ruta_versiones)
    if not actuales:
        return {"programadas": [], "motivo": "ningún motor instalado", "versiones": {}}
    if not anteriores:
        log("línea base de versiones de motores anotada: " + ", ".join(f"{k} {v}" for k, v in sorted(actuales.items())))
        return {"programadas": [], "motivo": "línea base anotada", "versiones": actuales}
    cambiados = cambios(anteriores, actuales)
    if not cambiados:
        return {"programadas": [], "motivo": "ningún motor cambió", "versiones": actuales,
                "cambiados": {}}
    catalog = catalog if catalog is not None else catalogo()
    programadas = []
    for motor, version in sorted(cambiados.items()):
        modelos = [ident for ident, spec in catalog.items()
                   if motor in (spec.get("motores") or {}) and motor_corresponde(spec, motor)
                   and len(motores_candidatos(spec)) >= 2]
        for ident in modelos:
            antes = anteriores.get(motor)
            motivo = f"{motor} {antes + '→' if antes else ''}{version}"
            caso = programar(ident, motivo, catalog=catalog, ruta=ruta_cola, ahora=ahora)
            if caso:
                programadas.append(caso["clave"])
    if programadas:
        texto = (f"Comparativa programada para {', '.join(sorted({c.split(':', 1)[1] for c in programadas}))}: "
                 + ", ".join(f"{m} {v}" for m, v in sorted(cambiados.items()))
                 + ". Se ejecutará en la próxima ventana ociosa y el mejor motor se elige solo.")
        (guardar_fn or avisar)(f"programada:{','.join(sorted(cambiados))}:{time.strftime('%F')}", texto)
        log(texto)
    return {"programadas": programadas, "cambiados": cambiados, "versiones": actuales,
            "motivo": "comparativas programadas" if programadas else "motores cambiados sin modelos comparables"}


# ── medición: HTTP, streaming y memoria ──────────────────────────────────────────────────────────────────────


def texto_para(objetivo: int, nonce: str) -> str:
    """Relleno determinista de unos `objetivo` tokens (el real lo devuelve el motor en `usage`)."""
    partes, n = [], len(nonce) + 40
    while n < objetivo * 3.2:
        partes.append(BASE_TEXTO)
        n += len(BASE_TEXTO)
    return nonce + " " + " ".join(partes)


def leer_stream(lineas, reloj=time.perf_counter) -> dict:
    """Consume un SSE de /v1/chat/completions y devuelve ttft, duración, tokens y texto."""
    t0 = reloj()
    ttft, uso, deltas, texto = None, None, 0, []
    for raw in lineas:
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", "replace")
        linea = raw.strip()
        if not linea.startswith("data:"):
            continue
        dato = linea[5:].strip()
        if dato == "[DONE]":
            break
        try:
            obj = json.loads(dato)
        except ValueError:
            continue
        if obj.get("usage"):
            uso = obj["usage"]
        for eleccion in obj.get("choices") or []:
            delta = eleccion.get("delta") or {}
            trozo = delta.get("content") or delta.get("reasoning_content")
            if trozo:
                if ttft is None:
                    ttft = reloj() - t0
                deltas += 1
                texto.append(trozo)
    total = reloj() - t0
    return {"ttft_s": ttft, "total_s": total,
            "completion_tokens": int((uso or {}).get("completion_tokens") or deltas),
            "prompt_tokens": (uso or {}).get("prompt_tokens"), "texto": "".join(texto)[:400]}


def _cuerpo(spec: dict, modelo: str, texto: str, salida: int, stream: bool = True) -> dict:
    return {"model": modelo, "messages": [{"role": "user", "content": texto}], "temperature": 0,
            "max_completion_tokens": salida, "stream": stream, "stream_options": {"include_usage": True},
            **plantillas.sin_razonar(spec.get("razonamiento_plantilla"))}


def medir_celda(url: str, modelo: str, spec: dict, celda: dict, texto: str,
                abrir=urllib.request.urlopen, reloj=time.perf_counter) -> dict:
    """Una celda. Con concurrencia > 1 lanza peticiones en paralelo y mide el caudal total."""
    cuerpo = json.dumps(_cuerpo(spec, modelo, texto, int(celda["salida"]))).encode()
    timeout = CELDA_S

    def una() -> dict:
        req = urllib.request.Request(url, cuerpo, {"Content-Type": "application/json"})
        with abrir(req, timeout=timeout) as r:
            return leer_stream(r, reloj)

    if int(celda["concurrencia"]) <= 1:
        m = una()
        ttft, total = m["ttft_s"], m["total_s"]
        gen = m["completion_tokens"]
        return {"ok": True, "prompt_tokens": m["prompt_tokens"], "completion_tokens": gen,
                "ttft_s": round(ttft or 0, 3), "total_s": round(total, 2),
                "prefill_tok_s": round(m["prompt_tokens"] / ttft, 1) if ttft and m["prompt_tokens"] else None,
                "decode_tok_s": round(gen / (total - ttft), 1) if ttft and total > ttft else None,
                "texto": m["texto"][:120]}
    t0 = reloj()
    with concurrent.futures.ThreadPoolExecutor(max_workers=int(celda["concurrencia"])) as ex:
        medidas = list(ex.map(lambda _: una(), range(int(celda["concurrencia"]))))
    total = reloj() - t0
    gen = sum(m["completion_tokens"] for m in medidas)
    ttfts = [m["ttft_s"] for m in medidas if m["ttft_s"]]
    return {"ok": True, "prompt_tokens": medidas[0]["prompt_tokens"], "completion_tokens": gen,
            "ttft_s": round(max(ttfts), 3) if ttfts else None, "total_s": round(total, 2),
            "prefill_tok_s": None, "decode_tok_s": round(gen / total, 1) if total else None,
            "por_peticion": [round(m["completion_tokens"] / max(m["total_s"] - (m["ttft_s"] or 0), 1e-6), 1)
                             for m in medidas]}


def memoria_disponible() -> dict:
    """Libre + inactiva + especulativa + purgable. Sin medida, ceros: no se arranca nada suponiendo memoria."""
    from . import procesos
    return procesos.memoria_disponible() or {"libre_gib": 0.0, "inactiva_gib": 0.0, "disponible_gib": 0.0}


def rss_gib(pid: int) -> float:
    """RSS del grupo de procesos del motor: oMLX y MTPLX crean hijos y su memoria es la del conjunto."""
    try:
        salida = salida_ps(["ps", "-axo", "pid=,pgid=,rss="], timeout=15)
        total = 0
        for linea in salida.splitlines():
            partes = linea.split()
            if len(partes) == 3 and partes[1].isdigit() and int(partes[1]) == int(pid):
                total += int(partes[2])
        if total:
            return round(total * 1024 / 2 ** 30, 2)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    try:
        salida = salida_ps_pid(pid, "rss=", timeout=10).strip()
        return round(int(salida) * 1024 / 2 ** 30, 2)
    except (OSError, ValueError, subprocess.SubprocessError):
        return 0.0


def _huella_backend(pid: int, motor: str) -> float | None:
    """La huella de `capacidad` del backend (`ri_phys_footprint`, Metal incluido): la misma cifra que anota el
    gestor."""
    from . import procesos
    return procesos.huella_motor_gib(pid, motor)


def anotar_huella(ident: str, motor: str, spec_motor: dict, huella_carga: float | None,
               huellas: list[float]) -> None:
    """`capacidad` con lo medido aquí: un punto de carga (la huella del backend en su contexto configurado) y, si
    alguna celda creció por encima, el exceso como pico de generación. La comparativa arranca cada motor con
    la MISMA orden que el gestor, así que el punto vale para la capacidad sin calibrar el modelo aparte."""
    contexto = int(spec_motor.get("contexto") or 0)
    if huella_carga is None or not contexto:
        return
    pico = max((float(h) - float(huella_carga) for h in huellas if h is not None), default=0.0)
    try:
        from . import memoria as _memoria
        _memoria.anotar(ident, motor, contexto, huella_carga, round(pico, 3) if pico > 0 else None, "comparativa")
    except Exception as error:   # noqa: BLE001 — la capacidad no puede tumbar una comparativa
        log(f"{ident}: no pude anotar la medida de {motor} ({type(error).__name__})")


def _get(url: str, timeout: float = 3):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.load(r)
    except Exception:   # noqa: BLE001
        return None


def _kill(proc) -> None:
    try:
        os.killpg(proc.pid, 15)
    except OSError:
        return
    try:
        proc.wait(timeout=90)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, 9)
        except OSError:
            pass
        try:
            proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            pass


def preparar_omlx(ident: str, contexto: int = max(CONTEXTOS), *, variante: str = "mtp") -> str:
    """Base aislada de oMLX para la prueba: MTP (Lightning) y, si se pide, LoopCD. Nunca la del usuario."""
    base = f"{BASE_OMLX}/{variante}"
    os.makedirs(base, exist_ok=True)
    ajustes = leer(OMLX_MODELOS, {}) or {}
    modelo = dict(((ajustes.get("models") or {}).get(ident)) or {})
    modelo.update(max_context_window=int(contexto), mtp_enabled=True,
                  loopcd_enabled=variante == "loopcd",
                  loopcd_skip_thinking=variante == "loopcd")
    guardar(os.path.join(base, "model_settings.json"),
            {"version": ajustes.get("version") or 2, "models": {ident: modelo}})
    return base


def _spec_motor(spec: dict, ident: str, motor: str, variante: str, contextos=CONTEXTOS,
                concurrencia=CONCURRENCIA, contexto: int | None = None) -> dict:
    """La spec con la que arranca `motor`, con el contexto (o el que se dé en `contexto`) y las peticiones a la vez que
    pide lo que se va a medir. Los pesos del motor elegido, que la ficha repite fuera de `motores`, no son los suyos."""
    sub = dict((spec.get("motores") or {}).get(motor) or {})
    base = {k: v for k, v in spec.items() if k not in (
        "motores", "compartido", "motor_elegido", *(prueba_vision.CAMPOS_PESOS if sub else ()))}
    salida = {**base, **sub, "id": ident, "motor": sub.get("motor") or motor,
              "parallel_slots": max(concurrencia, default=1),
              "contexto": contexto or min(max(contextos),
                                          int(spec.get("contexto_max") or spec.get("contexto") or max(contextos)))}
    if motor == "omlx":
        salida["extra_args"] = list(salida.get("extra_args") or []) + [
            "--base-path", preparar_omlx(ident, int(salida["contexto"]), variante=variante)]
    return salida


def almacenamiento_conectado() -> bool:
    """¿Está conectado el almacenamiento elegido para las mediciones?"""
    from .almacenamiento_config import almacen_conectado
    return almacen_conectado(NVME)


def medir_motor(ident: str, spec: dict, motor: str, *, variante: str = "mtp", contextos=None,
                concurrencia=None, arrancar=None, parar=_kill, medir=medir_celda,
                memoria_fn=memoria_disponible, rss_fn=rss_gib, dormir=time.sleep,
                espera_s: int = ESPERA_S, huella_fn=None, anotar_fn=None,
                almacenamiento_conectado_fn=None, contexto: int | None = None) -> dict:
    """Arranca el motor en un puerto de prueba, mide la matriz y lo apaga SIEMPRE. `ajeno` en el resultado: no se pudo
    medir por algo que no es culpa del motor; `cancelada`: porque la persona cargó un modelo."""
    arrancar = arrancar or _arrancar
    contextos, concurrencia = contextos or CONTEXTOS, CONCURRENCIA if concurrencia is None else concurrencia
    huella_fn = huella_fn or _huella_backend
    salida = {"motor": motor, "estado": "fallo", "celdas": {}, "memoria": {}, "vision": {},
              "estable": False, "motivo": ""}
    almacenamiento_conectado_fn = almacenamiento_conectado_fn or almacenamiento_conectado
    if not almacenamiento_conectado_fn():
        salida.update(ajeno=True, motivo=aviso_sin_almacen())
        return salida
    libre = float((memoria_fn() or {}).get("disponible_gib") or 0)
    spec_motor = _spec_motor(spec, ident, motor, variante, contextos, concurrencia, contexto)
    plan = celdas(spec_motor, contextos, concurrencia, disponible_gib=libre)
    if not any(c["cabe"] for c in plan):
        salida.update(ajeno=True, motivo=f"no cabe ninguna celda con {cantidades.memoria(libre)} disponibles")
        return salida
    puerto = causas_ajenas.puerto_libre()
    if not puerto:
        salida.update(ajeno=True, motivo="no hay puerto de prueba libre")
        return salida
    ruta = os.path.join(tempfile.mkdtemp(prefix=f"comparativa-{motor}-", dir=os.path.dirname(COLA)),
                        "spec.json")
    proc = None

    def cancelada(espera_s: float = ESPERA_SALIDA_S) -> bool:
        if not motores_prueba.cerrada_por_una_carga(proc, espera_s):
            return False
        salida.update(estado="cancelada", estable=False, ajeno=True, cancelada=True,
                      motivo="se canceló para cargar un modelo")
        return True

    try:
        proc = arrancar(spec_motor, ident, motor, puerto, ruta)
        motores_prueba.marcar(proc, motor, ident, puerto)
        vigia = causas_ajenas.Vigia(proc, puerto, registro=ruta + ".log")
        base = f"http://127.0.0.1:{puerto}"
        for _ in range(max(1, int(espera_s / 5))):
            if proc.poll() is not None:
                if cancelada(0):
                    return salida
                if proc.returncode == 75:
                    salida.update(estado="no_cabe", ajeno=True, motivo="no cabe sin apagar otro modelo")
                    return salida
                codigo = vigia.salida()
                # Un cierre forzoso lo hace el sistema al quedarse sin memoria; sin almacenamiento no hay pesos.
                estado, motivo = causas_ajenas.resultado(f"el motor salió con {codigo}: {_cola_log(ruta)}",
                                                         registro=vigia.registro)
                salida.update(ajeno=estado == "aplazada" or codigo in (-9, 137) or not almacenamiento_conectado_fn(),
                              motivo=motivo)
                return salida
            if vigia.atiende() and (_get(f"{base}/v1/models", 2) or {}).get("data"):
                break
            dormir(5)
        else:
            salida["motivo"] = f"no arrancó en {espera_s} s"
            return salida
        memoria0 = float((memoria_fn() or {}).get("disponible_gib") or 0)
        _get(f"{base}/v1/models", 3)
        # una petición mínima: carga de verdad los pesos antes de medir
        try:
            medir(f"{base}/v1/chat/completions", ident, spec_motor,
                  {"concurrencia": 1, "salida": 1}, "Hola")
        except Exception:   # noqa: BLE001
            pass
        salida["memoria"] = {"disponible_antes_gib": round(memoria0, 1),
                             "rss_base_gib": rss_fn(proc.pid), "por_contexto": {}, "kv_kib_por_token": None}
        huella_carga = huella_fn(proc.pid, motor)
        huellas: list[float] = []
        salida["memoria"]["huella_carga_gib"] = huella_carga
        for celda in plan:
            if not celda["cabe"]:
                salida["celdas"][celda["clave"]] = {"omitida": True,
                                                    "motivo": f"no cabe con {cantidades.memoria(libre)} ({cantidades.memoria(celda['estimado_gib'])})"}
                continue
            texto = texto_para(celda["contexto"], f"{ident}-{motor}-{celda['clave']}-{time.time_ns()}")
            try:
                medida = medir(f"{base}/v1/chat/completions", ident, spec_motor, celda, texto)
            except Exception as error:   # noqa: BLE001
                if cancelada():
                    return salida
                medida = {"ok": False, "error": detalle_error_medida(error)}
            medida.update(estimado_gib=celda["estimado_gib"], contexto=celda["contexto"],
                          concurrencia=celda["concurrencia"], salida=celda["salida"])
            disponible = float((memoria_fn() or {}).get("disponible_gib") or 0)
            medida["disponible_gib"] = round(disponible, 1)
            medida["rss_gib"] = rss_fn(proc.pid)
            huella = huella_fn(proc.pid, motor)
            if huella:
                huellas.append(huella)
            if not medida.get("omitida") and celda["tipo"] != "conc":
                salida["memoria"]["por_contexto"][str(celda["contexto"])] = {
                    "rss_gib": medida["rss_gib"], "disponible_gib": medida["disponible_gib"]}
            salida["celdas"][celda["clave"]] = medida
            if disponible < COLCHON_GIB:
                salida.update(estable=False, motivo=f"la memoria cayó a {cantidades.memoria(disponible)} (<{cantidades.cifra(COLCHON_GIB)})")
                break
        pares = [(int(c), v["rss_gib"]) for c, v in salida["memoria"]["por_contexto"].items()
                 if v.get("rss_gib") and int(c) > 0]
        if len(pares) >= 2:
            (c1, r1), (c2, r2) = min(pares), max(pares)
            if c2 > c1 and r2 > r1:
                salida["memoria"]["kv_kib_por_token"] = round((r2 - r1) * 2 ** 20 / (c2 - c1), 1)
        estado = "medido" if any(v.get("decode_tok_s") for v in salida["celdas"].values()) else "fallo"
        salida["estado"] = estado
        salida["estable"] = bool(salida["estable"] or not salida["motivo"]) and estado == "medido"
        (anotar_fn or anotar_huella)(ident, motor, spec_motor, huella_carga, huellas)
        if spec.get("vision"):
            vision = prueba_vision.medir(f"{base}/v1/chat/completions", ident, spec_motor)
            if vision["estado"] == prueba_vision.SIN_DATO and cancelada():
                return salida
            salida["vision"] = vision
            prueba_vision.anotar(ident, motor, spec, vision)
        return salida
    except causas_ajenas.PuertoTomado as tomado:
        salida.update(ajeno=True, motivo=str(tomado))
        return salida
    finally:
        if proc is not None:
            parar(proc)
            motores_prueba.desmarcar(proc)
        shutil.rmtree(os.path.dirname(ruta), ignore_errors=True)


def _arrancar(spec: dict, ident: str, motor: str, puerto: int, ruta: str):
    with open(ruta, "w", encoding="utf-8") as f:
        json.dump(spec, f)
    registro = open(ruta + ".log", "ab")
    try:
        entorno = {**os.environ, "PYTHONPATH": os.path.dirname(os.path.dirname(os.path.abspath(__file__)))}
        return subprocess.Popen([SERVIDOR, "--probar-spec", ruta, "--puerto", str(puerto)],
                                stdin=subprocess.DEVNULL, stdout=registro, stderr=subprocess.STDOUT,
                                start_new_session=True, cwd=rutas.cwd_seguro(), env=entorno)
    finally:
        registro.close()


def _cola_log(ruta: str) -> str:
    try:
        with open(ruta + ".log", encoding="utf-8", errors="replace") as f:
            return " | ".join(f.read().strip().splitlines()[-3:])[:300]
    except OSError:
        return ""


# ── puntuación y decisión (puro: se prueba con datos simulados) ─────────────────────────────────────────────


def _valor(medida: dict, celda: dict) -> float | None:
    if not isinstance(medida, dict) or medida.get("omitida") or medida.get("ok") is False:
        return None
    return float(medida.get("prefill_tok_s") or 0) if celda["tipo"] == "prefill" else float(medida.get("decode_tok_s") or 0)


def contexto_medido(engine: dict, colchon: float = COLCHON_GIB) -> int | None:
    validos = []
    for clave, medida in (engine.get("celdas") or {}).items():
        if not clave.startswith(("decode@", "prefill@")):
            continue
        if not isinstance(medida, dict) or medida.get("error") or medida.get("omitida"):
            continue
        if float(medida.get("disponible_gib") or 0) < colchon:
            continue
        validos.append(int(medida.get("contexto") or clave.split("@")[1]))
    return max(validos) if validos else None


def _motivo_celda(datos: dict, clave: str, tipo: str) -> str:
    medida = (datos.get("celdas") or {}).get(clave)
    if not isinstance(medida, dict):
        return f"{clave}: no se midió"
    if medida.get("omitida"):
        return f"{clave}: {medida.get('motivo') or 'celda omitida'}"
    if medida.get("error"):
        return f"{clave}: {medida['error']}"
    if medida.get("ok") is False:
        return f"{clave}: medición fallida"
    campo = "prefill_tok_s" if tipo == "prefill" else "decode_tok_s"
    if not medida.get(campo):
        return f"{clave}: sin tasa {tipo}"
    return ""


def puntuar(resultado: dict, actual: str | None = None, *, mejora: float = MEJORA,
            contexto_minimo: int | None = None) -> dict:
    """Compara con una referencia que el modelo realmente admite y conserva el motivo de cada omisión."""
    motores = resultado.get("motores") or {}
    actual = actual or resultado.get("actual")
    if not motores:
        return {"estado": "no_concluyente", "ganador": None, "contexto": None,
                "motivo": "no concluyente: sin medidas", "puntuaciones": {}}
    contexto_max = int(resultado.get("contexto_max") or max(CONTEXTOS))
    referencia = contexto_referencia({"contexto_max": contexto_max})
    pesos = _pesos_modelo(contexto_max)
    minimo = referencia if contexto_minimo is None else min(contexto_minimo, contexto_max)
    valores: dict[tuple, dict[str, float]] = {}
    for motor, datos in motores.items():
        for clave, medida in (datos.get("celdas") or {}).items():
            tipo = "conc" if clave.startswith("conc") else clave.split("@")[0]
            clave_t = (tipo, int(clave.split("@")[1]) if "@" in clave else 0)
            if clave_t not in pesos:
                continue
            valor = _valor(medida, {"tipo": tipo})
            if valor:
                valores.setdefault(clave_t, {})[motor] = valor
    puntuaciones = {}
    for motor, datos in motores.items():
        if datos.get("estado") != "medido" or not datos.get("estable", False):
            puntuaciones[motor] = 0.0
            continue
        total = suma = 0.0
        for clave_t, peso in pesos.items():
            total += peso
            tipo, ctx = clave_t
            clave = f"conc{ctx}@{CONCURRENCIA_CTX}" if tipo == "conc" else f"{tipo}@{ctx}"
            mejor = max(valores.get(clave_t, {}).values() or [0])
            medida = (datos.get("celdas") or {}).get(clave) or {}
            valor = float(medida.get("prefill_tok_s" if tipo == "prefill" else "decode_tok_s") or 0)
            if mejor and valor:
                suma += peso * (valor / mejor)
        puntuaciones[motor] = round(suma / total, 4) if total else 0.0
    motivos = []
    validos = []
    for motor, datos in motores.items():
        if datos.get("estado") != "medido":
            motivos.append(f"{motor}: {datos.get('motivo') or datos.get('estado')}")
            continue
        if not datos.get("estable", False):
            motivos.append(f"{motor}: inestable ({datos.get('motivo') or 'guardia de memoria'})")
            continue
        if not referencia:
            motivos.append(f"{motor}: el catálogo no ofrece una celda de referencia hasta {contexto_max} tokens")
            continue
        falta = [
            _motivo_celda(datos, f"{tipo}@{referencia}", tipo)
            for tipo in ("prefill", "decode")
        ]
        falta = [motivo for motivo in falta if motivo]
        if falta:
            motivos.append(f"{motor}: " + ", ".join(falta))
            continue
        ctx = contexto_medido(datos)
        if not ctx or ctx < minimo:
            motivos.append(f"{motor}: contexto medido {ctx or 'ninguno'} < {minimo}")
            continue
        if resultado.get("vision_requerida") and not prueba_vision.aprobada(datos.get("vision")):
            motivos.append(prueba_vision.motivo(motor, datos.get("vision")))
            continue
        validos.append(motor)
    if not validos:
        detalle = "; ".join(motivos) or "ningún motor válido"
        return {"estado": "no_concluyente", "ganador": None, "contexto": None,
                "motivo": "no concluyente: " + detalle, "puntuaciones": puntuaciones}
    orden = sorted(validos, key=lambda m: puntuaciones.get(m, 0), reverse=True)
    mejor = orden[0]
    score_mejor, score_actual = puntuaciones.get(mejor, 0), puntuaciones.get(actual or "", 0)
    detalle = ", ".join(f"{m} {puntuaciones.get(m, 0):.3f}" for m in orden)
    if mejor == actual:
        return {"estado": "sin_cambio", "ganador": None, "contexto": contexto_medido(motores[mejor]),
                "motivo": f"el motor actual ({actual}) sigue siendo el mejor: {detalle}"
                          + ("; " + "; ".join(motivos) if motivos else ""),
                "puntuaciones": puntuaciones}
    actual_ve = not resultado.get("vision_requerida") or prueba_vision.aprobada((motores.get(actual or "") or {}).get("vision"))
    if actual_ve and score_actual and score_mejor < score_actual * mejora:
        return {"estado": "sin_cambio", "ganador": None, "contexto": None,
                "motivo": f"{mejor} no supera el margen del {int((mejora - 1) * 100)} % sobre {actual} "
                          f"({score_mejor:.3f} frente a {score_actual:.3f}): {detalle}",
                "puntuaciones": puntuaciones}
    return {"estado": "cambio", "ganador": mejor, "contexto": contexto_medido(motores[mejor]),
            "motivo": f"{mejor} gana ({score_mejor:.3f} frente a {score_actual:.3f} de {actual}); {detalle}"
                      + ("; " + "; ".join(motivos) if motivos else ""),
            "puntuaciones": puntuaciones}


def contexto_admitido(ident: str, spec: dict, motor: str, propuesto: int, *, prever_fn=None) -> int | None:
    """El mayor contexto ≤ propuesto que el modelo admite en esta máquina: la ficha (`contexto_max` y el techo
    del motor) y `--prever` (la memoria real). El planificador no propone un contexto que no
    se admite; proponer uno que falla revierte el cambio y genera un aviso de un ajuste automático. None si
    ninguno se admite o si la guardia no responde (falla cerrada: no hay cambio)."""
    maximo = int(spec.get("contexto_max") or spec.get("contexto") or 0)
    if not maximo or propuesto <= 0:
        return None
    candidatos = sorted({c for c in CONTEXTOS if c <= min(maximo, propuesto)} | {min(maximo, propuesto)})
    prever = (prever_fn or _prever_memoria)({"modelo": ident, "motor": motor, "contextos": candidatos})
    if not isinstance(prever, dict) or prever.get("estado") != "ok":
        return None
    for evaluacion in sorted(prever.get("evaluaciones") or [], key=lambda e: -int(e.get("contexto") or 0)):
        contexto = int(evaluacion.get("contexto") or 0)
        if contexto <= propuesto and evaluacion.get("veredicto") in ("cabe", "justo"):
            return contexto
    return None


def _prever_memoria(entrada: dict) -> dict:
    """`--prever` del backend real (guardia de memoria, solo lectura); cualquier fallo devuelve estado de error."""
    try:
        from .sondas import prever_memoria
        return prever_memoria(entrada)
    except Exception as error:   # noqa: BLE001
        log(f"prever: {type(error).__name__}")
        return {"estado": "error"}


# ── aplicar el cambio, comprobarlo y revertirlo ─────────────────────────────────────────────────────────────


def sprint(cmd: list[str], timeout: int = 900) -> tuple[bool, str]:
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return r.returncode == 0, (r.stdout or r.stderr or "").strip()[-300:]
    except (OSError, subprocess.SubprocessError) as error:
        return False, type(error).__name__


def _compartido(ident: str) -> dict:
    from . import registro_puertos
    return (registro_puertos.con_puertos_vigentes(catalogo()).get(ident) or {}).get("compartido") or {}


def _responde(ident: str) -> dict:
    puerto = (_compartido(ident) or {}).get("puerto")
    if not puerto:
        return {"ok": False, "motivo": "el modelo no tiene servicio compartido"}
    spec = catalogo().get(ident) or {}
    cuerpo = json.dumps(_cuerpo(spec, ident, "Di solo: OK", 64, stream=False)).encode()
    try:
        url = f"http://127.0.0.1:{puerto}/v1/chat/completions"
        with urllib.request.urlopen(urllib.request.Request(url, cuerpo, {"Content-Type": "application/json"}),
                                    timeout=300) as r:
            datos = json.loads(r.read() or b"null")
        mensaje = (((datos or {}).get("choices") or [{}])[0].get("message") or {})
        # Algunos motores (MTPLX con Inkling) dejan el texto en `reasoning_content` aunque se les pida
        # no razonar: responder es responder, y el motor está sirviendo.
        texto = mensaje.get("content") or mensaje.get("reasoning_content") or mensaje.get("reasoning") or ""
        return {"ok": bool(texto.strip()), "texto": texto.strip()[:80]}
    except Exception as error:   # noqa: BLE001
        return {"ok": False, "motivo": type(error).__name__}


def _salud(ident: str) -> dict:
    """Latido barato del servicio: NO carga el modelo ni manda una petición de chat."""
    puerto = (_compartido(ident) or {}).get("puerto")
    if not puerto:
        return {"ok": False, "motivo": "el modelo no tiene servicio compartido"}
    datos = _get(f"http://127.0.0.1:{puerto}/health", 4)
    if not isinstance(datos, dict):
        return {"ok": False, "motivo": "el servicio no responde"}
    return {"ok": True, "modelo": datos.get("modelo"), "en_vuelo": datos.get("en_vuelo") or datos.get("active_requests")}


def asegurar_omlx(ident: str, contexto: int) -> None:
    """oMLX guarda MTP y contexto por modelo en ~/.omlx: se dejan como los necesita el motor elegido."""
    datos = leer(OMLX_MODELOS, {}) or {}
    modelos = datos.setdefault("models", {})
    entrada = modelos.setdefault(ident, {})
    entrada.update(mtp_enabled=True, max_context_window=int(contexto))
    guardar(OMLX_MODELOS, datos)


def revertir(ident: str, anterior: dict, motivo: str) -> dict:
    # la vuelta atrás es un cambio automático de Brida, no del usuario: va con origen «auto»
    # y el motor vigente como compare-and-swap, para no pisar un pin que el usuario fijó a mano.
    datos = leer(CAMBIOS, {}) or {}
    vigente = str((datos.get(ident) or {}).get("motor") or "")
    motor_anterior = str(anterior.get("motor") or "")
    contexto_anterior = int(anterior.get("contexto") or CONTEXTO_MINIMO)
    try:
        from . import fallback_hardware
        espec_vigente = fallback_hardware._spec_vigente(ident)
        motor_real = str(espec_vigente.get("motor_elegido") or espec_vigente.get("motor") or "")
        contexto_real = int(espec_vigente.get("contexto") or 0)
    except Exception:  # noqa: BLE001 — si no se puede verificar el no-op, se conserva el CAS normal
        motor_real, contexto_real = "", 0
    if motor_real == motor_anterior and contexto_real == contexto_anterior:
        # La vuelta ya está aplicada: no se repite el cambio ni se anuncia un resultado nuevo.
        auditar("revertir-sin-cambio", modelo=ident, motivo=motivo[:300], anterior=anterior)
        return {"estado": "revertido", "motivo": motivo, "salida": [], "ok": True,
                "sin_cambio": True}
    ok1, s1 = sprint([CONTROL, "motor", ident, motor_anterior, vigente, "auto"])
    if not ok1:
        # El compare-and-swap rechazó la vuelta (el pin cambió o lo fijó el usuario): el motor
        # anterior NO se aplicó. No se anuncia «vuelta a X» ni se toca el contexto: no hay vuelta que
        # anunciar sobre un pin intacto.
        auditar("revertir-rechazado", modelo=ident, motivo=motivo[:300], anterior=anterior)
        log(f"{ident}: la vuelta al motor anterior fue rechazada por el compare-and-swap; no se anuncia ni se toca el contexto")
        return {"estado": "revertido", "motivo": motivo, "salida": [s1], "ok": False}
    ok2, s2 = sprint([CONTROL, "contexto", ident, str(contexto_anterior), "auto"])
    if not ok2:
        auditar("revertir-contexto-fallido", modelo=ident, motivo=motivo[:300], anterior=anterior)
        log(f"{ident}: volvió al motor anterior, pero no se pudo restaurar el contexto")
        return {"estado": "reversion_incompleta", "motivo": motivo, "salida": [s1, s2], "ok": False}
    if ident in datos:
        datos[ident].update(motor=motor_anterior, contexto=contexto_anterior,
                            estado="revertido", motivo=motivo[:300], fecha=time.time())
        guardar(CAMBIOS, datos)
    try:
        from . import fallback_hardware
        fallback_hardware.registrar_par_vigilante(
            ident, motor_anterior, "auto", cupo=fallback_hardware.CUPO_DEGRADADO, reinicios=[])
    except Exception as error:  # noqa: BLE001 — no se anuncia una transición incompleta
        auditar("revertir-par-fallido", modelo=ident, error=type(error).__name__)
        log(f"{ident}: se restauró el motor, pero no se pudo registrar el par del vigilante ({type(error).__name__})")
        return {"estado": "revertido", "motivo": motivo, "salida": [s1, s2], "ok": False}
    avisar(f"revertido:{ident}:{int(time.time())}",
           f"{ident}: vuelta a {anterior.get('motor')} con {int(anterior.get('contexto') or 0) // 1024}K "
           f"({motivo[:120]})")
    auditar("revertido", modelo=ident, motivo=motivo[:300], anterior=anterior)
    log(f"{ident}: vuelto a {anterior.get('motor')} ({motivo})")
    return {"estado": "revertido", "motivo": motivo, "salida": [s1, s2], "ok": ok1 and ok2}


def _comprobar_vision(ident: str, spec: dict, motor: str) -> dict:
    """El motor recién puesto tiene que ver imágenes si el anterior las veía: si no consta de este programa y estos
    pesos, se le enseña una. La prueba entera no cabe en el plazo de un relevo, así que esto no cuenta como tal."""
    if evidencia_motores.estado(ident, spec, motor, evidencia_motores.VISION)["estado"] == evidencia_motores.PROBADA:
        return {"ok": True}
    antes = evidencia_motores.identidad(spec, motor)
    vista = prueba_vision.medir(f"http://127.0.0.1:{_compartido(ident).get('puerto')}/v1/chat/completions", ident,
                                prueba_vision.de_motor(spec, motor), escenas=prueba_vision.ESCENAS[:1],
                                plazo_s=PLAZO_VISTAZO_S)
    prueba_vision.acreditar(ident, spec, motor, vista, antes)
    fallo = "no reconoció una imagen" if "aciertos" in vista else "no contestó al enseñarle una imagen"
    return {"ok": prueba_vision.aprobada(vista), "motivo": f"{fallo}, y el motor anterior sí las ve"}


def aplicar(ident: str, motor: str, contexto: int, anterior: dict, *, control=None, responder=None,
            avisar_fn=None, causa: str = "medida") -> dict:
    """Cambia motor y contexto, comprueba que responde (y que ve imágenes, si el anterior las veía) y, si no, vuelve
    atrás en el acto. `causa`: «medida» si ganó una comparativa; «relevo» si el anterior no pudo con el modelo."""
    control, responder, avisar_fn = control or CONTROL, responder or _responde, avisar_fn or avisar
    spec = catalogo().get(ident) or {}
    con_vision = evidencia_motores.exige_vision(ident, {**spec, "motor_elegido": anterior.get("motor")})
    antes = evidencia_motores.identidad(spec, motor)
    cambios = leer(CAMBIOS, {}) or {}
    cambios[ident] = {"motor": motor, "contexto": int(contexto), "anterior": anterior, "causa": causa,
                      "estado": "pendiente", "fecha": time.time(), "hasta": time.time() + 3600}
    guardar(CAMBIOS, cambios)
    auditar("aplicando", modelo=ident, motor=motor, contexto=contexto, anterior=anterior)
    # El fallback pasa el motor de origen (compare-and-swap) y el origen «auto»; el pin de
    # «usuario» no se pisa. `revertir` sigue llamando a mano (len 3), sin compare-and-swap.
    ok, salida = sprint([control, "motor", ident, motor, str(anterior.get("motor") or ""), "auto"])
    if not ok:
        # El compare-and-swap o la marca de origen rechazaron el cambio (salida ≠ 0). No hay
        # cambio que revertir: «sin cambio», sin contexto, sin carga y sin «aplicado».
        auditar("aplicar-rechazado", modelo=ident, motor=motor, anterior=anterior, motivo=salida[:200])
        return {"estado": "sin_cambio", "motivo": salida, "ok": False}
    ok, salida = sprint([control, "contexto", ident, str(int(contexto)), "auto"])
    if ok and motor == "omlx":
        try:
            asegurar_omlx(ident, contexto)
        except Exception as error:   # noqa: BLE001
            log(f"{ident}: no pude dejar MTP/contexto en oMLX ({type(error).__name__})")
    if ok:
        ok, salida = sprint([control, "cargar", ident])
    prueba = responder(ident) if ok else {"ok": False, "motivo": salida}
    if prueba.get("ok"):
        evidencia_motores.anotar(ident, spec, motor, evidencia_motores.TEXTO, True, antes=antes)
        if con_vision:
            prueba = {**prueba, **_comprobar_vision(ident, spec, motor)}
    if not ok or not prueba.get("ok"):
        resultado = revertir(ident, anterior, f"no respondió tras el cambio ({prueba.get('motivo') or salida})")
        return resultado
    cambios = leer(CAMBIOS, {}) or {}
    cambios[ident].update(estado="activo", fecha=time.time())
    guardar(CAMBIOS, cambios)
    # Un solo aviso por cambio. El que ve el usuario es «fallback:<id>» (lo anota el vigilante);
    # «cambio:» deja de notificar por su cuenta para no duplicar.
    auditar("aplicado", modelo=ident, motor=motor, contexto=contexto, anterior=anterior)
    log(f"{ident}: motor {motor} a {contexto} tokens (antes {anterior.get('motor')})")
    return {"estado": "aplicado", "motor": motor, "contexto": int(contexto), "prueba": prueba, "ok": True}


def cambio_activo(ident: str | None = None) -> dict | None:
    datos = leer(CAMBIOS, {}) or {}
    if ident:
        cambio = datos.get(ident) or {}
        return cambio if cambio.get("estado") == "activo" else None
    activos = {k: v for k, v in datos.items() if v.get("estado") == "activo"}
    return activos or None


def confirmar_cambio(ident: str) -> None:
    datos = leer(CAMBIOS, {}) or {}
    if (datos.get(ident) or {}).get("estado") == "activo":
        datos[ident].update(estado="confirmado", fecha=time.time())
        guardar(CAMBIOS, datos)
        auditar("confirmado", modelo=ident)


def vigilar_cambios(*, responder=None, ahora: float | None = None) -> list[dict]:
    """El vigilante comprueba los cambios aplicados: si el servicio no responde, vuelve atrás en el acto;
    si responde durante toda la ventana (`hasta`), lo confirma. Así una inestabilidad tardía también vuelve."""
    ahora = time.time() if ahora is None else ahora
    responder = responder or _salud
    salida = []
    for ident, cambio in (cambio_activo() or {}).items():
        prueba = responder(ident)
        if not prueba.get("ok"):
            anterior = cambio.get("anterior") or {}
            reversion = revertir(ident, anterior, "el servicio no responde")
            salida.append({"modelo": ident, **reversion})
            motor_anterior = anterior.get("motor")
            if reversion.get("sin_cambio"):
                detalle = f"la vuelta a {motor_anterior} ya estaba aplicada"
            elif reversion.get("ok"):
                detalle = f"vuelto a {motor_anterior}"
            else:
                detalle = f"no se pudo confirmar la vuelta a {motor_anterior}"
            avisar(f"inestable:{ident}:{int(ahora)}",
                   f"{ident}: el motor {cambio.get('motor')} no responde; {detalle}")
            continue
        if float(cambio.get("hasta") or 0) and ahora >= float(cambio["hasta"]):
            confirmar_cambio(ident)
            salida.append({"modelo": ident, "estado": "confirmado"})
        else:
            salida.append({"modelo": ident, "estado": "sano"})
    return salida


# ── ejecución de un caso de la ventana ociosa ────────────────────────────────────────────────────────────────


def _es_loop(sub: dict) -> bool:
    """¿El checkpoint es un Inkling 2 con capas en bucle? Solo ahí LoopCD cambia algo."""
    ruta = os.path.expanduser(str(sub.get("ruta") or sub.get("pesos") or ""))
    if os.path.isdir(ruta):
        ruta = os.path.join(ruta, "config.json")
    try:
        return json.load(open(ruta, encoding="utf-8")).get("model_type") == "inkling2_loop"
    except (OSError, ValueError):
        return False


def comparar_loopcd(base: dict, loopcd: dict) -> dict:
    """Coste de LoopCD en decodificación (su ganancia es de calidad y aquí no se mide)."""
    deltas = {}
    for clave in ("decode@16384", "decode@131072"):
        a = ((base or {}).get("celdas") or {}).get(clave, {}).get("decode_tok_s")
        b = ((loopcd or {}).get("celdas") or {}).get(clave, {}).get("decode_tok_s")
        if a and b:
            deltas[clave] = round((b / a - 1) * 100, 1)
    media = round(sum(deltas.values()) / len(deltas), 1) if deltas else None
    return {"delta_decode_pct": media, "celdas": deltas,
            "nota": "LoopCD mejora calidad (ARC/HumanEval) y cuesta decodificación; no se activa solo "
                    "porque la ganancia de calidad no se puede medir en la ventana."}


def _chats_cargados() -> list[str]:
    """Los chats compartidos que ahora están cargados (un worker volvió a usarlos): la comparativa se aparta para no
    medir con un chat grande compartiendo la GPU. Apagados no cuentan; un fallo de lectura no bloquea."""
    try:
        from .pruebas_pesadas import servicios_chat, _get as _get_chat
        salida = []
        for servicio in servicios_chat():
            try:
                _get_chat(f"http://127.0.0.1:{servicio['puerto']}/health", 1.5)
                salida.append(servicio["id"])
            except Exception:   # noqa: BLE001 — apagado: nada que esperar
                continue
        return salida
    except Exception:   # noqa: BLE001 — sin lista de chats se sigue midiendo
        return []


def _relevar_al_que_no_ve(ident: str, spec: dict, ven: list[str], aplicar_fn, contexto_fn) -> dict | None:
    """Pone el mejor de los motores que ven imágenes, con el contexto que ya tenía el modelo. Si no cabe o no consta que
    sirva este modelo, no cambia."""
    sirven = [m for m in ven if not evidencia_motores.motivo_bloqueo(ident, spec, m)]
    motor = min(sirven, key=lambda m: prueba_vision.orden(ident, spec, m), default=None)
    contexto = int(spec.get("contexto") or CONTEXTO_MINIMO)
    if motor is None or contexto_fn(ident, spec, motor, contexto) != contexto:
        return None
    anterior = {"motor": spec.get("motor_elegido") or spec.get("motor"), "contexto": contexto}
    return {**aplicar_fn(ident, motor, contexto, anterior, causa="relevo"), "motor": motor}


def _cerrar_vision(caso: dict, spec: dict, resultado: dict, catalog: dict, avisar_fn, aplicar_fn, contexto_fn,
                   duracion_s: float) -> dict:
    """Cierra una prueba de visión. Si el motor en uso la suspende y otro la aprueba, cambia: los dos están medidos y no
    hace falta la memoria de la comparativa completa. Esta se encola si esperaba o si aún queda algo que decidir."""
    ident, actual = caso["modelo"], resultado["actual"]
    partes = []
    for motor, medida in resultado["motores"].items():
        v = medida.get("vision") or {}
        partes.append(f"{motor} {v['aciertos']}/{v['total']}" if "aciertos" in v else f"{motor} sin dato")
    resumen = resultado["resumen"] = "prueba de imágenes: " + (", ".join(partes) or "ya estaba hecha")
    ven = [] if prueba_vision.elegible(ident, spec, actual) else [
        m for m in motores_candidatos(spec) if m != actual and prueba_vision.elegible(ident, spec, m)]
    aplicacion = None
    if ven and prueba_vision.resultado(ident, spec, actual)["estado"] == prueba_vision.NO_APTO:
        aplicacion = resultado["aplicacion"] = _relevar_al_que_no_ve(ident, spec, ven, aplicar_fn, contexto_fn)
        if aplicacion:
            resumen = resultado["resumen"] = f"{resumen}; {actual} → {aplicacion['motor']}: {aplicacion.get('estado')}"
    consumir(caso, resultado)
    cambiado = (aplicacion or {}).get("estado") == "aplicado"
    motivo = caso.get("despues") or (
        f"{actual} no ha demostrado que ve imágenes y otro motor sí" if ven and (not cambiado or len(ven) > 1) else None)
    if motivo:
        programar(ident, motivo, catalog=catalog, vision_hecha=caso.get("versiones"))
    if partes:
        avisar_fn(f"resultado:{caso['clave']}:{int(time.time())}", f"{ident}: {resumen}")
    auditar("resultado", modelo=ident, resumen=resumen)
    return {"caso": caso["clave"], "nombre": caso["nombre"], "clase": "comparativa", "limite_s": caso.get("limite_s"),
            "resultado": "medido", "metricas": resultado, "resumen": resumen, "duracion_s": duracion_s,
            "wired_pico_gib": None, "motivo": ""}


def anotar_evidencia(ident: str, spec: dict, motor: str, medida: dict, antes: dict | None) -> None:
    """Guarda lo que la medición demostró de ese motor. Lo que no llegó a probarse no cuenta ni a favor ni en contra."""
    if medida.get("estado") != "medido":
        return
    evidencia_motores.anotar(ident, spec, motor, evidencia_motores.TEXTO, True, antes=antes)
    prueba_vision.acreditar(ident, spec, motor, medida.get("vision") or {}, antes)


def ejecutar_caso(caso: dict, *, catalog=None, medir_fn=None, aplicar_fn=None, medir_variante=None,
                  registrar_fn=None, avisar_fn=None, reloj=time.monotonic, chats_fn=None,
                  contexto_fn=None) -> dict:
    """Mide todos los motores del caso, elige y aplica si procede. Lo llama `pruebas_pesadas`."""
    catalog = catalog if catalog is not None else catalogo()
    medir_fn, aplicar_fn, avisar_fn = medir_fn or medir_motor, aplicar_fn or aplicar, avisar_fn or avisar
    medir_variante = medir_variante or medir_motor
    chats_fn = chats_fn or _chats_cargados
    contexto_fn = contexto_fn or contexto_admitido
    ident = caso["modelo"]
    spec = catalog.get(ident) or {}
    actual = spec.get("motor_elegido") or spec.get("motor")
    if not spec:
        return {"caso": caso["clave"], "resultado": "fallo", "motivo": "el modelo no está en el catálogo",
                "duracion_s": 0}
    t0 = reloj()
    resultado = {"modelo": ident, "actual": actual, "motores": {}, "fecha": time.strftime("%F %T"),
                 "contexto_max": int(spec.get("contexto_max") or spec.get("contexto") or max(CONTEXTOS)),
                 "vision_requerida": bool(spec.get("vision"))}
    motores = list(caso.get("motores") or [])
    if caso.get("solo_vision"):   # otra ventana, o la actualización de un motor, ya pudo probar alguno
        motores = [m for m in motores if prueba_vision.pendiente(ident, spec, m)]
    else:   # el motor en uso, el primero: sin su medida no hay con qué comparar, y pudo cambiar desde que se encoló
        en_uso = [actual] if actual in motores or actual in motores_candidatos(spec) else []
        motores = en_uso + [m for m in motores if m != actual]
    incompleta = False
    for motor in motores:
        cargados = chats_fn()
        if cargados:
            resultado["chats"] = cargados
            resultado["motores"].setdefault(motor, {
                "estado": "omitido", "motivo": "un chat volvió a cargarse: " + ", ".join(cargados)})
            continue
        if reloj() - t0 > float(caso.get("limite_s") or 5 * 3600):
            resultado["motores"].setdefault(motor, {
                "estado": "omitido", "ajeno": True, "motivo": "presupuesto de la ventana"})
            continue
        log(f"{ident}: mido {motor}")
        antes = evidencia_motores.identidad(spec, motor)
        corta = {"contextos": tuple(caso["contextos"]), "concurrencia": ()} if caso.get("solo_vision") else {}
        with motores_prueba.turno() as ocupado:
            medida = {"estado": "omitido", "ajeno": True, "motivo": ocupado} if ocupado else medir_fn(
                ident, spec, motor, **corta)
        resultado["motores"][motor] = medida
        anotar_evidencia(ident, spec, motor, medida, antes)
        incompleta = not caso.get("solo_vision") and bool(ocupado or (motor == actual and medida.get("ajeno")))
        if incompleta or medida.get("cancelada"):
            break
        if spec.get("vision") and not medida.get("vision") and not medida.get("ajeno"):
            # Un motor que no llega a arrancar también gasta un intento: no se reprograma sin fin.
            prueba_vision.anotar(ident, motor, spec, {
                "estado": prueba_vision.SIN_DATO, "motivo": medida.get("motivo") or "el motor no arrancó"})
    if resultado.get("chats"):
        # Un worker volvió a usar un chat: la medida queda incompleta y no se decide ni se consume el caso. El
        # vigilante lo retomará cuando la máquina vuelva a estar ociosa.
        motivo = "aplazada: un chat volvió a cargarse (" + ", ".join(resultado["chats"]) + ")"
        resultado["resumen"] = motivo
        avisar_fn(f"aplazada:{caso['clave']}:{int(time.time())}", f"{ident}: {motivo}")
        auditar("aplazada", modelo=ident, resumen=motivo, motores=resultado["chats"])
        return {"caso": caso["clave"], "nombre": caso.get("nombre") or caso["clave"],
                "clase": "comparativa", "limite_s": caso.get("limite_s"),
                "resultado": "aplazado", "metricas": resultado, "resumen": motivo,
                "duracion_s": round(reloj() - t0, 1), "wired_pico_gib": None, "motivo": motivo}
    ajenas = {m: medida["motivo"] for m, medida in resultado["motores"].items() if medida.get("ajeno")}
    cancelada = any(medida.get("cancelada") for medida in resultado["motores"].values())
    if cancelada or incompleta or (caso.get("solo_vision") and ajenas):
        # Lo que ha faltado no dice nada del motor: el caso sigue en la cola, espera y no decide ningún cambio.
        motivo = "aplazada: " + "; ".join(f"{m}: {causa}" for m, causa in ajenas.items())
        resultado["resumen"] = motivo
        auditar("aplazada", modelo=ident, resumen=motivo, motores=list(ajenas))
        return {"caso": caso["clave"], "nombre": caso.get("nombre") or caso["clave"], "clase": "comparativa",
                "limite_s": caso.get("limite_s"), "resultado": "aplazado", "esperar": True, "cancelada": cancelada,
                "metricas": resultado, "resumen": motivo, "duracion_s": round(reloj() - t0, 1),
                "wired_pico_gib": None, "motivo": motivo}
    if caso.get("solo_vision"):
        return _cerrar_vision(caso, spec, resultado, catalog, avisar_fn, aplicar_fn, contexto_fn, round(reloj() - t0, 1))
    if "omlx" in motores and _es_loop((spec.get("motores") or {}).get("omlx") or {}):
        log(f"{ident}: mido oMLX con LoopCD (solo decodificación, para el informe)")
        try:
            variante = medir_variante(ident, spec, "omlx", variante="loopcd",
                                      contextos=(16384, 131072), concurrencia=())
            resultado["loopcd"] = comparar_loopcd(resultado["motores"].get("omlx"), variante)
        except Exception as error:   # noqa: BLE001 — LoopCD es informativo
            resultado["loopcd"] = {"error": type(error).__name__}
    decision = puntuar(resultado, actual)
    if decision.get("ganador") and actual not in resultado["motores"]:
        decision = {**decision, "estado": "sin_cambio", "ganador": None,
                    "motivo": f"{decision['ganador']} es el mejor de los medidos, pero {actual} no se ha podido medir"}
    resultado["decision"] = decision
    aplicacion = None
    if decision.get("ganador"):
        anterior = {"motor": actual, "contexto": int(spec.get("contexto") or CONTEXTO_MINIMO)}
        # el planificador no propone un contexto que el modelo no admite en esta máquina
        # (la ficha y --prever); si el contexto ganado no se admite, el cambio no se propone y el motor
        # queda como estaba: nada que revertir y nada que avisar.
        contexto = contexto_fn(ident, spec, decision["ganador"], int(decision["contexto"] or 0))
        bloqueo = evidencia_motores.motivo_bloqueo(ident, spec, decision["ganador"])
        if bloqueo:
            resultado["sin_evidencia"] = bloqueo
            auditar("sin_cambio", modelo=ident, motor=decision["ganador"], resumen=bloqueo)
        elif contexto is None:
            resultado["contexto_admitido"] = None
            auditar("sin_cambio", modelo=ident, motor=decision["ganador"], contexto=int(decision["contexto"] or 0),
                    resumen=f"{decision['ganador']} gana, pero su contexto ({int(decision['contexto'] or 0)}) "
                            f"no se admite en este Mac: no se propone el cambio")
            log(f"{ident}: el contexto ganado ({int(decision['contexto'] or 0)}) no se admite en este Mac; sin cambio")
        else:
            aplicacion = aplicar_fn(ident, decision["ganador"], contexto, anterior)
        resultado["aplicacion"] = aplicacion
    resumen = decision.get("motivo") or "sin decisión"
    if aplicacion:
        resumen = f"{resumen}; {aplicacion.get('estado')}"
    elif resultado.get("sin_evidencia"):
        resumen = f"sin cambio: {decision['ganador']} gana, pero {resultado['sin_evidencia'][0].lower()}{resultado['sin_evidencia'][1:]}"
    elif resultado.get("contexto_admitido") is None and decision.get("ganador"):
        resumen = f"sin cambio: {decision['ganador']} gana, pero su contexto no se admite en este Mac"
    elif decision.get("estado") == "no_concluyente":
        resumen = decision["motivo"]
    elif decision.get("ganador") is None:
        resumen = f"sin cambio: {resumen}"
    resultado["resumen"] = resumen
    consumir(caso, resultado)
    avisar_fn(f"resultado:{caso['clave']}:{int(time.time())}", f"{ident}: {resumen}")
    auditar("resultado", modelo=ident, resumen=resumen, puntuaciones=decision.get("puntuaciones"),
            aplicacion=aplicacion)
    return {"caso": caso["clave"], "nombre": caso.get("nombre") or caso["clave"],
            "clase": "comparativa", "limite_s": caso.get("limite_s"),
            "resultado": "medido", "metricas": resultado,
            "resumen": resumen, "duracion_s": round(reloj() - t0, 1),
            "wired_pico_gib": None, "motivo": ""}


# ── CLI ─────────────────────────────────────────────────────────────────────────────────────────────────────


def estado_legible() -> str:
    lineas = []
    versiones = versiones_actuales()
    lineas.append("Motores (versión instalada): " + ", ".join(f"{k}={v}" for k, v in sorted(versiones.items())))
    pendientes = casos()
    lineas.append("Comparativas pendientes: " + (", ".join(sorted(pendientes)) or "ninguna"))
    for clave, caso in sorted(pendientes.items()):
        lineas.append(f"  {clave}: {' vs '.join(caso.get('motores') or [])} · {caso.get('motivo')}")
    for ident, cambio in (leer(CAMBIOS, {}) or {}).items():
        if cambio.get("estado") in ("activo", "pendiente"):
            lineas.append(f"  cambio {ident}: {cambio.get('motor')} {cambio.get('contexto')} "
                          f"({cambio.get('estado')}, antes {cambio.get('anterior')})")
    return "\n".join(lineas)


def plan_legible() -> str:
    lineas = []
    for ident, spec in sorted(catalogo().items()):
        candidatos = motores_candidatos(spec)
        if len(candidatos) < 2:
            continue
        lineas.append(f"{ident} ({spec.get('motor_elegido') or spec.get('motor')}): {', '.join(candidatos)}")
        for motor in candidatos:
            sub = {**spec, **((spec.get("motores") or {}).get(motor) or {})}
            lineas.append(f"  {motor}: " + ", ".join(
                f"{c['clave']}~{c['estimado_gib']}G" for c in celdas(sub)))
    return "\n".join(lineas) or "ningún modelo con más de un motor"


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if "--estado" in argv:
        print(estado_legible())
        return 0
    if "--plan" in argv:
        print(plan_legible())
        return 0
    if "--comparar" in argv:
        i = argv.index("--comparar")
        ident = argv[i + 1] if len(argv) > i + 1 else ""
        motivo = argv[argv.index("--motivo") + 1] if "--motivo" in argv else "petición manual"
        caso = programar(ident, motivo, pedida=True)
        print(f"programada: {caso['clave']} ({' vs '.join(caso['motores'])})" if caso
              else f"{ident}: no hay dos motores comparables")
        return 0 if caso else 1
    if "--tras-actualizaciones" in argv:
        resultado = tras_actualizaciones()
        print(json.dumps(resultado, ensure_ascii=False))
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
