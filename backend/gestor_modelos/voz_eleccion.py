"""Qué modelo dice las respuestas y cuál transcribe el dictado, entre los instalados.

Orden de elección, el mismo para la voz (`tts`) y para el dictado (`dictado`):
1. la elección de la persona (`voz-eleccion.json`), mientras el modelo siga instalado;
2. la medida vigente de `voz_banco` en el idioma de la app: entre los modelos que pasan los umbrales, el de menos
   errores y, si empatan, el más rápido. Solo desplaza al modelo de partida si este también está medido;
3. el modelo de partida: el primero de `FAMILIAS` instalado que habla el idioma;
4. la reserva: Kokoro solo suena si no hay otra voz o si la persona la elige.
"""
from __future__ import annotations

import os

from . import idioma as _idioma
from . import motores, rutas, util

VERSION_CONTRATO = 1
USOS = ("tts", "dictado")
ELECCION = "voz-eleccion.json"
MEDIDAS = "voz-medidas.json"

# El orden es el de partida. `qwen3_tts_base` no está: necesita una grabación de referencia para hablar.
FAMILIAS = {"tts": ("qwen3_tts_custom", "gradium_phonon_tts", "kokoro"),
            "dictado": ("cohere_asr_v2", "qwen3_asr", "voxtral_realtime")}
RESERVA = frozenset({"kokoro"})
ALIAS = {"qwen3_tts_custom": "qwen3-tts", "gradium_phonon_tts": "phonon", "kokoro": "kokoro",
         "cohere_asr_v2": "cohere-transcribe", "qwen3_asr": "qwen3-asr", "voxtral_realtime": "voxtral-realtime"}
# La voz de cada familia; Phonon usa la que traiga el modelo.
VOCES = {"qwen3_tts_custom": ("serena", "ryan"), "kokoro": ("ef_dora", "em_alex", "em_santa")}
# El idioma de la petición: Qwen lo deduce del texto; Kokoro pide su código y Phonon no lo admite.
CODIGO_IDIOMA = {"qwen3_tts_custom": "auto", "kokoro": "e"}

# Con más error se pierde el sentido de la frase; con más espera, la conversación.
UMBRALES = {"tts": {"error": 0.15, "espera_s": 3.0}, "dictado": {"error": 0.15, "espera_s": 2.0}}
EMPATE_ERROR = 0.02

_NOMBRES_IDIOMA = {"es": {"es", "e", "spanish"}, "en": {"en", "a", "b", "english"},
                   "zh": {"zh", "z", "chinese"}}


def idioma_app() -> str:
    """El idioma de la app como lo nombra el banco: `es`, `en` o `zh`."""
    return _idioma.de_la_persona().split("-", 1)[0]


def _candidatos(uso: str, recursos: list[dict] | None) -> list[dict]:
    from . import generar
    todos = recursos if recursos is not None else generar.recursos()
    familias = FAMILIAS[uso]
    propios = [r for r in todos if r.get("motor") == "mlx-audio" and r.get("familia") in familias]
    return sorted(propios, key=lambda r: (familias.index(r["familia"]), -int(r.get("bytes") or 0), r["id"]))


def habla(recurso: dict, idioma: str) -> bool:
    """Si el modelo declara ese idioma. Los de dictado no declaran ninguno: son multilingües."""
    declarados = {str(i).lower() for i in recurso.get("idiomas") or []} - {"auto"}
    return not declarados or bool(declarados & _NOMBRES_IDIOMA.get(idioma, {idioma}))


def voces(recurso: dict) -> list[str]:
    """Las voces ofrecidas, con las preferidas de su familia delante."""
    propias = [str(v) for v in recurso.get("voces") or []]
    if recurso.get("familia") == "kokoro":   # las demás voces de Kokoro son de otros idiomas
        return [v for v in VOCES["kokoro"] if v in propias]
    preferidas = [v for v in VOCES.get(recurso.get("familia"), ()) if v in propias]
    return preferidas + [v for v in propias if v not in preferidas]


def ficha(recurso: dict, voz: str | None = None) -> dict:
    """Lo que el servicio y la app necesitan para usar el modelo sin conocer su familia."""
    familia, propias = recurso["familia"], voces(recurso)
    return {"alias": ALIAS[familia], "modelo": recurso["id"], "nombre": nombre(recurso), "familia": familia,
            "bytes": int(recurso.get("bytes") or 0), "voces": propias,
            "voz": voz if voz in propias else (propias[0] if propias else None),
            "idioma": CODIGO_IDIOMA.get(familia)}


def nombre(recurso: dict) -> str:
    return str(recurso.get("nombre") or recurso["id"]).rsplit("/", 1)[-1]


# ── Medidas ───────────────────────────────────────────────────────────────────────────────────────────────────
def leer_medidas() -> dict | None:
    datos = util.leer_json(rutas.estado(MEDIDAS), None)
    return datos if isinstance(datos, dict) and isinstance(datos.get("modelos"), list) else None


def _version_motor() -> str | None:
    return motores.version_instalada("mlx-audio")


def vigente(medidas: dict | None) -> bool:
    """Las cifras valen para la versión de mlx-audio con la que se midieron; el modelo lleva su revisión en el id."""
    return bool(medidas) and medidas.get("motor_version") is not None \
        and medidas.get("motor_version") == _version_motor()


def _fila(medidas: dict | None, uso: str, modelo: str, idioma: str) -> dict | None:
    for m in (medidas or {}).get("modelos") or []:
        if m.get("uso") == uso and m.get("modelo") == modelo:
            fila = (m.get("idiomas") or {}).get(idioma) or {}
            return fila if fila.get("error") is not None and fila.get("espera_s") is not None else None
    return None


def _ganador(uso: str, candidatos: list[dict], partida: dict, medidas: dict, idioma: str) -> dict | None:
    if _fila(medidas, uso, partida["id"], idioma) is None:
        return None
    umbral, aptos = UMBRALES[uso], []
    for r in candidatos:
        fila = _fila(medidas, uso, r["id"], idioma)
        if fila and fila["error"] <= umbral["error"] and fila["espera_s"] <= umbral["espera_s"]:
            aptos.append((r, fila))
    if not aptos:
        return None
    menor = min(fila["error"] for _, fila in aptos)
    empatados = [(r, fila) for r, fila in aptos if fila["error"] <= menor + EMPATE_ERROR]
    return min(empatados, key=lambda par: par[1]["espera_s"])[0]


# ── Elección ──────────────────────────────────────────────────────────────────────────────────────────────────
def _guardada(uso: str) -> dict:
    datos = util.leer_json(rutas.estado(ELECCION), None)
    propia = datos.get(uso) if isinstance(datos, dict) else None
    return propia if isinstance(propia, dict) else {}


def elegir(uso: str, *, recursos: list[dict] | None = None, idioma: str | None = None) -> dict | None:
    """La ficha del modelo elegido con su `motivo` (`persona`, `medida`, `partida` o `reserva`); `None` sin modelos."""
    candidatos = _candidatos(uso, recursos)
    if not candidatos:
        return None
    idioma = idioma or idioma_app()
    guardada = _guardada(uso)
    for r in candidatos:
        if r["id"] == guardada.get("modelo"):
            return {**ficha(r, guardada.get("voz")), "motivo": "persona"}
    preferentes = [r for r in candidatos if r["familia"] not in RESERVA]
    reservas = [r for r in candidatos if r["familia"] in RESERVA]
    grupo = [r for r in preferentes if habla(r, idioma)]
    if not grupo and (reserva := next((r for r in reservas if habla(r, idioma)), None)):
        return {**ficha(reserva), "motivo": "reserva"}
    if not (grupo := grupo or preferentes):
        return {**ficha(reservas[0]), "motivo": "reserva"}
    medidas = leer_medidas()
    if vigente(medidas) and (ganador := _ganador(uso, grupo, grupo[0], medidas, idioma)):
        return {**ficha(ganador), "motivo": "medida"}
    return {**ficha(grupo[0]), "motivo": "partida"}


def _motivo_texto(motivo: str) -> str:
    return _idioma.texto(f"voz_motivo_{motivo}")


def opciones(*, recursos: list[dict] | None = None) -> dict:
    """`voz-servicio opciones --json`: lo elegido y por qué, lo instalado y las medidas de cada modelo."""
    from . import generar, voz_banco
    todos = recursos if recursos is not None else generar.recursos()
    idioma, medidas = idioma_app(), leer_medidas()
    sal = {"version_contrato": VERSION_CONTRATO, "idioma": idioma, "medido": (medidas or {}).get("medido"),
           "medidas_vigentes": vigente(medidas), "midiendo": voz_banco.activo(), "error": None}
    for uso in USOS:
        elegido = elegir(uso, recursos=todos, idioma=idioma)
        filas = []
        for r in _candidatos(uso, todos):
            medida = next((m for m in (medidas or {}).get("modelos") or []
                           if m.get("uso") == uso and m.get("modelo") == r["id"]), {})
            filas.append({**ficha(r), "habla_idioma": habla(r, idioma), "reserva": r["familia"] in RESERVA,
                          "medidas": medida.get("idiomas") or {}})
        sal[uso] = {"elegido": elegido and {**elegido, "motivo_texto": _motivo_texto(elegido["motivo"])},
                    "automatico": not (elegido and elegido["motivo"] == "persona"), "instalados": filas}
    return sal


def guardar(datos, *, recursos: list[dict] | None = None) -> dict:
    """`voz-servicio elegir --json-stdin` `{version_contrato, uso, modelo, voz?}`; `modelo` nulo vuelve al automático."""
    def rechazo(clave: str) -> dict:
        return {**opciones(recursos=recursos), "error": {"codigo": "entrada", "mensaje": _idioma.texto(clave)}}

    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "uso", "modelo", "voz"} or datos.get("uso") not in USOS \
            or "modelo" not in datos:
        return rechazo("voz_eleccion_formato")
    uso, modelo, voz = datos["uso"], datos["modelo"], datos.get("voz")
    ruta = rutas.estado(ELECCION)
    with util.cerrojo(ruta + ".lock"):
        previo = util.leer_json(ruta, None)
        nuevo = dict(previo) if isinstance(previo, dict) else {}
        if modelo is None:
            nuevo.pop(uso, None)
        else:
            recurso = next((r for r in _candidatos(uso, recursos) if r["id"] == modelo), None)
            if recurso is None:
                return rechazo("voz_eleccion_no_instalado")
            if voz is not None and voz not in voces(recurso):
                return rechazo("voz_eleccion_voz")
            nuevo[uso] = {"modelo": modelo, "voz": voz}
        os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
        util.guardar_json(ruta, nuevo, 0o600)
    return opciones(recursos=recursos)
