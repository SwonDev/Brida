"""Migración del estado heredado del HOME al volumen de datos de Brida.

Qué cambia:
- El estado compartido (trabajos, locks, cachés, registros públicos de firma…) pasa a `rutas.ESTADO`, en el volumen.
- Las claves, firmas privadas, tokens de servicio y credenciales de proxy (`rutas.es_sensible`) no salen del HOME:
  `~/.local/state/modelos-motores` se queda como carpeta real y solo conserva esos secretos (0700/0600).
- La copia heredada `modelos-motores.heredado` guarda únicamente el estado público. Se crea después de mover
  los secretos a la carpeta real, así que nunca contiene material sensible.
- Los consumidores nuevos usan `rutas.estado()`/`rutas.ESTADO`. Para los que aún leen la ruta literal del HOME
  se dejan enlaces de compatibilidad de cada entrada pública hacia su copia del volumen.
- El registro de la migración vive en el HOME (`~/.local/state/brida-migracion.json`), así `revertir` funciona
  aunque el volumen no esté montado.

Fusión de un estado heredado en el estado real: el estado real vive donde ya está (hoy el HOME) y el estado partido del
volumen queda como evidencia. `fusionar` reúne, sin sobrescribir nunca, lo que solo existe en el otro árbol:
  python3 -m gestor_modelos.migracion_estado fusionar [--origen DIR] [--destino DIR]       informe en seco (por omisión)
  python3 -m gestor_modelos.migracion_estado fusionar ... --si                          copia a staging y publica
  python3 -m gestor_modelos.migracion_estado deshacer-fusion [--destino DIR] [--si]      quita lo añadido (hash intacto)
- Solo se añaden archivos AUSENTES en el destino; los que existen en los dos árboles se informan (iguales/distintos)
  y el destino manda. Se publica con un enlace duro (`os.link`), que falla si el nombre ya existe: ni una carrera
  puede sobrescribir.
- Los secretos y los registros de firma (`rutas.nombre_opaco`: todo «firma*», `es_sensible`, `cuentas.json`, cerrojos,
  ocultos) son opacos: se clasifican por su nombre, no se abren, no se hashean, no se copian y no se imprime su
  contenido; el informe solo lista sus rutas como «omitidos».
- Antes de publicar se escribe el respaldo (`<destino>.respaldo-fusion-<fecha>/manifiesto.json`: rutas, tamaños y hash de
  lo que se añade) y al terminar la marca `.fusion-estado.json` en el destino. `deshacer-fusion` quita
  solo lo añadido cuyo hash sigue intacto.

Órdenes (se ejecutan a mano, con los servicios que escriben parados):
  python3 -m gestor_modelos.migracion_estado estado            solo muestra el plan
  python3 -m gestor_modelos.migracion_estado migrar --si       copia, verifica, publica y separa secretos
  python3 -m gestor_modelos.migracion_estado revertir --si     devuelve la ruta antigua como directorio real

Garantías:
- Atomicidad: el árbol se escribe en un temporal del volumen, cada archivo se verifica por hash y solo
  entonces se publica con un único `rename`. Nadie ve un estado a medias.
- Idempotencia: con la migración hecha, `migrar` no copia nada.
- Reversibilidad: `revertir` devuelve el estado público de la copia heredada y conserva los secretos actuales
  de la carpeta real. No borra nada del volumen.
- Re-migración: tras `revertir`, un nuevo `migrar` aparta el destino anterior a un nombre `.revertida-<fecha>`
  (no lo borra: conserva lo escrito durante la migración) y vuelve a copiar.
- Cerrojo único en el HOME (`~/.local/state/brida-migracion.lock`): `migrar` y `revertir` toman el mismo y hacen
  todas sus comprobaciones y acciones dentro. Un escritor activo (lock tomado en el estado) las rechaza.
- Reanudable desde cualquier punto, en las dos direcciones: `migrar` y `revertir` escriben antes de todo un diario
  en el HOME (`<origen>.separacion-secretos-v1.journal.json`, el mismo archivo: no pueden coexistir) con una
  máquina de estados explícita: `copiando` → `publicando` → `separando` → `enlazando` (y `deshaciendo` si hay que
  volver atrás) para migrar; `revirtiendo` → `revertida` para revertir. Cada fase se guarda de forma atómica antes
  de ejecutar sus efectos y el diario es siempre lo último que se borra. La recuperación (al inicio de `migrar` y de
  `revertir`, bajo el cerrojo) mira el disco, no solo la fase, y termina o deshace de forma idempotente, también si
  cae durante la propia recuperación. Los dos sentidos comparten una única primitiva de intercambio de carpetas
  (`_intercambiar_con_copia`). Una reversión empezada solo avanza: no se deshace.
- Los servicios deben estar parados mientras dura la migración: `_escritores_activos` solo se comprueba al
  inicio y el intercambio de carpetas no toma los cerrojos de los escritores (un escritor que actúe en esa
  ventana podría recrear el origen).
- Falla cerrado: sin volumen (en `migrar`), con un componente de ruta que sea enlace o de otro propietario,
  con un temporal de una ejecución anterior, con un escritor activo o con un destino sin marca, se detiene con
  un error accionable sin tocar nada más. Un diario de migración pendiente con el volumen sin montar tampoco se
  toca: `revertir` lo dice (no es «otro destino») y lo conserva. Un diario de reversión sí se termina sin volumen.
"""

from __future__ import annotations

import argparse
import contextlib
import datetime
import hashlib
import json
import os
import secrets
import shutil
import stat
import sys

from . import rutas, util

VERSION = "1"
MARCA = ".migracion-estado.json"
SUFIJO_TEMPORAL = ".migrando-v" + VERSION
SUFIJO_COPIA = ".heredado"
SUFIJO_ENLACE = ".enlace-migracion"
SUFIJO_APARTE = ".revertida-"
SUFIJO_SECRETOS_TEMPORAL = ".separando-secretos-v" + VERSION
SUFIJO_REVERSION_TEMPORAL = ".revirtiendo-v" + VERSION
SUFIJO_JOURNAL_SECRETOS = ".separacion-secretos-v" + VERSION + ".journal.json"
SUFIJO_DESCARTADA = ".descartada-"
SUFIJO_VUELTA = ".vuelta-v" + VERSION
MARCA_FUSION = ".fusion-estado.json"
SUFIJO_STAGING_FUSION = ".fusionando-v" + VERSION + "-"
SUFIJO_RESPALDO_FUSION = ".respaldo-fusion-"
FASES_REVERSION = ("revirtiendo", "revertida")
FASES = ("copiando", "publicando", "separando", "enlazando", "deshaciendo") + FASES_REVERSION


class MigracionError(RuntimeError):
    """La migración se detiene. El mensaje es accionable y no se ha ido más allá del paso fallido."""


def _destino() -> str:
    """Destino de `migrar`/`revertir`: el estado configurado. Si el estado que resuelve `rutas` ya es el del HOME (un
    estado del HOME con contenido manda), el destino de la migración sigue siendo el del volumen."""
    # Con el estado partido (ESTADO sin raíz) el destino de la migración es el volumen, como si el HOME mandara.
    if rutas.ESTADO_PARTIDO or os.path.realpath(rutas.ESTADO) == os.path.realpath(rutas.estado_heredado()):
        return os.path.join(rutas.NVME, "estado", "modelos-motores")
    return rutas.ESTADO


def _exigir_real() -> None:
    if rutas.PRUEBA:
        raise MigracionError(
            "las pruebas aisladas no migran el estado real: quita GESTOR_PRUEBA"
        )


def _registro() -> str:
    return os.path.join(rutas.H, ".local", "state", "brida-migracion.json")


def _cerrojo_ruta() -> str:
    return os.path.join(rutas.H, ".local", "state", "brida-migracion.lock")


def _exigir_directorio_propio(ruta: str, crear: bool) -> bool:
    """Cada componente de `ruta`, desde el HOME, es un directorio real del usuario: nunca un enlace.

    Se mira con `lstat` (no se sigue ningún enlace). Con `crear`, crea los que falten con 0700. Devuelve False si
    falta algún componente y no se pide crear; lanza MigracionError si hay un enlace, un archivo o un propietario ajeno.
    """
    actual = rutas.H
    for parte in os.path.relpath(ruta, rutas.H).split(os.sep):
        actual = os.path.join(actual, parte)
        if not os.path.lexists(actual):
            if not crear:
                return False
            os.mkdir(actual, 0o700)
        st = os.lstat(actual)
        if stat.S_ISLNK(st.st_mode):
            raise MigracionError(
                f"{actual} es un enlace simbólico: no escribo claves ni estado a través de un enlace. "
                "Revísalo a mano"
            )
        if not stat.S_ISDIR(st.st_mode):
            raise MigracionError(f"{actual} no es un directorio")
        if st.st_uid != os.getuid():
            raise MigracionError(
                f"{actual} no es de tu usuario (propietario {st.st_uid}); no lo uso"
            )
    return True


def _sha256(ruta: str) -> str:
    """Hash de un archivo sin seguir enlaces: si `ruta` es un enlace, falla."""
    h = hashlib.sha256()
    fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            h.update(bloque)
    return h.hexdigest()


def _es_regular(ruta: str) -> bool:
    return stat.S_ISREG(os.lstat(ruta).st_mode)


def _escribir_json_atomico(ruta: str, datos: dict) -> None:
    tmp = ruta + ".tmp-migracion"
    with contextlib.suppress(FileNotFoundError):
        os.unlink(tmp)
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(json.dumps(datos, ensure_ascii=False, indent=1).encode("utf-8"))
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, ruta)
    _fsync_directorio(os.path.dirname(ruta))


def _fsync_directorio(ruta: str) -> None:
    fd = os.open(ruta, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _journal_secretos(origen: str) -> str:
    return origen + SUFIJO_JOURNAL_SECRETOS


def _datos_diario(origen: str, destino: str, fase: str, identificador: str) -> dict:
    return {"version": VERSION, "fase": fase, "id": identificador, "origen": origen,
            "copia": origen + SUFIJO_COPIA, "nuevo": origen + SUFIJO_SECRETOS_TEMPORAL,
            "staging": origen + SUFIJO_REVERSION_TEMPORAL,
            "sensibles": [], "destino": destino, "aparte": None,
            "fecha": datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S")}


def _guardar_diario(origen: str, datos: dict, fase: str | None = None, **cambios) -> None:
    """Persiste el diario de forma atómica (temporal, fsync, `rename`, fsync del directorio).

    Cada fase se guarda ANTES de ejecutar sus efectos. Que la fase esté escrita no prueba que la acción se hiciera:
    la recuperación comprueba siempre el disco.
    """
    if fase is not None:
        datos["fase"] = fase
    datos.update(cambios)
    _escribir_json_atomico(_journal_secretos(origen), datos)


def _borrar_diario(origen: str) -> None:
    """Último paso de toda migración, recuperación o vuelta atrás: sin diario no hay nada que reanudar."""
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_journal_secretos(origen))
    _fsync_directorio(os.path.dirname(origen))


def _es_dir_real(ruta: str) -> bool:
    return os.path.isdir(ruta) and not os.path.islink(ruta)


def _asegurar_modo_secreto(ruta: str) -> None:
    """0600 al archivo regular `ruta` sin seguir enlaces (un secreto antiguo puede venir con 0644/0666/0200).

    Un enlace o un no-archivo no se toca. Si no se puede fijar el modo o el resultado no es 0600, se detiene: un
    secreto con un modo abierto no puede quedar sin aviso.
    """
    try:
        info = os.lstat(ruta)
    except FileNotFoundError:
        return
    if not stat.S_ISREG(info.st_mode):
        return
    try:
        try:
            fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW)
        except PermissionError:
            # Modo 0200 o 0000: no se puede abrir para leer, pero el dueño sí puede cambiarle el modo.
            if info.st_uid != os.getuid():
                raise
            os.chmod(ruta, 0o600, follow_symlinks=False)
            fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.fchmod(fd, 0o600)
            if stat.S_IMODE(os.fstat(fd).st_mode) != 0o600:
                raise MigracionError(f"el modo de {ruta} no quedó en 0600; revísalo a mano")
        finally:
            os.close(fd)
    except OSError as e:
        raise MigracionError(f"no puedo fijar el modo 0600 de {ruta}: {e}") from e


def _barrer_sensibles_tardios(origen: str, copia: str) -> list[str]:
    """Devuelve a `origen` los secretos que quedaron en `copia`: los creados entre la última enumeración y el
    intercambio de carpetas viajan con el directorio antiguo. Un conflicto de nombre se detiene sin pisar nada."""
    _compartidos, sensibles, _enlaces = _listar(copia)
    movidos = []
    for nombre in sensibles:
        destino = os.path.join(origen, nombre)
        if os.path.lexists(destino):
            raise MigracionError(
                f"el secreto {nombre} existe a la vez en {origen} y en {copia}; "
                "conserva ambos y revísalos a mano"
            )
        os.rename(os.path.join(copia, nombre), destino)
        _asegurar_modo_secreto(destino)
        movidos.append(nombre)
    if movidos:
        _fsync_directorio(copia)
        _fsync_directorio(origen)
    return movidos


def _leer_diario_separacion(origen: str, comprobar_destino: bool = True) -> dict:
    """Lee y valida el diario. Un diario sin `fase` es de una versión anterior (solo separación).

    Con `comprobar_destino`, un diario de migración debe ser del destino configurado. Si no lo es, se distingue por
    el disco: si la carpeta que contiene el destino registrado no existe, el volumen no está accesible (no es «otro
    destino»). Los diarios de reversión no dependen del volumen y no se comparan.
    """
    journal = _journal_secretos(origen)
    try:
        with open(journal, encoding="utf-8") as f:
            datos = json.load(f)
        if (datos.get("version") != VERSION or datos.get("origen") != origen
                or datos["copia"] != origen + SUFIJO_COPIA
                or datos["nuevo"] != origen + SUFIJO_SECRETOS_TEMPORAL
                or not isinstance(datos.get("sensibles"), list)
                or not isinstance(datos.get("destino"), str)):
            raise ValueError("formato o rutas inválidas")
        datos.setdefault("fase", "separando")
        datos.setdefault("id", None)
        datos.setdefault("aparte", None)
        datos.setdefault("staging", origen + SUFIJO_REVERSION_TEMPORAL)
        if datos["staging"] != origen + SUFIJO_REVERSION_TEMPORAL:
            raise ValueError("ruta de staging inválida")
        if datos["fase"] not in FASES or not (datos["aparte"] is None or isinstance(datos["aparte"], str)):
            raise ValueError("fase inválida")
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
        raise MigracionError(f"diario de separación inválido en {journal}; revísalo sin borrarlo") from e
    if comprobar_destino and datos["fase"] not in FASES_REVERSION and datos["destino"] != _destino():
        if not os.path.isdir(os.path.dirname(datos["destino"])):
            raise MigracionError(
                f"el diario {journal} (fase «{datos['fase']}») es de una migración al destino {datos['destino']}, que "
                "no está accesible: ¿el volumen no está montado? No he tocado nada. Monta el volumen y repite; "
                "origen, copia, temporal y diario se conservan"
            )
        raise MigracionError(
            f"el diario {journal} es de otro destino ({datos['destino']}) y el configurado es {_destino()}; "
            "restaura la configuración o revísalo a mano"
        )
    return datos


def _id_de(carpeta: str) -> str | None:
    marca = _marca(carpeta) if _es_dir_real(carpeta) else None
    return marca.get("id") if marca else None


def _recuperar_copiando(datos: dict) -> None:
    """La copia al volumen no se llegó a publicar: el HOME sigue intacto. Se descarta el temporal propio."""
    rutas.exigir_nvme(ignorar_estado_partido=True)
    temporal = datos["destino"] + SUFIJO_TEMPORAL
    if os.path.lexists(temporal):
        if not _es_dir_real(temporal):
            raise MigracionError(f"{temporal} no es un directorio; revísalo a mano")
        shutil.rmtree(temporal)
        _fsync_directorio(os.path.dirname(temporal))


def _recuperar_publicando(datos: dict) -> None:
    """Termina la publicación del árbol verificado: aparta el destino anterior (si lo hay) y publica el temporal."""
    rutas.exigir_nvme(ignorar_estado_partido=True)
    destino, aparte, identificador = datos["destino"], datos["aparte"], datos["id"]
    temporal = destino + SUFIJO_TEMPORAL
    marca = _marca(destino) if _es_dir_real(destino) else None
    if marca and identificador and marca.get("id") == identificador and marca.get("estado", "completa") == "completa":
        if os.path.lexists(temporal):
            raise MigracionError(f"{destino} ya está publicado pero queda {temporal}; revísalo a mano")
        return
    if not _es_dir_real(temporal) or not identificador or _id_de(temporal) != identificador:
        raise MigracionError(
            f"no hay un árbol verificado de esta migración en {temporal}; conserva todo para revisión"
        )
    if os.path.lexists(destino):
        if not aparte or os.path.lexists(aparte) or _estado_destino(destino) != "revertido":
            raise MigracionError(f"{destino} está ocupado por otro estado; revísalo a mano")
        os.rename(destino, aparte)
        _fsync_directorio(os.path.dirname(destino))
    os.rename(temporal, destino)
    _fsync_directorio(os.path.dirname(destino))


def _recuperar_pendiente(origen: str) -> str | None:
    """Máquina de estados de la migración: reanuda desde cualquier punto de forma idempotente.

    Devuelve None si no hay diario, «completada» si terminó la migración (registro, enlaces y diario),
    «reiniciada» si volvió al punto de partida (HOME intacto y sin nada publicado): quien llama puede repetir la
    migración, o «revertida» si terminó una reversión empezada. Con el diario escrito antes de cada efecto, cubre
    una caída en cualquier punto:
    - copiando: descarta el temporal del volumen (el HOME no se había tocado);
    - publicando: completa el apartado del destino anterior y la publicación del árbol verificado;
    - separando / enlazando: antes del primer `rename` de carpetas, entre los dos o tras el segundo; después
      registra, crea los enlaces de compatibilidad y solo entonces borra el diario;
    - deshaciendo: termina la vuelta atrás;
    - revirtiendo / revertida: termina la reversión (sin exigir el volumen) hacia delante, nunca la deshace.
    Siempre mira el disco: la fase escrita no prueba que su acción se hiciera.
    """
    journal = _journal_secretos(origen)
    if not os.path.lexists(journal):
        return None
    datos = _leer_diario_separacion(origen)
    fase = datos["fase"]
    if fase in FASES_REVERSION:
        _completar_reversion(origen, datos)
        return "revertida"
    if fase == "copiando":
        _recuperar_copiando(datos)
        _borrar_diario(origen)
        return "reiniciada"
    if fase == "deshaciendo":
        _deshacer_migracion(origen, datos)
        return "reiniciada"
    if fase == "publicando":
        _recuperar_publicando(datos)
        _guardar_diario(origen, datos, "separando")
    copia, nuevo = datos["copia"], datos["nuevo"]
    # No se registra una migración cuyo árbol del volumen no esté publicado y completo.
    marca = _marca(datos["destino"])
    if marca is None or marca.get("estado", "completa") != "completa":
        raise MigracionError(
            f"no puedo completar {journal}: {datos['destino']} no tiene una migración completa "
            "(¿volumen sin montar?). Conserva origen, copia y temporal para revisión"
        )
    origen_ok, copia_ok, nuevo_ok = _es_dir_real(origen), _es_dir_real(copia), _es_dir_real(nuevo)
    if os.path.lexists(nuevo) and not nuevo_ok:
        raise MigracionError(f"{nuevo} no es un directorio; revísalo a mano")
    if origen_ok and copia_ok and nuevo_ok:
        raise MigracionError(
            f"origen, copia y temporal coexisten ({journal}); no mezclo carpetas de secretos. Revísalos a mano"
        )
    if origen_ok and copia_ok:
        pass  # intercambio ya hecho: falta barrer, fijar permisos y registrar
    elif origen_ok and not os.path.lexists(copia):
        # Caída antes del intercambio: se vuelve a explorar y se mueve cualquier secreto, también los creados
        # después de la enumeración que se persistió.
        if not nuevo_ok:
            os.mkdir(nuevo, 0o700)
        _compartidos, sensibles_actuales, _enlaces = _listar(origen)
        for nombre in sensibles_actuales:
            src, dst = os.path.join(origen, nombre), os.path.join(nuevo, nombre)
            if not os.path.lexists(dst):
                os.rename(src, dst)
        _fsync_directorio(origen)
        os.rename(origen, copia)
        _fsync_directorio(os.path.dirname(origen))
        os.rename(nuevo, origen)
        _fsync_directorio(os.path.dirname(origen))
    elif not os.path.lexists(origen) and copia_ok and nuevo_ok:
        os.rename(nuevo, origen)  # caída entre los dos `rename`
        _fsync_directorio(os.path.dirname(origen))
    else:
        raise MigracionError(f"no se puede recuperar {journal}; conserva origen, copia y temporal para revisión")
    _barrer_sensibles_tardios(origen, copia)
    if not _es_dir_real(origen) or not _es_dir_real(copia):
        raise MigracionError(f"separación inconsistente en {journal}; no se eliminó el diario")
    os.chmod(origen, 0o700)
    for nombre in os.listdir(origen):
        if rutas.es_sensible(nombre):
            _asegurar_modo_secreto(os.path.join(origen, nombre))
    _fsync_directorio(origen)
    _terminar_migracion(origen, datos)
    return "completada"


def _terminar_migracion(origen: str, datos: dict) -> list[str]:
    """Registro, enlaces de compatibilidad y, solo al final, borrado del diario. Idempotente.

    Los enlaces se crean ANTES de borrar el diario: una caída entre ambos pasos se recupera al repetir.
    """
    copia = datos["copia"]
    _escribir_json_atomico(_registro(), {"version": VERSION, "estado": "migrada",
        "destino": datos["destino"], "copia": copia, "fecha": datos["fecha"]})
    _guardar_diario(origen, datos, "enlazando")
    enlaces = _enlaces_pendientes(origen, datos["destino"])
    _borrar_diario(origen)
    return enlaces


def _enlaces_pendientes(origen: str, destino: str) -> list[str]:
    """Crea los enlaces de compatibilidad que falten (los mismos que deja `migrar`)."""
    copia = origen + SUFIJO_COPIA
    if not _es_dir_real(copia):
        return []
    publicos = [n for n in os.listdir(copia) if not os.path.islink(os.path.join(copia, n))]
    return _crear_enlaces_compatibilidad(origen, destino, publicos)


def _leer_registro() -> dict | None:
    try:
        with open(_registro(), encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return None
    return (
        datos if isinstance(datos, dict) and datos.get("version") == VERSION else None
    )


@contextlib.contextmanager
def _cerrojo(ruta: str):
    """Cerrojo exclusivo y no bloqueante, en el HOME: está disponible aunque el volumen no esté montado."""
    _exigir_directorio_propio(os.path.dirname(ruta), crear=True)
    with util.cerrojo(ruta, no_seguir=True, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            raise MigracionError(
                f"otra operación de migración está en curso ({ruta}); espera o revisa el proceso"
            )
        yield


def _escritores_activos(carpeta: str) -> list[str]:
    """Locks del estado que alguien tiene tomados. Los escritores del gestor (BridaBarra, modelos-control,
    mcode-servidor) toman un lock en el estado antes de escribir; un lock tomado impide copiar o revertir con coherencia."""
    activos = []
    for raiz, _dirs, archivos in os.walk(carpeta):
        for nombre in archivos:
            if not nombre.endswith(".lock"):
                continue
            ruta = os.path.join(raiz, nombre)
            if os.path.islink(ruta):
                continue
            with util.cerrojo(
                ruta, no_seguir=True, no_bloqueante=True, plazo_s=0.05, crear=False, solo_lectura=True
            ) as cerrojo:
                if not cerrojo.adquirido:
                    activos.append(os.path.relpath(ruta, carpeta))
    return sorted(activos)


def _listar(origen: str) -> tuple[dict, list[str], list[str]]:
    """Recorre el origen sin seguir enlaces: (archivos compartidos, sensibles de primer nivel, enlaces omitidos).

    Lista de migración: todo archivo regular o carpeta que no sea sensible. Los sensibles (`rutas.es_sensible`) se
    quedan en el HOME; si uno aparece anidado, la migración se detiene, porque no hay una copia segura para él.
    """
    compartidos, sensibles, enlaces = {}, [], []
    for raiz, dirs, archivos in os.walk(origen):
        rel_raiz = os.path.relpath(raiz, origen)
        for d in list(dirs):
            if os.path.islink(os.path.join(raiz, d)):
                dirs.remove(d)
                enlaces.append(os.path.normpath(os.path.join(rel_raiz, d)))
        for nombre in archivos:
            rel = os.path.normpath(os.path.join(rel_raiz, nombre))
            if os.path.islink(os.path.join(raiz, nombre)):
                enlaces.append(rel)
            elif rutas.es_sensible(nombre):
                if os.sep in rel:
                    raise MigracionError(
                        f"hay un archivo sensible en una subcarpeta ({rel}): no lo copio ni lo "
                        "muevo. Sácalo del estado a mano y repite"
                    )
                sensibles.append(rel)
            else:
                compartidos[rel] = os.path.join(raiz, nombre)
    return compartidos, sorted(sensibles), sorted(enlaces)


def _copiar_compartido(origen: str, temporal: str) -> tuple[dict, list[str], list[str]]:
    """Copia el estado compartido al temporal, verificando el hash de cada archivo."""
    os.makedirs(temporal, mode=0o700)
    for raiz, dirs, _archivos in os.walk(origen):
        for d in dirs:
            if not os.path.islink(os.path.join(raiz, d)):  # también las carpetas vacías
                os.makedirs(
                    os.path.join(
                        temporal, os.path.relpath(os.path.join(raiz, d), origen)
                    ),
                    mode=0o700,
                    exist_ok=True,
                )
    compartidos, sensibles, enlaces = _listar(origen)
    manifiesto = {}
    for rel, src in sorted(compartidos.items()):
        dst = os.path.join(temporal, rel)
        os.makedirs(os.path.dirname(dst), mode=0o700, exist_ok=True)
        digest = _sha256(src)
        shutil.copy2(src, dst)  # conserva el modo
        if _sha256(dst) != digest:
            raise MigracionError(
                f"la copia de {rel} no coincide con el original; no publico nada"
            )
        manifiesto[rel] = {"sha256": digest, "bytes": os.path.getsize(dst)}
    return manifiesto, sensibles, enlaces


def _comprobar_origen(origen: str, manifiesto: dict) -> None:
    """Tras copiar, el origen debe seguir igual: si cambió, un escritor no se había parado."""
    compartidos, _sensibles, _enlaces = _listar(origen)
    if sorted(compartidos) != sorted(manifiesto):
        raise MigracionError(
            "el estado cambió durante la copia (archivos nuevos o borrados); para los servicios y repite"
        )
    for rel, src in compartidos.items():
        if _sha256(src) != manifiesto[rel]["sha256"]:
            raise MigracionError(
                f"{rel} cambió durante la copia; para los servicios y repite"
            )


def _separar_secretos(origen: str, copia: str, sensibles: list[str]) -> list[str]:
    """Deja `origen` como carpeta real de secretos y `copia` con el estado público, sin secretos.

    Los sensibles se mueven primero a un temporal del HOME (mismo sistema de archivos, `rename` atómico) y
    solo después se intercambian los directorios. El diario (fase `separando`) lo escribe quien llama ANTES de
    llegar aquí. Si algo falla, se deshace sin borrar datos; el diario lo retira `migrar` al final.
    """
    nuevo = origen + SUFIJO_SECRETOS_TEMPORAL
    if os.path.lexists(nuevo):
        raise MigracionError(
            f"ya existe {nuevo} de una separación anterior; revísalo a mano"
        )
    os.mkdir(nuevo, 0o700)
    movidos: list[str] = []
    try:
        for nombre in sensibles:
            os.rename(os.path.join(origen, nombre), os.path.join(nuevo, nombre))
            movidos.append(nombre)
        # Captura claves o credenciales creadas después de la primera enumeración.
        _compartidos, nuevos_sensibles, _enlaces = _listar(origen)
        for nombre in nuevos_sensibles:
            if nombre not in movidos:
                os.rename(os.path.join(origen, nombre), os.path.join(nuevo, nombre))
                movidos.append(nombre)
        _fsync_directorio(origen)
        _fsync_directorio(nuevo)
        os.rename(origen, copia)
        _fsync_directorio(os.path.dirname(origen))
        os.rename(nuevo, origen)
        # Un secreto creado después de la última enumeración viaja con el directorio antiguo: se devuelve.
        movidos.extend(_barrer_sensibles_tardios(origen, copia))
        os.chmod(origen, 0o700)
        for nombre in movidos:
            _asegurar_modo_secreto(os.path.join(origen, nombre))
        _fsync_directorio(origen)
    except BaseException as exc:
        error = _deshacer_separacion(origen, copia, nuevo)
        if error:
            exc.add_note(f"la compensación de la separación también falló: {error}")
        raise
    return movidos


def _intercambiar_con_copia(origen: str, copia: str, staging: str, *, solo_secretos: bool) -> None:
    """Primitiva compartida por la vuelta atrás de `migrar` y por `revertir`: `copia` pasa a ser `origen` y los
    secretos de la carpeta real actual se devuelven a ella.

    Orden: vaciar `origen` hacia `staging` (los enlaces de compatibilidad se retiran: solo apuntan al volumen),
    `rmdir(origen)`, `rename(copia, origen)`, devolver `staging` a `origen` y `rmdir(staging)`. Idempotente:
    decide solo mirando el disco, así que una caída en cualquier `rename`/`rmdir` se retoma al repetir.
    Un nombre repetido a ambos lados es un conflicto y se detiene sin pisar nada. Con `solo_secretos`, cualquier
    entrada que no sea un secreto regular detiene la operación (los datos públicos no se mueven a ciegas).
    """
    padre = os.path.dirname(origen)
    for ruta in (origen, copia, staging):
        if os.path.lexists(ruta) and not _es_dir_real(ruta):
            raise MigracionError(f"{ruta} no es un directorio real; revísalo a mano")
    if _es_dir_real(copia):
        if _es_dir_real(origen):
            if not os.path.lexists(staging):
                os.mkdir(staging, 0o700)
                _fsync_directorio(padre)
            for nombre in sorted(os.listdir(origen)):
                ruta = os.path.join(origen, nombre)
                if os.path.islink(ruta):
                    os.unlink(ruta)  # enlace de compatibilidad: no contiene datos
                    continue
                if solo_secretos and not (rutas.es_sensible(nombre) and _es_regular(ruta)):
                    raise MigracionError(
                        f"hay datos públicos o inesperados en la carpeta de secretos ({nombre}); "
                        "no revierto para no perderlos"
                    )
                destino = os.path.join(staging, nombre)
                if os.path.lexists(destino):
                    raise MigracionError(
                        f"{nombre} existe a la vez en {origen} y en {staging}; conserva ambos y revísalos a mano"
                    )
                os.rename(ruta, destino)
            _fsync_directorio(origen)
            _fsync_directorio(staging)
            os.rmdir(origen)
            _fsync_directorio(padre)
        os.rename(copia, origen)
        _fsync_directorio(padre)
    elif not _es_dir_real(origen):
        raise MigracionError(
            f"faltan {origen} y {copia}: no puedo reconstruir la carpeta; conserva {staging} para revisión"
        )
    if os.path.lexists(staging):
        for nombre in sorted(os.listdir(staging)):
            destino = os.path.join(origen, nombre)
            if os.path.lexists(destino):
                raise MigracionError(
                    f"{nombre} existe a la vez en {origen} y en {staging}; conserva ambos y revísalos a mano"
                )
            os.rename(os.path.join(staging, nombre), destino)
        _fsync_directorio(origen)
        os.rmdir(staging)
        _fsync_directorio(padre)


def _deshacer_separacion(origen: str, copia: str, nuevo: str) -> str | None:
    """Devuelve el HOME al estado previo a `_separar_secretos` (mejor esfuerzo, sin borrar datos).

    Devuelve None si no hubo error o el texto del error que interrumpió la compensación. Es idempotente y
    reanudable: también retoma una vuelta atrás a medias (`.vuelta-v1`) y, con la separación completada, quita los
    enlaces de compatibilidad antes de intercambiar las carpetas.
    """
    vuelta = origen + SUFIJO_VUELTA
    try:
        origen_ok, copia_ok = _es_dir_real(origen), _es_dir_real(copia)
        if _es_dir_real(nuevo) and not (origen_ok and copia_ok):
            # Separación a medias: `nuevo` guarda los secretos ya movidos y `copia` puede ser la carpeta original.
            if not os.path.lexists(origen):
                if copia_ok:
                    os.rename(copia, origen)  # caída entre los dos `rename`: la copia ES la carpeta original
                else:
                    os.makedirs(origen, mode=0o700)
            for nombre in sorted(os.listdir(nuevo)):
                destino = os.path.join(origen, nombre)
                if os.path.lexists(destino):
                    raise MigracionError(
                        f"{nombre} existe a la vez en {origen} y en {nuevo}; conserva ambos y revísalos a mano"
                    )
                os.rename(os.path.join(nuevo, nombre), destino)
            os.rmdir(nuevo)
        elif copia_ok or _es_dir_real(vuelta):
            # La separación llegó a completarse (o la vuelta atrás ya había empezado).
            _intercambiar_con_copia(origen, copia, vuelta, solo_secretos=False)
    except (OSError, MigracionError) as e:
        return f"{type(e).__name__}: {e}"
    return None


def _deshacer_migracion(origen: str, datos: dict) -> str | None:
    """Vuelta atrás idempotente de una migración ya publicada (fase `deshaciendo`).

    Orden: HOME de vuelta a su estado original, despublicar el árbol propio (por `rename` atómico a un nombre
    `.descartada-<id>` y solo entonces borrarlo), restaurar el destino apartado y, lo último, borrar el diario.
    Una caída en cualquier paso se retoma al repetir. Si el HOME no se puede restaurar, no se toca el volumen
    (la copia pública es lo único que queda) y el diario se conserva. Devuelve el aviso de una compensación
    que falló pero dejó el HOME restaurado (None si todo fue limpio); quien llama lo añade al error.
    """
    rutas.exigir_nvme(ignorar_estado_partido=True)
    copia, nuevo, destino = datos["copia"], datos["nuevo"], datos["destino"]
    aparte, identificador = datos["aparte"], datos["id"]
    _guardar_diario(origen, datos, "deshaciendo")
    error = _deshacer_separacion(origen, copia, nuevo)
    vuelta = origen + SUFIJO_VUELTA
    if not (_es_dir_real(origen) and not any(os.path.lexists(r) for r in (copia, nuevo, vuelta))):
        raise MigracionError(
            f"no pude devolver {origen} a su estado original ({error or 'estado inesperado'}); conservo "
            f"origen, copia, temporal, vuelta y el diario {_journal_secretos(origen)}, no toco el volumen y se "
            "reanuda al repetir"
        )
    registro = _leer_registro()
    if registro and registro.get("estado") == "migrada" and registro.get("destino") == destino:
        if aparte:  # el destino apartado era una migración revertida: ese es el registro que vuelve
            _escribir_json_atomico(_registro(), {"version": VERSION, "estado": "revertida", "destino": destino,
                                                 "fecha": datos["fecha"]})
        else:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(_registro())
    descartada = destino + SUFIJO_DESCARTADA + str(identificador)
    if identificador and _es_dir_real(destino) and _id_de(destino) == identificador:
        os.rename(destino, descartada)
        _fsync_directorio(os.path.dirname(destino))
    if os.path.lexists(descartada) and identificador:
        shutil.rmtree(descartada)
    if aparte and os.path.lexists(aparte) and not os.path.lexists(destino):
        os.rename(aparte, destino)
    temporal = destino + SUFIJO_TEMPORAL
    if identificador and _id_de(temporal) == identificador:
        shutil.rmtree(temporal)
    _fsync_directorio(os.path.dirname(destino))
    _borrar_diario(origen)
    return error


def _crear_enlaces_compatibilidad(
    origen: str, destino: str, publicos: list[str]
) -> list[str]:
    """Expone cada entrada pública de primer nivel de la carpeta real como enlace a su copia del volumen.

    Sirve a consumidores antiguos que aún leen la ruta literal del HOME. Los módulos nuevos usan
    `rutas.estado()`/`rutas.ESTADO`; un fallo al crear un enlace no invalida la migración.
    """
    enlaces = []
    for nombre in sorted(set(publicos)):
        if os.sep in nombre or nombre in ("", ".", ".."):
            continue
        ruta = os.path.join(origen, nombre)
        if os.path.lexists(ruta):
            continue
        try:
            os.symlink(os.path.join(destino, nombre), ruta)
            enlaces.append(nombre)
        except OSError:
            continue
    return enlaces


def _validar_carpeta_de_secretos(origen: str, copia: str) -> list[str]:
    """Antes de escribir el diario de `revertir`: la carpeta real solo tiene secretos regulares y enlaces, y ningún
    secreto choca con un nombre de la copia pública. Devuelve los secretos. No toca nada."""
    secretos = []
    for nombre in sorted(os.listdir(origen)):
        ruta = os.path.join(origen, nombre)
        if os.path.islink(ruta):
            continue
        if not (rutas.es_sensible(nombre) and _es_regular(ruta)):
            raise MigracionError(
                f"hay datos públicos o inesperados en la carpeta de secretos ({nombre}); "
                "no revierto para no perderlos"
            )
        if os.path.lexists(os.path.join(copia, nombre)):
            raise MigracionError(
                f"el secreto {nombre} existe a la vez en {origen} y en {copia}; conserva ambos y revísalos a mano"
            )
        secretos.append(nombre)
    return secretos


def _completar_reversion(origen: str, datos: dict) -> None:
    """Termina (o hace) una reversión: intercambio de carpetas, registro `revertida`, marca del volumen y,
    lo último, el diario. Cada fase se guarda antes de su efecto y el disco decide qué falta, así que se puede
    llamar de nuevo tras una caída en cualquier punto. Solo el HOME es imprescindible: sin el volumen montado
    se omite la marca (el registro del HOME ya dice «revertida»).
    """
    destino = datos["destino"]
    if datos["fase"] == "revirtiendo":
        _intercambiar_con_copia(origen, datos["copia"], datos["staging"], solo_secretos=True)
        _guardar_diario(origen, datos, "revertida")
    _escribir_json_atomico(
        _registro(), {"version": VERSION, "estado": "revertida", "destino": destino, "fecha": datos["fecha"]}
    )
    if os.path.isdir(destino):
        marca = _marca(destino)
        if marca is not None and marca.get("estado") != "revertida":
            marca["estado"] = "revertida"
            marca["fecha_reversion"] = datos["fecha"]
            _escribir_json_atomico(os.path.join(destino, MARCA), marca)
    _borrar_diario(origen)


def _resultado_reversion(origen: str, destino: str, *, recuperado: bool) -> dict:
    """Resultado de `revertir` calculado desde el disco: sirve igual tras una ejecución limpia o recuperada."""
    secretos = sorted(
        n for n in os.listdir(origen) if rutas.es_sensible(n) and not os.path.islink(os.path.join(origen, n))
    )
    marca = _marca(destino) if os.path.isdir(destino) else None
    resultado = {
        "estado": "revertido",
        "origen": origen,
        "secretos_conservados": secretos,
        "volumen_montado": os.path.isdir(destino),
        "marca_del_volumen_actualizada": bool(marca and marca.get("estado") == "revertida"),
        "nota": f"El estado escrito en el volumen tras la migración queda en {destino}; no se copia de vuelta.",
    }
    if recuperado:
        resultado["recuperado"] = True
    return resultado


def _marca(carpeta: str) -> dict | None:
    try:
        with open(os.path.join(carpeta, MARCA), encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return None
    return (
        datos if isinstance(datos, dict) and datos.get("version") == VERSION else None
    )


def _destino_registrado(origen: str, registro: dict | None) -> bool:
    """El registro del HOME manda: el origen es el enlace antiguo o la carpeta real actual."""
    if registro is None or registro.get("estado") != "migrada":
        return False
    if os.path.islink(origen):
        return os.readlink(origen) == registro.get("destino")
    # La carpeta real de secretos sigue siendo el origen aunque el volumen no esté montado: el
    # registro del HOME es la prueba y `revertir` debe funcionar desconectado.
    return os.path.isdir(origen) and not os.path.islink(origen)


def _nombre_apartado(destino: str) -> str:
    """Nombre libre y único incluso con varias re-migraciones dentro del mismo segundo."""
    base = (
        destino + SUFIJO_APARTE + datetime.datetime.now().strftime("%Y%m%dT%H%M%S.%f")
    )
    candidato, n = base, 1
    while os.path.lexists(candidato):
        candidato = f"{base}-{n}"
        n += 1
    return candidato


def _estado_destino(destino: str) -> str:
    """ausente | ajeno (sin marca de Brida) | revertido | activo (migración completa y sin revertir)."""
    if not os.path.lexists(destino):
        return "ausente"
    marca = _marca(destino)
    if marca is None:
        return "ajeno"
    registro = _leer_registro()
    revertido_en_registro = (
        registro is not None
        and registro.get("estado") == "revertida"
        and registro.get("destino") == destino
    )
    if marca.get("estado", "completa") == "revertida" or revertido_en_registro:
        return "revertido"
    return "activo"


def _listar_ajeno(destino: str) -> list[str]:
    """Nombres de primer nivel (nunca contenidos) de un destino sin marca de Brida; vacío en otro caso."""
    if not os.path.isdir(destino) or os.path.islink(destino) or _marca(destino) is not None:
        return []
    try:
        return sorted(os.listdir(destino))[:50]
    except OSError:
        return []


def _fase_diario(origen: str) -> str | None:
    """Fase del diario de migración (None si no hay). Solo lectura; un diario ilegible se muestra como tal."""
    if not os.path.lexists(_journal_secretos(origen)):
        return None
    try:
        return _leer_diario_separacion(origen, comprobar_destino=False)["fase"]
    except MigracionError:
        return "ilegible"


def _operacion_pendiente(origen: str) -> str | None:
    """«migrar» o «revertir» según la fase del diario; None sin diario o con uno ilegible."""
    fase = _fase_diario(origen)
    if fase is None or fase == "ilegible":
        return None
    return "revertir" if fase in FASES_REVERSION else "migrar"


def estado() -> dict:
    """Plan y situación actual, sin cambiar nada."""
    origen = rutas.estado_heredado()
    registro = _leer_registro()
    if os.path.islink(origen):
        tipo = "enlace"
    elif os.path.isdir(origen):
        tipo = "directorio"
    elif os.path.lexists(origen):
        tipo = "otro"
    else:
        tipo = "ausente"
    return {
        "version": VERSION,
        "origen": origen,
        "origen_tipo": tipo,
        "origen_apunta_al_destino": _destino_registrado(origen, registro),
        "destino": _destino(),
        "destino_marca": _marca(_destino()),
        "registro": registro,
        "firmas": rutas.carpeta_firmas(),
        "copia_original": os.path.lexists(origen + SUFIJO_COPIA),
        "separacion_pendiente": os.path.lexists(_journal_secretos(origen)),
        "migracion_fase": _fase_diario(origen),
        "operacion_pendiente": _operacion_pendiente(origen),
        "destino_situacion": _estado_destino(_destino()),
        "destino_ajeno": _listar_ajeno(_destino()),
    }


def migrar() -> dict:
    """Migra el estado heredado. Idempotente: con la migración hecha, no copia nada."""
    _exigir_real()
    rutas.exigir_nvme(ignorar_estado_partido=True)
    origen = rutas.estado_heredado()
    destino = _destino()
    copia = origen + SUFIJO_COPIA
    enlace = origen + SUFIJO_ENLACE
    with _cerrojo(_cerrojo_ruta()):
        # Todas las comprobaciones y acciones van dentro del cerrojo: nada cambia entre medias.
        # Única vía de recuperación: si una ejecución anterior cayó, se termina o se deshace antes de nada.
        pendiente = _recuperar_pendiente(origen)
        if pendiente == "completada":
            return {"estado": "recuperado", "destino": destino}
        if pendiente == "revertida":
            # Una reversión que cayó a medias se termina; no se encadena una migración sin que se pida de nuevo.
            return {"estado": "recuperado", "operacion": "revertir", "destino": destino}
        if not _exigir_directorio_propio(os.path.dirname(origen), crear=False):
            return {"estado": "sin_origen", "origen": origen}
        registro = _leer_registro()
        if os.path.islink(origen):
            if (
                _destino_registrado(origen, registro)
                and registro.get("destino") == destino
                and _estado_destino(destino) == "activo"
            ):
                if os.path.lexists(enlace):
                    raise MigracionError(
                        f"queda {enlace} de una migración interrumpida: revísalo a mano"
                    )
                return {"estado": "ya_migrado", "destino": destino}
            raise MigracionError(
                f"{origen} es un enlace a otro sitio ({os.readlink(origen)}): no lo toco"
            )
        if not os.path.isdir(origen):
            return {"estado": "sin_origen", "origen": origen}
        situacion = _estado_destino(destino)
        if (
            _destino_registrado(origen, registro)
            and registro.get("destino") == destino
            and situacion == "activo"
        ):
            if os.path.lexists(enlace):
                raise MigracionError(
                    f"queda {enlace} de una migración interrumpida: revísalo a mano"
                )
            # Una caída anterior pudo dejar la migración registrada sin sus enlaces: se recrean los que falten.
            return {"estado": "ya_migrado", "destino": destino,
                    "enlaces_compatibilidad_recreados": _enlaces_pendientes(origen, destino)}
        # Validar todo el estado sensible antes de crear cualquier directorio en la biblioteca.
        rutas.validar_archivos_sensibles()
        if situacion == "ajeno":
            raise MigracionError(
                f"ya existe {destino} sin la marca de Brida (ajeno o incompleto); no lo sobrescribo. "
                "Revisa qué contiene con «estado» (lista solo los nombres) y apártalo tú, por ejemplo "
                f"con «mv {destino} {destino}.previo», antes de repetir «migrar --si»"
            )
        if situacion == "activo":
            raise MigracionError(
                f"{destino} tiene una migración completa sin revertir, pero {origen} es un directorio: "
                "revísalo a mano antes de migrar"
            )
        for ruta, que in (
            (copia, "la copia original"),
            (enlace, "un enlace de una migración interrumpida"),
            (destino + SUFIJO_TEMPORAL, "un temporal de una migración anterior"),
            (
                origen + SUFIJO_SECRETOS_TEMPORAL,
                "un temporal de separación de secretos",
            ),
        ):
            if os.path.lexists(ruta):
                raise MigracionError(
                    f"ya existe {ruta} ({que}). Revísalo y bórralo tú antes de repetir"
                )
        activos = _escritores_activos(origen)
        if activos:
            raise MigracionError(
                "hay escritores activos con locks tomados ("
                + ", ".join(activos)
                + "): para BridaBarra, modelos-control y mcode-servidor y repite"
            )
        aparte = None
        os.makedirs(os.path.dirname(destino), mode=0o700, exist_ok=True)
        temporal = destino + SUFIJO_TEMPORAL
        # Fase `copiando`: el diario existe antes de crear nada en el volumen. Si cae aquí, la siguiente
        # ejecución descarta el temporal propio y sigue. Un fallo normal (no una caída) deja diario y temporal
        # para reanudar; el HOME no se ha tocado.
        identificador = secrets.token_hex(8)
        datos = _datos_diario(origen, destino, "copiando", identificador)
        _guardar_diario(origen, datos)
        manifiesto, sensibles, enlaces = _copiar_compartido(origen, temporal)
        _comprobar_origen(origen, manifiesto)
        marca = {
            "version": VERSION,
            "id": identificador,
            "estado": "completa",
            "fecha": datos["fecha"],
            "origen": origen,
            "archivos": len(manifiesto),
            "bytes": sum(m["bytes"] for m in manifiesto.values()),
            "sensibles_en_home": sensibles,
            "enlaces_omitidos": enlaces,
            "manifiesto": manifiesto,
        }
        _escribir_json_atomico(os.path.join(temporal, MARCA), marca)
        if situacion == "revertido":
            # Solo se mueve el árbol previo cuando la nueva copia ya está completa y verificada.
            aparte = _nombre_apartado(destino)
        # Fase `publicando`: se registra la intención (con el nombre del apartado) antes de tocar el destino.
        _guardar_diario(origen, datos, "publicando", sensibles=sorted(set(sensibles)), aparte=aparte)
        if aparte:
            os.rename(destino, aparte)
        try:
            os.rename(
                temporal, destino
            )  # publicación: el árbol aparece completo de una vez
        except BaseException:
            if aparte and not os.path.lexists(destino) and os.path.lexists(aparte):
                os.rename(aparte, destino)
                aparte = None
            raise
        try:
            _guardar_diario(origen, datos, "separando")
            movidos = _separar_secretos(origen, copia, sensibles)
            compat = _terminar_migracion(origen, datos)
        except BaseException as exc:
            # Vuelta atrás: HOME original, volumen despublicado y destino anterior restaurado; el diario, lo último.
            try:
                aviso = _deshacer_migracion(origen, datos)
                if aviso:
                    exc.add_note(f"la compensación de la separación falló, pero el HOME quedó restaurado: {aviso}")
            except (MigracionError, OSError) as e:
                exc.add_note(f"la vuelta atrás no terminó y se reanuda al repetir: {e}")
            raise
    resultado = {
        "estado": "migrado",
        "destino": destino,
        "archivos": len(manifiesto),
        "secretos_en_home": movidos,
        "sensibles_en_home": sensibles,
        "enlaces_omitidos": enlaces,
        "enlaces_compatibilidad": compat,
        "copia_original": copia,
    }
    if aparte:
        resultado["destino_anterior_apartado"] = aparte
    return resultado


def revertir() -> dict:
    """Devuelve `modelos-motores` a la carpeta real con el estado público antiguo y los secretos actuales.

    Funciona sin el volumen montado: la copia pública y los secretos están en el HOME y el registro también.
    Si el volumen está montado, además se comprueba que no haya escritores activos en él y se marca el destino
    como revertido. No borra nada del volumen.

    Es reanudable como `migrar`: tras las comprobaciones escribe el diario (`revirtiendo`) y desde ahí solo avanza.
    Si cae o falla a mitad, repetir `revertir --si` la termina; también la termina `migrar` (sin migrar después).
    """
    _exigir_real()
    origen = rutas.estado_heredado()
    copia = origen + SUFIJO_COPIA
    with _cerrojo(_cerrojo_ruta()):
        # Una migración interrumpida se completa o se deshace antes de revertir: así no quedan secretos en la copia.
        # Una reversión interrumpida se termina aquí mismo y su resultado es el de esta orden.
        if _recuperar_pendiente(origen) == "revertida":
            registro = _leer_registro()
            return _resultado_reversion(origen, registro["destino"], recuperado=True)
        registro = _leer_registro()
        if not _destino_registrado(origen, registro):
            raise MigracionError(
                f"{origen} no es la carpeta de la migración: nada que revertir"
            )
        destino = registro["destino"]
        # Comprobar la ruta secreta antes de inspeccionar o mover la copia heredada.
        rutas.asegurar_firmas(crear=False, corregir_modo=False)
        if not os.path.isdir(copia) or os.path.islink(copia):
            raise MigracionError(
                f"falta la copia pública {copia}: no revierto para no perder datos"
            )
        if os.path.islink(origen) or not os.path.isdir(origen):
            raise MigracionError(
                f"{origen} no es la carpeta real de secretos: revísalo a mano antes de revertir"
            )
        if os.path.lexists(origen + SUFIJO_ENLACE):
            raise MigracionError(
                f"ya existe {origen + SUFIJO_ENLACE}: revísalo a mano antes de revertir"
            )
        if os.path.lexists(origen + SUFIJO_REVERSION_TEMPORAL):
            raise MigracionError(
                f"ya existe {origen + SUFIJO_REVERSION_TEMPORAL}: revísalo a mano antes de revertir"
            )
        for nombre in os.listdir(rutas.carpeta_firmas()):
            if nombre.endswith(".tmp-migracion"):
                raise MigracionError(
                    f"queda una escritura temporal en {os.path.join(rutas.carpeta_firmas(), nombre)}; "
                    "no revierto nada hasta revisarla"
                )
        if os.path.isdir(destino):
            activos = _escritores_activos(destino)
            if activos:
                raise MigracionError(
                    "hay escritores activos en el volumen ("
                    + ", ".join(activos)
                    + "): para BridaBarra, modelos-control y mcode-servidor y repite"
                )
        # Todo lo que puede fallar por el contenido se comprueba antes del diario: desde ahí solo se avanza.
        _validar_carpeta_de_secretos(origen, copia)
        datos = _datos_diario(origen, destino, "revirtiendo", secrets.token_hex(8))
        _guardar_diario(origen, datos)
        try:
            _completar_reversion(origen, datos)
        except BaseException as exc:
            exc.add_note(
                f"la reversión quedó a medias y se termina al repetir «revertir --si»; el diario "
                f"{_journal_secretos(origen)} y las carpetas se conservan"
            )
            raise
    return _resultado_reversion(origen, destino, recuperado=False)


# --------------------------------------------------------------------------------------------------------------
# Fusión de un estado heredado en el estado real
# --------------------------------------------------------------------------------------------------------------


def _ruta_opaca(rel: str) -> bool:
    """Alguna parte de la ruta es opaca (secreto, firma, cuentas, cerrojo) u oculta: no se abre ni se copia."""
    return any(p.startswith(".") or rutas.nombre_opaco(p) for p in rel.split(os.sep))


def _exigir_carpeta_real(ruta: str, etiqueta: str) -> None:
    """`ruta` es un directorio real del usuario, no un enlace."""
    try:
        st = os.lstat(ruta)
    except FileNotFoundError:
        raise MigracionError(f"{etiqueta} no existe: {ruta}") from None
    if stat.S_ISLNK(st.st_mode):
        raise MigracionError(f"{etiqueta} es un enlace simbólico ({ruta}): no fusiono a través de enlaces")
    if not stat.S_ISDIR(st.st_mode):
        raise MigracionError(f"{etiqueta} no es un directorio: {ruta}")
    if st.st_uid != os.getuid():
        raise MigracionError(f"{etiqueta} no es de tu usuario (propietario {st.st_uid}): {ruta}")


def _origen_destino_fusion(origen: str | None, destino: str | None) -> tuple[str, str]:
    """Por omisión: el estado del volumen como origen (la evidencia) y el que resuelve `rutas` como destino."""
    origen = os.path.abspath(origen or os.path.join(rutas.NVME, "estado", "modelos-motores"))
    destino = os.path.abspath(destino or rutas.ESTADO)
    ro, rd = os.path.realpath(origen), os.path.realpath(destino)
    if ro == rd:
        raise MigracionError(
            f"el origen y el destino son la misma carpeta ({ro}): indica --origen y --destino. El estado real es el "
            "que declara raices.json o el que resuelve rutas.estado_por_defecto"
        )
    if ro.startswith(rd + os.sep) or rd.startswith(ro + os.sep):
        raise MigracionError(f"el origen ({ro}) y el destino ({rd}) no pueden estar uno dentro del otro")
    return origen, destino


def _cerrojos_tomados(carpeta: str) -> list[str]:
    """Cerrojos del estado que alguien tiene tomados. Se saltan los de secretos y firmas: ni se abren."""
    activos = []
    for raiz, dirs, archivos in os.walk(carpeta):
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(raiz, d)) and not _ruta_opaca_dir(d)]
        for nombre in archivos:
            if not nombre.endswith(".lock") or nombre.startswith("firma") or rutas.es_sensible(nombre):
                continue
            ruta = os.path.join(raiz, nombre)
            if os.path.islink(ruta):
                continue
            with util.cerrojo(
                ruta, no_seguir=True, no_bloqueante=True, plazo_s=0.05, crear=False, solo_lectura=True
            ) as cerrojo:
                if not cerrojo.adquirido:
                    activos.append(os.path.relpath(ruta, carpeta))
    return sorted(activos)


def _ruta_opaca_dir(nombre: str) -> bool:
    return nombre.startswith(".") or (rutas.nombre_opaco(nombre) and not nombre.endswith(".lock"))


def _plan_fusion(origen: str, destino: str) -> dict:
    """Ordena cada archivo del origen frente al destino. Solo lee (y hashea) lo que no es opaco."""
    plan = {"ausentes": {}, "iguales": [], "difieren": [], "conflictos": [], "opacos": [], "enlaces": [],
            "ocultos": 0, "otros": []}
    for raiz, dirs, archivos in os.walk(origen):
        rel_raiz = os.path.relpath(raiz, origen)
        for d in list(dirs):
            ruta_d = os.path.join(raiz, d)
            rel_d = os.path.normpath(os.path.join(rel_raiz, d))
            if os.path.islink(ruta_d):
                dirs.remove(d)
                plan["enlaces"].append(rel_d)
            elif d.startswith("."):
                dirs.remove(d)
                plan["ocultos"] += 1
            elif rutas.nombre_opaco(d):
                dirs.remove(d)  # carpeta opaca: no se recorre; su nombre basta para el informe
                plan["opacos"].append(rel_d + os.sep)
        for nombre in sorted(archivos):
            rel = os.path.normpath(os.path.join(rel_raiz, nombre))
            ruta = os.path.join(raiz, nombre)
            st = os.lstat(ruta)
            if stat.S_ISLNK(st.st_mode):
                plan["enlaces"].append(rel)
            elif nombre.startswith("."):
                plan["ocultos"] += 1
            elif rutas.nombre_opaco(nombre):
                plan["opacos"].append(rel)  # solo el nombre: nunca se abre
            elif not stat.S_ISREG(st.st_mode):
                plan["otros"].append(rel)
            else:
                _clasificar_archivo(plan, rel, origen, os.path.join(destino, rel), st)
    plan["opacos"].sort()
    plan["enlaces"].sort()
    return plan


def _identidad(st: os.stat_result) -> list[int]:
    """Qué archivo era y cómo estaba cuando se planificó: dispositivo, inodo, tamaño y fecha."""
    return [st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns]


def _abrir_origen_sin_enlaces(raiz: str, rel: str) -> int:
    """Abre `raiz/rel` para leer sin seguir NINGÚN enlace: ni el último componente ni los intermedios.

    Recorre la ruta con `O_NOFOLLOW` y `dir_fd`, una carpeta a cada vez, así que cambiar una carpeta por un enlace
    después de planificar no desvía la lectura. `O_NONBLOCK` evita colgarse si lo sustituyen por una tubería.
    """
    partes = [p for p in rel.split(os.sep) if p and p != "."]
    if not partes:
        raise MigracionError(f"ruta de origen vacía: {rel!r}")
    abiertos: list[int] = []
    try:
        actual = os.open(raiz, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        abiertos.append(actual)
        for parte in partes[:-1]:
            actual = os.open(parte, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=actual)
            abiertos.append(actual)
        return os.open(partes[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=actual)
    except OSError as e:
        raise MigracionError(f"{rel} cambió en el origen (enlace, borrado o permisos): no publico nada") from e
    finally:
        for fd in abiertos:
            os.close(fd)


def _sha256_origen(raiz: str, rel: str, planificado: os.stat_result) -> str:
    """Hash de un archivo del origen abierto sin seguir enlaces (ni los intermedios) y con la identidad planificada."""
    fd = _abrir_origen_sin_enlaces(raiz, rel)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or _identidad(st) != _identidad(planificado):
            raise MigracionError(f"{rel} cambió en el origen mientras se clasificaba")
        h = hashlib.sha256()
        with os.fdopen(fd, "rb", closefd=False) as f:
            for bloque in iter(lambda: f.read(1 << 20), b""):
                h.update(bloque)
        return h.hexdigest()
    finally:
        os.close(fd)


def _copiar_a_staging(origen_raiz: str, rel: str, identidad: list[int], dst: str) -> dict:
    """Copia un archivo del origen al staging desde un descriptor abierto sin enlaces y lo verifica mientras copia.

    El hash se calcula sobre los mismos bytes que se escriben. Rechaza si el archivo no es regular, si no es el
    que se planificó (dispositivo, inodo), si cambió de tamaño o fecha durante la lectura o si la ruta ya no apunta
    al mismo inodo al terminar: el contenido de un enlace o de otro archivo nunca llega al staging por esta vía.
    """
    fd_origen = _abrir_origen_sin_enlaces(origen_raiz, rel)
    try:
        st = os.fstat(fd_origen)
        if not stat.S_ISREG(st.st_mode):
            raise MigracionError(f"{rel} dejó de ser un archivo regular en el origen: no publico nada")
        if _identidad(st) != identidad:
            raise MigracionError(f"{rel} cambió en el origen desde que se planificó: no publico nada")
        h = hashlib.sha256()
        fd_dst = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd_dst, "wb") as salida, os.fdopen(fd_origen, "rb", closefd=False) as entrada:
            for bloque in iter(lambda: entrada.read(1 << 20), b""):
                h.update(bloque)
                salida.write(bloque)
            salida.flush()
            os.fsync(salida.fileno())
            os.fchmod(salida.fileno(), stat.S_IMODE(st.st_mode) | 0o600)
            os.utime(salida.fileno(), ns=(st.st_atime_ns, st.st_mtime_ns))
        despues = os.fstat(fd_origen)
        if (despues.st_size, despues.st_mtime_ns, despues.st_ino) != (st.st_size, st.st_mtime_ns, st.st_ino):
            raise MigracionError(f"{rel} cambió mientras se copiaba al staging: no publico nada")
        try:
            ahora = os.lstat(os.path.join(origen_raiz, rel))
        except OSError as e:
            raise MigracionError(f"{rel} desapareció del origen mientras se copiaba: no publico nada") from e
        if _identidad(ahora) != _identidad(despues):
            raise MigracionError(f"{rel} ya no es el mismo archivo en el origen: no publico nada")
        return {"sha256": h.hexdigest(), "bytes": st.st_size}
    finally:
        os.close(fd_origen)


def _clasificar_archivo(plan: dict, rel: str, origen: str, dst: str, origen_st: os.stat_result) -> None:
    tam = origen_st.st_size
    ruta = os.path.join(origen, rel)
    try:
        info = os.lstat(dst)
    except FileNotFoundError:
        # Un componente del destino que no sea carpeta real también bloquea la ruta.
        padre = os.path.dirname(dst)
        while padre and not os.path.lexists(padre):
            padre = os.path.dirname(padre)
        if padre and not (os.path.isdir(padre) and not os.path.islink(padre)):
            plan["conflictos"].append({"ruta": rel, "motivo": f"un componente del destino ({os.path.basename(padre)}) no es una carpeta"})
        else:
            plan["ausentes"][rel] = {"origen": ruta, "bytes": tam, "identidad": _identidad(origen_st)}
        return
    if not stat.S_ISREG(info.st_mode):
        plan["conflictos"].append({"ruta": rel, "motivo": "en el destino no es un archivo regular"})
    elif info.st_size == tam:
        try:
            igual = _sha256_origen(origen, rel, origen_st) == _sha256(dst)
        except (MigracionError, OSError):
            plan["conflictos"].append({"ruta": rel, "motivo": "cambió en el origen o en el destino mientras se clasificaba"})
            return
        if igual:
            plan["iguales"].append(rel)
        else:
            plan["difieren"].append({"ruta": rel, "bytes_origen": tam, "bytes_destino": info.st_size})
    else:
        plan["difieren"].append({"ruta": rel, "bytes_origen": tam, "bytes_destino": info.st_size})


def _leer_marca_fusion(destino: str) -> dict | None:
    try:
        with open(os.path.join(destino, MARCA_FUSION), encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return None
    return datos if isinstance(datos, dict) and datos.get("version") == VERSION else None


def _informe_fusion(origen: str, destino: str, plan: dict, *, aplicado: bool, bloqueos: list[str]) -> dict:
    ausentes = plan["ausentes"]
    return {
        "version": VERSION,
        "modo": "aplicado" if aplicado else "informe-en-seco",
        "origen": origen,
        "destino": destino,
        "bloqueos": bloqueos,
        "resumen": {
            "a_añadir": len(ausentes),
            "bytes_a_añadir": sum(v["bytes"] for v in ausentes.values()),
            "iguales": len(plan["iguales"]),
            "difieren_se_conserva_el_destino": len(plan["difieren"]),
            "conflictos": len(plan["conflictos"]),
            "omitidos_opacos": len(plan["opacos"]),
            "omitidos_enlaces": len(plan["enlaces"]),
            "omitidos_ocultos": plan["ocultos"],
            "omitidos_otros": len(plan["otros"]),
        },
        "a_añadir": [{"ruta": r, "bytes": v["bytes"]} for r, v in sorted(ausentes.items())],
        "difieren": sorted(plan["difieren"], key=lambda d: d["ruta"]),
        "conflictos": plan["conflictos"],
        "omitidos_opacos": plan["opacos"],
        "marca_destino": _leer_marca_fusion(destino),
    }


def informe_fusion(origen: str | None = None, destino: str | None = None) -> dict:
    """Informe en seco: qué se añadiría al destino. No escribe nada, ni siquiera el cerrojo."""
    origen, destino = _origen_destino_fusion(origen, destino)
    bloqueos = []
    for etiqueta, carpeta in (("el origen", origen), ("el destino", destino)):
        try:
            _exigir_carpeta_real(carpeta, etiqueta)
        except MigracionError as e:
            bloqueos.append(str(e))
    if bloqueos:
        return _informe_fusion(origen, destino, _plan_fusion_vacio(), aplicado=False, bloqueos=bloqueos)
    if _leer_marca_fusion(origen) is not None:
        bloqueos.append(f"el origen es destino de una fusión anterior ({MARCA_FUSION}): no se fusiona en círculo")
    # Solo el destino: es el que se escribe. El origen es evidencia que se lee; si cambia mientras se copia, el hash lo delata.
    activos = _cerrojos_tomados(destino)
    if activos:
        bloqueos.append(f"hay cerrojos tomados en el destino ({', '.join(activos[:5])}): para a los escritores")
    return _informe_fusion(origen, destino, _plan_fusion(origen, destino), aplicado=False, bloqueos=bloqueos)


def _plan_fusion_vacio() -> dict:
    return {"ausentes": {}, "iguales": [], "difieren": [], "conflictos": [], "opacos": [], "enlaces": [],
            "ocultos": 0, "otros": []}


def _asegurar_carpetas(destino: str, rel_dir: str, creadas: list[str]) -> None:
    """Crea las carpetas de `rel_dir` bajo `destino` una a una: nunca a través de un enlace."""
    actual = destino
    for parte in [p for p in rel_dir.split(os.sep) if p and p != "."]:
        actual = os.path.join(actual, parte)
        if not os.path.lexists(actual):
            os.mkdir(actual, 0o700)
            creadas.append(os.path.relpath(actual, destino))
        st = os.lstat(actual)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise MigracionError(f"{actual} no es una carpeta real: no publico a través de ella")


def fusionar(origen: str | None = None, destino: str | None = None) -> dict:
    """Añade al destino los archivos públicos que solo existen en el origen. Nunca sobrescribe ni toca opacos."""
    _exigir_real()
    origen, destino = _origen_destino_fusion(origen, destino)
    _exigir_carpeta_real(origen, "el origen")
    _exigir_carpeta_real(destino, "el destino")
    if _leer_marca_fusion(origen) is not None:
        raise MigracionError(f"el origen es destino de una fusión anterior ({MARCA_FUSION}): no se fusiona en círculo")
    with _cerrojo(_cerrojo_ruta()):
        activos = _cerrojos_tomados(destino)
        if activos:
            raise MigracionError(
                f"hay cerrojos tomados en el destino ({', '.join(activos[:5])}): para a los escritores y repite"
            )
        plan = _plan_fusion(origen, destino)
        if plan["conflictos"]:
            raise MigracionError(
                f"{len(plan['conflictos'])} ruta(s) del destino no admiten la fusión (p. ej. {plan['conflictos'][0]['ruta']}); "
                "revisa el informe en seco"
            )
        ausentes = plan["ausentes"]
        if not ausentes:
            return _informe_fusion(origen, destino, plan, aplicado=False, bloqueos=[])
        identificador = secrets.token_hex(4)
        sello = datetime.datetime.now().strftime("%Y%m%dT%H%M%S")
        padre = os.path.dirname(destino)
        staging = os.path.join(padre, os.path.basename(destino) + SUFIJO_STAGING_FUSION + identificador)
        respaldo = os.path.join(padre, os.path.basename(destino) + SUFIJO_RESPALDO_FUSION + sello + "-" + identificador)
        os.mkdir(staging, 0o700)
        try:
            añadidos = {}
            for rel, datos in sorted(ausentes.items()):
                dst = os.path.join(staging, rel)
                os.makedirs(os.path.dirname(dst), mode=0o700, exist_ok=True)
                añadidos[rel] = _copiar_a_staging(origen, rel, datos["identidad"], dst)
            # Respaldo y diario ANTES de publicar: si algo cae a medias, `deshacer-fusion` sabe qué es suyo.
            os.mkdir(respaldo, 0o700)
            manifiesto = {
                "version": VERSION, "id": identificador, "fecha": sello, "origen": origen, "destino": destino,
                "fase": "publicando", "añadidos": añadidos, "carpetas_creadas": [],
            }
            ruta_manifiesto = os.path.join(respaldo, "manifiesto.json")
            _escribir_json_atomico(ruta_manifiesto, manifiesto)
            creadas: list[str] = []
            publicados = []
            for rel in sorted(añadidos):
                _asegurar_carpetas(destino, os.path.dirname(rel), creadas)
                try:
                    os.link(os.path.join(staging, rel), os.path.join(destino, rel))  # falla si el nombre ya existe
                except FileExistsError:
                    continue  # apareció durante la fusión: el destino manda
                publicados.append(rel)
            for rel in publicados:
                if _sha256(os.path.join(destino, rel)) != añadidos[rel]["sha256"]:
                    raise MigracionError(f"{rel} no coincide tras publicarlo; revisa {respaldo}")
            manifiesto.update({"fase": "completa", "añadidos": {r: añadidos[r] for r in publicados},
                               "carpetas_creadas": creadas})
            _escribir_json_atomico(ruta_manifiesto, manifiesto)
            marca = _leer_marca_fusion(destino) or {"version": VERSION, "fusiones": []}
            marca["fusiones"].append({"id": identificador, "fecha": sello, "origen": origen, "respaldo": respaldo,
                                      "añadidos": len(publicados)})
            _escribir_json_atomico(os.path.join(destino, MARCA_FUSION), marca)
        finally:
            shutil.rmtree(staging, ignore_errors=True)  # carpeta propia, recién creada con nombre único
    plan["ausentes"] = {r: ausentes[r] for r in publicados}
    informe = _informe_fusion(origen, destino, plan, aplicado=True, bloqueos=[])
    informe["respaldo"] = respaldo
    return informe


def deshacer_fusion(destino: str | None = None, respaldo: str | None = None) -> dict:
    """Quita lo que añadió la última fusión (o la del `respaldo` indicado), solo si su hash sigue intacto."""
    _exigir_real()
    destino = os.path.abspath(destino or rutas.ESTADO)
    _exigir_carpeta_real(destino, "el destino")
    with _cerrojo(_cerrojo_ruta()):
        if respaldo is None:
            marca = _leer_marca_fusion(destino)
            if not marca or not marca.get("fusiones"):
                raise MigracionError(f"{destino} no tiene fusiones registradas ({MARCA_FUSION})")
            respaldo = marca["fusiones"][-1]["respaldo"]
        ruta_manifiesto = os.path.join(respaldo, "manifiesto.json")
        try:
            with open(ruta_manifiesto, encoding="utf-8") as f:
                manifiesto = json.load(f)
        except (OSError, ValueError) as e:
            raise MigracionError(f"no puedo leer el manifiesto de la fusión ({ruta_manifiesto}): {e}") from e
        if os.path.realpath(manifiesto.get("destino", "")) != os.path.realpath(destino):
            raise MigracionError("el manifiesto no corresponde a este destino")
        quitados, conservados = [], []
        for rel, datos in sorted(manifiesto.get("añadidos", {}).items()):
            ruta = os.path.join(destino, rel)
            try:
                igual = stat.S_ISREG(os.lstat(ruta).st_mode) and _sha256(ruta) == datos["sha256"]
            except FileNotFoundError:
                continue
            if igual:
                os.unlink(ruta)
                quitados.append(rel)
            else:
                conservados.append(rel)  # cambió después de la fusión: no es solo nuestro, se conserva
        for rel in sorted(manifiesto.get("carpetas_creadas", []), key=len, reverse=True):
            with contextlib.suppress(OSError):
                os.rmdir(os.path.join(destino, rel))  # solo si quedó vacía
        marca = _leer_marca_fusion(destino)
        if marca:
            marca["fusiones"] = [f for f in marca["fusiones"] if f.get("id") != manifiesto.get("id")]
            _escribir_json_atomico(os.path.join(destino, MARCA_FUSION), marca)
        return {"destino": destino, "respaldo": respaldo, "quitados": quitados, "conservados_por_haber_cambiado": conservados}



def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        prog="migracion_estado",
        description="Migración del estado heredado de Brida al volumen",
    )
    sub = ap.add_subparsers(dest="orden", required=True)
    sub.add_parser(
        "estado", help="muestra el plan y la situación actual, sin cambiar nada"
    )
    for nombre, ayuda in (
        ("migrar", "copia, verifica, publica y separa los secretos en el HOME"),
        ("revertir", "devuelve la ruta antigua como directorio real"),
    ):
        p = sub.add_parser(nombre, help=ayuda)
        p.add_argument(
            "--si",
            action="store_true",
            help="ejecuta de verdad; sin esta opción solo muestra el plan",
        )
    pf = sub.add_parser("fusionar", help="añade al estado real lo que solo existe en otro estado (informe en seco por omisión)")
    pd = sub.add_parser("deshacer-fusion", help="quita lo que añadió la última fusión, si su hash sigue intacto")
    for p in (pf, pd):
        p.add_argument("--destino", help="estado real (por omisión, el que resuelve rutas)")
        p.add_argument("--si", action="store_true", help="ejecuta de verdad; sin esta opción solo informa")
    pf.add_argument("--origen", help="estado con lo que falta (por omisión, el del volumen)")
    pd.add_argument("--respaldo", help="carpeta de respaldo de la fusión a deshacer (por omisión, la última)")
    args = ap.parse_args(argv)
    if args.orden in ("fusionar", "deshacer-fusion"):
        try:
            if args.orden == "fusionar":
                resultado = (fusionar if args.si else informe_fusion)(args.origen, args.destino)
            elif args.si:
                resultado = deshacer_fusion(args.destino, args.respaldo)
            else:
                print("deshacer-fusion solo se ejecuta con --si; sin él no hay nada que mostrar.", file=sys.stderr)
                return 2
        except (MigracionError, OSError) as e:
            print(f"ERROR: {e}", file=sys.stderr)
            return 1
        print(json.dumps(resultado, ensure_ascii=False, indent=2))
        if not args.si:
            print("Informe en seco: no se ha cambiado nada. Añade --si para fusionar.", file=sys.stderr)
        return 0
    if args.orden == "estado":
        print(json.dumps(estado(), ensure_ascii=False, indent=2))
        return 0
    if not args.si:
        print(json.dumps(estado(), ensure_ascii=False, indent=2))
        print(
            "Nada cambiado. Añade --si para ejecutar «" + args.orden + "».",
            file=sys.stderr,
        )
        return 2
    try:
        resultado = migrar() if args.orden == "migrar" else revertir()
    except (MigracionError, rutas.SinNvme, OSError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        for nota in getattr(e, "__notes__", []):
            print(f"  {nota}", file=sys.stderr)  # p. ej. «se termina al repetir»: sin esto el aviso se pierde
        return 1
    print(json.dumps(resultado, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
