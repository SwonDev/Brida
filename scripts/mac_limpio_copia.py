"""Lo que las comprobaciones de Mac limpio cambian en su copia de la app para no tocar el Mac de quien prueba.

`mac-limpio.sh` deja esa copia sin firmar y con permiso de escritura; lo demás es lo que corre en el Mac de cualquiera.
"""
import contextlib
import os
import random
import re
import socket
import struct
import subprocess


def puertos_propios(backend: str) -> int:
    """Los gestores pasan de los puertos fijos, que en este Mac pueden ser de otra persona, a un bloque libre; y la carpeta
    de la cuenta es la de la persona nueva. Devuelve el puerto del primero."""
    fijos = range(8790, 8802)
    # En desorden: dos comprobaciones a la vez no eligen el mismo bloque.
    for base in random.sample(range(18790, 28790, 100), 100):
        with contextlib.ExitStack() as abiertos:
            try:
                for n in range(len(fijos)):
                    abiertos.enter_context(socket.socket()).bind(("127.0.0.1", base + n))
            except OSError:
                continue
        break
    else:
        raise SystemExit("no hay un bloque de puertos libres para los gestores")
    for carpeta in ("bin", "gestor_modelos"):
        for nombre in os.listdir(os.path.join(backend, carpeta)):
            ruta = os.path.join(backend, carpeta, nombre)
            if not os.path.isfile(ruta) or os.path.islink(ruta) or (carpeta != "bin" and not nombre.endswith(".py")):
                continue
            with open(ruta, "rb") as f:
                antes = f.read()
            despues = re.sub(rb"\b(879\d|880[01])\b", lambda m: str(base + int(m[1]) - fijos.start).encode(), antes)
            if nombre == "puertos_gestores.py":   # y donde se mudan, a la segunda mitad del mismo bloque
                despues = despues.replace(b"BLOQUE = range(8930, 8950)", f"BLOQUE = range({base + 50}, {base + 70})".encode())
            despues = despues.replace(b"pwd.getpwuid(os.getuid()).pw_dir", b'os.environ["HOME"]')
            if despues != antes:
                with open(ruta, "wb") as f:
                    f.write(despues)
    # El programa compilado lleva los mismos puertos en una tabla de pares: el que ve el harness y el de su motor.
    ruta = os.path.join(backend, "..", "..", "Helpers", "brida")
    with open(ruta, "rb") as f:
        programa = f.read()
    for n in range(0, len(fijos), 2):
        par = struct.pack("<HH", fijos[n], fijos[n + 1])
        if par not in programa:
            raise SystemExit(f"el programa compilado ya no guarda juntos los puertos {fijos[n]} y {fijos[n + 1]}")
        programa = programa.replace(par, struct.pack("<HH", base + n, base + n + 1))
    with open(ruta, "wb") as f:
        f.write(programa)
    subprocess.run(["codesign", "--force", "--sign", "-", ruta], check=True, capture_output=True)
    return base


def memoria_de_un_mac_en_reposo(programas: str) -> None:
    """Pone en `programas`, la primera carpeta que mira Brida, un `vm_stat` con 90 GB libres: los modelos que tenga encendidos
    quien prueba no son de esta persona. Lo que Brida exige a cada modelo no cambia."""
    ruta = os.path.join(programas, "vm_stat")
    os.makedirs(programas, exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as archivo:
        archivo.write("""#!/bin/sh
echo 'Mach Virtual Memory Statistics: (page size of 16384 bytes)'
echo 'Pages free:                              5898240.'
echo 'Pages inactive:                                0.'
echo 'Pages speculative:                             0.'
echo 'Pages purgeable:                               0.'
echo 'Pages wired down:                         262144.'
""")
    os.chmod(ruta, 0o755)


def sin_auxiliar(backend: str) -> None:
    """Deja las tareas sin «Acceso almacenamiento»: trabaja siempre en la carpeta de la cuenta, que aquí es la de quien
    prueba, y solo abre una Brida con su firma intacta. Lo comprueba `test_acceso_discos`."""
    with open(os.path.join(backend, "gestor_modelos", "rutas.py"), "a", encoding="utf-8") as archivo:
        archivo.write('''

def acceso_admite_esta_brida(ejecutable):
    return False


ACCESO = ""
''')
