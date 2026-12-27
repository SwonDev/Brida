"""Actualización por elemento con canal, snapshot y vuelta atrás (backend tipado).

Reúne en un solo contrato las cuatro familias que el usuario quiere poder actualizar «desde su sección»:

- **motor**: propuesta e instalación de `instalar_motor`, con las versiones que conserva `motores`; la vuelta atrás es
  la de `reversibles`.
- **runtime**: entornos Python con MLX (`mlx_entornos`: sombra, veredicto y vuelta atómica) y runtimes
  binarios de `runtimes-locales` (enlaces `actual`/`anterior`; aquí se lanzan por nombre y se verifica el enlace).
- **nodo** de ComfyUI (`nodos.py`): commit/tag, snapshot del conjunto, prueba de humo y vuelta al commit anterior.
- **modelo**: lo detecta `actualizaciones` y lo aplica `actualizar_modelo`; la vuelta es la de `reversibles`.

Canales por elemento: `estable` (por defecto; sin pre-releases y, en pesos, con 24 h de edad mínima), `beta`
(admite pre-releases/rama) y `fijado` (congela; ninguna actualización lo mueve hasta quitarlo). Los canales y
las políticas se guardan en `~/.local/state/modelos-motores/actualizaciones-elementos.json` (siempre por
`rutas.estado`, nunca una ruta fija).

Automatico: `automatico(ocioso=True)` mantiene al día los motores y las piezas de `runtimes-locales` sin que nadie
active nada: los del registro los instala aquí y los que tienen mantenedor propio los lanza `mantenedores`. Si nadie
guardó una política, los autoriza la clave de operador; desactivar o fijar uno manda siempre. Los nodos y los entornos
MLX necesitan la política `actualizaciones.politica`: el alta exige la confirmación firmada de Brida UNA vez; después
el registro persiste una autorización duradera sellada, y cada pasada se autoriza por ella sin reutilizar la firma ni
su nonce. Nunca toca pesos ni elementos fijados, y cada cambio guarda snapshot y prueba antes de promocionar. Sin
autorización solo se comprueba: no se aplica nada.

Modelo de amenaza de la política automática: NO es una frontera de seguridad frente a procesos del mismo usuario.
Esos procesos pueden leer la clave del sello, editar el registro y modificar el backend y su estado. La política
automática protege contra acciones accidentales y contra la reutilización de firmas. Las acciones manuales
(`aplicar`, `revertir`) siguen exigiendo la firma de Brida en todos los casos. El sello se liga al elemento, al
canal y a la huella firmada; al revocar o rotar claves de firma se borra la clave del sello y las autorizaciones.

Contrato: todos los verbos devuelven `version_contrato: 1`, `estado` y `error: {codigo, mensaje} | None`. `preparar`
devuelve `impacto`, `snapshot.se_creara` y `confirmacion`; `aplicar` exige la confirmación ligada a esa huella. Motor
y modelo conservan la huella de `motor instalar` y `actualizar-modelo` (y su firma); runtime y nodo usan las acciones
`actualizaciones.runtime` / `actualizaciones.nodo` / `actualizaciones.revertir` de `firmas`.

Política global: `politica()` lee y guarda el valor por defecto de cada categoría (`reg["global"]`). Un elemento
sin política propia hereda ese valor; la autorización sigue siendo POR ELEMENTO (una firma de Brida cada una), así
que activar el valor por defecto no autoriza nada por sí solo. `elementos()` publica en cada elemento
`autorizacion.estado` — `autorizada`, `sin_autorizacion`, `revocada`, `caducada`, `desactivada` o `fijada` — para
que la app lo muestre sin reimplementar la regla.

Progreso y cancelación: `aplicar` escribe `rutas.estado("actualizaciones/progreso.json")` al empezar cada fase
(`instantanea`, `ejecutando`, `verificando`, `terminado`/`fallido`/`revertido`/`cancelado`), y `cancelar` deja una
solicitud que `aplicar` comprueba en los puntos seguros (entre snapshot y ejecución, y antes de verificar). La
cancelación nunca parte un paso a medias: termina el paso en curso o no lo empieza.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import time
from functools import partial

from . import idioma, idioma_frases, rutas, util

VERSION_CONTRATO = 1
CATEGORIAS = ("motor", "runtime", "nodo", "modelo")
CANALES = ("estable", "beta", "fijado")
ACCIONES = ("actualizar", "revertir", "activar", "desactivar")
POLITICA_DEFECTO = {"motor": True, "runtime": True, "nodo": True, "modelo": False}
EDAD_ESTABLE_S = 24 * 3600
MAX_SNAPSHOTS = 100
MAX_DETALLE = 300
VIGENCIA_S = 24 * 3600   # Ventana de la pasada automática que lanza el vigilante
CERROJO_ELEMENTOS = rutas.estado("actualizaciones-elementos.lock")
ID_MODELO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,99}\Z")
REINTENTO_MAX_S = 3600   # lo aplazado se reintenta a los 15 min, a la media hora y, desde ahí, cada hora
CADA_S = 6 * 3600  # cadencia de la pasada de motores y vigencia de cada consulta anónima
REINTENTO_S = 900
# Orígenes con versiones publicadas: un commit fijado no las tiene y el feed firmado lo vigila su actualizador.
ORIGENES_VIGILADOS = ("github-release", "pypi")  # github-tag queda fuera; los orígenes por etiqueta no se vigilan externamente
SE_COMPRUEBA_SOLA = "Brida lo comprueba sola una vez al día"
FASES_EN_CURSO = {"instantanea": "actualizando", "ejecutando": "actualizando", "verificando": "en_validacion"}


# ── estado y validación ─────────────────────────────────────────────────────────────────────────────────────
def _ruta_registro() -> str:
    return rutas.estado("actualizaciones-elementos.json")


def _dir_snapshots() -> str:
    return os.path.join(rutas.estado("actualizaciones"), "elementos")


def _iso(ts: float | None = None) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() if ts is None else ts))


def _huella(obj) -> str:
    return hashlib.sha256(
        json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


def _leer() -> dict:
    datos = util.leer_json(_ruta_registro(), {}) or {}
    if not isinstance(datos, dict):
        datos = {}
    datos.setdefault("version_contrato", VERSION_CONTRATO)
    for parte in ("canales", "comprobado", "snapshots"):
        fichas = datos.get(parte)
        datos[parte] = {k: v for k, v in fichas.items() if isinstance(v, dict)} if isinstance(fichas, dict) else {}
    datos["global"] = datos["global"] if isinstance(datos.get("global"), dict) else {}
    if "pasada_completa" not in datos:
        # Migración: la ventana de 24 h se mide con pasada_completa; se semilla una sola vez desde
        # ultimo_automatico (si existe) para que una actualización no relance la pasada completa.
        fecha = (datos.get("ultimo_automatico") or {}).get("fecha")
        if fecha:
            datos["pasada_completa"] = _epoch_iso(fecha) or 0.0
            _guardar(datos)
    return datos


def _guardar(datos: dict) -> None:
    _podar_snapshots(datos)
    util.guardar_json(_ruta_registro(), datos)


def _ident_seguro(ident: str) -> str:
    if not isinstance(ident, str) or not ident or len(ident) > 160:
        raise ValueError("identificador vacío o demasiado largo")
    if any(ord(c) < 32 or ord(c) == 127 for c in ident) or "\\" in ident or ".." in ident or ident.startswith("/"):
        raise ValueError("identificador con caracteres o forma no admitidos")
    return ident


def _partir(elemento: str) -> tuple[str, str]:
    if not isinstance(elemento, str) or ":" not in elemento:
        raise ValueError("el elemento debe ser «categoría:identificador»")
    categoria, _, ident = elemento.partition(":")
    if categoria not in CATEGORIAS:
        raise ValueError(f"categoría desconocida: {categoria}")
    return categoria, _ident_seguro(ident)


def _clave(categoria: str, ident: str) -> str:
    return f"{categoria}:{ident}"


def _error(base: dict, codigo: str, mensaje: str, estado: str = "error") -> dict:
    return {**base, "estado": estado, "error": {"codigo": codigo, "mensaje": str(mensaje)[:MAX_DETALLE]}}


def _accion(nombre: str, habilitada: bool = True, motivo: str | None = None) -> dict:
    return {"id": nombre, "habilitada": bool(habilitada), "motivo": None if habilitada else motivo}


def _base(accion: str, categoria: str, elemento: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "elemento": elemento, "categoria": categoria, "accion": accion,
            "estado": "preparado", "impacto": {}, "snapshot": {"se_creara": False}, "plan": None,
            "confirmacion": None, "efectos": [], "error": None}


# ── política por elemento ───────────────────────────────────────────────────────────────────────────────────
def _global(reg: dict) -> dict:
    """Valor por defecto de cada categoría: el que hereda un elemento sin política propia."""
    guardado = reg.get("global") if isinstance(reg.get("global"), dict) else {}
    limpio = {c: guardado[c] if isinstance(guardado.get(c), bool) else POLITICA_DEFECTO[c] for c in CATEGORIAS}
    limpio["actualizado"] = guardado.get("actualizado") if isinstance(guardado.get("actualizado"), str) else None
    return limpio


def _politica_de(reg: dict, elemento: str, categoria: str) -> dict:
    guardado = reg["canales"].get(elemento) if isinstance(reg["canales"].get(elemento), dict) else {}
    canal = guardado.get("canal") if guardado.get("canal") in CANALES else "estable"
    fijada = guardado.get("fijada") if isinstance(guardado.get("fijada"), str) else None
    if "automatico" in guardado:
        automatico = bool(guardado["automatico"])
    else:
        automatico = bool(_global(reg)[categoria])
    return {"canal": canal, "fijada": fijada if canal == "fijado" else None, "automatico": automatico,
            "autorizacion": guardado.get("autorizacion") if isinstance(guardado.get("autorizacion"), dict) else None,
            "actualizado": guardado.get("actualizado")}


def huella_politica(elemento: str, automatico: bool, canal: str) -> str:
    """Huella pública de la política: la app la firma UNA vez al activar la actualización automática. Incluye el
    canal: una firma de «estable» no autoriza «beta» ni «fijado»."""
    _partir(elemento)
    return _huella({"accion": "actualizaciones.politica", "elemento": elemento, "automatico": bool(automatico),
                    "canal": canal})


def retirar_autorizaciones() -> int:
    """Quita la autorización sellada de todas las políticas. La llama `firmas` al revocar o rotar claves de firma."""
    reg = _leer()
    retiradas = 0
    for datos in reg["canales"].values():
        if isinstance(datos, dict) and datos.get("autorizacion") is not None:
            datos["autorizacion"] = None
            retiradas += 1
    if retiradas:
        _guardar(reg)
    return retiradas


def _autorizada(reg: dict, elemento: str, categoria: str) -> tuple[bool, str | None]:
    """¿La actualización automática de este elemento tiene una autorización vigente?

    La autorización es duradera: se verificó al activarla y quedó sellada en el registro. Aquí solo se comprueba
    el sello; no se reutiliza la firma de un solo uso ni su nonce, ni se exige una fecha reciente."""
    from . import firmas
    pol = _politica_de(reg, elemento, categoria)
    if not pol["automatico"]:
        return False, "la actualización automática está desactivada para este elemento"
    if pol["canal"] == "fijado":
        return False, "el elemento está fijado"
    autorizacion = pol["autorizacion"]
    if autorizacion is not None:
        if autorizacion.get("canal") != pol["canal"] \
                or autorizacion.get("huella") != huella_politica(elemento, True, pol["canal"]) \
                or not firmas.autorizacion_valida(elemento, autorizacion):
            return False, "la autorización guardada de la política no es válida; vuelve a activarla desde Brida"
        if autorizacion.get("modo") == "firma":
            return True, None
        return False, "la política se autorizó antes de registrar la clave; vuelve a activarla con Brida"
    return False, "falta la política firmada por Brida"


def autorizada(elemento: str) -> tuple[bool, str | None]:
    """Comprobación pública de la política vigente, sin aplicarla. El filtro de compatibilidad la usa para decidir
    si un motor ausente que el usuario ya tenía puede instalarse solo: sin autorización se propone, nunca se
    salta la firma."""
    return _autorizada(_leer(), str(elemento), _partir(str(elemento))[0])


def sin_politica_guardada(elemento: str) -> bool:
    """¿El elemento se actualiza solo, no está fijado y nadie guardó todavía una autorización para él?

    Distingue «nunca se firmó» de lo que decidió el usuario (desactivar, fijar) y de una autorización guardada
    que ya no vale: esos casos siguen cerrados."""
    pol = _politica_de(_leer(), str(elemento), _partir(str(elemento))[0])
    return bool(pol["automatico"]) and pol["canal"] != "fijado" and pol["autorizacion"] is None


def _explicacion_politica(reg: dict, elemento: str, categoria: str, pol: dict) -> tuple[str, str]:
    """Por qué una política autoriza o no. El sí/no lo decide `_autorizada`; esto solo lo nombra para la app."""
    if pol["canal"] == "fijado":
        return "fijada", "el elemento está fijado; ninguna actualización lo mueve"
    if not pol["automatico"]:
        return "desactivada", "la actualización automática está desactivada para este elemento"
    from . import firmas
    autorizacion = pol.get("autorizacion")
    if not isinstance(autorizacion, dict):
        return "sin_autorizacion", "falta la autorización firmada de Brida para este elemento"
    if not firmas.autorizacion_valida(elemento, autorizacion):
        return "revocada", "la autorización guardada ya no es válida (clave revocada o rotada); vuelve a activarla"
    if autorizacion.get("canal") != pol["canal"] \
            or autorizacion.get("huella") != huella_politica(elemento, True, pol["canal"]):
        return "revocada", "la autorización era de otro canal o de otra política; vuelve a activarla"
    if autorizacion.get("modo") == "firma":
        return "autorizada", ""
    return "caducada", "se autorizó antes de registrar la clave de Brida; vuelve a activarla con Brida"


def _la_autoriza_el_operador(elemento: str, categoria: str, pol: dict) -> bool:
    """¿Se actualiza solo sin que nadie lo haya activado? La misma regla que `motores_reconciliar.autorizado_para_*`,
    sin firmar nada."""
    from . import firmas_auto, mantenedores
    pieza = elemento.removeprefix("runtime:bin/")
    return (categoria == "motor" or pieza in mantenedores.PIEZAS or pieza in mantenedores.MOTORES) and pol["automatico"] \
        and pol["canal"] != "fijado" and pol["autorizacion"] is None and firmas_auto.disponible()


def _estado_autorizacion(reg: dict, elemento: str, categoria: str, pol: dict) -> dict:
    """Estado visible de la política automática de un elemento, con la misma regla que la pasada real."""
    ok, motivo = _autorizada(reg, elemento, categoria)
    if not ok and _la_autoriza_el_operador(elemento, categoria, pol):
        return {"estado": "autorizada", "motivo": None, "fecha_alta": None}
    estado, explicacion = _explicacion_politica(reg, elemento, categoria, pol)
    if ok:
        autorizacion = pol.get("autorizacion") or {}
        return {"estado": "autorizada", "motivo": motivo,
                "fecha_alta": autorizacion.get("fecha_alta") if isinstance(autorizacion, dict) else None}
    return {"estado": estado, "motivo": explicacion or motivo}


def politica(datos=None, *, ahora=None) -> dict:
    """Lee o guarda el valor por defecto de la actualización automática por categoría.

    Sin `categorias` solo lee. Guardarlo no autoriza nada: la autorización es por elemento y sigue exigiendo la
    firma de Brida; este valor solo decide qué hereda un elemento que nunca se configuró."""
    datos = datos if isinstance(datos, dict) else {}
    reg = _leer()
    cambios = datos.get("categorias")
    if cambios is None:
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "global": _global(reg), "error": None}
    if not isinstance(cambios, dict) or not cambios:
        return _error({"version_contrato": VERSION_CONTRATO, "global": _global(reg)}, "entrada",
                      "«categorias» debe traer al menos una categoría")
    limpio = {}
    for categoria, valor in cambios.items():
        if categoria not in CATEGORIAS:
            return _error({"version_contrato": VERSION_CONTRATO, "global": _global(reg)}, "entrada",
                          f"categoría desconocida: {categoria}")
        if not isinstance(valor, bool):
            return _error({"version_contrato": VERSION_CONTRATO, "global": _global(reg)}, "entrada",
                          f"«{categoria}» debe ser booleano")
        limpio[categoria] = valor
    reg["global"] = {**_global(reg), **limpio, "actualizado": _iso(ahora)}
    _guardar(reg)
    return {"version_contrato": VERSION_CONTRATO, "estado": "completado", "global": _global(reg),
            "cambios": limpio, "error": None}


def canal(datos, *, colaboradores=None, ahora=None) -> dict:
    """Cambia canal, fija/desfija y activa o desactiva el automático de UN elemento.

    Activar el automático exige la confirmación firmada (huella de `huella_politica`) una sola vez: se verifica,
    su nonce se consume y el registro guarda la autorización duradera sellada que usarán las pasadas."""
    elemento = (datos or {}).get("elemento") if isinstance(datos, dict) else None
    try:
        categoria, ident = _partir(elemento)
    except ValueError as e:
        prefijo = elemento.split(":", 1)[0] if isinstance(elemento, str) and ":" in elemento else ""
        return _error(_base("canal", prefijo, str(elemento or "")), "entrada", str(e))
    nuevo = datos.get("canal")
    if nuevo not in CANALES:
        return _error(_base("canal", categoria, elemento), "canal", f"canal no válido: {nuevo!r}")
    reg = _leer()
    previo = _politica_de(reg, elemento, categoria)
    fijada = datos.get("fijada")
    if nuevo == "fijado":
        fijada = str(fijada or _instalada_de(categoria, ident, colaboradores) or "")
        if not fijada:
            return _error(_base("canal", categoria, elemento), "sin_version",
                          "no se conoce la versión instalada; indica cuál fijar")
    else:
        if fijada not in (None, ""):
            return _error(_base("canal", categoria, elemento), "entrada", "solo el canal «fijado» lleva versión")
        fijada = None
    explicito = "automatico" in datos
    automatico = datos.get("automatico", previo["automatico"])
    if not isinstance(automatico, bool):
        return _error(_base("canal", categoria, elemento), "entrada", "«automatico» debe ser booleano")
    # Cambiar de canal o desactivar/reactivar sin alta nueva retira la autorización: el sello era del canal anterior.
    autorizacion = previo.get("autorizacion") if not explicito and nuevo == previo["canal"] else None
    if explicito and automatico:
        huella = huella_politica(elemento, True, nuevo)
        conf = datos.get("confirmacion")
        if "confirmacion" not in datos:
            return {**_base("canal", categoria, elemento), "estado": "preparado",
                    "canal": nuevo, "fijada": fijada, "automatico": automatico,
                    "confirmacion": {"requerida": True, "huella": huella, "confirmado": False},
                    "efectos": ["activar la actualización automática de este elemento"]}
        if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
            return _error(_base("canal", categoria, elemento), "confirmacion",
                          "la confirmación no está ligada a esta política")
        from . import firmas
        autorizacion, motivo = firmas.alta_autorizacion(
            conf, elemento=elemento, canal=nuevo, huella=huella, fecha_alta=_iso(ahora))
        if motivo:
            return _error(_base("canal", categoria, elemento), "firma", motivo)
    reg["canales"][elemento] = {"canal": nuevo, "fijada": fijada, "automatico": automatico,
                                "autorizacion": autorizacion, "actualizado": _iso(ahora)}
    _guardar(reg)
    return {"version_contrato": VERSION_CONTRATO, "elemento": elemento, "categoria": categoria, "estado": "completado",
            "accion": "canal", "canal": nuevo, "fijada": fijada, "automatico": automatico,
            "politica": _politica_de(reg, elemento, categoria), "confirmacion": None, "error": None}


# ── inventario de elementos ─────────────────────────────────────────────────────────────────────────────────
def _pypi_mlx(paquete: str = "mlx") -> dict:
    """PyPI del paquete `mlx`: `decidir` compara contra sus versiones. Sin argumento, resuelve «mlx»."""
    from . import mlx_entornos
    return mlx_entornos.pypi_json(paquete)


def _colaboradores(extra: dict | None = None) -> dict:
    """Todo lo externo es inyectable; los valores por defecto son los módulos reales del gestor."""
    from . import actualizaciones, actualizar_modelo, instalar_motor, mantenedores, mlx_entornos, motores, nodos
    from . import reversibles
    base = {
        "motores": motores, "mlx": mlx_entornos, "nodos": nodos, "actualizaciones": actualizaciones,
        "propuesta_motor": instalar_motor.propuesta,
        "iniciar_motor": instalar_motor.iniciar,
        "preparar_modelo": actualizar_modelo.preparar, "ejecutar_modelo": actualizar_modelo.ejecutar,
        "modelos_instalados": actualizaciones.instalados, "comprobar_modelos": actualizaciones.comprobar,
         "cache_modelos": _cache_modelos, "fuente_motor": _fuente_motor,
         "fuente_externa": _fuente_externa, "instalar_motor": _instalar_motor_auto,
         "desfase_fijada": _desfase_fijada,
        "probar_motor": _probar_motor, "preparar_revertir_motor": reversibles.motor_preparar,
        "revertir_motor": reversibles.motor_revertir, "preparar_revertir_modelo": reversibles.actualizacion_preparar,
        "revertir_modelo": reversibles.actualizacion_revertir, "descubrir_mlx": mlx_entornos.descubrir,
        "estado_mlx": mlx_entornos.leer_estado, "decidir_mlx": mlx_entornos.decidir,
        "pypi_mlx": _pypi_mlx, "actualizar_mlx": _actualizar_mlx, "volver_mlx": _volver_mlx,
        "procesos_mlx": mlx_entornos.procesos_con_mlx, "links_runtime": _links_runtime,
        "ejecutar_runtimes": _ejecutar_runtimes_locales, "humo_binario": _humo_binario,
        "restaurar_links": _restaurar_links,
        "ejecutar_mantenedor": mantenedores.ejecutar, "version_mantenida": mantenedores.version_en_disco,
        "motor_en_uso": mantenedores.en_uso, "hay_sitio": mantenedores.hay_sitio,
    }
    base.update(extra or {})
    return base


def _cache_modelos() -> dict:
    from . import actualizaciones
    return util.leer_json(actualizaciones.CACHE, {}) or {}


def _fuente_motor(ident: str, canal_: str) -> dict:
    from . import motores
    return motores.ultima_version(ident, incluir_beta=(canal_ == "beta"))


def _desfase_fijada(ident: str) -> dict | None:
    from . import motores
    return motores.desfase_fijada(ident)


def _fuente_externa(ident: str, m: dict) -> dict:
    from . import motores
    if m["origen"]["tipo"] == "pypi":
        return {"publicada": motores.ultima_version(ident)["version"]}
    return motores.release_estable(ident, m["origen"]["repo"], motores.malas(ident))


def _probar_motor(ident: str):
    from . import humo_motores, paridad_motores
    return paridad_motores.con_paridad(ident, lambda binario: humo_motores.probar(ident, binario))


def _instalar_motor_auto(ident: str, info: dict, probar) -> dict:
    from . import motores, motores_prueba, prueba_oficio
    antes = motores.version_instalada(ident)
    r = prueba_oficio.actualizar(ident, probar, info, marcar_mala=True)
    if antes and antes != r["version"]:
        motores_prueba.anotar_estado(ident, instalada=r["version"], resultado=f"actualizado de {antes} a {r['version']}",
                                     prueba=r.get("detalle"))
    return r


def _version_instalada_motor(ident: str) -> str | None:
    from . import mantenedores, motores
    version = motores.version_instalada(ident) or (
        mantenedores.version_en_disco(ident) if ident in mantenedores.MOTORES else None)
    if version:
        return version
    return (util.leer_json(rutas.estado("versiones.json"), {}) or {}).get(ident)


def _instalada_de(categoria: str, ident: str, colaboradores=None) -> str | None:
    col = _colaboradores(colaboradores)
    try:
        if categoria == "motor":
            return _version_instalada_motor(ident)
        if categoria == "runtime":
            if ident.startswith("mlx/"):
                e = _entorno_mlx(ident, col)
                return e.mlx if e else None
            if not ident.startswith("bin/"):
                return None
            nombre = ident.split("/", 1)[1]
            if not re.fullmatch(r"[A-Za-z0-9._-]{1,40}", nombre):
                return None
            links = col["links_runtime"](nombre)
            return links["actual"]
        if categoria == "nodo":
            e = next((n for n in col["nodos"].instalados() if n["id"] == ident), None)
            return (e or {}).get("etiqueta") or ((e or {}).get("commit") or "")[:12] or None
        if categoria == "modelo":
            m = next((m for m in col["modelos_instalados"]() if m.get("id") == ident), None)
            return _label_modelo(m) if m else None
    except Exception:   # noqa: BLE001 — el inventario nunca tumba el contrato
        return None
    return None


def _label_modelo(m: dict) -> str | None:
    inst = m.get("instalado") or {}
    if m.get("origen") == "huggingface":
        return (inst.get("revision") or "")[:12] or None
    if inst.get("version_id") is not None:
        return f"v{inst['version_id']}"
    return None


def _label_disponible_modelo(c: dict) -> str | None:
    d = c.get("disponible") or {}
    if d.get("revision"):
        return str(d["revision"])[:12]
    if d.get("version_id") is not None:
        return f"v{d['version_id']}"
    return None


def _epoch_iso(fecha) -> float | None:
    """Época UTC de una fecha ISO (como las de `_iso`); None si falta o no se reconoce."""
    if not fecha:
        return None
    try:
        import datetime
        return datetime.datetime.fromisoformat(str(fecha).replace("Z", "+00:00")).timestamp()
    except (TypeError, ValueError):
        return None


def _edad_s(fecha, ahora: float) -> float | None:
    e = _epoch_iso(fecha)
    if e is None:
        return None
    return max(0.0, ahora - e)


def _registro(reg: dict, elemento: str, instalada: str | None) -> dict | None:
    c = reg["comprobado"].get(elemento)
    if not isinstance(c, dict) or c.get("instalada") != instalada:
        return None
    return c


def _estado_de(canal_: str, disponible: str | None, c: dict | None) -> str:
    if canal_ == "fijado":
        return "fijado"
    if c is None:
        return "sin_datos"
    # «Al día» significa «está y coincide»; ausente y desconocido nunca caen en ese rótulo.
    if c.get("estado") in ("error", "retirado", "requiere_cuenta", "sin_origen", "sin_datos", "reciente",
                           "ausente", "desconocido", "fijada_atrasada"):
        return c["estado"]
    return "actualizacion" if disponible else "al_dia"


def _elemento_motor(ident: str, m: dict, reg: dict, ahora: float) -> dict:
    from . import motores, motores_prueba, procedencia
    elemento = _clave("motor", ident)
    pol = _politica_de(reg, elemento, "motor")
    sin_auto = procedencia.motivo_de(ident, {ident: m}) or motores.motivo_sin_automatico(ident, {ident: m})
    instalada = _version_instalada_motor(ident)
    c = _registro(reg, elemento, instalada)
    disponible = (c or {}).get("disponible") if pol["canal"] != "fijado" else None
    estado = _estado_de(pol["canal"], disponible, c)
    detalle, gestion = (c or {}).get("detalle"), m.get("gestion")
    try:
        malas = motores.malas(ident)
    except motores.VetosIlegibles:   # sin esa lista no se instala nada solo, pero lo que hay se sigue enseñando
        malas = {}
    fallidas = [(v, motivo) for v, motivo in malas.items() if motivo and motores.es_posterior(v, instalada)]
    if fallidas and pol["canal"] != "fijado" and (estado != "actualizacion" or motores.nombre_version(disponible) in malas):
        estado, (disponible, motivo) = "revertido", max(fallidas, key=lambda vm: motores._clave_version(motores.nombre_version(vm[0])))
        detalle = (f"{motores.nombre_version(disponible)} no se activó: {motivo}. "
                   f"Sigue la {motores.nombre_version(instalada)}.")
    fallo = motores_prueba.fallo_de(ident, disponible) if estado == "actualizacion" else None
    if fallo and motores_prueba.espera_otra_version(ident, disponible):
        # Intentarla otra vez fallaría igual: no es una actualización a la espera.
        estado, detalle = "revertido", _por_que_no_se_puso(m.get("nombre") or ident, disponible, instalada, fallo)
    curso = _leer_progreso()
    if (curso.get("elemento") == elemento and curso.get("fase") in FASES_EN_CURSO
            and (_edad_s(curso.get("actualizado"), ahora) or 0) < CADA_S):  # una pasada muerta no se queda así
        estado, detalle = FASES_EN_CURSO[curso["fase"]], curso.get("detalle")
    acciones = [_accion("comprobar", gestion == "registro",
                        None if gestion == "registro" else "lo mantiene su propio actualizador"),
                _accion("actualizar", (estado == "actualizacion" or bool(fallo)) and gestion == "registro",
                        None if gestion == "registro" else "solo los motores que instala Brida se actualizan desde aquí"),
                _accion("canal"), _accion("historial")]
    if gestion == "registro":
        actual, anterior = _enlaces_motor(ident)
        acciones.append(_accion("revertir", bool(actual and anterior and anterior != actual),
                                "no hay una versión anterior conservada"))
    return {"id": elemento, "categoria": "motor", "nombre": m.get("nombre") or ident, "seccion": "Motores",
            "gestion": gestion, "instalada": instalada, "disponible": disponible,
            "canal": pol["canal"], "fijada": pol["fijada"], "automatico": pol["automatico"] and not sin_auto,
            "estado": estado,
            "detalle": f"Sin actualización automática: {sin_auto}" if sin_auto else detalle,
            "publicado": (c or {}).get("fecha") or ((c or {}).get("info") or {}).get("publicada"),
            "comprobado": (c or {}).get("ts"), "acciones": acciones,
            "autorizacion": ({"estado": "desactivada", "motivo": sin_auto} if sin_auto
                             else _estado_autorizacion(reg, elemento, "motor", pol)),
            "riesgo": {"pesos": False, "reinicio": True, "en_uso": None}}


def _por_que_no_se_puso(nombre: str, version: str, instalada: str | None, fallo: dict) -> str:
    """El motivo, qué sigue funcionando y cuándo se vuelve a intentar, para la fila del motor."""
    if fallo.get("causa") == "seguridad":
        motivo = idioma.texto("version_con_avisos", nombre=nombre, version=version)
        if avisos := [a for a in fallo.get("avisos") or [] if isinstance(a, str)]:
            motivo += f" ({'; '.join(avisos)})"
    else:
        motivo = idioma.texto("version_no_puesta", nombre=nombre, version=version,
                              motivo=idioma_frases.dicho(str(fallo.get("motivo") or "")).rstrip(". "))
    sigue = idioma.texto("version_sigue", version=instalada) if instalada else idioma.texto("version_sin_ninguna", nombre=nombre)
    return f"{motivo} {sigue}"


def _enlaces_motor(ident: str) -> tuple[str | None, str | None]:
    from . import motores
    base = motores.carpeta(ident)
    leer = lambda n: os.readlink(os.path.join(base, n)) if os.path.islink(os.path.join(base, n)) else None  # noqa: E731
    return leer("actual"), leer("anterior")


def _runtime_mlx_id(e) -> str:
    return "mlx/" + hashlib.sha256(str(getattr(e, "id", e)).encode()).hexdigest()[:12]


def _entorno_mlx(ident: str, col: dict):
    if not ident.startswith("mlx/"):
        return None
    for e in col["descubrir_mlx"]():
        if _runtime_mlx_id(e) == ident:
            return e
    return None


def _entrada_runtime_mlx(entrada: dict, reg: dict, ahora: float) -> dict:
    """Elemento MLX a partir del estado de la última pasada (`mlx-entornos/estado.json`), sin recorrer discos."""
    ident = "mlx/" + hashlib.sha256(str(entrada.get("id") or "").encode()).hexdigest()[:12]
    elemento = _clave("runtime", ident)
    pol = _politica_de(reg, elemento, "runtime")
    instalada = entrada.get("mlx")
    c = _registro(reg, elemento, instalada)
    disponible = (c or {}).get("disponible") if pol["canal"] != "fijado" else None
    estado = _estado_de(pol["canal"], disponible, c)
    if estado == "sin_datos" and c and c.get("estado"):
        estado = c["estado"]
    return {"id": elemento, "categoria": "runtime", "nombre": f"MLX · {entrada.get('id')}",
            "seccion": "Motores · Runtimes", "clase": "mlx", "gestion": "mlx_entornos",
            "entorno": entrada.get("id"), "instalada": instalada, "disponible": disponible,
            "canal": pol["canal"], "fijada": pol["fijada"], "automatico": pol["automatico"],
            "estado": estado, "detalle": (c or {}).get("detalle") or entrada.get("bloqueo"),
            "comprobado": (c or {}).get("ts"),
            "acciones": [_accion("comprobar"), _accion("actualizar", estado == "actualizacion"),
                         _accion("canal"), _accion("revertir", True, "requiere un cambio previo"),
                         _accion("historial")],
            "autorizacion": _estado_autorizacion(reg, elemento, "runtime", pol),
            "riesgo": {"pesos": False, "reinicio": bool((c or {}).get("procesos")),
                       "en_uso": (c or {}).get("procesos")}}


def _elemento_runtime_binario(nombre: str, reg: dict) -> dict:
    from . import procedencia
    ident = f"bin/{nombre}"
    elemento = _clave("runtime", ident)
    pol = _politica_de(reg, elemento, "runtime")
    links = _links_runtime(nombre)
    suya = procedencia.motivo(nombre, links["base"])
    instalada = links["actual"]
    c = _registro(reg, elemento, instalada)
    disponible = (c or {}).get("disponible") if pol["canal"] != "fijado" else None
    estado = _estado_de(pol["canal"], disponible, c)
    return {"id": elemento, "categoria": "runtime", "nombre": nombre, "seccion": "Motores · Runtimes",
            "clase": "binario", "gestion": "runtimes-locales", "instalada": instalada, "disponible": disponible,
            "canal": pol["canal"], "fijada": pol["fijada"], "automatico": pol["automatico"] and not suya,
            "estado": estado, "detalle": suya or (c or {}).get("detalle"),
            "comprobado": (c or {}).get("ts"),
            "acciones": [_accion("comprobar", False, SE_COMPRUEBA_SOLA),
                         _accion("actualizar", estado != "fijado"),
                         _accion("canal"), _accion("revertir", bool(links["anterior"])),
                         _accion("historial")],
            "autorizacion": ({"estado": "desactivada", "motivo": suya} if suya
                             else _estado_autorizacion(reg, elemento, "runtime", pol)),
            "riesgo": {"pesos": False, "reinicio": True, "en_uso": None}}


def _elemento_nodo(n: dict, reg: dict, nodos_mod) -> dict:
    ident = n["id"]
    elemento = _clave("nodo", ident)
    pol = _politica_de(reg, elemento, "nodo")
    instalada = n.get("etiqueta") or (n.get("commit") or "")[:12] or None
    c = _registro(reg, elemento, instalada)
    disponible = (c or {}).get("disponible") if pol["canal"] != "fijado" else None
    estado = _estado_de(pol["canal"], disponible, c)
    if not n.get("git"):
        estado = "sin_origen"
    if estado == "fijado" and not n.get("git"):
        estado = "sin_origen"
    tiene_snapshot = bool(nodos_mod.historial(elemento=ident, limite=1))
    return {"id": elemento, "categoria": "nodo", "nombre": ident, "seccion": "Motores · ComfyUI · Nodos",
            "clase": "comfyui", "gestion": "nodos.py", "habilitado": bool(n.get("habilitado")),
            "instalada": instalada, "disponible": disponible, "canal": pol["canal"], "fijada": pol["fijada"],
            "automatico": pol["automatico"], "estado": estado, "detalle": (c or {}).get("detalle"),
            "comprobado": (c or {}).get("ts"), "requisitos": n.get("requisitos"),
            "acciones": [_accion("comprobar", bool(n.get("git")), "el nodo no es un repositorio git"),
                         _accion("actualizar", estado == "actualizacion"),
                         _accion("canal"), _accion("revertir", tiene_snapshot, "no hay snapshots de este nodo"),
                         _accion("historial"),
                         _accion("desactivar" if n.get("habilitado") else "activar")],
            "autorizacion": _estado_autorizacion(reg, elemento, "nodo", pol),
            "riesgo": {"pesos": False, "reinicio": True, "en_uso": None}}


def _registro_modelo_cache(cache_item: dict, instalada: str | None, pol: dict, ahora: float) -> dict:
    """El registro de `actualizaciones` también vale para el contrato: se usa la caché diaria si aún no hay
    comprobación propia."""
    c = {"ts": None, "instalada": instalada, "estado": cache_item.get("estado"),
         "disponible": _label_disponible_modelo(cache_item), "detalle": cache_item.get("motivo"),
         "publicado": (cache_item.get("disponible") or {}).get("fecha")}
    if c["estado"] == "actualizacion" and pol["canal"] == "estable":
        edad = _edad_s(c.get("publicado"), ahora)
        if edad is not None and edad < EDAD_ESTABLE_S:
            c["estado"] = "reciente"
            c["detalle"] = "la revisión lleva menos de 24 h; el canal Estable espera"
    return c


def _modelo_de_cache(col: dict, ident: str) -> dict | None:
    cache = col["cache_modelos"]() or {}
    return next((m for m in cache.get("modelos") or [] if isinstance(m, dict) and m.get("id") == ident), None)


def _elemento_modelo(m: dict, reg: dict, cache_item: dict | None, ahora: float) -> dict:
    ident = m["id"]
    elemento = _clave("modelo", ident)
    pol = _politica_de(reg, elemento, "modelo")
    instalada = _label_modelo(m)
    c = _registro(reg, elemento, instalada)
    if c is None and isinstance(cache_item, dict):
        c = _registro_modelo_cache(cache_item, instalada, pol, ahora)
    disponible = (c or {}).get("disponible") if pol["canal"] != "fijado" else None
    estado = _estado_de(pol["canal"], disponible, c)
    if c and c.get("estado") in ("reciente", "retirado", "requiere_cuenta", "error", "sin_origen",
                                 "ausente", "desconocido"):
        estado = c["estado"]
    anterior = _anterior_modelo(ident)
    acciones = [_accion("comprobar", bool(ID_MODELO.fullmatch(ident))),
                _accion("actualizar", estado == "actualizacion" and bool(ID_MODELO.fullmatch(ident)),
                        "solo los modelos del gestor con id válido se actualizan en el sitio"),
                _accion("canal"), _accion("revertir", bool(anterior), "no hay una revisión anterior"),
                _accion("historial")]
    return {"id": elemento, "categoria": "modelo", "nombre": m.get("nombre") or ident,
            "seccion": "Inventario", "clase": m.get("origen") or "sin_origen", "instalada": instalada,
            "disponible": disponible, "canal": pol["canal"], "fijada": pol["fijada"],
            "automatico": pol["automatico"], "estado": estado, "detalle": (c or {}).get("detalle"),
            "publicado": (c or {}).get("publicado"), "comprobado": (c or {}).get("ts"),
            "acciones": acciones, "autorizacion": _estado_autorizacion(reg, elemento, "modelo", pol),
            "riesgo": {"pesos": True, "reinicio": False, "en_uso": None}}


def _anterior_modelo(ident: str) -> str | None:
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    entrada = over.get(ident) if isinstance(over.get(ident), dict) else None
    od = (entrada or {}).get("origen_descarga") or {}
    anterior = od.get("anterior")
    return anterior if isinstance(anterior, str) and re.fullmatch(r"[0-9a-f]{40}", anterior) else None


def elementos(*, categoria: str | None = None, colaboradores=None, ahora: float | None = None) -> dict:
    """Inventario tipado, sin red: lo que la sección de cada elemento necesita para pintar su estado."""
    if categoria is not None and categoria not in CATEGORIAS:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "elementos": [],
                "error": {"codigo": "entrada", "mensaje": f"categoría desconocida: {categoria}"}}
    col = _colaboradores(colaboradores)
    reg = _leer()
    ahora = ahora or time.time()
    salida = []
    if categoria in (None, "motor"):
        versiones = util.leer_json(rutas.estado("versiones.json"), {}) or {}
        for ident, m in sorted(col["motores"].registro().items()):
            if not isinstance(m, dict) or m.get("gestion") not in ("registro", "actualizador"):
                continue
            try:
                if not col["motores"].instalado(ident):
                    continue
            except Exception:   # noqa: BLE001
                continue
            salida.append(_elemento_motor(ident, m, reg, ahora))
    if categoria in (None, "runtime"):
        estado_mlx = col["estado_mlx"]() or {}
        for entrada in estado_mlx.get("entornos") or []:
            if isinstance(entrada, dict) and entrada.get("mlx"):
                salida.append(_entrada_runtime_mlx(entrada, reg, ahora))
        for nombre in _nombres_runtimes():
            salida.append(_elemento_runtime_binario(nombre, reg))
    if categoria in (None, "nodo"):
        for n in col["nodos"].instalados():
            salida.append(_elemento_nodo(n, reg, col["nodos"]))
    if categoria in (None, "modelo"):
        cache = col["cache_modelos"]() or {}
        por_id = {m.get("id"): m for m in cache.get("modelos") or [] if isinstance(m, dict)}
        for m in col["modelos_instalados"]():
            if isinstance(m, dict) and m.get("id"):
                salida.append(_elemento_modelo(m, reg, por_id.get(m["id"]), ahora))
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "generado": _iso(ahora),
            "elementos": salida, "global": _global(reg), "error": None}


# ── comprobación (red solo de metadatos; inyectable) ────────────────────────────────────────────────────────
def comprobar(datos=None, *, colaboradores=None, ahora: float | None = None) -> dict:
    """Comprueba la última versión de cada elemento pedido. Motor y modelo conservan sus contratos."""
    datos = datos or {}
    pedida = datos.get("categoria") if isinstance(datos, dict) else None
    if pedida is not None and pedida not in CATEGORIAS:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": f"categoría desconocida: {pedida}"}}
    col = _colaboradores(colaboradores)
    reg = _leer()
    ahora = ahora or time.time()
    problemas = []
    if pedida in (None, "motor"):
        _comprobar_motores(reg, col, ahora, problemas)
    if pedida in (None, "nodo"):
        _comprobar_nodos(reg, col, ahora, problemas)
    if pedida in (None, "runtime"):
        _comprobar_runtimes(reg, col, ahora, problemas)
    if pedida in (None, "modelo"):
        _comprobar_modelos(reg, col, ahora, problemas)
    nuevos = {k: v for k, v in reg["comprobado"].items() if v.get("ts") == ahora}
    reg = {**_leer(), "limite_hasta": reg.get("limite_hasta")}  # no pisa políticas cambiadas mientras consultaba
    reg["comprobado"].update(nuevos)
    reg["ultima_comprobacion"] = _iso(ahora)
    _guardar(reg)
    lista = elementos(colaboradores=col, ahora=ahora)
    return {**lista, "comprobado": _iso(ahora), "problemas": problemas,
            "politica": {e["id"]: _politica_de(reg, e["id"], e["categoria"]) for e in lista["elementos"]}}


def _problema(problemas: list, elemento: str, mensaje: str) -> None:
    problemas.append({"elemento": elemento, "mensaje": str(mensaje)[:MAX_DETALLE]})


def _comprobar_motores(reg: dict, col: dict, ahora: float, problemas: list) -> None:
    versiones = util.leer_json(rutas.estado("versiones.json"), {}) or {}
    for ident, m in sorted(col["motores"].registro().items()):
        if not isinstance(m, dict):
            continue
        externo = m.get("gestion") == "actualizador" and (m.get("origen") or {}).get("tipo") in ORIGENES_VIGILADOS
        if not externo and m.get("gestion") != "registro":
            continue
        try:
            if not col["motores"].instalado(ident):
                continue
        except Exception:   # noqa: BLE001
            continue
        elemento = _clave("motor", ident)
        pol = _politica_de(reg, elemento, "motor")
        instalada = _version_instalada_motor(ident) or versiones.get(ident)
        if externo:
            _comprobar_externo(reg, col, ident, m, instalada, pol, ahora, problemas)
            continue
        fijado = pol["canal"] == "fijado"
        previo = reg["comprobado"].get(elemento) or {}
        if fijado and util.reciente(previo.get("consultado"), CADA_S, ahora):
            # los motores fijados consultan la fuente como mucho una vez cada 6 h, con la misma vigencia que el resto.
            reg["comprobado"][elemento] = {**previo, "ts": ahora}
            continue
        try:
            info = col["fuente_motor"](ident, "estable" if fijado else pol["canal"])
        except Exception as e:   # noqa: BLE001
            if fijado:   # si no se puede avisar de nada, sigue fijado sin dar error
                reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "fijado",
                                               "disponible": None, "detalle": _detalle_fijado(pol, instalada, None),
                                               "consultado": ahora}
                continue
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "error", "disponible": None,
                                           "detalle": f"{type(e).__name__}: {str(e)[:200]}"}
            _problema(problemas, elemento, f"{type(e).__name__}: {str(e)[:200]}")
            continue
        disponible = str(info.get("version") or "")
        estado = "fijado" if fijado else "actualizacion" if disponible and disponible != instalada else "al_dia"
        if estado == "al_dia":
            # Una versión fijada no puede quedarse atrás sin aviso: se detecta la última estable posterior al pin
            # (con su rueda y digest) y la ficha la muestra con el motivo del pin. La política del motor manda: la
            # pasada no la aplica; solo queda visible para que el usuario decida.
            try:
                desfase = col["desfase_fijada"](ident)
            except Exception as e:   # noqa: BLE001 — el aviso es best-effort: si la detección falla, el motor sigue «al día» en su pin
                desfase = None
                _problema(problemas, elemento, f"aviso de versión fijada no disponible: {type(e).__name__}: {str(e)[:200]}")
            if desfase:
                try:
                    motivo = col["motores"].motivo_fijacion(m)
                except Exception:   # noqa: BLE001
                    motivo = None
                base = f"fijada en {desfase.get('fijada')}; la última estable es {desfase.get('version')}"
                reg["comprobado"][elemento] = {
                    "ts": ahora, "instalada": instalada, "estado": "fijada_atrasada",
                    "disponible": desfase["version"],
                    "info": {k: desfase.get(k) for k in ("version", "asset", "url", "sha256", "commit", "corte",
                                                           "tam", "tipo", "publicada", "attestacion", "fijada")},
                    "detalle": f"{base}. {motivo}"[:MAX_DETALLE] if motivo else base}
                continue
        reg["comprobado"][elemento] = {
            "ts": ahora, "instalada": instalada, "estado": estado,
            "disponible": disponible if estado == "actualizacion" else None,
            "info": {k: info.get(k) for k in ("version", "asset", "url", "sha256", "commit", "corte", "tam",
                                              "tipo", "publicada")},
            "detalle": _detalle_fijado(pol, instalada, disponible) if fijado else None,
            **({"consultado": ahora} if fijado else {})}


def _detalle_fijado(pol: dict, instalada: str | None, publicada: str | None) -> str:
    aviso = f"; hay {publicada} publicada y solo se avisa" if publicada and publicada != instalada else ""
    return f"fijado en {pol['fijada']}{aviso}"


def _comprobar_externo(reg: dict, col: dict, ident: str, m: dict, instalada: str | None, pol: dict, ahora: float,
                       problemas: list) -> None:
    """Motores que instala su propio actualizador: solo se avisa, y se pregunta como mucho cada 6 h."""
    from . import motores
    elemento = _clave("motor", ident)
    c = reg["comprobado"].get(elemento) or {}
    if not util.reciente(c.get("consultado"), CADA_S, ahora) and ahora >= float(reg.get("limite_hasta") or 0):
        try:
            nuevos = col["fuente_externa"](ident, m)
            if hasta := nuevos.get("limite_hasta"):
                reg["limite_hasta"] = hasta
            else:
                c = {**c, **nuevos, "consultado": ahora, "error": None}
        except Exception as e:   # noqa: BLE001 — sin red: se conserva lo último que se supo
            c = {**c, "consultado": ahora - CADA_S + REINTENTO_S, "error": f"{type(e).__name__}: {str(e)[:200]}"}
            _problema(problemas, elemento, c["error"])
    publicada, posterior = c.get("publicada"), motores.es_posterior(c.get("publicada"), instalada)
    if publicada:
        estado = "desconocido" if posterior is None else "actualizacion" if posterior else "al_dia"
    else:
        estado = "error" if c.get("error") else "sin_origen" if c.get("consultado") else "sin_datos"
    detalle = c.get("notas") if posterior else c.get("error")
    if pol["canal"] == "fijado":
        estado, detalle = "fijado", _detalle_fijado(pol, instalada, publicada if posterior else None)
    reg["comprobado"][elemento] = {
        **{k: c.get(k) for k in ("consultado", "publicada", "fecha", "notas", "error")},
        "ts": ahora, "instalada": instalada, "estado": estado, "detalle": detalle,
        "disponible": publicada if estado == "actualizacion" else None}


def _comprobar_nodos(reg: dict, col: dict, ahora: float, problemas: list) -> None:
    for n in col["nodos"].instalados():
        if not n.get("git") or not n.get("remoto"):
            continue
        ident = n["id"]
        elemento = _clave("nodo", ident)
        pol = _politica_de(reg, elemento, "nodo")
        instalada = n.get("etiqueta") or (n.get("commit") or "")[:12] or None
        if pol["canal"] == "fijado":
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "fijado",
                                           "disponible": None}
            continue
        r = col["nodos"].comprobar(ident, canal=pol["canal"])
        if r.get("estado") == "error":
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "error",
                                           "disponible": None,
                                           "detalle": (r.get("error") or {}).get("mensaje")}
            _problema(problemas, elemento, (r.get("error") or {}).get("mensaje") or "error")
            continue
        reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": r.get("estado"),
                                       "disponible": r.get("disponible"), "commit": r.get("commit"),
                                       "publicado": r.get("publicado"), "detalle": r.get("detalle")}


def _comprobar_runtimes(reg: dict, col: dict, ahora: float, problemas: list) -> None:
    try:
        entornos = col["descubrir_mlx"]()
        pypi = col["pypi_mlx"]()
    except Exception as e:   # noqa: BLE001
        _problema(problemas, "runtime", f"{type(e).__name__}: {str(e)[:200]}")
        entornos, pypi = [], None
    for e in entornos:
        elemento = _clave("runtime", _runtime_mlx_id(e))
        pol = _politica_de(reg, elemento, "runtime")
        if pol["canal"] == "fijado":
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": e.mlx, "estado": "fijado", "disponible": None}
            continue
        try:
            d = col["decidir_mlx"](e, pypi, ahora)
        except Exception as error:   # noqa: BLE001
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": e.mlx, "estado": "error", "disponible": None,
                                           "detalle": f"{type(error).__name__}: {str(error)[:200]}"}
            _problema(problemas, elemento, f"{type(error).__name__}: {str(error)[:200]}")
            continue
        disponible = d.version if d.estado == "candidata" else None
        mapa = {"candidata": "actualizacion" if disponible != e.mlx else "al_dia", "al_dia": "al_dia",
                "bloqueada_por_pin": "bloqueado", "protegido": "fijado", "no_apta": "sin_datos",
                "inconcluso": "sin_datos", "error": "error", "vetada": "sin_datos"}
        procesos = []
        if disponible:
            try:
                procesos = col["procesos_mlx"](e.sp)
            except Exception:   # noqa: BLE001
                procesos = []
        reg["comprobado"][elemento] = {"ts": ahora, "instalada": e.mlx,
                                       "estado": mapa.get(d.estado, "sin_datos"), "disponible": disponible,
                                       "detalle": d.bloqueo or (d.mas_nueva and f"la más nueva es {d.mas_nueva}"),
                                       "procesos": procesos}
    for nombre in _nombres_runtimes():
        elemento = _clave("runtime", f"bin/{nombre}")
        pol = _politica_de(reg, elemento, "runtime")
        links = _links_runtime(nombre)
        previo = _registro(reg, elemento, links["actual"])
        if pol["canal"] != "fijado" and previo and previo.get("estado") in ("al_dia", "error"):
            continue   # lo que dijo la última pasada, que es la que pregunta por su versión
        reg["comprobado"][elemento] = {
            "ts": ahora, "instalada": links["actual"],
            "estado": "fijado" if pol["canal"] == "fijado" else "sin_datos", "disponible": None,
            "detalle": None if pol["canal"] == "fijado" else SE_COMPRUEBA_SOLA}


def _comprobar_modelos(reg: dict, col: dict, ahora: float, problemas: list) -> None:
    try:
        col["comprobar_modelos"]()
    except Exception as e:   # noqa: BLE001
        _problema(problemas, "modelo", f"{type(e).__name__}: {str(e)[:200]}")
    cache = col["cache_modelos"]() or {}
    por_id = {m.get("id"): m for m in cache.get("modelos") or [] if isinstance(m, dict)}
    for m in col["modelos_instalados"]():
        if not isinstance(m, dict) or not m.get("id"):
            continue
        ident = m["id"]
        elemento = _clave("modelo", ident)
        pol = _politica_de(reg, elemento, "modelo")
        instalada = _label_modelo(m)
        c = por_id.get(ident)
        if pol["canal"] == "fijado":
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "fijado",
                                           "disponible": None}
            continue
        if not c:
            reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": "sin_datos",
                                           "disponible": None, "detalle": "sin comprobación para este modelo"}
            continue
        estado = c.get("estado")
        publicado = (c.get("disponible") or {}).get("fecha")
        detalle = c.get("motivo")
        disponible = _label_disponible_modelo(c)
        if estado == "actualizacion" and pol["canal"] == "estable":
            edad = _edad_s(publicado, ahora)
            if edad is not None and edad < EDAD_ESTABLE_S:
                estado = "reciente"
                detalle = "la revisión lleva menos de 24 h; el canal Estable espera"
        reg["comprobado"][elemento] = {"ts": ahora, "instalada": instalada, "estado": estado,
                                       "disponible": disponible, "publicado": publicado, "detalle": detalle,
                                       "info": {"fecha": publicado}}


# ── simulacion (solo dentro del aislamiento de GESTOR_PRUEBA) ─────────────────────────────────────────────
def _fase_simulada_s() -> float:
    """Duración de cada fase simulada; `BRIDA_SIMULACION_FASE_S` solo para la app de pruebas."""
    try:
        valor = float(os.environ.get("BRIDA_SIMULACION_FASE_S", "0.9") or 0.9)
    except ValueError:
        return 0.9
    return min(10.0, max(0.0, valor))


SIMULACION_FASE_S = _fase_simulada_s()


def _simulacion_pedida(datos) -> bool:
    """Modo simulado de la app de pruebas: solo con `GESTOR_PRUEBA` o `BRIDA_ACTUALIZACIONES_SIMULADAS=1`.

    Sirve para enseñar el impacto, el progreso, la cancelación y la vuelta atrás sin tocar el equipo. Nunca
    sustituye una acción real: sin aislamiento ni la variable explícita de simulación, la marca se ignora y
    sigue el camino normal. La respuesta lo declara con `simulado: true`."""
    if not isinstance(datos, dict) or datos.get("simulacion") is not True:
        return False
    return bool(rutas.PRUEBA) or os.environ.get("BRIDA_ACTUALIZACIONES_SIMULADAS") == "1"


def _huella_simulada(elemento: str, accion: str) -> str:
    return _huella({"simulacion": True, "elemento": elemento, "accion": accion})


def _preparar_simulado(base: dict, categoria: str, ident: str, accion: str, pol: dict, col: dict) -> dict:
    elemento = base["elemento"]
    instalada = _instalada_de(categoria, ident, col) or "sin dato"
    destino = "9.9.9-simulado"
    base.update(
        plan={"simulado": True, "de": instalada, "a": destino},
        confirmacion={"requerida": True, "huella": _huella_simulada(elemento, accion), "confirmado": False},
        simulado=True,
        simulacion=True,
        impacto={"tipo": categoria, "de": instalada, "a": destino, "bytes": 48 * 1024 * 1024,
                 "pesos": categoria == "modelo", "reinicio": categoria != "modelo",
                 "conserva": "instantánea simulada; no se escribe nada en el equipo",
                 "en_uso": None, "simulado": True},
        snapshot={"se_creara": True, "contenido": "estado actual (simulado: no se escribe)"},
        efectos=["simulación: se enseña el impacto sin descargar ni instalar",
                 "simulación: la prueba de humo se resuelve en falso para ver la vuelta atrás"])
    return base


def _espera_simulada(elemento: str) -> None:
    fin = time.monotonic() + SIMULACION_FASE_S
    while time.monotonic() < fin:
        if _cancelado(elemento):
            raise Cancelada()
        time.sleep(0.05)


def _aplicar_simulado(datos: dict, categoria: str, elemento: str, accion: str,
                      ahora: float) -> dict:
    base = _base(accion, categoria, elemento)
    huella = _huella_simulada(elemento, accion)
    conf = datos.get("confirmacion")
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {**base, "estado": "error",
                "error": {"codigo": "confirmacion",
                          "mensaje": "la simulación exige la confirmación ligada a su huella"}}
    _limpiar_cancelacion()
    try:
        _checkpoint(elemento, accion, "instantanea", "simulación: instantánea del estado actual", ahora)
        _espera_simulada(elemento)
        _checkpoint(elemento, accion, "ejecutando", "simulación: aplicando el cambio", ahora)
        _espera_simulada(elemento)
        _checkpoint(elemento, accion, "verificando", "simulación: prueba de humo", ahora)
        _espera_simulada(elemento)
    except Cancelada:
        res = {**base, "estado": "cancelado", "cancelado": True, "simulado": True,
               "snapshot": {"se_creara": True, "simulado": True},
               "error": {"codigo": "cancelado",
                         "mensaje": "cancelado en un punto seguro: se revirtió lo simulado y no se aplicó nada"}}
    else:
        res = {**base, "estado": "fallido", "revertido": True, "simulado": True,
               "snapshot": {"se_creara": True, "id": "simulado", "simulado": True,
                            "contenido": "estado anterior restaurado (simulación)"},
               "efectos": ["simulación: el cambio quedó aplicado un instante",
                           "la prueba de humo falló y se restauró el estado anterior automáticamente"],
               "error": {"codigo": "humo",
                         "mensaje": "La prueba de humo falló (simulación): el servicio no respondió. "
                                    "Se restauró la versión anterior automáticamente; no hay nada que deshacer."}}
    _progreso(elemento, accion, _fase_final(res), (res.get("error") or {}).get("mensaje"), ahora)
    _limpiar_cancelacion()   # una solicitud ya atendida no debe quedar como pendiente
    return res


# ── preparar: impacto, snapshot previsto y huella ──────────────────────────────────────────────────────────
def preparar(datos, *, colaboradores=None, ahora: float | None = None) -> dict:
    """Prepara UNA acción sobre UN elemento. No escribe nada: devuelve impacto, snapshot previsto y huella."""
    datos = datos if isinstance(datos, dict) else {}
    elemento = datos.get("elemento")
    accion = datos.get("accion") or "actualizar"
    try:
        categoria, ident = _partir(elemento)
    except ValueError as e:
        return _error(_base(accion, "", str(elemento or "")), "entrada", str(e))
    if accion not in ACCIONES:
        return _error(_base(accion, categoria, elemento), "entrada", f"acción no válida: {accion}")
    if accion in ("activar", "desactivar") and categoria != "nodo":
        return _error(_base(accion, categoria, elemento), "entrada", "solo los nodos se encienden o apagan")
    col = _colaboradores(colaboradores)
    reg = _leer()
    pol = _politica_de(reg, elemento, categoria)
    base = {**_base(accion, categoria, elemento), "politica": pol}
    if accion == "actualizar" and pol["canal"] == "fijado":
        return _error(base, "fijado", f"el elemento está fijado en {pol['fijada'] or 'una versión'}; "
                                      "quita el fijado para actualizarlo", "fijado")
    if _simulacion_pedida(datos):
        return _preparar_simulado(base, categoria, ident, accion, pol, col)
    if accion == "revertir":
        return _preparar_revertir(base, categoria, ident, datos, col, ahora or time.time())
    if accion in ("activar", "desactivar"):
        return _preparar_encendido(base, ident, accion, col)
    if categoria == "motor":
        return _preparar_motor(base, ident, pol, col)
    if categoria == "runtime":
        return _preparar_runtime(base, ident, pol, col, datos, reg, ahora or time.time())
    if categoria == "nodo":
        return _preparar_nodo(base, ident, pol, col, datos)
    return _preparar_modelo(base, ident, pol, col, reg, ahora or time.time())


def _preparar_motor(base: dict, ident: str, pol: dict, col: dict) -> dict:
    try:
        instalada = _version_instalada_motor(ident)
        prop = col["propuesta_motor"](ident, fuente=lambda i: col["fuente_motor"](i, pol["canal"]))
    except Exception as e:   # noqa: BLE001
        return _error(base, "red", f"{type(e).__name__}: {str(e)[:200]}")
    if prop.get("estado") != "preparado":
        err = prop.get("error") or {}
        return _error(base, err.get("codigo") or "origen",
                      err.get("mensaje") or "no hay una versión que proponer", prop.get("estado") or "error")
    if prop.get("version") == instalada:
        return {**base, "estado": "al_dia", "impacto": {"tipo": "motor", "de": instalada, "a": instalada},
                "detalle": "ya está en la última versión del canal"}
    actual, anterior = _enlaces_motor(ident)
    base.update(
        plan=prop, confirmacion=prop.get("confirmacion"),
        impacto={"tipo": "motor", "motor": ident, "de": instalada, "a": prop.get("version"),
                 "bytes": prop.get("bytes_artefacto"), "pesos": False, "reinicio": True,
                 "conserva": f"«anterior» = {actual or '—'}; las versiones las conserva motores-instalados.json",
                 "en_uso": None},
        snapshot={"se_creara": True, "contenido": "versión activa, enlace anterior y versiones conservadas"},
        efectos=[f"propone {prop.get('version')} desde {prop.get('origen_oficial')}",
                 "se descarga y verifica su SHA-256 en staging antes de tocar `actual`",
                 "prueba real en turno separado; un fallo deja la versión actual y lo dice"])
    return base


def _preparar_modelo(base: dict, ident: str, pol: dict, col: dict, reg: dict, ahora: float) -> dict:
    if not ID_MODELO.fullmatch(ident):
        return _error(base, "entrada", "solo los modelos con id del gestor se actualizan en el sitio")
    c = reg["comprobado"].get(_clave("modelo", ident))
    if not isinstance(c, dict):
        cache_item = _modelo_de_cache(col, ident)
        if cache_item is None:
            return _error(base, "sin_datos", "comprueba antes las actualizaciones de este modelo")
        instalada = _instalada_de("modelo", ident, col)
        c = _registro_modelo_cache(cache_item, instalada, pol, ahora)
    estado = c.get("estado")
    if estado not in ("actualizacion", "reciente"):
        return {**base, "estado": estado if estado in ("al_dia", "retirado", "requiere_cuenta", "error",
                                                       "ausente", "desconocido") else
                "al_dia", "detalle": c.get("detalle") or "no hay una revisión nueva"}
    if estado == "reciente" and pol["canal"] == "estable":
        return _error(base, "reciente", c.get("detalle") or "la revisión es más nueva que 24 h; espera o usa Beta",
                      "reciente")
    try:
        plan = col["preparar_modelo"]({"version_contrato": VERSION_CONTRATO, "modelo_id": ident})
    except Exception as e:   # noqa: BLE001
        return _error(base, "red", f"{type(e).__name__}: {str(e)[:200]}")
    if plan.get("estado") != "preparado":
        err = plan.get("error") or {}
        return _error(base, err.get("codigo") or "plan", err.get("mensaje") or "no se pudo preparar el plan",
                      plan.get("estado") or "error")
    p = plan.get("plan") or {}
    base.update(
        plan=plan, confirmacion=plan.get("confirmacion"),
        impacto={"tipo": "modelo", "modelo": ident, "de": p.get("de"), "a": p.get("a"),
                 "bytes": plan.get("bytes_a_descargar") or 0, "pesos": True, "reinicio": False,
                 "conserva": plan.get("conserva"), "cambia_pesos": (c.get("info") or {}).get("cambia_pesos"),
                 "en_uso": None},
        snapshot={"se_creara": True, "contenido": "revisión instalada y puntero anterior del override"},
        efectos=["descarga la revisión nueva con un plan y su verificación",
                 "conserva la revisión anterior en disco hasta que la nueva cargue",
                 "la vuelta atrás es a la revisión anterior, con huella"])
    return base


def _preparar_nodo(base: dict, ident: str, pol: dict, col: dict, datos: dict) -> dict:
    r = col["nodos"].comprobar(ident, canal=pol["canal"] if pol["canal"] != "fijado" else "estable")
    if r.get("estado") == "error":
        return _error(base, (r.get("error") or {}).get("codigo") or "origen",
                      (r.get("error") or {}).get("mensaje") or "no se pudo comprobar el nodo")
    if r.get("estado") != "actualizacion":
        return {**base, "estado": r.get("estado") or "sin_datos", "detalle": r.get("detalle"),
                "impacto": {"tipo": "nodo", "nodo": ident, "de": r.get("instalada"), "a": r.get("instalada")}}
    destino = datos.get("destino") or r.get("commit") or r.get("disponible")
    if not isinstance(destino, str) or not destino or ".." in destino or "\\" in destino or len(destino) > 128:
        return _error(base, "entrada", "destino del nodo no válido")
    huella = _huella({"accion": "actualizaciones.nodo", "elemento": _clave("nodo", ident),
                      "de": r.get("instalada"), "a": r.get("disponible"), "destino": destino})
    requisitos = next((n.get("requisitos") for n in col["nodos"].instalados() if n["id"] == ident), None)
    base.update(
        plan={"id": ident, "destino": destino, "de": r.get("instalada"), "a": r.get("disponible")},
        confirmacion={"requerida": True, "huella": huella, "confirmado": False},
        impacto={"tipo": "nodo", "nodo": ident, "de": r.get("instalada"), "a": r.get("disponible"),
                 "commit": destino, "pesos": False, "reinicio": True, "requisitos": requisitos,
                 "comfyui_activo": None,
                 "conserva": "snapshot del conjunto de nodos antes de cambiar"},
        snapshot={"se_creara": True, "contenido": "estado de todos los nodos: commit, remoto y encendido"},
        efectos=["se guarda un snapshot del conjunto de nodos antes de tocar",
                 "prueba de humo de sintaxis; si falla, vuelve al commit actual",
                 "requirements.txt solo se compara: no se instala ni se ejecuta install.py"])
    return base


def _preparar_runtime(base: dict, ident: str, pol: dict, col: dict, datos: dict, reg: dict,
                      ahora: float) -> dict:
    if ident.startswith("mlx/"):
        e = _entorno_mlx(ident, col)
        if e is None:
            return _error(base, "entorno", "ese entorno MLX ya no está instalado")
        try:
            d = col["decidir_mlx"](e, col["pypi_mlx"](), ahora)
        except Exception as error:   # noqa: BLE001
            return _error(base, "red", f"{type(error).__name__}: {str(error)[:200]}")
        if d.estado != "candidata":
            return {**base, "estado": "al_dia" if d.estado == "al_dia" else "sin_datos",
                    "detalle": d.bloqueo or (f"la más nueva es {d.mas_nueva}" if d.mas_nueva else None),
                    "impacto": {"tipo": "runtime", "clase": "mlx", "entorno": e.id, "de": e.mlx, "a": e.mlx}}
        pids = col["procesos_mlx"](e.sp) if d.version else []
        huella = _huella({"accion": "actualizaciones.runtime", "elemento": _clave("runtime", ident),
                          "clase": "mlx", "de": e.mlx, "a": d.version})
        base.update(
            plan={"clase": "mlx", "entorno": e.id, "de": e.mlx, "a": d.version},
            confirmacion={"requerida": True, "huella": huella, "confirmado": False},
            impacto={"tipo": "runtime", "clase": "mlx", "entorno": e.id, "mlx": {"de": e.mlx, "a": d.version},
                     "pesos": False, "reinicio": bool(pids), "procesos": pids,
                     "conserva": f"MLX {e.mlx} queda en .mlx-anterior-{e.mlx} (vuelta atómica)",
                     "lockfile": "snapshot de las distribuciones del entorno antes del cambio"},
            snapshot={"se_creara": True, "contenido": "dists del entorno (lockfile) y versión MLX activa"},
            efectos=[f"prueba {d.version} en sombra sin tocar el entorno",
                     "si el veredicto no es favorable o el cambio no arranca, se deshace",
                     "nunca se aplica con procesos que tengan ese MLX cargado"])
        return base
    nombre = ident.split("/", 1)[1] if "/" in ident else ""
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,40}", nombre):
        return _error(base, "entrada", "runtime binario no válido")
    links = col["links_runtime"](nombre)
    if not links["actual"]:
        return _error(base, "entrada", f"el runtime «{nombre}» no tiene enlace actual")
    huella = _huella({"accion": "actualizaciones.runtime", "elemento": _clave("runtime", ident),
                      "clase": "binario", "de": links["actual"], "anterior": links["anterior"]})
    base.update(
        plan={"clase": "binario", "runtime": nombre, "de": links["actual"]},
        confirmacion={"requerida": True, "huella": huella, "confirmado": False},
        impacto={"tipo": "runtime", "clase": "binario", "runtime": nombre, "de": links["actual"],
                 "anterior": links["anterior"], "pesos": False, "reinicio": True,
                 "conserva": "enlaces actual/anterior y las versiones que conserva runtimes-locales",
                 "versiones": links["versiones"]},
        snapshot={"se_creara": True, "contenido": "enlaces actual/anterior, versiones en disco y dists si es MLX"},
        efectos=[f"lanza runtimes-locales solo para «{nombre}»",
                 "verifica el arranque del binario activo; si no responde, vuelve a los enlaces del snapshot"])
    return base


def _preparar_encendido(base: dict, ident: str, accion: str, col: dict) -> dict:
    actual = next((n for n in col["nodos"].instalados() if n["id"] == ident), None)
    if actual is None:
        return _error(base, "entrada", "el nodo no está instalado")
    if bool(actual.get("habilitado")) == (accion == "activar"):
        return {**base, "estado": "al_dia", "detalle": "ya está así"}
    huella = _huella({"accion": "actualizaciones.nodo", "elemento": _clave("nodo", ident), "cambio": accion})
    base.update(plan={"id": ident}, confirmacion={"requerida": True, "huella": huella, "confirmado": False},
                impacto={"tipo": "nodo", "nodo": ident, "habilitado": accion == "activar", "pesos": False,
                         "reinicio": True, "conserva": "la carpeta se renombra con .disabled; no se borra"},
                snapshot={"se_creara": False},
                efectos=["renombrado reversible: no se borra nada del nodo"])
    return base


def _preparar_revertir(base: dict, categoria: str, ident: str, datos: dict, col: dict,
                       ahora: float) -> dict:
    if categoria == "motor":
        try:
            prep = col["preparar_revertir_motor"](ident)
        except Exception as e:   # noqa: BLE001
            return _error(base, "rollback", f"{type(e).__name__}: {str(e)[:200]}")
        if prep.get("estado") != "preparado":
            return _error(base, (prep.get("error") or {}).get("codigo") or "sin_anterior",
                          (prep.get("error") or {}).get("mensaje") or "no hay versión anterior",
                          prep.get("estado") or "no_disponible")
        base.update(plan=prep, confirmacion=prep.get("confirmacion"),
                    impacto={"tipo": "motor", "motor": ident, "de": prep.get("de"), "a": prep.get("a"),
                             "pesos": False, "reinicio": True, "conserva": "la versión que se deja sigue en disco",
                             "en_uso": None},
                    snapshot={"se_creara": True, "contenido": "enlaces actual/anterior antes de intercambiar"},
                    efectos=prep.get("efectos") or [])
        return base
    if categoria == "modelo":
        try:
            prep = col["preparar_revertir_modelo"](ident)
        except Exception as e:   # noqa: BLE001
            return _error(base, "rollback", f"{type(e).__name__}: {str(e)[:200]}")
        if prep.get("estado") != "preparado":
            return _error(base, (prep.get("error") or {}).get("codigo") or "sin_anterior",
                          (prep.get("error") or {}).get("mensaje") or "no hay revisión anterior",
                          prep.get("estado") or "no_disponible")
        base.update(plan=prep, confirmacion=prep.get("confirmacion"),
                    impacto={"tipo": "modelo", "modelo": ident, "de": prep.get("de"), "a": prep.get("a"),
                             "pesos": True, "reinicio": False, "conserva": "la revisión actual sigue en disco",
                             "en_uso": None},
                    snapshot={"se_creara": True, "contenido": "revisión activa antes de volver"},
                    efectos=prep.get("efectos") or [])
        return base
    if categoria == "nodo":
        sid = datos.get("snapshot_id")
        if not sid:
            historial_nodos = col["nodos"].historial(elemento=ident, limite=1)
            sid = (historial_nodos[0] or {}).get("id") if historial_nodos else None
        if not sid:
            return _error(base, "sin_snapshot", "no hay snapshots de este nodo", "no_disponible")
        huella = _huella({"accion": "actualizaciones.revertir", "elemento": _clave("nodo", ident),
                          "snapshot_id": sid})
        base.update(plan={"snapshot_id": sid}, confirmacion={"requerida": True, "huella": huella,
                                                             "confirmado": False},
                    impacto={"tipo": "nodo", "nodo": ident, "snapshot": sid, "pesos": False, "reinicio": True,
                             "conserva": "se guarda el estado actual antes de restaurar"},
                    snapshot={"se_creara": True, "contenido": "estado actual del conjunto antes de restaurar"},
                    efectos=["restaura commits y encendido del snapshot",
                             "si la prueba de humo falla, vuelve al estado previo a la restauración"])
        return base
    if ident.startswith("mlx/"):
        e = _entorno_mlx(ident, col)
        if e is None:
            return _error(base, "entorno", "ese entorno MLX ya no está instalado")
        huella = _huella({"accion": "actualizaciones.revertir", "elemento": _clave("runtime", ident),
                          "clase": "mlx", "a": "anterior"})
        base.update(plan={"clase": "mlx", "entorno": e.id},
                    confirmacion={"requerida": True, "huella": huella, "confirmado": False},
                    impacto={"tipo": "runtime", "clase": "mlx", "entorno": e.id, "de": e.mlx, "a": "anterior",
                             "pesos": False, "reinicio": True,
                             "conserva": "la versión actual queda como nueva anterior"},
                    snapshot={"se_creara": True, "contenido": "dists del entorno antes de volver"},
                    efectos=["vuelve a la copia .mlx-anterior; la actual queda como anterior",
                             "verifica el arranque con la versión restaurada"])
        return base
    nombre = ident.split("/", 1)[1] if "/" in ident else ""
    links = col["links_runtime"](nombre)
    if not links["actual"]:
        return _error(base, "entrada", f"el runtime «{nombre}» no tiene enlace actual")
    sid = datos.get("snapshot_id")
    huella = _huella({"accion": "actualizaciones.revertir", "elemento": _clave("runtime", ident),
                      "snapshot_id": sid, "anterior": links["anterior"]})
    base.update(plan={"clase": "binario", "runtime": nombre, "snapshot_id": sid},
                confirmacion={"requerida": True, "huella": huella, "confirmado": False},
                impacto={"tipo": "runtime", "clase": "binario", "runtime": nombre, "de": links["actual"],
                         "a": links["anterior"], "pesos": False, "reinicio": True,
                         "conserva": "las versiones siguen en disco"},
                snapshot={"se_creara": True, "contenido": "enlaces actual/anterior antes de volver"},
                efectos=["reapunta los enlaces del snapshot (o intercambia actual/anterior)",
                         "verifica el arranque; si falla, restaura los enlaces previos"])
    return base


# ── progreso y cancelación ─────────────────────────────────────────────────────────────────────────────────
class Cancelada(Exception):
    """La persona pidió cancelar antes de que el cambio empezara: no se toca nada."""


def _ruta_progreso() -> str:
    return rutas.estado("actualizaciones/progreso.json")


def _ruta_cancelacion() -> str:
    return rutas.estado("actualizaciones/solicitud-cancelacion.json")


def _leer_progreso() -> dict:
    try:
        datos = util.leer_json(_ruta_progreso(), {}) or {}
    except (OSError, ValueError):
        return {}
    return datos if isinstance(datos, dict) else {}


def _progreso(elemento: str, accion: str, fase: str, detalle: str | None = None,
              ahora: float | None = None) -> None:
    """Deja la fase real de la operación para que la app la lea. Nunca tumba la operación."""
    previo = _leer_progreso()
    desde = previo.get("desde") if previo.get("elemento") == elemento \
        and previo.get("accion") == accion and isinstance(previo.get("desde"), str) else _iso(ahora)
    try:
        util.guardar_json(_ruta_progreso(), {
            "version_contrato": VERSION_CONTRATO, "elemento": elemento, "accion": accion, "fase": fase,
            "detalle": " ".join(str(detalle).split())[:MAX_DETALLE] if detalle else None,
            "desde": desde, "actualizado": _iso(ahora)})
    except OSError:
        pass


def _solicitud_de_cancelacion() -> dict:
    try:
        datos = util.leer_json(_ruta_cancelacion(), {}) or {}
    except (OSError, ValueError):
        return {}
    return datos if isinstance(datos, dict) else {}


def _cancelado(elemento: str) -> bool:
    return _solicitud_de_cancelacion().get("elemento") == elemento


def _limpiar_cancelacion() -> None:
    try:
        os.remove(_ruta_cancelacion())
    except OSError:
        pass


def _checkpoint(elemento: str, accion: str, fase: str, detalle: str | None, ahora: float | None = None) -> None:
    """Punto seguro: publica la fase y obedece una cancelación pedida antes de empezar a tocar nada."""
    _progreso(elemento, accion, fase, detalle, ahora)
    if _cancelado(elemento):
        raise Cancelada()


def cancelar(datos, *, ahora: float | None = None) -> dict:
    """Pide cancelar la operación en curso de UN elemento. Se obedece en el siguiente punto seguro."""
    elemento = (datos or {}).get("elemento") if isinstance(datos, dict) else None
    try:
        _partir(elemento)
    except ValueError as e:
        return _error({"version_contrato": VERSION_CONTRATO, "elemento": str(elemento or "")}, "entrada", str(e))
    solicitado = _iso(ahora)
    try:
        util.guardar_json(_ruta_cancelacion(), {"elemento": elemento, "solicitado": solicitado})
    except OSError as error:
        return _error({"version_contrato": VERSION_CONTRATO, "elemento": elemento}, "estado",
                      f"no se pudo registrar la cancelación: {error}")
    return {"version_contrato": VERSION_CONTRATO, "estado": "solicitado", "elemento": elemento,
            "solicitado": solicitado, "error": None}


def progreso(datos=None) -> dict:
    """Fase real de la última operación de un elemento (o de la última, sin filtro)."""
    elemento = (datos or {}).get("elemento") if isinstance(datos, dict) else None
    previo = _leer_progreso()
    if not previo or (elemento and previo.get("elemento") != elemento):
        return {"version_contrato": VERSION_CONTRATO, "estado": "sin_progreso",
                "elemento": elemento, "error": None}
    return {**previo, "estado": "ok",
            "cancelacion_solicitada": _solicitud_de_cancelacion().get("elemento") == previo.get("elemento"),
            "error": None}


# ── aplicar ─────────────────────────────────────────────────────────────────────────────────────────────────
def aplicar(datos, *, colaboradores=None, ahora: float | None = None) -> dict:
    """Ejecuta una acción preparada y confirmada. Sin confirmación ligada a la huella no se hace nada."""
    datos = datos if isinstance(datos, dict) else {}
    elemento = datos.get("elemento")
    accion = datos.get("accion") or "actualizar"
    try:
        categoria, ident = _partir(elemento)
    except ValueError as e:
        return _error(_base(accion, "", str(elemento or "")), "entrada", str(e))
    col = _colaboradores(colaboradores)
    ahora = ahora or time.time()
    reg = _leer()
    pol = _politica_de(reg, elemento, categoria)
    if accion == "actualizar" and pol["canal"] == "fijado":
        return _error(_base(accion, categoria, elemento), "fijado",
                      f"el elemento está fijado en {pol['fijada'] or 'una versión'}", "fijado")
    if _simulacion_pedida(datos):
        return _aplicar_simulado(datos, categoria, elemento, accion, ahora)
    plan = datos.get("plan") if isinstance(datos.get("plan"), dict) else None
    prep = None
    if categoria in ("nodo", "runtime") or plan is None:
        prep = preparar({**datos, "accion": accion}, colaboradores=col, ahora=ahora)
        if prep.get("estado") != "preparado":
            return prep
        plan = prep.get("plan")
        huella = (prep.get("confirmacion") or {}).get("huella")
    else:
        huella = (plan.get("confirmacion") or {}).get("huella") \
                 or (datos.get("confirmacion") or {}).get("huella")
    conf = datos.get("confirmacion")
    base = {**_base(accion, categoria, elemento), "politica": pol,
            "impacto": (prep or {}).get("impacto") or {}, "plan": plan}
    if not isinstance(conf, dict) or conf.get("confirmado") is not True:
        return {**base, "estado": "error", "confirmacion": (prep or {}).get("confirmacion"),
                "error": {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella preparada"}}
    if not huella or conf.get("huella") != huella:
        return {**base, "estado": "error", "confirmacion": (prep or {}).get("confirmacion"),
                "error": {"codigo": "confirmacion", "mensaje": "la huella no es la de esta preparación"}}
    if categoria == "motor" and accion != "revertir" and (plan or {}).get("motor") != ident:
        return {**base, "estado": "error",
                "error": {"codigo": "entrada",
                          "mensaje": f"el plan es de otro motor: se pidió {ident} y el plan trae "
                                    f"{(plan or {}).get('motor') or 'ninguno'}"}}
    from . import firmas
    if categoria in ("nodo", "runtime"):
        accion_firma = ("actualizaciones.revertir" if accion == "revertir" else
                        "actualizaciones.nodo" if categoria == "nodo" else "actualizaciones.runtime")
    elif categoria == "motor":
        accion_firma = "motor.revertir" if accion == "revertir" else "motor.instalar"
    else:
        accion_firma = "actualizar_modelo.revertir" if accion == "revertir" else "actualizar_modelo.ejecutar"
    with firmas.verificacion(conf, accion=accion_firma, huella=huella) as v:
        if v.error:
            return {**base, "estado": "error", "error": {"codigo": "firma", "mensaje": v.error["mensaje"]}}
        # Último punto antes de la primera escritura: si la ranura cambió desde que se fijó, no se toca nada.
        if error := v.revalidar():
            return {**base, "estado": "error", "error": {"codigo": "firma", "mensaje": error["mensaje"]}}
        if categoria == "motor" and accion != "revertir":
            from . import instalar_motor
            iniciar_motor = col.get("iniciar_motor")
            funcion_iniciar = iniciar_motor
            while isinstance(funcion_iniciar, partial):
                funcion_iniciar = funcion_iniciar.func
            if funcion_iniciar is instalar_motor.iniciar:
                # La misma firma de un solo uso ya se verificó con esta huella; el atajo vive solo en este efecto.
                col = {**col, "iniciar_motor": partial(iniciar_motor, _firma_verificada=True)}
        return _aplicar_verificado(base, categoria, ident, accion, plan, conf, pol, col, ahora)


def _aplicar_verificado(base: dict, categoria: str, ident: str, accion: str, plan: dict, conf: dict, pol: dict,
                        col: dict, ahora: float) -> dict:
    """El efecto de una acción ya verificada. Solo se llama dentro de `firmas.verificacion()`, que mantiene la ranura
    fijada hasta que termina."""
    clave = _clave(categoria, ident)
    _limpiar_cancelacion()
    _checkpoint(clave, accion, "instantanea", "creando la instantánea del estado actual", ahora)
    try:
        res = _ejecutar(base, categoria, ident, accion, plan, conf, pol, col, ahora)
    except Cancelada:
        res = {**base, "estado": "cancelado", "cancelado": True, "snapshot": {"se_creara": False},
               "error": {"codigo": "cancelado",
                         "mensaje": "cancelado antes de tocar nada; no se aplicó ningún cambio"}}
    except Exception as e:   # noqa: BLE001 — un fallo se informa; nunca deja el contrato sin respuesta
        res = {**base, "estado": "fallido", "error": {"codigo": "ejecucion",
                                                      "mensaje": f"{type(e).__name__}: {str(e)[:200]}"}}
    _progreso(clave, accion, _fase_final(res),
              (res.get("error") or {}).get("mensaje"), ahora)
    _limpiar_cancelacion()   # una solicitud ya atendida no debe quedar como pendiente
    return res


def _fase_final(res: dict) -> str:
    if res.get("estado") in ("completado", "al_dia", "parcial"):
        return "terminado"
    if res.get("estado") == "cancelado":
        return "cancelado"
    return "revertido" if res.get("revertido") else "fallido"


def _ejecutar(base: dict, categoria: str, ident: str, accion: str, plan: dict, conf: dict, pol: dict,
              col: dict, ahora: float) -> dict:
    _progreso(base["elemento"], accion, "ejecutando", "aplicando el cambio y su prueba de humo", ahora)
    if categoria == "motor":
        snap = _snapshot_de("motor", ident, col, f"{accion} {ident}", ahora)
        if accion == "revertir":
            res = col["revertir_motor"]({"version_contrato": VERSION_CONTRATO, "motor": ident,
                                         "confirmacion": conf})
        else:
            res = col["iniciar_motor"]({**plan, "confirmacion": conf},
                                       fuente=lambda i: col["fuente_motor"](i, pol["canal"]))
        return _envolver(base, res, snap)
    if categoria == "modelo":
        snap = _snapshot_de("modelo", ident, col, f"{accion} {ident}", ahora)
        if accion == "revertir":
            res = col["revertir_modelo"]({"version_contrato": VERSION_CONTRATO, "modelo_id": ident,
                                          "confirmacion": conf})
        else:
            res = col["ejecutar_modelo"]({**plan, "confirmacion": conf})
        return _envolver(base, res, snap)
    if categoria == "nodo":
        if accion in ("activar", "desactivar"):
            res = col["nodos"].encender(ident) if accion == "activar" else col["nodos"].apagar(ident)
            return _envolver(base, res, {"se_creara": False})
        snap = col["nodos"].snapshot(motivo=f"{accion} {ident}")
        if accion == "revertir":
            res = col["nodos"].restaurar(plan.get("snapshot_id") or "")
        else:
            res = col["nodos"].actualizar(ident, canal=pol["canal"], destino=plan.get("destino"))
            if (res.get("estado") not in ("completado", "al_dia", "parcial") and not res.get("revertido")
                    and (res.get("error") or {}).get("codigo") != "entrada"):
                vuelta = col["nodos"].restaurar(snap.get("id") or "")
                res = {**res, "revertido": vuelta.get("estado") == "completado",
                       "restauracion": vuelta.get("estado")}
        return _envolver(base, res, snap)
    nombre = ident.split("/", 1)[1] if "/" in ident else ""
    if ident.startswith("mlx/"):
        e = _entorno_mlx(ident, col)
        if e is None:
            return _error(base, "entorno", "ese entorno MLX ya no está instalado")
        snap = _snapshot_mlx(e, f"{accion} {ident}", ahora)
        if accion == "revertir":
            try:
                res = col["volver_mlx"](e, _mlx_anterior(e.sp))
            except Exception as error:   # noqa: BLE001
                res = {"version_contrato": VERSION_CONTRATO, "estado": "fallido",
                       "error": {"codigo": "rollback", "mensaje": f"{type(error).__name__}: {str(error)[:200]}"}}
            return _envolver(base, res, snap)
        try:
            res = col["actualizar_mlx"](e, ahora, col["pypi_mlx"])
        except Exception as error:   # noqa: BLE001
            res = {"version_contrato": VERSION_CONTRATO, "estado": "fallido",
                   "error": {"codigo": "runtime", "mensaje": f"{type(error).__name__}: {str(error)[:200]}"}}
        estado = res.get("estado")
        if estado in ("no_apta", "inconcluso", "vetada", "error"):
            res = {**res, "estado": "fallido",
                   "error": res.get("error") or {"codigo": "veredicto",
                                                 "mensaje": res.get("detalle") or "el veredicto no fue favorable"}}
        elif estado == "aplazada":
            res = {**res, "estado": "aplazado"}
        elif estado in ("actualizada", "al_dia", "apta_en_seco"):
            res = {**res, "estado": "completado" if estado != "al_dia" else "al_dia"}
        return _envolver(base, res, snap)
    return _ejecutar_binario(base, ident, nombre, accion, plan, col, ahora, pedido=True)


def _envolver(base: dict, res: dict, snap: dict) -> dict:
    estado = res.get("estado") or "error"
    return {**base, "estado": estado, "resultado": res, "snapshot": snap,
            "revertido": bool(res.get("revertido")), "error": res.get("error")}


def _olvidar_snapshot(snap: dict) -> None:
    """No cambió nada: guardarlo solo empujaría fuera del historial a los que sí sirven para volver."""
    reg = _leer()
    if reg["snapshots"].pop(snap.get("id"), None) is not None:
        _guardar(reg)
        with contextlib.suppress(OSError):
            os.remove(os.path.join(_dir_snapshots(), str(snap.get("archivo"))))


def _ejecutar_binario(base: dict, ident: str, nombre: str, accion: str, plan: dict, col: dict,
                      ahora: float, *, pedido: bool = False) -> dict:
    """Con `pedido` lo quiere la persona: también se cambia una versión que puso ella, y la suya queda en `anterior`."""
    from . import motores_prueba
    links_previos = col["links_runtime"](nombre)
    snap = _snapshot_de("runtime", ident, col, f"{accion} {nombre}", ahora)
    if accion == "revertir":
        objetivo = None
        sid = plan.get("snapshot_id")
        if sid:
            try:
                objetivo = (_leer_snapshot(sid).get("datos") or {}).get("links")
            except Exception as error:   # noqa: BLE001
                return _error(base, "snapshot", f"no se puede leer el snapshot {sid}: {error}")
        if not isinstance(objetivo, dict) or not objetivo.get("actual"):
            objetivo = {"actual": links_previos["anterior"], "anterior": links_previos["actual"]}
        if not objetivo.get("actual"):
            return _error(base, "sin_anterior", "no hay un runtime anterior al que volver")
        try:
            col["restaurar_links"](nombre, objetivo)
            ok, detalle = col["humo_binario"](nombre, objetivo["actual"])
            if not ok:
                col["restaurar_links"](nombre, links_previos)
                return {**_error(base, "humo", detalle, "fallido"), "revertido": True, "snapshot": snap}
        except Exception as error:   # noqa: BLE001
            return _error(base, "rollback", f"{type(error).__name__}: {str(error)[:200]}", "fallido")
        return _envolver(base, {"version_contrato": VERSION_CONTRATO, "estado": "completado",
                                "de": links_previos["actual"], "a": objetivo["actual"],
                                "prueba": {"ok": ok, "detalle": detalle}}, snap)
    codigo, detalle = col["ejecutar_runtimes"](nombre, pedido=pedido)
    links_nuevos = col["links_runtime"](nombre)
    if codigo == motores_prueba.EX_TEMPFAIL:
        _olvidar_snapshot(snap)
        return {**_error(base, "aplazada", detalle, "aplazado"), "snapshot": {"se_creara": False}}
    if codigo != 0:
        fallo = _error(base, "runtimes-locales", detalle or f"runtimes-locales salió con {codigo}", "fallido")
        if links_nuevos == links_previos:
            _olvidar_snapshot(snap)
            return {**fallo, "snapshot": {"se_creara": False}}
        try:
            col["restaurar_links"](nombre, links_previos)
        except Exception:   # noqa: BLE001
            pass
        return {**fallo, "revertido": True, "snapshot": snap}
    if links_nuevos["actual"] == links_previos["actual"]:
        _olvidar_snapshot(snap)
        return _envolver(base, {"version_contrato": VERSION_CONTRATO, "estado": "al_dia",
                                "de": links_previos["actual"], "a": links_previos["actual"]}, {"se_creara": False})
    ok, humo = col["humo_binario"](nombre, links_nuevos["actual"])
    if not ok:
        col["restaurar_links"](nombre, links_previos)
        return {**_error(base, "humo", f"el binario nuevo no arranca ({humo}); se restauraron los enlaces",
                        "fallido"), "revertido": True, "snapshot": snap}
    return _envolver(base, {"version_contrato": VERSION_CONTRATO, "estado": "completado",
                            "de": links_previos["actual"], "a": links_nuevos["actual"],
                            "prueba": {"ok": True, "detalle": humo}}, snap)


def revertir(datos, *, colaboradores=None, ahora: float | None = None) -> dict:
    """Alias explícito de `aplicar` con `accion: "revertir"` (mismo contrato de preparación y huella)."""
    return aplicar({**(datos if isinstance(datos, dict) else {}), "accion": "revertir"},
                   colaboradores=colaboradores, ahora=ahora)


# ── snapshots ───────────────────────────────────────────────────────────────────────────────────────────────
SNAPSHOT_ID = re.compile(r"\d{8}T\d{6}Z-[0-9a-f]{8}\Z")


def _nuevo_snapshot(categoria: str, ident: str, datos: dict, motivo: str, ahora: float) -> dict:
    payload = {"version_contrato": VERSION_CONTRATO, "categoria": categoria, "elemento": _clave(categoria, ident),
               "creado": _iso(ahora), "motivo": " ".join(str(motivo).split())[:200], "datos": datos}
    huella = _huella(payload)
    sid = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(ahora)) + "-" + huella[:8]
    carpeta = _dir_snapshots()
    os.makedirs(carpeta, exist_ok=True)
    sello = sid.rsplit("-", 1)[0]
    prefijo = huella[:6]
    for intento in range(256):
        sid = f"{sello}-{prefijo}{intento:02x}"
        archivo = sid + ".json"
        if not os.path.exists(os.path.join(carpeta, archivo)):
            break
    util.guardar_json(os.path.join(carpeta, archivo), {**payload, "id": sid, "huella": huella})
    reg = _leer()
    reg["snapshots"][sid] = {"elemento": payload["elemento"], "categoria": categoria, "creado": payload["creado"],
                             "huella": huella, "archivo": archivo, "motivo": payload["motivo"]}
    _guardar(reg)
    return {"id": sid, "creado": payload["creado"], "huella": huella, "archivo": archivo}


def _leer_snapshot(snapshot_id: str) -> dict:
    if not isinstance(snapshot_id, str) or not SNAPSHOT_ID.fullmatch(snapshot_id):
        raise ValueError("identificador de snapshot no válido")
    ruta = os.path.join(_dir_snapshots(), snapshot_id + ".json")
    with open(ruta, encoding="utf-8") as f:
        payload = json.load(f)
    if not isinstance(payload, dict) or payload.get("huella") != _huella(
            {k: v for k, v in payload.items() if k not in ("id", "huella")}):
        raise ValueError("el snapshot no cuadra con su huella")
    return payload


def _snapshot_de(categoria: str, ident: str, col: dict, motivo: str, ahora: float) -> dict:
    if categoria == "motor":
        actual, anterior = _enlaces_motor(ident)
        datos = {"version": _version_instalada_motor(ident), "actual": actual, "anterior": anterior,
                 "versiones": _versiones_motor(ident)}
    elif categoria == "modelo":
        datos = {"instalada": _instalada_de("modelo", ident, col), "anterior": _anterior_modelo(ident),
                 "disponible": None}
    elif ident.startswith("mlx/"):
        e = _entorno_mlx(ident, col)
        if e is None:
            return {"se_creara": False}
        datos = {"clase": "mlx", "entorno": e.id, "raiz": e.raiz, "sp": e.sp, "mlx": e.mlx,
                 "dists": _dists_mlx(e.sp)}
    else:
        nombre = ident.split("/", 1)[1] if "/" in ident else ident
        datos = {"clase": "binario", **_links_runtime(nombre)}
    return _nuevo_snapshot(categoria, ident, datos, motivo, ahora)


def _snapshot_mlx(e, motivo: str, ahora: float) -> dict:
    return _nuevo_snapshot("runtime", _runtime_mlx_id(e),
                           {"clase": "mlx", "entorno": e.id, "raiz": e.raiz, "sp": e.sp, "mlx": e.mlx,
                            "dists": _dists_mlx(e.sp)}, motivo, ahora)


def _versiones_motor(ident: str) -> list[str]:
    from . import motores
    return list(motores._versiones_propias(ident))


def _dists_mlx(sp: str) -> dict:
    from pathlib import Path
    from . import mlx_entornos
    try:
        return {nombre: version for nombre, (version, _ruta) in mlx_entornos._dists(Path(sp)).items()}
    except Exception:   # noqa: BLE001 — el snapshot no puede tumbar la preparación
        return {}


def _podar_snapshots(reg: dict) -> None:
    entradas = reg.get("snapshots") or {}
    if not isinstance(entradas, dict) or len(entradas) <= MAX_SNAPSHOTS:
        return
    orden = sorted(entradas.items(), key=lambda kv: (kv[1].get("creado") or "", kv[0]), reverse=True)
    for sid, meta in orden[MAX_SNAPSHOTS:]:
        entradas.pop(sid, None)
        try:
            os.remove(os.path.join(_dir_snapshots(), str(meta.get("archivo") or (sid + ".json"))))
        except OSError:
            pass


def historial(datos=None, *, colaboradores=None) -> dict:
    """Snapshots de UN elemento, del más nuevo al más viejo (los nodos viven en `nodos.py`)."""
    elemento = (datos or {}).get("elemento") if isinstance(datos, dict) else None
    try:
        categoria, ident = _partir(elemento)
    except ValueError as e:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "elemento": str(elemento or ""),
                "snapshots": [], "error": {"codigo": "entrada", "mensaje": str(e)}}
    if categoria == "nodo":
        col = _colaboradores(colaboradores)
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "elemento": elemento,
                "snapshots": col["nodos"].historial(elemento=ident), "error": None}
    reg = _leer()
    salida = []
    for sid, meta in sorted((reg.get("snapshots") or {}).items(),
                            key=lambda kv: kv[1].get("creado") or "", reverse=True):
        if meta.get("elemento") != elemento:
            continue
        resumen = {"id": sid, "creado": meta.get("creado"), "motivo": meta.get("motivo"),
                   "huella": meta.get("huella")}
        try:
            payload = _leer_snapshot(sid)
            datos_snap = payload.get("datos") or {}
            resumen.update({"clase": datos_snap.get("clase"), "de": datos_snap.get("version")
                            or datos_snap.get("instalada") or datos_snap.get("mlx")
                            or (datos_snap.get("links") or {}).get("actual"),
                            "versiones": datos_snap.get("versiones"), "dists": len(datos_snap.get("dists") or {})})
        except (OSError, ValueError):
            resumen["ilegible"] = True
        salida.append(resumen)
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "elemento": elemento,
            "snapshots": salida, "error": None}


# ── automático (nunca pesos, ni lo fijado, ni lo desactivado) ─────────────────────────────────────────────
def _autorizada_en_pasada(reg: dict, elemento: str, categoria: str, *, en_seco: bool) -> tuple[bool, str | None]:
    """Con `en_seco` solo se mira: autorizar de verdad gasta una firma."""
    if en_seco and _la_autoriza_el_operador(elemento, categoria, _politica_de(reg, elemento, categoria)):
        return True, None
    if categoria == "motor" and not en_seco:
        from . import motores_reconciliar
        return motores_reconciliar.autorizado_para_instalar(_partir(elemento)[1])
    return _autorizada(reg, elemento, categoria)


def _pasada_mantenedores(categoria: str | None, col: dict, resumen: dict, ahora: float, solo: set | None = None) -> list[str]:
    """Los motores y las piezas con mantenedor propio, uno detrás de otro mientras el Mac siga libre. Con `solo`, esos y
    aunque se acaben de mirar: es el reintento de lo aplazado. Devuelve los que se quedaron sin atender."""
    from . import mantenedores, procedencia
    procedencia.reconocer_antiguas((*mantenedores.PIEZAS, "llamacpp", "mlx-serve"))
    politica_ = lambda elemento, cat: _politica_de(_leer(), elemento, cat)  # noqa: E731
    destinos = {"completado": "aplicados", "aplazado": "aplazados", "fallido": "fallidos",
                "pendiente": "pendientes", "omitido": "omitidos", "al_dia": "revisados"}
    turnos = [(f"motor:{i}", partial(mantenedores.atender_motor, i)) for i in mantenedores.MOTORES
              if categoria in (None, "motor")]
    turnos += [(f"runtime:bin/{n}", partial(mantenedores.atender_pieza, n, aplicar=partial(_aplicar_pieza, ahora=ahora)))
               for n in mantenedores.PIEZAS if categoria in (None, "runtime")]
    if solo is not None:
        turnos = [(e, partial(atender, insistir=True)) for e, atender in turnos if e in solo]
    for turno, (elemento, atender) in enumerate(turnos):
        propios = {**col, **{k: partial(_con_progreso, elemento, col[k]) for k in ("ejecutar_mantenedor", "ejecutar_runtimes")}}
        try:
            fila = atender(col=propios, politica=politica_, ahora=ahora)
        except mantenedores.SinSitio as motivo:
            resumen["aplazados"].append({"elemento": elemento, "motivo": str(motivo)})
            puesto = lambda e: (col["version_mantenida"](_partir(e)[1]) if e.startswith("motor:")  # noqa: E731
                                else col["links_runtime"](e.rpartition("/")[2])["actual"])
            return [e for e, _ in turnos[turno:] if puesto(e)]
        except Exception as error:   # noqa: BLE001 — uno roto no deja a los demás sin actualizar
            fila = {"estado": "fallido", "motivo": f"{type(error).__name__}: {str(error)[:200]}"}
        if fila is None:
            continue
        resumen[destinos[fila["estado"]]].append({"elemento": elemento, **fila})
        _anotar_mantenido(elemento, fila, ahora)
    return []


def _anotar_reintento(reg: dict, resumen: dict, sin_atender: list[str], ahora: float) -> None:
    """Lo que solo esperaba a que el Mac estuviera libre no espera a la pasada siguiente, que puede coincidir otra vez con un
    modelo en uso: se queda apuntado y `quizas_actualizar` lo vuelve a intentar pronto."""
    esperan = {f["elemento"] for f in resumen["aplazados"]} | set(sin_atender)
    esperan = sorted(e for e in esperan if e.startswith(("motor:", "runtime:bin/")))
    previo = reg.get("reintento") if isinstance(reg.get("reintento"), dict) else {}
    if esperan:
        veces = previo.get("veces", 0) + 1 if set(esperan) <= set(previo.get("elementos") or []) else 1
        reg["reintento"] = {"elementos": esperan, "veces": veces, "en": ahora}
    else:
        reg.pop("reintento", None)


def _con_progreso(elemento: str, ejecutar, *args, **opciones):
    """La ficha dice «actualizando» mientras corre su mantenedor, que puede compilar durante una hora."""
    _progreso(elemento, "actualizar", "ejecutando")
    try:
        return ejecutar(*args, **opciones)
    finally:
        _progreso(elemento, "actualizar", "terminado")


def _aplicar_pieza(nombre: str, col: dict, *, ahora: float) -> dict:
    elemento = f"runtime:bin/{nombre}"
    antes = col["links_runtime"](nombre)["actual"]
    hecho = _ejecutar_binario(_base("actualizar", "runtime", elemento), f"bin/{nombre}", nombre, "actualizar", {}, col, ahora)
    estado = hecho["estado"] if hecho["estado"] in ("completado", "al_dia", "aplazado") else "fallido"
    return {"estado": estado, "de": antes, "a": col["links_runtime"](nombre)["actual"],
            "motivo": (hecho.get("error") or {}).get("mensaje"), "snapshot": hecho.get("snapshot")}


def _anotar_mantenido(elemento: str, fila: dict, ahora: float) -> None:
    """Lo que enseña su ficha. Si su origen publica versiones, `_comprobar_externo` ya dejó más datos: solo se corrige
    cuando la versión cambia."""
    if fila["estado"] not in ("completado", "al_dia", "fallido", "aplazado"):
        return
    categoria, ident = _partir(elemento)
    instalada = _version_instalada_motor(ident) if categoria == "motor" else fila.get("a")
    reg = _leer()
    previo = reg["comprobado"].get(elemento)
    previo = previo if isinstance(previo, dict) else {}
    if fila["estado"] == "completado":
        nuevo = {**previo, "estado": "al_dia", "disponible": None, "detalle": None}
    elif previo.get("consultado"):
        return
    else:
        nuevo = {"estado": {"al_dia": "al_dia", "fallido": "error"}.get(fila["estado"], "sin_datos"), "disponible": None,
                 "detalle": None if fila["estado"] == "al_dia" else fila.get("motivo")}
    reg["comprobado"][elemento] = {**nuevo, "ts": ahora, "instalada": instalada}
    _guardar(reg)


def _motivo_sin_automatico(e: dict, col: dict) -> str | None:
    """Por qué el autopiloto no actualiza solo este elemento, o None. Los runtimes binario se juzgan por la
    entrada del registro de su mismo nombre."""
    categoria, ident = _partir(e["id"])
    if categoria == "runtime" and e.get("clase") == "binario":
        ident = ident.split("/", 1)[1] if "/" in ident else ""
    elif categoria != "motor":
        return None
    from . import procedencia
    return procedencia.motivo_de(ident) or col["motores"].motivo_sin_automatico(ident)


def automatico(*, ocioso: bool, aplicar_cambios: bool = True, colaboradores=None,
               ahora: float | None = None, categoria: str | None = None, reintento: bool = False) -> dict:
    """Pasada automática: comprueba y, si está autorizado, aplica con snapshot y prueba. Con `reintento`, solo lo que la
    anterior dejó aplazado y sin volver a preguntar qué se ha publicado. `revisados` son los que su
    mantenedor miró y siguen como estaban; `repetidos`, las versiones que ya fallaron y por las que no ha pasado nada nuevo."""
    from . import mantenedores, motores_prueba
    ahora = ahora or time.time()
    resumen = {"version_contrato": VERSION_CONTRATO, "aplicados": [], "pendientes": [], "fallidos": [],
               "aplazados": [], "omitidos": [], "revisados": [], "repetidos": [], "error": None}
    if not ocioso:
        return {**resumen, "estado": "aplazado",
                "motivo": "el equipo no está ocioso: no se aplica ninguna actualización"}
    # El sello de la ventana se escribe al empezar la pasada: un fallo persistente que mate al hijo a mitad deja
    # sellado el intento, y la siguiente ronda del vigilante espera los 24 h en vez de relanzar la pasada.
    reg = _leer()
    solo = set((reg.get("reintento") or {}).get("elementos") or []) if reintento else None
    reg["ultimo_automatico"] = {"fecha": _iso(ahora)}
    _guardar(reg)
    col = _colaboradores(colaboradores)
    for c in () if reintento else (categoria,) if categoria else ("motor", "runtime", "nodo"):
        try:
            comprobar({"categoria": c}, colaboradores=col, ahora=ahora)
        except Exception as e:   # noqa: BLE001
            resumen["fallidos"].append({"elemento": c, "motivo": f"{type(e).__name__}: {str(e)[:200]}"})
    reg = _leer()
    lista = elementos(categoria=categoria, colaboradores=col, ahora=ahora)["elementos"]
    for e in lista:
        if solo is not None and e["id"] not in solo:
            continue
        if e["categoria"] == "modelo":
            if e["estado"] in ("actualizacion", "reciente"):
                resumen["omitidos"].append({"elemento": e["id"],
                                            "motivo": "pesos: la descarga siempre pide confirmación"})
            continue
        if e["estado"] != "actualizacion":
            continue
        if e["categoria"] == "motor" and e.get("gestion") == "actualizador":
            if _partir(e["id"])[1] not in mantenedores.MOTORES:
                motivo = _motivo_sin_automatico(e, col) or "solo aviso: lo instala su propio actualizador"
                resumen["pendientes"].append({"elemento": e["id"], "motivo": motivo,
                                              "de": e.get("instalada"), "a": e.get("disponible")})
                continue
            if aplicar_cambios:
                continue   # lo atiende `_pasada_mantenedores`, tenga o no una versión publicada a la vista
        sin_auto = _motivo_sin_automatico(e, col)
        if sin_auto:
            resumen["omitidos"].append({"elemento": e["id"], "motivo": f"solo acción manual explícita: {sin_auto}"})
            continue
        autorizada, motivo = _autorizada_en_pasada(reg, e["id"], e["categoria"], en_seco=not aplicar_cambios)
        if not autorizada:
            resumen["pendientes"].append({"elemento": e["id"], "motivo": motivo,
                                          "de": e.get("instalada"), "a": e.get("disponible")})
            continue
        if not aplicar_cambios:
            resumen["aplazados"].append({"elemento": e["id"], "motivo": "pasada en seco",
                                         "de": e.get("instalada"), "a": e.get("disponible")})
            continue
        resultado = _aplicar_auto(e, reg, col, ahora)
        destino = {"completado": "aplicados", "al_dia": "aplazados", "aplazado": "aplazados",
                   "repetido": "repetidos"}.get(resultado.get("estado"), "fallidos")
        resumen[destino].append({"elemento": e["id"], **resultado})
        reg = _leer()
    if aplicar_cambios:
        sin_atender = _pasada_mantenedores(categoria, col, resumen, ahora, solo)
        if categoria is None and not reintento and col["hay_sitio"]()[0]:
            codigo, detalle = col["ejecutar_mantenedor"](mantenedores.REGISTRADOR)
            if codigo:
                lista = "aplazados" if codigo == motores_prueba.EX_TEMPFAIL else "fallidos"
                resumen[lista].append({"elemento": "motor", "motivo": detalle})
        reg = _leer()
        _anotar_reintento(reg, resumen, sin_atender, ahora)
    reg["ultimo_automatico"] = {**{k: len(v) for k, v in resumen.items() if isinstance(v, list)},
                                "fecha": _iso(ahora)}
    _guardar(reg)
    return {**resumen, "estado": "ok", "ocioso": True, "fecha": _iso(ahora)}


def _lanzar_pasada(lanzar, fd, extra):
    """Lanza la pasada automática de elementos en un proceso aparte; el cerrojo (fd) viaja al hijo."""
    import subprocess

    from .novedades import entorno_minimo  # sin credenciales heredadas en un proceso que sale a la red
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    lanzar(  # orden aislada del cwd (-P): el directorio de trabajo no entra en sys.path
        rutas.orden_python("gestor_modelos.actualizaciones_elemento", "automatico", "--aplicar", *extra),
        start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, cwd=rutas.cwd_seguro(), pass_fds=(fd,),
        env=entorno_minimo(PYTHONPATH=raiz),
    )


def _momento_arranque() -> float:
    """Momento del arranque del equipo (epoch), leído de sysctl kern.boottime con argv fijo y sin shell.
    CLOCK_MONOTONIC no cuenta el reposo en macOS, así que el «arranque» se desplazaría con cada reposo."""
    import subprocess
    try:
        r = subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True, text=True, timeout=5)
        if m := re.search(r"\bsec\s*=\s*(\d+)", r.stdout or ""):
            return float(m.group(1))
    except (OSError, subprocess.SubprocessError):
        pass
    return time.time() - time.clock_gettime(time.CLOCK_MONOTONIC)


def _toca_reintento(reg: dict, ahora: float) -> bool:
    datos = reg.get("reintento")
    if not isinstance(datos, dict) or not datos.get("elementos"):
        return False
    veces = datos.get("veces") if isinstance(datos.get("veces"), int) else 1
    return not util.reciente(datos.get("en"), min(REINTENTO_S * 2 ** min(max(veces, 1) - 1, 4), REINTENTO_MAX_S), ahora)


def quizas_actualizar(ocioso: bool, *, ahora: float | None = None, lanzar=None) -> bool:
    """Para los extras del vigilante: una sola pasada programada con su cerrojo. La de elementos corre como mucho cada 24 h y revisa motores, runtimes y nodos;
    la de motores sola corre tras cada arranque y cada 6 h, solo con `pasada_motores` fijado y vencido. Lo que quedó aplazado se reintenta antes. Todas van
    en un proceso aparte y con el mismo cerrojo; solo aplican lo que la política autorizada por elemento permite. Devuelve True si lanzó la pasada."""
    import fcntl
    import subprocess

    if not ocioso:
        return False
    ahora = ahora or time.time()
    # En una ejecución aislada no se suelta un proceso: entorno_minimo perdería el aislamiento.
    if rutas.aislado() and lanzar is None:
        return False
    fd = os.open(CERROJO_ELEMENTOS, os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        return False
    try:
        reg = _leer()
        if not util.reciente(reg.get("pasada_completa"), VIGENCIA_S, ahora):
            # Pasada de elementos (24 h): cubre motores, runtimes y nodos; fija pasada_motores y pasada_completa.
            # con el cerrojo ya tomado, el registro se guarda antes de lanzar; el hijo hereda el fd y su
            # sello (ultimo_automatico) no se pisa porque el guardado del padre ya ocurrió.
            previo = dict(reg)
            reg["pasada_motores"] = reg["pasada_completa"] = ahora
            _guardar(reg)
            try:
                _lanzar_pasada(lanzar or subprocess.Popen, fd, ())
            except BaseException:
                _guardar(previo)  # un lanzamiento fallido no consume la ventana
                raise
            return True
        arranque = _momento_arranque()  # el arranque real, desde kern.boottime
        lanzada = float(reg.get("pasada_motores") or 0)
        if lanzada > 0 and (lanzada < arranque or not util.reciente(lanzada, CADA_S, ahora)):
            # Pasada de motores sola: tras cada arranque y cada 6 h, con pasada_motores ya fijado.
            # guardado antes de lanzar, con el cerrojo tomado.
            previo = dict(reg)
            reg["pasada_motores"] = ahora
            _guardar(reg)
            try:
                _lanzar_pasada(lanzar or subprocess.Popen, fd, ("--categoria", "motor"))
            except BaseException:
                _guardar(previo)  # un lanzamiento fallido no consume la ventana
                raise
            return True
        if _toca_reintento(reg, ahora):
            previo = dict(reg)
            reg["reintento"] = {**reg["reintento"], "en": ahora}
            _guardar(reg)
            try:
                _lanzar_pasada(lanzar or subprocess.Popen, fd, ("--reintento",))
            except BaseException:
                _guardar(previo)
                raise
            return True
        return False
    finally:
        os.close(fd)


def _aplicar_auto(e: dict, reg: dict, col: dict, ahora: float) -> dict:
    categoria, ident = _partir(e["id"])
    pol = _politica_de(reg, e["id"], categoria)
    try:
        if categoria == "motor":
            from . import cliente_github, generar, mantenedores, motores, motores_prueba
            sin_auto = col["motores"].motivo_sin_automatico(ident)
            if sin_auto:
                return {"estado": "fallido", "motivo": f"solo acción manual explícita: {sin_auto}"}
            c = reg["comprobado"].get(e["id"]) or {}
            # Elegir Beta en la ficha solo vale para lo que pide el usuario: la pasada automática vuelve a
            # preguntar por la estable en vez de aplicar lo comprobado con ese canal.
            info = col["fuente_motor"](ident, "estable") if pol["canal"] == "beta" else c.get("info")
            if not isinstance(info, dict) or not info.get("version"):
                return {"estado": "fallido", "motivo": "sin metadatos de la release comprobada"}
            nueva, instalada = str(info["version"]), e.get("instalada")
            if not motores.etiqueta_estable(nueva):
                return {"estado": "fallido",
                        "motivo": f"{nueva} no es una versión estable: solo se instala desde la ficha"}
            if instalada and (nueva == instalada or motores.retrocede_de_previa(instalada, nueva)):
                return {"estado": "al_dia", "motivo": "no hay una versión estable posterior a la instalada"}
            if motores_prueba.fallo_reciente(ident, nueva):
                fallo = motores_prueba.fallo_de(ident, nueva) or {}
                return {"estado": "repetido", "motivo": _por_que_no_se_puso(e.get("nombre") or ident, nueva, instalada, fallo)}
            if generar.motor_ocupado(ident):  # nunca se promueve un motor a mitad de una generación
                return {"estado": "aplazado", "motivo": "hay una generación en curso"}
            cabe, motivo = mantenedores.cabe(motores.carpeta(ident), info.get("tam"))
            if not cabe:
                return {"estado": "aplazado", "motivo": motivo}
            snap = _snapshot_de("motor", ident, col, f"automático {ident}", ahora)
            _progreso(e["id"], "actualizar", "ejecutando")
            try:
                res = col["instalar_motor"](ident, info, col["probar_motor"](ident))
            except motores.Aplazada as error:
                return {"estado": "aplazado", "motivo": str(error)[:200], "snapshot": snap}
            except Exception as error:   # noqa: BLE001 — también lo que nadie esperaba: sin apuntarlo se repetiría en cada pasada
                causa = error.__cause__ or error
                # Sin conexión o sin disco no se sabe nada de la versión: la próxima pasada la vuelve a pedir.
                ajeno = cliente_github.es_pasajero(causa) or isinstance(causa, OSError)
                nuevo = ajeno or motores_prueba.anotar_fallo(ident, nueva, error)
                return {"estado": "fallido" if nuevo else "repetido", "snapshot": snap,
                        "motivo": str(error)[:200] if isinstance(error, motores.SinMotor) else f"{type(error).__name__}: {str(error)[:200]}"}
            finally:
                _progreso(e["id"], "actualizar", "terminado")
            return {"estado": "completado", "de": c.get("instalada"), "a": res.get("version"),
                    "detalle": res.get("detalle"), "snapshot": snap}
        if categoria == "nodo":
            c = reg["comprobado"].get(e["id"]) or {}
            snap = col["nodos"].snapshot(motivo=f"automático {ident}")
            res = col["nodos"].actualizar(ident, canal=pol["canal"], destino=c.get("commit"))
            estado = "completado" if res.get("estado") in ("completado", "parcial") else (
                "aplazado" if res.get("estado") in ("al_dia", "sin_datos") else "fallido")
            return {"estado": estado, "resultado": res.get("estado"), "snapshot": snap,
                    "motivo": (res.get("error") or {}).get("mensaje")}
        if ident.startswith("mlx/"):
            entorno = _entorno_mlx(ident, col)
            if entorno is None:
                return {"estado": "fallido", "motivo": "el entorno ya no está"}
            snap = _snapshot_mlx(entorno, f"automático {ident}", ahora)
            res = col["actualizar_mlx"](entorno, ahora, col["pypi_mlx"])
            estado = {"actualizada": "completado", "al_dia": "al_dia", "aplazada": "aplazado"}.get(
                res.get("estado"), "fallido")
            return {"estado": estado, "resultado": res.get("estado"), "snapshot": snap,
                    "motivo": res.get("detalle")}
        nombre = ident.split("/", 1)[1] if "/" in ident else ""
        base = _base("actualizar", "runtime", e["id"])
        ejecutado = _ejecutar_binario(base, ident, nombre, "actualizar", {}, col, ahora)
        estado = "completado" if ejecutado.get("estado") == "completado" else (
            "aplazado" if ejecutado.get("estado") == "al_dia" else "fallido")
        return {"estado": estado, "resultado": ejecutado.get("estado"),
                "snapshot": ejecutado.get("snapshot"), "motivo": (ejecutado.get("error") or {}).get("mensaje")}
    except Exception as error:   # noqa: BLE001
        return {"estado": "fallido", "motivo": f"{type(error).__name__}: {str(error)[:200]}"}


# ── helpers de runtime ─────────────────────────────────────────────────────────────────────────────────────
def _nombres_runtimes() -> list[str]:
    base = rutas.RUNTIMES_LOCALES
    try:
        nombres = []
        for nombre in os.listdir(base):
            if nombre.startswith("."):
                continue
            carpeta = os.path.join(base, nombre)
            if os.path.isdir(carpeta) and os.path.islink(os.path.join(carpeta, "actual")):
                nombres.append(nombre)
        return sorted(nombres)
    except OSError:
        return []


def _links_runtime(nombre: str) -> dict:
    base = os.path.join(rutas.RUNTIMES_LOCALES, nombre)
    leer = lambda n: os.readlink(os.path.join(base, n)) if os.path.islink(os.path.join(base, n)) else None  # noqa: E731
    try:
        versiones = sorted(n for n in os.listdir(base)
                           if not n.startswith(".") and os.path.isdir(os.path.join(base, n)))
    except OSError:
        versiones = []
    return {"base": base, "actual": leer("actual"), "anterior": leer("anterior"), "versiones": versiones}


def _restaurar_links(nombre: str, links: dict) -> None:
    base = os.path.join(rutas.RUNTIMES_LOCALES, nombre)
    puestos = _links_runtime(nombre)
    puestos = {puestos["actual"], puestos["anterior"]}   # lo que ya estaba enlazado puede ser de la persona, en otra carpeta
    for enlace in ("actual", "anterior"):
        objetivo = links.get(enlace)
        if not objetivo:
            continue
        if objetivo not in puestos and (not isinstance(objetivo, str) or "/" in objetivo or "\\" in objetivo
                                        or ".." in objetivo or objetivo.startswith(".")):
            raise RuntimeError(f"destino de enlace no válido: {objetivo!r}")
        temporal = os.path.join(base, f".{enlace}.{os.getpid()}.tmp")
        if os.path.lexists(temporal):
            os.remove(temporal)
        os.symlink(objetivo, temporal)
        os.replace(temporal, os.path.join(base, enlace))


def _ejecutar_runtimes_locales(nombre: str, *, pedido: bool = False) -> tuple[int, str]:
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,40}", nombre):
        return 2, "nombre de runtime no válido"
    script = rutas.orden_propia("runtimes-locales")
    if not os.path.isfile(script):
        return 2, idioma.texto("brida_falta_orden", orden="runtimes-locales")
    try:
        import subprocess

        from . import motores_desinstalados
        r = subprocess.run([script, "--solo", nombre, "--forzar"], capture_output=True, text=True, timeout=1800,
                           env={**os.environ, "PATH": rutas.PATH_COMPLETO,
                                **({motores_desinstalados.VARIABLE_PEDIDO: nombre} if pedido else {})})
    except Exception as error:   # noqa: BLE001
        return 2, f"runtimes-locales no arrancó: {type(error).__name__}"
    salida = " ".join(((r.stderr or "") + " " + (r.stdout or "")).split())[-MAX_DETALLE:]
    return r.returncode, salida


def _humo_binario(nombre: str, version: str | None) -> tuple[bool, str]:
    """Arranque del binario activo; si no se reconoce el ejecutable, lo da por verificado runtimes-locales."""
    base = os.path.join(rutas.RUNTIMES_LOCALES, nombre, "actual")
    candidatos = [os.path.join(base, "bin", nombre), os.path.join(base, nombre),
                  os.path.join(base, "bin", "node"), os.path.join(base, "bin", "bun")]
    candidato = next((c for c in candidatos if os.path.isfile(c) and rutas.permiso_ruta(c, os.X_OK, archivo=True) == rutas.SI), None)
    if candidato is None:
        return True, "runtimes-locales ya verificó el arranque (sin ejecutable reconocible aquí)"
    import subprocess
    for arg in ("--version", "version"):
        try:
            r = subprocess.run([candidato, arg], capture_output=True, text=True, timeout=60,
                               env={**os.environ, "PATH": rutas.PATH_COMPLETO})
        except (OSError, subprocess.TimeoutExpired) as error:
            return False, f"{type(error).__name__} al ejecutar {os.path.basename(candidato)}"
        if r.returncode == 0:
            salida = " ".join((r.stdout or r.stderr or "").split())[:160]
            return True, salida or "responde"
    return False, f"{os.path.basename(candidato)} no responde a --version"


def _actualizar_mlx(e, ahora: float, pypi_fn) -> dict:
    from . import mlx_entornos
    return mlx_entornos.actualizar_entorno(e, ahora=ahora, log=lambda *_: None, en_seco=False,
                                           pypi_fn=pypi_fn, estado_dir=mlx_entornos.ESTADO,
                                           puede_aplicar=True)


def _volver_mlx(e, version: str | None) -> dict:
    from pathlib import Path
    from . import mlx_entornos
    objetivo = version or _mlx_anterior(e.sp)
    mlx_entornos.volver(Path(e.sp), verificar=lambda: _verificar_mlx(e.python, objetivo))
    return {"version_contrato": VERSION_CONTRATO, "estado": "completado", "version": objetivo}


def _mlx_anterior(sp: str) -> str | None:
    try:
        copias = sorted(n for n in os.listdir(sp) if n.startswith(".mlx-anterior-"))
    except OSError:
        return None
    return copias[-1][len(".mlx-anterior-"):] if copias else None


def _verificar_mlx(python: str, version: str | None) -> bool:
    if not version:
        return False
    import subprocess
    try:
        r = subprocess.run([python, "-P", "-c", "import mlx; print(mlx.__version__)"], capture_output=True, text=True,
                           timeout=180, env={**os.environ, "PATH": rutas.PATH_COMPLETO}, cwd=rutas.cwd_seguro())
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0 and (r.stdout or "").strip() == version


# ── CLI (la app lo llamará por el runner; hoy sirve para probar el contrato) ───────────────────────────────
def _main(argv: list[str]) -> int:
    import argparse
    import sys
    a = argparse.ArgumentParser(description="Actualizaciones por elemento")
    a.add_argument("verbo", choices=("elementos", "comprobar", "preparar", "aplicar", "revertir", "historial",
                                     "canal", "automatico", "politica", "progreso", "cancelar"))
    a.add_argument("--json-stdin", action="store_true", help="lee el objeto de entrada de stdin")
    a.add_argument("--categoria", choices=CATEGORIAS)
    a.add_argument("--seco", action="store_true", help="automatico: comprueba y no aplica")
    a.add_argument("--aplicar", action="store_true",
                   help="automatico: aplica lo autorizado por elemento (lo lanza el vigilante)")
    a.add_argument("--reintento", action="store_true", help="automatico: solo lo que la pasada anterior dejó aplazado")
    arg = a.parse_args(argv)
    datos = {}
    if arg.json_stdin:
        try:
            datos = json.load(sys.stdin)
        except ValueError as error:
            print(json.dumps({"version_contrato": VERSION_CONTRATO, "estado": "error",
                              "error": {"codigo": "entrada", "mensaje": f"JSON no válido: {error}"}}))
            return 2
    if arg.verbo == "elementos":
        salida = elementos(categoria=arg.categoria)
    elif arg.verbo == "comprobar":
        salida = comprobar({"categoria": arg.categoria} if arg.categoria else {})
    elif arg.verbo == "preparar":
        salida = preparar(datos)
    elif arg.verbo == "aplicar":
        salida = aplicar(datos)
    elif arg.verbo == "revertir":
        salida = revertir(datos)
    elif arg.verbo == "historial":
        salida = historial(datos)
    elif arg.verbo == "canal":
        salida = canal(datos)
    elif arg.verbo == "politica":
        salida = politica(datos)
    elif arg.verbo == "progreso":
        salida = progreso(datos)
    elif arg.verbo == "cancelar":
        salida = cancelar(datos)
    else:
        salida = automatico(ocioso=bool(datos.get("ocioso", True)), categoria=arg.categoria, reintento=arg.reintento,
                            aplicar_cambios=(bool(datos.get("aplicar", False)) or arg.aplicar) and not arg.seco)
    print(json.dumps(salida, indent=2, ensure_ascii=False))
    return 0 if salida.get("estado") not in ("error", "fallido") else 1


if __name__ == "__main__":
    raise SystemExit(_main(__import__("sys").argv[1:]))
