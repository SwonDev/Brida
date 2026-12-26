"""E2E del ciclo verificable por el CLI real (el consumidor de producción).

`rec.preparar`/`rec.aplicar` necesitan un consumidor de producción: el verbo `actualizar-verificable`
de `modelos-control`. Esta prueba lo recorre de extremo a extremo con el CLI real (cargado con
importlib, el mismo código que despacha `main()`), un HOME temporal, un registro sintético con lock
completo (sha + ruta) y un mantenedor sintético que instala la candidata en el staging. Cubre
preparar (plan sin ejecutar), aplicar, humo, activación y la ruta de restauración, y el diferido de un
motor que no es `actualizador`.

Nunca toca el HOME real, el registro del paquete (`motores.json`), el volumen de datos ni el llavero:
el registro se inyecta apuntando `motores.REGISTRO` a un archivo sintético del sandbox y `rutas.H` a
la casa temporal, igual que hacen las pruebas unitarias. Sin red y sin la Brida instalada.
"""
from __future__ import annotations

import fcntl
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
# El CLI real del borrador. `GESTOR_CONTROL_E2E` permite a la mutación («quitar el verbo») probar el
# E2E contra una copia del CLI sin el verbo; solo lo lee esta prueba.
CONTROL = os.environ.get("GESTOR_CONTROL_E2E") or os.path.join(LIB, "bin", "modelos-control")

IDENT = "prueba-e2e-actualizador"
OTRO = "prueba-e2e-registro"          # motor que NO es actualizador (ruta diferida)
MANTENEDOR = "prueba-e2e-mantenedor"
REL = "prueba-e2e"
INSTALADA = "2.0.0"
CANDIDATA = "2.1.0"


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA (ver suite_pruebas.py)")
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)


def _cargar_cli(ruta):
    """Carga `modelos-control` como módulo (el mismo mecanismo que `test_app_ejecutar._cargar_cli`)."""
    cargador = importlib.machinery.SourceFileLoader("modelos_control_e2e", str(ruta))
    spec = importlib.util.spec_from_loader(cargador.name, cargador)
    modulo = importlib.util.module_from_spec(spec)
    cargador.exec_module(modulo)
    return modulo


class TestE2EActualizarVerificableCLI(unittest.TestCase):
    """El verbo `actualizar-verificable` dispara el ciclo real de extremo a extremo."""

    def setUp(self):
        self.base = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"], prefix="e2e-actualizador-")
        self.bin = os.path.join(self.base, "bin")
        os.makedirs(self.bin)
        self.raiz = os.path.join(self.base, "runtime")
        # Árbol de versiones: la instalada, su ejecutable y «actual».
        exe = os.path.join(self.raiz, INSTALADA, REL)
        os.makedirs(os.path.dirname(exe), exist_ok=True)
        with open(exe, "w", encoding="utf-8") as f:
            f.write(f"#!/bin/sh\nprintf '%s\\n' '{INSTALADA}'\n")   # El humo declara la versión
        os.chmod(exe, 0o755)
        os.symlink(INSTALADA, os.path.join(self.raiz, "actual"))
        # Mantenedor sintético: instala la candidata en el staging y deja el marcador VERSION.
        mantenedor = os.path.join(self.bin, MANTENEDOR)
        with open(mantenedor, "w", encoding="utf-8") as f:
            f.write(
                "#!/bin/sh\n"
                "staging=\"\"; version=\"\"; prev=\"\"\n"
                "for arg in \"$@\"; do\n"
                "    [ \"$prev\" = \"--staging\" ] && staging=\"$arg\"\n"
                "    [ \"$prev\" = \"--version\" ] && version=\"$arg\"\n"
                "    prev=\"$arg\"\n"
                "done\n"
                "mkdir -p \"$staging\"\n"
                f"printf '#!/bin/sh\\necho %s\\n' \"$version\" > \"$staging/{REL}\"\n"
                f"chmod +x \"$staging/{REL}\"\n"
                "printf '%s' \"$version\" > \"$staging/VERSION\"\n"
                "exit 0\n"
            )
        os.chmod(mantenedor, 0o755)
        # Registro sintético con lock completo (sha + ruta literal) y pin de la candidata.
        with open(mantenedor, "rb") as f:
            sha = hashlib.sha256(f.read()).hexdigest()
        registro = {
            IDENT: {"nombre": "Prueba E2E actualizador", "gestion": "actualizador", "humo": "chat",
                    "actualizador": MANTENEDOR, "binario": f"{self.raiz}/actual/{REL}", "raiz": self.raiz,
                    "origen": {"tipo": "github-release", "repo": "prueba/e2e", "version_fijada": CANDIDATA,
                               "actualizador_sha256": sha, "mantenedor_ruta": os.path.realpath(mantenedor),
                               "mantenedor_args": []},
                    # Garantías suficientes: la puerta única de vetos no veta este motor.
                    "mantenimiento": {"estado": "verificado",
                                      "fuente": {"tipo": "github_release", "ref": "prueba/e2e"},
                                      "version": "ultima_estable",
                                      "verificacion": {"tipo": "digest_asset_publicado"},
                                      "rollback": {"mecanismo": "enlace anterior", "probado": True},
                                      "responsable": "prueba-e2e"}},
            OTRO: {"nombre": "Prueba E2E registro", "gestion": "registro", "binario": "x",
                   "origen": {"tipo": "github-release", "repo": "prueba/otro", "ultima_verificada": "1.0.0"}},
        }
        self.registro_file = os.path.join(self.base, "motores.json")
        with open(self.registro_file, "w", encoding="utf-8") as f:
            json.dump(registro, f, ensure_ascii=False)
        # Aislamiento: el registro apunta al archivo sintético, el HOME al sandbox y las órdenes de
        # Brida a la carpeta del doble. La caché de huellas se limpia para no arrastrar estados.
        self._patch_reg = parches_motores.parchear(motores, "REGISTRO", self.registro_file)
        self._patch_h = mock.patch.object(rutas, "H", self.base)
        self._patch_bin = mock.patch.dict(os.environ, {"GESTOR_BIN": self.bin})
        self._patch_reg.start()
        self._patch_h.start()
        self._patch_bin.start()
        from gestor_modelos import actualizador_verificable as av
        av._HUELLA_CACHE.clear()
        self.av = av
        self.cli = _cargar_cli(CONTROL)

    def tearDown(self):
        self._patch_bin.stop()
        self._patch_h.stop()
        self._patch_reg.stop()
        shutil.rmtree(self.base, ignore_errors=True)

    # ── helpers ─────────────────────────────────────────────────────────────────────────────────
    def _run(self, *args):
        """Lanza el CLI real con `args` y devuelve (codigo, salida JSON o texto)."""
        import io
        import sys
        buffer = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-control", *args]):
            with mock.patch.object(sys, "stdout", buffer):
                codigo = self.cli.main()
        texto = buffer.getvalue()
        try:
            return codigo, json.loads(texto)
        except (json.JSONDecodeError, ValueError):
            return codigo, texto

    def _activa(self):
        enlace = os.path.join(self.raiz, "actual")
        return os.readlink(enlace) if os.path.islink(enlace) else None

    def _replantear_mantenedor(self, script):
        """Reescribe el mantenedor sintético y vuelve a fijar su sha en el registro: permite probar un
        mantenedor que falla conservando la identidad (el lock sigue apuntando a este binario)."""
        mantenedor = os.path.join(self.bin, MANTENEDOR)
        with open(mantenedor, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(mantenedor, 0o755)
        with open(mantenedor, "rb") as f:
            sha = hashlib.sha256(f.read()).hexdigest()
        with open(self.registro_file, encoding="utf-8") as f:
            reg = json.load(f)
        reg[IDENT]["origen"]["actualizador_sha256"] = sha
        with open(self.registro_file, "w", encoding="utf-8") as f:
            json.dump(reg, f, ensure_ascii=False)
        self.av._HUELLA_CACHE.clear()

    # ── preparar: el plan, sin ejecutar ────────────────────────────────────────────────────────
    def test_preparar_por_el_cli_fija_el_plan_sin_ejecutar(self):
        codigo, salida = self._run("actualizar-verificable", IDENT)
        self.assertEqual(codigo, 0, salida)
        self.assertEqual(salida["estado"], "actualizacion")
        self.assertTrue(salida["aplicable"])
        self.assertFalse(salida["ejecutado"])                       # preparar no ejecuta nada
        self.assertIn("plan", salida)
        # La orden del plan no presenta la ruta original como comando a ejecutar.
        self.assertEqual(salida["plan"]["orden"][0], "copia-verificada")
        self.assertNotIn(os.path.realpath(os.path.join(self.bin, MANTENEDOR)), salida["plan"]["orden"])
        self.assertIn("--staging", salida["plan"]["orden"])
        self.assertEqual(self._activa(), INSTALADA)                  # el activo no cambia

    # ── aplicar: el ciclo completo por el CLI ──────────────────────────────────────────────────
    def test_aplicar_por_el_cli_ejecuta_el_ciclo_completo(self):
        # Con --si se ejecuta; la raíz resuelta del registro es obligatoria y se compara.
        raiz_resuelta = self.av.raiz_de(IDENT, motores.registro())
        codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", raiz_resuelta)
        self.assertEqual(codigo, 0, salida)
        self.assertEqual(salida["estado"], "actualizada")
        self.assertTrue(salida["al_dia"])
        self.assertTrue(salida["ejecutado"])
        self.assertTrue(salida["restauracion"]["probada"])           # la vuelta atrás se probó
        self.assertEqual(self._activa(), CANDIDATA)                   # activación: el enlace activo
        anterior = os.path.join(self.raiz, "anterior")
        self.assertTrue(os.path.islink(anterior))
        self.assertEqual(os.readlink(anterior), INSTALADA)           # la ruta de restauración quedó
        self.assertFalse(os.path.exists(os.path.join(self.raiz, CANDIDATA + ".incoming")))  # staging consumido
        self.assertTrue(os.path.isfile(os.path.join(self.raiz, CANDIDATA, REL)))            # la candidata instalada
        # Ninguna carpeta privada queda de la tarea.
        self.assertEqual([n for n in os.listdir(self.raiz) if n.startswith(".mantenedor-")], [])

    # ── un motor que no es actualizador se diferida ────────────────────────────────────────────
    def test_motor_no_actualizador_se_diferida(self):
        codigo, salida = self._run("actualizar-verificable", OTRO)
        self.assertEqual(codigo, 1)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "entrada")
        self.assertIn("registro", salida["error"]["mensaje"])

    # ── --si es la confirmación; la raíz resuelta se exige y se compara ───────────────────
    def test_si_exige_la_raiz_resuelta(self):
        import io
        import sys
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-control", "actualizar-verificable", IDENT, "--si"]):
            with mock.patch.object(sys, "stderr", stderr):
                codigo = self.cli.main()
        self.assertEqual(codigo, 2)
        self.assertIn("exige", stderr.getvalue())
        self.assertEqual(self._activa(), INSTALADA)                 # el activo no cambió

    def test_raiz_distinta_se_rechaza_sin_aplicar(self):
        codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", "/ruta/ajena")
        self.assertEqual(codigo, 1)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "raiz_distinta")
        self.assertEqual(salida["version_contrato"], 2)             # El error usa el contrato (2)
        self.assertEqual(self._activa(), INSTALADA)                 # el activo no cambió

    # ── Un fallo o un activo roto no salen como éxito ──────────────────────────────────────
    def test_fallido_por_el_cli_sale_con_codigo_distinto(self):
        # Un mantenedor que sale con 1 → estado fallido, código de salida ≠ 0 y causa en error.
        self._replantear_mantenedor("#!/bin/sh\nexit 1\n")
        raiz_resuelta = self.av.raiz_de(IDENT, motores.registro())
        codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", raiz_resuelta)
        self.assertEqual(codigo, 1, salida)
        self.assertEqual(salida["estado"], "fallido")
        self.assertIsNotNone(salida.get("error"))
        self.assertEqual(salida["error"]["codigo"], "fallido")
        self.assertEqual(self._activa(), INSTALADA)                 # el activo intacto

    def test_roto_por_el_cli_sale_con_codigo_distinto(self):
        # Si la vuelta atrás falla, el estado es roto y el código de salida ≠ 0 con causa en error.
        raiz_resuelta = self.av.raiz_de(IDENT, motores.registro())
        real_enlazar = self.av._enlazar_atomic

        def enlazar_roto(raiz_, nombre, destino):
            if nombre == "actual" and str(destino) == INSTALADA:
                raise OSError(5, "Input/output error (vuelta atrás simulada)")
            real_enlazar(raiz_, nombre, destino)

        with mock.patch.object(self.av, "_enlazar_atomic", new=enlazar_roto):
            codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", raiz_resuelta)
        self.assertEqual(codigo, 1, salida)
        self.assertEqual(salida["estado"], "roto")
        self.assertIsNotNone(salida.get("error"))
        self.assertEqual(salida["error"]["codigo"], "roto")

    # ── en_marcha (75) e identidad_distinta (≠ 0) por el CLI ─────────────────────
    def test_en_marcha_por_el_cli_sale_con_75_sin_ejecutar(self):
        # El candado lo sostiene este proceso; el CLI no ejecuta nada y sale con 75 (EX_TEMPFAIL).
        raiz_resuelta = self.av.raiz_de(IDENT, motores.registro())
        fd = open(os.path.join(raiz_resuelta, ".lock"), "a+")
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", raiz_resuelta)
            self.assertEqual(codigo, 75)
            self.assertEqual(salida["estado"], "en_marcha")
            self.assertEqual(salida["error"]["codigo"], "en_marcha")
            self.assertEqual(salida["error"]["mensaje"], "ya hay una actualización en marcha de este motor")
            self.assertFalse(salida["ejecutado"])                 # sin ejecutar nada
            self.assertEqual(self._activa(), INSTALADA)   # el activo intacto, nada ejecutado
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            fd.close()

    def test_identidad_distinta_por_el_cli_sale_con_codigo_distinto(self):
        # El mantenedor cambia de contenido sin que cambie su sha en el lock: la copia privada no pasa
        # la identidad y no se ejecuta nada (fallo de seguridad, no un éxito).
        mantenedor = os.path.join(self.bin, MANTENEDOR)
        with open(mantenedor, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")   # contenido distinto al que fija el lock
        os.chmod(mantenedor, 0o755)
        self.av._HUELLA_CACHE.clear()
        raiz_resuelta = self.av.raiz_de(IDENT, motores.registro())
        codigo, salida = self._run("actualizar-verificable", IDENT, "--si", "--raiz", raiz_resuelta)
        self.assertNotEqual(codigo, 0)
        self.assertEqual(salida["estado"], "identidad_distinta")
        self.assertEqual(salida["error"]["codigo"], "identidad_distinta")
        self.assertEqual(self._activa(), INSTALADA)   # el activo intacto, nada ejecutado

    # ── uso incorrecto ─────────────────────────────────────────────────────────────────────────
    def test_sin_motor_devuelve_uso(self):
        import io
        import sys
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-control", "actualizar-verificable"]):
            with mock.patch.object(sys, "stderr", stderr):
                codigo = self.cli.main()
        self.assertEqual(codigo, 2)
        self.assertIn("uso:", stderr.getvalue())
