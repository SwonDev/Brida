"""Adaptador que actúa de verdad de los `gestion=actualizador` (ciclo real de actualización).

No es un informe: ejecuta el ciclo real de actualización. `estado()` comprueba las seis piezas sin
ejecutar nada; `preparar()` fija el plan; `aplicar()` ejecuta una copia privada (0700) verificada
del mantenedor fijado por el sha256 del lock — la ruta original nunca se ejecuta — SOLO contra un
entorno de staging nuevo, prueba el humo en staging, prueba la
restauración de la versión anterior activándola y volviendo, y solo entonces cambia el enlace
`actual` de forma atómica con rollback garantizado: cualquier fallo de la activación devuelve
`actual` a la versión previa, retira la candidata y el staging y devuelve un resultado
estructurado; si la vuelta atrás misma falla, el resultado lo dice (`estado="roto"`) con motivo y
nunca se marca al día. Ninguna excepción de filesystem escapa al llamador del reconciliador.
Plazo de tiempo en cada ejecución: un mantenedor colgado aborta, mata todo su grupo de procesos (TERM
y KILL siempre) y limpia el staging; tras una salida normal el grupo también se limpia: nada escribe
después en el staging. Los comandos son
inyectables solo en pruebas (dobles que cuelgan, fallan, dejan staging a medias o instalan una
versión más vieja). El destino lo decide `motores.destino_instalable` (primitiva común, sin
duplicar) y las raíces de red se rechazan siempre.
"""
from __future__ import annotations

import hashlib
import os
import re
import shutil

from . import almacenamiento_config, motores, rutas, util
from . import actualizador_ejecucion as ejecucion
from .actualizador_ejecucion import _ejecutar, _enlazar_atomic, _humo, _lanzar
from .actualizador_privado import (SUFIGO_STAGING, SUFIGO_PRIVADO, VIEJO_PRIVADO, _TEMPORAL,
                                   _copia_privada, _barrar_privados, _candado, _soltar)

CONTRATO, VERSION_CONTRATO = "actualizador-verificable", 2
BASE = {"version_contrato": VERSION_CONTRATO, "contrato": CONTRATO, "error": None,
        "ejecutado": False, "aplicable": False}
MANTENEDORES = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "bin")
PLAZO = 1800                 # segundos por ejecución; mantenedor colgado → abortar y limpiar staging
MARCADOR = "VERSION"          # el mantenedor deja aquí la versión que instaló en el staging
MARCADOR_COPIA = "copia-verificada"  # lo que se ejecuta es una copia privada verificada; la ruta original no se ejecuta


def _motor(ident, registro) -> dict:
    return (motores.registro() if registro is None else registro).get(str(ident)) or {}


# Nombres reservados del árbol de versiones: son los enlaces `actual`/`anterior`, nunca una candidata.
# `NOMBRE_SEGURO` los admite, así que se excluyen explícitamente.
_RESERVADOS = frozenset(("actual", "anterior"))


def _seguro(nombre) -> bool:
    nombre = str(nombre or "")
    if nombre in _RESERVADOS:                       # `actual`/`anterior` no son nombres de versión
        return False
    return bool(motores.NOMBRE_SEGURO.fullmatch(nombre)) and ".." not in nombre


def orden(instalada, candidata) -> str:
    if not instalada or not candidata:
        return "desconocido"
    a, b = str(instalada).lstrip("v").split("."), str(candidata).lstrip("v").split(".")
    if len(a) < 2 or len(b) < 2 or not all(p.isdigit() for p in a + b):
        return "igual" if str(instalada) == str(candidata) else "desconocido"
    ta, tb = tuple(map(int, a)), tuple(map(int, b))
    return "igual" if ta == tb else "avance" if tb > ta else "regresion"


def raiz_de(ident, registro=None) -> str | None:
    m = _motor(ident, registro)
    binario = str(m.get("binario") or "")
    if m.get("raiz"):
        return motores.ruta_registro(m["raiz"])
    return motores.ruta_registro(binario.split("/actual/", 1)[0]) if "/actual/" in binario else None


def _enlace(raiz, nombre) -> str | None:
    ruta = os.path.join(raiz, nombre) if raiz else None
    if not ruta or almacenamiento_config.inaccesible(ruta, seguir_final=False):
        return None
    return os.readlink(ruta) if os.path.islink(ruta) else None


def ruta_mantenedor(nombre, *, directorio=None) -> str | None:
    if not _seguro(nombre):
        return None
    ruta = os.path.join(directorio, str(nombre)) if directorio else rutas.orden_propia(str(nombre))
    return ruta if os.path.isfile(ruta) and os.access(ruta, os.X_OK) else None


# Caché de huellas por (ruta, tamaño, mtime_ns, ctime_ns, inodo). `estado()` hashea el mantenedor
# entero en cada consulta; si el archivo no cambia, se reutiliza la huella sin releerlo. La clave
# incluye ctime e inodo además del mtime: una sustitución que conserva tamaño y mtime (ataque
# conocido) cambia el ctime y el inodo, así que la huella se recalcula y el estado en vivo no queda
# obsoleto dentro del mismo proceso.
_HUELLA_CACHE: dict = {}


def huella(ruta) -> str | None:
    if not ruta or almacenamiento_config.inaccesible(ruta):
        return None
    try:
        st = os.stat(ruta)
    except OSError:
        return None
    clave = (ruta, st.st_size, st.st_mtime_ns, st.st_ctime_ns, st.st_ino)
    if clave in _HUELLA_CACHE:
        return _HUELLA_CACHE[clave]
    try:
        with open(ruta, "rb") as f:
            h = hashlib.sha256(f.read()).hexdigest()
    except OSError:
        return None
    _HUELLA_CACHE[clave] = h
    return h


def _esperado(ident, m, identidades_) -> dict:
    """Lo que el lock fija para el mantenedor: sha256 y ruta (ambos obligatorios: sin ellos `estado`
    falla cerrado) y argumentos. La fuente es la entrada versionada del registro de motores
    (`origen`) o la inyección de pruebas `identidades_`."""
    fijada = (identidades_ or {}).get(str(ident)) or {}
    o = m.get("origen") or {}
    sha = fijada.get("sha256") or o.get("actualizador_sha256") or o.get("mantenedor_sha256")
    ruta = fijada.get("ruta") or o.get("mantenedor_ruta")
    args = fijada.get("args") or o.get("mantenedor_args") or []
    return {"sha256": str(sha).lower() if sha else None, "ruta": str(ruta) if ruta else None,
            "args": [str(a) for a in args] if isinstance(args, (list, tuple)) else []}


def identidad(ident, m, *, directorio=None, esperada=None) -> dict:
    """Identidad del mantenedor fijado: ruta canónica (`realpath` seguro) publicada, sha256 y hash del
    lock; `enlace` avisa si el comando encontrado es un enlace simbólico (se rechaza: la identidad se
    fija sobre un binario real)."""
    nombre = str(m.get("actualizador") or (m.get("origen") or {}).get("mantenedor") or "")
    base = {"comando": nombre, "ruta": None, "canonica": None, "sha256": None, "enlace": False,
            "esperada": (esperada or {}).get("sha256"), "motivo": None}
    if not _seguro(nombre):
        base["motivo"] = f"el mantenedor «{nombre or 'sin declarar'}» no es un nombre seguro"
        return base
    ruta = ruta_mantenedor(nombre, directorio=directorio)
    if not ruta:
        base["motivo"] = f"no encuentro un comando fijado ejecutable ({nombre})"
        return base
    enlace = os.path.islink(ruta)
    canonica = almacenamiento_config.realpath_seguro(ruta)
    if not canonica:
        base["motivo"] = "la ruta del mantenedor no se puede resolver con seguridad (montaje que no responde)"
        return base
    sha = huella(ruta)
    if not sha:
        base["motivo"] = "no se puede leer el mantenedor para fijar su sha256"
        return base
    return {**base, "ruta": ruta, "canonica": canonica, "sha256": sha, "enlace": enlace}


def _pin_origen(m, nombre="motor") -> dict | None:
    """La candidata la resuelve (puerta única de pines): `version_fijada_de` y
    `ultima_verificada_de`. Aquí no se duplica su lógica ni se leen etiquetas o commits por cuenta
    propia; un origen sin versión verificada no deja candidata fijable."""
    o = m.get("origen") or {}
    try:
        fijada = motores.version_fijada_de(o, nombre)
        verificada = motores.ultima_verificada_de(o, nombre)
    except motores.SinMotor:
        return None
    valor = fijada or verificada
    if not valor:
        return None
    return {"repo": o.get("repo"), "valor": valor}


def _destino(ident, raiz) -> str | None:
    """Destino local y disponible. Consume la guarda única del producto (`motores.destino_instalable`)
    sobre la raíz de escritura del ciclo (`raiz_de`), no sobre `carpeta(ident)`. La guarda rechaza red,
    confianza no confiable y volumen de red no identificado en un solo sitio, así que aquí no se
    reimplementa el filtro de red: antes se evaluaba `carpeta(ident)`, que en megakernel no es la raíz
    donde el ciclo escribe."""
    if not raiz:
        return "el motor no declara un árbol de versiones en disco"
    # La guarda única del destino es `motores.destino_instalable`; se consume sobre la raíz de
    # escritura (`raiz`). Punto exacto de adaptar si la API de destino cambia.
    if not motores.destino_instalable(raiz):
        return "el destino de los runtimes de este motor no está disponible (volumen ausente, no confiable o de red)"
    return None


def _vetar_candidata(ident, version, motivo, causa="version") -> None:
    """Registra la candidata usando el veto existente de `motores` (`_anotar_malo`, keep-first). Así la
    siguiente pasada la salta (`prueba_fallida`) sin una segunda fuente de veto ni un fichero nuevo.
    `causa` distingue el fallo: «version» veta la versión; «entorno» (plazo agotado, sin ejecutable o
    error de carga) rehabilita en vez de vetar, porque no es culpa de la versión. Best-effort: un
    fallo al anotar no cambia el resultado del ciclo."""
    try:
        motores._anotar_malo(ident, version, motivo=motivo, causa=causa)
    except Exception:
        pass


def _relativo(m) -> str:
    binario = str(m.get("binario") or "")
    return binario.split("/actual/", 1)[1] if "/actual/" in binario else ""


def _binario(raiz, version, m) -> str | None:
    rel = _relativo(m)
    return os.path.join(raiz, str(version), rel) if raiz and version else None


def _piezas(m, raiz, instalada, candidata) -> dict:
    """Staging nuevo y la vuelta atrás. La versión de retorno es la activa (`instalada`): debe existir
    y traer su ejecutable, porque es la que se activa y se humea para probar la restauración."""
    staging_ruta = None
    porque = None
    if not raiz:
        porque = "sin árbol de versiones"
    elif not candidata:
        porque = "sin candidata declarada"
    elif not _seguro(candidata):
        porque = "la candidata no sirve como nombre de carpeta"
    elif almacenamiento_config.inaccesible(raiz):
        porque = "el almacenamiento del runtime no responde"
    else:
        staging_ruta = os.path.join(raiz, f"{candidata}{SUFIGO_STAGING}")
        escribible = rutas.sonda_escritura(raiz)
        if escribible != rutas.SI:
            porque = ("el almacenamiento del runtime no responde" if escribible == rutas.LENTO
                      else "no se puede escribir en el árbol de versiones")
    staging = {"disponible": staging_ruta is not None and porque is None,
               "ruta": staging_ruta, "motivo": porque,
               "residuo": bool(staging_ruta) and os.path.isdir(staging_ruta)}
    ejecutable = _binario(raiz, instalada, m) if instalada else None
    porque_r = None
    if not instalada:
        porque_r = "no hay una versión activa que conservar como vuelta atrás"
    elif not raiz or almacenamiento_config.inaccesible(raiz):
        porque_r = "el almacenamiento del runtime no responde"
    elif not _relativo(m):
        # El registro no declara un ejecutable bajo `/actual/`; el motivo real es ese, no «la versión activa
        # no trae su ejecutable» (que sugiere un fichero ausente, no una declaración rota).
        porque_r = "el registro no declara un ejecutable bajo /actual/ para este motor (sin ejecutable declarado)"
    elif ejecutable and not (os.path.isfile(ejecutable) and os.access(ejecutable, os.X_OK)):
        porque_r = "la versión activa no trae su ejecutable"
    return {"staging": staging, "restauracion": {
        "previa": instalada or None, "ejecutable": ejecutable if instalada and not porque_r else None,
        "motivo": porque_r}}


def _plan(m, cmd, esperada, staging, candidata, instalada, humo) -> dict:
    rel = _relativo(m)
    binario = os.path.join(staging, rel) if staging and rel else None
    # La ruta original del mantenedor NUNCA se ejecuta: `aplicar` ejecuta una copia privada verificada
    # (se crea y hashea al aplicar). `mantenedor` es la FUENTE de esa copia, no lo que se ejecuta: lo
    # ejecutado es la copia (orden[0]); se declara para que el plan no presente la original como comando.
    return {"staging": staging, "mantenedor": cmd["canonica"], "mantenedor_ejecuta": MARCADOR_COPIA,
            "args": esperada["args"],
            "orden": [MARCADOR_COPIA, *esperada["args"], "--staging", staging, "--version", candidata],
            "humo": str(humo) if humo else None,
            "smoke": [binario, "--version"] if binario else None,
            "volver_a": instalada, "plazo": PLAZO}


def estado(ident, *, raiz=None, mantenedor=None, registro=None, identidades_=None, malas=None,
           candidata=None) -> dict:
    """Las seis piezas y los negativos cerrados, sin ejecutar nada. `aplicable` solo en `actualizacion`."""
    m = _motor(ident, registro)
    if m.get("gestion") != "actualizador":
        return {**BASE, "motor": str(ident), "estado": "no_actualizador",
                "motivo": "no es un motor de gestión «actualizador»"}
    # La puerta única de vetos manda (`motivo_sin_automatico`, y `solo_manual` que delega en ella);
    # aquí no hay vetos propios. Un motor que no se actualiza solo queda vetado: no aplicable y su
    # motivo es el del veto.
    veto = motores.motivo_sin_automatico(ident, registro)
    if veto:
        return {**BASE, "motor": str(ident), "nombre": m.get("nombre") or ident,
                "estado": "sin_garantias", "motivo": veto}
    r = raiz_de(ident, registro) if raiz is None else raiz
    instalada = _enlace(r, "actual")
    esperada = _esperado(ident, m, identidades_)
    cmd = identidad(ident, m, directorio=mantenedor, esperada=esperada)
    pin = _pin_origen(m, m.get("nombre") or ident)
    pin_valor = str((pin or {}).get("valor") or "") or None
    valor = str(candidata or pin_valor or "") or None
    humo = m.get("humo") or m.get("humo_modelo") or m.get("humo_fixture")
    piezas = _piezas(m, r, instalada, valor)
    # Con `malas` explícito (las pruebas lo pasan) se usa tal cual; sin él se lee la API
    # normalizada de vetos (`motores.malas`), que normaliza la versión. El fichero MALOS guarda
    # diccionarios y `str(dict)` nunca coincide con la versión: la lectura en bruto no disparaba
    # `prueba_fallida` con datos reales.
    mal = (set(motores.malas(ident)) if malas is None
           else {motores.nombre_version(v) for v in malas})
    valor_norm = motores.nombre_version(valor) if valor else None
    avance = orden(instalada, valor)
    # La ruta del lock se compara LITERAL, sin resolverla: un enlace en esa ruta no coincide con la
    # canónica del binario encontrado. Y un mantenedor que sea enlace se rechaza siempre: la identidad
    # se fija sobre un binario real, nunca sobre un enlace (aunque su contenido sea idéntico).
    cambio = bool((cmd["sha256"] and cmd["esperada"] and cmd["sha256"] != cmd["esperada"])
                  or cmd["enlace"]
                  or (esperada["ruta"] and cmd["canonica"] != esperada["ruta"]))
    datos = {**BASE, "motor": str(ident), "nombre": m.get("nombre") or ident, "instalada": instalada,
             "candidata": valor, "candidata_resuelta": candidata is not None, "pin": pin,
             "raiz": r, "bloqueo": m.get("bloqueo"),
             "comando": {"comando": cmd["comando"], "ruta": cmd["ruta"], "canonica": cmd["canonica"],
                         "sha256": cmd["sha256"], "esperada": cmd["esperada"], "motivo": cmd["motivo"]},
             "smoke": {"declarado": bool(humo),
                       "detalle": str(humo) if humo else "el registro no declara humo para este motor"},
             **piezas}
    for codigo, detalle in (
        # El pin se comprueba primero: sin candidata verificada el motivo es «sin pin», no «sin
        # destino» (la staging «sin candidata declarada» era un síntoma, no la causa).
        ("sin_pin", None if pin else "el origen no declara una versión fijada ni verificada que "
                                     "Brida resuelva; sin pin no hay candidata"),
        ("bloqueado", None if not m.get("bloqueo") else
         "veto de seguridad: " + str((m.get("bloqueo") or {}).get("motivo"))),
        ("sin_destino", _destino(ident, r) or (None if piezas["staging"]["disponible"]
         else piezas["staging"]["motivo"] or "no hay staging escribible")),
        ("sin_herramienta", None if cmd["sha256"] else cmd["motivo"]),
        ("sin_hash", None if not (cmd["sha256"] and not cmd["esperada"])
         else "el lock no fija el sha256 del mantenedor; sin hash no se aplica"),
        ("sin_ruta", None if esperada["ruta"]
         else "el lock no fija la ruta del mantenedor; sin ruta literal la identidad no se puede "
              "verificar (fallo cerrado); la fuente es la entrada versionada del registro"),
        ("identidad_distinta", None if not cambio
         else ("el mantenedor es un enlace simbólico; la identidad se fija sobre un binario real"
               if cmd["enlace"] else
               "el mantenedor cambió fuera del pin del lock (ruta sustituida o binario distinto)")),
        ("identidad_distinta", None if not (candidata and pin_valor and str(candidata) != pin_valor)
         else f"la candidata {candidata} no coincide con el pin del lock ({pin_valor}); "
              "solo se aplica la versión que el pin fija"),
        ("sin_humo", None if humo else datos["smoke"]["detalle"]),
        ("desconocido", None if valor else "no hay versión candidata que comparar con la instalada"),
        ("sin_anterior", None if piezas["restauracion"]["ejecutable"] else piezas["restauracion"]["motivo"]),
        (avance, None if avance not in ("regresion", "desconocido")
         else f"la candidata {valor} no prueba que avance sobre {instalada}; no se aplica"),
        ("prueba_fallida", f"la candidata {valor} ya falló su prueba en este Mac"
         if valor and (valor in mal or valor_norm in mal) else None),
    ):
        if detalle:
            return {**datos, "estado": codigo, "motivo": detalle}
    if avance == "igual":
        return {**datos, "estado": "al_dia"}
    return {**datos, "estado": "actualizacion", "aplicable": True,
            "plan": _plan(m, cmd, esperada, piezas["staging"]["ruta"], valor, instalada, humo)}


def preparar(ident, **kw) -> dict:
    """El plan de actualización (staging, mantenedor fijado, humo, vuelta atrás y plazo). No ejecuta."""
    return estado(ident, **kw)

def aplicar(ident, *, lanzar=None, plazo=PLAZO, raiz=None, mantenedor=None, registro=None,
            identidades_=None, malas=None, candidata=None) -> dict:
    """Ejecuta el ciclo real. Ningún negativo llega a lanzar el mantenedor: el activo queda intacto.

    La activación tiene rollback garantizado: cualquier fallo devuelve `actual` a la versión que
    estaba instalada antes de empezar y retira la candidata y el staging. Si la vuelta atrás misma
    falla, el resultado lo dice (`estado="roto"`) con motivo y nunca se marca al día; ninguna
    excepción de filesystem escapa al llamador."""
    lanzar = lanzar or _lanzar
    sal = estado(ident, raiz=raiz, mantenedor=mantenedor, registro=registro,
                 identidades_=identidades_, malas=malas, candidata=candidata)
    if not sal.get("aplicable"):
        return sal
    m = _motor(ident, registro)
    r = raiz_de(ident, registro) if raiz is None else raiz
    candado = _candado(r)
    if candado is None:
        # Nada se ejecutó (el candado impide el ciclo), así que `ejecutado` es False, como en
        # `identidad_distinta`; el motivo y el código lo dice el CLI (75/EX_TEMPFAIL).
        return {**sal, "ejecutado": False, "estado": "en_marcha", "aplicable": False,
                "motivo": "otro ciclo verificable de este motor está en marcha; no se pisan el "
                          "staging ni el activo"}
    try:
        # La decisión de estado se toma DENTRO del candado. Se recalcula `estado` (y con él la
        # identidad): si otro proceso actualizó entre el estado previo y la entrada al candado, el
        # estado recalculado ya no es `actualizacion` (p. ej. `al_dia`) y el mantenedor no se
        # reejecuta sobre un motor que ya está al día.
        sal = estado(ident, raiz=raiz, mantenedor=mantenedor, registro=registro,
                     identidades_=identidades_, malas=malas, candidata=candidata)
        if not sal.get("aplicable"):
            return sal
        return _ciclo_verificable(m, r, sal, lanzar, plazo)
    finally:
        _soltar(candado)


def _ciclo_verificable(m, r, sal, lanzar, plazo) -> dict:
    """El ciclo real bajo el candado del motor: staging nuevo, mantenedor fijado (copia verificada),
    humo, activación con rollback y vuelta atrás probada. Lo llama `aplicar` con el candado tomado."""
    plan, instalada = sal["plan"], sal["instalada"]
    staging, version = plan["staging"], str(sal["candidata"])
    anterior_original = _enlace(r, "anterior")
    version_dir = os.path.join(r, version)
    _barrar_privados(r)   # residuos de tareas muertas (>1 h)

    def deshacer(motivo: str) -> dict:
        """Abort de la activación: vuelta atrás explícita y sin residuos. El estado se decide por
        `actual`: «roto» solo si no vuelve a la versión previa o si el almacenamiento no responde y
        la vuelta atrás no se puede comprobar; un fallo al deshacer «anterior» se reporta en el
        motivo de un «fallido» con la candidata ya retirada (sin huérfanos)."""
        if almacenamiento_config.inaccesible(r):  # guarda de montaje: un volumen colgado no se toca
            return {**sal, "ejecutado": True, "estado": "roto", "aplicable": False,
                    "motivo": f"{motivo}; y el almacenamiento no responde: la vuelta atrás no se puede comprobar"}
        try:
            _enlazar_atomic(r, "actual", instalada)     # `actual` a la versión previa
        except OSError as exc:
            fallo_actual = f"la vuelta atrás a {instalada} tampoco funciona: {exc}"
        else:
            fallo_actual = None
        # El estado se decide por `actual`, no por la limpieza: si la versión previa quedó activa,
        # la candidata se retira aunque falle «anterior» (sin huérfanos).
        if fallo_actual is None and os.path.realpath(os.path.join(r, "actual")) != os.path.realpath(version_dir):
            shutil.rmtree(version_dir, ignore_errors=True)
        shutil.rmtree(staging, ignore_errors=True)           # el staging nunca queda
        limpieza = None
        try:
            if anterior_original:
                _enlazar_atomic(r, "anterior", anterior_original)
            elif os.path.lexists(os.path.join(r, "anterior")):
                os.unlink(os.path.join(r, "anterior"))      # no había «anterior»: se retira el que añadió el ciclo
        except OSError as exc:
            limpieza = f"no se deshace «anterior»: {exc}"
        if fallo_actual is not None:
            return {**sal, "ejecutado": True, "estado": "roto", "aplicable": False,
                    "motivo": f"{motivo}; y la vuelta atrás tampoco: {fallo_actual}"}
        if limpieza:
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": f"{motivo}; y no se deshace «anterior»: {limpieza}"}
        return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False, "motivo": motivo}

    try:
        # Staging nuevo de verdad: un enlace preexistente se desenlaza (nunca se escribe en su
        # destino); un directorio real se borra. Tras crearlo se verifica que es un directorio real
        # dentro de la raíz, para que el rename y la activación no salgan del árbol del motor. Lo que
        # el mantenedor escriba fuera de la raíz no lo limita este código: en eso se confía el sha
        # fijado en el lock.
        if os.path.lexists(staging):
            if os.path.islink(staging):
                os.unlink(staging)
            else:
                shutil.rmtree(staging, ignore_errors=True)
        os.makedirs(staging, exist_ok=True)
        if not (os.path.isdir(staging) and not os.path.islink(staging)
                and os.path.realpath(staging).startswith(os.path.realpath(r) + os.sep)):
            if os.path.islink(staging):
                os.unlink(staging)                      # desenlazar es seguro; un directorio ajeno no se toca
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": "el staging no es un directorio real dentro de la raíz del motor"}
        # Copia privada verificada: se ejecuta la copia hasheada, nunca la ruta original. Una
        # sustitución del original entre `estado()` y la ejecución no se ejecuta: la copia no
        # coincide con el sha del lock → identidad_distinta con cero ejecuciones.
        copia = _copia_privada(plan["mantenedor"], r, os.path.basename(plan["mantenedor"]))
        try:
            if huella(copia) != (sal["comando"] or {}).get("esperada"):
                shutil.rmtree(staging, ignore_errors=True)   # nada se ejecutó: el staging nunca queda
                return {**sal, "estado": "identidad_distinta", "aplicable": False,
                        "motivo": "el mantenedor fue sustituido entre la comprobación de identidad y "
                                  "la ejecución: la copia privada no coincide con el sha del lock; "
                                  "no se ejecuta nada"}
            res = _ejecutar(lanzar, [copia, *plan["args"], "--staging", staging, "--version", version],
                            plazo)   # el mantenedor fijado (copia verificada), SOLO contra el staging
        finally:
            shutil.rmtree(os.path.dirname(copia), ignore_errors=True)   # la carpeta privada no queda
        if res.get("timeout") or res.get("codigo") != 0:
            shutil.rmtree(staging, ignore_errors=True)
            if res.get("timeout"):
                motivo = "el mantenedor agotó el plazo (colgado); se aborta y se limpia el staging"
            else:
                salida = str(res.get("salida") or "").strip()
                motivo = (f"el mantenedor salió con código {res.get('codigo')}"
                          + (f" ({salida})" if salida else " (sin salida)"))
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False, "motivo": motivo}
        version_staging = None
        marcador = os.path.join(staging, MARCADOR)
        if os.path.isfile(marcador):
            try:
                with open(marcador, encoding="utf-8") as f:
                    version_staging = f.read().strip()
            except (OSError, ValueError) as exc:   # ValueError cubre UnicodeDecodeError (bytes no UTF-8)
                shutil.rmtree(staging, ignore_errors=True)
                return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                        "motivo": f"el marcador VERSION no se puede leer ({exc}); el staging se retira"}
        if version_staging != version:
            shutil.rmtree(staging, ignore_errors=True)
            _vetar_candidata(sal["motor"], version, f"el staging no trae la candidata {version}")
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": f"el staging no trae la candidata {version} (instaló {version_staging or 'nada'})"}
        binario = os.path.join(staging, _relativo(m)) if _relativo(m) else None
        if not binario or not (os.path.isfile(binario) and os.access(binario, os.X_OK)):
            shutil.rmtree(staging, ignore_errors=True)
            # Sin ejecutable no hay binario que probar: fallo del entorno, no de la versión.
            _vetar_candidata(sal["motor"], version, "falta el ejecutable de la candidata", causa="entorno")
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": "el staging quedó a medias: falta el ejecutable de la candidata"}
        ok, detalle, causa = _humo(lanzar, binario, plazo, version)   # humo real en staging, antes de tocar el activo
        if not ok:
            shutil.rmtree(staging, ignore_errors=True)
            _vetar_candidata(sal["motor"], version, detalle, causa=causa)
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": f"el humo de la candidata en staging falló ({detalle})"}
        if os.path.islink(version_dir):
            shutil.rmtree(staging, ignore_errors=True)
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": f"la carpeta de versión {version} es un enlace, no un directorio"}
        # El humo de la candidata se repite justo antes del rename: entre el humo y la activación el
        # staging no puede cambiar sin volver a pasar la prueba.
        ok, detalle, causa = _humo(lanzar, binario, plazo, version)
        if not ok:
            shutil.rmtree(staging, ignore_errors=True)
            _vetar_candidata(sal["motor"], version, detalle, causa=causa)
            return {**sal, "ejecutado": True, "estado": "fallido", "aplicable": False,
                    "motivo": f"el humo de la candidata en staging falló al activar ({detalle})"}
        # ── activación con rollback garantizado: cualquier fallo devuelve `actual` a la versión previa ──
        try:
            if os.path.lexists(version_dir):
                shutil.rmtree(version_dir, ignore_errors=True)
            os.rename(staging, version_dir)             # staging → carpeta de versión
            _enlazar_atomic(r, "anterior", instalada)   # la activa pasa a ser la vuelta atrás
            _enlazar_atomic(r, "actual", version)       # cambio atómico del enlace activo
            _enlazar_atomic(r, "actual", instalada)     # restauración probada: activar la anterior…
        except OSError as exc:
            return deshacer(f"fallo de filesystem durante la activación: {exc}")
        # La candidata se vuelve a probar EN SU RUTA FINAL (tras el rename staging→versión), no solo en
        # staging. Si falla ahí, se registra el veto respetando `causa_final` («version» veta; «entorno»
        # no) y se aborta con vuelta atrás.
        ok_final, detalle_final, causa_final = _humo(lanzar, _binario(r, version, m), plazo, version)
        if not ok_final:
            _vetar_candidata(sal["motor"], version, detalle_final, causa=causa_final)
            return deshacer(f"la candidata {version} falla el humo en su ruta final; se aborta ({detalle_final})")
        ok_vieja, detalle_vieja, _ = _humo(lanzar, _binario(r, instalada, m), plazo, instalada)
        if not ok_vieja:
            return deshacer(f"la vuelta atrás a {instalada} no pasa el humo; se aborta ({detalle_vieja})")
        try:
            _enlazar_atomic(r, "actual", version)       # …y volver a la candidata
        except OSError as exc:
            return deshacer(f"fallo al volver a la candidata {version}: {exc}")
    except OSError as exc:                              # ningún filesystem escapa al llamador
        shutil.rmtree(staging, ignore_errors=True)
        return {**sal, "estado": "fallido", "aplicable": False,
                "motivo": f"fallo de filesystem durante la actualización: {exc}"}
    return {**sal, "ejecutado": True, "estado": "actualizada", "aplicable": False, "al_dia": True,
            "restauracion": {**sal["restauracion"], "probada": True}, "motivo": None}
