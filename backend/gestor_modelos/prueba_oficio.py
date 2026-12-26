"""Un motor se da por bueno cuando hace su trabajo, no cuando importa.

Tras la prueba de humo (`humo_motores`), lo más corto de su oficio: con un modelo suyo en el disco, una palabra, una imagen
mínima o un segundo de sonido; sin modelo, lee un tokenizador y una configuración de muestra. Lo que pasa queda apuntado junto
al entorno (`oficio.json`): sus versiones de dependencias son el conjunto probado del que parte la instalación siguiente."""
from __future__ import annotations

import contextlib
import json
import os
import shutil
import subprocess
import tempfile
import time

from . import causas_ajenas, idioma, motores, procesos, rutas, util
from .motores_entorno import OFICIO

EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "oficio_ejecutor.py")
MUESTRAS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "muestras")
PLAZO_CARGA_S, PLAZO_MODELO_S = 300, 900
# Los que hacen su trabajo con una petición de texto. IDOL y TRELLIS llevan todas sus dependencias fijadas por el registro.
GENERAN = ("comfyui", "mflux", "mlx-audio", "acemusic")
MINIMOS = ("ancho", "alto", "pasos", "pasos_alto", "fotogramas", "duracion", "lote")
INTENTOS = 8


class NoAhora(RuntimeError):
    """No se puede comprobar en este momento, y no es culpa del motor."""


def completar(ident: str, binario: str, raiz: str, detalle: str) -> tuple[str, str]:
    """(estado, detalle) de un motor que ya pasó su prueba de humo."""
    python = os.path.join(raiz, ".venv", "bin", "python")
    if not os.path.isfile(python):
        return "ok", detalle
    try:
        nivel, hecho = "carga", _ejecutar(python, _conf_carga(ident, raiz), PLAZO_CARGA_S)
    except (RuntimeError, subprocess.SubprocessError) as error:
        return causas_ajenas.resultado(idioma.texto("oficio_no_carga", causa=str(error)[:300]), error=error)
    try:
        trabajo = con_modelo(ident)
    except Exception:  # noqa: BLE001 — un disco caído o una ficha rara no dicen nada del motor
        trabajo = None
    try:
        if trabajo:
            nivel, hecho = "modelo", _trabajar(ident, binario, trabajo)
    except NoAhora as motivo:
        if _otra_en_uso(ident, binario):   # la nueva espera a poder probarse de verdad
            return "aplazada", str(motivo)
    except Exception as error:  # noqa: BLE001 — lo que falle al trabajar es el resultado de la prueba
        return _fallo(ident, binario, trabajo, error)
    if os.path.isfile(os.path.join(raiz, "requisitos.lock")):
        util.guardar_json(os.path.join(raiz, OFICIO), {
            "nivel": nivel, "hecho": hecho, "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())})
    return "ok", f"{detalle}; {hecho}"


def por_comprobar(ident: str) -> bool:
    """Un motor de Python instalado del que nadie sabe si hace su trabajo."""
    if (motores.registro().get(ident) or {}).get("gestion") != "registro" or not motores.version_instalada(ident):
        return False
    activa = os.path.join(motores.carpeta(ident), "actual")
    return os.path.isfile(os.path.join(activa, "requisitos.lock")) and not os.path.isfile(os.path.join(activa, OFICIO))


def actualizar(ident: str, probar, info: dict, **opciones) -> dict:
    """`motores.instalar`, intentando además poner al día sus dependencias si hay un modelo con el que probarlo. Si con ellas no
    hace su trabajo, se queda con las que ya funcionaban."""
    if _hay_modelo(ident):
        try:
            return motores.instalar(ident, probar, {**info, "mover_conjunto": True}, **{**opciones, "marcar_mala": False})
        except motores.Aplazada:
            raise
        except motores.SinMotor:
            pass
    return motores.instalar(ident, probar, info, **opciones)


def volver_a_la_anterior(ident: str) -> str | None:
    """Pone en uso la versión anterior si hace su trabajo, y dice cuál es. Si tampoco, o no hay, todo queda como estaba."""
    from . import humo_motores
    base, m = motores.carpeta(ident), motores.registro().get(ident) or {}
    enlace = os.path.join(base, "anterior")
    version = os.readlink(enlace) if os.path.islink(enlace) else None
    if not version or version == motores.version_instalada(ident) or motores.veto_vigente(ident, version):
        return None
    ruta = motores.binario_instalado(ident, m, os.path.join(base, version))
    if not os.path.isfile(ruta) or humo_motores.probar(ident, ruta)[0] != "ok":
        return None
    motores._activar(ident, version)
    return version


def _hay_modelo(ident: str) -> bool:
    if (motores.registro().get(ident) or {}).get("tipo") == "chat":   # lo prueba `paridad_motores`
        import motores_prueba
        return bool(motores.binario(ident) and motores_prueba.modelos_con_motor(ident))
    try:
        return con_modelo(ident) is not None
    except Exception:  # noqa: BLE001 — sin poder mirarlo, se instala lo que ya funcionaba
        return False


# ── Con un modelo de verdad ──────────────────────────────────────────────────────────────────────────────────────────────


def con_modelo(ident: str) -> dict | None:
    """El trabajo más ligero que se le puede pedir con lo que hay en el disco; `None` si no hay modelo o no cabe en este Mac."""
    trabajo = _de_haru() if ident == "haru-mlx" else _de_vision() if ident == "mlx-vlm" \
        else _de_generar(ident) if ident in GENERAN else None
    return trabajo if trabajo and trabajo["bytes"] < procesos.ram_total_gib() * 1024 ** 3 * 0.75 else None


def _de_haru() -> dict | None:
    from . import generar, haru_servicio, pesos_presentes
    if not all(pesos_presentes.del_bloque(b) for b in motores.registro()["haru-mlx"].get("pesos") or [{}]):
        return None
    carpeta = generar._pesos_motor("haru-mlx")["haru"]
    return {"hacer": "haru", "modelo": carpeta, "sistema": "Habla en español.", "bytes": haru_servicio.memoria_bytes(carpeta)}


def _de_vision() -> dict | None:
    from . import vlm_servicio
    for ident, ficha in sorted(vlm_servicio.MODELOS.items(), key=lambda par: par[1]["pico_gib"]):
        if carpeta := vlm_servicio._snapshot(ident):
            return {"hacer": "vision", "modelo": carpeta, "bytes": int(ficha["pico_gib"] * 1024 ** 3)}
    return None


def _de_generar(ident: str) -> dict | None:
    """La receta mínima con el modelo más pequeño que valga para alguna plantilla de ese motor."""
    from . import generar
    recursos = [r for r in generar.recursos() if r["motor"] == ident]
    pares = sorted(((r, p) for p in generar.plantillas().values() if p["motor"] == ident and not p.get("entradas_requeridas")
                    for r in recursos if r.get("familia") in p["familias"]
                    and r["carpeta"] == (p.get("carpeta_modelo") or r["carpeta"])), key=lambda par: par[0]["bytes"])
    for recurso, plantilla in pares[:INTENTOS]:
        with contextlib.suppress(generar.ErrorEntrada, generar.FaltaComponente):
            receta, plantilla, _ = generar.validar(_peticion(recurso, plantilla))
            return {"hacer": "generar", "receta": receta, "plantilla": plantilla, "bytes": generar.necesidad_bytes(receta)}
    return None


def _peticion(recurso: dict, plantilla: dict) -> dict:
    from . import generar
    modelo = {"id": recurso["id"], "revision": recurso["revision"]} if plantilla["motor"] != "comfyui" else \
        {"id": recurso["id"], "sha256": recurso.get("sha256") or generar._sha_cacheado(recurso["ruta_real"])}
    return {"version_contrato": generar.VERSION_CONTRATO, "tipo": plantilla["tipo"], "modo": plantilla["modo"],
            "motor_id": plantilla["motor"], "plantilla": {"id": plantilla["id"], "version": plantilla["version"]},
            "modelo": modelo, "origen": "operador", "efimero": True,
            "parametros": {k: r["min"] for k, r in plantilla["parametros"].items() if k in MINIMOS and "min" in r},
            **({"prompt": "Hola"} if plantilla.get("requiere_prompt", True) else {}),
            **({"letra": "[verse]\nHola"} if plantilla.get("requiere_letra") else {})}


def _trabajar(ident: str, binario: str, trabajo: dict) -> str:
    from . import generar, humo_motores
    libre, motivo = humo_motores._hay_sitio()
    if libre:
        libre, motivo = generar.memoria_suficiente(trabajo["bytes"])
    if not libre:
        raise NoAhora(motivo)
    if trabajo["hacer"] == "generar":
        return _generar(ident, binario, trabajo)
    raiz = os.path.dirname(os.path.dirname(os.path.dirname(binario)))
    return _ejecutar(os.path.join(raiz, ".venv", "bin", "python"),
                     {**trabajo, "codigo": _codigo_haru(raiz)}, PLAZO_MODELO_S)


class _SinRegistro:
    """El trabajo no sale en la lista de la persona: solo existe mientras dura la prueba."""

    def __init__(self):
        self.limite = time.monotonic() + PLAZO_MODELO_S

    def leer(self, _jid) -> dict:
        return {"meta": {"cancelacion_solicitada": time.monotonic() > self.limite}}

    def actualizar(self, _jid, **_campos) -> None:
        """Nadie mira cómo va."""


def _generar(ident: str, binario: str, trabajo: dict) -> str:
    from . import generar
    os.makedirs(rutas.GENERACIONES, mode=0o700, exist_ok=True)
    carpeta = tempfile.mkdtemp(prefix=".prueba-", dir=rutas.GENERACIONES)
    try:
        with motores.en_prueba(ident, binario):
            salidas = generar.ADAPTADORES[ident](generar._Trabajo(_SinRegistro(), os.path.basename(carpeta)[1:]),
                                                 trabajo["receta"], trabajo["plantilla"], carpeta)
        if not any(os.path.isfile(s["ruta"]) and os.path.getsize(s["ruta"]) for s in salidas or []):
            raise RuntimeError(idioma.texto("oficio_sin_salida"))
        return idioma.texto("oficio_genera")
    except generar.Cancelado:
        raise NoAhora(idioma.texto("oficio_tarda")) from None
    finally:
        shutil.rmtree(carpeta, ignore_errors=True)


def _otra_en_uso(ident: str, binario: str) -> str | None:
    """El binario activo, si el que se prueba es de otra versión."""
    activo = motores.binario(ident)
    # Se comparan las carpetas: el intérprete de dos entornos puede enlazar al mismo archivo.
    return activo if activo and os.path.realpath(os.path.dirname(activo)) != os.path.realpath(os.path.dirname(binario)) else None


def _fallo(ident: str, binario: str, trabajo: dict, error: Exception) -> tuple[str, str]:
    """Si la versión en uso tampoco lo hace, el fallo no dice nada de la nueva: puede ser el modelo."""
    causa = str(error)[:300]
    activo = _otra_en_uso(ident, binario)
    if activo:
        try:
            _trabajar(ident, activo, trabajo)
        except Exception:  # noqa: BLE001 — tampoco
            return "aplazada", idioma.texto("oficio_ninguna", causa=causa)
    return causas_ajenas.resultado(idioma.texto("oficio_no_trabaja", causa=causa), error=error)


# ── Con el Python del motor ──────────────────────────────────────────────────────────────────────────────────────────────


def _codigo_haru(raiz: str) -> str | None:
    codigo = os.path.join(raiz, "haru", "haru_mlx")
    return codigo if os.path.isdir(codigo) else None


def _conf_carga(ident: str, raiz: str) -> dict:
    codigo = _codigo_haru(raiz) if ident == "haru-mlx" else None
    return {"hacer": "carga", "codigo": codigo, "muestra": os.path.join(MUESTRAS, "haru" if codigo else "tokenizador")}


def _ejecutar(python: str, conf: dict, plazo_s: int) -> str:
    from . import humo_motores
    base = humo_motores._temporal()
    try:
        env = {**humo_motores.entorno_motor(base), **motores.aislado_para(python, os.path.join(base, "aislado")),
               "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1"}
        r = subprocess.run([python, "-I", "-B", EJECUTOR], input=json.dumps(conf), capture_output=True, text=True,
                           timeout=plazo_s, env=env, cwd=rutas.cwd_seguro())
        hecho = [linea for linea in r.stdout.splitlines() if linea.startswith("HECHO ")]
        if r.returncode != 0 or not hecho:
            raise RuntimeError(((r.stderr or r.stdout).strip().splitlines() or [f"código {r.returncode}"])[-1])
        return hecho[-1].removeprefix("HECHO ")
    finally:
        shutil.rmtree(base, ignore_errors=True)
