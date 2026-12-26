"""El recinto de `sandbox-exec` en el que Brida ejecuta código de terceros: motores integrados y código de un modelo.

- Sin red saliente (ni internet, ni DNS, ni servicios locales). Con `puerto`, solo puede escuchar en él. Con `descarga`, solo sale
  por HTTPS: es para traer lo que después se compila o se ejecuta sin red.
- Solo escribe en `datos`, que no puede quitar ni cambiar por otra carpeta ni por un enlace: la vez siguiente se abriría lo que él
  eligiera. No entra en los temporales del sistema. De `/Users` y `/Volumes` lee lo que se le nombra.
- Sin los permisos de macOS que tenga Brida: el programa no responde en su nombre, y solo habla con los servicios del
  sistema de la lista `servicios`. Quedan fuera el que concede permisos, el de ventanas, el teclado y el ratón, las
  preferencias, el llavero y el portapapeles.
- Sin los terminales de otros programas: escribir en uno es hablar en su nombre. Tampoco puede teclear en el suyo (`TIOCSTI`):
  lo que dejara escrito lo ejecutaría el terminal de la persona.
- Sin Apple Events, abrir aplicaciones o direcciones, trabajos de launchd ni señales a procesos ajenos.
- Lo que macOS no deja cerrar: los argumentos y las variables de entorno de los demás programas de la persona se pueden leer
  (`KERN_PROCARGS2`), también con `(deny default)`. Por eso ninguna clave viaja por ahí.

El recinto de las tareas de un agente parte de este mismo perfil: `backend/rust/brida-recinto/src/perfil.rs`, y la prueba
`la_base_es_la_misma_que_la_de_python` falla si se separan.
"""
from __future__ import annotations

import os
import sys

from . import rutas

SANDBOX = "/usr/bin/sandbox-exec"
_SIN_RESPONSABILIDAD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sin_responsabilidad.py")
# Para los motores: sin el nombre del usuario fallan al arrancar los que lo consultan, y sin la configuración de red abortan
# las bibliotecas de red de Rust, aunque no lleguen a conectarse.
SERVICIOS_DE_MOTOR = ("com.apple.system.opendirectoryd.libinfo", "com.apple.SystemConfiguration.configd")


def orden(*, datos: str, lectura: dict[str, str], vedado: dict[str, str] | None = None, puerto: int | None = None,
          subprocesos: bool = True, servicios: tuple[str, ...] = (), descarga: bool = False) -> list[str]:
    """La orden que precede al programa. Las rutas viajan como parámetros, nunca dentro del perfil;
    `lectura` y `vedado` son `{NOMBRE: ruta}`, y lo vedado manda sobre lo legible. Sin `subprocesos`, el programa es un
    único proceso: ninguno puede salirse de su grupo y sobrevivir a la orden de pararlo. `servicios` son los del sistema
    que puede usar además del compilador de Metal, sin el que la GPU no ejecuta nada."""
    vedado = vedado or {}
    # Seatbelt solo acepta `localhost` o `*` como host, y localhost no equivale a 127.0.0.1: quien abre un puerto vigila
    # además sus sockets.
    escucha = f'(allow network-bind network-inbound (local ip "localhost:{int(puerto)}"))\n' if puerto is not None else ""
    if descarga:
        escucha += '(allow network-outbound (remote tcp "*:443") (literal "/private/var/run/mDNSResponder"))\n'
    legibles = " ".join(f'(subpath (param "{nombre}"))' for nombre in (*lectura, "DATOS"))
    # En Seatbelt una regla con el nombre exacto de la operación gana a la del comodín, vaya antes o después: lo que se niega
    # con su nombre se repone con su nombre.
    cerradas = "".join(f'(deny file-read* file-read-data file-read-xattr (subpath (param "{nombre}")))\n' for nombre in vedado)
    admitidos = "".join(f' (global-name "{nombre}")' for nombre in servicios)
    reglas = f"""(version 1)
(allow default)
(deny network*)
{escucha}(deny file-write*)
(allow file-write* (subpath (param "DATOS")) (subpath "/dev"))
(deny file-write-unlink file-write-create (literal (param "DATOS")))
(deny file-read* file-read-data file-write* file-write-data file-ioctl (regex #"^/dev/ttys[0-9]+"))
(deny file-ioctl (ioctl-command TIOCSTI))
(deny file-read-data file-read-xattr (subpath (param "CASA")) (subpath "/Users") (subpath "/Volumes"))
(deny file-read* (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp"))
(allow file-read* file-read-data file-read-xattr {legibles})
{cerradas}(deny mach-lookup)
(allow mach-lookup (xpc-service-name "com.apple.MTLCompilerService"){admitidos})
(deny mach-register)
(deny hid-control)
(deny iokit-open (iokit-user-client-class-regex #"^IOHID"))
(deny user-preference-read user-preference-write)
(deny distributed-notification-post)
(deny appleevent-send)
(deny signal)
(allow signal (target same-sandbox))
{"" if subprocesos else "(deny process-fork)"}
(deny lsopen)
(deny job-creation)
(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/security") (literal "/bin/launchctl")
  (literal "/usr/bin/open"))"""
    parametros = {"CASA": rutas.H, **lectura, "DATOS": datos, **vedado}
    previa = [sys.executable, "-I", "-S", "-B", _SIN_RESPONSABILIDAD, SANDBOX]
    for nombre, ruta in parametros.items():
        previa += ["-D", f"{nombre}={os.path.realpath(ruta)}"]
    return [*previa, "-p", reglas]
