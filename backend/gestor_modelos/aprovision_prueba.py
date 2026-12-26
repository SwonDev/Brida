"""La primera prueba de cada capacidad recién instalada: una respuesta, una imagen, una voz…

Usa los mismos caminos que el Estudio y el chat, así que lo que pasa aquí es lo que la persona se va a encontrar. El
resultado se guarda en su biblioteca. Lo que depende de algo suyo (su voz, una foto) no se inventa: queda listo a falta
de eso. Clonar una voz exige además su consentimiento, que solo puede dar la persona.
"""

from __future__ import annotations

import os
import subprocess
import time

from . import ajuste, autoaprovision_catalogo as catalogo, hardware, idioma, memoria, procesos, rutas, util

SONDEO_S = 1.0
# Lo que se deja a macOS para recuperar la memoria del modelo anterior antes de decir que falta.
ESPERA_MEMORIA_S = 60
MAX_RESPUESTA = 600
IDIOMAS_VOZ = {"es": "spanish", "en": "english", "zh-Hans": "chinese"}
VOCES_SISTEMA = {"es": "Mónica", "en": "Samantha", "zh-Hans": "Tingting"}


class NoSupera(RuntimeError):
    """La prueba no salió. `codigo`: `aplazada` si basta con volver a intentarlo más tarde y `memoria` si antes hay que
    cerrar programas; `datos` lleva entonces cuánta hace falta y cuánta hay."""

    def __init__(self, codigo: str, detalle: str, datos: dict | None = None):
        super().__init__(detalle)
        self.codigo, self.datos = codigo, datos or {}


def _cifras(necesita: float | None, hay: float | None) -> dict:
    """Solo si explican la falta: con el sistema apurado puede no bastar aunque las cuentas salgan."""
    if necesita is None or hay is None or hay >= necesita:
        return {"necesita_gib": None, "hay_gib": None}
    return {"necesita_gib": round(necesita, 1), "hay_gib": round(max(0.0, hay), 1)}


def falta_memoria(necesita_gib: float | None) -> dict | None:
    """Las cifras de la memoria que falta ahora para un modelo de chat, con la misma guardia que lo carga; `None` si cabe
    o no se puede medir."""
    cableada, perfil = procesos.wired_gib(), hardware.perfil()
    if not necesita_gib or cableada is None or ajuste.cabe_ahora(necesita_gib, cableada, perfil)[0]:
        return None
    return _cifras(necesita_gib, perfil["techo_wired_gib"] - cableada)


def _seguir() -> None:
    """Sin nadie que cancele."""


# ── Estudio ─────────────────────────────────────────────────────────────────────────────────────────────────────
def _receta(c: dict) -> tuple[dict, dict]:
    """(plantilla, modelo) con los que el Estudio usa exactamente el candidato instalado."""
    from . import autopiloto, generar, generar_recursos
    plantilla = max((p for (ident, _), p in generar.plantillas().items() if ident == c["prueba"]["plantilla"]),
                    key=lambda p: p["version"])
    huellas = {a.get("sha256") for a in c["archivos"]} - {None}
    instantanea = f"hf:{c['fuente']['repo']}@{c['fuente']['revision']}"
    es_ese = lambda r: (r["id"] == instantanea or r.get("sha256") in huellas) and generar._modelo_sirve_para(r, plantilla)  # noqa: E731
    r = next(filter(es_ese, generar.recursos()), None)
    if r is None and (roto := next(filter(es_ese, generar_recursos.danados()), None)):
        autopiloto.pedir_comprobacion(c["nombre"], {roto["id"]: generar_recursos.donde(roto)})
        raise NoSupera("prueba", idioma.texto("generar_archivo_ilegible", modelo=c["nombre"]))
    if r is None:
        raise NoSupera("prueba", f"el Estudio no reconoce {c['nombre']}")
    return plantilla, {"id": r["id"], **({"sha256": r["sha256"]} if c["motor"] == "comfyui" else {"revision": r["revision"]})}


def _generar(c: dict, seguir, *, prompt: str = "", **campos) -> dict:
    """Lanza una generación normal y espera su resultado: `{ruta, tipo, job_id}`."""
    from . import generar
    plantilla, modelo = _receta(c)
    datos = {"version_contrato": generar.VERSION_CONTRATO, "tipo": plantilla["tipo"], "modo": plantilla["modo"],
             "motor_id": plantilla["motor"], "plantilla": {"id": plantilla["id"], "version": plantilla["version"]},
             "modelo": modelo, "prompt": prompt,
             "parametros": {**c["prueba"]["parametros"], **campos.pop("parametros", {})}, **campos}
    if plantilla.get("requiere_letra"):
        datos["letra"] = "[instrumental]"
    r = generar.iniciar(datos)
    while r["estado"] not in (*generar.ESTADOS_TERMINALES, "error"):
        try:
            seguir()
            _exigir_memoria(r)
        except BaseException:
            generar.cancelar(r["job_id"])
            raise
        time.sleep(SONDEO_S)
        r = generar.estado(r["job_id"])
    if r["estado"] != "completado" or not r["salidas"]:
        error = r.get("error") or {}
        raise NoSupera("aplazada" if r.get("aplazado") else "prueba", error.get("mensaje") or r["estado"])
    salida = r["salidas"][0]
    return {"tipo": plantilla["tipo"], "ruta": salida["ruta"], "job_id": r["job_id"], "prompt": prompt}


def _exigir_memoria(r: dict) -> None:
    """Corta una generación que lleva un rato esperando memoria: las demás capacidades no tienen por qué esperar con ella."""
    espera = r.get("espera") or {}
    # reloj: lo que dura algo en marcha
    if espera.get("causa") == "memoria" and time.time() - espera["desde"] >= ESPERA_MEMORIA_S:
        raise NoSupera("memoria", espera["motivo"], _cifras(espera.get("necesita_gib"), espera.get("libre_gib")))


def _entrada(nombre: str) -> str:
    carpeta = os.path.join(rutas.GENERACIONES, "entradas")
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    return os.path.join(carpeta, nombre)


def _voz_del_sistema(texto: str) -> str:
    """Una frase dicha por el Mac, para transcribirla cuando no hay otra voz."""
    ruta = _entrada("puesta-en-marcha.wav")
    voz = VOCES_SISTEMA.get(idioma.de_la_persona())
    for orden in (["-v", voz] if voz else [], []):   # sin esa voz instalada, la del sistema
        r = subprocess.run(["/usr/bin/say", *orden, "-o", ruta, "--data-format=LEI16@24000", "--", texto],
                           stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        if r.returncode == 0 and os.path.isfile(ruta) and os.path.getsize(ruta) > 1000:
            return ruta
    raise NoSupera("prueba", "no se pudo preparar una grabación de prueba")


def _imagen(c, seguir):
    return _generar(c, seguir, prompt=idioma.texto("prueba_imagen"))


def _video(c, seguir):
    return _generar(c, seguir, prompt=idioma.texto("prueba_video"))


def _tts(c, seguir):
    return _generar(c, seguir, prompt=idioma.texto("prueba_voz"),
                    parametros={"idioma": IDIOMAS_VOZ.get(idioma.de_la_persona(), "auto")})


def _musica(c, seguir):
    return _generar(c, seguir, prompt=idioma.texto("prueba_musica"))


def _stt(c, seguir):
    from . import aprovision_consentimiento as consentimiento
    voz = ((consentimiento.leer() or {}).get("salidas") or {}).get("tts") or {}
    dicho = voz.get("prompt") or idioma.texto("prueba_voz")
    audio = voz.get("ruta") if os.path.isfile(voz.get("ruta") or "") else _voz_del_sistema(dicho)
    r = _generar(c, seguir, entradas=[{"rol": "audio", "ruta": audio}])
    with open(r["ruta"], encoding="utf-8") as f:
        texto = f.read().strip()
    if not texto:
        raise NoSupera("prueba", "la transcripción salió vacía")
    return {**r, "tipo": "texto", "texto": texto[:MAX_RESPUESTA], "prompt": dicho}


def _tres_d(c, seguir):
    """El modelo 3D convierte la foto de una persona: aquí, la de alguien que no existe, creada en este Mac."""
    from . import aprovision_consentimiento as consentimiento
    m = consentimiento.leer() or {}
    creador = catalogo.candidato((m.get("modalidades") or {}).get("imagen"))
    if not creador or "imagen" not in (m.get("salidas") or {}):
        return None
    foto = _generar(creador, seguir, prompt=idioma.texto("prueba_persona"))
    return _generar(c, seguir, entradas=[{"rol": "imagen", "ruta": foto["ruta"]}])


# ── Chat y documentos ───────────────────────────────────────────────────────────────────────────────────────────
def _identificador_chat(c: dict) -> str:
    from . import descargas
    ident = descargas._ya_dado_de_alta(c["fuente"]["repo"], c["fuente"]["revision"])
    if ident is None:
        raise NoSupera("prueba", f"{c['nombre']} no está dado de alta")
    _publicar_catalogo(ident)
    return ident


def _publicar_catalogo(ident: str) -> None:
    """El servidor lee el catálogo publicado, y en un Mac recién estrenado aún no hay ninguna tarea que lo publique."""
    if ident not in (util.leer_json(rutas.CATALOGO) or {}):
        subprocess.run([rutas.orden_propia("mcode-catalogo")], capture_output=True, timeout=120, check=True)


def _memoria_del_chat(ident: str) -> float | None:
    """La memoria que pide un modelo del catálogo publicado; `None` si su ficha no la dice."""
    ficha = memoria.catalogo().get(ident) or {}
    if any(ficha.get(k) is None for k in ("pesos_gib", "kv_kib_por_token", "contexto")):
        return None
    return ajuste.memoria_gib(ficha["pesos_gib"], ficha["kv_kib_por_token"], ficha["contexto"])


def _con_servidor(c: dict, usar):
    from . import medidas
    ident = _identificador_chat(c)
    try:
        with medidas._Servidor(ident, c["motor"]) as srv:
            return usar(srv)
    except medidas.Aplazada as e:
        if falta := falta_memoria(_memoria_del_chat(ident)):
            raise NoSupera("memoria", str(e), falta) from None
        raise NoSupera("aplazada", str(e)) from None
    except (OSError, RuntimeError) as e:
        if isinstance(e, NoSupera):
            raise
        raise NoSupera("prueba", str(e)) from None


def _chat(c, seguir):
    from . import medidas
    pregunta = idioma.texto("prueba_chat")
    texto, ident = _con_servidor(c, lambda srv: (medidas._pedir(srv, pregunta, 1024, 0.7, None)["texto"].strip(), srv.ident))
    if not texto:
        raise NoSupera("prueba", "el modelo no respondió")
    return {"tipo": "texto", "texto": texto[:MAX_RESPUESTA], "prompt": pregunta, "modelo": ident}


def _vlm(c, seguir):
    from . import prueba_vision

    def mirar(srv):
        spec = prueba_vision.de_motor(memoria.catalogo().get(srv.ident) or {}, srv.motor)
        return prueba_vision.medir(f"http://127.0.0.1:{srv.puerto}/v1/chat/completions", srv.modelo, spec,
                                   escenas=prueba_vision.ESCENAS[:1]), srv.ident
    vista, ident = _con_servidor(c, mirar)
    # Color, figura y número de un dibujo. Con una respuesta fija no se acierta más de una: dos bastan para saber que ve.
    if vista.get("aciertos", 0) < 2:
        raise NoSupera("prueba", vista.get("motivo") or "el modelo no reconoció la imagen")
    texto = idioma.texto("vision.reconocida", aciertos=vista["aciertos"], total=vista["total"])
    return {"tipo": "texto", "texto": texto, "prompt": None, "modelo": ident}


def _embeddings(c, seguir):
    from . import documentos, embeddings_servicio
    try:
        url = embeddings_servicio.asegurar()
    except embeddings_servicio.NoDisponible as e:
        raise NoSupera("prueba", str(e)) from None
    if not documentos._embeddings_consulta(url, idioma.texto("prueba_voz"), time.time() + 60,
                                           modelo_embed=documentos.MODELO_MISTRAL):
        raise NoSupera("prueba", "el modelo de documentos no respondió")


PRUEBAS = {"chat": _chat, "vlm": _vlm, "imagen": _imagen, "video": _video, "tts": _tts, "stt": _stt, "musica": _musica,
           "3d": _tres_d, "embeddings": _embeddings}


def probar(capacidad: str, c: dict, seguir=_seguir) -> dict | None:
    """El resultado de la primera prueba, o `None` si la capacidad queda lista a falta de algo de la persona.
    `seguir` se llama mientras se espera y corta con su excepción."""
    prueba = PRUEBAS.get(capacidad)
    with idioma.en_el_de_la_persona():   # lo que se le pide al modelo, y lo que contesta, es para ella
        return prueba(c, seguir) if prueba else None
