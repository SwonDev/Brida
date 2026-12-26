"""Receta v1: cómo se ejecuta un modelo, descrita como datos y nunca como órdenes.

Una receta fija qué archivos forman el modelo (revisión y hashes), qué motor de `motores.json` lo ejecuta y con qué
tarea, qué recibe y qué devuelve, y sus límites. El esquema es cerrado: lo que no se conoce se rechaza. La confianza, la
prueba de humo y el estado los escribe Brida; una propuesta que los traiga se rechaza.

El almacén guarda un archivo por receta. Una receta dañada se devuelve aparte, con su motivo, y no oculta las demás.
La cuarentena no vive en la receta sino en un registro ligado al modelo: ni cambiar de tarea, ni dañar el archivo, ni
publicar el mismo código con otro nombre la levantan.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import time

from . import idioma, rutas, tareas_transformers, util
from .hf_tareas import TAREAS_HF

VERSION = 1
ESTADOS = ("candidata", "verificada", "fallida", "cuarentena")
ESTADOS_HUMO = ("pendiente", "superada", "fallida")
ORIGENES_CONFIANZA = ("formato", "codigo_del_repositorio")
TIPOS_ENTRADA = ("texto", "lista_textos", "mensajes", "imagen", "audio", "video", "tabla")
TIPOS_SALIDA = ("texto", "etiquetas", "entidades", "regiones", "imagen", "audio", "video", "modelo_3d", "tabla", "vector",
                "eventos")
MAX_RECETA_BYTES = 2 << 20
MAX_ARCHIVOS = 2000
# Formatos que solo llevan datos. Cualquier otro puede ejecutar código al abrirse y hay que declararlo como código.
FORMATOS_DE_DATOS = (".safetensors", ".gguf", ".json", ".jsonl", ".txt", ".jinja", ".md", ".yaml", ".yml", ".model", ".spm",
                     ".tiktoken", ".png", ".jpg", ".jpeg", ".webp", ".wav", ".flac")

CAMPOS = ("version", "modelo", "ejecutor", "entradas", "salidas", "limites", "dependencias")
CAMPOS_DE_BRIDA = ("confianza", "humo", "estado", "actualizada")
_LIMITES = {"memoria_gib": (0.1, 1024.0), "plazo_s": (5, 7200), "entrada_bytes": (1, 2 << 30), "salida_bytes": (1, 2 << 30)}
_CLAVES_DE_ORDEN = frozenset({"orden", "ordenes", "comando", "comandos", "command", "cmd", "shell", "script", "args", "argv",
                              "argumentos", "entorno", "env", "exec"})
_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}\Z")
_REVISION = re.compile(r"[0-9a-f]{40}\Z")
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")
_TAREA = re.compile(r"[a-z0-9][a-z0-9-]{1,60}\Z")
_NOMBRE = re.compile(r"[a-z][a-z0-9_]{0,40}\Z")
_MIME = re.compile(r"[a-z]+/[a-z0-9.+-]{1,60}\Z")
_PAQUETE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,80}\Z")
_VERSION_PAQUETE = re.compile(r"[0-9][A-Za-z0-9.+!-]{0,40}\Z")
_ID = re.compile(r"[a-z0-9][a-z0-9._-]{2,200}\Z")


class RecetaInvalida(ValueError):
    """Motivo legible, código estable y el campo que falla."""

    def __init__(self, codigo: str, campo: str = "", **valores):
        self.codigo, self.campo = codigo, campo
        super().__init__(idioma.texto(f"receta_{codigo}", campo=campo, **{k: str(v)[:120] for k, v in valores.items()}))


def _objeto(valor, campo: str, obligatorios: tuple[str, ...], opcionales: tuple[str, ...] = ()) -> dict:
    if not isinstance(valor, dict):
        raise RecetaInvalida("no_es_objeto", campo)
    for clave in valor:
        if clave not in obligatorios and clave not in opcionales:
            nombre = f"{campo}.{clave}" if campo else str(clave)
            raise RecetaInvalida("orden_de_shell" if str(clave).lower() in _CLAVES_DE_ORDEN else "campo_desconocido", nombre)
    for clave in obligatorios:
        if clave not in valor:
            raise RecetaInvalida("falta_campo", f"{campo}.{clave}" if campo else clave)
    return valor


def _cadena(valor, campo: str, patron: re.Pattern, codigo: str = "valor_no_valido") -> str:
    if not isinstance(valor, str) or not patron.match(valor):
        raise RecetaInvalida(codigo, campo, valor=valor)
    return valor


def _lista(valor, campo: str, minimo: int, maximo: int) -> list:
    if not isinstance(valor, list) or not minimo <= len(valor) <= maximo:
        raise RecetaInvalida("lista_no_valida", campo, minimo=minimo, maximo=maximo)
    return valor


def _numero(valor, campo: str, minimo, maximo):
    if isinstance(valor, bool) or not isinstance(valor, (int, float)) or not minimo <= valor <= maximo:
        raise RecetaInvalida("numero_fuera_de_rango", campo, minimo=minimo, maximo=maximo)
    return valor


def _texto_o_nada(valor, campo: str, maximo: int = 200):
    if valor is not None and (not isinstance(valor, str) or len(valor) > maximo or not valor.isprintable()):
        raise RecetaInvalida("valor_no_valido", campo, valor=valor)
    return valor


def ruta_relativa(valor, campo: str) -> str:
    """Una ruta dentro de la carpeta del modelo: relativa, normalizada y sin `..`."""
    if (not isinstance(valor, str) or not valor or len(valor) > 400 or "\\" in valor or not valor.isprintable()
            or os.path.isabs(valor) or valor.startswith("~") or os.path.normpath(valor) != valor
            or valor.split("/")[0] in ("..", ".")):
        raise RecetaInvalida("ruta_fuera", campo, valor=valor)
    return valor


def _archivos(valor, campo: str) -> None:
    vistos = set()
    for i, archivo in enumerate(_lista(valor, campo, 1, MAX_ARCHIVOS)):
        aqui = f"{campo}[{i}]"
        _objeto(archivo, aqui, ("ruta", "sha256", "bytes"))
        ruta = ruta_relativa(archivo["ruta"], f"{aqui}.ruta")
        if ruta in vistos:
            raise RecetaInvalida("repetido", f"{aqui}.ruta", valor=ruta)
        vistos.add(ruta)
        _cadena(archivo["sha256"], f"{aqui}.sha256", _SHA256, "hash_mal_formado")
        _numero(archivo["bytes"], f"{aqui}.bytes", 0, 1 << 44)


def _puertos(valor, campo: str, tipos: tuple[str, ...]) -> None:
    vistos = set()
    for i, puerto in enumerate(_lista(valor, campo, 1, 8)):
        aqui = f"{campo}[{i}]"
        _objeto(puerto, aqui, ("nombre", "tipo"), ("obligatoria", "formatos", "maximo"))
        nombre = _cadena(puerto["nombre"], f"{aqui}.nombre", _NOMBRE)
        if nombre in vistos:
            raise RecetaInvalida("repetido", f"{aqui}.nombre", valor=nombre)
        vistos.add(nombre)
        if puerto["tipo"] not in tipos:
            raise RecetaInvalida("valor_no_valido", f"{aqui}.tipo", valor=puerto["tipo"])
        if not isinstance(puerto.get("obligatoria", True), bool):
            raise RecetaInvalida("valor_no_valido", f"{aqui}.obligatoria", valor=puerto["obligatoria"])
        for j, formato in enumerate(_lista(puerto.get("formatos", []), f"{aqui}.formatos", 0, 12)):
            _cadena(formato, f"{aqui}.formatos[{j}]", _MIME)
        if "maximo" in puerto:
            _numero(puerto["maximo"], f"{aqui}.maximo", 1, 2 << 30)


def _dependencias(valor) -> None:
    for i, dependencia in enumerate(_lista(valor, "dependencias", 0, 200)):
        aqui = f"dependencias[{i}]"
        _objeto(dependencia, aqui, ("paquete", "version"), ("sha256",))
        paquete = _cadena(dependencia["paquete"], f"{aqui}.paquete", _PAQUETE)
        _cadena(dependencia["version"], f"{aqui}.version", _VERSION_PAQUETE)
        if not dependencia.get("sha256"):
            raise RecetaInvalida("dependencia_sin_hash", aqui, valor=paquete)
        for j, digest in enumerate(_lista(dependencia["sha256"], f"{aqui}.sha256", 1, 200)):
            _cadena(digest, f"{aqui}.sha256[{j}]", _SHA256, "hash_mal_formado")


def _ejecutor(valor, motores_conocidos) -> None:
    _objeto(valor, "ejecutor", ("motor", "tarea"), ("licencia",))
    motor = valor["motor"]
    if not isinstance(motor, str) or re.search(r"[\s/;|&$`<>]", motor):
        raise RecetaInvalida("orden_de_shell", "ejecutor.motor")
    if motor not in motores_conocidos:
        raise RecetaInvalida("ejecutor_inexistente", "ejecutor.motor", valor=motor)
    tarea = _cadena(valor["tarea"], "ejecutor.tarea", _TAREA)
    if tarea not in (tareas_transformers.TAREAS if motor == tareas_transformers.MOTOR else TAREAS_HF):
        raise RecetaInvalida("valor_no_valido", "ejecutor.tarea", valor=tarea)
    _texto_o_nada(valor.get("licencia"), "ejecutor.licencia")


def _motores_conocidos() -> set[str]:
    from . import motores

    return set(motores.registro())


def validar(propuesta, *, motores_conocidos=None) -> dict:
    """Comprueba una propuesta de receta y la devuelve. Lanza `RecetaInvalida` con el motivo."""
    for campo in CAMPOS_DE_BRIDA:
        if isinstance(propuesta, dict) and campo in propuesta:
            raise RecetaInvalida("campo_de_brida", campo)
    _objeto(propuesta, "", CAMPOS)
    if propuesta["version"] != VERSION or isinstance(propuesta["version"], bool):
        raise RecetaInvalida("version_no_admitida", "version", valor=propuesta["version"])
    modelo = _objeto(propuesta["modelo"], "modelo", ("repo", "revision", "archivos"), ("licencia",))
    _cadena(modelo["repo"], "modelo.repo", _REPO)
    _cadena(modelo["revision"], "modelo.revision", _REVISION, "hash_mal_formado")
    _texto_o_nada(modelo.get("licencia"), "modelo.licencia")
    _archivos(modelo["archivos"], "modelo.archivos")
    _ejecutor(propuesta["ejecutor"], _motores_conocidos() if motores_conocidos is None else motores_conocidos)
    _puertos(propuesta["entradas"], "entradas", TIPOS_ENTRADA)
    _puertos(propuesta["salidas"], "salidas", TIPOS_SALIDA)
    limites = _objeto(propuesta["limites"], "limites", tuple(_LIMITES))
    for nombre, (minimo, maximo) in _LIMITES.items():
        _numero(limites[nombre], f"limites.{nombre}", minimo, maximo)
    _dependencias(propuesta["dependencias"])
    return propuesta


def _exigir_codigo_declarado(archivos: list[dict], codigo: list[dict]) -> None:
    declarados = {(c["ruta"], c["sha256"]) for c in codigo}
    for archivo in archivos:
        if not es_dato(archivo["ruta"]) and (archivo["ruta"], archivo["sha256"]) not in declarados:
            raise RecetaInvalida("codigo_sin_declarar", "modelo.archivos", valor=archivo["ruta"])


def huella(documento: dict) -> str:
    """Identifica lo que se prueba: la receta y su confianza, sin el estado ni la fecha."""
    datos = {k: documento[k] for k in (*CAMPOS, "confianza")}
    return hashlib.sha256(json.dumps(datos, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


def _validar_guardada(documento, motores_conocidos) -> dict:
    """La receta tal como la guarda Brida: la propuesta más los campos que solo escribe ella."""
    _objeto(documento, "", (*CAMPOS, *CAMPOS_DE_BRIDA))
    validar({k: documento[k] for k in CAMPOS}, motores_conocidos=motores_conocidos)
    if documento["estado"] not in ESTADOS:
        raise RecetaInvalida("valor_no_valido", "estado", valor=documento["estado"])
    humo = _objeto(documento["humo"], "humo", ("estado",), ("fecha", "version_motor", "dispositivo", "motivo"))
    if humo["estado"] not in ESTADOS_HUMO:
        raise RecetaInvalida("valor_no_valido", "humo.estado", valor=humo["estado"])
    confianza = _objeto(documento["confianza"], "confianza", ("origen", "codigo"))
    if confianza["origen"] not in ORIGENES_CONFIANZA:
        raise RecetaInvalida("valor_no_valido", "confianza.origen", valor=confianza["origen"])
    if confianza["codigo"]:
        _archivos(confianza["codigo"], "confianza.codigo")
    elif confianza["codigo"] != []:
        raise RecetaInvalida("lista_no_valida", "confianza.codigo", minimo=0, maximo=MAX_ARCHIVOS)
    if confianza["origen"] != ("codigo_del_repositorio" if confianza["codigo"] else "formato"):
        raise RecetaInvalida("valor_no_valido", "confianza.origen", valor=confianza["origen"])
    _exigir_codigo_declarado(documento["modelo"]["archivos"], confianza["codigo"])
    return documento


def identificador(receta: dict) -> str:
    """Un modelo, una revisión y una tarea: una receta."""
    modelo = receta["modelo"]
    crudo = f"{modelo['repo'].replace('/', '--')}--{modelo['revision'][:12]}--{receta['ejecutor']['tarea']}"
    return re.sub(r"[^a-z0-9._-]", "-", crudo.lower())


def _carpeta() -> str:
    return rutas.estado("recetas-modelo")


def _escritura() -> util.cerrojo:
    return util.cerrojo(os.path.join(_carpeta(), ".cerrojo"))


def _ruta(ident: str) -> str:
    if not isinstance(ident, str) or not _ID.match(ident) or ".." in ident:
        raise RecetaInvalida("identificador", "id", valor=ident)
    return os.path.join(_carpeta(), f"{ident}.json")


def _ruta_cuarentena() -> str:
    return rutas.estado("modelos-en-cuarentena.json")


def _cuarentena() -> dict[str, list[str]]:
    """`{repo@revisión: hashes de su código}`. Un registro que no se entiende no equivale a «nada en cuarentena»."""
    ruta = _ruta_cuarentena()
    if not os.path.lexists(ruta):
        return {}
    datos = util.leer_json(ruta, None)
    if not isinstance(datos, dict) or not all(isinstance(x, list) for x in datos.values()):
        raise RecetaInvalida("cuarentena_ilegible")
    return datos


def es_dato(ruta: str) -> bool:
    return ruta.lower().endswith(FORMATOS_DE_DATOS)


def _huellas_de_modelo(documento: dict) -> tuple[str, set[str]]:
    """El modelo y los hashes de su código. Los pesos y un archivo vacío los comparten modelos que no tienen culpa."""
    modelo = documento["modelo"]
    return (f"{modelo['repo'].lower()}@{modelo['revision']}",
            {a["sha256"] for a in modelo["archivos"] if not es_dato(a["ruta"]) and a["bytes"]})


def _coincide(documento: dict, cuarentena: dict[str, list[str]]) -> bool:
    clave, hashes = _huellas_de_modelo(documento)
    return any(c == clave or hashes & set(vistos) for c, vistos in cuarentena.items())


def _leer_archivo(ruta: str, motores_conocidos, cuarentena: dict[str, list[str]]) -> dict:
    try:
        with open(ruta, "rb") as f:
            crudo = f.read(MAX_RECETA_BYTES + 1)
        documento = json.loads(crudo) if len(crudo) <= MAX_RECETA_BYTES else None
    except (OSError, ValueError, RecursionError):   # también un número con más cifras de las que lee Python
        raise RecetaInvalida("ilegible", "receta") from None
    if len(crudo) > MAX_RECETA_BYTES:
        raise RecetaInvalida("demasiado_grande", "receta", maximo=MAX_RECETA_BYTES)
    _validar_guardada(documento, motores_conocidos)
    if identificador(documento) != os.path.basename(ruta)[:-len(".json")]:
        raise RecetaInvalida("nombre_distinto", "receta")
    if _coincide(documento, cuarentena):
        documento["estado"] = "cuarentena"
    return documento


def leer(ident: str) -> dict | None:
    """La receta guardada, o None si no existe. Una dañada lanza `RecetaInvalida`."""
    ruta = _ruta(ident)
    return _leer_archivo(ruta, _motores_conocidos(), _cuarentena()) if os.path.lexists(ruta) else None


def listar() -> dict:
    """`{"recetas": {id: receta}, "danadas": [{"id", "motivo"}]}`: una dañada no oculta las demás."""
    recetas, danadas = {}, []
    try:
        nombres = sorted(n for n in os.listdir(_carpeta()) if n.endswith(".json"))
    except FileNotFoundError:
        nombres = []
    conocidos, cuarentena = (_motores_conocidos(), _cuarentena()) if nombres else (set(), {})
    for nombre in nombres:
        ident = nombre[:-len(".json")]
        try:
            recetas[ident] = _leer_archivo(os.path.join(_carpeta(), nombre), conocidos, cuarentena)
        except RecetaInvalida as error:
            danadas.append({"id": ident, "motivo": str(error)})
    return {"recetas": recetas, "danadas": danadas}


def guardar(propuesta: dict, *, codigo: list[dict] | None = None) -> str:
    """Guarda una propuesta válida como candidata y devuelve su id. Si ya existe con los mismos datos y el mismo
    código, conserva su prueba y su estado."""
    validar(propuesta)
    codigo = list(codigo or [])
    ident = identificador(propuesta)
    documento = {**propuesta, "estado": "candidata", "humo": {"estado": "pendiente"}, "actualizada": round(time.time()),
                 "confianza": {"origen": "codigo_del_repositorio" if codigo else "formato", "codigo": codigo}}
    _validar_guardada(documento, {propuesta["ejecutor"]["motor"]})
    with _escritura():
        try:
            previa = leer(ident)
        except RecetaInvalida:
            previa = None
        if previa and huella(previa) == huella(documento):
            return ident
        util.guardar_json(_ruta(ident), documento)
    return ident


def _cambiar(ident: str, admite=lambda documento: True, **campos) -> dict | None:
    with _escritura():
        documento = leer(ident)
        if documento is None or not admite(documento):
            return None
        documento.update(campos, actualizada=round(time.time()))
        _validar_guardada(documento, _motores_conocidos())
        util.guardar_json(_ruta(ident), documento)
    return documento


def anotar_humo(ident: str, probada: str, *, superada: bool, version_motor: str | None = None,
                dispositivo: str | None = None, motivo: str | None = None) -> dict | None:
    """El resultado de la prueba decide el estado: verificada o fallida. `probada` es la `huella` de la receta que se
    ejecutó: si la guardada ya es otra o está en cuarentena, el resultado no le corresponde y se descarta."""
    humo = {"estado": "superada" if superada else "fallida", "fecha": round(time.time()), "version_motor": version_motor,
            "dispositivo": dispositivo, "motivo": motivo}
    return _cambiar(ident, lambda d: huella(d) == probada and d["estado"] != "cuarentena",
                    humo={k: v for k, v in humo.items() if v is not None}, estado="verificada" if superada else "fallida")


def poner_en_cuarentena(ident: str) -> dict | None:
    """Aparta el modelo: ninguna receta de esa revisión, ni con ese código, vuelve a valer hasta levantarla."""
    with _escritura():
        documento = leer(ident)
        if documento is None:
            return None
        clave, hashes = _huellas_de_modelo(documento)
        util.guardar_json(_ruta_cuarentena(), {**_cuarentena(), clave: sorted(hashes)})
        return leer(ident)


def levantar_cuarentena(propuesta: dict) -> None:
    """Levanta la de este modelo y la de su código. Los demás modelos apartados siguen estándolo."""
    clave, hashes = _huellas_de_modelo(propuesta)
    with _escritura():
        util.guardar_json(_ruta_cuarentena(), {c: [h for h in vistos if h not in hashes]
                                               for c, vistos in _cuarentena().items() if c != clave})


def en_cuarentena(propuesta: dict) -> bool:
    return _coincide(propuesta, _cuarentena())
