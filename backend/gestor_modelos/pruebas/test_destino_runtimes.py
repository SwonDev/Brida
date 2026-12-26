"""Destino real de los runtimes y reversión del pin (defecto de restauración).

Dos defectos reales, con su prueba RED→GREEN:

1. `motores.instalar` rechazaba **todo** runtime dedicado con «DatosPrueba no está conectado» aunque su carpeta
   estuviera en el disco del Mac (`~/AI/runtimes`, con troncal de red). La guarda preguntaba por la clase del
   motor; ahora pregunta por el destino real (`destino_runtime_disponible`), igual que
   `instalar_motor._destino_canonico`.
2. Cuando el humo de un pin `github-commit` fallaba, el canal seguía ofreciendo el commit nuevo. Ahora el pin
   vuelve al commit instalado, anotando el malo para no reintentarlo.

Nada sale a la red ni instala de verdad: el instalador y el humo son dobles, y todo vive en el sandbox de pruebas.
"""
from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import almacenamiento_config, motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

DEDICADO = "un-motor-dedicado"
COMMIT_NUEVO = "69442f20726c72d72c43e8ed09328dfe2aec1772"
COMMIT_ANTERIOR = "7fe6b7665f8bf035998f401f8cb779fbe53f2751"


class _Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("estas pruebas solo corren con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="r1-destino-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.mac = os.path.join(self.dir, "mac", "runtimes")
        self.volumen = os.path.join(self.dir, "volumen")
        self.en_volumen = os.path.join(self.volumen, "runtimes")
        os.makedirs(self.mac)
        os.makedirs(self.en_volumen)
        self.entrada = {
            "nombre": "Motor dedicado de prueba", "gestion": "registro", "clase": "runtime_dedicado",
            "binario": ".venv/bin/python", "origen": {"tipo": "pypi", "paquete": "prueba-dedicado"},
        }

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def _entorno(self, dedicados: str, *, montado: bool):
        """Registro con un único dedicado, su raíz dedicada y el volumen de datos; `nvme_montado` doblado."""
        self.base_destino = dedicados
        self.parchear(motores, "registro", lambda: {DEDICADO: self.entrada})
        self.parchear(rutas, "RUNTIMES_DEDICADOS", dedicados)
        self.parchear(rutas, "NVME", os.path.join(self.volumen, "AI"))
        self.parchear(motores, "nvme_montado", lambda: montado)

    def _instalar_con_instalador_falso(self):
        """Llega hasta el instalador si la guarda deja pasar; nunca descarga ni ejecuta nada real."""
        llamadas = []
        self.parchear(motores, "fase_motor", lambda *a, **k: __import__("contextlib").nullcontext())
        self.parchear(motores, "_instalar_en_etapa",
                      lambda ident, m, info, *a: llamadas.append(ident) or {"version": info["version"]})
        info = {"version": "1.0.0", "asset": "x.whl", "sha256": "a" * 64}
        resultado = motores.instalar(DEDICADO, lambda b: ("ok", "doble"), info)
        return resultado, llamadas


class DestinoRuntimeTests(_Base):
    def test_dedicado_en_el_mac_se_instala_aunque_el_volumen_este_caido(self):
        """EL DEFECTO: antes lanzaba «DatosPrueba no está conectado» y no llegaba al instalador."""
        self._entorno(self.mac, montado=False)
        self.assertTrue(motores.destino_runtime_disponible(DEDICADO))
        resultado, llamadas = self._instalar_con_instalador_falso()
        self.assertEqual(llamadas, [DEDICADO])
        self.assertEqual(resultado["version"], "1.0.0")
        self.assertFalse(os.path.exists(os.path.join(self.volumen, "AI")), "no se tocó el volumen")

    def test_dedicado_dentro_del_volumen_sin_montar_falla_cerrado(self):
        """El caso negativo se conserva: si el destino está de verdad en el volumen, sin volumen no se instala."""
        self._entorno(self.en_volumen, montado=False)
        self.assertFalse(motores.destino_runtime_disponible(DEDICADO))
        # El volumen se simula en una carpeta del temporal, que está en el disco del Mac.
        with mock.patch.object(almacenamiento_config, "almacen_en_este_mac", return_value=False), \
                self.assertRaises(motores.SinMotor) as c:
            self._instalar_con_instalador_falso()
        self.assertIn("no está conectado", str(c.exception))

    def test_dedicado_dentro_del_volumen_montado_se_instala(self):
        self._entorno(self.en_volumen, montado=True)
        self.assertTrue(motores.destino_runtime_disponible(DEDICADO))
        _, llamadas = self._instalar_con_instalador_falso()
        self.assertEqual(llamadas, [DEDICADO])

    def test_binario_encuentra_el_runtime_del_mac_sin_volumen(self):
        """Guardas 3 y 4 del mapa: `binario`/`binario_activo` no deben devolver `None` por el volumen ausente."""
        self._entorno(self.mac, montado=False)
        carpeta = os.path.join(self.mac, DEDICADO)
        version = "1.0.0"
        ejecutable = os.path.join(carpeta, version, ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.symlink(version, os.path.join(carpeta, "actual"))
        _guardar_json(motores.INSTALADOS,
                      {DEDICADO: {"version": version, "versiones": [version]}})
        self.assertEqual(motores.binario(DEDICADO), os.path.join(carpeta, "actual", ".venv", "bin", "python"))
        self.assertEqual(motores.binario_activo(DEDICADO), os.path.join(carpeta, "actual", ".venv", "bin", "python"))

    def test_binario_del_runtime_apagado_con_el_volumen_caido_sigue_siendo_none(self):
        """El caso negativo se conserva: si el runtime vive en el volumen y no responde, no hay binario."""
        self._entorno(self.en_volumen, montado=False)
        carpeta = os.path.join(self.en_volumen, DEDICADO)
        ejecutable = os.path.join(carpeta, "1.0.0", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.makedirs(os.path.join(carpeta, "actual"), exist_ok=True)
        self.assertIsNone(motores.binario(DEDICADO))

    def test_sin_poder_resolver_la_carpeta_falla_cerrado(self):
        self._entorno(self.mac, montado=True)
        with parches_motores.parchear(motores, "carpeta", side_effect=motores.SinMotor("carpeta insegura")):
            self.assertFalse(motores.destino_runtime_disponible(DEDICADO))


class PinRevertidoTests(_Base):
    def setUp(self):
        super().setUp()
        # El marcador de vetos va con el archivo; borrar solo el archivo es «vetos perdidos» y falla cerrado.
        estado = (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, motores.REVERSIONES_PIN)
        for ruta in estado:
            with __import__("contextlib").suppress(OSError):
                os.unlink(ruta)
        self.addCleanup(lambda: [os.path.exists(r) and os.unlink(r) for r in estado])
        self.base = os.path.join(self.dir, "haru")
        os.makedirs(self.base)
        self.parchear(motores, "carpeta", lambda ident: self.base)
        self.parchear(motores, "_versiones_en_uso", lambda base: set())
        self.entrada = {
            "nombre": "Haru (prueba)", "gestion": "registro", "clase": "runtime_dedicado",
            "binario": ".venv/bin/python", "principal": "haru/haru_mlx/haru_mlx/session.py",
            "origen": {"tipo": "github-commit", "repo": "higurashi-ai/Haru", "commit": COMMIT_NUEVO},
        }
        self.parchear(motores, "registro", lambda: {"haru-mlx": self.entrada})

    def _sembrar_anterior(self):
        ejecutable = os.path.join(self.base, "c-7fe6b76", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.symlink("c-7fe6b76", os.path.join(self.base, "actual"))
        _guardar_json(motores.INSTALADOS,
                      {"haru-mlx": {"version": "c-7fe6b76", "versiones": ["c-7fe6b76"],
                                    "origen": f"https://github.com/higurashi-ai/Haru/commit/{COMMIT_ANTERIOR}"}})

    def _doblar_entorno(self):
        def entorno(m, info, etapa, al_progreso=None):
            for rel in (m["binario"], m["principal"]):
                destino = os.path.join(etapa, rel)
                os.makedirs(os.path.dirname(destino), exist_ok=True)
                with open(destino, "w", encoding="utf-8") as f:
                    f.write("#!/bin/sh\nexit 0\n")
                os.chmod(destino, 0o755)
            return {}
        self.parchear(motores, "_instalar_entorno", entorno)
        self.parchear(motores, "_ayuda", lambda *a, **k: None)

    def test_humo_fallido_revierte_el_pin_al_commit_instalado(self):
        """RED antes del cambio: el canal seguía ofreciendo el commit nuevo tras un humo fallido."""
        self._sembrar_anterior()
        self._doblar_entorno()
        info = {"version": "c-69442f2", "asset": "Haru-c-69442f2", "tipo": "github-commit",
                "url": f"https://github.com/higurashi-ai/Haru/commit/{COMMIT_NUEVO}", "tam": 0, "sha256": None,
                "commit": COMMIT_NUEVO}
        with parches_motores.parchear(motores, "_get_json", lambda url: {"sha": url.rsplit("/", 1)[-1]}):
            with self.assertRaises(motores.SinMotor):
                motores.instalar("haru-mlx", lambda b: ("fallo", "haru_mlx no importa"), info, marcar_mala=True)
            # El canal ya ofrece el commit anterior; el nuevo queda anotado como malo.
            ofrecida = motores.ultima_version("haru-mlx")
        self.assertEqual(ofrecida["commit"], COMMIT_ANTERIOR)
        self.assertEqual(ofrecida["version"], "c-7fe6b76")
        veto = motores.vetos("haru-mlx")["c-69442f2"]
        self.assertIn("haru_mlx no importa", veto["motivo"])  # la reversión no pisa el motivo del humo
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), "c-7fe6b76")
        self.assertFalse(os.path.lexists(os.path.join(self.base, "c-69442f2")))
        self.assertFalse(os.path.lexists(os.path.join(self.base, "c-69442f2.incoming")))

    def test_un_humo_que_pasa_retira_la_reversion(self):
        self._sembrar_anterior()
        self._doblar_entorno()
        motores.revertir_pin("haru-mlx", COMMIT_NUEVO, COMMIT_ANTERIOR, "prueba: reversión previa")
        self.assertEqual(motores.pin_revertido("haru-mlx"), COMMIT_ANTERIOR)
        info = {"version": "c-69442f2", "asset": "Haru-c-69442f2", "tipo": "github-commit",
                "url": f"https://github.com/higurashi-ai/Haru/commit/{COMMIT_NUEVO}", "tam": 0, "sha256": None,
                "commit": COMMIT_NUEVO}
        motores.instalar("haru-mlx", lambda b: ("ok", "importa"), info)
        self.assertIsNone(motores.pin_revertido("haru-mlx"))

    def test_una_primera_instalacion_fallida_no_inventa_reversion(self):
        self._doblar_entorno()
        info = {"version": "c-69442f2", "asset": "Haru-c-69442f2", "tipo": "github-commit",
                "url": f"https://github.com/higurashi-ai/Haru/commit/{COMMIT_NUEVO}", "tam": 0, "sha256": None,
                "commit": COMMIT_NUEVO}
        with self.assertRaises(motores.SinMotor):
            motores.instalar("haru-mlx", lambda b: ("fallo", "no importa"), info)
        self.assertIsNone(motores.pin_revertido("haru-mlx"))

    def test_restaurar_pin_vuelve_a_mandar_el_registro(self):
        motores.revertir_pin("haru-mlx", COMMIT_NUEVO, COMMIT_ANTERIOR, "prueba")
        self.assertTrue(motores.restaurar_pin("haru-mlx"))
        self.assertIsNone(motores.pin_revertido("haru-mlx"))
        self.assertFalse(motores.restaurar_pin("haru-mlx"))

    def test_una_reversion_no_acepta_un_commit_invalido(self):
        self.assertFalse(motores.revertir_pin("haru-mlx", COMMIT_NUEVO, "no-es-un-commit", "prueba"))
        self.assertIsNone(motores.pin_revertido("haru-mlx"))


def _guardar_json(ruta, datos):
    """Escritura del estado de prueba, con su carpeta creada (el sandbox puede no tenerla aún)."""
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        json.dump(datos, f)


if __name__ == "__main__":
    unittest.main()
