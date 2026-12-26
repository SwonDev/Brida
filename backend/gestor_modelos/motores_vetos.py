"""Vetos de versiones: archivo y validación, bloqueo y veto vigente, rehabilitación, huella del backend y pin revertido."""

from __future__ import annotations

import calendar
import contextlib
import hashlib
import json
import os
import re
import time

from . import idioma, rutas, util
from . import decisiones_motores

from .motores_registro import (
    COMMIT,
    INSTALADOS,
    MALOS,
    NOMBRE_SEGURO,
    REVERSIONES_PIN,
    SinMotor,
    VetosIlegibles,
    _pin_coincide,
    _sin_v,
    base_identidad,
    nombre_version,
    pines_dependencias,
    registro,
    resolver,
)
from .motores_destino import _no_responde_enlace, actual_legado, version_instalada


# Nada los retiene: ni un bloqueo del registro, ni un veto, ni un aviso. Es decisión de la persona. Se actualizan
# solos y, si una versión no funciona, vuelven a la anterior sin vetarla. Su gemelo está en `estado.rs`.
SIN_FRENOS = frozenset({"splash"})


def _vetada(version, malos: set, ident: str | None = None) -> bool:
    """¿La versión está vetada, con o sin «v»? El estado la escribe de las dos formas según el motor.

    Con `ident` se aplica además la identidad compuesta: un veto con `paquetes` sobre `c-8db7003` protege la
    identidad desnuda y cualquier identidad de esa base que siga llevando esos paquetes, y deja libre la que ya no
    (`c-8db7003+t2.15`). Así el veto CVE sobre torch 2.8.0 no bloquea la versión reparada."""
    v = str(version or "")
    if any(x in malos for x in (v, _sin_v(v), f"v{_sin_v(v)}")):
        return True
    if not ident or not malos:
        return False
    return any(_aplica_identidad(meta, v, ident) for meta in vetos(ident).values())


def _fuentes_pines(version, ident: str | None) -> list[dict[str, str]]:
    """Los conjuntos de pines que pueden describir una identidad: el que declara su sufijo (`+t2.15` → torch) y el
    del registro para ese motor. Se consultan los dos: un sufijo que promete torch 2.15 mientras el registro sigue
    instalando torch 2.8.0 no acredita nada."""
    fuentes = []
    sufijo = str(version or "")[len(base_identidad(version)) :]
    partes = re.fullmatch(r"\+t(\d+\.\d+)", sufijo)
    if partes:
        fuentes.append({"torch": partes.group(1)})
    if ident:
        fuentes.append(pines_dependencias(registro().get(resolver(ident)) or {}))
    return fuentes


def _aplica_identidad(meta: dict, version: str, ident: str) -> bool:
    """¿Este veto protege esa identidad aunque su cadena no coincida? Solo dentro de la misma base (mismo commit):
    una identidad desnuda queda protegida siempre; una compuesta, mientras alguna fuente (su sufijo o el registro)
    siga fijando los paquetes vetados o nadie acredite con una versión exacta que ya no los lleva."""
    if base_identidad(meta.get("version")) != base_identidad(version):
        return False
    paquetes = meta.get("paquetes")
    if not isinstance(paquetes, dict) or not paquetes:
        return True  # veta la identidad entera, con suffix o sin él
    if not str(version)[len(base_identidad(version)) :]:
        return True  # identidad desnuda: no acredita que ya no lleve esos paquetes
    fuentes = _fuentes_pines(version, ident)
    for paquete, vetada in paquetes.items():
        if any(_pin_coincide(f.get(paquete) or "", vetada) for f in fuentes):
            return True  # alguna fuente sigue fijando el paquete vetado
        if not any(f.get(paquete) for f in fuentes):
            return True  # nadie acredita con una versión exacta que ese paquete ya no es el vetado
    return False


def bloqueo_vigente(ident: str, m: dict | None = None) -> dict | None:
    """El bloqueo del registro para ese motor, o None."""
    ident = resolver(ident)
    m = (registro().get(ident) or {}) if m is None else m
    bloqueo = m.get("bloqueo")
    if not bloqueo or ident in SIN_FRENOS:
        return None
    return bloqueo if isinstance(bloqueo, dict) else {"motivo": str(bloqueo)}


def _version_activa(ident: str) -> str | None:
    try:
        return version_instalada(ident)
    except OSError:
        return None


def veto_vigente(ident: str, version) -> dict | None:
    """Lo que frena esa versión, como {causa, motivo, cves}: «bloqueo» (el motor entero, en el registro), «cve» o la
    causa anotada (un fallo de esa versión), o «ilegible» si no se puede leer qué está vetado. `None` si nada la
    frena. No mira la decisión de la persona: eso lo hace quien ejecuta, nunca quien elige solo."""
    ident = resolver(ident)
    bloqueo = bloqueo_vigente(ident)
    try:
        alcanzan = [meta for meta in vetos(ident).values() if version and _veto_alcanza(meta, version, ident)]
    except VetosIlegibles:
        alcanzan = None
    if bloqueo:   # manda sobre los vetos de la versión, pero sus avisos de seguridad se suman
        cves = [*(bloqueo.get("cves") or []), *(c for meta in alcanzan or [] for c in meta.get("cve") or [])]
        return {"causa": "bloqueo", "motivo": bloqueo.get("motivo"), "cves": list(dict.fromkeys(cves))}
    if alcanzan is None:
        return {"causa": "ilegible", "motivo": None, "cves": []}
    if not alcanzan:
        return None
    meta = next((v for v in alcanzan if v.get("causa") == "cve"), alcanzan[0])
    return {"causa": meta.get("causa") or "desconocida", "motivo": meta.get("motivo"), "cves": list(meta.get("cve") or [])}


def activa_autorizada(ident: str) -> bool:
    """¿La persona decidió usar la versión que está activa pese a su veto? Mientras nada la frene, la decisión queda
    guardada sin efecto y el motor se actualiza solo; si algo vuelve a frenarla, sigue siendo la suya."""
    ident = resolver(ident)
    if not decisiones_motores.de(ident):
        return False
    activa = _version_activa(ident)
    return bool(decisiones_motores.vigente(ident, activa)) and veto_vigente(ident, activa) is not None


def version_decidida(ident: str) -> str | None:
    """La versión frenada que la persona decidió usar y hay que conservar al reparar el motor: la activa o, si se ha
    borrado, la última que quedó instalada."""
    ident = resolver(ident)
    fila = (util.leer_json(INSTALADOS, {}) or {}).get(ident)
    version = _version_activa(ident) or (fila.get("version") if isinstance(fila, dict) else None)
    decidida = decisiones_motores.vigente(ident, version) and veto_vigente(ident, version)
    return version if decidida else None


def _activa_frenada(ident: str) -> bool:
    """¿Un veto impide entregar la versión activa? Ni la decisión de la persona ni un archivo ilegible la frenan."""
    if activa_autorizada(ident):
        return False
    try:
        malos = versiones_malas(ident)
    except VetosIlegibles:
        return False
    activa = _version_activa(ident) if malos else None
    return bool(activa) and _vetada(activa, malos, ident)


def _version_legada(m: dict) -> str | None:
    """Versión del árbol legado cuando su disposición la deja conocer sin ejecutarlo: el enlace «actual» del que
    cuelga `binario_legado` (`actual_legado`). Si el árbol no la declara o no responde, None (no se adivina)."""
    enlace = actual_legado(m)
    if not enlace or _no_responde_enlace(enlace):
        return None
    try:
        version = os.readlink(enlace)
    except OSError:
        return None
    return version if NOMBRE_SEGURO.fullmatch(version) and ".." not in version else None


def _legado_frenado(ident: str, m: dict) -> bool:
    """El binario legado también se somete al veto: por su versión si el árbol la deja conocer y, si no, porque
    cualquier veto del motor impide entregarlo (no se puede demostrar que la versión legada sea buena)."""
    version = _version_legada(m)
    if decisiones_motores.vigente(ident, version):
        return False
    try:
        malos = versiones_malas(ident)
    except VetosIlegibles:
        return False
    if version:
        return _vetada(version, malos, ident)
    return bool(malos)


def _veto_cve(ident: str, version: str) -> dict | None:
    """El veto de seguridad (CVE) de esa identidad, si lo tiene: no se rehabilita ni se reprueba con humo. Con
    identidad compuesta, un veto CVE de la base con `paquetes` alcanza a las identidades que siguen llevando esos
    paquetes y no a las que ya cambiaron de versión."""
    for meta in vetos(ident).values():
        if (
            base_identidad(meta["version"]) == base_identidad(version)
            and _aplica_identidad(meta, str(version), ident)
            and meta.get("causa") == "cve"
        ):
            return meta
    return None


# ── Vetos con causa ──────────────────────────────────────────────────────────────────────────────────────
# `motores-malos.json` guarda una lista por motor. El formato nuevo admite, en la misma lista, objetos {version,
# motivo, fecha, backend, causa}; el lector sigue aceptando las cadenas del formato antiguo para migrar sin perder
# vetos. Solo se anota un fallo de la versión: un fallo del entorno (guarda de ruta, red, disco o un SinMotor antes
# de escribir nada) ni se anota ni condena la versión.
VETO_DIAS = 7


CAUSAS_VETO = ("version", "persona", "entorno", "cve", "desconocida")


_HUELLA_BACKEND: str | None = None


CANDADO_VETOS = rutas.estado("motores-vetos.lock")


MARCADOR_VETOS = rutas.estado("motores-vetos.creado")


FECHA_VETO = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\Z")


@contextlib.contextmanager
def candado_vetos():
    """El mismo cerrojo entre procesos para mutar los vetos y para enlazar la versión activa: la comprobación del
    veto y la activación ocurren en la misma sección crítica, sin ventana entre las dos."""
    with util.cerrojo(CANDADO_VETOS):
        yield


# Lo que instala un motor, repartido en módulos. El gemelo en Rust lleva la misma lista y en el mismo orden.
_MODULOS_MOTORES = (
    "motores.py",
    "motores_registro.py",
    "motores_destino.py",
    "motores_vetos.py",
    "motores_mantenimiento.py",
    "motores_versiones.py",
    "motores_entorno.py",
    "motores_construccion.py",
    "motores_estado.py",
    "motores_instalacion.py",
)


def _componentes_backend() -> list[str]:
    """Todo lo que decide instalar y probar una versión: el registro, el instalador con sus módulos, el humo y los dos
    CLI. Si cambia cualquiera de ellos, una versión vetada se reprueba sin esperar a los siete días."""
    backend = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    return [
        *(os.path.join(backend, "gestor_modelos", nombre) for nombre in _MODULOS_MOTORES),
        os.path.join(backend, "gestor_modelos", "instalar_motor.py"),
        os.path.join(backend, "gestor_modelos", "humo_motores.py"),
        rutas.orden_propia("modelos-control"),
        rutas.orden_propia("motores-registro-actualizar"),
    ]


def huella_backend(componentes: list[str] | None = None) -> str:
    """Huella corta y estable del backend que vetó una versión: el código que contiene la receta de instalación, la
    prueba y los CLI. Cambiarla es la señal para reprobar una versión vetada. Sin red ni estado del usuario.

    `componentes` permite comprobar la huella con archivos de prueba y sin caché; el uso normal cubre los
    componentes de `_componentes_backend()`.
    """
    global _HUELLA_BACKEND
    cachear = componentes is None
    if cachear and _HUELLA_BACKEND is not None:
        return _HUELLA_BACKEND
    if componentes is None:
        componentes = _componentes_backend()
    h = hashlib.sha256()
    for ruta in componentes:
        try:
            with open(ruta, "rb") as f:
                h.update(f.read())
        except OSError:
            continue
    valor = h.hexdigest()[:16]
    if cachear:
        _HUELLA_BACKEND = valor
    return valor


def _meta_veto(entrada) -> dict | None:
    """Una entrada de cualquier época como {version, motivo, fecha, backend, causa}; None si no es válida.
    `_veto_invalido` dice por qué una entrada no vale: aquí no se degrada nada, porque un veto que no se entiende
    tiene que bloquear, no convertirse en uno de versión."""
    if isinstance(entrada, str):
        version = _version_veto(entrada)
        return (
            {"version": version, "motivo": None, "fecha": None, "backend": None, "causa": "desconocida"}
            if version
            else None
        )
    if isinstance(entrada, dict):
        version = _version_veto(entrada.get("version"))
        if not version:
            return None
        extra = {k: entrada[k] for k in ("cve", "paquetes") if isinstance(entrada.get(k), (list, dict))}
        return {
            "version": version,
            "motivo": entrada.get("motivo"),
            "fecha": entrada.get("fecha"),
            "backend": entrada.get("backend"),
            "causa": entrada.get("causa"),
            **extra,
        }
    return None


def _version_veto(valor) -> str:
    """La versión de una entrada de veto, o «» si no es un nombre que pueda ir en una ruta."""
    texto = valor.strip() if isinstance(valor, str) else ""
    return texto if NOMBRE_SEGURO.fullmatch(texto) and ".." not in texto else ""


def _veto_invalido(entrada) -> str | None:
    """Por qué una entrada de veto no valida contra el esquema (None si es válida)."""
    if isinstance(entrada, str):
        return None if _version_veto(entrada) else "no tiene una versión válida"
    if not isinstance(entrada, dict):
        return "no es una cadena ni un objeto"
    if not _version_veto(entrada.get("version")):
        return "no tiene una versión válida"
    if entrada.get("causa") not in CAUSAS_VETO:
        return f"tiene una causa desconocida ({entrada.get('causa')!r})"
    for clave in ("motivo", "backend"):
        if entrada.get(clave) is not None and not isinstance(entrada.get(clave), str):
            return f"tiene «{clave}» que no es texto"
    if entrada.get("fecha") is not None and not (
        isinstance(entrada.get("fecha"), str) and FECHA_VETO.fullmatch(entrada["fecha"])
    ):
        return "tiene una fecha que no es AAAA-MM-DDTHH:MM:SSZ"
    if "cve" in entrada and not (
        isinstance(entrada["cve"], list) and all(isinstance(c, str) and c.strip() for c in entrada["cve"])
    ):
        return "tiene una lista de CVE que no es válida"
    paquetes = entrada.get("paquetes")
    if paquetes is not None and not (
        isinstance(paquetes, dict)
        and all(isinstance(k, str) and k.strip() and isinstance(v, str) and v.strip() for k, v in paquetes.items())
    ):
        return "tiene «paquetes» que no es un objeto de paquete a versión"
    return None


def validar_vetos(datos) -> dict:
    """Valida el documento de vetos contra su esquema y lo devuelve: una lista por motor con cadenas del formato
    antiguo u objetos {version, motivo, fecha, backend, causa, cve, paquetes}. Falla cerrado ante cualquier forma que
    no reconozca: un veto que no se entiende no puede dejar de proteger."""
    if not isinstance(datos, dict):
        raise _vetos_ilegibles("el documento no es un objeto de motor a lista de vetos")
    for ident, crudo in datos.items():
        if not _version_veto(ident):
            raise _vetos_ilegibles(f"«{ident}» no es un identificador de motor válido")
        if not isinstance(crudo, list):
            raise _vetos_ilegibles(f"la lista de vetos de «{ident}» no es una lista")
        for numero, entrada in enumerate(crudo, 1):
            motivo = _veto_invalido(entrada)
            if motivo:
                raise _vetos_ilegibles(f"el veto {numero} de «{ident}» {motivo}")
    return datos


def _vetos_ilegibles(detalle: str) -> VetosIlegibles:
    return VetosIlegibles(
        f"los vetos de motores no son fiables ({MALOS}): {detalle}. "
        "No se activa ni se propone sola ninguna versión; la instalada y la que elija la persona se pueden usar. "
        "Restaura el archivo de vetos desde una copia de seguridad o, para empezar sin vetos, "
        f"borra también {MARCADOR_VETOS}"
    )


def _marcar_vetos() -> None:
    """Deja constancia de que este estado ya tuvo archivo de vetos. Es lo que distingue una ausencia legítima (un
    estado que nunca vetó nada) de un archivo perdido: sin la marca no hay nada que proteger, con ella su ausencia
    es ilegible. Si no se puede escribir, se sigue sin la marca (no se falla por un aviso)."""
    try:
        if not os.path.exists(MARCADOR_VETOS):
            with open(MARCADOR_VETOS, "w", encoding="utf-8") as f:
                f.write(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) + "\n")
    except OSError:
        pass


def _documento_vetos() -> dict:
    """El documento de vetos validado. Ausente habiéndolo tenido, ilegible o fuera de esquema: `VetosIlegibles`.

    Nunca lo crea ni lo reescribe: un documento perdido o corrupto no se sustituye por uno vacío (eso levantaría
    todos los vetos en silencio); solo quien lo escribe (`_anotar_malo`, `_asegurar_vetos`) lo da por bueno."""
    try:
        with open(MALOS, encoding="utf-8") as f:
            datos = validar_vetos(json.load(f))
    except FileNotFoundError as error:
        if os.path.exists(MARCADOR_VETOS):
            raise _vetos_ilegibles("el archivo no existe y este estado ya lo tenía: se ha perdido") from error
        return {}  # un estado que nunca vetó nada: su ausencia es legítima y no hay nada que proteger
    except OSError as error:
        raise _vetos_ilegibles(f"no se puede leer ({error.strerror or error})") from error
    except ValueError as error:
        raise _vetos_ilegibles("no es un JSON válido") from error
    _marcar_vetos()  # un estado antiguo que sí tenía vetos queda marcado desde la primera lectura
    return datos


def _asegurar_vetos() -> None:
    """Deja el archivo de vetos creado (vacío) la primera vez que este estado guarda una instalación: desde entonces,
    su ausencia significa que se ha perdido y las lecturas fallan cerradas. Uno perdido no se repone: un archivo vacío
    levantaría todos los vetos en silencio."""
    if not os.path.exists(MALOS) and not os.path.exists(MARCADOR_VETOS):
        util.guardar_json(MALOS, {})
    _marcar_vetos()


def vetos(ident: str) -> dict[str, dict]:
    """Los vetos de un motor, normalizados y por versión. Acepta el formato antiguo de lista de cadenas. Falla
    cerrado (VetosIlegibles) si el archivo no es legible o no valida: es la única fuente de qué no puede arrancar."""
    if ident in SIN_FRENOS:   # los que guardó una Brida anterior ya no cuentan
        return {}
    crudo = _documento_vetos().get(ident) or []
    res = {}
    for entrada in crudo if isinstance(crudo, list) else []:
        meta = _meta_veto(entrada)
        if meta:
            res[meta["version"]] = meta
    return res


def versiones_malas(ident: str) -> set[str]:
    """Las versiones vetadas de un motor, con o sin «v»: es lo que el canal no debe ofrecer."""
    return set(vetos(ident))


def malas(ident: str) -> dict[str, str | None]:
    """Versiones anotadas como malas de un motor, cada una con el motivo por el que falló (None si no consta).
    Deriva de los vetos (una sola fuente de verdad); la clave se normaliza a la forma canónica."""
    return {nombre_version(meta["version"]): meta.get("motivo") for meta in vetos(ident).values()}


def _epoch(fecha) -> float | None:
    try:
        return float(calendar.timegm(time.strptime(str(fecha), "%Y-%m-%dT%H:%M:%SZ")))
    except (ValueError, TypeError, OverflowError):
        return None


def _auditar_rehabilitacion(ident: str, version: str, motivo: str, automatica: bool) -> None:
    """Deja rastro en `estado.json` de cada veto retirado: qué versión, cuándo, por qué y con qué backend."""
    ruta = rutas.estado("estado.json")
    with util.cerrojo(ruta + ".lock"):
        datos = util.leer_json(ruta, {}) or {}
        fila = datos.get(ident) if isinstance(datos.get(ident), dict) else {}
        historial = [h for h in (fila.get("rehabilitaciones") or []) if isinstance(h, dict)][-9:]
        historial.append(
            {
                "version": version,
                "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "motivo": motivo,
                "automatica": bool(automatica),
                "backend": huella_backend(),
            }
        )
        datos[ident] = {**fila, "rehabilitaciones": historial}
        util.guardar_json(ruta, datos)


def _veto_alcanza(meta: dict, version: str, ident: str) -> bool:
    """¿Ese veto protege esa identidad? Con o sin «v», y con identidad compuesta: el veto de una base con
    `paquetes` sigue protegiendo a la identidad que todavía los lleva."""
    v = str(version or "")
    if meta.get("version") in (v, _sin_v(v), f"v{_sin_v(v)}"):
        return True
    return _aplica_identidad(meta, v, ident)


def _rehabilitar(ident: str, version: str, motivo: str, automatica: bool, *, candado: bool) -> dict:
    """Retira el veto y lo audita. Con `candado` toma el cerrojo común; quien ya lo tiene lo pide sin él (flock no es
    reentrante y un segundo cerrojo sobre el mismo archivo se bloquearía a sí mismo).

    Se retiran los vetos que alcanzan esa identidad (con o sin «v», y los de su base que la siguen protegiendo) y
    NUNCA uno de seguridad: un veto `cve` no se rehabilita por ninguna vía automática, tampoco si aparece entre la
    comprobación y esta retirada."""
    if candado:
        with candado_vetos():
            return _rehabilitar(ident, version, motivo, automatica, candado=False)
    d = _documento_vetos()
    entradas = [e for e in (d.get(ident) or []) if _meta_veto(e)] if isinstance(d.get(ident), list) else []
    quedan = [
        e
        for e in entradas
        if (_meta_veto(e) or {}).get("causa") == "cve" or not _veto_alcanza(_meta_veto(e) or {}, version, ident)
    ]
    retirada = len(quedan) != len(entradas)
    if retirada:
        if quedan:
            d[ident] = quedan
        else:
            d.pop(ident, None)
        util.guardar_json(MALOS, d)
        _marcar_vetos()
        _auditar_rehabilitacion(ident, version, motivo, automatica)
        # La reversión del pin existía por ese fallo; rehabilitada la versión, vuelve a mandar el registro.
        desde = _reversion_de(ident).get("desde")
        if isinstance(desde, str) and base_identidad(version) == f"c-{desde[:7]}":
            restaurar_pin(ident)
    return {"version": version, "rehabilitada": retirada, "motivo": motivo, "automatica": bool(automatica)}


def rehabilitar_version(ident: str, version: str, *, motivo: str, automatica: bool = False) -> dict:
    """Quita un veto de versión y lo audita. Idempotente. No reinstala nada: solo vuelve a permitir la versión.
    La mutación va bajo el candado común de vetos y revalida el documento: nunca reescribe uno ilegible."""
    motivo = str(motivo or "").strip()
    if not motivo:
        raise SinMotor("rehabilitar una versión exige un motivo documentado")
    with candado_vetos():
        if _veto_cve(ident, version):
            raise SinMotor(f"{ident} {version}: el veto es de seguridad (CVE) y no se rehabilita; actualiza el motor")
        return _rehabilitar(ident, version, motivo, automatica, candado=False)


def vetos_vencidos(ident: str, *, ahora: float | None = None) -> list[dict]:
    """Vetos que toca reprobar: cambió el backend que los puso o han pasado `VETO_DIAS`. Un veto del formato antiguo
    (sin fecha ni backend) se considera vencido: es la vía para recuperar lo que vetó una versión anterior."""
    ahora = time.time() if ahora is None else ahora
    actual = huella_backend()
    res = []
    for meta in vetos(ident).values():
        if meta.get("causa") == "cve":
            continue  # un veto de seguridad no se reintenta ni caduca: solo lo retira una versión nueva
        fecha = _epoch(meta.get("fecha"))
        cambio_backend = meta.get("backend") not in (None, actual)
        dias = None if fecha is None else (ahora - fecha) / 86400
        # reloj: una versión que falló sigue vetada
        if meta.get("backend") is None or cambio_backend or fecha is None or dias >= VETO_DIAS:
            res.append(
                {
                    **meta,
                    "dias": None if dias is None else round(dias, 1),
                    "motivo_reprueba": "cambió la versión del servicio local"
                    if cambio_backend
                    else "pasaron 7 días o el veto es del formato antiguo",
                }
            )
    return res


def _anotar_malo(ident: str, version: str, motivo: str | None = None, causa: str = "version") -> None:
    """Anota una versión vetada con su causa. Un fallo del entorno no es un veto de versión: si existía, se retira.
    La mutación va bajo el candado común de vetos, para no perder entradas de otros procesos ni de otros motores.
    `v1.2.3`, `1.2.3` y `V1.2.3` son la misma versión; se anota una sola vez y se conserva la primera."""
    if ident in SIN_FRENOS:
        return
    if causa not in CAUSAS_VETO:
        causa = "version"
    with candado_vetos():
        if causa == "entorno":
            try:
                _rehabilitar(ident, version, "el fallo fue del entorno, no de la versión", True, candado=False)
            except SinMotor:
                pass
            return
        d = _documento_vetos()  # ilegible o perdido: se falla cerrado en vez de escribir encima
        entradas = [_meta_veto(e) for e in (d.get(ident) or []) if _meta_veto(e)] if isinstance(d.get(ident), list) else []
        canonica = nombre_version(version)
        previas = [e for e in entradas if nombre_version((_meta_veto(e) or {}).get("version") or "") == canonica]
        if any((_meta_veto(e) or {}).get("causa") == "cve" for e in previas) and causa != "cve":
            return  # un veto de seguridad no se degrada a uno normal
        if previas:
            # keep-first: la versión ya está anotada en cualquier forma; no se duplica ni se reemplaza.
            if causa == "persona":
                # el veto de la persona manda: se guarda su causa más reciente sin duplicar la entrada.
                previas[0]["motivo"] = str(motivo or "la prueba de humo no pasó")[:300]
                previas[0]["causa"] = causa
            else:
                # volvió a fallar con este backend: sin renovarlo, el veto seguía vencido y se reprobaba cada hora.
                previas[0]["backend"] = huella_backend()
            previas[0]["fecha"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            d[ident] = entradas
            util.guardar_json(MALOS, d)
            _marcar_vetos()
            return
        entradas.append(
            {
                "version": version,  # etiqueta cruda; `vetos`/`malas` la normalizan al leer
                "motivo": str(motivo or "la prueba de humo no pasó")[:300],
                "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "backend": huella_backend(),
                "causa": causa,
            }
        )
        d[ident] = entradas
        util.guardar_json(MALOS, d)
        _marcar_vetos()


def vetar_version(ident: str, version: str, motivo: str, *, causa: str = "version") -> None:
    """Esa versión falló en este Mac o la persona la dejó: el actualizador propio de ese motor no la repone solo."""
    _anotar_malo(ident, version, motivo, causa)


def desvetar_probada(ident: str, version: str) -> None:
    """La persona pidió una versión vetada y ha pasado la prueba: el veto sobra. Uno de seguridad se queda."""
    if version_frenada(ident, version):
        with contextlib.suppress(SinMotor):
            rehabilitar_version(ident, version, motivo="pasó la prueba")


def version_frenada(ident: str, version: str) -> str | None:
    """Por qué lo automático no instala esa versión de un motor con actualizador propio, o None. A diferencia de
    `veto_vigente`, no cuenta el bloqueo del motor entero: levantarlo es trabajo de ese actualizador."""
    ident = resolver(ident)
    try:
        frenan = [meta for meta in vetos(ident).values() if _veto_alcanza(meta, version, ident)]
    except VetosIlegibles as error:
        return str(error)
    return next((str(meta.get("motivo") or idioma.texto("motivo_bloqueado")) for meta in frenan), None)


def _reversion_de(ident: str) -> dict:
    """La reversión de pin anotada para `ident`, o un diccionario vacío si no la hay o el archivo no tiene forma."""
    datos = util.leer_json(REVERSIONES_PIN, {})
    entrada = datos.get(ident) if isinstance(datos, dict) else None
    return entrada if isinstance(entrada, dict) else {}


def pin_revertido(ident: str) -> str | None:
    """Commit fijado al que vuelve el canal de `ident` tras un humo fallido, o ``None`` si no hay reversión.

    Solo para orígenes `github-commit`. Lo escribe `revertir_pin` y lo aplica `_commit_fijado` al resolver el canal.
    """
    commit = _reversion_de(ident).get("commit")
    return commit.lower() if isinstance(commit, str) and COMMIT.fullmatch(commit.lower()) else None


def revertir_pin(ident: str, commit_malo: str, commit_anterior: str, motivo: str) -> bool:
    """Deja anotado que el pin de `ident` vuelve de `commit_malo` a `commit_anterior` porque el humo falló.

    `motores.json` es un recurso del paquete y no se reescribe en caliente: la reversión vive en el estado del
    usuario y `_commit_fijado` la aplica al ofrecer el canal. Además, el commit malo se anota en `motores-malos.json`
    para que una reversión futura del estado no lo reintente sin querer. Idempotente y sin tocar el registro.
    Devuelve ``True`` si la reversión quedó guardada.
    """
    origen_actual = ((registro().get(ident) or {}).get("origen") or {}).get("commit")
    if not isinstance(commit_anterior, str) or not COMMIT.fullmatch(commit_anterior.lower()):
        return False
    if isinstance(commit_malo, str) and COMMIT.fullmatch(commit_malo.lower()):
        _anotar_malo(ident, f"c-{commit_malo.lower()[:7]}", motivo)
    datos = util.leer_json(REVERSIONES_PIN, {}) or {}
    if not isinstance(datos, dict):
        datos = {}
    datos[ident] = {
        "commit": commit_anterior.lower(),
        "revertido": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "desde": (commit_malo.lower() if isinstance(commit_malo, str) else None),
        "motivo": str(motivo or "")[:300],
        "pin_del_registro": origen_actual.lower() if isinstance(origen_actual, str) else None,
    }
    util.guardar_json(REVERSIONES_PIN, datos)
    return True


def restaurar_pin(ident: str) -> bool:
    """Retira la reversión de `ident` (vuelve a mandar el pin del registro). Devuelve ``True`` si la quitó."""
    datos = util.leer_json(REVERSIONES_PIN, {}) or {}
    if not isinstance(datos, dict) or ident not in datos:
        return False
    datos.pop(ident, None)
    util.guardar_json(REVERSIONES_PIN, datos)
    return True
