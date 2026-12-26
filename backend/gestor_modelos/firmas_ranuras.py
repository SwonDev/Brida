"""Ranuras de pruebas: fijado por identidad de la ruta, recorrido sin enlaces y registro de claves de la ranura."""
from __future__ import annotations

import json
import os
import re
import stat
import time

from . import rutas
from .identidad import anterior as nombre_anterior

from .firmas_nucleo import (
    ACCIONES_RANURA,
    AMBITO_REAL,
    ETIQUETA_BRIDA_PRUEBAS,
    VERSION_REGISTRO,
    VERSION_REGISTRO_RANURA,
    _entrada_clave,
    _validar_entrada_clave,
)
from .firmas_almacen import (
    _exigir_volumen_abierto,
)


def _ambito_actual(pin: "_Pin | None") -> dict:
    if pin is None:
        return dict(AMBITO_REAL)
    numero = os.path.basename(os.path.dirname(pin.almacen))
    if not RE_NUMERO_RANURA.fullmatch(numero):
        raise ValueError("ranura no válida")
    return {"tipo": "ranura", "numero": int(numero)}


# ── Ranuras de pruebas ──────────────────────────────────────────────────────────────────── Modelo de amenaza: la
# confirmación firmada existe para que un agente o cualquier proceso no ejecute acciones reales sin un humano. Una firma
# de ranura solo se acepta si TODOS los datos efectivos del backend están dentro de UNA misma ranura: la config
# (`rutas.CONFIG_DIR_RAICES`) y toda ruta absoluta de `rutas`. Así una clave de ranura, falsificada o no, solo puede
# tocar datos de prueba desechables. Cualquier raíz real (o dos ranuras, o un enlace que sale de la ranura) falla
# cerrado. Por defecto, toda ruta absoluta de `rutas` cuenta como dato: un atributo nuevo entra en la comprobación sin
# decisión explícita (ver RUTAS_SIN_DATOS).
RAIZ_RANURAS = None  # Los tests la sustituyen; en producción se deriva de `_raiz_ranuras_derivada()`.
REGISTRO_RANURA = "firma-ranura.json"
RE_NUMERO_RANURA = re.compile(r"[1-9]|1[0-2]")
# Atributos de `rutas` que son identidad de la cuenta, binarios o rutas de solo lectura, no datos de Brida.
# ESTADO_NO_DECLARADO (rutas.py:532) es el placeholder del estado partido: una raíz de volumen
# no montada, un valor fijo por diseño, nunca un dato de Brida; no contarlo como dato mantiene la
# comprobación de ranura cerrada sin excluir rutas por existencia.
RUTAS_SIN_DATOS = frozenset({"H", "H_CANONICO", "ACCESO", "BACKEND", "PYTHON_HF", "PYTHON_CONTROL",
                             "PATH_COMPLETO", "ESTADO_NO_DECLARADO"})


# El volumen de datos de Brida se resuelve al usarlo, nunca al importar (`rutas.nvme_real()`: importar `firmas` no
# toca ningún volumen). No depende de rutas dentro de una ranura. Modelo de amenaza:
# un proceso del mismo usuario ya puede crear o escribir `builds/ranuras/<n>` en el volumen real; la raíz no eleva
# privilegios, solo delimita qué datos se aceptan. `_VOLUMEN_SIN_RESOLVER` es el dirname del `nvme_real()` sin resolver.
_VOLUMEN_SIN_RESOLVER = os.path.join(os.sep, "Volumes", rutas.NVME_NO_MONTADO)


def _raiz_ranuras_derivada() -> str:
    """`builds/ranuras` de los datos de Brida: la carpeta que una instalación anterior dejó en su volumen, si existe, o
    la de este Mac. Es la misma regla que `AlmacenBrida.prefijoDeRanuras` y nunca crea nada.

    Con `GESTOR_PRUEBA_RAIZ` activo (E2E de ranura) el volumen real debe estar resuelto: si no, ValueError, porque
    la ranura no puede comprobarse y la firma no puede caer en la config real teniendo datos de ranura.
    Sin esa variable, un volumen sin resolver deja la raíz fuera de cualquier dato y la
    firma opera con la config real, como siempre; la suite sustituye `RAIZ_RANURAS` de forma explícita."""
    volumen = os.path.dirname(os.path.abspath(rutas.nvme_real()))
    if rutas.raiz_de_prueba_pedida() and volumen == _VOLUMEN_SIN_RESOLVER:
        raise ValueError("la ranura de pruebas exige el volumen real de datos y no se pudo resolver con "
                         "GESTOR_PRUEBA_RAIZ activo: comprueba el almacenamiento configurado en Brida")
    anterior = nombre_anterior("carpeta_datos")
    if anterior and os.path.isdir(os.path.join(volumen, anterior)):
        return os.path.join(volumen, anterior, "builds", "ranuras")
    return os.path.join(rutas.H, "Library", "Application Support", "Brida", "builds", "ranuras")


def _raiz_ranuras() -> str:
    return RAIZ_RANURAS if RAIZ_RANURAS is not None else _raiz_ranuras_derivada()


def _rutas_datos() -> dict[str, str]:
    """Las rutas absolutas de `rutas` que son datos (y la config efectiva), por nombre de atributo."""
    datos = {nombre: valor for nombre, valor in vars(rutas).items()
             if not nombre.startswith("_") and nombre not in RUTAS_SIN_DATOS
             and isinstance(valor, str) and os.path.isabs(valor)}
    datos["CONFIG_DIR_RAICES"] = rutas.CONFIG_DIR_RAICES
    # Los secretos viven en la carpeta EFECTIVA: la real del HOME, o la del sandbox en PRUEBA (`ESTADO_FIRMAS` solo es la
    # constante del HOME real y en PRUEBA no se usa).
    datos["ESTADO_FIRMAS"] = rutas.carpeta_firmas()
    return datos


def _partes(ruta: str) -> list[str]:
    return [p for p in os.path.abspath(ruta).split(os.sep) if p]


def _bajo(ruta: str, base: str) -> bool:
    return os.path.commonpath([base, ruta]) == base


def _cerrar(fd: int | None) -> None:
    if fd is not None:
        try:
            os.close(fd)
        except OSError:
            pass


def _identidad(fd: int) -> tuple[int, int]:
    info = os.fstat(fd)
    return info.st_dev, info.st_ino


def _recorrer(ruta: str, *, conservar: bool = False):
    """Recorre la ruta absoluta `ruta` desde `/`. Cada directorio se abre con `O_NOFOLLOW` relativo al descriptor del
    anterior: lo que se recorre es el inodo abierto, no un nombre que pueda cambiarse entre dos pasos. Devuelve
    (ids, faltan, fd): ids = [(dev, ino)] de cada componente existente, desde `/`; faltan = componentes que no existen;
    fd = descriptor del último directorio si `conservar` (si no, None). ValueError si un componente existente es un
    enlace, o si un componente intermedio no es un directorio."""
    partes = _partes(ruta)
    abiertos: list[int] = []
    ids: list[tuple[int, int]] = []
    faltan: list[str] = []
    es_hoja_fichero = False
    try:
        actual = os.open(os.sep, os.O_RDONLY | os.O_DIRECTORY)
        abiertos.append(actual)
        ids.append(_identidad(actual))
        for i, parte in enumerate(partes):
            try:
                nuevo = os.open(parte, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=actual)
            except FileNotFoundError:
                faltan = partes[i:]
                break
            except OSError as error:
                try:
                    hoja = os.stat(parte, dir_fd=actual, follow_symlinks=False)
                except FileNotFoundError:
                    faltan = partes[i:]
                    break
                except OSError as fallo:
                    raise ValueError(f"{ruta}: no se puede inspeccionar «{parte}»") from fallo
                if stat.S_ISLNK(hoja.st_mode) or i != len(partes) - 1:
                    raise ValueError(f"{ruta}: «{parte}» es un enlace simbólico o no es un directorio") from error
                ids.append((hoja.st_dev, hoja.st_ino))
                es_hoja_fichero = True
                break
            abiertos.append(nuevo)
            actual = nuevo
            ids.append(_identidad(nuevo))
        retenido = None
        if conservar and not faltan and not es_hoja_fichero:
            retenido = abiertos.pop()
        return ids, faltan, retenido
    finally:
        for fd in abiertos:
            _cerrar(fd)


class _Pin:
    """Ranura fijada: identidades de la raíz, de cada dato y del almacén, más el descriptor del almacén. `revalidar()`
    recorre otra vez todo y falla si alguna identidad cambió desde que se fijó."""

    def __init__(self, raiz: str, almacen: str, fd: int, ids_raiz, ids_almacen, datos):
        self.raiz, self.almacen, self.fd = raiz, almacen, fd
        self._ids_raiz, self._ids_almacen, self._datos = ids_raiz, ids_almacen, datos

    def revalidar(self) -> None:
        # Antes de recorrer otra vez la ranura, sus datos y el almacén se comprueba con plazo que la carpeta se abre:
        # si el volumen se bloquea entre fijar y revalidar, la acción se rechaza en vez de quedarse colgada.
        _exigir_volumen_abierto(self.raiz)
        ids, faltan, _ = _recorrer(self.raiz)
        if faltan or ids != self._ids_raiz:
            raise ValueError("la raíz de ranuras cambió")
        for valor, (ids_esperados, faltan_esperados) in self._datos.items():
            _exigir_volumen_abierto(valor)
            ids_ahora, faltan_ahora, _ = _recorrer(valor)
            if faltan_esperados:
                # Dato que no existía al fijar: lo que se crea después es normal (la app escribe sus carpetas). Vale
                # mientras sus ancestros existentes sigan siendo los mismos; un enlace creado en su sitio falla en
                # `_recorrer` (componente enlazado) y un ancestro cambiado no cuadra con su identidad.
                if ids_ahora[:len(ids_esperados)] != ids_esperados:
                    raise ValueError(f"un dato de la ranura cambió: {valor}")
            elif (ids_ahora, faltan_ahora) != (ids_esperados, faltan_esperados):
                raise ValueError(f"un dato de la ranura cambió: {valor}")
        _exigir_volumen_abierto(self.almacen)
        ids, faltan, retenido = _recorrer(self.almacen, conservar=True)
        try:
            if faltan or ids != self._ids_almacen or retenido is None or _identidad(self.fd) != ids[-1] \
                    or _identidad(retenido) != ids[-1]:
                raise ValueError("el almacén de la ranura cambió")
        finally:
            _cerrar(retenido)

    def cerrar(self) -> None:
        _cerrar(self.fd)
        self.fd = None


def _fijar_ranura() -> _Pin | None:
    """Fija la ranura que opera este backend, o None si ninguna ruta de datos cae bajo la raíz de ranuras (config real).
    Falla cerrado con ValueError si la raíz pasa por un enlace, si hay datos fuera de la ranura, en dos ranuras, en una
    ranura no válida, si el almacén no es un directorio real o si con `GESTOR_PRUEBA_RAIZ` activo el volumen real de
    datos no se resuelve. La pertenencia se decide por identidad (dev, ino) de cada componente recorrido con
    descriptores, no por nombres."""
    raiz = os.path.abspath(_raiz_ranuras())
    _exigir_volumen_abierto(raiz)
    partes_raiz = _partes(raiz)
    k = len(partes_raiz)
    ids_raiz, faltan_raiz, _ = _recorrer(raiz)   # ValueError si la raíz pasa por un enlace (aunque no haya datos)
    raiz_existe = not faltan_raiz and len(ids_raiz) == k + 1
    dentro: dict[str, tuple] = {}
    fuera: list[str] = []
    for nombre, valor in _rutas_datos().items():
        partes = _partes(valor)
        if partes[:k] != partes_raiz:
            real = os.path.realpath(valor)
            if _bajo(real, raiz):
                raise ValueError(f"{nombre}: su ruta real cae en la ranura por un enlace")
            fuera.append(nombre)
            continue
        if len(partes) == k or not RE_NUMERO_RANURA.fullmatch(partes[k]) or not raiz_existe:
            raise ValueError(f"{nombre}: ranura no válida o inexistente")
        _exigir_volumen_abierto(valor)
        ids, faltan, _ = _recorrer(valor)
        if len(ids) < k + 2 or ids[k] != ids_raiz[k]:
            raise ValueError(f"{nombre}: la ranura no existe o la raíz cambió")
        dentro[nombre] = (partes[k], ids[k + 1], ids, faltan, valor)
    if not dentro:
        return None
    if fuera:
        raise ValueError("datos fuera de la ranura: " + ", ".join(sorted(fuera)))
    numeros = {v[0] for v in dentro.values()}
    identidades = {v[1] for v in dentro.values()}
    if len(numeros) != 1 or len(identidades) != 1:
        raise ValueError("datos fuera de la ranura: " + ", ".join(sorted(numeros)))
    carpeta = os.path.join(raiz, numeros.pop())
    almacen = os.path.join(carpeta, "almacen")
    _exigir_volumen_abierto(almacen)
    ids_almacen, faltan, fd = _recorrer(almacen, conservar=True)
    if faltan or len(ids_almacen) != k + 3 or ids_almacen[k + 1] != identidades.pop() or fd is None:
        _cerrar(fd)
        raise ValueError(almacen)
    datos = {v[4]: (v[2], v[3]) for v in dentro.values()}
    return _Pin(raiz, almacen, fd, ids_raiz, ids_almacen, datos)


def raiz_ranura() -> str | None:
    """El almacén de la ranura que opera este backend, o None si opera con la config real (ninguna ruta de datos está
    bajo la raíz de ranuras). ValueError si la ranura no es válida: falla cerrado y nunca cae en la config real."""
    pin = _fijar_ranura()
    if pin is None:
        return None
    try:
        return pin.almacen
    finally:
        pin.cerrar()


def _cargar_registro_ranura(pin: _Pin) -> list[dict]:
    """Todas las entradas de `firma-ranura.json` del almacén fijado (vacío si no existe), leídas por descriptor del
    almacén: un nombre redirigido no cambia el fichero que se lee. Fichero no regular, enlace, de otro usuario o con
    permisos abiertos: ValueError."""
    ruta = os.path.join(pin.almacen, REGISTRO_RANURA)
    try:
        fd = os.open(REGISTRO_RANURA, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=pin.fd)
    except FileNotFoundError:
        return []
    except OSError as error:
        raise ValueError(ruta) from error
    with os.fdopen(fd, encoding="utf-8") as archivo:
        info = os.fstat(archivo.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError(ruta)
        try:
            datos = json.load(archivo)
        except ValueError as error:
            raise ValueError(ruta) from error
    if not isinstance(datos, dict):
        raise ValueError(ruta)
    version, claves = datos.get("version_registro"), datos.get("claves")
    # Entero exacto: `true` no vale como 1.
    if type(version) is not int or version not in (1, VERSION_REGISTRO_RANURA) or not isinstance(claves, list) \
            or not all(isinstance(x, dict) for x in claves):
        raise ValueError(ruta)
    if version == 1:
        salida = []
        for x in claves:
            if not isinstance(x.get("clave_publica"), str) or not isinstance(x.get("huella_clave"), str) \
                    or x.get("estado") not in ("activa", "revocada"):
                raise ValueError(ruta)
            salida.append(_entrada_clave(ETIQUETA_BRIDA_PRUEBAS, x["clave_publica"], x["huella_clave"],
                                         x.get("registrada_el") or time.strftime("%F %T"), x["estado"],
                                         x.get("revocada_el"), ambito=_ambito_actual(pin),
                                         acciones=list(ACCIONES_RANURA)))
        return salida
    salida = [_validar_entrada_clave(x, version=VERSION_REGISTRO) for x in claves]
    for x in salida:
        if x["ambito"].get("tipo") != "ranura":
            raise ValueError(ruta)
    return salida
