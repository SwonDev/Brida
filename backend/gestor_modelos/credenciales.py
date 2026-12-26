"""Claves de Hugging Face y Civitai en el Llavero de macOS.

- Se guardan con `/usr/bin/security -i` leyendo la orden por stdin: la clave nunca aparece en la línea de
  órdenes de ningún proceso (`ps`), ni en registros, ni en el menú, ni en archivos del gestor.
- El ítem lo crea `/usr/bin/security`, que queda como aplicación de confianza: el mismo binario lo lee después
  (`find-generic-password -w`, la clave sale por su stdout hacia este proceso) sin diálogos, también desde
  LaunchAgents. Límite: cualquier proceso del usuario puede leerlo igual; es el nivel de
  un archivo de claves con permisos 0600.
- Si el Llavero no tiene la clave se mira en `~/.config/brida/claves.env`, o en el archivo que declare
  `claves-respaldo.json` (ver `declaraciones.py`). Brida nunca escribe en él.
- Antes de pasarla a `security -i` se valida el formato: con caracteres alfanuméricos y `_` no cabe inyectar
  otra orden en su intérprete.
- El menú solo lee `cuentas.json` (vinculada, usuario y fecha; nunca la clave).
"""
from __future__ import annotations

import re
import os
import pwd
import stat
import subprocess
import time
from pathlib import Path
import shlex

from . import declaraciones, dialogos, rutas, util

SECURITY = "/usr/bin/security"
TIMEOUT = "/usr/bin/timeout"
# Punto de inyección de las pruebas: en producción es `subprocess.run`; un doble lo sustituye para que
# ninguna prueba ejecute `/usr/bin/security` ni toque un llavero real.
_ejecutar = subprocess.run
CUENTA = "token"
NO_EXISTE = 44   # con lo que sale `security` cuando el elemento no está
LLAVERO_INICIO_SESION = str(Path.home() / "Library/Keychains/login.keychain-db")
NOMBRES = {"hf": "Hugging Face", "civitai": "Civitai", "proxy": "proxy"}
SERVICIOS = {"hf": "huggingface", "civitai": "civitai", "proxy": "proxy",
             "proxy_http": "proxy-http", "proxy_https": "proxy-https"}
VARIABLES_RESPALDO = {"hf": ("HF_TOKEN", "HUGGINGFACEHUB_API_TOKEN"),
                      "civitai": ("CIVITAI_API_KEY",)}
FORMATOS = {"hf": re.compile(r"^hf_[A-Za-z0-9]{30,200}$"), "civitai": re.compile(r"^[A-Za-z0-9]{20,64}$")}
CUENTAS_JSON = rutas.estado("cuentas.json")


class ClaveInvalida(ValueError):
    pass


def _servicio(cual: str) -> str:
    if cual not in SERVICIOS:
        raise ValueError(f"cuenta desconocida «{cual}» (hay: {', '.join(SERVICIOS)})")
    return f"{rutas.LLAVERO}.{SERVICIOS[cual]}"


def _servicios(cual: str) -> tuple[str, ...]:
    """Dónde puede estar la clave: en el servicio vigente o en el de una instalación anterior de Brida."""
    vigente = _servicio(cual)
    return (vigente, f"{rutas.LLAVERO_ANTERIOR}.{SERVICIOS[cual]}") if rutas.LLAVERO_ANTERIOR else (vigente,)


def _security(args: list[str], *, entrada: str | None = None) -> subprocess.CompletedProcess:
    """Todas las operaciones al llavero quedan acotadas y no escriben secretos en argv."""
    _validar_llavero()
    if args == ["-i"]:
        ordenes = [shlex.split(linea) for linea in (entrada or "").splitlines() if linea.strip()]
        if len(ordenes) != 1 or not ordenes[0] or ordenes[0][0] != "add-generic-password":
            raise RuntimeError("operación de llavero no permitida")
        if ordenes[0][-1] != LLAVERO_INICIO_SESION:
            raise RuntimeError("la operación de llavero no está acotada al llavero autorizado")
    elif (not args or args[0] not in {"find-generic-password", "delete-generic-password"}
          or args[-1] != LLAVERO_INICIO_SESION):
        raise RuntimeError("operación de llavero no permitida o sin ruta explícita")
    return _ejecutar([TIMEOUT, "3", SECURITY, *args], input=entrada, capture_output=True,
                     text=True, timeout=4)


def _validar_llavero() -> None:
    ruta = os.path.realpath(LLAVERO_INICIO_SESION)
    inicio_usuario = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Keychains/login.keychain-db"
    firma_usuario = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Keychains/brida-firma.keychain-db"
    if ruta in {os.path.realpath(inicio_usuario), os.path.realpath(firma_usuario)} and rutas.aislado():
        raise RuntimeError("una prueba no puede usar un llavero real")
    if rutas.aislado():
        raiz = os.environ.get("GESTOR_TMP_PRUEBAS", "")
        # La base se resuelve igual que `rutas._raiz_pruebas`: BRIDA_TMP puede vivir bajo un componente
        # enlazado (p. ej. /tmp → /private/tmp) y una base sin resolver no coincide con la raíz real.
        base = os.path.realpath(rutas.NVME_PRUEBAS_BASE)
        if (not raiz or not os.path.realpath(raiz).startswith(base + os.sep)
                or not ruta.startswith(os.path.realpath(raiz) + os.sep)):
            raise RuntimeError("una prueba solo puede usar su llavero temporal, configurado con GESTOR_TMP_PRUEBAS")
    elif ruta != os.path.realpath(inicio_usuario) or os.path.islink(LLAVERO_INICIO_SESION):
        raise RuntimeError("las operaciones normales solo pueden usar Inicio de sesión")


def _ruta_respaldo() -> Path | None:
    """Archivo de respaldo real o, solo en pruebas, el sintético declarado en `GESTOR_SECRETS_ENV`.

    En producción `GESTOR_SECRETS_ENV` no cuenta: manda `declaraciones.archivo_de_claves`.
    En pruebas, la ruta debe quedar dentro de la raíz de sandboxes para no leer secretos reales.
    """
    if not rutas.PRUEBA:
        return Path(declaraciones.archivo_de_claves())
    valor = os.environ.get("GESTOR_SECRETS_ENV")
    if not valor:
        return None
    try:
        real = os.path.realpath(valor)
        base = os.path.realpath(rutas.NVME_PRUEBAS)
        if os.path.commonpath((real, base)) != base:
            return None
        return Path(real)
    except (OSError, ValueError):
        return None


def ruta_respaldo() -> str:
    """Ruta del archivo de respaldo, o cadena vacía si en este contexto no hay uno legible."""
    ruta = _ruta_respaldo()
    return str(ruta) if ruta else ""


def secreto_local(nombre: str, archivo: Path | None = None) -> str | None:
    """Lee una asignación concreta de un fichero 0600 sin ejecutarlo ni seguir enlaces."""
    if not re.fullmatch(r"[A-Z][A-Z0-9_]*", nombre):
        return None
    archivo = archivo or _ruta_respaldo()
    if archivo is None:
        return None
    try:
        fd = os.open(archivo, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        with os.fdopen(fd, "r", encoding="utf-8") as f:
            info = os.fstat(f.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600):
                return None
            prefijo = nombre + "="
            for linea in f:
                if linea.startswith(prefijo):
                    valor = linea[len(prefijo):].strip()
                    if len(valor) >= 2 and valor[0] == valor[-1] and valor[0] in "\"'":
                        valor = valor[1:-1]
                    return valor or None
    except (OSError, UnicodeError):
        return None
    return None


def _clave_respaldo(cual: str) -> str | None:
    # En modo prueba solo se lee el archivo sintético de `GESTOR_SECRETS_ENV`; nunca el
    # archivo de claves del HOME real. `_ruta_respaldo` impone esa frontera.
    for variable in VARIABLES_RESPALDO.get(cual, ()):
        valor = secreto_local(variable)
        if valor:
            return valor
    return None


def origen(cual: str, *, llavero=None, respaldo=None) -> str:
    """«llavero», «archivo» o «sin_clave»: de dónde puede leer Brida la clave, sin devolver su valor."""
    if cual not in VARIABLES_RESPALDO:
        return "sin_clave"
    try:
        if (llavero or _leer_llavero)(cual):
            return "llavero"
    except Exception:  # noqa: BLE001 — una consulta fallida no inventa una clave
        pass
    try:
        if (respaldo or _clave_respaldo)(cual):
            return "archivo"
    except Exception:  # noqa: BLE001
        pass
    return "sin_clave"


def respaldo_activo(cual: str) -> bool:
    """True si el archivo de secretos todavía entrega una clave para ese proveedor."""
    try:
        return bool(_clave_respaldo(cual))
    except Exception:  # noqa: BLE001
        return False


def validar_formato(cual: str, valor: str) -> str:
    valor = (valor or "").strip()
    if not FORMATOS[cual].fullmatch(valor):
        raise ClaveInvalida(f"Eso no parece una clave de {NOMBRES[cual]}"
                            + (" (empiezan por «hf_»)" if cual == "hf" else ""))
    return valor


def guardar(cual: str, valor: str) -> None:
    valor = validar_formato(cual, valor)
    orden = (f'add-generic-password -U -a {CUENTA} -s {shlex.quote(_servicio(cual))} '
             f'-l {shlex.quote("Gestor de modelos: " + NOMBRES[cual])} -w {valor} '
             f'{shlex.quote(LLAVERO_INICIO_SESION)}\n')
    r = _security(["-i"], entrada=orden)
    # La salida de `security` puede repetir la orden: no se muestra ni se registra.
    if r.returncode != 0 or _leer_llavero(cual) != valor:
        raise RuntimeError(f"No se pudo guardar la clave de {NOMBRES[cual]} en el Llavero")
    _retirar_anterior(cual)


def _leer_llavero(cual: str) -> str | None:
    for servicio in _servicios(cual):
        try:
            r = _security(["find-generic-password", "-a", CUENTA, "-s", servicio, "-w", LLAVERO_INICIO_SESION])
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode != NO_EXISTE:   # solo se mira en el anterior si en el vigente no hay ninguna
            return (r.stdout.strip() or None) if r.returncode == 0 else None
    return None


def _retirar_anterior(cual: str) -> None:
    """Con la clave ya guardada en el servicio vigente, la de una instalación anterior sobra: si la persona la cambió
    porque se filtró, la vieja no puede quedarse en el llavero. Desde el repositorio no se toca: puede ser la que usa
    la app instalada."""
    if rutas.app_contenedora() is None:
        return
    for servicio in _servicios(cual)[1:]:
        if _security(["delete-generic-password", "-a", CUENTA, "-s", servicio,
                      LLAVERO_INICIO_SESION]).returncode not in (0, NO_EXISTE):
            raise RuntimeError("La clave nueva está guardada, pero no se pudo quitar la anterior del Llavero")


def leer(cual: str) -> str | None:
    """La clave en memoria, o el respaldo local; una consulta fallida no abre diálogos ni bloquea al llamador."""
    return _leer_llavero(cual) or _clave_respaldo(cual)


def existe(cual: str) -> bool:
    try:
        return any(_security(["find-generic-password", "-a", CUENTA, "-s", servicio,
                              LLAVERO_INICIO_SESION]).returncode == 0 for servicio in _servicios(cual))
    except (OSError, subprocess.TimeoutExpired):
        return False


def borrar(cual: str) -> bool:
    try:
        # Todos: si quedara el anterior, la clave que la persona acaba de quitar volvería a leerse.
        borrados = [_security(["delete-generic-password", "-a", CUENTA, "-s", servicio,
                               LLAVERO_INICIO_SESION]).returncode == 0 for servicio in _servicios(cual)]
        return any(borrados)
    except (OSError, subprocess.TimeoutExpired):
        return False


# ── Diálogos (osascript, ver dialogos.py) ───────────────────────────────────────────────────────────
def pedir_clave(cual: str) -> str | None:
    """Diálogo con respuesta oculta. None si el usuario cancela."""
    texto = (f"Pega tu clave de API de {NOMBRES[cual]}. Se guardará en el Llavero de macOS y no se "
             "mostrará en ningún sitio.")
    if cual == "hf":
        texto += " Créala en huggingface.co/settings/tokens (con permiso de lectura basta)."
    else:
        texto += " Créala en civitai.com/user/account (API Keys)."
    return dialogos.pedir_oculto(texto)


confirmar = dialogos.confirmar
avisar = dialogos.avisar


# ── Estado para el menú (sin secretos) ──────────────────────────────────────────────────────────────
def estado() -> dict:
    return util.leer_json(CUENTAS_JSON, {}) or {}


def _anotar(cual: str, datos: dict | None) -> None:
    e = estado()
    if datos is None:
        e.pop(cual, None)
    else:
        e[cual] = datos
    util.guardar_json(CUENTAS_JSON, e, modo=0o600)


def vincular(cual: str, comprobar, valor: str | None = None) -> str:
    """Pide (o recibe) la clave, la valida contra el servicio con `comprobar(clave) -> usuario` y la guarda.
    Devuelve el mensaje para el usuario. Con una clave rechazada no se guarda nada."""
    valor = valor if valor is not None else pedir_clave(cual)
    if not valor:
        return "Cancelado: no se ha guardado nada"
    valor = validar_formato(cual, valor)
    usuario = comprobar(valor)   # lanza ValueError si el servicio la rechaza
    guardar(cual, valor)
    _anotar(cual, {"vinculada": True, "usuario": usuario, "fecha": time.strftime("%F %T")})
    return f"Cuenta de {NOMBRES[cual]} vinculada" + (f" ({usuario})" if usuario else "")


def desvincular(cual: str, preguntar: bool = True) -> str:
    if preguntar and not confirmar(f"¿Quitar la clave de {NOMBRES[cual]} del Llavero? Las descargas que la "
                                   "necesiten dejarán de funcionar hasta que la vuelvas a vincular.",
                                   "Desvincular", peligroso=True):
        return "Cancelado: la cuenta sigue vinculada"
    borrar(cual)
    _anotar(cual, None)
    return f"Cuenta de {NOMBRES[cual]} desvinculada"


# ── Credencial del proxy ─────────────────────────────────────────────────────────────────────── El
# JSON de ajustes guarda solo la URL sin `usuario:clave`; el secreto vive aquí, en el Llavero.
PROXY_ARCHIVOS = {"http": rutas.estado("proxy-http-credencial.txt"),
                 "https": rutas.estado("proxy-https-credencial.txt")}


def _proxy_en_archivo() -> bool:
    """Sin Llavero de pruebas configurado, el sandbox usa un fichero 0600 gestionado por este módulo."""
    return rutas.aislado() and not os.environ.get("GESTOR_TMP_PRUEBAS")


def _ranura_proxy(esquema: str) -> tuple[str, str]:
    """(clave del Llavero, archivo del sandbox) para http o https; nunca mezcla las dos ranuras."""
    if esquema not in PROXY_ARCHIVOS:
        raise ValueError("el esquema del proxy debe ser http o https")
    return f"proxy_{esquema}", PROXY_ARCHIVOS[esquema]


def guardar_proxy(url: str, esquema: str) -> None:
    cual, archivo = _ranura_proxy(esquema)
    if not isinstance(url, str) or "@" not in url or not url.rstrip("/"):
        raise ValueError("la credencial del proxy debe venir en la URL")
    if _proxy_en_archivo():
        rutas.escribir_sensible(archivo, url + "\n")
        return
    orden = (f"add-generic-password -U -a {CUENTA} -s {shlex.quote(_servicio(cual))} "
             f"-l {shlex.quote('Gestor de modelos: proxy ' + esquema)} -w {shlex.quote(url)} "
             f"{shlex.quote(LLAVERO_INICIO_SESION)}\n")
    r = _security(["-i"], entrada=orden)
    # La salida de `security` puede repetir la orden: no se muestra ni se registra.
    if r.returncode != 0 or _leer_llavero(cual) != url:
        raise RuntimeError("No se pudo guardar la credencial del proxy en el Llavero")
    _retirar_anterior(cual)


def leer_proxy(esquema: str) -> str | None:
    """Credencial del proxy, o `None` si no hay ninguna **o no se puede leer**.

    Contrato: `None` no distingue «no configurada» de «ilegible» (un enlace o un archivo no regular). Quien necesite
    distinguirlos llama a `hay_proxy`, que devuelve `False` («sin credencial») o `None` («no se puede comprobar») y
    deja el motivo en `descargas.log`. Sin valores en ningún caso salvo el de esta función.
    """
    cual, archivo = _ranura_proxy(esquema)
    if _proxy_en_archivo():
        try:
            return ((rutas.leer_sensible(archivo).decode("utf-8").splitlines() or [""])[0]).strip() or None
        except FileNotFoundError:
            return None
        except OSError:
            # Un enlace o un archivo no regular (leer_sensible no los sigue) cuenta como «sin credencial»:
            # antes `open()` los seguía; ahora se rechazan y quien llama recibe None, no una excepción.
            return None
    return _leer_llavero(cual)


# Mismo registro que usa `descargas._log`: el motivo de una comprobación no posible queda ahí.
REGISTRO_GESTOR = rutas.estado("descargas.log")


def _registrar_desconocido(esquema: str, exc: BaseException) -> None:
    """Anota el motivo sin valores: solo el tipo de error y su mensaje de guardia. Nunca lanza."""
    try:
        from . import hf
        os.makedirs(os.path.dirname(REGISTRO_GESTOR), exist_ok=True)
        with open(REGISTRO_GESTOR, "a", encoding="utf-8") as f:
            mensaje = hf.ocultar_credenciales(f"hay_proxy({esquema}) desconocido: "
                                              f"{type(exc).__name__}: {exc}")
            f.write(f"[{time.strftime('%F %T')}] {mensaje}\n")
    except OSError:
        pass


def hay_proxy(esquema: str) -> bool | None:
    """Presencia de la credencial del proxy, sin leer ni devolver su valor.

    Devuelve `None` («desconocido») si no se puede comprobar: un fallo del Llavero o una
    guardia no es lo mismo que «sin credencial», y la vista lo distingue. El motivo queda
    en `descargas.log`.
    """
    cual, archivo = _ranura_proxy(esquema)
    if _proxy_en_archivo():
        try:
            info = os.lstat(archivo)  # sin seguir enlaces: la misma regla que `leer_proxy`
            if not stat.S_ISREG(info.st_mode):
                raise OSError("no es un archivo regular")
            return info.st_size > 0
        except FileNotFoundError:
            return False
        except OSError as exc:
            _registrar_desconocido(esquema, exc)
            return None
    try:
        # A propósito sin `-w`: la salida solo confirma si existe el elemento.
        for servicio in _servicios(cual):
            resultado = _security(["find-generic-password", "-a", CUENTA, "-s", servicio, LLAVERO_INICIO_SESION])
            if resultado.returncode != NO_EXISTE:
                break
    except (OSError, subprocess.TimeoutExpired, RuntimeError) as exc:
        _registrar_desconocido(esquema, exc)
        return None
    if resultado.returncode == 0:
        return True
    if resultado.returncode == NO_EXISTE:
        return False
    _registrar_desconocido(esquema, RuntimeError(f"security salió con código {resultado.returncode}"))
    return None


def borrar_proxy(esquema: str) -> None:
    cual, archivo = _ranura_proxy(esquema)
    if _proxy_en_archivo():
        try:
            rutas.asegurar_firmas()
            os.unlink(archivo)
        except OSError:
            pass
        return
    borrar(cual)
