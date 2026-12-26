"""Bloques de puertos de prueba: base configurable, candados compartidos sin depender de la HOME, reserva atómica
por bloque y comprobación de que los puertos están libres con un bind de prueba.

El criterio de la unidad es que tres suites con HOME y TMPDIR distintos nunca elijan el mismo bloque. Comparten
la carpeta de candados de la máquina, sin depender de su HOME, su TMPDIR ni su BRIDA_TMP. Tres procesos con
raíces de HOME y TMP distintas reservan bloques distintos en 10 rondas concurrentes.
"""

from __future__ import annotations

import fcntl
import json
import os
import random
import select
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config, puertos_prueba, rutas

LIB = str(Path(puertos_prueba.__file__).resolve().parents[1])

# Proceso hijo: espera la puerta para arrancar a la vez que sus hermanos, reserva de verdad (candado global y bind
# de prueba), anuncia su bloque y mantiene el candado mientras el padre recoge los tres resultados.
GUION = """\
import json, os, sys, time
sys.path.insert(0, sys.argv[1])
from gestor_modelos import puertos_prueba
if os.environ.get("TEST_PUERTOS_SIN_TRONCAL") == "1":
    # Todos los procesos apuntan a la misma carpeta compartida de candados, como en el arnés real.
    puertos_prueba.CARPETA_CANDADOS_COMPARTIDA = os.environ["TEST_PUERTOS_FALLBACK"]
puertos_prueba._puerto_libre = lambda puerto: True
listo, puerta, liberar = sys.argv[2], sys.argv[3], sys.argv[4]
open(listo, "w").write("1")
while not os.path.exists(puerta):
    time.sleep(0.005)
bloque, candado = puertos_prueba.reservar(espera_s=60)
try:
    print(json.dumps({"bloque": bloque, "carpeta": puertos_prueba.carpeta_candados()}))
    sys.stdout.flush()
    while not os.path.exists(liberar):
        time.sleep(0.005)
finally:
    puertos_prueba.liberar(candado)
"""


def _libre(puerto: int) -> bool:
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", puerto))
        return True
    except OSError:
        return False
    finally:
        s.close()


def _ancho_libre(ancho: int) -> int:
    """Base de `ancho` puertos consecutivos libres, al azar: no choca con los bloques de otras suites.

    La comprobación libera los puertos antes de usarlos, así que otro proceso podría tomarlos en medio; la base
    es aleatoria y ancha (20.000-60.000) y el propio `reservar` vuelve a comprobar los puertos con el candado
    tomado, de modo que el riesgo es un fallo intermitente bajo carga, nunca una colisión silenciosa.
    """
    for _ in range(400):
        candidato = random.randrange(20000, 60000 - ancho, 100)
        if all(_libre(p) for p in range(candidato, candidato + ancho)):
            return candidato
    raise RuntimeError(f"sin {ancho} puertos libres para la prueba")


class BasePuertos(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.base = _ancho_libre(puertos_prueba.TAMANO * 3)
        self.tmp = tempfile.mkdtemp(prefix="puertos-prueba-", dir=rutas.NVME_PRUEBAS)
        self.carpeta_compartida = os.path.join(self.tmp, "candados-compartidos")
        self.parche_carpeta_compartida = mock.patch.object(
            puertos_prueba, "CARPETA_CANDADOS_COMPARTIDA", self.carpeta_compartida
        )
        self.parche_carpeta_compartida.start()
        self.env = mock.patch.dict(
            os.environ,
            {
                "GESTOR_PUERTOS_PRUEBA_BASE": str(self.base),
                "GESTOR_PUERTOS_PRUEBA_BLOQUES": "2",
            },
        )
        self.env.start()
        self.addCleanup(self.parche_carpeta_compartida.stop)
        self.addCleanup(self._limpiar)

    def _limpiar(self):
        self.env.stop()
        shutil.rmtree(self.tmp, ignore_errors=True)


class TestBaseYBloques(BasePuertos):
    def setUp(self):
        # Estas pruebas validan configuración, no disponibilidad de puertos: no sondean
        # servicios del equipo ni necesitan crear sandboxes.
        self.base = 30000
        self.env = mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": str(self.base),
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "2",
        })
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_base_por_defecto_sin_variable(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("GESTOR_PUERTOS_PRUEBA_BASE", None)
            os.environ.pop("GESTOR_PUERTOS_PRUEBA_BLOQUES", None)
            self.assertEqual(puertos_prueba.base(), 8890)
            self.assertEqual(list(puertos_prueba.rango()), list(range(8890, 8900)))
            self.assertEqual(puertos_prueba.bloques(), [8890, 8900, 8910])

    def test_base_configurable_por_entorno(self):
        self.assertEqual(puertos_prueba.base(), self.base)
        self.assertEqual(list(puertos_prueba.rango()), list(range(self.base, self.base + 10)))
        self.assertEqual(puertos_prueba.bloques(), [self.base, self.base + 10])

    def test_base_desalineada_se_rechaza(self):
        # El candado es por base de bloque: una base no múltipla de TAMANO solaparía puertos sin compartirlo.
        with mock.patch.dict(os.environ, {"GESTOR_PUERTOS_PRUEBA_BASE": str(self.base + 5)}):
            with self.assertRaises(ValueError):
                puertos_prueba.bloques()

    def test_limite_inferior_alineado_y_previo(self):
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "1030",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "1",
        }):
            self.assertEqual(puertos_prueba.base(), 1030)
            self.assertEqual(list(puertos_prueba.rango()), list(range(1030, 1040)))
            self.assertEqual(puertos_prueba.bloques(), [1030])

        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "1020",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "1",
        }):
            with self.assertRaises(ValueError) as args:
                puertos_prueba.bloques()
        self.assertEqual(
            type(args.exception).__name__, "ErrorConfiguracionPuertos",
        )
        self.assertEqual(
            str(args.exception),
            "configuración de puertos: el puerto 1020 está fuera del rango legal 1024–65535",
        )

    def test_puerto_minimo_es_legal_pero_no_base_alineada(self):
        self.assertTrue(puertos_prueba._puerto_en_rango(1024))
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "1024",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "1",
        }):
            with self.assertRaises(puertos_prueba.ErrorConfiguracionPuertos) as args:
                puertos_prueba.base()
        self.assertEqual(
            str(args.exception),
            "configuración de puertos: la base 1024 debe ser múltiplo de 10 para no solapar bloques",
        )

    def test_numero_de_bloques_invalido_tiene_error_de_configuracion_claro(self):
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "1030",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "0",
        }):
            with self.assertRaises(puertos_prueba.ErrorConfiguracionPuertos) as args:
                puertos_prueba.bloques()
        self.assertEqual(str(args.exception), "el número de bloques debe ser al menos 1: 0")

    def test_numero_de_bloques_que_desborda_el_entero_da_error_de_puerto_coherente(self):
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "1030",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": str(sys.maxsize),
        }):
            with self.assertRaises(puertos_prueba.ErrorConfiguracionPuertos) as args:
                puertos_prueba.base()
        self.assertEqual(
            str(args.exception),
            f"configuración de puertos: el puerto {sys.maxsize} está fuera del rango legal 1024–65535",
        )

    def test_limite_superior_de_un_bloque_y_siguiente_alineado(self):
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "65520",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "1",
        }):
            self.assertEqual(list(puertos_prueba.rango()), list(range(65520, 65530)))
            self.assertEqual(puertos_prueba.bloques(), [65520])

        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "65530",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "1",
        }):
            with self.assertRaises(ValueError) as args:
                puertos_prueba.bloques()
        self.assertEqual(
            type(args.exception).__name__, "ErrorConfiguracionPuertos",
        )
        self.assertEqual(
            str(args.exception),
            "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535",
        )

    def test_limite_superior_con_varios_bloques(self):
        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "65510",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "2",
        }):
            self.assertEqual(puertos_prueba.bloques(), [65510, 65520])

        with mock.patch.dict(os.environ, {
            "GESTOR_PUERTOS_PRUEBA_BASE": "65520",
            "GESTOR_PUERTOS_PRUEBA_BLOQUES": "2",
        }):
            for leer in (puertos_prueba.base, puertos_prueba.rango, puertos_prueba.bloques):
                with self.subTest(lector=leer.__name__):
                    with self.assertRaises(puertos_prueba.ErrorConfiguracionPuertos) as args:
                        leer()
                    self.assertEqual(
                        str(args.exception),
                        "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535",
                    )

    def test_sondeo_acotado_al_rango_legal_incluido_1024(self):
        self.assertFalse(puertos_prueba._puerto_en_rango(1023))
        self.assertTrue(puertos_prueba._puerto_en_rango(1024))
        self.assertTrue(puertos_prueba._puerto_en_rango(65535))
        self.assertFalse(puertos_prueba._puerto_en_rango(65536))
        with mock.patch.object(puertos_prueba.socket, "socket") as crear_socket:
            sonda = crear_socket.return_value
            self.assertFalse(puertos_prueba._puerto_libre(1023))
            self.assertFalse(puertos_prueba._puerto_libre(65536))
            crear_socket.assert_not_called()

            self.assertTrue(puertos_prueba._puerto_libre(1024))
            sonda.bind.assert_called_once_with(("127.0.0.1", 1024))

        with mock.patch.object(puertos_prueba, "_puerto_libre") as sondear:
            self.assertFalse(puertos_prueba._bloque_libre(65530))
            sondear.assert_not_called()


class TestRutaGlobal(BasePuertos):
    """La carpeta de candados es única para la máquina, sin depender de la HOME ni del checkout de cada suite.

    Orden: `BRIDA_PUERTO_LOCK_DIR` si es local → `/private/tmp/brida-puertos`. Una ruta en un volumen de red se
    rechaza con un error claro; un `statfs` que no responde tampoco se usa. La ruta se inspecciona con `lstat`
    sin canonicalizar antes: cualquier componente que sea un enlace simbólico se rechaza, y una carpeta existente
    debe ser del usuario actual y tener modo exacto 0700 (no se corrige en silencio).
    """

    def test_sin_variables_usa_la_carpeta_compartida_de_la_maquina(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            os.environ.pop("BRIDA_PUERTO_LOCK_DIR", None)
            self.assertEqual(
                puertos_prueba.carpeta_candados(),
                os.path.realpath(self.carpeta_compartida),
            )

    def test_brida_tmp_no_decide_la_carpeta_de_candados(self):
        # Un `BRIDA_TMP` por suite aislaría los candados y dos checkouts elegirían el mismo bloque.
        brida = os.path.join(self.tmp, "brida-tmp")
        os.makedirs(brida, exist_ok=True)
        with mock.patch.dict(os.environ, {"BRIDA_TMP": brida}, clear=False):
            os.environ.pop("BRIDA_PUERTO_LOCK_DIR", None)
            self.assertEqual(
                puertos_prueba.carpeta_candados(),
                os.path.realpath(self.carpeta_compartida),
            )

    def test_brida_puerto_lock_dir_manda_si_es_local(self):
        forzo = os.path.join(self.tmp, "forzo")
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": forzo}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            self.assertEqual(puertos_prueba.carpeta_candados(), os.path.realpath(forzo))

    def test_un_volumen_de_red_se_rechaza_sin_crear_la_carpeta(self):
        red = os.path.join(self.tmp, "red", "DatosPrueba")
        with (
            mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": red}, clear=False),
            mock.patch.object(almacenamiento_config, "localidad", return_value=almacenamiento_config.RED),
        ):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("volumen de red", str(args.exception))
            self.assertFalse(os.path.exists(red))

    def test_statfs_indeterminado_no_se_confunde_con_red(self):
        ruta = os.path.join(self.tmp, "indeterminada")
        with (
            mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": ruta}, clear=False),
            mock.patch.object(almacenamiento_config, "localidad", return_value=almacenamiento_config.INDETERMINADA),
        ):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("statfs", str(args.exception))
            self.assertNotIn("volumen de red", str(args.exception))

    def test_carpeta_no_preparable_falla_con_mensaje_claro(self):
        archivo = os.path.join(self.tmp, "archivo-existente")
        with open(archivo, "w") as f:
            f.write("contenido")
        os.chmod(archivo, 0o600)
        antes = os.stat(archivo)
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": archivo}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("no es un directorio", str(args.exception))
        despues = os.stat(archivo)
        self.assertEqual((despues.st_ino, despues.st_mode, despues.st_size), (antes.st_ino, antes.st_mode, antes.st_size))
        with open(archivo) as f:
            self.assertEqual(f.read(), "contenido", "el archivo se tocó al rechazarlo")

    def test_carrera_de_creacion_con_directorio_abierto_se_rechaza(self):
        # Otro proceso crea la ruta con 0755 antes de publicar la nuestra: no se sustituye y se rechaza.
        candado = os.path.join(self.tmp, "carrera-directorio")
        ino = {}

        def rival(carpeta):
            os.mkdir(carpeta, 0o755)
            os.chmod(carpeta, 0o755)
            s = os.stat(carpeta)
            ino["antes"] = (s.st_dev, s.st_ino)

        llamadas = []
        with (
            mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": candado}, clear=False),
            mock.patch.object(puertos_prueba, "_antes_de_crear", side_effect=lambda c: (llamadas.append(c), rival(c))),
        ):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
        self.assertEqual(llamadas, [candado], "el gancho no se ejecutó exactamente una vez sobre la ruta")
        self.assertIn("0755", str(args.exception))
        despues = os.stat(candado)
        self.assertEqual((despues.st_dev, despues.st_ino), ino["antes"], "el directorio rival se reemplazó")
        self.assertEqual(stat.S_IMODE(despues.st_mode), 0o755, "el directorio rival se corrigió en silencio")
        self.assertEqual(os.listdir(candado), [], "se creó algo dentro del directorio ajeno")
        self.assertEqual(os.listdir(self.tmp), ["carrera-directorio"], "quedó el temporal sin publicar")

    def test_carrera_de_creacion_con_archivo_se_rechaza(self):
        # Otro proceso crea un archivo regular en la ruta en la carrera: no es un directorio y no se toca.
        candado = os.path.join(self.tmp, "carrera-archivo")
        llamadas = []

        identidad = {}

        def rival(carpeta):
            llamadas.append(carpeta)
            with open(carpeta, "w") as f:
                f.write("intruso")
            os.chmod(carpeta, 0o600)
            identidad["antes"] = os.stat(carpeta)

        with (
            mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": candado}, clear=False),
            mock.patch.object(puertos_prueba, "_antes_de_crear", side_effect=rival),
        ):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
        self.assertEqual(llamadas, [candado], "el gancho no se ejecutó exactamente una vez sobre la ruta")
        self.assertIn("no es un directorio", str(args.exception))
        self.assertFalse(os.path.isdir(candado))
        despues = os.stat(candado)
        self.assertEqual((despues.st_dev, despues.st_ino), (identidad["antes"].st_dev, identidad["antes"].st_ino),
                         "el archivo rival se sustituyó por otro objeto")
        self.assertEqual(stat.S_IMODE(despues.st_mode), 0o600)
        with open(candado) as f:
            self.assertEqual(f.read(), "intruso", "el archivo rival se modificó")

    def test_una_carpeta_de_enlace_no_se_usa(self):
        destino = os.path.join(self.tmp, "destino-real")
        enlace = os.path.join(self.tmp, "enlace")
        os.makedirs(destino)
        os.symlink(destino, enlace)
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": enlace}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("enlace simbólico", str(args.exception))
        self.assertFalse(
            os.path.exists(os.path.join(destino, "bloque-8890.lock")),
            "el enlace se usó como carpeta de candados",
        )

    def test_un_componente_intermedio_de_enlace_se_rechaza(self):
        destino = os.path.join(self.tmp, "destino-intermedio")
        enlace = os.path.join(self.tmp, "intermedio")
        os.makedirs(destino)
        os.symlink(destino, enlace)
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": os.path.join(enlace, "candados")}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("enlace simbólico", str(args.exception))
        self.assertFalse(os.path.exists(os.path.join(destino, "candados")))

    def test_la_ruta_no_existe_hasta_que_la_carpeta_ya_es_0700_con_cualquier_umask(self):
        for mascara in (0o022, 0o277, 0o777):
            with self.subTest(umask=f"{mascara:04o}"):
                padre = os.path.join(self.tmp, f"umask-{mascara:o}")
                os.makedirs(padre)
                nueva = os.path.join(padre, "nueva")
                antes = {}

                def mirar(_carpeta, padre=padre, antes=antes):
                    for nombre in os.listdir(padre):
                        antes[nombre] = stat.S_IMODE(os.lstat(os.path.join(padre, nombre)).st_mode)

                previa = os.umask(mascara)
                try:
                    with (
                        mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": nueva}, clear=False),
                        mock.patch.object(puertos_prueba, "_antes_de_crear", side_effect=mirar),
                    ):
                        self.assertEqual(puertos_prueba.carpeta_candados(), nueva)
                finally:
                    os.umask(previa)
                self.assertEqual(len(antes), 1, antes)
                ((temporal, modo),) = antes.items()
                self.assertTrue(temporal.startswith("nueva.nueva-"), temporal)
                self.assertEqual(modo, 0o700)
                self.assertEqual(stat.S_IMODE(os.stat(nueva).st_mode), 0o700)
                self.assertEqual(os.listdir(padre), ["nueva"], "quedó un temporal")

    def test_una_carpeta_existente_con_permisos_abiertos_se_rechaza(self):
        abierta = os.path.join(self.tmp, "abierta")
        os.makedirs(abierta, mode=0o700)
        os.chmod(abierta, 0o755)
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": abierta}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("0700", str(args.exception))
        self.assertEqual(
            stat.S_IMODE(os.stat(abierta).st_mode),
            0o755,
            "la carpeta se corrigió en silencio; el contrato exige rechazarla",
        )

    def test_una_carpeta_con_propietario_ajeno_se_rechaza(self):
        ajena = os.path.join(self.tmp, "propietario-ajeno")
        os.makedirs(ajena, mode=0o700)
        os.chmod(ajena, 0o700)
        with (
            mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": ajena}, clear=False),
            # La carpeta es del usuario actual; el UID inyectado simula un dueño ajeno sin privilegios.
            mock.patch.object(puertos_prueba, "_uid_actual", return_value=os.getuid() + 1),
        ):
            os.environ.pop("BRIDA_TMP", None)
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.carpeta_candados()
            self.assertIn("otro usuario", str(args.exception))
        self.assertEqual(
            stat.S_IMODE(os.stat(ajena).st_mode),
            0o700,
            "la carpeta se tocó al rechazarla",
        )
        self.assertFalse(os.path.exists(os.path.join(ajena, "bloque-8890.lock")))
        # Con el UID real la misma carpeta se acepta: solo el propietario inyectado provoca el rechazo.
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": ajena}, clear=False):
            os.environ.pop("BRIDA_TMP", None)
            self.assertEqual(puertos_prueba.carpeta_candados(), ajena)


class TestReserva(BasePuertos):
    def setUp(self):
        super().setUp()
        self.candados = os.path.join(self.tmp, "puertos")
        self.global_fija = mock.patch.object(puertos_prueba, "CARPETA_CANDADOS_COMPARTIDA", self.candados)
        self.global_fija.start()
        self.addCleanup(self.global_fija.stop)

    def test_dos_reservas_simultaneas_dan_bloques_distintos_y_liberar_libera(self):
        b1, fd1 = puertos_prueba.reservar(espera_s=0)
        try:
            b2, fd2 = puertos_prueba.reservar(espera_s=0)
            try:
                self.assertEqual({b1, b2}, {self.base, self.base + 10})
            finally:
                puertos_prueba.liberar(fd2)
        finally:
            puertos_prueba.liberar(fd1)
        # Con los dos bloques libres de nuevo, una reserva vuelve a tener uno.
        b3, fd3 = puertos_prueba.reservar(espera_s=0)
        puertos_prueba.liberar(fd3)
        self.assertIn(b3, {self.base, self.base + 10})

    def test_bloque_con_puerto_ocupado_por_un_servicio_se_salta(self):
        vivo = socket.socket()
        vivo.bind(("127.0.0.1", self.base + 3))  # un servicio real ocupa un puerto del primer bloque
        vivo.listen(1)
        try:
            b, fd = puertos_prueba.reservar(espera_s=0)
            try:
                self.assertEqual(b, self.base + 10)
            finally:
                puertos_prueba.liberar(fd)
        finally:
            vivo.close()

    def test_servicio_escuchando_en_todas_las_direcciones_ocupa_el_puerto(self):
        vivo = socket.socket()
        vivo.bind(("0.0.0.0", 0))
        vivo.listen(1)
        puerto = vivo.getsockname()[1]
        try:
            self.assertFalse(puertos_prueba._puerto_libre(puerto))
        finally:
            vivo.close()

    def test_puerto_en_time_wait_se_puede_reutilizar(self):
        servidor = socket.socket()
        servidor.bind(("127.0.0.1", 0))
        servidor.listen(1)
        puerto = servidor.getsockname()[1]
        cliente = socket.socket()
        cliente.connect(("127.0.0.1", puerto))
        conexion, _ = servidor.accept()
        conexion.close()  # el servidor inicia el cierre: su puerto queda en TIME_WAIT
        time.sleep(0.05)
        cliente.close()
        servidor.close()
        self.assertTrue(puertos_prueba._puerto_libre(puerto))

    def test_carpeta_no_preparable_falla_antes_de_reservar(self):
        # El único modo de fallo real: la carpeta no se puede preparar. No se requiere
        # volumen externo (la carpeta puede ser temporal local).
        archivo = os.path.join(self.tmp, "archivo-existente")
        open(archivo, "w").close()
        with mock.patch.dict(os.environ, {"BRIDA_PUERTO_LOCK_DIR": archivo}, clear=False):
            os.environ.pop("BRIDA_TMP", None)  # `BRIDA_PUERTO_LOCK_DIR` manda: el runner de la suite fija `BRIDA_TMP`
            with self.assertRaises(RuntimeError) as args:
                puertos_prueba.reservar(espera_s=0)
            self.assertIn("no es un directorio", str(args.exception))
        self.assertTrue(os.path.exists(archivo))


class TestPurgadorSinElPaquete(BasePuertos):
    def test_carpeta_purgable_funciona_con_el_modulo_suelto_y_no_crea_candados(self):
        # Así lo carga `scripts/pruebas/limpieza_test.sh`: solo `puertos_prueba.py` junto a un `__init__` vacío.
        paquete = os.path.join(self.tmp, "suelto", "gestor_modelos")
        os.makedirs(paquete)
        shutil.copyfile(puertos_prueba.__file__, os.path.join(paquete, "puertos_prueba.py"))
        open(os.path.join(paquete, "__init__.py"), "w").close()
        candidata = os.path.join(self.tmp, "candidata")
        os.makedirs(candidata)
        candados = os.path.join(self.tmp, "candados-sin-crear")
        codigo = (
            "import sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "from gestor_modelos import puertos_prueba\n"
            "print(puertos_prueba.carpeta_purgable(sys.argv[2]), puertos_prueba.carpeta_purgable(sys.argv[3]))\n"
        )
        r = subprocess.run(
            [sys.executable, "-I", "-B", "-c", codigo, os.path.dirname(paquete), candidata, self.tmp],
            capture_output=True, text=True, timeout=60,
            env={"PATH": "/usr/bin:/bin", "BRIDA_PUERTO_LOCK_DIR": candados},
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        # Una carpeta ajena a los candados se puede purgar; un ancestro de la carpeta de candados, no.
        self.assertEqual(r.stdout.split(), ["True", "False"])
        self.assertFalse(os.path.exists(candados), "consultar la purga creó la carpeta de candados")


class TestPurga(BasePuertos):
    """El purgador de temporales no puede borrar la carpeta de candados ni un candado con titular vivo.

    Borrar la carpeta mientras un proceso la tiene reservada permite que otro la recree y obtenga el mismo
    bloque: dos titulares. `carpeta_purgable` es la guarda que consulta scripts/limpiar-brida-tmp.sh.
    """

    def setUp(self):
        super().setUp()
        self.candados = os.path.join(self.tmp, "puertos")
        self.global_fija = mock.patch.object(puertos_prueba, "CARPETA_CANDADOS_COMPARTIDA", self.candados)
        self.global_fija.start()
        self.addCleanup(self.global_fija.stop)
        # La carpeta compartida se sustituye por una del sandbox; `BRIDA_PUERTO_LOCK_DIR` manda sobre ella, así que
        # se retira aquí (el runner de la suite fija `BRIDA_TMP`, que ya no decide los candados).
        sin_variables = mock.patch.dict(os.environ, {}, clear=False)
        sin_variables.start()
        self.addCleanup(sin_variables.stop)
        os.environ.pop("BRIDA_TMP", None)
        os.environ.pop("BRIDA_PUERTO_LOCK_DIR", None)

    def test_carpeta_global_con_titular_vivo_no_se_puede_purgar(self):
        os.makedirs(self.candados, mode=0o700, exist_ok=True)
        bloque, candado = puertos_prueba.reservar(espera_s=0)
        try:
            self.assertFalse(
                puertos_prueba.carpeta_purgable(self.candados),
                "el purgador borraría la carpeta con el bloque reservado",
            )
            self.assertTrue(puertos_prueba.candado_ocupado(os.path.join(self.candados, f"bloque-{bloque}.lock")))
        finally:
            puertos_prueba.liberar(candado)
        # La carpeta global no se purga nunca, ni siquiera sin titulares; el archivo queda libre.
        self.assertFalse(puertos_prueba.carpeta_purgable(self.candados))
        self.assertFalse(puertos_prueba.candado_ocupado(os.path.join(self.candados, f"bloque-{bloque}.lock")))

    def test_carpeta_global_sin_titulares_tampoco_se_purga(self):
        os.makedirs(self.candados, mode=0o700, exist_ok=True)
        self.assertFalse(puertos_prueba.carpeta_purgable(self.candados))

    def test_un_candado_vivo_fuera_de_la_global_impide_borrar_su_carpeta(self):
        carpeta = os.path.join(self.tmp, "otra-carpeta")
        os.makedirs(carpeta)
        ruta = os.path.join(carpeta, "trabajo.lock")
        descriptor = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o644)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            self.assertFalse(puertos_prueba.carpeta_purgable(carpeta))
        finally:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
            os.close(descriptor)
        self.assertTrue(puertos_prueba.carpeta_purgable(carpeta))

    def test_un_ancestro_de_la_carpeta_global_no_se_purga(self):
        self.assertFalse(puertos_prueba.carpeta_purgable(self.tmp))
        self.assertFalse(puertos_prueba.carpeta_purgable(os.sep))

    def test_un_candado_vivo_anidado_impide_borrar_la_carpeta(self):
        carpeta = os.path.join(self.tmp, "anidada")
        dentro = os.path.join(carpeta, "a", "b")
        os.makedirs(dentro)
        ruta = os.path.join(dentro, "motor.lock")
        descriptor = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o644)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            self.assertFalse(puertos_prueba.carpeta_purgable(carpeta))
        finally:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
            os.close(descriptor)
        self.assertTrue(puertos_prueba.carpeta_purgable(carpeta))


class TestTresProcesosConRaicesDistintas(unittest.TestCase):
    """Criterio de aceptación: tres procesos con HOME/TMP distintos comparten la raíz de candados vigente."""

    REPETICIONES = 10
    PROCESOS = 3

    def setUp(self):
        self.candados = puertos_prueba.carpeta_candados()

    def test_tres_a_la_vez_con_raices_distintas_dan_bloques_distintos_en_10_rondas(
        self,
    ):
        # Este caso prueba la exclusión por flock, no la disponibilidad de puertos (cubierta por TestReserva).
        # Los hijos fuerzan el sondeo como libre para que otra suite concurrente no invalide el rango a mitad.
        base = random.randrange(20000, 59000, 100)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        try:
            for ronda in range(1, self.REPETICIONES + 1):
                with self.subTest(ronda=ronda):
                    raiz = tempfile.mkdtemp(prefix=f"puertos-concurrentes-{ronda}-", dir=rutas.NVME_PRUEBAS)
                    try:
                        self._una_ronda(base, raiz, ronda)
                    finally:
                        shutil.rmtree(raiz, ignore_errors=True)
        finally:
            # Esta prueba usa la carpeta global real (es lo que demuestra), así que retira sus tres
            # candados al terminar; solo borra los que puede bloquear, nunca los de una suite viva.
            self._borrar_candados(base)
        for indice in range(self.PROCESOS):
            self.assertFalse(
                os.path.exists(
                    os.path.join(
                        self.candados,
                        f"bloque-{base + puertos_prueba.TAMANO * indice}.lock",
                    )
                ),
                "la prueba dejó un candado suyo en la carpeta global",
            )

    def test_sin_brida_tmp_tres_procesos_comparten_la_carpeta_de_la_maquina(self):
        # La promoción ejecuta con un HOME aislado y sin BRIDA_TMP. Simular tres runners reales demuestra
        # que la carpeta compartida no se separa por HOME, por TMPDIR ni por el checkout de cada suite.
        base = random.randrange(20000, 59000, 100)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="puertos-sin-brida-tmp-", dir=rutas.NVME_PRUEBAS)
        try:
            self._una_ronda(base, raiz, 1)
        finally:
            # Los hijos ya soltaron sus candados antes de retornar _una_ronda.
            shutil.rmtree(raiz, ignore_errors=True)

    def _borrar_candados(self, base: int) -> None:
        for indice in range(self.PROCESOS):
            ruta = os.path.join(
                self.candados,
                f"bloque-{base + puertos_prueba.TAMANO * indice}.lock",
            )
            try:
                descriptor = os.open(ruta, os.O_RDWR)
            except OSError:
                continue
            try:
                try:
                    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except OSError:
                    continue  # un titular vivo: no se toca
                os.unlink(ruta)
            finally:
                os.close(descriptor)

    def _una_ronda(self, base: int, raiz: str, ronda: int) -> None:
        procesos = []
        liberar = os.path.join(raiz, f"liberar-{ronda}")
        # Los hijos no reciben BRIDA_TMP ni BRIDA_PUERTO_LOCK_DIR: los tres deben llegar a la MISMA carpeta,
        # sin depender de su HOME, su TMPDIR ni su raíz temporal. Para no dejar candados en la carpeta real de
        # la máquina, el guion apunta a una carpeta del sandbox; lo que se prueba es que coincidan.
        fallback = os.path.join(raiz, "compartida")
        carpeta_esperada = os.path.realpath(fallback)
        for indice in range(self.PROCESOS):
            caja = os.path.join(raiz, f"suite-{indice}")
            marcas = os.path.join(caja, "marcas")
            os.makedirs(marcas)
            for sub in ("home", "tmp", "brida-tmp"):
                os.makedirs(os.path.join(caja, sub))
            listo = os.path.join(marcas, "listo")
            puerta = os.path.join(marcas, "puerta")
            entorno = {
                "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                "LANG": os.environ.get("LANG", "es_ES.UTF-8"),
                "PYTHONDONTWRITEBYTECODE": "1",
                "HOME": os.path.join(caja, "home"),
                "TMPDIR": os.path.join(caja, "tmp"),
                "GESTOR_PUERTOS_PRUEBA_BASE": str(base),
                "GESTOR_PUERTOS_PRUEBA_BLOQUES": str(self.PROCESOS),
            }
            entorno["TEST_PUERTOS_SIN_TRONCAL"] = "1"
            entorno["TEST_PUERTOS_FALLBACK"] = fallback
            proceso = subprocess.Popen(
                [sys.executable, "-c", GUION, LIB, listo, puerta, liberar],
                env=entorno,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            procesos.append({"proceso": proceso, "listo": listo, "puerta": puerta, "caja": caja})
        limite = time.monotonic() + 60
        try:
            for datos in procesos:
                while not os.path.exists(datos["listo"]):
                    if datos["proceso"].poll() is not None:
                        _, error = datos["proceso"].communicate()
                        self.fail(f"ronda {ronda}: un proceso murió antes de arrancar: {error}")
                    self.assertLess(
                        time.monotonic(),
                        limite,
                        f"ronda {ronda}: los procesos no arrancaron a tiempo",
                    )
                    time.sleep(0.005)
            for datos in procesos:  # la puerta los suelta a la vez: reserva simultánea de verdad
                with open(datos["puerta"], "w"):
                    pass
            bloques, carpetas = [], set()
            for datos in procesos:
                salida = datos["proceso"].stdout
                disponibles, _, _ = select.select([salida], [], [], max(0, limite - time.monotonic()))
                self.assertTrue(disponibles, f"ronda {ronda}: no llegó la reserva de {datos['caja']}")
                linea = salida.readline()
                if not linea:
                    # El hijo terminó sin reservar: su stderr es la única causa visible, así que se incluye.
                    _, error = datos["proceso"].communicate(timeout=30)
                    self.fail(f"ronda {ronda}: salida vacía de {datos['caja']}; stderr del proceso: {error}")
                resultado = json.loads(linea)
                bloques.append(resultado["bloque"])
                carpetas.add(resultado["carpeta"])
            with open(liberar, "w", encoding="utf-8"):
                pass
            for datos in procesos:
                _, error = datos["proceso"].communicate(timeout=60)
                self.assertEqual(
                    datos["proceso"].returncode, 0, f"ronda {ronda}: reserva fallida en {datos['caja']}: {error}"
                )
        finally:
            for datos in procesos:
                if datos["proceso"].poll() is None:
                    datos["proceso"].kill()
                datos["proceso"].communicate()
        esperados = {base + puertos_prueba.TAMANO * k for k in range(self.PROCESOS)}
        self.assertEqual(
            len(set(bloques)),
            self.PROCESOS,
            f"ronda {ronda}: dos procesos compartieron bloque: {bloques}",
        )
        self.assertEqual(
            set(bloques),
            esperados,
            f"ronda {ronda}: bloques fuera del grupo: {bloques}",
        )
        self.assertEqual(
            carpetas,
            {carpeta_esperada},
            f"ronda {ronda}: los procesos no usaron la carpeta global fija",
        )


if __name__ == "__main__":
    unittest.main()
