# portabilidad: fixture sintético — modelos y motores inventados dentro de una carpeta temporal
"""Un motor solo sustituye a otro con una prueba de ese programa y esos pesos, y la prueba caduca si cambian."""
from __future__ import annotations

import ast
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import asistente_reparacion  # noqa: E402
from gestor_modelos import comparativa_motores as cm  # noqa: E402
from gestor_modelos import evidencia_motores as ev  # noqa: E402
from gestor_modelos import fallback_hardware as fh  # noqa: E402
from gestor_modelos import perfil_rendimiento, prueba_vision as pv, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

ID = "modelo-de-prueba"
VE = {"estado": pv.APTO, "aciertos": 24, "total": 24}
NO_VE = {"estado": pv.NO_APTO, "aciertos": 3, "total": 24}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="evidencia-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        for parche in (mock.patch.object(rutas, "estado", lambda nombre: os.path.join(self.tmp, "estado", nombre)),
                       mock.patch.object(pv, "RESULTADOS", os.path.join(self.tmp, "estado", "vision-motores.json"))):
            parche.start()
            self.addCleanup(parche.stop)
        os.makedirs(os.path.join(self.tmp, "estado"))
        self.pesos = self.escribir("pesos/model.safetensors", "pesos originales")
        self.escribir("pesos/config.json", "{}")
        self.spec = {"motor_elegido": "mtplx", "vision": True, "contexto": 131072, "motores": {
            m: {"motor": m, "binario": self.ejecutable(m), "ruta": os.path.dirname(self.pesos)}
            for m in ("mtplx", "llamacpp")}}

    def escribir(self, relativa: str, texto: str) -> str:
        ruta = os.path.join(self.tmp, relativa)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(texto)
        return ruta

    def ejecutable(self, motor: str, texto: str = "#!/bin/sh\n") -> str:
        ruta = self.escribir(f"motores/{motor}/1.0/bin/{motor}", texto)
        os.chmod(ruta, 0o755)
        return ruta

    def probar(self, motor: str, capacidad: str = ev.TEXTO, superada: bool = True, **mas) -> bool:
        return ev.anotar(ID, self.spec, motor, capacidad, superada, antes=ev.identidad(self.spec, motor), **mas)

    def estado(self, motor: str, capacidad: str = ev.TEXTO) -> str:
        return ev.estado(ID, self.spec, motor, capacidad)["estado"]


class TestCaducidad(Base):
    def test_sin_prueba_no_hay_evidencia(self):
        self.assertEqual(self.estado("llamacpp"), ev.SIN_MEDIR)
        self.assertTrue(self.probar("llamacpp"))
        self.assertEqual(self.estado("llamacpp"), ev.PROBADA)

    def test_otro_programa_con_la_misma_version_caduca(self):
        self.probar("llamacpp")
        self.ejecutable("llamacpp", "#!/bin/sh\n# recompilado\n")   # misma ruta y misma versión
        prueba = ev.estado(ID, self.spec, "llamacpp", ev.TEXTO)
        self.assertEqual(prueba["estado"], ev.CADUCADA)
        self.assertIn("llama.cpp", prueba["motivo"])

    def test_otra_biblioteca_del_motor_caduca(self):
        biblioteca = "motores/llamacpp/1.0/bin/libllama.dylib"
        self.escribir(biblioteca, "una")
        self.probar("llamacpp")
        self.escribir(biblioteca, "otra distinta")
        self.assertEqual(self.estado("llamacpp"), ev.CADUCADA)

    def test_un_paquete_actualizado_en_un_motor_de_python_caduca(self):
        python = self.ejecutable("mtplx")
        raiz = os.path.dirname(os.path.dirname(python))
        relativa = os.path.relpath(raiz, self.tmp)
        self.escribir(f"{relativa}/pyvenv.cfg", "")
        registro = f"{relativa}/lib/python3.14/site-packages/mlx-1.0.dist-info/RECORD"
        self.escribir(registro, "mlx/core.so,sha256=a,1")
        self.probar("mtplx")
        self.assertEqual(self.estado("mtplx"), ev.PROBADA)
        self.escribir(registro, "mlx/core.so,sha256=bb,22")
        self.assertEqual(self.estado("mtplx"), ev.CADUCADA)

    def test_otros_pesos_caducan(self):
        self.probar("llamacpp")
        self.escribir("pesos/model.safetensors", "pesos de otra revisión")
        prueba = ev.estado(ID, self.spec, "llamacpp", ev.TEXTO)
        self.assertEqual(prueba["estado"], ev.CADUCADA)
        self.assertIn("modelo", prueba["motivo"])

    def test_en_splash_otro_archivo_del_programa_caduca_y_lo_que_compila_python_no(self):
        base = "motores/splash/1.0/splash"
        python = self.escribir(f"{base}/python/bin/python3", "#!/bin/sh\n")
        os.chmod(python, 0o755)
        self.spec["motores"]["splash"] = {"motor": "splash", "binario": python, "modelo_dir": os.path.dirname(self.pesos),
                                          "draft": os.path.dirname(self.pesos)}
        for archivo in ("install/launcher.py", "engine/splash.metallib", "server/api.py", "python/lib/python3.12/ssl.py"):
            self.escribir(f"{base}/{archivo}", "una")
        for archivo in ("install/launcher.py", "engine/splash.metallib", "server/api.py", "python/lib/python3.12/ssl.py"):
            self.assertTrue(self.probar("splash"))
            self.escribir(f"{base}/server/__pycache__/api.cpython-312.pyc", archivo)
            self.assertEqual(self.estado("splash"), ev.PROBADA)
            self.escribir(f"{base}/{archivo}", "otra distinta")
            self.assertEqual(self.estado("splash"), ev.CADUCADA, archivo)

    def test_en_magnitude_cuenta_la_version_instalada_y_no_la_orden_que_la_aisla(self):
        programa = self.escribir("magnitude/cli/1.0/magnitude", "una")
        os.symlink("1.0", os.path.join(self.tmp, "magnitude/cli/actual"))
        with mock.patch.dict(os.environ, {"MAGNITUDE_RAIZ": os.path.join(self.tmp, "magnitude")}):
            antes = ev.identidad_binario({}, "magnitude")
            self.assertIsNotNone(antes)
            self.escribir(os.path.relpath(programa, self.tmp), "otra distinta")
            self.assertNotEqual(ev.identidad_binario({}, "magnitude"), antes)

    def test_cambiar_de_motor_no_caduca_lo_que_probo_el_nuevo(self):
        # El que está elegido deja sus campos también en la raíz; no son del otro.
        self.spec["motores"]["mtplx"]["draft"] = self.spec["draft"] = self.escribir("borrador.gguf", "borrador")
        self.probar("llamacpp")
        self.spec["motor_elegido"] = "llamacpp"
        del self.spec["draft"]
        self.assertEqual(self.estado("llamacpp"), ev.PROBADA)

    def test_un_cambio_durante_la_prueba_no_acredita_a_nadie(self):
        antes = ev.identidad(self.spec, "llamacpp")
        self.ejecutable("llamacpp", "#!/bin/sh\n# actualizado a mitad\n")
        self.assertFalse(ev.anotar(ID, self.spec, "llamacpp", ev.TEXTO, True, antes=antes))
        self.assertEqual(self.estado("llamacpp"), ev.SIN_MEDIR)

    def test_volver_a_la_version_anterior_recupera_su_prueba(self):
        self.probar("llamacpp", tok_s=40)
        nueva = self.escribir("motores/llamacpp/2.0/bin/llamacpp", "#!/bin/sh\n# 2\n")
        vieja = self.spec["motores"]["llamacpp"]["binario"]
        self.spec["motores"]["llamacpp"]["binario"] = nueva
        self.assertEqual(self.estado("llamacpp"), ev.CADUCADA)
        self.probar("llamacpp", tok_s=60)
        self.assertEqual(ev.tok_s(ID, self.spec, "llamacpp"), 60)
        self.spec["motores"]["llamacpp"]["binario"] = vieja
        self.assertEqual(ev.tok_s(ID, self.spec, "llamacpp"), 40)


class TestPesosDelLanzador(Base):
    """Cada campo con pesos que lee `comando_backend` cambia la identidad del modelo. Un campo nuevo tiene que estar en
    `NO_SON_PESOS` o en `evidencia_motores`."""
    # Lo que ajusta cómo se sirve el modelo, o el programa, que ya va en la identidad del binario.
    NO_SON_PESOS = {
        "adaptador", "aliases", "binario", "binario_forzado", "cache_disco", "cache_type_k", "cache_type_v", "contexto",
        "contexto_aviso", "contexto_por_peticion", "datos", "extra_args", "flash_attn", "guardia_gb", "max_memoria",
        "max_tokens", "modalidad", "motor", "n_gpu_layers", "origen_plantilla", "parallel_slots", "perfil_aplicado",
        "pesos_gib", "plantilla", "python", "raices", "raiz_imagen", "reasoning_format", "requiere_fork", "sampling",
        "sandbox", "ssd_budget_gb", "threads", "vision", "wrapper"}
    MODULOS = {"atomic": "lanzador_atomic", "nanoattention": "lanzador_nanoattention", "rapid-mlx": "lanzador_rapid_mlx",
               "sushi": "lanzador_sushi", "uzu": "lanzador_uzu", "vllm-mlx": "lanzador_rapid_mlx"}
    COMMITS = ("a" * 40, "b" * 40)

    @staticmethod
    def leidos(nodo) -> set[str]:
        """Las claves de `spec["x"]` y `spec.get("x")` que aparecen en un trozo de código."""
        claves = set()
        for n in ast.walk(nodo):
            clave = None
            if isinstance(n, ast.Subscript) and isinstance(n.value, ast.Name) and n.value.id == "spec":
                clave = n.slice
            elif (isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "get"
                  and isinstance(n.func.value, ast.Name) and n.func.value.id == "spec" and n.args):
                clave = n.args[0]
            if isinstance(clave, ast.Constant) and isinstance(clave.value, str):
                claves.add(clave.value)
        return claves

    def campos_por_motor(self) -> dict[str, set[str]]:
        orden = entorno.nodo_servidor("comando_backend", metodo=True)
        campos: dict[str, set[str]] = {"llamacpp": set()}
        for sentencia in orden.body:
            nombres = [c.comparators[0].value for c in ast.walk(sentencia.test) if isinstance(c, ast.Compare)
                       and isinstance(c.left, ast.Name) and c.left.id == "motor"] if isinstance(sentencia, ast.If) else []
            for motor in nombres or ["llamacpp"]:   # lo que no es de un motor concreto prepara llama-server
                campos.setdefault(motor, set()).update(self.leidos(sentencia))
        for motor, modulo in self.MODULOS.items():
            campos[motor] |= self.leidos(ast.parse(Path(LIB, "gestor_modelos", f"{modulo}.py").read_text(encoding="utf-8")))
        return campos

    def setUp(self):
        super().setUp()
        self.enterContext(mock.patch.object(rutas, "HF_HUB", os.path.join(self.tmp, "hub")))
        self.enterContext(mock.patch.dict(os.environ, {"OLLAMA_MODELS": os.path.join(self.tmp, "ollama")}))
        for nombre in ("uno", "dos"):
            self.escribir(f"ollama/manifests/registry.ollama.ai/library/{nombre}/latest", nombre)

    def valores(self, campo: str) -> tuple[str, str]:
        """Dos valores distintos de `campo`, los dos con sus archivos."""
        if campo == "revision":
            return self.COMMITS
        if campo == "modelo_hf":
            return "org/uno", "org/dos"
        if campo == "modelo_ollama":
            return "uno", "dos"
        if campo == "variante":
            return "4bit", "bf16"
        if campo == "modelo_magnitude":
            nombres = [(m["repositorio"], c["modelo_magnitude"]) for m in ev.catalogo_magnitude.listar()
                       for c in m.get("cuantizaciones") or () if c.get("modelo_magnitude")]
            for repo, _ in nombres:
                self.escribir(f"hub/models--{repo.replace('/', '--')}/refs/main", self.COMMITS[0])
            return nombres[0][1], nombres[1][1]
        return tuple(self.escribir(f"{campo}-{n}/model.gguf", f"{campo} {n}") for n in "ab")

    def test_cada_campo_con_pesos_cambia_la_identidad(self):
        campos = self.campos_por_motor()
        self.assertLess({"splash", "omlx", "ollama", "magnitude", "nanoattention", "sd-cpp"}, set(campos))
        for motor, leidos in campos.items():
            pesos = leidos - self.NO_SON_PESOS
            self.assertEqual(bool(pesos), motor != "mlx-audio", motor)   # su modelo llega con cada petición
            self.assertLessEqual(pesos, set(ev.campos_del_modelo(motor)), f"{motor}: ¿son pesos?")
            for campo in pesos:
                # Splash abre una carpeta o un repositorio, no los dos.
                fuera = {"modelo_dir"} if campo in ("modelo_hf", "revision") else set()
                spec = {c: self.valores(c)[0] for c in pesos - fuera}
                otra = {**spec, campo: self.valores(campo)[1]}
                with self.subTest(motor=motor, campo=campo), ev.lectura_unica():
                    una = ev._leido(ev.identidad_modelo, spec, motor)
                    self.assertIsNotNone(una)
                    self.assertNotEqual(ev._leido(ev.identidad_modelo, otra, motor), una)

    def test_una_revision_con_nombre_es_el_commit_al_que_apunta(self):
        spec = {"modelo_hf": "org/uno", "revision": "main", "draft": self.valores("draft")[0]}
        self.assertIsNone(ev.identidad_modelo(spec, "splash"))   # sin la caché no se sabe qué pesos son
        self.escribir("hub/models--org--uno/refs/main", self.COMMITS[0])
        una = ev.identidad_modelo(spec, "splash")
        self.assertEqual(una, ev.identidad_modelo({**spec, "revision": self.COMMITS[0]}, "splash"))
        self.escribir("hub/models--org--uno/refs/main", self.COMMITS[1])
        self.assertNotEqual(ev.identidad_modelo(spec, "splash"), una)


class TestDecision(Base):
    def test_hace_falta_ver_imagenes_si_el_actual_las_ve(self):
        self.probar("llamacpp")
        self.assertIsNotNone(ev.motivo_bloqueo(ID, self.spec, "llamacpp"))
        self.assertIsNone(ev.motivo_descarte(ID, self.spec, "llamacpp"))     # aún se puede probar en vivo
        self.probar("llamacpp", ev.VISION)
        self.assertIsNone(ev.motivo_bloqueo(ID, self.spec, "llamacpp"))
        self.probar("llamacpp", ev.VISION, superada=False)
        self.assertIsNotNone(ev.motivo_descarte(ID, self.spec, "llamacpp"))

    def test_no_se_exige_lo_que_el_actual_tampoco_hace(self):
        self.probar("mtplx", ev.VISION, superada=False)
        self.probar("llamacpp")
        self.assertIsNone(ev.motivo_bloqueo(ID, self.spec, "llamacpp"))

    def test_el_perfil_maximo_ignora_una_medida_caducada(self):
        self.spec["vision"] = False
        self.probar("mtplx", tok_s=30)
        self.probar("llamacpp", tok_s=90)
        elegir = lambda: perfil_rendimiento._motor(  # noqa: E731
            ID, self.spec, "maximo", set(), perfil_rendimiento._medida_vigente(self.spec))
        self.assertEqual(elegir(), ("llamacpp", "medido"))
        self.ejecutable("llamacpp", "#!/bin/sh\n# recompilado\n")
        self.assertEqual(elegir(), ("mtplx", "medido"))

    def test_la_reparacion_propone_antes_al_que_ya_lo_sirvio(self):
        self.spec["motores"]["omlx"] = {**self.spec["motores"]["llamacpp"], "binario": self.ejecutable("omlx")}
        relevos = lambda: asistente_reparacion.Entorno().relevos(ID, self.spec, ["llamacpp", "omlx"])  # noqa: E731
        with parches_motores.parchear(ev.motores, "binario_activo", return_value=None):
            self.probar("omlx")
            self.probar("omlx", ev.VISION)
            self.assertEqual(relevos(), ["omlx", "llamacpp"])
            self.probar("omlx", ev.VISION, superada=False)
            self.assertEqual(relevos(), ["llamacpp"])

    def test_la_degradacion_descarta_al_que_no_ve_y_prefiere_al_probado(self):
        self.spec["motores"]["omlx"] = {"motor": "omlx", "binario": self.ejecutable("omlx"),
                                        "ruta": os.path.dirname(self.pesos), "tok_s_medido": 200}
        self.probar("llamacpp")
        for motor in ("llamacpp", "omlx"):
            pv.anotar(ID, motor, self.spec, VE)
        perfil = {"techo_wired_gib": 100, "techo_wired_actual_gib": 100, "ram_gib": 128}
        with (mock.patch.object(fh, "_disponible", return_value=None),
              mock.patch.object(fh, "_motivo_bloqueo_o_veto", return_value=None),
              parches_motores.parchear(ev.motores, "binario_activo", return_value=None),
              mock.patch.object(fh, "_pesos_de", return_value=(5.0, None))):
            filas = lambda: fh.candidatos(ID, {**self.spec, "kv_kib_por_token": 10}, perfil, None, 10.0)  # noqa: E731
            self.assertEqual([f["motor"] for f in filas()], ["llamacpp", "omlx"])
            self.probar("llamacpp", ev.VISION, superada=False)
            fila = next(f for f in filas() if f["motor"] == "llamacpp")
        self.assertFalse(fila["cabe"])
        self.assertIn("imagen", fila["motivo_descarte"])


class TestComparativa(Base):
    def setUp(self):
        super().setUp()
        for nombre in ("COLA", "CAMBIOS", "AUDIT", "AVISOS", "LOG"):
            parche = mock.patch.object(cm, nombre, os.path.join(self.tmp, "estado", nombre.lower()))
            parche.start()
            self.addCleanup(parche.stop)

    def medida(self, velocidad: float, vision: dict) -> dict:
        celdas = {f"{tipo}@{ctx}": {f"{tipo}_tok_s": velocidad, "disponible_gib": 40, "contexto": ctx}
                  for tipo in ("prefill", "decode") for ctx in (4096, 16384, 131072)}
        return {"estado": "medido", "estable": True, "celdas": celdas, "vision": vision}

    def ejecutar(self, medir) -> tuple[dict, list]:
        aplicados = []
        r = cm.ejecutar_caso({"clave": "c", "modelo": ID, "motores": ["mtplx", "llamacpp"]}, catalog={ID: self.spec},
                             medir_fn=medir, chats_fn=lambda: [], avisar_fn=lambda *a: None,
                             contexto_fn=lambda *a: 131072,
                             aplicar_fn=lambda *a: aplicados.append(a[1]) or {"estado": "aplicado"})
        return r, aplicados

    def test_gana_con_su_prueba_y_queda_apuntada(self):
        r, aplicados = self.ejecutar(lambda i, s, m: self.medida(90 if m == "llamacpp" else 30, VE))
        self.assertEqual(aplicados, ["llamacpp"], r["resumen"])
        self.assertEqual(self.estado("llamacpp", ev.VISION), ev.PROBADA)

    def test_contestar_sin_ver_la_imagen_no_es_ver(self):
        def medir(_i, _s, motor):
            return self.medida(90 if motor == "llamacpp" else 30, NO_VE if motor == "llamacpp" else VE)
        _, aplicados = self.ejecutar(medir)
        self.assertEqual(aplicados, [])
        self.assertEqual(self.estado("llamacpp", ev.VISION), ev.FALLIDA)

    def test_un_motor_actualizado_mientras_se_media_no_se_activa(self):
        def medir(_i, _s, motor):
            if motor == "llamacpp":
                self.ejecutable("llamacpp", "#!/bin/sh\n# actualizado a mitad\n")
            return self.medida(90 if motor == "llamacpp" else 30, VE)
        r, aplicados = self.ejecutar(medir)
        self.assertEqual(aplicados, [])
        self.assertIn("sin cambio", r["resumen"])

    def aplicar(self, vista: dict) -> tuple[dict, list]:
        vueltas = []
        with (mock.patch.object(cm, "catalogo", return_value={ID: {**self.spec, "compartido": {"puerto": 9}}}),
              mock.patch.object(cm, "sprint", return_value=(True, "")),
              mock.patch.object(pv, "medir", return_value=vista),
              mock.patch.object(cm, "revertir", side_effect=lambda *a: vueltas.append(a[2]) or {"estado": "revertido"})):
            r = cm.aplicar(ID, "llamacpp", 131072, {"motor": "mtplx", "contexto": 131072},
                           responder=lambda _i: {"ok": True}, avisar_fn=lambda *a: None, causa="relevo")
        return r, vueltas

    def test_el_relevo_que_no_ve_imagenes_se_deshace(self):
        r, vueltas = self.aplicar(NO_VE)
        self.assertEqual(r["estado"], "revertido")
        self.assertIn("imagen", vueltas[0])
        self.assertEqual(self.estado("llamacpp", ev.VISION), ev.FALLIDA)

    def test_el_relevo_que_las_ve_se_queda_y_lo_explica(self):
        r, vueltas = self.aplicar(VE)
        self.assertEqual((r["estado"], vueltas), ("aplicado", []))
        self.assertIsNone(ev.motivo_bloqueo(ID, self.spec, "llamacpp"))
        self.spec["motor_elegido"] = "llamacpp"
        ficha = ev.informe(ID, self.spec, propio={"motor_elegido": "llamacpp", "origen_motor": "auto"},
                           cambio=cm.leer(cm.CAMBIOS, {})[ID])
        self.assertEqual(ficha["motor"], "llamacpp")
        self.assertIn("MTPLX", ficha["por_que"])
        self.assertEqual([(c["capacidad"], c["estado"]) for c in ficha["capacidades"]],
                         [("texto", "probada"), ("vision", "probada")])


class TestFicha(Base):
    def test_el_motor_que_pone_el_perfil_maximo_se_explica(self):
        self.spec.update(vision=False, pesos_gib=5, kv_kib_por_token=10)
        self.probar("mtplx", tok_s=30)
        self.probar("llamacpp", tok_s=90)
        with mock.patch.object(perfil_rendimiento, "activo", return_value="maximo"):
            datos = perfil_rendimiento.informe(ram_gib=64, catalogo={ID: self.spec}, overrides={})
        self.assertEqual(datos["motores"][ID]["motor"], "llamacpp")
        self.assertIn("perfil", datos["motores"][ID]["por_que"])

    def test_el_informe_lee_cada_programa_y_cada_modelo_una_vez(self):
        self.spec.update(pesos_gib=5, kv_kib_por_token=10)
        for motor in ("mtplx", "llamacpp"):
            self.probar(motor, tok_s=30)
            self.probar(motor, ev.VISION)
        with mock.patch.object(ev, "_acompanantes", wraps=ev._acompanantes) as programas, \
                mock.patch.object(ev, "_archivos", wraps=ev._archivos) as modelos:
            perfil_rendimiento.informe(ram_gib=64, catalogo={ID: self.spec, "otro": self.spec}, overrides={})
        self.assertEqual(programas.call_count, 2)
        self.assertEqual(modelos.call_count, 2)

    def test_despues_del_informe_se_vuelve_a_leer_lo_que_hay(self):
        self.probar("mtplx")
        with ev.lectura_unica():
            self.assertEqual(self.estado("mtplx"), ev.PROBADA)
        self.ejecutable("mtplx", "#!/bin/sh\n# otro\n")
        self.assertEqual(self.estado("mtplx"), ev.CADUCADA)

    def test_lo_que_fijo_la_persona_manda_y_se_dice(self):
        ficha = ev.informe(ID, self.spec, propio={"motor_elegido": "mtplx", "origen_motor": "usuario"})
        self.assertEqual(ficha["por_que"], "Lo elegiste tú.")
        ficha = ev.informe(ID, self.spec, propio={"motor_elegido": "mtplx"})   # lo pudo poner una herramienta
        self.assertEqual(ficha["por_que"], "Está fijado en los ajustes de este modelo.")
        self.assertEqual({c["estado"] for c in ficha["capacidades"]}, {ev.SIN_MEDIR})


if __name__ == "__main__":
    unittest.main()
