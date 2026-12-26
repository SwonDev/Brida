"""Rutas de solo lectura de la instalación real y doble de `security` para la batería.

La batería puede correr sobre una copia del paquete con `HOME` aislado: todo lo
que el gestor ESCRIBE va a ese HOME (lo resuelve `rutas.py`), pero lo que solo se
LEE —los CLI instalados, el catálogo de modelos, el estado del vigilante y el
espejo de tareas— sigue siendo el de la instalación canónica. Resolverlo con
`~` ataba las pruebas al HOME de quien las lanzaba y una copia aislada fallaba.

`SecurityFalso` es la otra frontera: ninguna prueba ejecuta `/usr/bin/security`
ni toca un llavero real; el doble recibe el argv que el producto construye y
responde con los códigos de salida de macOS.
"""

from __future__ import annotations

import os
import pwd
import shlex
import socket
import subprocess
import tempfile
from pathlib import Path

H = os.path.expanduser("~")
H_CANONICO = pwd.getpwuid(os.getuid()).pw_dir


def ruta(relativa: str) -> str:
    """Ruta de solo lectura: la del HOME en uso si existe; si no, la canónica."""
    for base in (H, H_CANONICO):
        candidata = os.path.join(base, relativa)
        if os.path.exists(candidata):
            return candidata
    raise FileNotFoundError(f"no está «{relativa}» ni en {H} ni en {H_CANONICO}")


# uv simulado para las pruebas de entorno: las órdenes de instalación son dobles (`_correr`), así que
# basta una ruta; las pruebas no dependen de que el Mac tenga uv instalado.
_UV_FALSO = "/no-existe/uv-prueba"


PREFIJO_SECURITY = ("/usr/bin/timeout", "3", "/usr/bin/security")
# `security` sale con el OSStatus truncado a un byte: 44 = errSecItemNotFound, 36 =
# errSecInteractionNotAllowed (llavero bloqueado sin poder preguntar) y 45 = errSecDuplicateItem.
CODIGO_NO_EXISTE = 44
CODIGO_SIN_INTERACCION = 36
CODIGO_DUPLICADO = 45
PREFIJO_NOMBRE_LLAVERO = "brida-prueba-"
SUFIJO_NOMBRE_LLAVERO = ".keychain-db"


_GETADDRINFO = socket.getaddrinfo
# Una IP global para los nombres de ejemplo de las pruebas (`*.example` no resuelve y `host_publico`
# falla cerrado).
IP_PUBLICA = "203.0.114.1"


def dns_falso(tabla: dict):
    """Doble de `socket.getaddrinfo`: los nombres de `tabla` se resuelven a mano y el resto por el
    sistema. Cada valor es una lista de IP, `None` (no resuelve) o una función sin argumentos que la
    devuelve (un DNS que cambia de respuesta entre consultas). Devuelve el parche y la lista de los
    nombres consultados."""
    consultas: list[str] = []

    def getaddrinfo(host, puerto, *args, **kwargs):
        nombre = str(host or "").lower().rstrip(".")
        if nombre not in tabla:
            return _GETADDRINFO(host, puerto, *args, **kwargs)
        consultas.append(nombre)
        ips = tabla[nombre]() if callable(tabla[nombre]) else tabla[nombre]
        if ips is None:
            raise socket.gaierror(socket.EAI_NONAME, "nodename nor servname provided, or not known")
        return [(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_STREAM, 6, "",
                 (ip, int(puerto or 0))) for ip in ips]

    from unittest import mock
    return mock.patch("socket.getaddrinfo", getaddrinfo), consultas


def nombres_publicos(caso, *nombres: str) -> None:
    """Hace que `nombres` (espejos o CDN de ejemplo) resuelvan a una IP global durante la prueba `caso`."""
    parche, _ = dns_falso({n: [IP_PUBLICA] for n in nombres})
    parche.start()
    caso.addCleanup(parche.stop)


def llaveros_reales() -> tuple[str, ...]:
    """Rutas canónicas que ninguna prueba puede tocar, aunque el proceso tenga otro HOME."""
    base = os.path.join(pwd.getpwuid(os.getuid()).pw_dir, "Library", "Keychains")
    return tuple(os.path.realpath(os.path.join(base, nombre))
                 for nombre in ("login.keychain-db", "brida-firma.keychain-db"))


class SecurityFalso:
    """Doble de `/usr/bin/security`: registra cada orden del producto y simula un llavero propio.

    Sustituye a `credenciales._ejecutar` (en producción, `subprocess.run`) y recibe el argv que el
    producto construye. Comprueba que la orden está acotada al llavero temporal de la prueba y
    devuelve el código de salida, stdout y stderr que daría `security` en macOS. Nunca ejecuta el
    binario, no crea ningún archivo y no puede tocar la lista de búsqueda del usuario: igual que un
    llavero real, `list-keychains` se rechaza.

    El estado que lee es el que leería el binario: los elementos que el propio producto dio de alta.
    Si el producto cambia la cuenta, el servicio, la ruta o las opciones, el doble responde como
    macOS y la prueba falla.
    """

    def __init__(self, llavero: str):
        self.llavero = llavero
        self.elementos: dict[tuple[str, str], str] = {}
        self.llamadas: list[tuple[list[str], str | None]] = []
        self.respuestas: list[int] = []
        self.bloqueado = False
        self.sin_respuesta = False
        self.bloquear_tras_escrituras: int | None = None
        self._escrituras = 0
        self._comprobar_nombre(llavero)
        self._comprobar_llavero(llavero)

    # ── Guardas ────────────────────────────────────────────────────────────────────────────────
    @staticmethod
    def _comprobar_nombre(ruta: str) -> None:
        """macOS trata `login.keychain*` como el llavero del usuario: una prueba nunca lo usa."""
        nombre = os.path.basename(ruta)
        if not (nombre.startswith(PREFIJO_NOMBRE_LLAVERO) and nombre.endswith(SUFIJO_NOMBRE_LLAVERO)):
            raise AssertionError(f"nombre de llavero de prueba no válido: {nombre}")

    def _comprobar_llavero(self, ruta: str) -> None:
        real = os.path.realpath(ruta)
        if real in llaveros_reales():
            raise AssertionError("la prueba intentó tocar un llavero real")
        if real != os.path.realpath(self.llavero):
            raise AssertionError("la operación no apunta al llavero temporal de la prueba")

    def _comprobar_orden(self, argv: list[str], kw: dict) -> None:
        if argv[:3] != list(PREFIJO_SECURITY):
            raise AssertionError("la orden debe lanzarse con «/usr/bin/timeout 3 /usr/bin/security»")
        if kw.get("capture_output") is not True or kw.get("text") is not True or not kw.get("timeout"):
            raise AssertionError("la orden debe capturar la salida como texto y con un plazo")

    # ── Simulación ─────────────────────────────────────────────────────────────────────────────
    def __call__(self, argv, **kw):
        if not isinstance(argv, (list, tuple)):
            raise AssertionError("la orden debe ser una lista de argumentos")
        argv = list(argv)
        self.llamadas.append((argv, kw.get("input")))
        self._comprobar_orden(argv, kw)
        if self.sin_respuesta:
            raise subprocess.TimeoutExpired(argv[2], kw["timeout"])
        args = argv[3:]
        if not args:
            raise AssertionError("falta la operación de llavero")
        operacion = args[0]
        if operacion == "list-keychains":
            raise AssertionError("una prueba no puede consultar ni modificar la lista de búsqueda del usuario")
        if operacion == "-i":
            return self._interactivo(argv, kw.get("input"))
        if operacion not in {"find-generic-password", "delete-generic-password"}:
            raise AssertionError(f"operación de llavero no simulada: {operacion}")
        self._comprobar_llavero(args[-1])
        if self.bloqueado:
            return self._fallo(argv, CODIGO_SIN_INTERACCION,
                               "SecKeychainSearchCopyNext: User interaction is not allowed.")
        banderas = {"-w"} if operacion == "find-generic-password" else set()
        valores, vistas = self._analizar(args[1:-1], con_valor={"-a", "-s"}, banderas=banderas)
        clave = self._clave(valores)
        if clave not in self.elementos:
            return self._fallo(argv, CODIGO_NO_EXISTE,
                               "SecKeychainSearchCopyNext: The specified item could not be found in the keychain.")
        if operacion == "delete-generic-password":
            del self.elementos[clave]
            return self._ok(argv, "")
        if "-w" in vistas:
            return self._ok(argv, self.elementos[clave] + "\n")
        return self._ok(argv, self._atributos(clave))

    def _interactivo(self, argv: list[str], entrada: str | None):
        lineas = [shlex.split(linea) for linea in (entrada or "").splitlines() if linea.strip()]
        if len(lineas) != 1 or not lineas[0]:
            raise AssertionError("«security -i» debe recibir exactamente una orden")
        tokens = lineas[0]
        if tokens[0] != "add-generic-password":
            raise AssertionError(f"orden interactiva no simulada: {tokens[0]}")
        self._comprobar_llavero(tokens[-1])
        valores, vistas = self._analizar(tokens[1:-1], con_valor={"-a", "-s", "-l", "-w"}, banderas={"-U"})
        if "-l" not in valores or "-w" not in valores:
            raise AssertionError("el alta debe indicar etiqueta (-l) y valor (-w)")
        clave = self._clave(valores)
        if self.bloqueado:
            return self._fallo(argv, CODIGO_SIN_INTERACCION,
                               "SecKeychainItemCreateFromContent: User interaction is not allowed.")
        if clave in self.elementos and "-U" not in vistas:
            return self._fallo(argv, CODIGO_DUPLICADO,
                               "SecKeychainItemCreateFromContent: The specified item already exists in the keychain.")
        self.elementos[clave] = valores["-w"]
        self._escrituras += 1
        if self.bloquear_tras_escrituras is not None and self._escrituras >= self.bloquear_tras_escrituras:
            self.bloqueado = True
        # `security -i` puede repetir la orden leída: el producto no debe mostrar ni registrar esa salida.
        return self._ok(argv, " ".join(tokens) + "\n")

    @staticmethod
    def _analizar(tokens: list[str], *, con_valor: set[str], banderas: set[str]):
        valores: dict[str, str] = {}
        vistas: set[str] = set()
        indice = 0
        while indice < len(tokens):
            token = tokens[indice]
            if token in banderas:
                if token in vistas:
                    raise AssertionError(f"opción repetida: {token}")
                vistas.add(token)
                indice += 1
            elif token in con_valor:
                if token in valores:
                    raise AssertionError(f"opción repetida: {token}")
                if indice + 1 >= len(tokens):
                    raise AssertionError(f"falta el valor de {token}")
                valores[token] = tokens[indice + 1]
                indice += 2
            else:
                raise AssertionError(f"opción no simulada: {token}")
        return valores, vistas

    @staticmethod
    def _clave(valores: dict[str, str]) -> tuple[str, str]:
        if "-a" not in valores or "-s" not in valores:
            raise AssertionError("la orden debe indicar cuenta (-a) y servicio (-s)")
        return (valores["-a"], valores["-s"])

    @staticmethod
    def _atributos(clave: tuple[str, str]) -> str:
        cuenta, servicio = clave
        return ('keychain: "llavero-temporal-de-prueba"\n'
                'version: 512\n'
                'class: "genp"\n'
                'attributes:\n'
                f'    "acct"<blob>="{cuenta}"\n'
                f'    "svce"<blob>="{servicio}"\n')

    def _ok(self, argv: list[str], stdout: str) -> subprocess.CompletedProcess:
        self.respuestas.append(0)
        return subprocess.CompletedProcess(args=argv, returncode=0, stdout=stdout, stderr="")

    def _fallo(self, argv: list[str], codigo: int, motivo: str) -> subprocess.CompletedProcess:
        self.respuestas.append(codigo)
        return subprocess.CompletedProcess(args=argv, returncode=codigo, stdout="",
                                           stderr=f"security: {motivo}\n")

    # ── Consulta para las pruebas ──────────────────────────────────────────────────────────────
    def ordenes(self) -> list[str]:
        """Operaciones lanzadas, en orden (sin el prefijo de `timeout` y `security`)."""
        return [argv[3] for argv, _ in self.llamadas]

    def argv(self, operacion: str) -> list[list[str]]:
        """Argv completos de las llamadas a una operación."""
        return [argv for argv, _ in self.llamadas if argv[3] == operacion]

    def codigos(self) -> list[tuple[str, int]]:
        """(operación, código de salida) de cada orden completada, en orden."""
        return [(argv[3], codigo) for (argv, _), codigo in zip(self.llamadas, self.respuestas)]

    def entradas(self) -> list[str]:
        """Órdenes leídas por stdin, en orden."""
        return [entrada for _, entrada in self.llamadas if entrada]


def binarios(lib: str) -> str:
    """Carpeta `bin` del paquete bajo prueba, en sus dos disposiciones.

    Instalada: `<x>/lib/gestor_modelos` con los programas en `<x>/bin` (el `bin` cuelga del PADRE de la lib).
    Del repositorio y del borrador: `<x>/backend/gestor_modelos` con los programas en `<x>/backend/bin` (el `bin`
    cuelga DE la lib). Se prefiere la que existe; si no hay ninguna, la instalada, para que el error nombre la ruta
    esperada en vez de reventar con `FileNotFoundError` sobre una carpeta inexistente. La variable
    `GESTOR_BIN` manda sobre las dos disposiciones: permite apuntar a otro `bin` sin tocar el código.
    """
    forzado = os.environ.get("GESTOR_BIN")
    if forzado:
        return forzado
    lib = os.path.abspath(lib)
    dentro = os.path.join(lib, "bin")
    if os.path.isdir(dentro):
        return dentro
    return os.path.join(os.path.dirname(lib), "bin")


def binario_repositorio(nombre: str) -> str:
    """Ruta de un ejecutable del checkout que contiene este paquete de pruebas.

    No consulta HOME ni las rutas de instalación: una prueba debe ejercitar el
    mismo backend del que importa `gestor_modelos`, aunque HOME sea temporal.
    """
    if not nombre or Path(nombre).name != nombre:
        raise ValueError("el nombre del ejecutable debe ser un nombre de archivo")
    return str(Path(__file__).resolve().parents[2] / "bin" / nombre)


def fuente_servidor(nombre: str) -> str:
    """Ruta de un módulo de `gestor_modelos.servidor` del paquete bajo prueba."""
    if not nombre or Path(nombre).name != nombre:
        raise ValueError("el nombre del módulo debe ser un nombre de archivo")
    return str(Path(__file__).resolve().parents[1] / "servidor" / f"{nombre}.py")


def fuentes_servidor() -> list[str]:
    """`bin/mcode-servidor` y los módulos de `gestor_modelos.servidor` del checkout bajo prueba."""
    modulo = Path(__file__).resolve().parents[1] / "servidor"
    return [binario_repositorio("mcode-servidor"), *(str(p) for p in sorted(modulo.glob("*.py")))]


def nodo_servidor(nombre: str, *, metodo: bool = False):
    """Primer nodo `ast` con ese nombre en el servidor o sus módulos; con `metodo`, dentro de una clase."""
    import ast

    for fuente in fuentes_servidor():
        arbol = ast.parse(Path(fuente).read_text(encoding="utf-8"), filename=fuente)
        nodos = [n for c in arbol.body if isinstance(c, ast.ClassDef) for n in c.body] if metodo else arbol.body
        for nodo in nodos:
            if isinstance(nodo, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and nodo.name == nombre:
                return nodo
            if not metodo and isinstance(nodo, (ast.Assign, ast.AnnAssign)):
                destinos = nodo.targets if isinstance(nodo, ast.Assign) else [nodo.target]
                if any(isinstance(t, ast.Name) and t.id == nombre for t in destinos):
                    return nodo
    raise KeyError(f"{nombre} no existe en mcode-servidor")


def sandbox_aislado(prefijo: str, base: str | None = None) -> str:
    """Sandbox nuevo (bajo `base`, o `rutas.NVME_PRUEBAS`) con su carpeta `nvme` dentro.

    `nvme` es el volumen de datos del subproceso que lo use. No toca `os.environ` del proceso que llama."""
    from gestor_modelos import rutas
    sandbox = tempfile.mkdtemp(prefix=prefijo, dir=base if base is not None else rutas.NVME_PRUEBAS)
    os.makedirs(os.path.join(sandbox, "nvme"), exist_ok=True)
    return sandbox


def entorno_aislado(prefijo: str | None = None, base: str | None = None, *, sandbox: str | None = None,
                    **variables: str) -> dict[str, str]:
    """Entorno de un subproceso de prueba con `GESTOR_PRUEBA` y su `GESTOR_PRUEBA_RAIZ` coherentes.

    El sandbox es `sandbox` o uno nuevo creado con `prefijo` bajo `base`; su volumen de datos es
    `<sandbox>/nvme`, que se crea si falta. Sin esto, un subproceso con su propio `GESTOR_PRUEBA`
    heredaría el `GESTOR_PRUEBA_RAIZ` del sandbox exterior, que cae fuera de su sandbox y `rutas` rechaza.
    Las variables extra se añaden al final (pisan las heredadas)."""
    if sandbox is None:
        sandbox = sandbox_aislado(prefijo or "gestor-", base)
    entorno = {**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": volumen_de_sandbox(sandbox)}
    entorno.update(variables)
    return entorno


def volumen_de_sandbox(sandbox: str) -> str:
    """Crea `<sandbox>/nvme` si falta y devuelve su ruta: el volumen de datos (`GESTOR_PRUEBA_RAIZ`) del subproceso."""
    nvme = os.path.join(sandbox, "nvme")
    os.makedirs(nvme, exist_ok=True)
    return nvme


def sustituir_en_modulos(espacio, nombre: str, doble):
    """Parche que sustituye `nombre` por `doble` en `espacio` y en los módulos del servidor que lo tengan.

    Los módulos de `gestor_modelos.servidor` se importan entre sí con `from .x import nombre`, así que cada
    uno guarda su propia referencia. `espacio` puede ser el módulo cargado de `bin/mcode-servidor` o el
    diccionario que devuelve `runpy.run_path`: el parche alcanza a la copia que de verdad se ejecuta.
    """
    import contextlib
    import types
    from unittest import mock

    def es_del_servidor(valor) -> bool:
        return isinstance(valor, types.ModuleType) and (
            valor.__name__ == "gestor_modelos.servidor" or valor.__name__.startswith("gestor_modelos.servidor."))

    pila = contextlib.ExitStack()
    if isinstance(espacio, dict):
        hallado = nombre in espacio
        if hallado:
            pila.enter_context(mock.patch.dict(espacio, {nombre: doble}))
        pendientes = [v for v in list(espacio.values()) if es_del_servidor(v)]
    elif isinstance(espacio, types.ModuleType):
        hallado = hasattr(espacio, nombre)
        if hallado:
            pila.enter_context(mock.patch.object(espacio, nombre, doble))
        pendientes = [v for v in list(vars(espacio).values()) if es_del_servidor(v)]
    else:
        raise TypeError("el espacio que se parchea debe ser un módulo o un diccionario de globals")
    vistos = set()
    while pendientes:
        modulo = pendientes.pop()
        if id(modulo) in vistos:
            continue
        vistos.add(id(modulo))
        if hasattr(modulo, nombre):
            hallado = True
            pila.enter_context(mock.patch.object(modulo, nombre, doble))
        for valor in list(vars(modulo).values()):
            if es_del_servidor(valor) and id(valor) not in vistos:
                pendientes.append(valor)
    if not hallado:
        pila.close()
        raise AttributeError(f"ni el servidor ni sus módulos tienen «{nombre}»: la sustitución no haría nada")
    return pila
