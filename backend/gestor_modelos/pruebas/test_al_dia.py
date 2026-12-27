"""Brida se mantiene al día sola: los motores y las piezas con mantenedor propio, sus vueltas atrás, Recomendados y que
ninguna tarea periódica se quede sin quien la lance.

Todo corre en un subproceso con `GESTOR_PRUEBA` y un HOME propio. Los mantenedores de la pasada son guiones de mentira que
cambian el enlace `actual` como los de verdad; sus propias vueltas atrás se prueban con el guion real y la red, la
compilación y el modelo doblados.
"""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import inspect
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _origen, entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

BIN = Path(os.environ.get("AL_DIA_BIN_REAL") or entorno.binarios(LIB))
VIEJA, NUEVA, PUBLICADA = "1.0.0", "2.0.0", "2026-12-01T00:00:00Z"
MOTORES = ("splash", "llamacpp", "mlx-serve", "qwegn", "strata", "megakernel", "nanoattention")
PIEZAS = ("node", "node24", "uv", "bun", "github-mcp-server")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        base = tempfile.mkdtemp(prefix="gestor-aldia-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, base, ignore_errors=True)
        casa, nvme, ordenes = (os.path.join(base, n) for n in ("home", "nvme", "ordenes"))
        for carpeta in (casa, nvme, ordenes):
            os.makedirs(carpeta)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_al_dia"],
            cwd=LIB, capture_output=True, text=True, timeout=300,
            env={**os.environ, "HOME": casa, "GESTOR_PRUEBA": base, "GESTOR_PRUEBA_RAIZ": nvme, "GESTOR_BIN": ordenes,
                 "AL_DIA_BIN_REAL": str(BIN), "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-6000:])
        corridas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertTrue(corridas and int(corridas.group(1)) > 20, r.stderr[-2000:])
        print(f"INTERNO: {corridas.group(0)}")


@unittest.skipUnless(INTERNO, "solo dentro del subproceso aislado")
class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones_elemento, mantenedores, motores, motores_prueba, motores_reconciliar
        self.ae, self.man, self.motores, self.mp = actualizaciones_elemento, mantenedores, motores, motores_prueba
        self.reconciliar = motores_reconciliar
        self.casa = os.path.expanduser("~")
        self.assertTrue(rutas.aislado())
        self.assertTrue(os.path.realpath(self.casa).startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"])))
        self.ordenes = os.environ["GESTOR_BIN"]
        for ruta in (f"{self.casa}/AI", f"{self.casa}/.local", f"{self.casa}/.minimax", rutas.RUNTIMES,
                     rutas.RUNTIMES_DEDICADOS, rutas.ESTADO, self.ordenes):
            shutil.rmtree(ruta, ignore_errors=True)
        from gestor_modelos import motores_desinstalados
        for archivo in (motores.MALOS, motores.MARCADOR_VETOS, motores.INSTALADOS, motores_desinstalados.ARCHIVO,
                        rutas.REGISTRO_RUNTIMES_LOCALES, motores_prueba.ESTADO, self.ae._ruta_registro()):
            self.assertTrue(os.path.realpath(archivo).startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"])), archivo)
            with contextlib.suppress(FileNotFoundError):
                os.unlink(archivo)
        for ruta in (rutas.ESTADO, self.ordenes, f"{self.casa}/.local/bin"):
            os.makedirs(ruta, exist_ok=True)
        self.bitacora = os.path.join(self.ordenes, "bitacora")
        self.parchear(self.reconciliar, "_autorizar_con_operador", lambda que: (self.firmas.append(que) or True, None))
        self.hay_sitio = self.man.hay_sitio
        self.parchear(self.man, "hay_sitio", lambda: (True, ""))
        self.firmas: list[dict] = []

    def parchear(self, *args, **kwargs):
        p = parches_motores.parchear(*args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    # ── un Mac con motores puestos y mantenedores de mentira ──
    def raiz(self, ident: str) -> str:
        from gestor_modelos import actualizador_verificable
        if ident in PIEZAS:
            return os.path.join(rutas.RUNTIMES_LOCALES, ident)
        return actualizador_verificable.raiz_de(ident)

    def version(self, ident: str) -> str | None:
        return self.ae._links_runtime(ident)["actual"] if ident in PIEZAS else self.man.version_en_disco(ident)

    def poner(self, ident: str, version: str = VIEJA) -> None:
        """Deja instalada esa versión, con su ejecutable."""
        if ident == "strata":
            programa = Path(self.casa, ".local/bin/strata")
            programa.write_text("#!/bin/sh\n")
            programa.chmod(0o755)
            self.mp.anotar_estado("strata", instalada=version)
            return self.envejecer(ident)
        raiz = self.raiz(ident)
        if ident in PIEZAS:
            ejecutable = os.path.join(raiz, version, ident)
        else:
            binario = self.motores.ruta_registro(self.motores.registro()[ident]["binario"])
            ejecutable = binario.replace("/actual/", f"/{version}/")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        Path(ejecutable).write_text(f"#!/bin/sh\necho {version}\n")
        os.chmod(ejecutable, 0o755)
        self.enlazar(raiz, version)
        _origen.escribir(os.path.join(raiz, version))
        return None

    @staticmethod
    def enlazar(raiz: str, version: str) -> None:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(os.path.join(raiz, "actual"))
        os.symlink(version, os.path.join(raiz, "actual"))

    def envejecer(self, ident: str) -> None:
        """La última vez que se miró fue ayer."""
        from gestor_modelos import util
        datos = util.leer_json(self.mp.ESTADO, {})
        datos.setdefault(ident, {})["comprobado"] = "2026-01-01 00:00:00"
        util.guardar_json(self.mp.ESTADO, datos)

    def orden(self, nombre: str, codigo: int = 0, dice: str = "hecho", hace: str = "") -> None:
        """Un mantenedor de mentira: apunta con qué lo llamaron, hace `hace` y sale con `codigo`."""
        guion = Path(self.ordenes, nombre)
        guion.write_text(f"#!/bin/sh\necho {nombre} \"$@\" >> '{self.bitacora}'\n{hace}\necho '{dice}'\nexit {codigo}\n")
        guion.chmod(0o755)

    def todas_las_ordenes(self, **opciones) -> None:
        for mantenedor in self.man.MOTORES.values():
            self.orden(mantenedor.orden[0], **opciones)
        self.orden(self.man.REGISTRADOR[0])

    def que_actualiza(self, ident: str) -> str:
        """Las líneas con las que su mantenedor pasa a la versión nueva."""
        if ident == "strata":
            return (f"/usr/bin/sed -i '' 's/\"instalada\": \"{VIEJA}\"/\"instalada\": \"{NUEVA}\"/' '{self.mp.ESTADO}'")
        raiz = self.raiz(ident)
        return f"cp -R '{raiz}/{VIEJA}' '{raiz}/{NUEVA}' 2>/dev/null; sed -i '' 's/{VIEJA}/{NUEVA}/' '{raiz}/{NUEVA}/ORIGEN.txt'; ln -sfn {NUEVA} '{raiz}/actual'"

    def lanzadas(self) -> list[str]:
        with contextlib.suppress(FileNotFoundError):
            return Path(self.bitacora).read_text().splitlines()
        return []

    def pasada(self, categoria: str | None = None, **colaboradores) -> dict:
        """La orden que lanza el vigilante, sin red: los motores del registro y los nodos no están en este Mac."""
        base = {"descubrir_mlx": lambda: [], "pypi_mlx": dict, "estado_mlx": dict,
                "fuente_externa": lambda ident, m: {"publicada": NUEVA}}
        return self.ae.automatico(ocioso=True, categoria=categoria, colaboradores={**base, **colaboradores})

    @staticmethod
    def de(resumen: dict, elemento: str) -> tuple[str | None, dict]:
        for lista, filas in resumen.items():
            for fila in filas if isinstance(filas, list) else []:
                if fila.get("elemento") == elemento:
                    return lista, fila
        return None, {}


class Motores(Base):
    """Uno a uno, los siete que antes solo ponía al día un botón."""

    def setUp(self):
        super().setUp()
        self.parchear(self.man, "_nanoattention", self.nanoattention_simple)

    def nanoattention_simple(self, lanzar, version, _sitio):
        """Su comprobación con un modelo se prueba aparte, en `Nanoattention`."""
        antes = version("nanoattention")
        codigo, detalle = lanzar(self.man.MOTORES["nanoattention"].orden)
        return self.man._veredicto(codigo, detalle, antes, version("nanoattention"))

    def cada_uno(self, prueba) -> None:
        for ident in MOTORES:
            with self.subTest(ident):
                self.setUp()
                self.todas_las_ordenes()
                self.poner(ident)
                prueba(ident, self.man.MOTORES[ident].orden)

    def test_la_tabla_cubre_todos_los_motores_con_mantenedor_propio(self):
        propios = {i for i, m in self.motores.registro().items() if m.get("gestion") == "actualizador"}
        self.assertEqual(propios, set(self.man.MOTORES))
        self.assertEqual({i for i in propios if self.motores.motivo_sin_automatico(i)} if self.todas_las_ordenes() is None
                         else None, set())
        for ident, m in self.man.MOTORES.items():
            self.assertNotIn("--manual", m.orden, f"{ident}: la pasada no puede saltarse lo que decidió la persona")

    def test_se_actualiza(self):
        def prueba(ident, orden):
            self.orden(orden[0], hace=self.que_actualiza(ident))
            lista, fila = self.de(self.pasada("motor"), f"motor:{ident}")
            self.assertEqual((lista, fila.get("de"), fila.get("a")), ("aplicados", VIEJA, NUEVA), fila)
            self.assertEqual(self.lanzadas(), [" ".join(orden)])
            self.assertEqual(self.ae._leer()["comprobado"][f"motor:{ident}"]["estado"], "al_dia")
        self.cada_uno(prueba)

    def test_si_falla_sigue_la_anterior_y_se_dice(self):
        def prueba(ident, orden):
            self.orden(orden[0], codigo=1, dice=f"{NUEVA} no pasa la prueba")
            lista, fila = self.de(self.pasada("motor"), f"motor:{ident}")
            self.assertEqual((lista, fila.get("a")), ("fallidos", VIEJA), fila)
            self.assertIn("no pasa la prueba", fila["motivo"])
            self.assertEqual(self.version(ident), VIEJA)
        self.cada_uno(prueba)

    def test_sin_poder_probarla_se_aplaza(self):
        def prueba(ident, orden):
            self.orden(orden[0], codigo=75, dice="hay modelos cargados")
            self.assertEqual(self.de(self.pasada("motor"), f"motor:{ident}")[0], "aplazados")
        self.cada_uno(prueba)

    def test_un_cero_sin_cambio_no_es_una_actualizacion(self):
        def prueba(ident, _):
            self.assertEqual(self.de(self.pasada("motor"), f"motor:{ident}")[0], "revisados")
        self.cada_uno(prueba)

    def test_fijado_o_desactivado_no_se_lanza(self):
        def prueba(ident, _):
            self.ae.canal({"elemento": f"motor:{ident}", "canal": "fijado", "fijada": VIEJA})
            self.assertEqual(self.de(self.pasada("motor"), f"motor:{ident}")[0], "omitidos")
            self.ae.canal({"elemento": f"motor:{ident}", "canal": "estable", "automatico": False})
            self.assertEqual(self.de(self.pasada("motor"), f"motor:{ident}")[0], "omitidos")
            self.assertEqual(self.lanzadas(), [])
        self.cada_uno(prueba)

    def test_llamacpp_y_mlx_serve_se_fijan_desde_cualquiera_de_sus_dos_fichas(self):
        for ident in ("llamacpp", "mlx-serve"):
            with self.subTest(ident):
                self.setUp()
                self.todas_las_ordenes()
                self.poner(ident)
                self.ae.canal({"elemento": f"runtime:bin/{ident}", "canal": "fijado", "fijada": VIEJA})
                self.pasada()
                self.assertEqual([x for x in self.lanzadas() if ident in x], [])

    def test_en_uso_espera(self):
        def prueba(ident, _):
            if ident in self.motores.SIN_FRENOS:   # su versión nueva convive con la que esté en marcha
                return
            r = self.pasada("motor", motor_en_uso=lambda i: True)
            self.assertEqual(self.de(r, f"motor:{ident}")[0], "aplazados")
            self.assertEqual(self.lanzadas(), [])
        self.cada_uno(prueba)

    def test_en_uso_se_ve_en_los_procesos(self):
        self.todas_las_ordenes()
        self.poner("qwegn")
        programa = Path(self.raiz("qwegn"), VIEJA, "qwg")
        programa.write_text("#!/bin/sh\nwhile :; do sleep 1; done\n")
        proceso = subprocess.Popen(["/bin/sh", str(programa)])
        self.addCleanup(proceso.wait)
        self.addCleanup(proceso.kill)
        self.assertEqual(self.de(self.pasada("motor"), "motor:qwegn")[0], "aplazados")

    def test_desinstalado_o_que_no_esta_no_se_instala(self):
        from gestor_modelos import motores_desinstalados
        self.todas_las_ordenes()
        self.pasada()
        self.assertEqual(self.lanzadas(), ["motores-registro-actualizar"], "nada instalado: nada que mantener")
        self.poner("qwegn")
        motores_desinstalados.anotar("qwegn", estado=motores_desinstalados.HECHO)
        self.pasada("motor")
        self.assertEqual(self.lanzadas(), ["motores-registro-actualizar"])

    def test_no_se_repite_lo_que_otro_acaba_de_mirar(self):
        """El mantenedor deja la marca al terminar, lo lance Brida, el botón o un guion de la persona."""
        self.todas_las_ordenes()
        self.poner("qwegn")
        self.poner("llamacpp")
        self.mp.anotar_estado("qwegn", resultado="al día")
        Path(rutas.REGISTRO_RUNTIMES_LOCALES).parent.mkdir(parents=True, exist_ok=True)
        Path(rutas.REGISTRO_RUNTIMES_LOCALES).write_text(json.dumps({"comprobados": {"llamacpp": time.time() - 60}}))
        self.pasada("motor")
        self.assertEqual(self.lanzadas(), [])

    def test_si_el_mac_deja_de_estar_libre_se_para(self):
        self.todas_las_ordenes()
        self.poner("llamacpp")
        self.poner("qwegn")
        turnos = iter([(True, ""), (False, "hay modelos respondiendo")])
        r = self.pasada("motor", hay_sitio=lambda: next(turnos))
        self.assertEqual(self.lanzadas(), ["runtimes-locales --forzar --solo llamacpp"])
        self.assertEqual(self.de(r, "motor:qwegn"), ("aplazados", {"elemento": "motor:qwegn", "motivo": "hay modelos respondiendo"}))

    def reintentos(self, ahora: float) -> list:
        lanzadas: list = []
        with mock.patch.object(self.ae, "_momento_arranque", lambda: 0.0):
            self.ae.quizas_actualizar(True, ahora=ahora, lanzar=lambda orden, **_: lanzadas.append(orden))
        return lanzadas

    def test_lo_aplazado_se_reintenta_solo_en_cuanto_se_puede(self):
        """Antes esperaba a la pasada siguiente, seis horas después, que podía volver a coincidir con un modelo en uso."""
        self.todas_las_ordenes()
        self.poner("llamacpp")
        self.poner("qwegn")
        ahora = time.time()
        reg = self.ae._leer()
        reg["pasada_motores"] = reg["pasada_completa"] = ahora
        self.ae._guardar(reg)
        self.pasada("motor", hay_sitio=lambda: (False, "hay modelos respondiendo"))
        self.assertEqual(self.lanzadas(), [])
        self.assertEqual(self.ae._leer()["reintento"]["elementos"], ["motor:llamacpp", "motor:qwegn"], "también el que no llegó a su turno")
        self.assertEqual(self.reintentos(ahora + 60), [])
        orden, = self.reintentos(ahora + 16 * 60)
        self.assertEqual(orden[-3:], ["automatico", "--aplicar", "--reintento"])
        self.assertEqual(self.reintentos(ahora + 17 * 60), [], "uno cada vez")
        base = {"descubrir_mlx": lambda: [], "pypi_mlx": dict, "estado_mlx": dict,
                "fuente_externa": mock.Mock(side_effect=AssertionError("no se vuelve a preguntar qué hay publicado"))}
        self.ae.automatico(ocioso=True, reintento=True, colaboradores=base)
        self.assertEqual(self.lanzadas(), ["runtimes-locales --forzar --solo llamacpp", "qwegn-actualizar"])
        self.assertNotIn("reintento", self.ae._leer())
        self.assertEqual(self.reintentos(ahora + 5 * 3600), [])

    def test_lo_que_sigue_sin_poder_ser_se_espacia_sin_dejarlo(self):
        ahora = time.time()
        for veces, minutos in ((1, 15), (2, 30), (3, 60), (40, 60)):
            reg = {"reintento": {"elementos": ["motor:qwegn"], "veces": veces, "en": ahora}}
            self.assertFalse(self.ae._toca_reintento(reg, ahora + minutos * 60 - 5), veces)
            self.assertTrue(self.ae._toca_reintento(reg, ahora + minutos * 60 + 5), veces)

    def test_que_otro_no_pudiera_probarla_no_cuenta_como_mirada(self):
        self.todas_las_ordenes()
        self.poner("qwegn")
        self.mp.anotar_estado("qwegn", resultado=f"{NUEVA} lista, pendiente de prueba (hay modelos cargados)")
        self.pasada("motor")
        self.assertEqual(self.lanzadas(), ["qwegn-actualizar"])

    def test_sin_firmador_queda_pendiente_y_la_ficha_lo_dice(self):
        self.todas_las_ordenes()
        self.poner("qwegn")
        self.parchear(self.reconciliar, "_autorizar_con_operador", lambda que: (False, "falta el firmador"))
        self.assertEqual(self.de(self.pasada("motor"), "motor:qwegn")[0], "pendientes")
        self.assertEqual(self.lanzadas(), [])

    def test_la_ficha_no_pide_activar_lo_que_ya_es_automatico(self):
        from gestor_modelos import firmas_auto
        self.todas_las_ordenes()
        self.poner("qwegn")
        for hay, estado in ((True, "autorizada"), (False, "sin_autorizacion")):
            with mock.patch.object(firmas_auto, "disponible", lambda h=hay: h):
                ficha = next(e for e in self.ae.elementos(categoria="motor")["elementos"] if e["id"] == "motor:qwegn")
                self.assertEqual(ficha["autorizacion"]["estado"], estado)
        self.assertEqual(self.firmas, [], "mirar la ficha no firma nada")

    def test_sin_disco_se_aplaza_y_no_se_lanza_nada(self):
        """Basta lo que ocupa cada uno y un margen: pedir 150 GB libres dejaría fuera a casi todos los Mac."""
        gib = 1024 ** 3
        self.todas_las_ordenes()
        self.poner("qwegn")
        self.poner("uv")
        for libre, lista in ((5 * gib, "aplazados"), (12 * gib, "revisados")):
            with self.subTest(libre=libre), \
                    mock.patch("gestor_modelos.espacio.shutil.disk_usage", lambda r, libre=libre: SimpleNamespace(free=libre)):
                self.assertEqual(self.de(self.pasada("motor"), "motor:qwegn")[0], lista)
                self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], lista)
                self.assertEqual(self.lanzadas(), [] if lista == "aplazados" else
                                 ["qwegn-actualizar", "runtimes-locales --solo uv --forzar"])

    def test_un_motor_del_registro_sin_disco_se_aplaza_antes_de_guardar_nada(self):
        from gestor_modelos import generar
        reg = {"comprobado": {"motor:sd-cpp": {"info": {"version": "v2.0", "tam": 9 * 1024 ** 3}}}, "canales": {}}
        col = {**self.ae._colaboradores(), "instalar_motor": mock.Mock(side_effect=AssertionError("no cabe"))}
        with mock.patch("gestor_modelos.espacio.shutil.disk_usage", lambda r: SimpleNamespace(free=15 * 1024 ** 3)), \
                mock.patch.object(generar, "motor_ocupado", lambda i: False):
            fila = self.ae._aplicar_auto({"id": "motor:sd-cpp", "instalada": "v1.0"}, reg, col, time.time())
        self.assertEqual(fila["estado"], "aplazado", fila)
        self.assertEqual(self.ae._leer()["snapshots"], {})

    def test_un_mac_pequeno_tambien_se_actualiza(self):
        """La mayoría se prueba sin cargar un modelo: pedir memoria libre dejaría fuera a los de 8 y 16 GB."""
        from gestor_modelos import generar, procesos
        with mock.patch.object(self.mp, "nadie_trabajando", lambda: (True, "")), \
                mock.patch.object(generar, "en_uso", lambda **k: []), \
                mock.patch.object(procesos, "ram_total_gib", lambda: 8), mock.patch.object(procesos, "wired_gib", lambda: 6):
            for presion, libre in ((None, True), (1, True), (2, True), (4, False)):
                with mock.patch.object(procesos, "presion_memoria", lambda p=presion: p):
                    self.assertEqual(self.hay_sitio()[0], libre, presion)
        with mock.patch.object(self.mp, "nadie_trabajando", lambda: (False, "hay modelos respondiendo")):
            self.assertEqual(self.hay_sitio(), (False, "hay modelos respondiendo"))

    def test_en_seco_no_lanza_ni_firma(self):
        self.todas_las_ordenes()
        self.poner("qwegn")
        self.ae.automatico(ocioso=True, aplicar_cambios=False, categoria="motor")
        self.assertEqual((self.lanzadas(), self.firmas), ([], []))


class Piezas(Base):
    def setUp(self):
        super().setUp()
        self.todas_las_ordenes()

    def test_la_tabla_es_la_de_runtimes_locales(self):
        guion = cargar("runtimes-locales", self.casa)
        self.assertEqual(set(guion.RUNTIMES), {*self.man.PIEZAS, "llamacpp", "mlx-serve"})

    def test_la_pasada_mira_donde_escribe_su_mantenedor(self):
        """Con la biblioteca en otra carpeta, los motores del registro van allí y las piezas se quedan en la personal."""
        guion = cargar("runtimes-locales", self.casa)
        self.assertEqual((guion.RAIZ, guion.ESTADO), (rutas.RUNTIMES_LOCALES, rutas.REGISTRO_RUNTIMES_LOCALES))
        self.assertEqual(self.ae._links_runtime("uv")["base"], os.path.join(guion.RAIZ, "uv"))
        casa = os.path.join(self.casa, "otra")
        biblioteca = os.path.join(casa, "Brida", "AI")
        os.makedirs(biblioteca)
        orden = ("import sys; sys.path.insert(0, sys.argv[1]); from gestor_modelos import rutas; "
                 "rutas._aplicar_raices({**rutas._RAICES, 'nvme': sys.argv[2], 'runtimes': sys.argv[2] + '/runtimes'}); "
                 "print(rutas.RUNTIMES, rutas.RUNTIMES_LOCALES, rutas.REGISTRO_RUNTIMES_LOCALES, sep='\\n')")
        sin_aislar = {k: v for k, v in os.environ.items() if not k.startswith("GESTOR_")}
        r = subprocess.run([sys.executable, "-B", "-c", orden, LIB, biblioteca], capture_output=True, text=True,
                           env={**sin_aislar, "HOME": casa})
        self.assertEqual(r.stdout.splitlines(), [f"{biblioteca}/runtimes", f"{casa}/AI/runtimes",
                                                 f"{casa}/.minimax/runtimes-locales.json"], r.stderr[-800:])

    def test_cada_pieza_se_actualiza_sola_y_solo_las_que_hay(self):
        for nombre in PIEZAS:
            with self.subTest(nombre):
                self.setUp()
                self.poner(nombre)
                self.orden("runtimes-locales", hace=self.que_actualiza(nombre))
                lista, fila = self.de(self.pasada("runtime"), f"runtime:bin/{nombre}")
                self.assertEqual((lista, fila.get("a")), ("aplicados", NUEVA), fila)
                self.assertEqual(self.lanzadas(), [f"runtimes-locales --solo {nombre} --forzar"])
                self.assertEqual(self.firmas, [{"pieza": nombre}])

    def test_si_la_nueva_no_arranca_vuelve_la_anterior(self):
        self.poner("uv")
        rota = f"{self.que_actualiza('uv')}; printf '#!/bin/sh\\nexit 1\\n' > '{self.raiz('uv')}/{NUEVA}/uv'"
        self.orden("runtimes-locales", hace=rota)
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], "fallidos")
        self.assertEqual(self.version("uv"), VIEJA)

    def test_sin_autorizacion_no_se_lanza(self):
        self.poner("uv")
        self.parchear(self.reconciliar, "_autorizar_con_operador", lambda que: (False, "falta el firmador"))
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], "pendientes")
        self.assertEqual(self.lanzadas(), [])

    def test_fijada_o_desactivada_no_se_toca(self):
        self.poner("uv")
        self.ae.canal({"elemento": "runtime:bin/uv", "canal": "fijado", "fijada": VIEJA})
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], "omitidos")
        self.ae.canal({"elemento": "runtime:bin/uv", "canal": "estable", "automatico": False})
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], "omitidos")
        self.assertEqual(self.lanzadas(), [])

    def test_sin_cambios_no_llena_el_historial(self):
        self.poner("uv")
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/uv")[0], "revisados")
        self.assertEqual(self.ae._leer()["snapshots"], {})
        self.assertFalse(os.path.isdir(self.ae._dir_snapshots()) and os.listdir(self.ae._dir_snapshots()))


def otra_version(raiz: str | Path, version: str) -> str:
    """Una copia de la que hay puesta, con el origen que le corresponde: lo que deja un mantenedor al instalar otra."""
    destino = os.path.join(raiz, version)
    shutil.copytree(os.path.join(raiz, VIEJA), destino, dirs_exist_ok=True)
    _origen.escribir(destino)
    return destino


def cargar(nombre: str, casa: str):
    """El guion real de `bin/` como módulo."""
    os.makedirs(os.path.join(casa, ".minimax"), exist_ok=True)
    cargador = importlib.machinery.SourceFileLoader(nombre.replace("-", "_"), str(BIN / nombre))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    with mock.patch.object(sys, "path", list(sys.path)), mock.patch.object(sys, "argv", [nombre]):
        cargador.exec_module(modulo)
    return modulo


class VueltaAtras(Base):
    """Las garantías que el registro declara de cada mantenedor, con su guion de verdad."""

    def correr(self, guion, *args) -> int:
        with mock.patch.object(sys, "argv", [guion.__name__, *args]), contextlib.redirect_stdout(io.StringIO()):
            return guion.main()

    def test_qwegn_veta_la_que_falla_y_se_queda_con_la_anterior(self):
        self.poner("qwegn")
        self.orden("qwegn-actualizar")
        guion = cargar("qwegn-actualizar", self.casa)
        guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
        compiladas = []

        def compilar(tag, version):
            compiladas.append(version)
            return otra_version(guion.RAIZ, version)

        guion.compilar = compilar
        guion.modelos_con_motor = lambda motor: [("m", {})]
        guion.probar = lambda *a: ("fallo", "no genera")
        self.assertEqual(self.correr(guion), 1)
        self.assertEqual(self.version("qwegn"), VIEJA)
        self.assertFalse(os.path.exists(f"{guion.RAIZ}/{NUEVA}"))
        self.assertEqual(self.correr(guion), 0)
        self.assertEqual(compiladas, [NUEVA], "la vetada no se vuelve a compilar")

    def test_qwegn_sin_memoria_se_aplaza_y_con_ella_se_activa(self):
        self.poner("qwegn")
        self.orden("qwegn-actualizar")
        guion = cargar("qwegn-actualizar", self.casa)
        guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
        guion.compilar = lambda tag, v: otra_version(guion.RAIZ, v)
        guion.modelos_con_motor = lambda motor: [("m", {})]
        guion.probar = lambda *a: ("aplazada", "hay modelos cargados")
        self.assertEqual(self.correr(guion), 75)
        self.assertEqual(self.version("qwegn"), VIEJA)
        guion.probar = lambda *a: ("ok", "genera")
        self.assertEqual(self.correr(guion), 0)
        self.assertEqual((self.version("qwegn"), os.readlink(f"{guion.RAIZ}/anterior")), (NUEVA, VIEJA))

    def test_qwegn_sin_ningun_modelo_que_lo_use_no_espera_para_siempre(self):
        """La 0.57 llevaba semanas compilada: solo se probaba con un modelo suyo y no había ninguno."""
        self.orden("qwegn-actualizar")
        opciones = cargar("qwegn-actualizar", self.casa).OPCIONES_SERVIR
        for version, entiende, codigo, queda in ((NUEVA, opciones, 0, NUEVA), (NUEVA, opciones[:-1], 1, VIEJA),
                                                 ("9.9.9", opciones, 1, VIEJA)):
            with self.subTest(version=version, opciones=len(entiende)):
                self.setUp()
                self.poner("qwegn")
                self.orden("qwegn-actualizar")
                guion = cargar("qwegn-actualizar", self.casa)
                guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
                guion.modelos_con_motor = lambda motor: []
                guion.probar = mock.Mock(side_effect=AssertionError("no hay con qué"))

                def compilar(tag, v, version=version, entiende=entiende, guion=guion):
                    destino = Path(otra_version(guion.RAIZ, v))
                    for kernel in ("kernel.metallib", "kernel_std.metallib"):
                        (destino / kernel).write_text("x")
                    (destino / "qwg").write_text(f"#!/bin/sh\n[ \"$1\" = help ] && echo '{' '.join(entiende)}' || echo {version}\n")
                    (destino / "qwg").chmod(0o755)
                    return str(destino)

                guion.compilar = compilar
                self.assertEqual(self.correr(guion), codigo)
                self.assertEqual(self.version("qwegn"), queda)

    def test_megakernel_sin_ningun_modelo_que_lo_use_se_comprueba_y_se_activa(self):
        guion = cargar("megakernel-actualizar", self.casa)
        guion.modelos_con_motor = lambda motor: []
        guion.memoria_libre = lambda: (False, "hay modelos cargados")
        guion.doctor = lambda carpeta: ""
        self.assertEqual(guion.prueba("x")[0], "ok")
        guion.doctor = lambda carpeta: "NO metal"
        self.assertEqual(guion.prueba("x")[0], "fallo")
        guion.modelos_con_motor = lambda motor: [("m", {})]
        self.assertEqual(guion.prueba("x"), ("aplazada", "hay modelos cargados"))

    def test_lo_que_no_compila_no_se_vuelve_a_compilar_en_cada_pasada(self):
        self.poner("qwegn")
        self.orden("qwegn-actualizar")
        guion = cargar("qwegn-actualizar", self.casa)
        guion.api = lambda ruta: ([{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
                                  if "releases" in ruta else {"object": {"type": "commit", "sha": "c" * 40}})
        compilaciones = []

        def ejecutar(orden, **_):
            if orden[0] == "nice":
                compilaciones.append(orden)
            return SimpleNamespace(returncode=int(orden[0] == "nice"), stdout="c" * 40, stderr="")

        with mock.patch.object(guion.subprocess, "run", ejecutar), \
                parches_motores.parchear(self.motores, "exigir_herramientas_apple", lambda m: None):
            guion.con_red = lambda: False
            self.assertEqual(self.correr(guion), 75)
            self.assertNotIn("fallo", self.man._anotado("qwegn"), "sin red no se condena")
            compilaciones.clear()
            guion.con_red = lambda: True
            self.assertEqual(self.correr(guion), 1)
            self.assertEqual(self.correr(guion), 75)
            self.assertEqual(len(compilaciones), 1)
            self.correr(guion, "--manual")
            self.assertEqual(len(compilaciones), 2, "si lo pide la persona, sí")
        ficha = self.man._anotado("qwegn")["fallo"]
        self.assertGreater(self.mp.ESPERA_TRAS_COMPILAR_S, 6 * 3600, "más que lo que tarda la pasada siguiente")
        self.assertEqual(ficha["version"], NUEVA)

    def test_qwegn_espera_la_edad_minima_salvo_que_se_pida(self):
        """Compila código recién publicado: una release comprometida suele retirarse en horas."""
        self.poner("qwegn")
        self.orden("qwegn-actualizar")
        guion = cargar("qwegn-actualizar", self.casa)
        hoy = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3600))
        guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": hoy}]
        guion.compilar = mock.Mock(return_value=None)
        self.correr(guion)
        guion.compilar.assert_not_called()
        self.correr(guion, "--manual")
        guion.compilar.assert_called_once()

    def test_un_veto_de_brida_frena_a_qwegn(self):
        self.poner("qwegn")
        self.motores.vetar_version("qwegn", NUEVA, "falla con este modelo")
        self.orden("qwegn-actualizar")
        guion = cargar("qwegn-actualizar", self.casa)
        guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
        guion.compilar = mock.Mock(side_effect=AssertionError("vetada"))
        self.assertEqual(self.correr(guion), 0)

    def strata(self, *, vuelve: bool = True, prueba=("fallo", "no genera")):
        """El programa de Strata de mentira: recuerda qué versión tiene puesta."""
        self.poner("strata")
        guion = cargar("strata-actualizar", self.casa)
        puesta, llamadas = [VIEJA], []

        def programa(*args, **_):
            llamadas.append(args[:2])
            if args[:2] == ("update", "--yes"):
                puesta[0] = NUEVA
            elif args[:2] == ("components", "rollback") and vuelve:
                puesta[0] = VIEJA
            return {"ok": True, "engine": {"installed": puesta[0], "offered": NUEVA,
                                           "status": "current" if puesta[0] == NUEVA else "available"}}

        guion.strata = programa
        guion.memoria_libre = lambda: (True, "")
        guion.modelos_con_motor = lambda motor: [("m", {"ruta": "perfil"})]
        guion.probar = lambda motor: prueba
        self.orden("strata-actualizar")
        return guion, puesta, llamadas

    def test_strata_vuelve_atras_lo_comprueba_y_no_lo_repite(self):
        guion, puesta, llamadas = self.strata()
        self.assertEqual(self.correr(guion), 1)
        self.assertEqual(puesta, [VIEJA])
        self.assertIn("vuelta a", self.man._anotado("strata")["resultado"])
        llamadas.clear()
        self.assertEqual(self.correr(guion), 0)
        self.assertNotIn(("update", "--yes"), llamadas)

    def test_strata_retoma_lo_que_se_corto_al_ponerlo(self):
        """Un corte del Mac mientras su programa la pone deja la versión nueva sin probar, o solo una de las piezas."""
        for a_medias in (False, True):
            with self.subTest(a_medias=a_medias):
                self.setUp()
                guion, puesta, llamadas = self.strata()
                programa, control = guion.strata, ["7.0"]

                def con_control(*args, **opciones):
                    if args[:2] == ("components", "rollback"):
                        control[0] = "7.0"
                    plan = programa(*args, **opciones)
                    return {**plan, "control": {"installed": control[0], "offered": "7.1", "status": "available"}}

                def cortado(*args, **opciones):
                    plan = con_control(*args, **opciones)
                    if args[:2] == ("update", "--yes"):
                        control[0] = "7.0" if a_medias else "7.1"
                        raise KeyboardInterrupt
                    return plan

                guion.strata = cortado
                with self.assertRaises(KeyboardInterrupt):
                    self.correr(guion)
                guion.strata = lambda *a, **k: {"ok": False}
                self.assertEqual(self.correr(guion), 75, "si no dice qué tiene, no se olvida")
                guion.strata = con_control
                self.assertEqual((self.correr(guion), puesta, control), (1, [VIEJA], ["7.0"]))
                self.assertIn("vuelta a", self.man._anotado("strata")["resultado"])

    def test_strata_olvida_una_primera_instalacion_que_no_llego_a_ponerse(self):
        guion, puesta, llamadas = self.strata(prueba=("ok", "genera"))
        puesta[0] = ""
        self.mp.anotar_estado("strata", pendiente={"engine": ["", NUEVA]})
        self.assertEqual((self.correr(guion), puesta), (0, [NUEVA]), "sigue y la instala")

    def test_strata_mira_los_vetos_de_todas_sus_piezas(self):
        """El programa las pone todas a la vez: con el motor permitido y el control vetado tampoco se lanza."""
        guion, _, llamadas = self.strata()
        sin_control = guion.strata

        def programa(*args, **opciones):
            plan = sin_control(*args, **opciones)
            return {**plan, "control": {"installed": "7.0", "offered": "7.1", "status": "available"}}

        guion.strata = programa
        self.motores.vetar_version("strata", guion.clave_veto("control", "7.1"), "se cuelga")
        self.assertEqual(self.correr(guion), 0)
        self.assertNotIn(("update", "--yes"), llamadas)
        self.assertIsNone(self.motores.version_frenada("strata", "7.1"), "el veto del control no es del motor")

    def test_strata_no_dice_que_ha_vuelto_si_sigue_la_nueva(self):
        guion, puesta, llamadas = self.strata(vuelve=False)
        self.assertEqual(self.correr(guion), 1)
        self.assertIn("no se pudo volver", self.man._anotado("strata")["resultado"])
        llamadas.clear()
        self.assertEqual(self.correr(guion), 1)
        self.assertIn(("components", "rollback"), llamadas, "la pasada siguiente lo vuelve a intentar")

    def test_strata_termina_la_prueba_que_se_aplazo(self):
        guion, puesta, _ = self.strata(prueba=("aplazada", "se está cargando un modelo"))
        self.assertEqual((self.correr(guion), puesta), (75, [NUEVA]))
        guion.probar = lambda motor: ("fallo", "no genera")
        self.assertEqual((self.correr(guion), puesta), (1, [VIEJA]))

    def test_megakernel_no_activa_la_que_falla_ni_la_repite(self):
        self.poner("megakernel")
        guion = cargar("megakernel-actualizar", self.casa)
        self.orden("megakernel-actualizar")
        instaladas = []
        guion.instalar_fijado = lambda: instaladas.append(1) or f"{guion.RAIZ}/{guion.VERSION}"
        guion.prueba = lambda destino: ("fallo", "no genera")
        with mock.patch("gestor_modelos.cliente_github.obtener", side_effect=OSError("sin red")), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(guion.main([]), 1)
            self.assertEqual(self.version("megakernel"), VIEJA)
            self.assertEqual(guion.main([]), 0)
            self.assertEqual(len(instaladas), 1)
            guion.prueba = lambda destino: ("ok", "genera")
            self.assertEqual(guion.main(["--manual"]), 0, "si la persona la pide, se prueba otra vez")
            self.enlazar(guion.RAIZ, VIEJA)
            self.mp.anotar_fallo("megakernel", guion.VERSION, "no se pudo crear su entorno")
            guion.instalar_fijado = mock.Mock(side_effect=AssertionError("acaba de fallar"))
            self.assertEqual(guion.main([]), 75)
            self.enlazar(guion.RAIZ, guion.VERSION)
        self.assertEqual(self.version("megakernel"), guion.VERSION)
        self.assertIsNone(self.motores.version_frenada("megakernel", guion.VERSION))

    def runtimes(self, nombre: str, verificar):
        """`runtimes-locales` con una release de mentira; devuelve el guion y las descargas que hizo."""
        self.poner(nombre)
        guion = cargar("runtimes-locales", self.casa)
        if nombre not in PIEZAS:   # aislado, llama.cpp y mlx-serve siguen en la carpeta personal de prueba
            guion.RAIZ = os.path.dirname(self.raiz(nombre))
        cfg = guion.RUNTIMES[nombre]
        cfg.update(verificar=verificar, firma=None, version_esperada=lambda tag: "")
        asset, descargas = cfg["asset"](f"v{NUEVA}"), []
        guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "published_at": "2026-12-01T00:00:00Z",
                                   "assets": [{"name": asset, "digest": "sha256:" + "0" * 64, "size": 1,
                                               "browser_download_url": "https://example.invalid/x"}]}]
        guion.sha256 = lambda ruta: "0" * 64

        def descargar(url, destino):
            import tarfile
            descargas.append(url)
            with tarfile.open(destino, "w:gz") as t:
                t.add(os.path.join(guion.RAIZ, nombre, VIEJA), arcname="x")

        guion.descargar = descargar
        return guion, descargas

    def test_una_pieza_que_no_pasa_su_prueba_queda_vetada(self):
        guion, descargas = self.runtimes("github-mcp-server", lambda d: (False, "no responde"))
        self.assertEqual(self.correr(guion, "--forzar", "--solo", "github-mcp-server"), 1)
        self.assertEqual(self.version("github-mcp-server"), VIEJA)
        self.correr(guion, "--forzar", "--solo", "github-mcp-server")
        self.assertEqual(len(descargas), 1, "no se descarga otra vez la que falló")

    def test_una_pieza_buena_se_activa_y_guarda_la_anterior(self):
        guion, _ = self.runtimes("github-mcp-server", lambda d: (True, "5 herramientas"))
        self.assertEqual(self.correr(guion, "--forzar", "--solo", "github-mcp-server"), 0)
        links = self.ae._links_runtime("github-mcp-server")
        self.assertEqual((links["actual"], links["anterior"]), (f"v{NUEVA}", VIEJA))
        self.assertGreater(self.man.mirado("github-mcp-server", ("runtimes-locales",)), time.time() - 60)

    def test_mlx_serve_no_se_descarga_mientras_no_se_pueda_probar(self):
        guion, descargas = self.runtimes("mlx-serve", lambda d: (True, ""))
        with mock.patch.object(self.mp, "memoria_libre", lambda: (False, "hay modelos cargados")):
            self.assertEqual(self.correr(guion, "--forzar", "--solo", "mlx-serve"), 75)
        self.assertEqual((descargas, self.version("mlx-serve")), ([], VIEJA))

    def test_sin_red_se_aplaza_y_no_deja_rastro_en_el_historial(self):
        import urllib.error
        guion, _ = self.runtimes("github-mcp-server", lambda d: (True, ""))
        for error, codigo in ((urllib.error.URLError("sin red"), 75), (ConnectionResetError(), 75),
                              (urllib.error.HTTPError("u", 503, "caído", {}, None), 75),
                              (urllib.error.HTTPError("u", 404, "no está", {}, None), 1), (ValueError("raro"), 1)):
            with self.subTest(type(error).__name__, codigo=codigo):
                guion.api = mock.Mock(side_effect=error)
                self.assertEqual(self.correr(guion, "--forzar", "--solo", "github-mcp-server"), codigo)
        self.orden("runtimes-locales", codigo=1, dice="no pude comprobar")
        self.assertEqual(self.de(self.pasada("runtime"), "runtime:bin/github-mcp-server")[0], "fallidos")
        self.assertEqual(self.ae._leer()["snapshots"], {}, "no cambió nada: no hay a qué volver")

    def test_qwegn_y_splash_sin_red_se_aplazan(self):
        import urllib.error
        from gestor_modelos import splash_automatico as sa
        self.poner("qwegn")
        guion = cargar("qwegn-actualizar", self.casa)
        guion.api = mock.Mock(side_effect=urllib.error.URLError("sin red"))
        self.assertEqual(self.correr(guion), 75)
        guion = cargar("splash-actualizar", self.casa)
        with mock.patch.object(sa, "ciclo", side_effect=urllib.error.URLError("sin red")):
            self.assertEqual(self.correr(guion), 75)

    def test_el_mcp_de_github_no_se_instala_donde_no_esta(self):
        nombre = "github-mcp-server"
        guion, descargas = self.runtimes(nombre, lambda d: (True, "5 herramientas"))
        actual = Path(guion.RAIZ, nombre, "actual")
        actual.unlink()
        self.correr(guion, "--forzar", "--solo", nombre)
        self.assertEqual((descargas, os.path.lexists(actual)), ([], False), "Brida no lo instala")
        actual.symlink_to(VIEJA)
        self.correr(guion, "--forzar", "--solo", nombre)
        self.assertEqual(guion.enlace(nombre, "actual"), f"v{NUEVA}", "si ya está, lo mantiene")

    def test_una_pasada_espera_a_la_que_ya_esta_en_marcha(self):
        """omp, mcode, el botón y Brida lanzan esta misma orden sobre las mismas carpetas."""
        from gestor_modelos import util
        guion, _ = self.runtimes("github-mcp-server", lambda d: (True, ""))
        orden = []

        def candado(nombre):
            orden.append(("candado", nombre))
            return contextlib.nullcontext()

        guion.pasada = lambda: orden.append("pasada") or 0
        with mock.patch.object(util, "candado", candado):
            self.correr(guion, "--forzar")
        self.assertEqual(orden, [("candado", "runtimes-locales"), "pasada"])

    def test_bun_no_exige_un_modelo_concreto(self):
        guion = cargar("runtimes-locales", self.casa)
        omp = Path(self.casa, ".bun/bin/omp")
        omp.parent.mkdir(parents=True, exist_ok=True)
        omp.write_text("#!/bin/sh\n[ \"$1\" = --version ] && echo omp/1.0\nexit 0\n")
        omp.chmod(0o755)
        self.assertEqual(guion.verificar_bun("/nada"), (True, "omp/1.0"))

    def test_los_registros_no_exigen_que_exista_la_carpeta(self):
        for nombre in ("qwegn-actualizar", "strata-actualizar", "megakernel-actualizar"):
            guion = cargar(nombre, self.casa)
            shutil.rmtree(os.path.dirname(guion.LOG))
            with contextlib.redirect_stdout(io.StringIO()):
                guion.log("prueba")
            self.assertTrue(os.path.isfile(guion.LOG), nombre)


class LoSuyo(VueltaAtras):
    """Lo que la persona compiló o enlazó en `actual`: se dice que es suyo, no se cambia y no se borra."""

    # Las pruebas heredadas ya corren en su clase; aquí solo se usan sus ayudas.
    for _nombre in [n for n in vars(VueltaAtras) if n.startswith("test_")]:
        locals()[_nombre] = None

    CON_ORIGEN = tuple(i for i in MOTORES if i != "strata")   # Strata lleva él mismo sus versiones

    ANOTADA = ("mlx-serve v26.12.4-propia.1 (alguien/mlx-serve, commit " + "8" * 40 + ") con un parche propio.\n"
               "Compilado desde fuente el 2026-12-23: zig build -Doptimize=ReleaseFast.\n")

    def suya(self, ident: str, *, fuera: bool = True) -> tuple[str, str]:
        """Una compilación propia en otra carpeta, sin anotar, o dentro, con su propio `ORIGEN.txt`. Devuelve la carpeta y el
        destino del enlace."""
        self.poner(ident)
        raiz = self.raiz(ident)
        carpeta = os.path.join(self.casa, "src", ident, "build") if fuera else os.path.join(raiz, "mi-rama")
        shutil.rmtree(carpeta, ignore_errors=True)
        shutil.copytree(os.path.join(raiz, VIEJA), carpeta)
        os.unlink(os.path.join(carpeta, "ORIGEN.txt"))
        if not fuera:
            Path(carpeta, "ORIGEN.txt").write_text(self.ANOTADA)
        destino = carpeta if fuera else "mi-rama"
        self.enlazar(raiz, destino)
        return carpeta, destino

    def intacta(self, ident: str, carpeta: str, destino: str) -> None:
        self.assertEqual(os.readlink(os.path.join(self.raiz(ident), "actual")), destino)
        self.assertTrue(os.listdir(carpeta))

    def pedir(self, ident: str):
        return mock.patch.dict(os.environ, {"BRIDA_MOTOR_PEDIDO": ident})

    def test_la_pasada_no_lanza_su_mantenedor_y_lo_dice(self):
        for ident in (*self.CON_ORIGEN, *PIEZAS):
            for fuera in (True, False):
                with self.subTest(ident, fuera=fuera):
                    self.setUp()
                    self.todas_las_ordenes()
                    suya = self.suya(ident, fuera=fuera)
                    elemento = f"runtime:bin/{ident}" if ident in PIEZAS else f"motor:{ident}"
                    lista, fila = self.de(self.pasada("runtime" if ident in PIEZAS else "motor"), elemento)
                    self.assertEqual(lista, "omitidos", fila)
                    self.assertIn("la pusiste tú", fila["motivo"])
                    self.assertEqual(self.lanzadas(), [])
                    self.intacta(ident, *suya)

    def test_su_ficha_lo_dice_y_ofrece_la_de_brida(self):
        from gestor_modelos import estado_sistema, instalar_motor
        self.todas_las_ordenes()
        self.suya("qwegn")
        self.suya("uv")
        for categoria, elemento in (("motor", "motor:qwegn"), ("runtime", "runtime:bin/uv")):
            ficha = next(e for e in self.ae.elementos(categoria=categoria, colaboradores={"estado_mlx": dict})["elementos"]
                         if e["id"] == elemento)
            self.assertIn("la pusiste tú", ficha["detalle"])
            self.assertFalse(ficha["automatico"])
        fila = next(m for m in estado_sistema.motores()["motores"] if m["id"] == "qwegn")
        self.assertEqual((fila["version_propia"], fila["instalable"]), (True, True))
        with parches_motores.parchear(self.motores, "exigir_herramientas_apple", lambda m: None):
            self.assertEqual(instalar_motor.propuesta("qwegn", explicita=True)["estado"], "preparado")
            self.suya("splash")   # aunque Brida tenga una versión descargada, que es lo que se ofrece si está bloqueado
            self.assertEqual(instalar_motor.propuesta("splash", explicita=True)["artefacto"], "splash-actualizar")
            self.assertEqual(instalar_motor.propuesta("qwegn")["estado"], "error", "nada automático la propone")

    def mantenedor(self, ident: str):
        """Lo que ejecuta su mantenedor de verdad con una versión nueva publicada y buena; `None` si la red no se mira."""
        if ident == "qwegn":
            guion = cargar("qwegn-actualizar", self.casa)
            guion.api = lambda ruta: [{"tag_name": f"v{NUEVA}", "draft": False, "prerelease": False, "published_at": PUBLICADA}]
            guion.compilar = lambda tag, v: otra_version(guion.RAIZ, v)
            guion.probar = lambda *a: ("ok", "genera")
            if ident == "qwegn":
                guion.modelos_con_motor = lambda motor: [("m", {})]
            return lambda: self.correr(guion)
        if ident == "megakernel":
            guion = cargar("megakernel-actualizar", self.casa)
            guion.instalar_fijado = lambda: otra_version(guion.RAIZ, guion.VERSION)
            guion.prueba = lambda destino: ("ok", "genera")

            def megakernel():
                with mock.patch("gestor_modelos.cliente_github.obtener", side_effect=OSError("sin red")), \
                        contextlib.redirect_stdout(io.StringIO()):
                    guion.main([])
            return megakernel
        if ident == "splash":
            from gestor_modelos import splash_automatico as sa
            fecha = "2026-12-20T00:00:00Z"
            respuestas = {"releases": [{"tag_name": NUEVA, "published_at": fecha, "assets": []}]}
            otra_version(sa.RAIZ, NUEVA)

            def splash():
                with mock.patch.object(sa, "comprobar_humo", lambda v: (True, "")), contextlib.redirect_stdout(io.StringIO()):
                    sa.ciclo(forzar=True, pedido=os.environ.get("BRIDA_MOTOR_PEDIDO") == "splash", consultar=lambda ruta: next(
                        (v for k, v in respuestas.items() if ruta.split("?")[0].endswith(k)), []))
            return splash
        guion, _ = self.runtimes(ident, lambda d: (True, ""))
        guion.RUNTIMES[ident].pop("prueba_con_modelo", None)
        guion._excepcion_canal_estable = lambda *a: None
        return lambda: self.correr(guion, "--forzar", "--solo", ident)

    def test_su_mantenedor_no_la_cambia_lo_lance_quien_lo_lance(self):
        """omp y mcode lanzan `runtimes-locales` por su cuenta: la guarda no puede estar solo en la pasada."""
        for ident in ("qwegn", "megakernel", "splash", "llamacpp", "mlx-serve", "uv"):
            for fuera in (True, False):
                with self.subTest(ident, fuera=fuera):
                    self.setUp()
                    lanzar = self.mantenedor_con_suya(ident, fuera)
                    lanzar()
                    self.intacta(ident, *self.puesta)

    def mantenedor_con_suya(self, ident: str, fuera: bool = True):
        self.todas_las_ordenes()
        self.poner(ident)
        lanzar = self.mantenedor(ident)   # deja la versión de Brida; encima va la de la persona
        self.puesta = self.suya(ident, fuera=fuera)
        return lanzar

    def test_si_la_persona_lo_pide_se_cambia_y_la_suya_queda_de_respaldo(self):
        for ident in ("qwegn", "megakernel", "splash", "llamacpp", "mlx-serve", "uv"):
            with self.subTest(ident):
                self.setUp()
                lanzar = self.mantenedor_con_suya(ident)
                with self.pedir(ident):
                    lanzar()
                raiz, (carpeta, destino) = self.raiz(ident), self.puesta
                self.assertNotEqual(os.readlink(f"{raiz}/actual"), destino)
                self.assertEqual(os.readlink(f"{raiz}/anterior"), destino, "la ruta entera: si no, se pierde")
                self.assertTrue(os.listdir(carpeta))

    def test_pedir_cambio_con_actual_carpeta_real_conserva_la_suya_en_anterior(self):
        nombre = "github-mcp-server"
        guion, _ = self.runtimes(nombre, lambda d: (True, ""))
        raiz = Path(self.raiz(nombre))
        os.unlink(raiz / "actual")
        shutil.copytree(raiz / VIEJA, raiz / "actual")
        os.unlink(raiz / "actual" / "ORIGEN.txt")
        suyo = "#!/bin/sh\necho 'github-mcp-server compilado por la persona'\n"
        (raiz / "actual" / nombre).write_text(suyo)
        (raiz / "actual" / nombre).chmod(0o755)
        with self.pedir(nombre):
            self.assertEqual(self.correr(guion, "--forzar", "--solo", nombre), 0)
        self.assertEqual(guion.enlace(nombre, "actual"), f"v{NUEVA}")
        anterior = os.readlink(raiz / "anterior")
        self.assertTrue(anterior.startswith("propia-"), anterior)
        self.assertEqual((raiz / anterior / nombre).read_text(), suyo)
        self.assertFalse((raiz / ".actual.tmp").exists())

    def test_nanoattention_no_la_cambia(self):
        raiz = os.path.join(self.casa, "nano", "nanoattention")
        propia = os.path.join(self.casa, "src", "nano")
        os.makedirs(propia)
        os.makedirs(raiz)
        os.symlink(propia, f"{raiz}/actual")
        r = subprocess.run([str(BIN / "nanoattention-actualizar"), "--instalar"], capture_output=True, text=True,
                           env={**os.environ, "NANOATTENTION_RAIZ": raiz, "GESTOR_LIB": LIB})
        self.assertEqual((r.returncode, os.readlink(f"{raiz}/actual")), (0, propia), r.stderr)
        self.assertIn("la pusiste tú", r.stdout)

    def test_magnitude_no_la_cambia(self):
        """La lanza el botón que actualiza todos los motores."""
        from gestor_modelos import procedencia
        base, propia = os.path.join(self.casa, "magnitude"), os.path.join(self.casa, "src", "magnitude")
        os.makedirs(propia)
        os.makedirs(f"{base}/cli")
        os.symlink(propia, f"{base}/cli/actual")
        guion = cargar("magnitude-actualizar", self.casa)
        guion.exigir_destino = lambda base: None
        guion.candidata = mock.Mock(side_effect=AssertionError("no hay nada que buscar"))
        with mock.patch.dict(os.environ, {"MAGNITUDE_RAIZ": base}):
            self.assertIn("la pusiste tú", guion.instalar())
            self.assertIn("la pusiste tú", procedencia.motivo_de("magnitude"), "y su ficha ofrece la de Brida")
        self.assertEqual(os.readlink(f"{base}/cli/actual"), propia)

    def test_las_que_puso_brida_antes_de_dejar_origen_siguen_siendo_suyas(self):
        from gestor_modelos import procedencia
        self.todas_las_ordenes()
        for pieza in ("bun", "uv"):
            self.poner(pieza)
            os.unlink(os.path.join(self.raiz(pieza), VIEJA, "ORIGEN.txt"))
        Path(self.casa, ".minimax").mkdir(exist_ok=True)
        Path(self.casa, ".minimax/runtimes-locales.log").write_text(
            f"[2026-10-22 11:14:29]   ✔ bun-v{VIEJA} verificada e instalada en {self.raiz('bun')}/{VIEJA}\n", encoding="utf-8")
        r = self.pasada("runtime")
        self.assertEqual((self.de(r, "runtime:bin/bun")[0], self.de(r, "runtime:bin/uv")[0]), ("revisados", "omitidos"))
        self.assertTrue(procedencia.puesta_por_brida(os.path.join(self.raiz("bun"), VIEJA)))

    def test_un_motor_del_registro_tampoco_se_cambia(self):
        propia = os.path.join(self.casa, "src", "sd")
        os.makedirs(propia)
        raiz = self.motores.carpeta("sd-cpp")
        os.makedirs(raiz)
        os.symlink(propia, f"{raiz}/actual")
        with self.assertRaisesRegex(self.motores.SinMotor, "la pusiste tú"):
            self.motores.instalar("sd-cpp", lambda b: ("ok", ""), {"version": NUEVA, "asset": "x.zip"})
        self.assertEqual(os.readlink(f"{raiz}/actual"), propia)

    def test_optimizar_no_ofrece_borrar_la_suya_que_quedo_de_respaldo(self):
        from gestor_modelos import limpieza_motores
        self.poner("qwegn")
        raiz = Path(self.raiz("qwegn"))
        shutil.copytree(raiz / VIEJA, raiz / "mi-rama")
        os.unlink(raiz / "mi-rama" / "ORIGEN.txt")
        otra_version(raiz, "0.9.0")
        os.symlink("mi-rama", raiz / "anterior")
        self.assertEqual(limpieza_motores._versiones_viejas("qwegn", self.motores.registro()["qwegn"]), [str(raiz / "0.9.0")])

    def test_limpiar_solo_borra_lo_que_instalo_brida(self):
        self.poner("qwegn")
        raiz = Path(self.raiz("qwegn"))
        for nombre in ("0.9.0", "0.8.0.tmp"):
            otra_version(raiz, nombre)
        for nombre in ("mi-rama", "0.7.0"):   # anotada por ella, y copiada de la de Brida para modificarla
            shutil.copytree(raiz / VIEJA, raiz / nombre)
        (raiz / "mi-rama" / "ORIGEN.txt").write_text(self.ANOTADA)
        os.symlink(self.casa, raiz / "atajo")
        guion = cargar("qwegn-actualizar", self.casa)
        with contextlib.redirect_stdout(io.StringIO()):
            guion.limpiar()
        self.assertEqual(sorted(os.listdir(raiz)), sorted(["0.7.0", VIEJA, "actual", "atajo", "mi-rama"]))

        self.poner("uv")
        raiz = Path(self.raiz("uv"))
        for n, nombre in enumerate(("0.1", "0.2", "0.3", "0.4", "mi-rama")):
            otra_version(raiz, nombre)
            os.utime(raiz / nombre, (n, n))
        (raiz / "mi-rama" / "ORIGEN.txt").write_text(self.ANOTADA)
        os.utime(raiz / "mi-rama", (0, 0))
        guion = cargar("runtimes-locales", self.casa)
        with contextlib.redirect_stdout(io.StringIO()):
            guion.limpiar("uv")
        self.assertEqual(sorted(os.listdir(raiz)), sorted(["0.3", "0.4", VIEJA, "actual", "mi-rama"]))

    def test_con_su_disco_desconectado_no_se_vuelve_a_la_anterior(self):
        self.poner("uv")
        raiz = self.raiz("uv")
        os.symlink(VIEJA, f"{raiz}/anterior")
        self.enlazar(raiz, "/disco-desconectado/uv")
        guion = cargar("runtimes-locales", self.casa)
        with contextlib.redirect_stdout(io.StringIO()):
            guion.reparar()
            self.assertEqual(os.readlink(f"{raiz}/actual"), "/disco-desconectado/uv")
            self.enlazar(raiz, "borrada")
            guion.reparar()
        self.assertEqual(os.readlink(f"{raiz}/actual"), VIEJA, "si era de Brida y ya no está, sí")

    def test_lo_que_adopta_brida_lleva_su_origen(self):
        guion = cargar("runtimes-locales", self.casa)
        cfg = guion.RUNTIMES["node"]
        programa = Path(cfg["enlace_bin"])
        programa.write_text("#!/bin/sh\necho node 3.1.0\n")
        programa.chmod(0o755)
        with contextlib.redirect_stdout(io.StringIO()):
            guion.importar_existente("node", cfg)
        self.assertEqual(guion.enlace("node", "actual"), "v3.1.0")
        self.assertIsNone(guion.suya("node"))

    def test_lo_que_adopta_no_pisa_ni_reclama_la_carpeta_de_la_persona(self):
        from gestor_modelos import procedencia
        guion = cargar("runtimes-locales", self.casa)
        cfg = guion.RUNTIMES["node"]
        programa = Path(cfg["enlace_bin"])
        programa.write_text("#!/bin/sh\necho node 1.2.3\n")
        programa.chmod(0o755)
        carpeta = Path(guion.RAIZ, "node", "v1.2.3")
        carpeta.mkdir(parents=True)
        suyo = "#!/bin/sh\necho 'node 1.2.3 compilacion propia'\n"
        (carpeta / "node").write_text(suyo)
        (carpeta / "node").chmod(0o755)
        self.assertIsNotNone(procedencia.motivo_carpeta("node", str(carpeta)))
        with contextlib.redirect_stdout(io.StringIO()):
            guion.importar_existente("node", cfg)
        self.assertEqual((carpeta / "node").read_text(), suyo)
        self.assertFalse((carpeta / "ORIGEN.txt").exists())
        self.assertFalse(procedencia.puesta_por_brida(str(carpeta)))
        self.assertIsNone(guion.enlace("node", "actual"))

    def test_si_la_que_pidio_no_arranca_vuelve_la_suya(self):
        carpeta, destino = self.suya("uv")
        raiz = self.raiz("uv")
        rota = (f"[ \"$BRIDA_MOTOR_PEDIDO\" = uv ] || exit 3; mkdir -p '{raiz}/{NUEVA}'; ln -sfn '{destino}' '{raiz}/anterior'; "
                f"ln -sfn {NUEVA} '{raiz}/actual'; printf '#!/bin/sh\\nexit 1\\n' > '{raiz}/{NUEVA}/uv'; chmod +x '{raiz}/{NUEVA}/uv'")
        self.orden("runtimes-locales", hace=rota)
        col = self.ae._colaboradores()
        base = self.ae._base("actualizar", "runtime", "runtime:bin/uv")
        res = self.ae._ejecutar(base, "runtime", "bin/uv", "actualizar", {}, {}, {}, col, time.time())
        self.assertEqual((res["estado"], res["error"]["codigo"]), ("fallido", "humo"), res)
        self.intacta("uv", carpeta, destino)

    def test_ni_el_vigilante_ni_el_gestor_la_cambian(self):
        shutil.copy(BIN / "modelos-control", self.ordenes)   # el vigilante lo carga al arrancar
        self.poner("qwegn")
        raiz = self.raiz("qwegn")
        os.symlink(VIEJA, f"{raiz}/anterior")
        ausente = "/disco-desconectado/qwegn"
        self.enlazar(raiz, ausente)
        vigilante = cargar("modelos-vigilante", self.casa)
        self.parchear(vigilante, "_ruta_muerta", lambda b: False)
        self.parchear(vigilante, "log", lambda m: None)
        avisos = []
        self.parchear(vigilante, "avisar", lambda est, clave, texto, **k: avisos.append(texto))
        spec = {"motor": "qwegn", "binario": f"{raiz}/actual/qwg"}
        vigilante.reparar_o_avisar_binario({}, "m", spec, humo_fn=lambda *a: ("ok", ""), lanzar_b9=lambda m: None)
        self.assertEqual(os.readlink(f"{raiz}/actual"), ausente)
        self.assertIn("que pusiste tú", avisos[0])
        gestor = cargar("mcode-servidor", self.casa)
        clase = next(c for c in gestor.Gestor.__mro__ if "vetar_version" in vars(c))
        with entorno.sustituir_en_modulos(gestor, "log", lambda m: None):
            clase.vetar_version(None, f"{raiz}/actual/qwg")
        self.assertEqual(os.readlink(f"{raiz}/actual"), ausente)

    def test_lo_que_escribe_cada_mantenedor_se_reconoce(self):
        """Se evalúa la frase de su propio código: si alguien la cambia sin añadirla a la lista, ese motor dejaría de
        actualizarse sin que nadie lo notara. Los demás escriben el suyo de verdad en sus pruebas."""
        import ast
        from gestor_modelos import procedencia, splash_automatico
        guiones = {n: cargar(n, self.casa) for n in ("qwegn-actualizar", "megakernel-actualizar", "runtimes-locales")}
        activo = {"name": "x-arm64.tar.gz", "digest": "sha256:" + "a" * 64}
        casos = ((guiones["qwegn-actualizar"], "qwegn/2.0.0", {"tag": "v2.0.0", "commit": "b" * 40, "swift": ["Apple Swift 6.4"]}),
                 (guiones["megakernel-actualizar"], f"megakernel-zoo/{guiones['megakernel-actualizar'].VERSION}", {}),
                 (splash_automatico, "splash/2.0.0", {"version": "2.0.0", "asset": activo}),
                 (guiones["runtimes-locales"], "bun/v2.0.0", {"nombre": "bun", "tag": "bun-v2.0.0", "asset": activo, "digest": "a" * 64,
                                                             "cfg": {"repo": "oven-sh/bun"}, "carpeta": "v2.0.0", "origen": "~/bun"}))
        for modulo, carpeta, valores in casos:
            escritos = [n.body[0].value.args[0] for n in ast.walk(ast.parse(Path(modulo.__file__).read_text(encoding="utf-8")))
                        if isinstance(n, ast.With) and "ORIGEN" in ast.unparse(n.items[0]) and "'w'" in ast.unparse(n.items[0])]
            self.assertTrue(escritos, carpeta)
            for frase in escritos:
                texto = eval(compile(ast.Expression(frase), "frase", "eval"), {**vars(modulo), **valores})
                with self.subTest(carpeta, texto=texto):
                    destino = Path(self.casa, "origenes", carpeta)
                    destino.mkdir(parents=True, exist_ok=True)
                    (destino / "ORIGEN.txt").write_text(texto, encoding="utf-8")
                    self.assertTrue(procedencia.puesta_por_brida(str(destino)))

    def test_su_carpeta_con_el_nombre_de_la_publicada_no_es_un_fallo(self):
        """Ni se pisa ni se dice que no compila: cada pasada saldría en rojo sin que haya nada que arreglar."""
        for ident, version in (("qwegn", NUEVA), ("llamacpp", f"v{NUEVA}"), ("github-mcp-server", f"v{NUEVA}"), ("megakernel", None)):
            with self.subTest(ident):
                self.setUp()
                self.todas_las_ordenes()
                self.poner(ident)
                if ident == "megakernel":
                    guion = cargar("megakernel-actualizar", self.casa)
                    version = guion.VERSION
                    lanzar = lambda: self.correr(guion)  # noqa: E731
                    guion.instalar_fijado = mock.Mock(side_effect=AssertionError("es suya"))
                else:
                    lanzar = self.mantenedor(ident)
                carpeta = Path(self.raiz(ident), version)
                carpeta.mkdir()
                (carpeta / "ORIGEN.txt").write_text(self.ANOTADA)
                dicho = io.StringIO()
                with mock.patch("gestor_modelos.cliente_github.obtener", side_effect=OSError("sin red")), \
                        parches_motores.parchear(self, "correr", lambda guion, *args: self.en_voz_alta(dicho, guion, *args)):
                    self.assertEqual(lanzar(), 0)
                self.assertIn(f"la carpeta {version} la pusiste tú", dicho.getvalue())
                self.assertEqual((self.version(ident), os.listdir(carpeta)), (VIEJA, ["ORIGEN.txt"]))

    @staticmethod
    def en_voz_alta(dicho, guion, *args) -> int:
        with mock.patch.object(sys, "argv", [guion.__name__, *args]), contextlib.redirect_stdout(dicho):
            return guion.main()

    def test_magnitude_y_nanoattention_no_pisan_su_carpeta(self):
        from gestor_modelos import lanzador_nanoattention as lz
        base = os.path.join(self.casa, "magnitude-suya")
        propia = Path(base, "cli", NUEVA)
        propia.mkdir(parents=True)
        (propia / "ORIGEN.txt").write_text(self.ANOTADA)
        guion = cargar("magnitude-actualizar", self.casa)
        guion.exigir_destino = lambda base: None
        guion.exigir_ruta_corta = lambda etapa: None   # la de la prueba es larga
        guion.candidata = lambda: {"version": NUEVA}
        with mock.patch.dict(os.environ, {"MAGNITUDE_RAIZ": base}):
            self.assertIn("la pusiste tú", guion.instalar())
        self.assertTrue((propia / "ORIGEN.txt").is_file())
        raiz = os.path.join(self.casa, "nano-suya", "nanoattention")
        propia = Path(raiz, "versiones", lz.VERSION)
        propia.mkdir(parents=True)
        r = subprocess.run([str(BIN / "nanoattention-actualizar"), "--instalar"], capture_output=True, text=True,
                           env={**os.environ, "NANOATTENTION_RAIZ": raiz, "GESTOR_LIB": LIB})
        self.assertEqual((r.returncode, propia.is_dir()), (0, True), r.stderr)
        self.assertIn("la pusiste tú", r.stdout)

    def test_un_enlace_con_la_ruta_entera_a_una_de_brida_es_de_brida(self):
        from gestor_modelos import procedencia
        self.poner("qwegn")
        raiz = self.raiz("qwegn")
        self.enlazar(raiz, f"{raiz}/{VIEJA}")
        self.assertFalse(procedencia.es_suya(raiz))

    def test_una_carpeta_suelta_se_conserva_al_pasar_a_la_de_brida(self):
        from gestor_modelos import procedencia
        self.poner("qwegn")
        raiz = Path(self.raiz("qwegn"))
        os.unlink(raiz / "actual")
        shutil.copytree(raiz / VIEJA, raiz / "actual")
        self.assertTrue(procedencia.es_suya(str(raiz)))
        procedencia.como_enlace(str(raiz))
        self.assertTrue(os.path.isfile(raiz / "actual" / "qwg"))
        self.assertTrue(os.readlink(raiz / "actual").startswith("propia-"))


class Nanoattention(Base):
    """Activa antes de comprobar, y sin la comprobación no arranca: si falla hay que volver con la que tenía."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import lanzador_nanoattention
        self.fijada = lanzador_nanoattention.VERSION
        self.poner("nanoattention")
        self.marca = Path(self.raiz("nanoattention"), ".validado.json")
        self.marca.write_text('{"commit": "el de antes"}')
        self.comprobador = self.parchear(self.man, "_checkpoint_nanoattention", return_value="/modelo")

    def atender(self, *, valida: int = 0, vuelve: bool = True) -> dict:
        raiz = self.raiz("nanoattention")
        self.orden("nanoattention-actualizar", hace=f"""case "$1" in
--instalar) {self.que_actualiza('nanoattention').replace(NUEVA, self.fijada)} ;;
--validar) echo '{{"commit": "otro"}}' > '{raiz}/.validado.json'; echo 'los resultados no coinciden'; exit {valida} ;;
--volver) {f"ln -sfn {VIEJA} '{raiz}/actual'" if vuelve else "exit 1"} ;;
esac""")
        return self.man._nanoattention(self.man.ejecutar, self.man.version_en_disco)

    def test_si_pasa_se_queda(self):
        self.assertEqual(self.atender()["estado"], "completado")
        self.assertEqual(self.lanzadas(), ["nanoattention-actualizar --instalar",
                                           "nanoattention-actualizar --validar --checkpoint /modelo"])
        self.assertIn("otro", self.marca.read_text())

    def test_si_no_pasa_vuelve_y_la_anterior_sigue_comprobada(self):
        fila = self.atender(valida=1)
        self.assertEqual((fila["estado"], fila["a"], self.version("nanoattention")), ("fallido", VIEJA, VIEJA))
        self.assertIn("no coinciden", fila["motivo"])
        self.assertIn("el de antes", self.marca.read_text())

    def test_si_tampoco_puede_volver_lo_dice_y_no_insiste(self):
        self.assertIn("no se pudo volver", self.atender(valida=1, vuelve=False)["motivo"])
        self.assertEqual(self.atender(valida=1, vuelve=False)["estado"], "al_dia")
        self.assertEqual(sum("--validar" in x for x in self.lanzadas()), 1)

    def test_retoma_la_comprobacion_que_se_corto(self):
        self.poner("nanoattention", self.fijada)
        self.assertEqual(self.atender()["estado"], "completado")
        self.assertEqual(self.lanzadas(), ["nanoattention-actualizar --validar --checkpoint /modelo"])

    def test_si_no_se_puede_comprobar_ahora_se_retoma_sin_volver_atras(self):
        self.assertEqual(self.atender(valida=75)["estado"], "aplazado")
        self.assertEqual(self.version("nanoattention"), self.fijada)
        self.assertFalse(any("--volver" in x for x in self.lanzadas()))
        self.assertEqual(self.atender()["estado"], "completado")

    def test_antes_de_comprobar_se_mira_otra_vez_si_el_mac_esta_libre(self):
        self.atender()
        self.poner("nanoattention")
        Path(self.bitacora).unlink()
        with self.assertRaises(self.man.SinSitio):
            self.man._nanoattention(self.man.ejecutar, self.man.version_en_disco,
                                    mock.Mock(side_effect=self.man.SinSitio("ahora se usa")))
        self.assertEqual(self.lanzadas(), ["nanoattention-actualizar --instalar"])

    def test_si_no_se_instala_espera_salvo_que_fuera_la_red(self):
        self.orden("nanoattention-actualizar", codigo=1, dice="no compila")
        atender = lambda: self.man._nanoattention(self.man.ejecutar, self.man.version_en_disco)["estado"]  # noqa: E731
        with mock.patch.object(self.man, "con_red", lambda: False):
            self.assertEqual((atender(), atender()), ("aplazado", "aplazado"))
        self.assertEqual(len(self.lanzadas()), 2, "sin red no se condena")
        with mock.patch.object(self.man, "con_red", lambda: True):
            self.assertEqual((atender(), atender()), ("fallido", "aplazado"))
        self.assertEqual(len(self.lanzadas()), 3)

    def test_sin_el_modelo_de_comprobar_espera(self):
        self.comprobador.return_value = None
        self.assertEqual(self.atender()["estado"], "aplazado")
        self.assertEqual(self.lanzadas(), [])

    def test_respeta_una_vuelta_atras_hasta_que_hay_otra_version(self):
        vuelta = Path(self.raiz("nanoattention"), ".volver")
        vuelta.write_text(f"estado=completada\nactual=versiones/{VIEJA}\nanterior=versiones/{self.fijada}\n")
        self.assertEqual(self.atender()["estado"], "al_dia")
        self.assertEqual(self.lanzadas(), [])
        vuelta.write_text(f"estado=completada\nactual=versiones/{VIEJA}\nanterior=versiones/v0.1\n")
        self.assertEqual(self.atender()["estado"], "completado")
        self.assertEqual(self.lanzadas()[0], "nanoattention-actualizar --instalar --forzar")


class AnadirUnMotor(Base):
    """Brida solo añade sola el motor que necesita un modelo de la persona."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import desinstalar_motor, generar
        self.modelo = os.path.join(self.casa, "modelo")
        os.makedirs(self.modelo, exist_ok=True)
        self.catalogo = {"m": {"motor": "mflux", "ruta": self.modelo}}
        self.parchear(desinstalar_motor, "_catalogo", lambda: self.catalogo)
        self.recursos = []
        self.parchear(generar, "recursos", lambda: self.recursos)

    def puede(self, ident: str = "mflux") -> bool:
        return self.reconciliar.puede_anadirse(ident)[0]

    def test_el_que_necesita_un_modelo_si(self):
        self.assertTrue(self.puede())
        self.catalogo = {}
        self.recursos.append({"motor": "mflux", "carpeta": "diffusion_models"})
        self.assertTrue(self.puede(), "también los de imagen y vídeo, que no están en el catálogo de chat")

    def test_para_nada_mas(self):
        casos = {"ningún modelo": {}, "solo lo admite": {"m": {"motor": "omlx", "motores": ["mflux"], "ruta": self.modelo}},
                 "sin descargar": {"m": {"motor": "mflux", "ruta": self.casa + "/no-esta"}}}
        for caso, catalogo in casos.items():
            with self.subTest(caso):
                self.catalogo = catalogo
                self.assertFalse(self.puede())

    def test_ni_ajeno_ni_desinstalado_ni_vetado_ni_sin_sitio(self):
        from gestor_modelos import motores_desinstalados
        integrado = {"nombre": "Otro", "gestion": "registro", "origen": {"tipo": "github-release"}}
        real = self.motores.registro
        self.catalogo["o"] = {"motor": "otro", "ruta": self.modelo}
        with parches_motores.parchear(self.motores, "registro", lambda: {**real(), "otro": integrado}):
            self.assertFalse(self.puede("otro"), "integrado, pero no del catálogo de Brida")
        with mock.patch("gestor_modelos.espacio.shutil.disk_usage", lambda r: SimpleNamespace(free=1024 ** 3)):
            self.assertFalse(self.puede())
        self.motores.vetar_version("mflux", "0.1", "la dejó", causa="persona")
        self.assertFalse(self.puede())
        os.unlink(self.motores.MALOS)
        os.unlink(self.motores.MARCADOR_VETOS)
        self.assertTrue(self.puede())
        motores_desinstalados.anotar("mflux", estado=motores_desinstalados.HECHO)
        self.assertFalse(self.puede())

    def test_en_un_mac_pequeno_basta_con_que_quepa(self):
        gib = 1024 ** 3
        guardas = lambda libre, falta: self.reconciliar.guardas_instalacion(  # noqa: E731
            "mflux", tam=gib, ocupado=lambda i: False, espacio=lambda r: libre * gib, falta=falta)[0]
        self.assertEqual((guardas(20, True), guardas(5, True), guardas(20, False)), (True, False, False))

    def test_todo_lo_automatico_pasa_por_ahi(self):
        from gestor_modelos import motores_autoinstalar, reparar_rutas
        self.catalogo = {}
        self.parchear(self.reconciliar, "deseados", lambda **k: {"mflux": {"razones": ["politica"]}})
        self.parchear(self.motores, "ultima_version", mock.Mock(side_effect=AssertionError("no lo necesita nadie")))
        salida = self.reconciliar.aplicar({}, _automatico=True)
        self.assertEqual((salida["error"] or {}).get("codigo"), "firma", salida)
        self.assertEqual(self.firmas, [])
        with self.assertRaisesRegex(RuntimeError, "ningún modelo"):
            motores_autoinstalar.lanzar("mflux")
        with self.assertRaisesRegex(reparar_rutas.ErrorEntrada, "ningún modelo"):
            reparar_rutas._instalador_gestionado("mflux", None, firmar=True)


class OrdenesAntiguas(Base):
    """Las copias que dejó una Brida anterior en `~/.local/bin` se relevan por un enlace, y se guardan."""

    ANTIGUA = '#!/usr/bin/env python3\n"""Mantiene Qwegn (qwegnai/qwegn), el motor.\n"""\n'

    def setUp(self):
        super().setUp()
        from gestor_modelos import ordenes_antiguas
        self.oa = ordenes_antiguas
        shutil.rmtree(self.oa._carpeta(), ignore_errors=True)
        for orden in self.oa.CABECERAS:
            self.orden(orden)
        self.sitio = Path(self.casa, ".local/bin/qwegn-actualizar")
        self.sitio.write_text(self.ANTIGUA)

    def test_las_cabeceras_son_las_de_las_ordenes_de_brida(self):
        for orden, cabecera in self.oa.CABECERAS.items():
            self.assertTrue(cabecera.match((BIN / orden).read_bytes()), orden)

    def test_se_releva_con_copia_y_no_se_insiste_si_la_persona_la_repone(self):
        hecho, = self.oa.relevar()
        self.assertEqual(os.readlink(self.sitio), rutas.orden_propia("qwegn-actualizar"))
        self.assertEqual(Path(hecho["copia"]).read_text(), self.ANTIGUA)
        self.assertEqual(self.oa.relevar(), [])
        self.sitio.unlink()
        self.sitio.write_text(self.ANTIGUA)
        self.assertEqual(self.oa.relevar(), [])
        self.assertFalse(self.sitio.is_symlink())

    def test_lo_que_no_dejo_brida_no_se_toca(self):
        self.sitio.write_text("#!/bin/sh\n# mi guion: Mantiene Qwegn (qwegnai/qwegn)\n")
        self.assertEqual(self.oa.relevar(), [])
        self.assertFalse(self.sitio.is_symlink())

    def test_una_que_no_se_puede_no_frena_a_las_demas(self):
        otra = self.sitio.with_name("strata-actualizar")
        otra.write_text('#!/usr/bin/env python3\n"""Mantiene Strata (Niko1221/Strata), el motor.\n"""\n')
        real = self.oa._enlazar

        def enlazar(orden, destino):
            if orden == "qwegn-actualizar":
                raise PermissionError("sin permiso")
            real(orden, destino)

        self.parchear(self.oa, "_enlazar", enlazar)
        self.assertEqual([("fallo" in x, x["orden"]) for x in self.oa.relevar()],
                         [(True, "qwegn-actualizar"), (False, "strata-actualizar")])
        self.assertEqual((self.sitio.read_text(), otra.is_symlink()), (self.ANTIGUA, True))

    def test_el_enlace_sigue_a_brida_si_se_mueve_y_se_va_con_ella(self):
        self.sitio.unlink()
        self.sitio.symlink_to("/Applications/Otra.app/Contents/Resources/backend/bin/qwegn-actualizar")
        self.oa.relevar()
        self.assertEqual(os.readlink(self.sitio), rutas.orden_propia("qwegn-actualizar"))
        self.oa.retirar_enlaces()
        self.assertFalse(os.path.lexists(self.sitio))

    def test_solo_lo_hace_la_brida_instalada(self):
        """Un repositorio o una copia de compilación no se quedan con las órdenes de la persona."""
        from gestor_modelos import agentes_brida as ab
        for ubicacion, retiradas, veces in ((None, False, 1), ("codigo", False, 0), (None, True, 0)):
            with self.subTest(ubicacion=ubicacion, retiradas=retiradas), \
                    mock.patch.object(rutas, "aislado", lambda: False), \
                    mock.patch.object(ab, "_motivo_ubicacion", lambda: ubicacion), \
                    mock.patch.object(ab, "_retiradas", lambda: retiradas), \
                    mock.patch.object(ab, "_terminar", return_value=None), mock.patch.object(ab, "_relevar_gestor_antiguo", return_value=None), \
                    mock.patch.object(self.oa, "relevar") as relevar:
                ab.reintentar()
                self.assertEqual(relevar.call_count, veces)


class Recomendados(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import recomendaciones
        self.rec, self.pedidos = recomendaciones, []

    def quizas(self, ahora: float) -> bool:
        return self.rec.quizas_recalcular(ahora=ahora, lanzar=lambda orden, **k: self.pedidos.append(orden))

    def test_la_primera_sin_esperar_y_las_demas_cada_doce_horas(self):
        ahora = time.time()
        self.assertTrue(self.quizas(ahora))
        self.assertEqual([os.path.basename(self.pedidos[0][0]), *self.pedidos[0][1:]], ["modelos-recomendar", "--si-vieja"])
        self.assertFalse(self.quizas(ahora + 60), "sin red no se reintenta en cada vuelta del vigilante")
        self.assertTrue(self.quizas(ahora + 901))
        Path(self.rec.SALIDA).write_text("{}")
        self.assertFalse(self.quizas(ahora + 5000))
        os.utime(self.rec.SALIDA, (ahora - 12 * 3600 - 1,) * 2)
        self.assertTrue(self.quizas(ahora + 5000))

    def calcular(self, error: Exception) -> None:
        from gestor_modelos import hardware, hf
        fila = {"repo": "org/modelo", "gated": False}
        with mock.patch.object(hf, "listar", return_value=[fila]), mock.patch.object(hf, "info_modelo", side_effect=error), \
                mock.patch.object(hardware, "perfil", return_value={"chip": "Apple M9", "ram_gib": 64, "techo_wired_gib": 48}):
            self.rec.calcular(token="")

    def test_la_red_que_se_corta_a_medias_no_borra_la_lista(self):
        from gestor_modelos import hf
        Path(self.rec.SALIDA).write_text('{"candidatos": [{"repo": "org/ayer"}]}')
        for error in (hf.ErrorRed("sin red"), hf.ErrorRemoto("demasiadas peticiones", 429)):
            with self.assertRaises(hf.ErrorRemoto):
                self.calcular(error)
            self.assertEqual(self.rec.leer(), {"candidatos": [{"repo": "org/ayer"}]})
        for error in (hf.ErrorRemoto("error del servidor", 503), TimeoutError("se cortó al leer")):
            with self.assertRaises(type(error)):
                self.calcular(error)
            self.assertEqual(self.rec.leer(), {"candidatos": [{"repo": "org/ayer"}]})
        self.calcular(hf.NoEncontrado("ya no está", 404))   # eso sí es un descarte
        self.assertEqual(self.rec.leer()["descartes"], {"org/modelo": "ya no está"})

    def test_la_red_que_se_corta_con_candidatos_ya_calculados_tampoco_pisa_la_lista(self):
        from gestor_modelos import catalogo_magnitude, catalogo_motores, hf, hardware, memoria, motores, novedades, procesos
        Path(self.rec.SALIDA).write_text('{"candidatos": [{"repo": "org/ayer"}]}')
        perfil = {"chip": "Apple M5 Max", "ram_gib": 64, "techo_wired_gib": 52,
                  "wired_reposo_gib": 4, "ancho_banda_gbs": 300}
        info = {"sha": "a" * 40, "pipeline_tag": "text-generation", "tags": ["mlx"],
                "archivos": [{"ruta": "modelo.safetensors", "tam": 20 * 1024**3}],
                "config": {"num_hidden_layers": 8, "hidden_size": 1024, "num_attention_heads": 8,
                           "num_key_value_heads": 2, "max_position_embeddings": 32768}}

        def desmedido():
            raise hf.RespuestaExcesiva("la respuesta supera el máximo permitido de 9 bytes")

        def detalle(repo, revision, token):
            if repo == "org/malo":
                raise hf.ErrorRemoto("error del servidor", 503)
            return {**info, "repo": repo}

        for modulo, atributo, valor in (
            (hf, "listar", lambda *a, **k: [{"repo": "org/bueno"}, {"repo": "org/malo"}]),
            (hf, "info_modelo", detalle),
            (hf, "completar_config", lambda datos, _: datos),
            (motores, "candidatos", lambda formato, tipo: [("mlx", {}, True)] if formato == "mlx" else []),
            (motores, "instalable", lambda ident: False),
            (self.rec, "instalados", lambda: set()),
            (self.rec, "evaluaciones", lambda repo, token: None),
            (self.rec.origen_modelo, "lo_que_tengo", lambda: {}),
            (self.rec, "leer_radar_loras_cache", lambda: None),
            (hardware, "perfil", lambda: perfil),
            (self.rec.ajuste, "calibracion", lambda: {}),
            (self.rec.disco, "leer", lambda: None),
            (catalogo_magnitude, "listar", lambda: []),
            (catalogo_motores, "listar", lambda *a, **k: []),
            (novedades, "leer_cache_motores", lambda: {}),
            (procesos, "presion_memoria", lambda: 1),
            (procesos, "memoria_disponible", lambda: {"disponible_gib": 40}),
            (procesos, "wired_gib", lambda: 6.0),
            (memoria, "margen_sistema_gib", lambda *_a: 8.0),
        ):
            self.parchear(modulo, atributo, valor)
        with self.assertRaises(hf.ErrorRemoto):
            self.rec.calcular(token="")
        self.assertEqual(self.rec.leer(), {"candidatos": [{"repo": "org/ayer"}]})
        self.parchear(hf, "info_modelo", lambda repo, revision, token: {**info, "repo": repo, "archivos": [
            {"ruta": "config.json", "tam": 9}, *info["archivos"]]} if repo == "org/bueno" else desmedido())
        self.rec.calcular(token="")
        self.assertEqual([c["repo"] for c in self.rec.leer()["candidatos"]], ["org/bueno"], "lo que publica uno no congela a los demás")
        self.parchear(hf, "info_modelo", detalle)
        os.unlink(self.rec.SALIDA)
        self.rec.calcular(token="")
        self.assertEqual([c["repo"] for c in self.rec.leer()["candidatos"]], ["org/bueno"], "sin lista anterior, vale la que hay")


# Lo que no lanza el vigilante: quién lo hace dentro de Brida y cuándo.
OTRA_VIA = {
    "mcode-catalogo": ("modelos-sincronizar", "cuando cambia un modelo"),
    "mcode-config": ("modelos-sincronizar", "cuando cambia un modelo"),
    "omp-modelos": ("modelos-sincronizar", "cuando cambia un modelo"),
    "gentle-shell-config": ("modelos-sincronizar", "cuando cambia un modelo"),
    "magnitude-actualizar": ("../gestor_modelos/instalar_motor.py", "lo pide la persona: es un servicio experimental y no se mantiene solo"),
}
# Órdenes que solo quedan para quien las tenga en un guion suyo: delegan en `motores-registro-actualizar`, que lanza la pasada.
RETIRADAS = {"omlx-actualizar", "ollama-actualizar"}


class NadaSinDueno(Base):
    """Una tarea periódica sin quien la lance dentro de Brida solo funciona donde alguien la lanza por fuera."""

    def vigilante(self):
        for nombre in ("modelos-control", "mcode-servidor"):   # el vigilante carga la primera al importarse
            os.symlink(BIN / nombre, os.path.join(self.ordenes, nombre))
        return cargar("modelos-vigilante", self.casa)

    @staticmethod
    def solo_lo_periodico(guion) -> None:
        """La vuelta entera, `vigilar()`, sin lo que mira el estado del Mac: si alguien quita una llamada, se nota."""
        cuerpo = inspect.getsource(guion.vigilar)
        propias = {n for n in re.findall(r"\b([a-z_]+)\(", cuerpo) if inspect.isfunction(getattr(guion, n, None))}
        for nombre in propias - {"vigilar", "extras_v2", "vigilar_recomendados", "vigilar_busqueda", "vigilar_pruebas_pesadas",
                                 "vigilar_splash", "log",
                                 "cargar_json", "guardar_json"}:
            setattr(guion, nombre, mock.Mock(return_value=None))
        guion.con_plazo = lambda *_: (False, None)
        guion.mc.catalogo = lambda: {}
        guion.mc.estado = lambda: {"modelos": [], "sueltos": [], "wired_gib": 1}
        os.makedirs(os.path.dirname(guion.mc.CATALOGO), exist_ok=True)
        Path(guion.mc.CATALOGO).write_text('{"modelos": {}}')

    def lanzado_por_el_vigilante(self) -> set[str]:
        """Las órdenes y los `quizas*` que de verdad se ejecutan en una vuelta del vigilante con todo por hacer."""
        guion = self.vigilante()
        self.solo_lo_periodico(guion)
        self.todas_las_ordenes()
        for ident in MOTORES:
            self.poner(ident)
        for pieza in PIEZAS:
            self.poner(pieza)
        self.parchear(self.man, "_nanoattention", lambda lanzar, version, _sitio: self.man._veredicto(
            *lanzar(self.man.MOTORES["nanoattention"].orden), "x", "x"))
        hechas: set[str] = set()
        de_verdad = subprocess.Popen

        def lanzar(orden, *args, **opciones):
            if not opciones.get("start_new_session"):   # una consulta, no algo que se deja corriendo
                return de_verdad(orden, *args, **opciones)
            hechas.add(os.path.basename(orden[0]))
            if "gestor_modelos.actualizaciones_elemento" in orden:   # la pasada va en otro proceso: aquí, a continuación
                self.pasadas.append(orden[orden.index("gestor_modelos.actualizaciones_elemento") + 1:])
            return SimpleNamespace(pid=1)

        self.pasadas: list[list[str]] = []
        for modulo, funcion in self.periodicas():
            real = getattr(modulo, funcion)

            def anotada(*args, _real=real, _nombre=f"{modulo.__name__}.{funcion}", **kwargs):
                hechas.add(_nombre)
                return _real(*args, **kwargs)

            self.parchear(modulo, funcion, anotada)
        with mock.patch.object(subprocess, "Popen", lanzar), mock.patch.object(rutas, "aislado", lambda: False), \
                contextlib.redirect_stdout(io.StringIO()) as dicho:
            guion.vigilar()
        self.assertTrue(self.pasadas, f"la vuelta no ha lanzado la pasada: {dicho.getvalue()[-1500:]}")
        for argumentos in self.pasadas:
            self.assertEqual(argumentos[:2], ["automatico", "--aplicar"])
            self.pasada()
        return hechas | {linea.split()[0] for linea in self.lanzadas()}

    @staticmethod
    def periodicas():
        """Los `quizas*` del paquete: por convenio, lo que alguien tiene que llamar cada cierto tiempo."""
        import importlib
        for archivo in sorted(Path(LIB, "gestor_modelos").glob("*.py")):
            for funcion in re.findall(r"^def (quizas\w*)\(", archivo.read_text(encoding="utf-8"), re.MULTILINE):
                yield importlib.import_module(f"gestor_modelos.{archivo.stem}"), funcion

    def test_cada_tarea_periodica_la_lanza_el_vigilante(self):
        hechas = self.lanzado_por_el_vigilante()
        ordenes = {p.name for p in BIN.iterdir() if re.search(r"-(actualizar|config|catalogo|skills|gentle)$", p.name)}
        ordenes |= {"runtimes-locales", "modelos-recomendar", "omp-modelos"}
        quizas = {f"{m.__name__}.{f}" for m, f in self.periodicas()}
        self.assertGreaterEqual(len(quizas), 6)
        for orden in RETIRADAS:
            self.assertIn("queda retirado", (BIN / orden).read_text(encoding="utf-8"), orden)
        self.assertEqual((ordenes | quizas) - set(OTRA_VIA) - RETIRADAS - hechas, set(),
                         "nadie las lanza dentro de Brida: añádelas al vigilante o explica en OTRA_VIA quién lo hace")
        self.assertEqual(set(OTRA_VIA) & hechas, set(), "ya las lanza la pasada: sobran en OTRA_VIA")

    def test_quien_se_dice_que_lo_lanza_lo_lanza(self):
        for orden, (quien, cuando) in OTRA_VIA.items():
            lineas = [x for x in (BIN / quien).read_text(encoding="utf-8").splitlines() if not x.lstrip().startswith("#")]
            self.assertTrue(any(re.search(rf"\b{orden}\b", x) for x in lineas), f"{orden}: {quien}, {cuando}")

    def test_la_pasada_mantiene_cada_motor_y_cada_pieza(self):
        self.lanzado_por_el_vigilante()
        for ident, mantenedor in self.man.MOTORES.items():
            self.assertIn(" ".join(mantenedor.orden), self.lanzadas(), ident)
        for pieza in self.man.PIEZAS:
            self.assertIn(f"runtimes-locales --solo {pieza} --forzar", self.lanzadas(), pieza)


if __name__ == "__main__":
    unittest.main()
