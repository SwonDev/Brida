"""Asistente de primera ejecución: detección solo lectura y raíces libres con confirmación.

Cada caso usa un HOME temporal limpio: nunca toca la configuración real del usuario. Los casos:
- Sin confirmación no se escribe nada.
- Un volumen no montado o colgado falla cerrado con un mensaje accionable y sin archivo.
- Cada una de las cinco raíces es independiente: ninguna se deriva a la fuerza dentro de otra.
- El disco del Mac se permite con `protegerDiscoInterno=false` y se rechaza con `true`; nunca se propone.
- Lo guardado vuelve a leerse igual con `rutas.raices_efectivas`, con respaldo fechado y avisos.
- `detectar` no escribe nada en disco y publica `papel`, `aviso`, `libre_bytes` y `escribible`.
- Un `raices.json` antiguo con solo `nvme` y `estado` resuelve las cinco claves con la tabla.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import time
import tempfile
import stat
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import almacenamiento_config as ac, primera_ejecucion, rutas  # noqa: E402

VOLUMEN_AUSENTE = "/Volumes/brida-r505-no-montado"


def _raices_en(directorio, runtimes=None):
    ai = os.path.join(directorio, "AI")
    return {
        "nvme": ai,
        "hf_hub": os.path.join(ai, "huggingface", "hub"),
        "runtimes": runtimes or os.path.join(ai, "runtimes"),
        "generaciones": os.path.join(ai, "generaciones"),
        "estado": os.path.join(ai, "estado"),
    }


def _instantanea(directorio):
    marcas = []
    for raiz, dirs, archivos in os.walk(directorio):
        for nombre in dirs + archivos:
            marcas.append(os.path.relpath(os.path.join(raiz, nombre), directorio))
    return sorted(marcas)


class _HomeAislado(unittest.TestCase):
    """HOME temporal limpio: las rutas por defecto de la propuesta caen dentro de él."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="primera-ejecucion-", dir=rutas.PRUEBA or None)
        self.addCleanup(self._tmp.cleanup)
        self._home_previo = os.environ.get("HOME")
        os.environ["HOME"] = self._tmp.name
        self.addCleanup(self._restaurar_home)
        self.config = os.path.join(self._tmp.name, "config", "raices.json")

    def _restaurar_home(self):
        if self._home_previo is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = self._home_previo

    def _con_red(self, nombre="volumen-red", tipo="smbfs"):
        """Tabla de montajes inyectada: `self.red` es un recurso de red (texto de la tabla), lo demás el disco del Mac.

        `self.responde` decide si su anfitrión contesta a la sonda; nada abre una conexión real."""
        base = os.path.realpath(self._tmp.name)
        self.red = os.path.join(base, nombre)
        os.makedirs(self.red)
        origen = "//u@192.0.2.10/BibliotecaCompartida" if tipo == "smbfs" else "192.0.2.10:/datos"
        self.tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                      {"punto": "/System/Volumes/Data", "tipo": "apfs", "origen": "/dev/disk3s5"},
                      {"punto": self.red, "tipo": tipo, "origen": origen}]
        self.responde = True
        for vaciar in (ac._vaciar_cache, ac._CACHE_SONDEO.clear):
            vaciar()
            self.addCleanup(vaciar)
        for parche in (mock.patch.object(ac, "montajes", side_effect=lambda: list(self.tabla)),
                       mock.patch.object(ac, "_GETFSSTAT", object()),
                       mock.patch.object(ac, "_responde", side_effect=lambda *a, **k: self.responde)):
            parche.start()
            self.addCleanup(parche.stop)


class TestGuardar(_HomeAislado):
    def test_sin_confirmacion_no_escribe_nada(self):
        salida = primera_ejecucion.guardar({"raices": _raices_en(self._tmp.name)}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "confirmacion")
        self.assertFalse(os.path.exists(self.config))

    def test_volumen_no_montado_falla_cerrado_sin_archivo(self):
        raices = _raices_en(self._tmp.name)
        raices["nvme"] = os.path.join(VOLUMEN_AUSENTE, "AI")
        raices["hf_hub"] = os.path.join(raices["nvme"], "huggingface", "hub")
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "volumen_no_montado")
        self.assertIn(VOLUMEN_AUSENTE, salida["error"]["mensaje"])
        self.assertIn("No se ha guardado nada", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_guardado_se_relee_igual_y_con_permisos_privados(self):
        raices = _raices_en(self._tmp.name)
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertIsNone(salida["error"])
        self.assertEqual(rutas.raices_efectivas(self.config), raices)
        self.assertEqual(stat.S_IMODE(os.stat(self.config).st_mode), 0o600)
        with open(self.config, encoding="utf-8") as f:
            self.assertEqual(json.load(f), raices)
        self.assertEqual(salida["avisos"], [])
        self.assertIsNone(salida["respaldo"])

    def test_la_biblioteca_elegida_queda_lista_para_usarse(self):
        raices = _raices_en(self._tmp.name)
        raices["nvme"] = os.path.join(self._tmp.name, "Brida", "AI")
        self.assertFalse(ac.almacen_conectado(raices["nvme"]))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertTrue(ac.almacen_conectado(raices["nvme"]))

    def test_guardar_dos_veces_deja_respaldo_fechado_y_conserva_el_anterior(self):
        raices = _raices_en(self._tmp.name)
        primera = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(primera["estado"], "ok")
        otras = dict(raices, generaciones=os.path.join(self._tmp.name, "generaciones-2"))
        segunda = primera_ejecucion.guardar({"confirmado": True, "raices": otras}, ruta_config=self.config)
        self.assertEqual(segunda["estado"], "ok", segunda)
        self.assertTrue(segunda["respaldo"].startswith("raices.json.bak-"), segunda["respaldo"])
        with open(
            os.path.join(os.path.dirname(self.config), segunda["respaldo"]),
            encoding="utf-8",
        ) as f:
            self.assertEqual(json.load(f), raices)
        with open(self.config, encoding="utf-8") as f:
            self.assertEqual(json.load(f), otras)

    def test_raiz_relativa_se_rechaza_con_error_claro(self):
        raices = _raices_en(self._tmp.name)
        raices["runtimes"] = "relativa/runtimes"
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "ruta_invalida")
        self.assertIn("ruta completa", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_raiz_con_punto_punto_se_rechaza(self):
        raices = _raices_en(self._tmp.name)
        raices["estado"] = os.path.join(self._tmp.name, "a", "..", "b")
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "ruta_invalida")
        self.assertFalse(os.path.exists(self.config))

    def test_config_inaccesible_falla_cerrado_con_error_accionable(self):
        # Configuración aislada fuera de su sandbox: la app la sustituye por una ruta imposible.
        raices = _raices_en(self._tmp.name)
        ruta = "/dev/null/brida-config-fuera-de-prueba/raices.json"
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=ruta)
        self.assertEqual(salida["estado"], "error")
        self.assertIn("No se ha guardado nada", salida["error"]["mensaje"])
        self.assertNotIn("/dev/null", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_raiz_individual_fuera_de_la_biblioteca_se_permite(self):
        # Cada clave es libre e independiente. Una carpeta de motores fuera de la biblioteca es válida.
        raices = _raices_en(self._tmp.name, runtimes=os.path.join(self._tmp.name, "mis-motores"))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertEqual(salida["raices"]["runtimes"], raices["runtimes"])

    def test_entrada_de_otra_forma_se_rechaza_sin_escribir(self):
        raices = _raices_en(self._tmp.name)
        del raices["estado"]
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "entrada")
        self.assertFalse(os.path.exists(self.config))

    def test_raiz_que_es_un_archivo_se_rechaza(self):
        archivo = os.path.join(self._tmp.name, "no-es-carpeta")
        with open(archivo, "w", encoding="utf-8") as f:
            f.write("x")
        raices = _raices_en(self._tmp.name)
        raices["generaciones"] = archivo
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "ruta_invalida")
        self.assertIn("archivo", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_estado_dentro_de_generaciones_se_rechaza_por_incompatible(self):
        raices = _raices_en(self._tmp.name)
        generaciones = os.path.join(self._tmp.name, "salidas")
        raices["generaciones"] = generaciones
        raices["estado"] = os.path.join(generaciones, "estado")
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "ruta_invalida")
        self.assertIn("generaciones", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_generaciones_en_red_se_guarda_con_aviso(self):
        """Una raíz de datos en red es válida; se guarda y se devuelve `aviso: red`."""
        raices = _raices_en(self._tmp.name)
        self._con_red()
        remota = os.path.join(self.red, "generaciones")
        salida = primera_ejecucion.guardar(
            {"confirmado": True, "raices": dict(raices, generaciones=remota)},
            ruta_config=self.config,
        )
        self.assertEqual(salida["estado"], "ok", salida)
        avisos = {a["clave"]: a["aviso"] for a in salida["avisos"]}
        self.assertEqual(avisos.get("generaciones"), "red")
        self.assertEqual(
            next(a["mensaje"] for a in salida["avisos"] if a["clave"] == "generaciones"),
            "Los modelos se leen por la red; la ejecución usa este Mac. Puede ser más lento y se pausa si la red cae.",
        )
        with open(self.config, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["generaciones"], remota)

    def test_runtimes_en_red_se_rechaza_sin_escribir(self):
        """Los motores nunca se ejecutan desde una carpeta de red."""
        raices = _raices_en(self._tmp.name)
        self._con_red()
        remota = os.path.join(self.red, "runtimes")
        salida = primera_ejecucion.guardar(
            {"confirmado": True, "raices": dict(raices, runtimes=remota)},
            ruta_config=self.config,
        )
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "runtimes_en_red")
        self.assertIn("este Mac", salida["error"]["mensaje"])
        self.assertIn("No se ha guardado nada", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_runtimes_en_red_con_nombre_enganoso_y_variantes_de_ruta(self):
        """Ataques: SMB y NFS con nombre de disco local, mayúsculas, `//`, `./`, barra final y enlace/sub."""
        for tipo in ("smbfs", "nfs"):
            with self.subTest(tipo=tipo):
                ac._vaciar_cache()
                if hasattr(self, "red"):
                    shutil.rmtree(self.red)
                self._con_red(nombre="smb-local-name", tipo=tipo)
                os.makedirs(os.path.join(self.red, "runtimes"), exist_ok=True)
                enlace = os.path.join(self._tmp.name, f"enlace-{tipo}")
                os.symlink(self.red, enlace)
                variantes = (os.path.join(self.red, "runtimes"), self.red + "//runtimes", self.red + "/./runtimes",
                             os.path.join(self.red, "runtimes") + "/",
                             os.path.join(os.path.dirname(self.red), "SMB-LOCAL-NAME", "runtimes"),
                             os.path.join(enlace, "runtimes", "sub"))
                for ruta in variantes:
                    salida = primera_ejecucion.guardar(
                        {"confirmado": True, "raices": dict(_raices_en(self._tmp.name), runtimes=ruta)},
                        ruta_config=self.config)
                    self.assertEqual((salida["estado"], (salida["error"] or {}).get("codigo")),
                                     ("error", "runtimes_en_red"), ruta)
                    self.assertFalse(os.path.exists(self.config), ruta)

    def test_enlace_local_hacia_la_red_se_juzga_por_su_destino(self):
        """Un enlace del disco del Mac hacia la red es red, con la identidad que usa la instalación."""
        self._con_red()
        raices = _raices_en(self._tmp.name)
        os.makedirs(os.path.join(self.red, "runtimes"))
        os.makedirs(os.path.join(self.red, "generaciones"))
        enlace_runtimes = os.path.join(self._tmp.name, "motores-enlace")
        enlace_datos = os.path.join(self._tmp.name, "salidas-enlace")
        os.symlink(os.path.join(self.red, "runtimes"), enlace_runtimes)
        os.symlink(os.path.join(self.red, "generaciones"), enlace_datos)
        salida = primera_ejecucion.guardar(
            {"confirmado": True, "raices": dict(raices, runtimes=enlace_runtimes)}, ruta_config=self.config)
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "runtimes_en_red"))
        self.assertFalse(os.path.exists(self.config))
        salida = primera_ejecucion.guardar(
            {"confirmado": True, "raices": dict(raices, generaciones=enlace_datos)}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertIn({"clave": "generaciones", "aviso": "red"},
                      [{"clave": a["clave"], "aviso": a["aviso"]} for a in salida["avisos"]])

    def test_estado_en_red_se_admite_sin_aviso(self):
        """Solo se excluye `runtimes`; `estado` en red se guarda y no lleva el aviso de modelos por la red."""
        self._con_red()
        raices = dict(_raices_en(self._tmp.name), estado=os.path.join(self.red, "estado"))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertNotIn("estado", [a["clave"] for a in salida["avisos"]])

    def test_sin_tabla_de_montajes_runtimes_falla_cerrado(self):
        """Sin tabla no se puede descartar la red; se rechaza sin escribir y el motivo es el real."""
        self._con_red()
        raices = _raices_en(self._tmp.name)
        self.tabla = []   # `montajes()` devuelve la tabla vacía cuando el núcleo no la entrega
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "red_sin_comprobar"))
        self.assertIn("tabla de montajes", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))
        for clave in rutas.CLAVES_RAICES:
            self.assertEqual(primera_ejecucion._problema_raiz(clave, raices[clave])[0], "red_sin_comprobar", clave)

    def test_volumen_que_cae_tras_validar_se_avisa(self):
        """Si el almacenamiento deja de responder entre la validación y la escritura, no sale un `ok` mudo."""
        raices = _raices_en(self._tmp.name)
        with mock.patch.object(ac, "responde_ahora", return_value=False):
            salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        caidas = sorted(a["clave"] for a in salida["avisos"] if a["aviso"] == "desconectado")
        self.assertEqual(caidas, sorted(rutas.CLAVES_RAICES))
        self.assertTrue(os.path.isfile(self.config))

    def test_raiz_colgada_falla_cerrado_sin_escribir_y_sin_colgar(self):
        """Un montaje colgado no bloquea la orden y no se guarda nada."""
        self._con_red()
        self.responde = False
        raices = _raices_en(self._tmp.name)
        inicio = time.monotonic()
        salida = primera_ejecucion.guardar(
            {
                "confirmado": True,
                "raices": dict(raices, generaciones=os.path.join(self.red, "AI", "generaciones")),
            },
            ruta_config=self.config,
        )
        self.assertLess(time.monotonic() - inicio, 5.0)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "volumen_no_montado")
        self.assertIn("no responde", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    @mock.patch.object(rutas, "protege_disco_interno", lambda: False)
    def test_runtimes_en_el_disco_del_mac_se_permite_si_no_esta_protegido(self):
        raices = _raices_en(self._tmp.name, runtimes=os.path.join(self._tmp.name, "runtimes-mac"))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertEqual(salida["raices"]["runtimes"], raices["runtimes"])

    @mock.patch.object(rutas, "protege_disco_interno", lambda: True)
    def test_runtimes_en_el_disco_del_mac_se_permite_aunque_este_protegido(self):
        """El disco del Mac siempre vale para `runtimes` (son programas, no datos)."""
        self._con_red()
        raices = _raices_en(self.red, runtimes=os.path.join(self._tmp.name, "runtimes-mac"))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertEqual(salida["raices"]["runtimes"], raices["runtimes"])

    @mock.patch.object(rutas, "protege_disco_interno", lambda: True)
    def test_una_raiz_de_datos_en_el_disco_protegido_se_rechaza(self):
        raices = _raices_en(self._tmp.name, runtimes=os.path.join(self._tmp.name, "runtimes-mac"))
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "disco_interno_protegido")
        self.assertIn("protegido", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_cada_raiz_se_valida_sola_y_el_error_nombra_su_papel(self):
        raices = _raices_en(self._tmp.name)
        raices["hf_hub"] = os.path.join(VOLUMEN_AUSENTE, "hub")
        salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "volumen_no_montado")
        self.assertIn("Caché de Hugging Face", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_alias_del_disco_del_sistema_no_se_toma_por_volumen_desconectado(self):
        # «/Volumes/Macintosh HD» es un alias del disco del sistema: el mensaje no debe decir «no conectado».
        real = os.path.realpath

        def alias(ruta, *args, **kwargs):
            return "/AI" if "Macintosh HD" in str(ruta) else real(ruta, *args, **kwargs)

        with mock.patch.object(primera_ejecucion.os.path, "realpath", side_effect=alias):
            self.assertIsNone(primera_ejecucion._volumen_de("/Volumes/Macintosh HD/AI"))


class TestDetectar(_HomeAislado):
    def test_intel_se_detiene_antes_de_leer_o_escribir_en_primera_ejecucion(self):
        with mock.patch.object(ac.sys, "platform", "darwin"), \
             mock.patch.object(ac.platform, "machine", return_value="x86_64"), \
             mock.patch.object(ac.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0\n", "")), \
             mock.patch.object(primera_ejecucion, "_raices", side_effect=AssertionError("no debe continuar")):
            detectar = primera_ejecucion.detectar(ruta_config=self.config)
            guardar = primera_ejecucion.guardar({}, ruta_config=self.config)
        for salida in (detectar, guardar):
            self.assertEqual(salida["estado"], "error")
            self.assertEqual(salida["error"]["codigo"], "arquitectura_no_compatible")
            self.assertIn("Apple Silicon", salida["error"]["mensaje"])
            self.assertIn("No se instaló nada", salida["error"]["mensaje"])
        self.assertFalse(os.path.exists(self.config))

    def test_detectar_no_escribe_nada_en_disco(self):
        antes = _instantanea(self._tmp.name)
        primera_ejecucion.detectar({"comprobaciones": ["raices", "disco", "modelos"]}, ruta_config=self.config)
        self.assertEqual(_instantanea(self._tmp.name), antes)

    def test_carpetas_ai_en_prueba_aislada_no_enumera_volumes(self):
        """En prueba aislada las carpetas «AI» no enumeran `/Volumes` del Mac."""
        if not rutas.PRUEBA:
            self.skipTest("solo aplica a prueba aislada")
        listdir_real = os.listdir
        llamadas = []

        def listdir_guardado(ruta, *args, **kwargs):
            if os.fspath(ruta) == "/Volumes":
                llamadas.append(ruta)
                raise AssertionError("se enumeró /Volumes en prueba aislada")
            return listdir_real(ruta, *args, **kwargs)

        with mock.patch.object(primera_ejecucion.os, "listdir", side_effect=listdir_guardado):
            carpetas = primera_ejecucion._carpetas_ai()
        self.assertEqual(llamadas, [])
        self.assertIsInstance(carpetas, list)

    def test_configuracion_invalida_se_informa_y_no_bloquea(self):
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump({"clave_desconocida": "x"}, f)
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["raices"]["origen"], "invalido")
        self.assertIn("claves desconocidas", salida["raices"]["error"])
        self.assertTrue(salida["raices"]["propuesta"])

    def test_cada_raiz_publica_papel_aviso_bytes_y_permiso(self):
        solas = []
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        for raiz in salida["raices"]["actuales"] + salida["raices"]["propuesta"]:
            self.assertTrue(
                {
                    "clave",
                    "papel",
                    "ruta",
                    "existe",
                    "montado",
                    "volumen",
                    "aviso",
                    "libre_bytes",
                    "escribible",
                }
                <= set(raiz),
                raiz,
            )
            self.assertIn(raiz["papel"], primera_ejecucion.PAPELES.values())
            self.assertIsInstance(raiz["escribible"], bool)
            solas.append(raiz["aviso"])
        # `volumenes` conserva la forma `[String]` que decodifica la app.
        self.assertTrue(all(isinstance(v, str) for v in salida["raices"]["volumenes"]))
        self.assertTrue(min(r["libre_bytes"] for r in salida["raices"]["actuales"] if r["libre_bytes"] is not None) > 0)

    def test_importa_con_configuracion_guardada_y_volumen_desmontado(self):
        ruta = os.path.join(VOLUMEN_AUSENTE, "AI")
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump({"nvme": ruta}, f)
        codigo = (
            "from gestor_modelos import rutas\n"
            "from gestor_modelos import app_api  # noqa: F401  el backend entero debe importar\n"
            f"assert rutas.NVME == {ruta!r}\n"
            "print('importado')\n"
            "try:\n    rutas.exigir_nvme()\n"
            "except rutas.SinNvme:\n    print('fallo cerrado')\n"
            "else:\n    raise SystemExit('debía fallar cerrado')\n"
        )
        entorno = os.environ.copy()
        entorno.pop("GESTOR_PRUEBA", None)
        entorno.pop("GESTOR_PRUEBA_RAIZ", None)
        entorno.pop("GESTOR_TEST_INTERNO", None)
        entorno.pop("GESTOR_TMP_PRUEBAS", None)
        entorno.update(
            {
                "HOME": self._tmp.name,
                "BRIDA_CONFIG_DIR": os.path.dirname(self.config),
                "PYTHONPATH": str(LIB),
                "PYTHONDONTWRITEBYTECODE": "1",
            }
        )
        proceso = subprocess.run(
            [sys.executable, "-c", codigo],
            env=entorno,
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertIn("importado", proceso.stdout)
        self.assertIn("fallo cerrado", proceso.stdout)

    def test_importa_con_configuracion_invalida_sin_tumbar_el_backend(self):
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            f.write("{ no es json")
        codigo = "from gestor_modelos import app_api; print('importado')\n"
        entorno = os.environ.copy()
        for clave in ("GESTOR_PRUEBA", "GESTOR_PRUEBA_RAIZ", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS"):
            entorno.pop(clave, None)
        entorno.update(
            {
                "HOME": self._tmp.name,
                "BRIDA_CONFIG_DIR": os.path.dirname(self.config),
                "PYTHONPATH": str(LIB),
                "PYTHONDONTWRITEBYTECODE": "1",
            }
        )
        proceso = subprocess.run(
            [sys.executable, "-c", codigo],
            env=entorno,
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertIn("importado", proceso.stdout)

    @mock.patch.object(primera_ejecucion, "_carpetas_ai", return_value=[])
    def test_deteccion_completa_con_configuracion_desmontada(self, _carpetas):
        raices = _raices_en(self._tmp.name)
        raices["nvme"] = os.path.join(VOLUMEN_AUSENTE, "AI")
        raices["hf_hub"] = os.path.join(raices["nvme"], "huggingface", "hub")
        raices["generaciones"] = os.path.join(raices["nvme"], "generaciones")
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(raices, f)
        salida = primera_ejecucion.detectar(
            {"comprobaciones": list(primera_ejecucion.COMPROBACIONES)},
            ruta_config=self.config,
        )
        self.assertEqual(salida["estado"], "ok")
        self.assertIsNone(salida["error"])
        self.assertIsNone(salida["raices"]["error"])
        nvme = next(r for r in salida["raices"]["actuales"] if r["clave"] == "nvme")
        self.assertFalse(nvme["montado"])
        self.assertEqual(nvme["volumen"], VOLUMEN_AUSENTE)
        for clave in ("mac", "disco", "motores", "modelos"):
            self.assertIn(clave, salida)
        self.assertIsNone(salida["disco"]["libre_gib"])

    def test_carpeta_sin_permiso_de_escritura_no_es_escribible(self):
        carpeta = os.path.join(self._tmp.name, "solo-lectura")
        os.makedirs(carpeta)
        os.chmod(carpeta, 0o500)
        self.addCleanup(os.chmod, carpeta, 0o700)
        self.assertFalse(primera_ejecucion._espacio(carpeta)["escribible"])

    def test_volumen_desmontado_no_muestra_espacio_del_disco_del_mac(self):
        espacio = primera_ejecucion._espacio(os.path.join(VOLUMEN_AUSENTE, "AI"))
        self.assertIsNone(espacio["libre_gib"])
        self.assertIsNone(espacio["total_gib"])
        self.assertIsNone(espacio["libre_bytes"])
        self.assertFalse(espacio["escribible"])

    @mock.patch.object(
        primera_ejecucion,
        "_espacio",
        return_value={
            "libre_gib": 7.0,
            "total_gib": 10.0,
            "libre_bytes": 7 * 2**30,
            "escribible": True,
        },
    )
    def test_revisar_mide_el_volumen_seleccionado(self, espacio):
        biblioteca = "/Volumes/brida-r505/AI"
        salida = primera_ejecucion.detectar(
            {"comprobaciones": ["disco"], "biblioteca": biblioteca},
            ruta_config=self.config,
        )
        self.assertEqual(salida["disco"]["libre_gib"], 7.0)
        espacio.assert_any_call(biblioteca)

    @mock.patch.object(primera_ejecucion, "_carpetas_ai", return_value=[])
    def test_volumen_configurado_sin_montar_no_cambia_la_preseleccion(self, _carpetas):
        raices = _raices_en(self._tmp.name)
        raices["nvme"] = os.path.join(VOLUMEN_AUSENTE, "AI")
        raices["hf_hub"] = os.path.join(raices["nvme"], "huggingface", "hub")
        raices["generaciones"] = os.path.join(raices["nvme"], "generaciones")
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(raices, f)
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["raices"]["origen"], "configuracion")
        self.assertIsNone(salida["raices"]["error"])
        nvme = next(r for r in salida["raices"]["actuales"] if r["clave"] == "nvme")
        self.assertFalse(nvme["montado"])
        self.assertEqual(nvme["volumen"], VOLUMEN_AUSENTE)
        self.assertEqual(salida["raices"]["preseleccion"], "actual")
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        self.assertEqual(propuesta["nvme"], raices["nvme"])

    @mock.patch.object(primera_ejecucion, "_carpetas_ai", return_value=["/volumen-simulado/AI"])
    def test_biblioteca_guardada_no_se_sustituye_por_otro_volumen(self, _carpetas):
        raices = _raices_en(self._tmp.name)
        raices["nvme"] = os.path.join(VOLUMEN_AUSENTE, "AI")
        raices["hf_hub"] = os.path.join(raices["nvme"], "huggingface", "hub")
        raices["generaciones"] = os.path.join(raices["nvme"], "generaciones")
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(raices, f)
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(salida["raices"]["preseleccion"], "actual")
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        self.assertEqual(propuesta["nvme"], raices["nvme"])
        self.assertIn("/volumen-simulado/AI", salida["raices"]["volumenes"])

    def test_biblioteca_elegida_respeta_las_raices_que_el_usuario_fijo(self):
        """Una biblioteca elegida cambia `nvme` y las derivadas NO fijadas; lo declarado no se toca."""
        personal = os.path.join(self._tmp.name, "mis-runtimes")
        estado = os.path.join(self._tmp.name, "mi-estado")
        raices = _raices_en(self._tmp.name, runtimes=personal)
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        # Solo lo que el usuario fijó: `nvme`, `runtimes` y `estado`. `hf_hub` y `generaciones`, derivadas.
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump({"nvme": raices["nvme"], "runtimes": personal, "estado": estado}, f)
        otra = os.path.join(self._tmp.name, "otra-biblioteca")
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"], "biblioteca": otra}, ruta_config=self.config)
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        self.assertEqual(salida["raices"]["preseleccion"], "elegida")
        self.assertEqual(propuesta["nvme"], otra)
        # La carpeta de motores y el estado que fijó el usuario se conservan tal cual.
        self.assertEqual(propuesta["runtimes"], personal)
        self.assertEqual(propuesta["estado"], estado)
        self.assertEqual(propuesta["hf_hub"], os.path.join(otra, "huggingface", "hub"))
        self.assertEqual(propuesta["generaciones"], os.path.join(otra, "generaciones"))

    def test_biblioteca_elegida_deriva_runtimes_si_no_habia_eleccion(self):
        salida = primera_ejecucion.detectar(
            {
                "comprobaciones": ["raices"],
                "biblioteca": os.path.join(self._tmp.name, "nueva"),
            },
            ruta_config=self.config,
        )
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        self.assertEqual(propuesta["runtimes"], os.path.join(self._tmp.name, "nueva", "runtimes"))

    def test_cambiar_de_biblioteca_no_deja_motores_instalados_atras(self):
        """De la red al disco del Mac: los motores siguen en `~/AI/runtimes`, aunque la carpeta por defecto sea otra."""
        self._con_red()
        casa = self._tmp.name
        instalados, nueva = os.path.join(casa, "AI", "runtimes"), os.path.join(casa, "Brida", "AI")
        os.makedirs(os.path.join(instalados, "llamacpp"))
        os.makedirs(os.path.dirname(self.config))
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump({"nvme": os.path.join(self.red, "AI")}, f)
        pedir = {"comprobaciones": ["raices"], "biblioteca": nueva}
        for existentes, esperada in (((), instalados), (("otro",), instalados),
                                     (("llamacpp",), os.path.join(nueva, "runtimes"))):
            for motor in existentes:
                os.makedirs(os.path.join(nueva, "runtimes", motor))
            salida = primera_ejecucion.detectar(pedir, ruta_config=self.config)
            propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
            self.assertEqual(propuesta["runtimes"], esperada, existentes)

    def test_con_biblioteca_en_red_runtimes_se_propone_en_el_mac(self):
        """Con la biblioteca en red, `runtimes` va a `~/AI/runtimes` (el cómputo es local)."""
        self._con_red()
        salida = primera_ejecucion.detectar(
            {"comprobaciones": ["raices"], "biblioteca": os.path.join(self.red, "AI")}, ruta_config=self.config)
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        self.assertEqual(propuesta["runtimes"], os.path.join(self._tmp.name, "AI", "runtimes"))

    def test_propuesta_coincide_con_la_derivacion_del_backend(self):
        otra = os.path.join(self._tmp.name, "biblioteca-paridad")
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"], "biblioteca": otra}, ruta_config=self.config)
        propuesta = {r["clave"]: r["ruta"] for r in salida["raices"]["propuesta"]}
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        # rutas.H se fija al importar: runtimes y estado se declaran explícitos para no depender del HOME real.
        completa = {
            "nvme": otra,
            "runtimes": propuesta["runtimes"],
            "estado": propuesta["estado"],
        }
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(completa, f)
        self.assertEqual(propuesta, rutas.raices_efectivas(self.config))

    def test_biblioteca_relativa_se_rechaza(self):
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"], "biblioteca": "AI"}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "entrada")

    def test_revisar_solo_repite_las_comprobaciones_pedidas(self):
        salida = primera_ejecucion.detectar({"comprobaciones": ["disco"]}, ruta_config=self.config)
        self.assertEqual(
            set(salida) - {"version_contrato", "estado", "error", "comprobaciones"},
            {"disco"},
        )
        self.assertIsNone(salida["error"])
        # Sin biblioteca montada no se mide el disco del Mac: el espacio queda vacío, nunca un dato falso.
        self.assertIn("libre_gib", salida["disco"])

    def test_comprobacion_desconocida_se_rechaza(self):
        salida = primera_ejecucion.detectar({"comprobaciones": ["descargas"]}, ruta_config=self.config)
        self.assertEqual(salida["error"]["codigo"], "entrada")

    @mock.patch.object(primera_ejecucion, "_carpetas_ai", return_value=[])
    def test_propuesta_sin_volumen_no_cae_a_un_disco_personal(self, _carpetas):
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        nvme = next(r for r in salida["raices"]["propuesta"] if r["clave"] == "nvme")
        self.assertTrue(nvme["ruta"].startswith("/Volumes/"), nvme["ruta"])
        self.assertFalse(nvme["ruta"].startswith(self._tmp.name), nvme["ruta"])

    @mock.patch.object(primera_ejecucion, "_carpetas_ai", return_value=[])
    @mock.patch.object(rutas, "protege_disco_interno", lambda: True)
    def test_propuesta_nunca_es_el_disco_del_mac_con_la_proteccion_activa(self, _carpetas):
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices"]}, ruta_config=self.config)
        for raiz in salida["raices"]["propuesta"]:
            if raiz["clave"] in ("nvme", "hf_hub", "generaciones"):
                self.assertTrue(
                    raiz["ruta"].startswith("/Volumes/") and rutas.NVME_NO_MONTADO in raiz["ruta"],
                    raiz,
                )

    def test_detectar_con_montaje_colgado_no_bloquea_y_lo_marca(self):
        """`detectar`: sin tocar el montaje, `montado` es falso y no se cuelga."""
        self._con_red()
        self.responde = False
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(_raices_en(self.red), f)
        inicio = time.monotonic()
        salida = primera_ejecucion.detectar({"comprobaciones": ["raices", "disco"]}, ruta_config=self.config)
        self.assertLess(time.monotonic() - inicio, 5.0)
        self.assertEqual(salida["estado"], "ok")
        for raiz in salida["raices"]["actuales"]:
            self.assertFalse(raiz["existe"])
            self.assertFalse(raiz["escribible"])


class TestConfiguracionAntigua(_HomeAislado):
    def test_raices_json_con_solo_nvme_y_estado_resuelve_las_cinco_claves(self):
        """Un `raices.json` antiguo se completa con la tabla de papeles."""
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "nvme": self._tmp.name,
                    "estado": os.path.join(self._tmp.name, "estado"),
                },
                f,
            )
        valores = rutas.raices_efectivas(self.config)
        self.assertEqual(set(valores), set(rutas.CLAVES_RAICES))
        self.assertEqual(valores["nvme"], self._tmp.name)
        self.assertEqual(valores["hf_hub"], os.path.join(self._tmp.name, "huggingface", "hub"))
        self.assertEqual(valores["runtimes"], os.path.join(self._tmp.name, "runtimes"))
        self.assertEqual(valores["generaciones"], os.path.join(self._tmp.name, "generaciones"))
        self.assertEqual(valores["estado"], os.path.join(self._tmp.name, "estado"))


if __name__ == "__main__":
    unittest.main()
