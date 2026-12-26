"""Reparación: los seis repos de HF que ComfyUI sí usaba nunca son «huérfanos».

Seis repos borrados por una limpieza estaban referenciados por enlaces en `<biblioteca>/imagen/**/huggingface`, por
el historial de descargas de `plan ejecutar` y por el catálogo de generación `motores`, `generaciones` y
`componentes`. La prueba recrea los seis en una raíz aislada (sin tocar datos reales) y comprueba que `limpieza`
los protege incluso con `incluir_huerfanos=True` y en la revalidación de `ejecutar`.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_REPARACION") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import cache_hf, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS

# Los seis casos reales, con los 13 archivos que `plan ejecutar` descargó y los enlaces que ComfyUI
# seguía usando.
CASOS = {
    "models--Comfy-Org--Z-Image-Turbo": {
        "repo": "Comfy-Org/Z-Image-Turbo",
        "revision": "6fc90a3b1b653e935a0d175e260736de25b84df5",
        "archivos": [
            (
                "split_files/diffusion_models/z_image_turbo_bf16.safetensors",
                "diffusion_models",
            ),
            ("split_files/text_encoders/qwen_3_4b.safetensors", "text_encoders"),
            ("split_files/vae/ae.safetensors", "vae"),
        ],
    },
    "models--Comfy-Org--Flux-1-Krea-Dev": {
        "repo": "Comfy-Org/Flux-1-Krea-Dev",
        "revision": "d9d7c421e64d3a80b16a79c0fdc9989bfdaa6f01",
        "archivos": [
            (
                "split_files/diffusion_models/flux1-krea-dev_fp8_scaled.safetensors",
                "diffusion_models",
            )
        ],
    },
    "models--black-forest-labs--flux-3-image-klein-comfy": {
        "repo": "black-forest-labs/flux-3-image-klein-comfy",
        "revision": "09192d1abae1e57e1a2fcbc5b701cd1d9e2abd51",
        "archivos": [
            (
                "diffusion_models/flux3-image-klein-base-int8-convrot.safetensors",
                "diffusion_models",
            ),
            ("text_encoders/qwen3vl_4b_int8_convrot.safetensors", "text_encoders"),
        ],
    },
    "models--Comfy-Org--Wan-2.2": {
        "repo": "Comfy-Org/Wan-2.2",
        "revision": "5df3a4a3ed0628002308022198249dbbbd045d09",
        "archivos": [
            (
                "split_files/diffusion_models/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors",
                "diffusion_models",
            ),
            (
                "split_files/diffusion_models/wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors",
                "diffusion_models",
            ),
            (
                "split_files/diffusion_models/wan2.2_ti2v_5B_fp16.safetensors",
                "diffusion_models",
            ),
            ("split_files/vae/wan2.2_vae.safetensors", "vae"),
        ],
    },
    "models--Comfy-Org--Wan-2.1": {
        "repo": "Comfy-Org/Wan-2.1",
        "revision": "d6258323e18f14c60d37899da97ca555f3118259",
        "archivos": [
            (
                "split_files/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors",
                "text_encoders",
            ),
            ("split_files/vae/wan_2.1_vae.safetensors", "vae"),
        ],
    },
    "models--Comfy-Org--Flux-2-Dev": {
        "repo": "Comfy-Org/Flux-2-Dev",
        "revision": "9630c1b4b6e690497ae0c19bb6b1b35d4ebedcb7",
        "archivos": [("split_files/vae/flux2-vae.safetensors", "vae")],
    },
}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="reparacion-comfy-", dir=NVME_PRUEBAS)
        # Volumen sintético por la vía oficial: `rutas` valida que cuelgue del sandbox antes de usarlo.
        volumen = os.path.join(raiz, "volumen")
        os.makedirs(volumen, exist_ok=True)
        try:
            r = subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "unittest",
                    "gestor_modelos.pruebas.test_reparacion_comfy",
                    "-v",
                ],
                cwd=LIB,
                capture_output=True,
                text=True,
                env={
                    **os.environ,
                    "GESTOR_PRUEBA": raiz,
                    "GESTOR_PRUEBA_RAIZ": volumen,
                    "GESTOR_TEST_REPARACION": "1",
                    "PYTHONDONTWRITEBYTECODE": "1",
                },
            )
        finally:
            shutil.rmtree(raiz, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(
    INTERNO and rutas.aislado(), "en el subproceso aislado"
)
class TestReparacionComfy(unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        _firma_clave.sin_firma(self)
        from gestor_modelos import limpieza, rutas, util

        self.l, self.r, self.util = limpieza, rutas, util
        self.raiz = tempfile.mkdtemp(
            prefix="reparacion-", dir=os.environ["GESTOR_PRUEBA"]
        )
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("raiz", lambda: self.raiz),):
            p = mock.patch.object(self.l, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        for nombre, valor in (
            ("HF_HUB", os.path.join(self.raiz, "huggingface", "hub")),
            ("IMAGEN", os.path.join(self.raiz, "imagen")),
            ("ESTADO", os.path.join(self.raiz, "estado")),
        ):
            p = mock.patch.object(self.r, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        os.makedirs(self.r.estado("planes"), exist_ok=True)
        self.descargas, self.catalogo = (
            [],
            {"version_contrato": 1, "comfyui": "0.46.0", "flujos": []},
        )
        for nombre, caso in CASOS.items():
            repo, sha = caso["repo"], caso["revision"]
            for archivo, carpeta in caso["archivos"]:
                pesos = os.path.join(
                    self.r.HF_HUB, nombre, "snapshots", sha, *archivo.split("/")
                )
                os.makedirs(os.path.dirname(pesos), exist_ok=True)
                with open(pesos, "wb") as f:
                    f.write(b"pesos de prueba " + nombre.encode())
                enlace = os.path.join(
                    self.r.IMAGEN, carpeta, "huggingface", os.path.basename(archivo)
                )
                os.makedirs(os.path.dirname(enlace), exist_ok=True)
                os.symlink(pesos, enlace)
                self.util.guardar_json(
                    enlace + ".hf.json",
                    {
                        "origen": "huggingface",
                        "repo": repo,
                        "revision": sha,
                        "archivo": archivo,
                        "fecha": "2026-11-26 07:00:00",
                    },
                )
                # El historial de descargas recuerda el repo aunque la descarga se cancelara.
                self.descargas.append(
                    {
                        "id": archivo[-8:],
                        "entrada": {
                            "origen": "hf",
                            "repo": repo,
                            "revision": sha,
                            "archivo": archivo,
                            "componente_comfyui": carpeta,
                        },
                        "resumen": {"que": repo, "bytes": 1},
                        "estado": "hecho",
                        "bytes_total": 1,
                        "bytes_hechos": 1,
                    }
                )
                self.catalogo["flujos"].append(
                    {
                        "flujo": "flujo de prueba",
                        "fuente": "blueprint",
                        "principales": [
                            {
                                "nombre": os.path.basename(archivo),
                                "repo": repo,
                                "ruta": archivo,
                            }
                        ],
                        "componentes": [
                            {
                                "nombre": os.path.basename(archivo),
                                "repo": repo,
                                "ruta": archivo,
                                "carpeta": carpeta,
                            }
                        ],
                    }
                )
        self.util.guardar_json(self.r.estado("descargas.json"), self.descargas)
        self.util.guardar_json(self.r.estado("componentes-comfyui.json"), self.catalogo)
        self.propuesta = [
            {
                "tipo": "huerfano_repo_hf",
                "ruta": os.path.join(self.r.HF_HUB, nombre),
                "bytes": 1,
                "riesgo": "medio",
                "motivo": "no lo nombra el catálogo ni ninguna configuración conocida",
            }
            for nombre in CASOS
        ]
        self.kw = {
            "propuesta": lambda: list(self.propuesta),
            "textos": [],
            "descarga_viva": lambda: False,
            "sin_uso": lambda dias: [],
            "anteriores": lambda: [],
            "duplicados": lambda: [],
        }

    def test_referencias_hf_detecta_los_seis_casos(self):
        protegidos = self.l._referencias_hf()
        for nombre in CASOS:
            self.assertIn(os.path.join(self.r.HF_HUB, nombre), protegidos, nombre)
        # Un archivo cualquiera del repo resuelve a su carpeta, incluso siguiendo el enlace de ComfyUI.
        self.assertEqual(
            cache_hf.repos_de(os.path.join(self.r.IMAGEN, "vae", "huggingface", "ae.safetensors")),
            {os.path.join(self.r.HF_HUB, "models--Comfy-Org--Z-Image-Turbo")},
        )

    def test_los_seis_no_son_huerfanos_aun_con_incluir_huerfanos(self):
        sal = self.l.preparar(
            {
                "version_contrato": 1,
                "tipos": ["huerfano_carpeta"],
                "incluir_huerfanos": True,
            },
            **self.kw,
        )
        self.assertEqual(sal["estado"], "ok", sal)
        por_ruta = {e["ruta"]: e for e in sal["elementos"]}
        self.assertEqual(len(por_ruta), 6)
        for nombre in CASOS:
            e = por_ruta[os.path.join(self.r.HF_HUB, nombre)]
            self.assertFalse(e["ejecutable"], nombre)
            self.assertIn("ComfyUI", e["motivo_no_ejecutable"], nombre)
        self.assertEqual(sal["bytes_recuperables"], 0)

    def test_ejecutar_omite_los_seis_y_no_borra_nada(self):
        from gestor_modelos import firmas

        elementos = self.l.preparar(
            {"version_contrato": 1, "tipos": ["huerfano_carpeta"]}, **self.kw
        )["elementos"]
        ids = [e["id"] for e in elementos]
        datos = {
            "version_contrato": 1,
            "tipos": ["huerfano_carpeta"],
            "incluir_huerfanos": True,
            "seleccion": ids,
            "confirmacion": {"confirmado": True, "huella": "0" * 64},
        }
        # El contrato ni siquiera permite seleccionarlos para borrar.
        self.assertEqual(
            self.l.preparar(datos, **self.kw)["error"]["codigo"], "seleccion"
        )
        # Defensa en profundidad: aunque una preparación anterior los marcara ejecutables, la revalidación de
        # `ejecutar` los omite porque siguen referenciados por ComfyUI, el catálogo y el historial de `plan
        # ejecutar`.
        forzados = [
            {**e, "ejecutable": True, "motivo_no_ejecutable": None} for e in elementos
        ]
        with (
            mock.patch.object(
                self.l, "escanear", lambda *a, **k: [dict(e) for e in forzados]
            ),
            mock.patch.object(firmas, "verificar", lambda *a, **k: None),
            mock.patch.object(self.l, "_papelera", lambda carpeta: None),
        ):
            prep = self.l.preparar(
                {k: v for k, v in datos.items() if k != "confirmacion"}, **self.kw
            )
            datos["confirmacion"]["huella"] = prep["confirmacion"]["huella"]
            r = self.l.ejecutar(datos, **self.kw)
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(len(r["omitidos"]), 6)
        self.assertEqual(r["borrados"], [])
        for nombre in CASOS:
            self.assertTrue(os.path.isdir(os.path.join(self.r.HF_HUB, nombre)), nombre)

    def test_un_repo_sin_referencia_si_puede_ser_huerfano(self):
        otro = os.path.join(self.r.HF_HUB, "models--org--sin-uso")
        os.makedirs(otro)
        sal = self.l.preparar(
            {
                "version_contrato": 1,
                "tipos": ["huerfano_carpeta"],
                "incluir_huerfanos": True,
            },
            propuesta=lambda: [
                *self.propuesta,
                {
                    "tipo": "huerfano_repo_hf",
                    "ruta": otro,
                    "bytes": 1,
                    "riesgo": "medio",
                },
            ],
            **{k: v for k, v in self.kw.items() if k != "propuesta"},
        )
        por_ruta = {e["ruta"]: e for e in sal["elementos"]}
        self.assertTrue(por_ruta[otro]["ejecutable"])
        self.assertFalse(
            por_ruta[os.path.join(self.r.HF_HUB, "models--Comfy-Org--Wan-2.2")][
                "ejecutable"
            ]
        )


if __name__ == "__main__":
    unittest.main()
