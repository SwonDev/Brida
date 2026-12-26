# portabilidad: fixture sintético — motores y versiones inventados en una carpeta temporal
"""HARU-HABLA: un motor se da por bueno cuando hace su trabajo, y se instala con las dependencias con las que ya lo hizo."""
from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import threading
import types
import unittest
from importlib.machinery import SourceFileLoader
from unittest import mock

from gestor_modelos import (
    generar,
    humo_motores,
    motores,
    motores_entorno,
    motores_prueba,
    motores_registro,
    oficio_ejecutor,
    prueba_oficio,
    util,
)
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REGISTRO = motores.registro()
# Como el de oMLX: su propia rueda, que ya no está, y una dependencia por git.
LOCK = "/x/rueda/eje.whl \\\n    --hash=sha256:aa\ndep=={} \\\n    --hash=sha256:bb\n    # via eje\nmlx @ git+https://x@d\n"


def tokenizador(con_encode: bool):
    """El paquete `tokenizers`: desde la 1.0, su `Tokenizer` ya no tiene el `encode` que usa Haru."""
    class Tokenizer:
        @classmethod
        def from_file(cls, _ruta):
            return cls()

    if con_encode:
        Tokenizer.encode = lambda self, _t, add_special_tokens=True: types.SimpleNamespace(ids=[1, 2])
    return types.SimpleNamespace(Tokenizer=Tokenizer)


def paquete_haru() -> dict:
    class Texto:
        def __init__(self, _tokenizador, _callados):
            pass

        def push(self, ficha):
            return f"p{ficha} "

    def cargar(ruta):
        with open(ruta, encoding="utf-8") as f:
            assert json.load(f)["model_type"] == "haru"

    return {"haru_mlx": types.ModuleType("haru_mlx"),
            "haru_mlx.config": types.SimpleNamespace(HaruConfig=types.SimpleNamespace(from_file=cargar)),
            "haru_mlx.prompt": types.SimpleNamespace(
                system_prompt_ids=lambda t, texto: t.encode(texto, add_special_tokens=False).ids),
            "haru_mlx.sampling": types.SimpleNamespace(StreamDetokenizer=Texto)}


class TestLoQueHaceElMotor(unittest.TestCase):
    CONF = {"codigo": "/inventado/haru_mlx", "muestra": os.path.join(prueba_oficio.MUESTRAS, "haru")}

    def cargar(self, con_encode: bool) -> str:
        with mock.patch.dict(sys.modules, {**paquete_haru(), "tokenizers": tokenizador(con_encode)}), \
                mock.patch.object(sys, "path", list(sys.path)):
            return oficio_ejecutor.carga(self.CONF)

    def test_haru_no_pasa_con_un_tokenizers_sin_encode(self):
        with self.assertRaisesRegex(AttributeError, "encode"):
            self.cargar(con_encode=False)
        self.assertEqual(self.cargar(con_encode=True), "lee una frase")

    def test_las_muestras_viajan_con_brida(self):
        for carpeta in ("haru", "tokenizador"):
            for archivo in ("config.json", "tokenizer.json"):
                with open(os.path.join(prueba_oficio.MUESTRAS, carpeta, archivo), encoding="utf-8") as f:
                    self.assertTrue(json.load(f))


class Base(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="oficio-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.base, True)

    def version(self, nombre: str, *, oficio=False) -> str:
        """La carpeta de una versión de un motor de Python; devuelve su binario."""
        raiz = os.path.join(self.base, nombre)
        os.makedirs(os.path.join(raiz, ".venv", "bin"))
        python = os.path.join(raiz, ".venv", "bin", "python")
        for ruta, texto in ((python, "#!/bin/sh\n"), (os.path.join(raiz, "requisitos.lock"), LOCK.format(nombre))):
            with open(ruta, "w", encoding="utf-8") as f:
                f.write(texto)
        os.chmod(python, 0o755)
        if oficio:
            util.guardar_json(os.path.join(raiz, motores_entorno.OFICIO), {"nivel": "carga"})
        return python

    def activar(self, nombre: str) -> None:
        os.symlink(nombre, os.path.join(self.base, "actual"))


class TestCompletar(Base):
    def setUp(self):
        super().setUp()
        self.nuevo = self.version("2.0.incoming")
        self.raiz = os.path.join(self.base, "2.0.incoming")
        self.activo = None
        self.enterContext(parches_motores.parchear(motores, "binario", lambda _i: self.activo))

    def completar(self, *, carga="lee", modelo=None, trabajo=None):
        def ejecutar(*_a):
            if isinstance(carga, Exception):
                raise carga
            return carga

        with mock.patch.object(prueba_oficio, "_ejecutar", ejecutar), \
                mock.patch.object(prueba_oficio, "con_modelo", lambda _i: modelo), \
                mock.patch.object(prueba_oficio, "_trabajar", trabajo or mock.Mock(side_effect=AssertionError)):
            return prueba_oficio.completar("haru-mlx", self.nuevo, self.raiz, "importa")

    def apuntado(self):
        return (util.leer_json(os.path.join(self.raiz, motores_entorno.OFICIO), None) or {}).get("nivel")

    def test_importar_no_basta(self):
        estado, detalle = self.completar(carga=RuntimeError("AttributeError: encode"))
        self.assertEqual((estado, self.apuntado()), ("fallo", None))
        self.assertIn("encode", detalle)

    def test_sin_modelo_llega_a_leer_la_muestra(self):
        self.assertEqual(self.completar(), ("ok", "importa; lee"))
        self.assertEqual(self.apuntado(), "carga")

    def test_con_el_modelo_en_el_disco_lo_usa(self):
        estado, detalle = self.completar(modelo={"bytes": 1}, trabajo=lambda *_a: "dice una palabra")
        self.assertEqual((estado, detalle, self.apuntado()), ("ok", "importa; dice una palabra", "modelo"))

    def test_no_poder_buscar_el_modelo_no_es_un_fallo_del_motor(self):
        with mock.patch.object(prueba_oficio, "_ejecutar", lambda *_a: "lee"), \
                mock.patch.object(prueba_oficio, "con_modelo", mock.Mock(side_effect=OSError("disco caído"))):
            self.assertEqual(prueba_oficio.completar("haru-mlx", self.nuevo, self.raiz, "importa")[0], "ok")
        self.assertEqual(self.apuntado(), "carga")

    def test_si_con_el_modelo_falla_solo_la_nueva_no_vale(self):
        self.activo = self.version("1.0")

        def trabajo(_ident, binario, _t):
            if binario == self.nuevo:
                raise RuntimeError("se cae")
            return "bien"

        self.assertEqual(self.completar(modelo={"bytes": 1}, trabajo=trabajo)[0], "fallo")
        # Si tampoco puede la instalada, no dice nada de la nueva: ni se activa ni se marca como mala.
        falla = mock.Mock(side_effect=RuntimeError("modelo dañado"))
        self.assertEqual(self.completar(modelo={"bytes": 1}, trabajo=falla)[0], "aplazada")
        self.assertIsNone(self.apuntado())

    def test_sin_sitio_la_nueva_espera_y_la_primera_instalacion_no(self):
        sin_sitio = mock.Mock(side_effect=prueba_oficio.NoAhora("no cabe ahora"))
        self.activo = self.version("1.0")
        self.assertEqual(self.completar(modelo={"bytes": 1}, trabajo=sin_sitio), ("aplazada", "no cabe ahora"))
        for activo in (None, self.nuevo):
            self.activo = activo
            self.assertEqual(self.completar(modelo={"bytes": 1}, trabajo=sin_sitio)[0], "ok")
            self.assertEqual(self.apuntado(), "carga")

    def test_el_humo_no_da_por_bueno_lo_que_no_trabaja(self):
        """El enganche: `humo_motores.probar` pasa por el oficio antes de decir «ok»."""
        with mock.patch.object(humo_motores, "_haru", lambda *_a: ("ok", "importa")), \
                mock.patch.object(humo_motores, "_hay_sitio", lambda: (True, "")), \
                mock.patch.object(motores_prueba, "_con_turno", lambda _n: lambda f: f), \
                mock.patch.object(motores, "fase_motor", lambda _i: contextlib.nullcontext()), \
                mock.patch.object(prueba_oficio, "_ejecutar", mock.Mock(side_effect=RuntimeError("encode"))):
            self.assertEqual(humo_motores.probar("haru-mlx", self.nuevo)[0], "fallo")


class TestTrabajoMinimo(unittest.TestCase):
    def test_pide_lo_minimo_de_cada_plantilla(self):
        plantillas = {p["id"]: p for p in generar.plantillas().values()}
        recurso = {"id": "hf:org/uno@" + "a" * 40, "revision": "a" * 40, "sha256": "b" * 64}
        imagen = prueba_oficio._peticion(recurso, plantillas["mflux-flux2"])
        self.assertEqual(imagen["parametros"], {"ancho": 256, "alto": 256, "pasos": 1})
        voz = prueba_oficio._peticion(recurso, plantillas["qwen3tts-tts"])
        self.assertEqual((voz["prompt"], voz["parametros"]), ("Hola", {}))
        musica = prueba_oficio._peticion(recurso, plantillas["ace-step15-txt2music"])
        self.assertEqual((musica["parametros"]["duracion"], musica["modelo"]["sha256"]), (10.0, "b" * 64))

    def test_la_validacion_de_siempre_acepta_lo_que_se_pide(self):
        """Cada plantilla de texto, con un modelo de su familia: lo único que puede faltar es una pieza que no está."""
        aceptadas = set()
        for plantilla in generar.plantillas().values():
            if plantilla["motor"] not in prueba_oficio.GENERAN or plantilla.get("entradas_requeridas"):
                continue
            recurso = {"id": "hf:org/uno@" + "a" * 40, "revision": "a" * 40, "sha256": "b" * 64, "motor": plantilla["motor"],
                       "carpeta": plantilla.get("carpeta_modelo"), "familia": plantilla["familias"][0], "bytes": 1,
                       "nombre": "uno", "marcas": {}, "voces": ["v"], "idiomas": ["es"], "ruta_real": "/inventado"}
            with self.subTest(plantilla=plantilla["id"]), mock.patch.object(generar, "recursos", lambda: [recurso]), \
                    mock.patch("gestor_modelos.generar_validacion.recursos", lambda: [recurso]), \
                    mock.patch("gestor_modelos.generar_validacion._enlazar_cache", lambda r: r), \
                    mock.patch("gestor_modelos.motor_mflux.qlip_activo", lambda: False):
                try:
                    receta, _, _ = generar.validar(prueba_oficio._peticion(recurso, plantilla))
                except generar.FaltaComponente:
                    continue
                aceptadas.add(receta["motor_id"])
        self.assertEqual(aceptadas, set(prueba_oficio.GENERAN))

    def test_genera_con_la_version_que_se_prueba(self):
        relativo = REGISTRO["mflux"]["binario"]
        nuevo, vistos = os.path.join("/inventado/2.0.incoming", relativo), []

        def adaptador(_trabajo, _receta, _plantilla, carpeta):
            otro = threading.Thread(target=lambda: vistos.append(motores.binario("mflux")))
            otro.start()
            otro.join()
            vistos.append(motores.binario("mflux"))
            vistos.append(motores.raiz_en_uso("mflux"))
            ruta = os.path.join(carpeta, "salida.png")
            with open(ruta, "wb") as f:
                f.write(b"png")
            return [{"ruta": ruta}]

        with mock.patch.dict(generar.ADAPTADORES, {"mflux": adaptador}):
            prueba_oficio._generar("mflux", nuevo, {"receta": {}, "plantilla": {}})
            self.assertEqual(vistos[1:], [nuevo, "/inventado/2.0.incoming"])
            self.assertNotEqual(vistos[0], nuevo)   # quien genera a la vez sigue con la activa
            generar.ADAPTADORES["mflux"] = lambda *_a: []
            with self.assertRaises(RuntimeError):
                prueba_oficio._generar("mflux", nuevo, {"receta": {}, "plantilla": {}})
        self.assertNotEqual(motores.binario("mflux"), nuevo)


class TestConjuntoProbado(Base):
    def test_manda_el_de_la_version_activa_si_hizo_su_trabajo(self):
        m = {"nombre": "Haru", "origen": {"conjunto": REGISTRO["haru-mlx"]["origen"]["conjunto"]}}
        etapa = os.path.join(self.base, "2.0.incoming")
        self.version("1.0")
        self.activar("1.0")
        self.assertIn("tokenizers==0.", motores.conjunto_probado(m, etapa))   # la activa no ha demostrado nada
        util.guardar_json(os.path.join(self.base, "1.0", motores_entorno.OFICIO), {})
        self.assertEqual(motores.conjunto_probado(m, etapa), "dep==1.0\n")
        with self.assertRaises(motores.SinMotor):
            motores.conjunto_probado({"origen": {"conjunto": "../fuera.lock"}}, etapa)

    def instalar(self, info: dict, avisos=()):
        """Lo que uv encuentra en su archivo de salida al empezar a resolver, y con qué opciones."""
        visto = {}
        etapa = os.path.join(self.base, "2.0.incoming")
        shutil.rmtree(etapa, True)
        os.makedirs(etapa)

        def correr(orden, cwd=None, timeout=0):
            if "compile" in orden:
                salida = orden[orden.index("-o") + 1]
                visto["antes"] = _leer(salida)
                visto["orden"] = orden
                with open(salida, "w", encoding="utf-8") as f:
                    f.write("".join(f"{r.split('>=')[0]}=={'0.33' if 'mlx' in r else '99' if ',<' not in r else '0.23.3'} \\\n"
                                    f"    --hash=sha256:{'7' * 64}\n" for r in m["origen"]["requisitos_lista"]))
            return ""

        m = REGISTRO["haru-mlx"]
        with parches_motores.parchear(motores, "_correr", correr), parches_motores.parchear(motores, "_uv", lambda: "uv"), \
                parches_motores.parchear(motores, "_traer_codigo", lambda *a: None), \
                mock.patch("gestor_modelos.avisos_seguridad.paquetes_con_aviso", lambda _t: list(avisos)), \
                mock.patch("gestor_modelos.avisos_seguridad.sustituir", lambda *_a: (None, [], [])):
            motores._instalar_entorno(m, {"version": "2.0", "commit": "a" * 40, **info}, etapa)
        return visto

    def test_se_resuelve_partiendo_del_conjunto_y_solo_se_mueve_lo_que_tiene_aviso(self):
        visto = self.instalar({}, avisos=["numpy"])
        self.assertIn("tokenizers==0.23.3", visto["antes"])
        self.assertEqual(visto["orden"][visto["orden"].index("--upgrade-package") + 1], "numpy")
        self.assertIsNone(self.instalar({"mover_conjunto": True})["antes"])

    def test_todo_motor_que_resuelve_sus_dependencias_trae_su_conjunto(self):
        """Los hermanos de Haru: uno nuevo sin conjunto volvería a romperse con la primera versión mayor de algo."""
        for ident, m in REGISTRO.items():
            origen = m.get("origen") or {}
            if m.get("gestion") != "registro" or not motores_entorno_python(m) or motores.bloqueo_vigente(ident, m):
                continue
            with self.subTest(motor=ident):
                if any(origen.get(c) for c in ("lock", "lock_referencia", "setup")):
                    continue   # sus dependencias ya vienen fijadas
                fijadas = dict(linea.split("==") for linea in motores.conjunto_probado(m, "/inventado/x").split())
                self.assertGreater(len(fijadas), 10)
                self.assertTrue(all(v[0].isdigit() for v in fijadas.values()))
                for requisito in origen.get("requisitos_lista") or []:
                    nombre = requisito.split(">")[0].split("=")[0]
                    self.assertTrue(motores_entorno._version_cumple(fijadas[nombre], requisito), requisito)


def _leer(ruta: str) -> str | None:
    try:
        with open(ruta, encoding="utf-8") as f:
            return f.read()
    except OSError:
        return None


def motores_entorno_python(m: dict) -> bool:
    origen = m.get("origen") or {}
    if motores_registro.se_compila(origen):   # un programa nativo: no tiene dependencias de Python que fijar
        return False
    return origen.get("tipo") in motores.ENTORNO_PYTHON or origen.get("formato") == "rueda"


class TestReparar(Base):
    """La pasada diaria encuentra el Haru que ya está roto y lo rehace sin pedir nada."""

    @classmethod
    def setUpClass(cls):
        cargador = SourceFileLoader("registro_actualizar_oficio", os.path.join(LIB, "bin", "motores-registro-actualizar"))
        cls.orden = importlib.util.module_from_spec(importlib.util.spec_from_loader("registro_actualizar_oficio", cargador))
        cargador.exec_module(cls.orden)

    def setUp(self):
        super().setUp()
        self.version("v0.2.1")
        self.activar("v0.2.1")
        self.instalaciones, self.notas = [], []
        registro = {"haru-mlx": REGISTRO["haru-mlx"]}
        for nombre, valor in (("registro", lambda: registro), ("carpeta", lambda _i: self.base),
                              ("version_instalada", lambda _i: os.readlink(os.path.join(self.base, "actual"))),
                              ("activa_autorizada", lambda _i: False), ("binario", lambda _i: self.python("actual")),
                              ("binario_instalado", lambda _i, _m, raiz: os.path.join(raiz, ".venv", "bin", "python")),
                              ("version_exacta", lambda _i, v: {"version": v}), ("instalar", self.instalar),
                              ("veto_vigente", lambda *_a: None),
                              ("_activar", lambda _i, v: self.notas.append(("activa", v)))):
            self.enterContext(parches_motores.parchear(motores, nombre, valor))
        self.enterContext(mock.patch.object(motores_prueba, "fallo_reciente", lambda *_a: False))
        self.enterContext(mock.patch.object(motores_prueba, "anotar_estado", lambda _i, **c: self.notas.append(("fila", c))))
        self.enterContext(mock.patch.object(motores_prueba, "anotar_fallo", lambda _i, v, e: self.notas.append(("fallo", v, e))))
        self.enterContext(mock.patch.object(self.orden, "autorizado", lambda _i: True))
        self.enterContext(mock.patch.object(self.orden, "_guardas_para_pasada", lambda *_a: (True, "")))
        self.enterContext(mock.patch.object(humo_motores, "probar", self.probar))
        self.sanas, self.error = set(), None

    def python(self, version: str) -> str:
        return os.path.join(self.base, version, ".venv", "bin", "python")

    def probar(self, _ident, binario):
        version = os.path.basename(binario.split("/.venv")[0])   # como oMLX o MTPLX: la versión es el nombre de su carpeta
        self.assertNotEqual(version, "actual")
        return ("ok", "habla") if version in self.sanas else ("fallo", "sin encode")

    def instalar(self, ident, _probar, info, rehacer=False):
        self.instalaciones.append((ident, info["version"], rehacer))
        if self.error:
            raise self.error
        util.guardar_json(os.path.join(self.base, "actual", motores_entorno.OFICIO), {})
        return {"version": info["version"], "detalle": "habla"}

    def reparar(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return self.orden._reparar()

    def test_rehace_el_roto_una_vez_y_lo_dice(self):
        self.assertEqual(self.reparar(), 1)
        self.assertEqual(self.instalaciones, [("haru-mlx", "v0.2.1", True)])
        self.assertIn("sin encode", self.notas[-1][1]["resultado"])
        self.assertIsNone(self.notas[-1][1]["fallo"])
        self.assertEqual((self.reparar(), len(self.instalaciones)), (0, 1))

    def test_el_que_funciona_no_se_toca(self):
        self.sanas = {"v0.2.1"}
        self.assertEqual((self.reparar(), self.instalaciones, self.notas), (0, [], []))

    def test_si_no_se_puede_reparar_vuelve_a_la_anterior_solo_si_funciona(self):
        self.version("v0.2.0")
        os.symlink("v0.2.0", os.path.join(self.base, "anterior"))
        self.error = motores.SinMotor("sin red")
        self.assertEqual(self.reparar(), 1)
        self.assertEqual([n[0] for n in self.notas], ["fallo"])
        self.assertIn("sin red", self.notas[0][2])
        self.sanas, self.notas[:] = {"v0.2.0"}, []
        self.reparar()
        self.assertEqual([n[0] for n in self.notas], ["activa", "fallo", "fila"])
        self.assertEqual(self.notas[-1][1]["instalada"], "v0.2.0")

    def test_lo_aplazado_no_anota_fallo_ni_gasta_intentos(self):
        """Aplazada es falta de turno o de memoria, no un intento fallido: deja el turno y se reintenta en la pasada siguiente."""
        self.error = motores.Aplazada("ninguna trabaja")
        self.assertEqual(self.reparar(), 1)
        self.assertEqual(self.notas, [])   # ni fallo ni fila: no se da por roto ni gasta intentos
        self.assertEqual(len(self.instalaciones), 1)
        self.assertEqual(self.reparar(), 1)   # la siguiente pasada lo vuelve a intentar
        self.assertEqual(len(self.instalaciones), 2)
        self.assertEqual(self.notas, [])

    def test_sin_permiso_o_sin_sitio_no_instala(self):
        with mock.patch.object(self.orden, "autorizado", lambda _i: False):
            self.assertEqual(self.reparar(), 0)
        with mock.patch.object(self.orden, "_guardas_para_pasada", lambda *_a: (False, "ocupado")):
            self.assertEqual(self.reparar(), 0)
        self.assertEqual(self.instalaciones, [])


class TestActualizar(unittest.TestCase):
    def actualizar(self, *, modelo: bool, falla_al_mover=False):
        llamadas = []

        def instalar(_ident, _probar, info, marcar_mala=False):
            llamadas.append((bool(info.get("mover_conjunto")), marcar_mala))
            if falla_al_mover and info.get("mover_conjunto"):
                raise motores.SinMotor("no habla")
            return {"version": info["version"]}

        with mock.patch.object(prueba_oficio, "_hay_modelo", lambda _i: modelo), \
                parches_motores.parchear(motores, "instalar", instalar):
            prueba_oficio.actualizar("mflux", None, {"version": "2"}, marcar_mala=True)
        return llamadas

    def test_las_dependencias_solo_se_mueven_con_un_modelo_que_lo_pruebe(self):
        self.assertEqual(self.actualizar(modelo=False), [(False, True)])
        self.assertEqual(self.actualizar(modelo=True), [(True, False)])
        self.assertEqual(self.actualizar(modelo=True, falla_al_mover=True), [(True, False), (False, True)])


if __name__ == "__main__":
    unittest.main()
