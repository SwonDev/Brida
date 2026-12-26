"""runtimes-al-almacenamiento: migración de runtimes al almacenamiento por el Autopiloto, con motores falsos que llevan un entorno de Python de
verdad (para comprobar el prefijo y el site-packages desde la copia). Todo en carpetas de la prueba: el estado aislado (GESTOR_PRUEBA), el
origen dentro de él y el destino en el espacio de pruebas."""
from __future__ import annotations

import fcntl
import json
import os
import shutil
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
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        with tempfile.TemporaryDirectory(prefix="gestor-mig-", dir=rutas.NVME_PRUEBAS) as prueba:
            volumen = os.path.join(prueba, "nvme")
            os.makedirs(volumen)
            r = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_migracion", "-v"],
                cwd=LIB, capture_output=True, text=True,
                env={**os.environ, "GESTOR_PRUEBA": prueba, "GESTOR_PRUEBA_RAIZ": volumen,
                     "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-4000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestProcesosConTolerante(unittest.TestCase):
    """`procesos_con` decodifica la salida de `ps` sin romperse: la orden de un proceso puede
    contener bytes no UTF-8 y la comprobación «en uso» de la migración no puede fallar por ello."""

    def test_ps_con_bytes_no_utf8_no_rompe_y_sigue_detectando(self):
        from gestor_modelos import migracion, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="ps-falso-", dir=rutas.NVME_PRUEBAS) as tmp:
            raiz = "/opt/falso-b"   # inventada y corta: cada línea se recorta a 160 caracteres
            propio = str(os.getpid())
            # Byte 0xE1 suelto (continuación UTF-8 inválida) en la línea que casa y en una que no.
            salida = (b"1\tlaunchd\xe1\n"
                      b"9999\tfalso \xe1 en la orden " + raiz.encode("utf-8") + b"/1.0/bin/python\n"
                      + f"{propio}\ten-marcha {raiz}/1.0/bin/python\n".encode("utf-8"))
            script = os.path.join(tmp, "ps")
            with open(script, "wb") as f:
                f.write(b"#!/usr/bin/env python3\nimport sys\nsys.stdout.buffer.write(" + repr(salida).encode("ascii") + b")\n")
            os.chmod(script, 0o755)
            with mock.patch.dict(os.environ, {"PATH": tmp + os.pathsep + os.environ["PATH"]}):
                res = migracion.procesos_con([raiz])
        # El byte no UTF-8 no rompe: la línea que casa se conserva (byte sustituido), la de launchd
        # no casa y la del propio pid se descarta siempre.
        self.assertEqual(len(res), 1, res)
        self.assertTrue(res[0].startswith("9999"), res)
        self.assertIn(raiz + os.sep, res[0])


class ProcesosConSalidaNoUtf8Tests(unittest.TestCase):
    """La salida de `ps` no siempre es UTF-8 y un proceso ajeno no puede tumbar la migración."""

    def test_procesos_con_decodifica_con_reemplazo(self):
        from gestor_modelos import migracion
        raiz = "/ruta/del/motor"
        salida = (b"  111 /usr/bin/otro\n"
                  b"  222 /bin/cosa \xe1\xff " + raiz.encode() + b"/bin/python\n")
        with mock.patch.object(migracion.subprocess, "run",
                               return_value=subprocess.CompletedProcess([], 0, salida, b"")):
            encontrados = migracion.procesos_con([raiz])
        self.assertEqual(len(encontrados), 1, encontrados)
        self.assertIn(raiz + "/bin/python", encontrados[0])
        self.assertNotIn("111", encontrados[0])


def _registro_falso(base: dict) -> dict:
    reg = dict(base)
    for ident in ("falso-a", "falso-b"):
        reg[ident] = {"nombre": ident, "gestion": "registro", "clase": "motor", "binario": ".venv/bin/python",
                      "origen": {"tipo": "pypi", "paquete": "falso-paquete"}, "migracion": {"tarea": "runtimes-al-almacenamiento"}}
    return {k: v for k, v in reg.items() if k in ("falso-a", "falso-b")}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMigracion(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import migracion, motores, rutas, trabajos, firmas_ranuras
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        # La migración usa raíces sintéticas; su verificación no debe recorrer la raíz real de ranuras.
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras")
        os.makedirs(firmas_ranuras.RAIZ_RANURAS, exist_ok=True)
        procesos = mock.patch.object(migracion, "procesos_con", lambda _raices: [])
        procesos.start()
        self.addCleanup(procesos.stop)
        self.mig, self.motores, self.rutas, self.tm = migracion, motores, rutas, trabajos
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.nvme = tempfile.mkdtemp(prefix="mig-destino-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.nvme, True)
        origen = tempfile.mkdtemp(prefix="mig-origen-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, origen, True)
        ub = rutas.estado(motores.UBICACIONES)
        if os.path.exists(ub):
            os.unlink(ub)
        self.addCleanup(lambda: os.path.exists(ub) and os.unlink(ub))
        for objetivo, nombre, valor in ((rutas, "RUNTIMES_DEDICADOS", self.nvme), (rutas, "RUNTIMES", origen),
                                        (motores, "registro", lambda: _registro_falso({}))):
            p = parches_motores.parchear(objetivo, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        os.makedirs(rutas.RUNTIMES, exist_ok=True)
        for ident in ("falso-a", "falso-b"):
            self.crear(ident)

    def crear(self, ident: str) -> str:
        raiz = os.path.join(self.rutas.RUNTIMES, ident)
        venv = os.path.join(raiz, "1.0", ".venv")
        subprocess.run([sys.executable, "-m", "venv", "--without-pip", venv], check=True, capture_output=True)
        # Como `uv venv --relocatable`: sin la ruta absoluta del entorno en pyvenv.cfg ni en los activate.
        cfg = os.path.join(venv, "pyvenv.cfg")
        lineas = [l for l in open(cfg) if not l.startswith("command")]
        with open(cfg, "w") as f:
            f.writelines(lineas + ["relocatable = true\n"])
        for n in os.listdir(os.path.join(venv, "bin")):
            if n.lower().startswith("activate"):
                os.unlink(os.path.join(venv, "bin", n))
        sp = subprocess.run([os.path.join(venv, "bin", "python"), "-I", "-c",
                             "import sysconfig; print(sysconfig.get_paths()['purelib'])"],
                            capture_output=True, text=True, check=True).stdout.strip()
        dist = os.path.join(sp, "falso_paquete-1.0.dist-info")
        os.makedirs(dist)
        with open(os.path.join(dist, "METADATA"), "w") as f:
            f.write("Metadata-Version: 2.1\nName: falso-paquete\nVersion: 1.0\n")
        with open(os.path.join(raiz, "1.0", "requisitos.lock"), "w") as f:
            f.write(f"#   via -r {raiz}/1.0.incoming/requirements.txt\nfalso==1.0\n")
        os.symlink("1.0", os.path.join(raiz, "actual"))
        return raiz

    def plan(self):
        p = self.mig.plan({"version_contrato": 1, "objetivo": {"tipo": "migracion", "id": "runtimes-a-nvme"}},
                          {"tipo": "migracion", "id": "runtimes-a-nvme"})
        self.assertEqual(p["estado"], "listo", p.get("bloqueos"))
        return p

    def trabajo(self, plan, modo):
        from gestor_modelos import autopiloto
        t = self.tm.registrar(autopiloto.TIPO, {"plan_id": plan["plan_id"], "huella": plan["huella"],
                                                "objetivo": plan["objetivo"], "pasos": plan["pasos"], "hijos": [],
                                                "modo": modo})
        return t["id"]

    def ensayar(self, plan):
        jid = self.trabajo(plan, "ensayo")
        r = self.mig.ensayar_trabajo(jid, self.tm, lambda: False)
        self.assertEqual(r["estado"], "ok", r)
        return r

    def migrar(self, plan, **kw):
        jid = self.trabajo(plan, "migrar")
        kw.setdefault("probar", lambda i, b: ("ok", f"probado desde {b}"))
        kw.setdefault("ocioso", lambda: True)
        kw.setdefault("diagnosticar", lambda d: {"estado": "correcto"})
        return self.mig.migrar_trabajo(jid, self.tm, lambda: False, dormir=lambda s: None, **kw), jid

    def test_plan_reubicable_y_bloqueos(self):
        p = self.plan()
        self.assertEqual([e["id"] for e in p["elementos"]], ["motor:falso-a", "motor:falso-b"])
        self.assertTrue(p["requiere_ensayo"] and p["requiere_confirmacion"] and p["reversible"])
        self.assertTrue(any("requisitos.lock" in a for e in p["elementos"] for a in e["avisos"]))   # solo aviso
        raiz = os.path.join(self.rutas.RUNTIMES, "falso-b")
        os.symlink(os.path.join(raiz, "1.0"), os.path.join(raiz, "absoluto"))           # rompería al mover
        os.symlink("../../fuera", os.path.join(raiz, "1.0", "sale"))
        r = self.mig.reubicable(raiz)
        self.assertFalse(r["reubicable"])
        self.assertTrue(any("absoluto" in b for b in r["bloqueos"]) and any("sale" in b for b in r["bloqueos"]))
        self.assertEqual(self.mig.plan({"version_contrato": 1}, {"tipo": "migracion", "id": "runtimes-a-nvme"})["estado"],
                         "bloqueado")
        os.unlink(os.path.join(self.rutas.RUNTIMES, "falso-a", "actual"))
        shutil.rmtree(raiz)
        p = self.mig.plan({"version_contrato": 1}, {"tipo": "migracion", "id": "runtimes-a-nvme"})
        self.assertEqual({b["elemento"]: b["codigo"] for b in p["bloqueos"]},
                         {"motor:falso-a": "roto", "motor:falso-b": "faltante"})

    def test_ejecutar_exige_ensayo_y_el_ensayo_no_cambia_nada(self):
        from gestor_modelos import autopiloto
        p = self.plan()
        conf = {"version_contrato": 1, "plan_id": p["plan_id"], "huella": p["huella"],
                "confirmacion": {"confirmado": True, "huella": p["huella"]}}
        sal = autopiloto.ejecutar(conf, lanzar=lambda j: self.fail("no se lanza sin ensayo"))
        self.assertEqual(sal["error"]["codigo"], "sin_ensayo")
        r = self.ensayar(p)
        self.assertTrue(all(m["arbol_identico"] and m["contenido_identico"] and m["entorno"]["ok"]
                            for m in r["motores"].values()), r)
        self.assertEqual(r["motores"]["falso-a"]["entorno"]["version"], "1.0")
        self.assertFalse(os.path.exists(self.mig._carpeta_ensayo(p["plan_id"])))          # la copia se borró
        self.assertTrue(os.path.isdir(os.path.join(self.rutas.RUNTIMES, "falso-a", "1.0")))  # el origen, intacto
        self.assertEqual(os.listdir(self.nvme), [])
        lanzados = []
        sal = autopiloto.ejecutar({**conf, "tipo": "migracion"}, lanzar=lanzados.append)
        self.assertEqual((sal["estado"], len(lanzados)), ("aceptado", 1), sal)

    def test_migra_conmuta_y_revierte(self):
        p = self.plan()
        self.ensayar(p)
        r, jid = self.migrar(p)
        self.assertEqual(r["estado"], "completado", r)
        for ident in ("falso-a", "falso-b"):
            self.assertTrue(self.motores.en_nvme(ident))
            self.assertEqual(self.motores.carpeta(ident), os.path.join(self.nvme, ident))
            self.assertFalse(os.path.lexists(os.path.join(self.rutas.RUNTIMES, ident)))
            conservado = self.motores.ubicaciones()[ident]["origen_conservado"]
            self.assertTrue(os.path.isdir(conservado) and ".antes-nvme-" in conservado)
            self.assertTrue(os.path.islink(os.path.join(self.nvme, ident, "actual")))
        self.assertEqual(r["meta"]["funcional"]["falso-a"]["estado"], "sin_modelo")
        # La generación usa ya el entorno aislado: el binario vive en el almacenamiento.
        b = os.path.join(self.motores.carpeta("falso-a"), "actual", ".venv", "bin", "python")
        aislado = tempfile.mkdtemp(prefix="aislado-", dir=os.environ["GESTOR_PRUEBA"])
        self.assertIn("HOME", self.motores.aislado_para(b, aislado))   # aunque bin/python sea un enlace al intérprete base
        self.assertEqual(self.motores.aislado_para(os.path.join(self.rutas.RUNTIMES, "x", "python"), aislado), {})
        self.tm.actualizar(jid, estado="completado", meta=r["meta"])
        sal = self.mig.revertir({"version_contrato": 1, "job_id": jid, "confirmacion": {"confirmado": True,
                                                                                       "huella": p["huella"]}})
        self.assertEqual(sal["estado"], "revertido", sal)
        for ident in ("falso-a", "falso-b"):
            self.assertFalse(self.motores.en_nvme(ident))
            self.assertTrue(os.path.isdir(os.path.join(self.rutas.RUNTIMES, ident, "1.0")))
        self.assertTrue(all(".revertido-" in n for n in os.listdir(self.nvme)))           # la copia se conserva

    def test_fallo_antes_del_cambio_no_toca_nada(self):
        p = self.plan()
        self.ensayar(p)
        r, _ = self.migrar(p, probar=lambda i, b: ("ok", "") if i == "falso-a" else ("fallo", "no arranca"))
        self.assertEqual(r["estado"], "fallido")
        self.assertIn("falso-b", r["error"]["mensaje"])
        self.assertEqual(self.motores.ubicaciones(), {})
        self.assertEqual(os.listdir(self.nvme), [])                                       # sin copias propias
        for ident in ("falso-a", "falso-b"):
            self.assertTrue(os.path.isdir(os.path.join(self.rutas.RUNTIMES, ident, "1.0")))

    def test_humo_aplazado_se_reintenta(self):
        p = self.plan()
        self.ensayar(p)
        veces = {"falso-a": 0}

        def probar(i, b):
            if i == "falso-a" and veces["falso-a"] < 2:
                veces["falso-a"] += 1
                return "aplazada", "hay modelos respondiendo: Inkling"
            return "ok", ""
        r, _ = self.migrar(p, probar=probar)
        self.assertEqual(r["estado"], "completado", r)
        self.assertIsNone(r.get("aplazado"))
        self.assertEqual(veces["falso-a"], 2)
        self.assertTrue(self.motores.en_nvme("falso-a"))
        # Si nunca deja de estar ocupado, se aplaza sin cambiar nada.
        self.mig.deshacer(["falso-a", "falso-b"])
        for n in os.listdir(self.nvme):
            shutil.rmtree(os.path.join(self.nvme, n), ignore_errors=True)
        p = self.plan()
        self.ensayar(p)
        r, _ = self.migrar(p, probar=lambda i, b: ("aplazada", "ocupado"), espera_humo_s=0)
        self.assertEqual((r["estado"], self.motores.ubicaciones(), os.listdir(self.nvme)), ("completado", {}, []))
        self.assertIn("aplazó", r["aplazado"]["motivo"])

    def test_aplazada_por_un_motor_en_uso(self):
        from gestor_modelos import generar
        p = self.plan()
        self.ensayar(p)
        ruta = generar._cerrojo_motor("falso-b")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            self.assertFalse(next(x for x in self.mig._precondiciones(p["elementos"]) if x["codigo"] == "en_uso")["cumple"])
            r, _ = self.migrar(p, espera_turno_s=0.2)
        self.assertEqual(r["estado"], "completado")
        self.assertIn("en uso", r["aplazado"]["motivo"])
        self.assertEqual((self.motores.ubicaciones(), os.listdir(self.nvme)), ({}, []))

    def test_generacion_de_prueba_fallida_vuelve_atras(self):
        p = self.plan()
        self.ensayar(p)
        falso = type("G", (), {"iniciar": staticmethod(lambda d: {"job_id": "g1"}),
                               "estado": staticmethod(lambda j: {"estado": "fallido", "error": {"mensaje": "no carga"}})})
        with mock.patch.object(self.mig, "_peticion_funcional", lambda i: {"version_contrato": 1}):
            r, _ = self.migrar(p, generar_mod=falso)
        self.assertEqual(r["estado"], "fallido")
        self.assertIn("se volvió atrás", r["error"]["mensaje"])
        self.assertEqual(self.motores.ubicaciones(), {})
        for ident in ("falso-a", "falso-b"):
            self.assertTrue(os.path.isdir(os.path.join(self.rutas.RUNTIMES, ident, "1.0")))

    def test_cerrojos_propios_y_servicio_de_voz(self):
        from gestor_modelos import generar, humo_motores, voz_servicio
        with self.mig.cerrojos(["falso-a"]) as tengo:
            self.assertTrue(tengo)
            self.assertTrue(self.mig.en_curso())
            self.assertIn("migración de runtimes en curso", generar.en_uso())
            self.assertEqual(generar.en_uso(ignorar=frozenset({"migracion", "falso-a"})), [])
            with humo_motores.cerrojos_propios({"migracion", "falso-a"}), \
                    mock.patch("motores_prueba.nadie_trabajando", lambda: (True, "")):
                sitio, motivo = humo_motores._hay_sitio()
            self.assertNotIn("generación en curso", motivo)
            sal = voz_servicio.iniciar(lanzar=lambda *a: self.fail("no arranca durante la migración"))
            self.assertEqual(sal["error"]["codigo"], "migracion")
        self.assertFalse(self.mig.en_curso())

    def test_volumen_local_sin_ficha_sigue_siendo_confiable(self):
        """La confianza sale de `almacenamiento.json` (C0): en el disco del Mac es `local`, sin ficha que leer."""
        from gestor_modelos import almacenamiento_config
        raiz = os.path.join(self.nvme, "AI")
        os.makedirs(raiz, exist_ok=True)
        with mock.patch.object(self.rutas, "aislado", return_value=False), \
                mock.patch.object(self.rutas, "NVME", raiz), \
                mock.patch.object(almacenamiento_config, "cargar", return_value={"version": 1, "adicionales": []}):
            self.assertEqual(almacenamiento_config.identidad_raiz(raiz)["confianza"],
                             almacenamiento_config.LOCAL)
            self.assertTrue(self.motores.volumen_confiable())
            self.assertTrue(self.motores.nvme_montado())

    def test_instala_en_nvme_un_motor_migrado(self):
        from gestor_modelos import instalar_motor
        self.mig._guardar_ubicaciones({"falso-a": {"ubicacion": "nvme"}})
        rmod = type("R", (), {"RUNTIMES": self.rutas.RUNTIMES, "RUNTIMES_DEDICADOS": self.nvme,
                               "NVME": self.nvme})()
        self.assertEqual(instalar_motor._destino_canonico("falso-a", rmod), os.path.join(os.path.realpath(self.nvme), "falso-a"))
        self.assertEqual(instalar_motor._destino_canonico("falso-b", rmod),
                         os.path.join(os.path.realpath(self.rutas.RUNTIMES), "falso-b"))

    def test_con_troncal_de_red_instala_los_dedicados_en_el_mac(self):
        """Con troncal de red el motor dedicado va a RUNTIMES, aunque NVME no esté, y nunca a la red."""
        from unittest import mock
        from gestor_modelos import almacenamiento_config, instalar_motor
        self.mig._guardar_ubicaciones({"falso-a": {"ubicacion": "nvme"}})
        rmod = type("R", (), {"RUNTIMES": self.rutas.RUNTIMES, "RUNTIMES_DEDICADOS": self.rutas.RUNTIMES,
                               "NVME": os.path.join(self.nvme, "no-montado")})()
        self.assertEqual(instalar_motor._destino_canonico("falso-a", rmod),
                         os.path.join(os.path.realpath(self.rutas.RUNTIMES), "falso-a"))
        with mock.patch.object(almacenamiento_config, "en_volumen_de_red", lambda ruta: True):
            self.assertIsNone(instalar_motor._destino_canonico("falso-a", rmod))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPeticionFuncionalConModelosVigentes(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import componentes, generar, migracion
        self.comp, self.generar, self.mig = componentes, generar, migracion

    @staticmethod
    def modelo_krea():
        return {"id": "diffusion_models/krea2.safetensors", "motor": "comfyui", "familia": "krea2",
                "carpeta": "diffusion_models", "sha256": "a" * 64, "plantillas": ["krea2-txt2img@v1"]}

    @staticmethod
    def pieza(carpeta, nombre):
        return {"id": f"{carpeta}/{nombre}", "motor": "comfyui", "carpeta": carpeta,
                "archivo": nombre, "sha256": "b" * 64}

    @staticmethod
    def modelo_sdxl():
        return {"id": "checkpoints/sdxl.safetensors", "motor": "comfyui", "familia": "sdxl",
                "carpeta": "checkpoints", "sha256": "c" * 64, "plantillas": ["sdxl-txt2img@v1"]}

    def peticion(self, inventario):
        with mock.patch.object(self.generar, "recursos", return_value=inventario):
            return self.mig._peticion_funcional("comfyui")

    def test_krea_completo_se_elige_sin_deteccion_en_vivo(self):
        inventario = [self.modelo_krea(), self.pieza("text_encoders", "qwen3vl_4b_fp8_scaled.safetensors"),
                      self.pieza("vae", "qwen_image_vae.safetensors")]
        with mock.patch.object(self.comp, "detectar", side_effect=AssertionError("no se lanza ComfyUI")):
            peticion = self.peticion(inventario)
        self.assertEqual(peticion["plantilla"]["id"], "krea2-txt2img")

    def test_krea_sin_vae_con_sdxl_instalado_usa_el_fallback_valido(self):
        inventario = [self.modelo_krea(), self.pieza("text_encoders", "qwen3vl_4b_fp8_scaled.safetensors"),
                      self.modelo_sdxl()]
        with mock.patch.object(self.comp, "detectar", side_effect=AssertionError("no se lanza ComfyUI")):
            peticion = self.peticion(inventario)
        self.assertEqual(peticion["plantilla"]["id"], "sdxl-txt2img")

    def test_krea_sin_vae_y_sin_fallback_no_se_prueba(self):
        inventario = [self.modelo_krea(), self.pieza("text_encoders", "qwen3vl_4b_fp8_scaled.safetensors")]
        generador_falso = type("G", (), {"iniciar": mock.Mock(side_effect=AssertionError("no debe generar"))})
        with mock.patch.object(self.comp, "detectar", side_effect=AssertionError("no se lanza ComfyUI")), \
                mock.patch.object(self.generar, "recursos", return_value=inventario):
            resultado = self.mig.probar_funcional("comfyui", lambda: False, generar_mod=generador_falso)
        self.assertEqual(resultado["estado"], "sin_modelo", resultado)
        generador_falso.iniciar.assert_not_called()

    def test_solo_sdxl_o_sin_recursos_tiene_resultado_previsible(self):
        self.assertEqual(self.peticion([self.modelo_sdxl()])["plantilla"]["id"], "sdxl-txt2img")
        self.assertIsNone(self.peticion([]))


if __name__ == "__main__":
    unittest.main()
