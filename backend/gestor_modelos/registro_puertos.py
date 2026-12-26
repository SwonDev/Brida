"""Registro común de puertos compartidos; `servicios.json` es su única fuente.

Un puerto guardado es de su modelo aunque esté apagado o lo ocupe otro programa: nunca se da a otro. Solo se comprueba
al arrancar ese modelo, y solo él puede cambiar entonces. El catálogo lleva una copia; quien lo lee la pone al día con
`con_puertos_vigentes`, así que un cambio vale desde que se guarda aquí, aunque el catálogo no se pueda rehacer.
"""
from __future__ import annotations

import collections
import contextlib
import os
import re
import socket
import subprocess
import sys
import time

from . import idioma, rutas, util

PREFIJO = rutas.ETIQUETA + ".modelo."
RANGO_DEFECTO = (8810, 8889)
PUERTO_MINIMO = 1024
PUERTO_MAXIMO = 65535
FIN_MAXIMO = PUERTO_MAXIMO - 20000   # varios adaptadores usan además el puerto 20.000 más arriba para su motor
# Los motores que no abren un puerto que el sistema aún no ha soltado: Qwegn escucha con `NWListener`, que falla aunque
# se le pida reutilizar la dirección si antes lo tuvo otro tipo de servidor.
NO_REABREN = frozenset({"qwegn"})
ESPERA_CIERRE_S = 30


class PuertoFijoOcupado(ValueError):
    """El puerto fijado está ocupado por algo que no es el servicio registrado.

    `ocupado_por` dice quién lo usa, si se sabe: `{"tipo": "modelo"|"programa"|"proceso", "id", "nombre", "pid"}`."""

    def __init__(self, mensaje: str, ocupado_por: dict | None = None):
        super().__init__(mensaje)
        self.ocupado_por = ocupado_por


class RangoAgotado(ValueError):
    """No quedan puertos disponibles dentro del rango configurado."""


class SinComprobar(OSError):
    """No se ha podido saber quién tiene el puerto: no se cambia, no se niega ni se arranca nada."""

    def __init__(self, puerto: int):
        super().__init__(idioma.texto("puerto_sin_comprobar", puerto=str(puerto)))


class ServicioActivo(ValueError):
    """No se puede mover un servicio que aún está escuchando."""


def validar_puerto(puerto: int) -> int:
    if isinstance(puerto, bool) or not isinstance(puerto, int) or not PUERTO_MINIMO <= puerto <= PUERTO_MAXIMO:
        raise ValueError("el puerto debe estar entre 1024 y 65535")
    return puerto


def validar_rango(inicio: int, fin: int) -> tuple[int, int]:
    validar_puerto(inicio)
    validar_puerto(fin)
    if inicio > fin:
        raise ValueError("el inicio del rango debe ser menor o igual que el final")
    return inicio, fin


def rango_configurado() -> range:
    configurado = rutas.ajuste("puertos_rango") or RANGO_DEFECTO
    try:
        inicio, fin = validar_rango(*configurado)
    except (TypeError, ValueError):
        inicio, fin = RANGO_DEFECTO
    return range(inicio, fin + 1)


def _se_puede_abrir(puerto: int, reabrir: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, reabrir)
        try:
            s.bind(("127.0.0.1", int(puerto)))
        except OSError:
            return False
        return True


def puerto_sin_soltar(puerto: int) -> bool:
    """Si alguien tiene el puerto o el sistema aún no lo ha soltado del todo (TIME_WAIT)."""
    return not _se_puede_abrir(puerto, 0)


def puerto_ocupado(puerto: int) -> bool:
    """Si alguien tiene el puerto en el loopback, sin tocar su proceso ni enviarle nada.

    Uno que se acaba de cerrar (TIME_WAIT) está libre, porque casi todos los motores lo reabren (los que no, en
    `NO_REABREN`): darlo por ocupado cambiaría de puerto al modelo que se reinicia."""
    if not puerto_sin_soltar(puerto):
        return False
    if not _se_puede_abrir(puerto, 1):
        return True
    # También se deja reabrir si alguien escucha en todas las interfaces: lo distingue que conteste.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(1)
        return s.connect_ex(("127.0.0.1", int(puerto))) == 0


_SIN_RESPUESTA = -1
_NO_LO_CONOCE = 113   # con lo que sale `launchctl list` si launchd no conoce el servicio; con otro código falló él
PARADO_S = 3   # segundos seguidos que tiene que llevar parado un servicio que se vio arrancar para darlo por cerrado
SIN_ARRANCAR_S = 12   # y uno que no: launchd deja pasar diez entre dos arranques seguidos del mismo


def _pid_del_servicio(servicio: str) -> int | None:
    """El proceso que launchd tiene para `servicio`: 0 si está parado, None si no lo conoce y `_SIN_RESPUESTA` si no
    contesta o falla: entonces no se sabe."""
    try:
        r = subprocess.run(["launchctl", "list", servicio], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return _SIN_RESPUESTA
    pid = re.search(r'"PID" = (\d+);', r.stdout)
    if pid:
        return int(pid.group(1))
    return {0: 0, _NO_LO_CONOCE: None}.get(r.returncode, _SIN_RESPUESTA)


def pid_con_calma(servicio: str) -> int | None:
    """`_pid_del_servicio` para quien decide con una sola pregunta: la repite, hasta tres veces, si launchd no contesta."""
    pid = _SIN_RESPUESTA
    for _ in range(3):
        if (pid := _pid_del_servicio(servicio)) != _SIN_RESPUESTA:
            break
    return pid


def puede_seguir(servicio: str) -> bool:
    """Si launchd tiene en marcha el proceso de `servicio`, o no contesta y puede tenerlo."""
    return _pid_del_servicio(servicio) not in (0, None)


class Arranque:
    """Lo que se ve de un servicio mientras se espera a que responda."""

    def __init__(self, servicio: str | None):
        self.servicio, self.visto, self.parado = servicio, False, 0

    def cerrado(self) -> bool:
        """Si se cerró al arrancar. Se pregunta una vez por segundo. Que launchd no conteste o no lo conozca no dice que
        esté parado."""
        pid = _pid_del_servicio(self.servicio) if self.servicio else None
        self.visto = self.visto or pid is not None and pid > 0
        self.parado = self.parado + 1 if pid == 0 else 0
        return self.parado >= (PARADO_S if self.visto else SIN_ARRANCAR_S)


def esperar_a_que_salga(servicio: str, pid: int | None, plazo: float = 5) -> None:
    """Espera a que `pid`, que ya dijo que no carga, deje de ser el proceso de `servicio`: encenderlo antes no haría nada.
    Que launchd no conteste no dice que haya salido."""
    fin = time.monotonic() + plazo
    while pid and _pid_del_servicio(servicio) in (pid, _SIN_RESPUESTA) and time.monotonic() < fin:
        time.sleep(0.1)


def puerto_propietario(ident: str, puerto: int) -> bool | None:
    """Si quien escucha es el servicio de `ident`, según launchd y el núcleo; `None` si alguno de los dos no contesta."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", ident):
        return False
    pid = pid_con_calma(PREFIJO + ident)
    if pid == _SIN_RESPUESTA:
        return None
    from . import procesos
    return bool(pid) and procesos.escucha_el_proceso(puerto, pid)


def _anuncia(puerto: int, nombres: set[str]) -> bool | None:
    """Si `/v1/models` de ese puerto dice servir alguno de `nombres`. `None` si no contesta a tiempo: no ha dicho que no."""
    from . import procesos
    try:
        datos = procesos.http_json(int(puerto), "/v1/models", 3, tarda=True)
    except TimeoutError:
        return None
    modelos = datos.get("data") if isinstance(datos, dict) else None
    ids = [m.get("id") for m in modelos if isinstance(m, dict)] if isinstance(modelos, list) else []
    return any(isinstance(i, str) and i in nombres for i in ids)


def nombres_anunciados(ident: str, spec: dict) -> set[str]:
    """Los nombres con los que el servidor de `ident` puede anunciarlo: el suyo o el de sus pesos."""
    pesos = [v for v in (spec.get("ruta"), spec.get("pesos")) if isinstance(v, str) and v]
    return {ident, *pesos, *(os.path.basename(v.rstrip("/")) for v in pesos)}


def es_su_servidor(ident: str, spec: dict, puerto: int, *,
                   sin_servicio: bool | None = None) -> tuple[bool | None, int | None]:
    """¿Quien contesta en `puerto` es el servidor de `ident`? Con el proceso que escucha, si se sabe, para recordarlo. `None`
    si no se ha podido saber, que no es un «no»: ni se le manda nada, ni se enciende otro.

    Si launchd conoce su servicio, tiene que ser ese proceso o un descendiente. Si no, `/v1/models` tiene que anunciar el
    modelo; con `sin_servicio`, vale eso en su lugar (los servidores de otras modalidades no anuncian nada)."""
    from . import procesos
    servicio = (spec.get("compartido") or {}).get("servicio") or spec.get("servicio")
    pid = _pid_del_servicio(servicio) if servicio else None
    if pid is None and sin_servicio is not None:
        suyo = sin_servicio
    elif pid is None:
        suyo = _anuncia(puerto, nombres_anunciados(ident, spec))
    elif pid == _SIN_RESPUESTA:   # que lo anuncie basta; que no lo anuncie no dice que sea otro
        suyo = _anuncia(puerto, nombres_anunciados(ident, spec)) or None
    else:
        suyo = pid > 0 and procesos.escucha_el_proceso(puerto, pid)
    escuchan = procesos.oyentes(puerto)
    if suyo is False and (escuchan is None or not escuchan and not puerto_ocupado(puerto)):
        suyo = None   # contestó y ya no escucha nadie: el suyo se estaba cerrando
    return suyo, next(iter(escuchan or ()), None) if suyo else None


def _servicio(ident: str, entrada: dict) -> str:
    """La etiqueta del servicio de `ident`. La heredada se cambia por la vigente: launchd ya no la conoce."""
    guardada = entrada.get("servicio")
    return guardada if guardada and guardada != rutas.etiqueta_heredada(f"modelo.{ident}") else PREFIJO + ident


def leer(ruta: str | None = None) -> dict:
    """El registro tal como está ahora; vacío si falta o no se entiende."""
    datos = util.leer_json(ruta or rutas.SERVICIOS, {})
    return datos if isinstance(datos, dict) else {}


@contextlib.contextmanager
def _turno(archivo: str):
    """El turno para leer el registro, decidir y guardarlo: dos arranques a la vez no se pisan ni eligen lo mismo."""
    turno = util.cerrojo(archivo + ".lock")
    try:
        turno.__enter__()
    except util.ErrorAperturaCerrojo as error:
        raise OSError(error.errno, error.strerror, archivo) from None   # el que no se puede escribir es el registro
    try:
        yield
    finally:
        turno.__exit__(None, None, None)


def puerto_vigente(ident: str, puerto, ruta: str | None = None):
    """El puerto que `ident` tiene ahora en el registro; `puerto` si no tiene ninguno. Quien espera a un modelo lo
    pregunta en cada intento, porque puede cambiar al arrancar."""
    entrada = leer(ruta).get(ident)
    vigente = entrada.get("puerto") if isinstance(entrada, dict) else None
    return vigente if es_puerto(vigente) else puerto


def con_puertos_vigentes(catalogo: dict, registro: dict | None = None) -> dict:
    """`catalogo` con el servidor compartido de cada modelo como está en el registro, que manda sobre su copia."""
    for ident, vigente in (leer() if registro is None else registro).items():
        spec = catalogo.get(ident)
        compartido = spec.get("compartido") if isinstance(spec, dict) else None
        if compartido and isinstance(compartido, dict) and isinstance(vigente, dict) and es_puerto(vigente.get("puerto")):
            catalogo[ident] = {**spec, "compartido": {**compartido, **vigente}}
    return catalogo


def es_puerto(valor) -> bool:
    return isinstance(valor, int) and not isinstance(valor, bool) and PUERTO_MINIMO <= valor <= PUERTO_MAXIMO


def guardados(registro: dict, salvo: str | None = None) -> set[int]:
    """Los puertos que ya tienen los demás modelos, estén o no en el catálogo."""
    return {e["puerto"] for otro, e in registro.items()
            if otro != salvo and isinstance(e, dict) and es_puerto(e.get("puerto"))}


def _rango(rango) -> range:
    if rango is None:
        return rango_configurado()
    inicio, fin = (rango.start, rango.stop - 1) if isinstance(rango, range) else rango
    validar_rango(inicio, fin)
    return range(inicio, fin + 1)


def _agotado(inicio: int, fin: int) -> RangoAgotado:
    return RangoAgotado(f"no quedan puertos libres en el rango {inicio}–{fin}")


def _libre(disponibles: range, de_otros: set[int], esta_ocupado) -> int:
    """El primero que nadie tiene: ni otro modelo, ni un gestor o la API de Brida, ni un programa que lo esté usando."""
    from . import puertos_gestores
    no_se_dan = de_otros | puertos_gestores.reservados()
    puerto = next((p for p in disponibles if p not in no_se_dan and not esta_ocupado(p)), None)
    if puerto is None:
        raise _agotado(disponibles.start, disponibles.stop - 1)
    return puerto


def _validar_ident(ident) -> None:
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", str(ident)):
        raise ValueError("el identificador del modelo no es válido para un servicio")


def _entrada_nueva(ident: str, previo: dict, puerto: int) -> dict:
    return {"puerto": puerto, "servicio": _servicio(ident, previo), "puerto_fijo": previo.get("puerto_fijo") is True}


def planificar(catalogo: dict, anteriores: dict, *, rango=None, ocupado=None, propietario=None) -> dict:
    """Un puerto distinto para cada modelo del catálogo.

    Quien ya tiene uno lo conserva, sin mirar quién lo ocupa ahora: eso se comprueba al arrancarlo. Solo se asigna otro
    a quien no lo tiene, a quien comparte el suyo y a quien quedó fuera del rango y no lo está usando."""
    disponibles = _rango(rango)
    antes = anteriores if isinstance(anteriores, dict) else {}
    esta_ocupado, es_propietario = ocupado or puerto_ocupado, propietario or puerto_propietario
    for ident in catalogo:
        _validar_ident(ident)
    previos = {ident: antes[ident] if isinstance(antes.get(ident), dict) else {} for ident in catalogo}
    ya_dados, usados, resultado = guardados(antes), set(), {}
    veces = collections.Counter(p.get("puerto") for p in previos.values() if es_puerto(p.get("puerto")))

    def turno_de(ident: str) -> tuple[bool, bool, str]:
        """Si dos comparten puerto, lo conserva el fijado y, si no lo hay, el que lo está usando."""
        puerto, fijo = previos[ident].get("puerto"), previos[ident].get("puerto_fijo") is True
        sirve = not fijo and veces.get(puerto, 0) > 1 and esta_ocupado(puerto) and es_propietario(ident, puerto) is True
        return not fijo, not sirve, ident
    for ident in sorted(catalogo, key=turno_de):
        previo = previos[ident]
        puerto = previo.get("puerto")
        if previo.get("puerto_fijo") is True:
            if validar_puerto(puerto) in usados:
                raise PuertoFijoOcupado(f"el puerto fijo {puerto} de «{ident}» está ocupado")
        elif not (es_puerto(puerto) and puerto not in usados
                  # Sin saber si lo está usando, se queda con el que tiene.
                  and (puerto in disponibles or (esta_ocupado(puerto) and es_propietario(ident, puerto) is not False))):
            puerto = _libre(disponibles, ya_dados | usados, esta_ocupado)
        usados.add(puerto)
        resultado[ident] = _entrada_nueva(ident, previo, puerto)
    return {ident: resultado[ident] for ident in sorted(resultado)}


def sincronizar(catalogo: dict, *, ruta: str | None = None, guardar: bool = True) -> tuple[dict, dict]:
    """El registro que había y el del catálogo entero, ya guardado: lo que tarde quien llama en aplicarlo no deshace
    el puerto que un arranque cambie entretanto."""
    archivo = ruta or rutas.SERVICIOS
    if not guardar:
        previos = leer(archivo)
        return previos, planificar(catalogo, previos)
    with _turno(archivo):
        previos = leer(archivo)
        plan = planificar(catalogo, previos)
        if plan != previos:
            util.guardar_json(archivo, plan)
    return previos, plan


def desfasado(spec: dict, entrada: dict) -> bool:
    """¿La copia del catálogo dice otra cosa que el registro?"""
    compartido = spec.get("compartido")
    compartido = compartido if isinstance(compartido, dict) else {}
    return any(compartido.get(campo) != valor or type(compartido.get(campo)) is not type(valor)
               for campo, valor in entrada.items())


def reservado_por(registro: dict, ident: str, puerto: int, instancias: dict | None = None) -> dict | None:
    """Otro modelo o un programa que ya tiene ese puerto en Brida, aunque ahora esté apagado."""
    for otro, datos in sorted(registro.items()):
        if otro != ident and isinstance(datos, dict) and datos.get("puerto") == puerto:
            return {"tipo": "modelo", "id": otro, "nombre": otro, "pid": None}
    if instancias is None:
        from .estado import instancias as leer
        try:
            instancias = leer()
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            instancias = {}   # sin registro de programas no hay nada que comparar
    for nombre, suyos in sorted(instancias.items()):
        if puerto in suyos:
            from .estado import nombre_harness
            return {"tipo": "programa", "id": nombre, "nombre": nombre_harness(nombre), "pid": None}
    return None


def quien_escucha(puerto: int) -> dict | None:
    """El proceso que escucha en ese puerto, por su nombre. Nada si es de otro usuario o ya se fue."""
    from . import procesos
    pid = next(iter(procesos.oyentes(puerto) or ()), None)
    return {"tipo": "proceso", "id": None, "nombre": procesos.nombre_de(pid) or None, "pid": pid} if pid else None


def _ocupado(puerto: int, quien: dict | None) -> PuertoFijoOcupado:
    if quien is None or not quien["nombre"]:
        return PuertoFijoOcupado(f"el puerto {puerto} está ocupado por otro proceso", quien)
    if quien["tipo"] == "proceso":
        return PuertoFijoOcupado(f"el puerto {puerto} lo usa {quien['nombre']} (proceso {quien['pid']})", quien)
    return PuertoFijoOcupado(f"el puerto {puerto} es de «{quien['nombre']}»", quien)


def orden_json(ident: str, valor: str, *, sincronizar) -> dict:
    """`puerto <id> <n|auto> --json`: fija o suelta el puerto y, si no puede, dice quién lo ocupa."""
    codigo, mensaje, quien = None, None, None
    try:
        cambio = fijar(ident, None if valor == "auto" else int(valor))
        if not sincronizar():
            codigo = "sincronizar"
            mensaje = "se guardó el ajuste, pero no se pudo sincronizar el catálogo y el servicio"
    except PuertoFijoOcupado as error:
        codigo, mensaje, quien = "puerto-ocupado", str(error), error.ocupado_por
    except ServicioActivo as error:
        codigo, mensaje = "servicio-activo", str(error)
    except ValueError as error:
        codigo, mensaje = "valor", str(error)
    except (OSError, subprocess.SubprocessError) as error:
        codigo, mensaje = "ejecucion", str(error)
    hecho = codigo in (None, "sincronizar")
    return {"version_contrato": 1, "error": {"codigo": codigo, "mensaje": mensaje} if codigo else None,
            "modelo": ident, "puerto": cambio["puerto"] if hecho else None,
            "puerto_fijo": cambio["puerto_fijo"] if hecho else None, "ocupado_por": quien}


def fijar(ident: str, puerto: int | None, *, ruta: str | None = None, ocupado=None, propietario=None,
          instancias: dict | None = None) -> dict:
    """Fija o libera el pin del usuario; mover un servicio activo se rechaza sin modificar el registro."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", str(ident)):
        raise ValueError("el identificador del modelo no es válido")
    if puerto is not None:
        puerto = validar_puerto(puerto)
    archivo = ruta or rutas.SERVICIOS
    with _turno(archivo):
        return _fijar(ident, puerto, archivo, ocupado or puerto_ocupado, propietario or puerto_propietario, instancias)


def _fijar(ident: str, puerto: int | None, archivo: str, esta_ocupado, es_propietario, instancias) -> dict:
    datos = util.leer_json(archivo, {})
    if not isinstance(datos, dict):
        raise ValueError("el registro de puertos no tiene un formato válido")
    anterior = datos.get(ident)
    if not isinstance(anterior, dict):
        if puerto is None:
            raise ValueError(f"«{ident}» todavía no tiene un puerto registrado")
        if ident not in _del_catalogo():
            raise ValueError(f"«{ident}» no está en el catálogo de modelos")
        anterior = {"servicio": PREFIJO + ident}
    actual = anterior.get("puerto")
    if actual is not None:
        actual = validar_puerto(actual)
    if puerto is not None:
        if actual and puerto != actual and esta_ocupado(actual) and _es_suyo(es_propietario, ident, actual):
            raise ServicioActivo(f"«{ident}» sigue activo en el puerto {actual}; detén el servicio antes de moverlo")
        if (quien := reservado_por(datos, ident, puerto, instancias)) is not None:
            raise _ocupado(puerto, quien)
        if esta_ocupado(puerto) and not _es_suyo(es_propietario, ident, puerto):
            raise _ocupado(puerto, quien_escucha(puerto))
        actual = puerto
    elif actual is None:
        raise ValueError(f"«{ident}» todavía no tiene un puerto registrado")
    nuevo = {"puerto": actual, "servicio": _servicio(ident, anterior),
             "puerto_fijo": puerto is not None}
    datos[ident] = nuevo
    util.guardar_json(archivo, datos)
    return nuevo


def _es_suyo(es_propietario, ident: str, puerto: int) -> bool:
    """Lo que dice `es_propietario`, o `SinComprobar` si no lo sabe."""
    if (suyo := es_propietario(ident, puerto)) is None:
        raise SinComprobar(puerto)
    return suyo


def _entrada(ident: str, archivo: str) -> tuple[dict, dict]:
    datos = util.leer_json(archivo, {})
    if not isinstance(datos, dict) or not isinstance(datos.get(ident), dict):
        raise ValueError(f"«{ident}» todavía no tiene un puerto registrado")
    return datos, datos[ident]


def _cambiar_entrada(ident: str, archivo: str, cambiar) -> dict:
    """Guarda en `ident` lo que devuelva `cambiar(registro, anterior)`: el puerto nuevo o la entrada entera."""
    with _turno(archivo):
        datos, anterior = _entrada(ident, archivo)
        datos[ident] = cambiar(datos, anterior)
        util.guardar_json(archivo, datos)
    return {"anterior": anterior, "vigente": datos[ident]}


def mover(ident: str, *, ruta: str | None = None, rango=None, ocupado=None, propietario=None) -> dict:
    """Pasa `ident` a otro puerto libre porque el suyo lo tiene otro proceso, al que no se toca; conserva si era fijo."""
    esta_ocupado = ocupado or puerto_ocupado

    def cambiar(datos: dict, anterior: dict) -> dict:
        actual = validar_puerto(anterior.get("puerto"))
        if not esta_ocupado(actual) or _es_suyo(propietario or puerto_propietario, ident, actual):
            raise ValueError(f"el puerto {actual} de «{ident}» no lo tiene otro proceso")
        return {**anterior, "puerto": _libre(_rango(rango), guardados(datos), esta_ocupado)}
    return _cambiar_entrada(ident, ruta or rutas.SERVICIOS, cambiar)


def corregir(ident: str, puerto: int, *, ruta: str | None = None, propietario=None) -> dict:
    """Anota el puerto en el que de verdad escucha el servicio de `ident`; de otro proceso no se fía."""
    def cambiar(datos: dict, anterior: dict) -> dict:
        validar_puerto(puerto)
        if puerto in guardados(datos, salvo=ident):
            raise ValueError(f"el puerto {puerto} es de otro modelo")
        if not _es_suyo(propietario or puerto_propietario, ident, puerto):
            raise ValueError(f"el servicio de «{ident}» no escucha en el puerto {puerto}")
        return {**anterior, "puerto": puerto}
    return _cambiar_entrada(ident, ruta or rutas.SERVICIOS, cambiar)


def restaurar(ident: str, anterior: dict, vigente: dict, *, ruta: str | None = None) -> None:
    """Deshace `mover` o `corregir`. Si la entrada ha cambiado desde entonces o el puerto anterior ya es de otro modelo,
    se queda como está."""
    def cambiar(datos: dict, actual: dict) -> dict:
        if actual != vigente:
            raise ValueError(f"el puerto de «{ident}» ha cambiado después; no se toca")
        puerto = validar_puerto(anterior.get("puerto"))
        otro = next((o for o, e in sorted(datos.items()) if o != ident and isinstance(e, dict)
                     and e.get("puerto") == puerto), None)
        if otro is not None:
            raise ValueError(idioma.texto("puerto_ya_de_otro", modelo=ident, puerto=str(puerto), otro=otro,
                                          actual=str(actual.get("puerto"))))
        return anterior
    _cambiar_entrada(ident, ruta or rutas.SERVICIOS, cambiar)


def _del_catalogo() -> dict[str, dict]:
    """Los modelos del catálogo que pueden tener puerto: ni ambiguos ni de un programa ajeno."""
    datos = util.leer_json(rutas.CATALOGO, {})
    modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return {k: v for k, v in modelos.items() if isinstance(v, dict) and not v.get("ambiguo")
            and v.get("motor") != "externo"}


def configurar_rango(inicio: int, fin: int) -> tuple[int, int]:
    """Guarda el rango automático en el archivo de ajustes existente."""
    valido = validar_rango(inicio, fin)
    if fin > FIN_MAXIMO:
        raise ValueError(idioma.texto("puertos_fin_maximo", maximo=str(FIN_MAXIMO)))
    from . import puertos_gestores
    if puertos_gestores.reservados().issuperset(range(inicio, fin + 1)):
        raise _agotado(inicio, fin)
    planificar(_del_catalogo(), util.leer_json(rutas.SERVICIOS, {}), rango=range(inicio, fin + 1))
    rutas.guardar_ajuste("puertos_rango", list(valido))
    return valido


def quien_impide(ident: str, *, ruta: str | None = None, ocupado=None, propietario=None) -> dict | None:
    """El programa que usa el puerto que la persona fijó para `ident`; None si puede arrancar. Un puerto sin fijar no
    impide nada, porque al arrancar se cambia."""
    entrada = leer(ruta).get(ident)
    if not isinstance(entrada, dict) or entrada.get("puerto_fijo") is not True or not es_puerto(entrada.get("puerto")):
        return None
    puerto = entrada["puerto"]
    # Si no se sabe de quién es, no se dice que lo tenga otro programa.
    if not (ocupado or puerto_ocupado)(puerto) or (propietario or puerto_propietario)(ident, puerto) is not False:
        return None
    quien = quien_escucha(puerto)
    return {**quien, "puerto": puerto} if quien else None


def _entrada_para_arrancar(ident: str, registro: dict, solicitado: int, rango, esta_ocupado, es_propietario) -> dict:
    """La entrada con la que arranca `ident`: su puerto si puede usarlo o, si no, uno que nadie tenga."""
    previo = registro.get(ident, {"puerto": solicitado})
    previo = previo if isinstance(previo, dict) else {}
    puerto = previo.get("puerto")
    if previo.get("puerto_fijo") is True:
        if esta_ocupado(validar_puerto(puerto)) and not _es_suyo(es_propietario, ident, puerto):
            raise PuertoFijoOcupado(f"el puerto fijo {puerto} de «{ident}» está ocupado")
        return _entrada_nueva(ident, previo, puerto)
    disponibles, ajenos = _rango(rango), guardados(registro, salvo=ident)
    if es_puerto(puerto) and puerto not in ajenos:
        # Sin saber de quién es no se le cambia: quien lo espera lo buscaría en el de siempre.
        if _es_suyo(es_propietario, ident, puerto) if esta_ocupado(puerto) else puerto in disponibles:
            return _entrada_nueva(ident, previo, puerto)
    return _entrada_nueva(ident, previo, _libre(disponibles, ajenos, esta_ocupado))


def _esperar_a_que_se_suelte(puerto, esta_ocupado) -> None:
    """Hasta `ESPERA_CIERRE_S` a que el sistema suelte un puerto que ya no usa nadie."""
    if not es_puerto(puerto) or not puerto_sin_soltar(puerto) or esta_ocupado(puerto):
        return
    fin = time.monotonic() + ESPERA_CIERRE_S
    while puerto_sin_soltar(puerto) and time.monotonic() < fin:
        time.sleep(0.5)


def preparar_arranque(ident: str, solicitado: int, *, catalogo=None, ruta: str | None = None,
                      rango=None, ocupado=None, propietario=None, actualizar=None) -> int:
    """El puerto en el que tiene que arrancar `ident`, guardado antes de abrir su servidor para que lo encuentre quien
    lo espera. Solo mira y solo cambia el de `ident`: a los demás les toca cuando arranquen."""
    solicitado = validar_puerto(solicitado)
    datos = catalogo if catalogo is not None else util.leer_json(rutas.CATALOGO, {})
    modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    spec = modelos.get(ident)
    if not isinstance(spec, dict) or spec.get("ambiguo") or spec.get("motor") == "externo":
        raise ValueError(f"«{ident}» no está en el catálogo de modelos")
    _validar_ident(ident)
    archivo = ruta or rutas.SERVICIOS
    esta_ocupado = ocupado or puerto_ocupado
    if spec.get("motor") in NO_REABREN:
        actual = leer(archivo).get(ident)
        actual = actual if isinstance(actual, dict) else {"puerto": solicitado}
        # Fuera del turno: los demás modelos no esperan. Uno fijado se queda en el suyo aunque no se suelte.
        _esperar_a_que_se_suelte(actual.get("puerto"), esta_ocupado)
        if actual.get("puerto_fijo") is not True:
            esta_ocupado = ocupado or puerto_sin_soltar
    with _turno(archivo):
        registro = leer(archivo)
        entrada = _entrada_para_arrancar(ident, registro, solicitado, rango, esta_ocupado,
                                         propietario or puerto_propietario)
        if registro.get(ident) != entrada:
            util.guardar_json(archivo, {**registro, ident: entrada})
    if desfasado(spec, entrada):
        try:
            (actualizar or _actualizar_catalogo)()
        except (OSError, subprocess.SubprocessError) as error:
            # El registro ya dice dónde está: sin catálogo nuevo el modelo arranca igual y se le encuentra.
            print(f"«{ident}» arranca en el puerto {entrada['puerto']}, pero no se pudo rehacer el catálogo: {error}",
                  file=sys.stderr)
    return entrada["puerto"]


def _actualizar_catalogo() -> None:
    entorno = None
    if rutas.aislado():
        entorno = {**os.environ, "MODELOS_OVERRIDES": rutas.OVERRIDES, "MODELOS_CATALOGO_SALIDA": rutas.CATALOGO,
                   "MODELOS_SERVICIOS": rutas.SERVICIOS}
    # Quien pidió el modelo espera mientras tanto: no puede agotar aquí su plazo.
    subprocess.run([rutas.orden_propia("mcode-catalogo")], env=entorno, capture_output=True, timeout=60, check=True)
