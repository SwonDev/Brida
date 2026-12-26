"""Reconciliación de motores: qué debe tener Brida y en qué estado está cada uno.

Solo lectura, sin red y sin ejecutar nada: compara los motores **deseados** (la memoria del
estado `motores-instalados.json`, el catálogo de modelos y la política de actualizaciones) con
lo que hay en disco bajo la raíz `runtimes`. Cada ruta se sondea antes de tocarla con la sonda
tri-estado de C0 (`almacenamiento_config.estado_ruta`): un montaje que no responde sale
`colgado` sin entrar en él. No instala, no escribe y no lanza procesos — eso es de `preparar` y
`aplicar`, que rellena `disponible` y ejecuta con el instalador real.

Contrato (aditivo, `version_contrato: 2`; la app tolera campos desconocidos):

    {"version_contrato": 2, "estado": "ok", "error": null, "consultado": "…",
     "motores": [{"id", "deseado", "estado", "instalada", "disponible", "reparable",
                  "accion", "motivo", "raiz", "confianza", "verificable"}],
     "resumen": {"deseados", "presentes", "ausentes", "colgados"}}

Estados de fila: `presente` (existe «actual» y el binario es ejecutable), `incompleto` (hay
«actual» o restos, pero falta el binario o el `principal`), `ausente`, `bloqueado` (bloqueo del
registro o sin receta verificable), `externo` (mantenedor propio) y `colgado` (la sonda no
responde). `resumen` cuenta solo los motores deseados.
"""
from __future__ import annotations

import fcntl
import hashlib
import json
import os
import time

from . import actualizador_verificable as av, cantidades, idioma, motores, motores_desinstalados, rutas, util
from .almacenamiento_config import EXISTE, FALTA, INACCESIBLE, estado_ruta

VERSION_CONTRATO = 2   # la fila `verificable` del actualizador verificable es parte del contrato

MOTIVO_COLGADO = "el almacenamiento donde vive el motor no responde; no se puede comprobar"
MOTIVO_SIN_VERSION = "hay restos de una instalación sin versión activa"
MOTIVO_ENLACE_FANTASMA = "la versión activa apunta a una carpeta que no existe"
MOTIVO_FALTA_BINARIO = "falta el ejecutable de la versión activa"
MOTIVO_FALTA_PRINCIPAL = "falta el archivo principal de la versión activa"

ACCIONES = ("ninguna", "instalar", "reparar")
# Enumeraciones cerradas del contrato, única fuente de verdad: la respuesta (`estado`) y la fila.
# `motores_autoinstalar` las deriva de aquí (no las copia a mano) para validar la respuesta del reconciliador.
ESTADOS_RESPUESTA = ("ok", "error")
ESTADOS_FILA = ("presente", "incompleto", "ausente", "bloqueado", "externo", "colgado")


class EstadoIlegible(RuntimeError):
    """Un archivo del estado no se puede leer (corrupto o con forma inválida): la reconciliación falla cerrada."""


def deseados(*, registro=None, instalados=None, catalogo=None, politica=None) -> dict[str, dict]:
    """{ident: {"razones": […]}}: los motores que Brida debe tener.

    Deseado = motor del registro con `gestion == "registro"` y al menos una de estas tres cosas:

    (a) una entrada en `motores-instalados.json` — la memoria de lo que Brida ha tenido;
    (b) algún modelo del catálogo, instalado o deseado, que lo declare en `motor` o `motores`;
    (c) `requerido: true` en la política de `actualizaciones_elemento` o en `motores.json`.

    El que la persona desinstaló no se desea aunque cumpla alguna: solo vuelve si lo instala ella.

    Sin argumentos lee las fuentes reales; con alguna inyectada solo aplica la regla a ella
    (pruebas y migración). No hace red, no sondea raíces de motores y no ejecuta nada.
    """
    reg = registro if registro is not None else motores.registro()
    inst = instalados if instalados is not None else _leer_instalados(estado_ruta)
    cat = catalogo if catalogo is not None else _leer_catalogo(estado_ruta)
    pol = politica if politica is not None else _leer_politica(estado_ruta)
    res: dict[str, dict] = {}
    for ident, m in sorted(reg.items()):
        if not isinstance(m, dict) or m.get("gestion") != "registro" or m.get("desinstalado"):
            continue
        razones = []
        if isinstance(inst.get(ident), dict):
            razones.append("estado")
        if _usado_por(ident, cat):
            razones.append("catalogo")
        if _requerido(ident, m, pol):
            razones.append("politica")
        if razones:
            res[ident] = {"razones": razones}
    return res


def estado(*, registro=None, instalados=None, catalogo=None, politica=None,
           sonda=None, ahora=None, verificables=None) -> dict:
    """El contrato de reconciliación: deseados y estado de cada motor, sin red y sin escribir.

    `sonda` comprueba cada ruta antes de tocarla (la real o un doble que devuelva
    `EXISTE`/`FALTA`/`INACCESIBLE`, en tupla o desnuda); `INACCESIBLE` marca la fila `colgado`
    y no entra en el montaje. `ahora` fija la marca `consultado` (pruebas deterministas). Con
    `registro` inyectado, la regla de deseados, bloqueo y gestión se aplica a él; las raíces
    se resuelven siempre con `motores.carpeta`, la fuente única.
    """
    base = {"version_contrato": VERSION_CONTRATO, "consultado": _iso(ahora if ahora is not None else time.time())}
    if rutas.RAICES_ERROR:
        return _error(base, f"las raíces configuradas no son válidas: {rutas.RAICES_ERROR}")
    sondear = sonda or estado_ruta
    reg = registro if registro is not None else motores.registro()
    try:
        if instalados is None:
            instalados = _leer_instalados(sondear)
        if catalogo is None:
            catalogo = _leer_catalogo(sondear)
        if politica is None:
            politica = _leer_politica(sondear)
    except EstadoIlegible as exc:
        return _error(base, str(exc))
    des = deseados(registro=reg, instalados=instalados, catalogo=catalogo, politica=politica)
    filas = []
    resumen = {"deseados": len(des), "presentes": 0, "ausentes": 0, "colgados": 0}
    for ident in sorted(reg):
        m = reg.get(ident)
        if not isinstance(m, dict):
            continue
        fila = _fila(ident, m, reg, des, sondear, verificables)
        fila.setdefault("verificable", None)
        filas.append(fila)
        if fila["deseado"]:
            if fila["estado"] == "presente":
                resumen["presentes"] += 1
            elif fila["estado"] == "ausente":
                resumen["ausentes"] += 1
            elif fila["estado"] == "colgado":
                resumen["colgados"] += 1
    return {**base, "estado": "ok", "error": None, "motores": filas, "resumen": resumen}


# ── filas ─────────────────────────────────────────────────────────────────────────────────────
def _fila(ident: str, m: dict, reg: dict, des: dict, sondear, verificables=None) -> dict:
    deseado = ident in des
    try:
        raiz = _raiz(ident, m)
    except motores.SinMotor as exc:
        return {"id": ident, "deseado": deseado, "estado": "bloqueado", "instalada": None,
                "disponible": None, "reparable": False, "accion": "ninguna",
                "motivo": str(exc), "raiz": None, "confianza": "local"}
    if _norm(sondear(raiz)) == INACCESIBLE:
        return {"id": ident, "deseado": deseado, "estado": "colgado", "instalada": None,
                "disponible": None, "reparable": False, "accion": "ninguna",
                "motivo": MOTIVO_COLGADO, "raiz": raiz, "confianza": "colgado"}
    if m.get("gestion") in ("actualizador", "servicio"):
        fila = {"id": ident, "deseado": deseado, "estado": "externo",
                "instalada": motores.version_instalada(ident), "disponible": None,
                "reparable": False, "accion": "ninguna",
                "motivo": motores.motivo_no_instalable(ident, reg), "raiz": raiz, "confianza": "local"}
        if m.get("gestion") == "actualizador":
            try:
                fila["verificable"] = av.estado(ident, registro=reg, **(verificables or {}))
            except motores.VetosIlegibles as exc:
                fila["verificable"] = {**av.BASE, "motor": ident, "estado": "vetos_ilegibles",
                                       "error": {"codigo": exc.codigo, "mensaje": str(exc)[:400]},
                                       "motivo": f"el fichero de vetos no es legible: {exc}"}
            except Exception as exc:   # noqa: BLE001 — el reconciliador nunca cae por un actualizador
                fila["verificable"] = {**av.BASE, "motor": ident, "estado": "error",
                                       "error": {"codigo": "estado", "mensaje": str(exc)[:400]},
                                       "motivo": f"no se pudo comprobar el estado del actualizador: {exc}"}
        return fila
    motivo_no_instalable = motores.motivo_no_instalable(ident, reg)
    if m.get("bloqueo") or motivo_no_instalable:
        return {"id": ident, "deseado": deseado, "estado": "bloqueado", "instalada": None,
                "disponible": None, "reparable": False, "accion": "ninguna",
                "motivo": motivo_no_instalable or "el registro lo marca como bloqueado",
                "raiz": raiz, "confianza": "local"}
    estado_p, version, motivo = _presencia(m, raiz, sondear)
    if estado_p == "presente":
        accion, reparable = "ninguna", False
    elif estado_p == "colgado":
        accion, reparable, motivo = "ninguna", False, motivo or MOTIVO_COLGADO
    else:
        puede = deseado and motores.instalable(ident, reg)
        accion = ("instalar" if estado_p == "ausente" else "reparar") if puede else "ninguna"
        reparable = accion != "ninguna"
    return {"id": ident, "deseado": deseado, "estado": estado_p,
            "instalada": version if estado_p == "presente" else None,
            "disponible": None, "reparable": reparable, "accion": accion,
            "motivo": None if estado_p == "presente" else motivo,
            "raiz": raiz, "confianza": "colgado" if estado_p == "colgado" else "local"}


def _raiz(ident: str, m: dict) -> str:
    """La carpeta base del motor: la `raiz` que declara el registro (mantenedores propios) o
    `motores.carpeta(ident)`, la única fuente de raíces."""
    if m.get("gestion") in ("actualizador", "servicio") and m.get("raiz"):
        return motores.ruta_registro(m["raiz"])
    return motores.carpeta(ident)


def _presencia(m: dict, raiz: str, sondear) -> tuple[str, str | None, str | None]:
    """(estado, versión, motivo) del árbol activo de un motor de gestión «registro».

    El árbol del registro manda; si no tiene «actual», cuenta el del árbol legado que derive de
    `binario_legado` (oMLX vive en `~/AI/runtimes/omlx` con `actual → 0.8.6rc1`). `presente`
    exige «actual» con binario ejecutable y, si se declara, su `principal`; un enlace fantasma o
    restos sin versión activa son `incompleto`; sin nada, `ausente`. Un tramo que no responde
    sale `colgado` sin entrar en el montaje.
    """
    candidatos = [(os.path.join(raiz, "actual"), None)]
    legado = motores.actual_legado(m)
    if legado:
        candidatos.append((legado, motores.ruta_registro(m["binario_legado"])))
    for enlace, binario_legado in candidatos:
        res = _norm(sondear(enlace))
        if res == INACCESIBLE:
            return "colgado", None, MOTIVO_COLGADO
        if res == FALTA:
            if os.path.lexists(enlace):   # el enlace existe; su destino no
                return "incompleto", None, MOTIVO_ENLACE_FANTASMA
            continue
        if not os.path.islink(enlace):
            continue                      # «actual» no es un enlace: no hay versión que leer
        version = os.readlink(enlace)
        # En el árbol legado manda el binario que declara `binario_legado`; el `principal`
        # (rutas del árbol del registro) solo se exige al del registro.
        binario = binario_legado or os.path.join(enlace, m.get("binario") or "")
        if _norm(sondear(binario)) == INACCESIBLE:
            return "colgado", None, MOTIVO_COLGADO
        if os.path.isfile(binario) and rutas.permiso_ruta(binario, os.X_OK, archivo=True) == rutas.SI:
            principal = m.get("principal") if binario_legado is None else None
            if principal:
                ruta_principal = os.path.join(enlace, principal)
                if _norm(sondear(ruta_principal)) == INACCESIBLE:
                    return "colgado", None, MOTIVO_COLGADO
                if not os.path.isfile(ruta_principal):
                    return "incompleto", None, MOTIVO_FALTA_PRINCIPAL
            return "presente", version, None
        return "incompleto", None, MOTIVO_FALTA_BINARIO
    if _norm(sondear(raiz)) == EXISTE:
        try:
            entradas = [e for e in os.listdir(raiz) if not e.startswith(".")]
        except OSError:
            entradas = []
        if entradas:
            return "incompleto", None, MOTIVO_SIN_VERSION
    return "ausente", None, None


# ── fuentes (lectura con sonda; el estado de instalados es estricto) ──────────────────────────
def _leer_instalados(sondear) -> dict:
    """`motores-instalados.json`, la memoria de los deseados. Corrupto → `EstadoIlegible`."""
    ruta = motores.INSTALADOS
    if _norm(sondear(ruta)) == INACCESIBLE:
        return {}                         # el estado no responde: se omite la fuente
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as exc:
        raise EstadoIlegible(f"no se puede leer el estado de motores instalados ({ruta}): {exc}") from exc
    if not isinstance(datos, dict):
        raise EstadoIlegible(f"el estado de motores instalados ({ruta}) no es un objeto JSON")
    return datos


def _leer_catalogo(sondear) -> dict:
    """Modelos del catálogo (deseados) y los de alta propia (instalados): id → spec."""
    modelos: dict = {}
    for ruta in (rutas.CATALOGO, rutas.OVERRIDES):
        if _norm(sondear(ruta)) == INACCESIBLE:
            continue
        datos = util.leer_json(ruta, None)
        if not isinstance(datos, dict):
            continue
        if ruta == rutas.CATALOGO and isinstance(datos.get("modelos"), dict):
            modelos.update(datos["modelos"])
        else:
            modelos.update(datos)         # el catálogo plano y la alta propia, tal cual
    return modelos


def _leer_politica(sondear) -> dict:
    """La política de actualizaciones por elemento (registro de `actualizaciones_elemento`)."""
    ruta = rutas.estado("actualizaciones-elementos.json")
    if _norm(sondear(ruta)) == INACCESIBLE:
        return {}
    datos = util.leer_json(ruta, None)
    return datos if isinstance(datos, dict) else {}


def _usado_por(ident: str, catalogo: dict) -> bool:
    """¿Algún modelo del catálogo lo declara en `motor` o `motores`? La misma regla que la app."""
    return any(isinstance(spec, dict)
               and (spec.get("motor") == ident or ident in (spec.get("motores") or []))
               for spec in catalogo.values())


def _requerido(ident: str, m: dict, politica: dict) -> bool:
    """¿`requerido: true` en `motores.json` o en la política del elemento `motor:<id>`?"""
    if m.get("requerido") is True:
        return True
    canales = politica.get("canales")
    entrada = canales.get(f"motor:{ident}") if isinstance(canales, dict) else None
    return isinstance(entrada, dict) and entrada.get("requerido") is True


# ── contrato ──────────────────────────────────────────────────────────────────────────────────
def _error(base: dict, mensaje: str) -> dict:
    return {**base, "estado": "error",
            "error": {"codigo": "estado", "mensaje": str(mensaje)[:400]},
            "motores": [], "resumen": {"deseados": 0, "presentes": 0, "ausentes": 0, "colgados": 0}}


def _norm(resultado) -> str:
    """Normaliza la sonda: `(estado, real)` o estado desnudo; lo desconocido, inaccesible (C0)."""
    if isinstance(resultado, tuple) and resultado:
        resultado = resultado[0]
    return resultado if resultado in (EXISTE, FALTA, INACCESIBLE) else INACCESIBLE


def _iso(t: float) -> str:
    return time.strftime("%F %T", time.localtime(t))


# ── actualizar los `gestion=actualizador` por el adaptador verificable ──────────────────────────
#
# El reconciliador clasifica estos motores como `externo` (los mantiene su mantenedor). Esta rama
# engancha el estado verificable en `estado` (campo `verificable` de la fila) y deja que
# `preparar`/`aplicar` ejecuten el ciclo real a través de `actualizador_verificable`: staging nuevo,
# humo, restauración probada de la versión anterior y cambio atómico del enlace `actual`. La
# reinstalación de los motores de `gestion=registro` corresponde a su instalador; las funciones públicas de
# este módulo despachan por `gestion` para conservar ambas rutas.

MOTIVO_SOLO_ACTUALIZADOR = ("la reinstalación de los motores de registro corresponde a su instalador; "
                            "este despacho cubre gestion=actualizador")


def _entrada_actualizador(datos, registro):
    """(ident, registro, entrada) si el motor pedido es `gestion=actualizador`; si no, (ident, registro, None)."""
    ident = str((datos or {}).get("motor") or "")
    reg = registro if registro is not None else motores.registro()
    m = reg.get(ident) or {}
    return ident, reg, (m if m.get("gestion") == "actualizador" else None)


def _diferido():
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": "entrada", "mensaje": MOTIVO_SOLO_ACTUALIZADOR}}


def _preparar_actualizador(datos, *, registro=None, verificables=None) -> dict:
    """Fija el plan de actualización de un motor `gestion=actualizador` (staging, mantenedor fijado,
    humo, vuelta atrás y plazo). No ejecuta nada; el instalador atiende los motores de registro."""
    ident, reg, m = _entrada_actualizador(datos, registro)
    if m is None:
        return _diferido()
    return av.preparar(ident, registro=reg, **(verificables or {}))


def _aplicar_actualizador(datos, *, registro=None, verificables=None, lanzar=None, plazo=None) -> dict:
    """Ejecuta el ciclo real de actualización de un motor `gestion=actualizador`. Si falla cualquier
    paso el activo queda intacto y no se marca al día; el instalador atiende los motores de
    registro."""
    ident, reg, m = _entrada_actualizador(datos, registro)
    if m is None:
        return _diferido()
    kw = dict(verificables or {})
    if lanzar is not None:
        kw["lanzar"] = lanzar
    if plazo is not None:
        kw["plazo"] = plazo
    return av.aplicar(ident, registro=reg, **kw)
# ── Preparar, aplicar, rehabilitar y probar ─────────────────────────────────
#
# Este módulo añade las guardas previas (colgado, ocupado, espacio, firma, autorización) y el contrato; la
# instalación atómica por `.incoming`, el registro de versiones malas y la vuelta atrás los hacen
# `motores.instalar` e `instalar_motor`. `estado` y la pasada consultan solo estado local; `preparar` y `aplicar`
# resuelven el origen oficial cuando corresponde, después de la autorización en la vía desatendida.

ORDEN_RESTAURACION = ("llamacpp-prism", "sushi", "omlx", "mlx-vlm", "haru-mlx", "mflux",
                      "mlx-audio", "comfyui", "seed-vc", "idol-sdk", "acestep", "ollama", "mtplx",
                      "sd-cpp")

GIB = 1024 ** 3
PARA_SISTEMA_GIB = 150    # umbral de parada de `/`
PARA_DATOS_GIB = 50       # umbral de parada del volumen de datos
MARGEN_GIB = 10           # margen sobre el tamaño del artefacto

MOTIVO_SIN_AUSENTE = "no hay ningún motor deseado y ausente que restaurar en esta pasada"
MOTIVO_APLAZADO = "el motor está ocupado o no hay sitio para probarlo; se aplaza a la siguiente pasada"
MOTIVO_SIN_HUMO = "no hay nada con qué probar el motor; la instalación se aplaza"
MOTIVO_OCUPADO_PASADA = "ya hay una pasada de motores o una instalación en curso; no se instala nada"


def ruta_candado() -> str:
    """El candado de la pasada de motores: el MISMO que retiene `motores-registro-actualizar`.

    Lo comparten la pasada desatendida y el `aplicar` manual, así que una instalación manual en curso hace
    que la pasada no instale nada (y al revés). Bajo `GESTOR_PRUEBA` cuelga del sandbox aislado, nunca del HOME
    real: una prueba nunca escribe en `~/.local/state` real.
    """
    base = rutas.PRUEBA or rutas.H
    return os.path.join(base, ".local", "state", "harness-mantenimiento", "locks",
                        "motores-registro-actualizar.lock")


#: Marca para quien YA retiene el candado (la pasada de `motores-registro-actualizar`): `flock` va por
#: descripción de fichero y rebloquear otro descriptor del mismo archivo en el mismo proceso chocaría consigo mismo.
YA_EN_LA_PASADA = object()


def _candado(esperar: bool = False):
    """Bloquea el candado de la pasada; `None` si ya está tomado (`esperar=False` no espera)."""
    ruta = ruta_candado()
    os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
    fh = open(ruta, "a")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX if esperar else (fcntl.LOCK_EX | fcntl.LOCK_NB))
    except BlockingIOError:
        fh.close()
        return None
    except BaseException:
        fh.close()
        raise
    return fh


def _soltar(candado) -> None:
    """Suelta el candado tomado por `_candado`; la marca `YA_EN_LA_PASADA` no se suelta (no es nuestra)."""
    if candado is YA_EN_LA_PASADA:
        return
    try:
        fcntl.flock(candado, fcntl.LOCK_UN)
    finally:
        candado.close()


def _base(ahora: float | None = None) -> dict:
    return {"version_contrato": VERSION_CONTRATO,
            "consultado": _iso(ahora if ahora is not None else time.time())}


def _salida(base: dict, res: dict | None, estado_: str, *, pasada=None, error=None,
            motivo: str | None = None, saltados=None) -> dict:
    """Contrato: `pasada` (lo que ocurrió), `motores` y `resumen` (aditivo al del
    reconciliador)."""
    if res is None:
        res = {"motores": [], "resumen": {"deseados": 0, "presentes": 0, "ausentes": 0, "colgados": 0}}
    sal = {**base, "estado": estado_, "error": error, "pasada": pasada,
           "motores": res["motores"], "resumen": res["resumen"]}
    if motivo:
        sal["motivo"] = motivo
    if saltados is not None:
        sal["saltados"] = saltados
    return sal


def _err(base: dict, res: dict | None, codigo: str, mensaje) -> dict:
    return _salida(base, res, "error", error={"codigo": codigo, "mensaje": str(mensaje)[:400]})


def _directorio_existente(ruta: str) -> str:
    """El ancestro más próximo que existe: `disk_usage` nunca toca una ruta que no está ahí."""
    while ruta and not os.path.exists(ruta):
        padre = os.path.dirname(ruta)
        if padre == ruta:
            break
        ruta = padre
    return ruta or "/"


def _espacio_defecto(ruta: str) -> int:
    import shutil
    return shutil.disk_usage(ruta).free


def _espacio_suficiente(raiz, tam, espacio, *, falta: bool = False) -> tuple[bool, str]:
    """(puede, motivo): el artefacto cabe con margen y ningún disco queda bajo su umbral de parada. Con `falta`, sin él no
    funciona un modelo de la persona: basta con que quepa, o en un Mac pequeño no se instalaría nunca."""
    try:
        libre_sistema, libre_raiz = espacio("/"), espacio(_directorio_existente(raiz or "/"))
    except OSError as exc:
        return False, f"no se puede comprobar el espacio libre ({exc})"
    para_sistema, para_datos = (MARGEN_GIB, 0) if falta else (PARA_SISTEMA_GIB, PARA_DATOS_GIB)
    if libre_sistema < para_sistema * GIB:
        return False, f"el disco del sistema tiene menos de {cantidades.disco(para_sistema * GIB)} libres; no se instala nada"
    minimo = max(int(tam or 0) + MARGEN_GIB * GIB, para_datos * GIB)
    if libre_raiz < minimo:
        return False, f"la raíz de runtimes tiene menos de {cantidades.disco(minimo)} libres; no se descarga nada"
    return True, ""


def _guardas_ocupado(ident: str, ocupado=None) -> tuple[bool, str]:
    """Comprueba la generación activa y la memoria disponible sin requerir el tamaño del artefacto."""
    from . import generar, humo_motores
    if ocupado is not None:
        ocupada = ocupado(ident)
    else:
        ocupada = generar.motor_ocupado(ident) or not humo_motores._hay_sitio()[0]
    return (False, MOTIVO_APLAZADO) if ocupada else (True, "")


def guardas_instalacion(ident: str, tam: int | None = None, *, ocupado=None, espacio=None,
                        raiz: str | None = None, falta: bool = False) -> tuple[bool, str]:
    """Motor ocupado, memoria y espacio: LA ÚNICA guarda de instalación.

    La usan la pasada de `motores-registro-actualizar`, la reprueba de vetos, `probar` y `aplicar` (manual y
    automático): una sola lista de guardas, sin dos que puedan divergir. «Ocupado» es una
    generación en curso del motor (`generar.motor_ocupado`) o que no hay sitio para probarlo
    (`humo_motores._hay_sitio`); el espacio es el umbral de parada de cada disco más el margen sobre el tamaño
    del artefacto. `ocupado`, `espacio` y `raiz` son inyectables para las pruebas; sin ellos se usan las
    comprobaciones reales. `raiz` es donde vive la versión (por defecto, la carpeta del motor). `rehabilitar`
    también pasa por aquí para no retirar un veto mientras el motor está ocupado o no hay espacio."""
    puede, motivo = _guardas_ocupado(ident, ocupado)
    if not puede:
        return False, motivo
    return _espacio_suficiente(raiz or motores.carpeta(ident), tam or 0, espacio or _espacio_defecto, falta=falta)


def _primer_restaurable(filas: dict) -> str | None:
    """El primero de `ORDEN_RESTAURACION` deseado, ausente o incompleto y reparable. Nunca dos."""
    for cand in ORDEN_RESTAURACION:
        f = filas.get(cand)
        if f and f.get("deseado") and f.get("estado") in ("ausente", "incompleto") and f.get("reparable"):
            return cand
    return None


def _humo_de(ident: str):
    """El humo real del motor: respeta su ejecutable, catálogo y paridad con la versión activa."""
    from . import humo_motores, motores_prueba
    m = motores.registro().get(ident) or {}
    if m.get("humo"):
        from . import paridad_motores
        humo = lambda binario: humo_motores.probar_con_espera(ident, binario)
        return paridad_motores.con_paridad(ident, humo)
    if m.get("tipo") == "imagen":
        from . import imagen
        # El estado común contiene modelos de chat, no modelos de imagen. El catálogo
        # propio es la fuente de verdad para decidir qué modelo puede probar este motor.
        cat = imagen.catalogo()
        usa = [(i, s) for i, s in cat.items() if isinstance(s, dict) and s.get("motor") == ident]
        if usa:
            ident_modelo, spec = usa[0]
            return lambda binario: motores_prueba.probar_imagen_spec(
                {**spec, "binario": binario}, ident_modelo, con_cargados=False)[:2]
    return None


def autorizado_para_instalar(ident: str) -> tuple[bool, str | None]:
    """¿Autoriza la política vigente a instalar `motor:<id>` sin firma de esta operación?

    Es la ÚNICA puerta de autorización de la pasada desatendida: la usan el bucle de
    `motores-registro-actualizar` (cada actualización y la instalación de ausentes) y `aplicar` (la
    restauración). Se apoya en la interfaz pública de vetos (`actualizaciones_elemento.autorizada`), que
    comprueba la firma sellada.

    Los motores se mantienen al día solos: si nadie guardó una política para este, la clave de operador firma
    `motor.instalar` (una acción que ya tiene concedida). Un motor desactivado, fijado o con una
    autorización guardada que ya no vale no se toca.
    """
    return _autorizado(f"motor:{ident}", {"motor": ident})


def _lo_necesita_un_modelo(ident: str) -> bool:
    """¿Hay en este Mac un modelo de la persona que funciona con ese motor? No basta con que lo admita como alternativa ni
    con que esté en el catálogo sin descargar."""
    from . import almacenamiento_config, desinstalar_motor, estado_sistema, generar
    for spec in desinstalar_motor._catalogo().values():
        ruta = os.path.expanduser(str(spec.get("ruta") or ""))
        if desinstalar_motor._motor_de(spec) == ident and ruta and not almacenamiento_config.inaccesible(ruta) \
                and os.path.exists(ruta):
            return True
    return any(r.get("motor") == ident and r.get("carpeta") in estado_sistema.CARPETAS_DE_MODELO for r in generar.recursos())


def puede_anadirse(ident: str) -> tuple[bool, str | None]:
    """¿Puede Brida instalar sola un motor que falta? Solo el que necesita un modelo de la persona, si es del catálogo de
    Brida, con su origen y su huella, cabe en el disco y ella no lo desinstaló ni lo vetó. Lo demás lo instala ella."""
    from . import mantenedores
    propio = motores.registro_propio().get(ident) or {}
    fila = motores.registro().get(ident) or {}
    if not propio or not motores.instalable(ident):
        return False, idioma.texto("motor_no_se_anade_catalogo")
    if fila.get("desinstalado") or motores_desinstalados.ilegible():
        return False, idioma.texto("motor_desinstalado_no_vuelve", nombre=propio.get("nombre") or ident)
    try:
        vetado = any(v.get("causa") == "persona" for v in motores.vetos(ident).values())
    except motores.SinMotor as error:   # sin poder leer qué está vetado no se añade nada
        return False, str(error)
    if vetado:
        return False, idioma.texto("motor_no_se_anade_veto")
    if not _lo_necesita_un_modelo(ident):
        return False, idioma.texto("motor_no_se_anade_sin_modelo")
    return mantenedores.cabe(motores.carpeta(ident))


def autorizado_para_pieza(nombre: str) -> tuple[bool, str | None]:
    """Lo mismo para una pieza de `runtimes-locales` (Node, uv…): la instala y la prueba la misma orden que a llama.cpp,
    así que vale el mismo permiso, `motor.instalar`, atado al nombre de la pieza."""
    return _autorizado(f"runtime:bin/{nombre}", {"pieza": nombre})


def _autorizado(elemento: str, que: dict) -> tuple[bool, str | None]:
    from . import actualizaciones_elemento as ae
    permitido, motivo = ae.autorizada(elemento)
    if permitido or not ae.sin_politica_guardada(elemento):
        return permitido, motivo
    return _autorizar_con_operador(que)


def _autorizar_con_operador(que: dict) -> tuple[bool, str | None]:
    """Firma y verifica `motor.instalar` para ese motor o pieza con la clave de operador (nonce de un solo uso)."""
    from . import firmas, firmas_auto
    huella = hashlib.sha256(json.dumps({"accion": "motor.instalar", **que, "via": "pasada automática"},
                                       sort_keys=True).encode()).hexdigest()
    try:
        confirmacion = {"confirmado": True, "huella": huella, "firma": firmas_auto.firmar("motor.instalar", huella)}
    except firmas_auto.ErrorFirmaAuto as error:
        return False, str(error)
    error = firmas.verificar(confirmacion, accion="motor.instalar", huella=huella)
    if error:
        return False, error["mensaje"]
    return True, "firmado con la clave de operador"


def _red_o_origen(base: dict, res: dict | None, exc) -> dict:
    """Un fallo de red es pasajero (`red_temporal`, reintentable); el resto, `origen`."""
    import urllib.error

    from . import cliente_github
    if isinstance(exc, cliente_github.LimiteAgotado):
        return _err(base, res, "red_temporal", str(exc))
    if isinstance(exc, urllib.error.HTTPError) and cliente_github.es_pasajero(exc):
        return _err(base, res, "red_temporal", "GitHub o PyPI limitan ahora las consultas; reintenta más tarde")
    if cliente_github.es_pasajero(exc):
        return _err(base, res, "red_temporal", "no hay conexión con el origen oficial; reintenta más tarde")
    return _err(base, res, "origen", f"no hay una release estable verificable ({exc})")


def _sonda_raiz(ident: str, sonda=None) -> tuple[str, str]:
    """Clasifica la raíz antes de que las guardas consulten existencia o espacio."""
    raiz = motores.carpeta(ident)
    try:
        estado_raiz = _norm((sonda or estado_ruta)(raiz))
    except Exception:
        estado_raiz = INACCESIBLE
    return estado_raiz, raiz


def _objetivo(datos, *, fuente_catalogo=None, sonda=None, ahora=None, rmod=None) -> tuple[dict | None, dict | None]:
    """Preamble común de `preparar`/`aplicar`: (contexto, salida de error | None).

    El contexto trae `base`, `res`, `inst`, `cat`, `pol`, `ident`, `fila` y `sondear`; si algo no se puede
    resolver, la salida ya viene como contrato de error o de aplazamiento y el llamante la devuelve tal cual.
    """
    base = _base(ahora)
    rmod = rmod or rutas
    if rmod.RAICES_ERROR:
        return None, _err(base, None, "estado", f"las raíces configuradas no son válidas: {rmod.RAICES_ERROR}")
    datos = datos if isinstance(datos, dict) else {}
    tam = datos.get("bytes_artefacto")
    if "bytes_artefacto" in datos and (isinstance(tam, bool) or not isinstance(tam, int) or tam < 0):
        return None, _err(base, None, "entrada", "bytes_artefacto debe ser un entero mayor o igual que cero")
    sondear = sonda or estado_ruta
    try:
        inst = _leer_instalados(sondear)
        cat = fuente_catalogo if fuente_catalogo is not None else _leer_catalogo(sondear)
        pol = _leer_politica(sondear)
    except EstadoIlegible as exc:
        return None, _err(base, None, "estado", str(exc))
    res = estado(instalados=inst, catalogo=cat, politica=pol, sonda=sondear, ahora=ahora)
    if res.get("estado") == "error":
        return None, res
    filas = {f["id"]: f for f in res.get("motores", [])}
    ident = str(datos.get("motor") or "") or _primer_restaurable(filas)
    if not ident:
        return None, _err(base, res, "entrada", MOTIVO_SIN_AUSENTE)
    fila = filas.get(ident)
    if fila is None:
        return None, _err(base, res, "entrada", f"el motor «{ident}» no está en el registro")
    if fila.get("estado") == "colgado":
        return None, _salida(base, res, "colgado", motivo=fila.get("motivo") or MOTIVO_COLGADO)
    return {"base": base, "res": res, "inst": inst, "cat": cat, "ident": ident,
            "fila": fila, "sondear": sondear, "rmod": rmod, "datos": datos, "ahora": ahora}, None


def preparar(datos, *, fuente=None, catalogo=None, rutas_mod=None,
             sonda=None, ahora=None, registro=None, verificables=None) -> dict:
    """Propuesta de `motor instalar` de un motor deseado (vía manual): resuelve la release oficial con red
    explícita vía `instalar_motor.propuesta` (no consume ninguna entrada `red.usa`; la respuesta informa
    `red.usa: true`) y ata la confirmación a su huella. No instala ni descarga. Sin `motor`, propone el
    primero de `ORDEN_RESTAURACION` deseado y ausente."""
    if registro is None and verificables is not None:
        registro = motores.registro()
    if registro is not None:
        _, reg, m = _entrada_actualizador(datos, registro)
        if m is not None:
            return _preparar_actualizador(datos, registro=reg, verificables=verificables)
    if verificables is not None:
        return _diferido()
    from . import instalar_motor
    ctx, error = _objetivo(datos, fuente_catalogo=catalogo, sonda=sonda, ahora=ahora, rmod=rutas_mod)
    if error:
        return error
    fila = ctx["fila"]
    if not fila.get("deseado") or (fila.get("estado") != "presente" and not fila.get("reparable")):
        return _err(ctx["base"], ctx["res"], "entrada",
                    fila.get("motivo") or f"el motor «{ctx['ident']}» no se puede preparar")
    return instalar_motor.propuesta(ctx["ident"], fuente=fuente, catalogo=catalogo, rutas_mod=ctx["rmod"])


def aplicar(datos, *, instalador=None, turno=None, trabajos_mod=None, procesos=None, pid=None,
            version_actual=None, revertir=None, fuente=None, catalogo=None, rutas_mod=None,
            motores_mod=None, senales=None, ocupado=None, espacio=None, sonda=None,
            ahora=None, candado_fn=None, version_canal_inyectada=None, _automatico=False,
            registro=None, verificables=None, lanzar=None, plazo=None) -> dict:
    """Restaura UN motor: nunca dos, nunca ocupado ni sin espacio. La vía desatendida verifica autorización
    antes de consultar el origen; la vía manual usa la confirmación firmada. Resolver la versión y el artefacto
    requiere red oficial. La instalación atómica por `.incoming` y la vuelta atrás son del instalador compartido."""
    if registro is None and (verificables is not None or lanzar is not None or plazo is not None):
        registro = motores.registro()
    if registro is not None:
        _, reg, m = _entrada_actualizador(datos, registro)
        if m is not None:
            return _aplicar_actualizador(datos, registro=reg, verificables=verificables,
                                         lanzar=lanzar, plazo=plazo)
    if verificables is not None:
        return _diferido()
    base_entrada = _base(ahora)
    datos_entrada = datos if isinstance(datos, dict) else {}
    if not _automatico and datos_entrada.get("modo") == "automatico":
        return _err(base_entrada, None, "entrada",
                    "el modo automático solo puede iniciarlo la pasada desatendida")
    mm = motores_mod or motores
    modo_auto = _automatico
    ctx, error = _objetivo(datos, fuente_catalogo=catalogo, sonda=sonda, ahora=ahora, rmod=rutas_mod)
    if error:
        return error
    base, res, datos, ident, fila = ctx["base"], ctx["res"], ctx["datos"], ctx["ident"], ctx["fila"]
    if not str(datos.get("motor") or "") and modo_auto:
        from . import motores_prueba
        saltados = []
        filas = {f["id"]: f for f in res.get("motores", [])}
        for candidato in ORDEN_RESTAURACION:
            f = filas.get(candidato)
            if not f or not f.get("deseado") or f.get("estado") not in ("ausente", "incompleto") or not f.get("reparable"):
                continue
            permitido, motivo_permiso = puede_anadirse(candidato)
            if permitido:   # se mira antes: autorizar gasta una firma
                permitido, motivo_permiso = autorizado_para_instalar(candidato)
            if not permitido:
                saltados.append({"motor": candidato, "estado": "no_autorizado", "motivo": motivo_permiso})
                continue
            puede, motivo_guarda = _guardas_ocupado(candidato, ocupado)
            if not puede:
                saltados.append({"motor": candidato, "estado": "aplazado", "motivo": motivo_guarda})
                continue
            try:
                canal = dict((fuente or motores.ultima_version)(candidato))
            except Exception as exc:  # noqa: BLE001
                clasificada = _red_o_origen(base, res, exc)
                error = clasificada.get("error") or {}
                if error.get("codigo") == "red_temporal":
                    return clasificada
                saltados.append({"motor": candidato, "estado": "origen",
                                 "motivo": error.get("mensaje") or str(exc)[:200]})
                continue
            if motores_prueba.fallo_reciente(candidato, str(canal.get("version") or "")):
                saltados.append({"motor": candidato, "estado": "aplazado",
                                 "motivo": f"{canal.get('version')} falló hace poco; se reintenta más tarde"})
                continue
            puede, motivo_guarda = guardas_instalacion(candidato, tam=canal.get("tam"), ocupado=ocupado,
                                                       espacio=espacio, raiz=f.get("raiz"), falta=True)
            if not puede:
                saltados.append({"motor": candidato, "estado": "aplazado" if motivo_guarda == MOTIVO_APLAZADO else "espacio",
                                 "motivo": motivo_guarda})
                continue
            resultado = aplicar({**datos, "motor": candidato}, instalador=instalador, turno=turno,
                                trabajos_mod=trabajos_mod, procesos=procesos, pid=pid,
                                version_actual=version_actual, revertir=revertir,
                                fuente=lambda _i, version=canal: version, catalogo=catalogo,
                                rutas_mod=rutas_mod, motores_mod=motores_mod, senales=senales,
                                ocupado=ocupado, espacio=espacio, sonda=sonda, ahora=ahora,
                                candado_fn=candado_fn, version_canal_inyectada=canal,
                                _automatico=True)
            if (resultado.get("estado") == "aplazado"
                    and resultado.get("motivo") == MOTIVO_SIN_HUMO):
                saltados.append({"motor": candidato, "estado": "aplazado",
                                 "motivo": resultado["motivo"]})
                continue
            resultado["saltados"] = saltados
            return resultado
        if saltados and all(x["estado"] == "no_autorizado" for x in saltados):
            estado_final = "firma"
        elif saltados and all(x["estado"] == "espacio" for x in saltados):
            estado_final = "espacio"
        elif saltados and all(x["estado"] == "origen" for x in saltados):
            estado_final = "origen"
        else:
            estado_final = "aplazado"
        motivo_final = ("ningún motor restaurable está autorizado" if estado_final == "firma" else
                        "ningún origen oficial ofreció una versión verificable" if estado_final == "origen" else
                        "no hay motor restaurable con guardas satisfechas")
        detalles = [f"{x['motor']}: {x['motivo']}" for x in saltados if x.get("motivo")]
        if detalles and estado_final != "firma":
            motivo_final += "; " + "; ".join(detalles)
        if estado_final == "aplazado":
            return _salida(base, res, "aplazado", motivo=motivo_final, saltados=saltados)
        salida = _err(base, res, estado_final, motivo_final)
        salida["saltados"] = saltados
        return salida
    if not fila.get("deseado"):
        return _err(base, res, "entrada", f"el motor «{ident}» no es deseado; no se reinstala")
    if fila.get("estado") in ("bloqueado", "externo"):
        return _err(base, res, "entrada", fila.get("motivo") or f"el motor «{ident}» no se puede restaurar")
    if fila.get("estado") != "presente" and not fila.get("reparable"):
        return _err(base, res, "entrada", fila.get("motivo") or f"el motor «{ident}» no se puede instalar")
    # Reintento idempotente: la versión pedida ya está activa y sana; éxito idempotente sin tocar nada,
    # ANTES del candado, de las guardas y de cualquier consulta de red. Cubre las dos vías.
    propuesta = str(datos.get("version") or "")
    activa = fila.get("instalada")
    if propuesta and propuesta == activa and fila.get("estado") == "presente":
        return _salida(base, res, "ok", pasada=_pasada_idempotente(ident, activa))
    # Una sola instalación por pasada, compartida con la pasada desatendida: el candado es el mismo.
    candado = (candado_fn or _candado)()
    if candado is None:
        return _salida(base, res, "aplazado", motivo=MOTIVO_OCUPADO_PASADA)
    ctx_auto = {"sondear": ctx["sondear"], "ahora": ctx["ahora"], "fila": ctx["fila"]}
    try:
        # Vía desatendida sin versión pedida: la idempotencia del canal se comprueba ANTES de las guardas,
        # igual que la manual. Se resuelve el canal; si su versión ya está activa, éxito
        # idempotente sin tocar nada.
        version_canal = version_canal_inyectada
        if modo_auto:
            permitido, motivo_permiso = (True, None) if activa else puede_anadirse(ident)
            if permitido:
                permitido, motivo_permiso = autorizado_para_instalar(ident)
            if not permitido:
                return _err(base, res, "firma", f"la instalación desatendida de «{ident}» no está autorizada ({motivo_permiso})")
            if version_canal is None:
                try:
                    version_canal = dict((fuente or motores.ultima_version)(ident))
                except Exception as exc:   # noqa: BLE001
                    return _red_o_origen(base, res, exc)
            if activa and str(version_canal.get("version") or "") == str(activa):
                return _salida(base, res, "ok", pasada=_pasada_idempotente(ident, activa))
        # Nunca ocupado y nunca sin espacio: las guardas se evalúan YA con el candado
        # tomado. Esta es la misma puerta que la pasada desatendida.
        tam = (version_canal or {}).get("tam") if modo_auto else datos.get("bytes_artefacto")
        puede, motivo = guardas_instalacion(ident, tam=tam, ocupado=ocupado,
                                            espacio=espacio, raiz=fila.get("raiz"), falta=modo_auto and not activa)
        if not puede:
            if motivo == MOTIVO_APLAZADO:
                return _salida(base, res, "aplazado", motivo=MOTIVO_APLAZADO)
            return _err(base, res, "espacio", motivo)
        if modo_auto:
            return _aplicar_automatico(ident, base, res, mm, fuente, ctx_auto, datos,
                                       version_canal=version_canal)
        error_firma = _firma_o_error(datos, ident, base, res, "motor.instalar")
        if error_firma:
            return error_firma
        if _ocupado_tras_firma(ident, ocupado):
            return _salida(base, res, "aplazado", motivo=_MOTIVO_FIRMA_CONSUMIDA_APLAZADA)
        return _aplicar_manual(datos, ident, base, res, ctx_auto, instalador, turno, trabajos_mod,
                               procesos, pid, version_actual, revertir, fuente, catalogo, ctx["rmod"], mm,
                               senales)
    finally:
        _soltar(candado)


def _pasada_idempotente(ident: str, version) -> dict:
    return {"motor": ident, "estado": "completado", "version": version, "idempotente": True,
            "rollback": {"disponible": False, "estado": None}}


def _firma_o_error(datos, ident, base, res, accion: str) -> dict | None:
    """La confirmación firmada: ausente, de otra propuesta o no verificada → error. `aplicar`,
    `probar` y `rehabilitar` usan la única acción de motor reconocida por la app,
    `motor.instalar`; la firma cubre acción y huella juntas."""
    from . import firmas, instalar_motor
    huella = instalar_motor.huella(datos)
    conf = datos.get("confirmacion") or {}
    if conf.get("confirmado") is not True or conf.get("huella") != huella or datos.get("motor", ident) != ident:
        return _err(base, res, "firma", "la confirmación no está ligada a esta propuesta")
    error = firmas.verificar(conf, accion=accion, huella=huella)
    if error:
        return _err(base, res, "firma", error["mensaje"])
    return None


_MOTIVO_FIRMA_CONSUMIDA_APLAZADA = (
    "el motor pasó a estar ocupado después de confirmar; hace falta una confirmación nueva"
)


def _ocupado_tras_firma(ident: str, ocupado=None) -> bool:
    """Detecta la carrera posterior a la firma sin volver a consultar el CLI de la instalación."""
    if ocupado is not None:
        return bool(ocupado(ident))
    from . import generar
    return bool(generar.motor_ocupado(ident))


def _aplicar_manual(datos, ident, base, res, ctx, instalador, turno, trabajos_mod, procesos, pid,
                    version_actual, revertir, fuente, catalogo, rmod, mm, senales) -> dict:
    """Vía manual: exige la confirmación firmada de `motor.instalar` y delega en el instalador real.

    `aplicar` valida la firma tras las guardas y justo antes de delegar."""
    from . import instalar_motor
    # El reintento idempotente se comprueba en `aplicar`, antes de las guardas.
    # El instalador real revalida la release, instala por etapas y revierte si el humo falla.
    try:
        salida = instalar_motor.iniciar(datos, instalador=instalador, turno=turno,
                                        trabajos_mod=trabajos_mod, procesos=procesos, pid=pid,
                                        version_actual=version_actual, revertir=revertir, fuente=fuente,
                                        catalogo=catalogo, rutas_mod=rmod, motores_mod=mm, senales=senales,
                                        _firma_verificada=True)
    except Exception as exc:  # noqa: BLE001 — la revalidación oficial puede fallar por red transitoria
        return _red_o_origen(base, res, exc)
    error_salida = salida.get("error") or {}
    if error_salida.get("codigo") == "red_temporal":
        return _err(base, res, "red_temporal", error_salida.get("mensaje", "no hay conexión; reintenta más tarde"))
    estado_pass = salida.get("estado")
    pasada = {"motor": ident, "estado": estado_pass, "job_id": salida.get("job_id"),
              "version": salida.get("version"), "rollback": salida.get("rollback")}
    res_final = estado(sonda=ctx["sondear"], ahora=ctx["ahora"])
    if estado_pass == "completado":
        return _salida(base, res_final, "ok", pasada=pasada)
    codigo_original = str(error_salida.get("codigo") or "")
    mensaje_original = str(error_salida.get("mensaje") or "la instalación no se pudo completar")
    if codigo_original in ("aplazada", "cancelado"):
        return _salida(base, res_final, "aplazado", pasada=pasada, motivo=mensaje_original)
    if codigo_original in ("hash", "version"):
        error = {"codigo": "origen", "mensaje": mensaje_original, "detalle": codigo_original}
    elif codigo_original in ("prueba", "instalacion", "rollback_requerido"):
        error = {"codigo": "estado", "mensaje": mensaje_original, "detalle": codigo_original}
    else:
        error = {"codigo": "estado", "mensaje": mensaje_original}
    return _salida(base, res_final, "error", pasada=pasada, error=error)


def _aplicar_automatico(ident, base, res, mm, fuente, ctx, datos, version_canal=None) -> dict:
    """Vía desatendida: exige la autorización del elemento y usa el mismo humo que `motores-registro-actualizar`.
    Cualquier versión que falla el humo se anota como mala, también durante una primera instalación, para que
    el piloto automático no repita cada hora la misma versión rota."""
    from . import motores_prueba
    ok, motivo = autorizado_para_instalar(ident)
    if not ok:
        return _err(base, res, "firma",
                    f"la instalación desatendida de «{ident}» no está autorizada ({motivo})")
    # El canal ya se resolvió en `aplicar` antes de las guardas; `version_canal` llega
    # resuelto. Sin él (llamada directa) se resuelve aquí.
    activa = ctx["fila"].get("instalada")
    version = version_canal
    if version is None:
        try:
            version = dict((fuente or motores.ultima_version)(ident))
        except Exception as exc:   # noqa: BLE001
            return _red_o_origen(base, res, exc)
    # Reintento idempotente: la versión del canal ya está activa; no se toca nada.
    if activa and str(version.get("version") or "") == str(activa):
        return _salida(base, res, "ok", pasada=_pasada_idempotente(ident, activa))
    humo = _humo_de(ident)
    if humo is None:
        motores.anotar_propuesta_ausente(ident, str(version.get("version") or ""), MOTIVO_SIN_HUMO)
        return _salida(base, res, "aplazado", motivo=MOTIVO_SIN_HUMO)
    marcar = True
    try:
        r = mm.instalar(ident, humo, version, marcar_mala=marcar)
    except motores.Aplazada as exc:
        return _salida(base, res, "aplazado", motivo=str(exc) or MOTIVO_APLAZADO)
    except Exception as exc:   # noqa: BLE001 — la instalación falló (humo, pin o veto); `actual` queda intacto
        red = _red_o_origen(base, res, exc)
        if (red.get("error") or {}).get("codigo") == "red_temporal":
            return red
        motores_prueba.anotar_fallo(ident, str(version.get("version") or ""), exc)
        anterior = motores.version_instalada(ident)   # intacta: la versión previa (si la hay) sigue activa
        pasada = {"motor": ident, "estado": "fallido", "version": version.get("version"),
                  "rollback": {"disponible": anterior is not None,
                               "estado": "sin_cambios" if anterior is not None else None}}
        return _salida(base, estado(sonda=ctx["sondear"], ahora=ctx["ahora"]), "error", pasada=pasada,
                       error={"codigo": "estado",
                              "mensaje": f"la versión no se activó ({exc})"})
    motores_prueba.anotar_estado(ident, instalada=r["version"],
                                 resultado=f"reinstalado por reconciliación: {r['version']}",
                                 prueba=r["detalle"])
    pasada = {"motor": ident, "estado": "completado", "version": r["version"],
              "rollback": {"disponible": False, "estado": None}}
    return _salida(base, estado(sonda=ctx["sondear"], ahora=ctx["ahora"]), "ok", pasada=pasada)


def _objetivo_rehabilitable(ident: str, version: str) -> tuple[str, str] | None:
    """Comprueba en solo lectura que el veto local alcanza esta versión y puede retirarse.

    `motores.vetos` conserva un marcador al leer por primera vez el archivo. Esta comprobación de autorización
    no puede tener ese efecto secundario antes de consumir la firma, así que valida el mismo documento fuente
    directamente y reutiliza su esquema y las reglas de identidad.
    """
    ruta = motores.MALOS
    marcador = motores.MARCADOR_VETOS
    try:
        with open(ruta, encoding="utf-8") as archivo:
            documento = json.load(archivo)
    except FileNotFoundError:
        if os.path.exists(marcador):
            return "estado", "el archivo de versiones malas se perdió; no se puede comprobar el objetivo"
        return "entrada", f"la versión «{version}» de «{ident}» no está anotada como mala y no se puede rehabilitar"
    except (OSError, ValueError) as exc:
        return "estado", f"no se pudieron leer las versiones malas para validar la rehabilitación ({exc})"
    try:
        documento = motores.validar_vetos(documento)
    except Exception as exc:  # noqa: BLE001 — no se consume firma si la fuente de autorización no valida
        return "estado", f"no se pudieron validar las versiones malas para rehabilitar ({exc})"
    for entrada in documento.get(ident, []):
        meta = motores._meta_veto(entrada)
        if meta and motores._veto_alcanza(meta, version, ident):
            if meta.get("causa") == "cve":
                return "entrada", f"la versión «{version}» de «{ident}» tiene un veto de seguridad que no se puede rehabilitar"
            return None
    return "entrada", f"la versión «{version}» de «{ident}» no está anotada como mala y no se puede rehabilitar"


def rehabilitar(datos, *, motores_mod=None, ahora=None, ocupado=None, espacio=None, sonda=None) -> dict:
    """Quita un veto de versión de `motores-malos.json` (interfaz pública, `rehabilitar_version`) y lo
    anota en `estado.json` con motivo. No reinstala nada. Como escribe, exige confirmación firmada con
    `motor.instalar`, la acción de motor que conoce la app."""
    base = _base(ahora)
    mm = motores_mod or motores
    datos = datos if isinstance(datos, dict) else {}
    ident, version = str(datos.get("motor") or ""), str(datos.get("version") or "")
    if not ident or not version:
        return _err(base, None, "entrada", "rehabilitar exige el motor y la versión")
    fn = getattr(mm, "rehabilitar_version", None)
    if fn is None:
        return _err(base, None, "orden", "La rehabilitación de versiones no está disponible en esta versión de Brida.")
    estado_raiz, raiz = _sonda_raiz(ident, sonda)
    if estado_raiz == INACCESIBLE:
        return _salida(base, None, "colgado", motivo=MOTIVO_COLGADO)
    candado = _candado()
    if candado is None:
        return {**base, "estado": "aplazado", "error": None, "motivo": MOTIVO_OCUPADO_PASADA}
    try:
        puede, motivo = guardas_instalacion(ident, ocupado=ocupado, espacio=espacio, raiz=raiz)
        if not puede:
            if motivo == MOTIVO_APLAZADO:
                return {**base, "estado": "aplazado", "error": None, "motivo": motivo}
            return _err(base, None, "espacio", motivo)
        problema_objetivo = _objetivo_rehabilitable(ident, version)
        if problema_objetivo:
            return _err(base, None, *problema_objetivo)
        error = _firma_o_error(datos, ident, base, None, "motor.instalar")
        if error:
            return error
        if _ocupado_tras_firma(ident, ocupado):
            return {**base, "estado": "aplazado", "error": None,
                    "motivo": _MOTIVO_FIRMA_CONSUMIDA_APLAZADA}
        try:
            res = fn(ident, version, motivo=str(datos.get("motivo") or "rehabilitada desde la reconciliación"))
        except Exception as exc:   # noqa: BLE001
            return _err(base, None, "estado", str(exc))
        if isinstance(res, dict) and res.get("rehabilitada") is False:
            razon = str(res.get("motivo") or "no se retiró el veto")
            return _err(base, None, "estado", f"Brida no rehabilitó «{ident}» {version}: {razon}")
        return {**base, "estado": "ok", "error": None,
                "rehabilitada": {"motor": ident, "version": version, **(res or {})}}
    finally:
        _soltar(candado)



def probar(datos, *, instalador=None, turno=None, fuente=None,
           rutas_mod=None, motores_mod=None, ahora=None, ocupado=None, espacio=None, sonda=None) -> dict:
    """Instala una versión concreta con el humo real (interfaz pública, `reprobar_version`): si pasa, la
    rehabilita y la activa; si falla, la deja anotada como mala. Como escribe, exige confirmación
    firmada con `motor.instalar`, la acción de motor que conoce la app."""
    base = _base(ahora)
    mm = motores_mod or motores
    datos = datos if isinstance(datos, dict) else {}
    ident, version = str(datos.get("motor") or ""), str(datos.get("version") or "")
    if not ident or not version:
        return _err(base, None, "entrada", "probar exige el motor y la versión")
    if "info" in datos:
        return _err(base, None, "entrada", "probar no acepta datos de descarga en la entrada")
    tam_declarado = datos.get("bytes_artefacto")
    if "bytes_artefacto" in datos and (isinstance(tam_declarado, bool)
            or not isinstance(tam_declarado, int) or tam_declarado < 0):
        return _err(base, None, "entrada", "bytes_artefacto debe ser un entero mayor o igual que cero")
    fn = getattr(mm, "reprobar_version", None)
    if fn is None:
        return _err(base, None, "orden", "La comprobación de versiones no está disponible en esta versión de Brida.")
    version_exacta = getattr(mm, "version_exacta", None)
    if version_exacta is None:
        return _err(base, None, "orden", "La consulta de versiones no está disponible en esta versión de Brida.")
    estado_raiz, raiz = _sonda_raiz(ident, sonda)
    if estado_raiz == INACCESIBLE:
        return _salida(base, None, "colgado", motivo=MOTIVO_COLGADO)
    candado = _candado()
    if candado is None:
        return {**base, "estado": "aplazado", "error": None, "motivo": MOTIVO_OCUPADO_PASADA}
    try:
        try:
            info = version_exacta(ident, version)
        except Exception as exc:   # noqa: BLE001 — la ficha oficial puede fallar por red temporal
            return _red_o_origen(base, None, exc)
        if (not isinstance(info, dict) or isinstance(info.get("tam"), bool)
                or not isinstance(info.get("tam"), int) or info["tam"] < 0):
            return _err(base, None, "origen", "el origen oficial no indicó un tamaño de artefacto válido")
        if motores._sin_v(str(info.get("version") or "")) != motores._sin_v(version):
            return _err(base, None, "origen", "el origen oficial no devolvió la versión exacta solicitada")
        if "bytes_artefacto" in datos and tam_declarado != info["tam"]:
            return _err(base, None, "entrada", "bytes_artefacto no coincide con el tamaño oficial")
        puede, motivo = guardas_instalacion(ident, tam=info["tam"], ocupado=ocupado,
                                            espacio=espacio, raiz=raiz)
        if not puede:
            if motivo == MOTIVO_APLAZADO:
                return {**base, "estado": "aplazado", "error": None, "motivo": motivo}
            return _err(base, None, "espacio", motivo)
        error = _firma_o_error(datos, ident, base, None, "motor.instalar")
        if error:
            return error
        if _ocupado_tras_firma(ident, ocupado):
            return {**base, "estado": "aplazado", "error": None,
                    "motivo": _MOTIVO_FIRMA_CONSUMIDA_APLAZADA}
        humo = _humo_de(ident)
        if humo is None:
            return _err(base, None, "entrada", MOTIVO_SIN_HUMO)
        try:
            r = fn(ident, version, humo, info=info)
        except Exception as exc:   # noqa: BLE001
            return _err(base, None, "estado", str(exc))
        if isinstance(r, dict) and r.get("rehabilitada") is False:
            razon = str(r.get("motivo") or "no se retiró el veto")
            return _err(base, None, "estado", f"Brida no rehabilitó «{ident}» {version}: {razon}")
        return {**base, "estado": "ok", "error": None,
                "probada": {"motor": ident, "version": version, **(r or {})}}
    finally:
        _soltar(candado)
