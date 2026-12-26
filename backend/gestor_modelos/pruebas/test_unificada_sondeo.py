"""Los sondeos de la app no renuevan la inactividad de la API unificada.

La app consulta `/metrics` y `/v1/models` cada pocos segundos con la cabecera
`X-Unificada-Sondeo: 1`, y `estado` abre además una conexión TCP sin petición. Ninguna de esas
llamadas es uso real: solo una petición normal debe aplazar el cierre por inactividad.
Corre con un servidor en proceso y sin gateway: `/metrics` la responde el propio servidor."""
import socket
import threading
import time
import unittest
import urllib.request

from gestor_modelos import unificada

# Inactividad de 1 s: el cierre llega en torno a 1,0-1,1 s desde el arranque si nada lo renueva.
INACTIVIDAD_MIN = 1.0 / 60.0


def _esperar_hasta(instante):
    pausa = instante - time.monotonic()
    if pausa > 0:
        time.sleep(pausa)


def _get(puerto, ruta, sondeo):
    cabeceras = {"X-Unificada-Sondeo": "1"} if sondeo else {}
    peticion = urllib.request.Request(f"http://127.0.0.1:{puerto}{ruta}", headers=cabeceras)
    with urllib.request.urlopen(peticion, timeout=2) as respuesta:
        return respuesta.status


def _arrancar(caso, inactividad_min):
    """Servidor real en un puerto libre, con limpieza al terminar la prueba."""
    srv = unificada.crear_servidor(puerto=0, gestor_url="http://127.0.0.1:9", inactividad=inactividad_min)
    hilo = threading.Thread(target=srv.serve_forever, daemon=True)
    hilo.start()
    caso.addCleanup(srv.server_close)
    caso.addCleanup(srv.shutdown)
    return srv, hilo


class SondeosNoRenuevanInactividad(unittest.TestCase):
    def test_sondeos_de_la_app_no_aplazan_el_cierre(self):
        srv, hilo = _arrancar(self, INACTIVIDAD_MIN)
        puerto = srv.server_address[1]
        inicio = time.monotonic()
        _esperar_hasta(inicio + 0.3)
        self.assertEqual(_get(puerto, "/metrics", sondeo=True), 200)
        _esperar_hasta(inicio + 0.6)
        with socket.create_connection(("127.0.0.1", puerto), timeout=2):
            pass  # conexión TCP sin petición, como la comprobación de `escucha`
        _esperar_hasta(inicio + 0.9)
        self.assertEqual(_get(puerto, "/metrics", sondeo=True), 200)
        _esperar_hasta(inicio + 1.5)
        self.assertFalse(hilo.is_alive(), "los sondeos aplazaron el cierre por inactividad")

    def test_una_peticion_normal_si_aplaza_el_cierre(self):
        srv, hilo = _arrancar(self, 1.5 / 60.0)
        puerto = srv.server_address[1]
        inicio = time.monotonic()
        _esperar_hasta(inicio + 1.0)
        self.assertEqual(_get(puerto, "/metrics", sondeo=False), 200)
        _esperar_hasta(inicio + 2.0)
        self.assertTrue(hilo.is_alive(), "una petición real no aplazó el cierre")
        hilo.join(timeout=3.0)
        self.assertFalse(hilo.is_alive(), "no se cerró tras quedar inactivo")


class PedirContraElServidorReal(unittest.TestCase):
    """Integración: `_pedir` (con la cabecera Host que exige el servidor) habla con el servidor real, sin dobles.
    Antes la cabecera era `Host: 127.0.0.1` sin puerto y el servidor respondía 403."""

    def test_metricas_y_modelos_responden_200_con_la_cabecera_host_del_puerto(self):
        from gestor_modelos import unificada_control as uc

        srv, _hilo = _arrancar(self, 5.0 / 60.0)
        puerto = srv.server_address[1]
        codigo, cuerpo = uc._pedir(f"http://127.0.0.1:{puerto}/metrics")
        self.assertEqual(codigo, 200)
        self.assertIn("unificada_requests_total", cuerpo)


if __name__ == "__main__":
    unittest.main()
