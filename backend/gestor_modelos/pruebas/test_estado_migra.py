"""El estado real vive donde ya está (el HOME) y nada lo vuelve a partir.

Tres bloques, todos con HOME, TMPDIR y BRIDA_CONFIG_DIR aislados dentro del espacio reservado de pruebas y un
subproceso por escenario (`rutas` resuelve la raíz al importar):

1. La regla de autodetección: sin «estado» en `raices.json`, un estado del HOME con contenido público gana al volumen,
   así que retirar el anclaje no parte el estado. Un HOME que solo guarda claves y registros de firma no cuenta.
2. Los consumidores (motores_prueba, pruebas_pesadas, panel, mantenimiento_app, privacidad, primera_ejecucion y los
   CLI de ~/.local/bin) resuelven el estado con `rutas`, nunca con una ruta literal. Se prueba la rama de PRODUCCIÓN
   (sin `GESTOR_PRUEBA`): la rama aislada ya acertaba antes y no detectaría nada.
3. El migrador `fusionar`: informe en seco por omisión, añade solo lo ausente, nunca sobrescribe, trata los secretos
   y los registros de firma como opacos (fixtures con modo 000: si el código los abriera, la prueba fallaría) y deja
   respaldo, marca de destino y vuelta atrás.
"""

from __future__ import annotations

import ast
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

BIN = entorno.binarios(LIB)

SECRETO = "SECRETO-QUE-NUNCA-DEBE-SALIR"
SECRETO_OBJETIVO = "OBJETIVO-DEL-ENLACE-NO-DEBE-COPIARSE"


class Base(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="estado-migra-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(self._limpiar)
        self.home = os.path.join(self.raiz, "home")
        self.config = os.path.join(self.raiz, "config")
        self.tmp = os.path.join(self.raiz, "tmp")
        for d in (self.home, self.config, self.tmp):
            os.makedirs(d)
        self.estado_home = os.path.join(self.home, ".local", "state", "modelos-motores")

    def _limpiar(self):
        for raiz, dirs, archivos in os.walk(self.raiz):
            for nombre in dirs + archivos:
                ruta = os.path.join(raiz, nombre)
                if not os.path.islink(ruta):
                    try:
                        os.chmod(ruta, 0o700)
                    except OSError:
                        pass
        shutil.rmtree(self.raiz, True)

    def escribir(self, carpeta, rel, contenido="x", modo=None):
        ruta = os.path.join(carpeta, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(contenido)
        if modo is not None:
            os.chmod(ruta, modo)
        return ruta

    def raices(self, datos):
        with open(os.path.join(self.config, "raices.json"), "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def py(self, codigo, extra=None, home=None):
        """Ejecuta `codigo` en un subproceso limpio, con el HOME aislado y sin GESTOR_PRUEBA."""
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": home or self.home,
            "TMPDIR": self.tmp,
            "LANG": "es_ES.UTF-8",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONPATH": LIB,
            "BRIDA_CONFIG_DIR": self.config,
        }
        env.update(extra or {})
        return subprocess.run(
            [sys.executable, "-c", textwrap.dedent(codigo)],
            capture_output=True, text=True, env=env, cwd=self.raiz, timeout=120,
        )

    def py_json(self, codigo, **kw):
        r = self.py(codigo, **kw)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout.strip().splitlines()[-1])


# --------------------------------------------------------------------------------------------------------------
# 1. Regla de autodetección
# --------------------------------------------------------------------------------------------------------------


class TestReglaDeAutodeteccion(Base):
    # El origen se calcula con los mismos parámetros que el import (raices_efectivas), no con los por defecto:
    # con el volumen real autodetectado y el HOME de la prueba, los por defecto leerían el estado real.
    RESOLVER = """
        import json
        from gestor_modelos import rutas
        try:
            cfg_nvme = "nvme" in rutas._leer_raices_config(rutas.RAICES_CONFIG)
            origen = rutas.estado_por_defecto(rutas.NVME, cfg_nvme, rutas.home_ajeno())[1]
        except rutas.EstadoPartido:
            origen = "partido"
        print(json.dumps({"estado": rutas.ESTADO, "origen": origen, "error": rutas.RAICES_ERROR}))
    """

    def test_un_estado_del_home_con_contenido_gana_al_volumen(self):
        self.escribir(self.estado_home, "medidas.jsonl", "{}\n")
        res = self.py_json(self.RESOLVER)
        self.assertEqual(res["estado"], self.estado_home)
        self.assertEqual(res["origen"], "home")

    def test_retirar_el_anclaje_no_parte_el_estado(self):
        """El escenario real: raices.json anclaba «estado» al HOME; se retira la clave y el estado sigue en el HOME."""
        nvme = os.path.join(self.raiz, "vol", "AI")
        os.makedirs(nvme)
        self.escribir(self.estado_home, "detectados.json", "[]")
        self.raices({"nvme": nvme, "estado": self.estado_home})
        self.assertEqual(self.py_json(self.RESOLVER)["estado"], self.estado_home)
        self.raices({"nvme": nvme})  # anclaje retirado
        res = self.py_json(self.RESOLVER)
        self.assertEqual(res["estado"], self.estado_home, "sin el ancla el estado volvió al volumen")
        self.assertNotEqual(res["estado"], os.path.join(nvme, "estado", "modelos-motores"))

    def test_el_anclaje_explicito_manda_sobre_el_home(self):
        otro = os.path.join(self.raiz, "otro-estado")
        os.makedirs(otro)
        self.escribir(self.estado_home, "medidas.jsonl")
        self.raices({"estado": otro})
        self.assertEqual(self.py_json(self.RESOLVER)["estado"], otro)

    def test_un_home_que_solo_guarda_secretos_y_firmas_no_cuenta_como_contenido(self):
        """Después de una migración el HOME conserva la carpeta con claves y registros de firma: no es «estado»."""
        e = self.estado_home
        self.escribir(e, "cursor.key", SECRETO, 0o000)
        self.escribir(e, "firma-brida.json", SECRETO, 0o000)
        self.escribir(e, "firma-nonces.json.lock", "", 0o000)
        self.escribir(e, "cuentas.json", SECRETO, 0o000)
        self.escribir(e, "firmas-privadas/sello.key", SECRETO, 0o000)
        self.escribir(e, ".DS_Store", "")
        os.symlink("/nonexistent/destino", os.path.join(e, "detectados.json"))  # enlace de compatibilidad
        os.chmod(os.path.join(e, "firmas-privadas"), 0o700)
        res = self.py_json(self.RESOLVER)
        self.assertNotEqual(res["estado"], e)
        self.assertNotEqual(res["origen"], "home")

    def test_decide_con_lstat_sin_abrir_el_archivo_publico(self):
        self.escribir(self.estado_home, "vigilante.json", "{}", 0o000)
        self.assertEqual(self.py_json(self.RESOLVER)["estado"], self.estado_home)

    # -- Qué cuenta como «estado con contenido» ------------------------------------------------------

    def _con_volumen(self):
        nvme = os.path.join(self.raiz, "vol", "AI")
        os.makedirs(nvme)
        self.raices({"nvme": nvme})
        return os.path.join(nvme, "estado", "modelos-motores")

    def test_una_carpeta_oculta_no_hace_que_el_home_parezca_tener_estado(self):
        volumen = self._con_volumen()
        self.escribir(volumen, "detectados.json", "[]")
        self.escribir(self.estado_home, ".metadata/marker.json", "{}")
        self.escribir(self.estado_home, ".Spotlight-V100/store.db", "x")
        self.escribir(self.estado_home, ".estado-oculto.json", "{}")  # un archivo oculto de la raíz tampoco cuenta
        res = self.py_json(self.RESOLVER)
        self.assertEqual(res["estado"], volumen, "una carpeta oculta bastó para elegir el HOME")
        self.assertNotEqual(res["origen"], "home")

    def test_el_contenido_solo_cuenta_en_la_raiz_del_estado(self):
        """Una subcarpeta (trabajos, cachés) nunca basta: los lectores leen los archivos de la raíz."""
        volumen = self._con_volumen()
        self.escribir(volumen, "detectados.json", "[]")
        self.escribir(self.estado_home, "trabajos/24fc096f.json", "{}")
        self.escribir(self.estado_home, "cabeceras-comfyui/x.json", "{}")
        res = self.py_json(self.RESOLVER)
        self.assertEqual(res["estado"], volumen, "un HOME con solo subcarpetas dejó a la app sin vigilante.json")

    def test_un_archivo_vacio_o_un_directorio_con_nombre_de_archivo_no_cuentan(self):
        volumen = self._con_volumen()
        self.escribir(volumen, "detectados.json", "[]")
        self.escribir(self.estado_home, "vigilante.json", "")  # vacío: el lector vería un estado vacío
        os.makedirs(os.path.join(self.estado_home, "disco.json"))  # directorio, no archivo
        self.assertEqual(self.py_json(self.RESOLVER)["estado"], volumen)

    def test_un_archivo_publico_en_la_raiz_si_cuenta_aunque_haya_ocultos_y_opacos(self):
        self.escribir(self.estado_home, ".metadata/marker.json", "{}")
        self.escribir(self.estado_home, "cursor.key", SECRETO, 0o000)
        self.escribir(self.estado_home, "vigilante.json", "{}")
        self.assertEqual(self.py_json(self.RESOLVER)["estado"], self.estado_home)

    def test_la_raiz_del_estado_no_cambia_durante_el_proceso(self):
        """Python resuelve una vez al importar: un archivo que aparece después en el HOME no mueve `estado()`."""
        volumen = self._con_volumen()
        res = self.py_json(f"""
            import json, os
            from gestor_modelos import rutas
            antes = rutas.estado("vigilante.json")
            os.makedirs({self.estado_home!r}, exist_ok=True)
            open(os.path.join({self.estado_home!r}, "medidas.jsonl"), "w").write("{{}}")
            print(json.dumps({{"antes": antes, "despues": rutas.estado("vigilante.json"),
                               "reresuelto": rutas.estado_por_defecto(rutas.NVME)[0]}}))
        """)
        self.assertEqual(res["antes"], os.path.join(volumen, "vigilante.json"))
        self.assertEqual(res["despues"], res["antes"])
        self.assertEqual(res["reresuelto"], self.estado_home, "el contenido sí cuenta si se vuelve a preguntar a la regla")

    def test_con_la_migracion_al_volumen_hecha_el_estado_sigue_en_el_volumen(self):
        nvme = os.path.join(self.raiz, "vol", "AI")
        os.makedirs(nvme)
        self.raices({"nvme": nvme})
        self.escribir(self.estado_home, "detectados.json", "[]")  # un escritor antiguo rompió un enlace
        self.escribir(os.path.join(self.home, ".local", "state"), "brida-migracion.json",
                      json.dumps({"version": "1", "estado": "migrada"}))
        res = self.py_json(self.RESOLVER)
        self.assertEqual(res["origen"], "migrada")
        self.assertEqual(res["estado"], os.path.join(nvme, "estado", "modelos-motores"))

    def test_rutas_nombre_opaco_cubre_firmas_secretos_y_cuentas(self):
        for nombre in ("firma-brida.json", "firma-nonces.json.lock", "firmas-privadas", "cursor.key", "cuentas.json",
                       "token-hf.txt", "api-key.json", "x.pem", "descargas.json.lock", ".DS_Store"):
            self.assertTrue(rutas.nombre_opaco(nombre), nombre)
        for nombre in ("medidas.jsonl", "vigilante.json", "detectados.json", "peticiones.jsonl", "trabajos"):
            self.assertFalse(rutas.nombre_opaco(nombre), nombre)


class TestEstadoPartido(Base):
    """Con estado público en el HOME y en el volumen, y sin «estado» declarado, no se elige una raíz parcial en
    silencio: ESTADO queda sin raíz (placeholder que no existe), el error es accionable y la escritura lo dice
    antes de tocar nada. Todo con HOME, volumen y raices.json de fixture."""

    RESOLVER = """
        import json
        from gestor_modelos import rutas
        print(json.dumps({"estado": rutas.ESTADO, "error": rutas.RAICES_ERROR, "partido": rutas.ESTADO_PARTIDO,
                          "placeholder": rutas.ESTADO_NO_DECLARADO}))
    """

    def _con_volumen(self):
        nvme = os.path.join(self.raiz, "vol", "AI")
        os.makedirs(nvme)
        self.raices({"nvme": nvme})
        return os.path.join(nvme, "estado", "modelos-motores")

    def _home_y_volumen_con_estado(self):
        volumen = self._con_volumen()
        self.escribir(self.estado_home, "vigilante.json", "{}")
        self.escribir(volumen, "detectados.json", "[]")
        return volumen

    def test_home_y_volumen_con_estado_distinto_fallan_de_forma_explicita(self):
        volumen = self._home_y_volumen_con_estado()
        res = self.py_json(self.RESOLVER)
        self.assertIsNotNone(res["error"], "el conflicto debe fallar, no elegir una raíz")
        self.assertIsNotNone(res["partido"])
        self.assertEqual(res["estado"], res["placeholder"], "ESTADO sin raíz: ni HOME ni volumen")
        self.assertNotEqual(res["estado"], self.estado_home)
        self.assertNotEqual(res["estado"], volumen)
        for ruta in (self.estado_home, volumen, "«estado»", "migracion_estado fusionar"):
            self.assertIn(ruta, res["partido"], f"el mensaje debe citar {ruta}")

    def test_la_escritura_se_detiene_con_el_mismo_mensaje_accionable(self):
        self._home_y_volumen_con_estado()
        r = self.py("""
            import json
            from gestor_modelos import rutas
            try:
                rutas.exigir_nvme()
                print(json.dumps({"ok": True}))
            except rutas.SinNvme as e:
                print(json.dumps({"ok": False, "msg": str(e)}))
        """)
        self.assertEqual(r.returncode, 0, r.stderr)
        res = json.loads(r.stdout.strip().splitlines()[-1])
        self.assertFalse(res["ok"], "exigir_nvme debe impedir la escritura con el estado partido")
        self.assertIn("«estado»", res["msg"])

    def test_el_cli_de_fusion_funciona_con_el_estado_partido(self):
        """La salida accionable del mensaje (fusionar en seco) debe poder ejecutarse con el conflicto activo."""
        volumen = self._home_y_volumen_con_estado()
        r = self.py(f"""
            import sys
            from gestor_modelos import migracion_estado as m
            sys.exit(m.main(["fusionar", "--origen", {volumen!r}, "--destino", {self.estado_home!r}]))
        """)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("Traceback", r.stderr)

    def test_solo_el_home_con_contenido_gana_sin_error(self):
        self._con_volumen()  # volumen existente pero sin estado
        self.escribir(self.estado_home, "vigilante.json", "{}")
        res = self.py_json(self.RESOLVER)
        self.assertIsNone(res["error"])
        self.assertEqual(res["estado"], self.estado_home)

    def test_migrada_con_ambos_gana_el_volumen_sin_error(self):
        volumen = self._home_y_volumen_con_estado()
        self.escribir(os.path.join(self.home, ".local", "state"), "brida-migracion.json",
                      json.dumps({"version": "1", "estado": "migrada"}))
        res = self.py_json(self.RESOLVER)
        self.assertIsNone(res["error"])
        self.assertEqual(res["estado"], volumen)

    def test_un_estado_declarado_con_ambos_no_falla_y_manda(self):
        """Esta máquina tiene «estado» en raices.json: con ambos lados con contenido no debe aparecer el conflicto."""
        volumen = self._home_y_volumen_con_estado()
        otro = os.path.join(self.raiz, "estado-declarado")
        os.makedirs(otro)
        self.raices({"nvme": os.path.dirname(os.path.dirname(volumen)), "estado": otro})
        res = self.py_json(self.RESOLVER)
        self.assertIsNone(res["error"], "un estado declarado no debe conflictuar con el HOME y el volumen")
        self.assertEqual(res["estado"], otro)

    def test_home_ajeno_con_volumen_solo_autodetectado_no_conflictua(self):
        """Copia desechable: el volumen real no es alternativa, así que no se lee ni hay conflicto."""
        self.escribir(self.estado_home, "vigilante.json", "{}")
        res = self.py_json(self.RESOLVER)
        self.assertIsNone(res["error"])
        self.assertEqual(res["estado"], self.estado_home)


# --------------------------------------------------------------------------------------------------------------
# 2. Consumidores
# --------------------------------------------------------------------------------------------------------------


class TestConsumidoresUsanRutas(Base):
    def setUp(self):
        super().setUp()
        self.estado = os.path.join(self.raiz, "estado-real")  # distinto del HOME antiguo y del volumen
        os.makedirs(self.estado)
        nvme = os.path.join(self.raiz, "vol", "AI")
        os.makedirs(nvme)
        self.raices({"nvme": nvme, "estado": self.estado})

    def rutas_de(self, modulo, nombres):
        codigo = f"""
            import json
            from gestor_modelos import {modulo} as m
            print(json.dumps({{n: getattr(m, n) for n in {nombres!r}}}))
        """
        return self.py_json(codigo)

    def assertEnEstado(self, ruta):
        self.assertTrue(ruta.startswith(self.estado + os.sep), f"{ruta} no está bajo {self.estado}")
        self.assertNotIn(".local/state/modelos-motores", ruta)

    def test_motores_prueba(self):
        res = self.rutas_de("motores_prueba", ["REGISTRO", "PRUEBA_EN_CURSO", "ESTADO", "TURNO"])
        for ruta in res.values():
            self.assertEnEstado(ruta)

    def test_pruebas_pesadas(self):
        res = self.rutas_de("pruebas_pesadas", ["DIR", "ESTADO", "RESULTADOS", "INFORME", "AVISOS", "MUESTRAS",
                                                "INTENTOS", "CERRADURA", "SALIDA_RUNNER"])
        self.assertEqual(res["DIR"], self.estado)
        for nombre, ruta in res.items():
            if nombre != "DIR":
                self.assertEnEstado(ruta)

    def test_mantenimiento_app(self):
        self.assertEnEstado(self.rutas_de("mantenimiento_app", ["MARCA_PRUEBA"])["MARCA_PRUEBA"])

    def test_privacidad_barre_los_logs_del_estado_resuelto(self):
        codigo = """
            import json
            from gestor_modelos import privacidad
            print(json.dumps(list(privacidad.patrones_registros())))
        """
        patrones = self.py_json(codigo)
        self.assertIn(self.estado + "/*.log", patrones)
        self.assertFalse([p for p in patrones if p.endswith(".local/state/modelos-motores/*.log")])

    def test_privacidad_sigue_funcionando_como_script_suelto(self):
        """El filtro de mlx-serve corre con `python -I privacidad.py --filtro`: sin el paquete importable."""
        r = subprocess.run([sys.executable, "-I", os.path.join(LIB, "gestor_modelos", "privacidad.py"), "--filtro"],
                           input=b'  > "privado"\nnormal\n', capture_output=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, b'  > "[redactado]"\nnormal\n')

    def test_la_senal_del_panel_se_publica_en_el_estado_resuelto(self):
        codigo = """
            import json
            from gestor_modelos import panel
            print(json.dumps({"marca": panel.avisar("prueba")}))
        """
        marca = self.py_json(codigo)["marca"]
        self.assertEqual(marca, os.path.join(self.estado, "refresco-panel"))
        self.assertTrue(os.path.isfile(marca))
        self.assertFalse(os.path.exists(os.path.join(self.estado_home, "refresco-panel")))

    def test_primera_ejecucion_informa_el_estado_efectivo(self):
        codigo = """
            import json
            from gestor_modelos import primera_ejecucion as p
            print(json.dumps(p._valores({"nvme": %r}) ["estado"]))
        """ % os.path.join(self.raiz, "vol", "AI")
        self.assertEqual(self.py_json(codigo), os.path.join(self.raiz, "vol", "AI", "estado", "modelos-motores"))

    def test_el_cerrojo_del_servidor_de_motor_cuelga_del_estado_resuelto(self):
        codigo = """
            import json
            from gestor_modelos import servidor_motor_control as s
            with s._cerrojo("mcode"):
                pass
            print(json.dumps(True))
        """
        self.assertTrue(self.py_json(codigo))
        self.assertTrue(os.path.isfile(os.path.join(self.estado, "servidor-motor-mcode.lock")))

    # CLI de ~/.local/bin: no se importan (arrancan servicios); el contrato se comprueba sobre su AST.
    ASIGNACIONES = {
        "mcode-servidor": ("PETICIONES_REG", "PRUEBA_EN_CURSO"),
        "modelos-control": ("ESTADO_MOTORES",),
        "modelos-vigilante": ("DIR",),
        "megakernel-actualizar": ("PRUEBA_LOG",),
    }

    def _arboles(self, nombre):
        rutas_fuente = entorno.fuentes_servidor() if nombre == "mcode-servidor" else [os.path.join(BIN, nombre)]
        for ruta in rutas_fuente:
            if not os.path.isfile(ruta):
                self.skipTest(f"no hay {ruta}")
            yield ruta, ast.parse(Path(ruta).read_text(encoding="utf-8"), filename=ruta)

    def test_los_cli_asignan_el_estado_desde_rutas(self):
        for nombre, variables in self.ASIGNACIONES.items():
            arboles = list(self._arboles(nombre))
            for variable in variables:
                valores = [n.value for _, arbol in arboles for n in ast.walk(arbol) if isinstance(n, ast.Assign)
                           and any(isinstance(t, ast.Name) and t.id == variable for t in n.targets)]
                self.assertTrue(valores, f"{nombre}: falta {variable}")
                for v in valores:
                    fuente = ast.unparse(v)
                    self.assertIn("rutas", fuente, f"{nombre}.{variable} no sale de rutas: {fuente}")
                    self.assertNotIn("modelos-motores", fuente, f"{nombre}.{variable} lleva la ruta literal")

    def test_los_cli_no_llevan_la_carpeta_del_estado_escrita_a_mano(self):
        for nombre in self.ASIGNACIONES:
            arboles = list(self._arboles(nombre))
            for _, arbol in arboles:
                documentos = {id(n.body[0].value) for n in ast.walk(arbol)
                              if isinstance(n, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                              and n.body and isinstance(n.body[0], ast.Expr)
                              and isinstance(getattr(n.body[0], "value", None), ast.Constant)}
                for n in ast.walk(arbol):
                    if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in documentos:
                        self.assertNotIn(".local/state/modelos-motores", n.value, f"{nombre}: ruta literal «{n.value[:60]}»")


# --------------------------------------------------------------------------------------------------------------
# 3. Migrador: fusionar / deshacer-fusion
# --------------------------------------------------------------------------------------------------------------

PRELUDIO = """
    import json, os, sys
    from gestor_modelos import migracion_estado as m
    ORIGEN, DESTINO = sys.argv[1], sys.argv[2]
"""


class TestFusionDeEstado(Base):
    def setUp(self):
        super().setUp()
        self.origen = os.path.join(self.raiz, "volumen", "estado", "modelos-motores")  # la evidencia
        self.destino = os.path.join(self.raiz, "real", "modelos-motores")  # el estado real
        # Solo en el origen:
        self.escribir(self.origen, "solo-origen.json", '{"o": 1}')
        self.escribir(self.origen, "trabajos/24fc096f.json", '{"t": 1}')
        # En los dos:
        self.escribir(self.origen, "igual.json", "mismo")
        self.escribir(self.destino, "igual.json", "mismo")
        self.escribir(self.origen, "distinto.json", "version del origen")
        self.escribir(self.destino, "distinto.json", "version del destino")
        self.escribir(self.destino, "solo-destino.json", "d")
        # Opacos: contenido centinela y modo 000; abrirlos, hashearlos o copiarlos hace fallar la prueba.
        for rel in ("firma-brida.json", "firma-nonces.json", "firma-operador.json", "cursor.key", "cuentas.json",
                    "firmas-privadas/sello.key", "descargas.json.lock", "firma-brida.json.lock"):
            self.escribir(self.origen, rel, SECRETO, 0o000)
        os.chmod(os.path.join(self.origen, "firmas-privadas"), 0o000)
        os.symlink("/nonexistent", os.path.join(self.origen, "enlace.json"))
        self.escribir(self.origen, ".migracion-estado.json", "{}")  # marca del volumen: no se copia al destino
        self.antes_destino = self.instantanea(self.destino)
        self.antes_origen = self.instantanea(self.origen)

    @staticmethod
    def instantanea(carpeta):
        """(ruta, tamaño, modo) de todo lo que hay; no abre ningún archivo."""
        res = {}
        for raiz, dirs, archivos in os.walk(carpeta):
            if os.access(raiz, os.R_OK | os.X_OK):
                for nombre in dirs + archivos:
                    ruta = os.path.join(raiz, nombre)
                    st = os.lstat(ruta)
                    res[os.path.relpath(ruta, carpeta)] = (st.st_size, stat.S_IMODE(st.st_mode))
            else:
                dirs[:] = []
        return res

    def correr(self, cuerpo, extra=None):
        r = subprocess.run(
            [sys.executable, "-c", textwrap.dedent(PRELUDIO) + textwrap.dedent(cuerpo), self.origen, self.destino],
            capture_output=True, text=True, cwd=self.raiz, timeout=120,
            env={"PATH": "/usr/bin:/bin", "HOME": self.home, "TMPDIR": self.tmp, "LANG": "es_ES.UTF-8",
                 "PYTHONDONTWRITEBYTECODE": "1", "PYTHONPATH": LIB, "BRIDA_CONFIG_DIR": self.config, **(extra or {})},
        )
        return r

    def correr_json(self, cuerpo):
        r = self.correr(cuerpo)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn(SECRETO, r.stdout + r.stderr)
        return json.loads(r.stdout.strip().splitlines()[-1])

    # -- informe en seco ----------------------------------------------------------------------------------------

    def test_el_informe_en_seco_clasifica_y_no_cambia_nada(self):
        res = self.correr_json("print(json.dumps(m.informe_fusion(ORIGEN, DESTINO)))")
        self.assertEqual(res["modo"], "informe-en-seco")
        self.assertEqual([a["ruta"] for a in res["a_añadir"]], ["solo-origen.json", "trabajos/24fc096f.json"])
        self.assertEqual([d["ruta"] for d in res["difieren"]], ["distinto.json"])
        self.assertEqual(res["resumen"]["iguales"], 1)
        opacos = set(res["omitidos_opacos"])
        for rel in ("firma-brida.json", "firma-nonces.json", "firma-operador.json", "cursor.key", "cuentas.json",
                    "firmas-privadas/", "descargas.json.lock", "firma-brida.json.lock"):
            self.assertIn(rel, opacos)
        self.assertEqual(res["resumen"]["omitidos_enlaces"], 1)
        self.assertEqual(self.instantanea(self.destino), self.antes_destino)
        self.assertEqual(self.instantanea(self.origen), self.antes_origen)
        self.assertFalse(os.path.exists(os.path.join(self.home, ".local")), "el informe en seco no crea ni el cerrojo")
        self.assertEqual(res["bloqueos"], [])

    def test_la_orden_por_omision_es_el_informe_en_seco(self):
        r = subprocess.run(
            [sys.executable, "-m", "gestor_modelos.migracion_estado", "fusionar", "--origen", self.origen,
             "--destino", self.destino],
            capture_output=True, text=True, cwd=self.raiz, timeout=120,
            env={"PATH": "/usr/bin:/bin", "HOME": self.home, "TMPDIR": self.tmp, "PYTHONPATH": LIB,
                 "PYTHONDONTWRITEBYTECODE": "1", "BRIDA_CONFIG_DIR": self.config},
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(r.stdout)["modo"], "informe-en-seco")
        self.assertEqual(self.instantanea(self.destino), self.antes_destino)

    # -- aplicar --------------------------------------------------------------------------------------------------

    def aplicar(self):
        return self.correr_json("print(json.dumps(m.fusionar(ORIGEN, DESTINO)))")

    def test_fusionar_añade_solo_lo_ausente_y_nunca_sobrescribe(self):
        res = self.aplicar()
        self.assertEqual(res["modo"], "aplicado")
        d = self.destino
        self.assertEqual(Path(d, "solo-origen.json").read_text(), '{"o": 1}')
        self.assertEqual(Path(d, "trabajos", "24fc096f.json").read_text(), '{"t": 1}')
        self.assertEqual(Path(d, "distinto.json").read_text(), "version del destino")
        self.assertEqual(Path(d, "igual.json").read_text(), "mismo")
        self.assertEqual(Path(d, "solo-destino.json").read_text(), "d")
        # Nada opaco ni oculto llega al destino, y el origen queda intacto.
        for rel in ("firma-brida.json", "cursor.key", "cuentas.json", "firmas-privadas", "enlace.json",
                    ".migracion-estado.json", "descargas.json.lock"):
            self.assertFalse(os.path.lexists(os.path.join(d, rel)), rel)
        self.assertEqual(self.instantanea(self.origen), self.antes_origen)
        self.assertEqual([x for x in os.listdir(os.path.dirname(d)) if ".fusionando-" in x], [], "sobró el staging")

    def test_fusionar_deja_marca_de_destino_y_respaldo_con_hashes(self):
        res = self.aplicar()
        marca = json.loads(Path(self.destino, ".fusion-estado.json").read_text())
        self.assertEqual(len(marca["fusiones"]), 1)
        self.assertEqual(marca["fusiones"][0]["añadidos"], 2)
        self.assertEqual(marca["fusiones"][0]["respaldo"], res["respaldo"])
        manifiesto = json.loads(Path(res["respaldo"], "manifiesto.json").read_text())
        self.assertEqual(manifiesto["fase"], "completa")
        self.assertEqual(sorted(manifiesto["añadidos"]), ["solo-origen.json", "trabajos/24fc096f.json"])
        for dato in manifiesto["añadidos"].values():
            self.assertEqual(len(dato["sha256"]), 64)
        self.assertNotIn(SECRETO, Path(res["respaldo"], "manifiesto.json").read_text())

    def test_un_nombre_que_aparece_durante_la_fusion_no_se_sobrescribe(self):
        """Carrera: el destino gana el nombre entre el plan y la publicación; `os.link` no sobrescribe."""
        cuerpo = """
            real = os.link
            def con_carrera(src, dst, *a, **k):
                if dst.endswith("solo-origen.json") and not os.path.exists(dst):
                    with open(dst, "w") as f:
                        f.write("ESCRITO-POR-OTRO")
                return real(src, dst, *a, **k)
            os.link = con_carrera
            print(json.dumps(m.fusionar(ORIGEN, DESTINO)))
        """
        res = self.correr_json(cuerpo)
        self.assertEqual(Path(self.destino, "solo-origen.json").read_text(), "ESCRITO-POR-OTRO")
        self.assertNotIn("solo-origen.json", [a["ruta"] for a in res["a_añadir"]])
        self.assertEqual(Path(self.destino, "trabajos", "24fc096f.json").read_text(), '{"t": 1}')

    def test_con_un_escritor_activo_no_fusiona_ni_toca_nada(self):
        self.escribir(self.destino, "descargas.json.lock", "")
        cuerpo = """
            import fcntl
            fd = os.open(os.path.join(DESTINO, "descargas.json.lock"), os.O_RDWR)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                m.fusionar(ORIGEN, DESTINO)
            except m.MigracionError as e:
                print(json.dumps({"error": str(e)}))
        """
        res = self.correr_json(cuerpo)
        self.assertIn("cerrojos tomados", res["error"])
        self.assertFalse(os.path.exists(os.path.join(self.destino, "solo-origen.json")))

    def test_destino_enlace_o_igual_al_origen_se_rechaza(self):
        enlace = os.path.join(self.raiz, "enlace-estado")
        os.symlink(self.destino, enlace)
        cuerpo = f"""
            for o, d in ((ORIGEN, ORIGEN), (ORIGEN, {enlace!r}), (ORIGEN, os.path.join(ORIGEN, "trabajos"))):
                try:
                    m.fusionar(o, d)
                except m.MigracionError as e:
                    print(json.dumps({{"rechazo": str(e)[:60]}}))
                else:
                    raise SystemExit("debía rechazarse")
        """
        r = self.correr(cuerpo)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.count("rechazo"), 3)
        self.assertEqual(self.instantanea(self.destino), self.antes_destino)

    def test_no_fusiona_en_circulo(self):
        self.aplicar()
        cuerpo = """
            try:
                m.fusionar(DESTINO, ORIGEN)   # el destino ya lleva la marca de fusión: no puede ser origen
            except m.MigracionError as e:
                print(json.dumps({"error": str(e)}))
        """
        self.assertIn("en círculo", self.correr_json(cuerpo)["error"])

    # -- La copia a staging no sigue enlaces ni acepta un origen cambiado ------------------------------

    CUERPO_RACE = """
        import shutil
        OBJETIVO = os.path.join(os.path.dirname(ORIGEN), "objetivo-secreto.txt")
        with open(OBJETIVO, "w") as f:
            f.write("{secreto}")
        fugas = []
        real_rmtree = shutil.rmtree
        def vigila(ruta, *a, **k):
            for raiz, _, archivos in os.walk(ruta):
                for nombre in archivos:
                    try:
                        if "{secreto}" in open(os.path.join(raiz, nombre), errors="ignore").read():
                            fugas.append(nombre)
                    except OSError:
                        pass
            return real_rmtree(ruta, *a, **k)
        shutil.rmtree = vigila
        def cambiar(rel):
            ruta = os.path.join(ORIGEN, rel)
            tmp = ruta + ".cambio"
            os.symlink(OBJETIVO, tmp)
            os.replace(tmp, ruta)
        {preparar}
        try:
            m.fusionar(ORIGEN, DESTINO)
            error = None
        except m.MigracionError as e:
            error = str(e)
        print(json.dumps({{"error": error, "fugas": fugas,
                           "staging": sorted(n for n in os.listdir(os.path.dirname(DESTINO)) if "staging" in n),
                           "publicado": os.path.exists(os.path.join(DESTINO, "solo-origen.json"))
                                        or os.path.exists(os.path.join(DESTINO, "trabajos"))}}))
    """

    def _race(self, preparar):
        res = self.correr_json(self.CUERPO_RACE.format(secreto=SECRETO_OBJETIVO, preparar=textwrap.dedent(preparar)
                                                       .replace("\n", "\n        ")))
        self.assertIsNotNone(res["error"], "una fusión con el origen cambiado debía rechazarse")
        self.assertEqual(res["fugas"], [], "el contenido del enlace llegó al staging")
        self.assertEqual(res["staging"], [])
        self.assertFalse(res["publicado"], "se publicó algo de un origen que cambió")
        self.assertEqual(self.instantanea(self.destino), self.antes_destino)
        return res

    def test_origen_sustituido_por_enlace_entre_el_plan_y_la_copia_se_rechaza(self):
        self._race("""
            plan_real = m._plan_fusion
            def plan_y_cambio(*a, **k):
                plan = plan_real(*a, **k)
                cambiar("solo-origen.json")
                return plan
            m._plan_fusion = plan_y_cambio
        """)

    def test_origen_sustituido_por_enlace_justo_despues_de_abrirlo_se_rechaza(self):
        """La ventana del hallazgo: el archivo se abre, se cambia por un enlace y la copia sigue ese enlace."""
        self._race("""
            real_open = os.open
            vistos = []
            def espia(ruta, flags, *a, **k):
                fd = real_open(ruta, flags, *a, **k)
                if os.path.basename(str(ruta)) == "solo-origen.json" and not flags & (os.O_WRONLY | os.O_RDWR) \
                        and not vistos:
                    vistos.append(1)
                    cambiar("solo-origen.json")
                return fd
            os.open = espia
        """)

    def test_origen_sustituido_por_enlace_justo_antes_de_abrirlo_se_rechaza(self):
        self._race("""
            real_open = os.open
            vistos = []
            def espia(ruta, flags, *a, **k):
                if os.path.basename(str(ruta)) == "solo-origen.json" and not flags & (os.O_WRONLY | os.O_RDWR) \
                        and not vistos:
                    vistos.append(1)
                    cambiar("solo-origen.json")
                return real_open(ruta, flags, *a, **k)
            os.open = espia
        """)

    def test_una_subcarpeta_del_origen_sustituida_por_enlace_se_rechaza(self):
        """`O_NOFOLLOW` solo vigila el último componente: la carpeta intermedia también debe abrirse sin enlaces."""
        self._race("""
            os.makedirs(os.path.join(os.path.dirname(OBJETIVO), "trampa"), exist_ok=True)
            with open(os.path.join(os.path.dirname(OBJETIVO), "trampa", "24fc096f.json"), "w") as f:
                f.write("{secreto}")
            plan_real = m._plan_fusion
            def plan_y_cambio(*a, **k):
                plan = plan_real(*a, **k)
                tmp = os.path.join(ORIGEN, "trabajos.cambio")
                os.symlink(os.path.join(os.path.dirname(OBJETIVO), "trampa"), tmp)
                shutil.rmtree(os.path.join(ORIGEN, "trabajos"))
                os.rename(tmp, os.path.join(ORIGEN, "trabajos"))
                return plan
            m._plan_fusion = plan_y_cambio
        """.replace("{secreto}", SECRETO_OBJETIVO))

    def test_un_origen_modificado_mientras_se_copia_se_rechaza(self):
        self._race("""
            real_open = os.open
            vistos = []
            def espia(ruta, flags, *a, **k):
                fd = real_open(ruta, flags, *a, **k)
                if os.path.basename(str(ruta)) == "solo-origen.json" and not flags & (os.O_WRONLY | os.O_RDWR) \
                        and not vistos:
                    vistos.append(1)
                    with open(os.path.join(ORIGEN, "solo-origen.json"), "a") as f:
                        f.write("-cambiado")
                return fd
            os.open = espia
        """)

    def test_el_informe_en_seco_no_abre_un_archivo_ajeno_si_una_carpeta_del_origen_cambia_a_enlace(self):
        """El plan también hashea el origen (para decidir «igual»): sin seguir enlaces intermedios ni abrir el objetivo."""
        self.escribir(self.origen, "trabajos/igual-sub.json", "mismo-sub")
        self.escribir(self.destino, "trabajos/igual-sub.json", "mismo-sub")
        self.antes_destino = self.instantanea(self.destino)
        cuerpo = """
            objetivo_dir = os.path.join(os.path.dirname(ORIGEN), "trampa")
            os.makedirs(objetivo_dir)
            with open(os.path.join(objetivo_dir, "igual-sub.json"), "w") as f:
                f.write("{secreto}")
            ino_objetivo = os.stat(os.path.join(objetivo_dir, "igual-sub.json")).st_ino
            abiertos, cambiado = [], []
            real_open = os.open
            def espia(ruta, flags, *a, **k):
                if os.path.basename(str(ruta)) in ("trabajos", "igual-sub.json") and not cambiado \
                        and not flags & (os.O_WRONLY | os.O_RDWR):
                    cambiado.append(1)
                    tmp = os.path.join(ORIGEN, "trabajos.cambio")
                    os.symlink(objetivo_dir, tmp)
                    import shutil
                    shutil.rmtree(os.path.join(ORIGEN, "trabajos"))
                    os.rename(tmp, os.path.join(ORIGEN, "trabajos"))
                fd = real_open(ruta, flags, *a, **k)
                if os.fstat(fd).st_ino == ino_objetivo:
                    abiertos.append(str(ruta))
                return fd
            os.open = espia
            try:
                informe = m.informe_fusion(ORIGEN, DESTINO)
                error = None
            except m.MigracionError as e:
                informe, error = None, str(e)
            print(json.dumps({{"abiertos": abiertos, "cambiado": bool(cambiado), "error": error,
                               "conflictos": (informe or {{}}).get("conflictos", [])}}))
        """.format(secreto=SECRETO_OBJETIVO)
        res = self.correr_json(cuerpo)
        self.assertTrue(res["cambiado"], "la prueba no llegó a cambiar la carpeta")
        self.assertEqual(res["abiertos"], [], "el plan abrió el archivo al que apuntaba el enlace")
        self.assertTrue(res["error"] or res["conflictos"], "un origen que cambió debía marcarse, no darse por bueno")

    def test_la_copia_conserva_contenido_modo_y_fecha(self):
        origen = os.path.join(self.origen, "solo-origen.json")
        os.chmod(origen, 0o640)
        os.utime(origen, (1_700_000_000, 1_700_000_123))
        self.aplicar()
        copia = os.path.join(self.destino, "solo-origen.json")
        self.assertEqual(Path(copia).read_text(), '{"o": 1}')
        self.assertEqual(stat.S_IMODE(os.stat(copia).st_mode), 0o640)
        self.assertEqual(int(os.stat(copia).st_mtime), 1_700_000_123)

    # -- deshacer ---------------------------------------------------------------------------------------------

    def test_deshacer_quita_lo_añadido_y_conserva_lo_que_cambio(self):
        self.aplicar()
        Path(self.destino, "solo-origen.json").write_text("EDITADO DESPUES")
        res = self.correr_json("print(json.dumps(m.deshacer_fusion(DESTINO)))")
        self.assertEqual(res["quitados"], ["trabajos/24fc096f.json"])
        self.assertEqual(res["conservados_por_haber_cambiado"], ["solo-origen.json"])
        self.assertFalse(os.path.exists(os.path.join(self.destino, "trabajos")), "la carpeta creada queda vacía y se quita")
        self.assertEqual(Path(self.destino, "distinto.json").read_text(), "version del destino")
        marca = json.loads(Path(self.destino, ".fusion-estado.json").read_text())
        self.assertEqual(marca["fusiones"], [])


if __name__ == "__main__":
    unittest.main()
