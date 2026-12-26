"""«Construir con piezas»: el guion, el bucle de revisión y el trabajo de `generar`. Sin Sculta, sin modelos y sin red: el taller
y la conversación son dobles. Con Sculta instalado, además se comprueba contra el programa de verdad."""
from __future__ import annotations

import contextlib
import io
import json
import math
import os
import re
import shutil
import subprocess
import struct
import sys
import tempfile
import time
import types
import unittest
import urllib.error
import zipfile
import zlib
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import construir_piezas as cp, generar, generar_construccion as gc, guion_piezas as gp, idioma, motores, rutas, taller_sculta as ts, usdz_de_glb  # noqa: E402



def _bloque(tipo: bytes, datos: bytes) -> bytes:
    return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos))


PNG = b"\x89PNG\r\n\x1a\n" + _bloque(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0)) + _bloque(b"IDAT", zlib.compress(b"\0\0")) + _bloque(b"IEND", b"")


class Guion(unittest.TestCase):
    def normal(self, guion):
        return "\n".join(gp.normalizar(guion))

    def test_una_sentencia_conserva_todas_sus_lineas(self):
        ss = gp.sentencias('a = box(1,\n  2, 3)\n  | bevel(top, 0.1)\n# nota\n\nb = 2 # dos')
        self.assertEqual([gp.nombre(s) for s in ss], ["a", "b"])
        self.assertIn("bevel", ss[0])

    def test_los_comentarios_no_llegan_al_guion(self):
        self.assertEqual(gp.sentencias('// medidas\nr = 0.2     // radio exterior\nh = 1 // altura del cuerpo\np = [(0, 1), // abajo\n  (1, 2)]  # fin\n'
                                       'k = w[i // 2]\nj = i // n\nc = box(1, 1, 1) | mat("#1 // a b", color=(1, 1, 1)) # rojo'),
                         ["r = 0.2", "h = 1", "p = [(0, 1),\n  (1, 2)]", "k = w[i // 2]", "j = i // n",
                          'c = box(1, 1, 1) | mat("#1 // a b", color=(1, 1, 1))'])

    def test_cambiar_una_pieza_deja_las_demas_como_estaban(self):
        nuevo = gp.unir("alto = 2\ntorre = cyl(1, alto)\ncasa = box(1, 1, 1)", "torre = cyl(1, alto * 2)\npuerta = box(1, 1, 1)")
        self.assertEqual(nuevo.splitlines(), ["alto = 2", "torre = cyl(1, alto * 2)", "casa = box(1, 1, 1)", "puerta = box(1, 1, 1)"])

    def test_quitar_una_pieza(self):
        self.assertEqual(gp.unir("a = box(1,1,1)\nb = box(2,2,2)", 'del("a")'), "b = box(2,2,2)")

    def test_lo_que_se_usa_va_antes_aunque_llegue_despues(self):
        self.assertEqual(gp.unir("torre = cyl(1, 2)", "torre = cyl(1, alto)\nalto = 3").splitlines(), ["alto = 3", "torre = cyl(1, alto)"])

    def test_un_material_guardado_en_una_variable_se_escribe_en_su_pieza(self):
        self.assertEqual(self.normal('rojo = mat("rojo", color=(1, 0, 0))\na = box(1, 1, 1) | rojo\nb = box(1, 1, 1) | mat(rojo)'),
                         'a = box(1, 1, 1) | mat("rojo", color=(1, 0, 0))\nb = box(1, 1, 1) | mat("rojo", color=(1, 0, 0))')

    def test_una_funcion_en_cadena_lleva_parentesis(self):
        self.assertIn("a = box(1, 1, 1) | barro()", self.normal('def barro(p) = p | mat("barro")\na = box(1, 1, 1) | barro'))

    def test_un_bisel_en_varias_aristas(self):
        self.assertEqual(self.normal("a = box(1, 1, 1) | bevel([top_rim, bottom_rim], 0.1, segs=3)"),
                         "a = box(1, 1, 1) | bevel(top_rim, 0.1, segs=3) | bevel(bottom_rim, 0.1, segs=3)")

    def test_juntarlo_todo_al_final_no_lo_repite(self):
        self.assertEqual(self.normal("a = box(1, 1, 1)\nb = cyl(1, 1)\nescena = union([a, b])"), "a = box(1, 1, 1)\nb = cyl(1, 1)")
        self.assertIn("cuerpo = union([a, b])", self.normal("a = box(1, 1, 1)\nb = cyl(1, 1)\ncuerpo = union([a, b])\nfin = cuerpo | cut(box(1, 1, 1))"))

    def test_juntarlo_todo_no_lo_deja_en_una_sola_pieza(self):
        partes = [f"_p{i} = box(1, 1, {i + 1})" for i in range(5)]
        ss = gp.normalizar("\n".join([*partes, "union([_p0, _p1, _p2, _p3, _p4])"]))
        self.assertEqual([gp.nombre(s) for s in ss], ["p0", "p1", "p2", "p3", "p4"])
        ss = gp.normalizar("def poste(x) = cyl(0.1, 1, at=(x, 0, 0.5))\n_a = poste(0)\n_b = poste(1)\n_c = poste(2)\n_d = [poste(3), poste(4)]\n"
                           "_a | add(_b, _c) | add(_d) | smooth(angle=35)")
        self.assertEqual([gp.nombre(s) for s in ss], ["poste", "a", "b", "c", "d"])
        pocas = gp.normalizar("\n".join([*partes[:2], "asa = union([_p0, _p1])", "cuerpo = cyl(1, 1)"]))
        self.assertEqual([gp.nombre(s) for s in pocas], ["_p0", "_p1", "asa", "cuerpo"])

    def test_una_pieza_auxiliar_que_nadie_usa_sale(self):
        self.assertEqual(self.normal("_casa = box(1, 1, 1)\n_hueco = box(1, 1, 1)\nmuro = box(2, 2, 2) | cut(_hueco)").splitlines()[0], "casa = box(1, 1, 1)")
        self.assertIn("_hueco = box", self.normal("_hueco = box(1, 1, 1)\nmuro = box(2, 2, 2) | cut(_hueco)"))

    def test_una_expresion_sin_nombre_recibe_uno(self):
        self.assertEqual(self.normal("box(1, 1, 1)\npieza_1 = cyl(1, 1)"), "pieza_2 = box(1, 1, 1)\npieza_1 = cyl(1, 1)")

    def test_ocultar_no_toca_los_argumentos_con_el_mismo_nombre(self):
        self.assertEqual(gp.ocultar(["r = box(1, 1, 1)", "b = r | radial(4, r=2)"], {"r"}), ["_r = box(1, 1, 1)", "b = _r | radial(4, r=2)"])

    def test_las_copias_son_geometria(self):
        def una(s):
            return gp.normalizar("_r = box(1, 1, 1)\n" + s)[-1]
        self.assertEqual(una("a = inst(_r, at=[x, -wy, rw], rot=(0, a, 0), group=\"r/1\")"), "a = (_r | rot(0, a, 0) | move(x, -wy, rw))")
        self.assertEqual(una("a = inst(_r, at=[(1, 2, f(3, 4))])"), "a = union([_r | move(sitio) for sitio in [(1, 2, f(3, 4))]])")
        self.assertEqual(una("a = inst(_r, at=[(1, 2, 3), (4, 5, 6), (7, 8, 9)])"),
                         "a = union([_r | move(sitio) for sitio in [(1, 2, 3), (4, 5, 6), (7, 8, 9)]])")
        self.assertEqual(una("a = inst(_r, at=[(x, y, 1) for (x, y) in E])"), "a = union([_r | move(sitio) for sitio in [(x, y, 1) for (x, y) in E]])")
        self.assertEqual(una("a = [inst(_r, at=(0, 0, 3), rot=(0, g, 0)) for g in (45, 135)]"), "a = [(_r | rot(0, g, 0) | move(0, 0, 3)) for g in (45, 135)]")
        for igual in ("a = inst(_r, at=S, rot=G)", "a = inst(_r, at=S, scale=2)"):
            self.assertEqual(una(igual), igual)

    def test_lo_que_se_escribe_como_en_python(self):
        self.assertEqual(gp.normalizar("g = 22.5\na = cyl(1, 1, rot=g) cut(box(1, 1, 3, rot=45)) | bevel(0.1)")[-1],
                         "a = cyl(1, 1, rot=(0, 0, g)) | cut(box(1, 1, 3, rot=(0, 0, 45))) | bevel(0.1)")
        self.assertEqual(gp.normalizar("a = box(1, 1, 1, rot=(0, 0, 9)) | cut(box(1, 1, 3))")[-1], "a = box(1, 1, 1, rot=(0, 0, 9)) | cut(box(1, 1, 3))")

        self.assertEqual(gp.normalizar("def poste(x, y) =\n  cyl(1, 1, at=(x, y, 0)) |\n  add(box(1, 1, 1))"),
                         ["def poste(x, y) = cyl(1, 1, at=(x, y, 0)) |\n  add(box(1, 1, 1))"])
        self.assertEqual(gp.normalizar('pi = 3.14\nrótula = sphere(1) | at=(0, 0, f(2)) | mat("ámbar", color=(1, 1, 0))'),
                         ['rotula = sphere(1) | move(0, 0, f(2)) | mat("ámbar", color=(1, 1, 0))'])
        self.assertEqual(gp.normalizar("a = box(1, 1, 1) | move(z=0.3) | add(cyl(1, 1), sphere(1)) | cut(box(1, 1, 1), at=(0, 0, 1))"),
                         ["a = box(1, 1, 1) | move(0, 0, 0.3) | add(cyl(1, 1)) | add(sphere(1)) | cut(box(1, 1, 1), at=(0, 0, 1))"])

    def test_un_angulo_en_grados_no_descoloca_la_pieza(self):
        self.assertEqual(self.normal("t = 35\npico = cone(1, 2, 3) | rot(t, 0, 0) | move(0, -sin(t), 0.5 * cos(t + 5))").splitlines()[1],
                         "pico = cone(1, 2, 3) | rot(t, 0, 0) | move(0, -sin((t) * pi / 180), 0.5 * cos((t + 5) * pi / 180))")
        for igual in ("r = union([box(1, 1, 1, at=(cos(a * pi / 4), sin(a * pi / 4), 0)) for a in range(8)])",
                      "r = union([box(1, 1, 1, at=(cos(g), 0, 0)) for g in [k * 2 * pi / 8 for k in range(8)]])",
                      "r = box(1, 1, 1, at=(cos(0.7), 0, 0))", 'r = box(1, 1, 1, at=(cos(x), 0, 0)) | mat("ñu")',
                      "g = pi / 6\nr = box(1, 1, 1, at=(cos(g), 0, 0)) | rot(0, 0, g * 180 / pi)"):
            self.assertEqual(self.normal(igual), igual)
        self.assertIn("at=(cos((a) * pi / 180), 0, 0)", self.normal("r = union([box(1, 1, 1, at=(cos(a), 0, 0)) for a in (0, 120, 240)])"))
        self.assertIn("at=(cos((g) * pi / 180),\n  0, 0)", self.normal('def pata(g, alto=2) = cyl(0.1, alto, at=(cos(g),\n  0, 0)) | mat("ñu")\np = pata(45)'))
        una = self.normal("t = 35\na = box(1, 1, 1, at=(sin(t), 0, 0), rot=(0, 0, t))")
        self.assertEqual(self.normal(una), una)

    def test_lo_que_solo_sirve_para_hacer_otra_pieza_no_se_ve(self):
        rojo = ' | mat("rojo", color=(1, 0, 0))'
        ss = gp.normalizar(f"pala = box(1, 2, 3)\npalas = pala | radial(3){rojo}\n_corte = box(9, 9, 9)\n_asa = torus(1, 0.1){rojo}")
        self.assertEqual([gp.nombre(s) for s in ss], ["_pala", "palas", "_corte", "asa"])

    def test_al_rehacer_una_pieza_se_van_sus_moldes(self):
        self.assertEqual(gp.unir("_arco = torus(1, 0.1)\n_corte = box(9, 9, 9)\n_suelto = box(1, 1, 1)\nasa = _arco | cut(_corte)", "asa = torus(2, 0.1)"),
                         "_suelto = box(1, 1, 1)\nasa = torus(2, 0.1)")

    def test_las_vistas_no_se_nombran_con_sus_letras(self):
        self.assertEqual(gp.explicacion("F y R: La luz parece apagada.\nISO: La base es tosca.\nT, ISO: Falta una rueda."),
                         ["La luz parece apagada.", "La base es tosca.", "Falta una rueda."])
        self.assertEqual(gp.explicacion("Tiene poca altura: parece un plato."), ["Tiene poca altura: parece un plato."])
        antes = time.monotonic()
        gp.explicacion("F    " * 400 + "sin dos puntos")   # lo escribe un modelo: no puede dejar parado el trabajo
        self.assertLess(time.monotonic() - antes, 1)

    def test_del_texto_del_modelo_sale_el_guion_y_lo_que_ha_visto(self):
        t = "<think>x</think>1. **La torre** queda corta para la casa.\n2. Falta la puerta de la entrada.\ndel(\"puente_viejo\")\n```\na = box(1,1,1)\nb = cyl(1,"
        self.assertEqual(gp.de_respuesta(t, a_medias=True), "a = box(1,1,1)")
        self.assertEqual(gp.explicacion(t), ["La torre queda corta para la casa.", "Falta la puerta de la entrada."])
        self.assertEqual(gp.de_respuesta("La torre es baja.\ntorre = cyl(1, 3)"), "torre = cyl(1, 3)")
        self.assertEqual(gp.de_respuesta("Está todo bien."), "")


class TallerFalso:
    """Cada `nombre = …` es una pieza cerrada; una sentencia con ROTA no compila."""

    def __init__(self, carpeta):
        self.carpeta, self.guiones = carpeta, []

    def referencia(self):
        return "box(sx,sy,sz)"

    def compilar(self, guion, nombre, *, vistas=True):
        ss = gp.normalizar(guion)
        buenas = [s for s in ss if "ROTA" not in s]
        self.guiones.append("\n".join(ss))
        for extension, datos in ((".sculta", "\n".join(buenas).encode()), (".glb", b"glTF" + "\n".join(buenas).encode()), (".png", PNG)):
            Path(self.carpeta, nombre + extension).write_bytes(datos)
        pieza = {"watertight": True, "tris": 12, "verts": 8, "bbox_min": [0, 0, 0], "bbox_max": [1, 1, 1]}
        return ts.Compilado("\n".join(buenas), "\n".join(ss), {gp.nombre(s): pieza for s in buenas if not gp.nombre(s).startswith("_")},
                            [(s, "line 1: ROTA") for s in ss if "ROTA" in s])

    def miniatura(self, nombre, piezas, destino=None):
        destino = destino or f"{nombre}-mini.png"
        Path(self.carpeta, destino).write_bytes(PNG)
        return destino

    def exportar(self, nombre, formato, destino):
        ruta = Path(self.carpeta, destino)
        ruta.write_bytes(b"solid")
        return str(ruta)


def guion(*piezas):
    return "```\n" + "\n".join(f"{p} = box(1, 1, 1)" if "=" not in p else p for p in piezas) + "\n```"


class Bucle(unittest.TestCase):
    def setUp(self):
        self.carpeta = tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.pedidos, self.reloj = [], 0.0

    def construir(self, respuestas, juicios=(), *, al_pedir=None, **opciones):
        respuestas, juicios = list(respuestas), list(juicios)

        def hablar(mensajes, *, esfuerzo, tope, al_texto=None):
            self.pedidos.append((esfuerzo, mensajes[-1]["content"]))
            if al_pedir:
                al_pedir(len(self.pedidos))
            juzga = "¿Cuál se parece más" in mensajes[-1]["content"][-1].get("text", "")
            texto = juicios.pop(0) if juzga else respuestas.pop(0)
            if al_texto:
                al_texto(texto)
            return texto
        self.taller = TallerFalso(self.carpeta)
        self.c = cp.Constructor(self.taller, hablar, encargo="una casa", reloj=lambda: self.reloj, **opciones)
        return self.c.construir()

    def test_se_queda_con_la_mejor_y_no_con_la_ultima(self):
        r = self.construir([guion("a"), guion("b"), guion("mala"), guion("peor")], ["B", "A", "A", "B", "A", "B"])
        self.assertEqual((r.mejor.numero, r.motivo), (1, "no_mejora"))
        self.assertEqual(set(r.mejor.compilado.piezas), {"a", "b"})
        self.assertEqual([v.gana for v in r.versiones], [True, True, False, False])

    def test_tras_un_intento_descartado_lo_piensa_mas(self):
        self.construir([guion("a"), guion("mala"), guion("c")], ["A", "B", "B", "A"], vueltas=2)
        self.assertEqual([e for e, _ in self.pedidos if e != "none"], ["low", "low", "high"])

    def test_lo_descartado_no_entra_en_la_siguiente_version(self):
        r = self.construir([guion("a"), guion("mala"), guion("c")], ["A", "B", "B", "A"], vueltas=2)
        self.assertEqual(set(r.mejor.compilado.piezas), {"a", "c"})

    def test_con_dudas_se_queda_la_que_habia(self):
        self.assertEqual(self.construir([guion("a"), guion("b")], ["A", "A"], vueltas=1).mejor.numero, 0)

    def test_un_juez_que_no_contesta_no_decide(self):
        self.assertEqual(self.construir([guion("a"), guion("b")], ["", "no sé"], vueltas=1).mejor.numero, 0)

    def test_lo_que_no_compila_se_arregla_antes_de_seguir(self):
        r = self.construir([guion("a", "b = ROTA(1)"), guion("b")], vueltas=0)
        self.assertEqual(set(r.mejor.compilado.piezas), {"a", "b"})
        self.assertIn("ROTA", self.pedidos[1][1][0]["text"])

    def test_un_arreglo_que_no_arregla_no_estropea_lo_que_habia(self):
        r = self.construir([guion("a", "b = ROTA(1)"), guion("a = ROTA(2)")], vueltas=0)
        self.assertEqual(set(r.mejor.compilado.piezas), {"a"})
        self.assertEqual(Path(self.carpeta, "version-00.sculta").read_text(), "a = box(1, 1, 1)")

    def test_si_no_hay_nada_que_mejorar_termina(self):
        self.assertEqual(self.construir([guion("a"), "Está igual que lo pedido."]).motivo, "conforme")

    def test_quedarse_pensando_no_es_dar_el_visto_bueno(self):
        r = self.construir([guion("a"), "", guion("b")], ["B", "A"], vueltas=2)
        self.assertEqual((r.motivo, set(r.mejor.compilado.piezas)), ("vueltas", {"a", "b"}))

    def test_no_se_da_por_bueno_lo_que_tiene_piezas_sin_montar(self):
        r = self.construir([guion("a", "b = ROTA(1)"), "", "Está perfecto.", "Está perfecto."])
        self.assertEqual(r.motivo, "no_mejora")

    def test_para_por_tiempo(self):
        def pasa(_):
            self.reloj += 40
        self.assertEqual(self.construir([guion("a"), guion("b")], ["B", "A"], minutos=1, al_pedir=pasa).motivo, "tiempo")

    def test_la_vuelta_que_se_ensena_nunca_pasa_del_total(self):
        def vistas(respuestas, juicios, **opciones):
            res = []
            r = self.construir(respuestas, juicios, avisar=lambda que, **d: res.append(d["vuelta"]) if que == "fase" else None, **opciones)
            return r, res
        r, res = vistas([guion(p) for p in "abc"], ["B", "A"] * 2, partida="casa = box(1, 1, 1)", cambio="más alta", vueltas=2)
        self.assertEqual((len(r.versiones), r.motivo, r.vueltas, max(res)), (4, "vueltas", 2, 2))
        r, res = vistas(["", guion("a"), guion("b"), guion("c")], ["B", "A"] * 2, vueltas=2)
        self.assertEqual((len(r.versiones), r.motivo, r.vueltas, max(res)), (4, "vueltas", 2, 2))
        self.assertEqual(res[0], 0)

    def test_parar_se_queda_con_la_mejor(self):
        def para(n):
            if n == 5:
                raise cp.Parada()
        r = self.construir([guion("a"), guion("b"), guion("c")], ["B", "A"], al_pedir=para)
        self.assertEqual((r.mejor.numero, r.motivo), (1, "parada"))

    def test_si_algo_se_rompe_a_medias_se_queda_con_la_mejor(self):
        def rompe(en, error):
            self.pedidos.clear()

            def al_pedir(n):
                if n == en:
                    raise error
            return al_pedir
        r = self.construir([guion("a"), guion("b"), guion("c")], ["B", "A"], al_pedir=rompe(5, RuntimeError("se apagó")))
        self.assertEqual((r.mejor.numero, r.motivo), (1, "fallo"))
        with self.assertRaises(cp.Cancelado):
            self.construir([guion("a"), guion("b")], al_pedir=rompe(2, cp.Cancelado()))
        with self.assertRaises(RuntimeError):   # sin el cambio hecho no hay nada nuevo que enseñar
            self.construir([], partida="casa = box(1, 1, 1)", cambio="más alta", al_pedir=rompe(1, RuntimeError("se apagó")))

    def test_si_se_quedo_pensando_contesta_sin_pensar(self):
        r = self.construir(["", guion("a")], vueltas=0)
        self.assertEqual((set(r.mejor.compilado.piezas), [e for e, _ in self.pedidos]), ({"a"}, ["low", "none"]))

    def test_sin_una_sola_pieza_lo_dice(self):
        with self.assertRaises(cp.NadaQueEnsenar):
            self.construir(["No puedo.", "Tampoco."])

    def test_un_cambio_parte_de_lo_que_habia_y_se_queda_con_el(self):
        r = self.construir([guion("torre = cyl(1, 9)")], partida="torre = cyl(1, 2)\ncasa = box(1, 1, 1)", cambio="la torre más alta", vueltas=0)
        self.assertEqual((r.mejor.numero, r.mejor.compilado.guion), (1, "torre = cyl(1, 9)\ncasa = box(1, 1, 1)"))
        self.assertTrue(any("la torre más alta" in p.get("text", "") for p in self.pedidos[0][1]))

    def test_un_cambio_que_no_se_hace_no_se_da_por_hecho(self):
        antes = dict(partida="torre = cyl(1, 2)", cambio="la torre más alta")
        for respuestas in (["Ya está bien así.", "No hace falta."], [guion("torre = cyl(1, 2)")], [guion("torre = ROTA(1)"), "", "Perfecto.", "Perfecto."]):
            with self.assertRaises(cp.CambioSinHacer):
                self.construir(respuestas, **antes)
        r = self.construir(["Ya está bien así.", guion("torre = cyl(1, 9)")], vueltas=0, **antes)
        self.assertEqual((r.mejor.numero, r.mejor.compilado.guion), (1, "torre = cyl(1, 9)"))

    def test_de_una_foto_se_pide_el_objeto_y_no_la_habitacion(self):
        foto = Path(self.carpeta, "foto.png")
        foto.write_bytes(PNG)
        self.construir([guion("a")], vueltas=0, referencias=[str(foto)])
        self.assertIn("El fondo no se construye", json.dumps(self.pedidos[0][1], ensure_ascii=False))

    def test_a_un_modelo_que_no_ve_no_se_le_mandan_imagenes(self):
        r = self.construir([guion("a"), guion("b")], ve=False, referencias=["/no/existe.png"], vueltas=1)
        self.assertEqual(r.mejor.numero, 1)
        self.assertFalse(any(p["type"] == "image_url" for _, partes in self.pedidos for p in partes))
        self.assertIn("- a: de (0.00, 0.00, 0.00)", json.dumps(self.pedidos[1][1], ensure_ascii=False))

    def test_se_ve_crecer_mientras_lo_escribe(self):
        self.reloj, vistos = 10.0, []
        self.construir([guion("a", "b")], vueltas=0, avisar=lambda que, **d: vistos.append((que, d.get("piezas"))))
        self.assertIn(("vivo", 1), vistos)


class Flotan(unittest.TestCase):
    @staticmethod
    def pieza(x, z):
        return {"bbox_min": [x, 0, z], "bbox_max": [x + 1, 1, z + 1]}

    def test_solo_flota_lo_que_no_llega_al_suelo_por_ninguna_pieza(self):
        p = self.pieza
        res = ts.flotantes({"base": p(0, 0), "torre": p(0, 1), "punta": p(0, 2), "nube": p(2, 5), "rayo": p(2, 4)},
                           [{"a": "base", "b": "torre", "kind": "Intersecting"}, {"a": "punta", "b": "torre", "kind": "FlushContact"},
                            {"a": "nube", "b": "rayo", "kind": "FlushContact"}])
        self.assertEqual([(f.piezas, f.cercana, f.mover) for f in res], [(["nube", "rayo"], "punta", (-1.02, 0.0, -1.02))])

    def test_de_una_pieza_repetida_se_mira_cada_trozo(self):
        p = self.pieza
        almenas = {"bbox_min": [0, 0, 1], "bbox_max": [9, 1, 2]}
        caja = lambda x, z: ts.Trozo(((x, 0, z), (x + 1, 1, z + 1)))   # noqa: E731
        res = ts.flotantes({"torre": p(0, 0), "almenas": almenas}, [{"a": "torre", "b": "almenas", "kind": "FlushContact"}],
                           {"almenas": [caja(0, 1), caja(4, 1), caja(8, 1)]})
        self.assertEqual([(f.piezas, f.trozos, f.cercana) for f in res], [(["almenas"], (2, 3), "almenas")])
        self.assertEqual(ts.flotantes({"torre": p(0, 0), "almenas": almenas}, [{"a": "torre", "b": "almenas", "kind": "FlushContact"}]), [])

    def test_estar_cerca_no_es_tocarse(self):
        def cubo(x, y, z, lado=1.0):
            v = [(x + i * lado, y + j * lado, z + k * lado) for i in (0, 1) for j in (0, 1) for k in (0, 1)]
            caras = [(0, 1, 3), (0, 3, 2), (4, 6, 7), (4, 7, 5), (0, 4, 5), (0, 5, 1), (2, 3, 7), (2, 7, 6), (0, 2, 6), (0, 6, 4), (1, 5, 7), (1, 7, 3)]
            return ts.trozos_malla._trozo([(v[a], v[b], v[c]) for a, b, c in caras])

        def cono(radio, alto, n=24):
            borde = [(radio * math.cos(2 * math.pi * i / n), radio * math.sin(2 * math.pi * i / n), 0.0) for i in range(n)]
            return ts.trozos_malla._trozo([c for i in range(n) for c in ((borde[i - 1], borde[i], (0.0, 0.0, alto)), (borde[i], borde[i - 1], (0.0, 0.0, 0.0)))])
        tocan = ts.Contactos(0.001).tocan
        self.assertTrue(tocan(cubo(0, 0, 0), cubo(1, 0.2, 0.2)))      # pegados por una cara
        self.assertTrue(tocan(cubo(0, 0, 0), cubo(0.5, 0.5, 0.5)))    # uno metido en otro
        self.assertTrue(tocan(cubo(0, 0, 0), cubo(0.4, 0.4, 0.4, 0.1)))   # entero dentro
        self.assertFalse(tocan(cubo(0, 0, 0), cubo(1.1, 0, 0)))
        self.assertFalse(tocan(cono(1, 2), cubo(0.7, 0.2, 1.5, 0.1)))  # dentro de su caja, fuera del cono
        self.assertTrue(tocan(cono(1, 2), cubo(0.45, -0.05, 1.0, 0.1)))
        self.assertTrue(ts.Contactos(0.001, presupuesto=0).tocan(cono(1, 2), cubo(0.7, 0.2, 1.5, 0.1)))

    def test_un_glb_que_no_se_entiende_no_estorba(self):
        self.assertEqual(ts.trozos_malla.leer(b"glTF", {"a"}), {})
        self.assertEqual(ts.trozos_malla.leer(b"glTF" + bytes(8) + (2).to_bytes(4, "little") + b"JSON{}", {"a"}), {})

    def test_una_pieza_caida_bajo_el_suelo_no_hace_flotar_a_las_demas(self):
        p = self.pieza
        res = ts.flotantes({"asa": p(0, -3), "mesa": p(0, 0), "taza": p(0, 1), "silla": p(4, 0)}, [{"a": "mesa", "b": "taza", "kind": "FlushContact"}])
        self.assertEqual([(f.piezas, f.cercana, f.mover) for f in res], [(["asa"], "mesa", (0.0, 0.0, 2.02))])

    def test_todo_apoyado_no_flota(self):
        self.assertEqual(ts.flotantes({"a": self.pieza(0, 0), "b": self.pieza(3, 0)}, []), [])


class Trabajo(unittest.TestCase):
    FILAS = [{"ident": "grande", "nombre": "Grande", "vision": False, "pesos_gib": 50, "motores": ["llamacpp"]},
             {"ident": "ojos", "nombre": "Con Ojos", "vision": True, "pesos_gib": 20, "motores": ["splash"]}]

    def setUp(self):
        if not rutas.aislado():
            self.skipTest("sin GESTOR_PRUEBA no se escribe un trabajo")
        self.raiz = tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for objeto, nombre, valor in ((rutas, "GENERACIONES", os.path.join(self.raiz, "gen")), (rutas, "NVME", self.raiz),
                                      (motores, "binario", lambda ident: "/usr/bin/true"), (motores, "version_instalada", lambda ident: "0.5.1")):
            p = mock.patch.object(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        p = mock.patch("gestor_modelos.texto_estudio.listar_modelos", lambda *a, **k: self.FILAS)
        p.start()
        self.addCleanup(p.stop)

    def datos(self, **cambios):
        return {"version_contrato": 1, "tipo": "3d", "modo": "piezas", "motor_id": "sculta", "plantilla": {"id": "sculta-piezas", "version": 1},
                "prompt": "una casa con torre", "efimero": True, "parametros": {"vueltas": 1}, **cambios}

    def imagen(self):
        ruta = os.path.join(rutas.GENERACIONES, "entradas", "casa.png")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        Path(ruta).write_bytes(PNG)
        return ruta

    def lanzar(self, respuestas, *, durante=None, **cambios):
        alta = generar.iniciar(self.datos(**cambios), lanzar=lambda jid: None)
        self.assertIsNone(alta["error"], alta["error"])
        respuestas = list(respuestas)

        def adaptador(trabajo, receta, plantilla, carpeta):
            class Conversacion:
                tokens = 7

                def __call__(self, mensajes, *, esfuerzo, tope, al_texto=None):
                    if durante:
                        durante(trabajo)
                    if ((trabajo.tm.leer(trabajo.jid) or {}).get("meta") or {}).get("quedarse"):
                        raise cp.Parada()
                    return respuestas.pop(0)
            return gc.ejecutar(trabajo, receta, plantilla, carpeta, taller=TallerFalso(carpeta), conversacion=Conversacion())
        with mock.patch("os.getpgid", return_value=os.getpid()):
            generar.ejecutar(alta["job_id"], adaptadores={"sculta": adaptador}, turno=_turno_libre)
        return generar.estado(alta["job_id"])

    def test_de_punta_a_punta(self):
        r = self.lanzar(["Faltan cosas.\n" + guion("casa"), "La torre no está puesta.\n" + guion("torre"), "B", "A"])
        self.assertEqual(r["estado"], "completado", r["error"])
        self.assertEqual([os.path.basename(s["ruta"]) for s in r["salidas"]], ["objeto.glb", "objeto.png"])
        self.assertIn(b"torre", Path(r["salidas"][0]["ruta"]).read_bytes())
        self.assertEqual((r["metricas"]["piezas"], r["metricas"]["cerradas"], r["metricas"]["vueltas"]), (2, 2, 1))
        c = r["construccion"]
        self.assertEqual((c["elegida"], c["motivo"], len(c["versiones"])), (1, "vueltas", 2))
        self.assertEqual(c["versiones"][1]["cambios"], ["La torre no está puesta."])
        self.assertTrue(all(os.path.isfile(v[k]) for v in c["versiones"] for k in ("malla", "imagen", "vistas")))

    def test_lo_que_pide_la_persona_y_lo_que_ve_el_modelo_no_van_al_registro(self):
        r = self.lanzar(["Falta una torre secreta.\n" + guion("casa"), "Falta una torre secreta.\n" + guion("torre"), "B", "A"], prompt="una casa secreta")
        from gestor_modelos import trabajos
        registro = json.dumps(trabajos.leer(r["job_id"]), ensure_ascii=False)
        self.assertNotIn("secreta", registro)
        self.assertNotIn("box(1", registro)
        self.assertEqual(os.stat(os.path.join(r["carpeta"], gc.ARCHIVO)).st_mode & 0o077, 0)

    def test_quedarse_con_la_mejor_termina_bien(self):
        def pide(trabajo):
            if (gc.estado(trabajo.meta["carpeta"]) or {}).get("versiones"):
                self.assertIsNone(gc.quedarse({"version_contrato": 1, "job_id": trabajo.jid})["error"])
        r = self.lanzar([guion("casa")], durante=pide)
        self.assertEqual((r["estado"], r["construccion"]["motivo"], r["construccion"]["elegida"]), ("completado", "parada", 0))

    def test_volver_a_una_version_cambia_el_resultado_y_sobrevive_a_guardar(self):
        r = self.lanzar([guion("casa"), guion("torre"), "B", "A"])
        r = gc.elegir_version({"version_contrato": 1, "job_id": r["job_id"], "version": 0})
        self.assertIsNone(r["error"])
        self.assertEqual(r["construccion"]["elegida"], 0)
        self.assertNotIn(b"torre", Path(r["salidas"][0]["ruta"]).read_bytes())
        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), mock.patch("gestor_modelos.firmas.firmante", return_value="app"):
            g = generar.guardar({"version_contrato": 1, "job_id": r["job_id"]})
        self.assertIsNone(g["error"], g["error"])
        self.assertTrue(all(v["malla"].startswith(g["carpeta"]) for v in g["construccion"]["versiones"]))

    def test_exportar_y_lo_que_no_se_puede_exportar(self):
        r = self.lanzar([guion("casa"), "Está bien así."])
        e = gc.exportar({"version_contrato": 1, "job_id": r["job_id"], "formato": "stl"}, taller=TallerFalso(r["carpeta"]))
        self.assertEqual((e["error"], os.path.basename(e["ruta"])), (None, "version-00.stl"))
        self.assertEqual(gc.exportar({"version_contrato": 1, "job_id": r["job_id"], "formato": "fbx"})["error"]["codigo"], "entrada")
        self.assertEqual(gc.exportar({"version_contrato": 1, "job_id": r["job_id"], "version": 7, "formato": "glb"})["error"]["codigo"], "entrada")

    def test_un_cambio_conserva_el_encargo_y_el_original(self):
        r = self.lanzar([guion("casa"), "Está bien así."])
        partida = {"job_id": r["job_id"], "version": 0}
        otro = self.lanzar([guion("chimenea"), "Está bien así."], prompt="con chimenea", partida=partida)
        self.assertEqual(otro["construccion"]["elegida"], 1)
        self.assertIn(b"chimenea", Path(otro["salidas"][0]["ruta"]).read_bytes())
        self.assertNotIn(b"chimenea", Path(r["salidas"][0]["ruta"]).read_bytes())
        receta = json.loads(Path(otro["carpeta"], "receta.json").read_text())
        self.assertEqual((receta["prompt"], receta["encargo"], receta["partida"]), ("con chimenea", "una casa con torre", partida))
        tercero, _, _ = generar.validar(self.datos(prompt="más grande", partida={"job_id": otro["job_id"], "version": 1}))
        self.assertEqual(tercero["encargo"], "una casa con torre\nCambio ya hecho: con chimenea")
        deshecho, _, _ = generar.validar(self.datos(prompt="más grande", partida={"job_id": otro["job_id"], "version": 0}))
        self.assertEqual(deshecho["encargo"], "una casa con torre")   # la versión 0 es la casa de antes de la chimenea

    def test_un_cambio_que_no_sale_lo_dice(self):
        r = self.lanzar([guion("casa"), "Está bien así."])
        otro = self.lanzar(["No sé.", "No sé."], prompt="con chimenea", partida={"job_id": r["job_id"], "version": 0})
        self.assertEqual((otro["estado"], otro["error"]["mensaje"]), ("fallido", idioma.texto("piezas_sin_cambio", modelo="Con Ojos")))

    def test_dice_con_que_imagenes_se_hizo_aunque_ya_no_esten(self):
        ruta = self.imagen()
        r = self.lanzar([guion("casa"), "Está bien así."], entradas=[{"rol": "imagen", "ruta": ruta}])
        c = r["construccion"]
        self.assertEqual((c["con_imagenes"], c["imagenes"]), (1, [os.path.realpath(ruta)]))
        self.assertAlmostEqual(c["empezada"], time.time(), delta=60)
        os.unlink(ruta)
        c = gc.estado(r["carpeta"])
        self.assertEqual((c["con_imagenes"], c["imagenes"]), (1, []))
        r = self.lanzar([guion("casa"), "Está bien así."])
        self.assertEqual((r["construccion"]["con_imagenes"], r["construccion"]["imagenes"]), (0, []))

    def test_las_imagenes_de_un_cambio_se_vuelven_a_comprobar(self):
        buena = self.imagen()
        fuera = os.path.join(os.path.dirname(rutas.GENERACIONES), "fuera.png")
        Path(fuera).write_bytes(PNG)
        self.addCleanup(os.unlink, fuera)
        huella = gc._sha_archivo(buena)
        antes = [{"rol": "imagen", "ruta": buena, "sha256": huella}, {"rol": "imagen_2", "ruta": fuera, "sha256": huella},
                 {"rol": "../x", "ruta": buena, "sha256": huella}, {"rol": "imagen_3", "ruta": buena, "sha256": "otra"}, {"rol": "imagen_4"}, "x"]
        self.assertEqual([e["rol"] for e in gc._las_de_antes({"entradas": antes}, {"tipo": "3d"})], ["imagen"])

    def test_elige_uno_que_vea_y_avisa_si_el_pedido_no_ve(self):
        self.assertEqual(generar.validar(self.datos())[0]["modelo"]["id"], "ojos")
        self.assertEqual(generar.validar(self.datos(modelo={"id": "grande"}))[0]["modelo"]["ve"], False)
        with self.assertRaises(generar.ErrorEntrada):
            generar.validar(self.datos(modelo={"id": "grande"}, entradas=[{"rol": "imagen", "ruta": self.imagen()}]))
        self.assertEqual(generar.validar(self.datos(prompt="", entradas=[{"rol": "imagen", "ruta": self.imagen()}]))[0]["prompt"], "")

    def test_sin_encargo_ni_imagen_no_hay_nada_que_construir(self):
        for cambios in ({"prompt": " "}, {"partida": {"job_id": "abcdef12", "version": 0}}, {"entradas": [{"rol": "mascara", "ruta": self.imagen()}]}):
            with self.subTest(cambios), self.assertRaises(generar.ErrorEntrada):
                generar.validar(self.datos(**cambios))

    def test_sin_elegir_vale_el_que_ya_esta_encendido_si_es_casi_tan_grande(self):
        def fila(ident, gib, ve=True, cargado=False):
            return {"ident": ident, "nombre": ident, "vision": ve, "pesos_gib": gib, "cargado": cargado, "motores": ["splash"]}
        def elige(*filas):
            return gc.elegir_modelo(None, con_imagenes=False, filas=list(filas))["ident"]
        self.assertEqual(elige(fila("enorme", 40), fila("rapido", 20, cargado=True), fila("ciego", 60, ve=False, cargado=True)), "rapido")
        self.assertEqual(elige(fila("enorme", 40), fila("mini", 4, cargado=True)), "enorme")
        self.assertEqual(elige(fila("enorme", 40), fila("rapido", 20)), "enorme")
        self.assertEqual(elige(fila("ciego", 60, ve=False)), "ciego")

    def test_construir_no_impide_encender_un_modelo_ni_pide_su_memoria(self):
        with mock.patch("gestor_modelos.generar_turno.motor_ocupado", lambda m: m == "sculta"), \
                mock.patch("gestor_modelos.migracion.en_curso", return_value=False):
            self.assertEqual(generar.en_uso(solo_trabajo=True), [])
        self.assertLess(generar.necesidad_bytes(generar.validar(self.datos())[0]), 1024 ** 3)

    def test_no_espera_la_memoria_que_ocupa_su_propio_modelo(self):
        alta = generar.iniciar(self.datos(), lanzar=lambda jid: None)
        from gestor_modelos import generar_turno, trabajos
        trabajo = generar_turno._Trabajo(trabajos, alta["job_id"])
        with mock.patch.object(generar_turno, "memoria_suficiente", return_value=(False, "«Con Ojos» ocupa 22 GB")):
            with generar_turno._turno(trabajo, "sculta", 1024 ** 3 // 2, espera=0) as sitio:
                self.assertIsNotNone(sitio)
            with generar_turno._turno(trabajo, "mflux", 1024 ** 3 // 2, espera=0) as sitio:
                self.assertIsNone(sitio)

    def test_la_conversacion_enciende_el_modelo_una_vez_mas_si_se_apago(self):
        encendidos, cuerpos = [], []

        def abrir(peticion, plazo):
            cuerpos.append(json.loads(peticion.data))
            if len(cuerpos) == 1:
                raise ConnectionRefusedError
            r = io.BytesIO(b'data: {"choices":[{"delta":{"content":"hola "}}]}\ndata: {"choices":[{"delta":{"content":"Brida"}}],"usage":{"completion_tokens":3}}\ndata: [DONE]\n')
            return r
        trabajo = types.SimpleNamespace(jid="abcdef12", comprobar=lambda: None, publicar=lambda **_: None, tm=types.SimpleNamespace(leer=lambda _: {}))
        c = gc.Conversacion(trabajo, "ojos", "Con Ojos", encender=lambda *a: encendidos.append(a) or {}, abrir=abrir,
                            servido=lambda: {"cargado": bool(encendidos), "puerto": 1234})
        trozos = []
        self.assertEqual(c([{"role": "user", "content": "x"}], esfuerzo="low", tope=10, al_texto=trozos.append), "hola Brida")
        self.assertEqual((len(encendidos), len(cuerpos), c.tokens, trozos[-1]), (1, 2, 3, "hola Brida"))

    def test_si_solo_piensa_se_le_corta(self):
        linea = b'data: {"choices":[{"delta":{"reasoning_content":"' + b"x" * 1000 + b'"}}]}\n'
        leidas = []

        def abrir(peticion, plazo):
            return contextlib.nullcontext(leidas.append(1) or linea for _ in range(100_000))
        trabajo = types.SimpleNamespace(jid="abcdef12", comprobar=lambda: None, publicar=lambda **_: None, tm=types.SimpleNamespace(leer=lambda _: {}))
        c = gc.Conversacion(trabajo, "ojos", "Con Ojos", abrir=abrir, servido=lambda: {"cargado": True, "puerto": 1234})
        self.assertEqual(c([], esfuerzo="low", tope=10), "")
        self.assertLess(len(leidas), 100_000)

    def test_un_encargo_que_no_le_cabe_no_se_repite_y_lo_dice(self):
        veces = []

        def abrir(peticion, plazo):
            veces.append(1)
            raise urllib.error.HTTPError(peticion.full_url, 400, "context", {}, None)
        trabajo = types.SimpleNamespace(jid="abcdef12", comprobar=lambda: None, publicar=lambda **_: None, tm=types.SimpleNamespace(leer=lambda _: {}))
        c = gc.Conversacion(trabajo, "ojos", "Con Ojos", abrir=abrir, servido=lambda: {"cargado": True, "puerto": 1234})
        with self.assertRaisesRegex(RuntimeError, re.escape(idioma.texto("piezas_no_le_cabe", modelo="Con Ojos"))):
            c([], esfuerzo="low", tope=10)
        self.assertEqual(len(veces), 1)


@contextlib.contextmanager
def _turno_libre(*_a, **_k):
    yield ""


class Vigilado(unittest.TestCase):
    """El guion lo escribe un modelo: si pide demasiado, se corta y se le dice."""

    def correr(self, codigo):
        return ts.lanzar_vigilado([sys.executable, "-c", codigo], cwd="/", env={"PATH": "/usr/bin:/bin"})

    def test_corta_lo_que_ocupa_o_tarda_demasiado(self):
        with mock.patch.object(ts, "MEMORIA_GIB", 0.2):
            r = self.correr("import time; x = bytearray(b'1') * 600_000_000; time.sleep(30)")
        self.assertIn("ocupa más de", r.stderr)
        with mock.patch.object(ts, "PLAZO_S", 0.3):
            r = self.correr("import time; time.sleep(30)")
        self.assertIn("tarda más de", r.stderr)
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.correr("print('hola')").stdout, "hola\n")

    def test_lo_demasiado_pesado_se_le_cuenta_al_modelo(self):
        carpeta = tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))
        self.addCleanup(shutil.rmtree, carpeta, True)
        c = ts.Taller("/bin/ls", carpeta, lanzar=lambda *_a, **_k: subprocess.CompletedProcess([], -9, "", "ocupa más de 6 GB")).compilar("a = sphere(1)", "x")
        self.assertEqual((c.sirve, c.completo, c.raices[0][1]), (False, "a = sphere(1)", "ocupa más de 6 GB"))


class RecintoDeSculta(unittest.TestCase):
    """Un programa que ya no fuera de fiar no puede usar a Brida para leer o escribir fuera de su carpeta."""

    def setUp(self):
        self.carpeta = tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.senuelo = Path(self.carpeta, "receta.json")
        self.senuelo.write_text("de Brida")

    def taller(self, deja):
        def lanzar(orden, *, cwd, env):
            deja(Path(cwd), orden[orden.index("--out") + 1])
            pieza = {"bbox_min": [0, 0, 0], "bbox_max": [1, 1, 1], "watertight": True}
            return subprocess.CompletedProcess(orden, 0, json.dumps({"ok": True, "parts": {"a": pieza}}), "")
        taller = ts.Taller("/bin/ls", self.carpeta, lanzar=lanzar)
        self.addCleanup(taller.cerrar)
        return taller

    def test_la_propia_carpeta_cambiada_por_un_enlace_no_lleva_a_otro_sitio(self):
        ajena = Path(self.carpeta, "ajena")
        ajena.mkdir()
        (ajena / "x.sculta").write_text("de Brida")

        def deja(cwd, out):
            if not cwd.is_symlink():
                shutil.rmtree(cwd)
                os.symlink(ajena, cwd)
            (cwd / out).write_bytes(b"glTF")
        taller = self.taller(deja)
        for _ in range(2):
            with self.assertRaises(ts.FalloTaller):
                taller.compilar("a = box(1, 1, 1)", "x", vistas=False)
        self.assertEqual((ajena / "x.sculta").read_text(), "de Brida")

    def test_al_cerrar_no_queda_nada_suyo(self):
        taller = ts.Taller("/bin/ls", self.carpeta)
        taller._meter("x.sculta", "a")
        taller.cerrar()
        self.assertEqual(os.listdir(self.carpeta), ["receta.json"])

    def test_solo_escribe_en_su_subcarpeta(self):
        visto = []
        taller = self.taller(lambda cwd, out: (visto.append(cwd), (cwd / out).write_bytes(b"glTF")))
        c = taller.compilar("a = box(1, 1, 1)", "x", vistas=False)
        self.assertTrue(c.sirve)
        self.assertEqual({v.parent for v in visto}, {Path(self.carpeta)})
        self.assertIn(f"DATOS={os.path.realpath(taller.recinto)}", " ".join(taller._previa).replace(taller.recinto, os.path.realpath(taller.recinto)))
        self.assertEqual(Path(self.carpeta, "x.glb").read_bytes(), b"glTF")
        self.assertEqual(os.stat(os.path.join(self.carpeta, "x.glb")).st_mode & 0o777, 0o600)

    def test_un_enlace_plantado_no_saca_nada(self):
        for planta in (os.symlink, os.link):
            def deja(cwd, out, planta=planta):
                (cwd / out).unlink(missing_ok=True)
                planta(self.senuelo, cwd / out)
            with self.assertRaises(ts.FalloTaller):
                self.taller(deja).compilar("a = box(1, 1, 1)", "x", vistas=False)
            self.assertFalse(Path(self.carpeta, "x.glb").exists())

    def test_brida_no_escribe_a_traves_de_un_enlace(self):
        def deja(cwd, out):
            (cwd / out).write_bytes(b"glTF")
            for n in ("x.sculta", "camara.json"):
                (cwd / n).unlink(missing_ok=True)
                os.symlink(self.senuelo, cwd / n)
        taller = self.taller(deja)
        for _ in range(2):
            taller.compilar("a = box(1, 1, 1)", "x", vistas=False)
            taller.miniatura("x", {"a": {"bbox_min": [0, 0, 0], "bbox_max": [1, 1, 1]}})
        self.assertEqual(self.senuelo.read_text(), "de Brida")


def glb_de_dos_colores():
    """Una pieza con dos materiales, movida: un triángulo rojo y otro verde."""
    puntos = struct.pack("<9f", 0, 0, 0, 1, 0, 0, 0, 1, 0)
    datos = puntos + struct.pack("<3H", 0, 1, 2) + bytes(2)
    doc = {"asset": {"version": "2.0"}, "nodes": [{"name": "torre 1", "mesh": 0, "translation": [0, 2, 0]}],
           "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1, "material": i} for i in (0, 1)]}],
           "materials": [{"pbrMetallicRoughness": {"baseColorFactor": c, "metallicFactor": 0, "roughnessFactor": 0.5}} for c in ([1, 0, 0, 1], [0, 1, 0, 1])],
           "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}, {"bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR"}],
           "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 6}], "buffers": [{"byteLength": len(datos)}]}
    texto = json.dumps(doc).encode()
    texto += b" " * (-len(texto) % 4)
    return struct.pack("<4sII", b"glTF", 2, 28 + len(texto) + len(datos)) + struct.pack("<I4s", len(texto), b"JSON") + texto \
        + struct.pack("<I4s", len(datos), b"BIN\0") + datos


class Usdz(unittest.TestCase):
    def test_cada_trozo_conserva_su_material(self):
        crudo = usdz_de_glb.convertir(glb_de_dos_colores())
        with zipfile.ZipFile(io.BytesIO(crudo)) as z:
            (ficha,) = z.infolist()
            texto = z.read(ficha).decode()
        self.assertEqual((ficha.compress_type, crudo.index(b"#usda") % 64), (zipfile.ZIP_STORED, 0))
        self.assertIn("diffuseColor = (1, 0, 0)", texto)
        self.assertIn("diffuseColor = (0, 1, 0)", texto)
        self.assertEqual([texto.count(f"material:binding = </Objeto/Materiales/m{i}>") for i in (0, 1)], [1, 1])
        self.assertIn('def Xform "p0_torre_1"', texto)
        self.assertIn("xformOp:translate = (0, 2, 0)", texto)

    def test_lo_que_no_se_entiende_se_dice(self):
        for malo in (b"", b"glTF", glb_de_dos_colores()[:-20]):
            with self.assertRaises(ValueError):
                usdz_de_glb.convertir(malo)


class ConSculta(unittest.TestCase):
    """Con el programa de verdad, si está instalado."""

    def test_responde_como_brida_espera(self):
        binario = os.environ.get("BRIDA_SCULTA_PRUEBA") or motores.binario("sculta")
        if not binario or not os.path.isfile(binario):
            self.skipTest("Sculta no está instalado")
        carpeta = tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))
        self.addCleanup(shutil.rmtree, carpeta, True)
        self.assertIn("STEP", ts.comprobar(binario, carpeta))
        with zipfile.ZipFile(Path(carpeta, "prueba-exportada.3mf")) as z:
            self.assertIn(b'unit="inch"', b"".join(z.read(n) for n in z.namelist() if n.endswith(".model")))
        stl = Path(carpeta, "prueba-exportada.stl").read_bytes()
        alturas = [struct.unpack_from("<f", stl, 84 + 50 * i + 20)[0] for i in range(struct.unpack_from("<I", stl, 80)[0])]
        self.assertAlmostEqual(max(alturas), 4.2 * 25.4, delta=1)   # en milímetros: se ve en el programa de impresión
        c = ts.Taller(binario, carpeta).compilar("_b = box(1, 0.1, 0.1, at=(1, 0, 0))\naspas = [inst(_b, at=(0, 0, 3), rot=(0, g, 0)) for g in (0, 90, 180, 270)]\n"
                                                 "giro = box(1, 1, 1,\n at=(0, 0, 0)) | rot((0, 90, 0))\n"
                                                 "suma = box(1, 1, 1) + box(2, 1, 1)\notra = cyl(1, 1) + cyl(1, 1, at=(1, 0, 0))\n"
                                                 "dados = union([box(0.2, 0.2, 0.2, at=(x, 0, 0.6)) for x in (0, 5, 9)])", "copias")
        self.assertEqual([f.trozos for f in c.flotan if f.piezas == ["dados"]], [(2, 3)])
        self.assertEqual((c.apartadas, [round(x, 2) for x in c.piezas["aspas"]["bbox_min"] + c.piezas["aspas"]["bbox_max"]]),
                         ([], [-1.5, -0.05, 1.5, 1.5, 0.05, 4.5]))


if __name__ == "__main__":
    unittest.main()
