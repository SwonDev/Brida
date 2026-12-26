"""Pruebas de comportamiento: reconciliación de motores, deseados y estado.

Corren en el subproceso aislado de la suite (`GESTOR_PRUEBA` + HOME de prueba): las raíces de
motores son las del sandbox y el árbol legado de oMLX se monta bajo un HOME desechable; nunca se
toca el estado real del usuario. Sin red y sin subprocesos.
"""
from __future__ import annotations

import contextlib
import datetime
import hashlib
import http.server
import io
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from unittest import mock

from gestor_modelos import firmas, motores, motores_reconciliar as rec, rutas
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _firma_clave, _origen
from gestor_modelos.pruebas import _parches_motores as parches_motores

_DIR_FIRMA_PRUEBA = None
_CLAVE_FIRMA_PRUEBA = None


def _aplicar_automatico(datos: dict, **opciones) -> dict:
    """Doble de la llamada interna: el modo nunca viaja en el JSON de entrada."""
    datos_internos = dict(datos)
    datos_internos.pop("modo", None)
    return rec.aplicar(datos_internos, _automatico=True, **opciones)


def setUpModule():
    global _DIR_FIRMA_PRUEBA, _CLAVE_FIRMA_PRUEBA
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA (ver suite_pruebas.py)")
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
    _DIR_FIRMA_PRUEBA = tempfile.mkdtemp(prefix="firma-motores-reconciliar-", dir=os.environ["GESTOR_PRUEBA"])
    _firma_clave.limpiar_estado(firmas, rutas)
    _CLAVE_FIRMA_PRUEBA = _firma_clave.Clave(_DIR_FIRMA_PRUEBA)
    _firma_clave.registrar(firmas, _CLAVE_FIRMA_PRUEBA)
    # Aquí se prueba cómo se restaura; cuándo puede añadirse un motor que falta, en `test_al_dia.AnadirUnMotor`.
    puede = mock.patch.object(rec, "puede_anadirse", lambda _ident: (True, None))
    puede.start()
    unittest.addModuleCleanup(puede.stop)


def tearDownModule():
    _firma_clave.limpiar_estado(firmas, rutas)
    if _DIR_FIRMA_PRUEBA:
        shutil.rmtree(_DIR_FIRMA_PRUEBA, ignore_errors=True)


# Los 12 motores que el estado recuerda como deseados (Ollama entra).
DESEADOS_12 = ("acestep", "comfyui", "haru-mlx", "idol-sdk", "llamacpp-prism", "mflux",
               "mlx-audio", "mlx-vlm", "ollama", "omlx", "seed-vc", "sushi")


def _instalados_deseados() -> dict:
    return {ident: {"version": "alguna", "versiones": []} for ident in DESEADOS_12}


def _ejecutable(ruta: str) -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 0\n")
    os.chmod(ruta, 0o755)


def _raices_vacias() -> None:
    for raiz in (rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS):
        shutil.rmtree(raiz, ignore_errors=True)
        os.makedirs(raiz, exist_ok=True)


def _estado_limpio() -> None:
    """Borra los archivos del sandbox que otras pruebas de este archivo pudieron escribir.

    El marcador de vetos va junto al archivo:, `motores-malos.json` ausente habiéndolo tenido es
    un estado «perdido» y se falla cerrado (`VetosIlegible`); borrar solo el archivo contaminaría
    la prueba siguiente."""
    from gestor_modelos import motores_prueba
    for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, motores_prueba.ESTADO):
        if os.path.exists(ruta):
            os.remove(ruta)


def _vetadas(ident: str) -> list[str]:
    """Las versiones vetadas de `ident` en el sandbox. El registro de vetos guarda entradas con
    su motivo y causa; se compara por la versión de cada entrada."""
    entradas = (motores.util.leer_json(motores.MALOS, {}) or {}).get(ident) or []
    return [e if isinstance(e, str) else e.get("version") for e in entradas]


def _fila(res: dict, ident: str) -> dict:
    return next(f for f in res["motores"] if f["id"] == ident)


class TestDeseados(unittest.TestCase):
    """La regla de «deseado»: memoria del estado, catálogo y política."""

    REG = {"m1": {"gestion": "registro"}, "m2": {"gestion": "registro"}, "m3": {"gestion": "registro"},
           "m4": {"gestion": "registro"}, "ext": {"gestion": "actualizador"},
           "srv": {"gestion": "servicio"}, "con": {"gestion": "conocido"}}

    def test_la_memoria_del_estado_lo_hace_deseado(self):
        des = rec.deseados(registro=self.REG, instalados={"m1": {"version": "v1"}}, catalogo={}, politica={})
        self.assertEqual(des, {"m1": {"razones": ["estado"]}})

    def test_un_modelo_del_catalogo_lo_declara_en_motor_o_motores(self):
        cat = {"mod-a": {"motor": "m2"}, "mod-b": {"motores": {"m3": {}}}}
        des = rec.deseados(registro=self.REG, instalados={}, catalogo=cat, politica={})
        self.assertEqual(des, {"m2": {"razones": ["catalogo"]}, "m3": {"razones": ["catalogo"]}})

    def test_requerido_en_la_politica_o_en_el_registro(self):
        pol = {"canales": {"motor:m1": {"requerido": True}}}
        reg = {"m1": {"gestion": "registro"}, "m4": {"gestion": "registro", "requerido": True}}
        des = rec.deseados(registro=reg, instalados={}, catalogo={}, politica=pol)
        self.assertEqual(des["m1"]["razones"], ["politica"])
        self.assertEqual(des["m4"]["razones"], ["politica"])

    def test_los_motores_con_mantenedor_propio_nunca_se_desean(self):
        des = rec.deseados(registro=self.REG, instalados={"ext": {}, "srv": {}, "con": {}},
                           catalogo={"m": {"motor": "ext"}},
                           politica={"canales": {"motor:con": {"requerido": True}}})
        self.assertEqual(des, {})

    def test_sin_ninguna_razon_no_se_pide(self):
        self.assertEqual(rec.deseados(registro=self.REG, instalados={}, catalogo={}, politica={}), {})


class TestEstado(unittest.TestCase):
    """El contrato de reconciliación sobre las raíces del sandbox (sin red y sin escribir)."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()   # «runtimes» vacío, sin estado previo y sin residuos entre pruebas

    def test_con_runtimes_vacio_y_la_memoria_de_12_doce_filas_piden_instalar_11_y_seed_vc_bloqueada(self):
        res = rec.estado(instalados=_instalados_deseados(), catalogo={}, politica={})
        self.assertEqual(res["version_contrato"], rec.VERSION_CONTRATO)   # El contrato sube a 2
        self.assertEqual(res["estado"], "ok")
        self.assertIsNone(res["error"])
        # seed-vc está bloqueada en el registro por sus CVE: se desea, pero no se puede pedir instalar.
        self.assertEqual(res["resumen"], {"deseados": 12, "presentes": 0, "ausentes": 11, "colgados": 0})
        for ident in DESEADOS_12:
            if ident == "seed-vc":
                continue
            fila = _fila(res, ident)
            self.assertTrue(fila["deseado"], ident)
            self.assertEqual(fila["estado"], "ausente", ident)
            self.assertEqual(fila["accion"], "instalar", ident)
            self.assertTrue(fila["reparable"], ident)
            self.assertIsNone(fila["instalada"], ident)
            self.assertIsNone(fila["disponible"], ident)
            self.assertEqual(fila["confianza"], "local", ident)
        # seed-vc se comprueba aparte: deseada, bloqueada, sin acción, no reparable y con motivo.
        fila = _fila(res, "seed-vc")
        self.assertTrue(fila["deseado"])
        self.assertEqual(fila["estado"], "bloqueado")
        self.assertEqual(fila["accion"], "ninguna")
        self.assertFalse(fila["reparable"])
        self.assertTrue(fila["motivo"])
        self.assertIn("bloqueado", fila["motivo"])

    def test_ollama_aparece_como_deseado_y_reparable(self):
        res = rec.estado(instalados=_instalados_deseados(), catalogo={}, politica={})
        fila = _fila(res, "ollama")
        self.assertTrue(fila["deseado"])
        self.assertTrue(fila["reparable"])
        self.assertEqual(fila["accion"], "instalar")

    def test_con_actual_y_binario_presente_es_presente_y_no_hace_nada(self):
        carpeta = motores.carpeta("ollama")
        _ejecutable(os.path.join(carpeta, "v0.40.21", "ollama"))
        os.symlink("v0.40.21", os.path.join(carpeta, "actual"))
        res = rec.estado(instalados={"ollama": {"version": "v0.40.21"}}, catalogo={}, politica={})
        fila = _fila(res, "ollama")
        self.assertEqual(fila["estado"], "presente")
        self.assertEqual(fila["instalada"], "v0.40.21")
        self.assertEqual(fila["accion"], "ninguna")
        self.assertFalse(fila["reparable"])
        self.assertEqual(res["resumen"]["presentes"], 1)

    def test_con_actual_presente_y_binario_borrado_es_incompleto_y_se_repara(self):
        carpeta = motores.carpeta("sushi")
        os.makedirs(os.path.join(carpeta, "1.9.2", "sushi-macos-arm64"), exist_ok=True)
        os.symlink("1.9.2", os.path.join(carpeta, "actual"))
        res = rec.estado(instalados={"sushi": {"version": "1.9.2"}}, catalogo={}, politica={})
        fila = _fila(res, "sushi")
        self.assertEqual(fila["estado"], "incompleto")
        self.assertEqual(fila["accion"], "reparar")
        self.assertTrue(fila["reparable"])
        self.assertIsNone(fila["instalada"])

    def test_sin_entrada_en_el_estado_y_sin_modelos_no_se_desea(self):
        res = rec.estado(instalados={}, catalogo={}, politica={})
        for ident in ("sd-cpp", "rapid-mlx"):   # registrados, nunca instalados y sin modelos que los usen
            fila = _fila(res, ident)
            self.assertFalse(fila["deseado"], ident)
            self.assertEqual(fila["accion"], "ninguna", ident)
            self.assertFalse(fila["reparable"], ident)

    def test_sin_red_disponible_es_nulo_error_nulo_y_el_estado_se_lee(self):
        res = rec.estado(instalados=_instalados_deseados(), catalogo={}, politica={})
        self.assertIsNone(res["error"])
        self.assertEqual(res["estado"], "ok")
        for fila in res["motores"]:
            self.assertIsNone(fila["disponible"])   # solo se rellena en preparar o con --con-red
        self.assertEqual(_fila(res, "comfyui")["estado"], "ausente")

    def test_sin_red_ninguna_orden_toca_la_red(self):
        # La reconciliación es de solo lectura; un urllib que lanza no cambia el contrato.
        import urllib.error
        import urllib.request
        with mock.patch.object(urllib.request, "urlopen",
                               side_effect=urllib.error.URLError("sin red")):
            res = rec.estado(instalados=_instalados_deseados(), catalogo={}, politica={})
        self.assertEqual(res["estado"], "ok")
        self.assertIsNone(res["error"])
        self.assertTrue(all(fila["disponible"] is None for fila in res["motores"]))

    def test_sonda_que_no_responde_marca_colgado_en_menos_de_2_s_y_no_escribe_nada(self):
        def sonda(ruta):
            return rec.INACCESIBLE, None

        t0 = time.monotonic()
        res = rec.estado(instalados=_instalados_deseados(), catalogo={}, politica={}, sonda=sonda)
        dt = time.monotonic() - t0
        self.assertLess(dt, 2.0)
        self.assertIsNone(res["error"])
        for fila in res["motores"]:
            self.assertEqual(fila["estado"], "colgado", fila["id"])
            self.assertEqual(fila["confianza"], "colgado", fila["id"])
            self.assertEqual(fila["accion"], "ninguna", fila["id"])
        self.assertEqual(res["resumen"], {"deseados": 12, "presentes": 0, "ausentes": 0, "colgados": 12})
        self.assertFalse(os.path.exists(motores.INSTALADOS))
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_el_contrato_es_versionado_y_las_filas_tienen_su_forma(self):
        res = rec.estado(instalados={}, catalogo={}, politica={})
        self.assertEqual(res["version_contrato"], rec.VERSION_CONTRATO)   # El campo `verificable` sube el contrato a 2
        self.assertEqual(rec.VERSION_CONTRATO, 2)
        self.assertEqual(res["estado"], "ok")
        self.assertIsNone(res["error"])
        self.assertIsInstance(res["consultado"], str)
        for fila in res["motores"]:
            self.assertEqual(set(fila), {"id", "deseado", "estado", "instalada", "disponible",
                                         "reparable", "accion", "motivo", "raiz", "confianza",
                                         "verificable"})  # campo aditivo del actualizador verificable
            self.assertIn(fila["accion"], rec.ACCIONES)

    def test_sin_fuentes_el_contrato_sigue_siendo_solo_lectura(self):
        res = rec.estado()
        self.assertEqual(res["estado"], "ok")
        self.assertIsNone(res["error"])
        self.assertEqual(res["resumen"]["deseados"], 0)
        self.assertTrue(all(not fila["deseado"] for fila in res["motores"]))


class TestCasosNegativos(unittest.TestCase):
    """Casos negativos: estado corrupto, raíces inválidas y enlace fantasma."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_estado_instalados_corrupto_da_error_estado_y_no_escribe_nada(self):
        os.makedirs(os.path.dirname(motores.INSTALADOS), exist_ok=True)
        with open(motores.INSTALADOS, "w", encoding="utf-8") as f:
            f.write("{no-es-json")
        res = rec.estado(catalogo={}, politica={})
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "estado")
        self.assertEqual(res["motores"], [])
        with open(motores.INSTALADOS, encoding="utf-8") as f:
            self.assertEqual(f.read(), "{no-es-json")   # la reconciliación no lo repara ni lo borra
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_raices_invalidas_falla_cerrado_sin_adivinar_el_estado(self):
        with mock.patch.object(rutas, "RAICES_ERROR", "la raíz «runtimes» no puede contener «..»"):
            res = rec.estado(instalados={}, catalogo={}, politica={})
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "estado")
        self.assertEqual(res["motores"], [])

    def test_actual_que_apunta_a_una_carpeta_que_no_existe_es_incompleto_no_presente(self):
        carpeta = motores.carpeta("mflux")
        os.makedirs(carpeta, exist_ok=True)
        os.symlink("v0.24.0-fantasma", os.path.join(carpeta, "actual"))
        res = rec.estado(instalados={"mflux": {"version": "v0.24.0"}}, catalogo={}, politica={})
        fila = _fila(res, "mflux")
        self.assertEqual(fila["estado"], "incompleto")
        self.assertEqual(fila["accion"], "reparar")
        self.assertIsNone(fila["instalada"])

    def test_versiones_propias_no_dependen_del_arbol_del_registro(self):
        os.makedirs(os.path.dirname(motores.INSTALADOS), exist_ok=True)
        with open(motores.INSTALADOS, "w", encoding="utf-8") as f:
            json.dump({"omlx": {"versiones": ["0.8.5"]}}, f)
        self.assertEqual(motores._versiones_propias("omlx"), ["0.8.5"])   # memoria del estado, no del árbol


class TestArbolLegadoOmlx(unittest.TestCase):
    """El árbol legado de oMLX (`omlx/actual → 0.8.6rc1` con `bin/omlx`) cuenta."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omlx-legado-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        raiz = os.path.join(self.tmp, "AI", "runtimes", "omlx")
        _ejecutable(os.path.join(raiz, "0.8.6rc1", "bin", "omlx"))
        os.symlink("0.8.6rc1", os.path.join(raiz, "actual"))
        patch = mock.patch.dict(os.environ, {"HOME": self.tmp})   # «~/AI/runtimes/omlx» → HOME desechable
        patch.start()
        self.addCleanup(patch.stop)
        _raices_vacias()
        _estado_limpio()

    def test_version_instalada_lee_el_arbol_legado(self):
        version = motores.version_instalada("omlx")
        self.assertEqual(version, "0.8.6rc1")
        self.assertNotEqual(version, "omlx")
        self.assertNotEqual(version, None)

    def test_el_contrato_ve_omlx_presente_con_su_version_legada(self):
        res = rec.estado(instalados={"omlx": {"version": "0.8.5"}}, catalogo={}, politica={})
        fila = _fila(res, "omlx")
        self.assertEqual(fila["estado"], "presente")
        self.assertEqual(fila["instalada"], "0.8.6rc1")
        self.assertEqual(fila["accion"], "ninguna")
        self.assertEqual(fila["confianza"], "local")


class TestCliSoloLectura(unittest.TestCase):
    """E2E del CLI: la consulta de solo lectura no crea nada al importar, incluso en un sandbox
    nuevo sin permiso de escritura."""

    def test_el_cli_sale_cero_y_no_crea_nada_en_un_sandbox_nuevo_sin_permiso_de_escritura(self):
        backend = os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(
            os.path.dirname(os.path.abspath(__file__))))
        # El `bin` hermano o padre de la lib según la disposición (repo/borrador o instalada, la del promotor).
        cli = os.path.join(entorno.binarios(backend), "modelos-control")
        sandbox = tempfile.mkdtemp(prefix="cli-readonly-", dir=rutas.NVME_PRUEBAS)
        casa = tempfile.mkdtemp(prefix="cli-home-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)
        self.addCleanup(shutil.rmtree, casa, True)
        os.chmod(sandbox, 0o555)                    # el directorio padre, sin permiso de escritura
        self.addCleanup(os.chmod, sandbox, 0o755)   # LIFO: se restaura antes de borrar
        env = dict(os.environ, GESTOR_PRUEBA=sandbox, GESTOR_LIB=backend, HOME=casa,
                   PYTHONDONTWRITEBYTECODE="1")
        env.pop("GESTOR_PRUEBA_RAIZ", None)
        env.pop("GESTOR_TMP_PRUEBAS", None)
        r = subprocess.run([sys.executable, cli, "motores-reconciliar", "estado", "--json"],
                           capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        contrato = json.loads(r.stdout)
        self.assertEqual(contrato["version_contrato"], rec.VERSION_CONTRATO)   # El contrato sube a 2
        self.assertEqual(contrato["estado"], "ok")
        self.assertIsNone(contrato["error"])
        self.assertIsInstance(contrato["motores"], list)
        self.assertEqual(os.listdir(sandbox), [])   # no se creó nada, ni modelos-locales/

    def test_subverbo_desconocido_usa_la_version_actual_del_contrato(self):
        backend = os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(
            os.path.dirname(os.path.abspath(__file__))))
        cli = os.path.join(entorno.binarios(backend), "modelos-control")
        r = subprocess.run(
            [sys.executable, cli, "motores-reconciliar", "desconocido", "--json"],
            capture_output=True, text=True, env=dict(os.environ, GESTOR_LIB=backend), timeout=60,
        )
        self.assertEqual(r.returncode, 1, r.stderr[-2000:])
        salida = json.loads(r.stdout)
        self.assertEqual(salida["version_contrato"], rec.VERSION_CONTRATO)
        self.assertEqual(salida["error"]["codigo"], "entrada")

    def test_cli_rechaza_modo_automatico_externo_sin_consultar_ni_instalar(self):
        import runpy

        _raices_vacias()
        _estado_limpio()
        _sembrar(_deseado("sushi"))
        backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        cli = os.path.join(backend, "bin", "modelos-control")
        origenes, instalaciones = [], []

        def instalar(*args, **kwargs):
            instalaciones.append((args, kwargs))
            raise RuntimeError("la ruta automática no debe ejecutarse desde el JSON")

        entrada = json.dumps({"motor": "sushi", "modo": "automatico"})
        stdout = io.StringIO()
        argv = [cli, "motores-reconciliar", "aplicar", "--json-stdin"]
        with mock.patch.object(sys, "argv", argv), mock.patch.object(sys, "stdin", io.StringIO(entrada)), \
                mock.patch.object(sys, "stdout", stdout), \
                mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
                parches_motores.parchear(motores, "ultima_version",
                                  lambda i: origenes.append(i) or {"version": "v-test", "asset": "a.zip",
                                                                  "url": "", "sha256": SHA_U52, "tam": 0}), \
                parches_motores.parchear(motores, "instalar", instalar), \
                mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            with self.assertRaises(SystemExit) as salida:
                runpy.run_path(cli, run_name="__main__")

        self.assertEqual(salida.exception.code, 1)
        contrato = json.loads(stdout.getvalue())
        self.assertEqual(contrato["error"]["codigo"], "entrada")
        self.assertEqual(origenes, [])
        self.assertEqual(instalaciones, [])

# ── Preparar, aplicar, guardas y la tabla de averías ────────────────────────

SHA_U52 = "a" * 64
CATALOGO_SD = {
    "sd-cpp": {
        "nombre": "stable-diffusion.cpp", "gestion": "registro", "binario": "sd-server",
        "origen": {"tipo": "github-release", "repo": "leejet/stable-diffusion.cpp",
                   "asset": "^sd-master-[0-9a-f]{7}-arm64\\.zip$"},
    },
}


def _sembrar(instalados: dict) -> None:
    """Escribe la memoria de motores instalados (los deseados) en el sandbox."""
    os.makedirs(os.path.dirname(motores.INSTALADOS), exist_ok=True)
    with open(motores.INSTALADOS, "w", encoding="utf-8") as f:
        json.dump(instalados, f, ensure_ascii=False)


def _deseado(*idents, prueba: bool = False, version: str = "alguna") -> dict:
    res = {}
    for ident in idents:
        entrada = {"version": version, "versiones": []}
        if prueba:
            entrada["prueba"] = "ok"      # funcionó antes: un fallo nuevo es de la versión
        res[ident] = entrada
    return res


def _confirmado(datos: dict) -> dict:
    """datos con la confirmación firmada de `motor.instalar` ligada a su huella."""
    from gestor_modelos import instalar_motor
    huella = instalar_motor.huella(datos)
    if not firmas.estado().get("registrada"):
        _firma_clave.limpiar_estado(firmas, rutas)
        _firma_clave.registrar(firmas, _CLAVE_FIRMA_PRUEBA)
    return {**datos, "confirmacion": _firma_clave.confirmacion(
        firmas, _CLAVE_FIRMA_PRUEBA, "motor.instalar", huella
    )}


def _zip_sd() -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        info = zipfile.ZipInfo("sd-server")
        info.external_attr = 0o755 << 16
        z.writestr(info, "#!/bin/sh\necho 'Usage: ./sd-server [options]'\n")
    return buf.getvalue()


class _ServidorSD(http.server.BaseHTTPRequestHandler):
    datos = b""

    def log_message(self, *a):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", str(len(self.datos)))
        self.end_headers()
        self.wfile.write(self.datos)


class InstaladorFiel:
    """Doble de `motores.instalar` que sí recrea el árbol: etapa `.incoming`, versión, binario,
    `principal`, «actual» (+ «anterior») y la memoria del estado. Si el humo falla, retira la etapa
    y (con `marcar_mala`) anota la versión como mala, sin tocar «actual»."""

    def __init__(self, fallo=False):
        self.fallo, self.llamadas = fallo, []

    def __call__(self, ident, probar, version=None, al_progreso=None, marcar_mala=False):
        self.llamadas.append((ident, marcar_mala))
        version = (version or {}).get("version") or "v-test"
        base = motores.carpeta(ident)
        etapa = os.path.join(base, version + ".incoming")
        shutil.rmtree(etapa, ignore_errors=True)
        os.makedirs(etapa, exist_ok=True)
        entrada = motores.registro().get(ident) or {}
        binario, principal = entrada.get("binario") or "bin", entrada.get("principal")
        ruta_bin = os.path.join(etapa, binario)
        os.makedirs(os.path.dirname(ruta_bin), exist_ok=True)
        with open(ruta_bin, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ruta_bin, 0o755)
        if principal:
            ruta_principal = os.path.join(etapa, principal)
            os.makedirs(os.path.dirname(ruta_principal), exist_ok=True)
            with open(ruta_principal, "w", encoding="utf-8") as f:
                f.write("# placeholder\n")
        estado, detalle = probar(ruta_bin)
        if estado != "ok" or self.fallo:
            shutil.rmtree(etapa, ignore_errors=True)
            if marcar_mala:
                motores._anotar_malo(ident, version)
            raise motores.SinMotor(detalle or "la prueba no pasó")
        os.replace(etapa, os.path.join(base, version))
        actual = os.path.join(base, "actual")
        if os.path.islink(actual) and os.readlink(actual) != version:
            anterior_tmp = os.path.join(base, ".anterior.tmp")
            if os.path.lexists(anterior_tmp):
                os.unlink(anterior_tmp)
            os.symlink(os.readlink(actual), anterior_tmp)
            os.replace(anterior_tmp, os.path.join(base, "anterior"))
        tmp = os.path.join(base, ".actual.tmp")
        if os.path.lexists(tmp):
            os.unlink(tmp)
        os.symlink(version, tmp)
        os.replace(tmp, actual)
        inst = motores.util.leer_json(motores.INSTALADOS, {}) or {}
        previas = [v for v in ((inst.get(ident) or {}).get("versiones") or []) if v != version] + [version]
        inst[ident] = {**(inst.get(ident) or {}), "version": version, "prueba": detalle, "versiones": previas}
        motores.util.guardar_json(motores.INSTALADOS, inst)
        return {"version": version, "ruta": os.path.join(base, "actual", binario), "detalle": detalle}


class MotoresDoble:
    """Doble del módulo `motores` sólo para la llamada de instalación (la reposición la hace el instalador)."""

    Aplazada = motores.Aplazada

    def __init__(self, instalador):
        self._inst = instalador

    def instalar(self, ident, probar, version=None, al_progreso=None, marcar_mala=False):
        return self._inst(ident, probar, version, al_progreso=al_progreso, marcar_mala=marcar_mala)


class Procesos:
    def __init__(self, inicio=777):
        self.inicio_valor, self.visto = inicio, []

    def inicio(self, pid):
        self.visto.append(pid)
        return self.inicio_valor


class Turno:
    def __init__(self, estado="ok", detalle="prueba real en turno separado"):
        self.estado, self.detalle, self.llamadas = estado, detalle, []

    def __call__(self, ident, binario):
        self.llamadas.append((ident, binario))
        return self.estado, self.detalle


class TestPrepararU52(unittest.TestCase):
    """La propuesta de `motor instalar` con huella y el fallo de red reintentable."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()
        _sembrar(_deseado("sd-cpp"))

    def test_preparar_devuelve_la_propuesta_b9_con_huella_y_destino(self):
        res = rec.preparar(
            {"motor": "sd-cpp"},
            fuente=lambda i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                              "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                              "sha256": SHA_U52, "tam": 1024},
            catalogo=CATALOGO_SD)
        self.assertEqual(res["estado"], "preparado")
        self.assertEqual(len(res["confirmacion"]["huella"]), 64)
        self.assertEqual(res["sha256_esperado"], SHA_U52)
        self.assertTrue(res["destino"]["ruta"].startswith(rutas.RUNTIMES))
        self.assertTrue(res["red"]["usa"])          # red explícita: preparar es la vía que la usa
        self.assertFalse(res["confirmacion"]["confirmado"])

    def test_sin_red_da_red_temporal_reintentable_y_no_escribe_nada(self):
        import urllib.error

        def fuente_rota(i):
            raise urllib.error.URLError("sin red")

        res = rec.preparar({"motor": "sd-cpp"}, fuente=fuente_rota, catalogo=CATALOGO_SD)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "red_temporal")
        self.assertFalse(os.path.exists(os.path.join(rutas.RUNTIMES, "sd-cpp", "actual")))
        self.assertIsNone(motores.version_instalada("sd-cpp"))
        self.assertFalse(os.path.exists(motores.MALOS))


class TestGuardasU52(unittest.TestCase):
    """La tabla de averías: volumen colgado, motor ocupado, espacio insuficiente y confirmación."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()
        _sembrar(_deseado("comfyui"))

    def _aplicar_con_firma_valida(self, datos, **opciones):
        with mock.patch.object(rec, "_firma_o_error", return_value=None):
            return rec.aplicar(datos, **opciones)

    def test_volumen_colido_devuelve_colgado_en_menos_de_2_s_y_no_escribe_nada(self):
        def sonda(ruta):
            return rec.INACCESIBLE if str(ruta).startswith(rutas.RUNTIMES) else rec.EXISTE

        t0 = time.monotonic()
        res = self._aplicar_con_firma_valida({"motor": "comfyui"}, sonda=sonda, ocupado=lambda i: False,
                                             espacio=lambda r: 10 ** 12)
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertEqual(res["estado"], "colgado")
        self.assertFalse(os.path.exists(motores.MALOS))
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])

    def test_motor_ocupado_aplaza_y_no_escribe_nada(self):
        res = self._aplicar_con_firma_valida({"motor": "comfyui"}, ocupado=lambda i: True,
                                             espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "aplazado")
        self.assertFalse(os.path.exists(motores.MALOS))
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])

    def test_espacio_insuficiente_da_espacio_y_no_descarga_nada(self):
        res = self._aplicar_con_firma_valida({"motor": "comfyui"}, ocupado=lambda i: False,
                                             espacio=lambda r: 1 << 30)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_el_sistema_bajo_su_umbral_para_aunque_la_raiz_holgada(self):
        """La guarda del sistema (< 150 GiB) se ejerce por su cuenta (la mutación debe caer en ella):
        con la raíz holgada, el motivo sigue siendo el disco del sistema."""
        def espacio(ruta):
            return 149 * rec.GIB if ruta == "/" else 500 * rec.GIB

        res = self._aplicar_con_firma_valida({"motor": "comfyui"}, ocupado=lambda i: False, espacio=espacio)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertIn("sistema", res["error"]["mensaje"])
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_la_raiz_bajo_el_minimo_para_aunque_el_sistema_holgada(self):
        """La guarda de la raíz (mínimo 50 GiB) se ejerce por su cuenta (la mutación debe caer en ella)."""
        def espacio(ruta):
            return 500 * rec.GIB if ruta == "/" else 49 * rec.GIB

        res = self._aplicar_con_firma_valida({"motor": "comfyui"}, ocupado=lambda i: False, espacio=espacio)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertIn("raíz", res["error"]["mensaje"])
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_un_artefacto_grande_fija_el_minimo_de_la_raiz(self):
        """Con `bytes_artefacto`, el mínimo de la raíz es el tamaño del artefacto más el margen (10 GiB),
        no solo el suelo de 50 GiB: una raíz que pasa el suelo falla con un artefacto grande."""
        def espacio(ruta):
            return 500 * rec.GIB if ruta == "/" else 105 * rec.GIB

        res = self._aplicar_con_firma_valida({"motor": "comfyui", "bytes_artefacto": 100 * rec.GIB},
                                             ocupado=lambda i: False, espacio=espacio)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertIn("118,1 GB", res["error"]["mensaje"])
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])

    def test_con_la_raiz_justa_el_artefacto_grande_no_para_por_espacio(self):
        """Límite: la raíz con exactamente el artefacto más el margen pasa la guarda y la instalación sigue."""
        _sembrar(_deseado("sushi"))

        def espacio(ruta):
            return 500 * rec.GIB if ruta == "/" else 110 * rec.GIB

        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sushi", "bytes_artefacto": 100 * rec.GIB},
                              fuente=lambda i: {"version": "v-test", "asset": "a.zip", "url": "",
                                                "sha256": SHA_U52, "tam": 0},
                              motores_mod=MotoresDoble(inst), ocupado=lambda i: False, espacio=espacio)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual([c[0] for c in inst.llamadas], ["sushi"])

    def test_confirmacion_no_firmada_da_firma_y_no_escribe_nada(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0", "sha256_esperado": SHA_U52,
                 "confirmacion": {"confirmado": True, "huella": ""}}
        datos["confirmacion"]["huella"] = instalar_motor.huella(datos)
        with mock.patch("gestor_modelos.firmas.verificar",
                        return_value={"codigo": "firma", "mensaje": "firma no válida"}), \
             parches_motores.parchear(motores, "version_exacta", return_value={"version": "v0.47.0", "sha256": SHA_U52}):
            res = rec.aplicar(datos, ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])
        self.assertFalse(os.path.exists(motores.MALOS))

    def test_confirmacion_de_otra_propuesta_se_rechaza(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0", "sha256_esperado": SHA_U52,
                 "confirmacion": {"confirmado": True, "huella": "0" * 64}}
        self.assertNotEqual(datos["confirmacion"]["huella"], instalar_motor.huella(datos))
        res = rec.aplicar(datos, ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")   # Confirmación ajena → «firma»
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])


class TestSeleccionU52(unittest.TestCase):
    """marcar_mala: una sola instalación por pasada y el humo fallido siempre veta la versión."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def _aplicar(self, instalados, instalador):
        _sembrar(instalados)
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            return _aplicar_automatico({"modo": "automatico"}, motores_mod=MotoresDoble(instalador),
                               fuente=lambda i: {"version": "v-test", "asset": "a.zip", "url": "",
                                                 "sha256": SHA_U52, "tam": 0},
                               ocupado=lambda i: False, espacio=lambda r: 10 ** 12)

    def test_dos_ausentes_solo_se_instala_el_primero_de_orden(self):
        _sembrar(_deseado("sushi", "mflux", prueba=True))
        antes = rec.estado()["resumen"]["ausentes"]
        inst = InstaladorFiel()
        res = self._aplicar(_deseado("sushi", "mflux", prueba=True), inst)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual([c[0] for c in inst.llamadas], ["sushi"])   # el primero de ORDEN_RESTAURACION
        self.assertEqual(res["resumen"]["ausentes"], antes - 1)
        self.assertEqual(motores.version_instalada("mflux"), None)   # el segundo sigue ausente

    def test_primera_instalacion_sin_prueba_previa_marca_la_version_mala(self):
        inst = InstaladorFiel(fallo=True)
        res = self._aplicar(_deseado("sushi"), inst)   # sin «prueba» previa: primera instalación
        self.assertEqual(res["estado"], "error")
        self.assertEqual(inst.llamadas[0][1], True)    # el humo fallido se veta también en primera instalación
        self.assertIn("v-test", _vetadas("sushi"))

    def test_con_prueba_previa_el_fallo_se_anota_como_malo(self):
        inst = InstaladorFiel(fallo=True)
        res = self._aplicar(_deseado("sushi", prueba=True), inst)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(inst.llamadas[0][1], True)    # marcar_mala=True
        self.assertIn("v-test", _vetadas("sushi"))

    def test_si_todos_los_candidatos_se_saltan_por_espacio_el_error_final_es_espacio(self):
        _sembrar(_deseado("sushi", "mflux"))
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)):
            res = _aplicar_automatico({"modo": "automatico"},
                              fuente=lambda i: {"version": "v-test", "asset": "a.zip", "url": "",
                                                "sha256": SHA_U52, "tam": 1},
                              ocupado=lambda i: False, espacio=lambda r: 1 << 30)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertEqual([x["estado"] for x in res["saltados"]], ["espacio", "espacio"])

class TestInstalacionRealU52(unittest.TestCase):
    """La vía real: instalación por etapas con humo, sin red externa."""

    @classmethod
    def setUpClass(cls):
        cls.datos_zip = _zip_sd()
        cls.sha = hashlib.sha256(cls.datos_zip).hexdigest()
        _ServidorSD.datos = cls.datos_zip
        cls.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _ServidorSD)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.srv.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.srv.server_close()

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def _version(self, version):
        return {"version": version, "asset": f"sd-master-{version}-arm64.zip",
                "url": f"{self.base}/sd.zip", "sha256": self.sha, "tam": len(self.datos_zip)}

    def _fuente(self, i):
        return self._version("master-abc1234")

    def _version_fijada(self) -> str:
        """La compilación comprobada de sd-cpp, leída del registro para no quedarse anticuada."""
        origen = (motores.registro().get("sd-cpp") or {}).get("origen") or {}
        fijada = str(origen.get("ultima_verificada") or "")
        self.assertTrue(fijada, "sd-cpp debería declarar ultima_verificada en el registro")
        return fijada

    def _fuente_fijada(self, i):
        return self._version(self._version_fijada())

    def test_aplicar_manual_recrea_actual_y_la_version_se_ve(self):
        _sembrar(_deseado("sd-cpp"))
        # La propuesta exige un origen oficial (github.com); el instalador es un doble que no descarga.
        fuente_gh = lambda i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                               "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                               "sha256": SHA_U52, "tam": 1024}
        prop = rec.preparar({"motor": "sd-cpp"}, fuente=fuente_gh, catalogo=CATALOGO_SD)
        self.assertEqual(prop["estado"], "preparado")
        from gestor_modelos import instalar_motor
        datos = _confirmado(prop)
        res = rec.aplicar(datos, instalador=InstaladorFiel(), turno=Turno(), procesos=Procesos(),
                          pid=4242, version_actual=lambda: None, fuente=fuente_gh,
                          catalogo=CATALOGO_SD, ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["pasada"]["estado"], "completado")
        self.assertEqual(motores.version_instalada("sd-cpp"), "master-abc1234")
        self.assertTrue(os.path.isfile(os.path.join(motores.carpeta("sd-cpp"), "actual", "sd-server")))

    def test_humo_fallido_manual_sin_anterior_no_condena_la_version(self):
        _sembrar(_deseado("sd-cpp"))
        fuente_gh = lambda i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                               "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                               "sha256": SHA_U52, "tam": 1024}
        prop = rec.preparar({"motor": "sd-cpp"}, fuente=fuente_gh, catalogo=CATALOGO_SD)
        from gestor_modelos import instalar_motor
        datos = _confirmado(prop)
        llamadas = []

        def instalar(ident, probar, version=None, *, al_progreso=None, marcar_mala=False, veto_aceptado=None):
            llamadas.append((ident, marcar_mala))
            estado, detalle = probar("ruta-binario-prueba")
            self.assertEqual(estado, "error")
            raise motores.SinMotor(detalle)

        with parches_motores.parchear(motores, "instalar", side_effect=instalar), \
             mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("error", "humo fallido")):
            res = rec.aplicar(datos, turno=Turno(), procesos=Procesos(), pid=4242,
                              version_actual=lambda: None, fuente=fuente_gh, catalogo=CATALOGO_SD,
                              ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(llamadas, [("sd-cpp", False)])

    def test_aplicar_manual_sin_red_es_reintentable_y_no_escribe(self):
        import urllib.error

        _sembrar(_deseado("sd-cpp"))
        fuente_ok = lambda i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                               "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                               "sha256": SHA_U52, "tam": 1024}
        prop = rec.preparar({"motor": "sd-cpp"}, fuente=fuente_ok, catalogo=CATALOGO_SD)
        from gestor_modelos import instalar_motor
        datos = _confirmado(prop)
        instalaciones = []

        def fuente_sin_red(*args):
            raise urllib.error.URLError("sin red")

        res = rec.aplicar(datos, instalador=lambda *a, **k: instalaciones.append(a),
                          fuente=fuente_sin_red, catalogo=CATALOGO_SD,
                          ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "red_temporal")
        self.assertEqual(instalaciones, [])
        self.assertIsNone(motores.version_instalada("sd-cpp"))
        self.assertFalse(os.path.exists(motores.MALOS))
        self.assertFalse(os.path.exists(os.path.join(motores.carpeta("sd-cpp"), "actual")))

    def test_humo_fallido_sin_version_anterior_da_ausente_y_version_mala(self):
        _sembrar(_deseado("sd-cpp"))   # sin versión anterior ni prueba previa
        fijada = self._version_fijada()   # el registro congela sd-cpp: la versión mala es la fijada
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("fallo", "no generó")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sd-cpp"}, fuente=self._fuente_fijada,
                              ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertIn(fijada, _vetadas("sd-cpp"))
        self.assertIsNone(motores.version_instalada("sd-cpp"))
        self.assertFalse(res["pasada"]["rollback"]["disponible"])
        base = motores.carpeta("sd-cpp")
        restos = [e for e in os.listdir(base)] if os.path.isdir(base) else []
        self.assertEqual([e for e in restos if e.endswith(".incoming")], [])

    def test_humo_fallido_con_version_anterior_deja_la_anterior_activa(self):
        _sembrar(_deseado("sd-cpp", prueba=True, version="v-anterior"))
        fijada = self._version_fijada()
        base = motores.carpeta("sd-cpp")
        prev = os.path.join(base, "v-anterior", "sd-server")
        os.makedirs(os.path.dirname(prev), exist_ok=True)
        with open(prev, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(prev, 0o755)
        _origen.escribir(os.path.join(base, "v-anterior"))
        os.symlink("v-anterior", os.path.join(base, "actual"))
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("fallo", "no generó")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sd-cpp"}, fuente=self._fuente_fijada,
                              ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(motores.version_instalada("sd-cpp"), "v-anterior")   # sigue en la anterior
        self.assertIn(fijada, _vetadas("sd-cpp"))
        self.assertFalse(os.path.exists(os.path.join(base, fijada + ".incoming")))
        self.assertTrue(res["pasada"]["rollback"]["disponible"])


class TestRehabilitarProbarU52(unittest.TestCase):
    """rehabilitar/probar delegan en la interfaz pública de vetos
    (rehabilitar_version/reprobar_version) y, como escriben, exigen la confirmación firmada."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_rehabilitar_usa_la_interfaz_publica_de_u7(self):
        llamadas = []
        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")

        class MotoresU7:
            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                llamadas.append((ident, version, motivo))
                return {"version": version, "rehabilitada": True}

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None):
            res = rec.rehabilitar(_confirmado({"motor": "comfyui", "version": "v0.47.0",
                                               "motivo": "pasa el humo"}),
                                  motores_mod=MotoresU7(), ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(llamadas, [("comfyui", "v0.47.0", "pasa el humo")])
        self.assertTrue(res["rehabilitada"]["rehabilitada"])

    def test_probar_y_rehabilitar_sondean_raiz_inaccesible_antes_de_exists_o_disk_usage(self):
        from gestor_modelos import firmas

        raiz = motores.carpeta("comfyui")
        exists_original = os.path.exists
        disk_original = shutil.disk_usage
        accesos_raiz = []

        def exists_sondeado(ruta):
            if os.fspath(ruta) == raiz:
                accesos_raiz.append(("exists", raiz))
            return exists_original(ruta)

        def disk_sondeado(ruta):
            if os.fspath(ruta) == raiz:
                accesos_raiz.append(("disk_usage", raiz))
            return disk_original(ruta)

        class MotoresU7:
            def version_exacta(self, *args, **kwargs):
                raise AssertionError("no consultar origen con la raíz inaccesible")

            def rehabilitar_version(self, *args, **kwargs):
                raise AssertionError("no se debe quitar el veto con la raíz inaccesible")

            def reprobar_version(self, *args, **kwargs):
                raise AssertionError("no se debe probar con la raíz inaccesible")

        inicio = time.monotonic()
        for nombre, llamada in (
            ("probar", lambda: rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                                           motores_mod=MotoresU7(), sonda=lambda r: (rec.INACCESIBLE, None))),
            ("rehabilitar", lambda: rec.rehabilitar(
                _confirmado({"motor": "comfyui", "version": "v0.47.0"}), motores_mod=MotoresU7(),
                sonda=lambda r: (rec.INACCESIBLE, None))),
        ):
            with self.subTest(operacion=nombre), mock.patch.object(firmas, "verificar", return_value=None), \
                 mock.patch("os.path.exists", side_effect=exists_sondeado), \
                 mock.patch("shutil.disk_usage", side_effect=disk_sondeado):
                res = llamada()
                self.assertEqual(res["estado"], "colgado")
        self.assertLess(time.monotonic() - inicio, 2.0)
        self.assertEqual(accesos_raiz, [])

    def test_rehabilitar_sin_la_interfaz_u7_falla_claro(self):
        class SinU7:
            pass

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None):
            res = rec.rehabilitar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                                  motores_mod=SinU7(), ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "orden")

    def test_probar_sin_la_interfaz_u7_falla_claro(self):
        """`probar` sin la API de vetos también devuelve el error `orden` claro."""
        class SinU7:
            pass

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                             motores_mod=SinU7(), ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "orden")
        self.assertIn("no está disponible en esta versión de Brida", res["error"]["mensaje"])

    def test_probar_usa_la_reprueba_de_u7(self):
        llamadas = []
        info_oficial = {"version": "v0.47.0", "url": "https://example.invalid/release.zip",
                        "sha256": SHA_U52, "tam": 1}

        class MotoresU7:
            def version_exacta(self, ident, version):
                llamadas.append(("version", ident, version))
                return info_oficial

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                llamadas.append(("probar", ident, version, info))
                return {"version": version, "rehabilitada": True, "detalle": "ok"}

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
             parches_motores.parchear(motores, "version_exacta", side_effect=AssertionError("no usar el global")), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                             motores_mod=MotoresU7(), ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(llamadas, [("version", "comfyui", "v0.47.0"),
                                    ("probar", "comfyui", "v0.47.0", info_oficial)])
        self.assertTrue(res["probada"]["rehabilitada"])

    def test_probar_sin_version_o_motor_da_entrada(self):
        res = rec.probar({"motor": "comfyui"}, motores_mod=motores)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "entrada")

    def test_rehabilitar_sin_firma_valida_no_escribe_nada(self):
        """Sin confirmación firmada válida, `rehabilitar` devuelve el motivo y no toca la interfaz
        de vetos ni el estado."""
        llamadas = []

        class MotoresU7:
            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                llamadas.append((ident, version))
                return {"rehabilitada": True}

        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
        vetos_antes = Path(motores.MALOS).read_bytes()

        with mock.patch("gestor_modelos.firmas.verificar",
                        return_value={"codigo": "firma", "mensaje": "firma no válida"}):
            res = rec.rehabilitar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                                  motores_mod=MotoresU7(), ocupado=lambda _i: False,
                                  espacio=lambda _r: 10**12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(llamadas, [])
        self.assertEqual(Path(motores.MALOS).read_bytes(), vetos_antes)
        res = rec.rehabilitar({"motor": "comfyui", "version": "v0.47.0"}, motores_mod=MotoresU7(),
                              ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")   # sin confirmación alguna
        self.assertEqual(llamadas, [])

    def test_probar_sin_firma_valida_no_escribe_nada(self):
        """Sin confirmación firmada válida, `probar` devuelve el motivo y no toca la interfaz
        de vetos ni el estado."""
        llamadas = []

        class MotoresU7:
            def version_exacta(self, ident, version):
                return {"version": version, "tam": 1, "sha256": SHA_U52,
                        "url": "https://example.invalid/release.zip"}

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                llamadas.append((ident, version))
                return {"rehabilitada": True}

        with mock.patch("gestor_modelos.firmas.verificar",
                        return_value={"codigo": "firma", "mensaje": "firma no válida"}):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                             motores_mod=MotoresU7(), ocupado=lambda _i: False,
                             espacio=lambda _r: 10**12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(llamadas, [])
        res = rec.probar({"motor": "comfyui", "version": "v0.47.0"}, motores_mod=MotoresU7(),
                         ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")   # sin confirmación alguna
        self.assertEqual(llamadas, [])

    def test_ataque_probar_no_se_ejecuta_si_motor_ocupado(self):
        """`probar` pasa por la guarda de instalación; con el motor ocupado no llama a los vetos."""
        llamadas = []

        class MotoresU7:
            def version_exacta(self, ident, version):
                consulta.append((ident, version))
                if (ident, version) != ("comfyui", "v0.47.0"):
                    raise AssertionError("acceso a origen sin doble")
                return {"version": version, "tam": 1}

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True, "detalle": "ok"}

        from gestor_modelos import generar
        consulta = []

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
             mock.patch.object(generar, "motor_ocupado", lambda i: True), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                             motores_mod=MotoresU7())
        self.assertEqual(consulta, [("comfyui", "v0.47.0")])
        self.assertEqual(res["estado"], "aplazado")
        self.assertEqual(res["motivo"], rec.MOTIVO_APLAZADO)
        self.assertEqual(llamadas, [])                      # No se llamó a los vetos: el motor está
                                                            # ocupado

    def test_ataque_probar_no_se_ejecuta_sin_espacio(self):
        """`probar` pasa por la guarda de instalación; sin espacio no llama a los vetos."""
        llamadas = []

        class MotoresU7:
            def version_exacta(self, ident, version):
                consulta.append((ident, version))
                if (ident, version) != ("comfyui", "v0.47.0"):
                    raise AssertionError("acceso a origen sin doble")
                return {"version": version, "tam": 100 * 1024 ** 3}

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True, "detalle": "ok"}

        from gestor_modelos import generar, humo_motores
        consulta = []

        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
             mock.patch.object(generar, "motor_ocupado", lambda i: False), \
             mock.patch.object(humo_motores, "_hay_sitio", lambda: (True, "")), \
             mock.patch.object(rec, "_espacio_suficiente",
                               lambda r, t, e, **_k: (False, "la raíz de runtimes tiene menos de 50 GB libres")), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v0.47.0"}),
                             motores_mod=MotoresU7())
        self.assertEqual(consulta, [("comfyui", "v0.47.0")])
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertEqual(llamadas, [])                      # No se llamó a los vetos: no hay espacio


class TestAutorizacionYUnaInstalacionU52(unittest.TestCase):
    """La pasada desatendida autoriza cada elemento, comparte el candado y no encadena instalaciones."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()
        _sembrar(_deseado("sushi", "mflux", prueba=True))

    def _automatico(self, instalador=None, **extra):
        datos = {"modo": "automatico", **extra}
        with mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            return _aplicar_automatico(datos, motores_mod=MotoresDoble(instalador or InstaladorFiel()),
                               fuente=lambda i: {"version": "v-test", "asset": "a.zip", "url": "",
                                                 "sha256": SHA_U52, "tam": 0},
                               ocupado=lambda i: False, espacio=lambda r: 10 ** 12)

    def test_actualizacion_no_autorizada_se_omite_sin_instalar(self):
        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (False, "falta la política firmada")):
            res = self._automatico(inst)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(inst.llamadas, [])                       # no se instaló nada
        self.assertEqual(motores.version_instalada("sushi"), None)

    def test_una_actualizacion_instalada_no_deja_paso_a_la_restauracion(self):
        """Decisión 2: si el bucle instaló algo, `aplicar` no se ejecuta en esa pasada (una sola instalación)."""
        pasadas, restauraciones = self._pasada_espia(1)
        self.assertEqual((pasadas, restauraciones), ([1], []))     # el bucle sí; la restauración no

    def test_si_el_bucle_no_instalo_nada_la_restauracion_tiene_su_turno(self):
        pasadas, restauraciones = self._pasada_espia(0)
        self.assertEqual((pasadas, restauraciones), ([1], [1]))

    def _pasada_espia(self, instalaciones):
        """Ejecuta `main()` del registro con dobles: devuelve ([pasadas], [restauraciones])."""
        registro = _cargar_script()
        pasadas, restauraciones = [], []
        registro._pasada = lambda: pasadas.append(1) or instalaciones
        registro._reconciliar_ausentes = lambda: restauraciones.append(1)
        self.assertEqual(registro.main(), 0)                       # candado libre: corre una pasada
        return pasadas, restauraciones

    def test_aplicar_manual_en_curso_bloquea_la_pasada(self):
        import fcntl

        ruta = rec.ruta_candado()
        os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
        with open(ruta, "a") as fh:                                # un aplicar manual retiene el candado
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
            inst = InstaladorFiel()
            with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)):
                res = self._automatico(inst)
        self.assertEqual(res["estado"], "aplazado")
        self.assertEqual(res["motivo"], rec.MOTIVO_OCUPADO_PASADA)
        self.assertEqual(inst.llamadas, [])
        self.assertEqual(os.listdir(rutas.RUNTIMES), [])

    def test_el_candado_cuelga_del_sandbox_aislado_nunca_del_home(self):
        """Bajo `GESTOR_PRUEBA` el candado cuelga del sandbox aislado (como el resto del estado), no del
        HOME; una prueba nunca escribe fuera del sandbox ni en el HOME real."""
        import gestor_modelos.rutas as rutas_mod
        ruta = rec.ruta_candado()
        self.assertTrue(rutas_mod.PRUEBA, "esta prueba corre bajo GESTOR_PRUEBA")
        real = os.path.realpath(ruta)
        self.assertTrue(real.startswith(os.path.realpath(rutas_mod.PRUEBA) + os.sep),
                        f"el candado {ruta} debe colgar de GESTOR_PRUEBA")
        self.assertFalse(real.startswith(os.path.realpath(rutas_mod.H) + os.sep),
                         "el candado no debe colgar del HOME (ni aislado ni real)")

    def test_ataque_restauracion_en_main_con_candado_de_la_pasada(self):
        """`main()` retiene el candado de la pasada y la restauración de ausentes pasa `YA_EN_LA_PASADA` en vez
        de rebloquearlo. Sin esa marca, `aplicar` rebloquea el candado que la pasada ya retiene, se aplaza
        con «ya hay una pasada…» y el ausente nunca se restaura."""
        _sembrar(_deseado("comfyui"))
        registro = _cargar_script()
        llamadas = []

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        # `ausentes_necesarios` no ve a comfyui (el bucle no lo lanza); `_primer_restaurable` sí lo restaura.
        with _dobles_de_pasada(instalar, {}, ausentes=(),
                               registro={"comfyui": {"gestion": "registro", "nombre": "ComfyUI",
                                                    "humo": "sd-server",
                                                    "origen": {"tipo": "github-release",
                                                               "repo": "comfyui/comfyui", "asset": "comfy.zip"}}}), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            self.assertEqual(registro.main(), 0)
        self.assertEqual(llamadas, ["comfyui"])      # el ausente se restauró pese al candado ya tomado

    def test_la_pasada_solo_instala_un_motor_actualizado(self):
        registro = _cargar_script()
        llamadas = []

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        with _dobles_de_pasada(instalar, {"m1": "1.0", "m2": "1.0"}):
            self.assertEqual(registro._pasada(), 1)
        self.assertEqual(llamadas, ["m1"])

    def test_el_bucle_omite_sin_autorizacion_y_no_encadena(self):
        """La puerta del bucle: sin autorización por elemento no se instala nada y la pasada queda libre."""
        registro = _cargar_script()
        llamadas = []

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        with _dobles_de_pasada(instalar, {"m1": "1.0", "m2": "1.0"},
                               autorizado=(False, "falta la política firmada")):
            self.assertEqual(registro._pasada(), 0)   # nada lanzado: la restauración tendría su turno
        self.assertEqual(llamadas, [])

    def test_un_fallo_no_encadena_ni_retiene_a_los_demas(self):
        """Tras un fallo, la pasada no instala nada más. En la siguiente, la versión que falló espera y deja su
        turno a los demás: un motor que falla siempre no retiene al resto ni a los ausentes."""
        registro = _cargar_script()
        instaladas = {"m1": "1.0", "m2": "1.0"}       # el canal ofrece 2.0 a los dos
        llamadas, restauraciones = [], []
        m1_pasa = [False]                             # más tarde, m1 pasa el humo

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            if ident == "m1" and not m1_pasa[0]:
                raise RuntimeError("el humo no pasó")
            instaladas[ident] = "2.0"
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        registro._reconciliar_ausentes = lambda: restauraciones.append(1)
        anotar = registro.motores_prueba.anotar_estado    # el real: la espera vive en el estado
        with _dobles_de_pasada(instalar, instaladas), \
             mock.patch.object(registro.motores_prueba, "anotar_estado", anotar), \
             mock.patch.object(registro.motores_prueba, "ESTADO", os.path.join(tempfile.mkdtemp(), "estado.json")):
            self.assertEqual(registro.main(), 0)                 # pasada 1: m1 falla…
            self.assertEqual(llamadas, ["m1"])                   # …y no encadena m2 ni la restauración
            self.assertEqual(registro.main(), 0)                 # pasada 2: m1 espera y m2 tiene su turno
            self.assertEqual(llamadas, ["m1", "m2"])
            self.assertEqual(restauraciones, [])                 # una sola instalación por pasada
            self.assertEqual(registro.main(), 0)                 # pasada 3: nada que instalar; los ausentes, sí
            self.assertEqual((llamadas, restauraciones), (["m1", "m2"], [1]))
            m1_pasa[0] = True
            with mock.patch.object(registro.motores_prueba, "ESPERA_TRAS_FALLO_S", 0):
                self.assertEqual(registro.main(), 0)             # vencida la espera, m1 se reintenta y pasa
            self.assertEqual((llamadas, restauraciones), (["m1", "m2", "m1"], [1]))

    def test_una_version_nueva_no_hereda_la_espera_de_la_que_fallo(self):
        registro = _cargar_script()
        with mock.patch.object(registro.motores_prueba, "ESTADO", os.path.join(tempfile.mkdtemp(), "estado.json")):
            self.assertFalse(registro.motores_prueba.fallo_reciente("m1", "2.0"))
            registro.motores_prueba.anotar_fallo("m1", "2.0", RuntimeError("el humo no pasó"))
            self.assertTrue(registro.motores_prueba.fallo_reciente("m1", "2.0"))
            self.assertFalse(registro.motores_prueba.fallo_reciente("m1", "2.1"))
            self.assertFalse(registro.motores_prueba.fallo_reciente("m2", "2.0"))

    def test_una_version_que_falla_siempre_se_dice_una_vez_y_no_se_reintenta_sin_fin(self):
        mp, ruta = _cargar_script().motores_prueba, os.path.join(tempfile.mkdtemp(), "estado.json")
        brida = ["a"]
        with mock.patch.object(mp, "ESTADO", ruta), mock.patch.object(mp, "ESPERA_TRAS_FALLO_S", 0), \
             mock.patch("gestor_modelos.motores_vetos.huella_backend", lambda *a: brida[0]):
            horas = set()
            for vez in range(3):
                self.assertFalse(mp.fallo_reciente("haru", "v2"), f"intento {vez + 1}")
                with mock.patch.object(mp.time, "strftime", lambda _f, *_a, vez=vez: f"2026-12-24T1{vez}:00:00Z"):
                    mp.anotar_fallo("haru", "v2", RuntimeError("no está"))
                horas.add(mp.util.leer_json(ruta, {})["haru"]["resultado_en"])
            self.assertEqual(horas, {"2026-12-24T10:00:00Z"}, "el mismo tropiezo no es otro suceso")
            self.assertTrue(mp.fallo_reciente("haru", "v2"), "agotados, ya no")
            self.assertFalse(mp.fallo_reciente("haru", "v3"), "otra versión sí")
            brida[0] = "b"
            self.assertFalse(mp.fallo_reciente("haru", "v2"), "y la misma con otro Brida, que puede haberlo arreglado")
            mp.anotar_fallo("haru", "v2", RuntimeError("no está"))
            self.assertFalse(mp.fallo_reciente("haru", "v2"), "vuelve a contar desde uno")

    def test_mirar_un_motor_no_cambia_la_hora_de_lo_que_le_paso(self):
        mp, ruta = _cargar_script().motores_prueba, os.path.join(tempfile.mkdtemp(), "estado.json")
        reloj = iter(f"2026-12-24T{h}:00:00Z" for h in range(10, 24))
        with mock.patch.object(mp, "ESTADO", ruta), mock.patch.object(mp.time, "strftime", lambda _f, *_a: next(reloj)):
            def hora(**campos):
                mp.anotar_estado("mflux", **campos)
                fila = mp.util.leer_json(ruta, {})["mflux"]
                return fila.get("resultado_en"), fila["comprobado"]
            self.assertEqual(hora(publicada="2"), (None, "2026-12-24T10:00:00Z"))
            self.assertEqual(hora(resultado="actualizado de 1 a 2", prueba="arranca")[0], "2026-12-24T11:00:00Z")
            self.assertEqual(hora(publicada="2"), ("2026-12-24T11:00:00Z", "2026-12-24T12:00:00Z"))
            self.assertEqual(hora(resultado="actualizado de 1 a 2")[0], "2026-12-24T11:00:00Z")
            self.assertEqual(hora(resultado="actualizado de 1 a 2", prueba="arranca")[0], "2026-12-24T14:00:00Z", "se probó otra vez")
            for mirada in ("sin acceso al feed", "al día", "al día (experimental, commit abc)"):
                self.assertEqual(hora(resultado=mirada)[0], "2026-12-24T14:00:00Z", "estar al día no es que haya pasado nada")
            fila = mp.util.leer_json(ruta, {})["mflux"]
            self.assertEqual((fila["suceso"], fila["resultado"]), ("actualizado de 1 a 2", mirada))
            horas = {hora(resultado=f"3: humo aplazado (ocupado); lleva {h} h", suceso="3: humo aplazado")[0] for h in (5, 6)}
            self.assertEqual(horas, {"2026-12-24T18:00:00Z"}, "seguir esperando no es otro suceso")
            self.assertIn("lleva 6 h", mp.util.leer_json(ruta, {})["mflux"]["resultado"])


class TestReintentoIdempotenteU52(unittest.TestCase):
    """Reintentar la aplicación de una versión que ya está activa devuelve éxito
    idempotente, sin tocar nada."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_reintentar_la_aplicacion_de_la_version_activa_es_idempotente(self):
        _sembrar(_deseado("sd-cpp"))
        fuente_gh = lambda i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                               "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                               "sha256": SHA_U52, "tam": 1024}
        prop = rec.preparar({"motor": "sd-cpp"}, fuente=fuente_gh, catalogo=CATALOGO_SD)
        self.assertEqual(prop["estado"], "preparado")
        datos = _confirmado(prop)
        inst = InstaladorFiel()
        kwargs = dict(instalador=inst, turno=Turno(), procesos=Procesos(), pid=4242,
                      version_actual=lambda: None, fuente=fuente_gh, catalogo=CATALOGO_SD,
                      ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        primera = rec.aplicar(datos, **kwargs)
        reintento = rec.aplicar(_confirmado(prop), **kwargs)
        self.assertEqual(primera["estado"], "ok")
        self.assertEqual(reintento["estado"], "ok")               # éxito idempotente
        self.assertTrue(reintento["pasada"]["idempotente"])
        self.assertEqual(len(inst.llamadas), 1)                   # sin tocar nada: no se reinstala
        self.assertEqual(motores.version_instalada("sd-cpp"), "master-abc1234")
        restos = os.listdir(motores.carpeta("sd-cpp"))
        self.assertEqual([e for e in restos if e.endswith(".incoming")], [])

    def test_el_reintento_automatico_sobre_la_version_activa_no_consulta_la_red(self):
        """La idempotencia se comprueba antes de cualquier consulta de red. Con la red simulada que
        falla siempre, reintentar sobre la versión activa da el éxito idempotente."""
        _sembrar(_deseado("sd-cpp", version="v-activa"))
        base = motores.carpeta("sd-cpp")
        ver = os.path.join(base, "v-activa", "sd-server")
        os.makedirs(os.path.dirname(ver), exist_ok=True)
        with open(ver, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ver, 0o755)
        os.symlink("v-activa", os.path.join(base, "actual"))
        import urllib.error

        def fuente_rota(i):
            raise urllib.error.URLError("sin red")

        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sd-cpp", "version": "v-activa"},
                              fuente=fuente_rota, motores_mod=MotoresDoble(inst),
                              ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "ok")
        self.assertTrue(res["pasada"]["idempotente"])
        self.assertEqual(inst.llamadas, [])                       # no se instala nada
        self.assertEqual(motores.version_instalada("sd-cpp"), "v-activa")

    def test_el_reintento_automatico_de_la_version_activa_es_idempotente(self):
        _sembrar(_deseado("sd-cpp", version="v-activa"))
        base = motores.carpeta("sd-cpp")
        ver = os.path.join(base, "v-activa", "sd-server")
        os.makedirs(os.path.dirname(ver), exist_ok=True)
        with open(ver, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ver, 0o755)
        os.symlink("v-activa", os.path.join(base, "actual"))
        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sd-cpp"},
                              fuente=lambda i: {"version": "v-activa", "asset": "a.zip", "url": "",
                                                "sha256": SHA_U52, "tam": 0},
                              motores_mod=MotoresDoble(inst), ocupado=lambda i: False,
                              espacio=lambda r: 10 ** 12)
        self.assertEqual(res["estado"], "ok")
        self.assertTrue(res["pasada"]["idempotente"])
        self.assertEqual(inst.llamadas, [])                       # sin tocar nada: no se instala
        self.assertEqual(motores.version_instalada("sd-cpp"), "v-activa")

    def test_el_reintento_sobre_la_version_activa_da_exito_aunque_el_disco_este_bajo(self):
        """La idempotencia va ANTES de las guardas de ocupado y espacio. Reintentar sobre la versión activa
        sana con el motor ocupado y el disco bajo da el éxito idempotente, sin tocar nada (si la idempotencia
        fuera después, esto daría aplazado o espacio)."""
        _sembrar(_deseado("sd-cpp"))
        base = motores.carpeta("sd-cpp")
        ver = os.path.join(base, "v-activa", "sd-server")
        os.makedirs(os.path.dirname(ver), exist_ok=True)
        with open(ver, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ver, 0o755)
        os.symlink("v-activa", os.path.join(base, "actual"))
        inst = InstaladorFiel()
        res = _aplicar_automatico({"motor": "sd-cpp", "version": "v-activa", "modo": "automatico"},
                          fuente=lambda i: {"version": "v-activa", "asset": "a.zip", "url": "",
                                            "sha256": SHA_U52, "tam": 0},
                          motores_mod=MotoresDoble(inst), ocupado=lambda i: True,
                          espacio=lambda r: 1 << 30)
        self.assertEqual(res["estado"], "ok")
        self.assertTrue(res["pasada"]["idempotente"])
        self.assertEqual(inst.llamadas, [])                      # sin tocar nada: no se reinstala
        self.assertEqual(motores.version_instalada("sd-cpp"), "v-activa")
        self.assertFalse(any(e.endswith(".incoming") for e in os.listdir(base)))

    def test_ataque_idempotencia_automatica_con_disco_bajo(self):
        """La idempotencia de la vía desatendida se comprueba ANTES de las guardas. Motor presente con la
        versión del canal ya activa y el disco bajo (1 byte): éxito idempotente, no un error de espacio (si
        la idempotencia fuera después de las guardas, esto daría `espacio`)."""
        _sembrar(_deseado("sd-cpp", version="v-activa"))
        base = motores.carpeta("sd-cpp")
        ver = os.path.join(base, "v-activa", "sd-server")
        os.makedirs(os.path.dirname(ver), exist_ok=True)
        with open(ver, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ver, 0o755)
        os.symlink("v-activa", os.path.join(base, "actual"))
        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
             mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = _aplicar_automatico({"modo": "automatico", "motor": "sd-cpp"},
                              fuente=lambda i: {"version": "v-activa", "asset": "a.zip", "url": "",
                                                "sha256": SHA_U52, "tam": 0},
                              motores_mod=MotoresDoble(inst), ocupado=lambda i: False,
                              espacio=lambda r: 1)               # disco bajo: 1 byte
        self.assertEqual(res["estado"], "ok")
        self.assertTrue(res["pasada"]["idempotente"])
        self.assertEqual(inst.llamadas, [])                      # no se instala nada
        self.assertEqual(motores.version_instalada("sd-cpp"), "v-activa")


def _ruta_script():
    from pathlib import Path
    for raiz in (Path(motores.__file__).resolve().parents[1], Path(motores.__file__).resolve().parents[2]):
        candidata = raiz / "bin" / "motores-registro-actualizar"
        if candidata.exists():
            return candidata
    raise FileNotFoundError("no está motores-registro-actualizar en el borrador ni en la instalación")


def _cargar_script():
    """Carga `motores-registro-actualizar` como módulo, sin ejecutar su `main` ni tocar la red."""
    import importlib.machinery
    import importlib.util
    cargador = importlib.machinery.SourceFileLoader("registro_prueba_u52", str(_ruta_script()))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("registro_prueba_u52", cargador))
    cargador.exec_module(modulo)
    return modulo


REGISTRO_DOBLE = {
    "m1": {"gestion": "registro", "nombre": "M1", "humo": "sd-server"},
    "m2": {"gestion": "registro", "nombre": "M2", "humo": "sd-server"},
}


@contextlib.contextmanager
def _dobles_de_pasada(instalar, instaladas, autorizado=(True, None), ausentes=(), registro=None,
                      catalogo=None, vetos=(), reprobar=None, ocupado=False, espacio=None,
                      sitio=(True, "")):
    """El entorno de la pasada desatendida sin red ni estado real: registro, versiones, canal,
    vetos y autorización doblados; la instalación es el doble del llamante.

    `registro` sustituye el registro de motores; `catalogo`, el catálogo de imagen; `vetos`, los vetos
    vencidos que devuelve `motores.vetos_vencidos`; `reprobar`, el recorder que además de registrar anota
    en `motores.reprobar_version`; `ocupado`/`espacio`/`sitio` simulan las guardas (`espacio` es el
    (puede, motivo) que devuelve `_espacio_suficiente`; `sitio` es lo que devuelve `humo_motores._hay_sitio`,
    la memoria). El objeto cedido expone `.consultadas` (consultas de espacio hechas por las guardas) y
    `.llamadas_reprobar` (repruebas ejecutadas)."""
    from gestor_modelos import generar, humo_motores, imagen, motores_prueba

    consultadas: list[tuple[str, int]] = []
    llamadas_reprobar: list[tuple[str, str]] = []

    def _espacio(raiz, tam, _espacio_fn, **_opciones):
        consultadas.append((raiz, tam))
        return espacio if espacio is not None else (True, "")

    def _reprobar(ident, version, *args, **kwargs):
        if reprobar is not None:
            reprobar(ident, version)
        llamadas_reprobar.append((ident, version))
        return {"version": version, "rehabilitada": True, "detalle": "humo ok"}

    with parches_motores.parchear(motores, "registro", lambda: registro if registro is not None else REGISTRO_DOBLE), \
         parches_motores.parchear(motores, "version_instalada", lambda i: instaladas.get(i)), \
         parches_motores.parchear(motores, "ultima_version", lambda i: {"version": "2.0", "canal": "estable"}), \
         parches_motores.parchear(motores, "instalar", instalar), \
         parches_motores.parchear(motores, "adoptar_legados", lambda: []), \
         parches_motores.parchear(motores, "limpiar_cache_canal", lambda: None), \
         parches_motores.parchear(motores, "ausentes_necesarios", lambda: list(ausentes)), \
         parches_motores.parchear(motores, "retrocede_de_previa", lambda a, n: False), \
         parches_motores.parchear(motores, "congelada", lambda origen: None), \
         parches_motores.parchear(motores, "vetos_vencidos", lambda i: list(vetos)), \
         parches_motores.parchear(motores, "reprobar_version", _reprobar), \
         mock.patch.object(motores_prueba, "anotar_estado", lambda *a, **k: None), \
         mock.patch.object(generar, "motor_ocupado", lambda i: ocupado), \
         mock.patch.object(humo_motores, "_hay_sitio", lambda: sitio), \
         mock.patch.object(humo_motores, "limpiar_aplazamiento", lambda i: None), \
         mock.patch.object(rec, "autorizado_para_instalar", lambda i: autorizado), \
         mock.patch.object(rec, "_espacio_suficiente", _espacio), \
         mock.patch.object(imagen, "catalogo", lambda *a, **k: catalogo if catalogo is not None else {}):
        yield {"consultadas": consultadas, "llamadas_reprobar": llamadas_reprobar}


class TestGuardasDeLaPasadaU52(unittest.TestCase):
    """Todo lo que la pasada desciencia (ausentes, actualizaciones y reprueba de vetos) pasa por la MISMA
    puerta que `aplicar`: autorización por elemento, ocupado y espacio. Antes esos caminos instalaban por
    su cuenta; estas pruebas fallan sin las guardas."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_la_actualizacion_no_se_instala_sin_espacio(self):
        """La rama de actualización (humo) no instala sin espacio."""
        registro = _cargar_script()
        llamadas = []

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        with _dobles_de_pasada(instalar, {"m1": "1.0"},
                               espacio=(False, "la raíz de runtimes tiene menos de 50 GB libres")) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(llamadas, [])
            self.assertTrue(dobles["consultadas"])

    def test_excepcion_de_guardas_se_informa_y_no_aborta_la_pasada(self):
        registro = _cargar_script()
        llamadas = []
        salida = io.StringIO()
        with _dobles_de_pasada(lambda *a, **k: llamadas.append(a) or {"version": "2.0"}, {"m1": "1.0"}), \
             mock.patch.object(rec, "guardas_instalacion", side_effect=RuntimeError("sonda rota")), \
             mock.patch.object(sys, "stdout", salida):
            self.assertEqual(registro._pasada(), 0)
        self.assertEqual(llamadas, [])
        self.assertIn("no se pudieron comprobar las condiciones de instalación", salida.getvalue())
        self.assertNotIn("Traceback", salida.getvalue())

    def test_excepcion_de_guardas_en_imagen_se_informa_y_no_instala(self):
        registro = _cargar_script()
        llamadas = []
        salida = io.StringIO()
        cfg = {"m3": {"gestion": "registro", "nombre": "M3", "tipo": "imagen"}}
        with _dobles_de_pasada(lambda *a, **k: llamadas.append(a) or {"version": "2.0"}, {"m3": "1.0"},
                               registro=cfg, catalogo={"modelo": {"motor": "m3"}}), \
             mock.patch.object(rec, "guardas_instalacion", side_effect=RuntimeError("sonda rota")), \
             mock.patch.object(sys, "stdout", salida):
            self.assertEqual(registro._pasada(), 0)
        self.assertEqual(llamadas, [])
        self.assertIn("no se pudieron comprobar las condiciones de instalación", salida.getvalue())
        self.assertNotIn("Traceback", salida.getvalue())

    def test_excepcion_de_guardas_en_reprueba_de_veto_se_informa(self):
        registro = _cargar_script()
        salida = io.StringIO()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda *a, **k: {"version": "2.0"}, {"m1": "2.0"}, vetos=vetos), \
             mock.patch.object(rec, "guardas_instalacion", side_effect=RuntimeError("sonda rota")), \
             mock.patch.object(sys, "stdout", salida):
            self.assertEqual(registro._pasada(), 0)
        self.assertIn("no se pudieron comprobar las condiciones de instalación", salida.getvalue())
        self.assertNotIn("Traceback", salida.getvalue())

    def test_la_actualizacion_de_imagen_no_se_instala_sin_espacio(self):
        """La rama de imagen tampoco instala sin espacio (antes no tenía chequeo de ocupado)."""
        registro = _cargar_script()
        llamadas = []
        registro_imagen = {"m3": {"gestion": "registro", "nombre": "M3", "tipo": "imagen"}}

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        with _dobles_de_pasada(instalar, {"m3": "1.0"}, registro=registro_imagen,
                               catalogo={"mod-x": {"motor": "m3"}},
                               espacio=(False, "la raíz de runtimes tiene menos de 50 GB libres")) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(llamadas, [])
            self.assertTrue(dobles["consultadas"])

    def test_la_reprueba_de_vetos_sin_autorizacion_no_se_ejecuta(self):
        """La reprueba pasa por la autorización por elemento; sin ella no reprueba ni instala."""
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda i, p, version=None, **k: {"version": "3.0"}, {"m1": "2.0"},
                               autorizado=(False, "falta la política firmada"), vetos=vetos) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(dobles["llamadas_reprobar"], [])     # no se reprueba

    def test_la_reprueba_de_vetos_con_motor_ocupado_no_se_ejecuta(self):
        """Con el motor ocupado, la reprueba no se ejecuta."""
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda i, p, version=None, **k: {"version": "3.0"}, {"m1": "2.0"},
                               ocupado=True, vetos=vetos) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(dobles["llamadas_reprobar"], [])

    def test_la_reprueba_de_vetos_sin_espacio_no_se_ejecuta(self):
        """Sin espacio, la reprueba no se ejecuta."""
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda i, p, version=None, **k: {"version": "3.0"}, {"m1": "2.0"},
                               espacio=(False, "la raíz de runtimes tiene menos de 50 GB libres"),
                               vetos=vetos) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(dobles["llamadas_reprobar"], [])

    def test_la_reprueba_pasa_cuando_autorizada_libre_y_con_espacio(self):
        """Control positivo: con autorización, libre y espacio, la reprueba sí se ejecuta."""
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda i, p, version=None, **k: {"version": "3.0"}, {"m1": "2.0"},
                               vetos=vetos) as dobles:
            self.assertEqual(registro._pasada(), 1)               # lanzó la reprueba
            self.assertEqual(dobles["llamadas_reprobar"], [("m1", "3.0")])

    def test_la_reprueba_fallida_consume_el_turno_y_no_actualiza_otro_motor(self):
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        instalaciones = []
        intentadas = []

        def falla(ident, version):
            intentadas.append((ident, version))
            raise motores.SinMotor("el humo de la reprueba falló")

        def instalar(i, p, version=None, **k):
            instalaciones.append(i)
            return {"version": (version or {}).get("version", "2.0"), "ruta": "", "detalle": "humo"}
        with _dobles_de_pasada(instalar, {"m1": "2.0", "m2": "1.0"}, vetos=vetos,
                               reprobar=falla) as dobles:
            self.assertEqual(registro._pasada(), 1)
            self.assertEqual(intentadas, [("m1", "3.0")])
            self.assertEqual(instalaciones, [])

    def test_la_reprueba_aplazada_consume_el_turno_y_no_actualiza_otro_motor(self):
        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        instalaciones = []
        intentadas = []

        def aplaza(ident, version):
            intentadas.append((ident, version))
            raise motores.Aplazada("esperando turno de humo")

        def instalar(i, p, version=None, **k):
            instalaciones.append(i)
            return {"version": (version or {}).get("version", "2.0"), "ruta": "", "detalle": "humo"}
        with _dobles_de_pasada(instalar, {"m1": "2.0", "m2": "1.0"}, vetos=vetos,
                               reprobar=aplaza) as dobles:
            self.assertEqual(registro._pasada(), 1)
            self.assertEqual(intentadas, [("m1", "3.0")])
            self.assertEqual(instalaciones, [])

    def test_ataque_pasada_actualiza_con_presion_de_memoria(self):
        """La pasada consulta la memoria (`humo_motores._hay_sitio`) en su guarda única `guardas_instalacion`; con
        presión de memoria no se actualiza (antes la pasada solo miraba el ocupado)."""
        registro = _cargar_script()
        llamadas = []

        def instalar(ident, probar, version=None, al_progreso=None, marcar_mala=False):
            llamadas.append(ident)
            return {"version": "2.0", "ruta": "", "detalle": "humo ok"}

        with _dobles_de_pasada(instalar, {"m1": "1.0"},
                               sitio=(False, "presión de memoria 3")) as dobles:
            self.assertEqual(registro._pasada(), 0)
            self.assertEqual(llamadas, [])                        # no se actualiza con presión de memoria


class TestFirmasPorOperacionU52(unittest.TestCase):
    """Las operaciones de motor usan la acción reconocida por la app y vinculan cada firma a su propuesta."""

    def setUp(self):
        from gestor_modelos import firmas

        _raices_vacias()
        _estado_limpio()
        self.f = firmas
        self._limpiar_estado_firmas()
        sandbox = tempfile.mkdtemp(prefix="firmas-op-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, sandbox, True)
        self.clave = _firma_clave.Clave(sandbox)
        _firma_clave.registrar(self.f, self.clave)
        self.addCleanup(self._restaurar_estado_firmas)

    def _limpiar_estado_firmas(self):
        _firma_clave.limpiar_estado(self.f, rutas)

    def _restaurar_estado_firmas(self):
        self._limpiar_estado_firmas()
        _firma_clave.registrar(self.f, _CLAVE_FIRMA_PRUEBA)

    def _sellado(self, accion, huella):
        """Firma real (nonce nuevo: es de un solo uso) para `accion`/`huella`."""
        return _firma_clave.confirmacion(self.f, self.clave, accion, huella)

    def test_rehabilitar_objetivo_no_vetado_no_consume_sobre_y_reintenta(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0"}
        sobre = {**datos, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(datos))}
        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")):
            no_objetivo = rec.rehabilitar(sobre, motores_mod=motores, ocupado=lambda _i: False,
                                          espacio=lambda _r: 10**12)
            self.assertEqual(no_objetivo["estado"], "error")
            self.assertEqual(no_objetivo["error"]["codigo"], "entrada")
            self.assertIn("no está anotada como mala", no_objetivo["error"]["mensaje"])
            self.assertFalse(os.path.exists(motores.MALOS))
            self.assertFalse(os.path.exists(motores.MARCADOR_VETOS))

            motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
            reintento = rec.rehabilitar(sobre, motores_mod=motores, ocupado=lambda _i: False,
                                        espacio=lambda _r: 10**12)

        self.assertEqual(reintento["estado"], "ok", repr(reintento))
        self.assertTrue(reintento["rehabilitada"]["rehabilitada"])

    def test_rehabilitar_u7_false_no_devuelve_ok(self):
        from gestor_modelos import instalar_motor

        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
        datos = {"motor": "comfyui", "version": "v0.47.0"}
        sobre = {**datos, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(datos))}

        class U7SinRetirada:
            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                return {"version": version, "rehabilitada": False, "motivo": "el veto sigue activo"}

        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")):
            res = rec.rehabilitar(sobre, motores_mod=U7SinRetirada(), ocupado=lambda _i: False,
                                  espacio=lambda _r: 10**12)

        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "estado")
        self.assertIn("no rehabilitó", res["error"]["mensaje"])
        self.assertIn("el veto sigue activo", res["error"]["mensaje"])

    def test_probar_version_oficial_distinta_no_consume_sobre(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0"}
        sobre = {**datos, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(datos))}

        class U7VersionExacta:
            version = "v0.48.0"

            def version_exacta(self, ident, version):
                return {"version": self.version, "sha256": SHA_U52, "tam": 1,
                        "url": "https://example.invalid/release.zip"}

            def reprobar_version(self, ident, version, humo, *, info=None, al_progreso=None):
                return {"version": version, "rehabilitada": True, "detalle": "humo ok"}

        u7 = U7VersionExacta()
        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")), \
             mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("ok", "humo")):
            no_objetivo = rec.probar(sobre, motores_mod=u7, ocupado=lambda _i: False,
                                     espacio=lambda _r: 10**12)
            self.assertEqual(no_objetivo["estado"], "error")
            self.assertEqual(no_objetivo["error"]["codigo"], "origen")
            u7.version = "v0.47.0"
            reintento = rec.probar(sobre, motores_mod=u7, ocupado=lambda _i: False,
                                   espacio=lambda _r: 10**12)

        self.assertEqual(reintento["estado"], "ok", repr(reintento))

    def test_probar_u7_false_no_devuelve_ok(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0"}
        sobre = {**datos, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(datos))}

        class U7SinRehabilitar:
            def version_exacta(self, ident, version):
                return {"version": version, "sha256": SHA_U52, "tam": 1,
                        "url": "https://example.invalid/release.zip"}

            def reprobar_version(self, ident, version, humo, *, info=None, al_progreso=None):
                return {"version": version, "rehabilitada": False, "motivo": "el veto sigue activo"}

        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")), \
             mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("ok", "humo")):
            res = rec.probar(sobre, motores_mod=U7SinRehabilitar(), ocupado=lambda _i: False,
                             espacio=lambda _r: 10**12)

        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "estado")
        self.assertIn("no rehabilitó", res["error"]["mensaje"])
        self.assertIn("el veto sigue activo", res["error"]["mensaje"])

    def test_motor_instalar_firma_probar_y_rehabilitar(self):
        from gestor_modelos import instalar_motor

        _sembrar(_deseado("comfyui"))
        datos = {"motor": "comfyui", "version": "v0.47.0"}
        huella = instalar_motor.huella(datos)

        class U7:
            def __init__(self):
                self.llamadas = []

            def version_exacta(self, ident, version):
                return info_oficial

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                self.llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True}

            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                self.llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True}

        u7 = U7()
        info_oficial = {"version": "v0.47.0", "url": "https://example.invalid/release.zip",
                        "sha256": SHA_U52, "tam": 1}
        with mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")), \
             parches_motores.parchear(motores, "version_exacta", side_effect=AssertionError("no usar el global")):
            buena = rec.probar({**datos, "confirmacion": self._sellado("motor.instalar", huella)}, motores_mod=u7,
                               ocupado=lambda i: False, espacio=lambda r: 10 ** 12)
        self.assertEqual(buena["estado"], "ok")
        self.assertEqual(u7.llamadas, [("comfyui", "v0.47.0")])

        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")):
            buena_rehab = rec.rehabilitar({**datos, "confirmacion": self._sellado("motor.instalar", huella)},
                                          motores_mod=u7, ocupado=lambda _i: False,
                                          espacio=lambda _r: 10 ** 12)
        self.assertEqual(buena_rehab["estado"], "ok")
        self.assertEqual(u7.llamadas, [("comfyui", "v0.47.0"), ("comfyui", "v0.47.0")])

    def test_aplicar_manual_firma_real_instala_una_vez_sin_repetir_nonce(self):
        _sembrar(_deseado("sd-cpp"))
        fuente = lambda _i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                             "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                             "sha256": SHA_U52, "tam": 1024}
        propuesta = rec.preparar({"motor": "sd-cpp"}, fuente=fuente, catalogo=CATALOGO_SD)
        self.assertEqual(propuesta["estado"], "preparado", repr(propuesta))
        from gestor_modelos import instalar_motor
        datos = {**propuesta, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(propuesta))}
        instalador = InstaladorFiel()
        with mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("ok", "humo verificado")):
            primera = rec.aplicar(datos, instalador=instalador, turno=Turno(), procesos=Procesos(), pid=4242,
                                  version_actual=lambda: None, fuente=fuente, catalogo=CATALOGO_SD,
                                  ocupado=lambda _i: False, espacio=lambda _r: 10 ** 12)
            segunda = rec.aplicar(datos, instalador=instalador, turno=Turno(), procesos=Procesos(), pid=4242,
                                  version_actual=lambda: None, fuente=fuente, catalogo=CATALOGO_SD,
                                  ocupado=lambda _i: False, espacio=lambda _r: 10 ** 12)
        self.assertEqual(primera["estado"], "ok", repr(primera))
        self.assertEqual(instalador.llamadas, [("sd-cpp", False)])
        self.assertEqual(segunda["estado"], "ok")
        self.assertTrue(segunda["pasada"]["idempotente"])

    def test_aplazado_previo_no_consume_firma_y_reintento_instala_con_el_mismo_sobre(self):
        _sembrar(_deseado("sd-cpp"))
        fuente = lambda _i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                             "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                             "sha256": SHA_U52, "tam": 1024}
        propuesta = rec.preparar({"motor": "sd-cpp"}, fuente=fuente, catalogo=CATALOGO_SD)
        self.assertEqual(propuesta["estado"], "preparado", repr(propuesta))
        from gestor_modelos import instalar_motor
        datos = {**propuesta, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(propuesta))}
        instalador = InstaladorFiel()
        with mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("ok", "humo verificado")):
            aplazada = rec.aplicar(datos, ocupado=lambda _i: True, espacio=lambda _r: 10**12,
                                   fuente=fuente, catalogo=CATALOGO_SD)
            aprobada = rec.aplicar(datos, instalador=instalador, turno=Turno(), procesos=Procesos(), pid=4242,
                                   version_actual=lambda: None, ocupado=lambda _i: False,
                                   espacio=lambda _r: 10**12, fuente=fuente, catalogo=CATALOGO_SD)
        self.assertEqual(aplazada["estado"], "aplazado")
        self.assertEqual(aprobada["estado"], "ok", repr(aprobada))
        self.assertEqual(instalador.llamadas, [("sd-cpp", False)])

    def test_carrera_ocupado_tras_firma_pide_confirmacion_nueva(self):
        _sembrar(_deseado("sd-cpp"))
        fuente = lambda _i: {"version": "master-abc1234", "asset": "sd-master-abc1234-arm64.zip",
                             "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
                             "sha256": SHA_U52, "tam": 1024}
        propuesta = rec.preparar({"motor": "sd-cpp"}, fuente=fuente, catalogo=CATALOGO_SD)
        from gestor_modelos import instalar_motor
        datos = {**propuesta, "confirmacion": self._sellado("motor.instalar", instalar_motor.huella(propuesta))}
        estados = iter((False, True))
        instalador = InstaladorFiel()
        resultado = rec.aplicar(datos, instalador=instalador, ocupado=lambda _i: next(estados),
                                espacio=lambda _r: 10**12, fuente=fuente, catalogo=CATALOGO_SD)
        self.assertEqual(resultado["estado"], "aplazado")
        self.assertIn("hace falta una confirmación nueva", resultado["motivo"])
        self.assertEqual(instalador.llamadas, [])

    def test_ausente_no_consume_sobre_en_rehabilitar_ni_probar(self):
        from gestor_modelos import instalar_motor
        datos = {"motor": "comfyui", "version": "v0.47.0"}
        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
        huella = instalar_motor.huella(datos)
        firmado_rehab = {**datos, "confirmacion": self._sellado("motor.instalar", huella)}
        firmado_probar = {**datos, "confirmacion": self._sellado("motor.instalar", huella)}

        class SinU7:
            pass

        class MotoresU7:
            def version_exacta(self, ident, version):
                return {"version": version, "sha256": SHA_U52, "tam": 1,
                        "url": "https://example.invalid/release.zip"}

            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                return {"version": version, "rehabilitada": True}

            def reprobar_version(self, ident, version, humo, *, info=None, al_progreso=None):
                return {"version": version, "rehabilitada": True}

        with mock.patch.object(rec, "_sonda_raiz", return_value=(rec.FALTA, rutas.RUNTIMES)), \
             mock.patch.object(rec, "_humo_de", lambda _i: lambda _b: ("ok", "humo")):
            rehab_orden = rec.rehabilitar(firmado_rehab, motores_mod=SinU7(), ocupado=lambda _i: False,
                                          espacio=lambda _r: 10**12)
            rehab_reintento = rec.rehabilitar(firmado_rehab, motores_mod=MotoresU7(), ocupado=lambda _i: False,
                                              espacio=lambda _r: 10**12)
            probar_orden = rec.probar(firmado_probar, motores_mod=SinU7(), ocupado=lambda _i: False,
                                      espacio=lambda _r: 10**12)
            probar_reintento = rec.probar(firmado_probar, motores_mod=MotoresU7(), ocupado=lambda _i: False,
                                          espacio=lambda _r: 10**12)
        self.assertEqual(rehab_orden["error"]["codigo"], "orden")
        self.assertEqual(rehab_reintento["estado"], "ok", repr(rehab_reintento))
        self.assertEqual(probar_orden["error"]["codigo"], "orden")
        self.assertEqual(probar_reintento["estado"], "ok", repr(probar_reintento))

    def test_el_json_no_puede_activar_firma_ya_verificada(self):
        _sembrar(_deseado("sd-cpp"))
        res = rec.aplicar({"motor": "sd-cpp", "_firma_verificada": True},
                          ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        self.assertEqual(res["error"]["codigo"], "firma")

    def test_accion_retirada_no_firma_probar(self):
        from gestor_modelos import instalar_motor

        datos = {"motor": "comfyui", "version": "v0.47.0"}
        huella = instalar_motor.huella(datos)

        class U7:
            def __init__(self):
                self.llamadas = []

            def version_exacta(self, ident, version):
                return {"version": version, "tam": 1, "sha256": SHA_U52,
                        "url": "https://example.invalid/release.zip"}

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                self.llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True}

        u7 = U7()
        mala = rec.probar({**datos, "confirmacion": self._sellado("motor.rehabilitar", huella)},
                          motores_mod=u7, ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        self.assertEqual(mala["estado"], "error")
        self.assertEqual(mala["error"]["codigo"], "firma")
        self.assertEqual(u7.llamadas, [])                                # No se llamó a los vetos

    def test_acciones_retiradas_no_se_aceptan(self):
        """Las acciones retiradas no se aceptan como autorización de `probar` ni `rehabilitar`."""
        from gestor_modelos import instalar_motor

        _sembrar(_deseado("comfyui"))
        motores._anotar_malo("comfyui", "v0.47.0", "humo fallido")
        datos = {"motor": "comfyui", "version": "v0.47.0"}
        huella = instalar_motor.huella(datos)
        for accion in ("motor.probar", "motor.rehabilitar"):
            with self.subTest(accion=accion):
                firma = self._sellado(accion, huella)["firma"]
                rechazo = self.f.verificar({"confirmado": True, "huella": huella, "firma": firma},
                                           accion=accion, huella=huella)
                self.assertEqual(rechazo["codigo"], "firma")

        class U7:
            def __init__(self):
                self.llamadas = []

            def version_exacta(self, ident, version):
                return {"version": version, "tam": 1, "sha256": SHA_U52,
                        "url": "https://example.invalid/release.zip"}

            def reprobar_version(self, ident, version, probar, *, info=None, al_progreso=None):
                self.llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True}

            def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
                self.llamadas.append((ident, version))
                return {"version": version, "rehabilitada": True}

        u7 = U7()
        mala_probar = rec.probar({**datos, "confirmacion": self._sellado("motor.probar", huella)},
                                 motores_mod=u7, ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        mala_rehab = rec.rehabilitar({**datos, "confirmacion": self._sellado("motor.rehabilitar", huella)},
                                     motores_mod=u7, ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        self.assertEqual(mala_probar["estado"], "error")
        self.assertEqual(mala_probar["error"]["codigo"], "firma")
        self.assertEqual(mala_rehab["estado"], "error")
        self.assertEqual(mala_rehab["error"]["codigo"], "firma")
        self.assertEqual(u7.llamadas, [])                                # No se llamó a los vetos en ninguna



class TestOrdenRestauracion(unittest.TestCase):
    def test_todo_motor_deseado_que_instala_el_gestor_tiene_turno(self):
        """Un motor deseado y reparable fuera de la lista se quedaría incompleto para siempre."""
        filas = rec.estado(catalogo=None)["motores"]
        sin_turno = [f["id"] for f in filas if f["deseado"] and f["estado"] not in ("externo", "bloqueado")
                     and f["id"] not in rec.ORDEN_RESTAURACION]
        self.assertEqual(sin_turno, [])


if __name__ == "__main__":
    unittest.main()
class MotoresU7R7:
    def __init__(self):
        self.llamadas = []

    def version_exacta(self, ident, version):
        return {"version": version, "tam": 1, "sha256": SHA_U52,
                "url": "https://example.invalid/release.zip"}

    def reprobar_version(self, ident, version, probar, info=None):
        self.llamadas.append((ident, version))
        return {"version": version, "detalle": "ok"}

    def rehabilitar_version(self, ident, version, *, motivo, automatica=False):
        self.llamadas.append(("rehabilitar", ident, version))
        return {"version": version}


class TestAtaquesR7(unittest.TestCase):
    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_A1_probar_respeta_candado_compartido(self):
        _sembrar(_deseado("sushi", prueba=True))
        doble = MotoresU7R7()
        candado = rec._candado()
        self.assertIsNotNone(candado)
        try:
            with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
                    mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
                res = rec.probar(_confirmado({"motor": "sushi", "version": "1.9.2"}), motores_mod=doble,
                                 ocupado=lambda i: False, espacio=lambda r: 10**12)
        finally:
            rec._soltar(candado)
        self.assertEqual(doble.llamadas, [])
        self.assertEqual(res["estado"], "aplazado")

    def test_A2_automatico_no_consulta_origen_sin_autorizacion(self):
        _sembrar(_deseado("sushi", prueba=True))
        llamadas = []
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (False, "sin política")):
            _aplicar_automatico({"modo": "automatico", "motor": "sushi"},
                        fuente=lambda i: llamadas.append(i), ocupado=lambda i: False,
                        espacio=lambda r: 10**12)
        self.assertEqual(llamadas, [])

    def test_A3_automatico_saltea_no_autorizado_y_restaura_siguiente(self):
        _sembrar(_deseado("sushi", "mflux", prueba=True))
        inst = InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (i == "mflux", "política")), \
                mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            res = _aplicar_automatico({"modo": "automatico"}, motores_mod=MotoresDoble(inst),
                              fuente=lambda i: {"version": "v-test", "asset": "a.zip", "url": "",
                                                "sha256": SHA_U52, "tam": 0},
                              ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual((res.get("pasada") or {}).get("motor"), "mflux", res)
        self.assertIsNotNone(motores.version_instalada("mflux"))
        self.assertEqual(res["saltados"][0]["estado"], "no_autorizado")

    def test_A4_automatico_transmite_tamano_de_canal_a_guarda(self):
        _sembrar(_deseado("sushi", prueba=True))
        seen = []
        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
                mock.patch.object(rec, "guardas_instalacion", lambda i, tam=None, **kw: (seen.append(tam) or (False, "poco espacio"))):
            _aplicar_automatico({"modo": "automatico", "motor": "sushi"},
                        fuente=lambda i: {"version": "v-test", "tam": 100},
                        ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(seen, [100])

    def test_A5_rehabilitar_aplaza_si_motor_ocupado(self):
        doble = MotoresU7R7()
        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
                mock.patch("gestor_modelos.generar.motor_ocupado", lambda i: True):
            res = rec.rehabilitar(_confirmado({"motor": "sushi", "version": "1.9.2"}), motores_mod=doble)
        self.assertEqual(res["estado"], "aplazado")
        self.assertEqual(doble.llamadas, [])


class TestCorreccionesCriticaR10(unittest.TestCase):
    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_P1_red_caida_durante_instalacion_automatica_da_red_temporal(self):
        import urllib.error

        _sembrar(_deseado("sushi"))
        origenes, instalaciones = [], []

        class Motores:
            Aplazada = motores.Aplazada

            def instalar(self, ident, humo, version, *, marcar_mala):
                instalaciones.append((ident, marcar_mala))
                raise urllib.error.URLError("sin red durante la descarga")

        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)):
            res = _aplicar_automatico(
                {"motor": "sushi"}, motores_mod=Motores(),
                fuente=lambda i: origenes.append(i) or {"version": "v-test", "asset": "sushi.zip",
                                                        "url": "", "sha256": SHA_U52, "tam": 0},
                ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(res["error"]["codigo"], "red_temporal")
        self.assertEqual(origenes, ["sushi"])
        self.assertEqual(instalaciones, [("sushi", True)])
        self.assertIsNone(res.get("pasada"))

    def test_una_excepcion_no_de_red_durante_instalacion_sigue_siend_estado(self):
        _sembrar(_deseado("sushi"))

        class Motores:
            Aplazada = motores.Aplazada

            def instalar(self, *args, **kwargs):
                raise ValueError("pin inválido")

        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)):
            res = _aplicar_automatico(
                {"motor": "sushi"}, motores_mod=Motores(),
                fuente=lambda i: {"version": "v-test", "asset": "sushi.zip", "url": "",
                                  "sha256": SHA_U52, "tam": 0},
                ocupado=lambda i: False, espacio=lambda r: 10**12)
        self.assertEqual(res["error"]["codigo"], "estado")

    def test_P2_red_caida_corta_la_pasada_tras_una_consulta(self):
        import urllib.error

        _sembrar(_deseado("sushi", "mflux", "comfyui"))
        consultas = []

        def fuente(ident):
            consultas.append(ident)
            raise urllib.error.URLError("sin red")

        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)):
            res = _aplicar_automatico({}, fuente=fuente, ocupado=lambda i: False,
                                      espacio=lambda r: 10**12)
        self.assertEqual(res["error"]["codigo"], "red_temporal")
        self.assertEqual(len(consultas), 1)

    def test_fallos_de_origen_no_de_red_avanzan_y_el_motivo_enumera_candidatos(self):
        _sembrar(_deseado("sushi", "mflux", "comfyui"))
        consultas = []

        def fuente(ident):
            consultas.append(ident)
            if len(consultas) < 3:
                raise ValueError(f"respuesta inválida de {ident}")
            return {"version": "v-test", "asset": "a.zip", "url": "", "sha256": SHA_U52, "tam": 0}

        with mock.patch.object(rec, "autorizado_para_instalar", lambda i: (True, None)), \
                mock.patch.object(rec, "_guardas_ocupado", return_value=(True, "")), \
                mock.patch.object(rec, "guardas_instalacion", return_value=(False, "disco lleno")):
            res = _aplicar_automatico({}, fuente=fuente, ocupado=lambda i: False,
                                      espacio=lambda r: 10**12)
        self.assertEqual(len(consultas), 3)
        motivo_final = res.get("motivo") or (res.get("error") or {}).get("mensaje", "")
        self.assertTrue(all(ident in motivo_final for ident in consultas[:2]))
        self.assertIn("respuesta inválida", motivo_final)

    def test_M4_la_firma_va_despues_del_objetivo_candado_y_guardas(self):
        llamadas = []
        fila = {"id": "sushi", "deseado": True, "estado": "ausente", "reparable": True,
                "instalada": None, "raiz": "/sandbox/sushi"}
        res_base = {"version_contrato": 1, "motores": [fila], "resumen": {"deseados": 1}}
        ctx = {"base": {"version_contrato": 1}, "res": res_base,
               "datos": {"motor": "sushi"}, "ident": "sushi", "fila": fila,
               "sondear": lambda _r: "FALTA", "ahora": None}

        def objetivo(*args, **kwargs):
            llamadas.append("objetivo")
            return ctx, None

        with mock.patch.object(rec, "_objetivo", side_effect=objetivo), \
                mock.patch.object(rec, "_candado", side_effect=lambda: (llamadas.append("candado") or object())), \
                mock.patch.object(rec, "_soltar", side_effect=lambda _c: llamadas.append("soltar")), \
                mock.patch.object(rec, "guardas_instalacion",
                                  side_effect=lambda *a, **k: (llamadas.append("guardas") or (True, ""))):
            res = rec.aplicar({"motor": "sushi"}, ocupado=lambda _i: False, espacio=lambda _r: 10**12)
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(llamadas, ["objetivo", "candado", "guardas", "soltar"])

    def test_M5_humo_de_imagen_usa_el_catalogo_de_imagen(self):
        from gestor_modelos import imagen, motores_prueba
        llamadas = []
        datos_imagen = {"modelo-prueba": {"motor": "img-engine", "binario": "otro"}}
        registro = {"img-engine": {"tipo": "imagen"}}
        with parches_motores.parchear(motores, "registro", return_value=registro), \
                mock.patch.object(imagen, "catalogo", return_value=datos_imagen) as leer_imagen, \
                mock.patch.object(motores_prueba, "probar_imagen_spec",
                                  side_effect=lambda spec, ident, **kw:
                                  (llamadas.append((spec, ident, kw)) or ("ok", "imagen", None))):
            humo = rec._humo_de("img-engine")
            self.assertEqual(humo("/bin/prueba"), ("ok", "imagen"))
        leer_imagen.assert_called_once_with()
        self.assertEqual(llamadas[0][1], "modelo-prueba")
        self.assertEqual(llamadas[0][0]["binario"], "/bin/prueba")

    def test_M6_errores_de_version_se_explican_sin_jerga(self):
        from types import SimpleNamespace

        _sembrar(_deseado("sushi"))
        with mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
                mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")):
            rehab = rec.rehabilitar(_confirmado({"motor": "sushi", "version": "v-test"}),
                                    motores_mod=SimpleNamespace())
            probar = rec.probar(_confirmado({"motor": "sushi", "version": "v-test"}),
                                motores_mod=SimpleNamespace(), ocupado=lambda i: False,
                                espacio=lambda r: 10**12)
        for salida in (rehab, probar):
            self.assertIn("no está disponible en esta versión de Brida", salida["error"]["mensaje"])
            self.assertNotIn("U7", salida["error"]["mensaje"])

class TestCorreccionesCriticaR11(unittest.TestCase):
    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_reparar_aplazada_no_anota_fallo_ni_gasta_intentos(self):
        registro = _cargar_script()
        with tempfile.TemporaryDirectory() as carpeta:
            binario = os.path.join(carpeta, "eje")
            with open(binario, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n")
            estado = os.path.join(carpeta, "estado.json")

            class MotoresDoble:
                Aplazada = motores.Aplazada

                def registro(self):
                    return {"m1": {"gestion": "registro", "nombre": "M1"}}

                def version_instalada(self, ident):
                    return "2.0"

                def activa_autorizada(self, ident):
                    return False

                def carpeta(self, ident):
                    return carpeta

                def binario_instalado(self, ident, m, raiz):
                    return binario

                def binario(self, ident):
                    return binario

                def version_exacta(self, ident, version):
                    return {"version": version}

                def instalar(self, *args, **kwargs):
                    raise motores.Aplazada("el Mac está ocupado")

            salida = io.StringIO()
            with mock.patch.object(registro, "motores", MotoresDoble()), \
                 mock.patch.object(registro, "autorizado", lambda ident: True), \
                 mock.patch.object(registro, "_guardas_para_pasada", lambda *a: (True, "")), \
                 mock.patch.object(registro.prueba_oficio, "por_comprobar", lambda ident: True), \
                 mock.patch.object(registro.motores_prueba, "ESTADO", estado), \
                 mock.patch("gestor_modelos.humo_motores.probar", lambda ident, b: ("fallo", "no arranca")), \
                 mock.patch.object(sys, "stdout", salida):
                self.assertEqual(registro._reparar(), 1)
        self.assertIn("el Mac está ocupado", salida.getvalue())
        self.assertFalse(registro.motores_prueba.fallo_reciente("m1", "2.0"))
        self.assertFalse(os.path.exists(estado), "aplazada no es un fallo anotado")

    def test_probar_rechaza_info_externo_sin_resolver_ni_descargar(self):
        from gestor_modelos import firmas

        info_ajeno = {"version": "v0.47.0", "url": "https://example.invalid/paquete.zip",
                      "sha256": "0" * 64, "tam": 1}
        datos = _confirmado({"motor": "comfyui", "version": "v0.47.0", "info": info_ajeno})
        llamadas = []

        class MotoresU7:
            def reprobar_version(self, *args, **kwargs):
                llamadas.append((args, kwargs))

        with mock.patch.object(firmas, "verificar", return_value=None), \
             parches_motores.parchear(motores, "version_exacta", side_effect=AssertionError("no se consulta el origen")), \
             mock.patch.object(rec, "_candado", side_effect=AssertionError("no se inicia ninguna descarga")):
            res = rec.probar(datos, motores_mod=MotoresU7())
        self.assertEqual(res["error"]["codigo"], "entrada")
        self.assertEqual(llamadas, [])

    def test_aplicar_sin_motor_y_todos_ocupados_es_aplazado_sin_consultar_origen(self):
        _sembrar(_deseado("sushi", "mflux", "comfyui"))
        consultas = []
        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)):
            res = _aplicar_automatico({}, fuente=lambda ident: consultas.append(ident),
                                      ocupado=lambda ident: True, espacio=lambda raiz: 10**12)
        self.assertEqual(res["estado"], "aplazado")
        self.assertIsNone(res["error"])
        self.assertEqual(len(res["saltados"]), 3)
        self.assertTrue(all(x["estado"] == "aplazado" for x in res["saltados"]))
        self.assertEqual(consultas, [])

    def test_aplicar_revalida_autorizacion_antes_de_instalar(self):
        _sembrar(_deseado("sushi"))
        consultas, instalaciones = [], []

        class MotoresDoble:
            Aplazada = motores.Aplazada

            def instalar(self, *args, **kwargs):
                instalaciones.append((args, kwargs))
                return {"version": "v-test", "detalle": "ok"}

        with mock.patch.object(rec, "autorizado_para_instalar",
                               side_effect=[(True, None), (False, "política revocada")]), \
             mock.patch.object(rec, "_humo_de", return_value=lambda binario: ("ok", "humo")):
            res = _aplicar_automatico({"motor": "sushi"}, motores_mod=MotoresDoble(),
                                      fuente=lambda ident: consultas.append(ident) or
                                      {"version": "v-test", "asset": "sushi.zip", "url": "",
                                       "sha256": SHA_U52, "tam": 0},
                                      ocupado=lambda ident: False, espacio=lambda raiz: 10**12)
        self.assertEqual(res["error"]["codigo"], "firma")
        self.assertEqual(consultas, ["sushi"])
        self.assertEqual(instalaciones, [])

    def test_aplicar_manual_rechaza_motor_presente_no_deseado(self):
        fila = {"id": "sushi", "deseado": False, "estado": "presente", "reparable": False,
                "instalada": "v1", "raiz": motores.carpeta("sushi")}
        estado_falso = {"estado": "ok", "motores": [fila],
                        "resumen": {"deseados": 0, "presentes": 1, "ausentes": 0, "colgados": 0}}
        instalaciones = []
        with mock.patch.object(rec, "estado", return_value=estado_falso), \
             mock.patch("gestor_modelos.firmas.verificar", return_value=None), \
             mock.patch.object(rec, "_aplicar_manual",
                               side_effect=lambda *a, **k: instalaciones.append((a, k))):
            res = rec.aplicar(_confirmado({"motor": "sushi", "version": "v2"}))
        self.assertEqual(res["error"]["codigo"], "entrada")
        self.assertEqual(instalaciones, [])

    def test_aplicar_automatico_trata_aplazada_sin_marcar_estado(self):
        from gestor_modelos import motores_prueba

        _sembrar(_deseado("sushi"))

        class MotoresAplazados:
            Aplazada = motores.Aplazada

            def instalar(self, *args, **kwargs):
                raise motores.Aplazada("esperando memoria")

        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)), \
             mock.patch.object(rec, "_humo_de", return_value=lambda binario: ("ok", "humo")), \
             mock.patch.object(motores_prueba, "anotar_estado") as anotar:
            res = _aplicar_automatico({"motor": "sushi"}, motores_mod=MotoresAplazados(),
                                      fuente=lambda ident: {"version": "v-test", "asset": "sushi.zip",
                                                            "url": "", "sha256": SHA_U52, "tam": 0},
                                      ocupado=lambda ident: False, espacio=lambda raiz: 10**12)
        self.assertEqual(res["estado"], "aplazado")
        self.assertIsNone(res["error"])
        self.assertIn("esperando memoria", res["motivo"])
        anotar.assert_not_called()

    def test_pasada_captura_excepciones_de_autorizacion_y_restauracion(self):
        registro = _cargar_script()
        salida = io.StringIO()
        with mock.patch.object(rec, "autorizado_para_instalar", side_effect=RuntimeError("política ilegible")), \
             mock.patch.object(sys, "stdout", salida):
            self.assertFalse(registro.autorizado("sushi"))
        self.assertIn("no se pudo comprobar su autorización", salida.getvalue())
        self.assertNotIn("Traceback", salida.getvalue())

        salida = io.StringIO()
        with mock.patch.object(registro.motores_reconciliar, "aplicar",
                               side_effect=RuntimeError("fallo inesperado")), \
             mock.patch.object(sys, "stdout", salida):
            registro._reconciliar_ausentes()
        self.assertIn("no se pudo restaurar un motor", salida.getvalue())
        self.assertIn("se reintentará en la siguiente pasada", salida.getvalue())
        self.assertNotIn("Traceback", salida.getvalue())

    def test_humo_de_no_acepta_catalogo_obsoleto(self):
        import inspect

        self.assertEqual(tuple(inspect.signature(rec._humo_de).parameters), ("ident",))


class TestCorreccionesCriticaR12(unittest.TestCase):
    def setUp(self):
        _raices_vacias()
        _estado_limpio()

    def test_no_queda_la_rama_firma_inalcanzable(self):
        import inspect

        self.assertNotIn('codigo_original == "firma"', inspect.getsource(rec._aplicar_manual))

    def test_ayuda_conserva_estado_publicado_de_u5_1(self):
        import runpy

        backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        cli = os.path.join(backend, "bin", "modelos-control")
        ayuda = runpy.run_path(cli)["__doc__"] or ""
        lineas = ayuda.splitlines()
        linea = "  modelos-control motores-reconciliar estado --json  deseados y estado de cada motor (solo lectura, sin red)"
        self.assertIn(linea, lineas)
        self.assertEqual(lineas.index(linea), lineas.index(
            "  modelos-control actualizar-motores  busca e instala ya versiones nuevas de los motores (en segundo plano)") + 1)

    def test_formas_de_reconciliacion_no_se_anuncian_a_la_app_antes_de_u5_3(self):
        import runpy

        backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        cli = os.path.join(backend, "bin", "modelos-control")
        texto_app = runpy.run_path(cli)["AYUDA_ORDENES_APP"]
        self.assertNotIn("motores-reconciliar", texto_app)

    def test_probar_guarda_con_tamano_oficial_y_no_reprueba_sin_espacio(self):
        from gestor_modelos import firmas

        giB = 1024 ** 3
        llamadas = []
        consulta = []

        class MotoresU7:
            def version_exacta(self, ident, version):
                consulta.append((ident, version))
                if (ident, version) != ("comfyui", "v-test"):
                    raise AssertionError("acceso a origen sin doble")
                return {"version": version, "tam": 100 * giB}

            def reprobar_version(self, *args, **kwargs):
                llamadas.append((args, kwargs))

        with mock.patch.object(firmas, "verificar", return_value=None), \
             mock.patch.object(rec, "_sonda_raiz", return_value=("FALTA", os.path.join(os.environ["GESTOR_PRUEBA"], "raiz"))):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v-test"}),
                             motores_mod=MotoresU7(), ocupado=lambda i: False,
                             espacio=lambda ruta: 300 * giB if ruta == "/" else 60 * giB)
        self.assertEqual(res["error"]["codigo"], "espacio")
        self.assertEqual(consulta, [("comfyui", "v-test")])
        self.assertEqual(llamadas, [])

    def test_probar_rechaza_tamano_declarado_distinto_del_oficial(self):
        from gestor_modelos import firmas

        fuente = mock.Mock(version_exacta=mock.Mock(return_value={"version": "v-test", "tam": 100}),
                           reprobar_version=mock.Mock())
        with mock.patch.object(firmas, "verificar", return_value=None), \
             mock.patch.object(rec, "guardas_instalacion", side_effect=AssertionError("no guarda")):
            res = rec.probar(_confirmado({"motor": "comfyui", "version": "v-test", "bytes_artefacto": 1}),
                             motores_mod=fuente, ocupado=lambda _i: False, espacio=lambda _r: 10**12)

        self.assertEqual(res["error"]["codigo"], "entrada")
        self.assertIn("no coincide", res["error"]["mensaje"])

    def test_probar_rechaza_info_externo_antes_de_consultar_origen_y_candado(self):
        info_externo = {"url": "https://example.invalid/a.zip", "tam": 1}
        with parches_motores.parchear(motores, "version_exacta", side_effect=AssertionError("no consulta el origen")), \
             mock.patch.object(rec, "_candado", side_effect=AssertionError("no toma el candado")):
            res = rec.probar({"motor": "comfyui", "version": "v-test", "info": info_externo})
        self.assertEqual(res["error"]["codigo"], "entrada")

    def test_objetivo_rechaza_bytes_artefacto_que_no_sea_entero_no_negativo(self):
        for tam in ("1", -1, True, 1.5):
            with self.subTest(tam=tam):
                _ctx, error = rec._objetivo({"motor": "comfyui", "bytes_artefacto": tam})
                self.assertEqual(error["error"]["codigo"], "entrada")
                self.assertIn("bytes_artefacto", error["error"]["mensaje"])

    def test_humo_chat_compara_con_version_activa(self):
        from gestor_modelos import humo_motores, paridad_motores

        with parches_motores.parchear(motores, "registro", return_value={"chat": {"tipo": "chat", "humo": "ok"}}), \
             parches_motores.parchear(motores, "binario", return_value="/tmp/activa/binario"), \
             mock.patch.object(humo_motores, "probar_con_espera", return_value=("ok", "humo")), \
             mock.patch.object(paridad_motores, "_comparar", return_value=("ok", "paridad")) as comparar, \
             mock.patch("gestor_modelos.actualizaciones_elemento._progreso"):
            humo = rec._humo_de("chat")
            self.assertEqual(humo("/tmp/nueva/binario"), ("ok", "humo; paridad"))
        comparar.assert_called_once_with("chat", "/tmp/nueva/binario", "/tmp/activa/binario")

    def test_reprueba_de_veto_envuelve_el_humo_con_paridad(self):
        from gestor_modelos import paridad_motores

        registro = _cargar_script()
        vetos = [{"version": "3.0", "causa": "humo", "motivo_reprueba": "venció por fecha"}]
        with _dobles_de_pasada(lambda *a, **k: {"version": "2.0"}, {"m1": "2.0"}, vetos=vetos), \
             mock.patch.object(paridad_motores, "con_paridad", wraps=paridad_motores.con_paridad) as envolver:
            self.assertEqual(registro._pasada(), 1)
        envolver.assert_called_once()

    def test_aplicar_resuelve_el_objetivo_antes_de_verificar_una_firma(self):
        with mock.patch("gestor_modelos.firmas.verificar", side_effect=AssertionError("no hay firma que verificar")) as verificar:
            res = rec.aplicar({"motor": "motor-inexistente"})
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "entrada")
        verificar.assert_not_called()

    def test_aplicar_sin_motor_omite_candidato_sin_humo_y_restaura_el_siguiente(self):
        _sembrar(_deseado("llamacpp-prism", "sushi"))
        instalador = InstaladorFiel()
        fuente = lambda ident: {"version": "v-test", "asset": "motor.zip", "url": "",
                                "sha256": SHA_U52, "tam": 0}

        def humo(ident):
            return None if ident == "llamacpp-prism" else (lambda binario: ("ok", "humo"))

        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)), \
             mock.patch.object(rec, "_guardas_ocupado", return_value=(True, "")), \
             mock.patch.object(rec, "_humo_de", side_effect=humo):
            res = _aplicar_automatico({}, motores_mod=MotoresDoble(instalador), fuente=fuente,
                                      ocupado=lambda i: False, espacio=lambda raiz: 10**12)
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["pasada"]["motor"], "sushi")
        self.assertEqual(instalador.llamadas, [("sushi", True)])
        self.assertEqual(res["saltados"][0]["motor"], "llamacpp-prism")
        self.assertEqual(res["saltados"][0]["estado"], "aplazado")

    def test_un_ausente_que_falla_siempre_deja_paso_al_siguiente(self):
        _estado_limpio()
        _sembrar(_deseado("llamacpp-prism", "sushi"))
        fuente = lambda ident: {"version": "v-test", "asset": "motor.zip", "url": "",
                                "sha256": SHA_U52, "tam": 0}
        opciones = {"fuente": fuente, "ocupado": lambda i: False, "espacio": lambda raiz: 10**12}
        roto, sano = InstaladorFiel(fallo=True), InstaladorFiel()
        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)), \
             mock.patch.object(rec, "_guardas_ocupado", return_value=(True, "")), \
             mock.patch.object(rec, "_humo_de", side_effect=lambda i: lambda binario: ("ok", "humo")):
            primera = _aplicar_automatico({}, motores_mod=MotoresDoble(roto), **opciones)
            segunda = _aplicar_automatico({}, motores_mod=MotoresDoble(sano), **opciones)
        self.assertEqual((primera["estado"], primera["pasada"]["motor"]), ("error", "llamacpp-prism"))
        self.assertEqual((segunda["estado"], segunda["pasada"]["motor"]), ("ok", "sushi"))
        self.assertEqual([x["motor"] for x in segunda["saltados"]], ["llamacpp-prism"])
        self.assertIn("falló hace poco", segunda["saltados"][0]["motivo"])

    def test_todos_los_candidatos_con_fallo_de_origen_devuelven_error_origen(self):
        _sembrar(_deseado("sushi", "mflux", "comfyui"))

        def fuente(ident):
            raise ValueError(f"origen inválido para {ident}")

        with mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)), \
             mock.patch.object(rec, "_guardas_ocupado", return_value=(True, "")):
            res = _aplicar_automatico({}, fuente=fuente, ocupado=lambda i: False,
                                      espacio=lambda raiz: 10 ** 12)
        self.assertEqual(res["estado"], "error")
        self.assertEqual(res["error"]["codigo"], "origen")
        self.assertEqual([x["estado"] for x in res["saltados"]], ["origen"] * 3)

    def test_codigos_del_instalador_manual_se_ajustan_al_contrato(self):
        from gestor_modelos import instalar_motor

        ctx = {"sondear": lambda ruta: rutas.FALTA, "ahora": 1}
        casos = {
            "aplazada": ("aplazado", None, None),
            "cancelado": ("aplazado", None, None),
            "hash": ("error", "origen", "hash"),
            "version": ("error", "origen", "version"),
            "prueba": ("error", "estado", "prueba"),
            "instalacion": ("error", "estado", "instalacion"),
            "rollback_requerido": ("error", "estado", "rollback_requerido"),
        }
        for original, esperado in casos.items():
            with self.subTest(codigo=original), \
                 mock.patch.object(instalar_motor, "iniciar", return_value={
                     "estado": "cancelado" if original == "cancelado" else "fallido",
                     "error": {"codigo": original, "mensaje": "detalle de prueba"}}), \
                 mock.patch.object(rec, "estado", return_value={"motores": [], "resumen": {}}):
                res = rec._aplicar_manual({}, "chat", {}, {}, ctx, None, None, None, None, None,
                                          None, None, None, None, rutas, motores, None)
            self.assertEqual(res["estado"], esperado[0])
            if esperado[1]:
                self.assertEqual(res["error"]["codigo"], esperado[1])
                self.assertEqual(res["error"]["detalle"], esperado[2])
            else:
                self.assertIn("detalle de prueba", res["motivo"])


class TestRestauracionHorariaU52(unittest.TestCase):
    """La pasada horaria delega ausentes a la misma API de reconciliación."""

    def setUp(self):
        _raices_vacias()
        _estado_limpio()
        _sembrar(_deseado("sushi"))

    def _ejecutar(self, autorizado, espacio=True):
        registro = _cargar_script()
        inst = InstaladorFiel()
        aplicaciones, automatismos, origenes, resultados = [], [], [], []
        aplicar_real = rec.aplicar

        def fuente(ident):
            origenes.append(ident)
            return {"version": "v-test", "asset": "sushi.zip", "url": "", "sha256": SHA_U52, "tam": 0}

        def aplicar(datos, **kw):
            if not datos.get("motor"):
                aplicaciones.append(dict(datos))
                automatismos.append(kw.get("_automatico"))
            opciones = {**kw, "motores_mod": MotoresDoble(inst), "fuente": fuente,
                        "ocupado": lambda i: False,
                        "espacio": lambda r: 10**12 if espacio else 0}
            salida = aplicar_real(datos, **opciones)
            resultados.append(salida)
            return salida

        with _dobles_de_pasada(inst, {}, autorizado=autorizado,
                               espacio=(True, "") if espacio else (False, "disco lleno"),
                               registro={"sushi": {"gestion": "registro", "nombre": "Sushi",
                                                   "humo": "sd-server", "origen": {"tipo": "github-release",
                                                                                       "repo": "demo/sushi",
                                                                                       "asset": "sushi.zip"}}}),              mock.patch.object(registro.motores_reconciliar, "aplicar", side_effect=aplicar),              mock.patch.object(rec, "_humo_de", lambda i: lambda b: ("ok", "humo")):
            self.assertEqual(registro.main(), 0)
        return aplicaciones, automatismos, origenes, inst, resultados

    def test_ausente_horario_delega_una_vez_y_marca_humo_fallido(self):
        aplicaciones, automatismos, origenes, inst, resultados = self._ejecutar((True, None))
        self.assertEqual(len(aplicaciones), 1)
        self.assertNotIn("modo", aplicaciones[0])
        self.assertEqual(automatismos, [True])
        self.assertEqual(origenes, ["sushi"])
        self.assertEqual(inst.llamadas, [("sushi", True)])

    def test_ausente_horario_no_consulta_origen_si_falta_autorizacion(self):
        aplicaciones, automatismos, origenes, inst, resultados = self._ejecutar((False, "sin política"))
        self.assertEqual(len(aplicaciones), 1)
        self.assertEqual(origenes, [])
        self.assertEqual(inst.llamadas, [])

    def test_ausente_horario_sin_espacio_no_instala(self):
        aplicaciones, automatismos, origenes, inst, resultados = self._ejecutar((True, None), espacio=False)
        self.assertEqual(len(aplicaciones), 1)
        self.assertEqual(inst.llamadas, [])
        self.assertEqual(resultados[0]["estado"], "error")
        self.assertEqual(resultados[0]["saltados"][0]["estado"], "espacio")


class TestVerificableVetosIlegibles(unittest.TestCase):
    """Un fichero de vetos corrupto no se enmascara como `sin_destino` en el reconciliador."""

    def test_vetos_ilegibles_en_actualizador_no_se_enmascara_como_sin_destino(self):
        base = tempfile.mkdtemp(prefix="reconciliar-vetos-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, base, True)
        raiz = os.path.join(base, "mlx-serve")
        os.makedirs(raiz)
        malos = os.path.join(base, "motores-malos.json")
        candado = os.path.join(base, "motores-vetos.lock")
        marcador = os.path.join(base, "motores-vetos.creado")
        with open(malos, "w", encoding="utf-8") as f:
            f.write("{json roto")
        with open(marcador, "w", encoding="utf-8") as f:
            f.write("1")
        reg = {
            "mlx-serve": {
                "nombre": "mlx-serve",
                "tipo": "chat",
                "gestion": "actualizador",
                "humo": "chat",
                "actualizador": "runtimes-locales",
                "raiz": raiz,
                "binario": os.path.join(raiz, "actual", "mlx-serve"),
                "origen": {"tipo": "github-release", "repo": "ddalcu/mlx-serve",
                           "ultima_verificada": "2.1.0"},
                "mantenimiento": {
                    "estado": "verificado",
                    "fuente": {"tipo": "github_release", "ref": "ddalcu/mlx-serve"},
                    "version": "ultima_estable",
                    "verificacion": {"tipo": "digest_asset_publicado"},
                    "rollback": {"mecanismo": "enlace anterior conservado", "probado": True},
                    "responsable": "runtimes-locales",
                },
            }
        }
        with parches_motores.parchear(motores, "MALOS", malos), \
                parches_motores.parchear(motores, "CANDADO_VETOS", candado), \
                parches_motores.parchear(motores, "MARCADOR_VETOS", marcador):
            res = rec.estado(registro=reg, instalados={}, catalogo={}, politica={},
                             verificables={"raiz": raiz, "mantenedor": base, "identidades_": {}})
        fila = _fila(res, "mlx-serve")
        self.assertEqual(fila["estado"], "externo")
        verif = fila["verificable"]
        self.assertEqual(verif["estado"], "vetos_ilegibles")
        self.assertNotEqual(verif["estado"], "sin_destino")
        self.assertEqual(verif["error"]["codigo"], "vetos")
        self.assertIn("vetos", verif["motivo"])

