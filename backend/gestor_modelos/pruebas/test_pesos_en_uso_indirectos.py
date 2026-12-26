# portabilidad: fixture sintético — repositorios, carpetas y servicios inventados en una caché temporal
"""Modelos que se usan sin que nada escriba su ruta entera: por el nombre del repositorio y una revisión, desde una carpeta de
partida o a través de otra ficha. Y lo contrario: lo que se parece a un uso y no lo es se sigue pudiendo liberar."""
from __future__ import annotations

import json
import os
import plistlib
import shutil
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento, limpieza, motores, pesos_en_uso, rutas
from gestor_modelos.pruebas import test_pesos_en_uso as comun

NUEVA, VIEJA = comun.NUEVA, comun.VIEJA


class Base(comun.Base):
    def setUp(self):
        super().setUp()
        os.makedirs(f"{self.v}/de-brida")   # junto a los ajustes de Brida todo es suyo: las demás carpetas de la prueba, no
        self.sistema = f"{self.v}/servicios-del-mac"
        os.makedirs(self.sistema)
        for modulo, nombre, valor in ((rutas, "OVERRIDES", f"{self.v}/de-brida/ajustes.json"),
                                      (pesos_en_uso, "SERVICIOS_DEL_MAC", (self.sistema,))):
            parche = mock.patch.object(modulo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _escribir(self, ruta: str, texto) -> str:
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        Path(ruta).write_bytes(texto if isinstance(texto, bytes) else texto.encode())
        return ruta

    def _servicio(self, *orden, carpeta=None, **datos):
        with open(f"{carpeta or self.agentes}/otro.programa.plist", "wb") as f:
            plistlib.dump({"ProgramArguments": list(orden), **datos}, f)


class TestSinSuRutaEntera(Base):
    """Un peso que solo alcanza un enlace que está donde Brida no busca: se ve si se entiende a quien lo nombra."""

    def setUp(self):
        super().setUp()
        self.suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        self.enlace = self._enlace(self.suelto, f"{self.v}/fuera/modelos/m.gguf")
        self.assertEqual(self._toca(self.suelto), [self.suelto], "nadie nombra todavía el enlace")

    def _en_uso(self):
        self.assertEqual(self._toca(self.suelto), [])

    def _sigue_sobrando(self):
        self.assertEqual(self._toca(self.suelto), [self.suelto])

    def test_relativa_a_la_carpeta_de_la_configuracion(self):
        self._escribir(f"{self.conf}/motor.yaml", "modelo: ../fuera/modelos/m.gguf\n")
        self._en_uso()

    def test_relativa_a_una_carpeta_que_nombra_el_mismo_texto(self):
        for texto in (f"cd {self.v}/fuera\nmotor -m modelos/m.gguf\n", f'BASE="{self.v}/fuera"\nmotor -m "$BASE/modelos/m.gguf"\n',
                      f"BASE={self.v}/fuera\nmotor -m ${{BASE}}/modelos/m.gguf\n",
                      f'BASE={self.v}/fuera\nmotor -m "$BASE"/modelos/m.gguf\n',
                      f'BASE={self.v}/fuera\nmotor -m "${{BASE}}"/modelos/m.gguf\n',
                      f'BASE = "{self.v}/fuera"\nmotor(f"{{BASE}}/modelos/m.gguf")\n', f"cd {self.v}/fuera && motor -m ./modelos/m.gguf\n"):
            with self.subTest(texto):
                self._servicio("/bin/sh", self._escribir(f"{self.v}/arrancar.sh", "#!/bin/sh\n" + texto))
                self._en_uso()

    def test_guion_que_parte_de_la_carpeta_de_trabajo_del_servicio(self):
        self._servicio("/bin/sh", self._escribir(f"{self.v}/arrancar.sh", "#!/bin/sh\nmotor -m modelos/m.gguf\n"),
                       WorkingDirectory=f"{self.v}/fuera")
        self._en_uso()

    def test_guion_que_parte_de_su_propia_carpeta(self):
        for texto in ('motor -m "$(dirname "$0")/modelos/m.gguf"\n', 'motor -m "$(dirname "$0")"/modelos/m.gguf\n'):
            with self.subTest(texto):
                self._servicio("/bin/sh", self._escribir(f"{self.v}/fuera/arrancar.sh", "#!/bin/sh\n" + texto))
                self._en_uso()

    def test_ruta_escapada_en_un_guion(self):
        enlace = self._enlace(self.suelto, f"{self.v}/Mis modelos (copia) & más/m.gguf")
        escapada = "".join(f"\\{c}" if c in " ()&" else c for c in enlace)
        self._servicio("/bin/sh", self._escribir(f"{self.v}/arrancar.sh", f"#!/bin/sh\nmotor -m {escapada}\n"))
        self._en_uso()

    def test_carpeta_de_configuracion_enlazada(self):
        self._escribir(f"{self.v}/puntos/motor/motor.toml", f'modelo = "{self.enlace}"\n')
        self._enlace(f"{self.v}/puntos/motor", f"{self.conf}/motor")
        self._en_uso()

    def test_modelo_base_de_un_adaptador(self):
        self._escribir(f"{self.v}/adaptador/adapter_model.safetensors", "pesos")
        self._escribir(f"{self.v}/adaptador/adapter_config.json", json.dumps({"base_model_name_or_path": f"{self.v}/fuera/modelos"}))
        for ruta in ("adaptador", "adaptador/adapter_model.safetensors"):
            with self.subTest(ruta):
                self._catalogo(m={"adaptador": f"{self.v}/{ruta}"})
                self._en_uso()

    def test_receta_guardada_en_la_cache(self):
        """Allí el archivo se llama como su huella: solo el enlace dice que es una configuración."""
        revision = self.cache.repo("org/recetas", {"receta.json": json.dumps({"pesos": self.enlace}).encode()})
        self._catalogo(m={"receta": f"{revision}/receta.json"})
        self._en_uso()

    def test_indice_que_reparte_los_pesos(self):
        self._enlace(self.suelto, f"{self.v}/repartido/pesos-a.safetensors")
        for capas in (1, 20_000):   # el de un modelo grande no cabe en lo que se analiza
            with self.subTest(capas=capas):
                mapa = {f"modelo.capas.{i}.un_nombre_de_tensor_bien_largo": "pesos-a.safetensors" for i in range(capas)}
                indice = self._escribir(f"{self.v}/repartido/model.safetensors.index.json", json.dumps({"weight_map": mapa}))
                self._catalogo(m={"pesos": indice})
                self._en_uso()

    def test_ruta_que_es_una_clave(self):
        self._catalogo(m={"por_archivo": {self.enlace: {"capas": 1}}})
        self._en_uso()

    def test_otras_codificaciones(self):
        for nombre, crudo in (("motor.ini", f"modelo={self.enlace}\n".encode("utf-16")),
                              ("motor.plist", plistlib.dumps({"modelo": self.enlace}, fmt=plistlib.FMT_BINARY))):
            with self.subTest(nombre):
                ruta = self._escribir(f"{self.conf}/{nombre}", crudo)
                self._en_uso()
                os.unlink(ruta)

    def test_servicio_de_todo_el_mac(self):
        self._servicio("motor", "-m", self.enlace, carpeta=self.sistema)
        self._en_uso()

    def test_orden_guardada_en_la_terminal(self):
        with mock.patch.object(almacenamiento, "CONSUMIDORES", [(self._escribir(f"{self.v}/.zshrc", f"alias ia='motor -m {self.enlace}'\n"), 0)]):
            self._en_uso()

    def test_configuracion_enorme_que_lo_nombra(self):
        self._escribir(f"{self.conf}/motor.json", json.dumps({"relleno": "x" * almacenamiento.MAX_ARCHIVO, "modelo": self.enlace}))
        self._en_uso()

    def test_configuracion_que_no_cabe_y_nombra_la_cache(self):
        with mock.patch.object(almacenamiento, "MAX_GRANDE", almacenamiento.MAX_ARCHIVO):
            ruta = self._escribir(f"{self.conf}/motor.json", json.dumps({"relleno": "x" * almacenamiento.MAX_ARCHIVO, "cache": self.cache.hub}))
            self._en_uso()
            self._escribir(ruta, json.dumps({"relleno": "x" * almacenamiento.MAX_ARCHIVO}))
            self._sigue_sobrando()

    def test_lo_que_se_parece_a_un_uso_no_lo_retiene(self):
        lista = json.dumps({"relleno": "x" * almacenamiento.MAX_ARCHIVO, "modelos": ["org/m", "modelos/m.gguf"]})
        for nombre, texto in (("listado.json", lista), ("programa", b"\0" * 9 + b"x" * 3 * almacenamiento.MAX_ARCHIVO + self.cache.hub.encode()),
                              ("otra-carpeta.sh", f"cd {self.v}\nmotor -m modelos/m.gguf\n"),
                              ("ruta-de-otro.sh", f"cd {self.v}/fuera\nmotor -m /no/existe/modelos/m.gguf\n"),
                              ("nombre-mas-largo.sh", f"cd {self.v}/fuera\nmotor -m modelos-viejos/m.gguf\n"),
                              ("LEEME.md", f"En {self.v}/fuera hay ejemplos, como modelos/m.gguf.\n")):
            with self.subTest(nombre), mock.patch.object(almacenamiento, "MAX_GRANDE", almacenamiento.MAX_ARCHIVO * 2):
                ruta = self._escribir(f"{self.conf}/{nombre}", texto)
                self._sigue_sobrando()
                os.unlink(ruta)

    def test_un_documento_que_cita_un_modelo_no_lo_retiene(self):
        self.cache.repo("org/de-nadie", {"m.gguf": b"de nadie" * 90})
        self._escribir(f"{self.raiz}/models/de-nadie/m.gguf", b"suelto" * 90)
        self._enlace(f"{self.v}/puntos", f"{self.conf}/puntos")
        for nombre, usados in (("puntos/SKILL.md", False), ("conf/LEEME.md", False), ("puntos/motor.toml", True)):
            with self.subTest(nombre):
                ruta = self._escribir(f"{self.v}/{nombre}", 'modelo = "org/de-nadie"\n')
                huerfanos = {h["ruta"] for h in almacenamiento.calcular()["huerfanos"]}
                for de_nadie in (self.cache.carpeta("org/de-nadie"), f"{self.raiz}/models/de-nadie"):
                    self.assertEqual(de_nadie in huerfanos, not usados, huerfanos)
                os.unlink(ruta)

    def test_un_enlace_en_bucle_no_impide_limpiar(self):
        self._escribir(f"{self.v}/puntos/motor.toml", "x = 1\n")
        self._enlace(f"{self.v}/puntos", f"{self.conf}/puntos")
        self._enlace(f"{self.v}/puntos", f"{self.v}/puntos/otra-vez")
        self._enlace(self.conf, f"{self.conf}/yo")
        self._sigue_sobrando()

    def test_un_servicio_cerrado_de_otra_cuenta_no_impide_limpiar(self):
        self._servicio("motor", carpeta=self.sistema)
        os.chmod(f"{self.sistema}/otro.programa.plist", 0)
        self._sigue_sobrando()


class TestPorNombreYRevision(Base):
    def setUp(self):
        super().setUp()
        self.vieja = self.cache.repo("org/m", {"m.gguf": b"antes" * 90}, commit=VIEJA)
        self.nueva = self.cache.repo("org/m", {"m.gguf": b"ahora" * 90}, commit=NUEVA)

    def _ofrecida(self, **otro) -> bool:
        self._catalogo(m={"pesos": f"{self.nueva}/m.gguf"}, **({"b": otro} if otro else {}))
        ofrecida = bool(self._toca(self.vieja))
        self.assertEqual(limpieza.motivo_en_uso(self.vieja) is None, ofrecida, "la última mirada dice lo mismo que la lista")
        return ofrecida

    def test_la_revision_que_fija_el_catalogo(self):
        for otro in ({"motores": {"splash": {"modelo_hf": "org/m:Q4_K_S", "revision": VIEJA}}},
                     {"modelo_hf": "org/m", "motores": {"splash": {"revision": VIEJA}}},
                     {"modelo": f"hf:org/m@{VIEJA}"}, {"piezas": [{"repo": "org/m", "revision": VIEJA}]},
                     {"extra_args": ["--model", "org/m", "--revision", VIEJA]}):
            with self.subTest(otro):
                self.assertFalse(self._ofrecida(**otro))

    def test_sin_revision_se_abre_la_principal(self):
        self.assertTrue(self._ofrecida(modelo_hf="org/m"), "la principal es la nueva")
        Path(self.cache.carpeta("org/m"), "refs", "main").write_text(VIEJA)
        self.assertFalse(self._ofrecida(modelo_hf="org/m"))
        shutil.rmtree(f"{self.cache.carpeta('org/m')}/refs")
        self.assertTrue(self._ofrecida(), "nadie lo carga por su nombre")
        self.assertFalse(self._ofrecida(modelo_hf="org/m"), "no consta cuál se abriría")

    def test_de_donde_vino_un_modelo_no_es_usarlo(self):
        procedencia = {"repo": "org/m", "commit": NUEVA, "anterior": VIEJA}
        self.assertTrue(self._ofrecida(origen_descarga=procedencia, origen=procedencia, notas=f"Sustituye a {VIEJA}"))

    def test_lo_que_usa_una_funcion_de_brida_solo_sobra_si_se_desinstala_su_motor(self):
        """Que su motor no esté todavía, o se esté reparando, no lo convierte en sobrante: habría que descargarlo otra vez."""
        registro = motores.registro()
        repo = registro["mlx-vlm-embed"]["modelo"]["pesos"]
        self.cache.repo(repo, {"m.safetensors": b"embeddings" * 90})
        kw = {"sin_uso": lambda d: [], "anteriores": lambda: [], "duplicados": lambda: [], "propios": lambda *a: [], "textos": [],
              "protegidos": set(), "descarga_viva": lambda: False, "propuesta": lambda: list(self._propuestas().values())}
        for instalado, desinstalado in ((True, None), (False, None), (False, {"estado": "desinstalado"})):
            suyo = {**registro, "mlx-vlm-embed": {**registro["mlx-vlm-embed"], "desinstalado": desinstalado}}
            with (self.subTest(instalado=instalado, desinstalado=desinstalado), mock.patch.object(motores, "instalado", lambda ident: instalado),
                  mock.patch.object(motores, "registro", lambda *a: suyo)):
                elementos = limpieza.preparar({"version_contrato": 1, "incluir_huerfanos": True}, **kw)["elementos"]
                ofrecidos = [e["ruta"] for e in elementos if e["ejecutable"]]
                self.assertEqual(self.cache.carpeta(repo) in ofrecidos, desinstalado is not None, elementos)


if __name__ == "__main__":
    unittest.main()
