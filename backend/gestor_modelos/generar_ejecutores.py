"""Ejecutores fijos de voz, 3D y música: Seed-VC, IDOL, TRELLIS, Parakeet y Magenta RealTime, con sus pesos y plazos."""
from __future__ import annotations

import os
import re
import shutil
import subprocess

from . import bibliotecas, idioma, motores, rutas
from .almacenamiento_config import nombre_visible
from .generar_familias import _git_oid_archivo, _sha_cacheado
from .generar_motores_audio import _mlx_audio
from .generar_procesos import _copiar_entradas, _lanzar_ejecutor, entorno_generacion
from .generar_recursos import _anotar_tiempo_real, _stt_disponible
from .generar_reglas import AQUI, REPO_HF, REVISION, MotorBloqueado, _normal, comprobar_contenido, es_sexual
from .generar_turno import _Trabajo

class ContenidoExcluido(RuntimeError):
    """Una exclusión fija detectada durante el trabajo (la transcripción de la fuente de una conversión)."""


EJECUTOR_CONVERSION = os.path.join(os.path.dirname(os.path.abspath(__file__)), "conversion_ejecutor.py")


def _pesos_seed_vc() -> dict:
    return _pesos_motor("seed-vc", carpetas=("bigvgan", "whisper"))


def _pesos_motor(ident: str, carpetas=(), papeles=None) -> dict:
    """Las rutas de los pesos de la lista cerrada de un motor en la caché de HF de la biblioteca, con su sha256 comprobado
    otra vez (defensa en profundidad tras la verificación de `plan ejecutar`). Los papeles de `carpetas` (y los de más
    de un archivo) se dan por su instantánea; los demás, por su archivo. Con `papeles`, solo esos."""
    res = {}
    for bloque in motores.registro()[ident].get("pesos") or []:
        if papeles is not None and bloque.get("papel") not in papeles:
            continue
        snap = bibliotecas.snapshot(bloque["repo"], bloque["commit"])
        for a in bloque["archivos"]:
            ruta = os.path.join(snap, *a["ruta"].split("/"))
            if not os.path.isfile(ruta) or not rutas.dentro_nvme(os.path.realpath(ruta)):
                raise RuntimeError(f"falta {bloque['repo']}/{a['ruta']}: descárgalo con para_motor {ident}")
            sha = str(a.get("sha256") or "")
            # Archivos declarados solo por git_oid (config JSON, sin LFS): su integridad la fija su
            # hash de blob git, que se verifica contra el archivo en caché (`git hash-object`),
            # para cualquier motor que use este mecanismo.
            oid = str(a.get("git_oid") or "")
            if not sha and not oid:
                raise RuntimeError(f"{bloque['repo']}/{a['ruta']}: el peso no declara sha256 en la lista cerrada")
            if sha and _sha_cacheado(ruta) != sha:
                raise RuntimeError(f"{bloque['repo']}/{a['ruta']}: el sha256 no es el de la lista cerrada")
            if oid and not sha and _git_oid_archivo(ruta) != oid:
                raise RuntimeError(f"{bloque['repo']}/{a['ruta']}: el contenido no es el del commit en la lista cerrada")
        papel = bloque.get("papel")
        res[papel] = snap if (papel in carpetas or ident != "seed-vc") else os.path.join(snap, bloque["archivos"][0]["ruta"])
    return res


# De mejor a peor en la comparación de dictado en español; el gemelo en Rust es `memoria_generar::stt_disponible`.


def _seed_vc(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    """Conversión de voz con Seed-VC. Antes, la fuente se transcribe con el STT instalado y se aplican las exclusiones
    fijas (como en la clonación: la referencia es la voz de una persona real, así que nada sexual); sin STT no se
    convierte (falla cerrado)."""
    bloqueo = motores.bloqueo_vigente("seed-vc")
    if bloqueo and not motores.activa_autorizada("seed-vc"):
        # Sin la decisión de la persona, un Seed-VC ya instalado no se ejecuta. `motores.binario` no entrega su
        # binario, pero el mensaje tiene que decir por qué (CVE), no «no está instalado».
        raise MotorBloqueado("Seed-VC está suspendido por seguridad"
                             f" ({(bloqueo or {}).get('issue', 'CVE')}): {(bloqueo or {}).get('motivo', '')}".rstrip(": "))
    binario = motores.binario("seed-vc")
    if not binario or not os.path.isfile(binario):
        raise RuntimeError("Seed-VC no está instalado")
    stt = _stt_disponible()
    if not stt:
        raise ContenidoExcluido("para convertir hace falta un modelo de STT instalado (Cohere Transcribe, Qwen3-ASR, Voxtral o Whisper): sin él no se "
                                "pueden comprobar las exclusiones fijas")
    pesos = _pesos_seed_vc()
    nombres = _copiar_entradas(receta, trabajo.jid)
    entradas = {rol: os.path.join(rutas.GENERACIONES, "entradas", n) for rol, n in nombres.items()}
    try:
        # 1) Comprobación: la transcripción de la fuente, en una subcarpeta 0700 que se borra al terminar.
        comprobacion = os.path.join(carpeta, ".comprobacion")
        os.makedirs(comprobacion, mode=0o700, exist_ok=True)
        rec_stt = {**receta, "modo": "stt", "modelo": {**stt, "familia": stt["familia"]}, "parametros": {},
                   "entradas": [e for e in receta["entradas"] if e["rol"] == "audio"]}
        trabajo.publicar(fase="generando", paso="comprobando el contenido de la fuente")
        texto = ""
        try:
            _mlx_audio(trabajo, rec_stt, {"referencia_min_s": 3}, comprobacion, entradas_ya={"audio": entradas["audio"]})
            ruta_txt = os.path.join(comprobacion, "transcripcion.txt")
            texto = open(ruta_txt, encoding="utf-8").read() if os.path.isfile(ruta_txt) else ""
        finally:
            shutil.rmtree(comprobacion, ignore_errors=True)
        # Los reconocedores ponen «[Music]», «(applause)» o «♪» donde no hay habla: eso no es haberla entendido.
        if not any(c.isalpha() for c in re.sub(r"\[[^\]]*\]|\([^)]*\)|<[^>]*>", "", texto)):
            raise ContenidoExcluido("no se entiende lo que dice la fuente: sin transcribirla no se pueden comprobar las exclusiones fijas")
        if comprobar_contenido([texto], []) or es_sexual(_normal(texto)):
            raise ContenidoExcluido("la conversión reproduce la voz de una persona real: la fuente no puede tener "
                                    "contenido sexual ni de menores")
        # 2) Conversión.
        p = receta["parametros"]
        ej = {"codigo": os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(binario))), "seed-vc"),
              "pesos": pesos, "fuente": entradas["audio"], "referencia": entradas["referencia"], "salida": carpeta,
              "pasos": p.get("pasos"), "ajuste_longitud": p.get("ajuste_longitud"), "cfg": p.get("cfg"),
              "media_precision": False}
        env = entorno_generacion(os.path.join(rutas.GENERACIONES, ".seed-vc"), TORCH_FORCE_WEIGHTS_ONLY_LOAD="1",
                                 HF_HUB_OFFLINE="1", PYTORCH_ENABLE_MPS_FALLBACK="1",
                                 # runtime dedicado: HOME y todas sus cachés en la biblioteca
                                 **motores.entorno_aislado(os.path.join(rutas.GENERACIONES, ".seed-vc", "aislado")))
        trabajo.metricas_motor = None
        return _lanzar_ejecutor(trabajo, binario, EJECUTOR_CONVERSION, ej, env, carpeta, receta, "convirtiendo la voz")
    finally:
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)


EJECUTOR_3D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "idol_ejecutor.py")


def _idol(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    """Imagen → Gaussian Splat con IDOL, por su ejecutor fijo en su entorno (runtime dedicado en la biblioteca, con HOME
    y cachés aislados), sin red y con los pesos de su lista cerrada."""
    binario = motores.binario("idol-sdk")
    if not binario or not os.path.isfile(binario):
        raise RuntimeError("IDOL no está instalado")
    pesos = _pesos_motor("idol-sdk")
    nombres = _copiar_entradas(receta, trabajo.jid)
    try:
        p = receta["parametros"]
        ej = {"codigo": os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(binario))), "idol-sdk"),
              "pesos": pesos, "imagen": os.path.join(rutas.GENERACIONES, "entradas", nombres["imagen"]), "salida": carpeta,
              "modo": p.get("modo_entrada"), "pasos": p.get("pasos"), "gaussianos": p.get("gaussianos"),
              "cfg": p.get("cfg"), "seed": p.get("seed")}
        env = entorno_generacion(os.path.join(rutas.GENERACIONES, ".idol"), HF_HUB_OFFLINE="1",
                                 PYTORCH_ENABLE_MPS_FALLBACK="1", ATTN_BACKEND="sdpa",
                                 **motores.entorno_aislado(os.path.join(rutas.GENERACIONES, ".idol", "aislado")))
        trabajo.publicar(fase="generando", paso="cargando IDOL")
        salidas = _lanzar_ejecutor(trabajo, binario, EJECUTOR_3D, ej, env, carpeta, receta, "generando los gaussianos")
        previa = next((s for s in salidas if s["mime"] == "image/png"), None)
        if previa:
            trabajo.publicar(vista_previa={**previa, "paso": None})
        return salidas
    finally:
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)


EJECUTOR_TRELLIS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "trellis_ejecutor.py")


def _trellis(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    """imagen → GLB texturizado con TRELLIS.2-4B sobre TRELLIS-Silicon (MPS/Metal), en su runtime
    dedicado, sin red y con los pesos de la lista cerrada del registro en la caché HF gestionada de Brida."""
    binario = motores.binario("trellis-silicon")
    if not binario or not os.path.isfile(binario):
        raise RuntimeError("TRELLIS-Silicon no está instalado")
    _pesos_motor("trellis-silicon")   # lista cerrada con sha256; si falta un peso, el error dice qué descargar
    nombres = _copiar_entradas(receta, trabajo.jid)
    p = receta["parametros"]
    ej = {"imagen": os.path.join(rutas.GENERACIONES, "entradas", nombres["imagen"]), "salida": carpeta,
          "pipeline": p.get("pipeline"), "pasos": p.get("pasos"), "semilla": p.get("seed")}
    env = entorno_generacion(os.path.join(rutas.GENERACIONES, ".trellis"),
                             **motores.entorno_aislado(os.path.join(rutas.GENERACIONES, ".trellis", "aislado")))
    # Los pesos viven en la caché HF compartida del gestor; el HOME y sus cachés siguen aislados.
    cache = bibliotecas.cache_unica(
        os.path.join(rutas.GENERACIONES, ".trellis", "bibliotecas"),
        [(b["repo"], b["commit"]) for b in motores.registro()["trellis-silicon"].get("pesos") or []])
    env.update({"HF_HUB_OFFLINE": "1", "PYTORCH_ENABLE_MPS_FALLBACK": "1",
                "HF_HOME": os.path.dirname(cache), "HF_HUB_CACHE": cache})
    trabajo.publicar(fase="generando", paso="cargando TRELLIS.2")
    salidas = _lanzar_ejecutor(trabajo, binario, EJECUTOR_TRELLIS, ej, env, carpeta, receta, "generando la malla")
    return salidas


EJECUTOR_PARAKEET = os.path.join(os.path.dirname(os.path.abspath(__file__)), "parakeet_ejecutor.py")


def _duracion_audio(ruta: str) -> float | None:
    """Duración en segundos: WAV con la biblioteca estándar; el resto con ffprobe (ffmpeg es requisito del motor)."""
    import wave

    try:
        with wave.open(ruta, "rb") as w:
            return w.getnframes() / float(w.getframerate() or 1)
    except (OSError, EOFError, wave.Error):
        pass
    from . import base
    ffprobe = base.ejecutable("ffprobe")
    if not ffprobe:
        return None
    try:
        r = subprocess.run([ffprobe, "-v", "error", "-show_entries", "format=duration",
                            "-of", "default=nw=1:nk=1", ruta], capture_output=True, text=True, timeout=30)
        return float(r.stdout.strip())
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def _plazo_audio(ruta: str) -> float:
    """Plazo de una transcripción: 2 min de margen + 4 s por segundo de audio, entre 2 y 30 min."""
    duracion = _duracion_audio(ruta)
    if duracion is None:
        return 900.0
    return min(1800.0, max(120.0, 120.0 + 4.0 * duracion))


def _requiere_motor(ident: str) -> None:
    """Deja listas las herramientas que declara `origen.requiere` (p. ej. ffmpeg) antes de lanzar."""
    origen = (motores.registro().get(ident) or {}).get("origen") or {}
    requeridas = origen.get("requiere")
    if not isinstance(requeridas, list):
        return
    for dependencia in requeridas:
        from . import base_instalacion
        base_instalacion.asegurar(dependencia)


def _parakeet(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    """Transcripción con parakeet-mlx. Corre con el Python de su entorno en modo aislado (`-I`), carga el modelo desde su
    instantánea local de la caché de Brida (sin red y con `PARAKEET_CACHE_DIR` dentro de la raíz de datos), y aplica
    un plazo derivado de la duración del audio. El audio y el texto van por archivos, nunca por argv; las salidas
    quedan en la carpeta del trabajo con 0600."""
    binario = motores.binario("parakeet-mlx")
    python = os.path.join(os.path.dirname(binario or ""), "python")
    if not binario or not os.path.isfile(python):
        raise RuntimeError("parakeet-mlx no está instalado")
    _requiere_motor("parakeet-mlx")
    repo = receta["modelo"]["id"][3:].split("@", 1)[0]
    revision = str(receta["modelo"]["revision"] or "")
    if not REPO_HF.fullmatch(repo) or not REVISION.fullmatch(revision):
        raise RuntimeError("modelo de Parakeet no válido")
    snap = bibliotecas.snapshot(repo, revision)
    if not os.path.isdir(snap) or not rutas.dentro_nvme(snap):
        raise RuntimeError(f"la instantánea del modelo no está en la caché de HF {nombre_visible('de')}")
    nombres = _copiar_entradas(receta, trabajo.jid)
    entradas = {rol: os.path.join(rutas.GENERACIONES, "entradas", n) for rol, n in nombres.items()}
    try:
        audio = entradas.get("audio")
        if not audio:
            raise RuntimeError("falta el audio que transcribir")
        ej = {"modelo": repo, "modelo_ruta": snap, "audio": audio, "salida": carpeta,
              "cache_dir": bibliotecas.hub_que_contiene(snap)}
        env = entorno_generacion(
            os.path.join(rutas.GENERACIONES, ".parakeet"),
            binario=python,
            HF_HUB_OFFLINE="1",
            PARAKEET_CACHE_DIR=ej["cache_dir"],
        )
        trabajo.publicar(fase="generando", paso="cargando el modelo de Parakeet")
        return _lanzar_ejecutor(
            trabajo,
            python,
            EJECUTOR_PARAKEET,
            ej,
            env,
            carpeta,
            receta,
            "transcribiendo",
            plazo_s=_plazo_audio(audio),
        )
    finally:
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)


EJECUTOR_MAGENTA_RT = os.path.join(AQUI, "magenta_rt_ejecutor.py")


def _magenta_rt_raiz(snap: str) -> str:
    """Enlaza los pesos verificados de la instantánea a la raíz que magenta-rt espera: su MAGENTA_HOME apunta a
    <raíz de datos>/magenta-rt y dentro vive magenta-rt-v3/{resources,models} enlazado a la instantánea. Enlaces, no
    copias (sin duplicar pesos), y nada se escribe en ~/Documents/Magenta, el destino por defecto del paquete."""
    base = os.path.join(rutas.NVME, "magenta-rt")
    home = os.path.join(base, "magenta-rt-v3")
    os.makedirs(home, mode=0o700, exist_ok=True)
    for sub in ("resources", "models"):
        origen = os.path.join(snap, sub)
        if not os.path.isdir(origen):
            raise RuntimeError(f"faltan los pesos «{sub}» de Magenta RealTime: descárgalos con para_motor magenta-rt")
        destino = os.path.join(home, sub)
        if os.path.islink(destino):
            os.unlink(destino)
        elif os.path.exists(destino):
            raise RuntimeError(f"{destino} existe y no es un enlace de los pesos de Magenta RealTime")
        bibliotecas.enlazar(origen, destino)
    return base


def _plazo_acompanamiento(ruta_audio: str) -> float:
    """Plazo del acompañamiento: margen de carga + varios anchos de la pista (un Mac sin tiempo real genera más lento
    que la reproducción). Es una red de seguridad, no una medida."""
    duracion = _duracion_audio(ruta_audio)
    if duracion is None:
        return 3600.0
    return min(10800.0, max(1800.0, 600.0 + 8.0 * duracion))


def _magenta_rt(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    """Acompañamiento audio-audio con Magenta RealTime 3. Los pesos verificados de la lista cerrada se
    enlazan al MAGENTA_HOME de la raíz de datos (el paquete usa ~/Documents/Magenta por defecto y se redirige), y el
    ejecutor fijo corre con el Python del entorno en modo aislado; HF_HUB_OFFLINE y MAGENTA_HOME dirigen las cargas a rutas locales."""
    binario = motores.binario("magenta-rt")
    python = os.path.join(os.path.dirname(binario or ""), "python")
    if not binario or not os.path.isfile(python):
        raise RuntimeError("Magenta RealTime no está instalado")
    snap = _pesos_motor("magenta-rt")["magenta_rt_a2a"]
    nombres = _copiar_entradas(receta, trabajo.jid)
    entradas = {rol: os.path.join(rutas.GENERACIONES, "entradas", n) for rol, n in nombres.items()}
    audio = entradas.get("audio")
    if not audio:
        raise RuntimeError("falta la pista de entrada que acompañar")
    try:
        p = receta["parametros"]
        base = _magenta_rt_raiz(snap)
        ej = {"audio": audio, "salida": carpeta, "estilo": receta.get("prompt") or "", "papel": p.get("papel"),
              "temperatura": p.get("temperatura"), "top_k": p.get("top_k"), "cfg_estilo": p.get("cfg_estilo"),
              "cfg_audio": p.get("cfg_audio"), "cfg_papel": p.get("cfg_papel")}
        env = entorno_generacion(os.path.join(rutas.GENERACIONES, ".magenta-rt"), binario=python,
                                 HF_HUB_OFFLINE="1", MAGENTA_HOME=base)
        paso = idioma.texto("acompanamiento_generando")
        trabajo.publicar(fase="generando", paso=paso)
        salidas = _lanzar_ejecutor(trabajo, python, EJECUTOR_MAGENTA_RT, ej, env, carpeta, receta, paso, plazo_s=_plazo_acompanamiento(audio))
        _anotar_tiempo_real(trabajo.metricas_motor)
        return salidas
    finally:
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)
