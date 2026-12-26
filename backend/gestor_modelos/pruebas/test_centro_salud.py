"""Pruebas de comportamiento: dominio, pesos, cobertura y estado global del Centro de salud.

Fijan la tabla, los límites 100/80/0, los pesos parciales, el hallazgo crítico con promedio alto, la
determinación sin mutación, los umbrales de espacio en un solo punto y el rechazo de entradas que romperían el
contrato v1 o filtrarían una ruta local. No reproducen la implementación.
"""

# fmt: off
from __future__ import annotations

import copy
import json
import unittest
from fractions import Fraction

from gestor_modelos import centro_salud as cs

CAPTURADO, PROXIMA = "2026-12-07T19:00:00Z", "2026-12-07T19:15:00Z"
CAUSA = {"codigo": "fallo_prueba", "resumen": "Una causa legible."}


def chk(ident, categoria, estado, peso, causa=None, **extra):
    if causa is None and estado in ("aviso", "critico", "desconocido"):
        causa = CAUSA
    return cs.comprobacion(id=ident, categoria=categoria, estado=estado, peso=peso, causa=causa, **extra)


def completa(estado="correcto"):
    return [chk(f"{categoria}:unica", categoria, estado, peso) for categoria, peso in cs.PESOS.items()]


def inst(comprobaciones):
    return cs.instantanea(comprobaciones, capturado=CAPTURADO, proxima_comprobacion=PROXIMA)


class PuntuacionTests(unittest.TestCase):
    def test_tabla_de_pesos_suma_100_y_contrato_exacto(self):
        self.assertEqual(cs.PESOS, {"motores": 30, "almacenamiento": 25, "espacio": 20, "backend": 15, "modelos": 10})
        self.assertEqual((cs.UMBRAL_ESPACIO_AVISO, cs.UMBRAL_ESPACIO_CRITICO), (Fraction(1, 10), Fraction(1, 20)))
        datos = inst(completa())
        self.assertEqual(set(datos), {"version_contrato", "estado", "error", "capturado", "proxima_comprobacion",
                                      "puntuacion", "cobertura", "comprobaciones"})
        self.assertEqual(set(datos["comprobaciones"][0]), {"id", "categoria", "estado", "peso", "causa",
                                                           "evidencias", "reparable"})
        self.assertIsNone(datos["error"])

    def test_limites_100_y_0(self):
        for estado, nota, global_ in (("correcto", 100, "ok"), ("critico", 0, "critico")):
            datos = inst(completa(estado))
            self.assertEqual((datos["puntuacion"], datos["cobertura"], datos["estado"]), (nota, 1.0, global_))

    def test_pesos_parciales_normalizan_sobre_lo_conocido(self):
        resultado = cs.puntuar([chk("raiz:biblioteca", "almacenamiento", "correcto", 25),
                                chk("espacio:interno", "espacio", "aviso", 20)])
        self.assertEqual((resultado["puntuacion"], resultado["cobertura"], resultado["estado"]), (78, 0.45, "aviso"))

    def test_desconocido_baja_cobertura_y_no_toca_la_puntuacion(self):
        datos = inst([chk("motor:uno", "motores", "correcto", 30),
                      chk("raiz:biblioteca", "almacenamiento", "desconocido", 25),
                      chk("espacio:interno", "espacio", "correcto", 20),
                      chk("backend:contrato", "backend", "correcto", 15),
                      chk("modelo:principal", "modelos", "correcto", 10)])
        self.assertEqual((datos["puntuacion"], datos["cobertura"], datos["estado"]), (100, 0.75, "parcial"))

    def test_no_aplica_no_puntua_ni_se_convierte_en_aprobado(self):
        resultado = cs.puntuar([chk("modelo:principal", "modelos", "correcto", 10),
                                chk("espacio:interno", "espacio", "correcto", 20),
                                chk("backend:contrato", "backend", "correcto", 15),
                                chk("raiz:biblioteca", "almacenamiento", "aviso", 25),
                                chk("motor:opcional", "motores", "no_aplica", 30,
                                    causa={"codigo": "motor_no_configurado", "resumen": "No configurado."})])
        self.assertEqual(resultado["puntuacion"], 82)   # 57,5 / 70; contarlo como correcto daría 88
        self.assertEqual((resultado["cobertura"], resultado["recuento"]["no_aplica"]), (0.7, 1))

    def test_cobertura_80_es_el_limite_de_la_comprobacion_parcial(self):
        exacta = [chk(f"{c}:unica", c, "no_aplica" if c == "espacio" else "correcto", p) for c, p in cs.PESOS.items()]
        self.assertEqual((cs.puntuar(exacta)["cobertura"], cs.puntuar(exacta)["estado"]), (0.8, "ok"))
        escasa = [chk(f"{c}:unica", c, "no_aplica" if c == "almacenamiento" else "correcto", p)
                  for c, p in cs.PESOS.items()]
        self.assertEqual((cs.puntuar(escasa)["cobertura"], cs.puntuar(escasa)["estado"]), (0.75, "parcial"))

    def test_critico_no_se_oculta_con_promedio_alto(self):
        comprobaciones = [chk(f"{c}:unica", c, "correcto", p) for c, p in cs.PESOS.items() if c != "modelos"]
        comprobaciones.append(chk("modelo:principal", "modelos", "critico", 10))
        datos = inst(comprobaciones)
        self.assertEqual((datos["puntuacion"], datos["estado"]), (90, "critico"))
        self.assertEqual(datos["comprobaciones"][0]["id"], "modelo:principal")

    def test_sin_peso_conocido_la_puntuacion_es_nula(self):
        resultado = cs.puntuar([chk("motor:opcional", "motores", "no_aplica", 30,
                                    causa={"codigo": "sin_motor", "resumen": "No configurado."}),
                                chk("modelo:principal", "modelos", "desconocido", 10)])
        self.assertIsNone(resultado["puntuacion"])
        self.assertEqual((resultado["cobertura"], resultado["estado"]), (0.0, "parcial"))

    def test_determinista_ante_orden_distinto_y_sin_mutar_la_entrada(self):
        comprobaciones = [chk("modelo:principal", "modelos", "correcto", 10), chk("motor:uno", "motores", "aviso", 30),
                          chk("raiz:biblioteca", "almacenamiento", "desconocido", 25),
                          chk("espacio:interno", "espacio", "correcto", 20), chk("backend:contrato", "backend", "critico", 15)]
        copia = copy.deepcopy(comprobaciones)
        primera, segunda = inst(comprobaciones), inst(list(reversed(comprobaciones)))
        self.assertEqual(json.dumps(primera, sort_keys=True), json.dumps(segunda, sort_keys=True))
        self.assertEqual(comprobaciones, copia)


class ValidacionTests(unittest.TestCase):
    def test_rechaza_comprobaciones_invalidas(self):
        base = {"id": "modelo:principal", "categoria": "modelos", "estado": "correcto", "peso": 1}
        casos = {"estado": {**base, "estado": "roto"}, "categoria": {**base, "categoria": "otra"},
                 "peso": {**base, "peso": 11}, "id": {**base, "id": "Mal Id"}, "causa": {**base, "estado": "critico"},
                 "resumen": {**base, "estado": "aviso", "causa": {"codigo": "fallo", "resumen": "Falla /Users/a."}},
                 "valor": {**base, "evidencias": [{"tipo": "raiz", "valor": "~/modelos"}]},
                 "reparable": {**base, "reparable": True}, "campo": {**base, "extra": 1}}
        for codigo, bruta in casos.items():
            with self.subTest(codigo=codigo), self.assertRaises(cs.ErrorCentroSalud) as ctx:
                cs.validar([bruta])
            self.assertEqual(ctx.exception.codigo, codigo)
        for peso in (0, True, 2.5):
            with self.subTest(peso=peso), self.assertRaises(cs.ErrorCentroSalud):
                cs.validar([{**base, "peso": peso}])

    def test_rechaza_id_duplicado_y_grupo_por_encima_de_su_peso(self):
        with self.assertRaises(cs.ErrorCentroSalud) as ctx:
            cs.validar([chk("modelo:uno", "modelos", "correcto", 1), chk("modelo:uno", "modelos", "correcto", 1)])
        self.assertEqual(ctx.exception.codigo, "id")
        with self.assertRaises(cs.ErrorCentroSalud) as ctx:
            cs.validar([chk("modelo:uno", "modelos", "correcto", 6), chk("modelo:dos", "modelos", "correcto", 6)])
        self.assertEqual(ctx.exception.codigo, "peso")

    def test_rechaza_instantes_malformados_o_invertidos(self):
        checks = [chk("modelo:uno", "modelos", "correcto", 10)]
        for capturado, proxima, codigo in (("2026-12-07 19:00:00", PROXIMA, "capturado"),
                                             (CAPTURADO, CAPTURADO, "proxima_comprobacion")):
            with self.subTest(capturado=capturado), self.assertRaises(cs.ErrorCentroSalud) as ctx:
                cs.instantanea(checks, capturado=capturado, proxima_comprobacion=proxima)
            self.assertEqual(ctx.exception.codigo, codigo)

    def test_validar_acepta_cualquier_iterable(self):
        checks = [chk("modelo:uno", "modelos", "correcto", 10)]
        self.assertEqual(cs.validar(iter(checks)), cs.validar(checks))
        self.assertEqual(cs.validar({"modelo:uno": checks[0]}.values()), cs.validar(checks))

    def test_acepta_sondas_http_y_rechaza_raices_sensibles(self):
        for resumen in ("Endpoint /health no responde", "Endpoint /slots no responde"):
            self.assertEqual(chk("motor:uno", "motores", "aviso", 1, causa={"codigo": "sonda", "resumen": resumen})
                             ["causa"]["resumen"], resumen)
        for resumen in ("Falla en /Users/persona", "Falla en /private/tmp", "Falla en ~/modelos",
                        "x,/Users/x", "a;/Users/x", "[/Users/x]", "Falla en /Users, ahora",
                        "file:///Users/x", "Montado en /Network/x", "ruta /Volumes."):
            with self.subTest(resumen=resumen), self.assertRaises(cs.ErrorCentroSalud):
                chk("motor:uno", "motores", "aviso", 1, causa={"codigo": "fallo", "resumen": resumen})

    def test_umbrales_de_espacio_en_un_solo_punto(self):
        casos = ((100, 1000, 0, "correcto"), (99, 1000, 0, "aviso"), (50, 1000, 0, "aviso"),
                 (49, 1000, 0, "critico"), (200, 1000, 300, "critico"))
        for libre, total, requisito, esperado in casos:
            with self.subTest(libre=libre, total=total, requisito=requisito):
                self.assertEqual(cs.estado_espacio(libre, total, requisito), esperado)
        with self.assertRaises(cs.ErrorCentroSalud):
            cs.estado_espacio(1, 0)


if __name__ == "__main__":
    unittest.main()
# fmt: on
