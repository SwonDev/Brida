"""Pruebas del Llavero sobre un doble de `/usr/bin/security`.

Ninguna prueba ejecuta el binario, crea un llavero ni toca la lista de búsqueda del usuario:
`entorno.SecurityFalso` recibe el argv que el producto construye, lo registra y simula un llavero
propio con los códigos de salida de macOS (44 «no existe», 36 «sin interacción», 45 «duplicado»).
El producto se ejercita entero: solo cambia quién ejecuta `security`.
"""
from __future__ import annotations

import os
import pwd
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

# `rutas` lee GESTOR_PRUEBA al importarse: estas pruebas se ejecutan en un subproceso propio con el modo
# aislado, para no contaminar las demás pruebas del mismo `unittest discover`.
INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
CLAVE = "hf_" + "PruebaDelGestorNoEsReal0123456789ab"

# Guardia de «otra vía»: `sys.addaudithook` no se puede retirar una vez añadido, así que se instala una
# sola vez y se activa solo durante la prueba que comprueba que el producto no lanza `security` por
# otra vía. Registra el intento en vez de lanzar una excepción, para que un `except Exception` del
# producto no se lo trague. Vigila `subprocess.Popen` (base de `run` y `Popen`), `os.posix_spawn` y
# `os.exec`.
intentos_otra_via: list[str] = []
_vigilando_otra_via = False


def _gancho_otra_via(evento: str, args: tuple) -> None:
    if not _vigilando_otra_via or evento not in ("subprocess.Popen", "os.posix_spawn", "os.exec"):
        return
    candidatos: list[str] = []
    if args and isinstance(args[0], str):
        candidatos.append(args[0])
    if len(args) > 1:
        argv = args[1]
        if isinstance(argv, (list, tuple)):
            candidatos.extend(str(a) for a in argv)
        elif isinstance(argv, str):
            candidatos.append(argv)
    if any("security" in candidato for candidato in candidatos):
        intentos_otra_via.append(evento)


sys.addaudithook(_gancho_otra_via)


class TestEntornoDeLaSuite(unittest.TestCase):
    """La suite no puede alcanzar el llavero real por la ruta de `unificada_control._token()`.

    Con `UNIFICADA_KEYCHAIN_SERVICIO` en el entorno, `_token()` lanza `/usr/bin/security
    find-generic-password` contra la lista de llaveros del usuario. La suite no la hereda:
    `suite_pruebas.entorno_base` la quita del entorno de cada subproceso. `subprocess.Popen` queda
    vigilado en toda la prueba: si la ruta se alcanzara, la prueba falla sin ejecutar el binario.
    """

    def _suite(self):
        # `suite_pruebas` retira al importarse las variables de aislamiento y fija BRIDA_TMP si no
        # venía; todas se restauran para no dejar efecto en el proceso.
        variables = {n: os.environ.get(n) for n in
                     ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS", "GESTOR_PRUEBA_RAIZ",
                      "BRIDA_TMP")}
        try:
            from gestor_modelos import suite_pruebas
        finally:
            for nombre, valor in variables.items():
                if valor is None:
                    os.environ.pop(nombre, None)
                else:
                    os.environ[nombre] = valor
        return suite_pruebas

    def test_entorno_base_quita_el_servicio_del_llavero_y_conserva_el_resto(self):
        suite = self._suite()
        origen = {"PATH": "/usr/bin:/bin", "HOME": "/casa",
                  "UNIFICADA_KEYCHAIN_SERVICIO": "brida-unificada"}
        self.assertEqual(suite.entorno_base(origen), {"PATH": "/usr/bin:/bin", "HOME": "/casa"})
        self.assertEqual(origen["UNIFICADA_KEYCHAIN_SERVICIO"], "brida-unificada",
                         "entorno_base no debe modificar el entorno de origen")

    def test_cada_subproceso_recibe_un_entorno_sin_el_servicio_del_llavero(self):
        suite = self._suite()
        proc = subprocess.CompletedProcess(args=[], returncode=0, stdout="", stderr="Ran 1 test\nOK\n")
        with mock.patch.object(suite, "equipo_fijo", return_value="/equipo"), \
                mock.patch.object(suite.guarda, "entorno_vigilado", side_effect=lambda env, *a: env), \
                mock.patch.object(suite.guarda, "ejecutar_vigilado",
                                  return_value=(proc, 0, [])) as lanzar:
            suite.ejecutar_archivo("test_ejemplo", "/sandbox",
                                   {"PATH": "/usr/bin:/bin", "UNIFICADA_KEYCHAIN_SERVICIO": "brida-unificada"},
                                   "hook", "registro", "carpeta")
        env = lanzar.call_args.args[1]
        self.assertNotIn("UNIFICADA_KEYCHAIN_SERVICIO", env)
        self.assertEqual((env["BRIDA_TMP"], env["GESTOR_PRUEBA"]), ("/sandbox", "/sandbox/pruebas-gestor/s"))
        self.assertEqual(env["PATH"], "/equipo:/usr/bin:/bin")

    def test_el_servicio_del_llavero_no_llega_al_subproceso_aunque_este_en_os_environ(self):
        """El valor ficticio vive en `os.environ` del proceso que lanza la suite: el subproceso que
        lanza `ejecutar_archivo` no lo recibe. Sin el filtro (`env = dict(base_env)`) la prueba cae."""
        suite = self._suite()
        proc = subprocess.CompletedProcess(args=[], returncode=0, stdout="", stderr="Ran 1 test\nOK\n")
        with mock.patch.dict(os.environ, {"UNIFICADA_KEYCHAIN_SERVICIO": "brida-unificada-ficticia"}), \
                mock.patch.object(suite.guarda, "entorno_vigilado", side_effect=lambda env, *a: env), \
                mock.patch.object(suite.guarda, "ejecutar_vigilado",
                                  return_value=(proc, 0, [])) as lanzar:
            suite.ejecutar_archivo("test_ejemplo", "/sandbox", dict(os.environ),
                                   "hook", "registro", "carpeta")
        env = lanzar.call_args.args[1]
        # assertTrue, no assertNotIn: el mensaje de assertNotIn vuelca el entorno completo en el fallo,
        # y aquí el entorno puede llevar las variables del proceso que lanza la suite.
        self.assertTrue("UNIFICADA_KEYCHAIN_SERVICIO" not in env,
                        "el subproceso heredó el servicio del llavero del entorno de quien lanza la suite")
        self.assertEqual((env["BRIDA_TMP"], env["GESTOR_PRUEBA"]), ("/sandbox", "/sandbox/pruebas-gestor/s"))

    def test_el_token_de_unificada_no_alcanza_el_llavero_real_con_el_entorno_de_la_suite(self):
        suite = self._suite()
        from gestor_modelos import unificada_control as uc
        lanzados = []

        def espia(argv, *a, **kw):
            argumentos = argv if isinstance(argv, (list, tuple)) else [argv]
            lanzados.append(list(argumentos))
            raise AssertionError(f"la suite alcanzó el llavero real: {list(argumentos)}")

        with mock.patch.dict(os.environ, {"UNIFICADA_KEYCHAIN_SERVICIO": "brida-unificada"}), \
                mock.patch.object(uc.subprocess, "Popen", side_effect=espia):
            # La ruta existe: con la variable heredada, `_token()` intenta lanzar `security`.
            with self.assertRaises(AssertionError):
                uc._token()
            self.assertEqual(len(lanzados), 1, "con la variable, _token() debe intentar lanzar security")
            self.assertIn("/usr/bin/security", lanzados[0])
            # Con el entorno que la suite entrega a cada subproceso, la ruta es inalcanzable.
            lanzados.clear()
            with mock.patch.dict(os.environ, suite.entorno_base(os.environ), clear=True):
                self.assertIsNone(uc._token())
            self.assertEqual(lanzados, [])


class TestRespaldoNoInteractivo(unittest.TestCase):
    """Pruebas puras: no lanzan `security` ni tocan llaveros."""

    def test_fichero_0600_y_lectura_acotada(self):
        from gestor_modelos import credenciales as c
        base = rutas.NVME_PRUEBAS
        os.makedirs(base, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="secreto-falso-", dir=base) as tmp:
            archivo = Path(tmp) / "secrets.env"
            archivo.write_text("HF_TOKEN=valor-de-prueba-no-real\n", encoding="utf-8")
            os.chmod(archivo, 0o600)
            self.assertEqual(c.secreto_local("HF_TOKEN", archivo), "valor-de-prueba-no-real")
            self.assertIsNone(c.secreto_local("OTRA_CLAVE", archivo))
            os.chmod(archivo, 0o644)
            self.assertIsNone(c.secreto_local("HF_TOKEN", archivo))

    def test_respaldo_no_lee_el_archivo_de_claves_en_modo_prueba(self):
        """En modo prueba, el respaldo solo lee el archivo
        sintético que `GESTOR_SECRETS_ENV` declara dentro del sandbox. Sin esa variable no se lee
        ningún archivo de claves: ni el real ni uno dentro del HOME aislado.

        Guarda ANTES de escribir: sin GESTOR_PRUEBA activo, o con el HOME real del usuario, la prueba
        falla cerrada y no crea nada. Con la guarda superada, todo ocurre en un HOME temporal propio
        (tempfile bajo el espacio de pruebas) y el espía rechaza cualquier lectura fuera del archivo
        sintético, de modo que una regresión de la frontera nunca alcanza el archivo de claves real.
        """
        from gestor_modelos import credenciales as c, rutas
        if not rutas.PRUEBA:
            self.fail("GESTOR_PRUEBA inactivo: no se escribe nada; la prueba exige el sandbox")
        real = os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir)
        if os.path.realpath(os.environ.get("HOME", "/")) == real:
            self.fail("HOME es el del usuario real: no se escribe nada; la prueba exige HOME aislado")
        anterior = os.environ.pop("GESTOR_SECRETS_ENV", None)
        try:
            with tempfile.TemporaryDirectory(prefix="home-falso-", dir=rutas.NVME_PRUEBAS) as home_falso:
                # La raíz de datos es el repo, así que el espacio de pruebas cae bajo el HOME real; lo
                # que se exige es que el HOME temporal sea un directorio fresco dentro del espacio de
                # pruebas y nunca el HOME real (ahí vive el archivo de claves real).
                falso = os.path.realpath(home_falso)
                espacio = os.path.realpath(rutas.NVME_PRUEBAS)
                if falso == real or os.path.commonpath((falso, espacio)) != espacio:
                    self.fail("el HOME temporal no es un directorio aislado del espacio de pruebas: no se escribe nada")
                with mock.patch.dict(os.environ, {"HOME": home_falso}):
                    archivo = Path(home_falso) / ".config" / "brida" / "claves.env"
                    archivo.parent.mkdir(parents=True, exist_ok=True)
                    archivo.write_text("HF_TOKEN=valor-de-prueba-no-real\n", encoding="utf-8")
                    os.chmod(archivo, 0o600)
                    # La frontera es `_ruta_respaldo`: sin la variable no resuelve ningún archivo, y el
                    # espía falla cerrado ante cualquier lectura que no sea del archivo falso del HOME.
                    original = c.secreto_local

                    def espia(nombre, destino=None):
                        ruta = destino if destino is not None else c._ruta_respaldo()
                        if ruta is None:
                            return None
                        if os.path.realpath(ruta) != os.path.realpath(archivo):
                            self.fail("el respaldo intentó leer un archivo de claves fuera del archivo sintético")
                        return original(nombre, ruta)

                    with mock.patch.object(c, "secreto_local", side_effect=espia):
                        self.assertIsNone(c._clave_respaldo("hf"))
        finally:
            if anterior is not None:
                os.environ["GESTOR_SECRETS_ENV"] = anterior

    def test_consulta_usa_timeout_y_solo_inicio(self):
        from gestor_modelos import credenciales as c
        esperado = subprocess.CompletedProcess(args=[], returncode=0, stdout="prueba\n", stderr="")
        with mock.patch.object(c, "_validar_llavero"), \
                mock.patch.object(c, "_ejecutar", return_value=esperado) as ejecutar:
            self.assertEqual(c._leer_llavero("hf"), "prueba")
        args, kwargs = ejecutar.call_args
        self.assertEqual(args[0][:3], ["/usr/bin/timeout", "3", "/usr/bin/security"])
        self.assertEqual(args[0][-1], c.LLAVERO_INICIO_SESION)
        self.assertEqual(kwargs["timeout"], 4)

    def test_timeout_usa_respaldo_sin_excepcion(self):
        from gestor_modelos import credenciales as c
        with mock.patch.object(c, "_validar_llavero"), \
                mock.patch.object(c, "_ejecutar", side_effect=subprocess.TimeoutExpired("security", 4)), \
                mock.patch.object(c, "_clave_respaldo", return_value="valor-de-prueba-no-real"):
            self.assertEqual(c.leer("hf"), "valor-de-prueba-no-real")

    def test_guardia_rechaza_llavero_real_en_pruebas(self):
        from gestor_modelos import credenciales as c, rutas
        anterior = c.LLAVERO_INICIO_SESION
        c.LLAVERO_INICIO_SESION = str(Path(pwd.getpwuid(os.getuid()).pw_dir) /
                                      "Library/Keychains/login.keychain-db")
        try:
            with mock.patch.object(rutas, "aislado", return_value=True):
                with self.assertRaises(RuntimeError):
                    c._validar_llavero()
        finally:
            c.LLAVERO_INICIO_SESION = anterior

    def test_la_guardia_rechaza_el_llavero_real_aunque_el_espacio_de_pruebas_lo_contenga(self):
        """La guarda del llavero real es la última palabra, con su propio motivo.

        Aunque `GESTOR_TMP_PRUEBAS` parezca contener el llavero de Inicio de sesión, la prueba no
        puede usarlo: sin esta guarda, la siguiente solo diría que el llavero no es temporal.
        """
        from gestor_modelos import credenciales as c, rutas
        carpeta = os.path.join(pwd.getpwuid(os.getuid()).pw_dir, "Library", "Keychains")
        inicio = os.path.join(carpeta, "login.keychain-db")
        with mock.patch.object(rutas, "aislado", return_value=True), \
                mock.patch.object(rutas, "NVME_PRUEBAS_BASE", carpeta), \
                mock.patch.dict(os.environ, {"GESTOR_TMP_PRUEBAS": carpeta}), \
                mock.patch.object(c, "LLAVERO_INICIO_SESION", inicio):
            with self.assertRaisesRegex(RuntimeError, "una prueba no puede usar un llavero real"):
                c._validar_llavero()

    def test_guardia_bloquea_lock_y_cualquier_lectura_del_inicio(self):
        from gestor_modelos import credenciales as c, rutas
        anterior = c.LLAVERO_INICIO_SESION
        raiz = Path(rutas.NVME_PRUEBAS)
        raiz.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="guardia-estatica-", dir=raiz) as tmp:
            c.LLAVERO_INICIO_SESION = str(Path(tmp) / "prueba.keychain-db")
            inicio = str(Path(pwd.getpwuid(os.getuid()).pw_dir) /
                         "Library/Keychains/login.keychain-db")
            try:
                with mock.patch.object(rutas, "aislado", return_value=True), \
                        mock.patch.dict(os.environ, {"GESTOR_TMP_PRUEBAS": tmp}):
                    with self.assertRaises(RuntimeError):
                        c._security(["lock-keychain", inicio])
                    with self.assertRaises(RuntimeError):
                        c._security(["find-generic-password", "-s", "github-token", "-w", inicio])
            finally:
                c.LLAVERO_INICIO_SESION = anterior


class TestCredencialesAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        base = rutas.NVME_PRUEBAS
        os.makedirs(base, exist_ok=True)
        # Un HOME, un estado y un TMPDIR nuevos para esta única ejecución. La prueba
        # no reutiliza artefactos de keychain ni estado de otra suite.
        tmp = tempfile.mkdtemp(prefix="gestor-cred-", dir=base)
        self.addCleanup(shutil.rmtree, tmp, True)
        home = os.path.join(tmp, "home")
        os.makedirs(home, exist_ok=True)
        os.makedirs(os.path.join(tmp, "estado"), exist_ok=True)  # GESTOR_PRUEBA: debe existir (la guardia aborta si no)
        nvme = entorno.volumen_de_sandbox(os.path.join(tmp, "estado"))
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_credenciales", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={"PATH": "/usr/bin:/bin:/opt/homebrew/bin", "HOME": home,
                                "TMPDIR": tmp, "GESTOR_PRUEBA": os.path.join(tmp, "estado"),
                                "GESTOR_PRUEBA_RAIZ": nvme,
                                "GESTOR_TMP_PRUEBAS": tmp, "BRIDA_TMP": rutas.BRIDA_TMP,
                                "GESTOR_TEST_INTERNO": "1",
                                "PYTHONDONTWRITEBYTECODE": "1"})
        if r.returncode:
            # La salida completa puede incluir datos de prueba; solo se conservan
            # nombres de test, marcos del propio módulo y el tipo de excepción.
            salida = (r.stderr or "") + "\n" + "\n".join((r.stdout or "").splitlines()[-30:])
            tests = re.findall(r"^\s*(test_\w+) \([^\n]+\) \.\.\. (FAIL|ERROR)$", salida, re.MULTILINE)
            marcos = re.findall(r'File "([^"\n]+)", line (\d+), in (\w+)', salida)
            marcos = [(Path(ruta).name, linea, funcion) for ruta, linea, funcion in marcos[-3:]]
            tipos = re.findall(r"^([A-Za-z][A-Za-z0-9_]*(?:Error|Exception))(?::|$)", salida, re.MULTILINE)
            detalle = f"tests={tests[-3:]}; marcos={marcos}; excepciones={tipos[-3:]}"
            self.fail(f"falló la suite aislada en un único intento (rc={r.returncode}; {detalle}); salida omitida")

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo. No vuelca la
        # salida del subproceso: puede contener secretos (ver el assertEqual de arriba).
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, "el subproceso no ejecutó ningún test")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


if INTERNO:
    from gestor_modelos import credenciales as c, rutas  # noqa: E402
    _TMP = rutas.PRUEBA


class _ConSecurityFalso(unittest.TestCase):
    """Llavero temporal y doble de `security`: ninguna prueba ejecuta el binario ni toca el real.

    El doble se inyecta en `credenciales._ejecutar` y el llavero temporal vive dentro del espacio
    de pruebas que declara `GESTOR_TMP_PRUEBAS`, que es la única ruta que la guardia del producto
    acepta en modo aislado.
    """

    def setUp(self):
        base = os.environ.get("GESTOR_TMP_PRUEBAS", "")
        raiz_config = os.path.realpath(rutas.NVME_PRUEBAS_BASE)
        real_base = os.path.realpath(base) if base else ""
        if not real_base or not (real_base == raiz_config
                                 or real_base.startswith(raiz_config + os.sep)):
            raise RuntimeError("la raíz de pruebas debe estar en el espacio reservado configurado")
        self.dir_llavero = tempfile.mkdtemp(prefix="llavero-", dir=base)
        self.addCleanup(shutil.rmtree, self.dir_llavero, True)
        # Nunca `login.keychain-db` ni `login.keychain`: macOS lo trataría como el llavero de Inicio
        # de sesión del usuario. El doble exige el prefijo y el sufijo de pruebas.
        self.llavero = os.path.join(
            self.dir_llavero, f"brida-prueba-{secrets.token_hex(8)}.keychain-db")
        self.seguridad = entorno.SecurityFalso(self.llavero)
        # `cuentas.json` es del sandbox y lo comparten las pruebas de la clase: cada una parte sin cuenta.
        for cual in ("hf", "civitai"):
            c._anotar(cual, None)
        anterior = c.LLAVERO_INICIO_SESION
        c.LLAVERO_INICIO_SESION = self.llavero
        self.addCleanup(setattr, c, "LLAVERO_INICIO_SESION", anterior)
        parche = mock.patch.object(c, "_ejecutar", self.seguridad)
        parche.start()
        self.addCleanup(parche.stop)
        global _vigilando_otra_via
        intentos_otra_via.clear()
        _vigilando_otra_via = True
        self.addCleanup(self._cerrar_vigilancia)

    def _cerrar_vigilancia(self):
        global _vigilando_otra_via
        _vigilando_otra_via = False
        self.assertEqual(intentos_otra_via, [], "el producto lanzó security por otra vía")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCredenciales(_ConSecurityFalso):
    def test_llavero_de_prueba_no_usa_nombre_de_inicio(self):
        nombre = os.path.basename(self.llavero)
        self.assertTrue(nombre.startswith("brida-prueba-"), nombre)
        self.assertTrue(nombre.endswith(".keychain-db"), nombre)
        self.assertFalse(nombre.startswith("login.keychain"), nombre)
        self.assertNotIn(os.path.realpath(self.llavero), entorno.llaveros_reales())

    def test_prefijo_de_pruebas(self):
        self.assertTrue(rutas.aislado())
        self.assertTrue(c._servicio("hf").startswith(f"{rutas.LLAVERO}."))

    def test_formato(self):
        self.assertEqual(c.validar_formato("hf", "  " + CLAVE + "\n"), CLAVE)
        for mala in ("hf_corta", "sk-" + "x" * 30, CLAVE + " -A", CLAVE + "\nadd-x",
                     'hf_' + 'a' * 30 + '"'):
            with self.assertRaises(c.ClaveInvalida):
                c.validar_formato("hf", mala)
        c.validar_formato("civitai", "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6")
        with self.assertRaises(c.ClaveInvalida):
            c.validar_formato("civitai", "corta")

    # ── Qué órdenes y argumentos lanza el producto ──────────────────────────────────────────────
    def test_guardar_envia_la_orden_por_stdin_y_la_clave_no_va_en_argv(self):
        c.guardar("hf", CLAVE)
        self.assertEqual(self.seguridad.ordenes(), ["-i", "find-generic-password"])
        self.assertEqual(self.seguridad.argv("-i"), [[*entorno.PREFIJO_SECURITY, "-i"]])
        entradas = self.seguridad.entradas()
        self.assertEqual(len(entradas), 1)
        tokens = shlex.split(entradas[0])
        self.assertEqual(tokens[:2], ["add-generic-password", "-U"])
        self.assertEqual(tokens[-1], self.llavero)
        self.assertEqual(tokens[tokens.index("-a") + 1], c.CUENTA)
        self.assertEqual(tokens[tokens.index("-s") + 1], c._servicio("hf"))
        self.assertEqual(tokens[tokens.index("-l") + 1], "Gestor de modelos: Hugging Face")
        self.assertEqual(tokens[tokens.index("-w") + 1], CLAVE)
        # La clave solo viaja por stdin: ningún argv la lleva.
        for argv, _ in self.seguridad.llamadas:
            self.assertNotIn(CLAVE, " ".join(argv))

    def test_leer_y_existe_consultan_la_misma_cuenta_servicio_y_ruta(self):
        c.guardar("hf", CLAVE)
        self.seguridad.llamadas.clear()
        self.assertEqual(c.leer("hf"), CLAVE)
        self.assertTrue(c.existe("hf"))
        self.assertEqual(self.seguridad.argv("find-generic-password"), [
            [*entorno.PREFIJO_SECURITY, "find-generic-password", "-a", c.CUENTA,
             "-s", c._servicio("hf"), "-w", self.llavero],
            [*entorno.PREFIJO_SECURITY, "find-generic-password", "-a", c.CUENTA,
             "-s", c._servicio("hf"), self.llavero],
        ])

    def test_borrar_quita_el_elemento_y_devuelve_true(self):
        c.guardar("hf", CLAVE)
        self.seguridad.llamadas.clear()
        self.assertTrue(c.borrar("hf"))
        self.assertEqual(self.seguridad.argv("delete-generic-password"), [[
            *entorno.PREFIJO_SECURITY, "delete-generic-password", "-a", c.CUENTA,
            "-s", c._servicio("hf"), self.llavero]])
        self.assertIsNone(c.leer("hf"))
        self.assertFalse(c.existe("hf"))
        self.assertFalse(c.borrar("hf"))

    def test_ciclo_guardar_leer_borrar_sin_argv(self):
        vistos = []
        real = c._ejecutar

        def espia(argv, **kw):
            vistos.append(list(argv))
            return real(argv, **kw)

        with mock.patch.object(c, "_ejecutar", side_effect=espia):
            c.guardar("hf", CLAVE)
            self.assertEqual(c.leer("hf"), CLAVE)
        self.assertTrue(vistos)
        self.assertFalse(any(CLAVE in " ".join(map(str, a)) for a in vistos), "la clave apareció en argv")
        self.assertTrue(c.existe("hf"))
        self.assertTrue(c.borrar("hf"))
        self.assertIsNone(c.leer("hf"))

    def test_ninguna_operacion_del_producto_lanza_security_por_otra_via(self):
        """El único camino al binario es `credenciales._ejecutar`, aquí sustituido por el doble.

        El gancho de auditoría vigila `subprocess.Popen`, `os.posix_spawn` y `os.exec`: cualquier
        intento que nombre `security` se registra y se comprueba al final, de modo que un
        `except Exception` del producto no se lo traga. Una vía directa con `subprocess.Popen`
        (la mutación p4) tiene que caer.
        """
        global _vigilando_otra_via
        intentos_otra_via.clear()
        _vigilando_otra_via = True
        try:
            c.guardar("hf", CLAVE)
            self.assertEqual(c.leer("hf"), CLAVE)
            self.assertTrue(c.existe("hf"))
            self.assertTrue(c.borrar("hf"))
        finally:
            _vigilando_otra_via = False
        self.assertEqual(intentos_otra_via, [], "el producto lanzó security por otra vía")

    # ── Lo que guardó una instalación anterior con otro nombre ──────────────────────────────────
    def con_instalacion_anterior(self) -> str:
        parche = mock.patch.object(rutas, "LLAVERO_ANTERIOR", "org.ejemplo.gestor-antiguo")
        parche.start()
        self.addCleanup(parche.stop)
        instalada = mock.patch.object(rutas, "app_contenedora", lambda: "/Applications/Brida.app")
        instalada.start()
        self.addCleanup(instalada.stop)
        anterior = c._servicios("hf")[1]
        self.assertNotEqual(anterior, c._servicio("hf"))
        self.seguridad.elementos[(c.CUENTA, anterior)] = CLAVE
        return anterior

    def test_la_clave_de_una_instalacion_anterior_se_sigue_leyendo(self):
        self.con_instalacion_anterior()
        self.assertTrue(c.existe("hf"))
        self.assertEqual(c.leer("hf"), CLAVE)

    def test_al_cambiar_la_clave_no_queda_la_anterior_en_el_llavero(self):
        self.con_instalacion_anterior()
        nueva = "hf_" + "b" * 34
        c.guardar("hf", nueva)
        self.assertEqual(self.seguridad.elementos, {(c.CUENTA, c._servicio("hf")): nueva})

    def test_guardar_desde_el_repositorio_no_borra_la_clave_de_la_app_instalada(self):
        anterior = self.con_instalacion_anterior()
        nueva = "hf_" + "b" * 34
        with mock.patch.object(rutas, "app_contenedora", lambda: None):
            c.guardar("hf", nueva)
        self.assertEqual(self.seguridad.elementos,
                         {(c.CUENTA, anterior): CLAVE, (c.CUENTA, c._servicio("hf")): nueva})
        self.assertEqual(c.leer("hf"), nueva)

    def test_quitar_la_clave_quita_tambien_la_anterior(self):
        self.con_instalacion_anterior()
        self.assertTrue(c.borrar("hf"))
        self.assertEqual(self.seguridad.elementos, {})
        self.assertIsNone(c.leer("hf"))

    # ── Cómo interpreta cada salida y qué hace ante cada error ─────────────────────────────────
    def test_elemento_inexistente_se_interpreta_como_ausente(self):
        self.assertIsNone(c.leer("hf"))
        self.assertFalse(c.existe("hf"))
        self.assertFalse(c.borrar("hf"))
        self.assertEqual([codigo for _, codigo in self.seguridad.codigos()],
                         [entorno.CODIGO_NO_EXISTE] * 3)

    def test_llavero_bloqueado_no_inventa_clave_ni_consulta_al_usuario(self):
        self.seguridad.bloqueado = True
        self.assertIsNone(c.leer("hf"))
        self.assertFalse(c.existe("hf"))
        with self.assertRaises(RuntimeError):
            c.guardar("hf", CLAVE)
        self.assertEqual(self.seguridad.elementos, {})
        self.assertEqual([codigo for _, codigo in self.seguridad.codigos()],
                         [entorno.CODIGO_SIN_INTERACCION] * 3)

    def test_guardar_falla_si_la_comprobacion_posterior_no_devuelve_el_valor(self):
        self.seguridad.bloquear_tras_escrituras = 1
        with self.assertRaisesRegex(RuntimeError, "No se pudo guardar"):
            c.guardar("hf", CLAVE)
        # El elemento quedó escrito y el producto lo dice: un reintento lo actualiza con `-U` y termina.
        self.assertEqual(self.seguridad.elementos, {(c.CUENTA, c._servicio("hf")): CLAVE})
        self.seguridad.bloqueado = False
        self.seguridad.bloquear_tras_escrituras = None
        c.guardar("hf", CLAVE)
        self.assertEqual(c.leer("hf"), CLAVE)

    def test_un_timeout_cae_al_respaldo_sin_excepcion(self):
        self.seguridad.sin_respuesta = True
        self.assertIsNone(c.leer("hf"))
        self.assertFalse(c.existe("hf"))
        self.assertFalse(c.borrar("hf"))
        with self.assertRaises(subprocess.TimeoutExpired):
            c.guardar("hf", CLAVE)
        self.assertNotIn("hf", c.estado())

    def test_cancelar_el_dialogo_no_guarda_nada(self):
        with mock.patch.object(c, "pedir_clave", return_value=None):
            self.assertEqual(c.vincular("hf", lambda _: "usuario-de-prueba"),
                             "Cancelado: no se ha guardado nada")
        self.assertEqual(self.seguridad.llamadas, [])
        self.assertFalse(c.existe("hf"))
        self.assertNotIn("hf", c.estado())

    def test_desvincular_cancelado_conserva_la_clave(self):
        c.vincular("hf", lambda _: "usuario-de-prueba", valor=CLAVE)
        with mock.patch.object(c, "confirmar", return_value=False):
            self.assertEqual(c.desvincular("hf"), "Cancelado: la cuenta sigue vinculada")
        self.assertTrue(c.existe("hf"))
        self.assertEqual(c.leer("hf"), CLAVE)
        self.assertIn("hf", c.estado())

    def test_desvincular_borra_la_clave_y_la_anotacion(self):
        c.vincular("hf", lambda _: "usuario-de-prueba", valor=CLAVE)
        self.assertEqual(c.desvincular("hf", preguntar=False),
                         f"Cuenta de {c.NOMBRES['hf']} desvinculada")
        self.assertFalse(c.existe("hf"))
        self.assertNotIn("hf", c.estado())

    def test_vincular_no_guarda_si_el_servicio_la_rechaza(self):
        def rechaza(_):
            raise ValueError("401")
        with self.assertRaises(ValueError):
            c.vincular("hf", rechaza, valor=CLAVE)
        # El servicio rechazó la clave antes de tocar el llavero: no se lanzó ninguna orden.
        self.assertEqual(self.seguridad.ordenes(), [])
        self.assertFalse(c.existe("hf"))
        self.assertNotIn("hf", c.estado())

    def test_vincular_y_estado_sin_secreto(self):
        msg = c.vincular("hf", lambda _: "usuario-de-prueba", valor=CLAVE)
        self.assertIn("vinculada", msg)
        # El doble devuelve la orden leída por stdout: el producto no la muestra ni la registra.
        self.assertNotIn(CLAVE, msg)
        self.assertEqual(c.estado()["hf"]["usuario"], "usuario-de-prueba")
        for raiz, _, archivos in os.walk(_TMP):
            for f in archivos:
                with open(os.path.join(raiz, f), encoding="utf-8", errors="replace") as fh:
                    self.assertNotIn(CLAVE, fh.read())
        self.assertIn("desvinculada", c.desvincular("hf", preguntar=False))
        self.assertNotIn("hf", c.estado())

    # ── Credencial del proxy en el llavero ─────────────────────────────────────────────────────
    def test_la_credencial_del_proxy_viaja_por_el_llavero_y_hay_proxy_distingue_ausente_de_desconocido(self):
        url = "http://usuario:clave@proxy.local:3128"
        with mock.patch.object(c, "_proxy_en_archivo", return_value=False):
            self.assertIs(c.hay_proxy("http"), False)          # 44: sin credencial
            c.guardar_proxy(url, "http")
            self.assertIs(c.hay_proxy("http"), True)
            self.assertEqual(c.leer_proxy("http"), url)
            self.seguridad.bloqueado = True
            self.assertIsNone(c.hay_proxy("http"))             # 36: no se puede comprobar
            self.assertIsNone(c.leer_proxy("http"))
            self.seguridad.bloqueado = False
            c.borrar_proxy("http")
            self.assertIs(c.hay_proxy("http"), False)

    def test_proxy_en_archivo_vacio_se_lee_como_ausente_sin_lanzar(self):
        """Un archivo de proxy vacío (o solo con saltos de línea) no lanza IndexError."""
        with mock.patch.object(c, "_proxy_en_archivo", return_value=True):
            _cual, archivo = c._ranura_proxy("http")
            for contenido in ("", "\n", "   \n"):
                rutas.escribir_sensible(archivo, contenido)
                self.assertIsNone(c.leer_proxy("http"), repr(contenido))
            rutas.escribir_sensible(archivo, "http://usuario:clave@proxy.local:3128\n")
            self.assertEqual(c.leer_proxy("http"), "http://usuario:clave@proxy.local:3128")
            rutas.eliminar_temporal_sensible(archivo)

    def test_un_enlace_como_credencial_de_proxy_es_ilegible_y_hay_proxy_lo_distingue_de_ausente(self):
        """`leer_proxy` devuelve None para «ausente» y para «ilegible»; `hay_proxy` los separa."""
        with mock.patch.object(c, "_proxy_en_archivo", return_value=True):
            _cual, archivo = c._ranura_proxy("http")
            self.assertIs(c.hay_proxy("http"), False, "ausente")
            rutas.escribir_sensible(archivo + ".real", "http://usuario:clave@proxy.local:3128\n")
            os.symlink(archivo + ".real", archivo)
            try:
                self.assertIsNone(c.leer_proxy("http"))
                self.assertIsNone(c.hay_proxy("http"), "ilegible no es «sin credencial»")
            finally:
                os.unlink(archivo)
                os.unlink(archivo + ".real")
            self.assertIs(c.hay_proxy("http"), False)

    def test_dialogos_compilan(self):
        from gestor_modelos import dialogos
        for guion in dialogos.GUIONES:
            with tempfile.NamedTemporaryFile(suffix=".scpt") as f:
                r = subprocess.run(["/usr/bin/osacompile", "-e", guion, "-o", f.name], capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, r.stderr)


class TestValidarLlaveroEnModoPrueba(unittest.TestCase):
    """En modo prueba, _validar_llavero solo acepta un llavero temporal dentro de NVME_PRUEBAS_BASE.
    Es una prueba pura: no llama a `security` ni toca llaveros reales."""

    def _validar(self, llavero, raiz, base=None):
        from gestor_modelos import credenciales as c
        with mock.patch.object(c.rutas, "aislado", return_value=True), \
                mock.patch.object(c, "LLAVERO_INICIO_SESION", llavero), \
                mock.patch.dict(os.environ, {"GESTOR_TMP_PRUEBAS": raiz}), \
                mock.patch.object(c.rutas, "NVME_PRUEBAS_BASE", base or rutas.NVME_PRUEBAS_BASE):
            c._validar_llavero()

    def test_llavero_externo_a_la_raiz_de_pruebas_se_rechaza(self):
        base = os.path.realpath(rutas.NVME_PRUEBAS_BASE)
        # Fuera de la raíz de pruebas, a su mismo nivel. No se usa TMPDIR: en el subproceso aislado
        # TMPDIR apunta dentro de la raíz de pruebas.
        externo = tempfile.mkdtemp(prefix="llavero-externo-", dir=os.path.dirname(base))
        self.addCleanup(shutil.rmtree, externo, True)
        self.assertFalse(os.path.realpath(externo).startswith(base + os.sep),
                         "precondición: el directorio externo debe quedar fuera de NVME_PRUEBAS_BASE")
        with self.assertRaisesRegex(RuntimeError, "llavero temporal"):
            self._validar(os.path.join(externo, "prueba.keychain-db"), externo)

    def test_llavero_dentro_de_la_raiz_de_pruebas_se_acepta(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        interno = tempfile.mkdtemp(prefix="llavero-control-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, interno, True)
        self._validar(os.path.join(interno, "prueba.keychain-db"), interno)

    def test_llavero_fuera_de_la_raiz_pero_bajo_la_base_se_rechaza(self):
        """Llavero dentro del espacio de pruebas pero fuera de la raíz declarada: debe rechazarse."""
        raiz = tempfile.mkdtemp(prefix="raiz-declarada-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, raiz, True)
        hermano = tempfile.mkdtemp(prefix="llavero-hermano-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, hermano, True)
        with self.assertRaisesRegex(RuntimeError, "llavero temporal"):
            self._validar(os.path.join(hermano, "prueba.keychain-db"), raiz)

    def test_la_raiz_de_pruebas_bajo_un_enlace_simbolico_se_acepta(self):
        """`BRIDA_TMP` puede vivir bajo un componente enlazado (p. ej. `/tmp` → `/private/tmp`):
        la base configurada sin resolver no coincide con la raíz resuelta y la guarda rechazaba un
        llavero temporal legítimo. La comparación resuelve ambos lados, como `rutas._raiz_pruebas`."""
        contenedor = tempfile.mkdtemp(prefix="enlace-simbolico-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, contenedor, True)
        real = os.path.join(contenedor, "raiz-resuelta")
        os.makedirs(real)
        alias = os.path.join(contenedor, "raiz-enlazada")
        os.symlink(real, alias)
        interno = tempfile.mkdtemp(prefix="llavero-enlace-", dir=real)
        # La base configurada pasa por el enlace; la raíz del llavero, no: solo coincide si se resuelve.
        self._validar(os.path.join(interno, "prueba.keychain-db"), interno, base=alias)


if __name__ == "__main__":
    unittest.main()
