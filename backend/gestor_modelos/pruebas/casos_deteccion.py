# portabilidad: fixture sintético — discos de mentira con archivos de pesos mínimos
"""Las formas que puede tener un modelo en el disco de un Mac, con lo que hay que contestar de cada una.

`python -m gestor_modelos.pruebas.casos_deteccion` rehace `casos_deteccion.json`, que leen las pruebas de Python y de Rust: los
dos montan el mismo disco, byte a byte, y tienen que contestar lo mismo.
"""
from __future__ import annotations

import base64
import json
import os
import struct
from pathlib import Path

JSON = Path(__file__).with_suffix(".json")
_FIJOS = {4: "I", 10: "Q"}
REV, OTRA = "a" * 40, "b" * 40


# ── Archivos mínimos ─────────────────────────────────────────────────────────────────────────────────────────────

def _texto(t: str) -> bytes:
    return struct.pack("<Q", len(t.encode())) + t.encode()


def gguf(arquitectura: str | None = "llama", clase: str | None = "model", *, trozo: tuple[int, int] | None = None, tipo: int = 0,
         tensores: int = 2, vocabulario: int = 0, tipo_archivo: int | None = None, version: int = 3,
         nombre: str | None = None) -> bytes:
    """Un GGUF entero de verdad, con sus tensores de 8 elementos (32 si van cuantizados) a cero."""
    meta = []
    if arquitectura:
        meta.append(("general.architecture", 8, _texto(arquitectura)))
        meta.append((f"{arquitectura}.context_length", 4, struct.pack("<I", 4096)))
    if clase:
        meta.append(("general.type", 8, _texto(clase)))
    if nombre:
        meta.append(("general.name", 8, _texto(nombre)))
    if tipo_archivo is not None:
        meta.append(("general.file_type", 4, struct.pack("<I", tipo_archivo)))
    if vocabulario:
        meta.append(("tokenizer.ggml.tokens", 9, struct.pack("<IQ", 8, vocabulario) + b"".join(_texto(f"t{i}") for i in range(vocabulario))))
    if trozo:
        meta += [("split.no", 4, struct.pack("<I", trozo[0])), ("split.count", 4, struct.pack("<I", trozo[1])),
                 ("split.tensors.count", 4, struct.pack("<I", 6))]
    elementos, ocupa = (8, 32) if tipo == 0 else (32, 18)
    cabeza = b"GGUF" + struct.pack("<IQQ", version, tensores, len(meta))
    cabeza += b"".join(_texto(k) + struct.pack("<I", t) + v for k, t, v in meta)
    cabeza += b"".join(_texto(f"blk.{i}.w") + struct.pack("<IQIQ", 1, elementos, tipo, i * 32) for i in range(tensores))
    cabeza += b"\0" * (-len(cabeza) % 32)
    return cabeza + b"\0" * ((tensores - 1) * 32 + ocupa if tensores else 0)


def safetensors(*nombres: str) -> bytes:
    tabla = {n: {"dtype": "F32", "shape": [2], "data_offsets": [i * 8, i * 8 + 8]} for i, n in enumerate(nombres or ("a.weight",))}
    crudo = json.dumps(tabla).encode()
    return struct.pack("<Q", len(crudo)) + crudo + b"\0" * 8 * len(tabla)


def pesos(nombre: str, cuerpo: bytes = b"x") -> bytes:
    """Un archivo de pesos entero, del formato de su nombre, con ese contenido: para las pruebas que solo necesitan que esté."""
    if nombre.lower().endswith(".gguf"):
        return gguf()
    tabla = json.dumps({"a": {"dtype": "U8", "shape": [len(cuerpo)], "data_offsets": [0, len(cuerpo)]}}).encode()
    return struct.pack("<Q", len(tabla)) + tabla + cuerpo


CHAT = json.dumps({"architectures": ["LlamaForCausalLM"], "model_type": "llama"})
BORRADOR = json.dumps({"architectures": ["LlamaDFlashDraftModel"], "model_type": "llama"})


def _indice(*archivos: str) -> str:
    return json.dumps({"weight_map": {f"capa.{i}": a for i, a in enumerate(archivos)}})


def _publica(**archivos: int) -> str:
    return json.dumps({"format_version": 1, "files": {n: {"size": t} for n, t in archivos.items()}})


# ── Discos ───────────────────────────────────────────────────────────────────────────────────────────────────────

def enlace(a: str) -> dict:
    return {"enlace": a}


def cerrada() -> dict:
    return {"carpeta": True, "modo": "000"}


def repo(nombre: str, archivos: dict[str, bytes | str], *, revision: str = REV, comun: bool = False, hub: str = "hub") -> dict:
    """Un repositorio como lo guarda `huggingface_hub`: la instantánea enlaza a los blobs y, con `comun`, estos a los del
    almacén que comparten todos los repositorios."""
    base, disco = f"{hub}/models--{nombre.replace('/', '--')}", {}
    for i, (ruta, datos) in enumerate(archivos.items()):
        huella = f"{i:02x}{len(datos):06x}".ljust(64, "c") if revision == REV else f"{i:02x}{len(datos):06x}".ljust(64, "d")
        subir = "../" * (ruta.count("/") + 2)
        disco[f"{base}/snapshots/{revision}/{ruta}"] = enlace(f"{subir}blobs/{huella}")
        if comun:
            disco[f"{base}/blobs/{huella}"] = enlace(f"../../blobs/{huella[:2]}/{huella}")
            disco[f"{hub}/blobs/{huella[:2]}/{huella}"] = datos
        else:
            disco[f"{base}/blobs/{huella}"] = datos
    return disco


def _instantanea(nombre: str, revision: str = REV, hub: str = "hub") -> str:
    return f"{hub}/models--{nombre.replace('/', '--')}/snapshots/{revision}"


def _sin(disco: dict, quitar: str) -> dict:
    """El mismo disco sin el contenido de un archivo: queda su enlace, que ya no lleva a nada."""
    destino = next(os.path.normpath(os.path.join(os.path.dirname(r), d["enlace"])) for r, d in disco.items()
                   if r.endswith(quitar) and "enlace" in d)
    return {r: d for r, d in disco.items() if r != destino}


def casos() -> list[dict]:
    lista = []

    def caso(nombre: str, disco: dict, estado: str, papel: str | None = "modelo", *, modelo: str | None = None,
             repos: list[str] | None = None, otras: list[tuple[str, str]] = ()) -> None:
        preguntas = []
        if repos:
            preguntas.append({"repositorio": repos, "estado": estado, "papel": papel})
        if modelo:
            preguntas.append({"modelo": modelo, "estado": estado})
        preguntas += [{"modelo": ruta, "estado": suyo} for ruta, suyo in otras]
        lista.append({"nombre": nombre, "disco": disco, "preguntas": preguntas})

    uno, dos = "autor/Uno-GGUF", "autor/Dos"
    aqui, alli = _instantanea(uno), _instantanea(dos)
    parte = "Uno-Q4_K_M-{:05d}-of-00003.gguf".format
    tres = {parte(i + 1): gguf(None if i else "llama", None if i else "model", trozo=(i, 3)) for i in range(3)}

    # Enteros
    caso("un GGUF en la caché con enlaces", repo(uno, {"Uno-Q4_K_M.gguf": gguf(vocabulario=40)}), "instalado", repos=[aqui],
         modelo=f"{aqui}/Uno-Q4_K_M.gguf")
    caso("el mismo GGUF en el almacén común de la caché", repo(uno, {"Uno-Q4_K_M.gguf": gguf()}, comun=True), "instalado",
         repos=[aqui], modelo=f"{aqui}/Uno-Q4_K_M.gguf")
    caso("un GGUF en tres trozos", repo(uno, tres), "instalado", repos=[aqui], modelo=f"{aqui}/{parte(1)}")
    caso("un GGUF válido sin tensores", {"modelos/sin-capas.gguf": gguf(tensores=0)}, "instalado",
         modelo="modelos/sin-capas.gguf")
    caso("un GGUF en una subcarpeta con su cuantización", repo(uno, {"Q4_K_M/uno.gguf": gguf()}), "instalado", repos=[aqui])
    caso("safetensors con su índice", repo(dos, {
        "config.json": CHAT, "model.safetensors.index.json": _indice("model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"),
        "model-00001-of-00002.safetensors": safetensors(), "model-00002-of-00002.safetensors": safetensors()}), "instalado",
         repos=[alli], modelo=alli)
    caso("un modelo de imagen con sus componentes", repo(dos, {
        "model_index.json": json.dumps({"_class_name": "Pipe", "transformer": ["diffusers", "T"], "vae": ["diffusers", "V"]}),
        "transformer/config.json": "{\"a\": 1}", "transformer/diffusion_pytorch_model.safetensors": safetensors(),
        "vae/config.json": "{\"a\": 1}", "vae/diffusion_pytorch_model.safetensors": safetensors()}), "instalado", "modelo",
         repos=[alli], modelo=alli)
    caso("un modelo de varias piezas con nombre propio", repo(dos, {
        "config.json": "{\"model_type\": \"propio\"}", "motor.safetensors": safetensors(), "puerto.safetensors": safetensors()}),
         "instalado", repos=[alli], modelo=alli)
    caso("pesos de PyTorch con su configuración", repo(dos, {"config.json": CHAT, "pytorch_model.bin": b"PK\3\4" + b"x" * 64}),
         "instalado", repos=[alli], modelo=alli)
    caso("una carpeta de la persona, con espacios, tildes y emoji", {
        "Mis modelos/Año 2026 · «el bueno» 🦙/modelo ñandú-Q8_0.gguf": gguf()}, "instalado",
         modelo="Mis modelos/Año 2026 · «el bueno» 🦙")
    caso("un archivo enlazado a otra carpeta", {"otro disco/uno.gguf": gguf(), "modelos/uno.gguf": enlace("../otro disco/uno.gguf")},
         "instalado", modelo="modelos/uno.gguf")
    caso("los trozos que comparten todas las versiones, publicados aparte", {
        **repo(uno, {"Uno-Q4_K_S-00001-of-00002.gguf": gguf(trozo=(0, 2))}),
        **repo(uno, {"comun/Uno-memoria.gguf": gguf(None, None, trozo=(1, 2))}, revision=OTRA)}, "instalado",
         repos=[aqui, _instantanea(uno, OTRA)], otras=[(aqui, "a_medias")])
    caso("un tensor más nuevo que Brida, con el tamaño que publica su repositorio", {
        **repo(uno, {"Uno.gguf": gguf(tipo=99)}), f"hub/models--autor--Uno-GGUF/trees/{REV}.json":
        _publica(**{"Uno.gguf": len(gguf(tipo=99))})}, "instalado", repos=[aqui])

    # A medias
    caso("a trozos y falta uno", repo(uno, {n: d for n, d in tres.items() if n != parte(2)}), "a_medias", repos=[aqui],
         modelo=f"{aqui}/{parte(1)}")
    alfa, beta = "Uno-Alfa-Q4_K_S-00001-of-00002.gguf", "Uno-Beta-Q4_K_S-00002-of-00002.gguf"
    caso("trozos con nombres distintos que dicen ser de modelos distintos", repo(uno, {
        alfa: gguf(trozo=(0, 2), nombre="Alfa"), beta: gguf("qwen3", "model", trozo=(1, 2), nombre="Beta")}), "a_medias", repos=[aqui],
         modelo=f"{aqui}/{alfa}", otras=[(f"{aqui}/{beta}", "a_medias")])
    caso("trozos de safetensors sin índice y falta uno", repo(dos, {
        "config.json": CHAT, "model-00001-of-00002.safetensors": safetensors()}), "a_medias", repos=[alli], modelo=alli)
    caso("el índice nombra un archivo que no está", repo(dos, {
        "config.json": CHAT, "model.safetensors.index.json": _indice("model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"),
        "model-00002-of-00002.safetensors": safetensors()}), "a_medias", repos=[alli], modelo=alli)
    caso("un enlace a un blob que ya no está", _sin(repo(uno, {"Uno-Q4_K_M.gguf": gguf()}), "Uno-Q4_K_M.gguf"), "a_medias",
         repos=[aqui], modelo=f"{aqui}/Uno-Q4_K_M.gguf")
    caso("una descarga cortada antes del primer archivo de pesos", {
        **repo(dos, {"config.json": CHAT, "tokenizer.json": "{}"}), "hub/models--autor--Dos/blobs/" + "e" * 64 + ".incomplete": b"GGUF"},
         "a_medias", None, repos=[alli], modelo=alli)
    caso("solo las piezas de un modelo que publica más", {
        **repo(dos, {"config.json": CHAT, "voz.safetensors": safetensors(), "acustica.safetensors": safetensors()}),
        f"hub/models--autor--Dos/trees/{REV}.json": _publica(**{"model-00001-of-00002.safetensors": 9, "model-00002-of-00002.safetensors": 9,
                                                              "voz.safetensors": len(safetensors())})},
         "a_medias", repos=[alli], modelo=alli)
    caso("a un modelo de imagen le falta un componente", repo(dos, {
        "model_index.json": json.dumps({"_class_name": "Pipe", "transformer": ["diffusers", "T"], "vae": ["diffusers", "V"]}),
        "transformer/config.json": "{\"a\": 1}", "vae/config.json": "{\"a\": 1}",
        "vae/diffusion_pytorch_model.safetensors": safetensors()}), "a_medias", repos=[alli], modelo=alli)
    caso("el resguardo que deja git sin bajar los pesos", {
        "modelos/dos/config.json": CHAT, "modelos/dos/model.safetensors": "version https://git-lfs.github.com/spec/v1\noid sha256:0\nsize 9\n"},
         "a_medias", modelo="modelos/dos")
    caso("un modelo a medias que trae dentro otro entero", repo(dos, {
        "config.json": CHAT, "model.safetensors.index.json": _indice("model-00001-of-00001.safetensors"),
        "codificador/config.json": CHAT, "codificador/model.safetensors": safetensors()}), "a_medias", repos=[alli], modelo=alli)

    # Dañados
    caso("un GGUF que acaba antes de tiempo", repo(uno, {"Uno.gguf": gguf()[:-8]}), "danado", repos=[aqui], modelo=f"{aqui}/Uno.gguf")
    caso("un GGUF cortado en la cabecera", {"modelos/uno.gguf": gguf(vocabulario=40)[:120]}, "danado", modelo="modelos/uno.gguf")
    caso("un GGUF que no lo es", {"modelos/uno.gguf": b"<html>404</html>" * 8}, "danado", modelo="modelos/uno.gguf")
    caso("un archivo vacío", {"modelos/uno.gguf": b""}, "danado", modelo="modelos/uno.gguf")
    caso("safetensors que acaba antes de tiempo", {"modelos/dos/config.json": CHAT, "modelos/dos/model.safetensors": safetensors()[:-1]},
         "danado", modelo="modelos/dos")
    caso("safetensors con la cabecera estropeada", {"modelos/dos/config.json": CHAT, "modelos/dos/model.safetensors": b"\xff" * 80},
         "danado", modelo="modelos/dos")
    caso("un trozo dañado estropea el modelo", repo(uno, {**tres, parte(3): b"GGUF"}), "danado", repos=[aqui], modelo=f"{aqui}/{parte(1)}")
    caso("un archivo con otro tamaño que el publicado", {
        **repo(dos, {"config.json": CHAT, "model.safetensors": safetensors()}),
        f"hub/models--autor--Dos/trees/{REV}.json": _publica(**{"model.safetensors": 4096})}, "danado", repos=[alli])

    # Varias copias
    caso("dos versiones a la vez, una a medias", {
        **repo(dos, {"config.json": CHAT, "model-00001-of-00002.safetensors": safetensors()}),
        **repo(dos, {"config.json": CHAT, "model.safetensors": safetensors()}, revision=OTRA)}, "instalado",
         repos=[alli, _instantanea(dos, OTRA)], otras=[(alli, "a_medias"), (_instantanea(dos, OTRA), "instalado")])
    caso("el mismo modelo en dos bibliotecas, una dañada", {
        **repo(uno, {"Uno.gguf": gguf()[:-8]}), **repo(uno, {"Uno.gguf": gguf()}, hub="otra")}, "instalado",
         repos=[aqui, _instantanea(uno, hub="otra")])

    # Lo que no es un modelo
    caso("solo el proyector de visión", repo(uno, {"mmproj-Uno-F16.gguf": gguf("clip", "mmproj")}), "no_instalado", "vision",
         repos=[aqui], modelo=aqui)
    caso("solo un proyector sin mmproj en el nombre", repo(uno, {"vision.gguf": gguf("clip", "mmproj")}), "no_instalado", "vision", repos=[aqui])
    caso("una matriz de importancia con arquitectura de modelo", repo(uno, {"matriz-Uno.gguf": gguf("llama", "imatrix")}),
         "no_instalado", "pieza", repos=[aqui], modelo=aqui)
    caso("solo una LoRA en GGUF, con la arquitectura de su modelo", repo(uno, {"sin-censura.gguf": gguf("llama", "adapter")}),
         "no_instalado", "adaptador", repos=[aqui])
    caso("solo una LoRA en safetensors", repo(dos, {"adapter_config.json": "{\"r\": 8}", "adapter_model.safetensors": safetensors("x.lora_A.weight")}),
         "no_instalado", "adaptador", repos=[alli], modelo=alli)
    caso("solo una LoRA suelta, sin su configuración", repo(dos, {"config.json": CHAT, "estilo.safetensors": safetensors("x.lora_down.weight", "x.alpha")}),
         "no_instalado", "adaptador", repos=[alli])
    caso("solo el borrador, en GGUF", repo(uno, {"dflash-Uno-Q4_K.gguf": gguf("dflash")}), "no_instalado", "borrador", repos=[aqui])
    caso("solo el borrador, en safetensors", repo(dos, {"config.json": BORRADOR, "model.safetensors": safetensors()}), "no_instalado",
         "borrador", repos=[alli], modelo=alli)
    caso("solo el tokenizador", repo(dos, {"config.json": CHAT, "tokenizer.json": "{}", "tokenizer.model": "x"}), "no_instalado", None,
         repos=[alli], modelo=alli)
    caso("solo el vocabulario, en GGUF", repo(uno, {"ggml-vocab-uno.gguf": gguf(tensores=0, vocabulario=8)}), "no_instalado", "pieza", repos=[aqui])
    caso("una carpeta vacía", {"modelos/vacia": {"carpeta": True}}, "no_instalado", modelo="modelos/vacia")
    caso("una ruta que no existe", {"modelos": {"carpeta": True}}, "no_instalado", modelo="modelos/nada.gguf")
    caso("un modelo que se llama como un borrador y no lo es", repo(uno, {"Draft-Writer-7B-Q4_K_M.gguf": gguf()}), "instalado", repos=[aqui])

    # Lo que no se puede mirar
    caso("un tensor más nuevo que Brida", {"modelos/uno.gguf": gguf(tipo=99)}, "no_se_sabe", modelo="modelos/uno.gguf")
    caso("una carpeta sin permiso", {"modelos/cerrada": cerrada()}, "no_se_sabe", modelo="modelos/cerrada")
    caso("un archivo sin permiso", {"modelos/dos/config.json": CHAT, "modelos/dos/model.safetensors": {"b64": "", "modo": "000"}},
         "no_se_sabe", modelo="modelos/dos")
    caso("una copia que no se deja leer y otra entera", {
        "hub/models--autor--Dos/snapshots/" + REV: cerrada(), **repo(dos, {"config.json": CHAT, "model.safetensors": safetensors()}, hub="otra")},
         "instalado", repos=[alli, _instantanea(dos, hub="otra")], otras=[(alli, "no_se_sabe")])
    caso("enlaces que dan vueltas", {"modelos/a.gguf": enlace("b.gguf"), "modelos/b.gguf": enlace("a.gguf")}, "no_se_sabe",
         modelo="modelos/a.gguf")

    # Treinta escenarios adicionales con el mismo resultado exigido a Python y Rust.
    extras = (
        ("extensión GGUF en mayúsculas", {"modelos/MODELO.GGUF": gguf()}, "instalado", "modelos/MODELO.GGUF"),
        ("ruta Unicode compuesta", {"Mis modelos/Año/Modelo.gguf": gguf()}, "instalado", "Mis modelos/Año/Modelo.gguf"),
        ("ruta Unicode descompuesta", {"Mis modelos/Año/Modelo.gguf": gguf()}, "instalado", "Mis modelos/Año/Modelo.gguf"),
        ("ruta con signos y espacios", {"Modelos [privados] + local/uno #1.gguf": gguf()}, "instalado", "Modelos [privados] + local/uno #1.gguf"),
        ("ruta con emoji", {"Modelos/🦙-uno.gguf": gguf()}, "instalado", "Modelos/🦙-uno.gguf"),
        ("ocho carpetas antes del peso", {"a/b/c/d/e/f/g/h/uno.gguf": gguf()}, "instalado", "a/b/c/d/e/f/g/h/uno.gguf"),
        ("archivo de pesos de solo lectura", {"solo-lectura/uno.gguf": {"b64": base64.b64encode(gguf()).decode(), "modo": "0444"}},
         "instalado", "solo-lectura/uno.gguf"),
        ("biblioteca de solo lectura", {"solo-lectura": {"carpeta": True, "modo": "0555"}, "solo-lectura/uno.gguf": gguf()},
         "instalado", "solo-lectura/uno.gguf"),
        ("enlace relativo directo al peso", {"modelos/uno.gguf": enlace("../real/uno.gguf"), "real/uno.gguf": gguf()},
         "instalado", "modelos/uno.gguf"),
        ("cadena de dos enlaces al peso", {"modelos/final.gguf": enlace("medio.gguf"), "modelos/medio.gguf": enlace("../real.gguf"),
                                             "real.gguf": gguf()}, "instalado", "modelos/final.gguf"),
        ("enlace a peso que ya no existe", {"modelos/ausente.gguf": enlace("../no-existe.gguf")}, "a_medias", "modelos/ausente.gguf"),
        ("dos enlaces al mismo archivo", {"real.gguf": gguf(), "alias.gguf": enlace("real.gguf")}, "instalado", "alias.gguf"),
        ("tipo GGUF distinto del nombre", {"Q8_0.gguf": gguf(tipo_archivo=12)}, "instalado", "Q8_0.gguf"),
        ("cabecera GGUF de versión uno", {"v1.gguf": gguf(version=1)}, "instalado", "v1.gguf"),
        ("cabecera GGUF de versión dos", {"v2.gguf": gguf(version=2)}, "instalado", "v2.gguf"),
        ("versión GGUF anterior a la especificación", {"v0.gguf": gguf(version=0)}, "danado", "v0.gguf"),
        ("versión GGUF futura desconocida", {"v4.gguf": gguf(version=4)}, "danado", "v4.gguf"),
        ("tipo de tensor que Brida aún no conoce", {"nuevo.gguf": gguf(tipo=99)}, "no_se_sabe", "nuevo.gguf"),
        ("GGUF sin etiqueta de tipo de modelo", {"sin-tipo.gguf": gguf(clase=None)}, "instalado", "sin-tipo.gguf"),
        ("GGUF sin vocabulario serializado", {"sin-vocabulario.gguf": gguf()}, "instalado", "sin-vocabulario.gguf"),
        ("GGUF con vocabulario corto", {"vocab.gguf": gguf(vocabulario=128)}, "instalado", "vocab.gguf"),
        ("cabecera GGUF con magic de otro formato", {"no-gguf.gguf": b"NOPE" + gguf()[4:]}, "danado", "no-gguf.gguf"),
        ("cabecera GGUF cortada tras magic", {"cortado.gguf": gguf()[:4]}, "danado", "cortado.gguf"),
        ("cabecera GGUF cortada en sus metadatos", {"metadatos.gguf": gguf()[:48]}, "danado", "metadatos.gguf"),
        ("datos GGUF cortados en el último byte", {"ultimo-byte.gguf": gguf()[:-1]}, "danado", "ultimo-byte.gguf"),
        ("safetensors con varios nombres Unicode", {"modelo/config.json": CHAT, "modelo/model.safetensors": safetensors("ñ.weight", "🦙.weight")},
         "instalado", "modelo"),
        ("safetensors con extensión en mayúsculas", {"modelo/config.json": CHAT, "modelo/model.SAFETENSORS": safetensors()},
         "instalado", "modelo"),
        ("safetensors con JSON imposible", {"modelo/config.json": CHAT, "modelo/model.safetensors": b"{}"}, "danado", "modelo"),
        ("safetensors sin ningún tensor", {"modelo/config.json": CHAT, "modelo/model.safetensors": struct.pack("<Q", 2) + b"{}"},
         "danado", "modelo"),
        ("archivo de sufijo GGUF que no es peso", {"modelo.gguf.tmp": gguf()}, "no_instalado", "modelo.gguf"),
        ("dos modelos enteros con el mismo nombre visible", {"uno/Modelo.gguf": gguf(), "dos/Modelo.gguf": gguf()},
         "instalado", "uno/Modelo.gguf"),
    )
    for nombre, disco, estado, modelo in extras:
        caso(f"Mac adicional: {nombre}", disco, estado, modelo=modelo)
    return lista


def _guardable(contenido) -> dict:
    if isinstance(contenido, dict):
        return contenido
    crudo = contenido.encode() if isinstance(contenido, str) else contenido
    return {"b64": base64.b64encode(crudo).decode()}


def documento() -> str:
    return json.dumps([{**c, "disco": {r: _guardable(d) for r, d in c["disco"].items()}} for c in casos()], ensure_ascii=False,
                      indent=1) + "\n"


def montar(raiz: str, disco: dict[str, dict]) -> None:
    """Crea en `raiz` el disco de un caso, como lo guarda el JSON."""
    cerrar = []
    for ruta, que in disco.items():
        completa = os.path.join(raiz, ruta)
        os.makedirs(completa if que.get("carpeta") else os.path.dirname(completa), exist_ok=True)
        if "enlace" in que:
            os.symlink(que["enlace"], completa)
        elif not que.get("carpeta"):
            Path(completa).write_bytes(base64.b64decode(que["b64"]))
        if "modo" in que:
            cerrar.append((completa, int(que["modo"], 8)))
    for completa, modo in cerrar:
        os.chmod(completa, modo)


def abrir(raiz: str, disco: dict[str, dict]) -> None:
    """Devuelve los permisos, para que la carpeta temporal se pueda borrar."""
    for ruta, que in disco.items():
        if "modo" in que:
            os.chmod(os.path.join(raiz, ruta), 0o700)


if __name__ == "__main__":
    JSON.write_text(documento(), encoding="utf-8")
