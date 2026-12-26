"""Adaptador genérico de un motor integrado automáticamente.

Arranca el binario del descriptor en un puerto interno (puerto + 20000) dentro de `sandbox-exec` y publica en el
puerto del gestor el puente común (`puente_openai`), que exige un token nuevo en cada arranque. El binario es de un
tercero, así que:
- no tiene red saliente (ni internet, ni DNS, ni otros servicios locales): solo puede escuchar;
- solo escribe en sus datos (su `TMPDIR` está dentro) y no entra en los temporales del sistema; de `/Users` y
  `/Volumes` solo lee su instalación, la carpeta del modelo y la caché de modelos; no hereda los permisos de macOS de
  Brida ni llega al llavero, a las ventanas, al teclado o a otros procesos (`aislamiento`);
- hereda un entorno construido desde cero (sin claves ni variables del gestor);
- el sandbox limita el bind al puerto exacto, pero el matcher `localhost` de Seatbelt no fija la IP. Por defecto se
  fuerza `127.0.0.1` y el vigilante inspecciona los sockets con `lsof`/`ps` antes de abrir el puente y mientras sirve;
  si detecta una escucha no-loopback, para todos los procesos y pone el motor en cuarentena. El ajuste explícito
  `red=lan` permite esa escucha y se registra.
Uso: python3 adaptador_generico.py --puerto P --motor ID --id MODELO --binario B --modelo RUTA
"""
from __future__ import annotations

import functools
import json
import os
import re
import secrets
import subprocess
import sys
import threading
import time

# Se lanza con `-I` (mcode-servidor), que ignora PYTHONDONTWRITEBYTECODE: sin esto, importar el paquete desde aquí
# dejaría .pyc en la librería (la suite comprueba que la pasada no deja bytecode bajo el árbol bajo prueba).
sys.dont_write_bytecode = True

_LIB = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _LIB not in sys.path:
    sys.path.insert(0, _LIB)
from gestor_modelos import aislamiento, ajustes_motores, atado, bibliotecas, claves_motor, motores, motores_descriptor, motores_genericos, puente_openai, rutas  # noqa: E402
from gestor_modelos.vigilancia_motor import Familia, infractores  # noqa: E402

DESPLAZAMIENTO = 20000


def argumentos(descriptor: dict, ruta_modelo: str, puerto: int, token: str,
               red: str = "loopback") -> tuple[list[str], str]:
    """(argumentos del motor con los marcadores resueltos, nombre del modelo que se le da)."""
    if red not in ajustes_motores.REDES_MOTOR:
        raise SystemExit("alcance de red del motor no válido")
    modelo = ruta_modelo
    if descriptor["modelo_como"] == "repo":
        m = re.search(r"/models--([^/]+?)--([^/]+)/snapshots/", ruta_modelo + "/")
        if not m:
            raise SystemExit("este motor pide un repositorio de Hugging Face y el modelo no está en su caché")
        modelo = f"{m.group(1)}/{m.group(2)}"
    host = "127.0.0.1" if red == "loopback" else "0.0.0.0"
    valores = {"{modelo}": modelo, "{host}": host, "{puerto}": str(puerto),
               "{api_key}": token}
    return [re.sub(r"\{(modelo|host|puerto|api_key)\}", lambda x: valores[x.group()], a)
            for a in descriptor["orden"]], modelo


def entorno(descriptor: dict, datos: str) -> dict[str, str]:
    env = {"PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", **motores.entorno_aislado(datos),
           "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"}
    for variable in descriptor["cache_modelos"]:
        env[variable] = rutas.HF_HUB if variable.startswith(("HF_", "HUGGINGFACE_")) else os.path.join(datos, "modelos")
    return env


def perfil(instalacion: str, modelo: str, datos: str, puerto: int) -> list[str]:
    """El recinto del motor: lee su instalación, el modelo y la caché de modelos, y escucha solo en su puerto."""
    # De un modelo de un solo archivo se abre su carpeta: junto a él van los demás fragmentos.
    lectura = {"INSTALACION": instalacion, "MODELO": os.path.dirname(modelo) if os.path.isfile(modelo) else modelo,
               "CACHE": bibliotecas.hub_que_contiene(modelo)}
    return aislamiento.orden(datos=datos, lectura=lectura, puerto=puerto, servicios=aislamiento.SERVICIOS_DE_MOTOR,
                             vedado={"TOKENS": os.path.dirname(claves_motor.archivo_token(0))})


def nombre_interno(puerto: int, pedido: str, conocido: list[str], token: str) -> str:
    """El nombre con el que el motor lista el modelo (algunos no usan el que se les pasó)."""
    if not conocido:
        try:
            ids = [x["id"] for x in json.loads(puente_openai.responde(puerto, "/v1/models", token) or b"")["data"]]
            conocido.append(pedido if pedido in ids else ids[0])
        except (ValueError, KeyError, TypeError, IndexError):
            return pedido
    return conocido[0]


def main(argv: list[str]) -> int:
    a = {argv[i][2:]: argv[i + 1] for i in range(0, len(argv) - 1, 2)}
    puerto = int(a["puerto"])
    interno = puerto + DESPLAZAMIENTO
    if not 1 <= puerto <= 65535 - DESPLAZAMIENTO:
        raise SystemExit("puerto del adaptador fuera de rango")
    rutas.exigir_nvme()
    ficha = motores_genericos.leer()["motores"].get(a["motor"]) or {}
    if ficha.get("estado") not in ("probando", "integrado"):
        raise SystemExit(f"este motor no puede arrancar: está «{ficha.get('estado') or 'sin integrar'}»")
    d = motores_descriptor.validar(ficha.get("descriptor"))
    binario = os.path.realpath(a["binario"])
    raiz = os.path.realpath(os.path.join(rutas.RUNTIMES_DEDICADOS, a["motor"]))
    if os.path.commonpath([binario, raiz]) != raiz:
        raise SystemExit("el binario no pertenece a la instalación de este motor")
    datos = motores_genericos.datos_motor(a["motor"])
    red = ajustes_motores.red_motor(a["motor"])
    env = entorno(d, datos)
    token = secrets.token_urlsafe(32)
    args, modelo = argumentos(d, a["modelo"], interno, token, red)
    if puente_openai.responde(interno, d["salud"], token) is not None:
        raise SystemExit(f"el puerto interno {interno} ya está ocupado")
    modelo_interno = functools.partial(nombre_interno, interno, modelo, [], token)
    token_publico = secrets.token_urlsafe(32)
    publico = puente_openai.servidor(puerto, interno, a["id"], modelo_interno, d["salud"], d["nombre"],
                                     token_publico, token)
    claves_motor.guardar_token(puerto, token_publico)   # con el puerto ya mío: no piso el token de otro adaptador
    hijo = subprocess.Popen([*perfil(raiz, a["modelo"], datos, interno), binario, *args], env=env, cwd=datos,
                            stdin=subprocess.DEVNULL)
    atado.atar(hijo)
    familia = Familia(hijo.pid, raiz, datos)
    turno = threading.RLock()   # quien cierra no corta una cuarentena a medias; reentrante por las señales repetidas
    lan_anotado = False

    def revisar():
        """Una escucha no-loopback se para en modo normal; `lan` guarda y registra la decisión explícita."""
        nonlocal lan_anotado
        malos = infractores(familia)
        if not malos:
            return
        donde = ", ".join(sorted({x for direcciones in malos.values() for x in direcciones}))
        if red == "lan":
            if not lan_anotado:
                print(f"{d['nombre']}: escucha fuera del bucle local ({donde}); red=lan, decisión explícita guardada",
                      file=sys.stderr, flush=True)
                lan_anotado = True
            return
        print(f"{d['nombre']} escucha fuera del bucle local ({donde}): se para y queda en cuarentena",
              file=sys.stderr, flush=True)
        quedan = familia.detener()
        claves_motor.borrar_token(puerto)
        motores_genericos.cuarentenar(a["motor"], f"escuchaba fuera del bucle local ({donde})" + (
            f"; no se pudo parar el proceso {', '.join(map(str, sorted(quedan)))}" if quedan else ""))
        os._exit(3)

    def cerrar():
        turno.acquire()
        revisar()   # el motor puede haber salido dejando un hijo escuchando
        familia.detener()
        claves_motor.borrar_token(puerto)

    puente_openai.vigilar(hijo, d["nombre"], cerrar)

    def vigilar_puertos():
        while True:
            with turno:
                revisar()
            time.sleep(1)

    def esperar_motor_listo():
        """No sirve tráfico por el puente hasta validar sockets y salud del proceso recién arrancado."""
        limite = time.monotonic() + 30
        while time.monotonic() < limite and hijo.poll() is None:
            revisar()
            if puente_openai.responde(interno, d["salud"], token, timeout=0.25) is not None:
                revisar()
                return
            time.sleep(0.1)
        raise SystemExit("el motor no respondió a su comprobación de salud durante el arranque")

    try:
        esperar_motor_listo()
    except BaseException:
        familia.detener()
        claves_motor.borrar_token(puerto)
        publico.server_close()
        raise
    threading.Thread(target=vigilar_puertos, daemon=True).start()
    publico.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
