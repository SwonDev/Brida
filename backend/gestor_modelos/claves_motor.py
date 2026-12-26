"""La clave de cada motor: nueva en cada arranque y conocida solo por Brida.

Quien abre un puerto de un motor sin clave lo usa sin pasar por el gestor: una web, o la cuenta de otra persona de este Mac.
`proteger` da la clave al motor por su entorno, nunca en la orden, que `ps` enseña a cualquiera. Al que no la pide, o no en
todas sus rutas, se la exige `guardia_motor`, que lo arranca.

La clave vive en el estado de Brida, en un archivo por puerto que solo lee esta cuenta, y no sale en registros. `rutas` la
instala en todas las peticiones locales de cada proceso (`instalar_autorizacion`), que nunca salen por un proxy. Gemelo en Rust: `claves_motor.rs`.
"""
from __future__ import annotations

import contextlib
import os
import secrets
import socket
import urllib.parse
import urllib.request

HOST_LOCAL = "127.0.0.1"
VARIABLE = "BRIDA_CLAVE_MOTOR"
_SIN_RED = {"HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"}
# La variable de la que lee su clave cada motor.
VARIABLES = {
    "llamacpp": "LLAMA_API_KEY", "splash": "SPLASH_API_KEY", "omlx": "OMLX_API_KEY", "mtplx": "MTPLX_API_KEY",
    "qwegn": "QWG_API_KEY", "mlx-vlm": "MLX_VLM_SERVER_API_KEY", "rapid-mlx": "RAPID_MLX_API_KEY",
    "vllm-mlx": VARIABLE, "strata": "STRATA_API_KEY", "nanoattention": "NANOATTENTION_API_KEY",
    "mlx-serve": VARIABLE, "sushi": VARIABLE, "llamacpp-prism": "LLAMA_API_KEY", "megakernel": VARIABLE,
    "mlx": VARIABLE, "mlx-audio": VARIABLE, "acestep": VARIABLE,
}
# Los que arranca `guardia_motor`. MLX y MLX-Audio no tienen clave; ACE-Step no la pide en sus rutas compatibles con OpenRouter.
GUARDADOS = frozenset({"mlx", "mlx-audio", "acestep"})
_GUARDIA = os.path.join(os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(os.path.realpath(__file__))),
                        "gestor_modelos", "guardia_motor.py")
# Los demás motores del registro. Cada uno está en un solo sitio: lo comprueba `scripts/guarda-motores.py`.
# Se protegen de otra manera.
CON_GUARDIA = frozenset({
    "atomic",                                   # la clave de Strata o la de llama.cpp, según su compilación
    "ollama", "magnitude", "mlx-vlm-embed",     # su adaptador solo atiende a este Mac
    "comfyui", "haru-mlx", "llamacpp-sherry",   # un token nuevo cada vez
    "acemusic",                                 # el propio motor rechaza a quien no llama desde este Mac
})
# Contestan sin clave: SECURITY.md los nombra. sd.cpp la admite, pero su puerto es para los programas de la persona, que no
# pasan por el gestor y no podrían saberla.
ABIERTOS = frozenset({"uzu", "sd-cpp"})
# No escuchan en ningún puerto, o no los arranca Brida.
SIN_SERVIDOR = frozenset({
    "mflux", "fastvideo", "yue", "magenta-rt", "idol-sdk", "trellis-silicon", "whisper-cpp", "parakeet-mlx", "seed-vc",
    "rvc", "transformers", "egemma", "laya-mlx", "sculta", "llama-blood",
})
_OPCIONES = {motor: ["--api-key-env", VARIABLE, "--api-key-strict"] for motor in ("mlx-serve", "sushi")}
_LLAMA = {"LLAMA_ARG_CORS_ORIGINS": "localhost"}
_ENTORNO = {
    "llamacpp": _LLAMA,
    "llamacpp-prism": _LLAMA,
    "mlx": _SIN_RED,
    "mlx-vlm": _SIN_RED,
    "mlx-audio": _SIN_RED,
}
_PUERTO = ("--port", "--puerto", "--listen-port")
# Si el catálogo ya fija la clave, manda la persona.
_CLAVE_PROPIA = ("--api-key", "--api-key-file", "--api-key-env", "--no-auth", "--no-api-key")


def archivo_token(puerto: int) -> str:
    from . import rutas

    return os.path.join(rutas.estado("claves-motor"), f"{int(puerto)}.token")


def guardar_token(puerto: int, token: str) -> None:
    """La clave del motor de `puerto`, solo para esta cuenta. Falla (y el motor no arranca) si otros podrían leerla."""
    archivo = archivo_token(puerto)
    os.makedirs(os.path.dirname(archivo), mode=0o700, exist_ok=True)
    borrar_token(puerto)
    descriptor = os.open(archivo, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w") as f:
        estado = os.fstat(f.fileno())
        if estado.st_mode & 0o077 or estado.st_uid != os.getuid():
            borrar_token(puerto)
            raise SystemExit("no se puede guardar el token del motor: el volumen deja que otros lo lean")
        f.write(token)


def borrar_token(puerto: int) -> None:
    with contextlib.suppress(FileNotFoundError):
        os.unlink(archivo_token(puerto))


def leer_token(puerto: int) -> str | None:
    try:
        with open(archivo_token(puerto), encoding="ascii") as f:
            return f.read(200) or None
    except (OSError, ValueError):
        return None


class _Autorizacion(urllib.request.BaseHandler):
    """Pone la clave del puerto en las peticiones locales a un motor que la tenga, por encima de lo que traiga la petición y
    sin que viaje en una redirección."""

    def http_request(self, peticion):
        anfitrion, _, puerto = peticion.host.rpartition(":")
        if anfitrion == HOST_LOCAL and puerto.isdigit():
            token = leer_token(int(puerto))
            if token:
                peticion.add_unredirected_header("Authorization", f"Bearer {token}")
        return peticion


class _ProxySoloFuera(urllib.request.ProxyHandler):
    """El proxy del entorno o de macOS, salvo para este Mac: allí no llegaría al motor y se quedaría con su clave."""

    def proxy_open(self, req, proxy, type):
        if urllib.parse.urlsplit(f"//{req.host}").hostname in (HOST_LOCAL, "localhost", "::1"):
            return None
        return super().proxy_open(req, proxy, type)


def instalar_autorizacion() -> None:
    """Vale para todo el `urlopen` del proceso. Lo llama `rutas` al cargarse."""
    urllib.request.install_opener(urllib.request.build_opener(_ProxySoloFuera, _Autorizacion))


_DIRECTA = urllib.request.build_opener(urllib.request.ProxyHandler({}), _Autorizacion)


def abrir(peticion: urllib.request.Request | str, timeout: float):
    """Abre una petición a un servidor de este Mac: nunca por un proxy, y con la clave del puerto si la tiene. Es la conexión de
    quien habla con un motor sin pasar por el gestor."""
    return _DIRECTA.open(peticion, timeout=timeout)


def cabecera(puerto: int) -> str:
    """La línea de la cabecera con la clave del puerto, para quien habla por un socket; nada si no tiene."""
    token = leer_token(puerto)
    return f"Authorization: Bearer {token}\r\n" if token else ""


def _puerto_de(args: list[str]) -> int | None:
    for opcion, valor in zip(args, args[1:]):
        if opcion in _PUERTO and valor.isdigit():
            return int(valor)
    return None


def _escucha(puerto: int) -> bool:
    with socket.socket() as s:
        s.settimeout(1)
        return s.connect_ex((HOST_LOCAL, puerto)) == 0


def _servidor(args: list[str], motor: str | None) -> str | None:
    """El motor cuyo servidor arranca de verdad con esa orden. None: su adaptador ya pone una clave."""
    if any(a.endswith("adaptador_generico.py") for a in args):
        return None
    if motor == "atomic":   # la compilación anterior es un `llama-server`
        return "strata" if any(a.endswith("lanzador_atomic.py") for a in args) else "llamacpp"
    decidido = motor in VARIABLES or motor in CON_GUARDIA or motor in ABIERTOS
    return motor if decidido else "llamacpp"   # lo que `comando_backend` arranca con un nombre que no conoce


def _con_guardia(args: list[str]) -> list[str]:
    """`python [-P] -m módulo …` o `python guion.py …`, arrancado por `guardia_motor`."""
    i = 1
    while i < len(args) and args[i].startswith("-") and args[i] != "-m":
        i += 1
    return [*args[:i], _GUARDIA, *args[i + (args[i:i + 1] == ["-m"]):]]


def proteger(args: list[str], motor: str | None, env: dict[str, str]) -> list[str]:
    """La orden con la que arranca el motor. Pone en `env` lo que lo cierra a quien no es Brida y guarda la clave del puerto."""
    motor = _servidor(args, motor)
    puerto = _puerto_de(args)
    # Con el puerto ocupado este motor no llegará a escuchar: la clave que hay es la del que ya contesta ahí.
    if puerto is None or _escucha(puerto):
        return args
    borrar_token(puerto)
    env.update(_ENTORNO.get(motor, {}))
    if any(a.split("=", 1)[0] in _CLAVE_PROPIA for a in args):
        return args
    if motor in GUARDADOS:
        args = _con_guardia(args)
    if variable := VARIABLES.get(motor):
        # Un motor que la recibe en la orden tomaría por otra opción una que empezara por guion.
        env[variable] = secrets.token_urlsafe(32).lstrip("-")
        guardar_token(puerto, env[variable])
    return [*args, *_OPCIONES.get(motor, [])]
