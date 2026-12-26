"""Claves con acciones y ámbito cerrados, migración v2, caducidad y revocación.

Todo en el sandbox de pruebas (GESTOR_PRUEBA): claves P-256 sintéticas y registros temporales. No se lee ni se escribe
el registro real ni el llavero.
"""

from __future__ import annotations

import datetime
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import firmas_nucleo, firmas_ranuras, idioma_frases, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.test_firmas import Clave  # noqa: E402


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_firmas_alcance", "-v"],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-alcance-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAlcance(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.f = firmas
        # estas pruebas ejecutan firmas con PRUEBA y sin ranura (config real). La raíz de ranuras
        # se resuelve al usarla y fallaría cerrado con `GESTOR_PRUEBA_RAIZ` activo; se conserva el uso sustituyendo
        # `RAIZ_RANURAS` por una raíz bajo el sandbox que no cuelga de ningún dato (nada en /Volumes).
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras-sin-datos",
                                                   "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)
        for nombre in (firmas.ESTADO, firmas.NONCES, firmas.ESTADO_OPERADOR, "operaciones.jsonl"):
            try:
                os.unlink(rutas.estado(nombre))
            except FileNotFoundError:
                pass
        self.dir = tempfile.mkdtemp(prefix="alcance-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(__import__("shutil").rmtree, self.dir, True)
        self.principal, self.secundaria, self.operador = Clave(self.dir), Clave(self.dir), Clave(self.dir)
        self.assertIsNone(firmas.registrar({"version_contrato": 1, "clave_publica": self.principal.publica})["error"])
        self.assertIsNone(
            firmas.registrar_operador({"version_contrato": 1, "clave_publica": self.operador.publica})["error"]
        )

    def huella(self, clave) -> str:
        return self.f._huella_clave(self.f._der_clave(clave.publica))

    def entrada(self, clave, etiqueta="Brida Pruebas", *, ambito=None, acciones=None, caduca=None, estado="activa"):
        if ambito is None and etiqueta == "Brida instalada":   # El backend ya no deduce permisos de la etiqueta
            ambito, acciones = {"tipo": "real"}, list(self.f.ACCIONES)
        return self.f._entrada_clave(
            etiqueta,
            clave.publica,
            self.huella(clave),
            "2026-12-08 00:00:00",
            estado,
            None if estado == "activa" else "2026-12-08 00:00:01",
            ambito=ambito,
            acciones=acciones,
            caduca_el=caduca,
        )

    def avalar_operador(self):
        """Aval de la principal para el operador: la firma de Brida sobre `operador.registrar` y su huella."""
        firma = self.firma(self.principal, "operador.registrar", self.huella(self.operador))
        r = self.f.registrar_operador({"version_contrato": 1, "clave_publica": self.operador.publica,
                                       "confirmacion": {"firma": firma}})
        self.assertIsNone(r["error"], r)
        self.assertTrue(r["operador"]["avalada"])

    def sello(self, registro, operador=None):
        """Sello del operador sobre el registro completo (lo que produce `gestor-operador firmar-registro`)."""
        operador = operador or self.operador
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        partes = (self.f.huella_registro(registro), str(registro.get("generacion", 0)))
        valor = operador.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=self.f.PREFIJO_SELLO_REGISTRO))
        return {"firmante": "operador", "huella_operador": self.huella(operador), "algoritmo": self.f.ALGORITMO,
                "fecha": fecha, "nonce": nonce, "valor": valor}

    def guardar(self, claves, principal=None):
        """Publica el registro; si concede permisos a una secundaria, con el aval y el sello del operador."""
        registro = self.f._crear_registro(claves, principal or self.huella(self.principal), alguna_vez=True)
        sello = None
        if self.f._necesita_sello(registro):
            if not self.f.estado_operador()["avalada"]:
                self.avalar_operador()
            sello = self.sello(registro)
        self.f._guardar_registro(registro, sello)

    def firma_partes(self, clave, partes, prefijo="brida-confirmacion:v1"):
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=prefijo))
        return {"algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce, "valor": valor}

    def firma(self, clave, accion, huella):
        return self.firma_partes(clave, (accion, huella))

    def firma_operador(self, accion, etiqueta, huella):
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        valor = self.operador.firmar(
            self.f.mensaje((accion, etiqueta, huella), fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR)
        )
        return {
            "confirmado": True,
            "huella": huella,
            "firma": {
                "firmante": "operador",
                "algoritmo": self.f.ALGORITMO,
                "fecha": fecha,
                "nonce": nonce,
                "valor": valor,
            },
        }

    def verificar(self, clave, accion, huella="sha256:" + "a" * 32):
        return self.f.verificar(
            {"confirmado": True, "firma": self.firma(clave, accion, huella)}, accion=accion, huella=huella
        )

    def test_migracion_v2_conserva_y_bloquea_secundaria(self):
        h_pp, h_pr = self.huella(self.principal), self.huella(self.secundaria)
        base = {
            "etiqueta": "Brida instalada",
            "clave_publica": self.principal.publica,
            "huella_clave": h_pp,
            "estado": "activa",
            "registrada_el": "2026-12-03 00:00:00",
            "revocada_el": None,
        }
        secundaria = {
            "etiqueta": "Brida Pruebas",
            "clave_publica": self.secundaria.publica,
            "huella_clave": h_pr,
            "estado": "activa",
            "registrada_el": "2026-12-03 00:00:01",
            "revocada_el": None,
        }
        self.f._guardar_json_firmas(
            rutas.estado_firmas(self.f.ESTADO),
            {
                "version_registro": 2,
                "huella_principal": h_pp,
                "clave_publica": base["clave_publica"],
                "huella_clave": h_pp,
                "registrada_el": base["registrada_el"],
                "registrada_alguna_vez": True,
                "claves": [base, secundaria],
            },
            0o600,
        )
        registro = self.f._registro()
        principal = next(x for x in registro["claves"] if x["huella_clave"] == h_pp)
        bloqueada = next(x for x in registro["claves"] if x["huella_clave"] == h_pr)
        self.assertEqual(principal["ambito"], {"tipo": "real"})
        self.assertEqual(set(principal["acciones"]), set(self.f.ACCIONES))
        self.assertEqual(bloqueada["ambito"], {"tipo": "sin_asignar"})
        self.assertEqual(bloqueada["acciones"], [])
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        rechazo = self.verificar(self.secundaria, "benchmark.ejecutar")
        self.assertIn("ámbito", rechazo["mensaje"])
        self.guardar(registro["claves"])
        guardado = json.loads(rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO)))
        self.assertEqual(guardado["version_registro"], 3)
        self.assertEqual(len(guardado["claves"]), 2)

    def test_acciones_y_ambito_por_clave(self):
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"]),
            ]
        )
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        fuera = self.verificar(self.secundaria, "plan.ejecutar")
        self.assertIn("fuera del alcance", fuera["mensaje"])
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "ranura", "numero": 2}, acciones=["benchmark.ejecutar"]),
            ]
        )
        self.assertIn("ámbito", self.verificar(self.secundaria, "benchmark.ejecutar")["mensaje"])

    def test_caducidad(self):
        futuro = (firmas_nucleo._ahora() + datetime.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        pasado = (firmas_nucleo._ahora() - datetime.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"], caduca=futuro),
            ]
        )
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"], caduca=pasado),
            ]
        )
        self.assertIn("caducada", self.verificar(self.secundaria, "benchmark.ejecutar")["mensaje"])

    def test_el_nonce_se_consume_aunque_falle_el_permiso(self):
        firma = self.firma(self.secundaria, "plan.ejecutar", "sha256:" + "b" * 32)
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"]),
            ]
        )
        rechazo = self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella="sha256:" + "b" * 32)
        self.assertIn("fuera del alcance", rechazo["mensaje"])
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(
                    self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar", "plan.ejecutar"]
                ),
            ]
        )
        repetida = self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella="sha256:" + "b" * 32)
        self.assertIn("ya se usó", repetida["mensaje"])

    def test_registro_malformado_falla_cerrado(self):
        bueno = self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])
        casos = [
            {k: v for k, v in bueno.items() if k != "ambito"},
            {**bueno, "ambito": None},
            {**bueno, "acciones": []},
            {**bueno, "acciones": ["accion.inventada"]},
            {**bueno, "acciones": ["benchmark.ejecutar", "benchmark.ejecutar"]},
            {**bueno, "caduca_el": "2027-13-01T00:00:00Z"},
        ]
        for malo in casos:
            self.f._guardar_json_firmas(
                rutas.estado_firmas(self.f.ESTADO),
                {
                    "version_registro": 3,
                    "huella_principal": self.huella(self.principal),
                    "clave_publica": self.principal.publica,
                    "huella_clave": self.huella(self.principal),
                    "registrada_el": "2026-12-03 00:00:00",
                    "registrada_alguna_vez": True,
                    "claves": [self.entrada(self.principal, "Brida instalada"), malo],
                },
                0o600,
            )
            error = self.verificar(self.secundaria, "benchmark.ejecutar")
            self.assertEqual(error["codigo"], "firma")
            self.assertIn("registro", error["mensaje"])

    def test_asignar_alcance_con_firma_del_operador(self):
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "sin_asignar"}, acciones=[]),
            ]
        )
        politica = {
            "huella_clave": self.huella(self.secundaria),
            "ambito": {"tipo": "real"},
            "acciones": ["benchmark.ejecutar"],
            "caduca_el": None,
        }
        huella_politica = (
            "sha256:"
            + __import__("hashlib")
            .sha256(json.dumps(politica, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
            .hexdigest()[:32]
        )
        datos = {
            "version_contrato": 1,
            "huella_clave": self.huella(self.secundaria),
            "ambito": {"tipo": "real"},
            "acciones": ["benchmark.ejecutar"],
            "caduca_el": None,
            "confirmacion": self.firma_operador("firma.brida.alcance", "Brida Pruebas", huella_politica),
        }
        sin_sello = self.f.asignar_alcance_clave(datos)
        self.assertEqual(sin_sello["error"]["codigo"], "sello", sin_sello)
        requerido = sin_sello["sello_requerido"]
        self.avalar_operador()
        actual = self.f._registro()
        claves = [dict(x) for x in actual["claves"]]
        i = next(i for i, x in enumerate(claves) if x["huella_clave"] == self.huella(self.secundaria))
        claves[i].update(ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"], caduca_el=None)
        nuevo = self.f._crear_registro(claves, actual["huella_principal"], alguna_vez=True,
                                       generacion=actual["generacion"] + 1)
        self.assertEqual(self.f.huella_registro(nuevo), requerido["huella_registro"])
        datos["sello"] = self.sello(nuevo)
        r = self.f.asignar_alcance_clave(datos)
        self.assertIsNone(r["error"], r)
        clave = next(x for x in self.f._registro()["claves"] if x["huella_clave"] == self.huella(self.secundaria))
        self.assertEqual(clave["huella_clave"], self.huella(self.secundaria))
        self.assertEqual(clave["ambito"], {"tipo": "real"})
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        mala = dict(datos, acciones=["plan.ejecutar"])
        mala["confirmacion"] = self.firma_operador("firma.brida.alcance", "Brida Pruebas", huella_politica)
        self.assertIn(self.f.asignar_alcance_clave(mala)["error"]["codigo"], {"firma", "sello"})

    def test_revocar_deja_de_valer_y_principal_sigue(self):
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"]),
            ]
        )
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        confirmacion = self.firma_operador("firma.brida.revocar", "Brida Pruebas", self.huella(self.secundaria))
        r = self.f.revocar_clave_local(
            {"version_contrato": 1, "huella_clave": self.huella(self.secundaria), "confirmacion": confirmacion}
        )
        self.assertIsNone(r["error"], r)
        rechazo = self.verificar(self.secundaria, "benchmark.ejecutar")
        self.assertEqual(rechazo["codigo"], "firma")
        self.assertIsNone(self.verificar(self.principal, "benchmark.ejecutar"))
        clave = next(x for x in self.f._registro()["claves"] if x["huella_clave"] == self.huella(self.secundaria))
        self.assertEqual(clave["estado"], "revocada")

    def test_migracion_v1_y_rotacion_conservan_alcance(self):
        h = self.huella(self.principal)
        self.f._guardar_json_firmas(rutas.estado_firmas(self.f.ESTADO), {
            "clave_publica": self.principal.publica, "huella_clave": h,
            "registrada_el": "2026-12-03 00:00:00",
        }, 0o600)
        registro = self.f._registro()
        principal = registro["claves"][0]
        self.assertEqual(principal["ambito"], {"tipo": "real"})
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        nueva = Clave(self.dir)
        rotacion = self.firma_partes(self.principal, (nueva.publica,), "brida-rotacion:v1")
        self.assertIsNone(self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica,
                                            "rotacion": rotacion})["error"])
        rotada = next(x for x in self.f._registro()["claves"] if x["huella_clave"] == self.huella(nueva))
        self.assertEqual(rotada["ambito"], principal["ambito"])
        self.assertEqual(rotada["acciones"], principal["acciones"])

    def test_app_api_publica_la_ruta_de_alcance(self):
        import io
        from gestor_modelos import app_api
        entrada = {"version_contrato": 1, "huella_clave": "sha256:" + "0" * 32,
                   "ambito": {"tipo": "real"}, "acciones": ["benchmark.ejecutar"], "caduca_el": None,
                   "confirmacion": {"confirmado": True, "huella": "sha256:" + "0" * 32,
                                     "firma": {"firmante": "operador"}}}
        salida = app_api.despachar(["firma", "brida", "alcance", "asignar", "--json-stdin"],
                                   stdin=io.StringIO(json.dumps(entrada)))
        self.assertIn(salida["error"]["codigo"], {"estado", "firma"})

    # ── Reproducciones de ataques ─────────────────────────
    def escribir_crudo(self, nombre: str, contenido: bytes) -> None:
        """Escritura directa del archivo, como haría otro proceso del mismo usuario (sin pasar por el backend)."""
        rutas.escribir_sensible(rutas.estado_firmas(nombre), contenido, 0o600)

    def registro_v3_crudo(self, claves, principal=None) -> dict:
        h = principal or self.huella(self.principal)
        p = next(x for x in claves if x["huella_clave"] == h)
        return {"version_registro": 3, "huella_principal": h, "clave_publica": p["clave_publica"],
                "huella_clave": h, "registrada_el": p["registrada_el"], "registrada_alguna_vez": True,
                "claves": claves}

    def test_alta_escrita_a_mano_sin_sello_no_firma(self):
        """Una secundaria con ámbito real añadida directamente al JSON no se acepta."""
        claves = [self.entrada(self.principal, "Brida instalada", ambito={"tipo": "real"}, acciones=list(self.f.ACCIONES)),
                  self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["plan.ejecutar"])]
        self.escribir_crudo(self.f.ESTADO, json.dumps(self.registro_v3_crudo(claves)).encode())
        rechazo = self.verificar(self.secundaria, "plan.ejecutar")
        self.assertIsNotNone(rechazo, "la clave añadida a mano firmó sin sello del operador")
        self.assertEqual(rechazo["codigo"], "firma")

    def test_json_principal_corrupto_no_es_primera_alta(self):
        """Bytes corruptos bloquean; nunca una confirmación sin firma ni el alta de una clave nueva."""
        self.escribir_crudo(self.f.ESTADO, b'{"version_registro": 3, "claves": [')
        sin_firma = self.f.verificar({"confirmado": True}, accion="plan.ejecutar", huella="sha256:" + "a" * 32)
        self.assertIsNotNone(sin_firma, "un registro corrupto aceptó una confirmación sin firma")
        atacante = Clave(self.dir)
        alta = self.f.registrar({"version_contrato": 1, "clave_publica": atacante.publica})
        self.assertIsNotNone(alta["error"], "un registro corrupto permitió registrar otra clave principal")
        self.assertEqual(alta["error"]["codigo"], "registro")
        self.assertEqual(self.f.estado()["error"]["codigo"], "registro")
        self.assertEqual(rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO)), b'{"version_registro": 3, "claves": [')

    def test_operador_corrupto_no_habilita_otro_sin_brida(self):
        """Un registro de operador corrupto no equivale a «nunca hubo operador»."""
        self.escribir_crudo(self.f.ESTADO_OPERADOR, b'{"clave_publica": "trunc')
        atacante = Clave(self.dir)
        r = self.f.registrar_operador({"version_contrato": 1, "clave_publica": atacante.publica})
        self.assertIsNotNone(r["error"], "el registro de operador corrupto permitió un alta sin la firma de Brida")
        self.assertEqual(r["error"]["codigo"], "firma")
        self.assertIsNotNone(self.f.estado_operador().get("error"))
        self.assertFalse(self.f.estado_operador()["registrada"])

    def test_migracion_v2_concede_por_huella_no_por_etiqueta(self):
        """Dos entradas «Brida instalada»; solo la huella principal recibe permisos."""
        h_pp, h_dup = self.huella(self.principal), self.huella(self.secundaria)
        def v2(clave, h, fecha):
            return {"etiqueta": "Brida instalada", "clave_publica": clave.publica, "huella_clave": h,
                    "estado": "activa", "registrada_el": fecha, "revocada_el": None}
        self.escribir_crudo(self.f.ESTADO, json.dumps({
            "version_registro": 2, "huella_principal": h_pp, "clave_publica": self.principal.publica,
            "huella_clave": h_pp, "registrada_el": "2026-12-03 00:00:00", "registrada_alguna_vez": True,
            "claves": [v2(self.principal, h_pp, "2026-12-03 00:00:00"), v2(self.secundaria, h_dup, "2026-12-03 00:00:01")],
        }).encode())
        rechazo = self.verificar(self.secundaria, "plan.ejecutar")
        self.assertIsNotNone(rechazo, "la segunda «Brida instalada» migró con todas las acciones")
        duplicada = next(x for x in self.f._registro()["claves"] if x["huella_clave"] == h_dup)
        self.assertEqual((duplicada["ambito"], duplicada["acciones"]), ({"tipo": "sin_asignar"}, []))
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))

    def test_ledger_de_nonces_corrupto_no_permite_replay(self):
        """Truncar firma-nonces.json no reabre firmas consumidas; nada se acepta hasta repararlo."""
        huella = "sha256:" + "c" * 32
        firma = self.firma(self.principal, "plan.ejecutar", huella)
        self.assertIsNone(self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella=huella))
        self.escribir_crudo(self.f.NONCES, b'{"abc')
        repetida = self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella=huella)
        self.assertIsNotNone(repetida, "la firma consumida se aceptó otra vez tras corromper el ledger")
        nueva = self.verificar(self.principal, "plan.ejecutar")
        self.assertIsNotNone(nueva, "con el ledger dañado no puede aceptarse ninguna firma")
        self.assertIn("nonces", nueva["mensaje"])

    def test_ledger_de_nonces_borrado_no_permite_replay(self):
        huella = "sha256:" + "d" * 32
        firma = self.firma(self.principal, "plan.ejecutar", huella)
        self.assertIsNone(self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella=huella))
        os.unlink(rutas.estado_firmas(self.f.NONCES))
        self.assertIsNotNone(self.f.verificar({"firma": firma}, accion="plan.ejecutar", huella=huella))

    def test_no_se_revoca_la_principal_aunque_cambie_su_etiqueta(self):
        """La principal etiquetada «Brida Pruebas» no se puede revocar por la ruta local."""
        h = self.huella(self.principal)
        claves = [self.entrada(self.principal, "Brida Pruebas", ambito={"tipo": "real"}, acciones=list(self.f.ACCIONES))]
        self.escribir_crudo(self.f.ESTADO, json.dumps(self.registro_v3_crudo(claves)).encode())
        r = self.f.revocar_clave_local({"version_contrato": 1, "huella_clave": h,
                                        "confirmacion": self.firma_operador("firma.brida.revocar", "Brida Pruebas", h)})
        self.assertIsNotNone(r["error"], "se revocó la huella principal")
        registro = self.f._registro()
        self.assertEqual(registro["huella_principal"], h)
        self.assertEqual(registro["claves"][0]["estado"], "activa")

    def test_retroceso_de_reloj_no_reactiva_una_clave_caducada(self):
        """Tras ver una hora posterior a la caducidad, retroceder el reloj no la reactiva."""
        from unittest import mock
        real = firmas_nucleo._ahora()
        caduca = (real + datetime.timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        claves = [self.entrada(self.principal, "Brida instalada", ambito={"tipo": "real"},
                               acciones=list(self.f.ACCIONES), caduca=caduca)]
        self.escribir_crudo(self.f.ESTADO, json.dumps(self.registro_v3_crudo(claves)).encode())
        with mock.patch.object(firmas_nucleo, "_ahora", lambda: real + datetime.timedelta(hours=2)):
            self.assertIn("caducada", self.verificar(self.principal, "benchmark.ejecutar")["mensaje"])
        with mock.patch.object(firmas_nucleo, "_ahora", lambda: real - datetime.timedelta(hours=1)):
            rechazo = self.verificar(self.principal, "benchmark.ejecutar")
        self.assertIsNotNone(rechazo, "el retroceso del reloj reactivó la clave caducada")
        self.assertIn("caducada", rechazo["mensaje"])

    def test_version_del_registro_es_un_entero_estricto(self):
        """3.0 o true no valen como versión."""
        claves = [self.entrada(self.principal, "Brida instalada", ambito={"tipo": "real"}, acciones=list(self.f.ACCIONES))]
        for version in (3.0, True):
            self.escribir_crudo(self.f.ESTADO, json.dumps({**self.registro_v3_crudo(claves),
                                                           "version_registro": version}).encode())
            self.assertIsNotNone(self.verificar(self.principal, "plan.ejecutar"), version)

    def test_version_de_ranura_true_no_vale_como_1(self):
        carpeta = os.path.join(self.dir, "7", "almacen")
        os.makedirs(carpeta)
        with open(os.path.join(carpeta, self.f.REGISTRO_RANURA), "w", encoding="utf-8") as archivo:
            json.dump({"version_registro": True, "claves": [{"clave_publica": self.secundaria.publica,
                                                            "huella_clave": self.huella(self.secundaria),
                                                            "estado": "activa"}]}, archivo)
        os.chmod(os.path.join(carpeta, self.f.REGISTRO_RANURA), 0o600)
        pin = type("PinFalso", (), {})()
        pin.almacen, pin.fd = carpeta, os.open(carpeta, os.O_RDONLY | os.O_DIRECTORY)
        self.addCleanup(os.close, pin.fd)
        with self.assertRaises(ValueError):
            self.f._cargar_registro_ranura(pin)

    # ── El sello, las recuperaciones firmadas y la compatibilidad con el estado real ───────────────────
    def test_el_sello_cubre_todo_el_registro(self):
        self.guardar([self.entrada(self.principal, "Brida instalada"),
                      self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])])
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        sellado = json.loads(rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO)))
        sellado["claves"][1]["acciones"].append("plan.ejecutar")   # un byte de permisos más, con el sello anterior
        self.escribir_crudo(self.f.ESTADO, json.dumps(sellado).encode())
        for clave, accion in ((self.secundaria, "plan.ejecutar"), (self.principal, "plan.ejecutar")):
            rechazo = self.verificar(clave, accion)
            self.assertIsNotNone(rechazo)
            self.assertIn("registro", rechazo["mensaje"])

    def test_operador_reescrito_y_resellado_no_vale(self):
        """El atacante pone SU clave de operador (copiando el aval legítimo) y vuelve a sellar: rechazo."""
        self.guardar([self.entrada(self.principal, "Brida instalada"),
                      self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])])
        legitimo = json.loads(rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO_OPERADOR)))
        atacante = Clave(self.dir)
        self.escribir_crudo(self.f.ESTADO_OPERADOR, json.dumps({
            **legitimo, "clave_publica": atacante.publica, "huella_clave": self.huella(atacante)}).encode())
        claves = [self.entrada(self.principal, "Brida instalada"),
                  self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["plan.ejecutar"])]
        registro = self.f._crear_registro(claves, self.huella(self.principal), alguna_vez=True, generacion=7)
        self.escribir_crudo(self.f.ESTADO, json.dumps({**registro, "sello": self.sello(registro, atacante)}).encode())
        self.assertIsNotNone(self.verificar(self.secundaria, "plan.ejecutar"))
        sin_aval = {k: v for k, v in legitimo.items() if k != "aval_principal"}
        self.escribir_crudo(self.f.ESTADO_OPERADOR, json.dumps({
            **sin_aval, "clave_publica": atacante.publica, "huella_clave": self.huella(atacante)}).encode())
        self.assertIsNotNone(self.verificar(self.secundaria, "plan.ejecutar"))

    def test_operador_sin_aval_no_puede_sellar(self):
        claves = [self.entrada(self.principal, "Brida instalada"),
                  self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])]
        registro = self.f._crear_registro(claves, self.huella(self.principal), alguna_vez=True)
        with self.assertRaises(ValueError):
            self.f._guardar_registro(registro, self.sello(registro))
        self.escribir_crudo(self.f.ESTADO, json.dumps({**registro, "sello": self.sello(registro)}).encode())
        self.assertIsNotNone(self.verificar(self.secundaria, "benchmark.ejecutar"))

    def test_recuperar_registro_danado_con_firma_del_operador(self):
        danado = b'{"version_registro": 3, "claves": ['
        self.escribir_crudo(self.f.ESTADO, danado)
        huella_danado = "sha256:" + __import__("hashlib").sha256(danado).hexdigest()
        nueva = Clave(self.dir)
        def conf(partes):
            fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
            nonce = secrets.token_urlsafe(18)
            valor = self.operador.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR))
            return {"confirmado": True, "huella": huella_danado,
                    "firma": {"firmante": "operador", "algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce,
                              "valor": valor}}
        ajena = conf(("firma.registro.recuperar", huella_danado, self.huella(self.secundaria)))
        r = self.f.recuperar_registro({"version_contrato": 1, "clave_publica": nueva.publica, "confirmacion": ajena})
        self.assertEqual(r["error"]["codigo"], "firma", "la firma era para otra principal")
        sin_operador = dict(ajena, firma={**ajena["firma"], "firmante": "brida"})
        self.assertEqual(self.f.recuperar_registro({"version_contrato": 1, "clave_publica": nueva.publica,
                                                    "confirmacion": sin_operador})["error"]["codigo"], "firma")
        buena = conf(("firma.registro.recuperar", huella_danado, self.huella(nueva)))
        r = self.f.recuperar_registro({"version_contrato": 1, "clave_publica": nueva.publica, "confirmacion": buena})
        self.assertIsNone(r["error"], r)
        self.assertTrue(r["recuperacion"]["cuarentena"].startswith(self.f.ESTADO + ".danado-"))
        apartado = os.path.join(os.path.dirname(rutas.estado_firmas(self.f.ESTADO)), r["recuperacion"]["cuarentena"])
        self.assertEqual(rutas.leer_sensible(apartado), danado)
        self.assertEqual(self.f._registro()["huella_principal"], self.huella(nueva))
        self.assertIsNone(self.verificar(nueva, "plan.ejecutar"))
        self.assertIsNotNone(self.verificar(self.principal, "plan.ejecutar"))
        repetida = self.f.recuperar_registro({"version_contrato": 1, "clave_publica": nueva.publica,
                                              "confirmacion": buena})
        self.assertEqual(repetida["error"]["codigo"], "estado")

    def test_reparar_nonces_con_firma_del_operador(self):
        huella = "sha256:" + "e" * 32
        consumida = self.firma(self.principal, "plan.ejecutar", huella)
        self.assertIsNone(self.f.verificar({"firma": consumida}, accion="plan.ejecutar", huella=huella))
        danado = b"[1, 2"
        self.escribir_crudo(self.f.NONCES, danado)
        huella_danado = "sha256:" + __import__("hashlib").sha256(danado).hexdigest()
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        valor = self.operador.firmar(self.f.mensaje(("firma.nonces.reparar", huella_danado), fecha, nonce,
                                                    prefijo=self.f.PREFIJO_OPERADOR))
        r = self.f.reparar_nonces({"version_contrato": 1, "confirmacion": {
            "confirmado": True, "huella": huella_danado,
            "firma": {"firmante": "operador", "algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce,
                      "valor": valor}}})
        self.assertIsNone(r["error"], r)
        self.assertIsNotNone(self.f.verificar({"firma": consumida}, accion="plan.ejecutar", huella=huella),
                             "tras la reparación se aceptó una firma anterior a la barrera")
        import time as _time
        _time.sleep(1.1)   # la barrera es del segundo de la reparación: la firma nueva es posterior
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))

    def test_operador_danado_se_recupera_con_la_firma_de_brida(self):
        self.escribir_crudo(self.f.ESTADO_OPERADOR, b'{"clave_publica": "trunc')
        firma = self.firma(self.principal, "operador.registrar", self.huella(self.operador))
        r = self.f.registrar_operador({"version_contrato": 1, "clave_publica": self.operador.publica,
                                       "confirmacion": {"firma": firma}})
        self.assertIsNone(r["error"], r)
        self.assertTrue(r["operador"]["registrada"] and r["operador"]["avalada"])
        carpeta = os.path.dirname(rutas.estado_firmas(self.f.ESTADO_OPERADOR))
        self.assertTrue([n for n in os.listdir(carpeta) if n.startswith(self.f.ESTADO_OPERADOR + ".danado-")])

    def test_operador_danado_con_registro_sellado_se_recupera(self):
        """Con el registro SELLADO y el operador dañado todo se rechaza, pero la firma de Brida lo recupera."""
        self.guardar([self.entrada(self.principal, "Brida instalada"),
                      self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])])
        self.assertIn("sello", json.loads(rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO))))
        self.escribir_crudo(self.f.ESTADO_OPERADOR, b'{"clave_publica": "trunc')
        self.assertIsNotNone(self.verificar(self.principal, "plan.ejecutar"))
        self.assertIsNotNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        pista = self.f.estado()["error"]["mensaje"]
        self.assertIn("operador", pista)
        self.assertLess(pista.index("firma operador registrar"), pista.index("firma brida recuperar"))
        firma = self.firma(self.principal, "operador.registrar", self.huella(self.operador))
        r = self.f.registrar_operador({"version_contrato": 1, "clave_publica": self.operador.publica,
                                       "confirmacion": {"firma": firma}})
        self.assertIsNone(r["error"], r)
        self.assertIsNone(self.f.estado()["error"])
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        self.assertIsNone(self.verificar(self.secundaria, "benchmark.ejecutar"))

    def test_operador_danado_y_clave_ajena_no_reactiva_el_sello(self):
        """Recuperar el operador con OTRA clave deja el sello sin verificar: firmas rechazadas y vía de recuperación."""
        self.guardar([self.entrada(self.principal, "Brida instalada"),
                      self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])])
        self.escribir_crudo(self.f.ESTADO_OPERADOR, b'{"clave_publica": "trunc')
        otra = Clave(self.dir)
        firma = self.firma(self.principal, "operador.registrar", self.huella(otra))
        self.assertIsNone(self.f.registrar_operador({"version_contrato": 1, "clave_publica": otra.publica,
                                                     "confirmacion": {"firma": firma}})["error"])
        self.assertIsNotNone(self.verificar(self.principal, "plan.ejecutar"))
        self.assertIsNotNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        self.assertIn("firma brida recuperar", self.f.estado()["error"]["mensaje"])
        # La salida firmada existe: el operador nuevo recupera el registro (que ya no verifica) y la principal firma.
        bytes_sellados = rutas.leer_sensible(rutas.estado_firmas(self.f.ESTADO))
        huella_danado = "sha256:" + __import__("hashlib").sha256(bytes_sellados).hexdigest()
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        valor = otra.firmar(self.f.mensaje(("firma.registro.recuperar", huella_danado, self.huella(self.principal)),
                                           fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR))
        r = self.f.recuperar_registro({"version_contrato": 1, "clave_publica": self.principal.publica,
                                       "confirmacion": {"confirmado": True, "huella": huella_danado, "firma": {
                                           "firmante": "operador", "algoritmo": self.f.ALGORITMO, "fecha": fecha,
                                           "nonce": nonce, "valor": valor}}})
        self.assertIsNone(r["error"], r)
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        self.assertIsNotNone(self.verificar(self.secundaria, "benchmark.ejecutar"))

    def test_estado_real_de_la_promocion_sigue_funcionando(self):
        """Registro v2 con «Brida instalada» y «Brida Pruebas» activas, operador sin aval y ledger plano anterior."""
        h_pp, h_pr = self.huella(self.principal), self.huella(self.secundaria)
        def v2(clave, etiqueta, h, fecha):
            return {"etiqueta": etiqueta, "clave_publica": clave.publica, "huella_clave": h, "estado": "activa",
                    "registrada_el": fecha, "revocada_el": None}
        self.escribir_crudo(self.f.ESTADO, json.dumps({
            "version_registro": 2, "huella_principal": h_pp, "clave_publica": self.principal.publica,
            "huella_clave": h_pp, "registrada_el": "2026-12-04 14:09:16", "registrada_alguna_vez": True,
            "claves": [v2(self.principal, "Brida instalada", h_pp, "2026-12-04 14:09:16"),
                       v2(self.secundaria, "Brida Pruebas", h_pr, "2026-12-09 13:56:19")]}).encode())
        self.escribir_crudo(self.f.NONCES, json.dumps({"nonce-anterior-000001": 1764000000.5}).encode())
        self.assertFalse(self.f.estado_operador()["avalada"])
        self.assertIsNone(self.f.estado()["error"])
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))
        self.assertIn("ámbito", self.verificar(self.secundaria, "benchmark.ejecutar")["mensaje"])
        r = self.f.revocar_clave_local({"version_contrato": 1, "huella_clave": h_pr,
                                        "confirmacion": self.firma_operador("firma.brida.revocar", "Brida Pruebas", h_pr)})
        self.assertIsNone(r["error"], r)
        self.assertIsNotNone(self.verificar(self.secundaria, "benchmark.ejecutar"))
        self.assertIsNone(self.verificar(self.principal, "plan.ejecutar"))

    def test_cada_clave_dice_cual_es_en_los_tres_idiomas(self):
        """La app decide con `clase`: la respuesta le llega traducida y una etiqueta es solo un nombre."""
        otra = Clave(self.dir)
        self.guardar([self.entrada(self.principal, "Brida instalada", ambito={"tipo": "real"}, acciones=list(self.f.ACCIONES)),
                      self.entrada(self.secundaria), self.entrada(otra, "Otra app")])
        for codigo in ("es", "en", "zh-Hans"):
            with self.subTest(codigo=codigo):
                claves = idioma_frases.respuesta(self.f.estado(), codigo)["claves"]
                self.assertEqual([(x["etiqueta"], x["clase"]) for x in claves],
                                 [("Brida instalada", "principal"), ("Brida Pruebas", "pruebas"), ("Otra app", "otra")])

    def test_rotacion_retira_los_permisos_de_las_secundarias(self):
        self.guardar([self.entrada(self.principal, "Brida instalada"),
                      self.entrada(self.secundaria, ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])])
        nueva = Clave(self.dir)
        rotacion = self.firma_partes(self.principal, (nueva.publica,), "brida-rotacion:v1")
        self.assertIsNone(self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica,
                                            "rotacion": rotacion})["error"])
        secundaria = next(x for x in self.f._registro()["claves"] if x["huella_clave"] == self.huella(self.secundaria))
        self.assertEqual((secundaria["ambito"], secundaria["acciones"]), ({"tipo": "sin_asignar"}, []))
        self.assertIsNone(self.verificar(nueva, "plan.ejecutar"))

    def test_estado_expone_solo_metadatos(self):
        self.guardar(
            [
                self.entrada(self.principal, "Brida instalada"),
                self.entrada(self.secundaria, ambito={"tipo": "sin_asignar"}, acciones=[]),
            ]
        )
        claves = self.f.estado()["claves"]
        for clave in claves:
            self.assertNotIn("clave_publica", clave)
            for campo in ("ambito", "acciones", "caduca_el"):
                self.assertIn(campo, clave)
        self.assertIsNone(next(x for x in claves if x["huella_clave"] == self.huella(self.secundaria))["ambito"])
