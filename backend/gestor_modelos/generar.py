"""`generar` «generar»: imagen de texto a imagen para el Estudio de generación.

- `iniciar(datos)` valida (unión por `tipo`; nada de grafos libres, argv ni rutas), congela la receta (plantilla y
  versión con su sha256, hashes de los recursos y parámetros), registra un trabajo `generar` en el registro común y
  lanza su proceso. Devuelve el `job_id` en el acto.
- El proceso espera su turno (cola de uno por motor) y memoria libre, sin desplazar ni apagar a nadie: si en 10 min no
  la hay, termina `completado` con `aplazado.motivo` (no hay estados finales nuevos).
- ComfyUI: un servidor propio en 127.0.0.1 y un puerto alto al azar, solo mientras dura el trabajo, con `--offline`,
  sin nodos de pago ni personalizados salvo la guardia del gestor (Host de loopback y secreto por ejecución), sin
  metadatos en los PNG y con la base de datos en memoria. Al terminar borra su historial y libera la memoria.
- MFLUX: su CLI con argumentos fijos y el prompt en un archivo privado (`--prompt-file`), nunca en argv.
- Salida en <biblioteca>/generaciones/imagen/<fecha>/<job_id>/ con `receta.json` (0600). El prompt solo vive ahí: el
  registro de trabajos (~/.local/state) y los registros de los motores no lo guardan.
- Contenido para adultos activado por omisión, con dos exclusiones fijas: nada marcado como menor y nada sexual con
  menores (ni con un recurso de persona real, `poi`).
"""
from __future__ import annotations

import contextlib
import json
import os
import time

from . import bibliotecas, idioma, motores, procesos, rutas, util
from .generar_reglas import (  # noqa: F401
    VERSION_CONTRATO, TIPO, AQUI, DIR_PLANTILLAS, GUARDIA, CLIENTE, ESPERA_MAX_S, ARRANQUE_MAX_S, MAX_PROMPT,
    EXTENSIONES, CAMPOS, ACELERACIONES_MFLUX, EFIMERAS, VIDA_EFIMERA_S, MAX_TRANSCRIPCION,
    MAX_ARCHIVO_TRANSCRIPCION, CONSENTIMIENTOS, TEXTOS, TIPOS_ETAPA, MOTORES, SIN_PESOS, ESTADOS_TERMINALES, SHA256,
    REVISION, ID_PLANTILLA, ID_JOB, REPO_HF, CARPETAS_MODELO, MAX_INSTRUCCIONES, MAX_ENTRADA_BYTES,
    ROLES_ENTRADA, MAX_AUDIO_BYTES, ErrorEntrada, FaltaComponente, MotorBloqueado, Cancelado, _MENORES, _SEXUAL,
    _MENORES_CJK, _SEXUAL_CJK, es_sexual, patrones_menores, patrones_sexuales, _normal, _RE_CIVITAI_EN_HF,
    _primer_salto, comprobar_contenido, plantillas, plantilla_guardada, nodos_de, nodos_comfyui, _opciones,
    problemas_de_plantillas, _parametros,
)
from .generar_familias import (  # noqa: F401
    _RE_H3, _RE_H3_IMAGEN, _RE_QWEN21, _RE_QWEN, _RE_ZIMAGE, _RE_KREA2, _RE_FLUX3, _RE_MING, _RE_IDEOGRAM46,
    _RE_WAN22_14B, _familia_wan14b, _NOMBRES_DE_ARCHIVO_GENERICOS, _RE_TENSOR_BLOQUES, _RE_TENSOR_VAE,
    _RE_TENSOR_LORA, _cabecera_safetensors, _familia_por_cabecera, _es_peso_de_difusion, _nombre_visible,
    fps_de_plantilla, _cuantizacion_recurso, _candidatos_modelo_bajo, _candidatos_codificador_h3, _RE_WAN22_5B,
    _RE_YUE2, _RE_ACE15, _RE_IDOL, _familia, _git_oid_archivo, _sha_cacheado, _numero_sidecar, _palabras_trigger,
    _metadatos_lora, _origen_recurso, base_de_mflux,
)
from .generar_turno import (  # noqa: F401
    _Trabajo, _cerrojo_motor, SERVICIO_TURNO_ESPERA_S, cerrojo_de_servicio, soltar_cerrojo_servicio,
    motor_ocupado, en_uso, FAMILIAS_MEMORIA, SIN_MEDIR_COMFYUI, _familia_memoria, _geometria_de_la_receta,
    _bytes_en_mps, necesidad_bytes, memoria_suficiente, memoria_para_hablar, _espera_cola, _turno,
)
from .generar_recursos import (  # noqa: F401
    CARPETAS_CACHE_VIDEO, _base_modelo, _es_repo_por_componentes, _revisiones_de_cache, _no_responde,
    _recursos_cache_video, _enlazar_cache, recursos, en_disco, repo_de_recurso, _recursos_flux, familia_audio,
    PHONON_VOCES_45, PHONON_IDIOMAS_MULTILINGUE, _idiomas_phonon, _voces_phonon, recursos_audio, KOKORO_IDIOMAS,
    _RE_ID_HF, _RE_SNAP_HF, _licencia_readme, procedencia, _requisitos_de_plantilla, _enriquecer,
    completar_procedencia_hf, _modelo_sirve_para, _comparativa_stt, recursos_contrato, ACEMUSIC_REPO,
    ACEMUSIC_FAMILIA, RAM_STREAMED_GIB, RAM_POR_ETAPAS_GIB, recomendacion_musica, _ram_total_gib,
    _recursos_ace_music, FAMILIAS_STT, _stt_disponible, _maquina, _anotar_tiempo_real, tiempo_real_medido,
)
from .generar_validacion import (  # noqa: F401
    _texto, _FIRMAS, _tipo_imagen, _tipo_audio, _entradas, _loras, candidatos_de_pieza, _componentes,
    _megapixeles_de_entrada, validar,
)
from .generar_procesos import (  # noqa: F401
    _sha_archivo, _CHUNKS_TEXTO, sin_metadatos_png, _limpiar_imagenes, _mime, _dentro, _puerto_alto, _peticion,
    _apagar, entorno_generacion, entorno_mlx_audio, _redactar, _cola_redactada, _copiar_entradas,
    _primer_fotograma, _lanzar_ejecutor, dimensiones_png, FPS_H3, metricas_video, duracion_flac, metricas_voz,
    metricas_imagen,
)
from .generar_trabajos import (  # noqa: F401
    _publica, _salida, _error, iniciar, _grupo_para, _lanzar, estado, _transcripcion, _huella_efimera,
    _confirmar_efimera, _efimera, guardar, descartar, _descartar, purgar_efimeras, cancelar,
)
from .generar_motores_imagen import (  # noqa: F401
    _relativo, _con_loras, _cadena_loras, grafo_comfyui, FAMILIAS_LM_EN_GPU, opciones_comfyui,
    _verificar_duenio_comfyui, _otras_carpetas_comfyui, _comfyui, _mflux,
)
from .generar_motores_audio import (  # noqa: F401
    EJECUTOR_VOZ, _mlx_audio, ARRANQUE_SERVICIO_MAX_S, _ServicioACEMusic, _acemusic, _arranque_fallido,
    _plazo_maximo_cancion, _seguir_cancion,
)
from .generar_ejecutores import (  # noqa: F401
    ContenidoExcluido, EJECUTOR_CONVERSION, _pesos_seed_vc, _pesos_motor, _seed_vc, EJECUTOR_3D, _idol,
    EJECUTOR_TRELLIS, _trellis, EJECUTOR_PARAKEET, _duracion_audio, _plazo_audio, _requiere_motor, _parakeet,
    EJECUTOR_MAGENTA_RT, _magenta_rt_raiz, _plazo_acompanamiento, _magenta_rt,
)


from .generar_construccion import ejecutar as _piezas   # noqa: E402

ADAPTADORES = {"comfyui": _comfyui, "mflux": _mflux, "mlx-audio": _mlx_audio, "parakeet-mlx": _parakeet, "seed-vc": _seed_vc, "idol-sdk": _idol, "trellis-silicon": _trellis, "acemusic": _acemusic, "magenta-rt": _magenta_rt, "sculta": _piezas}


VEREDICTO_S = 3600   # lo que vale la última comprobación para no repetirla en cada intento


def _archivo_ilegible(receta: dict, causa: str) -> str | None:
    """Lo que se le dice a la persona si el motor no pudo leer un archivo de pesos; `None` si el fallo fue otro. Aún no se
    sabe si está dañado: se comprueba (`reparacion_pesos`), salvo que se acabe de hacer."""
    from . import autopiloto, idioma, reparacion_pesos
    idents = [m["id"] for m in (receta.get("modelo"), *(receta.get("componentes") or {}).values()) if m and m.get("id")]
    if not idents or not reparacion_pesos.archivo_ilegible(causa):
        return None
    with contextlib.suppress(OSError, ValueError, rutas.VolumenCaido):   # el trabajo ya ha fallado: tiene que poder decirlo
        fichas = autopiloto.catalogo_pesos()
        modelos = {i: os.path.expanduser(str((fichas.get(i) or {}).get("ruta") or "")) for i in idents}
        # Lo que está en un disco que falta no sale en `fichas`: puede ser el de cualquier biblioteca.
        sitios = [*filter(None, modelos.values()), *([] if all(modelos.values()) else [b.imagen for b in bibliotecas.todas()])]
        if caido := next(filter(None, map(rutas.volumen_caido, sitios)), None):
            return caido
        if not all(map(os.path.exists, modelos.values())):
            return None   # Brida no sabe dónde está alguno: no puede comprobarlo
        nombre = str((fichas.get(idents[0]) or {}).get("nombre") or idents[0])
        if visto := reparacion_pesos.veredicto(modelos, desde=time.time() - VEREDICTO_S):
            return idioma.texto(visto, modelo=nombre)
        autopiloto.pedir_comprobacion(nombre, modelos)
        return idioma.texto("generar_archivo_ilegible", modelo=nombre)
    return None


def _y_lo_que_vuelve(trabajo: _Trabajo, mensaje: str) -> str:
    """El mensaje y, si se apagó algún modelo para esta creación, que se está encendiendo otra vez."""
    if not trabajo.apagados:
        return mensaje
    return " ".join([mensaje.rstrip(". ") + ".", *(idioma.texto("generar_vuelve", nombre=m["nombre"]) for m in trabajo.apagados)])


def _equipo() -> dict:
    """El chip y los núcleos de GPU con los que se ha creado; vacío si el perfil no se puede leer."""
    from . import hardware
    try:
        perfil = hardware.perfil()
    except Exception:   # noqa: BLE001
        return {}
    return {"chip": perfil.get("chip"), "nucleos_gpu": perfil.get("gpu_nucleos")}


def ejecutar(jid: str, *, trabajos_mod=None, adaptadores=None, turno=None) -> dict:
    """Cuerpo del proceso del trabajo."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    trabajo = _Trabajo(tm, jid)
    carpeta = trabajo.meta.get("carpeta") or ""
    inicio, inicio_mono = time.time(), time.monotonic()
    from . import medidas as _medidas
    termico_inicio = _medidas.estado_termico()   # Condición térmica de la medida
    receta: dict = {}
    creada = False
    try:
        with open(os.path.join(carpeta, "receta.json"), encoding="utf-8") as archivo_receta:
            receta = json.load(archivo_receta)
        plantilla = plantilla_guardada(receta["plantilla"]["id"], receta["plantilla"]["version"])
        if plantilla is None or plantilla["sha256"] != receta["plantilla"]["sha256"]:
            raise RuntimeError("la plantilla cambió desde que se congeló la receta")
        with (turno or _turno)(trabajo, receta["motor_id"], necesidad_bytes(receta)) as sitio:
            if sitio is None:
                motivo = f"sin memoria o motor libre en {ESPERA_MAX_S // 60} min"
                trabajo.publicar(fase="completado", paso="aplazado", aplazado={
                    "motivo": _y_lo_que_vuelve(trabajo, motivo) if trabajo.apagados else f"{motivo}; no se desplazó a nadie"})
                tm.actualizar(jid, estado="completado", meta=dict(trabajo.meta))
                return {"job_id": jid, "estado": "completado"}
            salidas = (adaptadores or ADAPTADORES)[receta["motor_id"]](trabajo, receta, plantilla, carpeta)
        creada = True
        # Ninguna imagen de la carpeta (salidas y vistas previas) lleva metadatos; el sha256 es el del archivo final.
        _limpiar_imagenes(carpeta)
        for s in salidas:
            if os.path.isfile(s["ruta"]):
                s.update(bytes=os.path.getsize(s["ruta"]), sha256=_sha_archivo(s["ruta"]))
        metricas = (metricas_voz(trabajo.marcas, inicio_mono, receta, salidas, getattr(trabajo, "metricas_motor", None))
                    if receta["tipo"] in ("audio_voz", "musica", "audio", "sfx", "3d") else
                    metricas_video(trabajo.marcas, inicio_mono, receta, salidas) if receta["tipo"] == "video" else
                    metricas_imagen(trabajo.marcas, inicio_mono, receta, len(salidas),
                                    dimensiones_png(salidas[-1]["ruta"]) if salidas else None))
        metricas.update(_equipo())   # la carpeta puede acabar en otro Mac: el tiempo solo vale para el que lo midió
        metricas["estado_termico"] = {"inicio": termico_inicio, "fin": _medidas.estado_termico()}
        receta.update(salidas=salidas, duracion_s=round(time.time() - inicio, 1), metricas=metricas,
                      motor_version=motores.version_instalada(receta["motor_id"]), terminada=time.strftime("%F %T"))
        with util.abrir_privado(os.path.join(carpeta, "receta.json"), "w") as f:
            json.dump(receta, f, ensure_ascii=False, indent=1)
        ultima = salidas[0] if receta["tipo"] in ("audio_voz", "musica", "audio", "sfx", "3d") else salidas[-1]   # audio, texto o .ply
        trabajo.publicar(fase="completado", paso="completado", salidas=salidas, metricas=metricas,
                         vista_previa=trabajo.meta.get("vista_previa") or {"ruta": ultima["ruta"], "mime": ultima["mime"],
                                                                         "bytes": ultima["bytes"], "paso": None})
        tm.actualizar(jid, estado="completado", meta=dict(trabajo.meta))
        return {"job_id": jid, "estado": "completado"}
    except Cancelado:
        trabajo.publicar(fase="cancelado", paso="cancelado",
                         error={"codigo": "cancelado", "mensaje": _y_lo_que_vuelve(trabajo, "cancelado; lo parcial se queda en su carpeta")})
        tm.actualizar(jid, estado="cancelado", meta=dict(trabajo.meta))
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:   # noqa: BLE001
        mensaje = _archivo_ilegible(receta, str(e)) or (str(e)[:400] if isinstance(e, RuntimeError) else f"{type(e).__name__}")
        codigo = ("contenido" if isinstance(e, ContenidoExcluido)
                  else "bloqueo" if isinstance(e, MotorBloqueado) else "ejecucion")
        trabajo.publicar(fase="fallido", paso="fallido", error={"codigo": codigo, "mensaje": mensaje if creada else _y_lo_que_vuelve(trabajo, mensaje)})
        tm.actualizar(jid, estado="fallido", meta=dict(trabajo.meta))
        return {"job_id": jid, "estado": "fallido"}
    finally:
        if trabajo.apagados and not creada:   # con el resultado ya dicho: volver a encenderlos puede tardar minutos
            from . import carga
            carga.volver_a_encender(None, trabajo.apagados)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Proceso de un trabajo de generación")
    a.add_argument("--job", required=True)
    print(json.dumps(ejecutar(a.parse_args().job), ensure_ascii=False))
