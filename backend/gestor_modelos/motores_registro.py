"""Catálogo y registro de motores: errores, alias, modalidades, rutas, canales y reglas de versión."""

from __future__ import annotations

import json
import os
import re
from datetime import date

from . import idioma, rutas, util
from . import motores_desinstalados
from . import cliente_github


REGISTRO = os.path.join(os.path.dirname(__file__), "motores.json")


INSTALADOS = rutas.estado("motores-instalados.json")


MALOS = rutas.estado("motores-malos.json")


# Pines de commit: la vuelta atrás del pin cuando el humo falla. `motores.json` es un recurso del paquete (no
# se reescribe en caliente); la reversión se anota aquí y `ultima_version` la aplica al resolver el canal. Es
# estado del usuario, no configuración.
REVERSIONES_PIN = rutas.estado("motores-pin-revertido.json")


class SinMotor(RuntimeError):
    pass


class HuellaDistinta(SinMotor):
    """Lo descargado no es lo que publica su fuente."""

    codigo = "hash"


class DescargaExcedida(SinMotor):
    """La descarga pasa del tamaño que anuncia su fuente."""


class Desinstalado(SinMotor):
    """La persona desinstaló este motor: solo ella puede volver a instalarlo."""

    codigo = "motor_desinstalado"

    def __init__(self, ident: str, nombre: str | None = None):
        super().__init__(idioma.texto("motor_desinstalado", nombre=nombre or ident))
        self.motor = ident


class AvisosSinArreglo(SinMotor):
    """La versión trae avisos de seguridad que la instalada no tiene: falla siempre igual hasta que publiquen otra."""

    codigo = "seguridad"

    def __init__(self, mensaje: str, avisos: list[str] | None = None):
        super().__init__(mensaje)
        self.avisos = list(avisos or [])   # «paquete==versión: GHSA-…», solo los que la instalada no tiene


class PruebaNoSuperada(SinMotor):
    """La versión se probó y no hizo su trabajo: no se activa."""

    codigo = "prueba"


class Aplazada(SinMotor):
    """La prueba no se pudo hacer ahora (memoria ocupada, otra prueba en curso): no es culpa del motor."""

    codigo = "aplazada"


class FaltanHerramientasApple(SinMotor):
    """El motor se compila o trae piezas por git, y este Mac no tiene las herramientas de desarrollo de Apple."""

    codigo = "herramientas_apple"

    def __init__(self, nombre: str):
        super().__init__(f"{nombre} necesita las herramientas de desarrollo de Apple y este Mac no las tiene")


class VetosIlegibles(SinMotor):
    """El archivo de vetos falta habiéndolo tenido, no se puede leer o no valida contra su esquema. Se falla
    cerrado en lo que instala solo: sin vetos fiables no se propone, no se actualiza y no se cambia ningún motor.
    Lo ya instalado se sigue entregando y la persona puede instalar aceptando el riesgo. Un estado que nunca vetó
    nada no tiene archivo y eso es legítimo."""

    codigo = "vetos"


# Lo que llega de la release (tag y nombre del archivo) acaba en rutas: solo nombres simples, sin «/» ni «..».
NOMBRE_SEGURO = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$")


def _nombre_seguro(valor: str, que: str) -> str:
    if not NOMBRE_SEGURO.fullmatch(str(valor or "")) or ".." in valor:
        raise SinMotor(f"la release trae un {que} no válido para una ruta ({valor!r}); no se instala")
    return valor


def _versiones_propias(ident: str) -> list[str]:
    """Versiones que instaló (y verificó) este registro: lo único que `_limpiar` puede retirar."""
    datos = util.leer_json(INSTALADOS, {})
    fila = datos.get(ident) if isinstance(datos, dict) else None
    return list(fila.get("versiones") or []) if isinstance(fila, dict) else []


def registro_propio() -> dict:
    """El catálogo de motores que viaja con Brida, sin los integrados ni lo que decidió la persona."""
    with open(REGISTRO, encoding="utf-8") as f:
        return {k: v for k, v in json.load(f).items() if not k.startswith("_")}


def registro() -> dict:
    """El registro curado del paquete más los motores integrados automáticamente (que nunca lo pisan).

    El que la persona desinstaló lleva `desinstalado` y pierde su `binario_legado`: una copia que quede fuera de Brida
    no lo da por instalado."""
    from . import motores_genericos

    curados = registro_propio()
    integrados = motores_genericos.entradas(curados)
    # El curado que no tenía servidor y ya se integró con uno: manda la versión integrada.
    completo = {**integrados, **curados, **{k: v for k, v in integrados.items() if k in curados}}
    for ident, fila in motores_desinstalados.todos().items():
        if ident in completo:
            completo[ident] = {**{k: v for k, v in completo[ident].items() if k != "binario_legado"},
                               "desinstalado": fila}
    return completo


def componentes(motor: dict) -> list[dict]:
    """Los pesos que el motor necesita para funcionar. Los marcados con `catalogo_modelo` son modelos que la persona
    elige: están en la lista cerrada para verificarlos, no para descargarlos con el motor."""
    return [b for b in motor.get("pesos") or [] if b.get("catalogo_modelo") is not True]


def es_dedicado(ident: str) -> bool:
    """Un `runtime_dedicado` que instala `motor instalar` (gestion «registro»): va a la raíz de runtimes del
    volumen de datos, con sus cachés aisladas."""
    m = registro().get(ident) or {}
    return m.get("clase") == "runtime_dedicado" and m.get("gestion") == "registro"


# Los orígenes que `motor instalar` sabe instalar con integridad verificable (asset con digest, etiqueta o commit,
# rueda de PyPI). Es la lista que comparten la propuesta de instalación, la actualización automática y el catálogo
# de `motores`.
TIPOS_ORIGEN = ("github-release", "github-tag", "github-commit", "pypi")


def _instalable_spec(m: dict) -> bool:
    """La regla, sobre una entrada del registro: `motor instalar` la sabe instalar y no está
    bloqueada ni retirada."""
    return bool(m) and (
        m.get("gestion") == "registro" and not m.get("bloqueo") and not m.get("retirado")
        and (m.get("origen") or {}).get("tipo") in TIPOS_ORIGEN
    )


def instalable(ident: str, reg: dict | None = None) -> bool:
    """¿Puede el gestor instalar o actualizar este motor por `motor instalar`? Única respuesta
    para `motores` y la app."""
    return _instalable_spec((reg or registro()).get(resolver(ident)) or {})


def motivo_no_instalable(ident: str, reg: dict | None = None) -> str | None:
    """Por qué Motores no debe ofrecer una propuesta de instalación; `None` si sí puede."""
    m = (reg or registro()).get(resolver(ident)) or {}
    if not m:
        return idioma.texto("motivo_no_esta_en_registro")
    if m.get("retirado"):
        # Un motor retirado sale del catálogo para instalaciones nuevas;
        # lo ya instalado se conserva con su compilación fijada, sin mantenimiento upstream.
        return idioma.texto("motivo_retirado_catalogo")
    if m.get("bloqueo"):
        detalle = (m.get("bloqueo") or {}).get("motivo")
        return idioma.texto("motivo_bloqueado") + (f": {detalle}" if detalle else "")
    if m.get("gestion") == "registro":
        if (m.get("origen") or {}).get("tipo") not in TIPOS_ORIGEN:
            return idioma.texto("motivo_origen_no_permite")
        return None
    return {
        "conocido": idioma.texto("motivo_gestion_conocido"),
        "actualizador": idioma.texto("motivo_gestion_actualizador"),
        "servicio": idioma.texto("motivo_gestion_servicio"),
    }.get(str(m.get("gestion")), idioma.texto("motivo_gestion_desconocido"))


UBICACIONES = "ubicacion-motores.json"


def ubicaciones() -> dict:
    """Estado de la migración runtimes-al-almacenamiento (Autopiloto): {ident: {ubicacion: "nvme", desde, job_id, origen_conservado}}.
    Es el interruptor de la migración y de su vuelta atrás; lo escribe solo `migracion`."""
    datos = util.leer_json(rutas.estado(UBICACIONES), None)
    return {k: v for k, v in datos.items() if isinstance(v, dict)} if isinstance(datos, dict) else {}


RAIZ_RUNTIMES = "{runtimes}"


RAIZ_DEDICADOS = "{runtimes_dedicados}"


RAIZ_ORDENES = "{ordenes}"


def ruta_registro(valor) -> str:
    """Expande «~», las órdenes de Brida y los prefijos de las raíces de runtimes configuradas en motores.json."""
    texto = str(valor or "")
    if texto.startswith(RAIZ_ORDENES + "/"):
        return rutas.orden_propia(texto[len(RAIZ_ORDENES) + 1:])
    for prefijo, raiz in ((RAIZ_RUNTIMES, rutas.RUNTIMES), (RAIZ_DEDICADOS, rutas.RUNTIMES_DEDICADOS)):
        if texto == prefijo or texto.startswith(prefijo + "/"):
            return raiz + texto[len(prefijo) :]
    return os.path.expanduser(texto)


MODALIDADES_POR_TIPO = {
    "chat": ["texto", "codigo", "multimodal"],
    "imagen": ["imagen"],
    "video": ["video"],
    "audio": ["audio_voz", "musica"],
    "3d": ["3d"],
    "embeddings": ["embeddings"],
    "decision": ["decision"],
}


# El motor de cada modalidad, por orden de preferencia.
PREFERENCIA = {
    "imagen": ["comfyui", "mflux", "sd-cpp"],
    "imagen-flux": ["mflux", "comfyui"],
    "video": ["comfyui", "fastvideo"],
    "video-fasth3": ["fastvideo", "comfyui"],
    # ACE Music: ACE Music v1 Flash es el motor principal de música; ACE-Step 1.5 sigue
    # disponible y elegible como alternativa.
    "musica": ["acemusic", "mlx-audio", "acestep", "yue"],
    "musica-comfyui": ["comfyui"],
    # La malla con textura se puede editar e imprimir; el splat de IDOL solo se mira.
    "3d": ["trellis-silicon", "idol-sdk", "sculta"],
    # La voz por subtipo; los subtipos no son excluyentes.
    "audio_voz": ["mlx-audio", "whisper-cpp", "haru-mlx", "seed-vc", "rvc"],
    "audio_voz-tts": ["mlx-audio"],
    "audio_voz-clonacion": ["mlx-audio"],
    "audio_voz-stt": ["mlx-audio", "whisper-cpp"],
    "audio_voz-stt-lotes": ["mlx-audio", "whisper-cpp"],
    "audio_voz-tiempo_real": ["haru-mlx", "mlx-audio"],
    "audio_voz-conversion": ["seed-vc", "rvc"],
    # Los servicios ya instalados; nunca se duplican. Por su runtime real.
    "embeddings": ["egemma"],
    "decision": ["laya-mlx"],
}


SUBTIPOS_VOZ = ("tts", "stt", "tiempo_real", "clonacion", "conversion")


def resolver(ident: str) -> str:
    """Los ids anteriores (idol, haru, ace-step, yue2, embeddinggemma eran nombres de MODELO) siguen valiendo como
    alias del runtime real (idol-sdk, haru-mlx, acestep, yue, egemma)."""
    reg = registro()
    if ident in reg:
        return ident
    return next((k for k, v in reg.items() if isinstance(v, dict) and ident in (v.get("alias") or [])), ident)


def modalidades(ident: str) -> list[str]:
    """Las del registro (`modalidades`) o, si no las declara, las de su tipo."""
    m = registro().get(resolver(ident)) or {}
    declaradas = m.get("modalidades")
    return list(declaradas) if isinstance(declaradas, list) else list(MODALIDADES_POR_TIPO.get(m.get("tipo"), []))


NOMBRE_MODALIDAD = idioma.nombres_modalidad("es")


# ── Origen oficial ───────────────────────────────────────────────────────────────────────────────
API_GITHUB = cliente_github.API_GITHUB


def _get_json(url: str):
    """El cliente único de la API de GitHub: caché en disco por URL, peticiones
    condicionales y estado compartido de límite."""
    return cliente_github.obtener(url)


COMMIT = re.compile(r"[0-9a-f]{40}\Z")


# Sin rc, beta, dev ni post: solo estables. «-rN» es una revisión publicada de la misma versión.
VERSION_ESTABLE = re.compile(r"v?\d+(\.\d+){1,3}(-r\d{1,4})?\Z")


# Compilaciones numeradas: «b12681», «master-1221-9e2415c», «prism-b12178-03ec600». Un commit («c-1234567») no lo es.
COMPILACION = re.compile(r"(?:b|master-|[a-z]{2,20}-b)(\d{1,9})(?:-[0-9a-f]{7,40})?\Z")


VERSION_ACEPTABLE = re.compile(r"v?\d+(?:\.\d+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?\Z")  # canal Beta


PRE_RELEASE = re.compile(
    r"(?i)(?:\d(?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary)\d*$"
    r"|[-+](?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary))"
)


def _es_pre_release(valor: str) -> bool:
    """¿La etiqueta lleva un marcador de pre-release (rc, alpha, beta, dev, nightly, pre, …)? Solo se aplica a
    etiquetas que empiezan por una versión: las etiquetas de build fijadas (p. ej. `prism-b12178-03ec600`) son
    pines exactos, no versiones, y no se juzcan por este marcador."""
    if not re.match(r"v?\d", str(valor)):
        return False
    return bool(PRE_RELEASE.search(str(valor)))


# Marcadores de versión no estable dentro de una etiqueta de compilación (`dev-12`, `atomic-v0.1.66-pre.2026…`).
MARCA_NO_ESTABLE = re.compile(
    r"(?i)(?:(?:^|[-_.+])(?:rc|alpha|beta|pre|preview|dev|nightly|canary|post)|\d(?:rc|alpha|beta|dev))\d*(?=$|[-_.+])"
)


def etiqueta_estable(etiqueta: str) -> bool:
    """¿La etiqueta es de una versión estable? El booleano `prerelease` del feed no basta: una etiqueta con forma de
    versión tiene que ser `VERSION_ESTABLE` (sin rc, dev, beta, post ni otros sufijos), y una de compilación
    (`master-1204-682da3a`, `prism-b12178-03ec600`, `atomic-v0.1.66-r3`) no puede llevar un marcador."""
    if re.match(r"(?i)v?\d+\.", etiqueta):
        return bool(VERSION_ESTABLE.fullmatch(etiqueta))
    return not MARCA_NO_ESTABLE.search(etiqueta)


def es_version_estable(version: str) -> bool:
    """Predicado único para pins y canales estables: formato numérico sin sufijos de pre-release."""
    valor = str(version or "")
    return bool(VERSION_ESTABLE.fullmatch(valor) and etiqueta_estable(valor))


VERSIONADO_COMPILACIONES = "compilaciones"  # el motor versiona por compilaciones «bNNN» y las publica como pre-release


VERSIONADOS_PERMITIDOS = (VERSIONADO_COMPILACIONES,)  # valores admitidos de la clave «versionado» del registro


def release_es_estable(release: dict, admite_prerelease: bool = False) -> bool:
    """Una release pública es estable si no es borrador ni previa y su etiqueta es estable. `admite_prerelease` relaja
    el rechazo de las previas; el valor por defecto conserva el comportamiento de siempre para el resto de llamadores."""
    if not isinstance(release, dict):
        return False
    etiqueta = str(release.get("tag_name") or "")
    return bool(not release.get("draft") and not (release.get("prerelease") and not admite_prerelease)
                and es_version_estable(etiqueta))


def retrocede_de_previa(instalada: str, candidata: str) -> bool:
    """¿Instalar `candidata` bajaría desde la versión previa que el usuario eligió en Beta? Ninguna pasada
    automática lo hace: la previa se queda hasta que salga una estable posterior."""
    return _es_pre_release(instalada) and _clave_version(candidata) < _clave_version(instalada)


def _version_del_canal(version: str, incluir_beta: bool) -> bool:
    """Estable = la misma regla de siempre (`VERSION_ESTABLE`); Beta = también pre-releases."""
    return bool(VERSION_ACEPTABLE.fullmatch(version)) if incluir_beta else bool(VERSION_ESTABLE.fullmatch(version))


def _estable_o_compilacion(version: str) -> bool:
    return bool(VERSION_ESTABLE.fullmatch(version) or COMPILACION.fullmatch(version))


def _clave_version(version: str) -> tuple:
    """Orden de versiones sin `packaging`: números y release > pre-release a igualdad. Una compilación va por su
    número, y una revisión «-rN» detrás de su versión."""
    if compilacion := COMPILACION.fullmatch(version):
        return (int(compilacion.group(1)), 0, 0, 0, 1, version)
    m = re.match(r"v?(\d+(?:\.\d+)*)(?:-r(\d{1,4})\Z)?", version)
    partes = [int(x) for x in m.group(1).split(".")] if m else []
    if m and m.group(2):
        partes = (partes + [0, 0])[:3] + [int(m.group(2))]
    partes += [0] * (4 - len(partes))
    return tuple(partes[:4]) + (0 if PRE_RELEASE.search(version) else 1, version)


# ── Canales de un motor del registro (separado) ──────────────────────────────────────── Cuatro campos
# independientes en `origen`:
#   version_fijada    versión exacta del pin (PyPI o etiqueta de release; un commit es su propio pin)
#   canal             estable | fijada | ultima-estable-verificada | congelada
#   ultima_verificada última versión que pasó el humo (semilla del canal y suelo del actualizador)
#   congelada         por qué se congela una versión: {motivo, desde, condicion, responsable}
#   fijacion          lo mismo para un pin del canal `fijada` o de un actualizador con versión exacta
# Las entradas anteriores solo tenían `version_fijada` (semilla en GitHub, pin exacto en PyPI) o `congelada`;
# `canal()` y `ultima_verificada_de()` migran esa lectura en memoria sin reescribir el JSON.
CANAL_ESTABLE = "estable"


CANAL_FIJADA = "fijada"


CANAL_VERIFICADA = "ultima-estable-verificada"


CANAL_CONGELADA = "congelada"


CANALES = (CANAL_ESTABLE, CANAL_FIJADA, CANAL_VERIFICADA, CANAL_CONGELADA)


MOTIVO_MINIMO = 20  # caracteres: «porque sí» no es un motivo técnico documentado


CONDICION_MINIMA = 10


RE_FECHA = re.compile(r"\d{4}-\d{2}-\d{2}\Z")


def _sin_v(version) -> str:
    """`v0.8.5` → `0.8.5`; las demás etiquetas (p. ej. `prism-b12178-03ec600`) quedan como están."""
    version = str(version or "")
    return version[1:] if version[:1] in ("v", "V") and version[1:2].isdigit() else version


def nombre_version(etiqueta) -> str:
    """`versiones/v0.3.4-b5f30899` → `0.3.4`: la versión de una etiqueta o de una carpeta compilada."""
    nombre = str(etiqueta or "").rstrip("/").rsplit("/", 1)[-1]
    return _sin_v(re.sub(r"^(v?\d[\d.]*)-[0-9a-f]{7,40}$", r"\1", nombre))


def _numero(etiqueta) -> tuple | None:
    nombre = nombre_version(etiqueta)
    if compilacion := COMPILACION.fullmatch(nombre):
        return "compilacion", (int(compilacion.group(1)),)
    return ("version", _clave_version(nombre)[:4]) if VERSION_ESTABLE.fullmatch(nombre) else None


def es_posterior(nueva, instalada) -> bool | None:
    """None si las dos etiquetas no se pueden comparar."""
    a, b = _numero(nueva), _numero(instalada)
    return a[1] > b[1] if a and b and a[0] == b[0] else None


def _version_de_etiqueta(origen: dict | None, etiqueta: str) -> str:
    """La versión que representa a una etiqueta de release: quita el prefijo de etiqueta del registro
    (p. ej. «@magnitudedev/cli@» de Magnitude) para que un veto de versión case con la etiqueta prefijada.
    Sin prefijo la etiqueta queda tal cual: los canales sin prefijo no cambian."""
    prefijo = (origen or {}).get("prefijo_etiqueta")
    return etiqueta.removeprefix(prefijo) if prefijo else etiqueta


def _fecha_iso(valor, que: str) -> str | None:
    """Fecha AAAA-MM-DD real: formato estricto y calendario comprobado (`2026-99-99` y `2026-02-30` no existen)."""
    if valor is None:
        return None
    if not isinstance(valor, str) or not RE_FECHA.fullmatch(valor):
        raise SinMotor(f"{que} es una fecha AAAA-MM-DD")
    try:
        date.fromisoformat(valor)
    except ValueError:
        raise SinMotor(f"{que} no es una fecha real del calendario: {valor!r}") from None
    return valor


def canal(origen: dict | None) -> str:
    """Canal efectivo del origen. Migra en memoria las entradas anteriores: una `version_fijada` de release/tag de
    GitHub era la semilla del canal («ultima-estable-verificada»), una de PyPI era un pin («fijada») y `congelada`
    sin canal era «congelada». Sin nada, «estable» (la última publicada, como hasta ahora)."""
    origen = origen or {}
    valor = origen.get("canal")
    if valor is not None:
        if valor not in CANALES:
            raise SinMotor(f"origen.canal desconocido: {valor!r}; admitidos: {', '.join(CANALES)}")
        return valor
    if origen.get("congelada") not in (None, False):
        return CANAL_CONGELADA
    if origen.get("version_fijada") is not None:
        return CANAL_VERIFICADA if origen.get("tipo") in ("github-release", "github-tag") else CANAL_FIJADA
    return CANAL_ESTABLE


def _motivo_localizado(valor) -> str | None:
    """El motivo en el idioma de la persona. `{es, en, zh}` exige los tres; un texto suelto vale tal cual."""
    if isinstance(valor, dict):
        textos = [valor.get(codigo) for codigo in ("es", "en", "zh")]
        if not all(isinstance(t, str) and t.strip() for t in textos):
            return None
        return valor["en" if (codigo := idioma.resolver()) == "en" else "zh" if codigo == "zh-Hans" else "es"]
    return valor if isinstance(valor, str) else None


def _motivo_corto(valor) -> bool:
    texto = valor.get("es") if isinstance(valor, dict) else valor
    return not isinstance(texto, str) or len(texto.strip()) < MOTIVO_MINIMO


def congelacion(origen: dict | None, clave: str = "congelada") -> dict | None:
    """Motivo estructurado de una congelación (o de un pin, con `clave="fijacion"`), o None. Acepta el `{motivo}`
    antiguo; si hay `desde`, `condicion` o `responsable`, los valida. Sin motivo técnico falla cerrado (no se instala
    ni se actualiza)."""
    valor = (origen or {}).get(clave)
    if valor is None or valor is False:
        return None
    datos = valor if isinstance(valor, dict) else ({"motivo": valor} if isinstance(valor, str) else None)
    motivo = _motivo_localizado((datos or {}).get("motivo"))
    if motivo is None or _motivo_corto(datos["motivo"]):
        raise SinMotor(
            f'origen.{clave} exige un motivo técnico documentado ({{"motivo": «…»}}); no se mueve este motor'
        )
    desde = _fecha_iso((datos or {}).get("desde"), f"origen.{clave}.desde")
    condicion = (datos or {}).get("condicion")
    if condicion is not None and (not isinstance(condicion, str) or len(condicion.strip()) < CONDICION_MINIMA):
        raise SinMotor(
            f"origen.{clave}.condicion, si está, explica cómo se descongela (mínimo {CONDICION_MINIMA} caracteres)"
        )
    responsable = (datos or {}).get("responsable")
    if responsable is not None and (not isinstance(responsable, str) or not responsable.strip()):
        raise SinMotor(f"origen.{clave}.responsable, si está, no puede estar vacío")
    return {
        "motivo": motivo.strip(),
        "desde": desde,
        "condicion": condicion.strip() if isinstance(condicion, str) else None,
        "responsable": responsable.strip() if isinstance(responsable, str) else None,
    }


# Identidad de versión compuesta: `<código>+<dependencias>`, p. ej. `c-8db7003+t2.15`. La base es el código instalado
# (el commit fijado); el sufijo dice con qué dependencias se instaló. Cambiar las dependencias cambia la identidad, así
# que un veto puesto sobre la anterior no alcanza a la nueva y una instalación vieja migra sola.
IDENTIDAD_COMPUESTA = re.compile(
    r"(?P<base>[A-Za-z0-9][A-Za-z0-9._-]{0,80})(?P<sufijo>\+[A-Za-z0-9](?:[A-Za-z0-9.-]{0,20})?)\Z"
)


def base_identidad(version) -> str:
    """La base de una identidad de versión: `c-8db7003+t2.15` → `c-8db7003`; lo demás, igual."""
    texto = str(version or "")
    partes = IDENTIDAD_COMPUESTA.fullmatch(texto)
    return partes.group("base") if partes else texto


def identidad_version(m: dict, base: str) -> str:
    """La identidad con la que se instala y se veta una versión de `m`: la base (commit corto, etiqueta o rueda) y, si
    el registro declara `origen.sufijo_version`, ese sufijo. Un sufijo declarado mal formado es un error del registro,
    no una versión sin sufijo: falla cerrado."""
    sufijo = (m.get("origen") or {}).get("sufijo_version")
    if sufijo in (None, ""):
        return base
    if not isinstance(sufijo, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,20}", sufijo):
        raise SinMotor(f"{m.get('nombre', base)}: origen.sufijo_version no es un sufijo de versión válido")
    return f"{base}+{sufijo}"


def pines_dependencias(m: dict) -> dict[str, str]:
    """Los paquetes con versión exacta que fija el registro (`torch==2.15.0`), por nombre y con su versión."""
    res = {}
    for linea in (m.get("origen") or {}).get("requisitos_lista") or []:
        partes = re.fullmatch(r"([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][A-Za-z0-9.+!-]*)", str(linea).strip())
        if partes:
            res[re.sub(r"[-_.]+", "-", partes.group(1)).lower()] = partes.group(2)
    return res


def fuentes_pines(version, ident: str | None) -> list[dict[str, str]]:
    """Los conjuntos de pines que pueden describir una identidad: el que declara su sufijo (`+t2.15` → torch) y el del
    registro para ese motor. Se consultan los dos: un sufijo que promete torch 2.15 mientras el registro sigue
    instalando torch 2.8.0 no acredita nada."""
    fuentes = []
    sufijo = str(version or "")[len(base_identidad(version)):]
    partes = re.fullmatch(r"\+t(\d+\.\d+)", sufijo)
    if partes:
        fuentes.append({"torch": partes.group(1)})
    if ident:
        fuentes.append(pines_dependencias(registro().get(resolver(ident)) or {}))
    return fuentes


def pines_identidad(version, ident: str | None) -> dict[str, str]:
    """El primer conjunto de pines que describe la identidad (el del sufijo si lo hay; si no, el del registro). Es la
    vista compacta para pruebas y fichas; el veto mira todas las fuentes con `fuentes_pines`."""
    fuentes = fuentes_pines(version, ident)
    return fuentes[0] if fuentes else {}


def _pin_coincide(a: str, b: str) -> bool:
    """Dos pines de la misma serie: `2.8` y `2.8.0` son el mismo torch."""
    return ".".join(str(a).split(".")[:2]) == ".".join(str(b).split(".")[:2])


PYTHON_ENTORNOS = "3.12"   # lo trae uv a la carpeta del motor: no depende de lo que haya en el Mac


ENTORNO_PYTHON = ("github-tag", "github-commit", "pypi")  # motores que son un proyecto de Python con su entorno


def se_compila(origen: dict | None) -> bool:
    """¿Es un programa nativo que se compila aquí desde su código (`motores_compilacion`)?"""
    return bool((origen or {}).get("compilacion"))


def sin_servidor(m: dict) -> str | None:
    """Por qué este motor se puede instalar pero todavía no sirve para conversar; None si sirve."""
    datos = m.get("sin_servidor")
    return _motivo_localizado(datos.get("motivo")) if isinstance(datos, dict) else None


def lleva_entorno(origen: dict) -> bool:
    """¿Su carpeta lleva un entorno de Python resuelto al instalar? El motor puede ser un proyecto de Python, una
    rueda publicada en GitHub o un programa con un servidor de Python (`origen.servidor`)."""
    return not se_compila(origen) and (
        origen.get("tipo") in ENTORNO_PYTHON or origen.get("formato") == "rueda" or bool(origen.get("servidor")))
