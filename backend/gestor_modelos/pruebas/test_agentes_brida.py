# portabilidad: fixture sintético — casa, app y servicios inventados en una carpeta temporal
"""Tareas en segundo plano de Brida con un launchd simulado: el de verdad no se llama nunca."""
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

from gestor_modelos import acceso_almacenamiento, agentes_brida, alta, estado, gestor_antiguo, imagen, motores, ordenes_antiguas, \
    puertos_prueba, red_local, rutas, tabla_procesos, unificada_control, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

NUEVA, ANTIGUA = rutas.ETIQUETA, rutas.ETIQUETA_HEREDADA


class LaunchdFalso:
    """Lo que launchd guarda: qué etiquetas tiene cargadas y con qué plist."""

    def __init__(self):
        self.cargadas: dict[str, dict] = {}
        self.cambios: list[tuple[str, str]] = []
        self.rechaza: set[str] = set()

    def __call__(self, orden, destino, ruta=None):
        etiqueta = destino.rsplit("/", 1)[-1]
        codigo = 0
        if orden == "print":
            codigo = 0 if etiqueta in self.cargadas else 113
        elif orden == "bootout":
            self.cambios.append((orden, etiqueta))
            codigo = 0 if self.cargadas.pop(etiqueta, None) else 3
        elif orden == "bootstrap":
            with open(ruta, "rb") as f:
                datos = plistlib.load(f)
            self.cambios.append((orden, datos["Label"]))
            if datos["Label"] in self.cargadas or datos["ProgramArguments"][-1] in self.rechaza \
                    or datos["Label"] in self.rechaza:
                codigo = 1
            else:
                self.cargadas[datos["Label"]] = datos
        return subprocess.CompletedProcess([orden], codigo, "", "rechazada" if codigo else "")


class ConLaunchd(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="agentes-"))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.agentes = os.path.join(self.base, "LaunchAgents")
        os.makedirs(self.agentes)
        self.launchd = LaunchdFalso()
        self.ocupados: set[int] = set()   # respondiendo a alguien
        self.abiertos: set[int] = set()   # con una herramienta abierta que no pide nada
        self.aplicaciones = os.path.join(self.base, "Applications")
        self.acceso = os.path.join(self.base, "acceso-almacenamiento")
        open(self.acceso, "w").close()
        self.auxiliar = mock.Mock()
        self.abre = True
        self.raices = os.path.join(self.base, "brida", "raices.json")
        self.almacenamiento = os.path.join(self.base, "brida", "almacenamiento.json")
        entorno = mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": self.almacenamiento})
        entorno.start()
        self.addCleanup(entorno.stop)
        for objeto, nombre, valor in (
                (rutas, "RAICES_CONFIG", self.raices), (rutas, "H", self.base),
                (rutas, "AGENTES", self.agentes), (rutas, "aislado", lambda: False),
                (rutas, "LOGS_SERVICIOS", os.path.join(self.base, "registros")),
                (rutas, "PARADAS_DELIBERADAS", os.path.join(self.base, "config", "paradas-deliberadas.json")),
                (rutas, "CARPETAS_APLICACIONES", (self.aplicaciones,)),
                (rutas, "acceso_instalado", lambda: self.acceso), (rutas, "ACCESO", self.acceso),
                (rutas, "CATALOGO_IMAGEN", os.path.join(self.base, "imagen.json")),
                (rutas, "OVERRIDES", os.path.join(self.base, "datos", "ajustes.json")),
                (rutas, "SERVICIOS", os.path.join(self.base, "servicios.json")),
                (agentes_brida, "_esperar_gestor", lambda instancia: True),
                (agentes_brida, "_launchctl", self.launchd), (agentes_brida, "ESPERA_SALIDA_S", 0.0),
                (agentes_brida, "PASO_ESPERA_S", 0.0),
                (acceso_almacenamiento, "ESPERA_BOOTSTRAP_S", 0.0),
                (acceso_almacenamiento, "asegurar_auxiliar", self.auxiliar),
                (acceso_almacenamiento, "comprobar_apertura", lambda: self.abre),
                (acceso_almacenamiento, "puerto_en_uso",
                 lambda puerto, sesiones=True: puerto in self.ocupados or (sesiones and puerto in self.abiertos)),
                (acceso_almacenamiento, "QUIETO_S", 0.0),
                (estado, "instancias", lambda: {"mcode": (8790, 8780), "omp": (8792, 8782)}),
                (unificada_control, "_carpeta_agentes", lambda: self.agentes)):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.abrir_desde(self.aplicaciones)

    def abrir_desde(self, carpeta: str) -> str:
        """Brida se ejecuta desde esa carpeta: su app contiene el código y las órdenes."""
        app = os.path.join(carpeta, "Brida.app")
        self.ordenes = os.path.join(app, "Contents", "Resources", "backend", "bin")
        os.makedirs(self.ordenes, exist_ok=True)
        for nombre in ("mcode-servidor", "modelos-vigilante", "modelos-sincronizar", "modelos-control", "brida-red",
                       "unificada"):
            ruta = os.path.join(self.ordenes, nombre)
            open(ruta, "w").close()
            os.chmod(ruta, 0o755)
        for objeto, nombre, valor in ((rutas, "app_contenedora", lambda: app),
                                      (rutas, "orden_propia", lambda n: os.path.join(self.ordenes, n)),
                                      (imagen, "SERVIDOR", os.path.join(self.ordenes, "mcode-servidor")),
                                      (unificada_control, "_ejecutable",
                                       lambda: os.path.join(self.ordenes, "unificada"))):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        return app

    def ruta(self, etiqueta: str) -> str:
        return os.path.join(self.agentes, etiqueta + ".plist")

    def instalar(self, etiqueta: str, *orden: str, cargada: bool = True) -> dict:
        datos = {"Label": etiqueta, "ProgramArguments": list(orden or ("/antes/bin/mcode-servidor",))}
        with open(self.ruta(etiqueta), "wb") as f:
            plistlib.dump(datos, f)
        if cargada:
            self.launchd.cargadas[etiqueta] = datos
        return datos

    def leer(self, etiqueta: str) -> dict:
        with open(self.ruta(etiqueta), "rb") as f:
            return plistlib.load(f)

    def resultados(self, salida: dict) -> dict:
        return {t["etiqueta"]: t["resultado"] for t in salida["tareas"]}


class TestRegistro(ConLaunchd):
    def test_una_herramienta_nueva_tiene_su_gestor_y_desde_entonces_se_mantiene(self):
        with mock.patch.object(rutas, "home_ajeno", return_value=False):
            self.assertEqual(agentes_brida.anadir("omp-modelos")["resultado"], "actualizada")
            self.assertEqual(self.leer(f"{NUEVA}.omp-modelos")["ProgramArguments"][-2:], ["--instancia", "omp"])
            self.assertIn(f"{NUEVA}.omp-modelos", self.resultados(agentes_brida.asegurar()))
            self.assertEqual(agentes_brida.anadir("omp-modelos")["resultado"], "al_dia")
            with mock.patch.object(agentes_brida, "_retiradas", return_value=True):   # la persona quitó las tareas
                self.assertIsNone(agentes_brida.anadir("gentle-shell-modelos"))
        self.assertFalse(os.path.exists(self.ruta(f"{NUEVA}.gentle-shell-modelos")))

    def test_el_primer_arranque_deja_las_tareas_cargadas_con_el_codigo_de_la_app(self):
        salida = agentes_brida.asegurar()
        self.assertEqual((salida["estado"], salida["error"]), ("ok", None))
        self.assertEqual(sorted(self.launchd.cargadas), sorted(f"{NUEVA}.{n}" for n in agentes_brida.FIJAS))
        for etiqueta, datos in self.launchd.cargadas.items():
            with self.subTest(etiqueta):
                self.assertEqual(datos["ProgramArguments"][0], self.acceso)
                self.assertTrue(datos["ProgramArguments"][1].startswith(self.ordenes + os.sep))
        self.assertEqual(agentes_brida.estado()["estado"], "ok")

    def test_el_segundo_arranque_no_escribe_ni_recarga_nada(self):
        agentes_brida.asegurar()
        antes = {f: os.stat(os.path.join(self.agentes, f)).st_mtime_ns for f in os.listdir(self.agentes)}
        self.launchd.cambios.clear()
        with mock.patch.object(acceso_almacenamiento, "_escribir_atomico_bytes",
                               side_effect=AssertionError("no hay nada que escribir")):
            salida = agentes_brida.asegurar()
        self.assertEqual(set(self.resultados(salida).values()), {"al_dia"})
        self.assertEqual(self.launchd.cambios, [])
        self.assertEqual(antes, {f: os.stat(os.path.join(self.agentes, f)).st_mtime_ns
                                 for f in os.listdir(self.agentes)})

    def test_si_macos_solto_una_tarea_se_vuelve_a_cargar_sin_reescribirla(self):
        """macOS descarga lo que registró una app al cerrarla: el archivo sigue y la tarea no corre."""
        agentes_brida.asegurar()
        etiqueta = f"{NUEVA}.modelos-vigilante"
        del self.launchd.cargadas[etiqueta]
        self.launchd.cambios.clear()
        self.assertEqual(agentes_brida.estado()["estado"], "pendiente")
        self.assertEqual(self.resultados(agentes_brida.asegurar())[etiqueta], "cargada")
        self.assertEqual(self.launchd.cambios, [("bootstrap", etiqueta)])

    def test_si_el_auxiliar_no_abre_esta_brida_las_tareas_corren_sin_el(self):
        agentes_brida.asegurar()
        auxiliar = self.acceso
        self.abre, self.acceso = False, ""   # lo que hace `comprobar_apertura` con la app alterada
        salida = agentes_brida.asegurar()
        self.assertEqual((salida["estado"], set(self.resultados(salida).values())), ("ok", {"actualizada"}))
        self.assertIn("sin tus discos externos ni de red", salida["detalle"])
        self.assertIn("Vuelve a descargar Brida", salida["detalle"])
        for datos in self.launchd.cargadas.values():
            self.assertTrue(datos["ProgramArguments"][0].startswith(self.ordenes + os.sep))
        self.abre, self.acceso = True, auxiliar
        self.assertIsNone(agentes_brida.asegurar()["detalle"])
        for datos in self.launchd.cargadas.values():
            self.assertEqual(datos["ProgramArguments"][0], auxiliar)

    def test_al_anadir_un_gestor_con_el_auxiliar_rechazado_usa_la_orden_directa(self):
        self.abre, self.acceso = False, ""
        with mock.patch.object(rutas, "home_ajeno", return_value=False), \
                mock.patch.object(rutas, "acceso_rechazado", return_value=True):
            salida = agentes_brida.anadir("omp-modelos")
        self.assertEqual(salida["resultado"], "actualizada")
        orden = self.launchd.cargadas[f"{NUEVA}.omp-modelos"]["ProgramArguments"]
        self.assertEqual(orden, [os.path.join(self.ordenes, "mcode-servidor"), "--instancia", "omp"])

    def test_al_actualizar_renueva_el_auxiliar_desfasado_antes_de_probarlo(self):
        with mock.patch.object(acceso_almacenamiento, "por_renovar", return_value="desfasado"):
            agentes_brida.asegurar()
        self.auxiliar.assert_called_once_with()

    def test_cinco_gestores_se_relevan_de_uno_en_uno_y_el_ocupado_se_queda(self):
        nombres = ["mcode-servidor", *list(agentes_brida.INSTANCIAS)[:4]]
        etiquetas = [f"{NUEVA}.{nombre}" for nombre in nombres]
        for etiqueta in etiquetas:
            self.instalar(etiqueta)
        agentes_brida.asegurar()
        self.ocupados.add(8790)
        agentes_brida._anotar(agentes_brida.ESPERA, *etiquetas)
        self.launchd.cambios.clear()
        eventos = self.launchd.cambios

        def responde(instancia):
            eventos.append(("salud", instancia))
            return True

        with mock.patch.object(agentes_brida, "_esperar_gestor", responde):
            agentes_brida.asegurar()
            self.assertEqual(eventos, [paso for nombre, etiqueta in zip(nombres[1:], etiquetas[1:])
                                       for paso in (("bootout", etiqueta), ("bootstrap", etiqueta),
                                                    ("salud", agentes_brida.INSTANCIAS[nombre]))])
            self.ocupados.clear()
            agentes_brida.reintentar()
            self.assertEqual(eventos[-3:], [("bootout", etiquetas[0]), ("bootstrap", etiquetas[0]), ("salud", "mcode")])

    def test_no_baja_el_segundo_gestor_si_el_primero_no_llega_a_escuchar(self):
        segundo = f"{NUEVA}.omp-modelos"
        primero = f"{NUEVA}.mcode-servidor"
        self.instalar(segundo, "anterior")
        agentes_brida.asegurar()
        agentes_brida._anotar(agentes_brida.ESPERA, primero, segundo)
        self.launchd.cambios.clear()
        with mock.patch.object(agentes_brida, "_esperar_gestor", return_value=False):
            salida = agentes_brida.asegurar()
        self.assertEqual(self.resultados(salida)[primero], "error")
        self.assertNotIn(("bootout", segundo), self.launchd.cambios)
        self.assertIn(segundo, agentes_brida.pendientes())

    def test_una_app_movida_de_carpeta_se_registra_desde_la_nueva(self):
        agentes_brida.asegurar()
        otra = os.path.join(self.base, "Otra")
        with mock.patch.object(rutas, "CARPETAS_APLICACIONES", (self.aplicaciones, otra)):
            self.abrir_desde(otra)
            self.assertEqual(set(self.resultados(agentes_brida.asegurar()).values()), {"actualizada"})
        for datos in self.launchd.cargadas.values():
            self.assertTrue(datos["ProgramArguments"][1].startswith(otra + os.sep))

    def test_fuera_de_aplicaciones_no_se_registra_y_se_explica(self):
        """macOS abre desde una ruta temporal la app que sigue en Descargas."""
        self.abrir_desde(os.path.join(self.base, "AppTranslocation", "ABC", "d"))
        for salida in (agentes_brida.asegurar(), agentes_brida.estado()):
            self.assertEqual(salida["estado"], "ubicacion")
            self.assertTrue(salida["detalle"])
        self.assertEqual((os.listdir(self.agentes), self.launchd.cambios), ([], []))

    def test_desde_el_repositorio_no_se_registra_nada(self):
        with mock.patch.object(rutas, "app_contenedora", lambda: None):
            self.assertEqual(agentes_brida.asegurar()["estado"], "codigo")
        self.assertEqual(os.listdir(self.agentes), [])

    def test_en_modo_de_prueba_se_niega(self):
        with mock.patch.object(rutas, "aislado", lambda: True):
            for orden in (agentes_brida.asegurar, agentes_brida.retirar):
                with self.assertRaises(ValueError):
                    orden()

    def test_el_auxiliar_de_discos_se_prepara_solo_si_falta(self):
        agentes_brida.asegurar()
        self.auxiliar.assert_not_called()
        os.unlink(self.acceso)
        self.auxiliar.side_effect = acceso_almacenamiento.ErrorAuxiliar("no se pudo crear")
        salida = agentes_brida.asegurar()
        self.assertEqual((salida["estado"], salida["detalle"]), ("ok", "no se pudo crear"))
        self.assertTrue(self.leer(f"{NUEVA}.mcode-servidor")["ProgramArguments"][0].startswith(self.ordenes))

    def test_sin_el_almacenamiento_se_conserva_lo_que_vigilaba_la_deteccion(self):
        etiqueta = f"{NUEVA}.modelos-autodetectar"
        agentes_brida.asegurar()
        vigiladas = self.leer(etiqueta)["WatchPaths"]
        self.assertTrue(any(v.endswith("/models") for v in vigiladas))
        with mock.patch.object(rutas, "NVME", os.path.join("/Volumes", rutas.NVME_NO_MONTADO)):
            self.assertEqual(self.resultados(agentes_brida.asegurar())[etiqueta], "al_dia")
        self.assertEqual(self.leer(etiqueta)["WatchPaths"], vigiladas)


class TestMigracion(ConLaunchd):
    def test_la_etiqueta_nueva_releva_a_la_antigua_sin_duplicar_procesos(self):
        for nombre in ("mcode-servidor", "modelos-reposo", "omp-modelos"):
            self.instalar(f"{ANTIGUA}.{nombre}")
        ajena = self.instalar(f"{ANTIGUA}.otra-cosa", "/usr/bin/true")
        self.assertEqual(agentes_brida.asegurar()["estado"], "ok")
        self.assertEqual(sorted(self.launchd.cargadas), sorted(
            [*(f"{NUEVA}.{n}" for n in (*agentes_brida.FIJAS, "omp-modelos")), f"{ANTIGUA}.otra-cosa"]))
        self.assertEqual([f for f in os.listdir(self.agentes) if f.startswith(ANTIGUA)], [f"{ANTIGUA}.otra-cosa.plist"])
        self.assertEqual(self.leer(f"{ANTIGUA}.otra-cosa"), ajena)
        cambios = self.launchd.cambios
        self.assertLess(cambios.index(("bootout", f"{ANTIGUA}.mcode-servidor")),
                        cambios.index(("bootstrap", f"{NUEVA}.mcode-servidor")), "nunca dos gestores a la vez")
        self.assertEqual(self.launchd.cargadas[f"{NUEVA}.omp-modelos"]["ProgramArguments"][-2:], ["--instancia", "omp"])

    def test_un_gestor_en_uso_espera_a_la_pasada_siguiente(self):
        antes = self.instalar(f"{ANTIGUA}.mcode-servidor")
        self.ocupados.add(8790)
        salida = agentes_brida.asegurar()
        self.assertEqual(self.resultados(salida)[f"{NUEVA}.mcode-servidor"], "aplazada")
        self.assertEqual(self.launchd.cargadas[f"{ANTIGUA}.mcode-servidor"], antes)
        self.assertFalse(os.path.exists(self.ruta(f"{NUEVA}.mcode-servidor")))
        self.assertEqual(rutas.etiqueta_servicio("mcode-servidor"), f"{ANTIGUA}.mcode-servidor")
        self.ocupados.clear()
        agentes_brida.asegurar()
        self.assertNotIn(f"{ANTIGUA}.mcode-servidor", self.launchd.cargadas)
        self.assertEqual(rutas.etiqueta_servicio("mcode-servidor"), f"{NUEVA}.mcode-servidor")

    def test_si_la_nueva_no_arranca_vuelve_la_antigua(self):
        antes = self.instalar(f"{ANTIGUA}.mcode-servidor")
        self.launchd.rechaza.add(f"{NUEVA}.mcode-servidor")
        salida = agentes_brida.asegurar()
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "launchd"))
        self.assertIn(f"{NUEVA}.mcode-servidor", salida["error"]["mensaje"])
        self.assertEqual(self.launchd.cargadas[f"{ANTIGUA}.mcode-servidor"], antes)
        self.assertEqual(self.leer(f"{ANTIGUA}.mcode-servidor"), antes)
        self.assertFalse(os.path.exists(self.ruta(f"{NUEVA}.mcode-servidor")))
        self.assertIn(f"{NUEVA}.modelos-vigilante", self.launchd.cargadas, "las demás se registran igual")

    def test_una_parada_a_proposito_se_conserva_al_migrar(self):
        self.instalar(f"{ANTIGUA}.mcode-servidor", cargada=False)
        rutas.marcar_parada_deliberada(f"{ANTIGUA}.mcode-servidor")
        self.assertEqual(self.resultados(agentes_brida.asegurar())[f"{NUEVA}.mcode-servidor"], "parada")
        self.assertNotIn(f"{NUEVA}.mcode-servidor", self.launchd.cargadas)
        self.assertTrue(rutas.hay_parada_deliberada(f"{NUEVA}.mcode-servidor"))
        self.assertFalse(rutas.hay_parada_deliberada(f"{ANTIGUA}.mcode-servidor"))
        self.assertEqual(self.resultados(agentes_brida.asegurar())[f"{NUEVA}.mcode-servidor"], "al_dia")
        self.assertEqual(agentes_brida.estado()["estado"], "ok")


class TestGestorAntiguo(ConLaunchd):
    """Un programa que abre `~/.local/bin/mcode-servidor`, copiado por una Brida anterior."""

    COPIA = "#!/usr/bin/env python3\n\"\"\"Gestor de modelos locales para MiniMax Code\"\"\"\n"

    def setUp(self):
        super().setUp()
        self.orden = os.path.join(self.base, ".local", "bin", "mcode-servidor")
        os.makedirs(os.path.dirname(self.orden))
        self.procesos: list[tuple[int, str, str]] = []
        self.cerrados: list[int] = []
        for objeto, nombre, valor in (
                (tabla_procesos, "salida_ps", lambda orden, **_: "".join(
                    f"{pid} {os.getuid()} {etime} {comando}\n" for pid, etime, comando in self.procesos)),
                (gestor_antiguo, "cerrar", self.cerrados.append)):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def copiar(self, contenido: str = COPIA) -> None:
        with open(self.orden, "w", encoding="utf-8") as f:
            f.write(contenido)

    def vigente(self) -> str:
        return os.path.join(self.ordenes, "mcode-servidor")

    def test_la_copia_pasa_a_ser_un_enlace_al_gestor_de_la_app_y_se_guarda(self):
        agentes_brida.asegurar()
        self.copiar()
        relevo = agentes_brida.reintentar()["gestor_antiguo"]
        self.assertEqual(os.readlink(self.orden), self.vigente())
        self.assertEqual(relevo["ruta"], self.orden)
        with open(relevo["copia"], encoding="utf-8") as f:
            self.assertEqual(f.read(), self.COPIA)
        self.assertIsNone(agentes_brida.reintentar(), "hecho una vez, no hay nada más que decir")

    def test_un_programa_ajeno_con_ese_nombre_no_se_toca(self):
        agentes_brida.asegurar()
        self.copiar("#!/bin/sh\necho lo mío\n")
        self.assertIsNone(agentes_brida.reintentar())
        self.assertFalse(os.path.islink(self.orden))

    def test_un_lanzador_de_la_persona_que_nombra_el_gestor_no_se_toca(self):
        agentes_brida.asegurar()
        propio = "#!/bin/sh\nexport MIS_AJUSTES=1  # abre gestor_modelos (Gestor de modelos locales)\nexec otra-cosa\n"
        self.copiar(propio)
        self.assertIsNone(agentes_brida.reintentar())
        with open(self.orden, encoding="utf-8") as f:
            self.assertEqual(f.read(), propio)

    def test_el_gestor_de_esta_brida_empieza_como_las_copias_que_se_reconocen(self):
        with open(os.path.join(os.path.dirname(rutas.__file__), "..", "bin", "mcode-servidor"), "rb") as f:
            self.assertTrue(gestor_antiguo._CABECERA.match(f.read(4096)))

    def test_si_la_persona_repone_su_copia_se_queda_y_una_distinta_se_releva(self):
        agentes_brida.asegurar()
        self.copiar()
        agentes_brida.reintentar()
        os.unlink(self.orden)
        self.copiar()
        self.assertIsNone(agentes_brida.reintentar())
        self.assertFalse(os.path.islink(self.orden))
        self.copiar(self.COPIA + "# otra versión\n")
        self.assertIn("copia", agentes_brida.reintentar()["gestor_antiguo"])
        self.assertTrue(os.path.islink(self.orden))

    def test_tras_desinstalar_la_misma_copia_vuelve_a_relevarse(self):
        self.copiar()
        agentes_brida.reintentar()
        gestor_antiguo.retirar_enlace()
        self.copiar()
        self.assertIn("copia", agentes_brida.reintentar()["gestor_antiguo"])

    def test_sin_permiso_en_la_carpeta_no_acumula_copias_ni_frena_las_demas_tareas(self):
        agentes_brida.asegurar()
        self.copiar()
        self.procesos = [(41, "02:10:00", f"python3 {self.orden} --instancia omp")]
        carpeta = os.path.dirname(self.orden)
        os.chmod(carpeta, 0o555)
        self.addCleanup(os.chmod, carpeta, 0o755)
        for _ in range(3):
            agentes_brida._anotar(agentes_brida.ESPERA, f"{NUEVA}.mcode-servidor")
            salida = agentes_brida.reintentar()
            self.assertEqual(list(self.resultados(salida)), [f"{NUEVA}.mcode-servidor"], "lo que esperaba se atiende")
            self.assertIn("PermissionError", salida["gestor_antiguo"]["fallo"])
        guardadas = [f for f in os.listdir(gestor_antiguo._carpeta()) if f.startswith("mcode-servidor")]
        self.assertEqual(len(guardadas), 1)
        self.assertEqual(self.cerrados, [], "volvería a abrir la misma copia")
        os.chmod(carpeta, 0o755)
        self.assertEqual(agentes_brida.reintentar()["gestor_antiguo"]["copia"],
                         os.path.join(gestor_antiguo._carpeta(), guardadas[0]))
        self.assertTrue(os.path.islink(self.orden))

    def test_no_poder_mirar_quien_la_tiene_abierta_no_frena_las_demas_tareas(self):
        self.copiar()
        with mock.patch.object(tabla_procesos, "salida_ps", side_effect=OSError("ps")):
            relevo = agentes_brida.reintentar()["gestor_antiguo"]
        self.assertEqual((relevo["ruta"], relevo["sin_relanzar"]), (self.orden, "OSError: ps"))

    def test_un_enlace_a_una_brida_que_ya_no_esta_se_corrige_y_uno_ajeno_no(self):
        agentes_brida.asegurar()
        os.symlink("/no/existe/Brida.app/Contents/Resources/backend/bin/mcode-servidor", self.orden)
        self.assertIsNone(agentes_brida.reintentar())
        self.assertEqual(os.readlink(self.orden), self.vigente())
        os.unlink(self.orden)
        os.symlink("/no/existe/otro/mcode-servidor", self.orden)
        agentes_brida.reintentar()
        self.assertEqual(os.readlink(self.orden), "/no/existe/otro/mcode-servidor")

    def test_desde_el_repositorio_o_con_las_tareas_retiradas_no_se_cambia(self):
        self.copiar()
        with mock.patch.object(rutas, "app_contenedora", lambda: None):
            agentes_brida.reintentar()
        with mock.patch.object(agentes_brida, "_retiradas", lambda: True):
            agentes_brida.reintentar()
        self.assertFalse(os.path.islink(self.orden))

    def test_quien_la_tenia_abierta_se_cierra_cuando_descansa(self):
        self.copiar()
        self.procesos = [(41, "02:10:00", f"/usr/bin/python3 {self.orden} --instancia omp"),
                         (42, "01-00:00:05", f"/usr/bin/vim {self.orden}")]
        self.ocupados.add(8792)
        agentes_brida.reintentar()
        self.assertEqual(self.cerrados, [], "está atendiendo a alguien")
        self.ocupados.clear()
        self.abiertos.add(8792)
        agentes_brida.reintentar()
        self.assertEqual(self.cerrados, [], "nadie lo repondría mientras su programa siga abierto")
        self.abiertos.clear()
        agentes_brida.reintentar()
        self.assertEqual(self.cerrados, [41], "quien solo la lee sigue abierto")
        # El que se abre después ya es el de la app, aunque la ruta sea la misma.
        self.procesos, self.cerrados[:] = [(43, "00:00", f"/usr/bin/python3 {self.orden} --instancia omp")], []
        agentes_brida.reintentar()
        self.assertEqual(self.cerrados, [])

    def test_sin_saber_su_puerto_no_se_cierra(self):
        self.copiar()
        self.procesos = [(41, "02:10:00", f"python3 {self.orden} --instancia desconocida")]
        agentes_brida.reintentar()
        self.assertEqual(self.cerrados, [])

    def test_la_tarea_de_otro_programa_se_relanza_y_la_de_brida_pasa_a_su_orden(self):
        self.copiar()
        self.instalar("org.otro.gestor", self.orden, "--instancia", "omp")
        self.instalar(f"{ANTIGUA}.mcode-servidor", self.orden)
        self.procesos = [(41, "02:10:00", f"python3 {self.orden} --instancia omp"),
                         (42, "02:10:00", f"python3 {self.orden}")]
        self.abiertos.add(8792)   # a este lo repone launchd: la herramienta abierta no lo retrasa
        relanzadas = []
        launchd = self.launchd
        with mock.patch.object(agentes_brida, "_launchctl", lambda *orden: relanzadas.append(orden) if
                               orden[0] == "kickstart" else launchd(*orden)):
            salida = agentes_brida.reintentar()
        self.assertEqual([orden[-1].rsplit("/", 1)[-1] for orden in relanzadas], ["org.otro.gestor"])
        self.assertEqual(self.cerrados, [])
        self.assertEqual(self.resultados(salida)[f"{NUEVA}.mcode-servidor"], "actualizada")
        self.assertEqual(self.launchd.cargadas[f"{NUEVA}.mcode-servidor"]["ProgramArguments"][-1], self.vigente())

    def test_al_desinstalar_se_quita_el_enlace(self):
        self.copiar()
        agentes_brida.reintentar()
        agentes_brida.retirar(todo=True)
        self.assertFalse(os.path.lexists(self.orden))


class TestCambiosSinTerminar(ConLaunchd):
    GESTOR = f"{NUEVA}.mcode-servidor"

    def movida(self) -> str:
        """Las tareas quedan registradas y la app pasa a otra carpeta: hay que ponerlas al día."""
        agentes_brida.asegurar()
        otra = os.path.join(self.base, "Otra")
        p = mock.patch.object(rutas, "CARPETAS_APLICACIONES", (self.aplicaciones, otra))
        p.start()
        self.addCleanup(p.stop)
        self.abrir_desde(otra)
        return otra + os.sep

    def ejecuta(self, etiqueta: str) -> str:
        return self.launchd.cargadas[etiqueta]["ProgramArguments"][1]

    def test_un_corte_tras_escribir_el_archivo_se_termina_en_la_pasada_siguiente(self):
        otra = self.movida()
        with mock.patch.object(agentes_brida, "_bajar", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            agentes_brida.asegurar()
        self.assertEqual(self.leer(self.GESTOR), agentes_brida.deseada("mcode-servidor"), "el archivo ya es el nuevo")
        self.assertFalse(self.ejecuta(self.GESTOR).startswith(otra), "launchd sigue con el de antes")
        self.assertEqual(agentes_brida.estado()["estado"], "pendiente")
        escribir = acceso_almacenamiento._escribir_atomico_bytes
        escritas = []
        with mock.patch.object(acceso_almacenamiento, "_escribir_atomico_bytes",
                               lambda ruta, datos: (escritas.append(ruta), escribir(ruta, datos))):
            self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "actualizada")
        self.assertTrue(self.ejecuta(self.GESTOR).startswith(otra))
        self.assertNotIn(self.ruta(self.GESTOR), escritas, "el archivo ya era correcto: macOS avisaría otra vez")
        self.assertEqual((agentes_brida.pendientes(), agentes_brida.estado()["estado"]), ({}, "ok"))

    def test_lo_que_estaba_en_uso_se_termina_sin_abrir_brida(self):
        otra = self.movida()
        self.ocupados.add(8790)
        self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "aplazada")
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "aplazada"})
        self.ocupados.clear()
        self.launchd.cambios.clear()
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "actualizada"})
        self.assertTrue(self.ejecuta(self.GESTOR).startswith(otra))
        self.assertEqual({etiqueta for _, etiqueta in self.launchd.cambios}, {self.GESTOR}, "lo demás no se toca")
        self.assertIsNone(agentes_brida.reintentar())

    def test_el_vigilante_no_se_descarga_a_si_mismo(self):
        agentes_brida.asegurar()
        agentes_brida._anotar(agentes_brida.ESPERA, f"{NUEVA}.modelos-vigilante")
        self.launchd.cambios.clear()
        self.assertIsNone(agentes_brida.reintentar())
        self.assertEqual(self.launchd.cambios, [])
        self.assertEqual(self.resultados(agentes_brida.asegurar())[f"{NUEVA}.modelos-vigilante"], "actualizada")

    def test_lo_que_macos_rechaza_no_se_repite_cada_minuto(self):
        self.movida()
        self.launchd.rechaza.add(self.GESTOR)
        self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "error")
        self.assertIsNone(agentes_brida.reintentar())
        self.launchd.rechaza.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "actualizada")

    def test_el_vigilante_repone_las_tareas_que_faltan(self):
        agentes_brida.asegurar()
        borrada, soltada, parada = self.GESTOR, f"{NUEVA}.modelos-reposo", f"{NUEVA}.modelos-autodetectar"
        os.unlink(self.ruta(borrada))
        for etiqueta in (borrada, soltada, parada):
            del self.launchd.cargadas[etiqueta]
        rutas.marcar_parada_deliberada(parada)
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {borrada: "actualizada", soltada: "cargada"})
        self.assertTrue(self.ejecuta(borrada).startswith(self.ordenes))
        self.assertNotIn(parada, self.launchd.cargadas, "lo que paró la persona se queda parado")
        self.assertIsNone(agentes_brida.reintentar())

    def test_la_barra_repone_al_vigilante_que_nadie_mas_puede_reponer(self):
        agentes_brida.asegurar()
        vigilante = f"{NUEVA}.modelos-vigilante"
        os.unlink(self.ruta(vigilante))
        del self.launchd.cargadas[vigilante]
        self.launchd.cambios.clear()
        self.assertEqual(self.resultados(agentes_brida.reponer()), {vigilante: "actualizada"})
        self.assertEqual({e for _, e in self.launchd.cambios}, {vigilante}, "lo demás no se toca")
        self.assertEqual(agentes_brida.reponer()["tareas"], [])

    def test_la_barra_no_cierra_cada_poco_un_gestor_cuya_tarea_nueva_rechaza_macos(self):
        self.movida()
        nueva = agentes_brida.deseada("mcode-servidor")
        self.launchd.rechaza.add(nueva["ProgramArguments"][-1])
        self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "error")
        self.assertIn(self.GESTOR, self.launchd.cargadas, "vuelve el que funcionaba")
        self.launchd.cambios.clear()
        for minuto in (10, 20, 30):
            with self.subTest(minuto=minuto):
                self.assertEqual((agentes_brida.reponer()["tareas"], self.launchd.cambios), ([], []))

    def test_la_barra_cambia_el_lanzador_en_cuanto_la_app_deja_de_estar_entera(self):
        agentes_brida.asegurar()
        self.abre, self.acceso = False, ""
        self.assertEqual(set(self.resultados(agentes_brida.reponer()).values()), {"actualizada"})
        self.assertTrue(self.launchd.cargadas[self.GESTOR]["ProgramArguments"][0].startswith(self.ordenes))
        self.assertEqual(agentes_brida.reponer()["tareas"], [])

    def test_no_repone_nada_si_la_persona_retiro_las_tareas(self):
        agentes_brida.asegurar()
        agentes_brida.retirar()
        self.assertIsNone(agentes_brida.reintentar())
        self.assertEqual(agentes_brida.reponer()["tareas"], [])
        self.assertEqual(self.launchd.cargadas, {})

    def test_una_tarea_parada_a_proposito_se_termina_sin_arrancarla(self):
        agentes_brida.asegurar()
        rutas.marcar_parada_deliberada(self.GESTOR)
        agentes_brida._anotar(agentes_brida.ESPERA, self.GESTOR)
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "parada"})
        self.assertNotIn(self.GESTOR, self.launchd.cargadas)

    def elegir(self, **almacen) -> None:
        """Lo que escriben la primera pantalla y Ajustes al cambiar de disco."""
        os.makedirs(os.path.dirname(self.raices), exist_ok=True)
        with open(self.raices, "w", encoding="utf-8") as f:
            json.dump(almacen.pop("raices", {}), f)
        with open(self.almacenamiento, "w", encoding="utf-8") as f:
            json.dump({"version": 1, **almacen}, f)

    def test_cambiar_de_disco_relanza_los_gestores_cuando_nadie_los_usa(self):
        omp, deteccion = f"{NUEVA}.omp-modelos", f"{NUEVA}.modelos-autodetectar"
        self.instalar(omp)
        agentes_brida.asegurar()
        cambios = ({"raices": {"nvme": "/uno"}}, {"raices": {"nvme": "/uno"}, "troncal": {"uuid": "B"}},
                   {"raices": {"nvme": "/uno"}, "troncal": {"uuid": "B"}, "adicionales": [{"uuid": "C"}]})
        for elegido in cambios:
            with self.subTest(elegido=elegido):
                self.elegir(**elegido)
                self.ocupados.add(8790)
                self.launchd.cambios.clear()
                self.assertEqual(self.resultados(agentes_brida.reintentar()),
                                 {self.GESTOR: "aplazada", omp: "actualizada", deteccion: "actualizada"})
                self.assertEqual(self.launchd.cambios,
                                 [(orden, e) for e in (deteccion, omp) for orden in ("bootout", "bootstrap")])
                self.ocupados.clear()
                self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "actualizada"})
                self.assertIsNone(agentes_brida.reintentar(), "se relanzan una sola vez")

    def test_al_abrir_brida_tambien_se_ve_el_disco_nuevo(self):
        agentes_brida.asegurar()
        self.elegir(raices={"nvme": "/otro"})
        self.assertEqual(self.resultados(agentes_brida.asegurar()), {
            self.GESTOR: "actualizada", f"{NUEVA}.modelos-autodetectar": "actualizada",
            f"{NUEVA}.modelos-vigilante": "al_dia", f"{NUEVA}.modelos-reposo": "al_dia"})

    def test_actualizar_brida_relanza_los_gestores_una_vez_y_solo_si_nadie_los_usa(self):
        omp = f"{NUEVA}.omp-modelos"
        self.instalar(omp)
        agentes_brida.asegurar()
        shutil.rmtree(os.path.join(self.aplicaciones, "Brida.app"))
        os.makedirs(os.path.join(self.aplicaciones, "relleno"))   # que la carpeta nueva no herede el número de la antigua
        self.abrir_desde(self.aplicaciones)
        self.ocupados.add(8790)
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "aplazada", omp: "actualizada"})
        self.ocupados.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[self.GESTOR], "actualizada")
        self.assertIsNone(agentes_brida.reintentar(), "se relanzan una sola vez")

    def actualizar(self) -> None:
        """Otra Brida ocupa el sitio de la instalada: los plists siguen valiendo y los procesos son los de antes."""
        shutil.rmtree(os.path.join(self.aplicaciones, "Brida.app"))
        os.makedirs(os.path.join(self.aplicaciones, "relleno"), exist_ok=True)   # que no herede el número de la antigua
        self.abrir_desde(self.aplicaciones)

    def con_la_api_local(self) -> str:
        self.instalar(unificada_control.ETIQUETA, "/antes/bin/unificada")
        agentes_brida.asegurar()
        return unificada_control.ETIQUETA

    def test_actualizar_brida_relanza_la_api_local_cuando_descansa_el_gestor_al_que_reenvia(self):
        api = self.con_la_api_local()
        self.actualizar()
        self.ocupados.add(8790)
        self.launchd.cambios.clear()
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "aplazada", api: "aplazada"})
        self.assertEqual(self.launchd.cambios, [], "cortaría la respuesta en curso")
        self.ocupados.clear()
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "actualizada", api: "actualizada"})
        self.assertIsNone(agentes_brida.reintentar(), "se relanzan una sola vez")

    def test_un_gestor_con_una_herramienta_abierta_que_no_pide_nada_se_releva(self):
        agentes_brida.asegurar()
        self.actualizar()
        self.abiertos.add(8790)
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {self.GESTOR: "actualizada"})
        self.assertTrue(agentes_brida.retirar()["estado"] == "en_uso", "retirarlo sí deja sin modelo a la herramienta")

    def test_la_api_local_que_paro_la_persona_no_se_enciende(self):
        api = self.con_la_api_local()

        def parar() -> None:   # `unificada_control.parar`: la descarga y su plist se queda
            self.launchd("bootout", f"gui/1/{api}")

        def al_abrir() -> None:
            agentes_brida.asegurar()

        def al_actualizar() -> None:
            self.actualizar()
            agentes_brida.reintentar()

        def mientras_espera() -> None:
            self.launchd("bootstrap", "gui/1", self.ruta(api))
            self.actualizar()
            self.ocupados.add(8790)
            self.assertEqual(self.resultados(agentes_brida.asegurar())[api], "aplazada")
            parar()
            self.ocupados.clear()
            agentes_brida.reintentar()

        parar()
        for caso in (al_abrir, al_actualizar, mientras_espera):
            with self.subTest(caso.__name__):
                caso()
                self.assertNotIn(api, self.launchd.cargadas)
                self.assertEqual(agentes_brida.pendientes(), {})
        self.launchd("bootstrap", "gui/1", self.ruta(api))   # al iniciar sesión, launchd la carga
        self.actualizar()
        self.assertEqual(self.resultados(agentes_brida.reintentar())[api], "actualizada", "encendida, vuelve a relevarse")

    def test_la_api_local_parada_se_pone_al_dia_sin_encenderla(self):
        self.instalar(unificada_control.ETIQUETA, "/antes/bin/unificada", cargada=False)
        self.assertEqual(self.resultados(agentes_brida.asegurar())[unificada_control.ETIQUETA], "parada")
        self.assertTrue(self.leer(unificada_control.ETIQUETA)["ProgramArguments"][0].startswith(self.ordenes))
        self.assertNotIn(unificada_control.ETIQUETA, self.launchd.cargadas)

    def test_un_relevo_cortado_de_la_api_local_se_termina_aunque_el_gestor_este_ocupado_despues(self):
        api = self.con_la_api_local()
        self.actualizar()
        subir = agentes_brida._subir
        with mock.patch.object(agentes_brida, "_subir", lambda e: subir(e) if e != api else (_ for _ in ()).throw(
                KeyboardInterrupt)), self.assertRaises(KeyboardInterrupt):
            agentes_brida.asegurar()
        self.assertNotIn(api, self.launchd.cargadas)
        self.ocupados.add(8790)
        self.assertEqual(self.resultados(agentes_brida.reintentar())[api], "aplazada")
        self.ocupados.clear()
        self.assertEqual(self.resultados(agentes_brida.reintentar())[api], "actualizada")
        self.assertIn(api, self.launchd.cargadas)

    def test_una_api_local_que_macos_no_dejo_volver_a_cargar_se_enciende_al_abrir_brida(self):
        api = self.con_la_api_local()
        for ocupado in (False, True):
            with self.subTest(ocupado=ocupado):
                self.actualizar()
                self.launchd.rechaza.add(api)   # ni la nueva ni la vuelta atrás
                self.assertEqual(self.resultados(agentes_brida.reintentar())[api], "error")
                self.assertNotIn(api, self.launchd.cargadas)
                self.launchd.rechaza.clear()
                if ocupado:
                    self.ocupados.add(8790)
                    self.assertEqual(self.resultados(agentes_brida.asegurar())[api], "aplazada")
                    self.ocupados.clear()
                self.assertEqual(self.resultados(agentes_brida.asegurar())[api], "actualizada", "nadie la paró a propósito")
                self.assertIn(api, self.launchd.cargadas)

    def test_parar_la_api_local_tras_un_relevo_fallido_la_deja_parada(self):
        api = self.con_la_api_local()
        self.actualizar()
        with mock.patch.object(agentes_brida, "_subir", side_effect=agentes_brida.ErrorAgentes("bootstrap 5")):
            agentes_brida.reintentar()
        self.assertIn(api, self.launchd.cargadas, "ha vuelto la anterior")
        with mock.patch.multiple(unificada_control, _proceso_propio=lambda: {"pid": 7, "puerto": 8920, "origen": "arranque"},
                                 _launchctl=lambda orden, destino: self.launchd(orden, destino).returncode,
                                 _esperar_muerte=lambda *_: True, estado=dict):
            unificada_control.parar()
        agentes_brida.asegurar()
        self.assertNotIn(api, self.launchd.cargadas)

    def test_actualizar_brida_no_relanza_los_servicios_de_imagen(self):
        """Ya son el motor, sin código de Brida, y mientras cargan su puerto no escucha: parecerían libres."""
        with open(rutas.CATALOGO_IMAGEN, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"flujo": {"puerto": 8830}}}, f)
        self.instalar(f"{NUEVA}.imagen.flujo", "/antes/bin/mcode-servidor", "--servir-imagen", "flujo")
        agentes_brida.asegurar()
        self.actualizar()
        self.launchd.cambios.clear()
        agentes_brida.asegurar()
        self.assertEqual({etiqueta for _, etiqueta in self.launchd.cambios}, {self.GESTOR})
        self.assertEqual((agentes_brida.pendientes(), agentes_brida.estado()["estado"]), ({}, "ok"))

    def test_otros_ajustes_del_almacenamiento_no_relanzan_nada(self):
        self.elegir(troncal={"uuid": "A"}, retencion=1)
        agentes_brida.asegurar()
        self.elegir(troncal={"uuid": "A"}, retencion=2)
        self.assertIsNone(agentes_brida.reintentar())

    def test_lo_pendiente_de_un_servicio_que_ya_no_existe_se_olvida(self):
        agentes_brida.asegurar()
        agentes_brida._anotar(agentes_brida.ESPERA, f"{NUEVA}.imagen.borrada")
        self.assertEqual(self.resultados(agentes_brida.reintentar()), {})
        self.assertEqual((agentes_brida.pendientes(), agentes_brida.estado()["estado"]), ({}, "ok"))

    def test_la_carpeta_de_los_ajustes_existe_antes_de_vigilarla(self):
        agentes_brida.asegurar()
        self.assertIn(rutas.OVERRIDES, self.leer(f"{NUEVA}.modelos-autodetectar")["WatchPaths"])
        self.assertTrue(os.path.isdir(os.path.dirname(rutas.OVERRIDES)))


    def test_en_un_mac_limpio_la_deteccion_vigila_el_almacen_elegido(self):
        """Nadie la ha instalado antes: la crea Brida con las carpetas que eligió la persona y se carga sola."""
        elegido = os.path.join(self.base, "disco", "AI")
        hub = os.path.join(elegido, "huggingface", "hub")
        self.assertEqual(os.listdir(self.agentes), [])
        with mock.patch.object(rutas, "NVME", elegido), mock.patch.object(rutas, "HF_HUB", hub):
            agentes_brida.asegurar()
        tarea = self.launchd.cargadas[f"{NUEVA}.modelos-autodetectar"]
        self.assertEqual(tarea["WatchPaths"], [os.path.join(elegido, "models"), hub,
                                               os.path.join(rutas.H, ".config/modelos-locales/rutas.env"),
                                               rutas.OVERRIDES])
        self.assertTrue(tarea["ProgramArguments"][1].endswith("/modelos-sincronizar"))

    def test_la_vigilancia_del_llavero_de_versiones_anteriores_se_retira(self):
        """Su orden ya no existe y con `KeepAlive` launchd la relanzaría cada pocos segundos."""
        vieja, ajena = f"{ANTIGUA}.modelos-vigilante-llavero", f"{NUEVA}.modelos-vigilante-llavero"
        self.instalar(vieja, "/antes/bin/modelos-vigilante", "--vigilar-llavero")
        self.instalar(ajena, "/usr/bin/otra-cosa")
        self.assertEqual(self.resultados(agentes_brida.asegurar())[vieja], "retirada")
        self.assertNotIn(vieja, self.launchd.cargadas)
        self.assertFalse(os.path.exists(self.ruta(vieja)))
        self.assertIn(ajena, self.launchd.cargadas, "solo se retira la que lanza esa orden")
        self.assertNotIn(vieja, self.resultados(agentes_brida.asegurar()))


class TestAltaDeImagen(ConLaunchd):
    """El motor y su prueba se simulan; lo que se comprueba es el alta y su servicio."""

    def setUp(self):
        super().setUp()
        import motores_prueba
        self.generadas, self.escuchan = 0, set()
        self.archivo = os.path.join(self.base, "flujo.safetensors")
        with open(self.archivo, "wb") as f:
            f.write(b"\0" * 64)
        for objeto, nombre, valor in (
                (rutas, "exigir_nvme", lambda: None), (alta, "PENDIENTES", os.path.join(self.base, "pendientes.json")),
                (motores, "candidatos", lambda *_: [("sd-cpp", {"nombre": "motor"}, True)]),
                (motores, "binario", lambda _: "/motor"),
                (motores_prueba, "probar_imagen_spec", self.probar),
                (imagen.procesos, "escucha", lambda puerto: puerto in self.escuchan)):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def probar(self, *_):
        self.generadas += 1
        return "ok", "probado", 3.0

    def test_un_puerto_que_usa_otro_programa_se_salta(self):
        self.ocupados.add(imagen.PRIMER_PUERTO)
        self.escuchan.add(imagen.PRIMER_PUERTO)
        res = imagen.dar_de_alta(self.archivo, {"tipo": "archivo"}, ident="flujo")
        self.assertEqual((res["estado"], res["puerto"]), ("ok", imagen.PRIMER_PUERTO + 1))
        self.assertEqual(self.generadas, 1)

    def test_si_el_servicio_queda_en_uso_tras_la_prueba_no_se_anuncia_como_listo(self):
        with mock.patch.object(imagen, "escribir_servicio", return_value=None):
            res = imagen.dar_de_alta(self.archivo, {"tipo": "archivo"}, ident="flujo")
        self.assertEqual(res["estado"], "pendiente")
        self.assertIn("flujo", util.leer_json(alta.PENDIENTES))
        self.assertNotIn("flujo", imagen.catalogo())

    def test_con_el_puerto_en_uso_queda_pendiente_sin_generar_y_el_reintento_crea_el_servicio(self):
        self.ocupados.add(imagen.PRIMER_PUERTO)
        res = imagen.dar_de_alta(self.archivo, {"tipo": "archivo"}, ident="flujo")
        self.assertEqual(res["estado"], "pendiente")
        self.assertIn(str(imagen.PRIMER_PUERTO), res["detalle"])
        self.assertIn("flujo", util.leer_json(alta.PENDIENTES))
        self.assertNotIn("flujo", imagen.catalogo(), "sin servicio no se anuncia como listo")
        self.assertEqual([r["estado"] for r in alta.reintentar_pendientes()], ["pendiente"])
        self.assertEqual(self.generadas, 0, "cada reintento cargaría el modelo para nada")
        self.ocupados.clear()
        self.assertEqual([r["estado"] for r in alta.reintentar_pendientes()], ["ok"])
        self.assertEqual(self.generadas, 1)
        self.assertIn(f"{NUEVA}.imagen.flujo", self.launchd.cargadas)
        self.assertTrue(os.path.isfile(self.ruta(f"{NUEVA}.imagen.flujo")))
        self.assertEqual(util.leer_json(alta.PENDIENTES), {})
        self.assertIn("flujo", imagen.catalogo())


class TestRespondiendo(unittest.TestCase):
    """Lo que decide si relevar ahora corta a alguien, con un gestor de mentira que contesta `/health`."""

    def setUp(self):
        self.salud = {"en_vuelo": 0, "kv": {"activas": 0}, "sesiones": 3}
        self.preguntas = 0
        self.al_preguntar = lambda _vez: None
        prueba = self

        class Gestor(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                prueba.preguntas += 1
                prueba.al_preguntar(prueba.preguntas)
                cuerpo = json.dumps(prueba.salud).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        servidor = ThreadingHTTPServer(("127.0.0.1", puertos_prueba.rango().start + 5), Gestor)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        self.puerto = servidor.server_port
        for nombre, valor in (("QUIETO_S", 0.3), ("PASO_QUIETO_S", 0.02)):
            p = mock.patch.object(acceso_almacenamiento, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def test_el_relevo_espera_a_la_instancia_correcta_y_a_que_este_lista(self):
        from gestor_modelos import puertos_gestores

        def responder(vez):
            self.salud.update(status="cargando" if vez == 2 else "ok", instancia="omp" if vez == 1 else "mcode")

        self.al_preguntar = responder
        with mock.patch.object(puertos_gestores, "puerto", return_value=self.puerto):
            self.assertTrue(agentes_brida._esperar_gestor("mcode"))
        self.assertEqual(self.preguntas, 3)

    def test_una_herramienta_abierta_sin_peticiones_no_cuenta_pero_si_para_retirar(self):
        self.assertFalse(acceso_almacenamiento.respondiendo(self.puerto))
        self.assertGreater(self.preguntas, 3, "un solo vistazo no basta")
        self.assertTrue(acceso_almacenamiento.puerto_en_uso(self.puerto))

    def test_una_peticion_en_curso_o_que_llega_enseguida_cuenta(self):
        self.salud["en_vuelo"] = 1
        self.assertTrue(acceso_almacenamiento.respondiendo(self.puerto))
        self.salud["en_vuelo"], self.preguntas = 0, 0
        self.al_preguntar = lambda vez: self.salud.update(en_vuelo=int(vez >= 3))
        self.assertTrue(acceso_almacenamiento.respondiendo(self.puerto), "un agente encadena peticiones")

    def test_sin_nadie_escuchando_no_se_espera(self):
        with mock.patch.object(acceso_almacenamiento.time, "sleep", side_effect=AssertionError("no hay a quién esperar")):
            self.assertFalse(acceso_almacenamiento.respondiendo(puertos_prueba.rango().start + 6))


class TestServiciosInstalados(ConLaunchd):
    def test_los_servicios_de_imagen_y_la_api_local_pasan_a_la_app(self):
        with open(rutas.CATALOGO_IMAGEN, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"flujo": {"puerto": 8830}, "sin-servicio": {"puerto": 8831}}}, f)
        self.instalar(f"{NUEVA}.imagen.flujo", "/antes/bin/mcode-servidor", "--servir-imagen", "flujo")
        self.instalar(unificada_control.ETIQUETA, "/antes/bin/unificada")
        self.ocupados.add(8830)
        primera = self.resultados(agentes_brida.asegurar())
        self.assertEqual((primera[f"{NUEVA}.imagen.flujo"], primera[unificada_control.ETIQUETA]),
                         ("aplazada", "actualizada"))
        self.assertNotIn(f"{NUEVA}.imagen.sin-servicio", primera, "solo se pone al día lo instalado")
        self.ocupados.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[f"{NUEVA}.imagen.flujo"], "actualizada")
        for etiqueta in (f"{NUEVA}.imagen.flujo", unificada_control.ETIQUETA):
            self.assertTrue(any(x.startswith(self.ordenes) for x in self.launchd.cargadas[etiqueta]["ProgramArguments"]))
        self.assertNotIn("homebrew", str(self.launchd.cargadas[unificada_control.ETIQUETA]["EnvironmentVariables"]))

    def test_actualizar_la_api_local_no_le_quita_la_clave(self):
        """Quien actualiza no lleva en su entorno el servicio del llavero: tiene que salir del plist instalado."""
        self.instalar(unificada_control.ETIQUETA, "/antes/bin/unificada", "--gestor", "http://127.0.0.1:8999",
                      "--keychain-servicio", "servicio-de-prueba")
        with mock.patch.dict(os.environ):
            for variable in ("UNIFICADA_KEYCHAIN_SERVICIO", "UNIFICADA_GESTOR"):
                os.environ.pop(variable, None)
            self.assertEqual(self.resultados(agentes_brida.asegurar())[unificada_control.ETIQUETA], "actualizada")
        orden = self.leer(unificada_control.ETIQUETA)["ProgramArguments"]
        self.assertTrue(orden[0].startswith(self.ordenes))
        self.assertEqual(orden[orden.index("--keychain-servicio") + 1], "servicio-de-prueba")
        self.assertEqual(orden[orden.index("--gestor") + 1], "http://127.0.0.1:8999")

    def test_un_plist_ilegible_de_la_api_local_no_se_toca(self):
        with open(self.ruta(unificada_control.ETIQUETA), "w", encoding="utf-8") as f:
            f.write("<plist><dict>")
        self.assertNotIn(unificada_control.ETIQUETA, self.resultados(agentes_brida.asegurar()))

    def test_dar_de_alta_un_modelo_de_imagen_releva_su_servicio_antiguo_y_no_reinicia_el_que_ya_corre(self):
        self.instalar(f"{ANTIGUA}.imagen.flujo")
        self.assertEqual(imagen.escribir_servicio("flujo", 8830), self.ruta(f"{NUEVA}.imagen.flujo"))
        self.assertEqual(list(self.launchd.cargadas), [f"{NUEVA}.imagen.flujo"])
        self.assertEqual(os.listdir(self.agentes), [f"{NUEVA}.imagen.flujo.plist"])
        self.launchd.cambios.clear()
        imagen.escribir_servicio("flujo", 8830)
        self.assertEqual(self.launchd.cambios, [])
        self.launchd.rechaza.add(f"{NUEVA}.imagen.otro")
        with self.assertRaises(RuntimeError):
            imagen.escribir_servicio("otro", 8831)


class TestRetirada(ConLaunchd):
    def test_retirar_las_quita_y_no_vuelven_hasta_que_se_piden(self):
        agentes_brida.asegurar()
        self.instalar(f"{NUEVA}.modelo.chat")
        self.assertEqual(agentes_brida.retirar()["error"], None)
        self.assertEqual(os.listdir(self.agentes), [f"{NUEVA}.modelo.chat.plist"])
        self.assertEqual(agentes_brida.asegurar()["estado"], "retiradas")
        self.assertEqual(list(self.launchd.cargadas), [f"{NUEVA}.modelo.chat"])
        self.assertFalse(agentes_brida.estado()["activas"])
        self.assertEqual(agentes_brida.activar()["estado"], "ok")
        self.assertTrue(agentes_brida.estado()["activas"])
        self.assertIn(f"{NUEVA}.mcode-servidor", self.launchd.cargadas)

    def test_con_un_modelo_respondiendo_no_se_retira_nada_hasta_confirmarlo(self):
        agentes_brida.asegurar()
        archivos = sorted(os.listdir(self.agentes))
        self.ocupados.add(8790)
        self.launchd.cambios.clear()
        salida = agentes_brida.retirar()
        self.assertEqual((salida["estado"], salida["error"], salida["activas"]), ("en_uso", None, True))
        self.assertEqual(self.resultados(salida), {f"{NUEVA}.mcode-servidor": "en_uso"})
        self.assertEqual((self.launchd.cambios, sorted(os.listdir(self.agentes))), ([], archivos))
        self.assertEqual(agentes_brida.asegurar()["estado"], "ok", "no quedan marcadas como retiradas")
        self.assertEqual(agentes_brida.retirar(confirmado=True)["estado"], "ok")
        self.assertEqual(os.listdir(self.agentes), [])

    def test_desinstalar_pregunta_tambien_por_los_modelos_y_las_imagenes(self):
        agentes_brida.asegurar()
        with open(rutas.SERVICIOS, "w", encoding="utf-8") as f:
            json.dump({"chat": {"servicio": f"{NUEVA}.modelo.chat", "puerto": 8801}}, f)
        with open(rutas.CATALOGO_IMAGEN, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"flujo": {"puerto": 8830}}}, f)
        self.instalar(f"{NUEVA}.imagen.flujo")
        self.ocupados.update((8801, 8830))
        self.assertEqual(self.resultados(agentes_brida.retirar(todo=True)),
                         {f"{NUEVA}.imagen.flujo": "en_uso", f"{NUEVA}.modelo.chat": "en_uso"})
        self.assertEqual(agentes_brida.retirar()["estado"], "ok", "las tareas solas no detienen esos servicios")

    def test_al_instalar_brida_de_nuevo_tras_desinstalarla_las_tareas_vuelven(self):
        agentes_brida.asegurar()
        agentes_brida.retirar(todo=True)
        self.assertEqual(agentes_brida.asegurar()["estado"], "retiradas", "la Brida que se va a borrar no las repone")
        self.assertFalse(agentes_brida.estado()["activas"])
        app = os.path.join(self.aplicaciones, "Brida.app")
        os.rename(app, os.path.join(self.base, "papelera"))
        self.abrir_desde(self.aplicaciones)
        self.assertTrue(agentes_brida.estado()["activas"])
        self.assertEqual(agentes_brida.asegurar()["estado"], "ok")
        self.assertFalse(os.path.exists(agentes_brida._marca_retiradas()))
        self.assertIn(f"{NUEVA}.mcode-servidor", self.launchd.cargadas)

    def test_apagarlas_en_ajustes_sobrevive_a_una_actualizacion(self):
        agentes_brida.asegurar()
        agentes_brida.retirar()
        os.rename(os.path.join(self.aplicaciones, "Brida.app"), os.path.join(self.base, "papelera"))
        self.abrir_desde(self.aplicaciones)
        self.assertEqual(agentes_brida.asegurar()["estado"], "retiradas")

    def test_desinstalar_quita_todo_lo_de_brida_y_respeta_lo_ajeno(self):
        agentes_brida.asegurar()
        self.instalar(f"{NUEVA}.modelo.chat")
        self.instalar(f"{ANTIGUA}.modelo.otro", self.acceso, "/antes/bin/mcode-servidor", "--servir-modelo")
        self.instalar(f"{ANTIGUA}.ajena", "/usr/bin/true")
        self.instalar(unificada_control.ETIQUETA, "/antes/bin/unificada")
        self.instalar("com.otra.app", "/antes/bin/mcode-servidor")
        self.assertIsNone(agentes_brida.retirar(todo=True)["error"])
        self.assertEqual(sorted(self.launchd.cargadas), sorted([f"{ANTIGUA}.ajena", "com.otra.app"]))
        self.assertEqual(sorted(os.listdir(self.agentes)), sorted([f"{ANTIGUA}.ajena.plist", "com.otra.app.plist"]))

    def test_desinstalar_cierra_antes_la_red_local_y_si_no_puede_no_retira_nada(self):
        agentes_brida.asegurar()
        cargadas = dict(self.launchd.cargadas)
        fallo = {"codigo": "parar", "mensaje": "sigue abierta"}
        for respuesta in (mock.Mock(return_value={"abierta": True, "error": fallo}),
                          mock.Mock(return_value={"abierta": False, "error": fallo}), mock.Mock(side_effect=OSError)):
            with mock.patch.object(red_local, "cerrar", respuesta):
                salida = agentes_brida.retirar(todo=True)
            self.assertEqual((salida["estado"], salida["error"]["codigo"], self.launchd.cargadas), ("error", "parar", cargadas))
        self.assertTrue(agentes_brida.estado()["activas"])
        with mock.patch.object(red_local, "cerrar", return_value={"abierta": False, "error": None}) as cerrar:
            self.assertEqual(agentes_brida.retirar()["estado"], "ok")
            cerrar.assert_not_called()
            self.assertEqual(agentes_brida.retirar(todo=True)["estado"], "ok")
            cerrar.assert_called_once_with()

    def test_si_macos_no_suelta_una_tarea_se_dice_y_su_archivo_queda(self):
        agentes_brida.asegurar()
        etiqueta = f"{NUEVA}.mcode-servidor"
        original = self.launchd.__call__

        def terca(orden, destino, ruta=None):
            if orden == "bootout" and destino.endswith(etiqueta):
                return subprocess.CompletedProcess([orden], 5, "", "ocupada")
            return original(orden, destino, ruta)
        with mock.patch.object(agentes_brida, "_launchctl", terca):
            salida = agentes_brida.retirar()
        self.assertIn(etiqueta, salida["error"]["mensaje"])
        self.assertEqual(os.listdir(self.agentes), [etiqueta + ".plist"])


class TestVolverAtras(ConLaunchd):
    """Quien cancela la desinstalación, o apaga y enciende las tareas, se queda como estaba."""

    API = unificada_control.ETIQUETA
    HERRAMIENTAS = (f"{NUEVA}.omp-modelos", f"{NUEVA}.brida-red")

    def setUp(self):
        super().setUp()
        self.enlaces = [os.path.join(self.base, ".local", "bin", n) for n in ("mcode-servidor", "runtimes-locales")]
        os.makedirs(os.path.dirname(self.enlaces[0]))
        for enlace in self.enlaces:
            os.symlink(os.path.join(self.ordenes, os.path.basename(enlace)), enlace)
        for modulo in (gestor_antiguo, ordenes_antiguas):
            util.guardar_json(modulo._relevadas(), ["una-copia-que-repuso-la-persona"])
        p = mock.patch.object(tabla_procesos, "salida_ps", lambda *_, **__: "")
        p.start()
        self.addCleanup(p.stop)
        self.imagenes("flujo")
        for etiqueta in (*self.HERRAMIENTAS, f"{NUEVA}.imagen.flujo", f"{NUEVA}.modelo.chat"):
            self.instalar(etiqueta)
        self.instalar(self.API, "/antes/bin/unificada", "--keychain-servicio", "mi-clave")
        agentes_brida.asegurar()

    def imagenes(self, *idents: str) -> None:
        with open(rutas.CATALOGO_IMAGEN, "w", encoding="utf-8") as f:
            json.dump({"modelos": {i: {"puerto": 8830} for i in idents}}, f)

    def todo(self) -> dict:
        """Lo que hay en launchd, en sus archivos y en las órdenes personales."""
        return {"cargadas": dict(self.launchd.cargadas),
                "archivos": {e.removesuffix(".plist"): self.leer(e.removesuffix(".plist")) for e in os.listdir(self.agentes)},
                "enlaces": {e: os.path.lexists(e) and os.readlink(e) for e in self.enlaces},
                "relevadas": [util.leer_json(m._relevadas()) for m in (gestor_antiguo, ordenes_antiguas)]}

    def comprobar(self, antes: dict) -> None:
        self.assertEqual(self.todo(), antes)
        self.assertEqual((agentes_brida.pendientes(), agentes_brida.estado()["estado"]), ({}, "ok"))
        self.assertFalse(os.path.exists(agentes_brida._ruta_por_reponer()))
        self.assertIsNone(agentes_brida.reintentar(), "no queda nada por hacer")

    def test_cancelar_la_desinstalacion_lo_deja_todo_como_estaba(self):
        antes = self.todo()
        self.assertIsNone(agentes_brida.retirar(todo=True)["error"])
        self.assertEqual((self.launchd.cargadas, os.listdir(self.agentes)), ({}, []))
        self.assertFalse(any(map(os.path.lexists, self.enlaces)))
        self.assertEqual(agentes_brida.activar()["estado"], "ok")
        self.comprobar(antes)

    def test_apagar_y_encender_las_tareas_lo_deja_todo_como_estaba(self):
        antes = self.todo()
        agentes_brida.retirar()
        self.assertFalse(set(self.HERRAMIENTAS) & self.launchd.cargadas.keys())
        self.assertEqual(agentes_brida.activar()["estado"], "ok")
        self.comprobar(antes)

    def test_apagarlas_y_luego_preparar_la_desinstalacion_no_pierde_lo_primero(self):
        antes = self.todo()
        agentes_brida.retirar()
        agentes_brida.retirar(todo=True)
        agentes_brida.retirar(todo=True)
        agentes_brida.activar()
        self.comprobar(antes)

    def test_lo_que_estaba_parado_vuelve_parado(self):
        self.launchd("bootout", f"gui/1/{self.API}")
        omp = self.HERRAMIENTAS[0]
        self.launchd("bootout", f"gui/1/{omp}")
        rutas.marcar_parada_deliberada(omp)
        antes = self.todo()
        agentes_brida.retirar(todo=True)
        agentes_brida.activar()
        self.comprobar(antes)

    def test_lo_que_macos_no_deja_reponer_se_dice_y_vuelve_solo_despues(self):
        antes = self.todo()
        agentes_brida.retirar(todo=True)
        chat = f"{NUEVA}.modelo.chat"
        self.launchd.rechaza.add(chat)
        salida = agentes_brida.activar()
        self.assertIn(chat, salida["error"]["mensaje"])
        self.assertEqual(agentes_brida.estado()["estado"], "pendiente", "falta algo: no está bien")
        self.launchd.rechaza.clear()
        agentes_brida.reintentar()
        self.comprobar(antes)

    def test_un_enlace_que_no_se_puede_reponer_no_pasa_por_bien(self):
        antes = self.todo()
        agentes_brida.retirar(todo=True)
        with mock.patch.object(gestor_antiguo, "_enlazar", side_effect=PermissionError):
            self.assertEqual(agentes_brida.activar()["estado"], "pendiente")
            self.assertEqual(agentes_brida.estado()["estado"], "pendiente")
        agentes_brida.reintentar()
        self.comprobar(antes)

    def test_si_algo_lo_corta_a_medias_se_termina_en_la_pasada_siguiente(self):
        antes = self.todo()
        agentes_brida.retirar(todo=True)
        with mock.patch.object(gestor_antiguo, "reponer", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            agentes_brida.activar()
        agentes_brida.reponer()   # la barra, que también repone al vigilante
        self.comprobar(antes)

    def test_lo_que_la_persona_decide_entretanto_manda(self):
        agentes_brida.retirar(todo=True)
        self.imagenes()   # borra el modelo
        with mock.patch.object(unificada_control, "_launchctl", lambda *_: 0):   # y apaga «Arrancar al iniciar sesión»
            unificada_control.arranque_confirmar(False, unificada_control._huella(False))
        os.symlink("/lo/mio", self.enlaces[0])
        agentes_brida.activar()
        self.assertFalse({self.API, f"{NUEVA}.imagen.flujo"} & {*self.launchd.cargadas, *self.todo()["archivos"]})
        self.assertEqual(os.readlink(self.enlaces[0]), "/lo/mio")
        self.assertEqual(agentes_brida.estado()["estado"], "ok")

    def test_la_brida_que_se_instala_despues_tambien_lo_recupera_con_sus_ordenes(self):
        antes = self.todo()
        agentes_brida.retirar(todo=True)
        os.rename(os.path.join(self.aplicaciones, "Brida.app"), os.path.join(self.base, "papelera"))
        self.abrir_desde(self.aplicaciones)
        self.assertEqual(agentes_brida.asegurar()["estado"], "ok")
        self.assertEqual(self.todo(), {**antes, "relevadas": [None, None]}, "las copias de una anterior son nuevas para ella")


class TestOrden(unittest.TestCase):
    def test_solo_acepta_las_formas_del_contrato(self):
        with mock.patch.multiple(agentes_brida, estado=lambda: "e", asegurar=lambda: "a", reponer=lambda: "p", activar=lambda: "v",
                                 retirar=lambda todo=False, confirmado=False: f"r{todo}{confirmado}"):
            for argv, esperado in ((["estado"], "e"), (["asegurar"], "a"), (["reponer"], "p"),
                                   (["activar"], "v"), (["retirar"], "rFalseFalse"), (["desinstalar"], "rTrueFalse"),
                                   (["retirar", "--confirmado"], "rFalseTrue"),
                                   (["desinstalar", "--confirmado"], "rTrueTrue")):
                self.assertEqual(agentes_brida.despachar(["agentes", *argv, "--json"]), esperado)
            for argv in ([], ["estado"], ["retirar", "--json", "--todo"], ["desinstalar"],
                         ["asegurar", "--confirmado", "--json"], ["otra", "--json"]):
                with self.assertRaises(ValueError):
                    agentes_brida.despachar(["agentes", *argv])


if __name__ == "__main__":
    unittest.main()
