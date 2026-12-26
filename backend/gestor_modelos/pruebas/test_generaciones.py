"""Galería de generaciones, con borrado a la papelera y restauración. Todo en una carpeta temporal que la prueba crea dentro del
aislamiento de pruebas (las generaciones y la papelera de prueba están en el mismo volumen, como las reales). Nunca toca las
generaciones ni la papelera reales."""
from __future__ import annotations

import base64
import datetime
import io
import json
import os
import secrets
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
from gestor_modelos import almacenamiento_config, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
PRUEBAS_NVME = rutas.NVME_PRUEBAS


def escribir(ruta: str, datos) -> None:
    with open(ruta, "wb" if isinstance(datos, bytes) else "w") as f:
        f.write(datos if isinstance(datos, (bytes, str)) else json.dumps(datos))


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # La raíz y la biblioteca temporal viven bajo el aislamiento de pruebas (BRIDA_TMP), no bajo el volumen
        # de modelos: la prueba corre igual con o sin él montado.
        os.makedirs(PRUEBAS_NVME, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="gestor-b27-", dir=PRUEBAS_NVME)
        nvme_prueba = os.path.join(raiz, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_generaciones", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env={**os.environ, "GESTOR_PRUEBA": raiz, "GESTOR_TEST_INTERNO": "1",
                                    "GESTOR_PRUEBA_RAIZ": nvme_prueba, "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(raiz, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestGaleria(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import firmas, generaciones, operaciones, rutas, trabajos
        if not rutas.aislado() or not os.environ["GESTOR_PRUEBA"].startswith(PRUEBAS_NVME + os.sep):
            raise AssertionError("prueba sin GESTOR_PRUEBA dentro del aislamiento de pruebas")
        self.g, self.rutas, self.tm, self.op, self.firmas = generaciones, rutas, trabajos, operaciones, firmas
        self.raiz = tempfile.mkdtemp(prefix="caso-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.gen = os.path.join(self.raiz, "generaciones")
        self.papelera = os.path.join(self.raiz, "papelera")
        os.makedirs(self.gen)
        os.makedirs(self.papelera)
        for objetivo, nombre, valor in ((rutas, "GENERACIONES", self.gen),
                                        (generaciones, "_papelera", lambda: self.papelera),
                                        (generaciones, "_raiz_papelera", lambda: self.papelera)):
            p = mock.patch.object(objetivo, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        for ruta in (operaciones._ruta(), rutas.estado(firmas.ESTADO), rutas.estado(firmas.NONCES)):
            if os.path.exists(ruta):
                os.unlink(ruta)
        for t in trabajos.listar():
            os.unlink(trabajos._ruta(t["id"]))

    # ── Datos de prueba ──
    def crear(self, tipo="imagen", fecha="2026-11-25", jid=None, *, salidas=(("salida.png", "image/png"),),
              modelo=None, loras=(), entradas=(), prompt="un faro al atardecer", terminada="2026-11-25 10:00:00",
              registrar=True, benchmark=False, previa=None):
        if jid is None:
            jid = self.tm.registrar("generar", {"benchmark_multimedia": True} if benchmark else {})["id"] \
                if registrar else secrets.token_hex(4)
            if registrar:
                self.tm.actualizar(jid, estado="completado")
        carpeta = os.path.join(self.gen, tipo, fecha, jid)
        os.makedirs(carpeta)
        sal = []
        for nombre, mime in salidas:
            ruta = os.path.join(carpeta, nombre)
            escribir(ruta, b"\x89PNG" + secrets.token_bytes(32))
            sal.append({"ruta": ruta, "mime": mime, "bytes": 36, "sha256": "0" * 64})
        if previa:
            os.makedirs(os.path.join(carpeta, "previas"))
            escribir(os.path.join(carpeta, "previas", previa), b"\xff\xd8\xff")
        receta = {"version_contrato": 1, "tipo": tipo, "modo": "txt2img", "motor_id": "comfyui",
                  "plantilla": {"id": "sdxl-txt2img", "version": 1, "sha256": "a" * 64}, "modelo": modelo,
                  "prompt": prompt, "negativo": "borroso", "parametros": {"pasos": 6}, "loras": list(loras),
                  "entradas": list(entradas), "contenido_adultos": True, "salidas": sal,
                  "metricas": {"tipo": tipo, "duracion_s": 9.0}, "duracion_s": 9.1, "motor_version": "v0.46.0"}
        if terminada:
            receta["terminada"] = terminada
        escribir(os.path.join(carpeta, "receta.json"), receta)
        return jid, carpeta

    def listar(self, **c):
        sal = self.g.listar({"version_contrato": 1, **c})
        self.assertIsNone(sal["error"], sal["error"])
        return sal

    def confirmar(self, verbo, datos, prep, firma=None):
        conf = {"confirmado": True, "huella": prep["confirmacion"]["huella"], **({"firma": firma} if firma else {})}
        return verbo({"version_contrato": 1, **datos, "confirmacion": conf})

    # ── listar ──
    def test_lista_solo_lo_guardado_sin_textos_y_con_procedencia(self):
        modelo = {"id": "checkpoints/sdxl/Modelo.safetensors", "sha256": "b" * 64, "familia": "sdxl", "base": "SDXL",
                  "revision": None, "bytes": 10}
        lora = {"id": "loras/estilo/Faro_v2.safetensors", "sha256": "c" * 64, "nombre": "Faros", "peso_modelo": 0.7,
                "peso_clip": 1.0, "bytes": 5}
        a, _ = self.crear(modelo=modelo, loras=[lora])
        v, _ = self.crear("video", salidas=(("salida.mp4", "video/mp4"),), previa="primer-fotograma.jpg")
        self.crear("audio_voz", salidas=(("salida.wav", "audio/wav"),), registrar=False)
        sin, _ = self.crear(salidas=(), terminada=None)                     # fallida: sin salidas
        os.makedirs(os.path.join(self.gen, ".efimeras", "abcdef12"))        # nunca de la galería
        os.makedirs(os.path.join(self.gen, "entradas", "abcdef13"))
        fuera = os.path.join(self.raiz, "fuera", "abcdef14")
        os.makedirs(fuera)
        escribir(os.path.join(fuera, "receta.json"), "{}")
        os.symlink(fuera, os.path.join(self.gen, "imagen", "2026-11-25", "abcdef14"))
        sal = self.listar()
        self.assertEqual(sal["total"], 3)
        self.assertNotIn(sin, [e["job_id"] for e in sal["elementos"]])
        self.assertEqual(self.listar(incluir_sin_salida=True)["total"], 4)
        e = next(x for x in sal["elementos"] if x["job_id"] == a)
        for k in ("prompt", "negativo", "letra", "instrucciones", "texto_referencia", "salidas", "metricas"):
            self.assertNotIn(k, e["receta"])
        self.assertEqual((e["textos"], e["textos_disponibles"]), (None, ["prompt", "negativo"]))
        self.assertNotIn("un faro al atardecer", json.dumps(sal, ensure_ascii=False))
        self.assertEqual(e["metricas"]["duracion_s"], 9.0)
        self.assertTrue(e["salidas"][0]["existe"] and e["miniatura"]["ruta"].endswith("salida.png"))
        self.assertEqual(e["procedencia"]["modelo"]["fuente"], "local")
        self.assertEqual(len(e["procedencia"]["loras"]), 1)
        self.assertEqual(e["loras"][0]["peso_modelo"], 0.7)
        video = next(x for x in sal["elementos"] if x["job_id"] == v)
        self.assertTrue(video["miniatura"]["ruta"].endswith("previas/primer-fotograma.jpg"))
        audio = next(x for x in sal["elementos"] if x["tipo"] == "audio_voz")
        self.assertEqual((audio["miniatura"], audio["estado"]), (None, "completado"))   # sin registro: por la receta
        self.assertEqual(sal["facetas"]["tipos"], {"imagen": 1, "video": 1, "audio_voz": 1})
        # Una receta guardada con las rutas aún en `.efimeras` (antes del arreglo de `generar guardar`) se resuelve por
        # el nombre dentro de su carpeta, nunca fuera.
        viejo, carpeta_vieja = self.crear()
        ruta_receta = os.path.join(carpeta_vieja, "receta.json")
        with open(ruta_receta) as f:
            receta = json.load(f)
        receta["salidas"][0]["ruta"] = os.path.join(self.gen, ".efimeras", viejo, "salida.png")
        escribir(ruta_receta, receta)
        e = self.listar(job_id=viejo)["elementos"][0]
        self.assertEqual((e["salidas"][0]["ruta"], e["salidas"][0]["existe"]), (os.path.join(carpeta_vieja, "salida.png"), True))
        self.assertEqual(sal["facetas"]["loras"], [{"id": lora["id"], "nombre": "Faros", "n": 1}])
        ficha = self.listar(job_id=a, textos=True)["elementos"][0]
        self.assertEqual(ficha["textos"], {"prompt": "un faro al atardecer", "negativo": "borroso"})
        self.assertEqual(self.g.listar({"version_contrato": 1, "textos": True})["error"]["codigo"], "entrada")

    def test_conserva_origen_explicito_y_deriva_el_de_salidas_guardadas(self):
        ruta_continuacion = os.path.join(self.gen, "entradas", "continuacion", "imagen.png")
        ruta_guardada = os.path.join(self.gen, "imagen", "2026-11-25", "87654321", "salida.png")
        jid, _ = self.crear("video", salidas=(("salida.mp4", "video/mp4"),), entradas=[
            {"rol": "imagen", "ruta": ruta_continuacion, "origen_job_id": "616a4c12"},
            {"rol": "imagen_final", "ruta": ruta_guardada},
        ])

        entradas = self.listar(job_id=jid)["elementos"][0]["receta"]["entradas"]
        self.assertEqual([e["origen_job_id"] for e in entradas], ["616a4c12", "87654321"])

    def test_filtros_y_paginacion_sin_duplicados(self):
        modelo = {"id": "checkpoints/sdxl/Modelo.safetensors", "sha256": "b" * 64, "familia": "sdxl"}
        lora = {"id": "loras/estilo/Faro_v2.safetensors", "sha256": "c" * 64, "nombre": "Faros"}
        ids = []
        for i in range(9):
            jid, _ = self.crear(fecha=f"2026-11-{20 + i % 3}", modelo=modelo if i % 2 else None,
                                loras=[lora] if i % 3 == 0 else [], terminada=f"2026-11-2{i % 3} 10:00:0{i}",
                                benchmark=i == 4)
            ids.append(jid)
        self.crear("musica", salidas=(("salida.wav", "audio/wav"),))
        self.assertEqual(self.listar(tipo="musica")["total"], 1)
        self.assertEqual(self.listar(tipo=["imagen", "musica"])["total"], 10)
        self.assertEqual(self.listar(modelo="Modelo.safetensors")["total"], 4)
        self.assertEqual(self.listar(modelo="b" * 64)["total"], 4)
        self.assertEqual(self.listar(lora="Faro_v2.safetensors")["total"], 3)
        self.assertEqual(self.listar(lora="Faros")["total"], 3)
        self.assertEqual(self.listar(desde="2026-11-21", hasta="2026-11-21")["total"], 3)
        self.assertEqual(self.listar(benchmark=True)["total"], 1)
        self.assertEqual(self.listar(benchmark=False)["total"], 9)
        for orden in ("reciente", "antigua"):
            vistos, cursor = [], None
            while True:
                pagina = self.listar(limite=4, orden=orden, **({"cursor": cursor} if cursor else {}))
                vistos += [e["job_id"] for e in pagina["elementos"]]
                cursor = pagina["siguiente_cursor"]
                if not cursor:
                    break
            self.assertEqual((len(vistos), len(set(vistos))), (10, 10), orden)
        for malo in ({"tipo": "pdf"}, {"desde": "25/11/2026"}, {"limite": 0}, {"cursor": "1.5:abcdef12"},
                     {"benchmark": "sí"}, {"otro": 1}, {"ambito": "todo"}):
            self.assertEqual(self.g.listar({"version_contrato": 1, **malo})["error"]["codigo"], "entrada", malo)

    # ── borrar y restaurar ──
    def test_borrar_a_la_papelera_y_restaurar(self):
        a, carpeta_a = self.crear()
        b, _ = self.crear("musica", salidas=(("salida.wav", "audio/wav"),))
        hija, _ = self.crear(entradas=[{"rol": "imagen", "ruta": os.path.join(carpeta_a, "salida.png")}])
        prep = self.g.borrar({"version_contrato": 1, "job_ids": [a, b, "fedcba98"]})
        self.assertEqual(prep["estado"], "preparado")
        self.assertEqual(sorted(e["id"] for e in prep["elementos"]), sorted([a, b]))
        self.assertEqual(prep["bloqueados"][0]["id"], "fedcba98")
        self.assertTrue(any("1 generación guardada la usa como entrada" in x for x in prep["efectos"]))
        self.assertNotIn("ruta", prep["elementos"][0])
        mala = self.g.borrar({"version_contrato": 1, "job_ids": [a, b],
                              "confirmacion": {"confirmado": True, "huella": "sha256:otra"}})
        self.assertEqual(mala["error"]["codigo"], "confirmacion")
        self.assertTrue(os.path.isdir(carpeta_a))
        sal = self.confirmar(self.g.borrar, {"job_ids": [a, b, "fedcba98"]}, prep)
        self.assertEqual((sal["estado"], sorted(sal["borrados"]), sal["restaurable"]), ("completado", sorted([a, b]), True))
        self.assertFalse(os.path.exists(carpeta_a))
        self.assertEqual(sorted(os.listdir(self.papelera)),
                         sorted([f"generación imagen 2026-11-25 {a}", f"generación musica 2026-11-25 {b}"]))
        self.assertEqual([e["job_id"] for e in self.listar()["elementos"]], [hija])
        self.assertEqual(self.tm.leer(a)["meta"]["borrada_operacion"], sal["operacion_id"])
        pap = self.listar(ambito="papelera")
        self.assertEqual(pap["total"], 2)
        ea = next(e for e in pap["elementos"] if e["job_id"] == a)
        self.assertTrue(ea["salidas"][0]["existe"] and ea["salidas"][0]["ruta"].startswith(self.papelera))
        self.assertEqual((ea["papelera"]["operacion_id"], ea["papelera"]["restaurable"]), (sal["operacion_id"], True))
        hist = [x for x in self.op.historial()["entradas"] if x["fuente"] == "generaciones"]
        self.assertEqual(hist[0]["tipo"], "generacion")
        self.assertEqual(hist[0]["reversible"]["verbo"], "generaciones restaurar")
        self.assertEqual(hist[0]["reversible"]["entrada"], {"version_contrato": 1, "operacion_id": sal["operacion_id"]})
        # Restaurar solo una por job_ids; la otra, por la operación.
        rp = self.g.restaurar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(([e["id"] for e in rp["elementos"]], rp["estado"]), ([a], "preparado"))
        r = self.confirmar(self.g.restaurar, {"job_ids": [a]}, rp)
        self.assertEqual((r["estado"], r["restaurados"]), ("completado", [a]))
        self.assertTrue(os.path.isfile(os.path.join(carpeta_a, "salida.png")))
        self.assertNotIn("borrada", self.tm.leer(a)["meta"])
        self.assertEqual(self.listar(ambito="papelera")["total"], 1)
        rp2 = self.g.restaurar({"version_contrato": 1, "operacion_id": sal["operacion_id"]})
        self.assertEqual([e["id"] for e in rp2["elementos"]], [b])
        self.assertEqual(self.confirmar(self.g.restaurar, {"operacion_id": sal["operacion_id"]}, rp2)["restaurados"], [b])
        self.assertEqual(self.listar()["total"], 3)
        hist = [x for x in self.op.historial()["entradas"] if x["fuente"] == "generaciones"]
        self.assertIsNone(hist[0]["reversible"])
        self.assertEqual(self.g.restaurar({"version_contrato": 1, "job_ids": [a]})["error"]["codigo"], "nada")

    def test_bloqueos_huella_ligada_al_disco_y_sin_papelera(self):
        from gestor_modelos import procesos
        a, carpeta_a = self.crear()
        viva = self.tm.registrar("generar", {"receta": {"entradas": [
            {"rol": "imagen", "ruta": os.path.join(carpeta_a, "salida.png")}]}})["id"]
        prep = self.g.borrar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(prep["estado"], "no_disponible")
        self.assertIn(viva, prep["bloqueados"][0]["motivo"])                 # la usa una generación en curso
        self.tm.actualizar(viva, estado="completado")
        en_curso = self.tm.registrar("generar", {}, pid=os.getpid(), inicio=procesos.inicio(os.getpid()))["id"]
        self.tm.actualizar(en_curso, estado="en_curso")
        os.makedirs(os.path.join(self.gen, "imagen", "2026-11-25", en_curso))
        escribir(os.path.join(self.gen, "imagen", "2026-11-25", en_curso, "receta.json"), {"tipo": "imagen"})
        self.assertIn("sigue en curso",
                      self.g.borrar({"version_contrato": 1, "job_ids": [en_curso]})["bloqueados"][0]["motivo"])
        # La huella va ligada a la carpeta en disco: si se sustituye, la confirmación anterior ya no vale.
        prep = self.g.borrar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(prep["estado"], "preparado")
        copia = carpeta_a + ".copia"
        shutil.copytree(carpeta_a, copia)
        shutil.rmtree(carpeta_a)
        os.rename(copia, carpeta_a)
        self.assertEqual(self.confirmar(self.g.borrar, {"job_ids": [a]}, prep)["error"]["codigo"], "confirmacion")
        self.assertTrue(os.path.isdir(carpeta_a))
        # Sin papelera no se borra nada (nunca de forma definitiva).
        with mock.patch.object(self.g, "_papelera_disponible", lambda: False):
            sin = self.g.borrar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual((sin["estado"], sin["error"]["codigo"]), ("no_disponible", "papelera"))
        # Restaurar no pisa una carpeta que vuelva a existir.
        prep = self.g.borrar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(self.confirmar(self.g.borrar, {"job_ids": [a]}, prep)["estado"], "completado")
        os.makedirs(carpeta_a)
        rp = self.g.restaurar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(rp["no_restaurables"][0]["motivo"], "su carpeta original está ocupada")
        shutil.rmtree(carpeta_a)
        fuera = os.path.join(self.raiz, "fuera-de-la-papelera")
        os.rename(os.path.join(self.papelera, f"generación imagen 2026-11-25 {a}"), fuera)
        os.makedirs(os.path.join(self.papelera, "otra"))
        with open(self.op._ruta(), encoding="utf-8") as f:
            filas = f.read()
        filas = filas.replace(self.papelera + "/generación imagen 2026-11-25 " + a, fuera)
        escribir(self.op._ruta(), filas)
        self.assertEqual(self.g.restaurar({"version_contrato": 1, "job_ids": [a]})["no_restaurables"][0]["motivo"],
                         f"no está en la papelera {almacenamiento_config.nombre_visible('de')}")
        self.assertEqual(self.listar(ambito="papelera")["total"], 0)
        for malo in ({"job_ids": []}, {"job_ids": ["../x"]}, {"job_ids": [a, a]}, {"job_ids": [a], "otro": 1}):
            self.assertEqual(self.g.borrar({"version_contrato": 1, **malo})["error"]["codigo"], "entrada", malo)
        self.assertEqual(self.g.restaurar({"version_contrato": 1})["error"]["codigo"], "entrada")

    def test_con_clave_de_brida_borrar_y_restaurar_exigen_firma(self):
        priv = os.path.join(self.raiz, "clave.pem")
        subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", priv],
                       check=True, capture_output=True)
        der = subprocess.run(["/usr/bin/openssl", "ec", "-in", priv, "-pubout", "-outform", "DER"],
                             check=True, capture_output=True).stdout
        self.assertIsNone(self.firmas.registrar({"version_contrato": 1, "clave_publica": base64.b64encode(der).decode()})["error"])

        def firma(accion, huella):
            fecha = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            nonce = secrets.token_urlsafe(18)
            m = os.path.join(self.raiz, "m")
            escribir(m, self.firmas.mensaje((accion, huella), fecha, nonce, "brida-confirmacion:v1"))
            sig = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", priv, m], check=True,
                                 capture_output=True).stdout
            return {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce,
                    "valor": base64.b64encode(sig).decode()}

        self.exigir_firma()
        a, carpeta_a = self.crear()
        prep = self.g.borrar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(self.confirmar(self.g.borrar, {"job_ids": [a]}, prep)["error"]["codigo"], "firma")
        h = prep["confirmacion"]["huella"]
        self.assertEqual(self.confirmar(self.g.borrar, {"job_ids": [a]}, prep,
                                        firma("generaciones.restaurar", h))["error"]["codigo"], "firma")
        self.assertTrue(os.path.isdir(carpeta_a))
        self.assertEqual(self.confirmar(self.g.borrar, {"job_ids": [a]}, prep, firma("generaciones.borrar", h))["estado"],
                         "completado")
        rp = self.g.restaurar({"version_contrato": 1, "job_ids": [a]})
        self.assertEqual(self.confirmar(self.g.restaurar, {"job_ids": [a]}, rp)["error"]["codigo"], "firma")
        r = self.confirmar(self.g.restaurar, {"job_ids": [a]}, rp, firma("generaciones.restaurar", rp["confirmacion"]["huella"]))
        self.assertEqual(r["restaurados"], [a])

    def test_despacho_por_app_api(self):
        from gestor_modelos import app_api
        self.crear()
        sal = app_api.despachar(["generaciones", "listar", "--json-stdin"], io.StringIO('{"version_contrato": 1}'))
        self.assertEqual((sal["total"], sal["error"]), (1, None))
        claves = {"version_contrato", "ambito", "elementos", "total", "siguiente_cursor", "facetas",
                  "papelera_disponible", "red", "lee_llavero", "error"}
        self.assertEqual(set(sal), claves)
        self.assertEqual(set(self.g.borrar({"version_contrato": 1, "job_ids": ["abcdef12"]})),
                         {"version_contrato", "estado", "operacion_id", "elementos", "bloqueados", "no_restaurables",
                          "bytes", "efectos", "confirmacion", "borrados", "restaurados", "fallos", "restaurable", "red",
                          "lee_llavero", "error"})
        self.assertIn("generaciones.borrar", self.firmas.ACCIONES)
        self.assertIn("generaciones.restaurar", self.firmas.ACCIONES)


if __name__ == "__main__":
    unittest.main()
