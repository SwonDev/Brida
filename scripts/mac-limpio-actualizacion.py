"""Brida se actualiza sola de la 0.1.0 a la 0.1.1, y ante cualquier problema sigue la que había.

Lo ejecuta `mac-limpio.sh` dentro del recinto, con los paquetes de `mac-limpio-paquetes.py`:
`mac-limpio-actualizacion.py <carpeta de paquetes> <puerto> <disco pequeño>`. Un servidor de este mismo Mac hace de repositorio y
cada caso es otra persona: su carpeta personal, su Brida en Aplicaciones y su repositorio, así que van varios a la vez.

Con la app cerrada se ejecuta lo mismo que lanza la barra de menús. Con la app abierta es la ventana de verdad, que se cierra y
se vuelve a abrir sola.
"""
import concurrent.futures
import contextlib
import fcntl
import glob
import http.server
import json
import os
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time
import traceback

PAQUETES, PUERTO, DISCO = sys.argv[1], int(sys.argv[2]), sys.argv[3]
NUEVA, NUEVA_ADHOC, NO_ARRANCA, NO_ARRANCA_ADHOC, REBAJA = (os.path.join(PAQUETES, *partes) for partes in (
    ("entrega", "Brida-0.1.1.zip"), ("entrega-adhoc", "Brida-0.1.1.zip"), ("no-arranca", "Brida-0.1.2.zip"),
    ("no-arranca-adhoc", "Brida-0.1.2.zip"), ("rebaja", "Brida-0.1.3.zip")))


HACE_MUCHO = -63_114_076_800   # fecha de Swift: el aviso de permisos ya está dicho y aceptado


class Repositorio:
    """Lo que publica el repositorio de un caso y lo que se le ha pedido."""

    def __init__(self, paquete: str, etiqueta: str):
        self.paquete, self.etiqueta = paquete, etiqueta
        self.firma = open(paquete + ".sig", "rb").read()
        self.suma = re.search(rf"(\w+)  {re.escape(os.path.basename(paquete))}$",
                              open(os.path.join(os.path.dirname(paquete), "SHA256SUMS"), encoding="utf-8").read(), re.M)[1]
        self.cortar = 0
        self.pausa = 0.0
        self.pedidos: list[tuple[str, str | None]] = []

    def ultima(self, caso: str) -> dict:
        nombre = os.path.basename(self.paquete)
        return {"tag_name": self.etiqueta, "name": self.etiqueta, "body": "", "assets": [
            {"name": n, "browser_download_url": f"http://127.0.0.1:{PUERTO}/{caso}/{n}",
             **({"size": os.path.getsize(self.paquete)} if n == nombre else {})}
            for n in ("SHA256SUMS", nombre + ".sig", nombre.replace(".zip", ".dmg"), nombre)]}


REPOSITORIOS: dict[str, Repositorio] = {}


class Servidor(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def contestar(self, cuerpo: bytes, estado: int = 200) -> None:
        self.send_response(estado)
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def do_GET(self):
        ultima = re.fullmatch(r"/repos/prueba/([\w-]+)/releases/latest", self.path)
        archivo = re.fullmatch(r"/([\w-]+)/([^/]+)", self.path)
        caso = (ultima or archivo or [None, ""])[1]
        repositorio = REPOSITORIOS.get(caso)
        if repositorio is None:
            return self.contestar(b"", 404)
        nombre = os.path.basename(repositorio.paquete)
        if ultima:
            repositorio.pedidos.append(("ultima", None))
            return self.contestar(json.dumps(repositorio.ultima(caso)).encode())
        if archivo[2] == nombre + ".sig":
            return self.contestar(repositorio.firma)
        if archivo[2] == "SHA256SUMS":
            return self.contestar(f"{repositorio.suma}  {nombre}\n".encode())
        if archivo[2] == nombre:
            return self.paquete(repositorio)
        self.contestar(b"", 404)

    def paquete(self, repositorio: Repositorio) -> None:
        tramo, total = self.headers.get("Range"), os.path.getsize(repositorio.paquete)
        repositorio.pedidos.append(("paquete", tramo))
        desde = int(tramo[6:-1]) if tramo and self.headers.get("If-Range") == '"1"' else 0
        self.send_response(206 if desde else 200)
        self.send_header("ETag", '"1"')
        self.send_header("Content-Length", str(total - desde))
        if desde:
            self.send_header("Content-Range", f"bytes {desde}-{total - 1}/{total}")
        self.end_headers()
        corte, repositorio.cortar = repositorio.cortar, 0
        with open(repositorio.paquete, "rb") as archivo, contextlib.suppress(OSError):
            archivo.seek(desde)
            quedan = (corte or total) - desde
            while quedan > 0 and (trozo := archivo.read(min(quedan, 1 << 20))):
                self.wfile.write(trozo)
                quedan -= len(trozo)
                time.sleep(repositorio.pausa)
        if corte:
            self.close_connection = True


class Persona:
    """Una cuenta nueva con la 0.1.0 en su carpeta Aplicaciones."""

    def __init__(self, caso: str, paquete: str = NUEVA, etiqueta: str = "v0.1.1", donde: str | None = None,
                 instalada: str = "instalada"):
        self.caso = caso
        self.casa = os.path.join(donde or os.path.join(PAQUETES, "personas"), caso)
        self.app = os.path.join(self.casa, "Applications", "Brida.app")
        self.datos = os.path.join(self.casa, "Library", "Application Support", "Brida")
        for carpeta in ("tmp", "Applications", "Library/Application Support/Brida/actualizaciones", ".local/bin"):
            os.makedirs(os.path.join(self.casa, carpeta))
        subprocess.run(["cp", "-Rc" if donde is None else "-R", os.path.join(PAQUETES, instalada, "Brida.app"), self.app], check=True)
        # El repositorio de este caso. La clave que trae la app no cambia al elegir otro.
        self.preferencias = os.path.join(self.datos, "actualizaciones", "preferencias")
        with open(self.preferencias + ".plist", "wb") as archivo:
            plistlib.dump({"actualizacionBrida.repositorio": f"prueba/{caso}"}, archivo)
        with open(os.path.join(self.datos, "primera-ejecucion.json"), "w", encoding="utf-8") as archivo:
            json.dump({"version": 1, "silenciado": True}, archivo)
        with open(os.path.join(self.casa, ".local/bin/launchctl"), "w", encoding="utf-8") as archivo:
            archivo.write("#!/bin/sh\nexit 0\n")
        os.chmod(archivo.name, 0o755)
        self.repositorio = REPOSITORIOS[caso] = Repositorio(paquete, etiqueta)
        self.entorno = {**os.environ, "HOME": self.casa, "CFFIXED_USER_HOME": self.casa, "TMPDIR": os.path.join(self.casa, "tmp")}

    def elegir_carpeta(self) -> str:
        """Dónde guarda sus modelos, como en la primera pantalla. Devuelve la ruta de su cola de descargas."""
        guion = """import json, os, subprocess, sys
sys.path.insert(0, sys.argv[1])
def pedir(verbo, datos):
    orden = [os.path.join(sys.argv[1], "bin", "modelos-control"), "primera-ejecucion", verbo, "--json-stdin"]
    return json.loads(subprocess.run(orden, input=json.dumps(datos), capture_output=True, text=True).stdout)
raices = pedir("detectar", {"biblioteca": os.path.join(os.environ["HOME"], "Brida", "AI")})["raices"]["propuesta"]
pedir("guardar", {"confirmado": True, "raices": {raiz["clave"]: raiz["ruta"] for raiz in raices}})
from gestor_modelos import rutas
print(rutas.estado("descargas.json"))"""
        r = subprocess.run([sys.executable, "-I", "-B", "-c", guion, os.path.join(self.app, "Contents/Resources/backend")],
                           env=self.entorno, capture_output=True, text=True, check=False)
        cola = r.stdout.strip()
        self.exigir(cola.startswith(self.casa), f"sus datos van en su carpeta y no en «{cola}» {r.stderr[-300:]}")
        return cola

    def abrir(self, *argumentos: str, app: str | None = None) -> subprocess.Popen:
        return subprocess.Popen([os.path.join(app or self.app, "Contents/MacOS/Brida"), *argumentos], env=self.entorno,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def cerrada(self, app: str | None = None) -> str:
        """Lo que hace la barra con la app cerrada. Devuelve en qué ha quedado."""
        salida, _ = self.abrir("--actualizar-sola", app=app).communicate(timeout=180)
        return salida.strip()

    def olvidar_la_consulta(self) -> None:
        """Como si hubiera pasado un día desde la última."""
        subprocess.run(["/usr/bin/defaults", "write", self.preferencias, "actualizacionBrida.consultadaEl", "-float", "0"],
                       env=self.entorno, check=True)

    def cerrada_otra_vez(self, app: str | None = None) -> str:
        self.olvidar_la_consulta()
        return self.cerrada(app)

    @property
    def version(self) -> str:
        with open(os.path.join(self.app, "Contents/Info.plist"), "rb") as archivo:
            return plistlib.load(archivo)["CFBundleShortVersionString"]

    @property
    def registro(self) -> dict:
        try:
            with open(os.path.join(self.datos, "actualizaciones/registro.json"), encoding="utf-8") as archivo:
                return json.load(archivo)
        except FileNotFoundError:
            return {}

    def apuntar(self, **campos) -> None:
        """Escribe en el registro de la actualización, como si ya hubiera pasado."""
        contenido = {"permisos": [], "retiradas": []} | self.registro | campos
        with open(os.path.join(self.datos, "actualizaciones/registro.json"), "w", encoding="utf-8") as archivo:
            json.dump(contenido, archivo)

    @property
    def restos(self) -> list[str]:
        """Copias junto a la app y diarios sin cerrar."""
        return [n for n in os.listdir(os.path.dirname(self.app)) if "Brida.app" in n and n != "Brida.app"] \
            + [os.path.basename(r) for r in glob.glob(os.path.join(self.datos, "actualizaciones", "promocion-*.json"))]

    def abiertas(self) -> list[int]:
        ejecutable = os.path.join(self.app, "Contents/MacOS/Brida")
        filas = subprocess.run(["ps", "-axwwo", "pid=,command="], capture_output=True, text=True, errors="replace",
                               check=True).stdout.splitlines()
        return [int(pid) for pid, orden in (f.split(None, 1) for f in filas) if os.path.realpath(orden) == os.path.realpath(ejecutable)]

    def cerrar(self) -> None:
        for pid in self.abiertas():
            os.kill(pid, signal.SIGTERM)

    def exigir(self, condicion, que: str) -> None:
        if not condicion:
            raise AssertionError(f"{que} · versión {self.version}, restos {self.restos}, registro {self.registro}, "
                                 f"pedidos {self.repositorio.pedidos[-6:]}")

    def exigir_entera(self, version: str) -> None:
        r = subprocess.run(["codesign", "--verify", "--deep", "--strict", self.app], capture_output=True, text=True, check=False)
        self.exigir(self.version == version and r.returncode == 0, f"tenía que quedar la {version} entera {r.stderr[:200]}")

    def requisito(self) -> str:
        """Lo que macOS apunta de una app al darle un permiso: solo se lo conserva a la que lo cumpla."""
        r = subprocess.run(["codesign", "-d", "-r-", self.app], capture_output=True, text=True, check=True)
        return re.search(r"designated => (.+)", r.stdout)[1]

    def cumple(self, requisito: str) -> bool:
        return subprocess.run(["codesign", "--verify", f"-R={requisito}", self.app], capture_output=True, check=False).returncode == 0

    def esperar(self, condicion, que: str, plazo: float = 90):
        limite = time.monotonic() + plazo
        while not (valor := condicion()):
            if time.monotonic() > limite:
                self.exigir(False, f"no llega: {que}")
            time.sleep(0.2)
        return valor

    def estrenada(self, version: str) -> None:
        """La nueva se ha abierto, se ha dado por buena, no deja copia de la anterior y consta en Actividad."""
        self.esperar(lambda: self.version == version and not self.restos, f"la {version} abierta y dada por buena")
        self.esperar(lambda: self.registro["ultima"].get("anotada"), "en Actividad")
        self.exigir(self.registro["ultima"]["version"] == version, "el registro dice qué versión se instaló")
        anotado = "".join(open(r, encoding="utf-8").read() for r in glob.glob(
            os.path.join(self.casa, "**/operaciones.jsonl"), recursive=True, include_hidden=True))
        self.exigir(f'"version": "{version}"' in anotado, "la operación está escrita")


def instalar_y_estrenar(p: Persona, *, conserva_permisos: bool) -> None:
    """Con la app cerrada: se cambia, se abre y se da por buena."""
    requisito = p.requisito()
    p.elegir_carpeta()
    p.exigir((estado := p.cerrada()) == "instalada", f"contestó «{estado}»")
    p.exigir_entera("0.1.1")
    p.exigir(p.cumple(requisito) is conserva_permisos, f"los permisos {'siguen' if conserva_permisos else 'se pierden'}: {requisito}")
    p.exigir(p.restos, "la 0.1.0 sigue al lado hasta que alguien abra la nueva")
    p.exigir(p.cerrada() == "al-dia", "no se repite")
    p.exigir(not p.abiertas(), "no se abre sola si estaba cerrada")
    p.abrir()
    p.estrenada("0.1.1")
    p.cerrar()
    p.exigir_entera("0.1.1")


def normal() -> str:
    instalar_y_estrenar(Persona("normal"), conserva_permisos=True)
    return "con la app cerrada se instala, y al abrirla se da por buena, no queda copia de la anterior y macOS la tiene por la misma app"


def sin_certificado() -> str:
    """Quien ha dado permisos sabe que los va a perder antes de que se instale."""
    p = Persona("sin-certificado", NUEVA_ADHOC, instalada="instalada-adhoc")
    p.apuntar(permisos=["microfono"])
    p.exigir((estado := p.cerrada()) == "espera:permisos", f"con permisos que perder contestó «{estado}»")
    p.exigir_entera("0.1.0")
    p.apuntar(permisos=["microfono"], avisada="v0.1.1", avisadaEl=HACE_MUCHO)
    p.olvidar_la_consulta()
    instalar_y_estrenar(p, conserva_permisos=False)
    return "sin certificado (FIRMA=adhoc) avisa antes de perder permisos; después se instala y se estrena, y para macOS es otra app"


def estrena_certificado() -> str:
    instalar_y_estrenar(Persona("estrena-certificado", NUEVA, instalada="instalada-adhoc"), conserva_permisos=False)
    return "de una sin certificado a otra con el del proyecto se pasa sola, y ahí se pierden los permisos por última vez"


def abierta_y_en_uso() -> str:
    """Una descarga en marcha impide cerrar; al terminar, Brida se cierra y se vuelve a abrir sola."""
    p = Persona("abierta-y-en-uso")
    cola = p.elegir_carpeta()
    os.makedirs(os.path.dirname(cola), exist_ok=True)
    with open(cola, "w", encoding="utf-8") as archivo:
        json.dump([{"id": "d1", "estado": "descargando", "actualizado": time.time(), "creado": time.time(), "entrada": {},
                    "plan": {}}], archivo)
    primera = p.abrir()
    preparada = os.path.join(p.datos, "actualizaciones/preparacion/*/Brida.app/Contents/Info.plist")
    p.esperar(lambda: glob.glob(preparada), "descargada y comprobada con la app abierta")
    time.sleep(12)
    p.exigir(primera.poll() is None and p.version == "0.1.0" and not p.restos, "con una descarga en marcha no se cierra ni se cambia")
    os.unlink(cola)
    p.esperar(lambda: primera.poll() is not None, "Brida se cierra cuando ya no hay nada en marcha")
    p.esperar(p.abiertas, "se vuelve a abrir sola")
    p.estrenada("0.1.1")
    p.cerrar()
    p.exigir_entera("0.1.1")
    return "abierta, espera a que acabe una descarga; después se cierra, se cambia y se vuelve a abrir sola"


def no_arranca() -> str:
    volver_a_la_anterior(Persona("no-arranca", NO_ARRANCA, "v0.1.2"))
    return "una versión que se cierra al abrirla se retira sola, vuelve a abrirse la anterior y no se repite"


def no_arranca_sin_certificado() -> str:
    p = Persona("no-arranca-sin-certificado", NO_ARRANCA_ADHOC, "v0.1.2", instalada="instalada-adhoc")
    p.apuntar(avisada="v0.1.2", avisadaEl=HACE_MUCHO)   # la copia hereda los permisos de la terminal de quien prueba
    volver_a_la_anterior(p)
    return "sin certificado, la que no arranca también se retira y vuelve la anterior"


def volver_a_la_anterior(p: Persona) -> None:
    primera = p.abrir()
    p.esperar(lambda: primera.poll() is not None, "Brida se cierra para instalar")
    p.esperar(lambda: p.version == "0.1.0" and not p.restos and p.registro.get("retiradas") == ["0.1.2"], "vuelve la anterior")
    p.esperar(p.abiertas, "la anterior se abre otra vez")
    p.exigir_entera("0.1.0")
    p.exigir(p.registro["ultima"]["desenlace"] == "revertida", "queda escrito qué pasó")
    p.cerrar()
    p.esperar(lambda: not p.abiertas(), "cerrada")
    descargas = [t for t, _ in p.repositorio.pedidos].count("paquete")
    estado = p.cerrada_otra_vez()
    p.exigir(estado == "fallo" and [t for t, _ in p.repositorio.pedidos].count("paquete") == descargas,
             f"esa versión no se vuelve a descargar ({estado})")
    p.exigir_entera("0.1.0")


def dos_seguidas() -> str:
    """Quien se cierra para instalar la 0.1.2 es la 0.1.1, que también llegó sola y sigue abierta desde que se estrenó."""
    p = Persona("dos-seguidas")
    p.abrir()
    p.esperar(lambda: p.version == "0.1.1", "se instala la 0.1.1")
    p.repositorio = REPOSITORIOS[p.caso] = Repositorio(NO_ARRANCA, "v0.1.2")
    p.esperar(lambda: p.registro.get("retiradas") == ["0.1.2"] and p.version == "0.1.1" and not p.restos, "vuelve la 0.1.1", 180)
    p.esperar(p.abiertas, "la 0.1.1 se abre otra vez")
    p.exigir_entera("0.1.1")
    p.cerrar()
    return "dos versiones seguidas sin cerrar Brida: si la segunda no arranca, vuelve la primera"


def rechazos() -> str:
    p = Persona("rechazos")
    buena, suma = p.repositorio.firma, p.repositorio.suma
    with open(os.path.join(PAQUETES, "ajena.sig"), "rb") as archivo:
        p.repositorio.firma = archivo.read()
    p.exigir((estado := p.cerrada()) == "fallo", f"firma falsa: contestó «{estado}»")
    p.exigir((estado := p.cerrada()) == "al-dia" and [t for t, _ in p.repositorio.pedidos].count("paquete") == 1,
             f"no se descarga otra vez en la vuelta siguiente de la barra: contestó «{estado}»")
    p.repositorio.firma = buena
    p.repositorio.suma = suma[::-1]
    p.exigir((estado := p.cerrada_otra_vez()) == "fallo", f"suma cambiada: contestó «{estado}»")
    p.repositorio.suma, p.repositorio.etiqueta = suma, "v0.0.9"
    p.exigir((estado := p.cerrada_otra_vez()) == "al-dia", f"versión anterior: contestó «{estado}»")
    p.repositorio = REPOSITORIOS[p.caso] = Repositorio(REBAJA, "v0.1.3")
    p.exigir((estado := p.cerrada_otra_vez()) == "fallo", f"la 0.1.0 con otra etiqueta: contestó «{estado}»")
    p.exigir(not p.restos and not glob.glob(os.path.join(p.datos, "actualizaciones/descargas/*/*.zip")), "no queda nada de lo rechazado")
    p.exigir_entera("0.1.0")
    p.repositorio = REPOSITORIOS[p.caso] = Repositorio(NUEVA, "v0.1.1")
    p.exigir((estado := p.cerrada_otra_vez()) == "instalada", f"la buena sí: contestó «{estado}»")
    return "firma falsa, suma cambiada, versión más vieja y versión vieja con etiqueta nueva: no se instala ninguna"


def cortada() -> str:
    p = Persona("cortada")
    p.repositorio.cortar = os.path.getsize(NUEVA) // 2
    p.exigir((estado := p.cerrada()) == "espera:red", f"contestó «{estado}»")
    p.exigir_entera("0.1.0")
    p.exigir((estado := p.cerrada()) == "instalada", f"al volver la conexión contestó «{estado}»")
    tramos = [tramo for tipo, tramo in p.repositorio.pedidos if tipo == "paquete"]
    p.exigir(len(tramos) == 2 and tramos[0] is None and int(tramos[1][6:-1]) > 1 << 20, f"siguió donde se quedó: {tramos}")
    p.exigir_entera("0.1.1")
    return "una descarga cortada sigue donde se quedó"


def muerta_a_medias() -> str:
    """Se mata el proceso como lo haría un corte de luz: mientras copia junto a la app y justo después del cambio."""
    p = Persona("muerta-a-medias")
    proceso = p.abrir("--actualizar-sola")
    p.esperar(lambda: any(r.startswith(".Brida.app.tmp-") for r in p.restos), "la copia junto a la app")
    proceso.kill()
    proceso.wait()
    p.exigir_entera("0.1.0")
    proceso = p.abrir("--actualizar-sola")
    p.esperar(lambda: p.version == "0.1.1", "el cambio")
    proceso.kill()
    proceso.wait()
    p.exigir_entera("0.1.1")
    p.exigir(p.cerrada() in ("al-dia", "pendiente"), "con la nueva sin estrenar no se hace nada más")
    p.abrir()
    p.esperar(lambda: p.version == "0.1.1" and not any(r.startswith("promocion") for r in p.restos), "se estrena igual")
    p.cerrar()
    p.exigir_entera("0.1.1")
    return "cortada a la mitad en dos puntos, siempre queda una Brida entera que se abre"


def sin_permiso() -> str:
    p = Persona("sin-permiso")
    carpeta = os.path.dirname(p.app)
    os.chmod(carpeta, 0o555)
    try:
        p.exigir((estado := p.cerrada()) == "fallo", f"contestó «{estado}»")
        p.exigir(not [t for t, _ in p.repositorio.pedidos if t == "paquete"], "no descarga lo que no podría instalar")
    finally:
        os.chmod(carpeta, 0o755)
    p.exigir_entera("0.1.0")
    p.exigir((estado := p.cerrada_otra_vez(app=os.path.join(DISCO + "-dmg", "Brida.app"))) == "fallo", f"desde el dmg contestó «{estado}»")
    return "sin permiso para escribir en Aplicaciones o abierta desde el dmg no descarga ni cambia nada"


def disco_lleno() -> str:
    p = Persona("disco-lleno", donde=DISCO)
    relleno = os.path.join(DISCO, "relleno")

    def llenar(quedan: int) -> None:
        # F_PREALLOCATE reserva el sitio sin escribirlo, por tramos: de una vez, APFS lo rechaza.
        with open(relleno, "wb") as archivo:
            while (libre := shutil.disk_usage(DISCO).free - quedan) > 16 << 20 and reservar(archivo, min(libre, 256 << 20)):
                pass

    def reservar(archivo, bytes_: int) -> bool:
        with contextlib.suppress(OSError):   # la descarga ha ocupado antes lo que quedaba
            fcntl.fcntl(archivo, 42, struct.pack("=IiqqQ", 4, 3, 0, bytes_, 0))
            return True
        return False
    llenar(500 << 20)
    p.exigir((estado := p.cerrada()) == "espera:disco", f"con el disco justo contestó «{estado}»")
    p.exigir(not [t for t, _ in p.repositorio.pedidos if t == "paquete"], "ni siquiera descarga")
    os.unlink(relleno)
    p.repositorio.pausa = 0.05
    p.olvidar_la_consulta()
    proceso = p.abrir("--actualizar-sola")
    p.esperar(lambda: glob.glob(os.path.join(p.datos, "actualizaciones/descargas/*/*.parcial")), "empieza a descargar")
    llenar(20 << 20)
    salida, _ = proceso.communicate(timeout=180)
    p.exigir(salida.strip() == "espera:disco", f"lleno a mitad contestó «{salida.strip()}»")
    p.exigir(not p.restos and not glob.glob(os.path.join(p.datos, "actualizaciones/descargas/*/*.parcial")), "suelta lo que ocupaba")
    p.exigir_entera("0.1.0")
    os.unlink(relleno)
    p.repositorio.pausa = 0
    p.exigir((estado := p.cerrada_otra_vez()) == "instalada", f"con sitio otra vez contestó «{estado}»")
    p.exigir_entera("0.1.1")
    return "con el disco justo no descarga; si se llena a mitad, suelta lo suyo y sigue la anterior"


def probar(caso) -> str | None:
    inicio = time.monotonic()
    try:
        frase = caso()
        print(f"  {frase} ({time.monotonic() - inicio:.0f} s)", flush=True)
        return None
    except Exception as error:  # noqa: BLE001 — se cuentan todos los casos aunque falle uno
        detalle = str(error) if isinstance(error, AssertionError) else traceback.format_exc()[-900:]
        print(f"  FALLA {caso.__name__}: {detalle}", flush=True)
        return caso.__name__


# Fuera del recinto, estas copias encontrarían los discos y los datos de quien prueba, y escribirían en ellos.
for ajena in ("/Volumes/" + n for n in subprocess.run(["ls", "/Volumes"], capture_output=True, text=True, check=False).stdout.splitlines()):
    if ajena not in (DISCO, DISCO + "-dmg") and not os.path.islink(ajena) and os.access(ajena, os.R_OK):
        raise SystemExit(f"esta prueba solo corre dentro de mac-limpio.sh: puede leer {ajena}")
servidor = http.server.ThreadingHTTPServer(("127.0.0.1", PUERTO), Servidor)
threading.Thread(target=servidor.serve_forever, daemon=True).start()
CASOS = (abierta_y_en_uso, no_arranca, dos_seguidas, normal, sin_certificado, estrena_certificado, no_arranca_sin_certificado,
         muerta_a_medias, rechazos, disco_lleno, cortada, sin_permiso)
elegidos = [c for c in CASOS if c.__name__ in sys.argv[4:]] or CASOS
with concurrent.futures.ThreadPoolExecutor(3) as hilos:
    fallos = [f for f in hilos.map(probar, elegidos) if f]
if fallos:
    raise SystemExit("fallan: " + ", ".join(fallos))
print("se actualiza sola y nunca se queda sin Brida")
