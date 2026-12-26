"""Receta v1: el esquema cerrado, los motivos de rechazo y el almacén."""
from __future__ import annotations

import copy
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import idioma, motores, receta_modelo as rm   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402

RECETA = {
    "version": 1,
    "modelo": {"repo": "Org/Modelo-Pequeno", "revision": "a" * 40, "licencia": "apache-2.0",
               "archivos": [{"ruta": "config.json", "sha256": "1" * 64, "bytes": 120},
                            {"ruta": "pesos/model.safetensors", "sha256": "2" * 64, "bytes": 4096}]},
    "ejecutor": {"motor": "idol-sdk", "tarea": "text-classification", "licencia": "Apache-2.0"},
    "entradas": [{"nombre": "texto", "tipo": "texto", "obligatoria": True, "maximo": 20000}],
    "salidas": [{"nombre": "etiquetas", "tipo": "etiquetas"}],
    "limites": {"memoria_gib": 2.0, "plazo_s": 120, "entrada_bytes": 65536, "salida_bytes": 1048576},
    "dependencias": [{"paquete": "torch", "version": "2.16.0", "sha256": ["3" * 64]}],
}


def con(camino: str, valor) -> dict:
    """La receta de muestra con un solo cambio en `a.b.0.c`."""
    receta = copy.deepcopy(RECETA)
    destino = receta
    *partes, ultima = [int(p) if p.isdigit() else p for p in camino.split(".")]
    for parte in partes:
        destino = destino[parte]
    destino[ultima] = valor
    return receta


class EsquemaTests(unittest.TestCase):
    def test_la_receta_de_muestra_vale(self):
        self.assertEqual(rm.validar(copy.deepcopy(RECETA)), RECETA)

    def test_cada_defecto_se_rechaza_con_su_motivo(self):
        casos = {
            "hash mal formado": (con("modelo.archivos.0.sha256", "abc"), "hash_mal_formado", "«abc»"),
            "revisión que no es un commit": (con("modelo.revision", "main"), "hash_mal_formado", "«main»"),
            "ruta con ..": (con("modelo.archivos.0.ruta", "../secreto"), "ruta_fuera", "sale de la carpeta"),
            "ruta absoluta": (con("modelo.archivos.0.ruta", "/etc/hosts"), "ruta_fuera", "«/etc/hosts»"),
            "ruta que da un rodeo": (con("modelo.archivos.0.ruta", "a/../../b"), "ruta_fuera", "modelo.archivos[0].ruta"),
            "ruta con ~": (con("modelo.archivos.0.ruta", "~/x"), "ruta_fuera", "sale de la carpeta"),
            "campo desconocido": (con("limites.gpu", 1), "campo_desconocido", "limites.gpu"),
            "campo desconocido en la raíz": (con("extra", 1), "campo_desconocido", "extra"),
            "orden de shell": (con("ejecutor.comando", "sh -c 'rm -rf /'"), "orden_de_shell", "ejecutor.comando"),
            "orden de shell como motor": (con("ejecutor.motor", "/bin/sh -c ls"), "orden_de_shell", "no órdenes"),
            "dependencia sin hash": (con("dependencias.0", {"paquete": "torch", "version": "2.16.0"}),
                                     "dependencia_sin_hash", "«torch»"),
            "dependencia con lista de hashes vacía": (con("dependencias.0.sha256", []), "dependencia_sin_hash", "«torch»"),
            "ejecutor inexistente": (con("ejecutor.motor", "motor-inventado"), "ejecutor_inexistente", "«motor-inventado»"),
            "tipo de entrada desconocido": (con("entradas.0.tipo", "holograma"), "valor_no_valido", "«holograma»"),
            "límite fuera de rango": (con("limites.plazo_s", 10 ** 9), "numero_fuera_de_rango", "limites.plazo_s"),
            "un booleano no es un número": (con("limites.plazo_s", True), "numero_fuera_de_rango", "limites.plazo_s"),
            "tarea que no existe": (con("ejecutor.tarea", "tarea-inventada"), "valor_no_valido", "«tarea-inventada»"),
            "estado puesto a mano": (con("estado", "verificada"), "campo_de_brida", "estado"),
            "confianza puesta a mano": (con("confianza", {}), "campo_de_brida", "confianza"),
            "archivo repetido": (con("modelo.archivos.1.ruta", "config.json"), "repetido", "«config.json»"),
            "versión futura": (con("version", 2), "version_no_admitida", "2"),
        }
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
            for nombre, (receta, codigo, fragmento) in casos.items():
                with self.subTest(nombre), self.assertRaises(rm.RecetaInvalida) as contexto:
                    rm.validar(receta)
                self.assertEqual(contexto.exception.codigo, codigo, nombre)
                self.assertIn(fragmento, str(contexto.exception), nombre)

    def test_cada_campo_obligatorio_hace_falta(self):
        for campo in RECETA:
            receta = {k: v for k, v in RECETA.items() if k != campo}
            with self.subTest(campo), self.assertRaises(rm.RecetaInvalida) as contexto:
                rm.validar(receta)
            self.assertEqual((contexto.exception.codigo, contexto.exception.campo), ("falta_campo", campo))

    def test_todo_ejecutor_admitido_esta_en_el_registro(self):
        for motor in motores.registro():
            rm.validar(con("ejecutor.motor", motor))

    def test_el_motivo_sale_en_el_idioma_elegido(self):
        for codigo, esperado in (("es", "Falta un campo"), ("en", "A required field"), ("zh-Hans", "缺少必填字段")):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}), self.assertRaisesRegex(rm.RecetaInvalida, esperado):
                rm.validar({})


class AlmacenTests(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        carpeta = Path(rm._carpeta())
        for archivo in carpeta.glob("*") if carpeta.is_dir() else ():
            archivo.unlink()
        Path(rm._ruta_cuarentena()).unlink(missing_ok=True)
        self.carpeta = carpeta

    def test_guardar_y_leer(self):
        ident = rm.guardar(copy.deepcopy(RECETA))
        self.assertEqual(ident, "org--modelo-pequeno--aaaaaaaaaaaa--text-classification")
        leida = rm.leer(ident)
        self.assertEqual({k: leida[k] for k in RECETA}, RECETA)
        self.assertEqual((leida["estado"], leida["humo"]["estado"], leida["confianza"]),
                         ("candidata", "pendiente", {"origen": "formato", "codigo": []}))
        self.assertEqual((self.carpeta / f"{ident}.json").stat().st_mode & 0o777, 0o600)
        self.assertIsNone(rm.leer("org--otro--aaaaaaaaaaaa--fill-mask"))

    def test_una_receta_danada_no_oculta_las_demas(self):
        buena = rm.guardar(copy.deepcopy(RECETA))
        otra = rm.guardar(con("ejecutor.tarea", "fill-mask"))
        (self.carpeta / f"{otra}.json").write_text('{"version": 1, "mod', encoding="utf-8")
        alterada = rm.guardar(con("ejecutor.tarea", "translation"))
        documento = json.loads((self.carpeta / f"{alterada}.json").read_text(encoding="utf-8"))
        documento["modelo"]["archivos"][0]["ruta"] = "../fuera"
        (self.carpeta / f"{alterada}.json").write_text(json.dumps(documento), encoding="utf-8")
        (self.carpeta / "copiada.json").write_text((self.carpeta / f"{buena}.json").read_text("utf-8"), "utf-8")
        listado = rm.listar()
        self.assertEqual(list(listado["recetas"]), [buena])
        self.assertEqual({d["id"] for d in listado["danadas"]}, {otra, alterada, "copiada"})
        for contenido in ('{"version": ' + "9" * 5000 + "}", "[" * 100_000, "\ud800".encode("utf-16", "surrogatepass"),
                          b"x" * (rm.MAX_RECETA_BYTES + 1)):
            with self.subTest(contenido[:14]):
                (self.carpeta / f"{otra}.json").write_bytes(contenido.encode() if isinstance(contenido, str) else contenido)
                listado = rm.listar()
                self.assertEqual((list(listado["recetas"]), len(listado["danadas"])), ([buena], 3))
        self.assertTrue(all(d["motivo"] for d in listado["danadas"]))

    def test_volver_a_guardar_lo_mismo_conserva_la_prueba(self):
        ident = rm.guardar(copy.deepcopy(RECETA))
        rm.anotar_humo(ident, rm.huella(rm.leer(ident)), superada=True, version_motor="5.27.1", dispositivo="mps")
        rm.guardar(copy.deepcopy(RECETA))
        self.assertEqual(rm.leer(ident)["estado"], "verificada")
        rm.guardar(con("modelo.archivos.0.sha256", "9" * 64))
        self.assertEqual(rm.leer(ident)["estado"], "candidata", "otro contenido exige otra prueba")

    def test_el_codigo_del_repositorio_queda_anotado(self):
        codigo = [{"ruta": "modeling.py", "sha256": "4" * 64, "bytes": 10}]
        ident = rm.guardar(copy.deepcopy(RECETA), codigo=codigo)
        self.assertEqual(rm.leer(ident)["confianza"], {"origen": "codigo_del_repositorio", "codigo": codigo})

    def test_un_archivo_que_puede_ejecutar_codigo_hay_que_declararlo(self):
        for ruta in ("modeling.py", "pytorch_model.bin", "x.so"):
            receta = con("modelo.archivos.0.ruta", ruta)
            with self.subTest(ruta):
                with self.assertRaises(rm.RecetaInvalida) as contexto:
                    rm.guardar(receta)
                self.assertEqual(contexto.exception.codigo, "codigo_sin_declarar")
                with self.assertRaises(rm.RecetaInvalida):
                    rm.guardar(receta, codigo=[{"ruta": ruta, "sha256": "8" * 64, "bytes": 1}])
                rm.guardar(receta, codigo=[{"ruta": ruta, "sha256": "1" * 64, "bytes": 120}])

    def test_la_cuarentena_no_se_levanta_sola(self):
        ident = rm.guardar(copy.deepcopy(RECETA))
        self.assertEqual(rm.poner_en_cuarentena(ident)["estado"], "cuarentena")
        self.assertIsNone(rm.anotar_humo(ident, rm.huella(rm.leer(ident)), superada=True))
        rm.guardar(con("modelo.archivos.0.sha256", "9" * 64))
        self.assertEqual(rm.leer(ident)["estado"], "cuarentena")
        (self.carpeta / f"{ident}.json").write_text("dañada", encoding="utf-8")
        rm.guardar(copy.deepcopy(RECETA))
        self.assertEqual(rm.leer(ident)["estado"], "cuarentena", "dañar el archivo no la levanta")

    def test_la_cuarentena_alcanza_a_las_demas_recetas_del_modelo(self):
        otra_tarea = rm.guardar(con("ejecutor.tarea", "fill-mask"))
        rm.poner_en_cuarentena(rm.guardar(copy.deepcopy(RECETA)))
        self.assertEqual(rm.leer(otra_tarea)["estado"], "cuarentena")
        self.assertFalse(rm.en_cuarentena(con("modelo.repo", "otra/copia")), "los pesos no hacen nada: no contagian")
        rm.levantar_cuarentena(RECETA)
        self.assertEqual({r["estado"] for r in rm.listar()["recetas"].values()}, {"candidata"})

    def test_la_cuarentena_sigue_al_codigo_y_se_levanta_por_modelo(self):
        def con_codigo(repo: str, *archivos: dict) -> dict:
            receta = con("modelo.repo", repo)
            receta["modelo"]["archivos"] += archivos
            return receta

        malo = {"ruta": "modeling.py", "sha256": "7" * 64, "bytes": 90}
        otro = {"ruta": "otro.py", "sha256": "8" * 64, "bytes": 90}
        vacio = {"ruta": "__init__.py", "sha256": "e" * 64, "bytes": 0}
        original, copia = con_codigo("org/malo", malo, otro, vacio), con_codigo("otra/copia", malo, vacio)
        rm.poner_en_cuarentena(rm.guardar(original, codigo=[malo, otro, vacio]))
        self.assertTrue(rm.en_cuarentena(copia), "el mismo código con otro nombre")
        self.assertFalse(rm.en_cuarentena(con_codigo("org/ajeno", vacio)), "un archivo vacío lo tiene cualquiera")
        rm.levantar_cuarentena(copia)
        self.assertFalse(rm.en_cuarentena(copia))
        self.assertTrue(rm.en_cuarentena(original), "levantar la copia no levanta el original")
        self.assertTrue(rm.en_cuarentena(con_codigo("org/tercero", otro)), "ni el resto de su código")

    def test_un_registro_de_cuarentena_ilegible_no_abre_la_puerta(self):
        rm.guardar(copy.deepcopy(RECETA))
        Path(rm._ruta_cuarentena()).write_text("{", encoding="utf-8")
        with self.assertRaises(rm.RecetaInvalida) as contexto:
            rm.en_cuarentena(RECETA)
        self.assertEqual(contexto.exception.codigo, "cuarentena_ilegible")

    def test_el_resultado_de_otra_receta_se_descarta(self):
        ident = rm.guardar(copy.deepcopy(RECETA))
        probada = rm.huella(rm.leer(ident))
        rm.guardar(con("modelo.archivos.0.sha256", "9" * 64))
        self.assertIsNone(rm.anotar_humo(ident, probada, superada=True))
        self.assertEqual(rm.leer(ident)["estado"], "candidata")

    def test_una_escritura_que_falla_deja_la_receta_anterior(self):
        ident = rm.guardar(copy.deepcopy(RECETA))
        probada = rm.huella(rm.leer(ident))
        with mock.patch("os.replace", side_effect=OSError(28, "sin espacio")), self.assertRaises(OSError):
            rm.anotar_humo(ident, probada, superada=False, motivo="x")
        self.assertEqual(rm.leer(ident)["estado"], "candidata")
        self.assertEqual([p.name for p in self.carpeta.glob("*.tmp")], [])

    def test_un_id_no_puede_salir_de_la_carpeta(self):
        for ident in ("../raices", "a/b", "", "..", "A" * 5):
            with self.subTest(ident), self.assertRaises(rm.RecetaInvalida):
                rm.leer(ident)

    def test_las_claves_de_los_motivos_existen(self):
        fuente = Path(rm.__file__).read_text(encoding="utf-8")
        import re
        codigos = set(re.findall(r'RecetaInvalida\(\s*"([a-z_]+)"', fuente))
        self.assertGreater(len(codigos), 10)
        self.assertEqual({c for c in codigos if f"receta_{c}" not in idioma._TEXTOS}, set())


if __name__ == "__main__":
    unittest.main()
