"""Qué modelos de la caché de Hugging Face se pueden ejecutar, con qué motor y, si no se puede, por qué.

Un modelo con motor habitual (chat, imagen, voz…) se usa con él. Para los demás, Brida deriva una receta de los archivos
que hay en disco y la ejecuta el motor `transformers`. No descarga nada, no abre pesos y no ejecuta código del modelo: el
que lo necesita queda a la espera de que una persona lo autorice para esa revisión y esos archivos exactos. Lo que no es
dato ni se puede leer (una biblioteca compilada, unos pesos en pickle) no se autoriza: el recinto no deja abrirlo.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
from dataclasses import dataclass

from . import (artefactos, bibliotecas, cache_hf, codigo_modelo, firmas, funciones_brida, hf, hf_tareas, idioma, motores, pesos_estado,
               receta_modelo, rutas, tareas_transformers as tareas, util)
from .almacenamiento_config import inaccesible

MOTOR = tareas.MOTOR
ACCION_CODIGO = "modelo.autorizar_codigo"
PLAZO_S = 900
SALIDA_BYTES = 256 << 20
OTRO_FORMATO_BYTES = 20 << 20   # una configuración o un tokenizador no pesan tanto
_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}\Z")
_CONFIGURACIONES = ("config.json", "tokenizer_config.json", "processor_config.json", "preprocessor_config.json",
                    "video_preprocessor_config.json")
_PESOS_INSEGUROS = (".bin", ".pt", ".pth", ".ckpt", ".pkl", ".h5", ".msgpack")
MAX_CODIGO = 4 << 20
_FIRMAS = {".gguf": b"GGUF", ".png": b"\x89PNG", ".jpg": b"\xff\xd8\xff", ".jpeg": b"\xff\xd8\xff", ".webp": b"RIFF",
           ".wav": b"RIFF", ".flac": b"fLaC"}
# Lo que acompaña al código sin serlo. No se enseña, y por eso el recinto tampoco deja abrirlo.
_SIN_CODIGO = frozenset({".gitattributes", ".gitignore", "license", "licence", "notice", "readme", "authors"})
_PESOS = (".safetensors", ".gguf")
_FALTAN_PESOS = frozenset({"sin_pesos", "sin_pesos_con_piezas", "incompleto"})   # se arregla descargándolo
_LE_FALTA = {pesos_estado.A_MEDIAS: "incompleto", pesos_estado.DANADO: "danado"}
_NO_SE_CARGAN = (".md", ".png", ".jpg", ".jpeg", ".webp", ".wav", ".flac")


class NoEjecutable(ValueError):
    """Motivo legible por el que Brida no puede ejecutar el modelo."""

    def __init__(self, codigo: str, *, mensaje: str | None = None, **valores):
        self.codigo = codigo
        super().__init__(mensaje or idioma.texto(f"ejecucion_{codigo}", **valores))


def carpeta_repo(repo: str) -> str:
    if not isinstance(repo, str) or not _REPO.match(repo) or ".." in repo:
        raise NoEjecutable("repo_no_valido")
    return bibliotecas.repositorio(repo)


def instantanea(repo: str) -> tuple[str, str]:
    """(carpeta, revisión) de la copia local que usaría `huggingface_hub`."""
    base = carpeta_repo(repo)
    if inaccesible(base):
        raise NoEjecutable("almacenamiento")
    from .generar import REVISION, _revisiones_de_cache

    snapshots = os.path.join(base, "snapshots")
    revisiones = [r for r in _revisiones_de_cache(base, snapshots) if REVISION.fullmatch(r)]
    if not revisiones:
        raise NoEjecutable("no_esta")
    principal = ""
    try:
        with open(os.path.join(base, "refs", "main"), encoding="utf-8") as f:
            principal = f.read(64).strip()
    except OSError:
        pass
    revision = principal if principal in revisiones else max(
        revisiones, key=lambda r: os.stat(os.path.join(snapshots, r)).st_mtime)
    return os.path.join(snapshots, revision), revision


def _archivos_de(carpeta: str, repo: str) -> list[str]:
    """Rutas relativas de la instantánea. Un enlace que no lleva a un blob de este modelo la descarta entera."""
    res = []
    for actual, carpetas, nombres in os.walk(carpeta):
        carpetas.sort()
        # `os.walk` no entra en una carpeta enlazada: lo que tuviera dentro no se vería.
        if enlazada := next((c for c in carpetas if os.path.islink(os.path.join(actual, c))), None):
            raise NoEjecutable("enlace_fuera", archivo=os.path.relpath(os.path.join(actual, enlazada), carpeta))
        for nombre in sorted(nombres):
            ruta = os.path.join(actual, nombre)
            real = cache_hf.real_de_instantanea(ruta, carpeta_repo(repo))
            if real is None:
                raise NoEjecutable("enlace_fuera", archivo=os.path.relpath(ruta, carpeta))
            if not os.path.isfile(real):
                raise NoEjecutable("incompleto")
            res.append(os.path.relpath(ruta, carpeta))
            if len(res) > receta_modelo.MAX_ARCHIVOS:
                raise NoEjecutable("demasiados_archivos")
    return res


def _objeto_json(carpeta: str, nombre: str) -> dict:
    datos = util.leer_json(os.path.join(carpeta, nombre), None)
    return datos if isinstance(datos, dict) else {}


def _trae_modelo(carpeta: str, archivos: list[str], config: dict) -> bool:
    """Si entre los pesos hay los de un modelo. Un safetensors lo explica su configuración; sin ella, su nombre."""
    return any(pesos_estado.es_modelo(ruta) if a.lower().endswith(".gguf") else
               bool(config) or artefactos.clasificar_archivo(ruta)["rol"] == "principal"
               for a in archivos if a.lower().endswith(artefactos.PESOS) and (ruta := os.path.join(carpeta, a)))


def _comprobar_que_esta(carpeta: str, archivos: list[str]) -> None:
    """Un repositorio con solo la configuración o las piezas que acompañan al modelo (su visión, su borrador…) no es un
    modelo que no se entienda: le faltan los pesos."""
    pesos = [a for a in archivos if a.endswith((*_PESOS, *_PESOS_INSEGUROS))]
    if not pesos and any(os.path.getsize(os.path.join(carpeta, a)) > OTRO_FORMATO_BYTES for a in archivos):
        return   # los tiene en un formato que Brida no conoce (ONNX, NumPy…)
    if all(a.endswith(".gguf") and not pesos_estado.es_modelo(os.path.join(carpeta, a)) for a in pesos):
        raise NoEjecutable("sin_pesos_con_piezas" if pesos else "sin_pesos")


def _comprobar_pesos(carpeta: str, archivos: list[str]) -> None:
    seguros = [a for a in archivos if a.endswith(".safetensors") and "/" not in a]
    if not seguros:
        if any(a.endswith(".gguf") for a in archivos):
            raise NoEjecutable("gguf")
        raise NoEjecutable("pesos_inseguros" if any(a.endswith(_PESOS_INSEGUROS) for a in archivos) else "otro_formato")
    mapa = _objeto_json(carpeta, "model.safetensors.index.json").get("weight_map")
    if isinstance(mapa, dict) and not {str(x) for x in mapa.values()} <= set(archivos):
        raise NoEjecutable("incompleto")


def _comprobar_formato(archivos: list[str], config: dict) -> None:
    if "model_index.json" in archivos:
        raise NoEjecutable("difusion")
    if "adapter_config.json" in archivos:
        raise NoEjecutable("adaptador")
    if not config:
        # Un GGUF la lleva dentro: no le falta nada.
        solo_gguf = any(a.endswith(".gguf") for a in archivos) and not any(a.endswith(".safetensors") for a in archivos)
        raise NoEjecutable("gguf" if solo_gguf else "sin_configuracion")
    if isinstance(config.get("quantization"), dict):
        raise NoEjecutable("formato_mlx")
    cuantizacion = config.get("quantization_config")
    if isinstance(cuantizacion, dict) and cuantizacion.get("quant_method"):
        raise NoEjecutable("cuantizado", metodo=str(cuantizacion["quant_method"])[:40])


def _arquitectura_conocida(tipo) -> bool | None:
    """¿Trae el Transformers instalado esta arquitectura? None si el motor no está instalado o no se puede saber."""
    python = motores.binario(MOTOR)
    if not python or not isinstance(tipo, str) or not re.fullmatch(r"[A-Za-z0-9._-]{1,80}", tipo):
        return None
    import glob

    raiz = os.path.dirname(os.path.dirname(python))
    texto = ""
    for ruta in glob.glob(os.path.join(raiz, "lib", "python3*", "site-packages", "transformers", "models", "auto",
                                       "*_mappings.py")) + glob.glob(os.path.join(
                                           raiz, "lib", "python3*", "site-packages", "transformers", "models", "auto",
                                           "configuration_auto.py")):
        with open(ruta, encoding="utf-8", errors="replace") as f:
            texto += f.read(4 << 20)
    return f'("{tipo}",' in texto if texto else None


def _es_lo_que_dice(ruta: str) -> bool:
    """Si un archivo de datos empieza como los de su formato: una biblioteca llamada `pesos.safetensors` no es un dato."""
    with open(ruta, "rb") as f:
        inicio = f.read(4096)
    formato = os.path.splitext(ruta)[1].lower()
    if formato == ".safetensors":
        return inicio[8:9] == b"{" and int.from_bytes(inicio[:8], "little") < os.path.getsize(ruta)
    if formato in _FIRMAS:
        return inicio.startswith(_FIRMAS[formato])
    return b"\0" not in inicio or formato in (".model", ".spm") and inicio.startswith(b"\n")   # un SentencePiece es binario


def _es_texto(ruta: str) -> bool:
    """Si una persona puede leer el archivo entero. Uno enorme no lo lee nadie."""
    if os.path.getsize(ruta) > MAX_CODIGO:
        return False
    with open(ruta, "rb") as f:
        datos = f.read()
    try:
        datos.decode("utf-8")
    except UnicodeDecodeError:
        return False
    return b"\0" not in datos


def _codigo_necesario(carpeta: str, archivos: list[str], config: dict) -> tuple[list[str], list[str]]:
    """(lo que hay que leer y autorizar, lo que no se dejará abrir), o vacías si a Transformers le basta con lo suyo.

    Entra todo lo que no sea un formato de datos: el código autorizado puede cargar cualquier otro archivo del modelo."""
    referencias = []
    for nombre in _CONFIGURACIONES:
        mapa = _objeto_json(carpeta, nombre).get("auto_map")
        for valor in (mapa.values() if isinstance(mapa, dict) else [mapa] if mapa else []):
            referencias += [str(x) for x in (valor if isinstance(valor, list) else [valor]) if x]
    conocida = _arquitectura_conocida(config.get("model_type"))
    if conocida:
        return [], []
    if not referencias:
        if conocida is False:
            raise NoEjecutable("arquitectura", tipo=str(config.get("model_type"))[:60])
        return [], []
    if any("--" in r for r in referencias):
        raise NoEjecutable("codigo_ajeno")
    codigo, cerrados = [], []
    for archivo in archivos:
        ruta = os.path.join(carpeta, archivo)
        if receta_modelo.es_dato(archivo):
            if not _es_lo_que_dice(ruta):
                cerrados.append(archivo)
        elif not _es_texto(ruta):
            cerrados.append(archivo)
        elif archivo.lower() not in _SIN_CODIGO:
            codigo.append(archivo)
    necesarios = {r.split(".")[0] + ".py" for r in referencias}
    if necesarios & set(cerrados):
        raise NoEjecutable("codigo_ilegible")
    if not necesarios <= set(codigo):
        raise NoEjecutable("incompleto")
    return codigo, cerrados


def _tipo(tarea: str) -> str:
    """De qué tipo es un modelo, dicho con palabras: «image-text-to-text» solo lo entiende quien publica modelos."""
    if tarea == "any-to-any":
        return idioma.texto("tipo_varios")
    return idioma.texto(f"tipo_{(hf_tareas.TAREAS_HF.get(tarea) or {}).get('modalidad') or 'otro'}")


def _examinar(repo: str) -> dict:
    """Lo que se sabe del modelo sin leer sus pesos ni calcular hashes. Lanza `NoEjecutable`."""
    carpeta, revision = instantanea(repo)
    archivos = _archivos_de(carpeta, repo)
    _comprobar_que_esta(carpeta, archivos)
    config = _objeto_json(carpeta, "config.json")
    _comprobar_formato(archivos, config)
    _comprobar_pesos(carpeta, archivos)
    tarea = tareas.tarea_de(carpeta)
    if tarea is None:
        raise NoEjecutable("sin_tarea")
    if tarea not in tareas.TAREAS:
        raise NoEjecutable("tarea_no_admitida", tarea=_tipo(tarea))
    codigo, cerrados = _codigo_necesario(carpeta, archivos, config)
    a_la_vista = [a for a in archivos if not codigo or a in codigo or receta_modelo.es_dato(a) and a not in cerrados]
    return {"repo": repo, "carpeta": carpeta, "revision": revision, "tarea": tarea, "archivos": archivos,
            "codigo": codigo, "cerrados": cerrados, "a_la_vista": a_la_vista}


def _con_hash(carpeta: str, relativa: str, *, calcular: bool = False) -> dict:
    """El sha256 de un archivo de la caché: el nombre de su blob si es LFS, comprobado al descargar; si no, o con
    `calcular`, se calcula. El código siempre se calcula: la persona autoriza su contenido, no un nombre."""
    ruta = os.path.join(carpeta, relativa)
    sha = None if calcular else cache_hf.sha256_de(ruta)
    if sha is None:
        with open(ruta, "rb") as f:
            sha = hashlib.file_digest(f, "sha256").hexdigest()
    return {"ruta": relativa, "sha256": sha, "bytes": os.path.getsize(ruta)}


def _memoria_gib(archivos: list[dict]) -> float:
    pesos = sum(a["bytes"] for a in archivos if a["ruta"].endswith(".safetensors"))
    return round(min(1024.0, pesos * 1.3 / 1024 ** 3 + 1.0), 1)


@dataclass(frozen=True)
class Preparado:
    """Un modelo tal como está ahora mismo en disco."""
    receta: dict
    codigo: list[dict]     # lo que autoriza la persona, con su contenido
    datos: list[dict]      # lo que ese código puede leer, con su contenido; los pesos los fija la revisión
    cerrados: list[str]    # rutas relativas de lo que nadie puede leer
    a_la_vista: list[str]  # rutas relativas de lo único que se deja abrir
    carpeta: str

    @property
    def huella(self) -> str:
        """Lo que se autoriza: el modelo, su revisión, su código, los datos que lee y qué queda cerrado."""
        modelo = self.receta["modelo"]
        autorizado = [modelo["repo"], modelo["revision"], sorted((a["ruta"], a["sha256"]) for a in self.codigo + self.datos),
                      sorted(self.cerrados)]
        return hashlib.sha256(json.dumps(autorizado, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()

    def vedados(self) -> list[str]:
        """Los archivos del modelo que el recinto cierra: también las copias de otras revisiones y lo que tenga en el
        almacén común de la caché."""
        suyas = (os.path.join(actual, n) for actual, _, nombres in os.walk(os.path.realpath(self._repo())) for n in nombres)
        reales = {os.path.realpath(r) for r in suyas if not os.path.islink(r) or cache_hf.es_comun(os.path.realpath(r))}
        return sorted(reales - self._vistas())

    def comunes(self) -> list[str]:
        """Los archivos a la vista que están en el almacén común, uno a uno: los de otros modelos siguen cerrados."""
        return sorted(r for r in self._vistas() if cache_hf.es_comun(r))

    def _repo(self) -> str:
        return carpeta_repo(self.receta["modelo"]["repo"])

    def _vistas(self) -> set[str]:
        return {r for a in self.a_la_vista if (r := cache_hf.real_de_instantanea(os.path.join(self.carpeta, a), self._repo()))}


def _codigo_y_datos(visto: dict) -> tuple[list[dict], list[dict]]:
    """El código de un modelo y, si lo tiene, los datos que puede leer: un cambio en cualquiera pide otra autorización."""
    datos = [a for a in visto["a_la_vista"] if receta_modelo.es_dato(a) and not a.lower().endswith(_PESOS)] if visto["codigo"] else []
    return tuple([_con_hash(visto["carpeta"], a, calcular=True) for a in grupo] for grupo in (visto["codigo"], datos))


def derivar(repo: str) -> Preparado:
    visto = _examinar(repo)
    codigo, datos = _codigo_y_datos(visto)
    usados = [a for a in visto["a_la_vista"] if receta_modelo.es_dato(a) and not a.lower().endswith(_NO_SE_CARGAN)]
    archivos = [_con_hash(visto["carpeta"], a) for a in usados] + codigo
    entradas, resultado = tareas.TAREAS[visto["tarea"]]
    receta = {
        "version": receta_modelo.VERSION,
        "modelo": {"repo": repo, "revision": visto["revision"], "archivos": archivos,
                   "licencia": tareas.ficha(visto["carpeta"])["licencia"]},
        "ejecutor": {"motor": MOTOR, "tarea": visto["tarea"], "licencia": motores.registro()[MOTOR]["licencia"]},
        "entradas": [dict(e) for e in entradas],
        "salidas": [{"nombre": "resultado", "tipo": resultado}],
        "limites": {"memoria_gib": _memoria_gib(archivos), "plazo_s": PLAZO_S,
                    "entrada_bytes": max(1 << 20, *(e["maximo"] for e in entradas)), "salida_bytes": SALIDA_BYTES},
        "dependencias": [],
    }
    return Preparado(receta, codigo, datos, visto["cerrados"], visto["a_la_vista"], visto["carpeta"])


# ── Código del repositorio: lo autoriza una persona, para esa revisión y esos archivos ─────────────────────────────

def _ruta_permisos() -> str:
    return rutas.estado("codigo-de-modelos.json")


def _permisos() -> dict:
    datos = util.leer_json(_ruta_permisos(), {})
    return datos if isinstance(datos, dict) else {}


def codigo_autorizado(repo: str, huella: str) -> bool:
    return firmas.permiso_valido(_permisos().get(repo), accion=ACCION_CODIGO, huella=huella)


def retirar_permiso(repo: str) -> None:
    _guardar_permiso(repo, None)


def _guardar_permiso(repo: str, permiso: dict | None) -> None:
    with util.cerrojo(_ruta_permisos() + ".lock"):
        permisos = _permisos()
        permisos.pop(repo, None)
        if permiso is not None:
            permisos[repo] = permiso
        util.guardar_json(_ruta_permisos(), permisos)


def autorizar(datos: dict) -> dict:
    """La persona, desde Brida, deja ejecutar el código que ha podido ver, o levanta la cuarentena de un modelo. Vale
    hasta que cambie un solo archivo."""
    repo = datos.get("repo")
    modelo = derivar(repo)
    if not modelo.codigo and not receta_modelo.en_cuarentena(modelo.receta):
        return {**ver(repo), "error": None}
    permiso, error = firmas.alta_permiso(datos.get("confirmacion"), accion=ACCION_CODIGO, huella=modelo.huella)
    if error is None:
        receta_modelo.levantar_cuarentena(modelo.receta)
        if modelo.codigo:
            _guardar_permiso(repo, permiso)
    return {**ver(repo), "error": error}


def revocar(datos: dict) -> dict:
    carpeta_repo(datos.get("repo"))
    retirar_permiso(datos["repo"])
    return {**ver(datos["repo"]), "error": None}


# ── Lo que ve la persona ───────────────────────────────────────────────────────────────────────────────────────────

def _motores_habituales() -> dict[str, list[tuple[str, bool]]]:
    """{repo en minúsculas: [(motor, si es un modelo del catálogo)]} de los modelos que ya tienen un motor propio en Brida.
    Un repositorio puede servir a varios."""
    from . import generar
    from .estado import catalogo

    res: dict[str, list[tuple[str, bool]]] = {}
    for ident, motor in motores.registro().items():
        for peso in motor.get("pesos") or []:
            if isinstance(peso, dict) and peso.get("repo"):
                res.setdefault(str(peso["repo"]).lower(), []).append((ident, False))
        if isinstance(motor.get("modelo"), dict):
            # En el disco está la conversión que abre el motor (`pesos`), no el repositorio del que salió.
            for repo in (motor["modelo"].get("repo"), motor["modelo"].get("pesos")):
                if isinstance(repo, str) and _REPO.match(repo):
                    res.setdefault(repo.lower(), []).append((ident, False))
    try:
        recursos = generar.recursos()
    except Exception:   # noqa: BLE001 — sin el inventario del Estudio, los demás modelos se siguen viendo
        recursos = []
    for recurso in recursos:
        if recurso.get("motor") and (repo := generar.repo_de_recurso(recurso)):
            res.setdefault(repo.lower(), []).append((recurso["motor"], False))
    for ident, spec in catalogo().items():
        # El que su motor no abre porque trae código propio se ofrece aquí, donde corre aislado.
        if not isinstance(spec, dict) or not spec.get("motor") or codigo_modelo.motivo(ident, spec):
            continue
        repo = spec.get("repo") or cache_hf.repo_de(str(spec.get("pesos") or spec.get("ruta") or ""))
        if repo:
            res.setdefault(str(repo).lower(), []).append((spec["motor"], True))
    return res


def _repo_declarado(valor) -> str | None:
    """El repositorio que nombra un campo del catálogo: el propio nombre o la ruta de un archivo de la caché."""
    from .recomendaciones import repo_de_cache

    if not isinstance(valor, str):
        return None
    return valor if _REPO.match(valor) else repo_de_cache(valor) or cache_hf.repo_de(os.path.expanduser(valor))


def _piezas_declaradas() -> dict[str, dict]:
    """{repo en minúsculas: {"papel", "de"}} de lo que acelera o da visión a un modelo del catálogo desde otro repositorio.
    Lo que está junto a los pesos del modelo no cuenta: ese repositorio es el modelo."""
    from .descripcion_local import PIEZAS
    from .estado import catalogo

    papeles = {campo: papel for papel, campos in PIEZAS for campo in campos}
    res: dict[str, dict] = {}
    for ident, spec in catalogo().items():
        if not isinstance(spec, dict):
            continue
        motores_ = spec.get("motores")
        fichas = [spec, *(f for f in (motores_.values() if isinstance(motores_, dict) else ()) if isinstance(f, dict))]
        propios = {(_repo_declarado(f.get(campo)) or "").lower() for f in fichas for campo in ("repo", "pesos", "ruta", "modelo_dir")}
        for campo, papel in papeles.items():
            for repo in {_repo_declarado(f.get(campo)) for f in fichas} - {None}:
                if repo.lower() not in propios:
                    pieza = res.setdefault(repo.lower(), {"papel": papel, "de": []})
                    if ident not in pieza["de"]:
                        pieza["de"].append(ident)
    return res


def _piezas_de_servicios() -> dict[str, str]:
    """{repo en minúsculas: nombre del servicio} de los modelos que un servicio instalado carga por dentro. Sin el
    servicio son modelos como los demás."""
    return {repo.lower(): spec["piezas"]["de"] for ident, spec in motores.registro().items()
            if isinstance(spec.get("piezas"), dict) and motores.instalado(ident) for repo in spec["piezas"]["repos"]}


def _pieza(repo: str, declaradas: dict[str, dict]) -> dict | None:
    """Si el repositorio solo es el borrador o la visión de otro modelo, cuál y de quién.

    Lo dice su configuración o, si no trae pesos propios, el catálogo o su nombre. Con pesos propios es un modelo, aunque
    otro lo use de borrador. Uno que perdió los pesos y conserva sus piezas también: le faltan."""
    carpeta, _ = instantanea(repo)
    declarada = declaradas.get(repo.lower())
    config = _objeto_json(carpeta, "config.json")
    if artefactos.rol_config(config):
        return declarada or {"papel": "borrador", "de": []}
    if _trae_modelo(carpeta, _archivos_de(carpeta, repo), config):
        return None
    if declarada:
        return declarada
    nombre = repo.split("/")[1]
    papel = ("vision" if artefactos.NOMBRE_MMPROJ.search(nombre) else
             "borrador" if artefactos.NOMBRE_DRAFT.search(nombre) else None)
    return {"papel": papel, "de": []} if papel else None


def de_otro(repo: str) -> bool:
    """Si lo usa un motor instalado o un modelo del catálogo: borrarlo rompería otra cosa."""
    return (any(del_catalogo or motores.instalado(motor) for motor, del_catalogo in _motores_habituales().get(repo.lower(), ()))
            or repo.lower() in _piezas_declaradas() or repo.lower() in _piezas_de_servicios())


def _motor(ident: str) -> dict:
    return {"id": ident, "nombre": (motores.registro().get(ident) or {}).get("nombre") or ident,
            "instalado": motores.instalado(ident)}


# Sin esto Brida no sabe qué es: además del motivo dice qué se puede hacer con él.
_NO_RECONOCE = frozenset({"sin_tarea", "tarea_no_admitida", "arquitectura"})


def _motivo(error: Exception) -> str:
    """Por qué no se puede usar un modelo. Sus metadatos los escribe cualquiera: ningún fallo suyo sale sin explicar."""
    if isinstance(error, NoEjecutable) and error.codigo in _NO_RECONOCE:
        return idioma.texto("ejecucion_no_reconocido", motivo=str(error))
    if isinstance(error, (NoEjecutable, receta_modelo.RecetaInvalida)):
        return str(error)
    return idioma.texto("ejecucion_almacenamiento" if isinstance(error, OSError) else "ejecucion_ilegible")


def _por_que_falta(repo: str, en_disco: str) -> dict:
    """Descargarlo lo arregla, salvo que tenga un enlace que lleva a otro sitio: eso no es un archivo que falte."""
    try:
        _archivos_de(instantanea(repo)[0], repo)
    except NoEjecutable as error:
        if error.codigo == "enlace_fuera":
            return {"motivo": str(error)}
    return {"estado": "faltan_pesos", "motivo": idioma.texto(f"ejecucion_{_LE_FALTA[en_disco]}")}


def _estado_en_disco(repo: str) -> str:
    from .indice_instalados import repos_con_pesos
    return repos_con_pesos().get(repo, pesos_estado.NO_INSTALADO)


def _fila(repo: str, habituales: dict[str, list[tuple[str, bool]]], piezas: dict[str, dict], recetas: dict[str, dict],
          de_servicios: dict[str, str], en_disco: str) -> dict:
    """Una fila de la lista. Un modelo que no se entiende da su motivo y no oculta a los demás."""
    fila = {"repo": repo, "nombre": repo.split("/")[1], "revision": None, "tarea": None, "modalidad": None,
            "ejecutable": False, "estado": "no_compatible", "motor": None, "motivo": None, "prueba": None, "pieza": None,
            "entero": en_disco == pesos_estado.INSTALADO, "lote": None,
            "funcion": funciones_brida.funcion(repo)}
    if en_disco == pesos_estado.NO_SE_SABE:
        return {**fila, "estado": "no_se_sabe", "motivo": idioma.texto("ejecucion_sin_comprobar")}
    if funcion := _funcion(repo):
        return _de_una_funcion(fila, funcion, en_disco)
    if en_disco in _LE_FALTA and repo.lower() not in de_servicios:
        return {**fila, **_por_que_falta(repo, en_disco)}
    if suyos := habituales.get(repo.lower()):
        # Basta uno instalado. El del catálogo tiene su propia ficha, que dice si le falta el motor.
        ident, sirve = next(((m, True) for m, del_catalogo in suyos if del_catalogo or motores.instalado(m)), (suyos[0][0], False))
        motor = _motor(ident)
        if sirve:
            return {**fila, "ejecutable": True, "estado": "motor_habitual", "motor": motor}
        return {**fila, "estado": "falta_motor", "motor": motor, "motivo": idioma.texto("ejecucion_falta_motor", motor=motor["nombre"])}
    if servicio := de_servicios.get(repo.lower()):
        return {**fila, "estado": "pieza", "pieza": {"papel": "servicio", "de": []},
                "motivo": idioma.texto("ejecucion_pieza_servicio", servicio=servicio)}
    try:
        if pieza := _pieza(repo, piezas):
            return {**fila, "estado": "pieza", "pieza": pieza, "motivo": idioma.texto(f"ejecucion_pieza_{pieza['papel']}")}
        return _veredicto(repo, fila, recetas)
    except Exception as error:   # noqa: BLE001 — uno que falla no puede tumbar la lista
        faltan = isinstance(error, NoEjecutable) and error.codigo in _FALTAN_PESOS
        return {**fila, "motivo": _motivo(error), **({"estado": "faltan_pesos"} if faltan else {})}


def _funcion(repo: str) -> dict | None:
    """`funciones_brida.situacion`. Si no se puede saber, la fila sale como la de cualquier otro: no tumba la lista."""
    try:
        return funciones_brida.situacion(repo)
    except Exception:   # noqa: BLE001
        return None


def _de_una_funcion(fila: dict, funcion: dict, en_disco: str) -> dict:
    """La de un modelo que carga una función de Brida y que Brida sabe completar: dice para qué es, si está entero y, si falta algo,
    qué exactamente. `lote` es la descarga que trae solo eso."""
    frases, estado, motor = [idioma.texto("ejecucion_lo_usa", funcion=funcion["funcion"])], "motor_habitual", funcion["motor_falta"]
    if en_disco != pesos_estado.INSTALADO:
        estado = "faltan_pesos"
        frases.append(idioma.texto("ejecucion_danado" if en_disco == pesos_estado.DANADO else "ejecucion_incompleto_funcion"))
    elif funcion["faltan"]:
        estado = "falta_motor" if motor else "faltan_pesos"
        frases.append(idioma.texto("ejecucion_entero_falta", piezas=", ".join(funcion["faltan"])))
    if funcion["mejor"]:
        frases.append(funcion["mejor"])
    return {**fila, "estado": estado, "ejecutable": estado == "motor_habitual", "motor": _motor(motor) if motor else None,
            "motivo": " ".join(frases), "lote": funcion["lote"]}


def _veredicto(repo: str, fila: dict, recetas: dict[str, dict]) -> dict:
    """No calcula el hash de los pesos: listar cuesta lo mismo con uno que con cien modelos."""
    visto = _examinar(repo)
    motor = _motor(MOTOR)
    fila = {**fila, "revision": visto["revision"], "tarea": visto["tarea"], "motor": motor,
            "modalidad": hf_tareas.TAREAS_HF[visto["tarea"]]["modalidad"]}
    codigo, datos = _codigo_y_datos(visto)
    modelo = Preparado({"modelo": {"repo": repo, "revision": visto["revision"], "archivos": codigo}}, codigo, datos,
                       visto["cerrados"], visto["a_la_vista"], visto["carpeta"])
    guardada = next((r for r in recetas.values() if r["modelo"]["repo"] == repo
                     and r["modelo"]["revision"] == visto["revision"] and r["ejecutor"]["tarea"] == visto["tarea"]), None)
    fila["prueba"] = guardada["estado"] if guardada else None
    if receta_modelo.en_cuarentena(modelo.receta):
        return {**fila, "prueba": "cuarentena", "estado": "cuarentena", "motivo": idioma.texto("ejecucion_cuarentena")}
    if not motor["instalado"]:
        return {**fila, "estado": "falta_motor", "motivo": idioma.texto("ejecucion_falta_motor", motor=motor["nombre"])}
    if codigo and not codigo_autorizado(repo, modelo.huella):
        return {**fila, "estado": "falta_autorizacion", "motivo": idioma.texto("ejecucion_falta_autorizacion")}
    return {**fila, "ejecutable": True, "estado": "lista"}


def _guardadas() -> dict:
    """Las recetas guardadas. Si no se puede leer el registro de cuarentena, cada modelo lo dice en su fila."""
    try:
        return receta_modelo.listar()
    except receta_modelo.RecetaInvalida as error:
        return {"recetas": {}, "danadas": [{"id": "cuarentena", "motivo": str(error)}]}


def exigir(repo: str) -> Preparado:
    """Lo mismo que `derivar`, solo si el modelo se puede ejecutar ahora mismo. Lanza `NoEjecutable`."""
    carpeta_repo(repo)
    fila = _fila(repo, _motores_habituales(), _piezas_declaradas(), _guardadas()["recetas"], _piezas_de_servicios(), _estado_en_disco(repo))
    if fila["estado"] == "motor_habitual":
        raise NoEjecutable("tiene_motor", motor=fila["motor"]["nombre"])
    if not fila["ejecutable"]:
        raise NoEjecutable(fila["estado"], mensaje=fila["motivo"])
    modelo = derivar(repo)
    if modelo.codigo and not codigo_autorizado(repo, modelo.huella):
        raise NoEjecutable("falta_autorizacion")   # cambió entre las dos lecturas
    return modelo


def _con_tipo(fila: dict, habituales: dict[str, list[tuple[str, bool]]], piezas: dict[str, dict]) -> dict:
    """La fila con su modalidad: la de su tarea, si se ejecuta aquí, o la que dice `modalidad_local`. Una pieza lleva la de su modelo."""
    if fila["modalidad"] not in (None, "audio"):   # «audio» a secas puede ser habla, y eso lo dice el modelo
        return fila
    from . import modalidad_local
    from .indice_instalados import _instantaneas_de
    papel = (fila["pieza"] or {}).get("papel")
    del_catalogo = any(suyo for _, suyo in habituales.get(fila["repo"].lower(), ()))
    suyos = ["texto"] if del_catalogo or piezas.get(fila["repo"].lower(), {}).get("de") else []
    try:
        tipo = modalidad_local.de_repositorio(fila["repo"], _instantaneas_de(fila["repo"]), suyos=suyos,
                                              rol={"borrador": "draft", "vision": "mmproj"}.get(papel))
    except Exception:   # noqa: BLE001 — la ficha la escribe cualquiera: sin entenderla, se queda sin tipo
        tipo = None
    return {**fila, "modalidad": tipo or fila["modalidad"]}


def listar() -> dict:
    """Los modelos con pesos de la caché, cada uno con su veredicto."""
    from .indice_instalados import _origenes_en_disco, repos_con_pesos

    if inaccesible(rutas.HF_HUB):
        return {"version_contrato": 1, "modelos": [], "danadas": [],
                "error": {"codigo": "almacenamiento", "mensaje": idioma.texto("ejecucion_almacenamiento")}}
    habituales, piezas, guardadas = _motores_habituales(), _piezas_declaradas(), _guardadas()
    de_servicios, estados = _piezas_de_servicios(), repos_con_pesos()
    repos = list(estados)
    # `origen` es el modelo del que cada uno es una versión: dos con el mismo son el mismo modelo, los publique quien los publique.
    origenes = _origenes_en_disco(repos, bibliotecas.hubs())
    return {"version_contrato": 1,
            "modelos": [{**_con_tipo(_fila(r, habituales, piezas, guardadas["recetas"], de_servicios, estados[r]), habituales, piezas),
                         "origen": origenes.get(r)}
                        for r in repos],
            "danadas": guardadas["danadas"], "error": None}


def ver(repo: str) -> dict:
    """El veredicto de un modelo con lo que recibe, lo que devuelve, sus licencias y lo que habría que autorizar: su
    código o, si está en cuarentena, volver a ejecutarlo."""
    try:
        carpeta_repo(repo)
    except NoEjecutable as error:
        return {"version_contrato": 1, "modelo": None, "error": {"codigo": "entrada", "mensaje": str(error)}}
    fila = _fila(repo, _motores_habituales(), _piezas_declaradas(), _guardadas()["recetas"], _piezas_de_servicios(), _estado_en_disco(repo))
    fila.update(entradas=[], resultado=None, licencia=None, licencia_motor=None, memoria_gib=None, codigo=None)
    if fila["tarea"] is not None:
        try:
            modelo = derivar(repo)
        except Exception as error:   # noqa: BLE001 — lo mismo que en la lista
            fila.update(ejecutable=False, estado="no_compatible", motivo=_motivo(error))
            return {"version_contrato": 1, "modelo": fila, "error": None}
        receta = modelo.receta
        fila.update(entradas=receta["entradas"], resultado=receta["salidas"][0]["tipo"], licencia=receta["modelo"]["licencia"],
                    licencia_motor=receta["ejecutor"]["licencia"], memoria_gib=receta["limites"]["memoria_gib"])
        if modelo.codigo or fila["estado"] == "cuarentena":
            fila["codigo"] = {"archivos": modelo.codigo, "cerrados": modelo.cerrados, "carpeta": modelo.carpeta,
                              "huella": modelo.huella, "autorizado": codigo_autorizado(repo, modelo.huella)}
    return {"version_contrato": 1, "modelo": fila, "error": None}
