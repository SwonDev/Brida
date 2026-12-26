"""Banco de voces: mide en este Mac los modelos de voz y de dictado instalados, en español, inglés y chino.

`voz-servicio medir --json-stdin` `{version_contrato, repeticiones?}` lanza un trabajo (`banco_voz`) que se consulta y se
cancela con `trabajo estado|cancelar`. Arranca el servicio de voz con cada modelo, habla con él como la app
(`voz_banco_ejecutor.py`) y guarda en `voz-medidas.json` lo que usa `voz_eleccion` para elegir.

El corpus es fijo: las mismas frases, dichas por las voces del sistema (`say`) para el dictado. La medida guarda la huella
de esas frases y sus voces, y el macOS que las dice: si algo de eso cambia, las cifras no se comparan. Los audios no cuentan,
porque la misma voz no siempre genera el mismo archivo. El error es de palabras en español e
inglés y de caracteres en chino, que no separa palabras. El de una voz sale de transcribir lo que dijo, así que incluye los
fallos del dictado que la escucha; es el mismo para todas y por eso sirve para compararlas, no como cifra absoluta.

Uso:
  python -m gestor_modelos.voz_banco --medir     mide lo instalado y muestra el resultado
  python -m gestor_modelos.voz_banco --json      la última medida guardada
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

from . import comparativa_stt, idioma, rutas, util, voz_eleccion, voz_servicio

VERSION_CONTRATO = 1
TIPO = "banco_voz"
ARRANQUE_S = 30.0      # lo que puede tardar el proceso de una medida aceptada en tomarla
VERSION_CORPUS = 1
MUESTREO = 16000
REPETICIONES = 3
MAX_REPETICIONES = 10
PLAZO_SESION_S = 1800
ESPERA_VOZ_S = 1800.0   # más que el reposo del servicio de voz: al dejar de usarlo se apaga dentro de la espera
PAUSA_S = 2.0
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voz_banco_ejecutor.py")

VOZ_SISTEMA = {"es": "Mónica", "en": "Samantha", "zh": "Tingting"}
# Frases cortas, como las que se dicen a un asistente. Sin cifras: cada modelo las escribe a su manera.
FRASES = {
    "es": ("Abre el proyecto de la cocina y dime qué falta por hacer.",
           "La reunión del jueves pasa a la tarde, justo después de comer.",
           "¿Puedes bajar el volumen y leerme el último mensaje?"),
    "en": ("Open the kitchen project and tell me what is left to do.",
           "The Thursday meeting moves to the afternoon, right after lunch.",
           "Can you turn the volume down and read me the last message?"),
    "zh": ("打开厨房项目，告诉我还有什么没做完。",
           "星期四的会议改到下午，就在午饭之后。",
           "你能把音量调低，然后读一下最后一条消息吗？"),
}
# Lo bastante largas para poder cortarlas a mitad.
LARGAS = {
    "es": "Te explico el plan completo. Primero revisamos las notas de ayer y apartamos lo que ya está hecho. Después "
          "ordenamos lo que queda por importancia y buscamos un hueco para cada cosa. Al final repasamos la lista "
          "juntos, por si se nos olvida algo.",
    "en": "Here is the whole plan. First we go through the notes from yesterday and set aside what is already done. "
          "Then we sort what is left by importance and find a slot for each thing. At the end we go over the list "
          "together, in case we forget something.",
    "zh": "我来说明整个计划。首先我们查看昨天的笔记，把已经完成的事情放到一边。然后按重要程度排列剩下的事情，"
          "并为每件事安排时间。最后我们一起检查清单，以免忘记什么。",
}
IDIOMAS = tuple(FRASES)


# ── Errores ───────────────────────────────────────────────────────────────────────────────────────────────────
def _caracteres(texto: str) -> list[str]:
    return re.findall(r"[\u3400-\u9fffa-z0-9]", str(texto or "").lower())


def error_de(idioma_texto: str, esperado: str, oido: str) -> float | None:
    """Error de palabras, o de caracteres en chino: 0 es perfecto."""
    if idioma_texto != "zh":
        return comparativa_stt.wer(esperado, oido)
    ref = _caracteres(esperado)
    return round(comparativa_stt._levenshtein(ref, _caracteres(oido)) / len(ref), 4) if ref else None


def resumir(filas: dict) -> dict:
    """Las métricas de cada idioma con su error medio. Un fallo cuenta como frase perdida (error 1)."""
    sal = {}
    for codigo, fila in filas.items():
        errores = [e for t in fila["textos"] if (e := error_de(codigo, t["esperado"], t["oido"])) is not None]
        errores += [1.0] * (len(FRASES[codigo]) - len(errores))
        sal[codigo] = {**{k: v for k, v in fila.items() if k != "textos"},
                       "error": round(sum(errores) / len(errores), 4),
                       "metrica": "cer" if codigo == "zh" else "wer"}
    return sal


# ── Corpus ────────────────────────────────────────────────────────────────────────────────────────────────────
def _voces_del_sistema() -> set[str]:
    try:
        r = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return set()
    return {re.split(r"\s{2,}|\s+\(", linea, maxsplit=1)[0].strip() for linea in r.stdout.splitlines() if linea.strip()}


def _decir(voz: str, texto: str, destino: str) -> None:
    aiff = destino + ".aiff"
    try:
        subprocess.run(["say", "-v", voz, "-o", aiff, texto], check=True, capture_output=True, timeout=60)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{MUESTREO}", "-c", "1", aiff, destino], check=True,
                       capture_output=True, timeout=60)
    finally:
        with contextlib.suppress(OSError):
            os.unlink(aiff)


def preparar_corpus(carpeta: str, idiomas, *, voces=None, decir=_decir) -> tuple[dict, dict]:
    """Los audios de dictado por idioma (`{ruta, texto}`) y el motivo de cada idioma que no se puede medir."""
    disponibles = _voces_del_sistema() if voces is None else voces
    audios, sin_medir = {}, {}
    for codigo in idiomas:
        voz = VOZ_SISTEMA[codigo]
        if voz not in disponibles:
            sin_medir[codigo] = idioma.texto("voz_banco_sin_voz_sistema", voz=voz)
            continue
        casos = []
        for n, texto in enumerate(FRASES[codigo], 1):
            ruta = os.path.join(carpeta, f"{codigo}-{n}.wav")
            decir(voz, texto, ruta)
            casos.append({"ruta": ruta, "texto": texto})
        audios[codigo] = casos
    return audios, sin_medir


def _identidad(idiomas) -> dict:
    """Qué se dice y con qué voz en cada idioma medido."""
    def huella(codigo: str) -> str:
        partes = [VOZ_SISTEMA[codigo], *FRASES[codigo], LARGAS[codigo]]
        return hashlib.sha256(json.dumps(partes, ensure_ascii=False).encode()).hexdigest()
    return {"version": VERSION_CORPUS, "sha256": {i: huella(i) for i in idiomas}}


# ── Plan ──────────────────────────────────────────────────────────────────────────────────────────────────────
def planificar(recursos: list[dict], idiomas) -> list[dict]:
    """Las sesiones del servicio que hacen falta. El dictado elegido escucha a todas las voces y se mide en la primera."""
    dictados = voz_eleccion._candidatos("dictado", recursos)
    elegido = voz_eleccion.elegir("dictado", recursos=recursos)
    if elegido is None:
        return []
    voces = voz_eleccion._candidatos("tts", recursos)
    sesiones = [{"dictado": elegido, "medir_dictado": n == 0, "voz": voz_eleccion.ficha(voz),
                 "idiomas_voz": [i for i in idiomas if voz_eleccion.habla(voz, i)]} for n, voz in enumerate(voces)]
    if not sesiones:
        sesiones = [{"dictado": elegido, "medir_dictado": True, "voz": None, "idiomas_voz": []}]
    sesiones += [{"dictado": voz_eleccion.ficha(d), "medir_dictado": True, "voz": None, "idiomas_voz": []}
                 for d in dictados if d["id"] != elegido["modelo"]]
    return sesiones


def _receta(sesion: dict, servicio: dict, audios: dict, repeticiones: int) -> dict:
    voz = sesion["voz"]
    frases = {i: list(FRASES[i]) for i in sesion["idiomas_voz"]}
    return {"url_http": servicio["url_http"], "url_ws": servicio["url_tiempo_real"], "token": servicio["token"],
            "cabecera": servicio["cabecera_token"], "repeticiones": repeticiones,
            "dictado": {"alias": sesion["dictado"]["alias"], "medir": sesion["medir_dictado"], "audios": audios},
            "voz": {"alias": voz["alias"], "voz": voz["voz"], "idioma": voz["idioma"], "frases": frases,
                    "larga": {i: LARGAS[i] for i in frases}} if voz and frases else None}


class VozEnUso(RuntimeError):
    """El servicio de voz de otro no se apagó dentro de la espera."""


# ── Trabajo ───────────────────────────────────────────────────────────────────────────────────────────────────
def _error(clave: str, codigo: str = "entrada") -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error", "job_id": None,
            "error": {"codigo": codigo, "mensaje": idioma.texto(clave)}}


def activo(*, trabajos_mod=None) -> str | None:
    """La medida en marcha, también entre dos sesiones. Una aceptada que no llegó a arrancar caduca."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    for t in tm.listar():
        if t.get("tipo") == TIPO and (
                t.get("estado") in ("en_curso", "cancelando") and tm.vivo(t)
                # reloj: está arrancando; darlo por muerto lanzaría otro
                or t.get("estado") == "preparado" and time.time() - (t.get("creado") or 0) < ARRANQUE_S):
            return t["id"]
    return None


def iniciar(datos, *, lanzar=None, trabajos_mod=None, recursos=None) -> dict:
    """Acepta la medida si hay algo que medir. Si alguien usa la voz, el trabajo espera a que termine."""
    from . import generar, trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "repeticiones"}:
        return _error("voz_banco_formato")
    repeticiones = datos.get("repeticiones", REPETICIONES)
    if type(repeticiones) is not int or not 1 <= repeticiones <= MAX_REPETICIONES:
        return _error("voz_banco_formato")
    instalados = generar.recursos() if recursos is None else recursos
    if not planificar(instalados, IDIOMAS):
        hay_voces = bool(voz_eleccion._candidatos("tts", instalados))
        return _error("voz_banco_sin_dictado" if hay_voces else "voz_banco_sin_modelos", "recurso")
    if activo(trabajos_mod=tm):
        return _error("voz_midiendo", "ocupado")
    t = tm.registrar(TIPO, {"repeticiones": repeticiones, "fase": "aceptado", "paso": None})
    (lanzar or _lanzar)(t["id"])
    return {"version_contrato": VERSION_CONTRATO, "estado": "aceptado", "job_id": t["id"], "error": None}


def _lanzar(jid: str) -> None:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.voz_banco", "--job", jid)],
                     cwd=rutas.cwd_seguro(), env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def _servicio_libre(trabajo, sesion: dict) -> dict:
    """El servicio con los modelos de la sesión. Si otro ya está en marcha, espera a que se apague sin tocarlo."""
    limite = time.monotonic() + ESPERA_VOZ_S
    while (servicio := voz_servicio.iniciar_banco(trabajo.jid, sesion["dictado"], sesion["voz"]))["estado"] == "aplazado" \
            and servicio["aplazado"].get("codigo") == "en_uso":
        if time.monotonic() >= limite:
            raise VozEnUso(idioma.texto("voz_banco_sin_turno"))
        trabajo.publicar(aplazado={"motivo": servicio["aplazado"]["motivo"]})
        time.sleep(PAUSA_S)
        trabajo.comprobar()
    trabajo.publicar(aplazado=None)
    return servicio


def _medir_sesion(trabajo, sesion: dict, audios: dict, repeticiones: int, carpeta: str) -> dict:
    """Arranca el servicio con los modelos de la sesión, los mide y para ese servicio, nunca otro."""
    from . import generar, motores
    python = os.path.join(os.path.dirname(motores.binario("mlx-audio") or ""), "python")
    try:
        servicio = _servicio_libre(trabajo, sesion)
        if servicio["estado"] != "activo":
            motivo = (servicio.get("aplazado") or {}).get("motivo") or (servicio.get("error") or {}).get("mensaje")
            raise RuntimeError(motivo or "el servicio de voz no arrancó")
        env = generar.entorno_mlx_audio(os.path.join(rutas.GENERACIONES, ".mlx-audio"), binario=python)
        generar._lanzar_ejecutor(trabajo, python, EJECUTOR, _receta(sesion, servicio, audios, repeticiones), env,
                                 carpeta, {}, sesion["voz"]["nombre"] if sesion["voz"] else sesion["dictado"]["nombre"],
                                 plazo_s=PLAZO_SESION_S)
        return trabajo.metricas_motor
    finally:
        voz_servicio.parar_banco(trabajo.jid)


def _fila(uso: str, ficha: dict, medidas: dict, sin_medir: dict) -> dict:
    por_idioma = resumir(medidas)
    for codigo in IDIOMAS:
        if codigo not in por_idioma:
            por_idioma[codigo] = {"error": None, "espera_s": None,
                                  "no_medido": sin_medir.get(codigo) or idioma.texto("voz_banco_idioma_no_admitido")}
    return {"uso": uso, "modelo": ficha["modelo"], "nombre": ficha["nombre"], "familia": ficha["familia"],
            "voz": ficha["voz"], "idiomas": por_idioma}


def _con_anteriores(nuevas: dict, sesiones: list[dict]) -> list[dict]:
    """Las filas de esta pasada y, de cada modelo que se saltó, la anterior si se midió en las mismas condiciones."""
    filas, previas = list(nuevas["modelos"]), voz_eleccion.leer_medidas()
    if not voz_eleccion.vigente(previas) or any(previas.get(k) != nuevas[k] for k in ("corpus", "hardware")):
        return filas
    medidas = {(f["uso"], f["modelo"]) for f in filas}
    faltan = {("dictado", s["dictado"]["modelo"]) for s in sesiones if s["medir_dictado"]}
    if previas.get("dictado_oyente") == nuevas["dictado_oyente"]:   # el error de una voz depende de quién la escucha
        faltan |= {("tts", s["voz"]["modelo"]) for s in sesiones if s["voz"]}
    return filas + [f for f in previas["modelos"] if (f["uso"], f["modelo"]) in faltan - medidas]


def ejecutar_trabajo(jid: str, *, trabajos_mod=None, recursos=None, medir=_medir_sesion, corpus=preparar_corpus) -> dict:
    from . import benchmark_multimedia, generar, medidas, procesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    trabajo = generar._Trabajo(tm, jid)
    repeticiones = trabajo.meta["repeticiones"]
    carpeta = os.path.join(rutas.GENERACIONES, ".voz-banco", jid)
    termico = medidas.estado_termico()

    def terminar(estado: str, **campos) -> dict:
        trabajo.publicar(fase=estado, paso=estado, aplazado=None, **campos)
        tm.actualizar(jid, estado=estado, meta=dict(trabajo.meta))
        return {"job_id": jid, "estado": estado}

    try:
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        audios, sin_medir = corpus(carpeta, IDIOMAS)
        if not audios:
            raise RuntimeError("; ".join(sin_medir.values()))
        sesiones = planificar(generar.recursos() if recursos is None else recursos, list(audios))
        filas, saltados = [], []
        for n, sesion in enumerate(sesiones, 1):
            trabajo.comprobar()
            nombre = (sesion["voz"] or sesion["dictado"])["nombre"]
            trabajo.publicar(fase="ejecutando", paso=nombre, modelo={"numero": n, "total": len(sesiones), "nombre": nombre})
            try:
                res = medir(trabajo, sesion, audios, repeticiones, carpeta)
            except VozEnUso as e:   # las demás sesiones esperarían lo mismo
                saltados += [{"nombre": (s["voz"] or s["dictado"])["nombre"], "motivo": str(e)} for s in sesiones[n - 1:]]
                break
            except RuntimeError as e:   # un modelo que no cabe o falla no invalida a los demás
                saltados.append({"nombre": nombre, "motivo": str(e)[:300]})
                continue
            if sesion["medir_dictado"] and res.get("dictado"):
                filas.append(_fila("dictado", sesion["dictado"], res["dictado"], sin_medir))
            if sesion["voz"]:
                filas.append(_fila("tts", sesion["voz"], res.get("voz") or {}, sin_medir))
        if not filas:
            raise RuntimeError("; ".join(dict.fromkeys(s["motivo"] for s in saltados)) or idioma.texto("voz_banco_sin_modelos"))
        nuevas = {
            "version_contrato": VERSION_CONTRATO, "medido": time.strftime("%F %T"),
            "motor_version": voz_eleccion._version_motor(), "repeticiones": repeticiones,
            "hardware": benchmark_multimedia._hardware(),
            "estado_termico": {"inicio": termico, "fin": medidas.estado_termico()},
            "corpus": _identidad(audios),
            "dictado_oyente": sesiones[0]["dictado"]["modelo"], "modelos": filas, "saltados": saltados}
        nuevas["modelos"] = _con_anteriores(nuevas, sesiones)
        util.guardar_json(rutas.estado(voz_eleccion.MEDIDAS), nuevas, 0o600)
        return terminar("completado", saltados=saltados)
    except generar.Cancelado:
        return terminar("cancelado", error={"codigo": "cancelado", "mensaje": "cancelado"})
    except Exception as e:   # noqa: BLE001
        return terminar("fallido", error={"codigo": "ejecucion",
                                          "mensaje": str(e)[:300] if isinstance(e, RuntimeError) else type(e).__name__})
    finally:
        shutil.rmtree(carpeta, ignore_errors=True)


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    """`trabajo estado`: `None` si el trabajo no es del banco."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta, registrado = t.get("meta") or {}, t.get("estado")
    actual, error = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(registrado, registrado), meta.get("error")
    if registrado in ("en_curso", "cancelando") and not tm.vivo(t):
        actual = "cancelado" if registrado == "cancelando" else "fallido"
        error = error or {"codigo": actual, "mensaje": "el proceso de la medida terminó sin registrar su resultado"}
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": TIPO, "estado": actual,
            "paso": meta.get("paso"), "progreso": meta.get("progreso"), "modelo": meta.get("modelo"), "aplazado": meta.get("aplazado"),
            "vista_previa": None, "salidas": [], "saltados": meta.get("saltados") or [],
            "cancelable": actual in ("aceptado", "ejecutando"), "error": error}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    """El proceso lo ve en su siguiente comprobación y para el servicio que esté midiendo."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    actual = estado(job_id, trabajos_mod=tm)
    if actual is None or not actual["cancelable"]:
        return actual and {**actual, "error": {"codigo": "terminal", "mensaje": "el trabajo ya terminó"}}
    t = tm.leer(str(job_id))
    tm.actualizar(str(job_id), estado="cancelando" if t.get("estado") == "en_curso" else "cancelado",
                  meta={**(t.get("meta") or {}), "cancelacion_solicitada": True})
    return estado(job_id, trabajos_mod=tm)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Banco de voces y dictado de Brida")
    grupo = a.add_mutually_exclusive_group(required=True)
    grupo.add_argument("--job")
    grupo.add_argument("--medir", action="store_true")
    grupo.add_argument("--json", action="store_true")
    args = a.parse_args()
    if args.job:
        ejecutar_trabajo(args.job)
    elif args.json:
        print(json.dumps(voz_eleccion.leer_medidas(), ensure_ascii=False, indent=1))
    else:
        aceptado = iniciar({"version_contrato": VERSION_CONTRATO}, lanzar=lambda jid: None)
        if aceptado["job_id"]:
            ejecutar_trabajo(aceptado["job_id"])
            aceptado = {**estado(aceptado["job_id"]), "medidas": voz_eleccion.leer_medidas()}
        print(json.dumps(aceptado, ensure_ascii=False, indent=1))
        sys.exit(0 if aceptado["estado"] == "completado" else 1)
