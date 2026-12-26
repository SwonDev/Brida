"""Se rompe a propósito lo que usa una Brida ya en marcha, y tiene que notarlo, decirlo en una frase y arreglarlo.

Lo ejecuta `mac-limpio.sh` con el Python de la app: `mac-limpio-averias.py <backend> <disco> <imagen del disco>`. Los modelos
están en un disco propio (una imagen que se conecta y se desconecta de verdad) y las tareas, en un launchd de mentira que
lanza sus procesos. Lo demás es como en `mac-limpio-capacidades.py`, del que toma el servidor de modelos y los motores.

En cada avería corre una pasada del vigilante, como hace launchd cada minuto, y se mira lo que vería la persona.
"""
import glob
import importlib.util
import json
import os
import shutil
import socket
import subprocess
import sys
import time

import mac_limpio_copia

BACKEND, DISCO, IMAGEN = os.path.realpath(sys.argv[1]), sys.argv[2], sys.argv[3]
CASA = os.environ["HOME"]
AQUI = os.path.dirname(os.path.realpath(__file__))
PUERTO = mac_limpio_copia.puertos_propios(BACKEND)
spec = importlib.util.spec_from_file_location("capacidades", os.path.join(AQUI, "mac-limpio-capacidades.py"))
mac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mac)
ELEGIDAS = ["chat", "imagen", "tts"]
AGENTES = os.path.join(CASA, "Library", "LaunchAgents")
GESTOR, VIGILANTE = "ai.gestor-modelos-app.mcode-servidor", "ai.gestor-modelos-app.modelos-vigilante"


def exigir(condicion, que: str, visto=None) -> None:
    if not condicion:
        raise SystemExit(f"{que}: {json.dumps(visto, ensure_ascii=False, default=str)[:900]}")
    print(f"  {que}", flush=True)


def esperar(condicion, plazo: float = 30):
    limite = time.monotonic() + plazo
    while not (valor := condicion()) and time.monotonic() < limite:
        time.sleep(0.3)
    return valor


def ejecutar(*orden: str) -> subprocess.CompletedProcess:
    return subprocess.run(orden, capture_output=True, text=True, check=False)


def pasada(*, de_la_copia: bool = False) -> dict:
    """Una pasada entera del vigilante. Devuelve los avisos que quedan, los mismos que enseña Brida. El de la app alterada,
    que esta copia lo está, solo con `de_la_copia`."""
    from gestor_modelos import rutas, util
    inicio = time.time()

    def terminada() -> dict | None:
        """La que lanza launchd puede estar en marcha: entonces la nuestra no hace nada y se repite."""
        r = ejecutar(os.path.join(BACKEND, "bin", "modelos-vigilante"), "--ahora")
        assert r.returncode == 0, r.stderr[-900:]
        estado = util.leer_json(rutas.estado("vigilante.json"), {}) or {}
        return estado if float(estado.get("ultima") or 0) > inicio else None
    estado = esperar(terminada, 60)
    assert estado, "el vigilante no termina una pasada"
    return {c: a for c, a in (estado.get("avisos") or {}).items() if de_la_copia or c != "acceso:app"}


def puerto_del_gestor() -> int:
    from gestor_modelos import puertos_gestores
    return puertos_gestores.puerto("mcode")


def contesta() -> bool:
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", puerto_del_gestor())) == 0


def poner_en_marcha() -> None:
    mac.estrenar_mac()
    with open(os.path.join(CASA, ".local", "bin", "launchctl"), "w", encoding="utf-8") as archivo:
        archivo.write(f'#!/bin/sh\nexec "{sys.executable}" -B "{AQUI}/mac-limpio-launchd.py" "{CASA}/tareas" "$@"\n')
    os.chmod(archivo.name, 0o755)
    crt = mac.certificado()
    proxy, _ = mac.servir(mac.reducir_catalogo(), crt)
    os.environ.update(HTTPS_PROXY=proxy, https_proxy=proxy, NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost",
                      SSL_CERT_FILE=crt)
    biblioteca = os.path.join(DISCO, "AI")
    raices = mac.pedir("primera-ejecucion", "detectar", "--json-stdin", datos={"biblioteca": biblioteca})["raices"]
    hecho = mac.pedir("primera-ejecucion", "guardar", "--json-stdin", datos={
        "confirmado": True, "raices": {raiz["clave"]: raiz["ruta"] for raiz in raices["propuesta"]}})
    assert hecho["estado"] == "ok", hecho
    from gestor_modelos import aprovision_ejecutor as ejecutor, puesta_en_marcha
    ejecutor.lanzar = lambda **_: None
    plan = mac.pedir("autoaprovision", "plan", "--json", "--capacidades", ",".join(ELEGIDAS))
    respuesta = puesta_en_marcha.confirmar({
        "version_contrato": 1, "capacidades": ELEGIDAS, "rechazadas": [], "licencias": [x["id"] for x in plan["licencias"]],
        "confirmacion": {"confirmado": True, "huella": plan["huella"],
                         "firma": mac.Firma().firmar("aprovision.confirmar", plan["huella"])}})
    assert not respuesta.get("error"), respuesta
    mac.instalar()
    estado = mac.pedir("autoaprovision", "estado", "--json")
    # Al final: el vigilante, que corre al registrarse, seguiría por su cuenta con la instalación.
    tareas = mac.pedir("agentes", "asegurar", "--json")
    assert tareas["estado"] == "ok", tareas
    exigir(estado["estado"] == "terminado", "chat, imagen y voz funcionan, con los modelos en un disco externo", estado)
    avisos = pasada(de_la_copia=True)
    from gestor_modelos import rutas
    if rutas.firma_local():
        # Sin certificado, «Acceso almacenamiento» confía en la carpeta del backend y no en la firma de la
        # app: una copia alterada no produce el aviso «acceso:app». Se comprueba que no se cuele otro.
        exigir(not avisos, "sin certificado, el auxiliar no delata la copia alterada", avisos)
    else:
        exigir(set(avisos) == {"acceso:app"}, f"archivo de Brida.app cambiado: «{avisos['acceso:app']['texto']}»", avisos)


def generar_voz() -> dict:
    from gestor_modelos import aprovision_prueba, autoaprovision_catalogo as catalogo
    return aprovision_prueba._generar(catalogo.candidato("tts-qwen3-4bit"), lambda: None, prompt="Hola")


def motor_borrado() -> None:
    from gestor_modelos import motores
    base = motores.carpeta("comfyui")
    shutil.move(base, base + ".fuera")
    aviso = pasada().get("motor:comfyui") or {}
    exigir("Falta ComfyUI" in str(aviso.get("texto")) and aviso.get("accion") == "arreglar:dependencia_faltante:comfyui",
           "motor borrado y sin red para bajarlo: lo dice y ofrece «Arreglar»", aviso)
    averia = next(a for a in mac.pedir("diagnosticar", "--json")["diagnosticos"] if a["codigo"] == "dependencia_faltante")
    exigir(averia["reparable"], f"  «{averia['titulo']}: {averia['causa_probable']}»", averia)
    shutil.rmtree(base, ignore_errors=True)   # lo que dejara el intento
    shutil.move(base + ".fuera", base)
    exigir(not (avisos := pasada()), "al volver el motor, el aviso se quita", avisos)


def archivo_danado() -> None:
    from gestor_modelos import aprovision_prueba, rutas
    pesos = next(glob.iglob(os.path.join(rutas.HF_HUB, "models--*CustomVoice*", "snapshots", "*", "model.safetensors")))
    blob = os.path.realpath(pesos)
    with open(blob, "rb") as archivo:
        sano = archivo.read()
    os.chmod(blob, 0o644)
    with open(blob, "r+b") as archivo:
        archivo.write(b"\0" * 8)
    try:
        dicho = generar_voz()
    except aprovision_prueba.NoSupera as error:
        dicho = str(error)
    exigir("los está comprobando" in str(dicho), f"archivo de la voz dañado: «{dicho}»", dicho)

    def reparado() -> str | None:
        """El aviso con el resultado, cuando el archivo vuelve a ser el de antes."""
        avisos = pasada()
        with open(blob, "rb") as archivo:
            entero = archivo.read() == sano
        return next((a["texto"] for c, a in avisos.items() if entero and c.startswith("archivos_comprobados:")), None)
    exigir(contado := esperar(reparado, 60), f"baja solo ese archivo, lo sustituye y avisa: «{contado}»")
    exigir(os.path.getsize(generar_voz()["ruta"]) > 0, "la voz vuelve a sonar")


def tarea_borrada() -> None:
    for etiqueta, quien, reponer in ((GESTOR, "el vigilante", pasada),
                                     (VIGILANTE, "la barra", lambda: mac.pedir("agentes", "reponer", "--json"))):
        ejecutar("launchctl", "bootout", f"gui/{os.getuid()}/{etiqueta}")
        os.unlink(os.path.join(AGENTES, etiqueta + ".plist"))
        reponer()
        exigir(os.path.isfile(os.path.join(AGENTES, etiqueta + ".plist"))
               and ejecutar("launchctl", "print", f"gui/{os.getuid()}/{etiqueta}").returncode == 0,
               f"tarea {etiqueta.rsplit('.', 1)[-1]} borrada: la repone {quien}")
    exigir(esperar(contesta), "el gestor vuelve a contestar")


def tarea_en_cuarentena() -> None:
    """Como la deja quien recupera su carpeta de un respaldo bajado de Internet: launchd la soltó y no la quiere cargar."""
    plist = os.path.join(AGENTES, GESTOR + ".plist")
    ejecutar("launchctl", "bootout", f"gui/{os.getuid()}/{GESTOR}")
    assert ejecutar("/usr/bin/xattr", "-w", "com.apple.quarantine", "0083;00000000;Safari;", plist).returncode == 0
    exigir(ejecutar("launchctl", "bootstrap", f"gui/{os.getuid()}", plist).returncode != 0, "con cuarentena, launchd no carga la tarea")
    pasada()
    exigir("com.apple.quarantine" not in ejecutar("/usr/bin/xattr", plist).stdout and esperar(contesta),
           "el vigilante le quita la cuarentena y el gestor vuelve a contestar")


def puerto_ocupado() -> None:
    ejecutar("launchctl", "bootout", f"gui/{os.getuid()}/{GESTOR}")
    exigir(esperar(lambda: not contesta()), "gestor parado para ocupar su puerto")
    with socket.socket() as ajeno:
        ajeno.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        ajeno.bind(("127.0.0.1", PUERTO))
        ajeno.listen()

        def mudado() -> bool:
            return "gestor:mcode" not in pasada() and puerto_del_gestor() != PUERTO and contesta()
        exigir(esperar(mudado, 60), f"puerto {PUERTO} ocupado: el gestor se muda al {puerto_del_gestor()} y contesta")
    exigir(not (avisos := {c for c in pasada() if c.startswith("gestor:")}), "y no hay nada que avisar", avisos)


def disco_desconectado() -> None:
    antes = set(pasada())
    exigir(all(c.startswith("archivos_comprobados:") for c in antes), "antes de quitarlo no hay nada pendiente", antes)
    assert ejecutar("/usr/bin/hdiutil", "detach", DISCO, "-force").returncode == 0
    avisos = pasada()
    dicho = " ".join(a["texto"] for a in avisos.values())
    exigir("no está conectado" in dicho, f"disco desconectado: «{dicho[:240]}»", avisos)
    exigir(not [c for c in avisos if c.startswith(("motor:", "integridad:"))], "no da por perdidos ni motores ni modelos", avisos)
    plan = mac.pedir("autoaprovision", "plan", "--json", "--capacidades", "imagen")
    exigir((plan["cabe"], plan["motivo"]) == (False, "almacenamiento"), "no ofrece descargar nada hasta que vuelva", plan)
    exigir(not os.path.lexists(DISCO), "no escribe en el sitio del disco que falta")
    assert ejecutar("/usr/bin/hdiutil", "attach", IMAGEN, "-nobrowse").returncode == 0

    def recuperado() -> bool:
        return set(pasada()) == antes
    exigir(esperar(recuperado, 60), "al conectarlo, los avisos se quitan solos")
    exigir(os.path.getsize(generar_voz()["ruta"]) > 0, "y la voz funciona sin volver a descargar nada")


poner_en_marcha()
motor_borrado()
archivo_danado()
tarea_borrada()
tarea_en_cuarentena()
puerto_ocupado()
disco_desconectado()
print("todo lo roto se ha reparado")
