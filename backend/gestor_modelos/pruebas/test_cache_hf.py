# portabilidad: fixture sintético — repositorios, revisiones y hashes inventados en una caché temporal
"""La caché de Hugging Face con almacén común: qué hay detrás de cada archivo, quién lo usa y qué se borra con él."""
from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import bibliotecas, cache_hf, gestion, limpieza, rutas  # noqa: E402
from gestor_modelos.pruebas._cache_de_mentira import COMMIT, CacheDeMentira, sha256  # noqa: E402

COMPARTIDO, SUYO, CONFIG = b"de los dos" * 90, b"solo de uno" * 90, b'{"model_type":"x"}'


class BaseCache(unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = os.path.realpath(tempfile.mkdtemp(prefix="cache-hf-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.imagen = os.path.join(self.raiz, "imagen")
        os.makedirs(self.imagen)
        self.cache = CacheDeMentira(os.path.join(self.raiz, "hub"))
        for nombre, valor in (("HF_HUB", self.cache.hub), ("IMAGEN", self.imagen)):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.uno = self.cache.repo("org/uno", {"a.safetensors": SUYO, "b.safetensors": COMPARTIDO}, {"config.json": CONFIG})
        self.dos = self.cache.repo("org/dos", {"m.safetensors": COMPARTIDO})
        self.suyo, self.compartido = self.cache.comun(SUYO), self.cache.comun(COMPARTIDO)
        self.repo_uno, self.repo_dos = self.cache.carpeta("org/uno"), self.cache.carpeta("org/dos")

    def leer(self, ruta):
        with open(ruta, "rb") as f:
            return f.read()

    def nuevo(self, datos):
        ruta = os.path.join(self.raiz, "nuevo.parcial")
        with open(ruta, "wb") as f:
            f.write(datos)
        return ruta


class TestResolver(BaseCache):
    def test_distingue_el_blob_del_repositorio_del_archivo_real(self):
        blob = cache_hf.blob_de(os.path.join(self.uno, "a.safetensors"))
        self.assertEqual((blob.repo_dir, blob.ruta, blob.real, blob.comun, blob.sha256),
                         (self.repo_uno, self.cache.blob("org/uno", SUYO), self.suyo, True, sha256(SUYO)))
        propio = cache_hf.blob_de(os.path.join(self.uno, "config.json"))
        self.assertEqual((propio.comun, propio.real), (False, propio.ruta))

    def test_el_nombre_del_almacen_comun_nunca_es_un_sha256(self):
        huerfano = self.cache.guardar_comun(b"de nadie")
        self.assertIsNone(cache_hf.sha256_de(huerfano))
        # Directo a uno en uso: el sha256 lo da el repositorio que lo enlaza.
        self.assertEqual(cache_hf.sha256_de(self.suyo), sha256(SUYO))

    def test_un_archivo_pequeno_no_da_sha256(self):
        blob = os.path.join(self.repo_uno, "blobs", "1" * 40)   # su nombre es un oid de git
        with open(blob, "wb") as f:
            f.write(b"{}")
        os.symlink("../../blobs/" + "1" * 40, os.path.join(self.uno, "tokenizer.json"))
        self.assertIsNone(cache_hf.sha256_de(os.path.join(self.uno, "tokenizer.json")))

    def test_solo_admite_la_cadena_de_siempre(self):
        real = lambda n: cache_hf.real_de_instantanea(os.path.join(self.uno, n), self.repo_uno)   # noqa: E731
        self.assertEqual(real("a.safetensors"), self.suyo)
        fuera = self.nuevo(b"secreto")
        malos = {
            "fuera": fuera,
            "directo_al_comun": self.suyo,
            "blob_de_otro": self.cache.blob("org/dos", COMPARTIDO),
            "a_otra_instantanea": os.path.join(self.dos, "m.safetensors"),
        }
        for nombre, destino in malos.items():
            os.symlink(destino, os.path.join(self.uno, nombre))
        # Blobs del repositorio que no acaban en el almacén común de su caché, o que dan un salto más.
        otra = CacheDeMentira(os.path.join(self.raiz, "otra"))
        salto = os.path.join(self.cache.hub, "blobs", "ab", "ab" * 32)
        os.makedirs(os.path.dirname(salto))
        os.symlink(self.suyo, salto)
        for i, destino in enumerate((fuera, otra.guardar_comun(b"x"), salto, self.suyo + ".lock")):
            os.symlink(destino, os.path.join(self.repo_uno, "blobs", f"{i}" * 64))
            os.symlink(f"../../blobs/{str(i) * 64}", os.path.join(self.uno, f"por_blob_{i}"))
            malos[f"por_blob_{i}"] = destino
        # Una carpeta enlazada dentro de la instantánea.
        os.symlink(self.dos, os.path.join(self.uno, "carpeta"))
        for nombre in (*malos, "carpeta/m.safetensors", "../../../models--org--dos/snapshots/" + COMMIT + "/m.safetensors"):
            self.assertIsNone(real(nombre), nombre)

    def test_repositorio_de_una_ruta_venga_de_donde_venga(self):
        montaje = os.path.join(self.raiz, "montaje")
        os.symlink(self.uno, montaje)
        self.assertEqual(cache_hf.repo_de(os.path.join(montaje, "a.safetensors")), "org/uno")
        self.assertEqual(cache_hf.repo_de(montaje), "org/uno")
        self.assertEqual(cache_hf.repos_de(self.compartido), {self.repo_uno, self.repo_dos})
        self.assertIsNone(cache_hf.repo_de(self.nuevo(b"suelto")))

    def test_un_enlace_a_una_cache_que_ya_no_esta_no_es_de_nadie(self):
        roto = os.path.join(self.raiz, "roto")
        os.symlink(os.path.join(self.raiz, "ausente", "blobs", "ab", "ab" * 32), roto)
        self.assertEqual(cache_hf.repos_de(roto), set())


class TestRetirar(BaseCache):
    def test_exclusivos_ignora_las_referencias_y_mira_los_enlaces(self):
        with open(self.suyo + ".refs", "a") as f:
            f.write("models--org--dos/blobs/x\n")   # dice que lo usa otro, pero no lo enlaza
        os.unlink(self.compartido + ".refs")
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [self.suyo])
        os.symlink(self.suyo, os.path.join(self.imagen, "vae.safetensors"))
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [])

    def test_retirar_un_blob_libera_el_comun_con_el_ultimo_que_lo_usa(self):
        uno, dos = self.cache.blob("org/uno", COMPARTIDO), self.cache.blob("org/dos", COMPARTIDO)
        self.assertEqual(cache_hf.retirar(uno), [uno])
        self.assertEqual(self.leer(os.path.join(self.dos, "m.safetensors")), COMPARTIDO)
        self.assertEqual(cache_hf.retirar(dos), [dos, self.compartido])
        self.assertFalse(os.path.exists(self.compartido) or os.path.exists(self.compartido + ".refs"))

    def test_lo_que_no_se_puede_comprobar_se_conserva(self):
        os.unlink(self.cache.blob("org/uno", SUYO))
        with mock.patch.object(cache_hf, "comunes_en_uso", side_effect=PermissionError):
            self.assertEqual(cache_hf.liberar(self.suyo), 0)
        with mock.patch.object(rutas, "volumen_caido", return_value="no responde"):
            self.assertEqual(cache_hf.liberar(self.suyo), 0)
        self.assertTrue(os.path.exists(self.suyo))
        self.assertGreater(cache_hf.liberar(self.suyo), 0)

    def test_si_la_biblioteca_de_imagen_no_se_puede_leer_entera_se_conserva(self):
        cerrada = os.path.join(self.imagen, "vae")
        os.makedirs(cerrada)
        os.symlink(self.suyo, os.path.join(cerrada, "a.safetensors"))
        os.unlink(self.cache.blob("org/uno", SUYO))
        os.chmod(cerrada, 0)
        self.addCleanup(os.chmod, cerrada, 0o700)
        self.assertEqual(cache_hf.liberar(self.suyo), 0)
        self.assertTrue(os.path.exists(self.suyo))

    def test_sin_biblioteca_de_imagen_se_libera(self):
        os.rmdir(self.imagen)
        os.unlink(self.cache.blob("org/uno", SUYO))
        self.assertGreater(cache_hf.liberar(self.suyo), 0)

    def test_un_repositorio_de_cualquier_tipo_cuenta_como_uso(self):
        os.unlink(self.cache.blob("org/uno", SUYO))
        for tipo, publicado in (("datasets", sha256(SUYO)), ("spaces", sha256(SUYO)), ("kernels", sha256(SUYO)),
                                ("uno-que-no-existe-aun", None)):
            with self.subTest(tipo=tipo):
                blob = self.cache.blob(f"{tipo}:org/k", SUYO)
                self.cache.repo(f"{tipo}:org/k", {"k.metallib": SUYO})
                self.assertEqual(cache_hf.usos(self.suyo), [blob])
                self.assertEqual(cache_hf.sha256_de(self.suyo), publicado)
                self.assertEqual(cache_hf.liberar(self.suyo), 0)
                shutil.rmtree(self.cache.carpeta(f"{tipo}:org/k"))
        self.assertGreater(cache_hf.liberar(self.suyo), 0)

    def test_un_modelo_dado_de_alta_que_enlaza_directo_al_blob_cuenta_como_uso(self):
        suelto, carpeta = os.path.join(self.raiz, "suelto.gguf"), os.path.join(self.raiz, "otro")
        os.makedirs(carpeta)
        os.symlink(self.suyo, suelto)
        os.symlink(self.suyo, os.path.join(carpeta, "m.gguf"))
        catalogo = os.path.join(self.raiz, "catalogo.json")
        with mock.patch.object(rutas, "CATALOGO", catalogo):
            for spec in ({"pesos": suelto}, {"motores": {"llamacpp": {"ruta": carpeta}}}):
                with self.subTest(spec=spec):
                    with open(catalogo, "w") as f:
                        json.dump({"modelos": {"otro": spec}}, f)
                    self.assertEqual(cache_hf.exclusivos(self.repo_uno), [])
            with open(catalogo, "w") as f:
                f.write("{a medias")   # sin saber qué modelos hay, no se libera nada
            with self.assertRaises(OSError):
                cache_hf.exclusivos(self.repo_uno)
            with open(catalogo, "w") as f:
                json.dump({"modelos": {"uno": {"ruta": self.uno}}}, f)   # va por su repositorio: no es un uso aparte
            self.assertEqual(cache_hf.exclusivos(self.repo_uno), [self.suyo])

    def test_nunca_libera_algo_que_no_es_un_blob_comun(self):
        for ruta in (self.suyo + ".lock", os.path.join(self.cache.hub, "blobs", ".huggingface-shared-blobs"),
                     self.cache.blob("org/uno", CONFIG)):
            self.assertEqual(cache_hf.liberar(ruta), 0)
            self.assertTrue(os.path.exists(ruta))

    def test_sustituir_vale_para_todos_solo_si_esperan_lo_mismo(self):
        cache_hf.sustituir(self.cache.blob("org/uno", COMPARTIDO), self.nuevo(b"reparado"))
        self.assertEqual(self.leer(os.path.join(self.dos, "m.safetensors")), b"reparado")
        os.symlink(self.suyo, os.path.join(self.repo_dos, "blobs", "9" * 64))   # otro nombre para el mismo archivo
        cache_hf.sustituir(self.cache.blob("org/uno", SUYO), self.nuevo(b"de uno"))
        self.assertEqual(self.leer(os.path.join(self.uno, "a.safetensors")), b"de uno")
        self.assertEqual(self.leer(self.suyo), SUYO)


class TestVariasBibliotecas(BaseCache):
    """La biblioteca que se quedó en otro sitio al cambiar de almacén también usa, y también tiene, blobs comunes."""

    def setUp(self):
        super().setUp()
        self.anterior = os.path.join(self.raiz, "anterior")
        self.otra = CacheDeMentira(os.path.join(self.anterior, "huggingface", "hub"))
        self.declarar(self.anterior)

    def declarar(self, *raices):
        p = mock.patch.object(bibliotecas, "_declaradas", lambda: iter([(r, None) for r in raices]))
        p.start()
        self.addCleanup(p.stop)

    def enlazar(self, destino, *partes):
        enlace = os.path.join(self.anterior, *partes)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino, enlace)
        return enlace

    def ficha(self):
        blob = self.cache.blob("org/uno", SUYO)
        return {"ruta": os.path.join(self.uno, "a.safetensors"), "blob": blob, "real": self.suyo}

    def test_lo_que_usa_la_carpeta_de_imagen_de_otra_biblioteca_se_conserva(self):
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [self.suyo])
        self.enlazar(self.suyo, "imagen", "vae", "v.safetensors")
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [])
        self.assertEqual(gestion._usos_comunes([self.ficha()]), {self.ficha()["ruta"]: {"la biblioteca de imagen"}})
        cache_hf.retirar(self.cache.blob("org/uno", SUYO))
        self.assertEqual(self.leer(self.suyo), SUYO)

    def test_lo_que_usa_un_repositorio_de_otra_biblioteca_se_conserva(self):
        enlace = self.enlazar(self.suyo, "huggingface", "hub", "tipo-nuevo--org--k", "blobs", "k")
        self.assertEqual(cache_hf.usos(self.suyo), [self.cache.blob("org/uno", SUYO), enlace])
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [])
        self.assertTrue(gestion._usos_comunes([self.ficha()])[self.ficha()["ruta"]])
        cache_hf.retirar(self.cache.blob("org/uno", SUYO))
        self.assertEqual(self.leer(self.suyo), SUYO)

    def test_el_almacen_comun_de_otra_biblioteca_tambien_se_libera(self):
        self.otra.repo("org/tres", {"m.safetensors": b"de tres" * 90})
        comun = self.otra.comun(b"de tres" * 90)
        self.assertEqual(cache_hf.exclusivos(self.otra.carpeta("org/tres")), [comun])
        cache_hf.retirar(self.otra.blob("org/tres", b"de tres" * 90))
        self.assertFalse(os.path.lexists(comun))

    def test_con_el_disco_de_una_biblioteca_fuera_no_se_borra_ni_se_sustituye_nada_comun(self):
        self.declarar("/Volumes/DiscoQueNoEsta/AI")
        blob = self.cache.blob("org/uno", SUYO)
        self.assertEqual(gestion._usos_comunes([self.ficha()]),
                         {self.ficha()["ruta"]: {"algo que no se ha podido comprobar"}})
        self.assertEqual(cache_hf.sha256_de(self.suyo), sha256(SUYO))   # leer sí se puede
        cache_hf.sustituir(blob, self.nuevo(SUYO))
        self.assertFalse(os.path.islink(blob))
        self.assertEqual(cache_hf.usos(self.suyo), [])
        self.assertEqual(cache_hf.liberar(self.suyo), 0)
        self.assertEqual(self.leer(self.suyo), SUYO)

    def test_una_biblioteca_borrada_de_un_disco_conectado_no_impide_limpiar(self):
        self.declarar(os.path.join(self.raiz, "ya-no-esta"))
        self.assertEqual(cache_hf.exclusivos(self.repo_uno), [self.suyo])

    def test_un_repositorio_protegido_lo_esta_en_todas_las_bibliotecas(self):
        copia = self.otra.repo("org/uno", {"a.safetensors": SUYO})
        for ruta in (self.repo_uno, copia, self.otra.comun(SUYO)):
            with self.subTest(ruta=ruta):
                self.assertEqual(limpieza._uso_en_cache(ruta, {self.repo_uno}), limpieza.MOTIVO_REPO_GENERACION)


class TestConsumidores(BaseCache):
    """Cada sitio que mira un archivo de la caché usa el nombre del blob de su repositorio y el tamaño del real."""

    def test_actualizaciones_conoce_el_sha256_de_los_pesos(self):
        from gestor_modelos import actualizaciones
        self.assertEqual(actualizaciones._pesos_locales(self.uno),
                         {"a.safetensors": sha256(SUYO), "b.safetensors": sha256(COMPARTIDO)})

    def test_borrar_la_revision_anterior_libera_solo_lo_que_no_usa_nadie(self):
        from gestor_modelos import actualizar_modelo as am, firmas
        nuevo = self.cache.repo("org/uno", {"b.safetensors": COMPARTIDO}, commit="d" * 40)
        hecho = {"id": "t", "tipo": "actualizar_modelo", "estado": "completado",
                 "meta": {"modelo_id": "m", "anterior_final": {"ruta": self.uno, "revision": COMMIT}}}
        pedido = {"version_contrato": 1, "modelo_id": "m"}
        with mock.patch.object(am.trabajos, "listar", return_value=[hecho]), \
                mock.patch.object(am.trabajos, "actualizar"), mock.patch.object(firmas, "verificar", return_value=None), \
                mock.patch.object(am, "_en_uso", return_value=False):
            huella = am.borrar_anterior(pedido)["confirmacion"]["huella"]
            r = am.borrar_anterior({**pedido, "confirmacion": {"confirmado": True, "huella": huella}})
        self.assertEqual(r["estado"], "borrado", r)
        self.assertFalse(os.path.exists(self.suyo))
        self.assertEqual(self.leer(os.path.join(nuevo, "b.safetensors")), COMPARTIDO)
        self.assertEqual(r["borrado"]["bytes_liberados"], len(SUYO) + len(CONFIG))

    def test_la_revision_anterior_no_se_borra_si_la_abre_el_estudio_de_alguna_biblioteca(self):
        from gestor_modelos import actualizar_modelo as am, firmas
        self.cache.repo("org/uno", {"b.safetensors": COMPARTIDO}, commit="d" * 40)
        anterior = os.path.join(self.raiz, "anterior")
        os.makedirs(anterior)
        hecho = {"id": "t", "tipo": "actualizar_modelo", "estado": "completado",
                 "meta": {"modelo_id": "m", "anterior_final": {"ruta": self.uno, "revision": COMMIT}}}
        declaradas = [(anterior, None)]
        propio, comun = self.cache.blob("org/uno", SUYO), self.cache.blob("org/uno", COMPARTIDO)
        with mock.patch.object(am.trabajos, "listar", return_value=[hecho]), \
                mock.patch.object(firmas, "verificar", return_value=None), \
                mock.patch.object(am, "_en_uso", return_value=False), \
                mock.patch.object(bibliotecas, "_declaradas", lambda: iter(declaradas)):
            pedir = lambda: am.borrar_anterior({"version_contrato": 1, "modelo_id": "m"}, ejecutar_borrado=False)   # noqa: E731
            codigo = lambda: (pedir()["error"] or {}).get("codigo")   # noqa: E731
            self.assertEqual(codigo(), "confirmacion")
            for imagen in (self.imagen, os.path.join(anterior, "imagen")):
                for destino, esperado in ((propio, "en_uso"), (os.path.join(self.uno, "b.safetensors"), "en_uso"),
                                          (comun, "confirmacion")):   # este blob también es de la revisión nueva
                    with self.subTest(imagen=imagen, destino=destino):
                        enlace = os.path.join(imagen, "vae", "huggingface", "v.safetensors")
                        os.makedirs(os.path.dirname(enlace), exist_ok=True)
                        os.symlink(destino, enlace)
                        self.assertEqual(codigo(), esperado)
                        os.unlink(enlace)
            declaradas[:] = [("/Volumes/DiscoQueNoEsta/AI", None)]
            r = pedir()
            self.assertEqual(r["error"]["codigo"], "en_uso")
            self.assertIn("conectado", r["error"]["mensaje"])

    def test_descartar_un_componente_quita_lo_suyo_y_respeta_lo_demas(self):
        from gestor_modelos import aprovision_pesos
        pin = {"origen": "hf", "repo": "org/uno", "revision": COMMIT,
               "archivos": [{"ruta": n} for n in ("a.safetensors", "b.safetensors", "config.json")]}
        with mock.patch.object(aprovision_pesos, "validar", lambda p: p), \
                mock.patch.object(aprovision_pesos, "_instantanea", return_value=self.uno):
            aprovision_pesos._descartar(pin, {"previos": {"config.json"}})
        self.assertFalse(os.path.exists(self.suyo))
        self.assertTrue(os.path.exists(self.compartido) and os.path.exists(os.path.join(self.uno, "config.json")))

    def test_la_base_de_una_lora_en_el_almacen_comun_esta_intacta(self):
        from gestor_modelos import entrenamiento_lora_base as base
        manifiesto = {"archivos": [{"ruta": "a.safetensors", "tam": len(SUYO)}, {"ruta": "config.json", "tam": len(CONFIG)}]}
        self.assertTrue(base._snapshot_intacto(self.uno, manifiesto))
        os.unlink(os.path.join(self.uno, "a.safetensors"))
        os.symlink(self.nuevo(SUYO), os.path.join(self.uno, "a.safetensors"))
        self.assertFalse(base._snapshot_intacto(self.uno, manifiesto))

    def test_el_progreso_de_una_descarga_cuenta_lo_que_ya_estaba_en_el_almacen_comun(self):
        from gestor_modelos import hf
        self.assertEqual(hf.bytes_descargados(self.cache.hub, "org/uno"), len(SUYO) + len(COMPARTIDO) + len(CONFIG))

    def test_volver_a_bajar_un_blob_danado_no_estropea_el_de_otro_repositorio(self):
        from gestor_modelos import rangos
        oid = "2" * 40   # un archivo que se pide por su oid de git y cuyo contenido no es el suyo
        blob = os.path.join(self.repo_uno, "blobs", oid)
        os.rename(self.cache.blob("org/uno", COMPARTIDO), blob)
        with mock.patch.object(rangos.util, "leer_json", side_effect=InterruptedError), self.assertRaises(InterruptedError):
            rangos.descargar_archivo("org/uno", COMMIT, "b.safetensors", None, len(COMPARTIDO), self.cache.hub, None, None,
                                     git_oid=oid)
        self.assertFalse(os.path.lexists(blob))
        self.assertEqual(self.leer(os.path.join(self.dos, "m.safetensors")), COMPARTIDO)

    def test_mtplx_acepta_su_configuracion_en_el_almacen_comun(self):
        from gestor_modelos import lanzador_mtplx
        instantanea = self.cache.repo("org/mtplx", {"config.json": CONFIG * 9})
        repo = self.cache.carpeta("org/mtplx")
        self.assertEqual(lanzador_mtplx.resolver_ruta_modelo(repo), instantanea)
        os.unlink(os.path.join(instantanea, "config.json"))
        os.symlink(self.nuevo(CONFIG), os.path.join(instantanea, "config.json"))
        with self.assertRaises(ValueError):
            lanzador_mtplx.resolver_ruta_modelo(repo)

    def test_un_recurso_enlazado_en_la_biblioteca_dice_de_que_repositorio_es(self):
        from gestor_modelos import generar
        recurso = {"enlazado": False, "carpeta": "vae", "archivo": "a.safetensors", "repo": "org/uno", "revision": COMMIT,
                   "ruta_real": os.path.join(self.uno, "a.safetensors")}
        generar._enlazar_cache(recurso)
        enlace = os.path.join(self.imagen, "vae", "huggingface", "a.safetensors")
        self.assertEqual(os.readlink(enlace), self.cache.blob("org/uno", SUYO))
        self.assertEqual(cache_hf.repo_de(enlace), "org/uno")

    def test_un_archivo_de_la_cache_no_se_puede_importar_ni_por_su_enlace(self):
        from gestor_modelos import identificar
        with mock.patch.object(identificar, "raices", return_value=[self.raiz]):
            for ruta in (os.path.join(self.uno, "a.safetensors"), self.cache.blob("org/uno", SUYO), self.suyo):
                with self.assertRaises(identificar.ErrorEntrada, msg=ruta):   # importar puede mover el original
                    identificar.validar_ruta(ruta)

    def test_el_disco_se_mide_sobre_el_archivo_real(self):
        from gestor_modelos import disco
        with mock.patch.object(disco, "LECTURA", 200):   # umbral de 800 bytes
            self.assertEqual({os.path.realpath(r) for r in disco._candidatos(self.cache.hub)}, {self.suyo, self.compartido})

    def test_el_sha256_de_un_trabajo_se_calcula_y_no_sale_del_nombre(self):
        from gestor_modelos import trabajos
        with mock.patch.object(rutas, "estado", lambda n: os.path.join(self.raiz, n)):
            self.assertEqual(trabajos._sha_en_cache(self.cache.blob("org/uno", SUYO), calcular=True), sha256(SUYO))


if __name__ == "__main__":
    unittest.main()
