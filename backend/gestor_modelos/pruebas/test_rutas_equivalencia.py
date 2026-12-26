"""Tabla de equivalencia de las rutas del backend sustituidas por el saneado.

Para cada ruta sustituida se compara el valor antiguo (la expresión anterior, evaluada con un
HOME temporal) con lo que resuelve ahora ``gestor_modelos.rutas`` en ese mismo HOME temporal.
Las pruebas NO tocan el HOME real ni el almacén de la cuenta: cada línea se evalúa en un
subproceso con ``HOME``, ``BRIDA_TMP`` y ``BRIDA_DATA_ROOT`` apuntando a una carpeta temporal
desechable y ``GESTOR_PRUEBA`` sin definir (modo producción, sin sandbox).

Relaciones demostradas:

* ``ruta_propia`` (OVERRIDES, CATALOGO_IMAGEN, LOG_SPLASH, LOG_COMPARATIVA): la ruta pasa del
  sitio heredado ``<HOME>/.minimax/<archivo>`` al almacén neutro ``<HOME>/.gestor-modelos-app/
  <archivo>``. La mudanza conserva el estado: el contenido del archivo heredado se copia al
  neutro y el archivo viejo queda intacto (ningún dato del usuario se pierde).
* ``ruta_compartida`` (CATALOGO): si no existe copia neutra, resuelve exactamente a la ruta
  heredada (valor idéntico al antiguo). Si existe copia neutra, se prefiere la neutra y la
  heredada queda intacta.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

# Raíz de `backend/` (padre de `gestor_modelos/`), deducida de la ubicación de este fichero.
RAIZ_BACKEND = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

# Archivos propios (ruta_propia) y su nombre heredado bajo ~/.minimax.
PROPIOS = {
    "OVERRIDES": "modelos-locales.overrides.json",
    "CATALOGO_IMAGEN": "modelos-imagen.json",
    "LOG_SPLASH": "splash-automatico.log",
    "LOG_COMPARATIVA": "comparativa-motores.log",
}
# Archivo compartido (ruta_compartida) generado por otra herramienta del ecosistema.
COMPARTIDO = "modelos-locales.json"

# Subproceso: importa `rutas` con el HOME temporal ya sembrado y devuelve las rutas resueltas.
# Se ejecuta con GESTOR_PRUEBA sin definir, así PRUEBA == "" (modo producción).
_SCRIPT = (
    "import json, sys\n"
    "sys.path.insert(0, sys.argv[1])\n"
    "from gestor_modelos import rutas\n"
    "print(json.dumps({"
    "  'H': rutas.H,"
    "  'DIR_PROPIO': rutas.DIR_PROPIO,"
    "  'DIR_HEREDADO': rutas.DIR_HEREDADO,"
    "  'OVERRIDES': rutas.OVERRIDES,"
    "  'CATALOGO': rutas.CATALOGO,"
    "  'CATALOGO_IMAGEN': rutas.CATALOGO_IMAGEN,"
    "  'LOG_SPLASH': rutas.LOG_SPLASH,"
    "  'LOG_COMPARATIVA': rutas.LOG_COMPARATIVA,"
    "}))\n"
)


class TestEquivalenciaRutasTemporales(unittest.TestCase):
    """Tabla de equivalencia: valor antiguo vs. resolución actual en un HOME temporal."""

    def _home_temporal(self) -> str:
        home = tempfile.mkdtemp(prefix="saneo-equivalencia-")
        self.addCleanup(shutil.rmtree, home, True)
        return home

    def _sembrar(self, home: str, semilla) -> None:
        """Escribe los archivos heredados (valor antiguo) bajo <home>/.minimax."""
        for nombre, contenido in semilla.items():
            destino = os.path.join(home, ".minimax", nombre)
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            with open(destino, "w", encoding="utf-8") as f:
                f.write(contenido)

    def _resolver(self, home: str) -> dict:
        """Evalúa `rutas` en un subproceso con HOME temporal y devuelve las rutas resueltas."""
        env = dict(os.environ)
        # Sin GESTOR_PRUEBA el subproceso resuelve raíces de producción: un raices.json en un
        # BRIDA_CONFIG_DIR temporal, con su biblioteca dentro del temporal, evita que la detección
        # enumere /Volumes (las rutas propias y compartidas de esta prueba cuelgan igual del HOME).
        config = os.path.join(home, "config-temp")
        biblioteca = os.path.join(home, "volumen", "AI")
        raices = {"nvme": biblioteca, "hf_hub": os.path.join(biblioteca, "huggingface", "hub"),
                  "runtimes": os.path.join(biblioteca, "runtimes"),
                  "generaciones": os.path.join(biblioteca, "generaciones"),
                  "estado": os.path.join(biblioteca, "estado")}
        for ruta in raices.values():
            os.makedirs(ruta, exist_ok=True)
        os.makedirs(config, exist_ok=True)
        with open(os.path.join(config, "raices.json"), "w", encoding="utf-8") as f:
            json.dump(raices, f)
        env.update({
            "HOME": home,
            "BRIDA_TMP": os.path.join(home, "tmp"),
            "BRIDA_DATA_ROOT": home,
            "BRIDA_CONFIG_DIR": config,
        })
        # Sin sandbox: modo producción (PRUEBA == ""), y nada heredado del entorno de la suite.
        env.pop("GESTOR_PRUEBA", None)
        env.pop("GESTOR_PRUEBA_RAIZ", None)
        env.pop("GESTOR_TMP_PRUEBAS", None)
        r = subprocess.run(
            [sys.executable, "-c", _SCRIPT, RAIZ_BACKEND],
            env=env, capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(r.returncode, 0, f"el subproceso falló:\n{r.stderr}")
        ultima = r.stdout.strip().splitlines()[-1]
        return json.loads(ultima)

    def test_propios_mudan_al_neutro_conservando_estado(self):
        """ruta_propia: la ruta pasa al neutro; el contenido se copia y el viejo queda intacto."""
        home = self._home_temporal()
        semilla = {nombre: f"contenido-heredado-de-{nombre}" for nombre in PROPIOS.values()}
        self._sembrar(home, semilla)
        rutas = self._resolver(home)

        for clave, nombre in PROPIOS.items():
            viejo = os.path.join(home, ".minimax", nombre)          # expresión anterior
            neutro = os.path.join(home, ".gestor-modelos-app", nombre)  # resolución actual
            self.assertEqual(rutas[clave], neutro, f"{clave} debe resolver al almacén neutro")
            self.assertNotEqual(rutas[clave], viejo, f"{clave} ya no resuelve al sitio heredado")
            # Estado conservado: la mudanza copió el contenido heredado al neutro.
            with open(neutro, encoding="utf-8") as f:
                self.assertEqual(f.read(), semilla[nombre], f"{clave}: contenido heredado copiado")
            # El archivo viejo queda intacto (sin pérdida de datos en la mudanza).
            with open(viejo, encoding="utf-8") as f:
                self.assertEqual(f.read(), semilla[nombre], f"{clave}: archivo heredado intacto")

    def test_compartido_prefiere_copia_neutra_si_existe(self):
        """ruta_compartida: sin copia neutra resuelve exactamente a la heredada (valor antiguo)."""
        home = self._home_temporal()
        semilla = {COMPARTIDO: "catalogo-heredado"}
        self._sembrar(home, semilla)
        rutas = self._resolver(home)

        viejo = os.path.join(home, ".minimax", COMPARTIDO)
        self.assertEqual(rutas["CATALOGO"], viejo,
                         "sin copia neutra, CATALOGO resuelve exactamente a la ruta heredada")

    def test_compartido_usa_copia_neutra_cuando_existe(self):
        """ruta_compartida: con copia neutra existe, se prefiere la neutra; la heredada intacta."""
        home = self._home_temporal()
        semilla = {COMPARTIDO: "catalogo-heredado"}
        self._sembrar(home, semilla)
        neutro = os.path.join(home, ".gestor-modelos-app", COMPARTIDO)
        os.makedirs(os.path.dirname(neutro), exist_ok=True)
        with open(neutro, "w", encoding="utf-8") as f:
            f.write("catalogo-neutro")

        rutas = self._resolver(home)

        viejo = os.path.join(home, ".minimax", COMPARTIDO)
        self.assertEqual(rutas["CATALOGO"], neutro,
                         "con copia neutra, CATALOGO prefiere la ruta neutra")
        with open(viejo, encoding="utf-8") as f:
            self.assertEqual(f.read(), "catalogo-heredado",
                             "la ruta heredada queda intacto al preferir la neutra")
        with open(neutro, encoding="utf-8") as f:
            self.assertEqual(f.read(), "catalogo-neutro", "la copia neutra se usa tal cual")


if __name__ == "__main__":
    unittest.main()