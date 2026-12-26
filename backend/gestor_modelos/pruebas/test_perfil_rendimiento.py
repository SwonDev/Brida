"""Perfiles de rendimiento (Económico, Equilibrado, Máximo).

Todo corre con el estado en un directorio temporal (`perfil_rendimiento.RUTA`) y con medidas inyectadas:
no lee ni escribe el estado real ni `medidas.jsonl`."""
from __future__ import annotations

import json
import os
import tempfile
import unittest

from gestor_modelos import memoria, perfil_rendimiento as pr

GIB_SPEC = {"pesos_gib": 20.0, "kv_kib_por_token": 64.0, "contexto": 32768, "contexto_max": 131072,
            "motor": "llamacpp", "motores": ["llamacpp", "mlx"], "parallel_slots": 1}
CATALOGO = {"alfa": {**GIB_SPEC, "nombre": "Alfa"},
            "beta": {"pesos_gib": 5.0, "kv_kib_por_token": 16.0, "contexto": 8192, "motor": "mlx"},
            "sin-pesos": {"motor": "mlx"}}


def sin_medidas(_ident, _motor):
    return None


def _leer(ruta):
    with open(ruta, encoding="utf-8") as f:
        return json.load(f)


class PerfilTestBase(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="perfil-rend-")
        self.ruta_antes = pr.RUTA
        pr.RUTA = os.path.join(self.dir, "perfil-rendimiento.json")

    def tearDown(self):
        pr.RUTA = self.ruta_antes
        for nombre in os.listdir(self.dir):
            os.remove(os.path.join(self.dir, nombre))
        os.rmdir(self.dir)


class TestInforme(PerfilTestBase):
    def perfil(self, informe, ident):
        return next(p for p in informe["perfiles"] if p["id"] == ident)

    def modelo(self, informe, perfil, ident):
        return next(m for m in self.perfil(informe, perfil)["modelos"] if m["id"] == ident)

    def test_equilibrado_conserva_los_valores_actuales(self):
        inf = pr.informe(ram_gib=32, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "equilibrado", "alfa")
        self.assertEqual((m["contexto"], m["slots"], m["motor"]), (32768, 1, "llamacpp"))
        self.assertEqual(m["memoria_gib"], m["memoria_actual_gib"])
        self.assertEqual(self.perfil(inf, "equilibrado")["reserva_extra_gib"], 0.0)

    def test_economico_deja_mas_a_las_apps_y_una_peticion(self):
        inf = pr.informe(ram_gib=32, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        eco = self.perfil(inf, "economico")
        self.assertGreater(eco["para_apps_gib"], self.perfil(inf, "equilibrado")["para_apps_gib"])
        self.assertLess(eco["presupuesto_gib"], self.perfil(inf, "equilibrado")["presupuesto_gib"])
        m = self.modelo(inf, "economico", "alfa")
        self.assertEqual(m["slots"], 1)
        self.assertLessEqual(m["contexto"], 131072)          # nunca más que el contexto_max del modelo
        self.assertLess(m["memoria_gib"], m["memoria_actual_gib"])

    def test_maximo_da_el_contexto_nativo_y_cuatro_peticiones_si_caben(self):
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual(m["contexto"], 131072)              # contexto_max: cabe en el presupuesto
        self.assertEqual(m["slots"], 4)
        self.assertLessEqual(m["memoria_gib"], self.perfil(inf, "maximo")["presupuesto_gib"])
        self.assertTrue(m["cabe"])

    def test_el_plan_reduce_hasta_caber_y_no_dice_que_cabe_si_no_cabe(self):
        inf = pr.informe(ram_gib=16, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "maximo", "alfa")
        presupuesto = self.perfil(inf, "maximo")["presupuesto_gib"]
        self.assertLess(presupuesto, m["memoria_gib"])
        self.assertEqual(m["cabe"], m["memoria_gib"] <= presupuesto)
        self.assertLessEqual(m["slots"], 4)

    def test_motor_maximo_elige_el_medido_mas_rapido(self):
        medidas = {("alfa", "llamacpp"): 40.0, ("alfa", "mlx"): 95.0}
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={},
                         medida=lambda i, m: medidas.get((i, m)))
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual((m["motor"], m["motor_fuente"]), ("mlx", "medido"))
        self.assertEqual((m["tok_s_actual"], m["tok_s_plan"]), (40.0, 95.0))
        self.assertEqual(m["delta_bench_pct"], 137.5)
        self.assertTrue(m["mejora_bench"])

    def test_delta_bajo_el_umbral_no_es_mejora(self):
        medidas = {("alfa", "llamacpp"): 100.0, ("alfa", "mlx"): 102.0}
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={},
                         medida=lambda i, m: medidas.get((i, m)))
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual(m["delta_bench_pct"], 2.0)
        self.assertFalse(m["mejora_bench"])

    def test_sin_medida_el_motor_no_cambia_y_el_delta_es_cero(self):
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual(m["delta_bench_pct"], 0.0)
        self.assertFalse(m["mejora_bench"])

    def test_sin_medida_conserva_el_motor_y_lo_dice(self):
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual((m["motor"], m["motor_fuente"]), ("llamacpp", "sin medida"))

    def test_lo_fijado_a_mano_no_se_propone_ni_cambia(self):
        overrides = {"alfa": {"contexto": 4096, "motor_elegido": "llamacpp"}}
        catalogo = {**CATALOGO, "alfa": {**CATALOGO["alfa"], "contexto": 4096, "motor_elegido": "llamacpp"}}
        inf = pr.informe(ram_gib=64, catalogo=catalogo, overrides=overrides,
                         medida=lambda i, m: 99.0 if m == "mlx" else None)
        m = self.modelo(inf, "maximo", "alfa")
        self.assertEqual(m["contexto"], 4096)
        self.assertEqual(m["motor"], "llamacpp")
        self.assertEqual(m["slots"], 4)                       # no fijado: sí cambia
        self.assertEqual(m["fijado"], ["contexto", "motor_elegido"])

    def test_sin_pesos_el_modelo_sale_sin_dato_y_no_inventa_memoria(self):
        inf = pr.informe(ram_gib=64, catalogo=CATALOGO, overrides={}, medida=sin_medidas)
        m = self.modelo(inf, "maximo", "sin-pesos")
        self.assertTrue(m["sin_dato"])
        self.assertIsNone(m["memoria_gib"])
        self.assertIsNone(m["cabe"])


class TestContextoMaximo(PerfilTestBase):
    """El contexto es el máximo que cabe en el presupuesto del perfil, sin topes fijos por RAM."""
    CATALOGO_LARGO = {
        "corto": {"nombre": "Corto", "pesos_gib": 1.6, "kv_kib_por_token": 12.0, "contexto": 8192,
                  "contexto_max": 262144, "motor": "llamacpp", "parallel_slots": 1},
        "medio": {"nombre": "Medio", "pesos_gib": 7.4, "kv_kib_por_token": 8.0, "contexto": 8192,
                  "contexto_max": 524288, "motor": "llamacpp", "parallel_slots": 1},
        "largo": {"nombre": "Largo", "pesos_gib": 18.8, "kv_kib_por_token": 192.0, "contexto": 8192,
                  "contexto_max": 1048576, "motor": "llamacpp", "parallel_slots": 1},
        "denso": {"nombre": "Denso", "pesos_gib": 2.0, "kv_kib_por_token": 192.0, "contexto": 8192,
                  "contexto_max": 1048576, "motor": "llamacpp", "parallel_slots": 1},
    }

    def plan(self, ram_gib, perfil, ident):
        inf = pr.informe(ram_gib=ram_gib, catalogo=self.CATALOGO_LARGO, overrides={}, medida=sin_medidas)
        presupuesto = next(p["presupuesto_gib"] for p in inf["perfiles"] if p["id"] == perfil)
        m = next(m for p in inf["perfiles"] if p["id"] == perfil for m in p["modelos"] if m["id"] == ident)
        return m, presupuesto

    @staticmethod
    def memoria_prevista(spec, contexto, slots, kv_tipo):
        factor = pr.KV_FACTOR_KV[kv_tipo]
        return (memoria.estimado(spec)["base_gib"]
                + spec["kv_kib_por_token"] * factor * contexto * slots / (1024 * 1024))

    def assertMaximoQueCabe(self, m, presupuesto, spec):
        """Cabe, no pasa del contexto nativo y un paso de 1024 tokens más ya no cabría."""
        self.assertTrue(m["cabe"])
        self.assertLessEqual(self.memoria_prevista(spec, m["contexto"], m["slots"], m["kv_tipo"]), presupuesto)
        self.assertLessEqual(m["contexto"], spec["contexto_max"])
        if m["contexto"] < spec["contexto_max"]:
            self.assertGreater(self.memoria_prevista(spec, m["contexto"] + 1024,
                                                    m["slots"], m["kv_tipo"]), presupuesto)

    def test_262k_y_524k_obtienen_su_contexto_nativo_en_economico_y_maximo(self):
        for ident in ("corto", "medio"):
            for perfil in ("economico", "maximo"):
                m, _ = self.plan(128, perfil, ident)
                self.assertEqual(m["contexto"], self.CATALOGO_LARGO[ident]["contexto_max"], (perfil, ident))
                self.assertTrue(m["cabe"], (perfil, ident))

    def test_economico_con_1m_de_nativo_toma_el_maximo_exacto_que_cabe(self):
        m, presupuesto = self.plan(128, "economico", "largo")
        spec = self.CATALOGO_LARGO["largo"]
        # Con q4_0 (factor 0,25) el contexto nativo completo cabe en el presupuesto de 128 GiB.
        self.assertEqual(m["contexto"], spec["contexto_max"])
        self.assertEqual(m["contexto"] % 1024, 0)
        self.assertTrue(m["cabe"])
        self.assertMaximoQueCabe(m, presupuesto, spec)

    def test_en_16_gib_maximo_baja_peticiones_y_conserva_el_contexto_nativo(self):
        m, presupuesto = self.plan(16, "maximo", "corto")
        spec = self.CATALOGO_LARGO["corto"]
        self.assertEqual(m["contexto"], 262144)              # el nativo cabe entero (q8_0)
        self.assertLess(m["slots"], 4)                       # con una petición más ya no cabe
        self.assertGreater(self.memoria_prevista(spec, 262144, m["slots"] + 1, m["kv_tipo"]), presupuesto)
        self.assertMaximoQueCabe(m, presupuesto, spec)

    def test_sin_peticiones_extra_el_contexto_baja_solo_hasta_lo_que_cabe(self):
        m, presupuesto = self.plan(16, "maximo", "denso")
        spec = self.CATALOGO_LARGO["denso"]
        self.assertEqual(m["slots"], 1)
        self.assertLess(m["contexto"], spec["contexto_max"])
        self.assertGreaterEqual(m["contexto"], 4096)
        self.assertMaximoQueCabe(m, presupuesto, spec)


class TestEstado(PerfilTestBase):
    def test_sin_archivo_el_perfil_es_equilibrado(self):
        self.assertEqual(pr.activo(), "equilibrado")
        self.assertEqual(memoria.margen_sistema_gib(1, 128), 8.0)

    def test_aplicar_y_revertir_restauran_el_estado_exacto(self):
        pr.aplicar("maximo", ahora=1000)
        self.assertEqual(pr.activo(), "maximo")
        pr.revertir()
        self.assertFalse(os.path.exists(pr.RUTA))            # no había archivo: vuelve a no haberlo
        self.assertEqual(pr.activo(), "equilibrado")

    def test_revertir_a_un_estado_previo_con_archivo(self):
        pr.aplicar("economico", ahora=1000)
        antes = _leer(pr.RUTA)
        pr.aplicar("maximo", ahora=2000)
        pr.revertir()
        self.assertEqual(pr.activo(), "economico")
        self.assertEqual(_leer(pr.RUTA)["cambiado"], antes["cambiado"])

    def test_tras_aplicar_desde_el_estado_por_defecto_se_puede_revertir(self):
        """Regresión: sin archivo previo, el informe debe ofrecer «Revertir» tras aplicar."""
        pr.aplicar("economico")
        self.assertTrue(pr.informe(ram_gib=32, catalogo={}, overrides={}, medida=sin_medidas)["previo_disponible"])
        pr.revertir()
        self.assertFalse(pr.informe(ram_gib=32, catalogo={}, overrides={}, medida=sin_medidas)["previo_disponible"])

    def test_revertir_sin_cambio_falla_con_motivo(self):
        with self.assertRaises(ValueError):
            pr.revertir()

    def test_el_segundo_revertir_no_borra_el_perfil_activo(self):
        """Deshacer un paso: aplicar A, aplicar B, revertir deja A; el siguiente revertir se rechaza."""
        pr.aplicar("economico", ahora=1000)
        pr.aplicar("maximo", ahora=2000)
        pr.revertir()
        self.assertEqual(pr.activo(), "economico")
        informe = pr.informe(ram_gib=32, catalogo={}, overrides={}, medida=sin_medidas)
        self.assertFalse(informe["previo_disponible"])        # ya no hay paso que deshacer
        with self.assertRaises(ValueError):
            pr.revertir()
        self.assertEqual(pr.activo(), "economico")            # el perfil elegido sigue activo
        self.assertTrue(os.path.exists(pr.RUTA))              # y su archivo no se borra
        self.assertEqual(_leer(pr.RUTA)["perfil"], "economico")

    def test_revertir_sin_paso_guardado_no_borra_un_perfil_valido(self):
        with open(pr.RUTA, "w", encoding="utf-8") as f:
            json.dump({"perfil": "maximo", "cambiado": 500}, f)
        with self.assertRaises(ValueError):
            pr.revertir()
        self.assertEqual(pr.activo(), "maximo")
        self.assertEqual(_leer(pr.RUTA), {"perfil": "maximo", "cambiado": 500})

    def test_aplicar_el_mismo_perfil_no_apila_pasos(self):
        pr.aplicar("economico", ahora=1000)
        pr.aplicar("economico", ahora=2000)
        self.assertEqual(_leer(pr.RUTA)["cambiado"], 1000)     # no se reescribe ni se apila
        pr.revertir()
        self.assertEqual(pr.activo(), "equilibrado")
        self.assertFalse(os.path.exists(pr.RUTA))

    def test_perfil_desconocido_se_rechaza(self):
        with self.assertRaises(ValueError):
            pr.aplicar("turbo")
        self.assertFalse(os.path.exists(pr.RUTA))

    def test_archivo_corrupto_cuenta_como_equilibrado(self):
        with open(pr.RUTA, "w", encoding="utf-8") as f:
            f.write("{no es json")
        self.assertEqual(pr.activo(), "equilibrado")


class TestConsumidorMemoria(PerfilTestBase):
    def test_el_margen_de_sistema_suma_la_reserva_del_perfil_activo(self):
        for perfil, margen in (("economico", 16.0), ("equilibrado", 8.0), ("maximo", 4.0)):
            pr.aplicar(perfil)
            self.assertEqual(memoria.margen_sistema_gib(None, 128), margen)
            self.assertEqual(memoria.margen_sistema_gib(None, 20), margen / 2)   # la mitad de Mac, la mitad de margen

    def test_estado_ilegible_no_rompe_la_guardia(self):
        pr.aplicar("economico")
        with open(pr.RUTA, "w", encoding="utf-8") as f:
            f.write("{}")                                    # sin perfil válido: vuelve a Equilibrado
        self.assertEqual(memoria.margen_sistema_gib(None), memoria.RESERVAS_PRESION_GIB[1])


if __name__ == "__main__":
    unittest.main()
