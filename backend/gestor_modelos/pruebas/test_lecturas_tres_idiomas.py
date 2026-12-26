"""Todas las órdenes que la app le pide al servicio, en español, en inglés y en chino, sobre una casa llena de datos inventados.

Una frase de Brida que sale en español a quien usa la app en otro idioma se ve en pantalla. La lista de órdenes es la tabla
`ORDENES_APP`: una orden nueva entra sola. Las que hacen algo corren también, dentro del recinto de `aislar` (sin red, sin
llavero, sin otros programas) y con un objeto que no existe: lo que se mira es en qué idioma contestan que no pueden.

`BRIDA_BINARIO_RUST=<brida>` pasa la misma prueba por el programa que de verdad lleva la app."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import casa_llena  # noqa: E402
from gestor_modelos.pruebas.test_app_ordenes_cli import VALORES  # noqa: E402

RAIZ = Path(__file__).resolve().parents[3]
AISLAR = RAIZ / "backend" / "rust" / "herramientas" / "aislar"
GUARDA = RAIZ / "scripts" / "guarda-frases.py"
CONTROL = str((RAIZ / "backend" / "bin" / "modelos-control").resolve())   # el recinto solo ejecuta el servicio del repositorio
CHAT = casa_llena.CHAT
# Las lecturas que piden algo concreto: lo que se pregunta, sobre la casa llena. Las demás van con `VALORES` y «{}».
_V1 = {"version_contrato": 1}
_MODELO = [({"<id>": CHAT}, None)]
PREGUNTAS: dict[str, list[tuple[dict, dict | None]]] = {
    "salud estado --json-stdin": [({}, _V1), ({}, None)],
    "salud exportar --json-stdin": [({}, _V1)],
    "explorar --json-stdin": [({}, {**_V1, "proveedor": "hf", "operacion": "buscar", "consulta": "kestrel"}), ({}, None)],
    "perfiles parametros --json-stdin": [({}, {**_V1, "modelo": CHAT}), ({}, None)],
    "perfiles restablecer --json-stdin": [({}, {**_V1, "modelo": CHAT})],
    "prever-memoria --json-stdin": [({}, {**_V1, "modelo": modelo, "contexto": contexto})
                                    for modelo, contexto in ((CHAT, 262144), (casa_llena.OTRO, 131072), ("", 0))],
    "capacidad --json-stdin": [({}, {**_V1, "reserva": "imagen"}), ({}, None)],
    "memoria calibrar --json-stdin": [({}, {**_V1, "modelo": CHAT}), ({}, None)],
    "planificar <entrada> --json": [({"<entrada>": json.dumps({"origen": "hf", "repo": "acme/Kestrel-2-30B-GGUF"})}, None), ({}, None)],
    "uso --json --dias <días> --modelo <modelo>": [({"<modelo>": CHAT}, None)],
    "uso --json --dias <días> --motor <motor>": [({"<motor>": "llamacpp"}, None)],
    "logs <servidor> --lineas <n> --json": [({"<servidor>": CHAT}, None), ({}, None)],
    "trabajo estado <id> --json": [({"<id>": ident}, None) for ident in ("00000002", "00010001", "00070002", "000b0002", "prueba")],
    "motor-instalar estado <id> --json": [({"<id>": ident}, None) for ident in ("00070002", "00070001", "prueba")],
    "motor-instalar <id> --json": [({"<id>": "llamacpp"}, None), ({}, None)],
    "motor-desinstalar --json-stdin": [({}, {**_V1, "motor": "llamacpp", "confirmacion": {"confirmado": False}}), ({}, None)],
    "motor-revertir --json-stdin": [({}, {**_V1, "motor": "omlx"}), ({}, None)],
    "modelo cargar <id> --json": [*_MODELO, ({}, None)],
    "modelo liberar <id> --json": [*_MODELO, ({}, None)],
    "actualizar-modelo --json-stdin": [({}, {**_V1, "modelo_id": CHAT}), ({}, None)],
    "actualizar-modelo revertir --json-stdin": [({}, {**_V1, "modelo_id": CHAT}), ({}, None)],
    "actualizar-modelo borrar-anterior --json-stdin": [({}, {**_V1, "modelo_id": CHAT}), ({}, None)],
    "actualizaciones-elemento preparar --json-stdin": [
        ({}, {**_V1, "elemento": elemento, "accion": "actualizar"}) for elemento in ("motor:omlx", f"modelo:{CHAT}", "motor:comfyui", "")],
    "actualizaciones-elemento historial --json-stdin": [({}, {**_V1, "elemento": "motor:omlx"}), ({}, None)],
    "actualizaciones-elemento canal --json-stdin": [({}, {**_V1, "elemento": "motor:omlx", "canal": "fijado", "version": "0.8.8"})],
    "servidor-motor ficha <instancia> --json": [({"<instancia>": CHAT}, None), ({}, None)],
    "servidor-motor preparar <accion> <instancia> --json": [({"<instancia>": CHAT}, None), ({}, None)],
    "generaciones listar --json-stdin": [({}, _V1), ({}, None)],
    "limpieza preparar --json-stdin": [({}, _V1), ({}, None)],
    "benchmark-ejecutar --json-stdin": [({}, {**_V1, "tipo": "benchmark", "modelo": CHAT, "motor": "llamacpp", "perfil": "rapido",
                                             "medidas": ["ttft"], "longitudes_prompt": [1024], "profundidades_generacion": [0]}), ({}, None)],
    "benchmark-multimedia ejecutar --json-stdin": [({}, {**_V1, "modalidad": "imagen", "modelo": "acme/wren-image"}), ({}, None)],
    "modelo-probar --json-stdin": [({}, {**_V1, "modelo": CHAT}), ({}, None)],
    "mejora-modelo --json-stdin": [({}, {**_V1, "id": CHAT, "mejora": "vision", "activar": False}), ({}, None)],
    "generar --json-stdin": [({}, casa_llena.TRABAJOS["generar"]["receta"]), ({}, None)],
    "generar guardar --json-stdin": [({}, {**_V1, "job_id": "00000001"}), ({}, None)],
    "gestion <operación> --json-stdin": [({"<operación>": que}, {**_V1, "id": CHAT, "id_modelo": CHAT})
                                         for que in ("eliminar", "respaldar", "mover", "restaurar", "inventario")],
    "autopiloto diagnosticar --json-stdin": [({}, {**_V1, "objetivo": objetivo}) for objetivo in (
        {"tipo": "modelo", "id": CHAT}, {"tipo": "motor", "id": "llamacpp"}, {"tipo": "motor", "id": "mflux"}, {"tipo": "volumen", "id": "datos"})],
    "autopiloto plan --json-stdin": [({}, {**_V1, "objetivo": {"tipo": "modelo", "id": CHAT}}),
                                     ({}, {**_V1, "objetivo": {"tipo": "motor", "id": "mflux"}})],
    "ajuste contexto <id> <n> --json": [({"<id>": CHAT, "<n>": "262144"}, None)],
    "ajuste motor <id> <motor> --json": [({"<id>": CHAT, "<motor>": "omlx"}, None)],
    "ajuste flash <id> <valor> --json": [*_MODELO, ({}, None)],
    "ajuste razonamiento <id> <nivel> --json": [({"<id>": CHAT, "<nivel>": "high"}, None), ({}, None)],
    "ajuste capas <id> <n> --json": [*_MODELO, ({}, None)],
    "diagnosticar <id> --json": [({"<id>": ident}, None) for ident in ("descarga_fallida", "generacion_memoria", "prueba")],
    "asistir --json-stdin": [({}, {**_V1, "tarea": "sugerir_nombre", "texto": "hola"}), ({}, None)],
    "identificar --json-stdin": [({}, {**_V1, "ruta": "/no/existe.gguf"}), ({}, None)],
    "reparar-rutas --json": [({}, None)],
}
# Lo que no escribe Brida o no es un texto para la persona, con su porqué. La clave es el camino, sin índices.
AJENOS = {
    r"motores\.estado": "Lo que anotó el actualizador: la app lo lee como código (`VistaActividad.motor`) y lo dice con sus textos.",
    r"motores\.estado_b21": "Código de situación del registro de motores.",
    r"mlx\.estado|dependencias\.estado_version|perfiles\.modelos\.motor_fuente": "Códigos que la app compara en español.",
    r"plantillas\.parametros\.\w+\.valores": "Los valores que la app devuelve al generar («sí»), que ella rotula.",
    r"unidades\.\w+\.unidad": "La app dice cada unidad por su clave (`PalabrasServicio`).",
    r"(.*\.)?descripcion\.es": "La misma descripción en los tres idiomas; la app escoge.",
    r"comparativa_stt\.corpus\.frase": "La frase grabada con la que se miden los dictados.",
}
# Los nombres de los campos de una orden mal formada se dicen tal cual: son los que hay que escribir.
CAMPOS = re.compile(r"(?:fields: |字段：|invalid parameter: |参数无效：)[\w?, ]+")


def _modulo(nombre: str, ruta: str):
    cargador = importlib.machinery.SourceFileLoader(nombre, str(ruta))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


def textos(datos, camino: str = ""):
    if isinstance(datos, dict):
        for clave, valor in datos.items():
            yield from textos(valor, f"{camino}.{clave}")
    elif isinstance(datos, list):
        for valor in datos:
            yield from textos(valor, camino)
    elif isinstance(datos, str):
        yield camino.lstrip("."), datos


@unittest.skipUnless(sys.platform == "darwin" and AISLAR.is_file(), "hace falta el recinto de macOS del repositorio")
class LecturasEnTresIdiomasTests(unittest.TestCase):
    maxDiff = None
    idiomas = ("en", "zh-Hans")

    @classmethod
    def setUpClass(cls):
        cls.guarda = _modulo("guarda_frases", GUARDA)
        cls.ordenes = {" ".join(forma): contrato for forma, contrato in _modulo("modelos_control_tabla", CONTROL).ORDENES_APP}
        cls.tmp = Path(tempfile.mkdtemp(prefix="tres-idiomas-", dir=os.path.realpath(os.environ.get("BRIDA_TMP") or tempfile.gettempdir())))
        cls.addClassCleanup(shutil.rmtree, cls.tmp, True)
        pesos = cls.tmp / "pesos"
        pesos.mkdir()
        casa = cls.tmp / "casa"
        casa_llena.siembra(casa / "estado", str(pesos))
        catalogo = casa_llena.catalogo(str(pesos))
        (casa / "catalogo.json").write_text(json.dumps(catalogo, ensure_ascii=False), encoding="utf-8")
        for modelo in catalogo.values():
            for ruta in filter(None, (modelo["pesos"], modelo.get("mmproj"), modelo["binario"])):
                Path(ruta).write_bytes(b"GGUF" + b"\0" * 64)
        cls.casa = casa
        cls.programa = ["BRIDA_DERIVADO=1", CONTROL]
        if binario := os.environ.get("BRIDA_BINARIO_RUST"):   # dentro del recinto solo se ejecuta lo de su carpeta
            cls.programa = [shutil.copy(binario, cls.tmp / "brida"), "modelos-control"]
        with ThreadPoolExecutor(min(8, os.cpu_count() or 4)) as hilos:
            cls.dichas = dict(zip(cls._casos(), hilos.map(cls._contesta, cls._casos()), strict=True))

    @classmethod
    def _casos(cls) -> list[tuple[str, int, str]]:
        return [(orden, i, idioma) for orden in cls.ordenes for i in range(len(PREGUNTAS.get(orden, [0])))
                for idioma in cls.idiomas]

    @classmethod
    def _contesta(cls, caso: tuple[str, int, str]) -> tuple[int, str, str]:
        orden, i, idioma = caso
        valores, entrada = PREGUNTAS[orden][i] if orden in PREGUNTAS else ({}, None)
        palabras = [{**VALORES, **valores}.get(p, p) for p in orden.split()]
        r = subprocess.run(
            ["/bin/sh", str(AISLAR), "/usr/bin/env", f"BRIDA_IDIOMA_ORDEN={idioma}", *map(str, cls.programa), *palabras],
            input=json.dumps(entrada or {}).encode() if "stdin" in cls.ordenes[orden] else b"", capture_output=True, timeout=120, check=False, cwd=cls.tmp,
            env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(cls.tmp / "pesos"), "BRIDA_TMP": str(cls.tmp),
                 "BRIDA_SEMILLA_PRUEBA": str(cls.casa),
                 **{k: v for k, v in os.environ.items() if k == "RUST_ANYTHING_PYTHON"}})
        return r.returncode, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace")

    def en_espanol(self, texto: str) -> list[str]:
        """Las palabras que delatan que `texto`, o un trozo suyo, sigue en español."""
        # Lo citado, las rutas y los nombres de archivo no los escribe Brida.
        limpio = CAMPOS.sub("", texto)
        limpio = re.sub(r"“[^”]*”|`[^`]*`|https?://\S+|\S*[/_]\S*|\S+\.\w{2,}\b|\b[\w.]+-[\w.-]+", " ", limpio)
        if " " not in limpio.strip() and not re.search(r"[áéíóúñ]", limpio):
            return []   # una palabra suelta es un código: la app la dice con sus propios textos
        palabras = set(re.findall(r"\b[a-záéíóúñü]+\b", limpio.lower()))
        return sorted(palabras & self.guarda.vocabulario() | {m.group() for m in self.guarda.QUEDA.finditer(limpio)})

    def test_todas_contestan(self):
        """Una orden que no llega a correr no tiene español que encontrar."""
        mudas = {orden: error[-200:] for (orden, _, _), (codigo, salida, error) in self.dichas.items()
                 if codigo in (126, 127) or not (salida + error).strip()}
        self.assertEqual(mudas, {})

    def test_ninguna_orden_contesta_en_espanol_a_quien_usa_otro_idioma(self):
        fallos: dict[str, dict[str, str]] = {}
        for (orden, _, idioma), (_, salida, error) in self.dichas.items():
            try:
                datos = json.loads(salida) if salida.strip() else {}
            except ValueError:
                datos = {"salida": salida}
            for camino, texto in [*textos(datos), *(("stderr", linea) for linea in error.splitlines())]:
                if not any(re.fullmatch(ajeno, camino) for ajeno in AJENOS) and self.en_espanol(texto):
                    fallos.setdefault(f"{orden} · {camino}", {})[texto[:160]] = idioma
        self.assertEqual(fallos, {}, f"{len(fallos)} campos en español")


if __name__ == "__main__":
    unittest.main()
