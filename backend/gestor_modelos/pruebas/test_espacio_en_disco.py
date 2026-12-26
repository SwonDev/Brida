# portabilidad: fixture sintético — modelos, discos y procesos inventados dentro del aislamiento de pruebas
"""Las conversaciones que guardan los motores, el tamaño real de lo que se borra y lo borrado que sigue ocupando."""

from __future__ import annotations

import os
import subprocess
import time
from unittest import mock

from gestor_modelos import rutas
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import test_desinstalar_motor as comun
from gestor_modelos.pruebas import _parches_motores as parches_motores

GIB = 1024 ** 3
MIB = 1024 ** 2


class TestEnSubproceso(comun.unittest.TestCase):
    @comun.unittest.skipIf(comun.INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        with mock.patch.object(comun, "MODULO", "gestor_modelos.pruebas.test_espacio_en_disco"):
            comun.TestEnSubproceso("test_en_subproceso").debug()


@comun.unittest.skipUnless(comun.INTERNO, "se ejecuta en el subproceso aislado")
class TestTamanoReal(comun.unittest.TestCase):
    def setUp(self):
        self.raiz = comun.tempfile.mkdtemp(prefix="tamano-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(comun.shutil.rmtree, self.raiz, True)
        self.a, self.b = os.path.join(self.raiz, "a"), os.path.join(self.raiz, "b")
        comun._escribir(os.path.join(self.a, "original"), 4 * MIB)
        os.makedirs(self.b)

    def test_un_enlace_duro_cuenta_una_vez_y_solo_si_se_borran_todos_sus_nombres(self):
        from gestor_modelos.tamano_real import liberable
        os.link(os.path.join(self.a, "original"), os.path.join(self.b, "otro"))
        self.assertEqual((liberable(self.a), liberable(self.b)), (0, 0))
        self.assertEqual(liberable(self.a, self.b), 4 * MIB)
        self.assertEqual(liberable(self.a, self.a, self.b), 4 * MIB, "la misma carpeta dos veces no suma dos veces")

    def test_un_clon_no_libera_nada_mientras_quede_el_otro(self):
        from gestor_modelos.tamano_real import liberable
        r = subprocess.run(["/bin/cp", "-c", os.path.join(self.a, "original"), os.path.join(self.b, "clon")],
                           capture_output=True)
        if r.returncode:
            self.skipTest("este disco no clona archivos")
        self.assertEqual((liberable(self.a), liberable(self.b)), (0, 0))
        self.assertEqual(liberable(self.a, self.b), 4 * MIB)

    def test_no_sigue_enlaces(self):
        from gestor_modelos.tamano_real import liberable
        os.symlink(self.a, os.path.join(self.b, "enlace"))
        self.assertEqual(liberable(self.b), 0)


class TestConversaciones(comun.Base):
    def setUp(self):
        super().setUp()
        self.catalogo({
            "grande": {"nombre": "Grande", "motor": "splash", "contexto": 524288, "parallel_slots": 4},
            "chico": {"nombre": "Chico", "motor": "mtplx", "contexto": 65536},
            "sin-cache": {"nombre": "Sin caché", "motor": "llamacpp"},
        })
        self.util.guardar_json(rutas.OVERRIDES, {})

    def guardar(self, motor: str, modelo: str, tamano=MIB) -> str:
        base = {"splash": ("splash", "cache"), "mtplx": ("mtplx", "sesiones")}[motor]
        ruta = os.path.join(self.nvme, *base, modelo)
        comun._escribir(os.path.join(ruta, "kv.slots"), tamano)
        return ruta

    @staticmethod
    def pide(modelo: str, uso: int, **campos) -> dict:
        return {"motor": "splash", "modelo": modelo, "deseado": 20, "minimo": 6, "fijada": None, "uso": uso, **campos}

    def test_el_limite_por_omision_es_el_5_por_ciento_y_deja_100_gb_libres(self):
        gb = 1000 ** 3
        self.assertEqual(self.conv.limite(0, (2000 * gb, 1500 * gb)), int(100 * gb // GIB))
        self.assertEqual(self.conv.limite(0, (2000 * gb, 130 * gb)), int(30 * gb // GIB))
        self.assertEqual(self.conv.limite(0, (2000 * gb, 90 * gb)), 0)
        # Lo que ya ocupan no baja el límite: si no, se movería solo al usarlo.
        self.assertEqual(self.conv.limite(20 * gb, (2000 * gb, 110 * gb)), self.conv.limite(0, (2000 * gb, 130 * gb)))
        self.conv.fijar_limite("40")
        self.assertEqual(self.conv.limite(0, (2000 * gb, 90 * gb)), 40, "lo que fija la persona manda")

    def test_el_reparto_respeta_lo_fijado_y_nunca_se_pasa(self):
        piden = [self.pide("a", 3), self.pide("b", 2, fijada=12), self.pide("c", 1)]
        self.assertEqual(self.conv.calcular_reparto(piden, 100), {"splash/b": 12, "splash/a": 20, "splash/c": 20})
        justo = self.conv.calcular_reparto(piden, 40)
        self.assertEqual(justo["splash/b"], 12)
        self.assertLessEqual(sum(justo.values()), 40)
        self.assertTrue(6 <= justo["splash/c"] <= 20)
        # Sin sitio para los dos, deja de guardar el que hace más que no se usa.
        self.assertEqual(self.conv.calcular_reparto(piden, 20), {"splash/b": 12, "splash/c": 0, "splash/a": 8})
        self.assertEqual(self.conv.calcular_reparto(piden, None)["splash/a"], 20, "sin poder medir el disco, lo de siempre")

    def test_una_cuota_fijada_que_no_es_un_numero_entero_de_gb_se_queda_como_se_escribio(self):
        self.assertEqual([self.conv.en_gib(x) for x in ("512M", "1.5G", "12G", "1T", "0", "mucho")], [0.5, 1.5, 12, 1024, 0, None])
        for escrita, orden in (("512M", "512M"), ("1.5G", "1.5G"), ("12G", "12G"), ("0", "0")):
            self.util.guardar_json(rutas.OVERRIDES, {"grande": {"cache_disco": escrita}})
            self.conv.repartir()
            self.assertEqual(self.conv.aplicar_cuota("grande", ["s", "--max-cache-disk", escrita]), ["s", "--max-cache-disk", orden])
        self.util.guardar_json(rutas.OVERRIDES, {"grande": {"cache_disco": "512M"}})
        ruta = self.guardar("splash", "grande")
        self.conv.pasada()
        self.assertTrue(os.listdir(ruta), "medio GB no es cero: lo suyo se queda")
        fila = self.conv.estado()["conversaciones"][0]
        self.assertEqual((fila["limite_gib"], fila["fijado"]), (0.5, True))
        self.assertEqual(self.conv.calcular_reparto([self.pide("a", 2, fijada=2.5), self.pide("b", 1)], 10), {"splash/b": 7})

    def test_en_una_carpeta_comun_lo_fijado_con_decimales_limita_a_todos(self):
        self.catalogo({m: {"nombre": m, "motor": "mlx-serve"} for m in ("a", "b")})
        self.util.guardar_json(rutas.OVERRIDES, {"a": {"extra_args": ["--prefix-cache-disk", "512M"]}})
        self.conv.fijar_limite("0")
        self.assertEqual(self.conv.aplicar_cuota("b", ["x", "--prefix-cache-disk", "8GB"]), ["x", "--prefix-cache-disk", "1GB"])

    def test_a_quien_le_toca_cero_se_le_vacia_lo_que_tenia_al_apagarse(self):
        grande, chico = self.guardar("splash", "grande"), self.guardar("mtplx", "chico")
        self.procesos = f"/x/splash serve-native --cache-dir {grande} --max 4\n"
        self.conv.fijar_limite("0")
        self.conv.pasada()
        self.assertEqual((os.listdir(chico), len(os.listdir(grande))), ([], 1), "el que está en marcha espera")
        self.procesos = ""
        self.conv.pasada()
        self.assertEqual(os.listdir(grande), [])

    def test_con_la_cuota_de_omlx_puesta_a_mano_no_se_le_vacia_nada(self):
        self.catalogo({"m": {"nombre": "M", "motor": "omlx"}})
        guardado = comun._escribir(os.path.join(rutas.OMLX_SSD_CACHE, "m", "kv"), MIB)
        self.conv.fijar_limite("0")
        with mock.patch.dict(os.environ, {"BRIDA_OMLX_CACHE_MAX": "40GB"}):
            self.conv.pasada()
            self.assertTrue(os.path.isfile(guardado))
        self.conv.pasada()
        self.assertFalse(os.path.exists(guardado))

    def test_a_quien_le_toca_sitio_no_se_le_vacia_nada(self):
        ruta = self.guardar("splash", "grande")
        self.conv.fijar_limite("40")
        self.conv.pasada()
        self.assertTrue(os.listdir(ruta))

    def test_splash_pide_lo_que_ocupan_sus_peticiones_largas(self):
        self.assertEqual(self.conv._deseado({"contexto": 524288, "parallel_slots": 4}, "splash"), (24, 6))
        self.assertEqual(self.conv._deseado({"contexto": 65536}, "splash"), (16, 2))

    def test_los_lanzadores_leen_el_reparto_guardado(self):
        self.assertIsNone(self.conv.cuota("splash", "grande"), "sin reparto vale lo de siempre")
        with mock.patch.object(self.conv, "_disco", lambda _r: (2000 * 1000 ** 3, 1500 * 1000 ** 3)):
            self.conv.repartir()
        self.assertEqual((self.conv.cuota("splash", "grande"), self.conv.cuota("mtplx", "chico")), (24, 24))
        self.assertIsNone(self.conv.cuota("llamacpp", "sin-cache"))
        self.util.guardar_json(rutas.OVERRIDES, {"grande": {"motores": {"splash": {"cache_disco": "12G"}}}})
        with mock.patch.object(self.conv, "_disco", lambda _r: (2000 * 1000 ** 3, 101 * 1000 ** 3)):
            self.conv.repartir()
        self.assertEqual((self.conv.cuota("splash", "grande"), self.conv.cuota("mtplx", "chico")), (12, 0))

    def test_cada_motor_recibe_su_parte_en_su_unidad(self):
        self.util.guardar_json(self.conv.REPARTO, {"cuotas": {
            "splash/m": 12, "mtplx/m": 7, "omlx/m": 5, "mlx-serve": 9, "qwegn/m": 4, "llamacpp/m": 3, "splash/cero": 0,
            "omlx/cero": 0, "llamacpp/cero": 0}})
        for modelo, orden, esperada in (
                ("m", "s --max-cache-disk 80G", "s --max-cache-disk 12G"),
                ("m", "m --ssd-session-cache-max-size 50GB", "m --ssd-session-cache-max-size 7GB"),
                ("m", "o --paged-ssd-cache-max-size 40GB", "o --paged-ssd-cache-max-size 5GB"),
                ("m", "x --prefix-cache-disk 20GB", "x --prefix-cache-disk 9GB"),
                ("m", "q --max-concurrent-sessions 2 --cache-dir /c --port 1",
                 "q --max-concurrent-sessions 2 --cache-dir /c --ssd-cache-limit 4 --port 1"),
                ("cero", "s --persistent-cache --cache-dir /c --max-cache-disk 80G --port 1", "s --max-cache-disk 0 --port 1"),
                ("cero", "o --paged-ssd-cache-dir /c --paged-ssd-cache-max-size 40GB", "o --no-cache"),
                ("m", "l --cache-disk /c --cache-disk-max-size 16384 --port 1", "l --cache-disk /c --cache-disk-max-size 3072 --port 1"),
                ("m", "l --port 1 --cache-disk /c", "l --port 1 --cache-disk /c --cache-disk-max-size 3072"),
                ("cero", "l --cache-disk /c --cache-disk-max-size 16384 --port 1", "l --port 1"),
                ("otro", "s --max-cache-disk 80G", "s --max-cache-disk 80G")):
            self.assertEqual(" ".join(self.conv.aplicar_cuota(modelo, orden.split())), esperada)

    def test_el_gestor_arranca_cada_modelo_con_su_parte(self):
        import ast
        import sys
        from types import SimpleNamespace
        self.util.guardar_json(self.conv.REPARTO, {"cuotas": {"splash/m": 12}})
        orden = ["splash", "--max-cache-disk", "80G"]
        preparar = entorno.nodo_servidor("preparar_orden_backend")
        arrancar = entorno.nodo_servidor("_arrancar", metodo=True)
        espacio = {"sys": sys, "gestor": SimpleNamespace(comando_backend=lambda *_a: orden)}
        exec(compile(ast.Module([preparar], []), "servidor", "exec"), espacio)   # noqa: S102
        self.assertEqual(espacio["preparar_orden_backend"]("m", {"motor": "splash"}, 1)[-1], "12G")
        # El otro arranque vive dentro de una función larga con procesos de verdad: basta con que pase por el mismo sitio.
        self.assertIn("aplicar_cuota(ident, self.comando_backend(ident, spec))", ast.unparse(arrancar))

    def test_vaciar_espera_a_que_el_modelo_se_apague(self):
        ruta = self.guardar("splash", "grande")
        self.procesos = f"/x/splash serve-native --cache-dir {ruta} --max 4\n"
        self.assertIsNone(self.conv.vaciar(ruta))
        self.assertTrue(os.listdir(ruta))
        self.assertTrue(next(x for x in self.conv.estado()["conversaciones"] if x["ruta"] == ruta)["por_vaciar"])
        self.conv.pasada()
        self.assertTrue(os.listdir(ruta), "sigue en marcha")
        self.procesos = f"/x/splash serve-native --cache-dir {ruta}-otro\n"
        self.conv.pasada()
        self.assertEqual(os.listdir(ruta), [])
        self.assertFalse(self.conv._pendientes())

    def test_al_quitar_un_modelo_se_van_las_suyas(self):
        suya, otra = self.guardar("splash", "grande"), self.guardar("mtplx", "chico")
        self.procesos = f"/x/splash serve-native --cache-dir {suya} --max 4\n"
        self.assertEqual((self.conv.quitar_modelo("grande"), len(os.listdir(suya))), (0, 1), "en marcha no se tocan")
        self.procesos = ""
        self.assertEqual(self.conv.quitar_modelo("grande"), MIB)
        self.assertFalse(os.path.exists(suya))
        self.assertTrue(os.path.exists(otra))

    def test_el_estado_dice_de_quien_son_y_las_de_un_modelo_que_ya_no_esta(self):
        self.guardar("splash", "grande", 2 * MIB)
        self.guardar("mtplx", "borrado")
        e = self.conv.estado()
        self.assertEqual([(x["modelo"], x["bytes"], x["sin_modelo"]) for x in e["conversaciones"]],
                         [("grande", 2 * MIB, False), ("borrado", MIB, True)])
        self.assertEqual((e["bytes"], e["automatico"]), (3 * MIB, True))

    def test_un_limite_fijado_se_ve_aunque_aun_no_haya_catalogo(self):
        self.catalogo({})
        self.assertEqual((self.conv.fijar_limite("40")["limite_gib"], self.conv.estado()["automatico"]), (40, False))

    # ── llama.cpp, solo si la ficha del modelo dice en qué carpeta ──
    def con_llamacpp(self, carpeta: str, *mas: str) -> str:
        self.catalogo({"charla": {"nombre": "Charla", "motor": "llamacpp", "extra_args": ["--cache-disk", carpeta, *mas]},
                       "sin-cache": {"nombre": "Sin caché", "motor": "llamacpp"}})
        return comun._escribir(os.path.join(carpeta, f"{'0a' * 8}-{'1b' * 16}.cache"), 3 * MIB)

    def test_las_de_llamacpp_cuentan_tienen_limite_y_se_vacian(self):
        carpeta = os.path.join(self.nvme, "llamacpp", "cache", "charla")
        guardada = self.con_llamacpp(carpeta)
        with mock.patch.object(self.conv, "_disco", lambda _r: (2000 * 1000 ** 3, 1500 * 1000 ** 3)):
            e = self.conv.estado()
        self.assertEqual([(x["modelo"], x["bytes"], x["limite_gib"], x["huerfana"]) for x in e["conversaciones"]],
                         [("charla", 3 * MIB, 16, False)])
        self.assertEqual([(x["nombre"], x["bytes"]) for x in self.lm.elementos({"conversaciones"}, 30)], [("Charla", 3 * MIB)])
        self.procesos = f"/x/llama-server --cache-disk {carpeta} --port 1\n"
        self.assertIsNone(self.conv.vaciar(carpeta), "en marcha espera")
        self.procesos = ""
        self.conv.pasada()
        self.assertFalse(os.path.exists(guardada))

    def test_en_la_carpeta_que_eligio_la_persona_solo_se_toca_lo_de_llamacpp(self):
        carpeta = os.path.join(self.raiz, "mis-cosas")
        suyo = comun._escribir(os.path.join(carpeta, "tesis.txt"), 10)
        guardada = self.con_llamacpp(carpeta, "--cache-disk-max-size", "2048")
        self.util.guardar_json(rutas.OVERRIDES, {"charla": {"extra_args": ["--cache-disk-max-size", "2048"]}})
        fila = self.conv.estado()["conversaciones"][0]
        self.assertEqual((fila["bytes"], fila["limite_gib"], fila["fijado"]), (3 * MIB, 2, True))
        self.assertEqual(self.conv.quitar_modelo("charla"), 3 * MIB)
        self.assertEqual((os.path.exists(suyo), os.path.exists(guardada)), (True, False))

    def test_las_de_un_modelo_que_ya_no_guarda_se_quedan_huerfanas(self):
        self.con_llamacpp(os.path.join(self.nvme, "llamacpp", "cache", "charla"))
        self.catalogo({"charla": {"nombre": "Charla", "motor": "llamacpp"}})
        self.assertEqual([(f["modelo"], bool(f.get("huerfana"))) for f in self.conv.carpetas()], [("charla", True)])

    # ── La carpeta que comparten los modelos de mlx-serve, y quizá otros programas ──
    VIEJA, NUEVA, AJENA = "0" * 16, "1" * 16, "2" * 16

    def mlx(self, modelos=("uno",), **tamanos) -> str:
        """Una carpeta común con esas huellas, sin usar desde hace una hora, y su catálogo."""
        self.base = os.path.join(self.raiz, "kv-cache")
        for nombre, mib in tamanos.items():
            self.usar(comun._escribir(self.meta(nombre.strip("_")), mib * MIB), 3600)
        self.diario = os.path.join(self.raiz, "registros", "mlx-backend.log")
        for parche in (mock.patch.dict(self.conv.COMUNES, {"mlx-serve": self.base}),
                       mock.patch("gestor_modelos.privacidad.patrones_registros", return_value=(self.diario,))):
            parche.start()
            self.addCleanup(parche.stop)
        self.catalogo({m: {"nombre": m, "motor": "mlx-serve", "ruta": f"/modelos/{m}"} for m in modelos})
        return self.base

    def meta(self, nombre: str) -> str:
        return os.path.join(self.base, nombre, "e1", "meta.json")

    def usar(self, archivo: str, hace_s: float) -> None:
        hora = time.time() - hace_s
        for ruta in (archivo, os.path.dirname(archivo), os.path.dirname(os.path.dirname(archivo))):
            os.utime(ruta, (hora, hora))

    def arranca(self, modelo: str, carpeta: str | None, contexto: str | None = None) -> None:
        """Lo que mlx-serve deja en el registro de Brida al cargar un modelo: `carpeta` es `None` si aún no tenía nada."""
        os.makedirs(os.path.dirname(self.diario), exist_ok=True)
        with open(self.diario, "a", encoding="utf-8") as f:
            f.write(f"\n=== 2026-12-24 01:00:00 · {modelo} · mlx-serve ===\nmlx-serve 26.12.6 (MLX 0.33.0)\n"
                    f"[args] model: /modelos/{modelo}\nContext size of {contexto or modelo}: 1048576 tokens (launch_flag)\n")
            if carpeta:
                f.write(f"  [disk-cache] scanned 3 persisted entries (2068.2 MB) at {self.base}/{carpeta}\n")

    def sirven(self, *modelos: str, programa="/x/mlx-serve") -> None:
        self.procesos = "".join(f"{programa} --model /modelos/{m} --serve --port 1\n" for m in modelos)

    def huerfanas(self, campo="huerfana") -> set[str]:
        return {os.path.basename(x["ruta"]) for x in self.conv.estado()["conversaciones"] if x[campo]}

    def test_al_cambiar_de_version_la_anterior_se_va_al_dia_siguiente_con_el_modelo_apagado(self):
        base = self.mlx(**{f"_{self.VIEJA}": 2, f"_{self.NUEVA}": 1})
        self.conv.fijar_limite("40")
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.usar(self.meta(self.NUEVA), 5)
        self.conv.pasada()
        self.assertEqual((self.huerfanas(), self.huerfanas("ajena")), ({self.VIEJA}, set()))
        self.assertEqual(len(os.listdir(base)), 2, "un día de margen, por si se vuelve a la versión anterior")
        self.usar(self.meta(self.VIEJA), 86400 + 60)
        self.sirven("uno")
        self.conv.pasada()
        self.assertEqual(len(os.listdir(base)), 2, "con su modelo en marcha no se quita ninguna de las suyas")
        self.sirven()
        self.conv.pasada()
        self.assertEqual(os.listdir(base), [self.NUEVA])

    def test_si_el_total_del_motor_pasa_de_su_limite_no_se_espera(self):
        base = self.mlx(**{f"_{self.VIEJA}": 3, f"_{self.NUEVA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.usar(self.meta(self.NUEVA), 5)
        self.conv.reconocer()
        with mock.patch.object(self.conv, "GIB", MIB):
            self.assertEqual(self.conv.retirar_huerfanas({"limite_gib": 40, "cuotas": {"mlx-serve": 4}}), 0, "caben las dos")
            self.assertEqual(self.conv.retirar_huerfanas({"limite_gib": 40, "cuotas": {"mlx-serve": 3}}), 3 * MIB)
        self.assertEqual(os.listdir(base), [self.NUEVA])

    def test_la_de_otro_programa_no_mete_prisa_a_las_de_brida(self):
        base = self.mlx(**{f"_{self.VIEJA}": 1, f"_{self.NUEVA}": 1, f"_{self.AJENA}": 9})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.conv.reconocer()
        with mock.patch.object(self.conv, "GIB", MIB):
            self.assertEqual(self.conv.retirar_huerfanas({"limite_gib": 5, "cuotas": {"mlx-serve": 5}}), 0)
        self.assertEqual(len(os.listdir(base)), 3)

    def test_con_dos_modelos_en_marcha_no_se_quita_la_del_que_esta_en_reposo(self):
        """«uno» lleva cargado un buen rato sin que nadie le escriba; «dos» arranca y estrena carpeta."""
        base = self.mlx(("uno", "dos"), **{f"_{self.VIEJA}": 3, f"_{self.NUEVA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("dos", None)
        self.usar(self.meta(self.NUEVA), 5)
        self.sirven("uno", "dos")
        for limite, hace in (("40", 3600), ("40", 30 * 86400), ("0", 30 * 86400)):
            with self.subTest(limite=limite, hace=hace):
                self.conv.fijar_limite(limite)
                self.usar(self.meta(self.VIEJA), hace)
                self.conv.pasada()
                self.assertEqual(sorted(os.listdir(base)), [self.VIEJA, self.NUEVA])
                self.assertEqual(self.conv._duenas("mlx-serve"), {self.VIEJA: "/modelos/uno"})

    def test_con_uno_en_reposo_y_un_programa_ajeno_en_marcha_no_se_quita_ninguna(self):
        base = self.mlx(**{f"_{self.VIEJA}": 3, f"_{self.NUEVA}": 1, f"_{self.AJENA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.usar(self.meta(self.AJENA), 5)
        self.usar(self.meta(self.VIEJA), 30 * 86400)
        self.conv.fijar_limite("0")
        for ajeno in ("/otro/mlx-serve", "mlx-serve", "(mlx-serve)"):
            with self.subTest(ajeno=ajeno):
                self.sirven("de-otro", programa=ajeno)
                self.conv.pasada()
                self.assertEqual(len(os.listdir(base)), 3, "no se sabe cuál de ellas está leyendo")

    def test_la_de_otro_programa_no_se_quita_sola_ni_cuenta_en_el_limite(self):
        """Sin modelos de mlx-serve en Brida, con el límite en 0 y el otro programa ya cerrado."""
        base = self.mlx((), **{f"_{self.AJENA}": 3})
        self.catalogo({"otro": {"nombre": "Otro", "motor": "splash"}})
        self.usar(self.meta(self.AJENA), 300)
        self.conv.fijar_limite("0")
        for hace in (300, 90 * 86400):
            self.usar(self.meta(self.AJENA), hace)
            self.conv.pasada()
            self.assertEqual(os.listdir(base), [self.AJENA])
        estado = self.conv.estado()
        self.assertEqual((self.huerfanas(), self.huerfanas("ajena"), estado["bytes"]), (set(), {self.AJENA}, 0))

    def test_con_cuota_cero_solo_se_vacia_lo_de_los_modelos_de_brida(self):
        base = self.mlx(**{f"_{self.NUEVA}": 2, f"_{self.AJENA}": 1})
        comun._escribir(os.path.join(base, "otra-cosa", "nota"), MIB)
        self.arranca("uno", self.NUEVA)
        self.conv.fijar_limite("0")
        self.sirven("uno", programa="mlx-serve")
        self.conv.pasada()
        self.assertEqual(len(os.listdir(base)), 3, "en marcha, aunque se abriera sin su ruta")
        self.sirven()
        self.conv.pasada()
        self.assertEqual(sorted(os.listdir(base)), [self.AJENA, "otra-cosa"])

    def test_la_de_otro_programa_la_quita_la_persona_cuando_nadie_la_usa(self):
        from gestor_modelos import limpieza_motores
        base = self.mlx(**{f"_{self.NUEVA}": 1, f"_{self.AJENA}": 3})
        self.arranca("uno", self.NUEVA)
        self.conv.reconocer()
        fila = {e["ruta"]: e for e in limpieza_motores.elementos({"conversaciones"}, 30)}[os.path.join(base, self.AJENA)]
        self.assertEqual(fila["bytes"], 3 * MIB)
        self.assertIn("otro programa", fila["motivo"])
        self.assertIn("no las quita sola", fila["pierde"])
        self.sirven("de-otro", programa="mlx-serve")
        self.assertFalse(limpieza_motores.borrar(fila)[0], "espera a que se apague")
        self.assertEqual(len(os.listdir(base)), 2)
        self.sirven()
        self.assertEqual(limpieza_motores.borrar(fila), (True, 3 * MIB))
        self.assertEqual(os.listdir(base), [self.NUEVA])

    def test_al_desinstalar_el_motor_se_queda_la_de_otro_programa(self):
        base = self.mlx(**{f"_{self.VIEJA}": 1, f"_{self.NUEVA}": 1, f"_{self.AJENA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.conv.reconocer()
        borra = {p for c in self.conv.de_motor("mlx-serve") for p in self.conv.borrables(c)}
        self.assertEqual(borra, {os.path.join(base, n) for n in (self.VIEJA, self.NUEVA)})

    def test_solo_se_apunta_la_carpeta_que_el_registro_da_a_ese_modelo(self):
        self.mlx(("uno", "dos"), **{f"_{self.VIEJA}": 1, f"_{self.NUEVA}": 1})
        self.arranca("uno", self.VIEJA, contexto="otro-modelo")
        self.conv.reconocer()
        self.assertEqual(self.conv._duenas("mlx-serve"), {}, "el mismo proceso cargó después otro modelo")
        with open(self.diario, "a", encoding="utf-8") as f:
            f.write(f"[args] model: /modelos/dos\n  [disk-cache] scanned 1 persisted entries (1.0 MB) at /otra/{self.NUEVA}\n")
        self.conv.reconocer()
        self.assertEqual(self.conv._duenas("mlx-serve"), {}, "de otra carpeta común")
        self.arranca("dos", self.NUEVA)
        self.conv.reconocer()
        os.unlink(self.diario)
        self.conv.reconocer()
        self.assertEqual(self.conv._duenas("mlx-serve"), {self.NUEVA: "/modelos/dos"}, "se recuerda aunque se recorte el registro")

    def test_sin_poder_mirar_los_procesos_no_se_quita_nada(self):
        from gestor_modelos import motores
        base = self.mlx(**{f"_{self.VIEJA}": 1, f"_{self.NUEVA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.usar(self.meta(self.VIEJA), 30 * 86400)
        self.conv.fijar_limite("0")
        with parches_motores.parchear(motores, "_listar_procesos", side_effect=OSError):
            self.conv.pasada()
        self.assertEqual(len(os.listdir(base)), 2)

    def test_la_de_un_modelo_que_ahora_usa_otro_motor_se_va_a_los_catorce_dias(self):
        ruta = self.guardar("mtplx", "grande")
        self.conv.fijar_limite("40")
        self.conv.pasada()
        self.assertTrue(os.path.exists(ruta))
        self.assertEqual(self.huerfanas(), {"grande"})
        self.usar(os.path.join(ruta, "kv.slots"), 15 * 86400)
        self.procesos = f"/x/mtplx serve --ssd-session-cache-dir {ruta} --port 1\n"
        self.conv.pasada()
        self.assertTrue(os.path.exists(ruta), "la está usando")
        self.procesos = ""
        self.conv.pasada()
        self.assertFalse(os.path.exists(ruta))

    def test_optimizar_espacio_ensena_la_huerfana_aparte_y_la_quita_entera(self):
        from gestor_modelos import limpieza_motores
        base = self.mlx(("uno", "dos"), **{f"_{self.VIEJA}": 3, f"_{self.NUEVA}": 1})
        self.arranca("uno", self.VIEJA)
        self.arranca("uno", self.NUEVA)
        self.usar(self.meta(self.NUEVA), 5)
        self.conv.reconocer()
        filas = {e["ruta"]: e for e in limpieza_motores.elementos({"conversaciones"}, 30)}
        suelta = filas[os.path.join(base, self.VIEJA)]
        self.assertEqual((suelta["bytes"], filas[base]["bytes"]), (3 * MIB, MIB), "nada se cuenta dos veces")
        self.assertIn("ya no usa", suelta["motivo"])
        self.sirven("dos")
        self.assertEqual(limpieza_motores.borrar(suelta), (True, 3 * MIB), "el que está en marcha es otro modelo de Brida")
        self.assertEqual(os.listdir(base), [self.NUEVA])

    def test_la_carpeta_comun_se_vacia_sin_quitar_su_enlace(self):
        self.mlx()
        destino = os.path.join(self.raiz, "otro-disco")
        comun._escribir(os.path.join(destino, self.NUEVA, "e1", "meta.json"), MIB)
        os.symlink(destino, self.base)
        self.arranca("uno", self.NUEVA)
        self.conv.reconocer()
        self.assertEqual(self.conv.vaciar(self.base), MIB)
        self.assertTrue(os.path.islink(self.base))
        self.assertEqual(os.listdir(destino), [])


class TestRetenido(comun.Base):
    LSOF = "\n".join(["p500", "f12", "tREG", "D0x1", "s85899345920", "i7", "n/private/var/x", "f13", "tREG", "D0x1", "s10", "i8",
                      "n/y", "p600", "f3", "tREG", "D0x1", "s85899345920", "i7", "n/private/var/x", "p700", "f4", "tREG", "D0x1",
                      "s2147483648", "i9", "n{conv}/kv.slots"])

    def estado(self, **kw):
        from gestor_modelos import espacio_retenido
        ordenes = {500: "/System/Library/PrivateFrameworks/UserActivity.framework/Agents/useractivityd",
                   600: "/Applications/Otra.app/Contents/MacOS/Otra", 700: "/r/splash/engine/splash"}
        conv = os.path.join(self.nvme, "splash", "cache", "grande")
        os.makedirs(conv, exist_ok=True)
        self.catalogo({"grande": {"nombre": "Grande", "motor": "splash"}})
        return espacio_retenido.estado(listar=lambda: self.LSOF.replace("{conv}", conv), orden_de=ordenes.get,
                                       ocupa=lambda _p, _d, tamano: tamano, **kw)

    def test_nombra_el_programa_dice_que_hacer_y_cuenta_cada_archivo_una_vez(self):
        e = self.estado()
        self.assertEqual([(p["programa"], p["bytes"]) for p in e["programas"]], [("useractivityd", 80 * GIB), ("splash", 2 * GIB)])
        self.assertTrue(e["avisar"])
        self.assertIn("portapapeles", e["programas"][0]["que_hacer"])
        self.assertEqual((e["programas"][1]["modelo"], e["programas"][1]["nombre_modelo"]), ("grande", "Grande"))

    def test_por_debajo_de_10_gb_no_avisa(self):
        from gestor_modelos import espacio_retenido
        with mock.patch.object(espacio_retenido, "MINIMO_BYTES", 90 * GIB):
            self.assertFalse(self.estado()["avisar"])

    def test_sin_poder_mirarlo_lo_dice(self):
        from gestor_modelos import espacio_retenido

        def falla():
            raise OSError("lsof")
        self.assertEqual(espacio_retenido.estado(listar=falla)["estado"], "sin_dato")

    def test_mide_lo_que_ocupa_un_archivo_borrado_de_verdad(self):
        from gestor_modelos import espacio_retenido
        ruta = comun._escribir(os.path.join(self.raiz, "abierto"), 4 * MIB)
        with open(ruta, "rb") as f:
            os.unlink(ruta)
            with mock.patch.object(espacio_retenido, "MINIMO_ARCHIVO", MIB):
                suyo = [p for p in espacio_retenido.estado()["programas"] if p["pid"] == os.getpid()]
            self.assertEqual(espacio_retenido._ocupa(os.getpid(), str(f.fileno()), 999), 4 * MIB)
        self.assertEqual([p["bytes"] for p in suyo], [4 * MIB])


if __name__ == "__main__":
    comun.unittest.main()
