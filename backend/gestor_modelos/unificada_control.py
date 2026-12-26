"""Interruptor «API local unificada» de la app.

Verbos (`unificada …`, despachados desde `app_api.despachar`):
- `estado --json`: lectura. `en_marcha`, `parada` o `error`, con la URL base compatible con OpenAI, el
  número de peticiones y tok/s de `/metrics`, y los modelos que publica `/v1/models` (el gateway, no
  un «modelo servido» inventado: la API no etiqueta sus métricas por modelo). `origen` dice si la API
  la arrancó el interruptor (`manual`) o el LaunchAgent (`arranque`).
- `credencial <puerto>`: la piden Claude Code y Codex desde el perfil que crea la app. Deja la API en
  marcha y escribe en la salida el token que deben usar («local» si la API no pide ninguno). El puerto
  en el que la API ha quedado se publica en `unificada-puerto.json`: con él rehace Brida esos perfiles.
- `iniciar --json` / `parar --json`: lanzan y detienen la API bajo demanda. Siempre en 127.0.0.1, con
  `--gestor` obligatorio resuelto aquí y sin ningún secreto en argv. `iniciar` no lanza una segunda
  instancia si ya hay una nuestra (registro manual o LaunchAgent cargado).
- `arranque --json-stdin` `{accion: preparar|confirmar, activar: bool, huella?: str}`: instala o retira el
  LaunchAgent «Arrancar al iniciar sesión». `preparar` no escribe nada y devuelve la explicación y una
  huella del contenido exacto; `confirmar` solo actúa si la huella coincide con la que la persona vio.

La huella es una guarda de integridad (que se confirme exactamente lo que se mostró), no un
consentimiento: el consentimiento es el clic de la persona en la app.

Los sondeos de la app llevan la cabecera `X-Unificada-Sondeo: 1`: el servidor no los cuenta como uso,
así que no aplazan el cierre por inactividad.

Los efectos del sistema (proceso, puertos, HTTP, launchctl, ficheros de LaunchAgents) salen por funciones
de este módulo para que las pruebas los sustituyan por dobles: ninguna prueba arranca la API real.
"""
from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import plistlib
import re
import signal
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.parsers.expat
from xml.sax.saxutils import escape

from . import cuarentena, idioma, procesos, puertos_gestores, rutas, util

VERSION_CONTRATO = 1
ETIQUETA = "dev.brida.unificada"
PUERTOS = tuple(range(8920, 8930))
GESTOR_DEFECTO = "mcode"   # por su nombre: la API lo sigue si cambia de puerto
GESTOR_ANTERIOR = "http://127.0.0.1:8790"
# El interruptor manual se cierra solo tras 10 min sin peticiones (reposo de mcode). El LaunchAgent no.
INACTIVIDAD_INTERRUPTOR = 10
INACTIVIDAD_ARRANQUE = 0
ESPERA_ARRANQUE_S = 10.0
# Parada: SIGTERM y espera; si el proceso sigue vivo, SIGKILL y una espera corta más.
PLAZO_PARADA_S = 5.0
PLAZO_SIGKILL_S = 2.0
TIMEOUT_HTTP_S = 2.0
CABECERA_SONDEO = "X-Unificada-Sondeo"
# Rutas de sondeo propias de la app: no cuentan como peticiones de uso en el resumen.
RUTAS_SONDEO = frozenset({"metrics", "openai.models"})
PLANTILLA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "plantillas", "dev.brida.unificada.plist")
ACCIONES_ARRANQUE = ("preparar", "confirmar")
_RUTA_ETIQUETA = re.compile(r'ruta="([^"]*)"')
_PID_LAUNCHCTL = re.compile(r"^\s*pid = (\d+)\s*$", re.MULTILINE)


# --- Efectos del sistema: sustituibles en pruebas ---------------------------------------------------------

def _ruta_estado() -> str:
    return rutas.estado("unificada.json")


def _ruta_puerto() -> str:
    return rutas.estado("unificada-puerto.json")


def _carpeta_agentes() -> str:
    return os.path.expanduser("~/Library/LaunchAgents")


def _ejecutable() -> str:
    return rutas.orden_propia("unificada")


def _carpeta_logs() -> str:
    return os.path.expanduser("~/Library/Logs/Brida")


def _lanzar(argv: list[str], ruta_log: str, entorno: dict[str, str] | None = None) -> int:
    os.makedirs(os.path.dirname(ruta_log), mode=0o700, exist_ok=True)
    with util.abrir_privado(ruta_log, "a") as log:
        proc = subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
            close_fds=True,
            env={**os.environ, **(entorno or {})},
        )
    return proc.pid


def _vivo(pid: int) -> bool:
    """Uno terminado al que su padre aún no ha recogido no cuenta: ya no atiende a nadie."""
    return procesos.vivo(pid) and not procesos.es_zombi(pid)


def _inicio_proceso(pid: int):
    return procesos.inicio(pid)


def _escucha(puerto: int) -> bool:
    return procesos.escucha(puerto)


def _escucha_el_proceso(puerto: int, pid: int) -> bool | None:
    """¿Escucha en el puerto el proceso `pid` (o un descendiente suyo)? Solo entonces se envía el token. `None` si no se sabe."""
    return procesos.escucha_el_proceso(puerto, pid)


def _matar(pid: int, senal: int) -> None:
    # El proceso se lanzó con start_new_session: su pid es el id de su grupo.
    with contextlib.suppress(OSError):
        os.killpg(pid, senal)


def _keychain_servicio() -> str | None:
    return os.environ.get("UNIFICADA_KEYCHAIN_SERVICIO") or None


def _gestor() -> str:
    return os.environ.get("UNIFICADA_GESTOR") or GESTOR_DEFECTO


def _direccion_gestor(gestor: str | None) -> str | None:
    """La dirección del gestor al que reenvía, aunque se le haya dado por su nombre."""
    return puertos_gestores.url(gestor).removesuffix("/v1") if gestor in puertos_gestores.FABRICA else gestor


def _token() -> str | None:
    """Token Bearer desde el llavero, solo si hay servicio configurado. Nunca se imprime ni va en argv."""
    servicio = _keychain_servicio()
    if not servicio:
        return None
    try:
        salida = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", servicio, "-w"],
            capture_output=True, text=True, timeout=5, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if salida.returncode != 0:
        return None
    return salida.stdout.strip() or None


def _pedir(url: str, token: str | None = None, uso: bool = False) -> tuple[int, str]:
    """GET a la API local. La cabecera Host lleva el puerto, como exige el servidor; el código HTTP se devuelve.

    Con `uso`, la petición aplaza el cierre por inactividad; sin él es un sondeo y no lo aplaza."""
    puerto = urllib.parse.urlsplit(url).port
    cabeceras = {"Host": f"127.0.0.1:{puerto}"} | ({} if uso else {CABECERA_SONDEO: "1"})
    if token:
        cabeceras["Authorization"] = f"Bearer {token}"
    peticion = urllib.request.Request(url, headers=cabeceras, method="GET")
    try:
        with urllib.request.urlopen(peticion, timeout=TIMEOUT_HTTP_S) as respuesta:
            return respuesta.status, respuesta.read(256 * 1024).decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, ""


def _launchctl(*args: str) -> int:
    try:
        return subprocess.run(["/bin/launchctl", *args], capture_output=True, timeout=20, check=False).returncode
    except (OSError, subprocess.SubprocessError):
        return 1


def _pid_agente() -> int | None:
    """Pid que launchd tiene para el LaunchAgent cargado, o None si no está cargado o no está en marcha."""
    try:
        salida = subprocess.run(
            ["/bin/launchctl", "print", f"gui/{os.getuid()}/{ETIQUETA}"],
            capture_output=True, text=True, timeout=10, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if salida.returncode != 0:
        return None
    encontrado = _PID_LAUNCHCTL.search(salida.stdout)
    return int(encontrado.group(1)) if encontrado else None


# --- Respuesta -------------------------------------------------------------------------------------------

def _salida(estado: str, **campos) -> dict:
    base = {
        "version_contrato": VERSION_CONTRATO,
        "estado": estado,
        "url": None,
        "puerto": None,
        "pid": None,
        "gestor": None,
        "origen": None,
        "peticiones": None,
        "tok_por_s": None,
        "tokens": None,
        "modelos": [],
        "arranque_al_iniciar": _arranque_instalado(),
        "error": None,
    }
    base.update(campos)
    return base


def _error(codigo: str, mensaje: str, estado: str = "error", **campos) -> dict:
    return _salida(estado, error={"codigo": codigo, "mensaje": mensaje}, **campos)


def _arranque_instalado() -> bool:
    return os.path.isfile(_ruta_plist())


def _ruta_plist() -> str:
    return os.path.join(_carpeta_agentes(), f"{ETIQUETA}.plist")


def _ruta_log() -> str:
    return os.path.join(_carpeta_logs(), "unificada.log")


def _ejecutable_disponible() -> bool:
    ruta = _ejecutable()
    return os.path.isfile(ruta) and os.access(ruta, os.X_OK)


def _argv_api(puerto: int, inactividad: int, *, gestor: str | None = None, servicio: str | None = None) -> list[str]:
    """Argumentos de la API. Única fuente: el arranque manual y el LaunchAgent usan esta misma lista."""
    argv = [_ejecutable(), "--host", "127.0.0.1", "--puerto", str(puerto),
            "--gestor", gestor or _gestor(), "--inactividad", str(inactividad)]
    servicio = servicio or _keychain_servicio()
    if servicio:
        argv += ["--keychain-servicio", servicio]
    return argv


# --- Métricas --------------------------------------------------------------------------------------------

def resumir_metricas(texto: str) -> dict:
    """Suma las series de `/metrics` sin mirar etiquetas de cliente: solo cuentan rutas y tipos fijos.
    Los sondeos propios de la app (`metrics`, `openai.models`) no suman peticiones."""
    peticiones = 0.0
    tok_n = 0.0
    tok_suma = 0.0
    tokens = {"prompt": 0, "completion": 0}
    for linea in texto.splitlines():
        linea = linea.strip()
        if not linea or linea.startswith("#"):
            continue
        try:
            nombre_y_etiquetas, valor_texto = linea.rsplit(" ", 1)
            valor = float(valor_texto)
        except ValueError:
            continue
        nombre = nombre_y_etiquetas.split("{", 1)[0]
        if nombre == "unificada_requests_total":
            ruta = _RUTA_ETIQUETA.search(nombre_y_etiquetas)
            if ruta and ruta.group(1) in RUTAS_SONDEO:
                continue
            peticiones += valor
        elif nombre == "unificada_tok_per_s_count":
            tok_n += valor
        elif nombre == "unificada_tok_per_s_sum":
            tok_suma += valor
        elif nombre == "unificada_tokens_total":
            for tipo in tokens:
                if f'tipo="{tipo}"' in nombre_y_etiquetas:
                    tokens[tipo] = int(valor)
    return {
        "peticiones": int(peticiones),
        "tok_por_s": round(tok_suma / tok_n, 2) if tok_n > 0 else None,
        "tokens": tokens,
    }


def _modelos(texto: str) -> list[str]:
    try:
        datos = json.loads(texto)
    except ValueError:
        return []
    return [m["id"] for m in datos.get("data", []) if isinstance(m, dict) and isinstance(m.get("id"), str)]


def _rechazo_http(codigo: int) -> tuple[str, str] | None:
    if codigo == 200:
        return None
    if codigo == 401:
        return "token", "la API rechazó el token: no coincide con el de la app"
    if codigo == 403:
        return "host", "la API rechazó la cabecera Host de la consulta de estado"
    return "metricas", f"la API respondió {codigo} a la consulta de estado"


# --- Estado y ciclo de vida ------------------------------------------------------------------------------

def _leer_registro() -> dict | None:
    registro = util.leer_json(_ruta_estado(), None)
    return registro if isinstance(registro, dict) else None


def _borrar_registro() -> None:
    with contextlib.suppress(OSError):
        os.unlink(_ruta_estado())


def _identidad_viva(registro: dict) -> bool:
    """¿Sigue vivo el mismo proceso que arrancó el registro? (pid vivo y mismo inicio: no es un pid reutilizado)."""
    pid = int(registro.get("pid") or 0)
    return pid > 0 and _vivo(pid) and _inicio_proceso(pid) == registro.get("inicio")


def _proceso_propio() -> dict | None:
    """El proceso de la API que es nuestro: el registro manual vivo o el LaunchAgent cargado con pid."""
    registro = _leer_registro()
    if registro is not None:
        if _identidad_viva(registro):
            return {**registro, "origen": registro.get("origen", "manual")}
        _borrar_registro()  # pid muerto o reutilizado: el registro ya no describe nada
    pid = _pid_agente()
    if pid is not None and _vivo(pid):
        return {"pid": pid, "puerto": PUERTOS[0], "origen": "arranque", "gestor": None}
    return None


def estado() -> dict:
    proceso = _proceso_propio()
    if proceso is None:
        return _salida("parada")
    puerto = int(proceso["puerto"])
    pid = int(proceso["pid"])
    url = f"http://127.0.0.1:{puerto}/v1"
    base = {"url": url, "puerto": puerto, "pid": pid, "gestor": _direccion_gestor(proceso.get("gestor")),
            "origen": proceso["origen"]}
    if not (suyo := _escucha_el_proceso(puerto, pid)):
        if suyo is False and _escucha(puerto):
            return _error("puerto", f"el puerto {puerto} lo ocupa otro proceso", **base)
        return _error("escucha", "la API está abierta, pero no responde en su puerto", **base)
    try:
        # El token solo sale hacia el proceso que escucha en el puerto y es nuestro.
        token = _token()
        codigo_metricas, metricas = _pedir(f"http://127.0.0.1:{puerto}/metrics", token)
        codigo_modelos, modelos = _pedir(f"{url}/models", token)
    except (OSError, urllib.error.URLError, ValueError):
        return _error("metricas", "la API está abierta, pero no responde a la consulta de estado", **base)
    rechazo = _rechazo_http(codigo_metricas) or _rechazo_http(codigo_modelos)
    if rechazo:
        return _error(rechazo[0], rechazo[1], **base)
    resumen = resumir_metricas(metricas)
    return _salida(
        "en_marcha",
        peticiones=resumen["peticiones"],
        tok_por_s=resumen["tok_por_s"],
        tokens=resumen["tokens"],
        modelos=_modelos(modelos),
        **base,
    )


def _puerto_libre(preferido: int | None) -> int | None:
    candidatos = sorted(PUERTOS, key=lambda puerto: puerto != preferido)
    return next((puerto for puerto in candidatos if not _escucha(puerto)), None)


def iniciar(preferido: int | None = None) -> dict:
    """Deja la API en marcha, en el puerto `preferido` si está libre, y publica en cuál ha quedado."""
    situacion = _iniciar(preferido)
    puerto = situacion["puerto"]
    if situacion["estado"] == "en_marcha" and util.leer_json(_ruta_puerto(), None) != {"puerto": puerto}:
        util.guardar_json(_ruta_puerto(), {"puerto": puerto}, 0o600)
    return situacion


def _iniciar(preferido: int | None) -> dict:
    if _proceso_propio() is not None:
        return estado()  # ya hay una instancia nuestra: no se lanza otra
    if not _ejecutable_disponible():
        return _error("motor", idioma.texto("brida_falta_orden", orden="unificada"))
    puerto = _puerto_libre(preferido)
    if puerto is None:
        return _error("puerto", "no hay puerto libre en 8920-8929")
    gestor = _gestor()
    pid = _lanzar(_argv_api(puerto, INACTIVIDAD_INTERRUPTOR), _ruta_log())
    inicio = time.monotonic()
    while time.monotonic() - inicio < ESPERA_ARRANQUE_S and not _escucha(puerto):
        if not _vivo(pid):
            return _error("arranque", "la API se cerró al arrancar; revisa el registro de la app")
        time.sleep(0.2)
    if not _escucha(puerto):
        _matar(pid, signal.SIGTERM)
        return _error("arranque", "la API no abrió su puerto a tiempo")
    util.guardar_json(_ruta_estado(), {
        "pid": pid,
        "inicio": _inicio_proceso(pid),
        "puerto": puerto,
        "gestor": gestor,
        "origen": "manual",
        "arrancado": time.strftime("%F %T"),
    }, 0o600)
    return estado()


def credencial(puerto: int) -> tuple[str | None, str | None]:
    """`(token, None)` con la API en marcha en `puerto`, o `(None, motivo)`.

    Un perfil guarda una dirección fija: si la API acabó en otro puerto, el que esperaba el perfil lo
    ocupa otro programa y no se le debe entregar el token.

    Los harnesses reutilizan la credencial unos minutos (Claude Code y Codex, cinco), así que darla cuenta como
    uso: mientras valga, la API no se cierra por inactividad.
    """
    ruta = _ruta_estado() + ".cerrojo"
    os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
    with util.abrir_privado(ruta, "a") as cerrojo:
        # Dos agentes que arrancan a la vez no deben levantar dos copias de la API.
        fcntl.flock(cerrojo, fcntl.LOCK_EX)
        situacion = iniciar(preferido=puerto)
        if situacion["estado"] == "en_marcha" and situacion["puerto"] == puerto and not _aplazar_cierre(puerto):
            situacion = iniciar(preferido=puerto)  # se cerró justo ahora
    if situacion["estado"] != "en_marcha":
        return None, (situacion.get("error") or {}).get("mensaje") or "la API no está en marcha"
    if situacion["puerto"] != puerto:
        return None, idioma.texto("unificada_otro_puerto", puerto=str(situacion["puerto"]))
    return _token() or "local", None


def _aplazar_cierre(puerto: int) -> bool:
    # Sin token: basta con que llegue la petición, y si la API se acaba de cerrar podría contestar otro programa.
    try:
        _pedir(f"http://127.0.0.1:{puerto}/metrics", uso=True)
    except (OSError, ValueError):
        return False
    return True


def _esperar_muerte(pid: int, plazo_s: float) -> bool:
    inicio = time.monotonic()
    while True:
        if not _vivo(pid):
            return True
        if time.monotonic() - inicio >= plazo_s:
            return False
        time.sleep(0.25)


def _olvidar_lo_pendiente() -> None:
    """Lo que la persona acaba de decidir manda sobre un relevo a medias o sobre lo que se retiró."""
    from . import agentes_brida
    agentes_brida.olvidar(ETIQUETA)


def parar() -> dict:
    proceso = _proceso_propio()
    if proceso is None:
        _borrar_registro()
        return estado()
    pid = int(proceso["pid"])
    if proceso["origen"] == "arranque":
        # Lo arrancó launchd: se descarga el agente (sigue instalado y volverá al iniciar sesión).
        _launchctl("bootout", f"gui/{os.getuid()}/{ETIQUETA}")
        _olvidar_lo_pendiente()
    else:
        _matar(pid, signal.SIGTERM)
    if not _esperar_muerte(pid, PLAZO_PARADA_S):
        _matar(pid, signal.SIGKILL)
        if not _esperar_muerte(pid, PLAZO_SIGKILL_S):
            # El proceso sigue vivo: el registro se conserva para poder volver a intentarlo.
            return _error("parar", f"no se pudo detener la API (pid {pid})", pid=pid,
                          puerto=int(proceso["puerto"]), origen=proceso["origen"])
    _borrar_registro()
    return estado()


# --- Arranque al iniciar sesión (LaunchAgent) ------------------------------------------------------------

EXPLICACION_ACTIVAR = (
    "Crea el LaunchAgent {plist}. Al iniciar sesión, macOS abrirá la API local unificada "
    "(OpenAI, Anthropic y Ollama) en 127.0.0.1:{puerto}, solo para este equipo, y la dejará abierta sin cerrarla "
    "por inactividad. Mientras esté activa ocupa memoria y el puerto {puerto} aunque no la uses. "
    "No guarda modelos ni claves en el archivo. Para quitarla, apaga esta opción y confírmala."
)
EXPLICACION_RETIRAR = (
    "Retira el LaunchAgent {plist}: la API ya no arrancará al iniciar sesión y, si está abierta por "
    "el LaunchAgent, se cerrará. Podrás seguir usándola bajo demanda con el interruptor."
)


def _render_plist(**opciones: str | None) -> bytes:
    with open(PLANTILLA, encoding="utf-8") as f:
        plantilla = f.read()
    sustitucion = {
        "__ETIQUETA__": ETIQUETA,
        "__HOME__": os.path.expanduser("~"),
        "__LOG__": _ruta_log(),
        "__RUN_AT_LOAD__": "true",
    }
    for marca, valor in sustitucion.items():
        plantilla = plantilla.replace(marca, escape(valor))
    argumentos = "\n".join(
        f"\t\t<string>{escape(argumento)}</string>" for argumento in _argv_api(PUERTOS[0], INACTIVIDAD_ARRANQUE, **opciones)
    )
    return plantilla.replace("__PROGRAM_ARGUMENTS__", argumentos).encode("utf-8")


def plist_al_dia() -> bytes | None:
    """El plist ya instalado, pero con la orden de esta Brida; `None` si no hay o no se puede leer.

    Conserva el gestor y el servicio del llavero con los que se instaló: quien actualiza no tiene por qué llevarlos en su
    entorno, y sin el segundo la API dejaría de pedir la clave."""
    try:
        with open(_ruta_plist(), "rb") as f:
            argv = [str(a) for a in plistlib.load(f)["ProgramArguments"]]
    except (OSError, ValueError, KeyError, TypeError, xml.parsers.expat.ExpatError):
        return None
    puestos = dict(zip(argv, argv[1:], strict=False))
    gestor = puestos.get("--gestor")
    return _render_plist(gestor=GESTOR_DEFECTO if gestor == GESTOR_ANTERIOR else gestor,
                         servicio=puestos.get("--keychain-servicio"))


def _huella(activar: bool) -> str:
    contenido = _render_plist() if activar else b"retirar:" + ETIQUETA.encode()
    return hashlib.sha256(contenido).hexdigest()


def _explicacion(activar: bool) -> str:
    if activar:
        return EXPLICACION_ACTIVAR.format(plist=_ruta_plist(), puerto=PUERTOS[0])
    return EXPLICACION_RETIRAR.format(plist=_ruta_plist())


def arranque_preparar(activar: bool) -> dict:
    if activar and not _ejecutable_disponible():
        return _arranque_salida("preparar", activar, error={
            "codigo": "motor", "mensaje": idioma.texto("brida_falta_orden", orden="unificada")})
    return _arranque_salida("preparar", activar)


def arranque_confirmar(activar: bool, huella: str | None) -> dict:
    if not isinstance(huella, str) or huella != _huella(activar):
        return _arranque_salida("confirmar", activar, error={
            "codigo": "confirmacion", "mensaje": "la confirmación no coincide con lo que se mostró"})
    if activar and not _ejecutable_disponible():
        return _arranque_salida("confirmar", activar, error={
            "codigo": "motor", "mensaje": idioma.texto("brida_falta_orden", orden="unificada")})
    dominio = f"gui/{os.getuid()}"
    _olvidar_lo_pendiente()
    if activar:
        os.makedirs(_carpeta_logs(), mode=0o700, exist_ok=True)  # antes del bootstrap: launchd escribe ahí
        _escribir_plist(_render_plist())
        _launchctl("bootout", f"{dominio}/{ETIQUETA}")
        cuarentena.quitar(_ruta_plist())
        if _launchctl("bootstrap", dominio, _ruta_plist()) != 0:
            # Sin agente cargado no debe quedar un plist que diga lo contrario.
            with contextlib.suppress(OSError):
                os.unlink(_ruta_plist())
            return _arranque_salida("confirmar", activar, error={
                "codigo": "arranque", "mensaje": "launchd no pudo cargar el LaunchAgent"})
    else:
        _launchctl("bootout", f"{dominio}/{ETIQUETA}")
        with contextlib.suppress(OSError):
            os.unlink(_ruta_plist())
    return _arranque_salida("confirmar", activar)


def _escribir_plist(contenido: bytes) -> None:
    carpeta = _carpeta_agentes()
    os.makedirs(carpeta, exist_ok=True)
    destino = _ruta_plist()
    temporal = destino + ".tmp"
    with open(temporal, "wb") as f:
        f.write(contenido)
    os.chmod(temporal, 0o644)
    os.replace(temporal, destino)


def _arranque_salida(accion: str, activar: bool, error: dict | None = None) -> dict:
    return {
        "version_contrato": VERSION_CONTRATO,
        "accion": accion,
        "activar": activar,
        "ruta": _ruta_plist(),
        "puerto": PUERTOS[0],
        "explicacion": _explicacion(activar),
        "huella": _huella(activar),
        "arranque_al_iniciar": _arranque_instalado(),
        "error": error,
    }
