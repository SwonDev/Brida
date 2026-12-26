"""oMLX por `motor instalar` (rueda cp312, versión fijada), loopback y caché KV en SSD bajo la raíz
configurable."""
from __future__ import annotations

import json
import os
import stat
import subprocess
import unittest
from unittest import mock

from gestor_modelos import adaptador_omlx, humo_motores, instalar_motor, motores, motores_entorno, rutas, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

RUEDA = "omlx-0.8.4-cp312-cp312-macosx_15_0_universal2.whl"
SHA = "0f1e350de597ce0d9948003d95cd3cec1f3bc38e85c6ec7b9991ca4b51b96ae6"


def _uv_real():
    """Ruta del uv del entorno de la prueba, o None si no lo hay.

    Las dos pruebas de la caché de uv necesitan el binario real: comprueban dónde escribe su caché,
    así que un doble no las demuestra. Si el entorno de la prueba no trae uv, `motores._uv` lanza
    SinMotor y las pruebas se omiten con su motivo en vez de fallar.
    """
    try:
        return motores._uv()
    except motores.SinMotor:
        return None


class TestR405Omlx(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        # El registro y las fases de `motor instalar` comprueban que el volumen esté montado; aquí se
        # prueba el registro del motor, no la identidad del montaje: se dobla solo esa condición.
        parche = parches_motores.parchear(motores, "nvme_montado", lambda: True)
        parche.start()
        self.addCleanup(parche.stop)
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "r4-05")
        os.makedirs(self.base, exist_ok=True)
        # HOME aislado bajo el sandbox: ninguna prueba de este archivo lee ni escribe el HOME real. Con él, las
        # cachés que `motor instalar` debe respetar (uv, pip, HF, torch) existen con una sonda sintética, para que
        # la comprobación de «no escribir en el HOME» tenga algo que vigilar.
        self.hogar = os.path.join(self.base, "hogar")
        for relativa in (".cache/uv", ".cache/pip", ".cache/huggingface",
                         "Library/Caches/uv", "Library/Caches/pip", "Library/Caches/huggingface",
                         "Library/Caches/torch"):
            carpeta = os.path.join(self.hogar, relativa)
            os.makedirs(carpeta, exist_ok=True)
            with open(os.path.join(carpeta, "sonda.bin"), "w", encoding="utf-8") as f:
                f.write("sonda")
        self.assertTrue(os.path.realpath(self.hogar).startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"]) + os.sep))
        parche_hogar = mock.patch.dict(os.environ, {"HOME": self.hogar})
        parche_hogar.start()
        self.addCleanup(parche_hogar.stop)

    def test_registro_rueda_cp312_con_version_fijada_y_humo_sin_modelo(self):
        entrada = motores.registro()["omlx"]
        self.assertEqual(entrada["gestion"], "registro")
        self.assertEqual(entrada["clase"], "runtime_dedicado")
        self.assertEqual(entrada["carpeta"], "omlx-registro")
        self.assertEqual(entrada["binario"], ".venv/bin/omlx")
        self.assertEqual(entrada["binario_legado"], "~/AI/runtimes/omlx/actual/bin/omlx")
        self.assertNotIn("actualizador", entrada)
        self.assertEqual(entrada["licencia"], "Apache-2.0")
        origen = entrada["origen"]
        self.assertEqual(origen["tipo"], "github-release")
        self.assertEqual(origen["repo"], "jundot/omlx")
        self.assertEqual(origen["formato"], "rueda")
        # `ultima_verificada` es la semilla del canal (una estable cualquiera), no un pin: oMLX sigue el canal móvil
        # y no puede declararse congelado sin motivo técnico documentado.
        self.assertRegex(origen["ultima_verificada"], motores.VERSION_ESTABLE.pattern)
        self.assertNotIn("congelada", origen)
        self.assertIsNone(motores.congelada(origen))
        self.assertEqual(motores.version_verificada("omlx"), origen["ultima_verificada"])
        self.assertEqual(origen["verificacion"], "digest")
        import re
        self.assertTrue(re.fullmatch(origen["asset"], RUEDA))
        self.assertFalse(re.fullmatch(origen["asset"], "oMLX-0.8.4-macos26-27.dmg"))
        self.assertEqual(entrada["humo"], "omlx")
        self.assertIn("omlx", humo_motores.SIN_MODELO)

    def test_carpeta_propia_convive_con_el_arbol_legado(self):
        legado = os.path.join(rutas.RUNTIMES_DEDICADOS, "omlx-0.8.4")
        os.makedirs(legado, exist_ok=True)
        enlace = os.path.join(rutas.RUNTIMES_DEDICADOS, "omlx")
        if not os.path.lexists(enlace):
            os.symlink(legado, enlace)
        self.assertTrue(os.path.islink(enlace))
        self.assertEqual(motores.carpeta("omlx"), os.path.join(rutas.RUNTIMES_DEDICADOS, "omlx-registro"))
        self.assertTrue(motores.en_nvme("omlx"))
        self.assertTrue(motores.instalable("omlx"))

    def test_binario_del_registro_es_el_de_su_carpeta_y_solo_si_existe(self):
        carpeta = motores.carpeta("omlx")
        entrada = json.loads(json.dumps(motores.registro()["omlx"]))
        entrada["binario_legado"] = os.path.join(self.base, "sin-arbol-legado")
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}):
            self.assertIsNone(motores.binario("omlx"))      # sin «actual» ni legado no hay binario
            os.makedirs(os.path.join(carpeta, "0.8.4", ".venv", "bin"), exist_ok=True)
            vivo = os.path.join(carpeta, "0.8.4", ".venv", "bin", "omlx")
            with open(vivo, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(vivo, os.stat(vivo).st_mode | stat.S_IXUSR)
            if not os.path.lexists(os.path.join(carpeta, "actual")):
                os.symlink("0.8.4", os.path.join(carpeta, "actual"))
            self.assertEqual(motores.binario("omlx"),
                             os.path.join(carpeta, "actual", ".venv", "bin", "omlx"))

    def test_destino_b9_es_la_carpeta_del_registro_aunque_omlx_sea_un_enlace_legado(self):
        import types
        raiz = os.path.join(self.base, "nvme")
        os.makedirs(os.path.join(raiz, "runtimes"), exist_ok=True)
        falso = types.SimpleNamespace(NVME=raiz, RUNTIMES_DEDICADOS=os.path.join(raiz, "runtimes"),
                                      RUNTIMES=os.path.join(self.base, "home-runtimes"))
        with parches_motores.parchear(motores, "en_nvme", lambda ident: True), \
                parches_motores.parchear(motores, "carpeta",
                                  lambda ident: os.path.join(raiz, "runtimes", "omlx-registro")):
            destino = instalar_motor._destino_canonico("omlx", falso)
        self.assertEqual(destino, os.path.join(raiz, "runtimes", "omlx-registro"))

    def test_canal_ofrece_la_ultima_estable_con_digest_y_no_la_semilla(self):
        """El comportamiento del canal, sin un número de versión concreto: con una estable más nueva que la verificada,
        la ofrece (listado de releases, no la etiqueta exacta de la semilla), con su digest y marcada como del canal."""
        semilla = motores.registro()["omlx"]["origen"]["ultima_verificada"]
        nueva = semilla.rsplit(".", 1)[0] + "." + str(int(semilla.rsplit(".", 1)[1]) + 1)
        rueda = RUEDA.replace(semilla, nueva)
        vistos = []

        def falso(url):
            vistos.append(url)
            assert "/releases?per_page=" in url, url
            return [{"tag_name": f"v{nueva}", "draft": False, "prerelease": False, "assets": [
                {"name": rueda, "digest": f"sha256:{SHA}", "size": 41586783,
                 "browser_download_url": f"https://github.com/jundot/omlx/releases/download/v{nueva}/{rueda}"}]}]

        with parches_motores.parchear(motores, "_get_json", falso):
            info = motores.ultima_version("omlx")
        self.assertEqual(info["version"], nueva)
        self.assertEqual(info["canal"], motores.CANAL_VERIFICADA)
        self.assertEqual(info["verificada"], semilla)
        self.assertEqual(info["sha256"], SHA)
        self.assertEqual(info["asset"], rueda)
        self.assertEqual(len(vistos), 1)

    def test_congelada_pide_la_release_exacta_y_jamas_ofrece_otra(self):
        """Un pin deliberado (`origen.congelada` con motivo) se respeta: consulta solo la etiqueta fijada."""
        vistos = []
        entrada = json.loads(json.dumps(motores.registro()["omlx"]))
        entrada["origen"]["canal"] = motores.CANAL_CONGELADA
        entrada["origen"]["congelada"] = {"motivo": "prueba: el consumidor está calibrado contra esta versión exacta"}
        fijada = entrada["origen"]["ultima_verificada"]
        entrada["origen"]["version_fijada"] = fijada

        def falso(url):
            vistos.append(url)
            return {"tag_name": f"v{fijada}", "draft": False, "prerelease": False, "assets": [
                {"name": RUEDA.replace("0.8.4", fijada), "digest": f"sha256:{SHA}", "size": 1,
                 "browser_download_url": f"https://github.com/jundot/omlx/releases/download/v{fijada}/x.whl"}]}

        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}), parches_motores.parchear(motores, "_get_json", falso):
            info = motores.ultima_version("omlx")
        self.assertEqual(vistos, [f"https://api.github.com/repos/jundot/omlx/releases/tags/v{fijada}"])
        self.assertEqual(info["version"], fijada)
        self.assertEqual(info["canal"], motores.CANAL_CONGELADA)
        self.assertIn("calibrado", info["motivo"])

    def test_una_version_fijada_no_estable_no_se_instala(self):
        entrada = json.loads(json.dumps(motores.registro()["omlx"]))
        entrada["origen"]["ultima_verificada"] = "0.8.5.dev1"
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}), \
                parches_motores.parchear(motores, "_get_json", lambda url: self.fail("no debe consultar la red")):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("omlx")

    def test_propuesta_b9_solo_admite_la_rueda_y_rechaza_la_app(self):
        entrada = motores.registro()["omlx"]
        self.assertTrue(instalar_motor._omlx_registro(entrada))
        for campo, valor in (("asset", r"^oMLX-0\.[0-9]+-macos26-27\.dmg$"), ("formato", "app"),
                             ("ultima_verificada", None)):
            rota = json.loads(json.dumps(entrada))
            if valor is None:
                rota["origen"].pop(campo)
            else:
                rota["origen"][campo] = valor
            self.assertFalse(instalar_motor._omlx_registro(rota), campo)
            with parches_motores.parchear(motores, "registro", lambda rota=rota: {"omlx": rota}):
                salida = instalar_motor.propuesta("omlx")
            self.assertEqual(salida["estado"], "error")
            self.assertEqual(salida["error"]["codigo"], "entrada")

    def test_entorno_y_orden_solo_loopback_con_cache_en_la_raiz(self):
        entorno = adaptador_omlx.entorno_omlx()
        raiz = os.path.realpath(rutas.OMLX_ROOT)
        self.assertEqual(os.path.realpath(entorno["HOME"]), os.path.join(raiz, "home"))
        self.assertEqual(os.path.realpath(entorno["TMPDIR"]), os.path.join(raiz, "tmp"))
        self.assertEqual(os.path.realpath(entorno["HF_HOME"]), os.path.join(raiz, "hf"))
        orden = adaptador_omlx.comando_omlx("/b/omlx", 28870, base="/b/base", modelos="/b/servir/x",
                                            cache="/b/ssd/x", cache_max="50GB", hot_cache="8GB", guardia_gb=32)
        self.assertEqual(orden[orden.index("--host") + 1], "127.0.0.1")
        self.assertEqual(orden[orden.index("--paged-ssd-cache-dir") + 1], "/b/ssd/x")
        self.assertIn("--headless", orden)
        self.assertNotIn("--api-key", orden)
        with self.assertRaises(ValueError):
            adaptador_omlx.comando_omlx("/b/omlx", 28870, base="/b", modelos="/b", cache="/b", cache_max="50",
                                        hot_cache="8GB")

    def test_sandbox_y_pesos_fuera_de_nvm_equip_se_rechazan(self):
        with self.assertRaises(ValueError):
            adaptador_omlx.entorno_omlx("/tmp/omlx-smoke")
        with self.assertRaises(ValueError):
            adaptador_omlx._modelo_seguro("/etc", None)

    def test_lock_de_rueda_exige_hashes_commits_y_la_rueda_verificada(self):
        motores.comprobar_lock_rueda(
            f"/tmp/{RUEDA} \\\n    --hash=sha256:{SHA}\n"
            "numpy==2.3.5 \\\n    --hash=sha256:" + "a" * 64 + "\n"
            "mlx-lm @ git+https://github.com/ml-explore/mlx-lm@" + "b" * 40 + "\n", SHA)
        for texto in (
            f"/tmp/{RUEDA} \\\n    --hash=sha256:{'c' * 64}\n",                       # otra rueda
            "numpy==2.3.5\n",                                                          # sin hash
            "numpy>=2\n    --hash=sha256:" + "a" * 64 + "\n",                         # rango
            "mlx-lm @ git+https://github.com/ml-explore/mlx-lm@main\n",               # sin commit
            "malo @ https://ejemplo.test/x.whl\n",                                    # URL suelta
        ):
            with self.assertRaises(motores.SinMotor, msg=texto):
                motores.comprobar_lock_rueda(texto, SHA)


    def test_binario_prefiere_el_registro_y_cae_al_legado_si_falta(self):
        carpeta = os.path.join(self.base, "runtimes-fallback", "omlx-registro")
        legado = os.path.join(self.base, "legado-bin", "omlx")
        os.makedirs(os.path.dirname(legado), exist_ok=True)
        with open(legado, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(legado, os.stat(legado).st_mode | stat.S_IXUSR)
        entrada = json.loads(json.dumps(motores.registro()["omlx"]))
        entrada["binario_legado"] = legado
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}), \
                parches_motores.parchear(motores, "carpeta", lambda ident: carpeta):
            self.assertEqual(motores.binario("omlx"), legado)       # sin árbol del registro: manda el legado
            os.makedirs(os.path.join(carpeta, "0.8.4", ".venv", "bin"), exist_ok=True)
            vivo = os.path.join(carpeta, "0.8.4", ".venv", "bin", "omlx")
            with open(vivo, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(vivo, os.stat(vivo).st_mode | stat.S_IXUSR)
            os.symlink("0.8.4", os.path.join(carpeta, "actual"))
            self.assertEqual(motores.binario("omlx"), os.path.join(carpeta, "actual", ".venv", "bin", "omlx"))

    @unittest.skipIf(_uv_real() is None, "sin uv en el entorno de la prueba: el caso exige el uv real")
    def test_fase_b9_fija_uv_pip_y_hf_en_la_raiz_y_no_escribe_en_home(self):
        cache = os.path.join(os.path.realpath(motores.carpeta("omlx")), ".cache")
        foto = _foto_cache(self.hogar)
        with motores.fase_motor("omlx") as fijada:
            self.assertEqual(os.path.realpath(fijada), cache)
            entorno = motores.entorno_instalacion()
            for clave in ("UV_CACHE_DIR", "PIP_CACHE_DIR", "HF_HOME", "HF_HUB_CACHE", "TORCH_HOME",
                          "TMPDIR", "XDG_CACHE_HOME"):
                self.assertTrue(os.path.realpath(entorno[clave]).startswith(cache + os.sep),
                                f"{clave}: {entorno[clave]}")
            dicho = motores._correr([_uv_real(), "cache", "dir"]).strip()
            self.assertEqual(os.path.realpath(dicho), os.path.join(cache, "uv"))
        self.assertEqual(foto, _foto_cache(self.hogar), "una fase de la instalación escribió bajo las cachés del HOME aislado")

    @unittest.skipIf(_uv_real() is None, "sin uv en el entorno de la prueba: el caso exige el uv real")
    def test_uv_sin_la_fase_escribiria_en_el_home(self):
        # uv recibe el HOME aislado: su caché tiene que caer bajo ese HOME y nunca bajo la cuenta real. No se fija la
        # subcarpeta (.cache o Library/Caches): uv elige la que ya existe, y el fixture crea ambas.
        salida = subprocess.run([_uv_real(), "cache", "dir"], capture_output=True, text=True, timeout=30,
                               env={"PATH": "/usr/bin:/bin:/opt/homebrew/bin", "HOME": self.hogar})
        dicho = os.path.realpath(salida.stdout.strip())
        self.assertTrue(dicho.startswith(os.path.realpath(self.hogar) + os.sep), dicho)

    def test_propuesta_y_revalidar_entran_en_la_fase_de_cache(self):
        esperada = os.path.join(os.path.realpath(motores.carpeta("omlx")), ".cache")
        vistos = []

        def fuente(_ident):
            vistos.append(os.path.realpath(motores_entorno._RAIZ_CACHE or ""))
            return {"version": "0.8.4", "asset": RUEDA, "tipo": "github-release",
                    "url": f"https://github.com/jundot/omlx/releases/download/v0.8.4/{RUEDA}",
                    "tam": 1, "sha256": SHA}

        instalar_motor.propuesta("omlx", fuente=fuente)
        self.assertTrue(vistos, "la propuesta no llegó a consultar la fuente")
        self.assertEqual(vistos[-1], esperada)
        vistos.clear()
        instalar_motor._revalidar({"motor": "omlx", "url_artefacto":
                                   f"https://github.com/jundot/omlx/releases/download/v0.8.4/{RUEDA}"},
                                  fuente=fuente, catalogo={"omlx": motores.registro()["omlx"]}, rutas_mod=rutas)
        self.assertTrue(vistos, "la revalidación no llegó a consultar la fuente")
        self.assertEqual(vistos[-1], esperada)

    def test_instalar_una_version_ya_instalada_no_descarga_ni_prueba(self):
        carpeta = motores.carpeta("omlx")
        os.makedirs(os.path.join(carpeta, "0.8.4", ".venv", "bin"), exist_ok=True)
        binario = os.path.join(carpeta, "0.8.4", ".venv", "bin", "omlx")
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        util.guardar_json(motores.INSTALADOS, {"omlx": {"version": "0.8.4", "versiones": ["0.8.4"]}})
        with parches_motores.parchear(motores, "_descargar", side_effect=AssertionError("no debe descargar")):
            salida = motores.instalar("omlx", lambda b: self.fail("no debe probar"), {
                "version": "0.8.4", "asset": RUEDA, "url": f"https://github.com/jundot/omlx/releases/download/v0.8.4/{RUEDA}",
                "tam": 1, "sha256": SHA})
        self.assertEqual(salida["detalle"], "ya estaba")
        self.assertEqual(os.readlink(os.path.join(carpeta, "actual")), "0.8.4")


def _foto_cache(hogar: str) -> dict:
    """Huella barata de las cachés que no debe tocar una fase `motor instalar` dentro del HOME aislado de la prueba:
    niveles altos de .cache y Library/Caches y el contenido de las carpetas que usan uv, pip, HF y torch."""
    profundas = [os.path.join(hogar, ".cache", x) for x in ("uv", "pip", "huggingface")]
    profundas += [os.path.join(hogar, "Library", "Caches", x) for x in ("uv", "pip", "huggingface", "torch")]
    foto = {}
    for raiz in (os.path.join(hogar, ".cache"), os.path.join(hogar, "Library", "Caches")):
        try:
            with os.scandir(raiz) as it:
                for e in it:
                    try:
                        st = e.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    foto[e.path] = (st.st_mtime_ns, st.st_size)
        except OSError:
            continue
    for raiz in profundas:
        for actual, carpetas, nombres in os.walk(raiz):
            for nombre in nombres:
                ruta = os.path.join(actual, nombre)
                try:
                    st = os.lstat(ruta)
                except OSError:
                    continue
                foto[ruta] = (st.st_mtime_ns, st.st_size)
    return foto


if __name__ == "__main__":
    unittest.main()
