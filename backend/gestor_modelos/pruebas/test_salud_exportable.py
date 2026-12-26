"""El diagnóstico exportado no copia texto libre, rutas, hosts, secretos ni prompts.

La barrera es una lista positiva de tipos cerrados: `valor`, `id`, `capacidades` y los mensajes
solo salen como alias ordinales, enumeraciones, números finitos, booleanos, fechas o plantillas.
Cada ataque conocido tiene su caso: rutas en todas sus formas, IP/host/URL, claves HF,
OpenAI/Anthropic y cookies, variables de entorno, prompts, nombres de volumen, percent-encoding,
base64, campos anidados y listas, NaN/infinito y topes de tamaño. Se comprueba además que toda
omisión se avisa y que el documento final falla cerrado si algún detector dispara.
"""

# portabilidad: fixture sintético — corpus de redacción de salud: claves y tokens de mentira.
from __future__ import annotations

import calendar
import importlib.util
import inspect
import itertools
import json
import math
import pathlib
import re
import sys
import time
import types
import unittest
from unittest import mock

from gestor_modelos import privacidad


def _contrato_b1():
    """Carga el contrato de `centro_salud` sin duplicar sus pesos."""
    try:
        from gestor_modelos import centro_salud  # noqa: PLC0415

        return centro_salud
    except ImportError:
        pass
    ruta = pathlib.Path(__file__).resolve().parents[4] / "SALUD-B1/backend/gestor_modelos/centro_salud.py"
    especificacion = importlib.util.spec_from_file_location("gestor_modelos.centro_salud", ruta)
    modulo = importlib.util.module_from_spec(especificacion)
    especificacion.loader.exec_module(modulo)
    sys.modules["gestor_modelos.centro_salud"] = modulo
    setattr(sys.modules["gestor_modelos"], "centro_salud", modulo)
    return modulo


B1 = _contrato_b1()
from gestor_modelos import diagnostico_exportable as dx  # noqa: E402

# Coste lineal medido por proporción entre tamaños, nunca contra un umbral absoluto: el texto se mide con 3,75, 7,5, 15
# y 30 KB en la misma ejecución, cada tamaño por el mínimo de varias repeticiones intercaladas, y se ajusta la pendiente
# de log(tiempo) frente a log(tamaño). Un coste lineal da ~1 y uno cuadrático ~2. Se mide tiempo de CPU del hilo, no de
# pared: con el equipo cargado las expropiaciones alargan más las medidas largas y subían la pendiente de pared hasta
# 1,7 con un coste lineal (de CPU, medido con carga ~80: 0,91-1,18).
TAMANOS = (3750, 7500, 15000, 30000)
REPETICIONES = 3
EXPONENTE_MAXIMO = 1.5


def exponente_de_coste(funcion, patron: str) -> float:
    """Pendiente log-log del tiempo de `funcion` sobre el patrón repetido hasta 30 KB (1 = lineal, 2 = cuadrático)."""
    texto = (patron * (TAMANOS[-1] // len(patron) + 1))[:TAMANOS[-1]]
    minimos = dict.fromkeys(TAMANOS, float("inf"))
    for _ in range(REPETICIONES):
        for tamano in TAMANOS:
            inicio = time.thread_time()
            funcion(texto[:tamano])
            minimos[tamano] = min(minimos[tamano], time.thread_time() - inicio)
    xs = [math.log(t) for t in TAMANOS]
    ys = [math.log(max(minimos[t], 1e-7)) for t in TAMANOS]
    media_x, media_y = sum(xs) / len(xs), sum(ys) / len(ys)
    return (sum((x - media_x) * (y - media_y) for x, y in zip(xs, ys))
            / sum((x - media_x) ** 2 for x in xs))

CASA = "/Users/usuario-prueba/Library/Application Support/Brida/estado"
VOLUMEN = "/Volumes/DatosPrueba/AI/modelos/qwen4-35b-a3b.gguf"
PRIVADO = "/private/var/folders/xy/T/borrador-1234"
ABREV = "~/AI/modelos-mac/pesos.gguf"
URL = "https://huggingface.co/Qwen/Qwen4-35B/resolve/main/modelo.safetensors"
IP = "192.168.1.44"
HOST = "equiporemoto-pro-de-usuario.local"
HF = "hf_abcdefghijklmnopqrstuvwxyz012345"
SK = "sk-proj-AbC123defGHI456jklMNO789"
SK_ANT = "sk-ant-api03-abcdefghijklmnop"
BEARER = "Bearer eyJhbGciOiJIUzI1NiJ9.secreto"
COOKIE = "Cookie: session=abc123def456"
VAR = "HF_HUB_CACHE=/Volumes/DatosPrueba/cache"
PROMPT = "system: eres Brida y el usuario pregunta por su receta privada"

# Un sembrado por ataque; ninguno debe aparecer en el documento.
SEMILLAS = (
    CASA,
    VOLUMEN,
    PRIVADO,
    "/Users",
    "/Volumes",
    "/private",
    ABREV,
    "~usuario-prueba/AI/modelos",
    "ruta:/Users/usuario-prueba/AI",
    "file:/Users/usuario-prueba/AI",
    "C:/Users/bob/datos",
    "C:\\Users\\bob\\datos",
    "\\\\servidor\\recurso\\pesos",
    URL,
    "http://10.0.0.1:8790/x",
    "https://user:pass@host/x?token=abc",
    IP,
    "fe80::1%en0",
    "2001:db8:85a3::8a2e:370:7334",
    "AA:BB:CC:DD:EE:FF",
    HOST,
    "mac-studio.empresa.com",
    "brida.example.org",
    "usuario@ejemplo.com",
    HF,
    SK,
    SK_ANT,
    BEARER,
    "Basic dXNlcjpwYXNzd29yZA==",
    COOKIE,
    "session=abc123def456",
    VAR,
    "HF_TOKEN",
    "%2FUsers%2Fusuario-prueba%2FAI",
    "https%3A%2F%2Fhuggingface.co%2FQwen",
    "L1VzZXJzL3BlcnNvbmEvQUk=",
    "eyJhbGciOiJIUzI1NiJ9.secreto",
    PROMPT,
    "el usuario pregunta por su receta privada",
    "Barry",
    "DatosPrueba",
    "mac-mini-de-bob",
    "volumen privado del usuario",
    # Con forma de código válido y contenido privado; ninguno está en el catálogo.
    "volumen_datosprueba_inaccesible",
    "usuario_usuario-prueba_sin_acceso",
    "equiporemoto_de_usuario-prueba",
    "c_users_usuario-prueba",
    "users_usuario-prueba_ai",
    "192_168_1_44",
    "fe80_1",
    "akiaiosfodnn7example",
    "wjalrxutnfemik7mdengbpxrfiyexamplekey",
    "l1vzzxjzl2fkcmlhbi9bsq",
    "3232235820",
    "q" * 64,
)
CODIGOS_P1_1 = SEMILLAS[-12:]


def _instantanea_hostil():
    """Cada semilla metida en cada campo que el exportador acepta, incluidas listas y anidados."""
    comprobaciones = []
    for semilla in SEMILLAS:
        comprobaciones.append(
            {
                "id": semilla,
                "categoria": semilla,
                "estado": semilla,
                "peso": semilla,
                "causa": {"codigo": semilla, "resumen": semilla},
                "evidencias": [
                    {
                        "tipo": semilla,
                        "valor": semilla,
                        "red": semilla,
                        "libre_gib": semilla,
                        "total_gib": semilla,
                        "caduca": semilla,
                    }
                ],
                "reparable": semilla,
            }
        )
    comprobaciones += ["esto no es una comprobación", 42, None]
    return {
        "version_contrato": 1,
        "estado": SEMILLAS[0],
        "capturado": SEMILLAS[0],
        "proxima_comprobacion": SEMILLAS[0],
        "puntuacion": SEMILLAS[0],
        "cobertura": SEMILLAS[0],
        "error": {"codigo": "usuario_usuario-prueba_sin_acceso", "mensaje": SEMILLAS[0]},
        "comprobaciones": comprobaciones,
        "capacidades": {clave: semilla for clave, semilla in zip(dx.CAPACIDADES, SEMILLAS)},
        "alias_privados": {"volumen": VOLUMEN},
        "variables_entorno": {VAR: CASA},
        "prompt": PROMPT,
        "host": HOST,
    }


def _instantanea_buena():
    return {
        "version_contrato": 1,
        "estado": "aviso",
        "error": {"codigo": "backend_caido", "mensaje": f"no se pudo abrir {CASA}"},
        "capturado": "2026-12-07T19:00:00Z",
        "proxima_comprobacion": "2026-12-07T19:15:00Z",
        "puntuacion": 86,
        "cobertura": 0.94,
        "comprobaciones": [
            {
                "id": "raiz:modelos",
                "categoria": "almacenamiento",
                "estado": "aviso",
                "peso": 25,
                "causa": {"codigo": "volumen_inaccesible", "resumen": f"La biblioteca en {VOLUMEN} no responde."},
                "evidencias": [
                    {"tipo": "raiz", "valor": VOLUMEN},
                    {"tipo": "raiz", "valor": ABREV},
                    {"tipo": "otro", "valor": PRIVADO},
                    {"tipo": "motor", "valor": "127.0.0.1:8790", "red": False},
                ],
                "reparable": False,
            },
            {
                "id": "espacio:volumen-2",
                "categoria": "espacio",
                "estado": "critico",
                "peso": 20,
                "causa": {"codigo": "espacio_critico", "resumen": f"faltan 12 GB en {VOLUMEN}"},
                "evidencias": [
                    {
                        "tipo": "espacio",
                        "valor": VOLUMEN,
                        "libre_gib": 4.4,
                        "total_gib": 1000.0,
                        "caduca": "2026-12-07T19:14:00Z",
                    },
                    {"tipo": "motor", "valor": f"{HOST} {IP}", "red": True, "libre_gib": 3.8},
                ],
                "reparable": True,
            },
            {
                "id": "motores:servicio",
                "categoria": "servicio",
                "estado": "aviso",
                "causa": {"codigo": "servicio_caido", "resumen": f"{URL} no contesta"},
                "evidencias": [{"tipo": "servicio", "valor": f"{HOST} {IP}"}],
                "reparable": True,
            },
        ],
        "capacidades": {
            "motores_instalados": 3,
            "volumen_red": True,
            "backend_contrato": 1,
            "runtimes_en_red": VAR,
            "modelos_registrados": {"n": 2},
        },
    }


class TestSaneamiento(unittest.TestCase):
    def setUp(self):
        self.informe = dx.construir(_instantanea_hostil(), version_aplicacion=SK, generado="2026-12-07T19:00:01Z")
        self.texto = dx.serializar(self.informe)
        self.datos = json.loads(self.texto)

    def test_ninguna_semilla_de_la_critica_aparece_en_el_documento(self):
        for semilla in SEMILLAS:
            self.assertNotIn(semilla, self.texto, f"fuga: {semilla!r}")

    def test_lista_positiva_versionada_y_solo_tipos_cerrados(self):
        self.assertEqual(
            set(self.datos),
            {
                "version_contrato",
                "tipo",
                "error",
                "generado",
                "aplicacion",
                "resumen",
                "pesos",
                "comprobaciones",
                "errores",
                "capacidades",
                "truncado",
                "omitidos",
            },
        )
        self.assertEqual((self.datos["version_contrato"], self.datos["error"]), (1, None))
        self.assertEqual((self.datos["tipo"], self.datos["generado"]), ("diagnostico_salud", "2026-12-07T19:00:01Z"))
        self.assertTrue(self.datos["aplicacion"]["sistema"].startswith("macOS"))
        self.assertNotIn("version", self.datos["aplicacion"])  # la versión sembrada no era segura
        self.assertEqual(self.datos["pesos"], B1.PESOS)
        self.assertEqual(self.datos["resumen"]["puntuacion"], None)
        self.assertNotIn("cobertura", self.datos["resumen"])

    def test_valor_e_id_salen_como_alias_ordinal_sin_texto_de_entrada(self):
        comprobaciones = self.datos["comprobaciones"]
        self.assertEqual(comprobaciones[0]["id"], "otro:elemento-1")
        self.assertEqual([e["valor"] for e in comprobaciones[0]["evidencias"]], ["elemento-1"])
        self.assertEqual(comprobaciones[0]["evidencias"][0]["tipo"], "otro")
        self.assertIn({"campo": "valor", "razon": "alias_ordinal"}, self.datos["omitidos"])
        self.assertIn({"campo": "id", "razon": "alias_ordinal"}, self.datos["omitidos"])

    def test_evidencias_validas_conservan_alias_ordinal_tipos_y_metricas(self):
        datos = dx.construir(_instantanea_buena(), generado="2026-12-07T19:00:01Z")
        por_id = {c["id"]: c for c in datos["comprobaciones"]}
        self.assertEqual(
            [e["valor"] for e in por_id["raiz:modelos"]["evidencias"]],
            ["almacenamiento-1", "almacenamiento-2", "elemento-1", "runtime-local-1"],
        )
        self.assertEqual(
            [e["valor"] for e in por_id["espacio:volumen-2"]["evidencias"]], ["volumen-1", "runtime-remoto-1"]
        )
        evidencia = por_id["espacio:volumen-2"]["evidencias"][0]
        self.assertEqual((evidencia["libre_gib"], evidencia["total_gib"]), (4.4, 1000.0))
        self.assertEqual(evidencia["caduca"], "2026-12-07T19:14:00Z")
        self.assertTrue(por_id["espacio:volumen-2"]["reparable"])
        self.assertEqual([c["estado"] for c in datos["comprobaciones"]][:2], ["critico", "aviso"])

    def test_un_id_privado_no_oculta_el_critico_ni_conserva_el_nombre(self):
        datos = dx.construir(
            {
                "version_contrato": 1,
                "estado": "aviso",
                "capturado": "2026-12-07T19:00:00Z",
                "comprobaciones": [
                    {
                        "id": "espacio:DatosPrueba",
                        "categoria": "espacio",
                        "estado": "critico",
                        "causa": {"codigo": "espacio_critico"},
                    },
                    {"id": "raiz:/Users/usuario-prueba/AI", "categoria": "almacenamiento", "estado": "aviso"},
                ],
            }
        )
        texto = dx.serializar(datos)
        self.assertNotIn("datosprueba", texto.lower())
        self.assertNotIn("/Users", texto)
        self.assertEqual([c["estado"] for c in datos["comprobaciones"]], ["critico", "aviso"])
        self.assertEqual(datos["comprobaciones"][0]["id"], "espacio:elemento-1")

    def test_causas_y_errores_solo_usan_el_catalogo_cerrado(self):
        datos = dx.construir(_instantanea_buena(), generado="2026-12-07T19:00:01Z")
        self.assertEqual(
            datos["errores"], [{"codigo": "backend_caido", "mensaje": "El servicio local no respondió a la última comprobación."}]
        )
        por_id = {c["id"]: c for c in datos["comprobaciones"]}
        self.assertEqual(
            por_id["espacio:volumen-2"]["causa"],
            {"codigo": "espacio_critico", "resumen": "El espacio libre no cubre la próxima operación."},
        )
        hostil = dx.construir(_instantanea_hostil())
        self.assertEqual(hostil["errores"], [{"codigo": "otro", "mensaje": "Fallo no clasificado del servicio local."}])
        self.assertEqual({c["causa"]["codigo"] for c in hostil["comprobaciones"]}, {"otro"})

    def test_toda_omision_se_avisa_con_el_campo_y_nunca_con_el_valor(self):
        razones = {(o["campo"], o["razon"]) for o in self.datos["omitidos"]}
        self.assertTrue(
            {
                ("valor", "alias_ordinal"),
                ("id", "alias_ordinal"),
                ("estado", "fuera_de_lista"),
                ("categoria", "fuera_de_lista"),
                ("peso", "tipo_invalido"),
                ("causa", "fuera_de_lista"),
                ("tipo", "fuera_de_lista"),
                ("red", "tipo_invalido"),
                ("libre_gib", "tipo_invalido"),
                ("puntuacion", "tipo_invalido"),
                ("cobertura", "tipo_invalido"),
                ("capturado", "fuera_de_lista"),
                ("proxima_comprobacion", "fuera_de_lista"),
                ("error", "fuera_de_lista"),
                ("version", "texto_no_exportable"),
                ("volumen_red", "tipo_invalido"),
            }
            <= razones
        )
        for omision in self.datos["omitidos"]:
            self.assertNotIn(omision["campo"], SEMILLAS)
            self.assertNotIn(omision["razon"], SEMILLAS)

    def test_evidencias_de_mas_se_recortan_con_aviso_y_truncado(self):
        comprobacion = {
            "id": "raiz:modelos",
            "categoria": "almacenamiento",
            "estado": "aviso",
            "evidencias": [{"tipo": "raiz", "valor": "x"} for _ in range(9)],
        }
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [comprobacion]})
        self.assertEqual(len(datos["comprobaciones"][0]["evidencias"]), dx.MAX_EVIDENCIAS)
        self.assertTrue(datos["truncado"])
        self.assertIn({"campo": "evidencias", "razon": "limite_de_entradas"}, datos["omitidos"])

    def test_capacidades_solo_booleanos_numeros_finitos_y_version_validada(self):
        datos = dx.construir(
            {
                "version_contrato": 1,
                "comprobaciones": [],
                "capacidades": {
                    "volumen_red": True,
                    "motores_instalados": 3,
                    "vigilante_version": "0.9.12",
                    "runtimes_en_red": VAR,
                    "modelos_registrados": {"n": 2},
                    "backend_contrato": float("nan"),
                },
            }
        )
        self.assertEqual(
            datos["capacidades"], {"volumen_red": True, "motores_instalados": 3, "vigilante_version": "0.9.12"}
        )
        razones = {(o["campo"], o["razon"]) for o in datos["omitidos"]}
        self.assertTrue(
            {
                ("runtimes_en_red", "tipo_invalido"),
                ("modelos_registrados", "tipo_invalido"),
                ("backend_contrato", "no_finito"),
            }
            <= razones
        )

    def test_nan_e_infinito_se_rechazan_en_todo_el_informe(self):
        datos = dx.construir(
            {
                "version_contrato": 1,
                "puntuacion": float("nan"),
                "cobertura": float("inf"),
                "comprobaciones": [
                    {
                        "id": "raiz:modelos",
                        "peso": float("nan"),
                        "evidencias": [{"tipo": "espacio", "libre_gib": float("inf"), "total_gib": float("-inf")}],
                    }
                ],
            }
        )
        self.assertIsNone(datos["resumen"]["puntuacion"])
        self.assertNotIn("cobertura", datos["resumen"])
        self.assertEqual(datos["comprobaciones"][0]["evidencias"], [{"tipo": "espacio", "valor": "volumen-1"}])
        razones = {(o["campo"], o["razon"]) for o in datos["omitidos"]}
        self.assertIn(("libre_gib", "no_finito"), razones)
        self.assertIn(("total_gib", "no_finito"), razones)
        json.loads(dx.serializar(datos), parse_constant=_sin_constantes)

    def test_el_json_es_estricto_y_decodifica_sin_constantes(self):
        json.loads(self.texto, parse_constant=_sin_constantes)

    def test_un_documento_contaminado_falla_cerrado(self):
        for malo in (
            {"tipo": "x", "comprobaciones": [{"id": "raiz:/Users/usuario-prueba"}]},
            {"tipo": "x", "comprobaciones": [{"valor": SK}]},
        ):
            with self.assertRaises(dx.ErrorExportacion) as ctx:
                dx.serializar(malo)
            self.assertEqual(ctx.exception.codigo, "fuga_detectada")
            self.assertNotIn("/Users", str(ctx.exception))

    def test_el_tamano_esta_acotado_y_marca_truncado(self):
        muchas = [
            {
                "id": f"raiz:r{i}",
                "categoria": "almacenamiento",
                "estado": "correcto",
                "evidencias": [{"tipo": "raiz", "valor": f"Almacenamiento {i}"}],
            }
            for i in range(400)
        ]
        datos = dx.construir({"version_contrato": 1, "comprobaciones": muchas})
        texto = dx.serializar(datos)
        self.assertLessEqual(len(texto.encode("utf-8")), dx.MAX_BYTES)
        self.assertLessEqual(len(datos["comprobaciones"]), dx.MAX_COMPROBACIONES)
        self.assertTrue(json.loads(texto)["truncado"])
        self.assertIn({"campo": "comprobaciones", "razon": "limite_de_entradas"}, json.loads(texto)["omitidos"])

    def test_el_recorte_por_bytes_tambien_avisa(self):
        informe = {
            "version_contrato": 1,
            "tipo": "diagnostico_salud",
            "error": None,
            "comprobaciones": [{"id": f"x{i}", "relleno": "palabra " * 300} for i in range(120)],
            "truncado": False,
            "omitidos": [],
        }
        datos = json.loads(dx.serializar(informe))
        self.assertLessEqual(len(dx.serializar(informe).encode("utf-8")), dx.MAX_BYTES)
        self.assertTrue(datos["truncado"])
        self.assertIn({"campo": "comprobaciones", "razon": "limite_de_bytes"}, datos["omitidos"])

    def test_entrada_invalida_no_se_exporta_y_no_repite_el_valor(self):
        for basura in (None, "texto", [1, 2], 42):
            with self.assertRaises(dx.ErrorExportacion) as ctx:
                dx.construir(basura)
            self.assertEqual(ctx.exception.codigo, "instantanea_invalida")
            self.assertNotIn(str(basura), str(ctx.exception))

    def test_un_contrato_ajeno_se_marca_sin_perder_el_informe(self):
        for version in (2, 0, None, "1"):
            datos = dx.construir({"version_contrato": version, "comprobaciones": []})
            self.assertIn(
                {"codigo": "contrato_incompatible", "mensaje": "La versión del contrato no es la esperada."},
                datos["errores"],
            )
            self.assertIsNone(datos["error"])

    def test_es_determinista_para_la_misma_entrada(self):
        primera = dx.exportar(_instantanea_buena(), generado="2026-12-07T19:00:01Z")
        segunda = dx.exportar(_instantanea_buena(), generado="2026-12-07T19:00:01Z")
        self.assertEqual(primera, segunda)


class TestDetectores(unittest.TestCase):
    ATAQUES = (
        ("/Users", "/Users"),
        ("/Volumes/DatosPrueba", "/Volumes"),
        ("/private/var/x", "/private"),
        ("ruta:/Users/usuario-prueba", "/Users"),
        ("file:/Users/usuario-prueba", "/Users"),
        ("C:/Users/bob/datos", "Users"),
        ("C:\\Users\\bob\\datos", "Users"),
        ("~usuario-prueba/AI/modelos", "usuario-prueba"),
        ("~/AI/x", "~/"),
        ("\\\\servidor\\recurso", "servidor"),
        ("https://huggingface.co/x?token=abc", "huggingface"),
        ("http://10.0.0.1/x", "10.0.0.1"),
        ("%2FUsers%2Fusuario-prueba", "%2F"),
        ("https%3A%2F%2Fx", "%3A"),
        ("L1VzZXJzL3BlcnNvbmEvQUk=", "L1VzZXJz"),
        ("eyJhbGciOiJIUzI1NiJ9.secreto", "eyJhbGci"),
        ("sk-proj-AbC123defGHI456", "sk-proj"),
        ("sk-ant-api03-abcdefgh", "sk-ant"),
        ("hf_abcdefghijklmnop", "hf_"),
        ("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "ghp_"),
        ("xoxb-1234-5678-abcdef", "xoxb-1234"),
        ("AIzaSyD-abcdefghijklmnopqrstuvwxyz12345", "AIzaSy"),
        ("Bearer abcdef", "abcdef"),
        ("Cookie: session=abc123", "session=abc123"),
        ("session=abc123", "session=abc123"),
        ("HF_HUB_CACHE=/x", "HF_HUB_CACHE"),
        ("mac-studio.empresa.com", "empresa.com"),
        ("usuario@ejemplo.com", "usuario@"),
        ("AA:BB:CC:DD:EE:FF", "AA:BB"),
        ("fe80::1%en0", "fe80"),
        ("2001:db8:85a3::8a2e:370:7334", "2001:db8"),
        ("192.168.1.44", "192.168"),
    )

    def test_cada_ataque_se_redacta_y_el_residuo_desaparece(self):
        for ataque, residuo in self.ATAQUES:
            limpio = privacidad.sanear_texto(ataque)
            self.assertNotEqual(limpio, ataque)
            self.assertNotIn(residuo, limpio, f"{ataque!r} -> {limpio!r}")
            self.assertTrue(dx.detectar(ataque), ataque)

    def test_los_datos_legitimos_pasan_intactos(self):
        for legible in (
            "Revisado 2026-12-07T19:00:00Z",
            "ratio 0:0:0",
            "20:21:22",
            "Quedan 4,4 GB libres",
            "Cobertura 94 %",
            "macOS 27.2.1",
            "0.9.12",
            "El almacenamiento no responde.",
        ):
            self.assertEqual(privacidad.sanear_texto(legible), legible)
            self.assertFalse(dx.detectar(legible), legible)

    def test_los_patrones_son_los_de_privacidad_y_no_hay_otro_juego(self):
        self.assertIsNone(getattr(dx, "_REDACCIONES", None))
        for ataque, _ in self.ATAQUES:
            self.assertTrue(privacidad.detectar_datos_privados(ataque), ataque)
            self.assertEqual(
                privacidad.sanear_texto(ataque),
                privacidad.redactar_personal(privacidad.redactar_secretos(ataque)),
            )
            self.assertEqual(dx.detectar(ataque), privacidad.detectar_datos_privados(ataque))

    def test_el_redactor_de_registros_de_privacidad_sigue_intacto(self):
        redactado, cambios = privacidad.redactar(b'{"text_preview":"hola"}\n')
        self.assertEqual(cambios, 1)
        self.assertIn(b"[redactado]", redactado)

    def test_la_version_de_la_aplicacion_es_tipo_cerrado(self):
        for hostil in (SK, "0.9.13 sk-proj-AbC123", "1.2.3.4", "/Users/x"):
            datos = dx.construir({"version_contrato": 1, "comprobaciones": []}, version_aplicacion=hostil)
            self.assertNotIn("version", datos["aplicacion"], hostil)
            self.assertIn({"campo": "version", "razon": "texto_no_exportable"}, datos["omitidos"])


class TestBypassesR3(unittest.TestCase):
    """Regresiones: un caso por bypass y por falso positivo."""

    def _limpio(self, ataque, *residuos):
        self.assertTrue(privacidad.detectar_datos_privados(ataque), ataque)
        limpio = privacidad.sanear_texto(ataque)
        for residuo in residuos or (ataque,):
            self.assertNotIn(residuo, limpio, f"{ataque!r} -> {limpio!r}")
        self.assertTrue(dx.detectar(ataque), ataque)
        with self.assertRaises(dx.ErrorExportacion):
            dx.serializar({"comprobaciones": [], "omitidos": [], "privado": ataque})
        return limpio

    def test_ipv6_loopback_y_puerto(self):
        self._limpio("::1", "::1")
        self._limpio("[::1]:8790", "::1", "8790")

    def test_ipv6_con_cola_ipv4(self):
        limpio = self._limpio("::ffff:192.168.1.1", "::ffff", "192.168")
        self.assertEqual(limpio, "<host>")

    def test_base64_corto_de_ruta(self):
        self._limpio("L1VzZXJzL2JvYg==", "L1VzZXJz", "b2JvYg")

    def test_basic_corto_y_authorization_basic(self):
        self._limpio("Basic dXNlcjpwYXNz", "dXNlcjpwYXNz", "user:pass")
        limpio = self._limpio("Authorization: Basic dXNlcjpwYXNz", "dXNlcjpwYXNz")
        self.assertNotIn("Basic", limpio)

    def test_tokens_github_pat_y_gho(self):
        self._limpio("github_pat_11ABC_def123456", "github_pat_", "def123456")
        self._limpio("gho_abc123_def456", "gho_", "def456")

    def test_cookie_tras_punto_y_coma(self):
        self._limpio("Cookie: a=1; auth=mi_secreto_123", "mi_secreto_123", "auth=")

    def test_rutas_macos_con_espacios(self):
        self._limpio("/Volumes/Mi Disco Privado/AI/modelos", "Disco Privado", "modelos")
        self._limpio("~usuario-prueba/Mi Carpeta/datos", "Mi Carpeta", "datos")
        self._limpio("C:\\Users\\usuario-prueba\\My Documents\\secret.txt", "My Documents", "secret.txt")

    def test_bearer_con_tabulador_en_sanear(self):
        limpio = privacidad.sanear_texto("Bearer\tmi_token_secreto")
        self.assertNotIn("mi_token_secreto", limpio)
        self.assertIn("Bearer", limpio)

    def test_palabras_largas_no_son_base64(self):
        for palabra in ("desproporcionadamente", "electroencefalograma", "Otorrinolaringología"):
            self.assertFalse(privacidad.detectar_datos_privados(palabra), palabra)
            self.assertEqual(privacidad.sanear_texto(palabra), palabra, palabra)
            self.assertFalse(dx.detectar(palabra), palabra)

    def test_categoria_backend_y_pesos_de_b1(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [{
            "id": "backend:vigilante", "categoria": "backend", "estado": "aviso", "peso": 15,
            "causa": {"codigo": "backend_caido", "resumen": "texto privado del backend"}}]})
        self.assertEqual(datos["comprobaciones"][0]["categoria"], "backend")
        self.assertEqual(datos["pesos"], B1.PESOS)
        self.assertNotIn("otro", [c["categoria"] for c in datos["comprobaciones"]])

    def test_causa_del_catalogo_se_conserva_y_la_ajena_sale_como_otro(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [
            {"id": "espacio:volumenes", "categoria": "espacio", "estado": "aviso", "peso": 20,
             "causa": {"codigo": "espacio_bajo", "resumen": "no debe copiarse"}},
            {"id": "motores:configurados", "categoria": "motores", "estado": "aviso", "peso": 1,
             "causa": {"codigo": "causa_nueva_b1", "resumen": "tampoco"}}]})
        causas = {c["id"]: c["causa"] for c in datos["comprobaciones"]}
        self.assertEqual(causas["espacio:volumenes"], {"codigo": "espacio_bajo", "resumen": dx.CAUSA_GENERICA})
        self.assertEqual(causas["motores:configurados"], {"codigo": "otro", "resumen": dx.CAUSA_GENERICA})
        self.assertIn({"campo": "causa", "razon": "fuera_de_lista"}, datos["omitidos"])
        self.assertNotIn("no debe copiarse", json.dumps(datos))
        self.assertNotIn("causa_nueva_b1", json.dumps(datos))

    def test_serializar_recorta_omitidos_sin_comprobaciones(self):
        informe = {"comprobaciones": [], "omitidos": [{"campo": "x", "razon": "y" * 2000}] * 40}
        texto = dx.serializar(informe)
        self.assertLessEqual(len(texto.encode("utf-8")), dx.MAX_BYTES)
        self.assertTrue(json.loads(texto)["truncado"])

    def test_serializar_falla_si_no_cabe_ni_recortando(self):
        with self.assertRaises(dx.ErrorExportacion) as error:
            dx.serializar({"comprobaciones": [], "omitidos": [], "enorme": "z" * (dx.MAX_BYTES + 1)})
        self.assertEqual(error.exception.codigo, "informe_demasiado_grande")

    def test_generado_invalido_avisa(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": []}, generado="ayer")
        self.assertIn({"campo": "generado", "razon": "fuera_de_lista"}, datos["omitidos"])

    def test_capacidades_desconocidas_avisan_sin_filtrar_la_clave(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [],
                              "capacidades": {"clave_privada": 1}})
        self.assertIn({"campo": "capacidades", "razon": "clave_desconocida"}, datos["omitidos"])
        self.assertNotIn("clave_privada", json.dumps(datos))

    def test_evidencia_sin_valor_no_avisa_alias(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [{
            "id": "raiz:modelos", "categoria": "almacenamiento", "estado": "aviso", "peso": 1,
            "causa": {"codigo": "volumen_inaccesible", "resumen": "x"},
            "evidencias": [{"tipo": "raiz"}]}]})
        self.assertNotIn({"campo": "valor", "razon": "alias_ordinal"}, datos["omitidos"])


class TestCostura(unittest.TestCase):
    """La costura usa la firma real de `centro_salud.instantanea` y el contrato real de
    `centro_salud`."""

    def _con_modulo(self, modulo):
        paquete = sys.modules["gestor_modelos"]
        previo, previo_atributo = sys.modules.get("gestor_modelos.centro_salud"), getattr(paquete, "centro_salud", None)
        sys.modules["gestor_modelos.centro_salud"] = modulo  # None hace que el import falle con ImportError
        if modulo is not None:
            setattr(paquete, "centro_salud", modulo)
        elif hasattr(paquete, "centro_salud"):
            delattr(paquete, "centro_salud")

        def restaurar():
            sys.modules["gestor_modelos.centro_salud"] = previo
            if previo_atributo is not None:
                setattr(paquete, "centro_salud", previo_atributo)

        self.addCleanup(restaurar)

    def test_leer_instantanea_pasa_los_argumentos_con_la_firma_de_b1(self):
        llamadas = []

        def instantanea(comprobaciones, *, capturado, proxima_comprobacion):
            llamadas.append((list(comprobaciones), capturado, proxima_comprobacion))
            return {"version_contrato": 1, "estado": "ok", "error": None, "capturado": capturado,
                    "proxima_comprobacion": proxima_comprobacion, "puntuacion": 100, "cobertura": 1.0,
                    "comprobaciones": []}

        forma = [(p.name, p.kind, p.default) for p in inspect.signature(B1.instantanea).parameters.values()]
        self.assertEqual([(p.name, p.kind, p.default) for p in inspect.signature(instantanea).parameters.values()],
                         forma)
        doble = types.ModuleType("gestor_modelos.centro_salud")
        doble.PESOS, doble.instantanea = B1.PESOS, instantanea
        self._con_modulo(doble)
        datos = dx.leer_instantanea([], capturado="2026-12-07T19:00:00Z", proxima_comprobacion="2026-12-07T19:15:00Z")
        self.assertEqual(llamadas, [([], "2026-12-07T19:00:00Z", "2026-12-07T19:15:00Z")])
        self.assertIn('"estado": "ok"', dx.exportar(datos, generado="2026-12-07T19:00:01Z"))

    def test_sin_b1_falla_con_error_de_exportacion_y_no_con_importerror(self):
        self._con_modulo(None)
        for llamada in (lambda: dx.construir({"comprobaciones": []}),
                        lambda: dx.leer_instantanea([], capturado="x", proxima_comprobacion="y")):
            with self.assertRaises(dx.ErrorExportacion) as error:
                llamada()
            self.assertEqual(error.exception.codigo, "contrato_no_disponible")

    def test_un_rechazo_de_b1_no_repite_su_mensaje(self):
        repetida = B1.comprobacion(id="espacio:volumenes", categoria="espacio", estado="correcto", peso=20)
        with self.assertRaises(dx.ErrorExportacion) as error:
            dx.leer_instantanea([repetida, repetida], capturado="2026-12-07T19:00:00Z",
                                proxima_comprobacion="2026-12-07T19:15:00Z")
        self.assertEqual(error.exception.codigo, "instantanea_invalida")
        self.assertNotIn("espacio:volumenes", str(error.exception))

    def test_extremo_a_extremo_con_el_b1_real_conserva_estado_ids_enteros_y_orden(self):
        comprobaciones = [
            B1.comprobacion(id="almacenamiento:troncal", categoria="almacenamiento", estado="correcto", peso=25),
            B1.comprobacion(id="espacio:volumenes", categoria="espacio", estado="aviso", peso=20,
                            causa={"codigo": "espacio_bajo", "resumen": "Biblioteca principal: 8 % libre."},
                            evidencias=[{"tipo": "volumen", "valor": "Biblioteca principal"}]),
            B1.comprobacion(id="motores:configurados", categoria="motores", estado="critico", peso=30,
                            causa={"codigo": "motor_colgado", "resumen": "El servicio configurado no responde."},
                            evidencias=[{"tipo": "diagnostico", "valor": "motor_colgado"}], reparable=True),
            B1.comprobacion(id="modelos:sin_configurar", categoria="modelos", estado="no_aplica", peso=10),
            B1.comprobacion(id="backend:vigilante", categoria="backend", estado="correcto", peso=15),
        ]
        instantanea = dx.leer_instantanea(comprobaciones, capturado="2026-12-07T19:00:00Z",
                                          proxima_comprobacion="2026-12-07T19:15:00Z")
        texto = dx.exportar(instantanea, generado="2026-12-07T19:00:01Z")
        datos = json.loads(texto)
        self.assertEqual(datos["resumen"]["estado"], instantanea["estado"])  # `centro_salud` dice «critico»; antes,
                                                                             # «desconocido»
        self.assertNotIn({"campo": "estado", "razon": "fuera_de_lista"}, datos["omitidos"])
        self.assertEqual([c["id"] for c in datos["comprobaciones"]], [c["id"] for c in B1.ordenar(comprobaciones)])
        self.assertTrue(all(type(c["peso"]) is int for c in datos["comprobaciones"]))
        self.assertIn('"peso": 30,', texto)
        motores = datos["comprobaciones"][0]
        self.assertEqual(motores["evidencias"], [{"tipo": "diagnostico", "valor": "motor_colgado"}])
        self.assertNotIn("Biblioteca principal", texto)
        for estado in dx.ESTADOS_GLOBALES:
            self.assertEqual(dx.construir({"version_contrato": 1, "estado": estado})["resumen"]["estado"], estado)

    def test_el_tiempo_por_defecto_es_utc_sin_depender_de_la_zona(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": []})
        instante = calendar.timegm(time.strptime(datos["generado"], "%Y-%m-%dT%H:%M:%SZ"))
        self.assertLess(abs(time.time() - instante), 120)
        self.assertRegex(datos["generado"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")


class TestRondaR4(unittest.TestCase):
    """"""

    # (Entrada, residuos que no pueden quedar tras `sanear_texto`)
    CREDENCIALES = (
        ("AKIAIOSFODNN7EXAMPLE", ("IOSFODNN7",)),
        ("ASIAIOSFODNN7EXAMPLE", ("IOSFODNN7",)),
        ("aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", ("wJalrXUtnFEMI", "EXAMPLEKEY")),
        ("-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\n-----END PRIVATE KEY-----", ("MIIEvQIB",)),
        ("-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmU\n-----END OPENSSH PRIVATE KEY-----",
         ("b3BlbnNzaC1",)),
        ("access_token=abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("refresh_token: abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("client_secret=abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("db_password=abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("passwd=abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("openai_api_key=abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("Bearer: abcdef123456secreto", ("abcdef123456secreto",)),
        ("Basic Ym9iOnB3MQ==", ("Ym9iOnB3MQ",)),
        ('{"Cookie": "a=1; auth=mi_secreto_123"}', ("mi_secreto_123", "a=1")),
        ("cookie: 'a=1; auth=mi_secreto_123'", ("mi_secreto_123", "a=1")),
        ("Authorization: Token abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("Authorization: ApiKey abc123secretoXYZ", ("abc123secretoXYZ",)),
        ("Authorization: AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20261207/us-east-1/s3/aws4_request, "
         "Signature=fe5f80f77d5fa3beca038a248ff027", ("IOSFODNN7", "fe5f80f77d5fa3")),
        # El cuerpo ya no cabe en el tramo de 4096 caracteres que miraba el patrón antiguo; 60 000 es el
        # cuerpo más largo que cabe en el informe real de 64 KiB.
        ("-----BEGIN PRIVATE KEY-----\n" + "Z" * 60000 + "\n-----END PRIVATE KEY-----", ("Z",)),
    )
    # Tokens partidos por espacio en blanco o invisibles, y esquemas con tabulador o salto de línea
    PARTIDOS = ("Bearer\tabc123secretoXYZ", "Basic\nYWxpY2U6aHVudGVyMmh1bnRlcjI=", "hf_ab\ncdefghijklmnop",
                "hf_ab\r\ncdefghijklmnop", "sk-a\nbcdefghijklmnop", "ghp_\nabcdefghijklmnopqrstuvwxyz0123",
                "sk-\tabcdefghijklmnopqr", "AKIA\nIOSFODNN7EXAMPLE", "hf_ab\u200bcdefghijklmnop",
                "hf\u200b_abcdefghijklmnop", "\uff48\uff46\uff3fabcdefghijklmnop")
    # (Entrada, residuo) con anchura completa, entidades, %XX, sin barra, credencial en URL, MAC e IP decimal
    NORMALIZACION = (
        ("\uff0f\uff35\uff53\uff45\uff52\uff53\uff0f\uff41\uff44\uff52\uff49\uff41\uff4e\uff0fAI", "usuario-prueba"),
        ("\uff4d\uff41\uff43-studio\uff0elocal", "studio"),
        ("&#47;Users&#47;usuario-prueba", "usuario-prueba"),
        ("Users/usuario-prueba/AI", "usuario-prueba"),
        ("%252FUsers%252Fusuario-prueba", "usuario-prueba"),
        ("%2FUsers%2Fusuario-prueba%2FAI", "usuario-prueba"),
        ("/Us\u200bers/usuario-prueba/AI", "usuario-prueba"),
        ("usuario-prueba\uff20ejemplo.com", "usuario-prueba"),
        ("usuario:contrasena123@db.ejemplo.com", "usuario"),
        ("aa-bb-cc-dd-ee-ff", "aa-bb"),
        ("0xC0A8012C", "C0A8"),
        ("3232235820", "3232235820"),
        ("/Users/pers\nona/AI", "ona/AI"),
    )

    def _bloquea(self, valor):
        with self.assertRaises(dx.ErrorExportacion, msg=repr(valor)) as error:
            dx.serializar({"comprobaciones": [], "omitidos": [], "x": valor})
        self.assertEqual(error.exception.codigo, "fuga_detectada")

    def test_codigos_privados_con_forma_valida_salen_como_otro(self):
        for codigo in CODIGOS_P1_1:
            instantanea = {"version_contrato": 1, "error": {"codigo": codigo}, "comprobaciones": [
                {"id": "espacio:volumenes", "categoria": "espacio", "estado": "aviso", "peso": 20,
                 "causa": {"codigo": codigo, "resumen": "x"}}]}
            texto = dx.exportar(instantanea, generado="2026-12-07T19:00:01Z")
            self.assertNotIn(codigo, texto)
            datos = json.loads(texto)
            self.assertEqual(datos["comprobaciones"][0]["causa"]["codigo"], "otro")
            self.assertEqual(datos["errores"][0]["codigo"], "otro")

    def test_el_catalogo_cubre_b2_y_el_asistente(self):
        from gestor_modelos import asistente_reparacion  # noqa: PLC0415

        self.assertEqual(tuple(dx.DIAGNOSTICOS), asistente_reparacion.DIAGNOSTICOS)
        self.assertLessEqual(set(asistente_reparacion.DIAGNOSTICOS), dx.CODIGOS)
        self.assertLessEqual({"espacio_bajo", "volumen_no_conectado", "revision_aplazada", "catalogo_vacio"},
                             dx.CODIGOS)
        self.assertTrue(all(B1._RE_CODIGO.fullmatch(codigo) for codigo in dx.CODIGOS))

    def test_la_segunda_barrera_bloquea_y_borra_la_credencial_completa(self):
        for entrada, residuos in self.CREDENCIALES:
            self.assertTrue(privacidad.detectar_datos_privados(entrada), entrada)
            limpio = privacidad.sanear_texto(entrada)
            for residuo in residuos:
                self.assertNotIn(residuo, limpio, f"{entrada!r} -> {limpio!r}")
            self._bloquea(entrada)

    def test_serializar_escanea_las_cadenas_decodificadas(self):
        for entrada in self.PARTIDOS:
            self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada))
            self._bloquea(entrada)
            with self.assertRaises(dx.ErrorExportacion):  # también como clave
                dx.serializar({"comprobaciones": [], "omitidos": [], entrada: 1})

    def test_normalizacion_de_rutas_hosts_y_credenciales(self):
        for entrada, residuo in self.NORMALIZACION:
            self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada))
            self.assertNotIn(residuo, privacidad.sanear_texto(entrada), repr(entrada))
            self._bloquea(entrada)

    def test_coste_lineal_30_kb(self):
        for patron in ("a-", "a.", "a", "0123456789", "a@", "a:", "/a", "%2", "a_", "A1", "1.", "a=", "::", "hf_"):
            for funcion in (privacidad.detectar_datos_privados, privacidad.sanear_texto,
                            lambda t: self._serializar_sin_fallo(t)):
                self.assertLess(exponente_de_coste(funcion, patron), EXPONENTE_MAXIMO, patron)

    @staticmethod
    def _serializar_sin_fallo(texto):
        try:
            dx.serializar({"x": texto})
        except dx.ErrorExportacion:
            pass

    def test_falsos_positivos_de_la_critica(self):
        for legible in ("Quedan ~5 GB libres", "README.md no existe", "flotante", "fijarlos", "GET /health devolvió 200"):
            self.assertFalse(privacidad.detectar_datos_privados(legible), legible)
            self.assertEqual(privacidad.sanear_texto(legible), legible)

    def test_orden_de_estados_igual_que_b1(self):
        self.assertEqual(dx._ORDEN, B1._ORDEN_ESTADO)
        estados = [{"id": f"raiz:{r}", "categoria": "almacenamiento", "estado": e}
                   for r, e in zip(("modelos", "datos", "cache", "principal", "volumen"), B1.ESTADOS)]
        datos = dx.construir({"version_contrato": 1, "comprobaciones": estados})
        self.assertEqual([c["estado"] for c in datos["comprobaciones"]],
                         sorted(B1.ESTADOS, key=B1._ORDEN_ESTADO.get))

    def test_enteros_como_en_b1(self):
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [
            {"id": "espacio:volumenes", "categoria": "espacio", "estado": "aviso", "peso": 20,
             "evidencias": [{"tipo": "volumen", "libre_gib": 40, "total_gib": 1000}]}]})
        comprobacion = datos["comprobaciones"][0]
        self.assertIs(type(comprobacion["peso"]), int)
        self.assertEqual(comprobacion["evidencias"][0], {"tipo": "volumen", "valor": "volumen-1", "libre_gib": 40,
                                                         "total_gib": 1000})
        self.assertIn('"peso": 20,', dx.serializar(datos))

    def test_fechas_y_versiones_solo_ascii_y_sin_salto_final(self):
        for fecha in ("2026-12-07T19:00:00Z\n", "\uff12\uff10\uff12\uff16-12-07T19:00:00Z", "\u0662026-12-07T19:00:00Z"):
            datos = dx.construir({"version_contrato": 1, "capturado": fecha}, generado=fecha)
            self.assertNotIn("capturado", datos["resumen"])
            self.assertNotEqual(datos["generado"], fecha)
        for version in ("1.2.3\n", "\uff11.\uff12.\uff13", "\u0661.2.3"):
            datos = dx.construir({"version_contrato": 1}, version_aplicacion=version,
                                 capacidades={"vigilante_version": version})
            self.assertNotIn("version", datos["aplicacion"])
            self.assertNotIn("vigilante_version", datos["capacidades"])

    def test_ids_de_b1_y_b2_conservados_si_son_del_vocabulario(self):
        ids = ("almacenamiento:troncal", "almacenamiento:revision", "almacenamiento:sin_configurar",
               "almacenamiento:sin_verificar", "almacenamiento:raices", "espacio:revision", "espacio:sin_medir",
               "espacio:volumenes", "motores:configurados", "motores:sin_configurar", "modelos:configurados",
               "modelos:sin_configurar", "backend:catalogo", "backend:revision", "backend:vigilante",
               "motores:llamacpp", "motores:omlx")
        datos = dx.construir({"version_contrato": 1, "comprobaciones": [
            {"id": i, "categoria": i.split(":")[0], "estado": "correcto"} for i in ids]})
        self.assertEqual(sorted(c["id"] for c in datos["comprobaciones"]), sorted(ids))
        ajeno = dx.construir({"version_contrato": 1, "comprobaciones": [
            {"id": "motores:llama-de-usuario-prueba", "categoria": "motores", "estado": "correcto"}]})
        self.assertEqual(ajeno["comprobaciones"][0]["id"], "motores:elemento-1")

    def test_json_valido_tolera_json_que_no_es_objeto(self):
        for original, redactada in ((b"42", b"4x"), (b'["a"]', b'["a"'), (b'"hola"', b'"ho')):
            self.assertEqual(privacidad._json_valido(original, redactada), redactada)

    def test_serializar_falla_con_error_de_exportacion_ante_nan_u_objetos(self):
        for malo in ({"x": float("nan")}, {"x": float("inf")}, {"x": object()}, {"x": {1, 2}}, {"x": b"bytes"}):
            with self.assertRaises(dx.ErrorExportacion) as error:
                dx.serializar(malo)
            self.assertEqual(error.exception.codigo, "informe_invalido")
        anidado = []
        for _ in range(5000):
            anidado = [anidado]
        with self.assertRaises(dx.ErrorExportacion):
            dx.serializar({"x": anidado})


    def test_estado_global_de_b1_no_se_degrada(self):
        for estado in ("ok", "parcial", "aviso", "critico"):
            datos = dx.construir({"version_contrato": 1, "estado": estado})
            self.assertEqual(datos["resumen"]["estado"], estado)
            self.assertNotIn({"campo": "estado", "razon": "fuera_de_lista"}, datos["omitidos"])

    def test_el_vocabulario_legitimo_no_dispara_el_fallo_cerrado(self):
        """Barrido: nada de lo que la lista positiva deja salir puede hacer fallar `exportar()`."""
        ids = [f"{p}:{r}{s}" for p in dx._PREFIJOS.split() for r in dx._ROLES.split() for s in ("", "-1", "-42", "-999")]
        ids += [f"motores:{m}" for m in dx._motores_conocidos()]
        tipos, codigos = dx.TIPOS_EVIDENCIA, sorted(dx.CODIGOS)
        lote = [{"id": i, "categoria": list(B1.PESOS)[n % 5], "estado": B1.ESTADOS[n % 5], "peso": n % 31,
                 "causa": {"codigo": codigos[n % len(codigos)]}, "reparable": bool(n % 2),
                 "evidencias": [{"tipo": tipos[n % len(tipos)], "valor": "x", "red": bool(n % 3),
                                 "libre_gib": 999999.999, "total_gib": 1000000, "caduca": "2026-12-07T19:14:00Z"}]}
                for n, i in enumerate(ids)]
        capacidades = {"volumen_red": True, "runtimes_en_red": False, "motores_instalados": 1000000,
                       "modelos_registrados": 999999.999, "backend_contrato": 1, "vigilante_version": "9999.9999.999999"}
        for inicio in range(0, len(lote), 60):
            for codigo in codigos[:1] if inicio else codigos:
                instantanea = {"version_contrato": 1, "estado": "ok", "error": {"codigo": codigo},
                               "capturado": "2026-12-07T19:00:00Z", "proxima_comprobacion": "2026-12-07T19:15:00Z",
                               "puntuacion": 100, "cobertura": 0.9999, "capacidades": capacidades,
                               "comprobaciones": lote[inicio:inicio + 60]}
                datos = json.loads(dx.exportar(instantanea, version_aplicacion="9999.9999.999999",
                                               generado="2026-12-07T19:00:01Z"))
                self.assertEqual(datos["errores"][0]["codigo"], codigo)
                self.assertFalse(datos["truncado"])  # todo el lote llegó al texto escaneado


class TestRondaR5(unittest.TestCase):
    """La cabecera de un PEM privado basta para que sea dato privado, haya cierre o no y pese lo que pese el
    cuerpo. `serializar()` falla cerrado y `sanear_texto()` no deja ni un carácter del cuerpo."""

    ETIQUETAS = ("PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "OPENSSH PRIVATE KEY",
                 "ENCRYPTED PRIVATE KEY", "PGP PRIVATE KEY BLOCK")

    @staticmethod
    def _pem(etiqueta, cuerpo, *, cierre=True, salto="\n"):
        return (f"-----BEGIN {etiqueta}-----{salto}{cuerpo}"
                + (f"{salto}-----END {etiqueta}-----" if cierre else ""))

    def _fuga(self, entrada, cuerpo):
        """`detectar` da True, `serializar` rechaza y de `sanear_texto` no queda ni un carácter del cuerpo."""
        self.assertTrue(privacidad.detectar_datos_privados(entrada), entrada[:80])
        limpio = privacidad.sanear_texto(entrada)
        for caracter in set(cuerpo):
            self.assertNotIn(caracter, limpio, f"{entrada[:80]!r} -> {limpio[:80]!r}")
        self.assertNotIn("PRIVATE KEY", limpio)
        with self.assertRaises(dx.ErrorExportacion) as error:
            dx.serializar({"comprobaciones": [], "omitidos": [], "x": entrada})
        self.assertEqual(error.exception.codigo, "fuga_detectada")

    def test_cuerpos_de_4000_5000_12000_y_60000_caracteres(self):
        for longitud in (4000, 5000, 12000, 60000):
            cuerpo = "Z" * longitud
            self._fuga(self._pem("PRIVATE KEY", cuerpo), cuerpo)

    def test_pem_sin_cierre_se_borra_hasta_el_final(self):
        cuerpo = "Z" * 5000
        self._fuga(self._pem("PRIVATE KEY", cuerpo, cierre=False) + " texto posterior", cuerpo)
        self.assertNotIn("posterior", privacidad.sanear_texto(self._pem("PRIVATE KEY", cuerpo, cierre=False)))
        # un END de otra etiqueta no cierra este bloque: también se borra hasta el final (falla cerrado)
        descolocado = self._pem("PRIVATE KEY", cuerpo, cierre=False) + "\n-----END RSA PRIVATE KEY-----\ntexto"
        self._fuga(descolocado, cuerpo)
        self.assertNotIn("texto", privacidad.sanear_texto(descolocado))

    def test_pem_con_crlf(self):
        cuerpo = "Z" * 5000
        self._fuga(self._pem("RSA PRIVATE KEY", cuerpo, salto="\r\n"), cuerpo)

    def test_cabecera_dentro_de_json_escapado(self):
        cuerpo = "Z" * 12000  # con el salto literal `\n` el bloque tampoco cabe en el tramo de 4096
        escapado = '{"clave": "' + "-----BEGIN PRIVATE KEY-----\\n" + cuerpo + "\\n-----END PRIVATE KEY-----" + '"}'
        self._fuga(escapado, cuerpo)

    def test_todas_las_cabeceras_privadas_conocidas(self):
        cuerpo = "Z" * 5000
        for etiqueta in self.ETIQUETAS:
            self._fuga(self._pem(etiqueta, cuerpo), cuerpo)

    def test_cuerpo_base64_real_no_deja_rastro(self):
        cuerpo = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQ" * 200  # 10 400 caracteres
        entrada = self._pem("PRIVATE KEY", cuerpo)
        self.assertTrue(privacidad.detectar_datos_privados(entrada))
        limpio = privacidad.sanear_texto(entrada)
        self.assertNotIn(cuerpo[:16], limpio)
        self.assertNotIn(cuerpo[-16:], limpio)
        with self.assertRaises(dx.ErrorExportacion) as error:
            dx.serializar({"comprobaciones": [], "omitidos": [], "x": entrada})
        self.assertEqual(error.exception.codigo, "fuga_detectada")

    def test_el_rechazo_es_por_deteccion_y_no_por_tamano(self):
        """Un texto del mismo tamaño sin cabecera pasa: el PEM se rechaza por ser PEM, no por no caber."""
        self.assertIn("y" * 60000, dx.serializar({"comprobaciones": [], "omitidos": [], "x": "y" * 60000}))

    def test_coste_de_pem_repetidos_30_kb_lineal(self):
        """La cabecera se busca con `str.find` para el cierre: ni el bloque completo ni la cabecera a medias dan
        retroceso superlineal."""
        for bloque in ("-----BEGIN PRIVATE KEY-----\n" + "A" * 60 + "\n-----END PRIVATE KEY-----\n",
                       "-----BEGIN " + "A" * 64, "-----PRIVATE KEY-----" + "A" * 20):
            for funcion in (privacidad.detectar_datos_privados, privacidad.sanear_texto):
                self.assertLess(exponente_de_coste(funcion, bloque), EXPONENTE_MAXIMO, bloque[:20])



class TestRondaR6(unittest.TestCase):
    """Un token seguido de otra asignación ya no deja el valor de esa asignación en claro.

    Los valores solo usan `VALOR` (cifras y QXZWVU), que no aparece en ninguna clave, prefijo ni marca: si queda uno
    solo de esos caracteres tras `sanear_texto`, es del valor. Los tokens se arman en tiempo de ejecución."""

    VALOR = frozenset("QXZWVU0123456789")
    PREFIJOS = ("hf_", "sk-", "sk_", "sk-proj-", "ghp_", "gho_", "ghs_", "ghu_", "ghr_", "github_pat_", "xoxb-",
                "xoxp-", "xoxa-", "xoxr-", "xoxs-", "Bearer ")
    CLAVES = ("password", "api_key", "token", "secret", "passwd", "access_key", "private_key", "auth", "session",
              "client_secret", "OPENAI_API_KEY", "db_password", "refresh_token")

    @staticmethod
    def _v(largo, semilla):
        base = "QX7ZW3V9U4QX8ZW2V6U5"
        return "".join(base[(i * 7 + semilla) % len(base)] for i in range(largo))

    def _sin_rastro(self, entrada):
        """`detectar` da True, `serializar` rechaza y de `sanear_texto` no queda ni un carácter de ningún valor."""
        self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada[:60]))
        limpio = privacidad.sanear_texto(entrada)
        sobra = self.VALOR & set(limpio)
        self.assertFalse(sobra, f"{entrada[:60]!r} -> {''.join('·' if c in self.VALOR else c for c in limpio)!r}")
        with self.assertRaises(dx.ErrorExportacion) as error:
            dx.serializar({"comprobaciones": [], "omitidos": [], "x": entrada})
        self.assertEqual(error.exception.codigo, "fuga_detectada")

    def _disposiciones(self, clave_a, valor_a, clave_b, valor_b):
        yield "misma línea", f"{clave_a}: {valor_a} {clave_b}: {valor_b}"
        yield "misma línea con =", f"{clave_a}={valor_a}&{clave_b}={valor_b}"
        yield "línea siguiente", f"{clave_a}: {valor_a}\n{clave_b}: {valor_b}"
        yield "CRLF", f"{clave_a}: {valor_a}\r\n{clave_b}: {valor_b}\r\n"
        yield "JSON", json.dumps({clave_a: valor_a, clave_b: valor_b})
        yield "JSON compacto", json.dumps({clave_a: valor_a, clave_b: valor_b}, separators=(",", ":"))
        yield "JSON con sangría", json.dumps({clave_a: valor_a, clave_b: valor_b}, indent=2)
        yield "YAML", f"{clave_a}: {valor_a}\n{clave_b}: {valor_b}\n"

    def test_el_caso_de_la_critica_no_deja_el_valor(self):
        """El caso exacto: `api_key: hf_…` y en la línea siguiente `password: …`."""
        self._sin_rastro("api_key: hf_" + self._v(30, 1) + "\npassword: " + self._v(14, 2))

    def test_cada_prefijo_seguido_de_clave_valor_en_cada_formato(self):
        for i, prefijo in enumerate(self.PREFIJOS):
            for clave in ("password", "api_key", "token"):
                for nombre, entrada in self._disposiciones("api_key", prefijo + self._v(30, i), clave,
                                                           self._v(14, 40 + i)):
                    with self.subTest(prefijo=prefijo, clave=clave, formato=nombre):
                        self._sin_rastro(entrada)
                # el token también puede ir suelto delante de la asignación
                for separador in (" ", "\n", "\r\n", ", ", "&"):
                    with self.subTest(prefijo=prefijo, clave=clave, separador=separador):
                        self._sin_rastro(f"{prefijo}{self._v(30, i)}{separador}{clave}: {self._v(14, 60 + i)}")

    def test_parejas_adyacentes_de_secretos_fuzz_determinista(self):
        """Toda pareja (A, B) de secretos, con A delante y B detrás, en texto plano, JSON y YAML."""
        secretos = [(None, prefijo + self._v(24, i)) for i, prefijo in enumerate(self.PREFIJOS)]
        secretos += [(None, "AKIA" + self._v(16, 20)), (None, "AIza" + self._v(24, 21)),
                     (None, "eyJ" + ".".join([self._v(24, 22)] * 3)), (None, "Basic " + self._v(24, 23))]
        secretos += [(clave, self._v(24, 30 + i)) for i, clave in enumerate(self.CLAVES)]
        secretos += [(clave, prefijo + self._v(24, 50 + i))
                     for i, (clave, prefijo) in enumerate(zip(self.CLAVES, self.PREFIJOS))]

        def plano(clave, valor, separador):
            return valor if clave is None else f"{clave}{separador}{valor}"

        for (clave_a, valor_a), (clave_b, valor_b) in itertools.product(secretos, secretos):
            entradas = [plano(clave_a, valor_a, kv) + sep + plano(clave_b, valor_b, kv)
                        for sep in (" ", "\n", "\r\n", "&", "; ") for kv in ("=", ": ")]
            json_b = clave_b or "y"
            datos = {clave_a or "x": valor_a, json_b + ("2" if json_b == (clave_a or "x") else ""): valor_b}
            entradas += [json.dumps(datos), json.dumps(datos, indent=2),
                         f"{clave_a or 'x'}: {valor_a}\n{clave_b or 'y'}: {valor_b}\n"]
            for entrada in entradas:
                limpio = privacidad.sanear_texto(entrada)
                self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada[:60]))
                self.assertFalse(self.VALOR & set(limpio),
                                 f"{entrada[:60]!r} -> {''.join('·' if c in self.VALOR else c for c in limpio)!r}")

    def test_el_valor_con_separadores_o_espacios_entre_comillas_sale_entero(self):
        trozos = [self._v(6, s) for s in range(4)]
        for entrada in (f"password={trozos[0]}&{trozos[1]};{trozos[2]},{trozos[3]}",
                        f'password: "{trozos[0]} {trozos[1]}"', json.dumps({"password": f"{trozos[0]} {trozos[1]}"}),
                        json.dumps({"password": f'{trozos[0]}" {trozos[1]}'})):
            with self.subTest(entrada=entrada[:20]):
                self._sin_rastro(entrada)

    def test_los_tokens_largos_no_dejan_la_cola(self):
        """El tope de 64 limitaba el token entero: de una clave `sk-proj-` de 160 caracteres quedaba la cola."""
        for entrada in ("sk-proj-" + self._v(160, 1), "hf_" + self._v(120, 2), "github_pat_" + self._v(90, 3),
                        "AIza" + self._v(100, 4),
                        "eyJ" + self._v(300, 5) + "." + self._v(300, 6) + "." + self._v(80, 7)):
            with self.subTest(entrada=entrada[:12]):
                self._sin_rastro(entrada)

    def test_el_orden_de_los_patrones_no_decide_la_redaccion(self):
        entrada = "api_key: hf_" + self._v(30, 1) + "\npassword: " + self._v(14, 2) + " Bearer " + self._v(20, 3)
        esperado = privacidad.sanear_texto(entrada)
        original = privacidad._PATRONES_SECRETOS
        for orden in (tuple(reversed(original)), original[-1:] + original[:-1], original[5:] + original[:5]):
            with mock.patch.object(privacidad, "_PATRONES_SECRETOS", orden):
                self.assertEqual(privacidad.sanear_texto(entrada), esperado)
        self.assertFalse(self.VALOR & set(esperado))

    def test_sin_falsos_positivos_nuevos(self):
        for legible in ("author: Ana", "tokens: 120", "sesiones: 3", "authorization_pending", "secretaria",
                        '{"estado": "ok", "peso": 20}', "Quedan ~5 GB libres"):
            self.assertFalse(privacidad.detectar_datos_privados(legible), legible)
            self.assertEqual(privacidad.sanear_texto(legible), legible)

    def test_coste_de_asignaciones_repetidas_30_kb_lineal(self):
        for patron in ("a=b&", "password=", 'password: "', '"password":"', "OPENAI_API_KEY=", "bearer-", "sk-a ",
                       "eyJ" + "A" * 9 + "-", "AIza", "auth=a&"):
            for funcion in (privacidad.detectar_datos_privados, privacidad.sanear_texto):
                self.assertLess(exponente_de_coste(funcion, patron), EXPONENTE_MAXIMO, patron)


class TestRondaR7(unittest.TestCase):
    """Un correo con letras Unicode se redacta entero o no se toca; hosts, usuarios y rutas, igual.

    `sanear_texto` dejaba `ana.pé<correo>` y `correo ñ@example.test`. Todos los datos son sintéticos: dominios
    reservados o de ejemplo (`.test`, `example`, `ejemplo`, `beispiel`, `пример`, `例子`, `192.0.2.0/24`) y nombres
    inventados."""

    LOCALES = ("ana.pérez", "ñ", "jürgen.müller", "张伟", "иван.петров", "राम", "o'brien", "O’Brien",
               "ana_perez+etiqueta", "δοκιμή", "مستخدم")
    DOMINIOS = ("example.test", "beispiel.de", "例子.测试", "пример.рф", "münchen.de", "xn--mnchen-3ya.de",
                "उदाहरण.भारत", "例子。测试", "sub.ejemplo.com.mx", "[192.0.2.7]")
    # (delante, detrás): puntuación pegada, signos de apertura, comillas, saltos y la elipsis (NFKC la hace `...`).
    CONTEXTOS = (("", ""), ("correo ", ""), ("(", ")."), ("escribe a ", "."), ("¿", "?"), ("«", "»"), ("<", ">"),
                 ('"', '",'), ("correo: ", ";"), ("\n", "\r\n"), ("Correo\t", "…"), ("{", "}"))

    def _direcciones(self):
        return [f"{local}@{dominio}" for local in self.LOCALES for dominio in self.DOMINIOS]

    @staticmethod
    def _trozos(direccion):
        """Las partes con letras de la dirección (de dos caracteres o más): ninguna puede quedar tras sanear."""
        return [t for t in re.split(r"[.@+'’。\[\]-]", direccion) if len(t) >= 2]

    def _sin_fragmento(self, entrada, direccion, limpio_decodificado):
        self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada))
        self.assertNotIn("@", limpio_decodificado, f"{entrada!r} -> {limpio_decodificado!r}")
        for trozo in self._trozos(direccion):
            self.assertNotIn(trozo, limpio_decodificado, f"{entrada!r} -> {limpio_decodificado!r}")

    def test_los_casos_exactos_de_las_criticas(self):
        for entrada, esperado in (("ana.pérez@example.test", "<correo>"),
                                  ("correo ana.pérez@example.test", "correo <correo>"),
                                  ("correo ñ@example.test", "correo <correo>")):
            with self.subTest(entrada=entrada):
                self.assertTrue(privacidad.detectar_datos_privados(entrada))
                self.assertEqual(privacidad.sanear_texto(entrada), esperado)
                with self.assertRaises(dx.ErrorExportacion) as error:
                    dx.serializar({"comprobaciones": [], "omitidos": [], "x": entrada})
                self.assertEqual(error.exception.codigo, "fuga_detectada")

    def test_correos_unicode_idn_y_punycode_en_cada_contexto(self):
        """Español, alemán, chino, cirílico, devanagari, griego, árabe; IDN, punycode, `。` e IP literal."""
        for direccion in self._direcciones():
            for delante, detras in self.CONTEXTOS:
                entrada = delante + direccion + detras
                with self.subTest(entrada=entrada):
                    limpio = privacidad.sanear_texto(entrada)
                    self.assertEqual(limpio, privacidad._normalizar(delante + "<correo>" + detras))
                    self._sin_fragmento(entrada, direccion, limpio)

    def test_correos_dentro_de_json_escapado(self):
        """`ensure_ascii` (la opción por omisión: `\\u00e9`), UTF-8 directo, compacto y JSON dentro de JSON."""
        for direccion in self._direcciones():
            datos, esperado = {"correo": direccion, "nota": "ok"}, {"correo": "<correo>", "nota": "ok"}
            for ascii_ in (True, False):
                for forma in (lambda d: json.dumps(d, ensure_ascii=ascii_),
                              lambda d: json.dumps(d, ensure_ascii=ascii_, separators=(",", ":")),
                              lambda d: json.dumps(json.dumps(d, ensure_ascii=ascii_), ensure_ascii=ascii_)):
                    entrada = forma(datos)
                    with self.subTest(entrada=entrada):
                        limpio = privacidad.sanear_texto(entrada)
                        self.assertEqual(limpio, forma(esperado))
                        self._sin_fragmento(entrada, direccion, json.dumps(json.loads(limpio), ensure_ascii=False))
            # Signos escapados pegados a la dirección (`\n`, `\t`, `\u00bf`…): pueden quedar dentro de la marca, y
            # entonces la salida ya no es JSON válido, pero no queda nada de la dirección, ni en claro ni escapado.
            for delante, detras in self.CONTEXTOS:
                entrada = json.dumps({"c": delante + direccion + detras})
                with self.subTest(entrada=entrada):
                    limpio = privacidad.sanear_texto(entrada)
                    self._sin_fragmento(entrada, direccion, limpio)
                    for trozo in self._trozos(direccion):
                        self.assertNotIn(json.dumps(trozo)[1:-1], limpio, f"{entrada!r} -> {limpio!r}")

    def test_serializar_bloquea_cada_correo(self):
        for direccion in self._direcciones():
            for valor in (direccion, json.dumps({"c": direccion})):
                with self.subTest(valor=valor):
                    with self.assertRaises(dx.ErrorExportacion) as error:
                        dx.serializar({"comprobaciones": [], "omitidos": [], "x": valor})
                    self.assertEqual(error.exception.codigo, "fuga_detectada")

    def test_hosts_usuarios_y_rutas_con_letras_unicode(self):
        for entrada, esperado in (
            ("host mac-de-anaís.local", "host <host>"),
            ("Conecté con mac.casa.local.", "Conecté con <host>."),
            ("servidor.peña.example.org", "<host>"),
            ('{"h": "mac-de-jos\\u00e9.local"}', '{"h": "<host>"}'),
            ("usuario:contraseña@db.ejemplo.com", "<credencial>"),
            ("jürgen:geheim@db.beispiel.de", "<credencial>"),
            ("~anaís/Documentos", "<ruta>"),
            ("ver ~राम/notas", "ver <ruta>"),
            ("/Documentos/राम/x", "<ruta>"),
            ("/Users/anaís/Mis Fotos", "<ruta>"),
        ):
            with self.subTest(entrada=entrada):
                self.assertTrue(privacidad.detectar_datos_privados(entrada))
                self.assertEqual(privacidad.sanear_texto(entrada), esperado)

    def test_clave_con_sufijo_key_y_numero(self):
        """Hallado al repetir el fuzz: con un solo sufijo, el valor de `"secret_key2"` salía en claro."""
        for entrada in ('{"secret_key": "QX7ZW3V9U4QX8ZW2", "secret_key2": "QX7ZW3V9U4QX8ZW2"}',
                        "api_key_1=QX7ZW3V9U4QX8ZW2", "private-key-12: QX7ZW3V9U4QX8ZW2"):
            with self.subTest(entrada=entrada):
                self.assertTrue(privacidad.detectar_datos_privados(entrada))
                self.assertFalse(TestRondaR6.VALOR & set(privacidad.sanear_texto(entrada)))

    def test_r7_sin_falsos_positivos_nuevos(self):
        for legible in ("Hola. Qué tal", "你好。世界。测试", "canción.mp3", "@usuario dijo", "versión 0.9.12",
                        "Señal: correcta", "año 2026, día 8", "Привет, мир", "macOS 27.2.1", "a @ b"):
            with self.subTest(legible=legible):
                self.assertFalse(privacidad.detectar_datos_privados(legible))
                self.assertEqual(privacidad.sanear_texto(legible), legible)

    def test_coste_de_unicode_y_escapes_repetidos_30_kb_lineal(self):
        for patron in ("é", "ा", "\\u00e9", "\\\\u00e9", "a\\u00e9", "\\u00e9@", "a@é.", "。", "a@\\u3002", "xn--",
                       "a'a", "O’", "a.a@", "a@a.a.", "é.é.", "é@é", "a@[1", "~é/", "/é", "a:b@", "\\n"):
            for funcion in (privacidad.detectar_datos_privados, privacidad.sanear_texto):
                self.assertLess(exponente_de_coste(funcion, patron), EXPONENTE_MAXIMO, patron)


def _sin_constantes(valor):
    raise ValueError(f"constante no JSON: {valor}")


if __name__ == "__main__":
    unittest.main()
