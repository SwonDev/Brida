"""Cada prueba cubre un ataque o un fallo del contrato."""
# portabilidad: fixture sintético
# Motivo: las claves y tokens son datos ficticios de los casos negativos del contrato de aprovisionamiento.

from __future__ import annotations

import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import aprovision_contrato as ac  # noqa: E402
from gestor_modelos import rutas  # noqa: E402

TOKEN_HF = "hf_" + "Ab3" * 12
# Uno por familia que el detector central (`privacidad`) reconoce; las pruebas del diario no mantienen patrones
# propios.
SECRETOS = {"ghp": "ghp_" + "A1b2" * 9, "hf": TOKEN_HF, "sk": "sk-proj-" + "Xy9" * 10, "akia": "AKIAABCDEFGHIJ234567",
            "bearer": "Bearer " + "Ab3" * 8,
            "jwt": "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJhX2Zha2U"}

# Asignaciones con nombre sensible que solo el detector central corregido reconoce.
VALOR_FALSO = "valor-falso-1234"
ASIGNACIONES = {"credential": f"credential={VALOR_FALSO}", "credencial": f"credencial: {VALOR_FALSO}",
                "contraseña": f'"contraseña": "{VALOR_FALSO}"',
                "secreto": f"secreto={VALOR_FALSO}", "clave_api": f"clave_api={VALOR_FALSO}",
                "clave-secreta": f"clave-secreta={VALOR_FALSO}", "passphrase": f"passphrase={VALOR_FALSO}",
                "pwd": f"pwd={VALOR_FALSO}", "credentialId": f"credentialId={VALOR_FALSO}"}


def campos_manifiesto(t):
    """Un manifiesto por texto persistido, con `t` en ese campo."""
    return {"raiz": {"biblioteca": {"raiz": f"/Volumes/x/{t}"}}, "motor": {"motores": {"permitidos": [t]}},
            "licencia.id": {"licencias": [t]}, "licencia.revision": {"licencias": [{"id": "MIT", "revision": t}]},
            "modalidad": {"modalidades": {"chat": t}}, "pin": {"pines": {"m": t}},
            "clave libre": {"perfil": {f"nota {t}": 1}}, "lista libre": {"salidas": {"x": [t]}}}


def campos_snapshot(t):
    base = {"id": "m", "tipo": "modelo", "estado": "lista"}
    return {campo: {"elementos": [{**base, campo: t}]} for campo in ("id", "version", "revision")} | {
        "datos": {"elementos": [{**base, "datos": {"x": t}}]}}


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="aprovision-contrato-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.ruta = os.path.join(self.dir, "deseado.json")

    def codigo(self, funcion, *args, **kwargs):
        with self.assertRaises(ac.ErrorContrato) as ctx:  # cualquier otra excepción hace fallar la prueba
            funcion(*args, **kwargs)
        return ctx.exception.codigo

    def escribir(self, contenido: str | bytes):
        with open(self.ruta, "wb") as salida:
            salida.write(contenido.encode("utf-8") if isinstance(contenido, str) else contenido)


class TestContrato(Base):
    def test_ida_y_vuelta_licencias_de_uap03_huella_y_rutas(self):
        uap03 = {"id": "Gemma", "revision": None, "sha256": "a" * 64, "bytes": 10, "aceptada_en": None}
        guardado = ac.guardar(self.ruta, {"biblioteca": {"raiz": "/Volumes/DatosPrueba/AI"},
                                          "motores": {"permitidos": ["omlx"], "requeridos": ["omlx"]},
                                          "licencias": ["Apache-2.0", uap03], "politica": {"actualizacion": "auto"},
                                          "perfil": {"chat": "qwen3.5-0.8b", "max_tokens": 512, "tokenizer": "x"}})
        self.assertEqual(ac.cargar(self.ruta), guardado)
        self.assertEqual(guardado["licencias"], [{**uap03, "id": "Apache-2.0", "sha256": None, "bytes": None}, uap03])
        huella = ac.huella_manifiesto(guardado)
        self.assertRegex(huella, r"^[0-9a-f]{64}$")
        self.assertEqual(huella, ac.huella_manifiesto(json.loads(json.dumps(guardado))), "canónica")
        cambiada = {**guardado, "licencias": [{**uap03, "sha256": "b" * 64}]}
        self.assertNotEqual(huella, ac.huella_manifiesto(cambiada))
        for funcion, nombre in ((ac.ruta_manifiesto, "manifiesto.json"), (ac.ruta_snapshot, "snapshot.json"),
                                (ac.ruta_journal, "journal.jsonl")):
            self.assertEqual(funcion(), rutas.estado("aprovision/" + nombre))

    def test_h3_snapshot_acepta_loopback_seguro_y_rechaza_credenciales(self):
        self.assertFalse(ac.contiene_secreto("127.0.0.1:8790"))
        snapshot_host_puerto = ac.guardar(self.ruta, {"elementos": [{
            "id": "m", "tipo": "servicio", "estado": "lista",
            "datos": {"host": "127.0.0.1", "puerto": 8790},
        }]}, "snapshot")
        self.assertEqual(snapshot_host_puerto["elementos"][0]["datos"], {"host": "127.0.0.1", "puerto": 8790})
        self.assertEqual(ac.cargar(self.ruta, "snapshot"), snapshot_host_puerto)

        urls_seguras = ("http://127.0.0.1:8790/v1", "http://localhost:8080/v1", "http://[::1]:8790/v1")
        for url in urls_seguras:
            with self.subTest(url=url):
                entrada = {"elementos": [{
                    "id": "m", "tipo": "servicio", "estado": "lista", "datos": {"url": url},
                }]}
                snapshot = ac.guardar(self.ruta, entrada, "snapshot")
                self.assertEqual(snapshot["elementos"][0]["datos"]["url"], url)
                self.assertEqual(ac.cargar(self.ruta, "snapshot"), snapshot)
                self.assertIn(url, Path(self.ruta).read_text(encoding="utf-8"))

        urls_inseguras = (
            "http://usuario:clave-falsa@127.0.0.1:8790/v1",
            "http://localhost:8080/v1?token=valor-falso",
        )
        os.unlink(self.ruta)
        for url in urls_inseguras:
            with self.subTest(url=url):
                snapshot = {"elementos": [{
                    "id": "m", "tipo": "servicio", "estado": "lista", "datos": {"url": url},
                }]}
                self.assertEqual(self.codigo(ac.guardar, self.ruta, snapshot, "snapshot"), "secreto")
                self.assertFalse(os.path.exists(self.ruta), "una URL con credenciales nunca se persiste")

    def test_banderas_solo_admiten_booleanos_o_recuentos(self):
        guardado = ac.guardar(self.ruta, {"perfil": {"usa_credencial": True, "has_token": 2}})
        self.assertEqual(ac.cargar(self.ruta), guardado)
        self.assertEqual(guardado["perfil"], {"usa_credencial": True, "has_token": 2})
        os.unlink(self.ruta)

        for clave in ("usa_credencial", "has_token"):
            with self.subTest(clave=clave):
                for texto in ("x", "true", "0"):
                    with self.subTest(texto=texto):
                        self.assertEqual(self.codigo(ac.guardar, self.ruta, {"perfil": {clave: texto}}), "secreto")
                        self.assertFalse(os.path.exists(self.ruta), "una cadena con nombre de bandera no se persiste")

    def test_h2_corte_de_recuento_es_de_nueve_cifras(self):
        guardado = ac.guardar(self.ruta, {"perfil": {"has_token": 999_999_999}})
        self.assertEqual(ac.cargar(self.ruta), guardado)
        self.assertEqual(guardado["perfil"], {"has_token": 999_999_999})
        os.unlink(self.ruta)

        self.assertEqual(
            self.codigo(ac.guardar, self.ruta, {"perfil": {"has_token": 1_000_000_000}}),
            "secreto",
        )
        self.assertFalse(os.path.exists(self.ruta), "un recuento de diez cifras no se persiste bajo una bandera")

    def test_null_se_persiste_como_valor_trivial(self):
        guardado = ac.guardar(self.ruta, {"perfil": {"usa_credencial": None}})
        self.assertEqual(guardado["perfil"], {"usa_credencial": None})
        self.assertEqual(ac.cargar(self.ruta), guardado)
        self.assertIsNone(json.loads(Path(self.ruta).read_text(encoding="utf-8"))["perfil"]["usa_credencial"])

    def test_entradas_hostiles_salen_tipadas(self):
        casos = [
            ({"biblioteca": {"minimo_gib": 10**400}}, "valor"),
            ({1: 1, "a": 2}, "tipo"),
            ({"perfil": {1: "x"}}, "tipo"),
            ({"perfil": {"x": {1, 2}}}, "tipo"),
            ({"perfil": {"x": b"bytes"}}, "tipo"),
            ({"perfil": {"x": "\ud800"}}, "valor"),
            ({"perfil": {"\ud800": 1}}, "valor"),
            ({"perfil": {"x": 2**64}}, "valor"),
        ]
        for datos, esperado in casos:
            with self.subTest(datos=repr(datos)[:60]):
                self.assertEqual(self.codigo(ac.validar_manifiesto, datos), esperado)
        anidado = valor = {}
        for _ in range(5000):
            valor["x"] = {}
            valor = valor["x"]
        self.assertEqual(self.codigo(ac.guardar, self.ruta, {"perfil": anidado}), "profundidad")
        self.assertEqual(self.codigo(ac.guardar, self.ruta, {}, tipo="otro"), "tipo_documento")
        self.assertEqual(self.codigo(ac.cargar, self.ruta, tipo="otro"), "tipo_documento")
        self.escribir('{"biblioteca": {"minimo_gib": 1' + "0" * 400 + "}}")
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "valor")
        # Desde Python 3.15 `json` lee miles de niveles: el límite lo pone el contrato, no la pila.
        self.escribir('{"perfil": ' + '{"x": ' * 5000 + "1" + "}" * 5001)
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "profundidad")
        self.assertFalse(os.path.exists(self.ruta + ".tmp"))

    def test_nan_e_infinity_rechazados_al_escribir_y_al_leer(self):
        for valor in (float("nan"), float("inf"), float("-inf")):
            self.assertEqual(self.codigo(ac.guardar, self.ruta, {"perfil": {"x": valor}}), "valor")
            self.assertEqual(self.codigo(ac.validar_manifiesto, {"perfil": {"ram": valor}}), "valor")
            self.assertEqual(self.codigo(ac.validar_snapshot, {"elementos": [
                {"id": "m", "tipo": "modelo", "estado": "lista", "datos": {"x": valor}}]}), "valor")
        for constante in ("NaN", "Infinity", "-Infinity"):
            self.escribir('{"perfil": {"x": %s}}' % constante)
            self.assertEqual(self.codigo(ac.cargar, self.ruta), "valor")
            self.assertEqual(self.codigo(ac.parsear_json, "[%s]" % constante, "x"), "valor")  # sin segunda barrera

    def test_cada_campo_persistido_rechaza_los_seis_tipos_de_credencial(self):
        """ghp_, hf_, sk-, AKIA, Bearer y JWT en cada texto persistido del manifiesto y del snapshot."""
        for tipo, token in SECRETOS.items():
            for validar, casos in ((ac.validar_manifiesto, campos_manifiesto(token)),
                                   (ac.validar_snapshot, campos_snapshot(token))):
                for campo, datos in casos.items():
                    with self.subTest(tipo=tipo, campo=campo):
                        self.assertEqual(self.codigo(validar, datos), "secreto")
            with self.subTest(tipo=tipo, campo="detalle"):  # mensaje libre: se redacta y se guarda
                elemento = {"id": "m", "tipo": "modelo", "estado": "lista", "detalle": f"falló con {token} ayer"}
                normal = ac.guardar(self.ruta, {"elementos": [elemento]}, "snapshot")
                self.assertNotIn(token.split()[-1][-12:], Path(self.ruta).read_text(encoding="utf-8"))
                self.assertIn("falló con", normal["elementos"][0]["detalle"])
        for clave in ("hf_token", "Authorization", "api_key", "password"):
            with self.subTest(clave=clave):
                self.assertEqual(self.codigo(ac.validar_manifiesto, {"perfil": {clave: "x"}}), "secreto")
        legitimos = {"biblioteca": {"raiz": "/Volumes/DiscoExterno/AI/modelos"}, "licencias": ["Apache-2.0"],
                     "modalidades": {"chat": "mlx-community/Qwen3-4B-4bit", "gguf": "qwen2.5-7b-instruct-q4_k_m.gguf"},
                     "motores": {"permitidos": ["llama.cpp", "omlx"]}, "perfil": {"nota": "task-manager sin conexión"}}
        self.assertEqual(ac.validar_manifiesto(legitimos)["modalidades"]["gguf"], "qwen2.5-7b-instruct-q4_k_m.gguf")
        redactado = json.dumps(ac.redactar({"token": "hf_ABC", "url": "https://u:pass@h/x?token=abc", "n": [TOKEN_HF]}))
        for fuga in ("pass@", "hf_ABC", TOKEN_HF):
            self.assertNotIn(fuga, redactado)

    def test_credential_credencial_y_contrasena_en_cada_campo_persistido(self):
        """Regresión de la redacción de secretos."""
        for nombre, asignacion in ASIGNACIONES.items():
            for validar, casos in ((ac.validar_manifiesto, campos_manifiesto(asignacion)),
                                   (ac.validar_snapshot, campos_snapshot(asignacion))):
                for campo, datos in casos.items():
                    with self.subTest(nombre=nombre, campo=campo):
                        self.assertEqual(self.codigo(validar, datos), "secreto")
            for campo, datos in (("clave de perfil", {"perfil": {nombre: VALOR_FALSO}}),
                                 ("clave de pines", {"pines": {nombre: VALOR_FALSO}})):
                with self.subTest(nombre=nombre, campo=campo):
                    self.assertEqual(self.codigo(ac.guardar, self.ruta, datos), "secreto")
                    self.assertFalse(os.path.exists(self.ruta), "nada se escribe")
            with self.subTest(nombre=nombre, campo="detalle"):
                elemento = {"id": "m", "tipo": "modelo", "estado": "lista", "detalle": f"falló con {asignacion}"}
                ac.guardar(self.ruta, {"elementos": [elemento]}, "snapshot")
                self.assertNotIn(VALOR_FALSO, Path(self.ruta).read_text(encoding="utf-8"))
                os.unlink(self.ruta)

    def test_vocabularios_cerrados_y_esquema(self):
        elemento = {"id": "m", "tipo": "modelo", "estado": "lista"}
        for extra in ({"tipo": "banana"}, {"tipo": "otro"}, {"digest": "zz"}, {"digest": "A" * 64},
                      {"confianza": "banana"}):
            with self.subTest(extra=extra):
                self.assertEqual(self.codigo(ac.validar_snapshot, {"elementos": [{**elemento, **extra}]}), "valor")
        self.assertEqual(self.codigo(ac.validar_manifiesto, {"licencias": [{}]}), "tipo")
        self.assertEqual(self.codigo(ac.validar_manifiesto, {"licencias": [{"id": "x", "bytes": -1}]}), "valor")
        for motores in ({"permitidos": ["omlx"], "requeridos": ["otro"]}, {"permitidos": ["a", "a"]}):
            self.assertEqual(self.codigo(ac.validar_manifiesto, {"motores": motores}), "valor")
        self.assertEqual(ac.ESTADOS_TERMINALES, ("lista", "retirada_por_el_usuario"))
        self.assertTrue(set(ac.ESTADOS_ESPERA + ac.ESTADOS_FALLO) < set(ac.ESTADOS))

    def test_f13_f14_alias_mensajes_y_validaciones(self):
        snapshot = ac.validar_snapshot({"elementos": [{"id": "m", "tipo": "modelo",
                                                        "estado": "requiere_confirmación"}]})
        self.assertEqual(snapshot["elementos"][0]["estado"], "requiere_confirmacion")
        with self.assertRaises(ac.ErrorContrato) as vacio:
            ac.validar_texto("  ", "x")
        with self.assertRaises(ac.ErrorContrato) as largo:
            ac.validar_texto("x" * 501, "x")
        self.assertIn("vacío", vacio.exception.detalle)
        self.assertIn("demasiado largo", largo.exception.detalle)
        with self.assertRaises(ac.ErrorContrato) as enorme:
            ac.normalizar_estado("x" * 1_000_000)
        self.assertLess(len(str(enorme.exception)), 200)
        self.escribir('{"perfil": {"a": 1, "a": 2}}')
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "clave_duplicada")
        for raiz in ("/", "/a/../../etc", "/a/b/..", "relativa", "/a\x00b", "/a\nb"):
            self.assertEqual(self.codigo(ac.validar_manifiesto, {"biblioteca": {"raiz": raiz}}), "valor", raiz)
        self.assertEqual(ac.validar_manifiesto({"biblioteca": {"raiz": "/a//b/"}})["biblioteca"]["raiz"], "/a/b")
        for elementos in (None, 0, {}, "x"):
            self.assertEqual(self.codigo(ac.validar_snapshot, {"version_esquema": 1, "elementos": elementos}), "tipo")
        base = {"tipo": "modelo", "estado": "lista"}
        nfc_nfd = [{**base, "id": "café"}, {**base, "id": "café"}]
        self.assertEqual(self.codigo(ac.validar_snapshot, {"elementos": nfc_nfd}), "valor")
        for malo in ("a\x00b", "a\nb", "a‮b", "x" * 201):
            self.assertEqual(self.codigo(ac.validar_snapshot, {"elementos": [{**base, "id": malo}]}), "valor")
        self.assertEqual(self.codigo(ac.validar_manifiesto, {"generado": "mañana por la tarde"}), "valor")
        muchos = [{**base, "id": f"m{i}"} for i in range(100_000)]
        self.assertEqual(self.codigo(ac.validar_snapshot, {"elementos": muchos}), "tipo")
        self.escribir('{"perfil": {"x": "' + "y" * (300 * 1024) + '"}}')
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "tamano")
        self.assertEqual(self.codigo(ac.validar_manifiesto, {"version_esquema": 2}), "version_futura")
        self.assertEqual(self.codigo(ac.validar_manifiesto, {"version_esquema": True}), "tipo")
        v0 = ac.validar_snapshot({"elementos": {"omlx": {"tipo": "runtime", "estado": "desconocida"}}})
        self.assertEqual((v0["version_esquema"], v0["elementos"][0]["id"]), (1, "omlx"))

    def test_f8_permisos_propios_y_errores_de_io(self):
        anterior = os.umask(0o022)
        self.addCleanup(os.umask, anterior)
        ajena = os.path.join(self.dir, "ajena")
        os.mkdir(ajena, 0o755)
        ruta = os.path.join(ajena, "nueva", "honda", "deseado.json")
        ac.guardar(ruta, {})
        self.assertEqual(stat.S_IMODE(os.stat(ajena).st_mode), 0o755, "una carpeta existente no cambia")
        for carpeta in (os.path.dirname(ruta), os.path.dirname(os.path.dirname(ruta))):
            self.assertEqual(stat.S_IMODE(os.stat(carpeta).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)
        os.mkdir(self.ruta)
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "io")
        os.rmdir(self.ruta)
        self.escribir("{}")
        os.chmod(self.ruta, 0)
        self.addCleanup(os.chmod, self.ruta, 0o600)
        if os.geteuid() != 0:
            self.assertEqual(self.codigo(ac.cargar, self.ruta), "io")
        self.assertEqual(self.codigo(ac.cargar, os.path.join(self.dir, "falta.json")), "ausente")
        os.chmod(self.ruta, 0o600)
        self.escribir(b"\xff\xfe{")
        self.assertEqual(self.codigo(ac.cargar, self.ruta), "json")

    def test_sincronizar_usa_full_fsync_y_la_carpeta_es_de_mejor_esfuerzo(self):
        llamadas = []
        with mock.patch.object(ac.fcntl, "fcntl", side_effect=lambda fd, op: llamadas.append(op)):
            ac.guardar(self.ruta, {})
        self.assertIn(ac.fcntl.F_FULLFSYNC, llamadas)
        with mock.patch.object(ac.fcntl, "fcntl", side_effect=OSError(45, "no admitido")), \
                mock.patch.object(ac.os, "fsync") as fsync:
            ac.guardar(self.ruta, {})
        self.assertTrue(fsync.called, "sin F_FULLFSYNC cae a fsync")
        with mock.patch.object(ac.os, "fsync", side_effect=OSError(5, "EIO")), \
                mock.patch.object(ac.fcntl, "fcntl", side_effect=OSError(45, "no admitido")):
            self.assertEqual(self.codigo(ac.guardar, self.ruta, {}), "io", "el archivo sí propaga el error")
            ac.sincronizar_carpeta(self.dir)  # la carpeta no propaga: el replace ya está hecho
        self.assertEqual([n for n in os.listdir(self.dir) if n.endswith(".tmp")], [], "sin temporales huérfanos")


if __name__ == "__main__":
    unittest.main()
