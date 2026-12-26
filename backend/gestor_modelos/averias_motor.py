"""Causas concretas por las que un modelo no arranca, y lo que las resuelve.

Distingue tres averías que desde fuera parecen la misma («el modelo no responde»): al motor le falta una pieza, su
puerto lo tiene otro programa o el servicio escucha en un puerto distinto del anotado. `asistente_reparacion` las
enseña y aplica su plan; aquí están la lectura de cada señal y las operaciones, con su vuelta atrás.
"""
from __future__ import annotations

import os
import re
import subprocess

from . import idioma, motores, registro_puertos, rutas, util

COLA_BYTES = 20_000
LINEAS_FINALES = 15
RE_ARRANQUE = re.compile(r"^\[[^\]]+\] sirviendo ", re.M)
RE_PIEZA = (
    re.compile(r"ModuleNotFoundError: No module named '([\w.-]{1,80})'"),
    re.compile(r"ImportError: cannot import name '([\w.-]{1,80})'"),
    re.compile(r"Library not loaded: \S*?([\w.+-]{1,80})\s*$", re.M),
    re.compile(r"ImportError: dlopen\(\S*?([\w.+-]{1,80})[,)]"),
)


def pieza_ausente(registro: str) -> str | None:
    """La dependencia que no se pudo cargar en el último arranque, si fue eso lo que lo terminó."""
    ultimo = RE_ARRANQUE.split(registro or "")[-1]
    final = "\n".join([linea for linea in ultimo.splitlines() if linea.strip()][-LINEAS_FINALES:])
    vistas = [m for patron in RE_PIEZA for m in patron.finditer(final)]
    return max(vistas, key=lambda m: m.start()).group(1) if vistas else None


def registro_de(motor: str, etiqueta: str | None) -> str:
    """El final del registro del servicio; vacío si el motor se ha vuelto a instalar después de escribirlo."""
    import plistlib
    if not etiqueta:
        return ""
    try:
        with open(os.path.join(rutas.AGENTES, f"{etiqueta}.plist"), "rb") as f:
            ruta = plistlib.load(f).get("StandardOutPath")
        if os.path.getmtime(ruta) < _instalado_en(motor):
            return ""
        with open(ruta, "rb") as f:
            f.seek(max(0, os.path.getsize(ruta) - COLA_BYTES))
            return f.read().decode("utf-8", "replace")
    except (OSError, TypeError, ValueError, plistlib.InvalidFileException):
        return ""


def _instalado_en(motor: str) -> float:
    actual = os.path.join(motores.carpeta(motor), "actual")
    try:
        return max(os.lstat(actual).st_mtime, os.stat(actual).st_mtime)
    except OSError:
        return 0.0


def puertos_del_gestor() -> tuple[int, ...]:
    """El puerto por el que se le habla y el de su motor: con cualquiera de los dos ocupado, no arranca."""
    from . import estado
    return tuple(estado.instancias().get("mcode") or ())


# Un motor que se quedó escuchando sin su gestor: el gestor lo recoge al arrancar (`mcode-servidor`).
MOTORES_DEL_GESTOR = ("llama-server", "mlx-serve", "sushi", "mirai-aarch64-apple-darwin")


def gestor_por_su_cuenta() -> bool:
    """¿Contesta en su puerto un gestor de Brida que no lanzó launchd? Entonces no falta nada."""
    from . import estado
    return any(estado.escucha_la_instancia(puerto) for puerto in puertos_del_gestor()[:1])


def nombre_motor(motor: str) -> str:
    return str((motores.registro().get(motor) or {}).get("nombre") or motor)


def reinstalable(motor: str) -> bool:
    """Brida sabe instalar este motor, su disco está disponible (con él fuera, que falte no significa nada) y la persona
    no lo ha desinstalado."""
    return motores.instalable(motor) and not (motores.registro().get(motor) or {}).get("desinstalado") and rutas.volumen_caido(motores.carpeta(motor)) is None


def en_el_disco(motor: str) -> bool:
    """¿Está su programa? `motores.instalado` dice que no también del que está retenido por seguridad, que nadie ha borrado."""
    ficha = motores.registro().get(motor) or {}
    binario = str(ficha.get("binario") or "")
    ruta = os.path.join(motores.carpeta(motor), "actual", binario) if ficha.get("gestion") == "registro" \
        else motores.ruta_registro(binario)
    return bool(binario) and rutas.es_archivo_acotado(ruta) == rutas.SI


def borrado(motor: str) -> bool:
    """Alguien ha quitado su programa: ni lo desinstaló la persona ni es que falte su disco."""
    return motor in motores.registro() and not en_el_disco(motor) and reinstalable(motor)


def borrados() -> list[str]:
    """Los motores que hubo y ya no están. Los que hay los anota el vigilante en cada pasada."""
    vistos = (util.leer_json(rutas.estado("vigilante.json"), {}) or {}).get("motores_vistos") or []
    return [m for m in vistos if borrado(m)]


def usos(motor: str) -> list[str]:
    """Las modalidades para las que hace falta, por su clave."""
    conocidas = idioma.nombres_modalidad()
    return [m for m in (motores.registro().get(motor) or {}).get("modalidades") or [] if m in conocidas]


def causa_borrado(motor: str) -> str:
    nombres = ", ".join(map(idioma.nombre_modalidad, usos(motor)))
    if not nombres:
        return idioma.texto("averia_motor_borrado", motor=nombre_motor(motor))
    return idioma.texto("averia_motor_borrado_usos", motor=nombre_motor(motor), usos=nombres)


def instalacion(motor: str) -> dict:
    """`{id, activo, error}` de la última instalación de ese motor; `{}` si no ha habido."""
    from . import trabajos
    del_motor = [t for t in trabajos.listar()
                 if t.get("tipo") == "instalar_motor" and (t.get("meta") or {}).get("motor") == motor]
    if not del_motor:
        return {}
    t = max(del_motor, key=lambda t: t.get("creado") or 0)
    return {"id": t.get("id"), "creado": t.get("creado"), "error": ((t.get("meta") or {}).get("error") or {}).get("mensaje"),
            "activo": t.get("estado") not in trabajos.ESTADOS_TERMINALES and trabajos.vivo(t)}


# ── Operaciones de `asistente_reparacion.ACCIONES` ────────────────────────────────────────────────────────
def _hecho(ok: bool, detalle: str, **datos) -> dict:
    return {"ok": ok, "detalle": detalle, **({"datos": datos} if datos else {})}


def reinstalar(datos: dict) -> dict:
    from . import motores_autoinstalar
    motor = str(datos.get("motor") or "")
    if not reinstalable(motor):
        return _hecho(False, motores.motivo_no_instalable(motor) or idioma.texto("averia_sin_disco"))
    if instalacion(motor).get("activo"):
        return _hecho(True, idioma.texto("averia_reinstalando", motor=nombre_motor(motor)))
    try:
        motores_autoinstalar.lanzar(motor, rehacer=True, automatico=False)
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        return _hecho(False, str(error))
    return _hecho(True, idioma.texto("averia_reinstalando", motor=nombre_motor(motor)))


def cancelar_reinstalacion(datos: dict) -> dict:
    from . import instalar_motor
    vista = instalacion(str(datos.get("motor") or ""))
    if not vista.get("activo"):
        return _hecho(True, idioma.texto("averia_instalacion_terminada"))
    error = (instalar_motor.cancelar(vista["id"]) or {}).get("error")
    return _hecho(not error, error["mensaje"] if error else idioma.texto("averia_instalacion_cancelada"))


def _sincronizar() -> bool:
    """Lleva el puerto nuevo al catálogo y a los servicios; `modelos-servicios` no toca uno que esté trabajando."""
    if rutas.aislado():
        return False
    try:
        return subprocess.run([rutas.orden_propia("modelos-servicios")], capture_output=True,
                              timeout=300).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def _cambiar_puerto(modelo: str, cambiar) -> dict:
    try:
        cambio = cambiar()
    except (ValueError, OSError) as error:
        return _hecho(False, str(error))
    if not _sincronizar():
        try:
            registro_puertos.restaurar(modelo, cambio["anterior"], cambio["vigente"])
        except (ValueError, OSError) as error:
            return _hecho(False, str(error))
        return _hecho(False, idioma.texto("averia_sin_sincronizar"))
    return _hecho(True, idioma.texto("averia_puerto_nuevo", puerto=str(cambio["vigente"]["puerto"])), **cambio)


def mover_puerto(datos: dict) -> dict:
    modelo = str(datos.get("modelo") or "")
    return _cambiar_puerto(modelo, lambda: registro_puertos.mover(modelo))


def corregir_puerto(datos: dict) -> dict:
    modelo = str(datos.get("modelo") or "")
    return _cambiar_puerto(modelo, lambda: registro_puertos.corregir(modelo, datos.get("puerto")))


def restaurar_puerto(datos: dict) -> dict:
    anterior, vigente = datos.get("anterior"), datos.get("vigente")
    if not isinstance(anterior, dict) or not isinstance(vigente, dict):
        return _hecho(False, idioma.texto("averia_puerto_sin_cambio"))
    try:
        registro_puertos.restaurar(str(datos.get("modelo") or ""), anterior, vigente)
    except (ValueError, OSError) as error:
        return _hecho(False, str(error))
    if not _sincronizar():
        return _hecho(False, idioma.texto("averia_sin_sincronizar"))
    return _hecho(True, idioma.texto("averia_puerto_nuevo", puerto=str(anterior["puerto"])))
