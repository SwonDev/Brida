"""Mira este Mac por su cuenta: qué modelos y motores hay, enteros o no, y qué está encendido.

Es el testigo con el que `cuadre.py` contrasta lo que contesta Brida, así que no usa nada de Brida: ni una función, ni un dato
calculado por ella. Lee la configuración que escribe la persona al elegir su almacenamiento, recorre las carpetas, abre la
cabecera de cada archivo de pesos y pregunta a los programas del sistema. Si una regla está en `pesos_estado.py` y también
aquí es a propósito: dos lecturas escritas por separado no se equivocan igual.

Va en un proceso aparte (`python -I testigo.py`), porque un disco de red que no contesta deja parado a quien lo mira. No carga
modelos, solo prueba servicios en loopback y no escribe en ninguna carpeta.
"""
from __future__ import annotations

import json
import os
import re
import socket
import struct
import subprocess
import sys
import tempfile
from collections import defaultdict

PESOS = (".gguf", ".safetensors", ".bin", ".pt", ".pth", ".ckpt", ".npz", ".onnx")
MAX_ARCHIVOS, MAX_HONDO = 60_000, 8
MAX_CABECERA = 200 << 20
PLAZO_CARPETA_S, PLAZO_ORDEN_S = 45, 20
ENTERO, A_MEDIAS, DANADO, NO_SE_SABE = "instalado", "a_medias", "danado", "no_se_sabe"
MODELO, VISION, BORRADOR, ADAPTADOR, PIEZA = "modelo", "vision", "borrador", "adaptador", "pieza"

# (elementos por bloque, bytes por bloque) de cada tipo de tensor de ggml.
_GGML = {0: (1, 4), 1: (1, 2), 2: (32, 18), 3: (32, 20), 6: (32, 22), 7: (32, 24), 8: (32, 34), 9: (32, 36), 10: (256, 84),
         11: (256, 110), 12: (256, 144), 13: (256, 176), 14: (256, 210), 15: (256, 292), 16: (256, 66), 17: (256, 74),
         18: (256, 98), 19: (256, 50), 20: (32, 18), 21: (256, 110), 22: (256, 82), 23: (256, 136), 24: (1, 1), 25: (1, 2),
         26: (1, 4), 27: (1, 8), 28: (1, 8), 29: (256, 56), 30: (1, 2), 34: (256, 54), 35: (256, 66), 39: (32, 17), 40: (64, 36), 41: (128, 18), 42: (64, 18)}
_ESCALAR = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
_FORMATO_GGUF = {0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 4: "Q4_1_SOME_F16", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1",
                 10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M", 16: "Q5_K_S",
                 17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S", 22: "IQ3_XS", 23: "IQ3_XXS",
                 24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M", 28: "IQ2_S", 29: "IQ2_M", 30: "IQ4_XS",
                 31: "IQ1_M", 32: "BF16", 36: "TQ1_0", 37: "TQ2_0", 38: "MXFP4_MOE", 39: "NVFP4", 40: "Q1_0",
                 41: "Q2_0", 42: "F8_E4M3", 143: "PTQ1_0"}
_PARTE = re.compile(r"(.+)-(\d{5})-of-(\d{5})(\.\w+)\Z")
_CUANT = re.compile(r"(?<![A-Za-z0-9])(IQ\d_\w+?|Q\d_K_[SML]|Q\d_K|Q\d_[01]|BF16|F16|F32|MXFP4|NVFP4)(?![A-Za-z0-9])", re.I)


# ── Un archivo de pesos ──────────────────────────────────────────────────────────────────────────────────────────

def leer_gguf(ruta: str) -> dict:
    """Los metadatos sueltos y hasta dónde tiene que llegar el archivo. Lanza `ValueError` si la cabecera no se entiende."""
    with open(ruta, "rb") as f:
        def uno(tipo: str):
            crudo = f.read(struct.calcsize("<" + tipo))
            if len(crudo) != struct.calcsize("<" + tipo):
                raise ValueError("cabecera cortada")
            return struct.unpack("<" + tipo, crudo)[0]

        def texto() -> str:
            largo = uno("Q")
            if largo > MAX_CABECERA:
                raise ValueError("texto imposible")
            return f.read(largo).decode("utf-8", "replace")

        def valor(tipo: int):
            if tipo == 8:
                return texto()
            if tipo != 9:
                return uno(_ESCALAR[tipo])
            dentro, cuantos = uno("I"), uno("Q")
            if cuantos > 50_000_000:
                raise ValueError("lista imposible")
            if dentro == 8:
                for _ in range(cuantos):
                    f.seek(uno("Q"), 1)
            else:
                f.seek(cuantos * struct.calcsize("<" + _ESCALAR[dentro]), 1)
            return None

        if f.read(4) != b"GGUF":
            raise ValueError("no es GGUF")
        if uno("I") not in (1, 2, 3):
            raise ValueError("versión GGUF desconocida")
        tensores, claves = uno("Q"), uno("Q")
        if tensores > 1_000_000 or claves > 100_000:
            raise ValueError("cabecera imposible")
        try:
            datos = {}
            for _ in range(claves):
                clave = texto()
                datos[clave] = valor(uno("I"))
                if f.tell() > MAX_CABECERA:
                    raise ValueError("cabecera imposible")
            sitio = []
            for _ in range(tensores):
                texto()
                ejes = uno("I")
                if ejes > 8:
                    raise ValueError("tensor imposible")
                medidas = [uno("Q") for _ in range(ejes)]
                tipo, desde = uno("I"), uno("Q")
                cuantos = 1
                for m in medidas:
                    cuantos *= m
                sitio.append((desde, cuantos, tipo))
        except KeyError as raro:
            raise ValueError("tipo desconocido") from raro
        paso = datos.get("general.alignment") or 32
        if not isinstance(paso, int) or paso <= 0:
            raise ValueError("alineación imposible")
        base = -(-f.tell() // paso) * paso
    fin = None
    if sitio:
        desde, cuantos, tipo = max(sitio)
        por_bloque = _GGML.get(tipo)
        fin = base + desde + (-(-cuantos // por_bloque[0]) * por_bloque[1] if por_bloque else 1)
        exacto = por_bloque is not None
    else:
        exacto = True
    return {"datos": {**datos, "tensores": tensores}, "fin": fin, "exacto": exacto}


def leer_safetensors(ruta: str) -> dict:
    with open(ruta, "rb") as f:
        largo = int.from_bytes(f.read(8), "little")
        if not 2 <= largo <= MAX_CABECERA:
            raise ValueError("cabecera imposible")
        crudo = f.read(largo)
    if len(crudo) != largo:
        raise ValueError("cabecera cortada")
    tabla = json.loads(crudo)
    tensores = {k: v for k, v in tabla.items() if k != "__metadata__"}
    return {"tensores": tensores, "fin": 8 + largo + max((v["data_offsets"][1] for v in tensores.values()), default=0)}


def mirar_archivo(ruta: str) -> dict:
    """Si ese archivo está entero, y lo que su cabecera cuenta de él."""
    visto = {"ruta": ruta, "estado": ENTERO, "bytes": 0, "gguf": {}, "tensores": None}
    try:
        visto["bytes"] = os.stat(ruta).st_size
    except FileNotFoundError:   # un enlace a algo que ya no está
        return {**visto, "estado": A_MEDIAS}
    except OSError:
        return {**visto, "estado": NO_SE_SABE}
    try:
        with open(ruta, "rb") as f:
            inicio = f.read(64)
    except OSError:
        return {**visto, "estado": NO_SE_SABE}
    if inicio.startswith(b"version https://git-lfs"):   # el resguardo que deja git cuando no se bajan los pesos
        return {**visto, "estado": A_MEDIAS}
    try:
        if ruta.lower().endswith(".gguf"):
            leido = leer_gguf(ruta)
            visto["gguf"] = {k: v for k, v in leido["datos"].items() if v is not None}
            if leido["fin"] is not None and visto["bytes"] < leido["fin"]:
                visto["estado"] = DANADO
            elif not leido["exacto"]:
                visto["estado"] = NO_SE_SABE
        elif ruta.lower().endswith(".safetensors"):
            leido = leer_safetensors(ruta)
            visto["tensores"] = list(leido["tensores"])
            if visto["bytes"] != leido["fin"] or not leido["tensores"]:
                visto["estado"] = DANADO
        elif not visto["bytes"]:
            visto["estado"] = DANADO
    except OSError:
        visto["estado"] = NO_SE_SABE
    except (ValueError, KeyError, TypeError, AttributeError, IndexError, RecursionError, struct.error):
        visto["estado"] = DANADO
    return visto


# ── Una carpeta ──────────────────────────────────────────────────────────────────────────────────────────────────

def _json(ruta: str) -> dict:
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
        return datos if isinstance(datos, dict) else {}
    except (OSError, ValueError, RecursionError):
        return {}


def _papel(nombre: str, archivos: list[dict], config: dict, carpeta: str) -> str:
    bajo = nombre.lower()
    cabecera = next((a["gguf"] for a in archivos if a["gguf"].get("general.architecture")), {})
    arquitectura, tipo = str(cabecera.get("general.architecture") or ""), str(cabecera.get("general.type") or "")
    if tipo == "mmproj" or arquitectura == "clip" or "mmproj" in bajo:
        return VISION
    if tipo == "adapter" or os.path.exists(os.path.join(carpeta, "adapter_config.json")):
        return ADAPTADOR
    if tipo == "imatrix":
        return PIEZA
    tensores = [t for a in archivos for t in a["tensores"] or []]
    if tensores and all("lora" in t.lower() or t.lower().endswith(".alpha") for t in tensores):
        return ADAPTADOR
    clases = str(config.get("architectures") or "").lower()
    if (re.match(r"(dflash|dspark|eagle|medusa)", arquitectura) or arquitectura.endswith("-mtp") or "draft" in clases
            or "dflash_config" in config or str(config.get("model_type")).endswith("-mtp")):
        return BORRADOR
    if any(a["ruta"].lower().endswith(".gguf") for a in archivos):
        if re.search(r"(^|[-_.])(imatrix|ngram|engram|lora|adapter)([-_.]|$)", bajo) or not any(a["gguf"].get("tensores", 1) for a in archivos):
            return PIEZA
        if arquitectura:
            return MODELO
        if re.search(r"draft|dspark|dflash|(^|[-_.])mtp([-_.]|$)", bajo):
            return BORRADOR
        return PIEZA if all(a["estado"] == ENTERO for a in archivos) else MODELO   # de uno ilegible solo queda su nombre
    # Los de imagen y vídeo que usa ComfyUI van sueltos, sin ficha: lo que son lo dice la carpeta.
    return MODELO if config or os.path.basename(carpeta) in ("checkpoints", "diffusion_models", "unet") else PIEZA


_TIPO_DE_CLASE = ((r"SherryOmni|TextToSpeech|TTS|SpeechSeq2Seq|ForCTC|Whisper|A(?:SR|sr)", "audio_voz"), (r"Embed|SentenceTransformer", "embeddings"),
                  (r"TypedDecisions|ForSequenceClassification", "decision"), (r"ForConditionalGeneration|ImageTextToText", "multimodal"),
                  (r"ForCausalLM|LMHeadModel", "texto"))


def _tipo(gguf: dict, config: dict, carpeta: str) -> str | None:
    """Para qué sirve, si lo dicen sus archivos sin lugar a dudas. Solo se usa para saber si alguien podía haberlo sabido."""
    if gguf:
        return "texto" if gguf.get("general.type") in (None, "model") and gguf["general.architecture"] != "clip" else None
    clases = " ".join(str(c) for c in config.get("architectures") or [])
    if tipo := next((t for marca, t in _TIPO_DE_CLASE if re.search(marca, clases)), None):
        return "multimodal" if tipo == "texto" and "vision_config" in config else tipo
    return "imagen" if os.path.exists(os.path.join(carpeta, "model_index.json")) else None


def _que_trozo(gguf: dict) -> list[int] | None:
    """[cuál es, cuántos son, tensores entre todos] de un GGUF repartido."""
    dicho = [gguf.get(k) for k in ("split.no", "split.count", "split.tensors.count")]
    return dicho if all(isinstance(n, int) for n in dicho) and dicho[1] > 1 else None


def mirar_carpeta(carpeta: str, nombres: list[str]) -> list[dict]:
    """Los conjuntos de pesos que hay en una carpeta: cada GGUF con sus partes, y los demás archivos juntos."""
    pesos = sorted(n for n in nombres if n.lower().endswith(PESOS) and not n.startswith("."))
    conjuntos: dict[str, dict] = {}
    for n in pesos:
        parte = _PARTE.match(n)
        if n.lower().endswith(".gguf"):
            clave = parte[1] if parte else n[:-5]
        elif parte:
            clave = parte[1]
        else:
            clave = os.path.splitext(n)[0]
        c = conjuntos.setdefault(clave, {"nombres": [], "faltan": 0, "total": int(parte[3]) if parte else 1})
        c["nombres"].append(n)
    config = _json(os.path.join(carpeta, "config.json"))
    indice = next((n for n in nombres if n.endswith(".safetensors.index.json")), None)
    mapa = _json(os.path.join(carpeta, indice)).get("weight_map") if indice else None
    pedidos = {v for v in mapa.values() if isinstance(v, str)} if isinstance(mapa, dict) else set()
    if pedidos:
        juntos = {"nombres": [], "faltan": 0, "total": len(pedidos)}
        for clave in [c for c, v in conjuntos.items() if pedidos & set(v["nombres"])]:
            juntos["nombres"] += conjuntos.pop(clave)["nombres"]
        juntos["faltan"] = len(pedidos - set(juntos["nombres"]))
        conjuntos[os.path.basename(carpeta)] = juntos
    salida = []
    for clave, c in conjuntos.items():
        c["faltan"] = c["faltan"] or max(0, c["total"] - len(c["nombres"]))
        archivos = [mirar_archivo(os.path.join(carpeta, n)) for n in c["nombres"]]
        estados = {a["estado"] for a in archivos}
        estado = (NO_SE_SABE if NO_SE_SABE in estados else DANADO if DANADO in estados
                  else A_MEDIAS if c["faltan"] or A_MEDIAS in estados else ENTERO)
        gguf = next((a["gguf"] for a in archivos if a["gguf"].get("general.architecture")), {})
        cuant = _CUANT.findall(clave)
        tipo_archivo = next((a["gguf"].get("general.file_type") for a in archivos
                             if isinstance(a["gguf"].get("general.file_type"), int)), None)
        texto = config.get("text_config") if isinstance(config.get("text_config"), dict) else config
        contexto = next((v for k, v in gguf.items() if k.endswith(".context_length")), None) or texto.get("max_position_embeddings")
        salida.append({"carpeta": carpeta, "nombre": clave, "papel": _papel(clave, archivos, config, carpeta), "estado": estado,
                       "archivos": sorted(c["nombres"]), "reales": sorted({os.path.realpath(a["ruta"]) for a in archivos}),
                       "bytes": sum(a["bytes"] for a in archivos), "cuantizacion": _FORMATO_GGUF.get(tipo_archivo) if tipo_archivo is not None
                       else cuant[-1].upper() if cuant else None,
                       "trozos": [[*t, str(a["gguf"].get("general.architecture") or ""), str(a["gguf"].get("general.name") or "")]
                                  for a in archivos if a["estado"] == ENTERO and (t := _que_trozo(a["gguf"]))],
                       "contexto": contexto if isinstance(contexto, int) else None,
                       "vision": "vision_config" in config, "tipo": _tipo(gguf, config, carpeta)})
    return salida


def recorrer(raiz: str) -> dict:
    """Todos los conjuntos de pesos que cuelgan de una biblioteca, y las carpetas en las que no se ha podido entrar."""
    conjuntos, cerradas, vistos, cortado = [], [], 0, False
    pendientes, pisadas = [(raiz, 0)], set()
    while pendientes:
        carpeta, hondo = pendientes.pop()
        real = os.path.realpath(carpeta)
        if real in pisadas:
            continue
        pisadas.add(real)
        try:
            entradas = sorted(os.scandir(carpeta), key=lambda e: e.name)
        except OSError:
            cerradas.append(carpeta)
            continue
        nombres = []
        for e in entradas:
            vistos += 1
            if e.is_dir():
                # Los blobs son los mismos pesos sin su nombre: se llega a ellos por la instantánea que los enlaza.
                if e.name not in ("blobs", ".locks", "refs", "trees", ".no_exist", ".git", "__pycache__") and hondo < MAX_HONDO:
                    pendientes.append((e.path, hondo + 1))
            else:
                nombres.append(e.name)
        if vistos > MAX_ARCHIVOS:
            cortado = True
            break
        if any(n.lower().endswith(PESOS) for n in nombres):
            try:
                conjuntos += mirar_carpeta(carpeta, nombres)
            except (ValueError, TypeError, AttributeError, LookupError, ArithmeticError, OSError):   # una carpeta rara no esconde a las demás
                cerradas.append(carpeta)
    return {"conjuntos": conjuntos, "cerradas": cerradas, "cortado": cortado}


def _publicado(carpeta: str) -> set[str]:
    """Los pesos principales que lleva el repositorio según el listado que guarda la caché, estén o no aquí."""
    m = re.match(r"(.+/models--[^/]+)/snapshots/([^/]+)\Z", carpeta)
    archivos = _json(f"{m[1]}/trees/{m[2]}.json").get("files") if m else None
    return {n for n in archivos if re.match(r"(pytorch_)?model([-.]\d+.*)?\.(safetensors|bin)\Z", n)} if isinstance(archivos, dict) else set()


def resumir(conjuntos: list[dict]) -> str:
    """Si con esos conjuntos hay un modelo entero: `instalado`, `a_medias`, `danado`, `no_se_sabe` o `no_instalado`."""
    modelos = [c for c in conjuntos if c["papel"] == MODELO]
    if not modelos:
        return "no_instalado"
    # Lo que va dentro de un modelo (su codificador, su voz) no lo sustituye.
    alto = min(c["carpeta"].count("/") for c in modelos)
    por_carpeta: dict[str, set[str]] = defaultdict(set)
    for c in modelos:
        if c["carpeta"].count("/") == alto:
            principales = _publicado(c["carpeta"])
            suelto = principales and not principales & {a for m in modelos if m["carpeta"] == c["carpeta"] for a in m["archivos"]}
            por_carpeta[c["carpeta"]].add(A_MEDIAS if suelto and c["estado"] == ENTERO else c["estado"])
    estados = set().union(*por_carpeta.values())
    if A_MEDIAS in estados and ENTERO not in estados and _trozos_juntos(conjuntos):
        return ENTERO
    return next(e for e in (ENTERO, NO_SE_SABE, DANADO, A_MEDIAS) if e in estados)


def _de_acuerdo(trozos: list[tuple[str, str]]) -> bool:
    """Si los trozos que dicen de qué modelo son dicen todos lo mismo: misma arquitectura y mismo nombre."""
    return len({a for a, _ in trozos if a}) <= 1 and len({n for _, n in trozos if n}) <= 1


def _trozos_juntos(conjuntos: list[dict]) -> bool:
    """Si los trozos de un GGUF repartido están todos aunque cada uno se llame de una forma, y dicen ser del mismo modelo."""
    hay = defaultdict(list)
    for c in conjuntos:
        for t in c.get("trozos") or []:
            hay[t[1], t[2]].append((t[0], str(t[3] if len(t) > 3 else ""), str(t[4] if len(t) > 4 else "")))
    for (cuantos, _), trozos in hay.items():
        if cuantos < 2:
            continue
        por_cual = defaultdict(list)
        for cual, arquitectura, nombre in trozos:
            por_cual[cual].append((arquitectura, nombre))
        if len(por_cual) != cuantos:
            continue
        elegidos: list[tuple[str, str]] = []
        for n in range(cuantos):
            candidatos = [x for x in por_cual[n] if _de_acuerdo(elegidos + [x])]
            if not candidatos:
                break
            elegidos.append(candidatos[0])
        else:
            return True
    return False


def repo_de(carpeta: str) -> str | None:
    m = re.search(r"/models--([^/]+?)--([^/]+)/snapshots/", carpeta + "/")
    return f"{m[1]}/{m[2]}" if m else None


def mirar_ruta(ruta: str) -> dict:
    """Lo que carga un motor: una carpeta entera o un archivo con los trozos que lo acompañan."""
    ruta = os.path.expanduser(ruta)
    if os.path.isdir(ruta):
        conjuntos = recorrer(ruta)["conjuntos"]
        return {"estado": resumir(conjuntos), "conjuntos": conjuntos}
    carpeta, nombre = os.path.split(ruta)
    try:
        nombres = os.listdir(carpeta)
    except FileNotFoundError:
        return {"estado": "no_instalado", "conjuntos": []}
    except OSError:
        return {"estado": NO_SE_SABE, "conjuntos": []}
    try:
        suyo = [c for c in mirar_carpeta(carpeta, nombres) if nombre in c["archivos"]]
    except (ValueError, TypeError, AttributeError, LookupError, ArithmeticError, OSError):
        return {"estado": NO_SE_SABE, "conjuntos": []}
    return {"estado": suyo[0]["estado"] if suyo else "no_instalado", "conjuntos": suyo}


def mirar_lista(copias: list[str], archivos: list[dict]) -> str:
    """Si en alguna de esas copias están todos los archivos que abre quien usa el modelo, con su tamaño. No es lo mismo que tener el
    repositorio entero: puede publicar cosas que nadie va a abrir."""
    estados = set()
    for copia in copias:
        hay = 0
        for a in archivos:
            pide = a.get("bytes", a.get("tam"))
            try:
                hay += os.stat(os.path.join(copia, *a["ruta"].split("/"))).st_size == pide or pide is None
            except FileNotFoundError:
                pass
            except OSError:
                estados.add(NO_SE_SABE)
        pesan = [a for a in archivos if a["ruta"].lower().endswith(PESOS)]
        empezado = any(os.path.lexists(os.path.join(copia, *a["ruta"].split("/"))) for a in pesan)
        estados.add(ENTERO if hay == len(archivos) else A_MEDIAS if empezado else "no_instalado")
    return next((e for e in (ENTERO, NO_SE_SABE, A_MEDIAS) if e in estados), "no_instalado")


def abiertos(raices: list[str]) -> dict[str, list[str]] | None:
    """{archivo de una biblioteca: programas que lo tienen abierto o proyectado en memoria ahora}. `None` si no se puede saber."""
    reales = tuple(os.path.realpath(r) + os.sep for r in raices)
    # `lsof` acaba con error si no puede mirar los procesos de otra cuenta: lo que sí ha visto vale.
    texto = _orden(["/usr/sbin/lsof", "-w", "-n", "-P", "-u", str(os.getuid()), "-Fcn"], aunque_falle=True)
    if not texto:
        return None
    visto, programa = defaultdict(set), ""
    for linea in texto.splitlines():
        if linea[:1] == "c":
            programa = linea[1:]
        elif linea[:1] == "n" and linea[1:].startswith(reales):
            visto[linea[1:]].add(programa)
    return {ruta: sorted(quienes) for ruta, quienes in visto.items()}


def _descargas_cortadas(hub: str) -> list[str]:
    """Los repositorios que tienen algo sin terminar de bajar."""
    salida = []
    for e in os.scandir(hub):
        blobs = os.path.join(e.path, "blobs")
        if e.name.startswith("models--") and os.path.isdir(blobs) and any(n.endswith(".incomplete") for n in os.listdir(blobs)):
            salida.append(e.name[8:].replace("--", "/", 1))
    return sorted(salida)


def mirar_biblioteca(raiz: str) -> dict:
    """Una biblioteca entera. `estado` dice si se ha podido mirar: lo que no se mira no se da por vacío."""
    try:
        os.listdir(raiz)
    except FileNotFoundError:
        return {"raiz": raiz, "estado": "ausente", "conjuntos": []}
    except OSError:
        return {"raiz": raiz, "estado": "cerrada", "conjuntos": []}
    visto = recorrer(raiz)
    return {"raiz": raiz, "estado": "mirada", **visto, "cortadas": _descargas_cortadas(raiz),
            "ollama": mirar_ollama(raiz) if os.path.isdir(os.path.join(raiz, "manifests")) else []}


def mirar_ollama(raiz: str) -> list[dict]:
    """Los modelos de Ollama: un manifiesto por nombre, con las capas que tienen que estar en `blobs`."""
    salida = []
    base = os.path.join(raiz, "manifests")
    for carpeta, _, nombres in os.walk(base):
        for n in nombres:
            manifiesto = _json(os.path.join(carpeta, n))
            capas = [c for c in manifiesto.get("layers") or [] if isinstance(c, dict)]
            if not capas:
                continue
            faltan = False
            for c in capas:
                try:
                    faltan |= os.stat(os.path.join(raiz, "blobs", str(c.get("digest")).replace(":", "-"))).st_size != c.get("size")
                except OSError:
                    faltan = True
            partes = os.path.relpath(carpeta, base).split(os.sep)
            nombre = partes[-1] if len(partes) < 3 or partes[1] == "library" else f"{partes[1]}/{partes[-1]}"
            salida.append({"nombre": f"{nombre}:{n}", "estado": A_MEDIAS if faltan else ENTERO,
                           "bytes": sum(c.get("size") or 0 for c in capas)})
    return salida


# ── Dónde mirar ──────────────────────────────────────────────────────────────────────────────────────────────────

def bibliotecas(casa: str) -> list[str]:
    """Las carpetas de modelos de este Mac: las que la persona eligió en Brida, las que dejó en otros discos y las de los demás
    programas. Salen de los archivos donde se guarda esa elección, estén o no ahora mismo."""
    propia = os.path.join(casa, ".config", "brida")
    raices, almacen = _json(os.path.join(propia, "raices.json")), _json(os.path.join(propia, "almacenamiento.json"))
    lista = [raices.get("hf_hub")]
    for modelos in (raices.get("nvme"), os.path.join(casa, "Brida", "AI"),
                    *(b.get("raiz") for a in almacen.get("adicionales") or [] if isinstance(a, dict)
                      for b in a.get("bibliotecas") or [] if isinstance(b, dict))):
        if isinstance(modelos, str):
            lista += [os.path.join(modelos, "huggingface", "hub"), os.path.join(modelos, "models"),
                      os.path.join(modelos, "imagen"), os.path.join(modelos, "ollama")]
    lista += [b.get("hf_hub") for a in almacen.get("adicionales") or [] if isinstance(a, dict)
              for b in a.get("bibliotecas") or [] if isinstance(b, dict)]
    lista.append(os.path.join(casa, ".cache", "huggingface", "hub"))
    lm = os.path.join(casa, ".lmstudio")
    ajustes = _json(os.path.join(lm, ".internal", "models-dir.json")) or _json(os.path.join(lm, ".internal", "models_dir.json"))
    lista += [ajustes.get("path") or _json(os.path.join(lm, "settings.json")).get("downloadsFolder") or os.path.join(lm, "models"),
              os.path.join(casa, ".ollama", "models")]
    unicas: dict[str, str] = {}
    for ruta in lista:
        if isinstance(ruta, str) and ruta:
            completa = os.path.expanduser(ruta) if not ruta.startswith("~") else os.path.join(casa, ruta[2:])
            unicas.setdefault(os.path.normpath(completa), completa)
    return list(unicas)


def aparte(que: str, dato: str, plazo: float = PLAZO_CARPETA_S):
    """Una de las preguntas de `main`, en un hijo al que se le corta el paso si el disco no contesta: entonces, `None`."""
    try:
        r = subprocess.run([sys.executable, "-I", "-B", os.path.abspath(__file__), que, dato], capture_output=True, text=True,
                           timeout=plazo, stdin=subprocess.DEVNULL)
        return json.loads(r.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def mirar_modelos(raices: list[str], plazo: float = PLAZO_CARPETA_S) -> list[dict]:
    """Cada biblioteca en su propio proceso, y una que cuelga de otra una sola vez."""
    salida, reales = [], set()
    for raiz in raices:
        visto = aparte("biblioteca", raiz, plazo) or {"raiz": raiz, "estado": "no_contesta", "conjuntos": []}
        nuevos = []
        for c in visto["conjuntos"]:
            clave = (c["carpeta"], c["nombre"])
            if clave not in reales:
                reales.add(clave)
                nuevos.append(c)
        salida.append({**visto, "conjuntos": nuevos})
    return salida


# ── Motores ──────────────────────────────────────────────────────────────────────────────────────────────────────

# El programa no ve la casa de la persona, salvo su propia carpeta, no escribe fuera de una que se borra y no habla con nadie.
_RECINTO = ('(version 1)(allow default)(deny network*)(deny file-write*)(deny file-read-data (subpath (param "CASA")))'
            '(allow file-read-data (subpath (param "SUYA")) (subpath (param "TMP")))'
            '(allow file-write* (subpath (param "TMP")) (literal "/dev/null") (literal "/dev/tty"))')
_NUMERO = re.compile(r"(?<![\w.])v?(\d+(?:\.\d+){1,3}(?:[-+][a-z0-9]{1,20}){0,3})(?![\w.])")


def _no_arranca(argumentos: list[str], **opciones) -> bool:
    """Si un programa se muere al abrirlo por algo suyo: le falta una biblioteca, no es para este Mac o su firma no vale. Que se
    queje de lo que el recinto no le deja, o de no conocer `--version`, no dice nada."""
    try:
        r = subprocess.run(argumentos, capture_output=True, text=True, errors="replace", timeout=PLAZO_ORDEN_S,
                           stdin=subprocess.DEVNULL, **opciones)
    except (OSError, subprocess.SubprocessError):
        return False
    return (r.returncode < 0 or r.returncode in (71, 126, 127)) and not re.search("sandbox blocked|not permitted", r.stdout + r.stderr)


def _orden(argumentos: list[str], plazo: float = PLAZO_ORDEN_S, *, aunque_falle: bool = False, **opciones) -> str | None:
    try:
        r = subprocess.run(argumentos, capture_output=True, text=True, errors="replace", timeout=plazo, stdin=subprocess.DEVNULL,
                           **opciones)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout + r.stderr if r.returncode == 0 or aunque_falle else None


def _paquete(binario: str) -> str | None:
    """La versión del paquete de Python que instaló ese programa, leída en su entorno."""
    entorno = os.path.dirname(os.path.dirname(binario))
    nombre = re.sub(r"[-_.]+", "_", os.path.basename(binario)).lower()
    for lib in sorted(os.listdir(os.path.join(entorno, "lib"))) if os.path.isdir(os.path.join(entorno, "lib")) else []:
        sitio = os.path.join(entorno, "lib", lib, "site-packages")
        for n in os.listdir(sitio) if os.path.isdir(sitio) else []:
            m = re.fullmatch(r"(.+?)-(\d[^-]*)\.dist-info", n)
            if m and re.sub(r"[-_.]+", "_", m[1]).lower() == nombre:
                return m[2]
    return None


def preguntar_version(binario: str) -> dict:
    """Arranca el programa para que diga su versión. `arranca` es `None` si no se puede afirmar ni una cosa ni la otra.

    De los que son un guion se comprueba que está quien lo interpreta y se lee la versión de su paquete: el intérprete
    arrancaría igual aunque el motor que lleva al lado estuviera roto."""
    binario = os.path.expanduser(binario)
    try:
        with open(binario, "rb") as f:
            inicio = f.read(512)
    except FileNotFoundError:
        return {"arranca": False, "dice": None}
    except OSError:
        return {"arranca": None, "dice": None}
    if inicio.startswith(b"#!"):
        interprete = inicio[2:].split(b"\n")[0].split()[:1]
        esta = bool(interprete) and os.path.exists(os.fsdecode(interprete[0]))
        return {"arranca": None if esta else False, "dice": _paquete(binario)}
    if re.fullmatch(r"python[0-9.]*", os.path.basename(binario)):
        return {"arranca": None, "dice": None}
    with tempfile.TemporaryDirectory(prefix="brida-testigo-") as tmp:
        tmp, casa, real = os.path.realpath(tmp), os.path.realpath(os.path.expanduser("~")), os.path.realpath(binario)
        suya = os.path.dirname(real)
        if os.path.dirname(suya) != casa:
            suya = os.path.dirname(suya)
        orden = ["/usr/bin/sandbox-exec", "-D", f"CASA={casa}", "-D", f"SUYA={suya}", "-D", f"TMP={tmp}", "-p", _RECINTO, real, "--version"]
        entorno = {"HOME": tmp, "TMPDIR": tmp, "PATH": "/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1"}
        texto = _orden(orden, cwd=tmp, env=entorno)
        if texto is None:   # se pregunta otra vez: con el Mac cargado, una respuesta que no llega no es un motor roto
            return {"arranca": False if _no_arranca(orden, cwd=tmp, env=entorno) else None, "dice": None}
    construccion, numero = re.search(r"\(build (\d+)", texto[:4096]), _NUMERO.search(texto[:4096])
    # llama.cpp cuenta compilaciones, no versiones.
    return {"arranca": True, "dice": f"b{construccion[1]}" if construccion else numero[1] if numero else None}


def es_programa(ruta: str) -> bool:
    """Si es un programa compilado y no un guion, que corre con el nombre de quien lo interpreta."""
    try:
        with open(ruta, "rb") as f:
            return f.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")
    except OSError:
        return False


# ── Lo que está encendido ────────────────────────────────────────────────────────────────────────────────────────

def procesos() -> dict[int, dict] | None:
    """{proceso: su padre y su programa}. Solo el programa: en el resto de la orden puede ir una clave."""
    texto = _orden(["/bin/ps", "-axww", "-o", "pid=,ppid=,comm="])
    if texto is None:
        return None
    salida = {}
    for linea in texto.splitlines():
        partes = linea.split(None, 2)
        if len(partes) == 3:
            salida[int(partes[0])] = {"padre": int(partes[1]), "programa": partes[2]}
    return salida


def escuchan() -> dict[int, int] | None:
    """{puerto: proceso} de lo que atiende en este Mac."""
    texto = _orden(["/usr/sbin/lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"])
    if texto is None:
        return None
    salida, pid = {}, 0
    for linea in texto.splitlines():
        if linea[:1] == "p":
            pid = int(linea[1:])
        elif linea[:1] == "n" and (puerto := linea.rpartition(":")[2]).isdigit():
            salida.setdefault(int(puerto), pid)
    return salida


def huella(pids: list[int]) -> int | None:
    """Lo que ocupan de verdad esos procesos juntos, según `footprint`."""
    texto = _orden(["/usr/bin/footprint", "-f", "bytes", *(x for p in pids for x in ("-p", str(p)))], aunque_falle=True)
    cifras = re.findall(r"\]: \S+\s+Footprint: (\d+) B", texto or "")
    return sum(map(int, cifras)) if len(cifras) == len(pids) else None


def familia(pid: int, tabla: dict[int, dict]) -> list[int]:
    hijos = defaultdict(list)
    for p, d in tabla.items():
        hijos[d["padre"]].append(p)
    salida, pendientes = [], [pid]
    while pendientes:
        p = pendientes.pop()
        salida.append(p)
        pendientes += hijos[p]
    return salida


def responde(puerto: int, plazo: float = 2.0) -> bool:
    """Si el servicio devuelve una respuesta HTTP local; aceptar la conexión no basta."""
    try:
        with socket.create_connection(("127.0.0.1", int(puerto)), timeout=plazo) as conexion:
            conexion.settimeout(plazo)
            conexion.sendall(b"GET /health HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
            return bool(conexion.recv(1))
    except OSError:
        return False


def _puerto_de(puertos: list[int]) -> dict:
    """Quién atiende en cada uno de esos puertos, con todos sus procesos: qué programas son y cuánta memoria ocupan."""
    tabla, abiertos = procesos(), escuchan()
    if tabla is None or abiertos is None:
        return {}
    salida = {}
    for puerto in puertos:
        pid = abiertos.get(puerto)
        if pid is None:
            salida[str(puerto)] = None
        elif pid in tabla:
            suyos = familia(pid, tabla)
            salida[str(puerto)] = {"pid": pid, "programas": [tabla[p]["programa"] for p in suyos], "bytes": huella(suyos),
                                   "responde": responde(puerto)}
    return salida


_HECHA = re.compile(r"(\d\d):(\d\d):(\d\d) Done · request \d+ · input ([\d,]+) · cached ([\d,]+).*? · output ([\d,]+)(?:.*? · ([\d.]+) tok/s)?")


def mirar_registro(ruta: str, ultimos: int = 4 << 20) -> list[dict]:
    """Las peticiones que el propio motor apunta que ha servido, con sus tokens. Solo cifras: en el registro puede haber texto.
    De momento, las de Splash, que es quien dice la hora de cada una."""
    try:
        with open(ruta, "rb") as f:
            f.seek(max(0, os.fstat(f.fileno()).st_size - ultimos))
            texto = f.read().decode("utf-8", "replace")
    except OSError:
        return []
    salida = []
    for h, m, s, entrada, cache, dicho, ritmo in _HECHA.findall(texto):
        tokens = [int(x.replace(",", "")) for x in (entrada, cache, dicho)]
        salida.append({"segundo": int(h) * 3600 + int(m) * 60 + int(s), "entrada": tokens[0], "de_cache": tokens[1],
                       "salida": tokens[2], "tok_s": float(ritmo) if ritmo else None})
    return salida


def memoria_del_mac() -> dict:
    total = _orden(["/usr/sbin/sysctl", "-n", "hw.memsize"])
    return {"total": int(total) if total else None}


def main(argv: list[str]) -> int:
    casa = os.path.expanduser("~")
    if argv[:1] == ["biblioteca"] and len(argv) == 2:
        dicho = mirar_biblioteca(argv[1])
    elif argv[:1] == ["ruta"] and len(argv) == 2:
        dicho = mirar_ruta(argv[1])
    elif argv[:1] == ["version"] and len(argv) == 2:
        dicho = preguntar_version(argv[1])
    elif argv[:1] == ["registro"] and len(argv) == 2:
        dicho = mirar_registro(argv[1])
    elif argv[:1] == ["lista"] and len(argv) == 2:
        dicho = mirar_lista(*json.loads(argv[1]))
    elif argv[:1] == ["abiertos"] and len(argv) == 2:
        dicho = abiertos(json.loads(argv[1]))
    elif argv[:1] == ["puertos"] and len(argv) == 2:
        dicho = _puerto_de([int(p) for p in argv[1].split(",") if p])
    elif not argv:
        dicho = {"bibliotecas": mirar_modelos(bibliotecas(casa)), "mac": memoria_del_mac()}
    else:
        print("uso: testigo.py [biblioteca <carpeta> | ruta <ruta> | version <programa> | registro <archivo> | lista <JSON> | "
              "abiertos <JSON> | puertos <n,n>]", file=sys.stderr)
        return 2
    print(json.dumps(dicho, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
