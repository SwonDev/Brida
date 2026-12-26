"""Estado y activación de motores: binario disponible, instalado, candidatos, frenos y enlaces de versión."""

from __future__ import annotations

import contextlib
import contextvars
import hashlib
import os

from . import idioma, rutas, util
from . import decisiones_motores

from .motores_registro import (
    INSTALADOS,
    PREFERENCIA,
    SinMotor,
    _instalable_spec,
    base_identidad,
    es_posterior,
    lleva_entorno,
    registro,
    resolver,
    ruta_registro,
)
from .motores_destino import _accesible, _no_responde, carpeta, destino_runtime_disponible, version_instalada
from .motores_vetos import (
    SIN_FRENOS,
    _activa_frenada,
    _aplica_identidad,
    _legado_frenado,
    _version_activa,
    _veto_cve,
    activa_autorizada,
    bloqueo_vigente,
    candado_vetos,
    veto_vigente,
    vetos,
)
from .motores_versiones import _versiones_instaladas


# La versión que se está probando antes de activarla, solo para el hilo que la prueba: quien genera a la vez usa la activa.
_EN_PRUEBA: contextvars.ContextVar[tuple[str, str] | None] = contextvars.ContextVar("motor_en_prueba", default=None)


@contextlib.contextmanager
def en_prueba(ident: str, ruta: str):
    """Mientras dure, `binario` y `raiz_en_uso` de ese motor son los de la versión que se prueba."""
    ficha = _EN_PRUEBA.set((resolver(ident), ruta))
    try:
        yield
    finally:
        _EN_PRUEBA.reset(ficha)


def raiz_en_uso(ident: str) -> str:
    """La carpeta de la versión con la que trabaja el motor."""
    en_prueba_ = _EN_PRUEBA.get()
    relativo = str((registro().get(resolver(ident)) or {}).get("binario") or "")
    if en_prueba_ and en_prueba_[0] == resolver(ident) and en_prueba_[1].endswith("/" + relativo):
        return os.path.realpath(en_prueba_[1][: -len(relativo) - 1])
    return os.path.realpath(os.path.join(carpeta(ident), "actual"))


def binario(ident: str) -> str | None:
    """Ruta del ejecutable del motor si está instalado, o None. Un motor bloqueado o con la versión activa vetada no
    entrega su binario, salvo que la persona haya decidido usar esa versión. Un archivo de vetos ilegible no retira
    lo que ya estaba instalado: solo frena lo automático."""
    ident = resolver(ident)
    if (en_prueba_ := _EN_PRUEBA.get()) and en_prueba_[0] == ident:
        return en_prueba_[1]
    m = registro().get(ident) or {}
    if bloqueo_vigente(ident, m) and not activa_autorizada(ident):
        return None
    if m.get("gestion") in ("actualizador", "servicio"):  # Los servicios existentes, por su ruta
        ruta = ruta_registro(m.get("binario"))
    elif m.get("gestion") == "registro":
        if not destino_runtime_disponible(ident):  # el destino real no está (volumen no montado): no se ejecuta
            return None
        if _activa_frenada(ident):
            return None  # una versión vetada no puede seguir arrancando
        ruta = os.path.join(carpeta(ident), "actual", m.get("binario") or "")
        if _no_responde(ruta):
            return None
        if not (os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI) and m.get("binario_legado"):
            # Mientras siga el árbol del actualizador antiguo, el gestor lo sigue usando (altas nuevas y
            # Autopiloto conservan su comportamiento); cuando se retire, manda el binario del registro.
            if _legado_frenado(ident, m):
                return None
            ruta = ruta_registro(m["binario_legado"])
    else:
        return None
    if not _accesible(ruta):
        return None
    return ruta if os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI else None


def binario_activo(ident: str) -> str | None:
    """Ejecutable que deben usar los servidores: el de la versión activa del registro, si existe y es ejecutable. El
    árbol legado (`binario_legado`) responde si no hay versión activa o si su binario no es ejecutable, igual que
    `binario`. Con el volumen de datos desmontado, su registro no devuelve ruta. Los bloqueos, los vetos y la
    decisión de la persona cuentan igual que en `binario`, también por la vía legada."""
    ident = resolver(ident)
    m = registro().get(ident) or {}
    if bloqueo_vigente(ident, m) and not activa_autorizada(ident):
        return None
    if m.get("gestion") == "registro" and m.get("binario"):
        ruta = binario_instalado(ident, m, os.path.join(carpeta(ident), "actual"))
        if _no_responde(ruta):
            return None  # antes de `version_instalada`, que leería su enlace «actual»
        if version_instalada(ident):
            if not destino_runtime_disponible(ident):
                return None
            if _activa_frenada(ident):
                return None  # una versión vetada no puede seguir arrancando
            if os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI:
                return ruta
    legado = m.get("binario_legado")
    if legado:
        if m.get("gestion") == "registro" and _legado_frenado(ident, m):
            return None
        return ruta_registro(legado)
    return None


ARRANQUES = rutas.estado("motores-arranque.json")


def programa(ident: str) -> str | None:
    """El ejecutable que abre Brida para ese motor, esté o no y se pueda usar o no."""
    m = registro().get(resolver(ident)) or {}
    if not m.get("binario"):
        return None
    if m.get("gestion") != "registro":
        return ruta_registro(m["binario"])
    propio = binario_instalado(ident, m, os.path.join(carpeta(ident), "actual"))
    legado = ruta_registro(m["binario_legado"]) if m.get("binario_legado") else None
    return legado if legado and not _no_responde(propio) and not os.path.isfile(propio) and _accesible(legado) else propio


def _identidad(ruta: str) -> list | None:
    """Con qué programa exacto se hizo una comprobación: si se cambia, aquella deja de valer."""
    estado, info = rutas.stat_acotado(ruta)
    return [os.path.realpath(ruta), info.st_ino, info.st_size, info.st_mtime_ns] if estado == rutas.SI and info else None


def anotar_arranques(vistos: dict[str, bool]) -> None:
    """Guarda qué motores no arrancan, con el programa con el que se probó. Lo que ya no falla se olvida."""
    fallan = {i: ident for i, arranca in vistos.items() if not arranca and (ruta := programa(i)) and (ident := _identidad(ruta))}
    if fallan != (util.leer_json(ARRANQUES, {}) or {}):
        util.guardar_json(ARRANQUES, fallan, 0o600)


def estado_programa(ident: str) -> str:
    """Si el motor está: `instalado` si está su programa y no consta que no arranque; `a_medias` si solo quedan su carpeta o su
    enlace; `danado` si al abrirlo falla; `no_se_sabe` si su disco no contesta; si no, `no_instalado`. No mira si está bloqueado:
    uno que Brida no usa por un fallo conocido sigue estando."""
    from . import pesos_estado as p
    ident = resolver(ident)
    ruta = programa(ident)
    if ruta is None:
        return p.NO_INSTALADO
    if _no_responde(ruta):
        return p.NO_SE_SABE
    if not (os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI):
        return p.A_MEDIAS if version_instalada(ident) else p.NO_INSTALADO
    return p.DANADO if (util.leer_json(ARRANQUES, {}) or {}).get(ident) == _identidad(ruta) else p.INSTALADO


def instalado(ident: str) -> bool:
    """Si se puede usar: está su programa, no consta que no arranque y nada lo frena."""
    ident = resolver(ident)
    m = registro().get(ident) or {}
    if m.get("gestion") == "conocido":
        return False
    if os.path.exists(ARRANQUES) and estado_programa(ident) == "danado":
        return False
    if m.get("gestion") == "servicio":  # El binario y, si lo declara, su archivo principal
        principal = m.get("principal")
        if _no_responde(ruta_registro(m.get("binario"))) or (principal and _no_responde(ruta_registro(principal))):
            return False
        return os.path.isfile(ruta_registro(m.get("binario"))) and (
            not principal or os.path.isfile(ruta_registro(principal))
        )
    try:
        b = binario(ident)
    except Exception:  # noqa: BLE001
        return False
    return bool(b) and os.path.exists(os.path.expanduser(b))


def para_modalidad(modalidad: str, base: str | None = None, subtipo: str | None = None) -> dict:
    """El motor para una modalidad (y, en imagen o vídeo, la familia del modelo base; en voz, el subtipo: tts, stt,
    stt-lotes, tiempo_real, clonacion o conversion). El primero instalado de la preferencia; si no hay ninguno, el
    primero de la lista con `instalado: false`. Sin candidatos, id null.

    La elección automática prefiere un motor sin avisos de seguridad y sin un veto que la persona haya levantado a
    mano cuando hay alternativa equivalente; el orden declarado se conserva como desempate."""
    guardados = util.leer_json(INSTALADOS, {})
    con_avisos = {k for k, v in guardados.items()
                  if k not in SIN_FRENOS and isinstance(v, dict) and v.get("avisos")} if isinstance(
        guardados, dict
    ) else set()
    clave = modalidad
    if modalidad == "audio_voz" and subtipo:
        clave = f"audio_voz-{subtipo}"
    b = str(base or "").lower()
    if modalidad == "imagen" and "flux" in b:
        clave = "imagen-flux"
    elif modalidad == "video" and ("fasth3" in b or "fast h3" in b):
        clave = "video-fasth3"
    elif modalidad == "musica" and b == "comfyui":  # YuE2 y ACE-Step 1.5 por ComfyUI
        clave = "musica-comfyui"
    lista = [m for m in PREFERENCIA.get(clave, []) if m in registro()]
    lista.sort(key=lambda m: m in con_avisos or activa_autorizada(m))
    for m in lista:
        if instalado(m):
            return {
                "id": m,
                "instalado": True,
                "instalable": _instalable_spec(registro()[m]),
                "modalidad": modalidad,
                "motivo": None,
            }
    if lista:
        preferido = registro()[lista[0]]
        puede = _instalable_spec(preferido)
        return {
            "id": lista[0],
            "instalado": False,
            "instalable": puede,
            "modalidad": modalidad,
            "motivo": idioma.texto(
                "motor_preferido", modalidad=idioma.nombre_modalidad(modalidad),
                nombre=preferido.get("nombre", lista[0]),
            ) + ("" if puede else idioma.texto("motor_no_instalable")),
        }
    return {
        "id": None,
        "instalado": None,
        "instalable": False,
        "modalidad": modalidad,
        "motivo": idioma.texto("sin_motor", modalidad=idioma.nombre_modalidad(modalidad)),
    }


def candidatos(formato: str, tipo: str) -> list[tuple[str, dict, bool]]:
    """(id, entrada, instalado) de los motores que sirven `formato`, instalados primero. Los «conocidos» sin
    adaptador no son candidatos: instalarlos no serviría de nada hasta tener cómo arrancarlos."""
    res = []
    for ident, m in registro().items():
        if m.get("tipo") == tipo and formato in (m.get("formatos") or []) and m.get("gestion") != "conocido":
            res.append((ident, m, binario(ident) is not None))
    return sorted(res, key=lambda t: (not t[2], t[0]))


def deshacer_decision(ident: str, version: str) -> dict:
    """Retira la decisión de usar esa versión. Si era la activa y su veto sigue en pie, vuelve a la última buena que
    haya en disco; sin ninguna, el motor queda parado hasta que se instale otra."""
    ident = resolver(ident)
    m = registro().get(ident) or {}
    with candado_vetos():
        if not decisiones_motores.retirar(ident, version):
            raise SinMotor(idioma.texto("motor_sin_decision", nombre=m.get("nombre") or ident, version=version))
        activa = _version_activa(ident)
        vuelve_a = None
        if decisiones_motores.clave(activa) == decisiones_motores.clave(version) and veto_vigente(ident, activa):
            vuelve_a = _version_de_vuelta(ident, m, activa)
            if m.get("gestion") == "registro" and vuelve_a:
                _enlazar(ident, vuelve_a)
                _anotar_vuelta(ident, vuelve_a)
    return {"motor": ident, "version": version, "retirada": True, "activa": _version_activa(ident),
            "usable": instalado(ident)}


def _anotar_vuelta(ident: str, version: str) -> None:
    """El estado del registro pasa a hablar de la versión a la que se vuelve. Los avisos, el sha256 y el commit eran
    de la retirada: se quitan en vez de atribuírselos a otra."""
    inst = util.leer_json(INSTALADOS, {}) or {}
    if isinstance(inst.get(ident), dict):
        de_la_retirada = ("avisos", "avisos_detalle", "avisos_revision_s", "sha256", "commit", "origen", "prueba",
                          "fecha")
        inst[ident] = {**{k: v for k, v in inst[ident].items() if k not in de_la_retirada}, "version": version}
        util.guardar_json(INSTALADOS, inst)


def _version_de_vuelta(ident: str, m: dict, excluir: str) -> str | None:
    """La última versión propia que sigue en disco y a la que nada frena."""
    if m.get("gestion") != "registro":
        return None
    return next((v for v in _versiones_instaladas(ident) if v != excluir and veto_vigente(ident, v) is None
                 and os.path.isfile(binario_instalado(ident, m, os.path.join(carpeta(ident), v)))), None)


def frenos(ident: str, reg: dict | None = None) -> list[dict]:
    """Lo que la ficha de un motor explica y deja decidir: su bloqueo, sus versiones vetadas y las que la persona ya
    decidió usar. Cada fila es {version, causa, motivo, cves, decidida, ofrecible}; `version` es None cuando el freno
    es del motor entero. Las vetadas anteriores a la activa no aportan nada y no salen."""
    ident = resolver(ident)
    m = (reg or registro()).get(ident) or {}
    decididas = decisiones_motores.de(ident)
    activa = _version_activa(ident)
    ofrecible = _instalable_spec({**m, "bloqueo": None})
    filas = []
    for v, d in sorted(decididas.items()):
        # Manda lo que la frena hoy: puede haber aparecido un aviso de seguridad después de decidirlo.
        freno = veto_vigente(ident, v)
        if freno is None:
            continue
        if freno["causa"] == "ilegible":
            freno = {"causa": d.get("causa") or "desconocida", "motivo": d.get("motivo"), "cves": list(d.get("cves") or [])}
        filas.append({"version": v, **freno, "decidida": True, "ofrecible": False})
    general = veto_vigente(ident, None)
    if general and not activa_autorizada(ident):
        filas.append({"version": None, **general, "decidida": False, "ofrecible": ofrecible})
    if general:
        return filas
    for meta in vetos(ident).values():
        version = meta["version"]
        if decisiones_motores.clave(version) in decididas or (
                version != activa and activa and es_posterior(version, activa) is False):
            continue
        filas.append({"version": version, **(veto_vigente(ident, version) or {}), "decidida": False,
                      "ofrecible": ofrecible})
    return filas


def anotar_propuesta_ausente(ident: str, version: str, motivo: str | None = None) -> None:
    """Persiste en `estado.json` la propuesta de un motor ausente, tenga humo o no. Sin esto, la rama que espera
    al instalador se perdía al terminar la pasada y no quedaba visible como estado durable."""
    import motores_prueba

    motores_prueba.anotar_estado(ident, ausente_propuesta=version, ausente_motivo=motivo or "autorizada")


def ausentes_necesarios(*, catalogo: dict | None = None, instalados: dict | None = None, fuente=None) -> list[dict]:
    """Motores del registro que el usuario ya tenía (memoria de `motores-instalados.json`, la misma regla que el
    reconciliador) o que el perfil del Mac marca con `requerido`/`necesario`, y que hoy faltan. Sin red: solo
    propone instalar.

    El actualizador no debe saltarse un motor ausente que alguien pidió; esta lista es lo que se propone, y la
    instalación la decide su política firmada (nunca se salta la confirmación). Con `fuente` (la consulta del canal)
    cada fila lleva además `propuesta` con la versión que se instalaría; sin ella no se hace red."""
    reg = catalogo if catalogo is not None else registro()
    memoria = instalados if isinstance(instalados, dict) else (util.leer_json(INSTALADOS, {}) or {})
    res = []
    for ident, m in reg.items():
        if not isinstance(m, dict) or m.get("gestion") != "registro" or not _instalable_spec(m):
            continue
        if m.get("desinstalado"):
            continue
        recordado = ident in memoria
        requerido = bool(m.get("requerido") or m.get("necesario"))
        if not (recordado or requerido) or instalado(ident):
            continue
        fila = {
            "id": ident,
            "nombre": m.get("nombre") or ident,
            "accion": "instalar",
            "motivo": "el usuario ya lo tenía instalado" if recordado else "el perfil del Mac lo marca como necesario",
        }
        if fuente is not None:
            try:
                fila["propuesta"] = dict(fuente(ident))
            except Exception as e:  # noqa: BLE001
                fila["propuesta"], fila["error"] = None, str(e)[:200]
        res.append(fila)
    return res


def _enlazar(ident: str, version: str) -> None:
    apuntar_actual(carpeta(ident), version)


def apuntar_actual(base: str, version: str) -> None:
    """Cambia el enlace «actual» de `base` por `version` y guarda el anterior. El enlace nuevo se prepara ANTES de tocar
    nada: si algo falla a medias, «actual» y «anterior» se quedan como estaban y no queda temporal propio."""
    actual = os.path.join(base, "actual")
    tmp = os.path.join(base, ".actual.tmp")
    if os.path.lexists(tmp):
        os.unlink(tmp)
    os.symlink(version, tmp)
    try:
        if os.path.islink(actual) and os.readlink(actual) != version:
            anterior_tmp = os.path.join(base, ".anterior.tmp")
            if os.path.lexists(anterior_tmp):
                os.unlink(anterior_tmp)
            os.symlink(os.readlink(actual), anterior_tmp)
            os.replace(anterior_tmp, os.path.join(base, "anterior"))
        os.replace(tmp, actual)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def _meta_propio(ident: str, version: str) -> dict | None:
    """El veto que no es de seguridad y alcanza a esa identidad, o None. Es el estado que se compara antes y después
    del humo para detectar un veto que aparezca mientras se instala."""
    for meta in vetos(ident).values():
        if (
            base_identidad(meta["version"]) == base_identidad(version)
            and meta.get("causa") != "cve"
            and _aplica_identidad(meta, str(version), ident)
        ):
            return meta
    return None


def _archivos_identidad(m: dict) -> list[str]:
    """Rutas relativas a la carpeta de la versión que forman la identidad probada: el ejecutable que se lanza y,
    cuando el humo arranca un entorno de Python, su intérprete y su punto de entrada. No el árbol entero: el resto
    de la versión no decide lo que se probó."""
    origen = m.get("origen") or {}
    rutas = [str(m.get("binario") or "")]
    if lleva_entorno(origen):
        rutas.append(os.path.join(".venv", "bin", "python"))
        ayuda = origen.get("ayuda")
        rutas += [a for a in (ayuda if isinstance(ayuda, list) else []) if isinstance(a, str) and a.endswith(".py")]
        if isinstance(m.get("principal"), str):
            rutas.append(m["principal"])
    return list(dict.fromkeys(r for r in rutas if r))


def _digest_archivo(ruta: str) -> str | None:
    """SHA-256 del contenido de un archivo, leído en bloques de 1 MiB (nunca entero en memoria); None si no se
    puede leer."""
    h = hashlib.sha256()
    try:
        with open(ruta, "rb") as f:
            for bloque in iter(lambda: f.read(1 << 20), b""):
                h.update(bloque)
    except OSError:
        return None
    return h.hexdigest()


def _huella_destino(ident: str, version: str) -> dict:
    """Identidad resuelta del destino que se va a activar: el realpath de su carpeta, el inodo, tamaño y mtime del
    binario instalado y el SHA-256 de los archivos que forman la identidad probada.

    Los metadatos no bastan: un proceso con escritura sobre el runtime puede cambiar el contenido del ejecutable y
    restaurar tamaño y fecha, y la comparación seguiría aceptando el destino. Si algo cambia entre la comprobación
    del veto y el enlace, la activación falla cerrada."""
    m = registro().get(resolver(ident)) or {}
    real = rutas.realpath_acotado(os.path.join(carpeta(ident), version))
    if real is None:
        raise SinMotor(
            f"{m.get('nombre', ident)} {version}: no se puede leer el binario del destino "
            "(no respondió dentro del plazo); no se activa"
        )
    binario = os.path.join(real, str(m.get("binario") or ""))
    estado_bin, st = rutas.stat_acotado(binario)
    if estado_bin == rutas.LENTO:
        raise SinMotor(
            f"{m.get('nombre', ident)} {version}: no se puede leer el binario del destino "
            "(no respondió dentro del plazo); no se activa"
        )
    if estado_bin != rutas.SI or st is None:
        raise SinMotor(
            f"{m.get('nombre', ident)} {version}: no se puede leer el binario del destino "
            "(no existe o no se puede leer); no se activa"
        )
    contenido = {}
    for relativa in _archivos_identidad(m):
        digest = _digest_archivo(os.path.join(real, relativa))
        if digest is None and relativa == str(m.get("binario") or ""):
            raise SinMotor(
                f"{m.get('nombre', ident)} {version}: no se puede leer el contenido del binario del "
                "destino; no se activa"
            )
        contenido[relativa] = digest
    return {
        "ruta": real,
        "dispositivo": st.st_dev,
        "inodo": st.st_ino,
        "tamano": st.st_size,
        "mtime": st.st_mtime_ns,
        "contenido": contenido,
    }


def _foto_enlaces(ident: str) -> dict:
    """Cómo están «actual» y «anterior» ahora mismo: es lo que se restaura si una activación no termina bien."""
    base = carpeta(ident)
    foto = {}
    for nombre in ("actual", "anterior"):
        ruta = os.path.join(base, nombre)
        foto[nombre] = os.readlink(ruta) if os.path.islink(ruta) else None
    return foto


def _restaurar_enlaces(ident: str, foto: dict) -> None:
    """Devuelve «actual» y «anterior» al estado de `foto`. Se usa cuando la activación terminó pero la retirada del
    veto no: el binario de una versión que sigue vetada no puede quedar enlazado."""
    base = carpeta(ident)
    for nombre, destino in foto.items():
        ruta = os.path.join(base, nombre)
        if (os.readlink(ruta) if os.path.islink(ruta) else None) == destino:
            continue
        if destino is None:
            with contextlib.suppress(OSError):
                os.unlink(ruta)
            continue
        tmp = os.path.join(base, "." + nombre + ".restaurar")
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        try:
            os.symlink(destino, tmp)
            os.replace(tmp, ruta)
        except OSError:
            with contextlib.suppress(OSError):
                os.unlink(tmp)
            raise


def _activar(
    ident: str, version: str, *, huella: dict | None = None, veto_previo: dict | None = None, candado: bool = True,
    aceptado: dict | None = None,
) -> None:
    """Enlaza la versión activa bajo el candado común de vetos, comprobando EN LA MISMA sección crítica que no haya
    aparecido un veto CVE ni cambiado el veto no-CVE desde la comprobación previa, y que el destino siga siendo el
    mismo (realpath y huella). Así no hay ventana entre la comprobación y la activación (TOCTOU).

    Con `candado=False` quien ya tiene el cerrojo lo aprovecha: flock no es reentrante y un segundo cerrojo sobre el
    mismo archivo se bloquearía a sí mismo.

    Con `aceptado` (el veto que la persona aceptó) la decisión se guarda aquí, en la misma sección crítica que el
    enlace. Si entretanto la causa es otra o hay avisos que no vio, no se activa: no es lo que aceptó. Reinstalar lo
    que ya había decidido no vuelve a preguntar; lo que haya aparecido después se avisa aparte."""
    if candado:
        with candado_vetos():
            return _activar(ident, version, huella=huella, veto_previo=veto_previo, candado=False, aceptado=aceptado)
    if aceptado is not None:
        vigente = veto_vigente(ident, version)
        ya_decidida = decisiones_motores.vigente(ident, version) is not None
        if vigente and not ya_decidida and not decisiones_motores.cubre(aceptado, vigente):
            raise SinMotor(idioma.texto("motor_veto_cambio_instalando", nombre=ident, version=version))
        if huella is not None and _huella_destino(ident, version) != huella:
            raise SinMotor(f"{ident} {version}: el destino cambió entre la comprobación y la activación; no se activa")
        with decisiones_motores.anotada(ident, version, aceptado if ya_decidida else vigente or aceptado):
            _enlazar(ident, version)
        return
    cve = _veto_cve(ident, version)
    if cve:
        raise SinMotor(
            f"{ident} {version}: vetada por seguridad ({cve.get('motivo') or 'CVE'}) mientras se "
            f"instalaba; no se activa"
        )
    if _meta_propio(ident, version) != veto_previo:
        motivo = "está vetada" if veto_previo is None else "quedó vetada entre la comprobación y la activación"
        raise SinMotor(f"{ident} {version}: {motivo}; no se activa")
    if huella is not None and _huella_destino(ident, version) != huella:
        raise SinMotor(f"{ident} {version}: el destino cambió entre la comprobación y la activación; no se activa")
    _enlazar(ident, version)


def binario_instalado(ident: str, m: dict, destino: str) -> str:
    """Ruta del binario de `m` bajo `destino`. El catálogo no trae comodín, así que su `binario` es la ruta
    única; el registro ya no guarda `binario_resuelto` (D-binario_resuelto: siempre coincidía con el catálogo)."""
    return os.path.join(destino, m["binario"])
