"""Encendido de un servicio de modelo aunque launchd haya perdido su registro.

macOS da de baja los servicios registrados desde una aplicación cuando esa aplicación se
cierra (loginwindow retira los que le atribuye). El plist sigue en LaunchAgents, pero
`kickstart` falla porque el servicio ya no existe. Aquí se vuelve a registrar y se repite.
"""

from __future__ import annotations

import os
import subprocess

from gestor_modelos import idioma, rutas

# EINPROGRESS: otro proceso lo está registrando en este momento; basta con repetir el encendido.
_YA_EN_CURSO = 37
_SIN_CONTESTAR = 124


def ruta_plist(servicio: str) -> str:
    return os.path.join(rutas.AGENTES, f"{servicio}.plist")


def encender(servicio: str, reiniciar: bool = False, plazo: float = 20) -> tuple[int, str]:
    """Enciende el servicio y lo registra antes si launchd no lo conoce.

    Devuelve (0, "") si launchd aceptó el encendido, o el código y el motivo del fallo. Que no conteste a tiempo no es un
    fallo: pudo aceptarlo, y lo dirá el servidor a quien lo espera.
    """
    dominio = f"gui/{os.getuid()}"

    def launchctl(*orden: str) -> tuple[int, str]:
        try:
            r = subprocess.run(["launchctl", *orden], capture_output=True, text=True,
                               timeout=plazo, check=False)
        except subprocess.TimeoutExpired:
            return _SIN_CONTESTAR, idioma.texto("servicio_sin_respuesta", orden=orden[0], segundos=f"{plazo:g}")
        return r.returncode, (r.stderr or "").strip()

    kickstart = ("kickstart", *(("-k",) if reiniciar else ()), f"{dominio}/{servicio}")
    codigo, motivo = launchctl(*kickstart)
    if codigo == _SIN_CONTESTAR:
        return 0, ""
    if codigo == 0 or launchctl("print", f"{dominio}/{servicio}")[0] == 0:
        return codigo, motivo
    plist = ruta_plist(servicio)
    if not os.path.isfile(plist):
        return codigo, idioma.texto("servicio_sin_archivo", archivo=plist)
    registro, detalle = launchctl("bootstrap", dominio, plist)
    if registro not in (0, _YA_EN_CURSO) and launchctl("print", f"{dominio}/{servicio}")[0] != 0:
        return registro, idioma.texto("servicio_sin_registrar", detalle=detalle)
    return launchctl(*kickstart)
