"""SherryOmni 1.0 en la conversación en vivo: la voz del Asistente y, sin él, una conversación propia.

Hablar con el Asistente (`contesta: "asistente"`) tiene dos formas, y Brida elige sola la mejor que cabe:
- **entera**: Sherry oye y es también el modelo del Asistente mientras se habla (`sherry_modelo`). omp conversa con ella con las
  herramientas, los permisos y el historial de siempre. Pide unos 34 GB;
- **solo la voz**: escucha el dictado, contesta el modelo que ya tenga el Asistente y Sherry habla. Pide unos 9 GB. Es lo que hay
  mientras falte algo de la primera, o memoria.

Conversar solo con ella (`contesta: "sherry"`) no usa herramientas ni toca el Mac.

Entera corre en llama.cpp (`llamacpp-sherry`) sobre el Qwen4 de ISTA. Dos de sus piezas no se publican: las saca `sherry_piezas` de
los pesos oficiales la primera vez, en segundo plano, y `EnPreparacion` dice cuánto lleva.

El servicio es el de Haru (`haru_servicio`), con el mismo protocolo, guardia y cerrojo; cambia la sesión (`sherry_sesion`).
Las voces son las seis del modelo: no imitan a nadie, así que no se pide grabación ni consentimiento.
"""
from __future__ import annotations

import contextlib
import glob
import json
import os
import subprocess

from . import bibliotecas, generar, idioma, motores, procesos, rutas, sherry_modelo, util, voz_eleccion, voz_servicio

ID = "sherry"
MOTOR = "mlx-audio"
MODELO = "valendra/sherryomni-1.0"
VOZ, DICTADO = "sherry-voz", "dictado"
VOCES = ("mateo", "clara", "dave", "alba", "bruno", "piper")
BITS = 8
# La voz a 8 bits, medida, más lo que crece mientras habla. El dictado se suma con su tamaño.
MEMORIA_VOZ_BYTES = 7 * 1024 ** 3
MAX_NOMBRES, MAX_NOMBRE = 60, 60

# --- entera -----------------------------------------------------------------------------------------------------------
ASISTENTE, SHERRY = "asistente", "sherry"
MOTOR_OIDO = "llamacpp-sherry"
OIDO, QWEN4 = "sherry-oido", "sherry-qwen4"
# Medido con una conversación en marcha: 26,8 GB el Qwen4 con el oído y 5,7 GB la voz.
MEMORIA_ENTERA_BYTES = 34 * 1024 ** 3
# Como modelo del Asistente recuerda más conversación (`sherry_modelo.CONTEXTO`).
MEMORIA_ASISTENTE_BYTES = 36 * 1024 ** 3
RAM_MINIMA_GIB = 48
EJECUTOR_PIEZAS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sherry_piezas.py")


class EnPreparacion(Exception):
    """Las piezas propias se están creando. `parte`: de 0 a 1."""

    def __init__(self, parte: float):
        super().__init__(idioma.texto("sherry_preparando", parte=str(int(parte * 100))))
        self.parte = parte


def piezas() -> tuple[str, ...]:
    """Los papeles que hay que tener: la voz y, si la persona no tiene ya un modelo de dictado, uno."""
    return (VOZ,) if voz_eleccion.elegir("dictado") else (VOZ, DICTADO)


def validar(datos: dict) -> tuple[str, list[str]]:
    """La voz y los nombres propios que puede oír. `ErrorEntrada` si algo no vale."""
    voz, nombres = datos.get("voz", VOCES[0]), datos.get("nombres", [])
    if voz not in VOCES:
        raise generar.ErrorEntrada("entrada", idioma.texto("sherry_voz", voces=", ".join(VOCES)))
    if not isinstance(nombres, list) or len(nombres) > MAX_NOMBRES \
            or any(not isinstance(n, str) or not 0 < len(n) <= MAX_NOMBRE or not n.isprintable() for n in nombres):
        raise generar.ErrorEntrada("entrada", idioma.texto("sherry_nombres", maximo=str(MAX_NOMBRES)))
    return voz, nombres


def _python() -> str:
    binario = motores.binario(MOTOR)
    python = os.path.join(os.path.dirname(binario or ""), "python")
    if not binario or not os.path.isfile(python):
        raise generar.ErrorEntrada("motor", idioma.texto("sherry_falta_motor"))
    return python


def preparar(voz: str, nombres: list[str]) -> dict:
    """Lo que el servicio necesita para arrancar. Falla si falta el motor o algún modelo."""
    python = _python()
    dictado = voz_eleccion.elegir("dictado")
    try:
        pesos = generar._pesos_motor(MOTOR, papeles=(VOZ,) if dictado else (VOZ, DICTADO), carpetas=(VOZ, DICTADO))
        oido = voz_servicio._snapshot(dictado["modelo"]) if dictado else pesos[DICTADO]
    except RuntimeError as e:
        raise generar.ErrorEntrada("recurso", idioma.texto("sherry_faltan_pesos")) from e
    ocupa = sum(os.path.getsize(ruta) for n in os.listdir(oido) if os.path.isfile(ruta := os.path.join(oido, n)))
    return {"python": python, "modelo": MODELO, "memoria_bytes": MEMORIA_VOZ_BYTES + int(ocupa * 1.3),
            "conf": {"conversador": ID, "modelo": pesos[VOZ], "dictado": oido, "voz": voz, "nombres": nombres,
                     "idioma": voz_eleccion.idioma_app(), "bits": BITS}}


def cabe_entera() -> bool:
    return procesos.ram_total_gib() >= RAM_MINIMA_GIB


def biblioteca() -> str:
    """La carpeta con la `libmtmd` que da a llama.cpp el oído de Sherry. Viaja en la app (App/herramientas/sherry)."""
    return rutas.herramienta_app("sherry")


def qwen4() -> list[dict] | None:
    """Los dos archivos del Qwen4 de ISTA, estén en la revisión que estén: son los mismos bytes en todas. `None` si falta uno."""
    bloque = next(b for b in motores.registro()[MOTOR_OIDO]["pesos"] if b["papel"] == QWEN4)
    archivos = []
    for a in bloque["archivos"]:
        candidatas = (ruta for hub in bibliotecas.hubs() if rutas.es_directorio_acotado(hub) == rutas.SI
                      for ruta in sorted(glob.glob(os.path.join(glob.escape(hub), "models--" + bloque["repo"].replace("/", "--"),
                                                                "snapshots", "*", *a["ruta"].split("/")))))
        ruta = next((r for r in candidatas if os.path.isfile(r) and os.path.getsize(r) == a["bytes"]), None)
        if ruta is None:
            return None
        archivos.append({"ruta": ruta, "sha256": a["sha256"]})
    return archivos


def _carpeta_piezas() -> str:
    """Con el motor: al desinstalarlo se van con él."""
    return os.path.join(motores.carpeta(MOTOR_OIDO), "piezas")


def _piezas_propias(python: str, oido: str, archivos: list[dict]) -> dict:
    """Las piezas ya creadas. Si faltan o el Qwen4 ha cambiado, las crea en segundo plano y lanza `EnPreparacion`."""
    carpeta = _carpeta_piezas()
    hecho = util.leer_json(os.path.join(carpeta, "hecho.json"), None) or {}
    piezas = {n: os.path.join(carpeta, n) for n in ("ajuste.gguf", "oido.gguf", "Qwen4-00001-of-00002.gguf")}
    if hecho.get("qwen4") == [a["ruta"] for a in archivos] and hecho.get("bytes") == {
            n: os.path.getsize(r) for n, r in piezas.items() if os.path.isfile(r)} and len(hecho["bytes"]) == len(piezas):
        return piezas
    avance, marca = os.path.join(carpeta, "avance.jsonl"), util.leer_json(os.path.join(carpeta, "marcha.json"), None) or {}
    if marca:                                               # terminado y sin recoger, seguiría pareciendo vivo
        with contextlib.suppress(OSError):
            os.waitpid(int(marca["pid"]), os.WNOHANG)
    en_marcha = bool(marca) and procesos.vivo(int(marca["pid"])) and procesos.inicio(int(marca["pid"])) == marca["inicio"]
    ultimo: dict = {}
    if marca:
        with contextlib.suppress(OSError, ValueError, IndexError), open(avance, encoding="utf-8") as f:
            ultimo = json.loads(f.read().splitlines()[-1])
    if en_marcha and not ultimo.get("error"):
        raise EnPreparacion(float(ultimo.get("parte") or 0))
    with contextlib.suppress(OSError):                      # si se vuelve a pedir, se intenta otra vez
        os.unlink(os.path.join(carpeta, "marcha.json"))
    if ultimo.get("error"):
        causa = ultimo["error"] if ultimo["error"] in ("red", "qwen4") else "interno"
        raise generar.ErrorEntrada("preparacion", idioma.texto(f"sherry_preparar_{causa}"))
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    env = generar.entorno_generacion(carpeta, **motores.entorno_aislado(os.path.join(motores.carpeta(MOTOR_OIDO), ".cache")))
    with util.abrir_privado(avance, "w") as salida:
        proceso = subprocess.Popen([python, "-I", "-B", EJECUTOR_PIEZAS], env=env, stdin=subprocess.PIPE, stdout=salida,
                                   stderr=subprocess.DEVNULL, cwd=carpeta, start_new_session=True, text=True)
    proceso.stdin.write(json.dumps({"oido": oido, "qwen4": archivos, "destino": carpeta}))
    proceso.stdin.close()
    util.guardar_json(os.path.join(carpeta, "marcha.json"), {"pid": proceso.pid, "inicio": procesos.inicio(proceso.pid)}, 0o600)
    raise EnPreparacion(0)


def preparar_asistente(voz: str, nombres: list[str], *, solo_voz: bool, memoria) -> dict:
    """Hablar con el Asistente: con Sherry entera si está todo y cabe; si no, con el dictado. Nunca hace esperar: si a Sherry
    le faltan sus piezas, se crean por detrás y mientras tanto se habla de la otra forma."""
    preparandose = None
    if not solo_voz:
        try:
            listo = {**preparar_entera(voz), "memoria_bytes": MEMORIA_ASISTENTE_BYTES, "modelo_asistente": True}
            if memoria(listo["memoria_bytes"])[0]:
                return listo
        except EnPreparacion as e:
            preparandose = e
        except (generar.ErrorEntrada, OSError, RuntimeError):
            pass                                            # lo que falta lo dice y lo descarga el lote
    try:
        return preparar(voz, nombres)
    except generar.ErrorEntrada:
        if preparandose:                                    # sin dictado no hay otra forma, pero solo hay que esperar
            raise preparandose from None
        raise


def preparar_entera(voz: str) -> dict:
    """Lo que hace falta para conversar con Sherry, con el Asistente o sin él. Lanza `EnPreparacion` mientras se crean sus piezas."""
    if not cabe_entera():
        raise generar.ErrorEntrada("memoria", idioma.texto("sherry_memoria", minimo=str(RAM_MINIMA_GIB)))
    python, servidor = _python(), motores.binario(MOTOR_OIDO)
    if not servidor or not os.path.isfile(servidor):
        raise generar.ErrorEntrada("motor", idioma.texto("sherry_falta_oido"))
    if not os.path.isfile(os.path.join(biblioteca(), "libmtmd.1.dylib")):
        raise generar.ErrorEntrada("motor", idioma.texto("sherry_falta_biblioteca"))
    archivos = qwen4()
    try:
        if archivos is None:
            raise RuntimeError(QWEN4)
        voces = generar._pesos_motor(MOTOR, papeles=(VOZ,), carpetas=(VOZ,))[VOZ]
        oido = generar._pesos_motor(MOTOR_OIDO, papeles=(OIDO,), carpetas=(OIDO,))[OIDO]
    except RuntimeError as e:
        raise generar.ErrorEntrada("recurso", idioma.texto("sherry_faltan_pesos_entera")) from e
    piezas = _piezas_propias(python, oido, archivos)
    plantilla = os.path.join(_carpeta_piezas(), "plantilla.jinja")   # es de esta versión de Brida: se escribe cada vez
    with open(os.path.join(oido, "chat_template.jinja"), encoding="utf-8") as f:
        texto = sherry_modelo.plantilla(f.read())
    with util.abrir_privado(plantilla + ".parcial", "w") as f:
        f.write(texto)
    os.replace(plantilla + ".parcial", plantilla)
    return {"python": python, "modelo": MODELO, "memoria_bytes": MEMORIA_ENTERA_BYTES,
            "conf": {"conversador": ID, "modelo": voces, "voz": voz, "idioma": voz_eleccion.idioma_app(), "bits": BITS,
                     "servidor": servidor, "biblioteca": biblioteca(), "qwen4": piezas["Qwen4-00001-of-00002.gguf"],
                     "oido": piezas["oido.gguf"], "ajuste": piezas["ajuste.gguf"], "plantilla": plantilla,
                     "cerrojo_servidor": os.path.join(_carpeta_piezas(), "servidor.lock")}}
