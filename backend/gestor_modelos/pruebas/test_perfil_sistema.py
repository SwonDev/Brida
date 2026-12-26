"""Perfil medido y admisión de artefactos.

Se comprueba con perfiles simulados de 8, 16, 64 y 128 GB, sin Metal y con el disco lleno, que la
decisión es la que dictan las reglas ya existentes: 16 GiB libres tras cargar (`modalidades`) y
1,1× el tamaño más 20 GiB de disco (`espacio`). Ninguna prueba toca la máquina real ni la red: las
medidas se inyectan y el disco se prueba en una carpeta temporal del aislamiento. La excepción es el
recorrido predeterminado sin red, que lee (sin escribir fuera de su carpeta) la memoria y la GPU.
"""

import os
import socket
import tempfile
import threading
import time
import unittest
from unittest import mock

from gestor_modelos import almacenamiento_config, espacio, fallback_hardware, hardware
from gestor_modelos import perfil_sistema as ps

GIB = 1024**3
MEDIR_REAL = ps._medir_disco


def perfil_simulado(ram_gib, disponible_gib, libre_gib, *, metal=True, estado="presente",
                    raiz="/Volumes/Disco/hf"):
    return {
        "version": ps.VERSION_PERFIL,
        "hardware": {"ram_gib": ram_gib},
        "memoria": {"total_gib": ram_gib, "disponible_gib": disponible_gib,
                    "swap_usado_gib": 0.5, "swap_total_gib": 8.0},
        "metal": {"operativo": metal, "familia": "metal4" if metal else None},
        "raices": {"hf_hub": {"raiz": raiz, "estado": estado,
                              "libre_gib": libre_gib, "total_gib": 2000.0}},
    }


ARTEFACTO = {"id": "modelo", "bytes": 4 * GIB, "pesos_gib": 4.0, "requiere_metal": False}


def carpeta(prueba):
    """Carpeta temporal resuelta que se borra al acabar la prueba."""
    temporal = tempfile.TemporaryDirectory()
    prueba.addCleanup(temporal.cleanup)
    return os.path.realpath(temporal.name)


def hilos_de_medida():
    return [t for t in threading.enumerate() if t.name == "brida-medida-disco" and t.is_alive()]


def descriptores():
    return len(os.listdir("/dev/fd"))


class AdmisionPorMemoriaTests(unittest.TestCase):
    def test_perfiles_de_8_16_64_y_128_gib(self):
        casos = [
            (8, 6.0, "no_cabe"),
            (16, 12.0, "no_cabe"),
            (64, 50.0, "cabe"),
            (128, 100.0, "cabe"),
        ]
        for ram, disponible, esperado in casos:
            with self.subTest(ram=ram):
                decision = ps.admitir(ARTEFACTO, perfil_simulado(ram, disponible, 500.0))
                self.assertEqual(decision["estado"], esperado, decision["motivo"])

    def test_sin_medida_de_memoria_no_admite(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, None, 500.0))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("memoria", decision["motivo"])

    def test_sin_pesos_declarados_no_admite(self):
        artefacto = {**ARTEFACTO, "pesos_gib": None}
        decision = ps.admitir(artefacto, perfil_simulado(64, 50.0, 500.0))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("pesos_gib", decision["motivo"])

    def test_avisa_cuando_la_memoria_va_justa(self):
        # quedan 23 GiB: pasan los 16 de modalidades, pero no los 24 del aviso.
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 27.0, 500.0))
        self.assertEqual(decision["estado"], "aviso")
        self.assertIn("23", decision["motivo"])


class AdmisionPorDiscoTests(unittest.TestCase):
    def test_disco_lleno_no_admite(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 10.0))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("GB", decision["motivo"])

    def test_disco_justo_avisa(self):
        necesario = espacio.requerido_bytes(ARTEFACTO["bytes"]) / GIB
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, necesario + 5))
        self.assertEqual(decision["estado"], "aviso")
        self.assertIn("disco", decision["motivo"])

    def test_raiz_ausente_no_admite(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0, estado="ausente"))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("volumen", decision["motivo"])

    def test_raiz_por_crear_si_admite(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0, estado="por-crear"))
        self.assertEqual(decision["estado"], "cabe", decision["motivo"])

    def test_raiz_inaccesible_no_admite(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0, estado="inaccesible"))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("plazo", decision["motivo"])

    def test_raiz_explicita_que_no_esta_en_el_perfil_se_mide(self):
        with mock.patch.object(ps, "disco", return_value={"raiz": "/otra", "estado": "presente",
                                                          "libre_gib": 500.0, "total_gib": 900.0}) as medir:
            decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0), raiz="/otra")
        medir.assert_called_once()
        self.assertEqual(decision["estado"], "cabe")


class AdmisionPorMetalTests(unittest.TestCase):
    def test_sin_metal_una_modalidad_que_lo_exige_no_entra(self):
        artefacto = {**ARTEFACTO, "requiere_metal": True}
        decision = ps.admitir(artefacto, perfil_simulado(64, 50.0, 500.0, metal=False))
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("Metal", decision["motivo"])

    def test_metal_desconocido_falla_cerrado(self):
        artefacto = {**ARTEFACTO, "requiere_metal": True}
        perfil = perfil_simulado(64, 50.0, 500.0)
        perfil["metal"] = None
        perfil["hardware"] = {}
        decision = ps.admitir(artefacto, perfil)
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("Metal", decision["motivo"])

    def test_sin_metal_una_modalidad_de_cpu_entra(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0, metal=False))
        self.assertEqual(decision["estado"], "cabe", decision["motivo"])


class MedidaTests(unittest.TestCase):
    def test_disco_real_con_sonda(self):
        with tempfile.TemporaryDirectory() as raiz:
            datos = ps.disco(raiz)
            self.assertEqual(datos["estado"], "presente")
            self.assertGreater(datos["libre_gib"], 0)
            self.assertIsNotNone(datos["sonda_ms"])
            self.assertEqual([n for n in os.listdir(raiz) if n.startswith(".perfil-sonda-")], [])

    def test_la_sonda_no_escribe_a_traves_de_un_enlace_plantado(self):
        raiz = carpeta(self)
        victima = os.path.join(carpeta(self), "victima")
        with open(victima, "wb") as f:
            f.write(b"intacta")
        os.symlink(victima, os.path.join(raiz, f".perfil-sonda-{os.getpid()}"))
        self.assertIsNotNone(ps.disco(raiz)["sonda_ms"])
        with open(victima, "rb") as f:
            self.assertEqual(f.read(), b"intacta")

    def test_disco_por_crear_mide_el_ancestro(self):
        with tempfile.TemporaryDirectory() as raiz:
            datos = ps.disco(os.path.join(raiz, "hub", "models"))
            self.assertEqual(datos["estado"], "por-crear")
            self.assertEqual(datos["medida_en"], os.path.realpath(raiz))
            self.assertGreater(datos["libre_gib"], 0)

    def test_disco_sin_raiz(self):
        self.assertEqual(ps.disco(None)["estado"], "ausente")

    def test_volumen_ausente_no_se_mide_con_otro_disco(self):
        # El marcador de «sin volumen» y un volumen inexistente son ausencia, no «por crear».
        for ruta in ("/Volumes/__nvme_no_montado__/AI",
                     "/Volumes/NoExisteBrida/otra/carpeta"):
            with self.subTest(ruta=ruta):
                datos = ps.disco(ruta)
                self.assertEqual(datos["estado"], "ausente", datos)
                self.assertIn("volumen", datos["motivo"])

    def test_marcador_de_sin_volumen_no_toca_el_sistema(self):
        with mock.patch.object(ps.rutas, "es_marcador_no_montado", return_value=True):
            with mock.patch.object(ps.os.path, "isdir", side_effect=AssertionError("no debe mirar")):
                datos = ps.disco("/Volumes/X/AI")
        self.assertEqual(datos["estado"], "ausente")

    def test_la_medicion_no_abre_sockets(self):
        with tempfile.TemporaryDirectory() as raiz:
            with mock.patch("socket.socket", side_effect=AssertionError("no debe abrir red")):
                datos = ps.disco(raiz)
        self.assertEqual(datos["estado"], "presente")

    def test_una_lectura_corta_pasa_antes_del_plazo(self):
        with tempfile.TemporaryDirectory() as raiz:
            self.assertEqual(ps.disco(raiz, sonda=False, espera=5.0)["estado"], "presente")

    def test_perfil_compone_hardware_memoria_y_raices(self):
        with mock.patch.object(hardware, "perfil", return_value={"ram_gib": 64.0, "chip": "Apple M5"}):
            with mock.patch.object(hardware, "memoria_medida", return_value={"disponible_gib": 42.0}):
                with mock.patch.object(hardware, "metal", return_value={"operativo": True}):
                    with mock.patch.object(ps, "disco", return_value={"raiz": "/x", "estado": "presente",
                                                                      "libre_gib": 100.0}) as medir:
                        datos = ps.perfil({"hf_hub": "/x"})
        self.assertEqual(datos["hardware"]["ram_gib"], 64.0)
        self.assertEqual(datos["memoria"]["disponible_gib"], 42.0)
        self.assertTrue(datos["metal"]["operativo"])
        self.assertEqual(datos["raices"]["hf_hub"]["libre_gib"], 100.0)
        medir.assert_called_once()

    def test_perfil_sin_raices_usa_las_ya_resueltas_sin_resolver_de_nuevo(self):
        constantes = {"nvme": "/n", "hf_hub": "/h", "runtimes": "/r", "generaciones": "/g", "estado": "/e"}
        with mock.patch.object(hardware, "perfil", return_value={}), \
                mock.patch.object(hardware, "memoria_medida", return_value={}), \
                mock.patch.object(hardware, "metal", return_value={"operativo": True}), \
                mock.patch.multiple(ps.rutas, RAICES_ERROR=None, NVME="/n", HF_HUB="/h", RUNTIMES="/r",
                                    GENERACIONES="/g", ESTADO="/e"), \
                mock.patch.object(ps.rutas, "raices_efectivas") as resolver, \
                mock.patch.object(ps, "disco", side_effect=lambda ruta, **_: {"raiz": ruta}):
            datos = ps.perfil()
        resolver.assert_not_called()
        self.assertEqual({clave: medida["raiz"] for clave, medida in datos["raices"].items()}, constantes)

    def test_perfil_con_raices_invalidas_informa_sin_romper(self):
        with mock.patch.object(hardware, "perfil", return_value={}), \
                mock.patch.object(hardware, "memoria_medida", return_value={"disponible_gib": 50.0}), \
                mock.patch.object(hardware, "metal", return_value={"operativo": True}), \
                mock.patch.object(ps.rutas, "RAICES_ERROR", "raices.json no es válido"):
            datos = ps.perfil()
            decision = ps.admitir(ARTEFACTO)
        self.assertEqual(datos["raices"], {"error": "raices.json no es válido"})
        self.assertEqual(decision["estado"], "no_cabe")
        self.assertIn("raices.json", decision["motivo"])

    def test_admitir_con_perfil_no_mide_la_maquina(self):
        with mock.patch.object(hardware, "memoria_medida", side_effect=AssertionError("no debe medir")):
            decision = ps.admitir(ARTEFACTO, perfil_simulado(64, 50.0, 500.0))
        self.assertEqual(decision["estado"], "cabe")


class SondaAcotadaTests(unittest.TestCase):
    """Un montaje colgado no acumula hilos ni descriptores."""

    def setUp(self):
        self.soltar_lectura, self.soltar_escritura = os.pipe()
        self.addCleanup(os.close, self.soltar_lectura)
        self.addCleanup(os.close, self.soltar_escritura)
        self.addCleanup(self.soltar)

        def colgada(raiz, _sonda):
            # Una E/S atascada de verdad: retiene dos descriptores hasta que se la suelta.
            propios = os.pipe()
            try:
                os.read(self.soltar_lectura, 1)
            finally:
                for descriptor in propios:
                    os.close(descriptor)
            return {"raiz": raiz, "estado": "presente"}

        parche = mock.patch.object(ps, "_medir_disco", side_effect=colgada)
        self.medir = parche.start()
        self.addCleanup(parche.stop)

    def soltar(self):
        pendientes = hilos_de_medida()
        if pendientes:
            os.write(self.soltar_escritura, b"x" * len(pendientes))
        for hilo in pendientes:
            hilo.join(5)

    def test_ocho_llamadas_dejan_un_solo_hilo_y_no_crecen_los_descriptores(self):
        antes = descriptores()
        primera = ps.disco("/Volumes/Lento/AI", espera=0.05)
        tras_primera = descriptores()
        inicio = time.monotonic()
        siguientes = [ps.disco("/Volumes/Lento/AI", espera=5.0) for _ in range(7)]
        transcurrido = time.monotonic() - inicio
        self.assertEqual(len(hilos_de_medida()), 1)
        self.assertTrue(hilos_de_medida()[0].daemon)
        self.assertEqual(tras_primera, antes + 2)
        self.assertEqual(descriptores(), tras_primera)
        self.assertLess(transcurrido, 1.0, "las siguientes no deben esperar el plazo")
        self.assertIn("sin respuesta", primera["motivo"])
        for datos in siguientes:
            self.assertEqual(datos["estado"], "inaccesible")
            self.assertIn("colgado", datos["motivo"])

        self.soltar()
        self.assertEqual(hilos_de_medida(), [])
        self.assertEqual(descriptores(), antes)
        # Terminada la anterior, la raíz se vuelve a medir.
        os.write(self.soltar_escritura, b"x")
        self.assertEqual(ps.disco("/Volumes/Lento/AI")["estado"], "presente")
        self.assertEqual(self.medir.call_count, 2)

    def test_tope_global_de_hilos(self):
        for numero in range(ps.TOPE_HILOS):
            ps.disco(f"/Volumes/Lento{numero}/AI", espera=0.01)
        sobrante = ps.disco("/Volumes/Otro/AI", espera=5.0)
        self.assertEqual(sobrante["estado"], "inaccesible")
        self.assertIn("sin terminar", sobrante["motivo"])
        self.assertEqual(len(hilos_de_medida()), ps.TOPE_HILOS)
        self.assertLessEqual(ps.TOPE_HILOS, 8)

    def test_una_raiz_colgada_no_impide_medir_otra(self):
        colgada = self.medir.side_effect
        self.medir.side_effect = lambda raiz, sonda: (
            {"raiz": raiz, "estado": "presente"} if raiz == "/sana" else colgada(raiz, sonda))
        ps.disco("/Volumes/Lento/AI", espera=0.01)
        self.assertEqual(ps.disco("/sana")["estado"], "presente")

    def test_el_plazo_cubre_cada_llamada_al_sistema_de_la_medicion(self):
        self.medir.side_effect = MEDIR_REAL
        raiz = carpeta(self)
        for modulo, nombre in ((ps.os.path, "realpath"), (ps.os.path, "ismount"), (ps.shutil, "disk_usage")):
            with self.subTest(llamada=nombre):
                real = getattr(modulo, nombre)
                llamadores = []

                def atascada(*argumentos, _real=real, _llamadores=llamadores, **opciones):
                    _llamadores.append(threading.current_thread().name)
                    # Solo la primera vez: `ismount` vuelve a llamar a `realpath` por dentro.
                    if _llamadores == ["brida-medida-disco"]:
                        os.read(self.soltar_lectura, 1)
                    return _real(*argumentos, **opciones)

                # `ismount` solo se consulta bajo `/Volumes`: ahí la carpeta hace de volumen.
                volumenes = os.path.dirname(raiz) if nombre == "ismount" else ps.RAIZ_VOLUMENES
                with mock.patch.object(ps, "RAIZ_VOLUMENES", volumenes), \
                        mock.patch.object(modulo, nombre, atascada):
                    inicio = time.monotonic()
                    datos = ps.disco(raiz, espera=0.05)
                    transcurrido = time.monotonic() - inicio
                    self.soltar()
                self.assertEqual(set(llamadores), {"brida-medida-disco"}, "hay llamadas fuera del plazo")
                self.assertLess(transcurrido, 1.0)
                self.assertEqual((datos["estado"], datos.get("motivo")), ("inaccesible", "sin respuesta en 0.05 s"))

    def test_un_fallo_de_medida_libera_la_raiz(self):
        self.medir.side_effect = OSError("E/S")
        for _ in range(2):
            datos = ps.disco("/Volumes/Roto/AI")
            self.assertEqual((datos["estado"], datos["motivo"]), ("inaccesible", "no se pudo medir la raíz"))
        self.assertEqual(self.medir.call_count, 2)


class MontajeResidualTests(unittest.TestCase):
    """Una carpeta de `/Volumes` que sobrevive al desmontaje no es un volumen."""

    def setUp(self):
        self.base = carpeta(self)
        self.volumen = os.path.join(self.base, "Volumes", "Residual")
        os.makedirs(self.volumen)
        self.consultas = []

        def uso(ruta):
            self.consultas.append(ruta)
            raise AssertionError(f"no debe medirse el disco que contiene el volumen: {ruta}")

        for parche in (
            mock.patch.object(ps, "RAIZ_VOLUMENES", os.path.join(self.base, "Volumes")),
            mock.patch.object(ps.shutil, "disk_usage", side_effect=uso),
            mock.patch.object(hardware, "perfil", return_value={}),
            mock.patch.object(hardware, "memoria_medida", return_value={"disponible_gib": 100.0}),
            mock.patch.object(hardware, "metal", return_value={"operativo": True}),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def comprobar_ausente(self, raiz):
        datos = ps.disco(raiz)
        decision = ps.admitir(ARTEFACTO, raiz=raiz)
        self.assertEqual(datos["estado"], "ausente", datos)
        self.assertIn("volumen ausente", datos["motivo"])
        self.assertEqual(decision["estado"], "no_cabe", decision)
        self.assertEqual(self.consultas, [])

    def test_punto_de_montaje_residual_vacio(self):
        self.comprobar_ausente(os.path.join(self.volumen, "AI", "hub"))

    def test_residual_con_carpetas_escritas_sin_volumen(self):
        raiz = os.path.join(self.volumen, "AI", "hub")
        os.makedirs(raiz)
        self.comprobar_ausente(raiz)

    def test_enlace_hacia_un_volumen_residual(self):
        enlace = os.path.join(self.base, "modelos")
        os.symlink(os.path.join(self.volumen, "AI"), enlace)
        self.comprobar_ausente(enlace)

    def test_la_ruta_en_otras_mayusculas_es_el_mismo_volumen(self):
        ruta = os.path.join(self.base, "volumes", "Residual", "AI")
        self.assertEqual(ps._volumen_de(ruta), os.path.join(self.base, "volumes", "Residual"))

    def test_montado_de_verdad_si_se_mide(self):
        usado = mock.Mock(free=500 * GIB, total=900 * GIB)
        with mock.patch.object(ps.os.path, "ismount", side_effect=lambda r: r == self.volumen), \
                mock.patch.object(ps.shutil, "disk_usage", return_value=usado):
            datos = ps.disco(os.path.join(self.volumen, "AI", "hub"), sonda=False)
        self.assertEqual((datos["estado"], datos["medida_en"]), ("por-crear", self.volumen))


class PerfilPredeterminadoSinRedTests(unittest.TestCase):
    """El recorrido sin raíces no abre TCP aunque haya montajes de red."""

    def test_perfil_y_admision_predeterminados_no_conectan(self):
        base = carpeta(self)
        conexiones = []

        def prohibida(*argumentos, **_):
            conexiones.append(argumentos)
            raise OSError("red prohibida en la prueba")

        tabla = [
            {"punto": "/", "tipo": "apfs", "origen": "/dev/disk0"},
            {"punto": "/Volumes/RedSimulada", "tipo": "smbfs", "origen": "//u@nas-simulado.invalid/datos"},
        ]
        listar = os.listdir
        red = "/Volumes/RedSimulada/AI"
        # La prueba simula un montaje de red inexistente: la guarda trata como no montado el
        # volumen simulado /Volumes/RedSimulada, así la sonda de perfil(sonda=True) no escribe en
        # él aunque el equipo tenga montados otros volúmenes de red.
        with mock.patch.object(socket, "create_connection", prohibida), \
                mock.patch.object(socket.socket, "connect", prohibida), \
                mock.patch.object(almacenamiento_config, "montajes", return_value=tabla), \
                mock.patch.dict(almacenamiento_config._CACHE_SONDEO, clear=True), \
                mock.patch.object(os, "listdir",
                                  lambda r=".": ["RedSimulada"] if r == "/Volumes" else listar(r)), \
                mock.patch.multiple(ps.rutas, RAICES_CONFIG=os.path.join(base, "raices.json"),
                                    RAICES_ERROR=None, NVME=red, HF_HUB=f"{red}/hub", RUNTIMES=base,
                                    GENERACIONES=f"{red}/generaciones", ESTADO=f"{red}/estado"), \
                mock.patch.object(hardware, "_ruta", return_value=os.path.join(base, "hardware.json")), \
                mock.patch.object(ps.os.path, "ismount",
                                  side_effect=lambda r: not str(r).startswith("/Volumes/RedSimulada")):
            datos = ps.perfil(sonda=True)
            ps.admitir(ARTEFACTO)
            self.assertEqual(conexiones, [])
            self.assertEqual(datos["raices"]["hf_hub"]["estado"], "ausente")
            self.assertEqual(datos["raices"]["runtimes"]["estado"], "presente")
            # La trampa está armada: la sonda de red del producto, con esta misma tabla de montajes, sí habría
            # conectado. El resolvedor de raíces ya no abre sockets: decide con la tabla y un `stat` con plazo.
            self.assertFalse(almacenamiento_config.ruta_accesible(red))
            self.assertTrue(conexiones)


class ContratoTests(unittest.TestCase):
    def test_artefacto_invalido(self):
        for malo in (None, [], {"bytes": -1}, {"bytes": 1.5}, {"bytes": True},
                     {"bytes": 10, "pesos_gib": 0}, {"bytes": 10, "pesos_gib": "4"}):
            with self.subTest(artefacto=malo):
                with self.assertRaises(ValueError):
                    ps.admitir(malo, perfil_simulado(64, 50.0, 500.0))

    def test_requerido_bytes_coincide_con_comprobar(self):
        with tempfile.TemporaryDirectory() as raiz:
            datos = espacio.comprobar(raiz, 4 * GIB, libre=10**15)
        self.assertEqual(datos["necesario_bytes"], espacio.requerido_bytes(4 * GIB))

    def test_resumen_en_espanol(self):
        decision = ps.admitir(ARTEFACTO, perfil_simulado(8, 4.0, 500.0))
        texto = ps.resumen(decision)
        self.assertTrue(texto.startswith("No entra:"), texto)

    def test_estados_declarados(self):
        self.assertEqual(ps.ESTADOS, ("cabe", "aviso", "no_cabe"))


class CacheDelPerfilTests(unittest.TestCase):
    """La caché de 24 h se invalida si cambia la máquina o el sistema."""

    def _perfil_con(self, estado, *, maquina="arm64", kernel="25", refrescar=False):
        with mock.patch.object(hardware.rutas, "ESTADO", estado), \
                mock.patch.object(hardware, "_ejecutar", return_value=""), \
                mock.patch.object(hardware, "_nucleos_gpu", return_value=40), \
                mock.patch.object(hardware, "metal", return_value={"operativo": True, "familia": None}), \
                mock.patch("platform.machine", return_value=maquina), \
                mock.patch("platform.release", return_value=f"{kernel}.0.0"):
            return hardware.perfil(refrescar=refrescar)

    def test_invalida_si_cambia_la_arquitectura(self):
        with tempfile.TemporaryDirectory() as estado:
            self.assertEqual(self._perfil_con(estado, refrescar=True)["arquitectura"], "arm64")
            self.assertEqual(self._perfil_con(estado, maquina="x86_64")["arquitectura"], "x86_64")

    def test_invalida_si_cambia_el_kernel_mayor(self):
        with tempfile.TemporaryDirectory() as estado:
            self.assertEqual(self._perfil_con(estado, kernel="24", refrescar=True)["kernel_mayor"], "24")
            self.assertEqual(self._perfil_con(estado, kernel="25")["kernel_mayor"], "25")

    def test_la_cache_vigente_no_se_rehace(self):
        with tempfile.TemporaryDirectory() as estado:
            primero = self._perfil_con(estado, refrescar=True)
            segundo = self._perfil_con(estado)
        self.assertEqual(primero["generado"], segundo["generado"])


class MemoriaMedidaTests(unittest.TestCase):
    def test_memoria_medida_usa_la_medicion_unica(self):
        with mock.patch.object(hardware.procesos, "memoria_disponible",
                               return_value={"libre_gib": 3.0, "disponible_gib": 40.0}):
            with mock.patch.object(hardware, "_swap_gib", return_value=(1.5, 8.0)):
                with mock.patch.object(hardware, "_ram_gib", return_value=64.0):
                    datos = hardware.memoria_medida()
        self.assertEqual(datos["disponible_gib"], 40.0)
        self.assertEqual(datos["libre_gib"], 3.0)
        self.assertEqual(datos["swap_usado_gib"], 1.5)
        self.assertEqual(datos["total_gib"], 64.0)

    def test_sin_medicion_de_memoria_queda_en_none(self):
        with mock.patch.object(hardware.procesos, "memoria_disponible", return_value=None):
            with mock.patch.object(hardware, "_swap_gib", return_value=(None, None)):
                datos = hardware.memoria_medida()
        self.assertIsNone(datos["disponible_gib"])
        self.assertIsNone(datos["swap_usado_gib"])

    def test_el_fallo_de_lectura_pasa_al_llamador_y_no_toca_el_wired(self):
        with mock.patch.object(hardware.procesos, "memoria_disponible", side_effect=OSError("roto")), \
                mock.patch.object(hardware.procesos, "wired_gib", return_value=7.0) as wired:
            with self.assertRaises(OSError):
                hardware.memoria_medida()
            wired.assert_not_called()
            # El consumidor recurre entonces al wired, con la función real.
            self.assertEqual(fallback_hardware.memoria_actual(), 7.0)

    def test_el_fallback_por_hardware_consume_el_contrato_real(self):
        with mock.patch.object(hardware.procesos, "memoria_disponible", return_value={"disponible_gib": 40.0}), \
                mock.patch.object(hardware, "_ram_gib", return_value=64.0), \
                mock.patch.object(hardware, "_swap_gib", return_value=(None, None)):
            self.assertEqual(fallback_hardware.memoria_actual(), 24.0)

    def test_swap_se_lee_en_gib(self):
        crudo = "total = 6144.00M  used = 512.00M  free = 5632.00M  (encrypted)"
        with mock.patch.object(hardware, "_ejecutar", return_value=crudo):
            usado, total = hardware._swap_gib()
        self.assertAlmostEqual(usado, 0.5, places=2)
        self.assertAlmostEqual(total, 6.0, places=2)


if __name__ == "__main__":
    unittest.main()
