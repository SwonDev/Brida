"""Limpieza con huella. NUNCA toca datos reales: todo ocurre en una carpeta temporal dentro de el aislamiento de
pruebas (y su papelera simulada), con el escaneo de almacenamiento sustituido por dobles."""

from __future__ import annotations

import io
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
from gestor_modelos import idioma, rutas  # noqa: E402
from gestor_modelos.pruebas._cache_de_mentira import COMMIT, CacheDeMentira, sha256  # noqa: E402
from gestor_modelos.pruebas import _firma_clave, _sin_procesos  # noqa: E402
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # GESTOR_PRUEBA solo puede estar dentro del espacio reservado de pruebas (rutas._prueba_aislada).
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="gestor-b19-", dir=NVME_PRUEBAS)
        # La limpieza necesita una biblioteca temporal bajo el sandbox de la prueba, como el resto de
        # envoltorios: sin ella `preparar` no devuelve todos los elementos y la selección falla.
        nvme_prueba = os.path.join(raiz, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        try:
            r = subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "unittest",
                    "gestor_modelos.pruebas.test_limpieza",
                    "-v",
                ],
                cwd=LIB,
                capture_output=True,
                text=True,
                env={
                    **os.environ,
                    "GESTOR_PRUEBA": raiz,
                    "GESTOR_TEST_INTERNO": "1",
                    "GESTOR_PRUEBA_RAIZ": nvme_prueba,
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


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLimpieza(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import limpieza, rutas, util

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        _sin_procesos.poner(self)
        self.l, self.rutas, self.util = limpieza, rutas, util
        base = NVME_PRUEBAS
        creada = not os.path.isdir(base)
        os.makedirs(base, exist_ok=True)
        # Las limpiezas van en orden inverso: primero la carpeta de la prueba y luego la base, si la creó y quedó vacía.
        if creada:
            self.addCleanup(
                lambda: (
                    os.rmdir(base)
                    if os.path.isdir(base) and not os.listdir(base)
                    else None
                )
            )
        # La «AI» de la prueba. Con `.noindex` Spotlight no abre lo recién creado y no parece en uso.
        self.raiz = tempfile.mkdtemp(prefix="limpieza-", suffix=".noindex", dir=base)
        self.papelera = os.path.join(self.raiz, ".papelera-prueba")
        os.makedirs(self.papelera)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.papelera_del_disco = limpieza._papelera
        self.destino = self.papelera   # `None`: un disco sin papelera
        for modulo, nombre, parche in ((limpieza, "raiz", lambda: self.raiz), (rutas, "NVME", self.raiz),
                                       (limpieza, "_papelera", lambda carpeta: self.destino)):
            p = mock.patch.object(modulo, nombre, parche)
            p.start()
            self.addCleanup(p.stop)
        self.archivo = self._escribir("huggingface/hub/blobs/0f/" + "0f" * 32, 1000)
        self.parcial = self._escribir(
            "huggingface/hub/models--o--m/blobs/x.incomplete", 300
        )
        self.oculto = self._escribir(
            "huggingface/hub/blobs/.huggingface-shared-blobs", 0
        )
        self.usado = self._escribir("models/usado.gguf", 500)
        self.huerfano = self._escribir("models/suelto.gguf", 200)
        os.makedirs(os.path.join(self.raiz, "vacia"))
        self.propuesta = [
            {
                "tipo": "blob_sin_repo",
                "ruta": self.archivo,
                "bytes": 1000,
                "riesgo": "bajo",
                "motivo": "sin repo",
            },
            {
                "tipo": "descarga_a_medias",
                "ruta": self.parcial,
                "bytes": 300,
                "riesgo": "bajo",
                "motivo": "a medias",
            },
            {
                "tipo": "blob_sin_repo",
                "ruta": self.oculto,
                "bytes": 0,
                "riesgo": "bajo",
                "motivo": "marcador",
            },
            {
                "tipo": "blob_sin_repo",
                "ruta": self.usado,
                "bytes": 500,
                "riesgo": "bajo",
                "motivo": "x",
            },
            {
                "tipo": "huerfano_carpeta",
                "ruta": self.huerfano,
                "bytes": 200,
                "riesgo": "medio",
                "motivo": "suelto",
            },
            {
                "tipo": "carpeta_vacia",
                "ruta": os.path.join(self.raiz, "vacia"),
                "bytes": 0,
                "riesgo": "bajo",
            },
            {
                "tipo": "blob_sin_repo",
                "ruta": "/home/x/fuera.bin",
                "bytes": 1,
                "riesgo": "bajo",
            },
        ]
        self.kw = {
            "propuesta": lambda: list(self.propuesta),
            "sin_uso": lambda dias: [],
            "anteriores": lambda: [],
            "duplicados": lambda: [],
            "textos": [json.dumps({"m": {"pesos": self.usado}})],
            "descarga_viva": lambda: False,
        }

    def _escribir(self, rel, tam):
        ruta = os.path.join(self.raiz, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(b"\0" * tam)
        return ruta

    def _preparar(self, **datos):
        return self.l.preparar({"version_contrato": 1, **datos}, **self.kw)

    def test_dentro_nunca_la_raiz_ni_el_primer_nivel_ni_fuera(self):
        self.assertTrue(self.l.dentro(self.archivo))
        self.assertFalse(self.l.dentro(self.raiz))
        self.assertFalse(
            self.l.dentro(os.path.join(self.raiz, "models"))
        )  # primer nivel
        self.assertFalse(self.l.dentro("/home/x/fuera.bin"))
        enlace = os.path.join(self.raiz, "models", "enlace")
        os.symlink("/private/tmp", enlace)
        self.assertFalse(self.l.dentro(enlace))  # un enlace que sale del volumen

    def test_preparar_marca_lo_que_no_se_puede_tocar(self):
        sal = self._preparar()
        por = {e["ruta"]: e for e in sal["elementos"]}
        self.assertTrue(
            por[self.archivo]["ejecutable"] and por[self.parcial]["ejecutable"]
        )
        self.assertIn("oculto", por[self.oculto]["motivo_no_ejecutable"])
        self.assertIn("la nombra", por[self.usado]["motivo_no_ejecutable"])
        self.assertIn("expresamente", por[self.huerfano]["motivo_no_ejecutable"])
        self.assertIn(
            "primer nivel",
            por[os.path.join(self.raiz, "vacia")]["motivo_no_ejecutable"],
        )
        self.assertEqual(por["/home/x/fuera.bin"]["motivo_no_ejecutable"],
                         f"fuera de {self.l.nombre_visible('titulo')}/AI o una carpeta de primer nivel")
        self.assertEqual(sal["bytes_recuperables"], 1300)
        con_huerfanos = {e["ruta"]: e for e in self._preparar(incluir_huerfanos=True)["elementos"]}
        self.assertTrue(con_huerfanos[self.huerfano]["ejecutable"])
        self.assertEqual([e["bytes"] for e in sal["elementos"]], sorted((e["bytes"] for e in sal["elementos"]), reverse=True),
                         "lo que más ocupa, primero")
        self.kw["descarga_viva"] = lambda: True
        por = {e["ruta"]: e for e in self._preparar()["elementos"]}
        self.assertEqual(
            por[self.parcial]["motivo_no_ejecutable"], "es de una descarga que está en curso, en espera o en pausa"
        )

    def test_una_descarga_solo_protege_lo_suyo_tambien_en_pausa(self):
        """Mientras baja otra, lo que se quedó a medias se puede limpiar; lo bajado de una en pausa, no."""
        from gestor_modelos import descargas

        def se_puede(*filas):
            with mock.patch.object(descargas, "cola", lambda: list(filas)):
                self.kw["descarga_viva"] = self.l._descarga_viva
                fila = next(e for e in self._preparar(tipos=["descarga_a_medias"])["elementos"])
            self.assertEqual(fila["nombre"], "o/m", "dice de qué modelo es")
            return fila["ejecutable"]

        suya, otra = ({"id": i, "entrada": {"repo": r}} for i, r in (("a", "O/M"), ("b", "otro/modelo")))
        self.assertTrue(se_puede())
        self.assertTrue(se_puede({**otra, "estado": "descargando"}))
        for estado in ("descargando", "en cola", "pausada"):
            self.assertFalse(se_puede({**otra, "estado": "descargando"}, {**suya, "estado": estado}), estado)
        self.assertTrue(se_puede({**suya, "estado": "cancelado"}, {**suya, "estado": "fallo"}))
        # De una que no dice su repositorio no se sabe qué archivo es el suyo.
        self.assertFalse(se_puede({"id": "c", "estado": "descargando", "entrada": {"origen": "civitai"}}))

    def test_seleccion_da_huella_y_rechaza_lo_no_ejecutable(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        sal = self._preparar(seleccion=[ids[self.archivo], ids[self.parcial]])
        self.assertEqual(
            (sal["seleccion"]["bytes"], len(sal["confirmacion"]["huella"])), (1300, 64)
        )
        mala = self._preparar(seleccion=[ids[self.usado]])
        self.assertEqual(
            (mala["error"]["codigo"], mala["seleccion_invalida"]),
            ("seleccion", [ids[self.usado]]),
        )
        self.assertEqual(
            self._preparar(seleccion=["../x"])["error"]["codigo"], "entrada"
        )

    def test_la_seleccion_dice_que_se_borra_cuanto_y_adonde_va(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        elegida = self._preparar(seleccion=[ids[self.parcial]])["seleccion"]
        self.assertEqual([(e["ubicacion"], e["bytes"]) for e in elegida["elementos"]],
                         [("huggingface/hub/models--o--m/blobs/x.incomplete", 300)])
        self.assertIn("Papelera", elegida["destino"])
        self.destino = None
        self.assertIn("para siempre", self._preparar(seleccion=[ids[self.parcial]])["seleccion"]["destino"])

    def test_lo_aprobado_para_la_papelera_no_se_borra_para_siempre(self):
        ident = next(e["id"] for e in self._preparar()["elementos"] if e["ruta"] == self.archivo)
        aprobada = self._preparar(seleccion=[ident])["confirmacion"]["huella"]
        self.destino = None   # la papelera deja de estar entre la aprobación y el borrado
        sal = self._ejecutar([ident], huella=aprobada)
        self.assertEqual(sal["error"]["codigo"], "confirmacion")
        self.assertTrue(os.path.exists(self.archivo))

    def test_una_revision_antigua_se_lleva_solo_lo_suyo_y_vuelve_entera(self):
        from gestor_modelos import reversibles

        repo = "huggingface/hub/models--o--dos"
        vieja, blob = self._escribir(f"{repo}/snapshots/{'a' * 40}/x.json", 10), self._escribir(f"{repo}/blobs/b2", 90)
        nueva = self._escribir(f"{repo}/snapshots/{'b' * 40}/x.json", 10)
        otra = self._escribir(f"{repo}/snapshots/{'c' * 40}/x.json", 10)
        ajeno = self._escribir("huggingface/hub/models--o--otro/blobs/b9", 5)
        elemento = {"tipo": "revision_antigua", "ruta": os.path.dirname(vieja), "bytes": 110, "riesgo": "bajo",
                    "partes": [os.path.dirname(otra), blob]}
        self.propuesta = [{**elemento, "partes": [ajeno]}]
        self.assertFalse(self._preparar()["elementos"][0]["ejecutable"], "una parte de otro repo no se toca")
        self.propuesta = [elemento]
        fila = self._preparar()["elementos"][0]
        self.assertEqual(fila["ubicacion"], f"{repo}/snapshots/aaaaaaaa, cccccccc")
        sal = self._ejecutar([fila["id"]])
        self.assertEqual([os.path.exists(r) for r in (vieja, otra, blob, nueva)], [False, False, False, True])
        entrada = {"version_contrato": 1, "operacion_id": sal["operacion_id"]}
        confirmacion = reversibles.limpieza_restaurar(entrada)["confirmacion"]
        hecho = reversibles.limpieza_restaurar({**entrada, "confirmacion": {**confirmacion, "confirmado": True}})
        self.assertEqual(hecho["estado"], "completado", hecho)
        self.assertTrue(all(os.path.exists(r) for r in (vieja, otra, blob, nueva)))

    def test_un_huerfano_pedido_expresamente_se_limpia(self):
        ident = next(e["id"] for e in self._preparar()["elementos"] if e["ruta"] == self.huerfano)
        aviso = self._preparar(seleccion=[ident], incluir_huerfanos=True)["seleccion"]["destino"]
        sal = self._ejecutar([ident], incluir_huerfanos=True)
        self.assertEqual(([b["ruta"] for b in sal["borrados"]], sal["omitidos"]), ([self.huerfano], []))
        self.assertIn("otro programa", aviso)
        self.assertFalse(os.path.exists(self.huerfano))

    def _ejecutar(self, ids, huella=None, papelera=None, **pedido):
        if papelera is not None:
            self.destino = papelera or None   # vacía: un disco sin papelera
        sal = self._preparar(seleccion=ids, **pedido)
        datos = {
            "version_contrato": 1,
            **pedido,
            "seleccion": ids,
            "confirmacion": {
                "confirmado": True,
                "huella": huella or sal["confirmacion"]["huella"],
            },
        }
        return self.l.ejecutar(datos, **self.kw)

    def test_sin_la_huella_exacta_no_se_borra_nada(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        sal = self._ejecutar([ids[self.archivo]], huella="0" * 64)
        self.assertEqual(sal["error"]["codigo"], "confirmacion")
        self.assertTrue(os.path.exists(self.archivo))

    def test_a_la_papelera_con_bytes_antes_y_despues(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        sal = self._ejecutar([ids[self.archivo], ids[self.parcial]])
        self.assertEqual(
            (sal["estado"], sal["modo"], sal["en_papelera"]), ("ok", "papelera", 1300)
        )
        self.assertFalse(os.path.exists(self.archivo))
        self.assertEqual(
            sorted(os.listdir(self.papelera)),
            sorted([os.path.basename(self.archivo), "x.incomplete"]),
        )
        self.assertTrue(
            {"volumen_usado", "volumen_libre"} <= set(sal["bytes_antes"])
            and sal["bytes_despues"]
        )
        self.assertEqual(
            sorted(b["id"] for b in sal["borrados"]),
            sorted([ids[self.archivo], ids[self.parcial]]),
        )
        self.assertEqual(sal["propagacion"]["estado"], "no_aplica")

    def test_definitivo_si_no_hay_papelera(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        self.destino = None
        sal = self._ejecutar([ids[self.archivo]])
        self.assertEqual((sal["modo"], sal["en_papelera"]), ("definitivo", 0))
        self.assertFalse(os.path.exists(self.archivo))
        self.assertEqual(os.listdir(self.papelera), [])

    def test_cada_elemento_va_a_la_papelera_de_su_disco_y_la_confirmacion_la_nombra(self):
        otra = os.path.join(self.raiz, ".papelera-otro-disco")
        os.makedirs(otra)
        discos = {os.path.dirname(self.archivo): self.papelera, os.path.dirname(self.parcial): otra}
        with mock.patch.object(self.l, "ruta_papelera", lambda carpeta: carpeta), \
                mock.patch.object(self.l, "_papelera", lambda carpeta: discos[carpeta] if carpeta in discos else self.papelera):
            ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
            elegidos = [ids[self.archivo], ids[self.parcial]]
            con_todo = self._preparar(seleccion=elegidos)
            self.assertTrue(con_todo["papelera"])
            discos[os.path.dirname(self.parcial)] = None
            mixta = self._preparar(seleccion=elegidos)
            self.assertFalse(mixta["papelera"])
            self.assertEqual({e["ruta"]: e["papelera"] for e in mixta["seleccion"]["elementos"]},
                             {self.archivo: True, self.parcial: False})
            self.assertIn("para siempre", mixta["seleccion"]["destino"])
            self.assertIn("Papelera de su disco: 1.", mixta["seleccion"]["destino"])
            # Lo aprobado con papelera no vale si ese disco ya no la tiene, ni si ahora es otra.
            for ahora in (None, self.papelera):
                discos[os.path.dirname(self.parcial)] = ahora
                r = self._ejecutar(elegidos, huella=con_todo["confirmacion"]["huella"])
                self.assertEqual(r["error"]["codigo"], "confirmacion")
            self.assertTrue(os.path.exists(self.archivo) and os.path.exists(self.parcial))
            discos[os.path.dirname(self.parcial)] = otra
            r = self._ejecutar(elegidos, huella=con_todo["confirmacion"]["huella"])
        self.assertEqual({b["ruta"]: os.path.dirname(b["papelera"]) for b in r["borrados"]},
                         {self.archivo: self.papelera, self.parcial: otra})

    def test_la_cache_de_modelos_elegida_en_otra_carpeta_se_limpia_por_repositorios(self):
        hub = tempfile.mkdtemp(prefix="hub-aparte-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, hub, True)
        repo = os.path.join(hub, "models--o--viejo")
        os.makedirs(os.path.join(repo, "snapshots"))
        os.makedirs(os.path.join(hub, "blobs", "aa"))
        blob = os.path.join(hub, "blobs", "aa", "aa11")
        Path(blob).write_bytes(b"x")
        with mock.patch.object(self.rutas, "HF_HUB", hub):
            self.assertTrue(self.l.dentro(repo))
            self.assertTrue(self.l.dentro(blob))
            for ajeno in (hub, os.path.join(hub, "blobs"), os.path.join(hub, "token"), os.path.dirname(hub)):
                self.assertFalse(self.l.dentro(ajeno), ajeno)
        self.assertFalse(self.l.dentro(repo))   # ya no es la caché elegida
        self.assertFalse(self.l.dentro(os.path.join(self.raiz, "huggingface", "hub")))

    def test_lo_que_nombra_otro_servicio_no_se_toca(self):
        from gestor_modelos import almacenamiento

        with mock.patch.object(
            almacenamiento, "_textos_consumidores", lambda: [("/x/servicio.py", f"M = '{self.huerfano}'")]
        ):
            self.assertEqual(
                self.l.en_uso(self.huerfano, protegidos=set()),
                "la nombra el catálogo, un servicio o una configuración",
            )

    def test_en_el_disco_del_mac_va_a_la_papelera_de_la_persona(self):
        casa = os.path.join(self.raiz, "casa")
        os.makedirs(casa)
        with mock.patch.dict(os.environ, {"HOME": casa}), mock.patch.object(self.l, "_papelera", self.papelera_del_disco):
            self.assertEqual(self.l._papelera(self.archivo), os.path.realpath(os.path.join(casa, ".Trash")))
            self.kw["textos"] = []
            ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
            datos = {"version_contrato": 1, "seleccion": [ids[self.archivo]]}
            huella = self.l.preparar(datos, **self.kw)["confirmacion"]["huella"]
            r = self.l.ejecutar({**datos, "confirmacion": {"confirmado": True, "huella": huella}}, **self.kw)
        self.assertEqual((r["modo"], r["restaurable"]), ("papelera", True))
        self.assertEqual(os.listdir(os.path.join(casa, ".Trash")), [os.path.basename(self.archivo)])

    def test_lo_que_cambio_o_esta_abierto_se_omite(self):
        ids = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        sal = self._preparar(seleccion=[ids[self.archivo], ids[self.parcial]])
        os.remove(self.archivo)
        self._escribir("huggingface/hub/blobs/0f/" + "0f" * 32, 1000)  # otro inodo
        abierto = open(self.parcial, "rb")  # lo tiene abierto un proceso
        self.addCleanup(abierto.close)
        r = self.l.ejecutar(
            {
                "version_contrato": 1,
                "seleccion": [ids[self.archivo], ids[self.parcial]],
                "confirmacion": {
                    "confirmado": True,
                    "huella": sal["confirmacion"]["huella"],
                },
            },
            **self.kw,
        )
        self.assertEqual(r["error"]["codigo"], "seleccion")  # el id cambió con el inodo
        self.assertTrue(os.path.exists(self.archivo))
        ids2 = {e["ruta"]: e["id"] for e in self._preparar()["elementos"]}
        r = self._ejecutar([ids2[self.parcial]])
        self.assertEqual(
            (r["borrados"], r["omitidos"][0]["motivo"]),
            ([], "la tiene abierta un proceso"),
        )
        self.assertTrue(os.path.exists(self.parcial))

    def test_cambiar_la_carpeta_por_un_enlace_no_lleva_a_borrar_otra_cosa(self):
        ajena = self._escribir("ajena/blobs/x.incomplete", 300)
        carpeta = os.path.dirname(self.parcial)
        for papelera in (self.papelera, None):
            with self.subTest(papelera=papelera):
                self.destino = papelera
                medido = os.lstat(self.parcial)
                os.rename(carpeta, carpeta + ".fuera")
                os.symlink(os.path.dirname(ajena), carpeta)
                try:
                    with self.assertRaises(OSError):
                        self.l._borrar(self.parcial, papelera, medido)
                finally:
                    os.unlink(carpeta)
                    os.rename(carpeta + ".fuera", carpeta)
                self.assertEqual(sorted(os.listdir(os.path.dirname(ajena))), ["x.incomplete"])
                self.assertTrue(os.path.isfile(self.parcial))

    def test_lo_que_se_cambia_durante_la_limpieza_se_queda(self):
        ident = next(e["id"] for e in self._preparar()["elementos"] if e["ruta"] == self.archivo)
        real = self.l._borrar

        def cambiar_antes(ruta, *resto):
            os.rename(self.archivo, self.archivo + ".antes")
            self._escribir(os.path.relpath(self.archivo, self.raiz), 7)
            return real(ruta, *resto)
        with mock.patch.object(self.l, "_borrar", cambiar_antes):
            r = self._ejecutar([ident])
        self.assertEqual([o["id"] for o in r["omitidos"]], [ident], r)
        self.assertEqual(os.path.getsize(self.archivo), 7)
        self.assertEqual([n for n in os.listdir(os.path.dirname(self.archivo)) if n.startswith(".brida-borrando")], [])

    def test_sin_uso_quita_el_override_y_borra_su_instantanea(self):
        snap = os.path.join(
            self.raiz, "huggingface", "hub", "models--o--viejo", "snapshots", "a" * 40
        )
        os.makedirs(snap)
        self._escribir(
            os.path.relpath(os.path.join(snap, "model.safetensors"), self.raiz), 50
        )
        self.util.guardar_json(
            self.rutas.OVERRIDES, {"viejo": {"ruta": snap}, "otro": {"ruta": "/x"}}
        )
        self.kw["sin_uso"] = lambda dias: [
            {
                "tipo": "sin_uso",
                "ruta": snap,
                "bytes": None,
                "riesgo": "medio",
                "modelo_id": "viejo",
                "motivo": "sin uso",
                "ejecutable_forzado": True,
            }
        ]
        self.kw["textos"] = []
        ids = {
            e["ruta"]: e["id"] for e in self._preparar(tipos=["sin_uso"])["elementos"]
        }
        sal = self.l.preparar(
            {"version_contrato": 1, "tipos": ["sin_uso"], "seleccion": [ids[snap]]},
            **self.kw,
        )
        r = self.l.ejecutar(
            {
                "version_contrato": 1,
                "tipos": ["sin_uso"],
                "seleccion": [ids[snap]],
                "confirmacion": {
                    "confirmado": True,
                    "huella": sal["confirmacion"]["huella"],
                },
            },
            **self.kw,
        )
        self.assertEqual([b["tipo"] for b in r["borrados"]], ["sin_uso"])
        self.assertFalse(os.path.exists(snap))
        self.assertEqual(list(self.util.leer_json(self.rutas.OVERRIDES, {})), ["otro"])
        self.assertEqual(r["propagacion"]["estado"], "desconocido")  # tocó el catálogo

    def test_papelera_cotejo_y_restaurar(self):
        """El cuadre entre lo anunciado y lo liberado, y la vuelta atrás desde la papelera, también de un
        «sin uso»."""
        from gestor_modelos import operaciones, reversibles

        if os.path.exists(self.rutas.estado(operaciones.REGISTRO)):
            os.unlink(self.rutas.estado(operaciones.REGISTRO))
        snap = os.path.join(
            self.raiz, "huggingface", "hub", "models--o--viejo", "snapshots", "b" * 40
        )
        os.makedirs(snap)
        self._escribir(
            os.path.relpath(os.path.join(snap, "model.safetensors"), self.raiz), 50
        )
        self.util.guardar_json(
            self.rutas.OVERRIDES, {"viejo": {"ruta": snap, "motor": "mlx"}}
        )
        self.kw["sin_uso"] = lambda dias: [
            {
                "tipo": "sin_uso",
                "ruta": snap,
                "bytes": 50,
                "riesgo": "medio",
                "modelo_id": "viejo",
                "motivo": "sin uso",
                "ejecutable_forzado": True,
            }
        ]
        self.kw["textos"] = []
        ids = {
            e["ruta"]: e["id"] for e in self._preparar(tipos=["sin_uso"])["elementos"]
        }
        sal = self.l.preparar(
            {"version_contrato": 1, "tipos": ["sin_uso"], "seleccion": [ids[snap]]},
            **self.kw,
        )
        r = self.l.ejecutar(
            {
                "version_contrato": 1,
                "tipos": ["sin_uso"],
                "seleccion": [ids[snap]],
                "confirmacion": {
                    "confirmado": True,
                    "huella": sal["confirmacion"]["huella"],
                },
            },
            **self.kw,
        )
        self.assertEqual((r["modo"], r["restaurable"]), ("papelera", True))
        self.assertEqual(
            (r["cotejo"]["anunciado"], r["cotejo"]["pendiente_de_vaciar"]), (50, 50)
        )
        self.assertNotIn(
            "_override", r["borrados"][0]
        )  # la entrada no sale en la respuesta
        self.assertFalse(os.path.exists(snap))
        self.assertEqual(self.util.leer_json(self.rutas.OVERRIDES, {}), {})
        e = next(
            x for x in operaciones.historial()["entradas"] if x["fuente"] == "limpieza"
        )
        self.assertEqual(e["reversible"]["verbo"], "limpieza restaurar")
        self.assertNotIn(snap, json.dumps(e))  # sin rutas en el historial
        prep = reversibles.limpieza_restaurar(e["reversible"]["entrada"])
        self.assertEqual((prep["estado"], prep["bytes"]), ("preparado", 50))
        mal = reversibles.limpieza_restaurar(
            {
                **e["reversible"]["entrada"],
                "confirmacion": {"confirmado": True, "huella": "otra"},
            }
        )
        self.assertEqual(mal["error"]["codigo"], "confirmacion")
        hecho = reversibles.limpieza_restaurar(
            {
                **e["reversible"]["entrada"],
                "confirmacion": {
                    "confirmado": True,
                    "huella": prep["confirmacion"]["huella"],
                },
            }
        )
        self.assertEqual(hecho["estado"], "completado", hecho)
        self.assertTrue(os.path.isfile(os.path.join(snap, "model.safetensors")))
        self.assertEqual(
            self.util.leer_json(self.rutas.OVERRIDES, {}),
            {"viejo": {"ruta": snap, "motor": "mlx"}},
        )
        e = next(
            x for x in operaciones.historial()["entradas"] if x["fuente"] == "limpieza"
        )
        self.assertIsNone(e["reversible"])  # ya restaurada
        self.assertIn("restaurada", e["detalle"])

    def test_los_sidecars_van_y_vuelven_con_su_archivo(self):
        """La procedencia (`.civitai.json`, `.hf.json`) acompaña a su archivo a la papelera y al restaurar."""
        from gestor_modelos import operaciones, reversibles

        if os.path.exists(self.rutas.estado(operaciones.REGISTRO)):
            os.unlink(self.rutas.estado(operaciones.REGISTRO))
        rel = os.path.join("imagen", "loras", "estilo.safetensors")
        self._escribir(rel, 40)
        archivo = os.path.join(self.raiz, rel)
        for sufijo in (".civitai.json", ".hf.json"):
            self.util.guardar_json(archivo + sufijo, {"origen": sufijo})
        self.kw["sin_uso"] = lambda dias: [
            {
                "tipo": "sin_uso",
                "ruta": archivo,
                "bytes": 40,
                "riesgo": "medio",
                "modelo_id": None,
                "motivo": "sin uso",
                "ejecutable_forzado": True,
            }
        ]
        self.kw["textos"] = []
        ids = {
            e["ruta"]: e["id"] for e in self._preparar(tipos=["sin_uso"])["elementos"]
        }
        sal = self.l.preparar(
            {"version_contrato": 1, "tipos": ["sin_uso"], "seleccion": [ids[archivo]]},
            **self.kw,
        )
        r = self.l.ejecutar(
            {
                "version_contrato": 1,
                "tipos": ["sin_uso"],
                "seleccion": [ids[archivo]],
                "confirmacion": {
                    "confirmado": True,
                    "huella": sal["confirmacion"]["huella"],
                },
            },
            **self.kw,
        )
        self.assertEqual(len(r["borrados"][0]["acompanantes"]), 2, r)
        for sufijo in (".civitai.json", ".hf.json"):
            self.assertFalse(os.path.exists(archivo + sufijo))
        self.assertEqual(
            sorted(os.listdir(self.papelera)),
            [
                "estilo.safetensors",
                "estilo.safetensors.civitai.json",
                "estilo.safetensors.hf.json",
            ],
        )
        e = next(
            x for x in operaciones.historial()["entradas"] if x["fuente"] == "limpieza"
        )
        prep = reversibles.limpieza_restaurar(e["reversible"]["entrada"])
        hecho = reversibles.limpieza_restaurar(
            {
                **e["reversible"]["entrada"],
                "confirmacion": {
                    "confirmado": True,
                    "huella": prep["confirmacion"]["huella"],
                },
            }
        )
        self.assertEqual(hecho["estado"], "completado", hecho)
        for sufijo in ("", ".civitai.json", ".hf.json"):
            self.assertTrue(os.path.isfile(archivo + sufijo), sufijo)

    def test_verificar_duplicados_confirma_por_hash_y_propone_la_copia_suelta(self):
        import hashlib

        datos = b"pesos iguales" * 1000
        sha = hashlib.sha256(datos).hexdigest()
        conocido = os.path.join(
            self.raiz, "huggingface", "hub", "models--o--m", "blobs", sha
        )
        suelto = os.path.join(self.raiz, "models", "copia.gguf")
        distinto = os.path.join(self.raiz, "models", "distinto.gguf")
        for ruta, contenido in (
            (conocido, datos),
            (suelto, datos),
            (distinto, b"x" * len(datos)),
        ):
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            open(ruta, "wb").write(contenido)
        with mock.patch.object(
            self.l, "DUPLICADOS", os.path.join(self.raiz, "duplicados.json")
        ):
            res = self.l.verificar_duplicados(
                conocidos={sha: conocido},
                candidatos=[(suelto, conocido), (distinto, conocido)],
            )
            self.assertEqual((res["candidatos"], res["confirmados"]), (2, 1))
            dup = self.l._duplicados()
        self.assertEqual(
            [(d["ruta"], d["conserva"]) for d in dup], [(suelto, conocido)]
        )
        # Por tamaño son candidatos los dos; el hash descarta el distinto.
        self.assertEqual(
            sorted(self.l.candidatos_duplicados({sha: conocido})),
            sorted([(suelto, conocido), (distinto, conocido)]),
        )

    def _comunes(self):
        """Dos repositorios que comparten un blob común; el primero tiene además otro que es solo suyo."""
        cache = CacheDeMentira(os.path.join(self.raiz, "huggingface", "hub"))
        cache.repo("o/uno", {"a": b"compartido" * 50, "b": b"solo de uno" * 50})
        cache.repo("o/dos", {"a": b"compartido" * 50})
        return cache, cache.comun(b"compartido" * 50), cache.comun(b"solo de uno" * 50)

    def _borrar_repo(self, repo, papelera=None):
        self.propuesta = []
        self.kw["sin_uso"] = lambda dias: [{"tipo": "sin_uso", "ruta": repo, "bytes": None, "riesgo": "medio",
                                            "motivo": "sin uso", "ejecutable_forzado": True}]
        elemento = self._preparar(tipos=["sin_uso"])["elementos"][0]
        self.assertTrue(elemento["ejecutable"], elemento)
        sal = self._ejecutar([elemento["id"]], papelera=papelera, tipos=["sin_uso"])
        self.assertEqual(len(sal["borrados"]), 1, sal)
        return elemento, sal

    def test_un_blob_comun_en_uso_no_es_huerfano(self):
        cache, compartido, _ = self._comunes()
        self.propuesta = [{"tipo": "blob_sin_repo", "ruta": compartido, "bytes": 1, "riesgo": "bajo", "motivo": "x"}]
        elemento = self._preparar()["elementos"][0]
        self.assertEqual((elemento["ejecutable"], elemento["motivo_no_ejecutable"]), (False, idioma.texto("cache_blob_enlazado")))
        self.assertEqual(self.l.en_uso(compartido, [], set()), idioma.texto("cache_blob_enlazado"))
        # Si se protege uno de los repositorios que lo enlazan, manda ese motivo.
        self.assertEqual(self.l.en_uso(compartido, [], {cache.carpeta("o/dos")}), self.l.MOTIVO_REPO_GENERACION)

    def test_si_no_se_sabe_quien_usa_un_blob_comun_no_se_toca(self):
        _, compartido, _ = self._comunes()
        with mock.patch.object(self.l.cache_hf, "comunes_en_uso", side_effect=PermissionError(13, "sin permiso")):
            self.assertIn("sin permiso", self.l.en_uso(compartido, [], set()))

    def test_el_motivo_sale_en_el_idioma_de_la_app(self):
        _, compartido, _ = self._comunes()
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            self.assertEqual(self.l.en_uso(compartido, [], set()), "a repository in the Hugging Face cache links to it")
            with mock.patch.object(self.l.cache_hf, "comunes_en_uso", side_effect=PermissionError(13, "denied")):
                self.assertEqual(self.l.en_uso(compartido, [], set()), "couldn’t check which repositories use it: denied")

    def test_una_descarga_que_enlaza_el_blob_al_borrar_lo_salva(self):
        cache = CacheDeMentira(os.path.join(self.raiz, "huggingface", "hub"))
        comun = cache.guardar_comun(b"suelto" * 50)
        en_uso = self.l.en_uso

        def enlazar_despues(*a, **k):
            motivo = en_uso(*a, **k)
            cache.repo("o/nuevo", {"a": b"suelto" * 50})
            return motivo
        self.propuesta = [{"tipo": "blob_sin_repo", "ruta": comun, "bytes": 300, "riesgo": "bajo", "motivo": "x"}]
        ids = [self._preparar()["elementos"][0]["id"]]
        with mock.patch.object(self.l, "en_uso", enlazar_despues):
            sal = self._ejecutar(ids)
        self.assertEqual(sal["borrados"], [])
        self.assertIn(idioma.texto("cache_blob_enlazado"), sal["omitidos"][0]["motivo"])
        self.assertTrue(os.path.isfile(comun))

    def test_un_blob_comun_huerfano_se_va_con_su_lista_de_referencias(self):
        cache = CacheDeMentira(os.path.join(self.raiz, "huggingface", "hub"))
        comun = cache.guardar_comun(b"suelto" * 50)
        open(comun + ".refs", "w").close()
        self.propuesta = [{"tipo": "blob_sin_repo", "ruta": comun, "bytes": 300, "riesgo": "bajo", "motivo": "x"}]
        sal = self._ejecutar([self._preparar()["elementos"][0]["id"]])
        self.assertEqual([a["ruta"] for a in sal["borrados"][0]["acompanantes"]], [comun + ".refs"])
        self.assertFalse(os.path.exists(comun) or os.path.exists(comun + ".refs"))

    def test_un_repo_se_lleva_del_almacen_comun_solo_lo_suyo_y_lo_devuelve_al_restaurar(self):
        cache, compartido, suyo = self._comunes()
        repo, antes = cache.carpeta("o/uno"), os.path.getsize(suyo)
        elemento, sal = self._borrar_repo(repo)
        self.assertGreaterEqual(elemento["bytes"], antes)
        self.assertLess(elemento["bytes"], antes + os.path.getsize(compartido))   # lo que comparte no se libera
        self.assertFalse(os.path.exists(repo) or os.path.exists(suyo) or os.path.exists(suyo + ".refs"))
        self.assertTrue(os.path.isfile(compartido))
        shutil.rmtree(os.path.dirname(suyo))   # solo queda el cerrojo: `huggingface_hub` puede haberlo recogido
        from gestor_modelos import reversibles
        pedido = {"version_contrato": 1, "operacion_id": sal["operacion_id"]}
        huella = reversibles.limpieza_restaurar(pedido)["confirmacion"]["huella"]
        r = reversibles.limpieza_restaurar({**pedido, "confirmacion": {"confirmado": True, "huella": huella}})
        self.assertEqual(r["estado"], "completado", r)
        with open(os.path.join(repo, "snapshots", COMMIT, "b"), "rb") as f:
            self.assertEqual(f.read(), b"solo de uno" * 50)

    def test_un_repo_con_su_blob_comun_abierto_no_se_toca(self):
        cache, _, suyo = self._comunes()
        repo = cache.carpeta("o/uno")
        self.propuesta = []
        self.kw["sin_uso"] = lambda dias: [{"tipo": "sin_uso", "ruta": repo, "bytes": None, "riesgo": "medio",
                                            "motivo": "sin uso", "ejecutable_forzado": True}]
        ids = [self._preparar(tipos=["sin_uso"])["elementos"][0]["id"]]
        aprobada = self._preparar(tipos=["sin_uso"], seleccion=ids)["confirmacion"]["huella"]
        with open(os.path.join(repo, "snapshots", COMMIT, "b"), "rb"):
            self.assertEqual(self._preparar(tipos=["sin_uso"])["elementos"][0]["motivo_no_ejecutable"], "la tiene abierta un proceso")
            sal = self._ejecutar(ids, tipos=["sin_uso"], huella=aprobada)
            self.assertEqual(self.l.en_uso(repo, [], set()), "la tiene abierta un proceso")
        self.assertEqual((sal["estado"], sal["seleccion_invalida"]), ("error", ids))
        self.assertTrue(os.path.isdir(repo) and os.path.isfile(suyo))
        self.assertIsNone(self.l.en_uso(repo, [], set()))

    def _restaurar(self, operacion_id):
        from gestor_modelos import reversibles
        pedido = {"version_contrato": 1, "operacion_id": operacion_id}
        huella = reversibles.limpieza_restaurar(pedido)["confirmacion"]["huella"]
        return reversibles.limpieza_restaurar({**pedido, "confirmacion": {"confirmado": True, "huella": huella}})

    def test_restaurar_trae_el_blob_que_se_fue_despues_con_otro_repo(self):
        cache, compartido, _ = self._comunes()
        uno, dos = cache.carpeta("o/uno"), cache.carpeta("o/dos")
        _, primera = self._borrar_repo(uno)
        _, segunda = self._borrar_repo(dos)
        self.assertFalse(os.path.exists(compartido))
        r = self._restaurar(primera["operacion_id"])
        self.assertEqual((r["estado"], r["fallos"], r["error"]), ("completado", [], None), r)
        r = self._restaurar(segunda["operacion_id"])   # su blob ya está en su sitio
        self.assertEqual(r["estado"], "completado", r)
        for repo in (uno, dos):
            with open(os.path.join(repo, "snapshots", COMMIT, "a"), "rb") as f:
                self.assertEqual(f.read(), b"compartido" * 50)

    def test_una_revision_antigua_libera_del_almacen_comun_solo_lo_que_nadie_mas_usa(self):
        cache = CacheDeMentira(os.path.join(self.raiz, "huggingface", "hub"))
        vieja = cache.repo("o/uno", {"suyo": b"solo la vieja" * 50, "a": b"compartido" * 50}, commit="a" * 40)
        nueva = cache.repo("o/uno", {"b": b"la nueva" * 50}, commit="b" * 40)
        cache.repo("o/dos", {"a": b"compartido" * 50})
        suyo, compartido = cache.comun(b"solo la vieja" * 50), cache.comun(b"compartido" * 50)
        self.propuesta = [{"tipo": "revision_antigua", "ruta": vieja, "bytes": 650, "riesgo": "bajo", "motivo": "x",
                           "partes": [cache.blob("o/uno", b"solo la vieja" * 50), cache.blob("o/uno", b"compartido" * 50)]}]
        fila = self._preparar()["elementos"][0]
        self.assertTrue(fila["ejecutable"], fila)
        sal = self._ejecutar([fila["id"]])
        self.assertEqual([os.path.exists(r) for r in (vieja, suyo, compartido, nueva)], [False, False, True, True], sal)
        r = self._restaurar(sal["operacion_id"])
        self.assertEqual(r["estado"], "completado", r)
        for archivo, datos in (("suyo", b"solo la vieja" * 50), ("a", b"compartido" * 50)):
            with open(os.path.join(vieja, archivo), "rb") as f:
                self.assertEqual(f.read(), datos)

    def test_restaurar_no_dice_completado_si_le_falta_un_archivo(self):
        cache, compartido, _ = self._comunes()
        elemento, primera = self._borrar_repo(cache.carpeta("o/uno"))
        self._borrar_repo(cache.carpeta("o/dos"), papelera="")   # se borra del todo, con el blob que compartían
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            r = self._restaurar(primera["operacion_id"])
        self.assertEqual((r["estado"], r["restaurados"]), ("parcial", []), r)
        self.assertEqual([f["id"] for f in r["fallos"]], [elemento["id"]])
        self.assertIn("but a is missing", r["fallos"][0]["motivo"])
        self.assertEqual(r["error"], {"codigo": "incompleto", "mensaje": f"models--o--uno: {r['fallos'][0]['motivo']}"})
        self.assertFalse(os.path.exists(compartido))

    def test_los_huerfanos_elegidos_se_borran_con_su_blob_comun(self):
        cache, compartido, suyo = self._comunes()
        cache.repo("datasets:o/datos", {"d": b"de los datos" * 50})
        casos = {cache.carpeta("o/uno"): suyo, cache.carpeta("datasets:o/datos"): cache.comun(b"de los datos" * 50)}
        self.propuesta = [{"tipo": "huerfano_repo_hf", "ruta": r, "bytes": 1, "riesgo": "medio", "motivo": "x"} for r in casos]
        pedido = {"tipos": ["huerfano_carpeta"], "incluir_huerfanos": True}
        ids = [e["id"] for e in self._preparar(**pedido)["elementos"]]
        sal = self._ejecutar(ids, **pedido)
        self.assertEqual((len(sal["borrados"]), sal["omitidos"]), (2, []), sal)
        for repo, comun in casos.items():
            self.assertFalse(os.path.exists(repo) or os.path.exists(comun), repo)
        self.assertTrue(os.path.isfile(compartido))

    def test_un_huerfano_protegido_no_se_borra_aunque_se_pida(self):
        cache, _, _ = self._comunes()
        repo = cache.carpeta("o/uno")
        self.propuesta = [{"tipo": "huerfano_repo_hf", "ruta": repo, "bytes": 1, "riesgo": "medio", "motivo": "x"}]
        pedido = {"tipos": ["huerfano_carpeta"], "incluir_huerfanos": True}
        ids = [e["id"] for e in self._preparar(**pedido)["elementos"]]
        huella = self._preparar(seleccion=ids, **pedido)["confirmacion"]["huella"]
        self.kw["protegidos"] = {repo}
        sal = self.l.ejecutar({"version_contrato": 1, **pedido, "seleccion": ids,
                               "confirmacion": {"confirmado": True, "huella": huella}}, **self.kw)
        self.assertEqual(sal["estado"], "error", sal)
        self.assertTrue(os.path.isdir(repo))

    def test_el_ultimo_repo_que_usa_un_blob_comun_se_lo_lleva(self):
        cache, compartido, _ = self._comunes()
        self._borrar_repo(cache.carpeta("o/uno"), papelera="")
        self.assertTrue(os.path.isfile(compartido))
        self._borrar_repo(cache.carpeta("o/dos"), papelera="")
        self.assertFalse(os.path.exists(compartido) or os.path.exists(compartido + ".refs"))

    def test_el_nombre_de_un_blob_comun_no_se_toma_por_su_sha256(self):
        cache, compartido, _ = self._comunes()
        with mock.patch.object(self.l.rutas, "HF_HUB", cache.hub):
            conocidos = self.l.hashes_conocidos()
        self.assertIn(sha256(b"compartido" * 50), conocidos)
        self.assertNotIn(os.path.basename(compartido), conocidos)

    def test_despacho(self):
        from gestor_modelos import app_api

        with (
            mock.patch.object(self.l, "preparar", lambda d: {"v": "p"}),
            mock.patch.object(self.l, "ejecutar", lambda d: {"v": "e"}),
        ):
            pedir = lambda argv: app_api.despachar(
                argv, stdin=io.StringIO('{"version_contrato": 1}')
            )
            self.assertEqual(
                pedir(["limpieza", "preparar", "--json-stdin"]), {"v": "p"}
            )
            self.assertEqual(
                pedir(["limpieza", "ejecutar", "--json-stdin"]), {"v": "e"}
            )


if __name__ == "__main__":
    unittest.main()
