"""Estado del sistema para la app. Pruebas aisladas con GESTOR_PRUEBA y sin red.

Ninguna prueba toca el Llavero real (solo presencia sí/no), abre puertos ni lee rutas arbitrarias:
todas las fuentes se inyectan como dobles. Las formas con diálogo de cuenta quedan fuera del contrato.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import idioma_frases, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_app_sistema",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-b6-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stderr[-4000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCuentas(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema

    def test_estado_redactado_y_ambos_proveedores(self):
        estado = {
            "hf": {
                "vinculada": True,
                "usuario": "AnaEjemplo",
                "fecha": "2026-11-23 17:05:08",
            },
            "civitai": {"vinculada": False, "usuario": None, "fecha": None},
        }
        sal = self.mod.cuentas(
            estado=lambda: estado,
            origen=lambda proveedor: "llavero" if estado.get(proveedor, {}).get("vinculada") else "sin_clave",
            respaldo=lambda _: False,
        )
        self.assertEqual(set(sal), {"hf", "civitai", "error"})
        self.assertIsNone(sal["error"])
        self.assertEqual(
            sal["hf"],
            {
                "vinculada": True,
                "usuario": "AnaEjemplo",
                "fecha": "2026-11-23 17:05:08",
                "origen": "llavero",
            },
        )
        self.assertEqual(
            sal["civitai"],
            {"vinculada": False, "usuario": None, "fecha": None, "origen": "sin_clave"},
        )

    def test_nunca_devuelve_campos_extra_ni_tokens(self):
        estado = {
            "hf": {
                "vinculada": True,
                "usuario": "u",
                "fecha": "f",
                "token": "hf_SECRETO_NO_DEBE_SALIR",
                "clave": "xyz",
            }
        }
        sal = self.mod.cuentas(
            estado=lambda: estado, origen=lambda _: "llavero", respaldo=lambda _: False
        )
        self.assertEqual(set(sal["hf"]), {"vinculada", "usuario", "fecha", "origen"})
        self.assertNotIn("SECRETO", json.dumps(sal))

    def test_proveedor_desconocido_se_ignora_y_ambos_conocidos_siempre(self):
        sal = self.mod.cuentas(
            estado=lambda: {"otro": {"vinculada": True}, "hf": {"vinculada": True}},
            origen=lambda proveedor: "llavero" if proveedor == "hf" else "sin_clave",
            respaldo=lambda _: False,
        )
        # «otro» se descarta; los dos proveedores conocidos llevan siempre su fila y su origen.
        self.assertEqual(set(sal), {"hf", "civitai", "error"})
        self.assertEqual(
            sal["hf"], {"vinculada": True, "usuario": None, "fecha": None, "origen": "llavero"}
        )
        self.assertEqual(
            sal["civitai"],
            {"vinculada": False, "usuario": None, "fecha": None, "origen": "sin_clave"},
        )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMotores(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema
        self.registro = {
            "omlx": {"nombre": "oMLX", "tipo": "chat", "gestion": "actualizador"},
            "sd-cpp": {
                "nombre": "stable-diffusion.cpp",
                "tipo": "imagen",
                "gestion": "registro",
                "salud": "/v1/models",
                "origen": {
                    "tipo": "github-release",
                    "repo": "leejet/stable-diffusion.cpp",
                },
            },
        }
        self.versiones = {"omlx": "0.8.3"}
        self.estados = {
            "omlx": {"instalada": "0.8.3", "publicada": "0.9.0", "resultado": "al día"},
            "sd-cpp": {"publicada": "master-abc"},
        }
        self.instalados = {"sd-cpp": {"sha256": "abc123"}}
        self.vi = lambda ident: {"omlx": "0.8.3"}.get(ident)
        self.catalogo = {
            "m1": {"motor": "omlx", "motores": ["omlx", "mlx-serve"]},
            "m2": {"motor": "sd-cpp", "motores": []},
        }

    def _llamar(self, **kw):
        base = dict(
            registro=lambda: self.registro,
            versiones=lambda: self.versiones,
            estados=lambda: self.estados,
            instalados=lambda: self.instalados,
            version_instalada=self.vi,
            catalogo=lambda: self.catalogo,
            ahora=lambda: "2026-11-24T10:00:00+00:00",
            bloqueados=lambda: {},
            leer_origen=lambda spec, instalada=None: None,
            registro_runtimes=lambda: [],
            lmstudio=lambda: {"instalado": False},
        )
        base.update(kw)
        return self.mod.motores(**base)

    def test_dice_que_modelos_siguen_con_otra_version(self):
        """Al actualizar un motor, lo que ya estaba encendido sigue con la que tenía hasta que se vuelva a encender."""
        ident = self._llamar()["motores"][0]["id"]
        for instalada, siguen in (("1.9.2", [{"modelo": "uno", "version": "1.9.1"}]), ("1.9.1", [{"modelo": "dos", "version": "1.9.2"}])):
            m = self._llamar(en_marcha={ident: [("uno", "1.9.1"), ("dos", "1.9.2")]}, version_instalada=lambda i, v=instalada: v)["motores"][0]
            self.assertEqual((m["id"], m["siguen_con"]), (ident, siguen))

    def test_forma_y_claves_del_contrato(self):
        sal = self._llamar()
        self.assertEqual(
            set(sal), {"version_contrato", "capturado", "motores", "mlx", "error"}
        )
        self.assertEqual(sal["version_contrato"], 1)
        self.assertEqual(sal["capturado"], "2026-11-24T10:00:00+00:00")
        self.assertEqual(len(sal["motores"]), 2)
        claves = {
            "id",
            "version_instalada",
            "version_disponible",
            "origen_oficial",
            "sha256",
            "estado",
            "situacion",
            "situacion_detalle",
            "salud",
            "modelos_compatibles",
            "canal",
            "canal_motivo",
            "verificacion",
            "comprobado",
            "actualizacion_pendiente",
            "modalidades",          # `motores` (aditivo)
            "tipo", "alias", "modelos", "modelos_conocidos",   # `motores` (aditivos)
            "instalable", "motivo_no_instalable",   # La app no propone lo que `motor instalar`
                                                    # rechazaría
            "aviso_memoria",        # Aviso de rendimiento por falta de memoria (aditivo)
            "avisos_seguridad",     # Avisos OSV del entorno instalado (aditivo)
            "frenos", "version_segura", "version_propia", "desinstalable", "motivo_no_desinstalable", "desinstalado",
            "motivo_fijacion",      # Por qué un motor no se actualiza solo (aditivo)
            "modelos_en_version_anterior",   # Modelos que siguen en la versión anterior (aditivo)
            "version_en_disco",     # Versión en la carpeta sin ninguna activa (aditivo)
            "siguen_con",           # Modelos encendidos que aún van con otra versión, y con cuál (aditivo)
        }
        for m in sal["motores"]:
            self.assertEqual(set(m), claves)
            self.assertIsInstance(m["modalidades"], list)
            self.assertIn(m["tipo"], ("motor", "runtime_dedicado", "servicio", "adaptador"))

    def test_fila_lmstudio_con_claves_aditivas(self):
        """La fila externa añade sus campos sin cambiarla para los demás motores."""
        detalle = {
            "instalado": True, "estado": "en marcha", "mensaje": "En marcha con 1 modelo disponible.",
            "modelos": ["modelo"], "puerto": 1234, "modelos_dir": "/Volumes/DiscoExterno/AI/lmstudio",
            "en_troncal": True, "app": "/Applications/Bionic.app", "version": "0.3.31",
        }
        sal = self._llamar(lmstudio=detalle)
        fila = next(m for m in sal["motores"] if m["id"] == "lmstudio")
        base_comun = {
            "id", "version_instalada", "version_disponible", "origen_oficial", "sha256", "estado", "situacion", "situacion_detalle",
            "salud", "modelos_compatibles", "canal", "canal_motivo", "verificacion", "comprobado",
            "actualizacion_pendiente", "modalidades", "tipo", "alias", "modelos", "modelos_conocidos",
            "instalable", "motivo_no_instalable", "motivo_fijacion", "modelos_en_version_anterior",
        }
        extras = {"externo", "prioridad", "modelos_dir", "modelos_en_troncal", "app_ruta",
                  "aviso_almacenamiento", "aviso_configuracion", "aviso_abrir", "abrir_app",
                  "mensaje", "gestion", "estado_servicio"}
        self.assertEqual(set(fila) - extras, base_comun)
        self.assertEqual((fila["externo"], fila["gestion"]), (True, "servicio-externo"))
        self.assertNotEqual(fila.get("prioridad"), "ultima")

    def test_canal_procedencia_y_pendiente(self):
        """Aditivo: canal y motivo, hash del ORIGEN.txt, comprobación de runtimes-locales."""
        sha = "0" * 63 + "f"
        self.registro.update({
            "exp": {"gestion": "actualizador", "experimental": True,
                    "origen": {"tipo": "github-commit", "repo": "a/b", "rama": "main", "commit": "95e315c8" + "0" * 32}},
            "blq": {"gestion": "actualizador"},
            "rt": {"gestion": "actualizador", "actualizador": "runtimes-locales",
                   "origen": {"tipo": "github-release", "repo": "c/d", "mantenedor": "runtimes-locales"}},
            "str": {"gestion": "actualizador"},
        })
        self.estados.update({"str": {"instalada": "0.1.66", "publicada": "0.1.67", "comprobado": "2026-11-24 14:35:48",
                                     "resultado": "0.1.67 disponible; espero a que no haya modelos cargados"},
                             "exp": {"publicada": None, "resultado": "al día (experimental)"}})
        vi = {"omlx": "0.8.3", "exp": "c-95e315c", "blq": "1.7.2", "rt": "/home/x/AI/runtimes/rt/b12676",
              "str": "0.1.66"}
        lineas = ["[2026-11-24 14:28:01]   ✔ b12676 verificada e instalada en ~/AI/runtimes/rt/b12676",
                  "[2026-11-24 14:28:01] rt: b12675 → b12676 (la anterior queda de respaldo)",
                  "[2026-11-24 14:28:04] otro: al día (v9)"]
        por_id = {m["id"]: m for m in self._llamar(
            version_instalada=vi.get,
            bloqueados=lambda: {"blq": "bloqueado hasta el issue #735", "exp": "sin probar todavía"},
            leer_origen=lambda spec, instalada=None: f"asset oficial sha256 {sha} (digest)" if instalada == "1.7.2" else None,
            registro_runtimes=lambda: lineas)["motores"]}
        self.assertEqual((por_id["blq"]["canal"], por_id["blq"]["canal_motivo"]), ("bloqueado", "bloqueado hasta el issue #735"))
        self.assertEqual((por_id["blq"]["sha256"], por_id["blq"]["verificacion"]), (sha, f"asset oficial sha256 {sha} (digest)"))
        self.assertEqual(por_id["exp"]["canal"], "experimental")
        self.assertIn("commit fijado 95e315c", por_id["exp"]["canal_motivo"])
        self.assertEqual((por_id["exp"]["version_disponible"], por_id["exp"]["actualizacion_pendiente"]), ("c-95e315c", False))
        rt = por_id["rt"]
        self.assertEqual((rt["version_instalada"], rt["version_disponible"], rt["comprobado"]),
                         ("b12676", "b12676", "2026-11-24 14:28:01"))
        self.assertIs(rt["actualizacion_pendiente"], False)
        self.assertIn("comprobada al instalar", rt["verificacion"])
        self.assertIs(por_id["str"]["actualizacion_pendiente"], True)
        self.assertEqual(por_id["omlx"]["canal"], "estable")
        self.assertIsNone(por_id["sd-cpp"]["actualizacion_pendiente"])   # no instalado

    def test_nunca_ofrece_una_version_anterior_a_la_instalada(self):
        """Una lectura vieja de lo publicado puede decir «disponible» de algo anterior a lo que ya hay."""
        casos = [("b13638", "b13056", "b13056 disponible", False),
                 ("26.12.6", "v26.12.2", "v26.12.2 disponible", False),
                 ("26.12.2", "v26.12.6", "", True),
                 ("1.9.0", "1.9.0", "1.9.0 disponible", False),
                 ("c-95e315c", None, "0d11f3a disponible", True),
                 ("0.8.3", None, "al día", False)]
        for instalada, publicada, resultado, espera in casos:
            with self.subTest(instalada=instalada, publicada=publicada):
                self.assertIs(self.mod._pendiente(instalada, publicada, resultado), espera)

    def test_versiones_origen_hash_y_compatibilidad(self):
        por_id = {m["id"]: m for m in self._llamar()["motores"]}
        self.assertEqual(por_id["omlx"]["version_instalada"], "0.8.3")
        self.assertEqual(por_id["omlx"]["version_disponible"], "0.9.0")
        self.assertEqual(por_id["omlx"]["estado"], "al día")
        self.assertIsNone(por_id["omlx"]["origen_oficial"])
        self.assertEqual(por_id["omlx"]["modelos_compatibles"], ["m1"])
        self.assertIsNone(por_id["sd-cpp"]["version_instalada"])
        self.assertEqual(por_id["sd-cpp"]["version_disponible"], "master-abc")
        self.assertEqual(por_id["sd-cpp"]["estado"], "no instalado")
        self.assertEqual(
            por_id["sd-cpp"]["origen_oficial"], "leejet/stable-diffusion.cpp"
        )
        self.assertEqual(por_id["sd-cpp"]["sha256"], "abc123")
        self.assertEqual(por_id["sd-cpp"]["modelos_compatibles"], ["m2"])
        self.assertIs(por_id["sd-cpp"]["instalable"], True)
        self.assertIsNone(por_id["sd-cpp"]["motivo_no_instalable"])
        self.assertIs(por_id["omlx"]["instalable"], False)       # actualizador: lo lleva su mantenedor
        self.assertIn("propio mantenedor", por_id["omlx"]["motivo_no_instalable"])

    def test_version_en_disco_solo_sin_ninguna_activa(self):
        por_id = {m["id"]: m for m in self._llamar(version_en_disco=lambda ident: f"{ident}-1.0")["motores"]}
        self.assertEqual((por_id["omlx"]["version_instalada"], por_id["omlx"]["version_en_disco"]), ("0.8.3", None))
        self.assertEqual((por_id["sd-cpp"]["version_instalada"], por_id["sd-cpp"]["version_en_disco"]), (None, "sd-cpp-1.0"))

    def test_una_carpeta_de_cache_o_a_medias_no_es_una_version(self):
        from gestor_modelos import motores

        with tempfile.TemporaryDirectory() as base, parches_motores.parchear(motores, "carpeta", return_value=base):
            for nombre in (".cache", "notas", "9.0.0.incoming"):
                os.makedirs(os.path.join(base, nombre))
            self.assertIsNone(motores.version_en_disco("sd-cpp"))
            for nombre, fecha in (("2.9.0", 200), ("3.0.0", 100)):
                os.makedirs(os.path.join(base, nombre))
                os.utime(os.path.join(base, nombre), (fecha, fecha))
            self.assertEqual(motores.version_en_disco("sd-cpp"), "2.9.0")

    def test_salud_solo_si_instalado_y_sin_ordenes_prohibidas(self):
        import inspect

        sal = self._llamar(version_instalada=lambda ident: "master-abc")
        sd = {m["id"]: m for m in sal["motores"]}["sd-cpp"]
        self.assertEqual(sd["salud"], "/v1/models")
        codigo = inspect.getsource(self.mod.motores)
        for prohibida in (
            "sincronizar",
            "contexto",
            "razonamiento",
            "motor(",
            "imponer",
            "activar",
            "ssh",
            "urllib",
            "subprocess",
        ):
            self.assertNotIn(prohibida, codigo)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHarnesses(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema
        base = "/home/usuario/.minimax"
        self.reg = {
            "mcode": {
                "puerto": 8790,
                "backend": 8791,
                "pid": f"{base}/mcode-servidor.pid",
                "socket": f"{base}/mcode.sock",
                "log": f"{base}/mcode.log",
            },
            "omp": {
                "puerto": 8792,
                "backend": 8793,
                "pid": "/ruta/arbitraria/pid",
                "socket": "/tmp/x.sock",
                "log": "/tmp/x.log",
            },
            "dsh": {
                "puerto": 8798,
                "backend": 8799,
                "pid": f"{base}/dsh.pid",
                "socket": f"{base}/dsh.sock",
                "log": f"{base}/dsh.log",
            },
        }
        self.validar = lambda ruta, tipo: (
            ruta if isinstance(ruta, str) and ruta.startswith(base) else None
        )
        self.pid = lambda ruta: 1234 if ruta and ruta.endswith(".pid") else None
        self.health = lambda p, ident=None: (
            {
                "modelo": "inkling-2-mini",
                "en_vuelo": False,
                "ultima_actividad": "2026-11-24T09:58:00+00:00",
            }
            if p == 8790
            else None
        )
        self.slots = lambda p, ident=None: (
            [{"is_processing": True}, {"is_processing": False}] if p == 8790 else None
        )
        self.conexiones = lambda p, ident=None: 3 if p == 8790 else None
        self.mtime = lambda: "2026-11-24T09:59:00+00:00"
        self.escucha = lambda p: p in (8790, 8792)

    def _llamar(self, **kw):
        base = dict(
            instancias=lambda: self.reg,
            validar_ruta=self.validar,
            resolver_pid=self.pid,
            health=self.health,
            slots=self.slots,
            conexiones=self.conexiones,
            mtime=self.mtime,
            escucha=self.escucha,
            ahora=lambda: "2026-11-24T10:00:00+00:00",
        )
        base.update(kw)
        return self.mod.harnesses(**base)

    def test_forma_y_claves_del_contrato(self):
        sal = self._llamar()
        self.assertEqual(
            set(sal), {"version_contrato", "capturado", "instancias", "error"}
        )
        self.assertEqual(sal["capturado"], "2026-11-24T10:00:00+00:00")
        self.assertEqual(len(sal["instancias"]), 3)
        claves = {
            "id",
            "backend",
            "puerto",
            "pid",
            "pid_archivo",
            "socket",
            "log",
            "estado",
            "modelo",
            "trabajando",
            "slots_activos",
            "conexiones",
            "registro_mtime",
            "ultima_actividad",
            "actividad_fuente",   # aditivos: de dónde sale la última actividad
            "ultimo_modelo",
        }
        for inst in sal["instancias"]:
            self.assertEqual(set(inst), claves)

    def test_pid_resuelto_y_rutas_validadas(self):
        por_id = {x["id"]: x for x in self._llamar()["instancias"]}
        mcode = por_id["mcode"]
        self.assertEqual(mcode["pid"], 1234)
        self.assertTrue(mcode["pid_archivo"].endswith("mcode-servidor.pid"))
        self.assertEqual(mcode["backend"], "8791")
        self.assertEqual(mcode["puerto"], 8790)
        self.assertEqual(mcode["estado"], "activo")
        self.assertEqual(mcode["modelo"], "inkling-2-mini")
        self.assertIs(mcode["trabajando"], True)
        self.assertEqual(mcode["slots_activos"], 2)
        self.assertEqual(mcode["conexiones"], 3)
        # Una ranura procesando: la actividad es ahora (antes se daba la marca del /health, más antigua).
        self.assertEqual(mcode["ultima_actividad"], "2026-11-24T10:00:00+00:00")
        self.assertEqual(mcode["actividad_fuente"], "en_curso")
        omp = por_id["omp"]
        self.assertIsNone(omp["pid"])
        self.assertIsNone(omp["pid_archivo"])
        self.assertIsNone(omp["socket"])
        self.assertEqual(omp["estado"], "desconocido")
        self.assertIsNone(omp["slots_activos"])
        self.assertEqual(por_id["dsh"]["estado"], "inactivo")

    def test_health_solo_no_basta_para_decir_activo(self):
        por_id = {
            x["id"]: x
            for x in self._llamar(
                slots=lambda p, ident=None: None, conexiones=lambda p, ident=None: None
            )["instancias"]
        }
        self.assertEqual(por_id["mcode"]["estado"], "desconocido")
        self.assertIsNone(por_id["mcode"]["slots_activos"])

    def _gestor_real(self, **salud):
        """/health tal como lo da mcode-servidor en modo instancia, solo en 8790."""
        base = {"status": "ok", "instancia": "mcode", "modelo": None, "sesiones": 2, "en_vuelo": 0}
        base.update(salud)
        return lambda p, ident=None: dict(base) if p == 8790 else None

    def test_gestor_confirmado_por_tres_senales_es_activo(self):
        """Puerto que escucha + /health «ok» de ESTA instancia + PID vivo de un gestor = activo, aunque no haya
        /slots ni conexiones.json (los gestores no tienen ninguno de los dos)."""
        sal = {x["id"]: x for x in self._llamar(
            health=self._gestor_real(modelo="inkling-2-mini", en_vuelo=1), slots=lambda p, ident=None: None,
            conexiones=lambda p, ident=None: None, gestor_vivo=lambda pid, ident: pid == 1234,
            peticiones=lambda: {})["instancias"]}
        m = sal["mcode"]
        self.assertEqual((m["estado"], m["modelo"], m["trabajando"]), ("activo", "inkling-2-mini", True))
        self.assertEqual((m["slots_activos"], m["conexiones"]), (1, 2))
        self.assertEqual((m["ultima_actividad"], m["actividad_fuente"]), ("2026-11-24T10:00:00+00:00", "en_curso"))

    def test_sin_las_tres_senales_no_es_activo(self):
        casos = {
            "otra instancia en el puerto": dict(health=self._gestor_real(instancia="omp"),
                                                gestor_vivo=lambda pid, ident: True),
            "el PID no es un gestor": dict(health=self._gestor_real(), gestor_vivo=lambda pid, ident: False),
            "el gestor no dice ok": dict(health=self._gestor_real(status="cargando"),
                                         gestor_vivo=lambda pid, ident: True),
            "la comprobación del PID falla": dict(health=self._gestor_real(),
                                                  gestor_vivo=lambda pid, ident: 1 / 0),
        }
        for motivo, kw in casos.items():
            sal = {x["id"]: x for x in self._llamar(
                slots=lambda p, ident=None: None, conexiones=lambda p, ident=None: None,
                peticiones=lambda: {}, **kw)["instancias"]}
            self.assertEqual(sal["mcode"]["estado"], "desconocido", motivo)
            self.assertIsNone(sal["mcode"]["slots_activos"], motivo)
            self.assertIsNone(sal["mcode"]["conexiones"], motivo)

    def test_el_gestor_es_quien_escucha_en_el_puerto(self):
        """El PID del fichero se confirma por quién escucha en el puerto (`lsof -t`), nunca por su línea de órdenes.
        Este proceso escucha en un socket propio; en otro puerto, o con otro PID, no se confirma."""
        import socket

        from gestor_modelos import estado_sistema as es

        with socket.socket() as oyente, socket.socket() as libre:
            oyente.bind(("127.0.0.1", 0))
            oyente.listen()
            libre.bind(("127.0.0.1", 0))
            puerto, otro = oyente.getsockname()[1], libre.getsockname()[1]
            self.assertTrue(es._gestor_vivo(os.getpid(), "mcode", puerto))
            self.assertFalse(es._gestor_vivo(os.getpid(), "mcode", otro))
            self.assertFalse(es._gestor_vivo(os.getpid() + 999999, "mcode", puerto))
            self.assertFalse(es._gestor_vivo(os.getpid(), "mcode", None))
            self.assertFalse(es._gestor_vivo("1", "mcode", puerto))

    def test_ultima_actividad_real_y_nunca_la_fecha_del_registro(self):
        peticiones = lambda: {"mcode": {"ts": 1795541841.2, "modelo": "inkling-2-mini"},
                              "dsh": {"ts": 1795500000.0, "modelo": "qwen3.5-0.8b"}}
        sal = {x["id"]: x for x in self._llamar(
            health=self._gestor_real(), slots=lambda p, ident=None: None, conexiones=lambda p, ident=None: None,
            gestor_vivo=lambda pid, ident: True, peticiones=peticiones)["instancias"]}
        m = sal["mcode"]
        self.assertEqual((m["estado"], m["trabajando"]), ("activo", False))
        self.assertEqual((m["ultima_actividad"], m["actividad_fuente"]), ("2026-11-24T17:37:21+00:00", "peticion"))
        self.assertEqual((m["modelo"], m["ultimo_modelo"]), (None, "inkling-2-mini"))
        d = sal["dsh"]   # el puerto no escucha: parado, pero con su última petición real
        self.assertEqual((d["estado"], d["ultimo_modelo"]), ("inactivo", "qwen3.5-0.8b"))
        self.assertEqual(d["actividad_fuente"], "peticion")
        o = sal["omp"]   # sin peticiones conocidas: sin dato, nunca la fecha de instancias.json
        self.assertIsNone(o["ultima_actividad"])
        self.assertIsNone(o["actividad_fuente"])
        self.assertEqual(o["registro_mtime"], "2026-11-24T09:59:00+00:00")

    def test_ultimas_peticiones_lee_solo_la_cola_y_toma_la_mas_reciente(self):
        ruta = os.path.join(tempfile.mkdtemp(prefix="peticiones-", dir=rutas.NVME_PRUEBAS), "peticiones.jsonl")
        lineas = [{"ts": 10.0 + i, "instancia": "omp" if i % 2 else "mcode", "modelo": f"m{i}"} for i in range(200)]
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("".join(json.dumps(x) + "\n" for x in lineas) + "{roto\n")
        ultimas = self.mod._ultimas_peticiones(ruta, max_bytes=4096)
        self.assertEqual(ultimas["omp"], {"ts": 209.0, "modelo": "m199"})
        self.assertEqual(ultimas["mcode"], {"ts": 208.0, "modelo": "m198"})
        self.assertEqual(self.mod._ultimas_peticiones(ruta + ".no"), {})

    def test_validador_real_rechaza_fuera_de_raices_y_acepta_conocida(self):
        with mock.patch.dict(os.environ, {"HOME": "/home/usuario"}):
            raices = self.mod._raices_conocidas()
        buena = os.path.join(raices[0], "servidor.pid")
        self.assertEqual(self.mod._validar_ruta(buena, "pid", raices=raices), buena)
        self.assertIsNone(
            self.mod._validar_ruta("/tmp/servidor.pid", "pid", raices=raices)
        )
        self.assertIsNone(self.mod._validar_ruta(buena, "log", raices=raices))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestActividad(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema
        self.brutos = [
            {
                "id": "evt-1",
                "fecha": "2026-11-24T09:00:00+00:00",
                "fuente": "vigilante.json",
                "severidad": "info",
                "tipo": "captura",
                "resumen": "sin cambios",
                "operacion_id": "0123456789abcdef",
                "detalle": None,
            },
            {
                "id": "evt 2/../",
                "fecha": "2026-11-24T08:00:00+00:00",
                "fuente": "../../etc/passwd",
                "severidad": "critico",
                "tipo": "<script>",
                "resumen": "token hf_ABCDEF1234567890 detectado",
                "detalle": "Bearer abcdef1234567890 y prompt: escribe esto https://x.test/?t=SECRETO",
            },
        ]

    def _llamar(self, **kw):
        base = dict(
            fuentes=lambda: self.brutos, ahora=lambda: "2026-11-24T10:00:00+00:00"
        )
        base.update(kw)
        return self.mod.actividad(**base)

    def test_forma_y_claves_del_contrato(self):
        sal = self._llamar()
        self.assertEqual(
            set(sal), {"version_contrato", "capturado", "eventos", "error"}
        )
        self.assertEqual(sal["capturado"], "2026-11-24T10:00:00+00:00")
        claves = {
            "id",
            "fecha",
            "fuente",
            "severidad",
            "tipo",
            "resumen",
            "operacion_id",
            "resultado",
            "detalle_redactado",
            "frase",
            "etapas",
            "reintento",
        }
        for e in sal["eventos"]:
            self.assertEqual(set(e), claves)
            self.assertIn(e["severidad"], ("info", "aviso", "error"))

    def test_dice_de_que_habla_cada_suceso_aunque_el_texto_se_traduzca(self):
        casos = (("Reintento de la descarga de un modelo", ["descarga"], True), ("carga completada", ["carga"], False),
                 ("Motor instalado; cargando", ["instalacion", "carga"], False), ("generó 48 tokens", ["generacion"], False),
                 ("recarga pendiente", [], False), (None, [], False))
        brutos = [{**self.brutos[0], "resumen": resumen, "detalle": None} for resumen, *_ in casos]
        dicho = idioma_frases.respuesta(self._llamar(fuentes=lambda: brutos), "en")
        self.assertEqual([(e["etapas"], e["reintento"]) for e in dicho["eventos"]], [(etapas, otro) for _, etapas, otro in casos])

    def test_el_resultado_de_una_operacion_llega_y_lo_demas_no_lo_inventa(self):
        for dado, esperado in (("cancelado", "cancelado"), ("en_curso", "en_curso"), ("completado", "completado"),
                               ("raro", None), (None, None)):
            with self.subTest(dado=dado):
                brutos = [{**self.brutos[0], "resultado": dado}]
                sal = self.mod.actividad(ahora=lambda: "2026-11-24T10:00:00+00:00", fuentes=lambda b=brutos: b)
                self.assertEqual(sal["eventos"][0]["resultado"], esperado)

    def test_operacion_id_s94_se_conserva_y_normaliza(self):
        sal = self._llamar()
        self.assertEqual(sal["eventos"][0]["operacion_id"], "0123456789abcdef")
        self.assertIsNone(sal["eventos"][1]["operacion_id"])
        brutos = [{**self.brutos[0], "operacion_id": "no-es-un-id"}]
        invalido = self.mod.actividad(fuentes=lambda: brutos,
                                      ahora=lambda: "2026-11-24T10:00:00+00:00")
        self.assertIsNone(invalido["eventos"][0]["operacion_id"])

    def test_redaccion_de_tokens_prompts_y_urls(self):
        sal = self._llamar()
        segundo = sal["eventos"][1]
        texto = json.dumps(sal, ensure_ascii=False)
        for secreto in (
            "ABCDEF1234567890",
            "abcdef1234567890",
            "SECRETO",
            "escribe esto",
            "../../etc/passwd",
            "<script>",
        ):
            self.assertNotIn(secreto, texto)
        self.assertIn("[redactado]", segundo["resumen"])
        self.assertIn("[redactado]", segundo["detalle_redactado"])

    def test_campos_invalidos_se_normalizan_y_sin_fecha_que_se_entienda_no_sale(self):
        segundo = self._llamar()["eventos"][1]
        self.assertEqual(len(self._llamar(fuentes=lambda: [{**self.brutos[1], "fecha": "no-es-fecha"}])["eventos"]), 0)
        self.assertEqual(segundo["severidad"], "info")
        self.assertNotIn("/", segundo["id"])
        self.assertNotIn("/", segundo["fuente"])
        sin_fuentes = self._llamar(fuentes=lambda: [])["eventos"]
        self.assertEqual(len(sin_fuentes), 1)
        self.assertEqual(sin_fuentes[0]["tipo"], "sin_fuentes")

    def test_sin_llamadas_prohibidas(self):
        import inspect

        codigo = inspect.getsource(self.mod.actividad) + inspect.getsource(
            self.mod.redactar_texto
        )
        for prohibida in (
            "ssh",
            "subprocess",
            "urllib",
            "security",
            "llavero",
            ".sincronizar",
        ):
            self.assertNotIn(prohibida, codigo)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCuentaEscritura(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema
        self.visto = {}

    def _vincular(self, proveedor, comprobar, valor=None):
        self.visto = {"proveedor": proveedor, "valor": valor, "comprobar": comprobar}
        return "Cuenta vinculada"

    def _estado(self):
        return {
            "hf": {
                "vinculada": True,
                "usuario": "AnaEjemplo",
                "fecha": "2026-11-24 10:00:00",
            }
        }

    def test_vincular_exito_sin_token_en_salida(self):
        sal = self.mod.cuenta_vincular(
            {
                "version_contrato": 1,
                "proveedor": "hf",
                "token": "hf_TOKEN_SUPER_SECRETO",
            },
            vincular=self._vincular,
            estado=self._estado,
            comprobar=lambda t: "u",
            validar_formato=lambda p, t: t,
        )
        self.assertEqual(
            set(sal),
            {"version_contrato", "proveedor", "vinculada", "usuario", "fecha", "error"},
        )
        self.assertEqual(sal["version_contrato"], 1)
        self.assertEqual(sal["proveedor"], "hf")
        self.assertIs(sal["vinculada"], True)
        self.assertEqual(sal["usuario"], "AnaEjemplo")
        self.assertEqual(sal["fecha"], "2026-11-24 10:00:00")
        self.assertIsNone(sal["error"])
        self.assertEqual(self.visto["valor"], "hf_TOKEN_SUPER_SECRETO")
        self.assertNotIn("SECRETO", json.dumps(sal))

    def test_vincular_rechaza_entrada_sin_llamar_al_backend(self):
        for datos in (
            {"version_contrato": 1, "proveedor": "otro", "token": "x"},
            {"version_contrato": 1, "proveedor": "hf", "token": ""},
            {"version_contrato": 2, "proveedor": "hf", "token": "abc"},
        ):
            sal = self.mod.cuenta_vincular(
                datos, vincular=self._vincular, estado=self._estado
            )
            self.assertEqual(sal["error"]["codigo"], "formato")
            self.assertIs(sal["vinculada"], False)
        self.assertEqual(self.visto, {})

    def test_vincular_error_del_backend_no_filtra_el_token(self):
        def falla(proveedor, comprobar, valor=None):
            raise RuntimeError(f"rechazado: {valor}")

        sal = self.mod.cuenta_vincular(
            {
                "version_contrato": 1,
                "proveedor": "civitai",
                "token": "CLAVE_SECRETA_XYZ",
            },
            vincular=falla,
            estado=self._estado,
            validar_formato=lambda p, t: t,
        )
        self.assertEqual(sal["error"]["codigo"], "rechazada")
        self.assertNotIn("SECRETA", json.dumps(sal))

    def test_desvincular_sin_dialogo_y_forma_exacta(self):
        visto = {}

        def borrar(proveedor):
            visto["proveedor"] = proveedor

        sal = self.mod.cuenta_desvincular(
            "civitai",
            borrar=borrar,
            existe=lambda cual: False,
            estado=lambda: {},
            guardar=lambda datos: None,
        )
        self.assertEqual(
            set(sal), {"version_contrato", "proveedor", "vinculada", "error"}
        )
        self.assertEqual(
            sal,
            {
                "version_contrato": 1,
                "proveedor": "civitai",
                "vinculada": False,
                "error": None,
            },
        )
        self.assertEqual(visto, {"proveedor": "civitai"})

    def test_desvincular_rechaza_proveedor(self):
        sal = self.mod.cuenta_desvincular(
            "otro", borrar=lambda p: self.fail("no debió llamar")
        )
        self.assertEqual(sal["error"]["codigo"], "formato")

    def test_sin_dialogos_ni_ordenes_prohibidas(self):
        import inspect

        codigo = inspect.getsource(self.mod.cuenta_vincular) + inspect.getsource(
            self.mod.cuenta_desvincular
        )
        for prohibida in (
            "pedir_clave",
            "dialogos",
            "confirmar",
            "ssh",
            "sincronizar",
            "llavero",
        ):
            self.assertNotIn(prohibida, codigo)
        self.assertIn("valor=token", codigo)
        self.assertIn("credenciales.existe", codigo)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestDespachoB6(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api, estado_sistema

        self.api = app_api
        self.mod = estado_sistema
        self.respuesta = {
            "version_contrato": 1,
            "capturado": "2026-11-24T10:00:00+00:00",
            "ok": True,
        }

    def _despachar(self, argv, stdin=""):
        import io

        return self.api.despachar(argv, io.StringIO(stdin))

    def test_ordenes_de_solo_lectura_se_despachan(self):
        for argv, nombre in (
            (["cuentas"], "cuentas"),
            (["motores", "--json"], "motores"),
            (["harnesses", "--json"], "harnesses"),
            (["actividad", "--json"], "actividad"),
        ):
            with (
                self.subTest(argv=argv),
                mock.patch.object(self.mod, nombre, return_value=self.respuesta) as fn,
            ):
                sal = self._despachar(argv)
                fn.assert_called_once_with()
                self.assertEqual(sal, self.respuesta)

    def test_vincular_por_json_stdin_y_desvincular_por_proveedor(self):
        datos = {
            "version_contrato": 1,
            "proveedor": "hf",
            "token": "hf_TOKEN_NO_MOSTRAR",
        }
        esperado = {
            "version_contrato": 1,
            "proveedor": "hf",
            "vinculada": True,
            "usuario": "u",
            "fecha": "f",
            "error": None,
        }
        with mock.patch.object(
            self.mod, "cuenta_vincular", return_value=esperado
        ) as vin:
            sal = self._despachar(
                ["cuenta", "vincular", "--json-stdin"], json.dumps(datos)
            )
            vin.assert_called_once_with(datos)
            self.assertEqual(sal, esperado)
            self.assertNotIn("TOKEN", json.dumps(sal))
        con = {**esperado, "vinculada": False}
        with mock.patch.object(self.mod, "cuenta_desvincular", return_value=con) as des:
            sal = self._despachar(["cuenta", "desvincular", "civitai", "--json"])
            des.assert_called_once_with("civitai")
            self.assertEqual(sal, con)

    def test_formas_con_dialogo_y_variantes_quedan_fuera(self):
        prohibidas = (
            ["cuenta", "vincular", "hf"],
            ["cuenta", "desvincular", "hf"],
            ["cuenta", "vincular", "--json"],
            ["cuenta", "desvincular", "hf", "--json-stdin"],
            ["motores"],
            ["actividad"],
            ["cuentas", "--json-stdin"],
            ["cuentas", "--json"],
            ["cuenta", "vincular", "hf", "--json-stdin"],
        )
        for argv in prohibidas:
            with self.subTest(argv=argv):
                sal = self._despachar(argv)
                self.assertEqual(sal["error"]["codigo"], "orden")

    def test_vincular_rechaza_stdin_mayor_al_limite(self):
        sal = self._despachar(["cuenta", "vincular", "--json-stdin"], "x" * 5000)
        self.assertEqual(sal["error"]["codigo"], "formato")
        self.assertNotIn("xxxx", json.dumps(sal))

    def test_despacho_no_anade_ordenes_de_ajuste(self):
        for argv in (
            ["contexto", "x", "1"],
            ["motor", "x", "y"],
            ["razonamiento", "x", "auto"],
            ["imponer", "x", "on"],
            ["activar", "x"],
            ["sincronizar"],
            ["modelos-sincronizar"],
        ):
            with self.subTest(argv=argv):
                self.assertEqual(self._despachar(argv)["error"]["codigo"], "orden")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCorreccionC12Actividad(unittest.TestCase):
    """Redacción completa y actividad real de fuentes locales acotadas."""

    CLAVE_CIVITAI = "Abc123Def456Ghi789Jkl012"  # 24 alfanuméricos, sin etiqueta

    def setUp(self):
        from gestor_modelos import estado_sistema, rutas

        self.mod = estado_sistema
        self.rutas = rutas

    def test_redaccion_civitai_sin_etiqueta_en_todos_los_campos(self):
        crudo = {
            "id": self.CLAVE_CIVITAI,
            "fuente": f"log-{self.CLAVE_CIVITAI}",
            "tipo": self.CLAVE_CIVITAI,
            "resumen": f"clave {self.CLAVE_CIVITAI} detectada",
            "detalle": f"token={self.CLAVE_CIVITAI}",
            "fecha": "2026-11-24T09:00:00+00:00",
            "severidad": "error",
        }
        sal = self.mod.actividad(
            fuentes=lambda: [crudo], ahora=lambda: "2026-11-24T10:00:00+00:00"
        )
        texto = json.dumps(sal, ensure_ascii=False)
        self.assertNotIn(self.CLAVE_CIVITAI, texto)
        self.assertEqual(texto.count("[redactado]"), 5)

    def test_actividad_por_defecto_lee_estado_local_sin_inyeccion(self):
        os.makedirs(self.rutas.ESTADO, exist_ok=True)
        with open(
            os.path.join(self.rutas.ESTADO, "estado.json"), "w", encoding="utf-8"
        ) as f:
            json.dump(
                {"omlx": {"resultado": "al día", "resultado_en": "2026-11-24 09:00:00", "comprobado": "2026-11-24 09:59:00"}},
                f,
            )
        sal = self.mod.actividad(ahora=lambda: "2026-11-24T10:00:00+00:00")
        self.assertTrue(sal["eventos"])
        self.assertTrue(any(e["fuente"] == "estado.json" for e in sal["eventos"]))
        self.assertTrue(any("al día" in e["resumen"] for e in sal["eventos"]))

    def test_la_hora_es_la_de_lo_que_paso_y_lo_que_no_la_tiene_no_sale(self):
        os.makedirs(self.rutas.ESTADO, exist_ok=True)
        mirado = "2026-12-24 16:09:18"
        motores = {f"m{n}": {"resultado": f"actualizado de {n} a {n + 1}", "resultado_en": f"2026-12-{n + 1:02d} 08:00:00",
                             "comprobado": mirado} for n in range(12)}
        motores["m11"].update(resultado="al día", suceso="actualizado de 11 a 12")
        motores["comfyui"] = {"resultado": "actualizado de v0.49.0 a v0.49.3", "comprobado": mirado}
        with open(os.path.join(self.rutas.ESTADO, "estado.json"), "w", encoding="utf-8") as f:
            json.dump(motores, f)
        with open(os.path.join(self.rutas.ESTADO, "vigilante.json"), "w", encoding="utf-8") as f:
            json.dump({"sueltos": [{"pid": 1}], "historial_avisos": [{"id": "viejo", "texto": "sin hora"}]}, f)
        self.addCleanup(os.unlink, os.path.join(self.rutas.ESTADO, "vigilante.json"))
        eventos = self.mod.actividad(ahora=lambda: "2026-12-24T19:20:00+00:00")["eventos"]
        de_motores = [e for e in eventos if e["tipo"] == "motor"]
        self.assertEqual([e["id"] for e in de_motores], [f"motor-m{n}" for n in range(11, 1, -1)], "los diez últimos en cambiar")
        self.assertEqual(de_motores[0]["fecha"], self.mod._marca("2026-12-12 08:00:00"))
        self.assertIn("actualizado de 11 a 12", de_motores[0]["resumen"], "lo que pasó, aunque después se mirara")
        self.assertNotIn("2026-12-24", " ".join(e["fecha"] for e in eventos), "la hora de la lectura no es la de nada")

    def test_las_horas_en_utc_y_las_antiguas_locales_se_ordenan_por_instante(self):
        import time

        previo = os.environ.get("TZ")

        def restaurar():
            if previo is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = previo
            time.tzset()

        self.addCleanup(restaurar)
        os.environ["TZ"] = "UTC"
        time.tzset()
        os.makedirs(self.rutas.ESTADO, exist_ok=True)
        motores = {
            "antiguo-local": {"resultado": "actualizado de 1 a 2", "resultado_en": "2025-12-07 10:00:00",
                              "comprobado": "2026-12-24 19:00:00"},
            "nuevo-utc": {"resultado": "actualizado de 2 a 3", "resultado_en": "2025-12-07T09:30:00Z",
                          "comprobado": "2026-12-24 19:00:00"},
        }
        with open(os.path.join(self.rutas.ESTADO, "estado.json"), "w", encoding="utf-8") as f:
            json.dump(motores, f)
        eventos = [e for e in self.mod.actividad(ahora=lambda: "2026-12-24T19:20:00+00:00")["eventos"]
                   if e["tipo"] == "motor"]
        self.assertEqual([e["id"] for e in eventos], ["motor-antiguo-local", "motor-nuevo-utc"])

    def test_lo_que_sigue_ocurriendo_es_de_ahora(self):
        eventos = self.mod.actividad(ahora=lambda: "2026-12-24T19:20:00+00:00", fuentes=lambda: [
            {"id": "disco", "fecha": None, "ahora": True, "resumen": "no responde"}, {"id": "x", "fecha": None, "resumen": "a saber"}])["eventos"]
        self.assertEqual([(e["id"], e["fecha"]) for e in eventos], [("disco", "2026-12-24T19:20:00+00:00")])

    def test_sin_fuentes_lo_dice_en_lugar_de_lista_vacia(self):
        sal = self.mod.actividad(
            fuentes=lambda: [], ahora=lambda: "2026-11-24T10:00:00+00:00"
        )
        self.assertEqual(len(sal["eventos"]), 1)
        self.assertEqual(sal["eventos"][0]["severidad"], "aviso")
        self.assertIn("sin fuentes", sal["eventos"][0]["resumen"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCorreccionC12Harnesses(unittest.TestCase):
    """DTO exacto, conexiones reales y presupuesto total acotado."""

    def setUp(self):
        from gestor_modelos import estado_sistema, rutas

        self.mod, self.rutas = estado_sistema, rutas
        self.reg = {
            "mcode": {"puerto": 8790, "backend": 8791},
            "omp": {"puerto": 8792, "backend": "8793"},
        }

    def _llamar(self, **kw):
        base = dict(
            instancias=lambda: self.reg,
            validar_ruta=lambda r, t: None,
            resolver_pid=lambda r: None,
            health=lambda p, i=None: None,
            slots=lambda p, i=None: None,
            escucha=lambda p: True,
            mtime=lambda: "2026-11-24T09:59:00+00:00",
            ahora=lambda: "2026-11-24T10:00:00+00:00",
        )
        base.update(kw)
        return self.mod.harnesses(**base)["instancias"]

    def test_backend_es_cadena_y_conexiones_viene_de_fuente_local(self):
        os.makedirs(self.rutas.ESTADO, exist_ok=True)
        with open(
            os.path.join(self.rutas.ESTADO, "conexiones.json"), "w", encoding="utf-8"
        ) as f:
            json.dump({"mcode": 4}, f)
        sal = {x["id"]: x for x in self._llamar()}
        self.assertEqual(sal["mcode"]["backend"], "8791")
        self.assertEqual(sal["omp"]["backend"], "8793")
        self.assertEqual(sal["mcode"]["conexiones"], 4)
        self.assertIsNone(sal["omp"]["conexiones"])

    def test_presupuesto_total_acotado_y_desconocido_en_timeout(self):
        import time

        def lento(puerto, ident=None):
            time.sleep(0.3)
            return {"modelo": "tarde"}

        inicio = time.monotonic()
        sal = {x["id"]: x for x in self._llamar(health=lento, presupuesto=0.05)}
        transcurrido = time.monotonic() - inicio
        self.assertLess(transcurrido, 0.25)
        self.assertEqual(sal["mcode"]["estado"], "desconocido")
        self.assertIsNone(sal["mcode"]["modelo"])

    def test_numero_de_instancias_acotado(self):
        self.reg = {f"h{i}": {"puerto": 9000 + i, "backend": i} for i in range(30)}
        sal = self._llamar()
        self.assertEqual(
            len(sal), 12
        )  # la respuesta también queda acotada por el plazo
        self.assertTrue(all(x["estado"] == "desconocido" for x in sal))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCorreccionC12Cuentas(unittest.TestCase):
    """Códigos fijos, sin str(e), presencia confirmada y nunca leer() del Llavero."""

    CLAVE = "hf_" + "ABCDEF1234567890ABCDEF1234567890ABC"

    def setUp(self):
        from gestor_modelos import estado_sistema

        self.mod = estado_sistema
        self.datos = {"version_contrato": 1, "proveedor": "hf", "token": self.CLAVE}

    def test_codigos_fijos_y_sin_texto_de_excepcion(self):
        casos = (
            (ValueError(f"rechazada secreto {self.CLAVE}"), "rechazada"),
            (TimeoutError(f"timeout secreto {self.CLAVE}"), "red"),
            (OSError(f"red secreto {self.CLAVE}"), "red"),
        )
        for error, codigo in casos:
            with self.subTest(error=type(error).__name__):

                def falla(proveedor, comprobar, valor=None):
                    raise error

                sal = self.mod.cuenta_vincular(
                    self.datos, vincular=falla, validar_formato=lambda p, t: t
                )
                self.assertEqual(sal["error"]["codigo"], codigo)
                texto = json.dumps(sal, ensure_ascii=False)
                self.assertNotIn(self.CLAVE, texto)
                self.assertNotIn("secreto", texto)

    def test_formato_y_tamano_maximo_del_token(self):
        for token in ("no-valido", "x" * 4097):
            with self.subTest(longitud=len(token)):
                sal = self.mod.cuenta_vincular(
                    {**self.datos, "token": token}, vincular=lambda *a, **k: None
                )
                self.assertEqual(sal["error"]["codigo"], "formato")
                self.assertNotIn(token, json.dumps(sal))

    def test_desvincular_exige_confirmar_ausencia_por_presencia(self):
        sal = self.mod.cuenta_desvincular(
            "hf", borrar=lambda p: None, existe=lambda cual: True
        )
        self.assertEqual(sal["error"]["codigo"], "rechazada")
        self.assertIn("sigue presente", sal["error"]["mensaje"])
        sal = self.mod.cuenta_desvincular(
            "hf",
            borrar=lambda p: None,
            existe=lambda cual: False,
            estado=lambda: {},
            guardar=lambda d: None,
        )
        self.assertIsNone(sal["error"])

    def test_desvincular_por_defecto_nunca_llama_a_leer(self):
        from gestor_modelos import credenciales
        from unittest import mock

        with (
            mock.patch.object(credenciales, "borrar", return_value=True) as borrar,
            mock.patch.object(credenciales, "existe", return_value=False) as existe,
            mock.patch.object(credenciales, "estado", return_value={}),
            mock.patch.object(credenciales, "desvincular") as legado,
            mock.patch.object(
                credenciales, "leer", side_effect=AssertionError("leyó el valor")
            ) as leer,
            mock.patch.object(self.mod, "_guardar_cuentas"),
        ):
            sal = self.mod.cuenta_desvincular("hf")
        self.assertIsNone(sal["error"])
        borrar.assert_called_once_with("hf")
        legado.assert_not_called()
        existe.assert_called_once_with("hf")
        leer.assert_not_called()

    def test_fuentes_y_codigos_sin_str_e_ni_dialogo(self):
        import inspect

        codigo = inspect.getsource(self.mod.cuenta_vincular) + inspect.getsource(
            self.mod.cuenta_desvincular
        )
        for prohibida in ("str(e)", "pedir_clave", "dialogos", "confirmar", ".leer("):
            self.assertNotIn(prohibida, codigo)
        self.assertIn("credenciales.existe", codigo)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestErrorComunB6(unittest.TestCase):
    """El contrato común exige `error: null` en éxito en las seis formas `motores`."""

    def setUp(self):
        from gestor_modelos import estado_sistema as sistema

        self.s = sistema

    def test_seis_formas_llevan_error_null(self):
        salidas = {
            "cuentas": self.s.cuentas(
                estado=lambda: {"hf": {"vinculada": True}},
                origen=lambda proveedor: "llavero" if proveedor == "hf" else "sin_clave",
                respaldo=lambda _: False,
            ),
            "motores": self.s.motores(
                registro=lambda: {},
                versiones=lambda: {},
                estados=lambda: {},
                instalados=lambda: {},
                version_instalada=lambda i: None,
                catalogo=lambda: {},
                resumen_mlx=lambda: {"estado": "sin datos", "generado": None, "motivo": None, "entornos": [], "mejoras": []},
                ahora=lambda: "2026-11-24T10:00:00+00:00",
            ),
            "harnesses": self.s.harnesses(
                instancias=lambda: {},
                escucha=lambda p: False,
                ahora=lambda: "2026-11-24T10:00:00+00:00",
            ),
            "actividad": self.s.actividad(
                fuentes=lambda: [], ahora=lambda: "2026-11-24T10:00:00+00:00"
            ),
            "cuenta vincular": self.s.cuenta_vincular(
                {
                    "version_contrato": 1,
                    "proveedor": "hf",
                    "token": "hf_" + "ABCDEF1234567890ABCDEF1234567890ABC",
                },
                vincular=lambda p, c, valor=None: None,
                validar_formato=lambda p, t: t,
                estado=lambda: {
                    "hf": {"vinculada": True, "usuario": "u", "fecha": "f"}
                },
            ),
            "cuenta desvincular": self.s.cuenta_desvincular(
                "hf",
                borrar=lambda p: None,
                existe=lambda c: False,
                estado=lambda: {},
                guardar=lambda d: None,
            ),
        }
        self.assertEqual(len(salidas), 6)
        for nombre, salida in salidas.items():
            with self.subTest(forma=nombre):
                self.assertIn("error", salida)
                self.assertIsNone(salida["error"])
                self.assertNotIn("token", json.dumps(salida).lower())

    def test_despacho_no_pierde_el_campo_comun(self):
        from unittest import mock

        from gestor_modelos import app_api, estado_sistema as sistema

        respuestas = [
            (["cuentas"], "cuentas"),
            (["motores", "--json"], "motores"),
            (["harnesses", "--json"], "harnesses"),
            (["actividad", "--json"], "actividad"),
            (["cuenta", "desvincular", "hf", "--json"], "cuenta_desvincular"),
        ]
        import io

        for argv, nombre in respuestas:
            esperado = {"version_contrato": 1, "error": None, "capturado": "t"}
            with (
                self.subTest(argv=argv),
                mock.patch.object(sistema, nombre, return_value=esperado),
            ):
                sal = app_api.despachar(argv, io.StringIO(""))
                self.assertIn("error", sal)
                self.assertIsNone(sal["error"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC12bPlazoTotal(unittest.TestCase):
    """Plazo monotónico global, sin hilos que bloqueen la salida del proceso."""

    def setUp(self):
        from gestor_modelos import estado_sistema

        self.s = estado_sistema
        self.reg = {
            f"h{i}": {"puerto": 8900 + i, "backend": "1", "pid": None} for i in range(6)
        }

    def _llamar(self, **kw):
        base = dict(
            instancias=lambda: self.reg,
            validar_ruta=lambda r, t: None,
            resolver_pid=lambda r: None,
            escucha=lambda p: True,
            mtime=lambda: None,
            ahora=lambda: "2026-11-24T10:00:00+00:00",
            health=lambda p, i=None, espera=None: None,
            slots=lambda p, i=None, espera=None: None,
        )
        base.update(kw)
        return self.s.harnesses(**base)

    def test_retorno_y_hilos_acotados_aun_con_sondas_colgadas(self):
        import threading
        import time

        def lenta(puerto, ident=None, espera=None):
            time.sleep(0.6)  # ignora el plazo a propósito
            return {"modelo": "tarde"}

        inicio = time.monotonic()
        sal = self._llamar(health=lenta, presupuesto=0.05)
        transcurrido = time.monotonic() - inicio
        self.assertLess(transcurrido, 0.25)
        self.assertTrue(all(x["estado"] == "desconocido" for x in sal["instancias"]))
        sondas = [t for t in threading.enumerate() if t.name.startswith("b6-sonda-")]
        self.assertTrue(sondas)
        self.assertTrue(
            all(t.daemon for t in sondas)
        )  # no bloquean la salida del proceso

    def test_espera_por_llamada_se_reduce_con_el_restante(self):
        import time

        vistos = []

        def espia(puerto, ident=None, espera=None):
            vistos.append(espera)
            time.sleep((puerto - 8900) * 0.02)  # las llamadas tardías ven menos tiempo
            return {"modelo": "m"}

        self._llamar(
            health=espia,
            presupuesto=0.4,
            escucha=lambda p: time.sleep((p - 8900) * 0.05) or True,
        )
        self.assertTrue(vistos)
        self.assertTrue(all(0 < x <= 0.2 for x in vistos))
        self.assertLess(min(vistos), max(vistos))

    def test_lector_http_tiene_deadline_absoluto(self):
        import socket
        from unittest import mock

        import time

        class lento:
            def __init__(self, *a, **k):
                self.plazos = []

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def settimeout(self, valor):
                self.plazos.append(valor)

            def connect(self, destino):
                pass

            def sendall(self, datos):
                pass

            def recv(self, n):
                time.sleep(0.012)
                return b"HTTP/1.1 200 OK\r\n\r\n{}"

            def close(self):
                pass

        fake = lento()
        deadline = time.monotonic() + 0.03
        with mock.patch.object(socket, "socket", return_value=fake):
            sal = self.s._http_plazo(8790, "/health", deadline)
        self.assertIsNone(sal)
        self.assertTrue(fake.plazos)
        self.assertTrue(all(0 < x <= 0.2 for x in fake.plazos))
        self.assertLess(fake.plazos[-1], fake.plazos[0])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC12bDesvinculacion(unittest.TestCase):
    """Primero confirmar ausencia de la clave, después borrar metadatos."""

    META = {
        "hf": {"vinculada": True, "usuario": "u", "fecha": "f"},
        "civitai": {"vinculada": True, "usuario": "v", "fecha": "g"},
    }

    def setUp(self):
        from gestor_modelos import estado_sistema

        self.s = estado_sistema

    def test_clave_presente_no_toca_metadatos_y_da_error(self):
        guardados = []
        sal = self.s.cuenta_desvincular(
            "hf",
            borrar=lambda p: None,
            existe=lambda p: True,
            estado=lambda: dict(self.META),
            guardar=guardados.append,
        )
        self.assertEqual(sal["error"]["codigo"], "rechazada")
        self.assertEqual(guardados, [])  # los metadatos siguen como estaban

    def test_orden_borrar_confirmar_guardar(self):
        llamadas = []
        sal = self.s.cuenta_desvincular(
            "hf",
            borrar=lambda p: llamadas.append("borrar"),
            existe=lambda p: llamadas.append("existe") or False,
            estado=lambda: dict(self.META),
            guardar=lambda datos: llamadas.append(("guardar", dict(datos))),
        )
        self.assertIsNone(sal["error"])
        self.assertEqual(llamadas[0], "borrar")
        self.assertEqual(llamadas[1], "existe")
        self.assertEqual(llamadas[2][0], "guardar")
        self.assertNotIn("hf", llamadas[2][1])
        self.assertIn("civitai", llamadas[2][1])

    def test_idempotente_clave_ya_ausente_guarda_igual(self):
        guardados = []

        def falla(p):
            raise OSError("ya no está")

        sal = self.s.cuenta_desvincular(
            "civitai",
            borrar=falla,
            existe=lambda p: False,
            estado=lambda: dict(self.META),
            guardar=guardados.append,
        )
        self.assertIsNone(sal["error"])
        self.assertEqual(len(guardados), 1)
        self.assertNotIn("civitai", guardados[0])

    def test_ruta_por_defecto_sin_desvincular_legado_ni_leer_secreto(self):
        from unittest import mock

        from gestor_modelos import credenciales, estado_sistema, util

        metac = dict(self.META)
        with (
            mock.patch.object(credenciales, "borrar", return_value=True) as borrar,
            mock.patch.object(credenciales, "existe", return_value=False) as existe,
            mock.patch.object(credenciales, "estado", return_value=metac),
            mock.patch.object(credenciales, "desvincular") as legado,
            mock.patch.object(credenciales, "leer", side_effect=AssertionError("leyó")),
            mock.patch.object(util, "guardar_json") as guardar,
        ):
            sal = estado_sistema.cuenta_desvincular("hf")
        self.assertIsNone(sal["error"])
        borrar.assert_called_once_with("hf")
        existe.assert_called_once_with("hf")
        legado.assert_not_called()
        guardar.assert_called_once_with(
            credenciales.CUENTAS_JSON, {"civitai": metac["civitai"]}, modo=0o600
        )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC12cPlazoDeterminista(unittest.TestCase):
    """Reloj inyectado, sin mutaciones tardías ni trabajo tras el plazo."""

    class Reloj:
        def __init__(self):
            self.t = 0.0

        def monotonic(self):
            return self.t

        def sleep(self, segundos):
            self.t += segundos

        def avanzar(self, segundos):
            self.t += segundos

    def setUp(self):
        from gestor_modelos import estado_sistema

        self.s = estado_sistema
        self.reloj = self.Reloj()

    def test_sonda_tardia_no_altera_la_respuesta_congelada(self):
        import threading
        import time

        puerta = threading.Event()

        def lenta(puerto, ident=None, espera=None):
            puerta.wait(2)
            return {"modelo": "tarde", "en_vuelo": True}

        reg = {f"h{i}": {"puerto": 8900 + i, "backend": "1"} for i in range(3)}
        sal = self.s.harnesses(
            instancias=lambda: reg,
            reloj=self.reloj,
            presupuesto=0.02,
            validar_ruta=lambda r, t: None,
            resolver_pid=lambda r: None,
            escucha=lambda p: True,
            mtime=lambda: None,
            ahora=lambda: "2026-11-24T10:00:00+00:00",
            health=lenta,
            slots=lambda p, i=None, espera=None: None,
        )
        congelado = json.dumps(sal, ensure_ascii=False, sort_keys=True)
        self.assertTrue(all(x["estado"] == "desconocido" for x in sal["instancias"]))
        puerta.set()
        time.sleep(0.05)
        self.assertEqual(json.dumps(sal, ensure_ascii=False, sort_keys=True), congelado)
        self.assertTrue(all(x["modelo"] is None for x in sal["instancias"]))

    def test_no_procesa_todas_las_instancias_tras_el_plazo(self):
        vistos = []

        def validar(ruta, tipo):
            vistos.append((ruta, tipo))
            return None

        reg = {
            f"h{i}": {
                "puerto": 9000 + i,
                "backend": "1",
                "pid": "x",
                "socket": "x",
                "log": "x",
            }
            for i in range(30)
        }
        sal = self.s.harnesses(
            instancias=lambda: reg,
            reloj=self.reloj,
            presupuesto=0.01,
            validar_ruta=validar,
            resolver_pid=lambda r: None,
            escucha=lambda p: False,
            mtime=lambda: None,
            ahora=lambda: "2026-11-24T10:00:00+00:00",
            health=lambda p, i=None, espera=None: None,
            slots=lambda p, i=None, espera=None: None,
        )
        self.assertEqual(len(sal["instancias"]), 12)
        self.assertLessEqual(
            len(vistos), 12 * 3
        )  # solo elegidos, nunca 30 entradas * 3 rutas

    def test_timeout_del_socket_se_recalcula_antes_de_cada_operacion(self):
        from unittest import mock

        import socket

        self.reloj.avanzar(0.0)

        class enchufe:
            def __init__(self):
                self.plazos = []

            def settimeout(self, valor):
                self.plazos.append(round(valor, 6))

            def connect(self, destino):
                self.reloj.avanzar(0.05)

            def sendall(self, datos):
                self.reloj.avanzar(0.05)

            def recv(self, n):
                self.reloj.avanzar(0.05)
                return b"HTTP/1.1 200 OK\r\n\r\n{}"

            def close(self):
                pass

        enchufe.reloj = self.reloj
        falso = enchufe()
        with mock.patch.object(socket, "socket", return_value=falso):
            sal = self.s._http_plazo(
                8790, "/health", self.reloj.monotonic() + 0.15, reloj=self.reloj
            )
        self.assertIsNone(sal)  # el reloj llega al plazo antes de completar la lectura
        self.assertEqual(falso.plazos, [0.15, 0.1, 0.05])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC12dSinTrabajoTrasPlazo(unittest.TestCase):
    """Validar/resolver/conexiones viven dentro de la sonda y respetan el plazo."""

    class Reloj:
        def __init__(self):
            self.t = 0.0

        def monotonic(self):
            return self.t

        def sleep(self, s):
            self.t += s

        def avanzar(self, s):
            self.t += s

    def setUp(self):
        from gestor_modelos import estado_sistema

        self.s, self.reloj = estado_sistema, self.Reloj()

    def test_sonda_agota_plazo_antes_de_validar_rutas(self):
        from threading import Event

        llamadas = []

        def sana(p, i=None, espera=None):
            self.reloj.avanzar(1.0)
            return {"modelo": "tarde"}

        sal = self.s._sonda(
            8900,
            "h",
            {"puerto": 8900, "backend": "1", "pid": "x"},
            lambda p: True,
            sana,
            lambda p, i=None, espera=None: [],
            0.1,
            Event(),
            self.reloj,
            validar=lambda r, t: llamadas.append("validar"),
            resolver=lambda r: llamadas.append("resolver"),
            conexiones=lambda p, i: llamadas.append("conexiones") or 3,
            registro=None,
        )
        self.assertEqual(sal["estado"], "desconocido")
        self.assertEqual(llamadas, [])

    def test_agregador_no_repite_trabajo_local_tras_el_plazo(self):
        from unittest import mock

        from gestor_modelos import estado_sistema

        dto = {
            "id": "h",
            "backend": "1",
            "puerto": 8900,
            "pid": 7,
            "pid_archivo": None,
            "socket": None,
            "log": None,
            "estado": "activo",
            "modelo": "m",
            "trabajando": False,
            "slots_activos": 0,
            "conexiones": 3,
            "registro_mtime": None,
            "ultima_actividad": None,
        }
        reg = {
            f"h{i}": {
                "puerto": 8900 + i,
                "backend": "1",
                "pid": "x",
                "socket": "x",
                "log": "x",
            }
            for i in range(12)
        }
        vistos = []
        with mock.patch.object(
            estado_sistema, "_sonda", side_effect=lambda *a, **k: dict(dto)
        ):
            sal = self.s.harnesses(
                instancias=lambda: reg,
                reloj=self.reloj,
                presupuesto=0.01,
                validar_ruta=lambda r, t: vistos.append("validar"),
                resolver_pid=lambda r: vistos.append("resolver"),
                conexiones=lambda p, i: vistos.append("conexiones") or 3,
                escucha=lambda p: True,
                mtime=lambda: None,
                ahora=lambda: "2026-11-24T10:00:00+00:00",
                health=lambda p, i=None, espera=None: None,
                slots=lambda p, i=None, espera=None: None,
            )
        self.assertEqual(len(sal["instancias"]), 12)
        self.assertEqual(vistos, [])  # el agregador solo copia el DTO ya completo

    def test_multiples_recv_recalculan_el_timeout(self):
        from unittest import mock

        import socket

        class enchufe:
            def __init__(self):
                self.plazos = []
                self.entregas = [b"HTTP/1.1 200 OK\r\n\r\n{", b"}"]

            def settimeout(self, valor):
                self.plazos.append(round(valor, 6))

            def connect(self, destino):
                self.reloj.avanzar(0.05)

            def sendall(self, datos):
                self.reloj.avanzar(0.05)

            def recv(self, n):
                self.reloj.avanzar(0.05)
                return self.entregas.pop(0) if self.entregas else b""

            def close(self):
                pass

        enchufe.reloj = self.reloj
        falso = enchufe()
        with mock.patch.object(socket, "socket", return_value=falso):
            sal = self.s._http_plazo(
                8790, "/health", self.reloj.monotonic() + 0.3, reloj=self.reloj
            )
        self.assertEqual(sal, {})
        self.assertEqual(len(falso.plazos), 5)  # connect, sendall y tres recv
        self.assertEqual(falso.plazos, sorted(falso.plazos, reverse=True))


if __name__ == "__main__":
    unittest.main()
