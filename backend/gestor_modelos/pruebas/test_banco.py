"""El banco de 18 casos corre y se limpia: ground truth sellado por contrato y por el CLI real.

Los 14 casos reproducibles (sin `pendiente`) llevan la señal REAL de su avería y su prueba falla si el
diagnóstico correspondiente se desactiva: ninguno pasa por ausencia de diagnóstico. Los que declaran
`senal_causal` (03, 06, 07 y 09) dejan de salir sin ella: la verdad no depende del síntoma. Los 4
casos `pendiente` (02, 08, 16, 18) están fuera de cobertura del diagnóstico actual y no cuentan
como averías reproducibles; su prueba sella la conducta honesta (no se ofrece reparación insegura).

Los casos de contrato se ejercitan con un doble del `Entorno` (lanzd, puertos, proceso vivo y catálogo
no tocan la máquina real); los de CLI siembran la fixture en el estado aislado y llaman al CLI real
(`diagnosticar` y `plan-reparacion`). Determinismo: reloj fijo (`AHORA_FIJO` en el contrato,
`FIJO_ATASCO_S` absoluto en la descarga atascada por CLI), sin `time.time()`.

Los casos CLI no dependen del estado real del disco: la prueba inyecta el estado de la raíz de datos
(montada / no montada) por la vía que consume `asistente_reparacion._detectar_nvme` (la declaración de
volúmenes que lee `almacenamiento_config.cargar` vía `BRIDA_ALMACENAMIENTO_CONFIG`) y comprueba el ruido
esperado de cada estado; la envoltura
relanza en subproceso cuando el archivo se lanza directamente, con HOME y tmp propios en 0700.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import almacenamiento_config  # noqa: E402
from gestor_modelos import asistente_reparacion as ar  # noqa: E402
from gestor_modelos import banco_averias as banco  # noqa: E402
from gestor_modelos import caso_asistente  # noqa: E402
from gestor_modelos import rutas  # noqa: E402

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
CLI = os.path.join(LIB, "bin", "modelos-control")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        sandbox = tempfile.mkdtemp(prefix="a24-13-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)
        casa = os.path.join(sandbox, "casa")
        os.makedirs(casa, exist_ok=True)
        volumen = os.path.join(sandbox, "volumen")
        os.makedirs(volumen, exist_ok=True)
        tmpdir = os.path.join(sandbox, "tmp")
        os.makedirs(tmpdir, exist_ok=True)
        # rutas.py crea «modelos-locales» al importarse con permisos por defecto; se pre-crea en
        # 0700 para que su makedirs(exist_ok=True) no afloje el sandbox.
        modelos_locales = os.path.join(sandbox, "modelos-locales")
        os.makedirs(modelos_locales, exist_ok=True)
        # El sandbox (mkdtemp ya es 0700) y toda la casa creada deben quedar en 0700.
        for carpeta in (casa, volumen, tmpdir, modelos_locales):
            os.chmod(carpeta, 0o700)
        entorno = {**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_TEST_INTERNO": "1",
                   "PYTHONDONTWRITEBYTECODE": "1", "GESTOR_LIB": LIB, "HOME": casa,
                   "TMPDIR": tmpdir, "GESTOR_PRUEBA_RAIZ": volumen}
        r = subprocess.run([sys.executable, "-m", "unittest",
                            "gestor_modelos.pruebas.test_banco", "-v"],
                           cwd=LIB, capture_output=True, text=True, env=entorno, timeout=900)
        self.assertEqual(r.returncode, 0, (r.stdout or "")[-4000:] + (r.stderr or "")[-5000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"no se ejecutó ningún test: {r.stderr[-3000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Doble:
    """Doble del `Entorno`: solo el estado en memoria de `banco_averias.campos`; nunca el real."""

    espera_servicio_s = 0
    espera_carga_s = 0
    dormir = staticmethod(lambda _segundos: None)

    def __init__(self, campos: dict):
        self.c = campos

    def ahora(self):
        return banco.AHORA_FIJO

    def descargas(self):
        return self.c.get("descargas", [])

    def trabajos(self):
        return self.c.get("trabajos", [])

    def catalogo(self):
        return self.c.get("catalogo", {})

    def registro_motores(self):
        return self.c.get("registro_motores", {})

    def motor_instalado(self, ident):
        return ident in self.c.get("instalados", set())

    def relevos(self, _ident, _spec, candidatos):
        return candidatos

    def overrides(self):
        return self.c.get("overrides", {})

    def menu(self):
        return self.c.get("menu", {})

    def carga_diagnostico(self, ident):
        return {}

    def reserva_chats(self):
        return {}

    def disponible_memoria(self):
        return {}

    def vivo(self, pid):
        return pid in self.c.get("vivos", set())

    def inicio(self, pid):
        return None

    def escucha(self, puerto):
        return puerto in self.c.get("escuchas", set())

    def ocupante(self, puerto, pid=None):
        otro = self.c.get("ocupantes", {}).get(puerto)
        return None if otro == pid else otro

    def programa(self, pid):
        return "programa-ajeno"

    def puerto_real(self, pid, esperado):
        return self.c.get("puertos_reales", {}).get(pid)

    def motor_reinstalable(self, ident):
        return ident in self.c.get("reinstalables", set())

    def registro_motor(self, motor, etiqueta):
        return self.c.get("registros", {}).get(motor, "")

    def instalacion(self, motor):
        return {}

    def bytes_danados(self, ident):
        return self.c.get("tamanos", {}).get(ident, 0)

    def bytes_motor(self, motor):
        return self.c.get("tamanos", {}).get(motor, 0)

    def motores_borrados(self):
        return []

    def acceso_por_renovar(self):
        return None

    def modelos_danados(self):
        return self.c.get("danados", {})

    def salud(self, puerto):
        return self.c.get("salud", {}).get(puerto)

    def agente(self, etiqueta):
        return self.c.get("agentes", {}).get(etiqueta, {"cargado": False, "estado": "desconocido",
                                                        "pid": None, "ultimo_codigo": None, "runs": None})

    def plist_existe(self, etiqueta):
        return etiqueta in self.c.get("plists", set())

    def registro(self, nombre):
        return self.c.get("registros", {}).get(nombre)

    def ruta_estado(self, nombre):
        return rutas.estado(nombre)

    def raiz_estado(self):
        return rutas.ESTADO

    def raiz_hf(self):
        return rutas.HF_HUB

    def raiz_generaciones(self):
        return rutas.GENERACIONES

    def planes_json(self):
        return []

    def trabajos_json(self):
        return []

    def json_crudo(self, ruta):
        return {"estado": "falta", "valor": None}

    def modo(self, ruta):
        return None

    def es_enlace(self, ruta):
        return False

    def es_montaje(self, punto):
        return False

    def volumen(self):
        return {"uuid": None, "punto": "/volumen-falso"}

    def nvme_montado(self):
        return True

    def hf_rotos(self):
        return []


def _cli(orden: list[str], entrada: str = "{}", extra_env: dict | None = None) -> dict:
    """Llama al CLI real con el entorno aislado heredado; devuelve el JSON."""
    entorno = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1", "GESTOR_LIB": LIB}
    if extra_env:
        entorno.update(extra_env)
    r = subprocess.run([sys.executable, CLI, *orden], input=entrada, capture_output=True,
                       text=True, timeout=120, cwd=LIB, env=entorno)
    if r.returncode not in (0, 1):
        raise AssertionError(f"CLI rc={r.returncode}: {(r.stderr or r.stdout)[-800:]}")
    try:
        return json.loads(r.stdout)
    except json.JSONDecodeError:
        raise AssertionError(f"CLI sin JSON (rc={r.returncode}): {(r.stdout or r.stderr)[-800:]}") from None


def _crear(ruta: str, valor) -> None:
    """Escribe la semilla con los modos que mantiene el gestor: 0700 en carpetas y 0600 en
    archivos, para que el diagnóstico de permisos no encuentre ruido en la fixture."""
    carpeta = os.path.dirname(ruta)
    os.makedirs(carpeta, exist_ok=True)
    os.chmod(carpeta, 0o700)
    texto = valor if isinstance(valor, str) else json.dumps(valor, ensure_ascii=False)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(texto)
    os.chmod(ruta, 0o600)


def _sembrar(caso: dict) -> list[tuple[str, object]]:
    """Escribe la semilla del caso en el estado y la caché HF aislados; devuelve lo escrito."""
    escritos: list[tuple[str, object]] = []
    estado_files, hf_files = caso["semilla"]()
    for nombre, valor in estado_files.items():
        ruta = rutas.estado(nombre)
        _crear(ruta, valor)
        escritos.append((ruta, valor))
    for nombre, valor in hf_files.items():
        ruta = os.path.join(rutas.HF_HUB, nombre)
        _crear(ruta, valor)
        escritos.append((ruta, valor))
    return escritos


def _limpiar_semilla(escritos: list[tuple[str, object]]) -> None:
    """Borra la semilla y los directorios que creó bajo la caché HF: cero residuos."""
    hub = os.path.realpath(rutas.HF_HUB)
    for ruta, _ in escritos:
        try:
            os.remove(ruta)
        except FileNotFoundError:
            pass
        carpeta = os.path.dirname(ruta)
        while carpeta.startswith(hub) and carpeta != hub:
            try:
                os.rmdir(carpeta)
            except OSError:
                break
            carpeta = os.path.dirname(carpeta)
    for carpeta in (hub, os.path.dirname(hub)):
        try:
            os.rmdir(carpeta)
        except OSError:
            pass

# Identidad sintética del volumen declarado como NO montado: un uuid de red no casa con el RE_UUID
# del catálogo, así el ruido sale no reparable — el mismo carácter que tenía el ruido documentado,
# ahora sellado por la fixture y no por el estado del disco real.
UUID_VOLUMEN_NO_MONTADO = "red:smbfs://192.0.2.20/datos-de-prueba"


def _sembrar_estado_raiz(estado: str, escritos: list[tuple[str, object]]) -> dict[str, str]:
    """Inyecta el estado de la raíz de datos por la vía que consume `_detectar_nvme`: la declaración de
    volúmenes que lee `almacenamiento_config.cargar` (puerta `BRIDA_ALMACENAMIENTO_CONFIG`, la misma que usa
    la app). `montada` no declara ningún volumen: la raíz queda en el disco montado del Mac, confianza
    `local`. `no_montada` declara un volumen de red sintético en la ruta de la raíz, que no está montado ahí:
    confianza `desconectado`. Devuelve el env extra para el CLI."""
    declaracion: dict = {"version": 1, "adicionales": []}
    if estado == "no_montada":
        declaracion["troncal"] = {"nombre": "Datos de prueba", "ruta": rutas.NVME,
                                  "uuid": UUID_VOLUMEN_NO_MONTADO}
    ruta = os.path.join(rutas.PRUEBA, "almacenamiento-inyectado.json")
    _crear(ruta, declaracion)
    escritos.append((ruta, declaracion))
    return {"BRIDA_ALMACENAMIENTO_CONFIG": ruta}


class TestBancoA2413(unittest.TestCase):
    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_aislamiento_activo(self):
        self.assertTrue(rutas.aislado(), "el banco nunca corre sin aislamiento")
        for raiz in (rutas.ESTADO, rutas.HF_HUB):
            self.assertTrue(os.path.realpath(raiz).startswith(os.path.realpath(rutas.NVME_PRUEBAS)),
                            f"raíz de prueba fuera del espacio aislado: {raiz}")
        casa = os.path.realpath(os.environ.get("HOME", ""))
        self.assertTrue(casa.startswith(os.path.realpath(rutas.BRIDA_TMP)),
                        f"HOME fuera de BRIDA_TMP: {casa}")

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_banco_sellado_y_consistente(self):
        self.assertEqual(banco.ids(), [f"{i:02d}" for i in range(1, 19)])
        acciones = {r["accion"] for r in ar.REPARACIONES.values()}
        self.assertEqual([c["id"] for c in banco.CASOS if c.get("pendiente")], ["02", "08", "16", "18"])
        self.assertEqual([c["id"] for c in banco.CASOS if c.get("senal_causal")], ["03", "06", "07", "09"])
        for caso in banco.CASOS:
            with self.subTest(caso=caso["id"]):
                esperado = caso["esperado"]
                self.assertEqual(set(esperado), {"codigo", "accion", "reparable"})
                self.assertIn(caso["via"], ("cli", "contrato"))
                self.assertEqual(esperado["reparable"], esperado["accion"] != banco.SIN_ACCION_SEGURA)
                self.assertIn(esperado["accion"], acciones | {banco.SIN_ACCION_SEGURA})
                self.assertTrue(("campos" in caso) != ("semilla" in caso),
                                "cada caso lleva exactamente una fixture, según su vía")
                if caso.get("pendiente"):
                    self.assertTrue(caso.get("motivo_pendiente", "").strip())
                    self.assertIsNone(esperado["codigo"])
                    self.assertFalse(esperado["reparable"])
                else:
                    # Todo caso reproducible tiene código real del catálogo: su prueba falla si ese
                    # diagnóstico se desactiva (ninguno pasa por ausencia de diagnóstico).
                    self.assertIn(esperado["codigo"], ar.DIAGNOSTICOS)
                    if esperado["reparable"]:
                        self.assertEqual(esperado["accion"],
                                         ar.REPARACIONES[esperado["codigo"]]["accion"])

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_casos_cli_por_el_cli_real(self):
        """Cada caso CLI verifica su causa sellada en ambos estados inyectados de la raíz de datos:
        el ruido se comprueba solo contra el ruido esperado de lo inyectado, nunca contra el
        estado real del disco."""
        for caso in banco.CASOS:
            if caso["via"] != "cli":
                continue
            for estado_raiz in ("montada", "no_montada"):
                with self.subTest(caso=caso["id"], raiz=estado_raiz):
                    escritos = _sembrar(caso)
                    try:
                        extra = _sembrar_estado_raiz(estado_raiz, escritos)
                        salida = _cli(["diagnosticar", "--json"], extra_env=extra)
                        self.assertIsNone(salida.get("error"), salida)
                        esperado = caso["esperado"]
                        instancias = salida["diagnosticos"]
                        ruido = [i for i in instancias if i["codigo"] != esperado["codigo"]]
                        ruido_esperado = [] if estado_raiz == "montada" else ["nvme_no_montado"]
                        self.assertEqual([i["codigo"] for i in ruido], ruido_esperado,
                                         f"caso {caso['id']} (raíz {estado_raiz}): ruido inesperado: {ruido}")
                        self.assertFalse(any(i["reparable"] for i in ruido),
                                         f"caso {caso['id']}: ruido reparable no inyectado: {ruido}")
                        if estado_raiz == "no_montada":
                            # La causa del ruido es la identidad inyectada, no el estado del disco.
                            self.assertEqual(ruido[0]["datos"]["confianza"],
                                             almacenamiento_config.DESCONECTADO, ruido)
                            self.assertEqual(ruido[0]["datos"]["uuid"], UUID_VOLUMEN_NO_MONTADO, ruido)
                        inst = next((i for i in instancias if i["codigo"] == esperado["codigo"]), None)
                        self.assertIsNotNone(inst, f"caso {caso['id']}: no se detectó {esperado['codigo']}")
                        self.assertTrue(inst["reparable"])
                        plan = _cli(["plan-reparacion", inst["id"], "--json-stdin"], extra_env=extra)
                        self._plan_ok(caso, plan)
                    finally:
                        _limpiar_semilla(escritos)
                        for ruta, _ in escritos:
                            self.assertFalse(os.path.exists(ruta), f"residuo tras limpiar: {ruta}")

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_casos_contrato_sobre_el_doble(self):
        for caso in banco.CASOS:
            if caso["via"] != "contrato":
                continue
            with self.subTest(caso=caso["id"]):
                salida = ar.diagnosticar(entorno=Doble(caso["campos"]()))
                self.assertIsNone(salida["error"])
                # La identidad del volumen se prueba por el CLI: este doble no la ofrece.
                self.assertEqual([x["codigo"] for x in salida["errores"]], ["nvme_no_montado"])
                esperado = caso["esperado"]
                if caso.get("pendiente"):
                    # Fuera de cobertura: se sella la conducta honesta, no se ofrece reparación.
                    self.assertTrue(caso.get("motivo_pendiente", "").strip())
                    self.assertFalse(any(i["reparable"] for i in salida["diagnosticos"]),
                                     f"caso {caso['id']}: ofreció una reparación insegura")
                    continue
                instancias = salida["diagnosticos"]
                self.assertEqual(len(instancias), 1, f"caso {caso['id']}: falsos positivos: {instancias}")
                inst = instancias[0]
                self.assertEqual(inst["codigo"], esperado["codigo"])
                self.assertEqual(inst["reparable"], esperado["reparable"])
                self._datos_ok(caso, inst)
                self._plan_ok(caso, ar.plan_reparacion(inst["id"], entorno=Doble(caso["campos"]())))

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_la_verdad_depende_de_la_causa(self):
        """Sin la señal causal de su fixture, el código sellado no sale: no se deduce del síntoma."""
        for caso in banco.CASOS:
            if not caso.get("senal_causal"):
                continue
            with self.subTest(caso=caso["id"]):
                campos = caso["campos"]()
                self.assertLessEqual(set(caso["senal_causal"]), set(campos))
                mutado = {k: v for k, v in campos.items() if k not in caso["senal_causal"]}
                vistos = [i["codigo"] for i in ar.diagnosticar(entorno=Doble(mutado))["diagnosticos"]]
                self.assertNotIn(caso["esperado"]["codigo"], vistos)

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_tabla_resultados_regenerada(self):
        """Imprime la tabla definitiva con lo observado de verdad en cada caso, nunca una tabla
        escrita a mano."""
        print("TABLA-CASOS")
        print("id|dominio|via|estado|codigo_sellado|codigo_observado|motivo")
        for caso in banco.CASOS:
            cid = caso["id"]
            esperado = caso["esperado"]
            estado = "pendiente" if caso.get("pendiente") else "reproducible"
            if caso["via"] == "contrato":
                instancias = ar.diagnosticar(entorno=Doble(caso["campos"]()))["diagnosticos"]
            else:
                escritos = _sembrar(caso)
                try:
                    out = _cli(["diagnosticar", "--json"])
                    self.assertIsNone(out.get("error"), out)
                    instancias = [i for i in out["diagnosticos"] if i["codigo"] != "nvme_no_montado"]
                finally:
                    _limpiar_semilla(escritos)
            codigos = [i["codigo"] for i in instancias]
            observado = "+".join(codigos) if codigos else "ninguno"
            if estado == "reproducible":
                self.assertIn(esperado["codigo"], codigos, f"caso {cid}: no reprodujo su avería: {codigos}")
            else:
                self.assertFalse(any(i["reparable"] for i in instancias),
                                 f"caso {cid}: ofreció una reparación insegura")
            print(f"{cid}|{caso['dominio']}|{caso['via']}|{estado}|{esperado['codigo'] or 'None'}|"
                  f"{observado}|{caso.get('motivo_pendiente', '')}")

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_modos_del_sandbox(self):
        """0700 en todo el árbol del sandbox y el HOME; 0600 en cada archivo."""
        raiz = os.path.realpath(rutas.PRUEBA)
        self.assertEqual(stat.S_IMODE(os.lstat(raiz).st_mode), 0o700, "el sandbox no es 0700")
        casa = os.path.realpath(os.environ["HOME"])
        self.assertEqual(stat.S_IMODE(os.lstat(casa).st_mode), 0o700, "el HOME no es 0700")
        for carpeta, dirs, archivos in os.walk(raiz):
            for nombre in dirs:
                ruta = os.path.join(carpeta, nombre)
                if not os.path.islink(ruta):
                    self.assertEqual(stat.S_IMODE(os.lstat(ruta).st_mode), 0o700,
                                     f"directorio sin 0700: {ruta}")
            for nombre in archivos:
                ruta = os.path.join(carpeta, nombre)
                if not os.path.islink(ruta):
                    self.assertEqual(stat.S_IMODE(os.lstat(ruta).st_mode), 0o600,
                                     f"archivo sin 0600: {ruta}")

    @unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
    def test_todos_envuelven_el_contrato_a24_01(self):
        for caso in banco.CASOS:
            with self.subTest(caso=caso["id"]):
                envuelto = banco.envolver_caso(caso)
                self.assertEqual(envuelto["version_contrato"], 1)
                self.assertEqual(envuelto["estado"], "abierto")
                self.assertEqual(envuelto["origen"], "diagnostico")
                self.assertEqual(len(envuelto["evidencias"]), 1)
                self.assertEqual(len(envuelto["hallazgos"]), 1)
                ref = envuelto["evidencias"][0]["referencia"]
                self.assertEqual(ref, f"banco:{caso['id']}")
                for marca in ("/", "\\", "@", "~", "..", "://"):
                    self.assertNotIn(marca, ref)
                self.assertEqual(envuelto["hallazgos"][0]["codigo"],
                                 caso["esperado"]["codigo"] or "desconocida")
                # Ida y vuelta por el contrato real; el secreto sembrado en el banco no sobrevive.
                texto = caso_asistente.serializar(envuelto)
                self.assertEqual(caso_asistente.parsear_caso(texto), envuelto)
                self.assertNotIn(banco.SECRETO_SINTETICO, texto)

    def _datos_ok(self, caso: dict, inst: dict) -> None:
        de = caso.get("datos_esperados")
        if not de:
            return
        if "bytes_total" in de:
            self.assertEqual(inst["datos"]["bytes_total"], de["bytes_total"])
        if de.get("bytes_hechos_supera_total"):
            self.assertGreater(inst["datos"]["bytes_hechos"], inst["datos"]["bytes_total"])
        if "mensaje_contiene" in de:
            self.assertIn(de["mensaje_contiene"], inst["datos"]["mensaje"])

    def _plan_ok(self, caso: dict, plan: dict) -> None:
        esperado = caso["esperado"]
        if esperado["accion"] == banco.SIN_ACCION_SEGURA:
            self.assertEqual(plan.get("estado"), "error", f"caso {caso['id']}: ofreció un plan")
            self.assertEqual(plan.get("error", {}).get("codigo"), "no_reparable")
            return
        self.assertEqual(plan.get("estado"), "preparado", f"caso {caso['id']}: {plan}")
        self.assertEqual(plan["pasos"][0]["accion"], esperado["accion"])
        self.assertEqual(len(plan["pasos"]), len(plan["deshace"]))
        self.assertTrue(plan["reversible"])
        self.assertTrue(plan["requiere_confirmacion"])


if __name__ == "__main__":
    unittest.main()