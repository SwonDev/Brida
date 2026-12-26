"""El gestor sobrevive a un TERM ajeno y solo se queda parado si se le pide.

El LaunchAgent de cada instancia usa KeepAlive {SuccessfulExit: false}: launchd solo
relanza una salida NO limpia. El el gestor recibió un TERM de un `pkill` ancho, salió con
0 y launchd lo dejó apagado 21 minutos. Estas pruebas fijan el contrato:

  · una señal de parada sin `--parar` sale con 128+señal (143 para TERM), que launchd
    relanza;
  · `--parar` deja su marca ANTES del TERM; el gestor la ve y sale con 0 (no se relanza);
  · el registro dice por qué señal se apagó y si la parada se pidió.

Se extraen con AST de `mcode-servidor` y se ejecutan con dobles: sin arrancar el
servidor, sin red y sin tocar el estado real.
"""
from __future__ import annotations

import ast
import os
import signal
import sys
import tempfile
import threading
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

# En una superposición el servidor vive junto al paquete; si no, en el `bin` del paquete bajo prueba
# (`entorno.binarios`: backend/bin en el repositorio, el `bin` hermano de la lib instalada). Nunca el
# ~/.local/bin del usuario.
_SERVER = LIB / "mcode-servidor"
if not _SERVER.exists():
    _SERVER = Path(entorno.binarios(str(LIB))) / "mcode-servidor"

NVME_PRUEBAS = rutas.NVME_PRUEBAS


def _extraer(nombre: str) -> ast.FunctionDef:
    return entorno.nodo_servidor(nombre)


class _GestorDoble:
    def __init__(self) -> None:
        self.parado = False

    def parar_todo(self) -> None:
        self.parado = True


class _ServidorDoble:
    def __init__(self) -> None:
        self.cerrado = False

    def server_close(self) -> None:
        self.cerrado = True


class _SenalesDobles:
    SIGTERM = signal.SIGTERM
    SIGINT = signal.SIGINT

    def signal(self, senal: int, manejador) -> None:
        return None

    @staticmethod
    def Signals(senal: int):
        return signal.Signals(senal)


class _Salida(Exception):
    """Lo que lanza el doble de `os._exit`: el real cerraría el propio proceso de pruebas."""

    def __init__(self, code: int) -> None:
        super().__init__(code)
        self.code = code


class _OsSinSalida:
    """`os` real salvo `_exit`."""

    def __getattr__(self, nombre: str):
        return getattr(os, nombre)

    @staticmethod
    def _exit(codigo: int) -> None:
        raise _Salida(codigo)


class _OsEspia:
    """`os` mínimo: registra el kill y si la marca de parada ya existía al enviarlo."""

    def __init__(self, marca: str) -> None:
        self.marca = marca
        self.llamadas: list[tuple[int, int, bool]] = []

    def kill(self, pid: int, senal: int) -> None:
        self.llamadas.append((pid, senal, os.path.exists(self.marca)))


@unittest.skipUnless(_SERVER.is_file(), "requiere mcode-servidor en el árbol del borrador o del paquete")
class TestContratoDeParada(unittest.TestCase):
    def setUp(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)
        self.socket = os.path.join(self.tmp.name, "gestor.sock")
        self.pidfile = os.path.join(self.tmp.name, "gestor.pid")
        self.inicio = self.pidfile + ".inicio"
        self.marca = self.pidfile + ".parada"
        self.registro: list[str] = []
        self.gestor = _GestorDoble()
        self.servidor = _ServidorDoble()

    def tearDown(self):
        self.tmp.cleanup()

    def _apagar(self):
        ns = {
            "os": _OsSinSalida(),
            "signal": _SenalesDobles(),
            "threading": threading,
            "sys": sys,
            "log": self.registro.append,
            "gestor": self.gestor,
            "srv": self.servidor,
            "SOCKET": self.socket,
            "_contexto": type("_Contexto", (), {"SOCKET": self.socket}),
            "PIDFILE": self.pidfile,
            "INICIOFILE": self.inicio,
            "PARADA": self.marca,
        }
        for nombre in ("codigo_de_parada", "_parar_con_plazo", "instalar_senales_parada"):
            exec(compile(ast.Module([_extraer(nombre)], []), "mcode-servidor", "exec"), ns)
        return ns["instalar_senales_parada"](self.servidor)

    def _tocar(self, ruta: str) -> None:
        with open(ruta, "w", encoding="utf-8"):
            pass

    def test_term_ajeno_sale_143_para_que_launchd_relance(self):
        self._tocar(self.socket)
        self._tocar(self.pidfile)
        self._tocar(self.inicio)
        apagar = self._apagar()

        with self.assertRaises(_Salida) as salida:
            apagar(signal.SIGTERM, None)

        self.assertEqual(salida.exception.code, 143)
        self.assertNotEqual(salida.exception.code, 0, "una salida limpia no se relanza")
        self.assertTrue(self.gestor.parado, "parar_todo no se ejecutó")
        self.assertTrue(self.servidor.cerrado, "el listener HTTP no se cerró")
        self.assertEqual(self.registro, ["apagando por SIGTERM"])
        for ruta in (self.socket, self.pidfile, self.inicio):
            self.assertFalse(os.path.exists(ruta), f"{ruta} quedó sin borrar")

    def test_parada_pedida_sale_0_y_no_se_relanza(self):
        self._tocar(self.socket)
        self._tocar(self.pidfile)
        self._tocar(self.inicio)
        self._tocar(self.marca)
        apagar = self._apagar()

        with self.assertRaises(_Salida) as salida:
            apagar(signal.SIGTERM, None)

        self.assertEqual(salida.exception.code, 0)
        self.assertTrue(self.gestor.parado)
        self.assertEqual(self.registro, ["apagando por SIGTERM (parada pedida)"])
        self.assertTrue(self.servidor.cerrado, "el listener HTTP no se cerró")
        self.assertFalse(os.path.exists(self.inicio), "la marca de inicio quedó sin borrar")
        self.assertFalse(os.path.exists(self.marca), "la marca de parada quedó sin borrar")

    def test_pedir_parada_deja_la_marca_antes_del_term(self):
        with open(self.pidfile, "w", encoding="utf-8") as fh:
            fh.write("4242")
        espia = _OsEspia(self.marca)
        ns = {"os": espia, "signal": signal}
        exec(compile(ast.Module([_extraer("pedir_parada")], []), "mcode-servidor", "exec"), ns)

        self.assertTrue(ns["pedir_parada"](self.pidfile, self.marca))

        self.assertEqual(espia.llamadas, [(4242, signal.SIGTERM, True)],
                         "el TERM debe salir con la marca ya escrita")
        self.assertTrue(os.path.exists(self.marca))

    def test_pedir_parada_sin_gestor_no_deja_marca(self):
        ns = {"os": os, "signal": signal}
        exec(compile(ast.Module([_extraer("pedir_parada")], []), "mcode-servidor", "exec"), ns)

        self.assertFalse(ns["pedir_parada"](self.pidfile, self.marca))
        self.assertFalse(os.path.exists(self.marca), "una parada fallida no dejó la marca limpia")


if __name__ == "__main__":
    unittest.main()
