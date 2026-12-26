"""MOTOR-SUSHI: cómo arranca Sushi dentro del gestor (mcode-servidor) y en la prueba de humo.

Sushi (github.com/beamivalice/sushi, MIT, v1.9.1 fijada y congelada) sirve los packs Sushi/STQ con una API compatible
con la de OpenAI. Decisiones que no son obvias:

  · Estado en la raíz de datos, nunca en `~`: `serve` lee y escribe `$HOME/.sushi` (ajustes de modelo, aviso de versión y,
    si se pidiera, `models/`). El servidor arranca con `HOME` en `AI/sushi/home` de la raíz de datos, así que `~/.sushi`
    no existe nunca.
  · Sin comprobaciones de versión: `--no-update-check` apaga el aviso diario de release y el de revisión del pack.
    El binario no se autoactualiza si nadie lanza `sushi update`.
  · Solo loopback. El host, el puerto y el modelo los fija este módulo; los argumentos extra del catálogo no pueden
    cambiarlos. Sin API key: como los demás motores del gestor, la instancia escucha en 127.0.0.1.
  · El id servido es el del catálogo. Sushi nombra el modelo por la carpeta, así que se publica un enlace
    `<servir>/<id>/<id>` → pack y se arranca con `--model` sobre ese enlace **y** con `--model-dir <servir>/<id>`:
    sin ese `--model-dir`, Sushi descubre `$HOME/.sushi/models` y registra el pack como `beamster/<repo>` antes que
    el enlace, y `/v1/models` respondería ese id en vez del nuestro.
  · El pack se sirve con streaming de expertos desde el SSD: el presupuesto (`--ssd-budget-gb`) es DINÁMICO, la RAM
    disponible al arrancar menos una reserva del 20 % de ESA memoria disponible, con tope de 96 GiB. Así el motor usa
    todo lo que cabe y la reserva se mantiene también cuando la carga del Mac cambia; el catálogo puede fijarlo a mano
    (`ssd_budget_gb`) si se quiere. En 1.9.1 la opción sigue aceptada, pero figura obsoleta (se retira en 2.0).
  · `--loop <dir>` y `--loop-depth <T>` del catálogo se pasan tal cual, salvo que el directorio del adaptador debe
    existir y estar bajo la raíz de datos, igual que el pack; `off` desactiva el bucle a propósito. Las pasadas van de 1 a 8.
"""

from __future__ import annotations

import os
import re

from . import cantidades, motores, procesos, rutas

MOTOR = "sushi"
HOST_LOCAL = "127.0.0.1"
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
PUERTO_MINIMO, PUERTO_MAXIMO = 1024, 65535
# El adaptador fija estos; un argumento extra del catálogo no puede pisarlos (en particular, ni `--host` ni el HOME).
# Presupuesto de streaming: RAM disponible al arrancar − 20 % de esa misma memoria disponible, con tope de 96 GiB.
# Por debajo del mínimo documentado (17 GiB; 18 con margen) el motor no puede cargar: se falla con un mensaje
# accionable.
RESERVA_FRACCION = 0.20
TOPE_SSD_GIB = 96
MINIMO_SSD_GIB = 18
RESERVADOS = (
    "--host",
    "--port",
    "--model",
    "--model-dir",
    "--no-update-check",
    "--log-file",
    "--api-key",
    "--api-key-env",
)
# Subdirectorios de la sesión: el HOME es `sushi/home` y `.sushi` queda dentro; temporales y cachés de HF, al lado.
SUBDIRS_SESION = {
    "TMPDIR": "tmp",
    "XDG_CACHE_HOME": "cache",
    "XDG_CONFIG_HOME": "config",
    "XDG_STATE_HOME": "estado",
    "HF_HOME": "hf",
    "HF_HUB_CACHE": "hf/hub",
}


def raiz_sesion() -> str:
    """Raíz de la sesión del servidor. Falla si la raíz de datos no está montada: nunca cae a `~`."""
    rutas.exigir_nvme()
    return rutas.SUSHI_ROOT


def entorno_servidor(raiz: str | None = None) -> dict[str, str]:
    """Entorno del proceso: HOME redirigido (`.sushi` bajo la raíz de datos), temporales y cachés de HF dentro, sin secretos.

    `raiz` es el HOME (por defecto `rutas.SUSHI_HOME`); las pruebas pasan un sandbox propio dentro del espacio de pruebas.
    """
    rutas.exigir_nvme()
    base = os.path.realpath(raiz or rutas.SUSHI_HOME)
    env = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "C.UTF-8",
        "HOME": base,
        "HF_HUB_OFFLINE": "1",
        "TRANSFORMERS_OFFLINE": "1",
    }
    os.makedirs(base, mode=0o700, exist_ok=True)
    for clave, sub in SUBDIRS_SESION.items():
        env[clave] = os.path.join(base, sub)
        os.makedirs(env[clave], mode=0o700, exist_ok=True)
    return env


def _dentro_de(ruta: str, raiz: str) -> bool:
    try:
        return os.path.commonpath(
            (os.path.realpath(ruta), os.path.realpath(raiz))
        ) == os.path.realpath(raiz)
    except ValueError:
        return False


def _modelo_seguro(modelo: str) -> str:
    """Los pesos se LEEN; solo se admiten dentro de la raíz de datos (o del aislamiento de pruebas)."""
    if not modelo:
        raise ValueError("falta la ruta del pack de Sushi")
    real = os.path.realpath(os.path.expanduser(modelo))
    raices = [rutas.NVME, rutas.NVME_PRUEBAS]
    if rutas.PRUEBA:
        raices.append(rutas.PRUEBA)
    if not os.path.isdir(real) or not any(_dentro_de(real, raiz) for raiz in raices):
        raise ValueError("el pack de Sushi debe ser una carpeta bajo la raíz de datos")
    return real


def _adaptador_seguro(ruta: str) -> str:
    """El adaptador de `--loop` se LEE; solo se admite dentro de la raíz de datos (o del aislamiento de pruebas)."""
    if not ruta:
        raise ValueError("falta la ruta del adaptador de Sushi")
    real = os.path.realpath(os.path.expanduser(ruta))
    raices = [rutas.NVME, rutas.NVME_PRUEBAS]
    if rutas.PRUEBA:
        raices.append(rutas.PRUEBA)
    if not os.path.isdir(real) or not any(_dentro_de(real, raiz) for raiz in raices):
        raise ValueError("el adaptador de Sushi debe ser una carpeta bajo la raíz de datos")
    return real


def _publicar_modelo(ident: str, modelo: str) -> str:
    """Sushi sirve cada carpeta con su nombre: `<servir>/<id>/<id>` → pack, para responder con NUESTRO id."""
    if not IDENT.fullmatch(ident):
        raise ValueError("el id del modelo no es un nombre seguro")
    carpeta = os.path.join(rutas.SUSHI_SERVE, ident)
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    enlace = os.path.join(carpeta, ident)
    if os.path.realpath(enlace) != modelo:
        if os.path.islink(enlace):
            os.unlink(enlace)
        elif os.path.lexists(enlace):
            raise ValueError("hay algo que no es un enlace en el hueco del modelo")
        os.symlink(modelo, enlace)
    return enlace


def _entero(valor, nombre: str, minimo: int, maximo: int) -> int:
    try:
        n = int(valor)
    except (TypeError, ValueError):
        raise ValueError(f"{nombre} no es un número") from None
    if not minimo <= n <= maximo:
        raise ValueError(f"{nombre} fuera de rango ({minimo}..{maximo})")
    return n


def _binario(spec: dict) -> str:
    """El de la versión activa del registro; `--binario` explícito (humo o comparativa) gana sobre él."""
    candidato = (
        spec.get("binario_forzado")
        or motores.binario_activo(MOTOR)
        or spec.get("binario")
    )
    if not candidato:
        raise RuntimeError("Sushi no está instalado: no hay binario en el registro")
    ruta = os.path.realpath(os.path.expanduser(candidato))
    if not os.path.isfile(ruta) or rutas.permiso_ruta(ruta, os.X_OK, archivo=True) != rutas.SI:
        raise RuntimeError("el binario de Sushi no es ejecutable")
    return ruta


def presupuesto_ssd_gb(
    disponible_gib: float | None = None,
    *,
    tope: int = TOPE_SSD_GIB,
    reserva: float = RESERVA_FRACCION,
    minimo: int = MINIMO_SSD_GIB,
) -> int:
    """GiB de pesos residentes para `--ssd-budget-gb`: lo disponible menos la reserva, con tope.

    «Disponible» es la misma medida que usa la guardia del gestor (libres + inactivas + especulativas + purgables).
    Se reserva el 20 % de ESA memoria disponible para el sistema y la app; el resultado se redondea hacia abajo. Así
    la reserva se mantiene aunque la carga del Mac cambie entre arranques. Por debajo del mínimo de Sushi se falla en
    vez de arrancar un servidor que morirá al cargar.
    """
    if disponible_gib is None:
        datos = procesos.memoria_disponible()
        if not datos:
            raise RuntimeError(
                "no se pudo medir la memoria disponible para el presupuesto de Sushi"
            )
        disponible_gib = datos.get("disponible_gib")
    if disponible_gib is None:
        raise RuntimeError("no se pudo medir la RAM para el presupuesto de Sushi")
    presupuesto = min(int(tope), int(float(disponible_gib) * (1.0 - float(reserva))))
    if presupuesto < minimo:
        raise RuntimeError(
            f"quedan {cantidades.memoria(disponible_gib)} disponibles y, tras reservar el {int(reserva * 100)} %, "
            f"el presupuesto sería {cantidades.memoria(presupuesto)} (< {cantidades.cifra(minimo)}); libera memoria o baja la reserva"
        )
    return presupuesto


def _argumentos_extra(spec: dict) -> list[str]:
    """Args del catálogo: ni los reservados ni un adaptador de bucle fuera de la raíz de datos."""
    extra = [str(valor) for valor in (spec.get("extra_args") or [])]
    i = 0
    while i < len(extra):
        valor = extra[i]
        clave = valor.split("=", 1)[0]
        if clave in RESERVADOS:
            raise ValueError(
                f"{valor}: el lanzador fija el host, el puerto, el modelo, el HOME y el aviso de versión"
            )
        if clave not in ("--loop", "--loop-depth"):
            i += 1
            continue
        if "=" in valor:
            raise ValueError(
                f"{clave}: usa la opción y su valor en dos elementos de extra_args"
            )
        if i + 1 >= len(extra):
            raise ValueError(f"{clave} necesita un valor")
        argumento = extra[i + 1]
        if clave == "--loop":
            # `off` es el valor documentado para desactivar el bucle; si hay adaptador, debe estar en la raíz de datos.
            extra[i + 1] = "off" if argumento == "off" else _adaptador_seguro(argumento)
        else:
            extra[i + 1] = str(_entero(argumento, "--loop-depth", 1, 8))
        i += 2
    return extra


def comando(spec: dict, ident: str, puerto: int) -> list[str]:
    """La orden de `sushi serve` para una instancia del gestor: loopback, pack identificado e id del catálogo."""
    puerto = _entero(puerto, "puerto", PUERTO_MINIMO, PUERTO_MAXIMO)
    from .almacenamiento_config import inaccesible
    if inaccesible(rutas.SUSHI_ROOT):
        raise RuntimeError("los datos de Sushi están en un almacenamiento que no responde: no se arranca")
    modelo = _publicar_modelo(ident, _modelo_seguro(str(spec.get("ruta") or "")))
    args = [
        _binario(spec),
        "serve",
        "--model",
        modelo,
        # Sin --model-dir, Sushi descubre $HOME/.sushi/models y registra el pack como beamster/<repo> antes que
        # este enlace: /v1/models respondería ese id y no el del catálogo.
        "--model-dir",
        os.path.dirname(modelo),
        "--host",
        HOST_LOCAL,
        "--port",
        str(puerto),
        "--no-update-check",
        "--log-file",
        "off",
    ]
    contexto = spec.get("contexto")
    if contexto:
        args += ["--ctx-size", str(_entero(contexto, "contexto", 1, 1_048_576))]
    # Dinámico por defecto; el catálogo puede fijarlo a mano (pruebas o una instalación con memoria dedicada).
    presupuesto = (
        _entero(spec["ssd_budget_gb"], "ssd_budget_gb", MINIMO_SSD_GIB, 1024)
        if spec.get("ssd_budget_gb")
        else presupuesto_ssd_gb()
    )
    args += ["--ssd-budget-gb", str(presupuesto)]
    if not spec.get("vision"):
        args += ["--no-vision"]
    return args + _argumentos_extra(spec)
