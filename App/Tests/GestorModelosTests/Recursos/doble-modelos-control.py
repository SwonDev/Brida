#!/usr/bin/python3
"""Doble de pruebas de modelos-control. Nunca invoca al ejecutable real.

Imprime un sobre del contrato común con diagnóstico acotado de argv, entorno
y stdin. El comportamiento se configura con <ruta-del-script>.config.json:
  modo: ok | timeout | ignorar_sigterm | progreso | salida_excesiva | salida_combinada
        | json_invalido | version_incorrecta | sin_error
  marcador: prefijo de ficheros de señal (opcional)
"""

import json
import os
import signal
import sys
import time

CONFIG = __file__ + ".config.json"
try:
    with open(CONFIG) as archivo:
        cfg = json.load(archivo)
except Exception:
    cfg = {}

modo = cfg.get("modo", "ok")
marcador = cfg.get("marcador")


def senal(nombre, valor):
    if marcador:
        with open(marcador + "." + nombre, "w") as archivo:
            archivo.write(str(valor))


def al_terminar(_senal, _marco):
    senal("terminado", "si")
    sys.exit(0)


if modo == "ignorar_sigterm":
    # El hijo IGNORA SIGTERM: solo SIGKILL puede detenerlo.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
else:
    signal.signal(signal.SIGTERM, al_terminar)
senal("iniciado", os.getpid())

if modo in ("timeout", "ignorar_sigterm"):
    # Espera la señal del runner. Si el techo expira sin ella, el doble NO responde
    # con éxito: sale con código 3 y sin sobre, para que una señal tardía nunca
    # pueda convertirse en un «ok» falso.
    time.sleep(float(cfg.get("retardo", 30)))
    sys.stderr.write("doble: techo de espera agotado sin señal del runner\n")
    sys.exit(3)

entrada = b""
if "--json-stdin" in sys.argv or sys.argv[1:3] == ["plan", "ejecutar"]:
    # Se consume stdin para vaciar la tubería, pero NUNCA se refleja su contenido:
    # el JSON puede contener el token de `motores` y no debe aparecer en
    # stdout/stderr.
    entrada = sys.stdin.buffer.read()

if modo == "salida_excesiva":
    sys.stdout.write("x" * int(cfg.get("bytes", 100_000)))
    sys.exit(0)

if modo == "salida_combinada":
    # Cada flujo queda BAJO el límite; solo el agregado lo supera. El hijo sigue
    # vivo hasta que el vigilante del runner lo termina: prueba el caso agregado
    # puro, no el guard individual de un solo archivo.
    mitad = int(cfg.get("bytes", 100_000)) // 2
    sys.stdout.write("o" * mitad)
    sys.stderr.write("e" * mitad)
    sys.stdout.flush()
    sys.stderr.flush()
    senal("salida_completa", "si")
    time.sleep(float(cfg.get("retardo", 60)))

if modo == "progreso":
    sys.stderr.write('BRIDA_PROGRESS:{"fase":"descargando","bytes":128,"total":512}\n')
    sys.stderr.flush()

if modo == "json_invalido":
    print("esto no es JSON")
    sys.exit(0)

sobre = {
    "version_contrato": 1,
    "estado": cfg.get("estado", "ok"),
    "error": None,
    "job_id": cfg.get("job_id"),
    "diagnostico": {
        "argv": sys.argv[1:],
        "argv0": sys.argv[0],
        "entorno": {
            k: v
            for k, v in os.environ.items()
            if k in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "PATH", "BRIDA_IDIOMA_ORDEN")
            or k.startswith("SECRETO")
        },
        # Solo el tamaño: jamás el contenido (podría ser un secreto).
        "stdin_bytes": len(entrada),
    },
}
if modo == "version_incorrecta":
    sobre["version_contrato"] = 2
if modo == "sin_error":
    del sobre["error"]
if cfg.get("con_error"):
    sobre["error"] = {"codigo": "orden", "mensaje": "error fijo de prueba"}
print(json.dumps(sobre, ensure_ascii=False))
