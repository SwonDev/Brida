"""La regla única de la biblioteca `AI`: tabla común con `BibliotecaNvmeTests.swift`.
Mismo caso, misma salida que la app Swift."""

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import rutas


class BibliotecaNvmeTests(unittest.TestCase):
    """Casos de la tabla común; cada uno tiene su gemelo en Swift."""

    def _config(self, **troncal_o_adicional):
        return json.dumps({**troncal_o_adicional}).encode()

    def _escenario(self):
        raiz = tempfile.mkdtemp(prefix="biblioteca-")
        self.addCleanup(lambda: _borrar(raiz))
        volumen = os.path.join(raiz, "Datos")
        os.makedirs(os.path.join(volumen, "AI"))
        os.makedirs(os.path.join(volumen, "DATOS_ANTIGUOS/Brida"))
        return raiz, volumen

    def test_troncal_declarado_y_conectado_su_biblioteca(self):
        raiz, volumen = self._escenario()
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, declaradas=[os.path.join(volumen, "AI")])
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_troncal_desconectado_falla_cerrada_sin_sustituto(self):
        raiz, volumen = self._escenario()
        config = os.path.join(raiz, "almacenamiento.json")
        with open(config, "wb") as f:
            f.write(self._config(troncal={"ruta": volumen, "uuid": "uuid", "nombre": "Datos"}))
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, config_almacenamiento=_leer(config),
            verificar_montaje=lambda ruta: False)
        self.assertEqual(resultado, os.path.join(raiz, rutas.NVME_NO_MONTADO, "AI"))

    def test_volumen_adicional_declarado_su_biblioteca(self):
        raiz, volumen = self._escenario()
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz,
            declaradas=[os.path.join(volumen, "AI")])
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_sin_configurar_el_unico_montaje_con_ai(self):
        raiz, volumen = self._escenario()
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_dos_candidatos_falla_cerrada(self):
        raiz, _ = self._escenario()
        otro = os.path.join(raiz, "Otro")
        os.makedirs(os.path.join(otro, "AI"))
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(raiz, rutas.NVME_NO_MONTADO, "AI"))

    def test_volumen_de_red_no_se_elige_sin_declararlo(self):
        raiz, volumen = self._escenario()
        red = os.path.join(raiz, "red")
        os.makedirs(os.path.join(red, "AI"))
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz,
            declaradas=[os.path.join(volumen, "AI")])
        # El montaje de red no se toca sin declaración: solo el local cuenta.
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_volumen_sin_ai_ni_marcador_no_se_elige(self):
        raiz, volumen = self._escenario()
        os.rmdir(os.path.join(volumen, "AI"))
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, verificar_montaje=lambda ruta: True)
        # Sin AI/ ni .brida-volumen no se elige: los datos antiguos no se crean.
        self.assertEqual(resultado, os.path.join(raiz, rutas.NVME_NO_MONTADO, "AI"))

    def test_volumen_sin_datos_antiguos_la_regla_unica_no_lo_encuentra(self):
        raiz, volumen = self._escenario()
        shutil.rmtree(os.path.join(volumen, "DATOS_ANTIGUOS"))
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_troncal_de_red_declarado_si_se_elige(self):
        raiz, volumen = self._escenario()
        config = os.path.join(raiz, "almacenamiento.json")
        with open(config, "wb") as f:
            f.write(self._config(
                troncal={"ruta": volumen, "uuid": "red:smbfs://10.0.0.2/Datos",
                         "nombre": "Datos"}))
        # verificar_volumen real exigiría el montaje SMB vivo; se simula la verificación
        # CONECTADA (la identidad ya la declaró la persona). verificar_montaje falso aísla la
        # rama del troncal declarado: sin ella, ningún candidato daría esta biblioteca.
        estado = {"estado": rutas.CONECTADO, "raiz": volumen, "punto": volumen, "motivo": None}
        with mock.patch.object(rutas, "verificar_volumen",
                               lambda asignacion, config=None: estado):
            resultado = rutas._detectar_nvme(
                raiz_volumenes=raiz, config_almacenamiento=_leer(config),
                verificar_montaje=lambda ruta: False)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_adicional_de_red_declarado_si_se_elige(self):
        raiz, volumen = self._escenario()
        config = os.path.join(raiz, "almacenamiento.json")
        with open(config, "wb") as f:
            f.write(json.dumps({"adicionales": [{
                "volumen": {"ruta": volumen, "uuid": "red:smbfs://10.0.0.2/Datos",
                            "nombre": "Datos"}, "tipos": ["modelos"]}]}).encode())
        # La tabla de montajes muestra el montaje de red en su ruta (montaje_de simulado);
        # verificar_montaje falso aísla la rama de las declaradas: sin la declaración
        # adicional, ningún candidato daría esta biblioteca.
        montaje = {"punto": volumen, "tipo": "smbfs", "origen": "//10.0.0.2/Datos"}
        with mock.patch.object(rutas, "montaje_de", lambda ruta: montaje), \
                mock.patch.object(rutas, "protege_disco_interno", lambda: False):
            resultado = rutas._detectar_nvme(
                raiz_volumenes=raiz, config_almacenamiento=_leer(config),
                verificar_montaje=lambda ruta: False)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))

    def test_troncal_de_formato_invalido_falla_cerrada(self):
        raiz, volumen = self._escenario()
        config = os.path.join(raiz, "almacenamiento.json")
        # Una cadena en vez de objeto: error de formato → falla cerrada, sin candidatos.
        with open(config, "wb") as f:
            f.write(json.dumps({"troncal": "Datos"}).encode())
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, config_almacenamiento=_leer(config),
            verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(raiz, rutas.NVME_NO_MONTADO, "AI"))
        # Un objeto sin los campos requeridos: verificar_volumen lo rechaza, falla cerrada.
        with open(config, "wb") as f:
            f.write(json.dumps({"troncal": {"nombre": "Datos"}}).encode())
        resultado = rutas._detectar_nvme(
            raiz_volumenes=raiz, config_almacenamiento=_leer(config),
            verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(raiz, rutas.NVME_NO_MONTADO, "AI"))

    def test_config_ilegible_o_no_json_se_trata_como_vacia(self):
        """Mismo caso que configIlegibleONoJSONSeTrataComoVacia en Swift."""
        from gestor_modelos import almacenamiento_config

        raiz, volumen = self._escenario()
        config = os.path.join(raiz, "almacenamiento.json")
        # No es JSON.
        with open(config, "wb") as f:
            f.write(b"esto no es json")
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": config}):
            datos = almacenamiento_config.cargar()
            self.assertEqual(datos, {})
            resultado = rutas._detectar_nvme(
                raiz_volumenes=raiz, config_almacenamiento=datos,
                verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))
        # Existe pero no se puede leer (sin permisos de lectura).
        with open(config, "wb") as f:
            f.write(json.dumps({"version": 1, "troncal": {
                "ruta": volumen, "uuid": "uuid-otro", "nombre": "Otro"}}).encode())
        os.chmod(config, 0)
        self.addCleanup(os.chmod, config, 0o600)
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": config}):
            datos = almacenamiento_config.cargar()
            self.assertEqual(datos, {})
            resultado = rutas._detectar_nvme(
                raiz_volumenes=raiz, config_almacenamiento=datos,
                verificar_montaje=lambda ruta: True)
        self.assertEqual(resultado, os.path.join(volumen, "AI"))


def _leer(config):
    with open(config, "rb") as f:
        return json.load(f)


def _borrar(ruta):
    shutil.rmtree(ruta, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()