"""Etiquetas propias neutras, migración de los LaunchAgent heredados y almacén neutro.

No lanza `launchctl` de verdad: la migración se prueba con `subprocess.run` sustituido y rutas
temporales. El almacén neutro hereda de `~/.minimax` sin borrar el archivo heredado.
"""
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from gestor_modelos import rutas


class TestEtiquetas(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="etiquetas-")
        self.addCleanup(shutil.rmtree, self.base, True)

    def test_la_etiqueta_propia_no_lleva_el_nombre_de_la_persona(self):
        self.assertEqual(rutas.ETIQUETA, "ai.gestor-modelos-app")
        self.assertFalse(rutas.ETIQUETA.startswith(rutas.ETIQUETA_HEREDADA + "."))

    def test_migrar_agente_descarga_la_heredada_y_retira_su_plist(self):
        agentes = os.path.join(self.base, "LaunchAgents")
        os.makedirs(agentes)
        viejo = os.path.join(agentes, "org.ejemplo.imagen.flujo.plist")
        open(viejo, "w").close()
        with mock.patch.object(rutas, "PRUEBA", None), \
                mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.object(rutas, "AGENTES", agentes), \
                mock.patch("subprocess.run") as correr:
            rutas.migrar_agente("ai.gestor-modelos-app.imagen.flujo")
        correr.assert_called_once()
        self.assertEqual(correr.call_args[0][0],
                         ["launchctl", "bootout", f"gui/{os.getuid()}/org.ejemplo.imagen.flujo"])
        self.assertFalse(os.path.exists(viejo), "el plist heredado se retira al migrar")

    def test_migrar_agente_no_toca_etiquetas_ajenas(self):
        with mock.patch("subprocess.run") as correr:
            rutas.migrar_agente("org.ejemplo.mcode-servidor")
            rutas.migrar_agente("com.otra.etiqueta")
        correr.assert_not_called()

    def test_el_almacen_neutro_hereda_sin_borrar_el_heredado(self):
        propio = os.path.join(self.base, "propio")
        heredado = os.path.join(self.base, "heredado")
        os.makedirs(heredado)
        with open(os.path.join(heredado, "modelos-imagen.json"), "w", encoding="utf-8") as f:
            f.write('{"modelos": {"m": {}}}')
        with mock.patch.object(rutas, "PRUEBA", None), \
                mock.patch.object(rutas, "DIR_PROPIO", propio), \
                mock.patch.object(rutas, "DIR_HEREDADO", heredado):
            destino = rutas.ruta_propia("modelos-imagen.json")
        self.assertEqual(destino, os.path.join(propio, "modelos-imagen.json"))
        self.assertTrue(os.path.isfile(destino))
        self.assertTrue(os.path.isfile(os.path.join(heredado, "modelos-imagen.json")),
                        "el heredado no se borra: la mudanza no pierde estado")

    def test_el_archivo_compartido_prefiere_la_copia_neutra(self):
        propio = os.path.join(self.base, "propio")
        heredado = os.path.join(self.base, "heredado")
        os.makedirs(propio)
        os.makedirs(heredado)
        with mock.patch.object(rutas, "DIR_PROPIO", propio), mock.patch.object(rutas, "DIR_HEREDADO", heredado):
            self.assertEqual(rutas.ruta_compartida("modelos-locales.json"),
                             os.path.join(heredado, "modelos-locales.json"))
            open(os.path.join(propio, "modelos-locales.json"), "w").close()
            self.assertEqual(rutas.ruta_compartida("modelos-locales.json"),
                             os.path.join(propio, "modelos-locales.json"))

    def test_modelos_servicios_migra_aunque_el_plist_nuevo_coincida(self):
        """El reconciliador de servicios migra la etiqueta vieja y garantiza la
        carga de la nueva aunque el plist nuevo ya coincida (plist idéntico preexistente)."""
        import importlib.machinery
        import importlib.util
        raiz_backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        # El reconciliador no tiene extensión .py: hace falta un loader de fuente explícito.
        ruta_script = os.path.join(raiz_backend, "bin", "modelos-servicios")
        loader = importlib.machinery.SourceFileLoader("modelos_servicios", ruta_script)
        mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("modelos_servicios", loader))
        loader.exec_module(mod)

        agentes = os.path.join(self.base, "LaunchAgents-servicios")
        logs = os.path.join(self.base, "logs-servicios")
        os.makedirs(agentes)
        os.makedirs(logs)
        catalogo = os.path.join(self.base, "catalogo.json")
        with open(catalogo, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"flujo": {"motor": "mlx"}}}, f)
        mod.CATALOGO = catalogo
        mod.SERVICIOS = os.path.join(self.base, "servicios.json")
        mod.AGENTES = agentes
        mod.LOGS = logs
        mod.LANZADOR = "/bin/false"

        cargados = set()

        def ejecutar_lanzador(orden, **opciones):
            if orden[0] != "launchctl":
                return mock.Mock(returncode=0, stderr=b"")  # refresco de catálogo simulado sin proceso real
            if orden[1] == "bootout":
                cargados.discard(orden[2].rsplit("/", 1)[-1])
                return mock.Mock(returncode=0, stderr=b"")
            if orden[1] == "bootstrap":
                etiqueta = os.path.basename(orden[3]).removesuffix(".plist")
                cargados.add(etiqueta)
                return mock.Mock(returncode=0, stderr=b"")
            if orden[1] == "print":
                etiqueta = orden[2].rsplit("/", 1)[-1]
                return mock.Mock(returncode=0 if etiqueta in cargados else 1, stderr=b"")
            self.fail(f"subcomando launchctl no simulado: {orden[1]}")

        with mock.patch.object(rutas, "PRUEBA", None), \
                mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.object(rutas, "AGENTES", agentes), \
                mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                mock.patch("subprocess.run", side_effect=ejecutar_lanzador) as correr:
            # Primera reconciliación: el plist no existe; se escribe, se migra y se carga.
            self.assertEqual(mod.main(), 0)
            ruta = os.path.join(agentes, f"{mod.PREFIJO}flujo.plist")
            self.assertTrue(os.path.isfile(ruta))
            # La etiqueta vieja vuelve a tener plist (como si estuviera cargada) y el nuevo ya coincide.
            viejo = os.path.join(agentes, "org.ejemplo.modelo.flujo.plist")
            open(viejo, "w").close()
            correr.reset_mock()
            cargados.discard(f"{mod.PREFIJO}flujo")  # simulación explícita: la nueva NO está cargada
            cargados.add("org.ejemplo.modelo.flujo")
            # Segunda reconciliación: el plist nuevo ya coincide.
            self.assertEqual(mod.main(), 0)
        llamadas = [c[0][0] for c in correr.call_args_list]
        self.assertIn(["launchctl", "bootout", f"gui/{mod.UID}/org.ejemplo.modelo.flujo"], llamadas)
        self.assertFalse(os.path.exists(viejo), "el plist heredado se retira al migrar")
        self.assertIn(["launchctl", "bootstrap", f"gui/{mod.UID}", ruta], llamadas)
        self.assertNotIn(["launchctl", "bootout", f"gui/{mod.UID}/{mod.PREFIJO}flujo"], llamadas,
                         "el plist coincide: no se reescribe ni se reinicia el servicio")


if __name__ == "__main__":
    unittest.main()
