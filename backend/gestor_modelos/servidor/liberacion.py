"""Liberación de memoria: parar modelos ociosos, exclusivos y pruebas de motor antes de cargar."""

from __future__ import annotations

import contextlib
import json
import os
import signal
import subprocess
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Collection
from dataclasses import dataclass

from gestor_modelos import cantidades, idioma, modalidades, procesos, util

from .contexto import H, INSTANCIA, OCIOSO_PARA_CAMBIAR_S, instancias, log
from .memoria import (
    MOTIVO_SIN_MEDIDA,
    Ocupado,
    _imagen_encendida,
    _servicios_imagen,
    avisar_cambio_de_modelo,
    memoria_estimada_gib,
    motivo_de_espera,
    motivo_no_cabe,
    motivo_ocupado,
    techos_de,
    wired_gib,
)
from .peticiones import Turno, _rutas_estado
from .procesos_motor import _tarda, pedir_que_suelte

gestor = None

def _en_vuelo_de(modelo: str, servidor: int) -> int:
    """Lo que las instancias están respondiendo ahora con `modelo` (`util.respuestas_de`).

    Una que escucha y no contesta a tiempo puede estar usándolo: cuenta si alguien tiene una conexión abierta con el
    puerto `servidor` del modelo. Las de esta instancia se saben sin preguntar.
    """
    total = gestor.respondiendo().get(modelo, 0)
    for datos in instancias().values():
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{datos['puerto']}/health", timeout=3) as r:
                h = json.load(r)
        except Exception as error:
            total += _tarda(error) and procesos.con_clientes(servidor)
            continue
        total += util.respuestas_de(h, modelo)
    return total


def _slots_ocupados(puerto: int) -> bool:
    """True si el servidor dice tener un slot procesando (llama-server y Strata lo hacen). El que no lo dice, o no contesta a
    tiempo, está ocupado si alguien sigue conectado a él: no todo lo que usa un modelo pasa por un gestor.
    """
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/slots", timeout=3) as r:
            slots = json.load(r)
    except Exception:
        slots = None
    if isinstance(slots, list):
        return any(isinstance(s, dict) and s.get("is_processing") for s in slots)
    return procesos.con_clientes(puerto)


def _esperar_ocioso(puerto: int, segundos: float, modelo: str, ruta: str = "/health") -> bool:
    """True si el servidor queda sin peticiones: slots sin procesar Y en_vuelo 0
    en TODAS las instancias. O si nadie contesta en su ruta de salud (no está sirviendo nada). Uno colgado, que
    escucha y no contesta, solo está ocupado si alguien sigue conectado a él.

    Devuelve False si pasado el límite sigue ocupado: en ese caso no se apaga. Se mira al menos una vez.
    """
    fin = time.monotonic() + segundos
    while True:
        try:
            with urllib.request.urlopen(modalidades.url_de_reenvio(puerto, ruta), timeout=3) as r:
                atiende = r.status == 200   # respondiendo mal no está sirviendo
        except Exception as error:
            atiende = _tarda(error)
        if not atiende or not (_slots_ocupados(puerto) or _en_vuelo_de(modelo, puerto)):
            return True
        if time.monotonic() >= fin:
            return False
        time.sleep(1)


def _pedir_que_acabe(servicio: str) -> None:
    """Si `launchctl` no contesta a tiempo, launchd pudo recibirlo: se sigue mirando si el servidor se va."""
    with contextlib.suppress(subprocess.TimeoutExpired):
        subprocess.run(["launchctl", "kill", "TERM", f"gui/{os.getuid()}/{servicio}"], capture_output=True, timeout=30)


def _detener_servicio(servicio: str, puerto: int, ruta: str = "/health") -> None:
    """Apaga un servicio compartido de su LaunchAgent y espera a que no responda."""
    # kill TERM, no bootout: el agente sigue cargado en launchd y `kickstart` lo vuelve a
    # encender bajo demanda (con bootout, kickstart falla hasta reiniciar la sesión).
    _pedir_que_acabe(servicio)
    for _ in range(90):
        try:
            with urllib.request.urlopen(modalidades.url_de_reenvio(puerto, ruta), timeout=2) as r:
                if r.status != 200:
                    break
        except Exception as error:
            if not _tarda(error):   # el que tarda sigue ahí, con su memoria
                break
        time.sleep(0.5)
    avisar_cambio_de_modelo("modelo-descargado")


def _imagen_ociosa(ident: str, puerto: int, segundos: float) -> bool:
    """True si el servicio de imagen acaba antes de `segundos`. Está creando una mientras quien la pidió siga conectado o
    escriba su progreso en el registro."""
    fin = time.monotonic() + segundos
    while True:
        try:
            escribe = util.reciente(os.path.getmtime(f"{H}/.config/modelos-locales/servicios/imagen-{ident}.log"), 3)
        except OSError:
            escribe = False
        if not escribe and not procesos.con_clientes(puerto):
            return True
        if time.monotonic() >= fin:
            return False
        time.sleep(1)


def _programa_ocioso(modelo: str, segundos: float) -> bool:
    """True si ninguna instancia responde ya con `modelo` antes de `segundos`."""
    fin = time.monotonic() + segundos
    while _en_vuelo_de(modelo, 0):
        if time.monotonic() >= fin:
            return False
        time.sleep(1)
    return True


def _programas_con_modelo(ident: str, propia: str | None) -> list[tuple[str, str]]:
    """Las instancias, salvo la `propia`, que tienen cargado otro modelo sin servicio: (instancia, modelo)."""
    hallados = []
    for nombre, datos in instancias().items():
        if nombre == propia:
            continue
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{datos['puerto']}/health", timeout=3) as r:
                modelo = json.load(r).get("modelo")
        except Exception:
            continue
        spec = gestor.catalogo.get(modelo) if isinstance(modelo, str) and modelo != ident else None
        if spec and not (spec.get("compartido") or spec.get("servicio") or spec.get("proxy_externo")
                         or spec.get("motor") == "externo"):
            hallados.append((nombre, modelo))
    return hallados


def motivo_de_no_soltar(ident: str, nombres: Collection[str]) -> str | None:
    """Por qué no se les puede pedir a esas instancias que suelten su modelo para que entre `ident`: la persona mantiene
    alguno encendido o lo está usando un agente."""
    from gestor_modelos import retencion
    for otro in (modelo for quien, modelo in _programas_con_modelo(ident, INSTANCIA) if quien in nombres):
        if retencion.de(otro).get("mantener"):
            return idioma.texto("modelo_encendido", modelo=ident, otro=otro)
        if retencion.reservado(otro, ident):
            return Ocupado(idioma.texto("modelo_reservado", modelo=ident, otro=otro))
    return None


def _detener_imagen(m: dict) -> None:
    _pedir_que_acabe(m["servicio"])
    for _ in range(90):
        if not _imagen_encendida(m):
            return
        time.sleep(0.5)


def _hay_exclusivo(ident: str, spec: dict, sin: Collection[str] = ()) -> bool:
    """¿Hay que vaciar los demás servidores compartidos antes de cargar `ident`?

    Sí, si `ident` es exclusivo y queda otro servidor encendido, o si está encendido
    un exclusivo distinto de `ident`. Los de `sin` se dan por apagados.
    """
    for otro_ident, otro_spec in gestor.catalogo.items():
        if otro_ident == ident or otro_ident in sin:
            continue
        srv = otro_spec.get("compartido") or {}
        puerto = int(srv.get("puerto") or otro_spec.get("puerto") or 0)
        if not puerto or not (srv.get("servicio") or otro_spec.get("servicio")):
            continue
        if not (spec.get("exclusivo") or otro_spec.get("exclusivo")):
            continue
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/health", timeout=3) as r:
                if r.status == 200:
                    return True
        except Exception as error:
            if _tarda(error):   # está ahí, aunque tarde
                return True
    if spec.get("exclusivo"):
        return any(otro != ident and otro not in sin and _imagen_encendida(m) for otro, m in _servicios_imagen())
    return False


PRUEBA_EN_CURSO = _rutas_estado.estado("prueba-en-curso.json")   # la misma marca que escribe motores_prueba


def _cancelar_prueba_de_motor() -> None:
    """Una prueba de humo de un actualizador (motores_prueba) cede ante una carga de verdad: se
    cierra antes de medir la memoria para que nunca convivan."""
    from gestor_modelos import procesos
    try:
        datos = json.load(open(PRUEBA_EN_CURSO, encoding="utf-8"))
        grupo = int(datos["grupo"])
        if grupo == os.getpgid(0):   # esta es la propia prueba
            return
        # Un archivo viejo con un PID reutilizado no debe cerrar procesos ajenos: el líder del grupo tiene que ser el
        # que se marcó. Lo dice su momento de inicio, que se conserva cuando el motor sustituye al lanzador; si la
        # marca no lo trae, su orden: --servir-modelo … --motor o --probar-spec.
        if datos.get("inicio") is not None:
            es_prueba = procesos.inicio(grupo) == datos["inicio"]
        else:
            orden = procesos.orden_de(grupo)
            es_prueba = ("--servir-modelo" in orden and "--motor" in orden) or "--probar-spec" in orden
        es_prueba = es_prueba and os.getpgid(grupo) == grupo
        os.unlink(PRUEBA_EN_CURSO)   # también si se cancela: así la prueba sabe que no salió por su cuenta
        if not es_prueba:
            return
        os.killpg(grupo, signal.SIGTERM)
    except (OSError, ValueError, KeyError):
        return
    log(f"cancelo la prueba de humo de {datos.get('motor')} para cargar un modelo de verdad")
    for _ in range(60):
        try:
            os.killpg(grupo, 0)
        except OSError:
            return
        time.sleep(0.5)


def _disponible_gib() -> float | None:
    """Memoria disponible de este Mac (vm_stat), en GiB; None si no se puede medir."""
    try:
        salida = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    return modalidades.disponible_gib(salida)


def _admitir_modalidad(ident: str, spec: dict) -> tuple[bool, str]:
    """Una modalidad no desaloja a nadie: entra solo si quedan 16 GiB libres tras cargarla."""
    admitida, motivo = modalidades.admision_modalidad(_disponible_gib(), spec.get("pesos_gib"))
    return admitida, "" if admitida else f"«{ident}»: {motivo}"


@dataclass(frozen=True)
class Apagable:
    """Un modelo encendido que se podría apagar para hacer sitio."""

    ident: str
    de: str   # su servicio o el programa que lo cargó: dos programas pueden tener el mismo
    gib: float   # lo que dejará libre
    pesos: float   # lo que habrá que volver a leer si se pide otra vez
    uso: int   # cuándo se usó por última vez
    ocioso: Callable[[float], bool]   # si acaba lo que esté respondiendo antes de esos segundos
    apagar: Callable[[], Ocupado | None]   # el motivo si al final no se dejó
    imagen: bool


def _gib_que_libera(spec: dict, carga: dict | None, puerto: int | None) -> float:
    """Los GiB que dejará libres un modelo encendido: lo que ocupa su proceso y, como poco, sus pesos."""
    from gestor_modelos import memoria
    pesos = float(spec.get("pesos_gib") or 0)
    pid = carga["pid"] if carga else None
    if not pid and not pesos and puerto:
        pid = next(iter(procesos.oyentes(puerto) or ()), None)
    huella = procesos.huella_motor_gib(pid, spec.get("motor")) if pid else None
    return pesos if huella is None else max(pesos, memoria.huella_total("", huella, spec))


def _servicios_encendidos(ident: str) -> list[tuple[str, str, int]]:
    """Los demás modelos con servicio que están encendidos: (modelo, servicio, puerto)."""
    activos = []
    for otro_ident, otro_spec in sorted(gestor.catalogo.items()):
        if otro_ident == ident:
            continue
        srv = otro_spec.get("compartido") or {}
        puerto = int(srv.get("puerto") or otro_spec.get("puerto") or 0)
        servicio = srv.get("servicio") or otro_spec.get("servicio")
        if not puerto or not servicio:
            continue
        try:
            with urllib.request.urlopen(modalidades.url_de_reenvio(puerto, modalidades.ruta_salud(otro_spec.get("motor"))), timeout=3) as r:
                encendido = r.status == 200
        except Exception as error:
            encendido = _tarda(error)
        if encendido:
            activos.append((otro_ident, servicio, puerto))
    return activos


def _uso_de_imagen(ident: str) -> int:
    """Un servicio de imagen escribe en su registro mientras trabaja."""
    from gestor_modelos import retencion
    return retencion.fecha_de_uso(f"{H}/.config/modelos-locales/servicios/imagen-{ident}.log") or 0


def _apagables(ident: str, propia: str | None, turno: Turno) -> tuple[list[Apagable], list[str]]:
    """Los modelos encendidos que se pueden apagar para que entre `ident`, primero el que lleva más tiempo sin usarse y, a
    igualdad, el que menos cuesta volver a cargar; y los nombres de todos los encendidos. No se tocan los que la persona
    protegió o mantiene encendidos."""
    from gestor_modelos import convivencia, retencion
    cargas = convivencia.en_memoria()

    def apagable(otro: str, de: str, spec: dict, puerto: int | None, ocioso, apagar, imagen: bool = False) -> Apagable:
        carga = cargas.get(otro)
        uso = _uso_de_imagen(otro) if imagen else retencion.usado_o_encendido(otro, carga)
        return Apagable(otro, de, _gib_que_libera(spec, carga, puerto), float(spec.get("pesos_gib") or 0), uso, ocioso, apagar, imagen)

    def de_servicio(otro: str, servicio: str, puerto: int) -> Apagable:
        ruta = modalidades.ruta_salud(gestor.catalogo[otro].get("motor"))

        def apagar() -> None:
            log(f"«{otro}» ocioso: lo apago ({servicio}) para cargar «{ident}»")
            _detener_servicio(servicio, puerto, ruta)
        return apagable(otro, servicio, gestor.catalogo[otro], puerto, lambda plazo: _esperar_ocioso(puerto, plazo, otro, ruta), apagar)

    def de_imagen(otro: str, m: dict) -> Apagable:
        def apagar() -> None:
            log(f"«{otro}» (imagen) ocioso: lo apago para cargar «{ident}»")
            _detener_imagen(m)
        return apagable(otro, m["servicio"], m, int(m["puerto"]), lambda plazo: _imagen_ociosa(otro, int(m["puerto"]), plazo), apagar, imagen=True)

    def de_programa(nombre: str, otro: str) -> Apagable:
        def apagar() -> Ocupado | None:
            estado, ocupado = pedir_que_suelte(nombre, turno)
            if estado in ("ocupado", "tarda"):
                return motivo_ocupado(ident, ocupado or otro)
            if estado == "suelto":
                log(f"{nombre} soltó «{otro}» para cargar «{ident}»")
            return None
        return apagable(otro, nombre, gestor.catalogo[otro], None, lambda plazo: _programa_ocioso(otro, plazo), apagar)

    servicios = _servicios_encendidos(ident)
    imagenes = [(otro, m) for otro, m in _servicios_imagen() if otro != ident and _imagen_encendida(m)]
    programas = _programas_con_modelo(ident, propia)
    candidatos = [*(de_servicio(*s) for s in modalidades.sin_protegidos(servicios)), *(de_imagen(*i) for i in imagenes),
                  *(de_programa(*p) for p in programas)]
    return (sorted((c for c in candidatos if not retencion.de(c.ident).get("mantener")), key=lambda c: (c.uso, c.pesos, c.ident)),
            list(dict.fromkeys([otro for otro, *_ in (*servicios, *imagenes)] + [otro for _, otro in programas])))


def _liberar_para(ident: str, spec: dict, *, espera=None, saliente: float = 0.0,
                  turno: Turno | None = None) -> tuple[bool, str]:
    """Antes de arrancar: si el modelo no cabe junto a lo cargado, apaga los menos posibles de los que menos falta hacen.

    Devuelve (ok, motivo). Primero calcula si apagando lo que se puede cabría: si no, no apaga nada y dice qué ocupa la
    memoria. Prefiere los que están ociosos. No se cortan respuestas: antes de apagar el primero espera a que queden
    ociosos todos los que hacen falta (en_vuelo 0 en todas las instancias y sin slots procesando), lo que le quede a quien
    pidió el modelo contando lo que se tarda en mirar; si no, no carga y dice cuál responde. `turno` es el suyo, si pide
    desde esta instancia; un servicio lee lo que le dejó su gestor. Tampoco se apaga el modelo que un agente usa entre dos
    peticiones.

    `espera(ident, sin, libera)` dice por qué no cabe en el presupuesto que comparten los modelos, dando por apagados los de
    `sin`, y `saliente` son los GiB del modelo que el llamante va a parar después, que ya no cuentan.
    """
    from gestor_modelos import convivencia, memoria, retencion
    gestor.refrescar_catalogo()
    _cancelar_prueba_de_motor()
    espera = espera or motivo_de_espera

    if spec.get("modalidad"):
        admitida, motivo = _admitir_modalidad(ident, spec)
        motivo = motivo or espera(ident)
        return admitida and not motivo, motivo or ""
    pedira, origen = memoria_estimada_gib(ident, spec)

    def estorbo(base: float, sin: Collection[Apagable] = ()) -> str | None:
        """Por qué no cabe con `base` GiB de wired si se apagan los de `sin`."""
        nombres, libera = {a.ident for a in sin}, sum(a.gib for a in sin)
        # «exclusivo»: el modelo no convive con otro servidor compartido aunque el wired de ahora diga que
        # cabe. El wired se mide con el otro en reposo, y el otro crece al generar: oMLX reserva KV y caché
        # hasta su techo (96 GB). Así Qwen cargó junto a Inkling, y la siguiente respuesta de Inkling falló
        # por «[METAL] Insufficient Memory».
        return (motivo_no_cabe(ident, max(0.0, base - libera), pedira, origen, "al encender", spec)
                or espera(ident, nombres, libera)
                or (f"«{ident}» es exclusivo y hay un servidor protegido activo; no se carga a la vez"
                    if _hay_exclusivo(ident, spec, nombres) else None))

    propia = INSTANCIA if turno else None
    if turno is None:
        turno = Turno(gestor.kv, 0, 0, modelo=ident)
        turno.queda = convivencia.queda_para(ident, OCIOSO_PARA_CAMBIAR_S)
    apagados: list[tuple[str, str]] = []
    while True:
        vuelta = time.monotonic()
        base = wired_gib()
        if base is None:
            return False, MOTIVO_SIN_MEDIDA
        base = max(0.0, base - saliente)
        motivo = estorbo(base)
        if not motivo:
            return True, ""
        encendidos, nombres = _apagables(ident, propia, turno)
        encendidos = [a for a in encendidos if (a.ident, a.de) not in apagados]
        libres = [a for a in encendidos if not retencion.reservado(a.ident, ident)]
        ociosos = [a for a in libres if a.ocioso(0)]
        elegidos = memoria.los_menos_posibles(ociosos, lambda sin: not estorbo(base, sin))
        if elegidos is None:
            contestan = [a for a in libres if a not in ociosos]
            elegidos = memoria.los_menos_posibles(ociosos + contestan, lambda sin: not estorbo(base, sin))
        if elegidos is None:
            if apagados:
                log(f"apagar {', '.join(ident for ident, _ in apagados)} no basta para cargar {ident}")
            reservados = [a for a in encendidos if a not in libres]
            if con_ellos := memoria.los_menos_posibles(libres + reservados, lambda sin: not estorbo(base, sin)):
                otro = next(a.ident for a in con_ellos if a in reservados)
                return False, Ocupado(idioma.texto("modelo_reservado", modelo=ident, otro=otro))
            if nombres and techos_de(spec) and motivo_no_cabe(ident, base, pedira, origen, "al encender", spec) == motivo:
                motivo = idioma.texto("modelo_no_cabe_con", modelo=ident, gib=cantidades.cifra(pedira, idioma.resolver()),
                                      otros=convivencia.nombres(nombres))
            return False, motivo
        if not elegidos:   # mientras se miraba, alguno ha dejado sitio
            continue
        turno.gastar(vuelta)
        ocupado = None
        for otro in elegidos:
            desde = time.monotonic()
            if not otro.ocioso(turno.queda):
                ocupado = otro
                break
            turno.gastar(desde)
        else:
            # Alguno pudo empezar a contestar mientras se esperaba a otro. El que se apaga se mira el último: es al que se cortaría.
            desde = time.monotonic()
            if ocupado := next((otro for otro in reversed(elegidos) if not otro.ocioso(0)), None):
                turno.gastar(desde)
                if turno.queda > 0:
                    continue
        if ocupado:
            return False, (Ocupado(idioma.texto("modelo_ocupado_imagen", modelo=ident, otro=ocupado.ident)) if ocupado.imagen
                           else motivo_ocupado(ident, ocupado.ident))
        if motivo := elegidos[0].apagar():
            return False, motivo
        apagados.append((elegidos[0].ident, elegidos[0].de))
        time.sleep(2)
