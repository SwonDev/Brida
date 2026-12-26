"""el adaptador actúa de verdad: ciclo real, negativos y flujo por el reconciliador.

Corren en el subproceso aislado de la suite (`GESTOR_PRUEBA` + raíces del sandbox). El mantenedor se
inyecta como doble (cuelga, falla, deja el staging a medias o instala una versión más vieja); cada
negativo observa el doble y demuestra cero ejecuciones contra el activo y que no se marca al día.
Nunca se toca el estado real del usuario ni el volumen de datos; sin red y sin subprocesos reales.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import (almacenamiento_config, actualizador_verificable as av, motores,
                            motores_reconciliar as rec, rutas)
from gestor_modelos.pruebas import _parches_motores as parches_motores


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA (ver suite_pruebas.py)")
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)


# Garantías suficientes para la puerta única de vetos: con verificación tipada y vuelta atrás
# probada, `motivo_sin_automatico` no veta este motor (el adaptador no mete vetos propios).
MANTENIMIENTO_OK = {
    "estado": "verificado",
    "fuente": {"tipo": "github_release", "ref": "ddalcu/mlx-serve"},
    "version": "ultima_estable",
    "verificacion": {"tipo": "digest_asset_publicado"},
    "rollback": {"mecanismo": "enlace anterior conservado", "probado": True},
    "responsable": "runtimes-locales",
}
BASE = {"tipo": "chat", "gestion": "actualizador", "humo": "chat", "actualizador": "runtimes-locales",
        "binario": "~/AI/runtimes/mlx-serve/actual/mlx-serve",
        "origen": {"tipo": "github-release", "repo": "ddalcu/mlx-serve", "ultima_verificada": "2.1.0"},
        "mantenimiento": MANTENIMIENTO_OK}
REGISTRO = {
    "mlx-serve": {**BASE, "nombre": "mlx-serve"},
    "splash": {**BASE, "nombre": "Splash", "actualizador": "splash-actualizar", "rel": "splash/bin/python3",
               "raiz": "~/AI/runtimes/splash",
               "bloqueo": {"issue": "https://github.com/incoai/splash/issues/735", "motivo": "pánico del kernel"}},
    "registro-puro": {"nombre": "Registro puro", "tipo": "chat", "gestion": "registro", "binario": "x",
                      "origen": {"tipo": "github-release", "repo": "a/b", "ultima_verificada": "1.0.0"}},
}


class DobleMantenedor:
    """Doble del mantenedor (solo en pruebas): instala la candidata en el staging y humea los binarios.

    `mantenedor` controla la pasada del mantenedor: instalar | falla | cuelga | version_vieja | medio.
    `humo_candidata`/`humo_anterior` dan el código de salida del humo de la candidata y de la vuelta atrás.
    """

    def __init__(self, raiz, rel, instalada, candidata="2.1.0"):
        self.llamadas: list[list[str]] = []
        self.raiz, self.rel, self.instalada = raiz, rel, instalada
        self.candidata = candidata
        self.staging = None
        self.mantenedor = "instalar"
        self.humo_candidata = 0
        self.humo_candidata_2 = None    # código del humo repetido de la candidata (None: igual al primero)
        self.humos_candidata = 0
        self.humo_anterior = 0
        self.humo_candidata_salida = None   # salida del humo de la candidata (None: declara la candidata)
        self.humo_timeout = None            # si es verdad, el humo de la candidata en staging agota el plazo
        self.humo_candidata_final = None    # código del humo EN LA RUTA FINAL (None: igual a humo_candidata)
        self.humo_final_timeout = None      # si es verdad, el humo en la ruta final agota el plazo (entorno)
        self.version_instalada = candidata

    def _instalar(self, staging, version):
        exe = os.path.join(staging, self.rel)
        os.makedirs(os.path.dirname(exe), exist_ok=True)
        with open(exe, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(exe, 0o755)
        with open(os.path.join(staging, av.MARCADOR), "w", encoding="utf-8") as f:
            f.write(f"{version}\n")

    def __call__(self, orden, plazo):
        self.llamadas.append(list(orden))
        if "--staging" in orden:                       # pasada del mantenedor: la copia verificada
            self.staging = orden[orden.index("--staging") + 1]
            version = orden[orden.index("--version") + 1] if "--version" in orden else None
            if self.mantenedor == "cuelga":
                raise subprocess.TimeoutExpired(orden, plazo)
            if self.mantenedor == "falla":
                return {"codigo": 1, "salida": "el mantenedor falló"}
            if self.mantenedor == "version_vieja":
                self._instalar(self.staging, "0.0.1")
                return {"codigo": 0, "salida": ""}
            if self.mantenedor == "medio":
                os.makedirs(self.staging, exist_ok=True)
                with open(os.path.join(self.staging, av.MARCADOR), "w", encoding="utf-8") as f:
                    f.write(f"{version}\n")          # deja el staging a medias: sin ejecutable
                return {"codigo": 0, "salida": ""}
            if self.mantenedor == "marcador_malo":
                self._instalar(self.staging, version)          # instala bien…
                with open(os.path.join(self.staging, av.MARCADOR), "wb") as f:
                    f.write(b"\xff\xfe marcador no UTF-8")      # …pero el VERSION no es UTF-8
                return {"codigo": 0, "salida": ""}
            self._instalar(self.staging, self.version_instalada or version)
            return {"codigo": 0, "salida": ""}
        if self.staging and orden[0] == os.path.join(self.staging, self.rel):
            self.humos_candidata += 1
            if self.humo_timeout:
                raise subprocess.TimeoutExpired(orden, plazo)   # El humo agota el plazo (fallo del entorno)
            codigo = self.humo_candidata
            if self.humos_candidata > 1 and self.humo_candidata_2 is not None:
                codigo = self.humo_candidata_2
            salida = self.humo_candidata_salida if self.humo_candidata_salida is not None else self.candidata
            return {"codigo": codigo, "salida": salida}   # El humo declara la candidata
        if orden[0] == os.path.join(self.raiz, self.candidata, self.rel):
            # La candidata también se humea EN SU RUTA FINAL (tras el rename staging→versión).
            if self.humo_final_timeout:
                raise subprocess.TimeoutExpired(orden, plazo)
            codigo = self.humo_candidata if self.humo_candidata_final is None else self.humo_candidata_final
            salida = self.humo_candidata_salida if self.humo_candidata_salida is not None else self.candidata
            return {"codigo": codigo, "salida": salida}
        if orden[0] == os.path.join(self.raiz, self.instalada, self.rel):
            return {"codigo": self.humo_anterior, "salida": self.instalada}   # La vuelta atrás declara su versión
        return {"codigo": 0, "salida": ""}


class TestActualizadorVerificable(unittest.TestCase):
    """Criterios y negativos con raíz, registro, lock y mantenedor inyectados."""

    def setUp(self):
        self.base = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"], prefix="actualizador-verificable-")
        self.bin = os.path.join(self.base, "bin")
        self.raices = os.path.join(self.base, "raices")
        os.makedirs(self.bin)
        os.makedirs(self.raices)
        os.makedirs(rutas.RUNTIMES, exist_ok=True)
        self.registro = json.loads(json.dumps(REGISTRO))
        self.identidades: dict = {}
        self.malas: dict = {}
        self.home = mock.patch.object(av.rutas, "H", self.base)
        self.home.start()
        # El estado de vetos (`MALOS`, candado y marca) se resuelve al importar `motores` con la raíz de
        # prueba de la suite; sin aislarlo por prueba, el veto que escribe una prueba persiste y
        # contamina a la siguiente (`estado()` lee el fichero real cuando `malas` es None).
        estado_vetos = os.path.join(self.base, "estado")
        os.makedirs(estado_vetos, exist_ok=True)
        self.vetos_malos = parches_motores.parchear(motores, "MALOS", os.path.join(estado_vetos, "motores-malos.json"))
        self.vetos_malos.start()
        self.vetos_candado = parches_motores.parchear(motores, "CANDADO_VETOS", os.path.join(estado_vetos, "motores-vetos.lock"))
        self.vetos_candado.start()
        self.vetos_marcador = parches_motores.parchear(motores, "MARCADOR_VETOS", os.path.join(estado_vetos, "motores-vetos.creado"))
        self.vetos_marcador.start()
        av._HUELLA_CACHE.clear()

    def tearDown(self):
        self.home.stop()
        self.vetos_malos.stop()
        self.vetos_candado.stop()
        self.vetos_marcador.stop()
        shutil.rmtree(self.base, ignore_errors=True)

    # ── semillas ────────────────────────────────────────────────────────────────────────────────
    def semilla(self, motor="mlx-serve", instalada="2.0.0", anterior=None, rel="mlx-serve"):
        raiz = os.path.join(self.raices, motor)
        os.makedirs(raiz, exist_ok=True)
        for v in {instalada, anterior} - {None}:
            exe = os.path.join(raiz, v, rel)
            os.makedirs(os.path.dirname(exe), exist_ok=True)
            with open(exe, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(exe, 0o755)
        for nombre, valor in (("actual", instalada), ("anterior", anterior)):
            enlace = os.path.join(raiz, nombre)
            if os.path.lexists(enlace):
                os.unlink(enlace)
            if valor:
                os.symlink(valor, enlace)
        return raiz

    def mantenedor(self, nombre="runtimes-locales", script="#!/bin/sh\nexit 0\n"):
        ruta = os.path.join(self.bin, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(ruta, 0o755)
        return ruta

    def fijar(self, motor, ruta, args=()):
        # el lock publica la ruta canónica del mantenedor
        self.identidades[motor] = {"sha256": av.huella(ruta), "ruta": os.path.realpath(ruta),
                                   "args": list(args)}

    def rel(self, motor="mlx-serve"):
        return (self.registro[motor].get("binario") or "").split("/actual/", 1)[1]

    def e(self, motor="mlx-serve", **kw):
        kw.setdefault("raiz", os.path.join(self.raices, motor))
        kw.setdefault("mantenedor", self.bin)
        kw.setdefault("registro", self.registro)
        kw.setdefault("identidades_", self.identidades)
        kw.setdefault("malas", set(self.malas.get(motor) or []))
        return av.estado(motor, **kw)

    def doble(self, motor="mlx-serve", raiz=None, instalada="2.0.0", **kw):
        raiz = raiz or os.path.join(self.raices, motor)
        d = DobleMantenedor(raiz, self.rel(motor), instalada)
        for k, v in kw.items():
            setattr(d, k, v)
        return d

    def a(self, motor="mlx-serve", lanzar=None, **kw):
        kw.setdefault("raiz", os.path.join(self.raices, motor))
        kw.setdefault("mantenedor", self.bin)
        kw.setdefault("registro", self.registro)
        kw.setdefault("identidades_", self.identidades)
        kw.setdefault("malas", set(self.malas.get(motor) or []))
        kw.setdefault("plazo", 30)
        return av.aplicar(motor, lanzar=lanzar, **kw)

    def activa(self, raiz):
        return os.readlink(os.path.join(raiz, "actual")) if os.path.islink(os.path.join(raiz, "actual")) else None

    # ── aceptación ──────────────────────────────────────────────────────────────────────────────
    def test_estado_expone_las_seis_piezas_y_el_plan(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        r = self.e()
        self.assertEqual((r["estado"], r["aplicable"], r["instalada"], r["candidata"]),
                         ("actualizacion", True, "2.0.0", "2.1.0"))
        self.assertEqual(r["comando"]["comando"], "runtimes-locales")
        self.assertEqual(r["comando"]["canonica"], os.path.realpath(ruta))   # ruta canónica publicada
        self.assertRegex(r["comando"]["sha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(r["comando"]["esperada"], av.huella(ruta))          # hash del lock
        self.assertTrue(r["smoke"]["declarado"])
        self.assertTrue(r["staging"]["disponible"] and r["staging"]["ruta"].endswith("2.1.0.incoming"))
        self.assertEqual(r["restauracion"]["previa"], "2.0.0")               # vuelta atrás = la activa
        self.assertEqual(r["plan"]["volver_a"], "2.0.0")
        self.assertEqual(r["plan"]["mantenedor"], os.path.realpath(ruta))
        self.assertIn("--staging", r["plan"]["orden"])
        # La orden del plan no presenta la ruta original como comando a ejecutar; lo que se
        # ejecuta es una copia verificada (la ruta real se crea al aplicar).
        self.assertEqual(r["plan"]["orden"][0], av.MARCADOR_COPIA)
        self.assertNotIn(os.path.realpath(ruta), r["plan"]["orden"])
        self.assertFalse(r["ejecutado"])                                     # estado no ejecuta

    def test_preparar_no_ejecuta_y_fija_el_plan(self):
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble()
        p = av.preparar("mlx-serve", raiz=os.path.join(self.raices, "mlx-serve"), mantenedor=self.bin,
                        registro=self.registro, identidades_=self.identidades, malas=set())
        self.assertTrue(p["aplicable"])
        self.assertIn("plan", p)
        self.assertEqual(d.llamadas, [])                                     # preparar no lanza nada

    # ── Barrido de carpetas privadas huérfanas al empezar aplicar ─────────────────────────
    def test_aplicar_barre_privados_huerfanos_viejos(self):
        """Al empezar `aplicar` se barre lo que quedó de una tarea muerta (>1 h): la carpeta privada
        vieja se retira; la reciente y una versión real (vecina) sobreviven."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        viejo = os.path.join(raiz, av.SUFIGO_PRIVADO + "tarea-muerta")
        nuevo = os.path.join(raiz, av.SUFIGO_PRIVADO + "tarea-reciente")
        os.makedirs(viejo)
        os.makedirs(nuevo)
        marca = time.time() - 7200
        os.utime(viejo, (marca, marca))
        d = self.doble()
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "actualizada")
        self.assertFalse(os.path.exists(viejo))                              # la huérfana vieja se barre
        self.assertTrue(os.path.exists(nuevo))                              # la reciente (<1 h) sobrevive
        self.assertTrue(os.path.isdir(os.path.join(raiz, "2.0.0")))         # una versión real sobrevive

    # ── La huella se reutiliza si el archivo no cambia ────────────────────────────────────
    def test_la_huella_se_reutiliza_si_el_archivo_no_cambia(self):
        """`estado()` hashea el mantenedor en cada consulta; con el archivo sin cambiar, la segunda
        lectura usa la caché (no vuelve a hashear). Si el archivo cambia, se vuelve a hashear."""
        ruta = self.mantenedor()
        av._HUELLA_CACHE.clear()
        cuenta = {"n": 0}
        real = hashlib.sha256

        def contando(data):
            cuenta["n"] += 1
            return real(data)

        with mock.patch.object(hashlib, "sha256", side_effect=contando):
            h1 = av.huella(ruta)
            h2 = av.huella(ruta)                                            # mismo archivo: caché
        self.assertEqual(h1, h2)
        self.assertEqual(cuenta["n"], 1)                                    # un solo hash real
        with open(ruta, "a", encoding="utf-8") as f:
            f.write("# comentario\n")                                       # el archivo cambia
        with mock.patch.object(hashlib, "sha256", side_effect=contando):
            h3 = av.huella(ruta)
        self.assertEqual(cuenta["n"], 2)                                    # cambió: se vuelve a hashear
        self.assertNotEqual(h1, h3)

    def test_aplicar_cambia_el_enlace_actual_y_prueba_la_restauracion(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal["al_dia"], sal["ejecutado"]), ("actualizada", True, True))
        self.assertTrue(sal["restauracion"]["probada"])
        self.assertEqual(self.activa(raiz), "2.1.0")                         # cambio atómico del enlace
        self.assertEqual(os.readlink(os.path.join(raiz, "anterior")), "2.0.0")
        # el doble vio: mantenedor (copia privada verificada) → staging, humo de la candidata, humo de la vuelta atrás
        primeros = [c[0] for c in d.llamadas]
        self.assertNotEqual(primeros[0], ruta)                             # la ruta original nunca se ejecuta
        self.assertTrue(primeros[0].startswith(raiz + os.sep + av.SUFIGO_PRIVADO))  # la copia privada
        self.assertIn(os.path.join(raiz, "2.1.0.incoming", "mlx-serve"), primeros)  # humo en staging
        self.assertIn(os.path.join(raiz, "2.0.0", "mlx-serve"), primeros)    # humo de la anterior
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))  # staging consumido
        self.assertEqual([n for n in os.listdir(raiz) if n.startswith(av.SUFIGO_PRIVADO)], [])  # sin residuos

    # ── negativos: cero ejecuciones contra el activo, nunca al día ──────────────────────────────
    def test_herramienta_no_instalada(self):
        self.semilla()
        d = self.doble()
        r = self.e()
        sal = self.a(lanzar=d)
        self.assertEqual(r["estado"], "sin_herramienta")
        self.assertFalse(r["aplicable"])
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("sin_herramienta", None))
        self.assertEqual(d.llamadas, [])                                     # cero ejecuciones
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    def test_comando_cambiado_fuera_del_lock(self):
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        with open(ruta, "w", encoding="utf-8") as f:                         # el binario cambia
            f.write("#!/bin/sh\nexit 3\n")
        os.chmod(ruta, 0o755)
        d = self.doble()
        r = self.e()
        sal = self.a(lanzar=d)
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertIn("cambió", r["motivo"])
        self.assertFalse(r["aplicable"])
        self.assertEqual(d.llamadas, [])
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    def test_origen_sin_pin_ni_digest(self):
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        self.registro["mlx-serve"]["origen"] = {"tipo": "github-release", "repo": "N/R"}  # sin pin
        r = self.e(candidata="2.1.0")        # candidata inyectada: lo único que falta es el pin del origen
        d = self.doble()
        sal = self.a(lanzar=d, candidata="2.1.0")
        self.assertEqual(r["estado"], "sin_pin")
        self.assertFalse(r["aplicable"])
        self.assertEqual(sal["estado"], "sin_pin")
        self.assertEqual(d.llamadas, [])                                     # cero ejecuciones

    def test_prueba_fallida_y_smoke_fallido_conservan_el_activo(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        self.malas["mlx-serve"] = ["2.1.0"]                                 # candidata ya mala
        r = self.e()
        self.assertEqual(r["estado"], "prueba_fallida")
        self.assertFalse(r["aplicable"])
        self.malas.clear()
        d = self.doble(raiz=raiz, humo_candidata=1)                         # el humo en staging falla
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertEqual(self.activa(raiz), "2.0.0")                        # el activo intacto
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    # ── decisión 2: staging real, plazo y dobles que cuelgan / fallan / a medias / versión vieja ─
    def test_mantenedor_colgado_aborta_y_limpia_el_staging(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz, mantenedor="cuelga")
        sal = self.a(lanzar=d, plazo=1)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("plazo", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    def test_mantenedor_colgado_no_deja_procesos_vivos_que_escriban(self):
        """El mantenedor arranca en su propia sesión de procesos; al vencer el plazo se mata el grupo
        entero (TERM y, tras una espera corta, KILL) y se espera a que termine. Un nieto que intenta
        escribir en el staging después del plazo no lo hace: el staging no cambia y no queda ningún
        proceso vivo. Ejercita el ejecutor real `_lanzar` con plazo corto."""
        token = f"prueba-nieto-{os.getpid()}"
        script = (
            "#!/bin/sh\n"
            "# Mantenedor de prueba: cuelga y deja un nieto que escribe tras el plazo.\n"
            "staging=\"\"; prev=\"\"\n"
            "for arg in \"$@\"; do\n"
            "    [ \"$prev\" = \"--staging\" ] && staging=\"$arg\"\n"
            "    prev=\"$arg\"\n"
            "done\n"
            "( sleep 2; mkdir -p \"$staging\"; echo fantasma > \"$staging/fantasma\" ) &\n"
            f"exec sh -c 'sleep 60' {token}\n"
        )
        ruta = self.mantenedor("runtimes-locales", script=script)
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta, args=[token])
        staging = os.path.join(raiz, "2.1.0.incoming")
        sal = self.a(lanzar=None, plazo=1)                  # ejecutor real, no el doble
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("plazo", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(staging))
        time.sleep(3)                                       # el nieto quería escribir a los 2 s
        self.assertFalse(os.path.exists(staging))           # el staging no reaparece: nadie escribe tras el plazo
        ps = subprocess.run(["ps", "-ax", "-o", "pid=", "-o", "command="], capture_output=True, text=True)
        supervivientes = [linea for linea in ps.stdout.splitlines() if token in linea]
        self.assertEqual(supervivientes, [])                # no queda ningún proceso vivo

    def test_nieto_que_ignora_term_no_escribe_tras_el_plazo(self):
        """El KILL al grupo se envía siempre tras el TERM. Un nieto que ignora TERM (`trap ""
        TERM`) sobrevive al TERM, pero el KILL lo alcanza: no escribe en el staging después
        del plazo y no queda ningún proceso vivo. Ejercita el ejecutor real `_lanzar` con
        plazo corto."""
        token = f"prueba-nieto-term-{os.getpid()}"
        script = (
            "#!/bin/sh\n"
            "# Mantenedor de prueba: cuelga y deja un nieto que ignora TERM y escribe tras el plazo.\n"
            "staging=\"\"; prev=\"\"\n"
            "for arg in \"$@\"; do\n"
            "    [ \"$prev\" = \"--staging\" ] && staging=\"$arg\"\n"
            "    prev=\"$arg\"\n"
            "done\n"
            "( trap \"\" TERM; sleep 2; mkdir -p \"$staging\"; "
            "echo fantasma > \"$staging/fantasma\" ) >/dev/null 2>&1 &\n"
            f"exec sh -c 'sleep 60' {token}\n"
        )
        ruta = self.mantenedor("runtimes-locales", script=script)
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta, args=[token])
        staging = os.path.join(raiz, "2.1.0.incoming")
        sal = self.a(lanzar=None, plazo=1)                  # ejecutor real, no el doble
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("plazo", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(staging))
        time.sleep(3)                                       # el nieto quería escribir a los 2 s
        self.assertFalse(os.path.exists(staging))           # el staging no reaparece: nadie escribe tras el plazo
        ps = subprocess.run(["ps", "-axww", "-o", "pid=", "-o", "command="], capture_output=True, text=True)
        supervivientes = [linea for linea in ps.stdout.splitlines()
                          if ruta in linea or token in linea]
        self.assertEqual(supervivientes, [])                # no queda ningún proceso vivo del grupo

    def test_hijo_que_escribe_tras_salida_normal_no_escribe(self):
        """Tras una salida normal el grupo se limpia antes de devolver. Un hijo en segundo plano
        que escribe después de `exit 0` no lo hace: el staging no cambia y no queda ningún
        proceso vivo. Ejercita el ejecutor real `_lanzar` (salida normal, no plazo)."""
        script = (
            "#!/bin/sh\n"
            "# Mantenedor de prueba: sale 0 dejando un hijo en segundo plano que escribe tras la salida.\n"
            "staging=\"\"; prev=\"\"\n"
            "for arg in \"$@\"; do\n"
            "    [ \"$prev\" = \"--staging\" ] && staging=\"$arg\"\n"
            "    prev=\"$arg\"\n"
            "done\n"
            "( sleep 2; mkdir -p \"$staging\"; "
            "echo fantasma > \"$staging/fantasma\" ) >/dev/null 2>&1 &\n"
            "exit 0\n"
        )
        ruta = self.mantenedor("runtimes-locales", script=script)
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        staging = os.path.join(raiz, "2.1.0.incoming")
        sal = self.a(lanzar=None, plazo=30)                 # ejecutor real: salida normal
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("no trae la candidata", sal["motivo"])  # el mantenedor no instaló nada
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(staging))
        time.sleep(3)                                       # el hijo quería escribir a los 2 s
        self.assertFalse(os.path.exists(staging))           # el staging no reaparece tras la salida normal
        ps = subprocess.run(["ps", "-axww", "-o", "pid=", "-o", "command="], capture_output=True, text=True)
        supervivientes = [linea for linea in ps.stdout.splitlines() if ruta in linea]
        self.assertEqual(supervivientes, [])                # no queda ningún proceso vivo del grupo

    def test_el_humo_de_la_candidata_se_repite_antes_del_rename(self):
        """El humo de la candidata se repite justo antes del rename: si algo cambia el staging entre
        el humo y la activación (el humo repetido falla), se aborta y el activo queda intacto. El
        doble cuenta los humos de la candidata en staging."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz, humo_candidata_2=1)       # el humo repetido falla: el staging cambió
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("falló al activar", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))
        self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))
        humos = [c for c in d.llamadas
                 if c[0] == os.path.join(raiz, "2.1.0.incoming", "mlx-serve")]
        self.assertEqual(len(humos), 2)                     # primero y repetido justo antes del rename

    def test_staging_a_medias_no_se_activa(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz, mantenedor="medio")
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("a medias", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    def test_mantenedor_instala_version_mas_vieja(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz, mantenedor="version_vieja")
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("no trae la candidata", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")

    def test_vuelta_atras_rota_aborta_y_deja_el_activo_intacto(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz, humo_anterior=1)                          # la anterior no humea
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("vuelta atrás", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")                        # intacta: la anterior
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0")))      # la candidata se descarta

    # ── activación con rollback garantizado ────────────────────────────────────────────────────
    def inyectar_fallo_enlace(self, nombre, destino, occurrence=1):
        """Doble inyectable de fallo filesystem (solo pruebas): solo la llamada indicada lanza
        OSError; todas las demás (y todo el resto del ciclo) usan el filesystem real del sandbox."""
        real = av._enlazar_atomic
        estado = {"veces": 0}

        def doble(raiz, n, dest):
            if n == nombre and str(dest) == destino:
                estado["veces"] += 1
                if estado["veces"] == occurrence:
                    raise OSError(5, f"Input/output error (fallo inyectado en {nombre}→{dest})")
            real(raiz, n, dest)

        return mock.patch.object(av, "_enlazar_atomic", new=doble)

    def inyectar_fallo_persistente(self, nombre, destino):
        """Doble inyectable (solo pruebas): todas las llamadas (nombre, destino) lanzan OSError;
        el resto delega en el filesystem real del sandbox."""
        real = av._enlazar_atomic

        def doble(raiz, n, dest):
            if n == nombre and str(dest) == destino:
                raise OSError(5, f"Input/output error (fallo inyectado en {nombre}→{dest})")
            real(raiz, n, dest)

        return mock.patch.object(av, "_enlazar_atomic", new=doble)

    def test_fallo_en_cada_paso_de_la_activacion_restaura_el_activo(self):
        """Fallo inyectado en CADA paso de la activación (rename, enlace anterior, enlace actual a
        candidata, enlace de vuelta y el enlace final): `actual` vuelve a la versión que estaba
        instalada antes, no quedan huérfanos y no se marca al día. El rename falla con un obstáculo
        real (raiz/<candidata> es un fichero que el rename no puede pisar); los enlaces, con el
        doble inyectable de arriba (todo demás filesystem real del sandbox)."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        casos = [
            ("rename", None, {"2.0.0", "2.1.0", "actual"}),      # el obstáculo es un fichero de la prueba
            ("enlace anterior", ("anterior", "2.0.0", 1), {"2.0.0", "actual"}),
            ("enlace actual a candidata", ("actual", "2.1.0", 1), {"2.0.0", "actual"}),
            ("enlace de vuelta", ("actual", "2.0.0", 1), {"2.0.0", "actual"}),
            ("enlace final", ("actual", "2.1.0", 2), {"2.0.0", "actual"}),
        ]
        for paso, inyeccion, esperadas in casos:
            with self.subTest(paso=paso):
                shutil.rmtree(raiz, ignore_errors=True)
                self.semilla()                                    # árbol fresco: actual→2.0.0
                if inyeccion is None:
                    with open(os.path.join(raiz, "2.1.0"), "w", encoding="utf-8") as f:
                        f.write("obstáculo")
                d = self.doble(raiz=raiz)
                if inyeccion is None:
                    sal = self.a(lanzar=d)
                else:
                    nombre, destino, occurrence = inyeccion
                    with self.inyectar_fallo_enlace(nombre, destino, occurrence):
                        sal = self.a(lanzar=d)
                self.assertEqual(sal["estado"], "fallido", sal["motivo"])
                self.assertIsNone(sal.get("al_dia"))               # nunca se marca al día
                self.assertTrue(sal["ejecutado"])
                self.assertEqual(self.activa(raiz), "2.0.0")       # el activo vuelve al de antes
                self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))   # candidata sin carpeta
                self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))
                self.assertFalse(os.path.lexists(os.path.join(raiz, "anterior")))
                self.assertEqual(set(os.listdir(raiz)) - {".lock"}, esperadas)  # sin huérfanos ni temporales
        # segunda pasada tras los abortos: el ciclo funciona y termina (no queda ninguna pendiente)
        shutil.rmtree(raiz, ignore_errors=True)
        self.semilla()
        sal = self.a(lanzar=self.doble(raiz=raiz))
        self.assertEqual((sal["estado"], sal["al_dia"]), ("actualizada", True))
        self.assertEqual(self.activa(raiz), "2.1.0")

    def test_si_la_vuelta_atras_misma_falla_el_resultado_es_roto(self):
        """Si la restauración falla, el resultado estructurado lo dice (`estado="roto"`) con motivo
        y no se marca al día. La carpeta de la candidata se conserva porque `actual` la señala:
        retirarla dejaría un enlace colgado."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        with self.inyectar_fallo_persistente("actual", "2.0.0"):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "roto", sal["motivo"])
        self.assertIn("vuelta atrás", sal["motivo"])
        self.assertIsNone(sal.get("al_dia"))
        self.assertTrue(sal["ejecutado"])
        self.assertEqual(self.activa(raiz), "2.1.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))
        self.assertFalse(os.path.lexists(os.path.join(raiz, "anterior")))
        self.assertEqual(set(os.listdir(raiz)) - {".lock"}, {"2.0.0", "2.1.0", "actual"})

    def test_deshacer_con_almacenamiento_colgado_devuelve_roto(self):
        """Si el almacenamiento no responde justo antes del abort (volumen colgado), la vuelta atrás
        no se puede comprobar: el resultado es «roto» con motivo y no se marca al día. La sonda de
        montaje se inyecta (no hay volumen colgado real en pruebas); el resto del filesystem es el
        real del sandbox."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        colgado = {"valor": False}
        real_inaccesible = almacenamiento_config.inaccesible

        def sonda(ruta_sondeada, *, seguir_final=True):
            if colgado["valor"]:
                return True
            return real_inaccesible(ruta_sondeada, seguir_final=seguir_final)

        real_enlazar = av._enlazar_atomic

        def enlazar_colgando(raiz_, nombre, destino):
            if nombre == "actual" and str(destino) == "2.1.0":
                colgado["valor"] = True                     # el volumen cuelga justo antes del abort
                raise OSError(5, "Input/output error (volumen colgado simulado)")
            real_enlazar(raiz_, nombre, destino)

        d = self.doble(raiz=raiz)
        with mock.patch.object(almacenamiento_config, "inaccesible", new=sonda), \
                mock.patch.object(av, "_enlazar_atomic", new=enlazar_colgando):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "roto", sal["motivo"])
        self.assertIn("no responde", sal["motivo"])
        self.assertIsNone(sal.get("al_dia"))
        self.assertTrue(sal["ejecutado"])

    def test_el_abort_devuelve_anterior_a_su_valor_previo(self):
        """El «anterior» que escribió el ciclo se deshace: si ya había uno, vuelve a su valor previo."""
        ruta = self.mantenedor()
        raiz = self.semilla(instalada="2.0.0", anterior="1.9.0")
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        with self.inyectar_fallo_enlace("actual", "2.1.0", 1):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "fallido", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertEqual(os.readlink(os.path.join(raiz, "anterior")), "1.9.0")  # vuelve al previo
        self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    def test_un_fallo_de_filesystem_no_escapa_por_el_reconciliador(self):
        """Ninguna excepción de filesystem escapa al llamador del reconciliador: el fallo inyectado
        en el enlace final sale como resultado estructurado desde `rec.aplicar`."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        reg = {"mlx-serve": self.registro["mlx-serve"]}
        verif = {"raiz": raiz, "mantenedor": self.bin, "identidades_": self.identidades,
                 "malas": set()}
        d = self.doble(raiz=raiz)
        with self.inyectar_fallo_enlace("actual", "2.1.0", 2):
            sal = rec.aplicar({"motor": "mlx-serve"}, registro=reg, lanzar=d, plazo=30,
                              verificables=verif)
        self.assertEqual(sal["estado"], "fallido", sal["motivo"])
        self.assertIsNone(sal.get("al_dia"))
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))
        self.assertFalse(os.path.lexists(os.path.join(raiz, "anterior")))

    def test_fallo_en_el_replace_final_no_deja_temporales(self):
        """Fallo inyectado en el `os.replace` final (el syscall real del enlace, tercer reemplazo
        hacia `actual`): sale estructurado, sin temporales `.tmp`, con el activo restaurado y la
        candidata retirada. El doble solo falla esa llamada; el resto usa el filesystem real."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        real_replace = os.replace
        estado = {"veces": 0}

        def replace_una_vez(src, dst):
            if os.path.dirname(dst) == raiz and os.path.basename(dst) == "actual":
                estado["veces"] += 1
                if estado["veces"] == 3:          # el tercer reemplazo hacia `actual` es el enlace final
                    raise OSError(5, "Input/output error (fallo inyectado en os.replace)")
            real_replace(src, dst)

        d = self.doble(raiz=raiz)
        with mock.patch.object(os, "replace", new=replace_una_vez):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "fallido", sal["motivo"])
        self.assertIsNone(sal.get("al_dia"))
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))
        self.assertFalse(os.path.lexists(os.path.join(raiz, "anterior")))
        self.assertEqual(set(os.listdir(raiz)) - {".lock"}, {"2.0.0", "actual"})   # sin .tmp ni huérfanos

    # ── estado decidido por `actual` y staging de verdad ────────────────────────────────────────
    def test_fallo_al_retirar_anterior_se_decide_por_actual(self):
        """Fallo inyectado en la retirada de «anterior» (os.unlink) y en el enlace a la candidata:
        el estado se decide por `actual` — al quedar en la versión previa, la candidata se retira
        (sin huérfanos) y se devuelve «fallido» con el motivo de limpieza; nunca «roto» falso."""
        ruta = self.mantenedor()
        raiz = self.semilla()                              # sin anterior previo: el ciclo añade el suyo
        self.fijar("mlx-serve", ruta)
        real_unlink = os.unlink
        anterior_enlace = os.path.join(raiz, "anterior")

        def unlink_fallando(ruta_archivo, *args, **kwargs):   # rmtree también usa unlink con dir_fd
            if ruta_archivo == anterior_enlace:
                raise OSError(13, "Permission denied (fallo inyectado en el unlink de anterior)")
            real_unlink(ruta_archivo, *args, **kwargs)

        d = self.doble(raiz=raiz)
        with self.inyectar_fallo_enlace("actual", "2.1.0", 1), \
                mock.patch.object(os, "unlink", new=unlink_fallando):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "fallido", sal["motivo"])
        self.assertIn("anterior", sal["motivo"])            # el fallo de limpieza se reporta
        self.assertIsNone(sal.get("al_dia"))
        self.assertEqual(self.activa(raiz), "2.0.0")        # actual en la versión previa
        self.assertFalse(os.path.isdir(os.path.join(raiz, "2.1.0")))   # candidata retirada: sin huérfanos
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    def test_staging_enlace_externo_no_escribe_fuera_de_la_raiz(self):
        """Un `.incoming` preexistente que es enlace a un directorio externo se desenlaza: el
        mantenedor escribe en un directorio real dentro de la raíz y nada se escribe fuera."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        externo = os.path.join(self.base, "externo")       # fuera de la raíz del motor
        os.makedirs(externo)
        staging = os.path.join(raiz, "2.1.0.incoming")
        os.symlink(externo, staging)                       # enlace preexistente
        d = self.doble(raiz=raiz)
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("actualizada", True))
        self.assertEqual(os.listdir(externo), [])           # nada se escribió fuera
        version_dir = os.path.join(raiz, "2.1.0")
        self.assertTrue(os.path.isdir(version_dir) and not os.path.islink(version_dir))
        self.assertTrue(os.path.realpath(version_dir).startswith(os.path.realpath(raiz) + os.sep))
        self.assertTrue(os.path.isfile(os.path.join(version_dir, "mlx-serve")))
        self.assertEqual(self.activa(raiz), "2.1.0")

    def test_carpeta_de_version_enlace_se_rechaza(self):
        """Una carpeta de versión preexistente que es enlace se rechaza antes del rename: el activo
        queda intacto, el staging se retira y nada se escribe en su destino."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        externo = os.path.join(self.base, "externo")
        os.makedirs(externo)
        os.symlink(externo, os.path.join(raiz, "2.1.0"))   # la carpeta de versión es un enlace
        d = self.doble(raiz=raiz)
        sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal.get("al_dia")), ("fallido", None))
        self.assertIn("enlace", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertEqual(os.listdir(externo), [])
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))

    # ── decisión 3: pin de identidad y origen ──────────────────────────────────────────────────
    def test_sin_hash_en_lock_no_es_aplicable(self):
        ruta = self.mantenedor()
        self.semilla()
        self.identidades["mlx-serve"] = {"ruta": ruta}                      # lock sin sha256
        r = self.e()
        self.assertEqual(r["estado"], "sin_hash")
        self.assertFalse(r["aplicable"])
        self.assertIn("sha256", r["motivo"])

    def test_enlace_sustituido_hacia_otro_binario_se_rechaza(self):
        objetivo = self.mantenedor("runtimes-locales")
        self.semilla()
        self.fijar("mlx-serve", objetivo)
        otro = self.mantenedor("otro", "#!/bin/sh\nexit 9\n")
        os.unlink(objetivo)
        os.symlink(otro, objetivo)                                          # el enlace apunta a otro binario
        r = self.e()
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertFalse(r["aplicable"])

    def test_enlace_a_copia_idéntica_se_rechaza(self):
        """Un mantenedor sustituido por un enlace a una copia byte a byte idéntica se rechaza: la
        ruta del lock se compara literal (sin seguir el enlace) y un enlace no es identidad válida.
        El contenido NO cambia: solo la ruta."""
        objetivo = self.mantenedor("runtimes-locales")
        self.semilla()
        self.fijar("mlx-serve", objetivo)
        copia = os.path.join(self.base, "copia-identica")
        os.makedirs(copia)
        destino = os.path.join(copia, "runtimes-locales")
        shutil.copyfile(objetivo, destino)
        os.chmod(destino, 0o755)
        os.unlink(objetivo)
        os.symlink(destino, objetivo)                                       # el lock apunta ahora a un enlace
        self.assertEqual(av.huella(objetivo), self.identidades["mlx-serve"]["sha256"])  # contenido idéntico
        r = self.e()
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertFalse(r["aplicable"])
        d = self.doble()
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "identidad_distinta")
        self.assertEqual(d.llamadas, [])                                    # cero ejecuciones
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    def test_mantenedor_enlace_con_lock_sin_ruta_se_rechaza(self):
        """Con el lock solo por sha256 (sin ruta literal), el ciclo se rechaza: un lock sin ruta
        falla cerrado (`sin_ruta`), también cuando el mantenedor es un enlace. La guarda de enlace
        («la identidad se fija sobre un binario real») sigue cubriendo los locks con ruta."""
        objetivo = self.mantenedor("runtimes-locales")
        self.semilla()
        self.identidades["mlx-serve"] = {"sha256": av.huella(objetivo)}     # lock sin ruta
        copia = os.path.join(self.base, "copia-identica")
        os.makedirs(copia)
        destino = os.path.join(copia, "runtimes-locales")
        shutil.copyfile(objetivo, destino)
        os.chmod(destino, 0o755)
        os.unlink(objetivo)
        os.symlink(destino, objetivo)
        r = self.e()
        self.assertEqual(r["estado"], "sin_ruta")
        self.assertFalse(r["aplicable"])
        d = self.doble()
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "sin_ruta")
        self.assertEqual(d.llamadas, [])

    def test_lock_sin_ruta_se_rechaza_fallo_cerrado(self):
        """Un lock sin ruta se rechaza: el sistema falla cerrado y da su motivo. Sin ruta literal no se
        puede verificar la identidad del mantenedor; la fuente del sha y la ruta es la entrada
        versionada del registro de motores."""
        ruta = self.mantenedor()
        self.semilla()
        self.identidades["mlx-serve"] = {"sha256": av.huella(ruta)}    # lock sin ruta
        d = self.doble()
        r = self.e()
        self.assertEqual(r["estado"], "sin_ruta")
        self.assertIn("ruta", r["motivo"])
        self.assertFalse(r["aplicable"])
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "sin_ruta")
        self.assertFalse(sal["aplicable"])
        self.assertEqual(d.llamadas, [])                                # cero ejecuciones
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    def test_directorio_padre_enlace_a_copia_identica_se_rechaza(self):
        """Con la ruta obligatoria en el lock, un directorio padre convertido en enlace a una copia
        idéntica se detecta: la ruta literal del lock no coincide con la canónica del binario
        encontrado (la realpath sigue el enlace del padre)."""
        objetivo = self.mantenedor("runtimes-locales")
        self.semilla()
        self.fijar("mlx-serve", objetivo)              # el lock fija la ruta literal
        padre = os.path.join(self.base, "padre-real")
        os.makedirs(padre)
        copia = os.path.join(padre, "runtimes-locales")
        shutil.copyfile(objetivo, copia)
        os.chmod(copia, 0o755)
        os.unlink(objetivo)
        os.rmdir(self.bin)                             # el padre (carpeta) pasa a ser un enlace
        os.symlink(padre, self.bin)
        r = self.e()
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertFalse(r["aplicable"])
        d = self.doble()
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "identidad_distinta")
        self.assertEqual(d.llamadas, [])
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    # ── copia privada verificada del mantenedor ────────────────────────────────────
    def test_mantenedor_sustituido_entre_estado_y_ejecucion_no_se_ejecuta(self):
        """Una sustitución del mantenedor original entre la comprobación de identidad (estado) y la
        ejecución no se ejecuta. La sustitución ocurre durante la creación del staging (la ventana
        real, con el filesystem real del sandbox); la copia privada verificada no coincide con el
        sha del lock → identidad_distinta con cero ejecuciones y el activo intacto."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        real_makedirs = os.makedirs
        sustituido = {"hecho": False}

        def makedirs_sustituyendo(*args, **kwargs):
            real_makedirs(*args, **kwargs)
            if not sustituido["hecho"]:
                sustituido["hecho"] = True
                with open(ruta, "w", encoding="utf-8") as f:
                    f.write("#!/bin/sh\nexit 7\n")          # otro binario: el sha ya no coincide
                os.chmod(ruta, 0o755)

        with mock.patch.object(av.os, "makedirs", new=makedirs_sustituyendo):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "identidad_distinta", sal["motivo"])
        self.assertIn("sustituido", sal["motivo"])
        self.assertFalse(sal["aplicable"])
        self.assertFalse(sal["ejecutado"])
        self.assertEqual(d.llamadas, [])                    # cero ejecuciones
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))
        self.assertEqual([n for n in os.listdir(raiz) if n.startswith(av.SUFIGO_PRIVADO)], [])

    def test_la_copia_verificada_se_ejecuta_aunque_el_original_se_sustitua_despues(self):
        """Rama buena: si el original se sustituye DESPUÉS de la copia privada (la ventana entre
        copiar y ejecutar), lo que se ejecuta es la copia verificada: el código sustituido no se
        ejecuta y el ciclo termina normal."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        real_copia = av._copia_privada
        registradas = {}

        def copia_y_sustituir(canonica, raiz_, nombre):
            copia = real_copia(canonica, raiz_, nombre)
            registradas["copia"] = copia
            registradas["modo"] = os.stat(os.path.dirname(copia)).st_mode & 0o777
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 7\n")              # el original se sustituye tras la copia
            os.chmod(ruta, 0o755)
            return copia

        with mock.patch.object(av, "_copia_privada", new=copia_y_sustituir):
            sal = self.a(lanzar=d)
        self.assertEqual((sal["estado"], sal["al_dia"]), ("actualizada", True))
        self.assertNotEqual(d.llamadas[0][0], ruta)             # el original sustituido no se ejecuta
        self.assertEqual(d.llamadas[0][0], registradas["copia"])  # se ejecuta la copia verificada
        self.assertTrue(d.llamadas[0][0].startswith(raiz + os.sep + av.SUFIGO_PRIVADO))
        self.assertEqual(registradas["modo"], 0o700)             # carpeta privada: permisos 0700
        self.assertFalse(os.path.exists(registradas["copia"]))   # la copia se retira: sin residuos
        self.assertEqual(self.activa(raiz), "2.1.0")

    def test_candidata_explicita_que_no_coincide_con_el_pin_se_rechaza(self):
        """Una candidata explícita que no coincide con el pin del lock se rechaza: el pin fija la
        versión verificable y ninguna llamada puede actualizar a otra. Con la misma candidata que
        coincide, el ciclo sigue siendo aplicable."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        r = self.e(candidata="3.0.0")                                       # el pin del registro fija 2.1.0
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertIn("candidata", r["motivo"])
        self.assertFalse(r["aplicable"])
        d = self.doble()
        sal = self.a(lanzar=d, candidata="3.0.0")
        self.assertEqual(sal["estado"], "identidad_distinta")
        self.assertEqual(d.llamadas, [])                                    # cero ejecuciones
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertTrue(self.e(candidata="2.1.0")["aplicable"])             # la que coincide: aplicable

    # ── decisión 4: destino local, primitiva común y raíz de red ───────────────────────────────
    def test_raiz_de_red_se_rechaza(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        rojo = {"tipo": "red", "confianza": "conflicto", "punto": "/Volumes/simulado",
                "volumen": "simulado", "declarado": False, "motivo": "raíz simulada de red"}
        with mock.patch.object(almacenamiento_config, "identidad_raiz", return_value=rojo):
            r = self.e(raiz=raiz)
        self.assertEqual(r["estado"], "sin_destino")
        self.assertIn("red", r["motivo"])
        self.assertFalse(r["aplicable"])

    def test_destino_consume_destino_instalable_sobre_la_raiz_de_escritura(self):
        """La guarda única del destino (`motores.destino_instalable`) se evalúa sobre la raíz de
        escritura del ciclo, no sobre `carpeta(ident)`. Un destino no instalable da `sin_destino`."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        visto = []

        def guarda(destino, **kw):
            visto.append(destino)
            return False

        with parches_motores.parchear(motores, "destino_instalable", new=guarda):
            r = self.e(raiz=raiz)
        self.assertEqual(r["estado"], "sin_destino")
        self.assertIn("no está disponible", r["motivo"])
        self.assertFalse(r["aplicable"])
        # la guarda se evalúa sobre la raíz de escritura (la que recibe el ciclo), no sobre carpeta(ident)
        self.assertEqual([os.path.realpath(v) for v in visto], [os.path.realpath(raiz)])

    def test_el_competidor_actualiza_entre_estado_y_candado(self):
        """Si otro proceso actualiza el motor entre el estado previo y la entrada al candado, el estado
        se recalcula DENTRO del candado: ya no es `actualizacion` (es `al_dia`) y el mantenedor no se
        reejecuta sobre un motor que ya está al día. El spy simula al competidor sin hilos."""
        ruta = self.mantenedor()
        raiz = self.semilla(anterior="2.1.0")     # la candidata 2.1.0 ya existe en el árbol
        self.fijar("mlx-serve", ruta)
        d = self.doble()
        real_candado = av._candado

        def candado_spy(raiz_):
            enlace = os.path.join(raiz_, "actual")
            if os.path.lexists(enlace):
                os.unlink(enlace)
            os.symlink("2.1.0", enlace)           # el competidor activa la candidata
            return real_candado(raiz_)

        with mock.patch.object(av, "_candado", new=candado_spy):
            sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "al_dia")
        self.assertFalse(sal["aplicable"])
        self.assertEqual(d.llamadas, [])          # el mantenedor no se ejecuta

    def test_el_veto_real_se_respeta_en_la_segunda_pasada(self):
        """La candidata fallida se registra con el veto REAL de `motores` (sin espía) y la pasada siguiente
        la salta: da `prueba_fallida` y no ejecuta el mantenedor. `estado()` lee la API normalizada
        (`motores.malas`), no el fichero MALOS en bruto (que guarda diccionarios y `str(dict)` nunca
        coincide con la versión)."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        # Primera pasada: el humo de la candidata falla → se escribe el veto real (causa version).
        d1 = self.doble(humo_candidata=1)
        sal1 = av.aplicar("mlx-serve", lanzar=d1, raiz=raiz, mantenedor=self.bin,
                          registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal1["estado"], "fallido")
        self.assertIn("humo", sal1["motivo"])
        # El veto real quedó escrito y `motores.malas` lo normaliza (clave sin «v»).
        self.assertIn("2.1.0", motores.malas("mlx-serve"))
        # Comprueba también el fichero real, no solo la API normalizada: el veto guarda un diccionario.
        with open(motores.MALOS, encoding="utf-8") as f:
            veto_real = json.load(f)
        self.assertTrue(any(entrada.get("version") == "2.1.0"
                            for entrada in veto_real["mlx-serve"]))
        # Segunda pasada: el veto se respeta; el mantenedor NO se ejecuta.
        d2 = self.doble()
        sal2 = av.aplicar("mlx-serve", lanzar=d2, raiz=raiz, mantenedor=self.bin,
                          registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal2["estado"], "prueba_fallida")
        self.assertFalse(sal2["aplicable"])
        self.assertEqual(d2.llamadas, [])   # el mantenedor no se ejecuta

    def test_el_plazo_agotado_no_deja_veto_de_version(self):
        """Un plazo agotado del humo es un fallo del entorno, no de la versión: se registra con
        causa «entorno» (que rehabilita) y no deja veto de versión."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(humo_timeout=True)   # el humo de la candidata en staging agota el plazo
        sal = av.aplicar("mlx-serve", lanzar=d, raiz=raiz, mantenedor=self.bin,
                         registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal["estado"], "fallido")
        self.assertIn("humo", sal["motivo"])
        # No queda veto de versión: la causa fue «entorno», no «version».
        self.assertNotIn("2.1.0", motores.malas("mlx-serve"))

    def test_sin_ejecutable_no_deja_veto_de_version(self):
        """Un staging sin ejecutable es un fallo del entorno y no deja un veto de versión."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(mantenedor="medio")
        sal = av.aplicar("mlx-serve", lanzar=d, raiz=raiz, mantenedor=self.bin,
                         registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal["estado"], "fallido")
        self.assertIn("falta el ejecutable", sal["motivo"])
        self.assertNotIn("2.1.0", motores.malas("mlx-serve"))

    def test_el_humo_en_la_ruta_final_falla_y_se_deshace(self):
        """La candidata pasa el humo en staging pero falla EN SU RUTA FINAL (tras el rename). El ciclo
        aborta con vuelta atrás: `actual` vuelve a la versión previa y se retira la candidata."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(humo_candidata_final=1)   # staging pasa; la ruta final falla
        sal = av.aplicar("mlx-serve", lanzar=d, raiz=raiz, mantenedor=self.bin,
                         registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal["estado"], "fallido")
        self.assertIn("ruta final", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")                     # vuelta atrás: la versión previa
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0")))    # la candidata se retira
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))  # staging consumido

    def test_el_humo_final_veta_la_candidata_y_la_segunda_pasada_no_reintenta(self):
        """Importante 2: cuando el humo en la ruta final falla con causa «version», se guarda el veto
        real en `motores.MALOS` y la segunda pasada devuelve `prueba_fallida` sin relanzar el mantenedor."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d1 = self.doble(humo_candidata_final=1)
        sal1 = av.aplicar("mlx-serve", lanzar=d1, raiz=raiz, mantenedor=self.bin,
                          registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal1["estado"], "fallido")
        self.assertIn("ruta final", sal1["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertIn("2.1.0", motores.malas("mlx-serve"))
        with open(motores.MALOS, encoding="utf-8") as f:
            veto_real = json.load(f)
        self.assertTrue(any(entrada.get("version") == "2.1.0" and entrada.get("causa") == "version"
                            for entrada in veto_real["mlx-serve"]))
        d2 = self.doble()
        sal2 = av.aplicar("mlx-serve", lanzar=d2, raiz=raiz, mantenedor=self.bin,
                          registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal2["estado"], "prueba_fallida")
        self.assertFalse(sal2["aplicable"])
        self.assertEqual(d2.llamadas, [])

    def test_el_humo_final_por_timeout_no_deja_veto_de_version(self):
        """Importante 2: un timeout del humo en la ruta final tiene causa «entorno», deshace el cambio
        y no deja veto de versión en `motores.MALOS`."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(humo_final_timeout=True)
        sal = av.aplicar("mlx-serve", lanzar=d, raiz=raiz, mantenedor=self.bin,
                         registro=self.registro, identidades_=self.identidades, plazo=30)
        self.assertEqual(sal["estado"], "fallido")
        self.assertIn("ruta final", sal["motivo"])
        self.assertEqual(self.activa(raiz), "2.0.0")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0")))
        self.assertNotIn("2.1.0", motores.malas("mlx-serve"))

    def test_estado_normaliza_prefijo_v_en_candidata_y_vetos(self):
        """La comparación de vetos normaliza prefijo «v» tanto en `candidata` como en `malas`."""
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        # Caso 1: pin congelado con prefijo «v» y veto real normalizado sin «v» en `motores.MALOS`.
        self.registro["mlx-serve"]["origen"] = {
            "tipo": "github-release", "repo": "ddalcu/mlx-serve",
            "canal": motores.CANAL_CONGELADA, "version_fijada": "v2.1.0",
            "motivo": "prueba de normalización de prefijo v en pin congelado",
            "condicion_salida": "cuando termine la prueba de normalización",
        }
        motores._anotar_malo("mlx-serve", "2.1.0", motivo="falló en humo")
        r1 = av.estado("mlx-serve", raiz=os.path.join(self.raices, "mlx-serve"),
                       mantenedor=self.bin, registro=self.registro,
                       identidades_=self.identidades, malas=None)
        self.assertEqual(r1["estado"], "prueba_fallida")
        # Caso 2: veto con «v» explícito y candidata/pin sin «v».
        self.registro["mlx-serve"]["origen"] = {
            "tipo": "github-release", "repo": "ddalcu/mlx-serve",
            "ultima_verificada": "2.1.0",
        }
        r2 = self.e(candidata="2.1.0", malas={"v2.1.0"})
        self.assertEqual(r2["estado"], "prueba_fallida")

    def test_volumen_local_no_confiable_se_rechaza_con_la_guarda_real(self):
        """Un volumen local pero no confiable (confianza fuera de CONFIANZAS_CONFIABLES) se rechaza con la
        guarda REAL (`destino_instalable`), no con un doble. Solo se mockea la identidad de la raíz,
        así que la guarda del producto se ejerce de verdad."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        no_confiable = {"confianza": almacenamiento_config.CONFLICTO, "punto": "/Volumes/simulado",
                        "volumen": "simulado", "tipo": "local", "declarado": False,
                        "motivo": "el volumen no está declarado: sin identidad no se usa"}
        with mock.patch.object(almacenamiento_config, "identidad_raiz", return_value=no_confiable):
            r = self.e(raiz=raiz)
        self.assertEqual(r["estado"], "sin_destino")
        self.assertIn("no está disponible", r["motivo"])
        self.assertFalse(r["aplicable"])

    def test_m2_enlace_al_mismo_binario_fijado_se_rechaza(self):
        """Un mantenedor sustituido por un enlace que apunta al MISMO binario fijado se rechaza por el flag
        `enlace` (la identidad se fija sobre un binario real, no sobre un enlace). Aquí el sha y la ruta
        canónica coinciden con el lock: solo el flag `enlace` lo detecta."""
        real = self.mantenedor("real-mantenedor")     # el binario fijado (ruta regular)
        self.semilla()
        self.fijar("mlx-serve", real)                 # el lock fija ruta y sha del binario real
        enlace = os.path.join(self.bin, "runtimes-locales")
        os.symlink(real, enlace)                      # el mantenedor esperado es ahora un enlace al mismo binario
        r = self.e()
        self.assertEqual(r["estado"], "identidad_distinta")
        self.assertIn("enlace simbólico", r["motivo"])
        self.assertFalse(r["aplicable"])
        d = self.doble()
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "identidad_distinta")
        self.assertEqual(d.llamadas, [])             # cero ejecuciones
        self.assertEqual(self.activa(os.path.join(self.raices, "mlx-serve")), "2.0.0")

    def test_m3_la_candidata_actual_no_es_un_nombre_de_version(self):
        """`actual`/`anterior` son nombres reservados (los enlaces del árbol), nunca una candidata.
        `_seguro` los excluye (`_RESERVADOS`), así que ninguno sirve como nombre de carpeta."""
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        for reservada in ("actual", "anterior"):
            with self.subTest(reservada=reservada):
                r = self.e(candidata=reservada)
                self.assertFalse(r["staging"]["disponible"])
                self.assertIn("no sirve como nombre de carpeta", r["staging"]["motivo"])

    # ── otros negativos y bordes ───────────────────────────────────────────────────────────────
    def test_bloqueo_registro_y_no_actualizador(self):
        self.mantenedor("splash-actualizar")
        self.semilla("splash", rel="splash/bin/python3")
        r = self.e("splash", candidata="1.4.0")
        self.assertEqual(r["estado"], "bloqueado")
        self.assertIn("pánico", r["motivo"])
        for motor in ("registro-puro", "no-existe"):
            self.assertEqual(self.e(motor)["estado"], "no_actualizador")

    def test_regresion_e_igual(self):
        ruta = self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", ruta)
        # la candidata explícita debe coincidir con el pin: el pin del registro se fija a 1.5.0
        self.registro["mlx-serve"]["origen"]["ultima_verificada"] = "1.5.0"
        self.assertEqual(self.e(candidata="1.5.0")["estado"], "regresion")
        self.registro["mlx-serve"]["origen"]["ultima_verificada"] = "2.1.0"
        self.semilla(instalada="2.1.0", anterior="2.0.0")
        self.assertEqual(self.e(candidata="2.1.0")["estado"], "al_dia")

    def test_candidata_insegura(self):
        self.mantenedor()
        self.semilla()
        self.fijar("mlx-serve", os.path.join(self.bin, "runtimes-locales"))
        r = self.e(candidata="../../fuera")
        self.assertFalse(r["staging"]["disponible"])
        self.assertIn("nombre de carpeta", r["staging"]["motivo"] or "")

    # ── decisión 1: flujo completo por el reconciliador ────────────────────────────────────────
    def test_flujo_completo_por_el_reconciliador(self):
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        # registro acotado al sandbox: splash declara una `raiz` real y no se sondea aquí
        reg = {"mlx-serve": self.registro["mlx-serve"], "registro-puro": self.registro["registro-puro"]}
        verif = {"raiz": raiz, "mantenedor": self.bin, "identidades_": self.identidades, "malas": set()}
        res = rec.estado(registro=reg, instalados={}, catalogo={}, politica={}, verificables=verif)
        fila = next(f for f in res["motores"] if f["id"] == "mlx-serve")
        self.assertEqual(fila["estado"], "externo")
        self.assertEqual(fila["verificable"]["estado"], "actualizacion")     # estado consume el verificable
        self.assertTrue(fila["verificable"]["aplicable"])
        self.assertIsNone(next(f for f in res["motores"] if f["id"] == "registro-puro")["verificable"])
        prep = rec.preparar({"motor": "mlx-serve"}, registro=reg, verificables=verif)
        self.assertTrue(prep["aplicable"] and "plan" in prep)
        d = self.doble(raiz=raiz)
        sal = rec.aplicar({"motor": "mlx-serve"}, registro=reg, lanzar=d, plazo=30, verificables=verif)
        self.assertEqual((sal["estado"], sal["al_dia"]), ("actualizada", True))
        self.assertEqual(self.activa(raiz), "2.1.0")
        # un motor que no es actualizador se difiere con motivo (el registro lo gestiona su rama)
        dif = rec.aplicar({"motor": "registro-puro"}, registro=reg, verificables=verif)
        self.assertEqual(dif["error"]["codigo"], "entrada")

    # ── La huella detecta una sustitución con tamaño y mtime conservados ──────────────────
    def test_la_huella_detecta_contenido_distinto_con_mismo_tamano_y_mtime(self):
        """Ataque conocido: sustituir el mantenedor por otro del mismo tamaño conservando el mtime. La
        clave de la caché lleva ctime e inodo, así que la huella se recalcula: el estado en vivo no
        queda obsoleto dentro del mismo proceso (quitar ctime de la clave hace fallar esta prueba)."""
        ruta = self.mantenedor("runtimes-locales", script="AAAA")
        h1 = av.huella(ruta)
        st = os.stat(ruta)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("BBBB")                                      # mismo tamaño, contenido distinto
        os.utime(ruta, ns=(st.st_atime_ns, st.st_mtime_ns))      # conserva el mtime; el ctime no
        h2 = av.huella(ruta)
        self.assertEqual(len(h1), 64)
        self.assertNotEqual(h1, h2)

    # ── La puerta única de vetos manda; aquí no hay vetos propios ──────────────────
    def test_el_veto_de_a37_bloquea_qwegn(self):
        """Con la entrada real de qwegn, pero sin verificación, la puerta de vetos veta: no aplicable
        y cero ejecuciones del mantenedor. El motivo es el del veto, no uno propio."""
        with open(motores.REGISTRO, encoding="utf-8") as f:   # El fichero se cierra
            real = json.load(f)
        q = real.get("qwegn")
        self.assertIsNotNone(q, "el registro real debe declarar qwegn")
        q["mantenimiento"].update(verificacion=None, motivo="sin verificación")
        reg = {"qwegn": q}
        raiz = os.path.join(self.raices, "qwegn")
        os.makedirs(raiz, exist_ok=True)
        self.identidades["qwegn"] = {"sha256": "0" * 64, "ruta": "/no-existe", "args": []}
        r = av.estado("qwegn", raiz=raiz, registro=reg, identidades_=self.identidades, malas=set())
        self.assertEqual(r["estado"], "sin_garantias")
        self.assertFalse(r["aplicable"])
        d = DobleMantenedor(raiz, "qwg", "1.0.0")
        res = av.aplicar("qwegn", lanzar=d, raiz=raiz, registro=reg,
                         identidades_=self.identidades, malas=set(), plazo=30)
        self.assertFalse(res["aplicable"])
        self.assertEqual(d.llamadas, [])                         # cero ejecuciones del mantenedor

    def test_la_candidata_sale_de_a37_no_de_un_pin_propio(self):
        """Caso A: fijada 2.1.0 pero solo se verificó 2.0.5 (canal última-estable-verificada). La
        candidata es la verificada (2.0.5), no la 2.1.0, que nunca se verificó."""
        self.registro["caso-a"] = {**BASE, "nombre": "Caso A",
            "origen": {"tipo": "github-release", "repo": "ddalcu/mlx-serve",
                       "canal": motores.CANAL_VERIFICADA, "version_fijada": "2.1.0",
                       "ultima_verificada": "2.0.5"}}
        self.semilla("caso-a", instalada="2.0.0", rel="mlx-serve")
        self.fijar("caso-a", self.mantenedor("runtimes-locales"))
        r = self.e("caso-a")
        self.assertEqual(r["candidata"], "2.0.5")                 # la verificada, no la 2.1.0
        self.assertNotEqual(r["candidata"], "2.1.0")

    # ── Candado por motor; dos llamadas concurrentes no se pisan ──────────────────────────
    def test_el_candado_impide_dos_ciclos_a_la_vez(self):
        import threading
        ruta = self.mantenedor("runtimes-locales")
        raiz = self.semilla("mlx-serve", instalada="2.0.0")
        self.fijar("mlx-serve", ruta)
        d = self.doble("mlx-serve", raiz=raiz)
        dentro = threading.Event()     # la primera pasada del mantenedor ya entró (candado tomado)
        salir = threading.Event()      # se la permite terminar

        def lanzar(orden, plazo):
            res = d(orden, plazo)
            if "--staging" in orden:                 # la pasada del mantenedor se sostiene con el candado
                dentro.set()
                salir.wait(timeout=30)
            return res

        resultados = []
        t1 = threading.Thread(target=lambda: resultados.append(self.a("mlx-serve", lanzar=lanzar)))
        t1.start()
        self.assertTrue(dentro.wait(timeout=30), "la primera pasada no llegó al mantenedor")
        t2 = threading.Thread(target=lambda: resultados.append(self.a("mlx-serve", lanzar=lanzar)))
        t2.start()
        t2.join(timeout=30)
        salir.set()
        t1.join(timeout=30)
        estados = [r.get("estado") for r in resultados]
        self.assertEqual(estados.count("en_marcha"), 1)           # la concurrente salió con causa
        pasadas = [c for c in d.llamadas if "--staging" in c]
        self.assertLessEqual(len(pasadas), 1)                     # nunca dos mantenedores a la vez

    # ── El residuo .actual.<pid>.tmp de una tarea muerta se barre ─────────────────────────
    def test_el_barrido_retira_el_residuo_actual_tmp_viejo(self):
        ruta = self.mantenedor("runtimes-locales")
        raiz = self.semilla("mlx-serve", instalada="2.0.0")
        self.fijar("mlx-serve", ruta)
        residuo = os.path.join(raiz, ".actual.4242.tmp")
        with open(residuo, "w", encoding="utf-8") as f:
            f.write("x")
        viejo = time.time() - av.VIEJO_PRIVADO - 10
        os.utime(residuo, (viejo, viejo))
        sal = self.a("mlx-serve", lanzar=self.doble("mlx-serve", raiz=raiz))
        self.assertEqual(sal["estado"], "actualizada")
        self.assertFalse(os.path.exists(residuo))                 # el residuo viejo se retiró

    # ── Un VERSION con bytes no UTF-8 no deja escapar una excepción ────────────────────────
    def test_version_no_utf8_retira_el_staging(self):
        """Leer el marcador VERSION con bytes no UTF-8 (UnicodeDecodeError, un ValueError) no
        escapa al llamador: se retira el staging, se devuelve causa y el activo queda intacto."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        d.mantenedor = "marcador_malo"
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "fallido", sal.get("motivo"))
        self.assertIn("VERSION", sal.get("motivo") or "")
        self.assertFalse(os.path.exists(os.path.join(raiz, "2.1.0.incoming")))   # staging retirado
        self.assertEqual(self.activa(raiz), "2.0.0")                              # activo intacto
        self.assertFalse(sal["aplicable"])

    # ── Un nieto que hereda la stdout no retrasa el resultado ──────────────────────────────
    def test_un_nieto_que_hereda_la_salida_no_retrasa_el_resultado(self):
        """La salida del mantenedor va a un fichero (no a un pipe), así que `wait()` devuelve al
        salir el líder y un nieto que hereda la stdout y sigue vivo no obliga a esperar el plazo."""
        script = self.mantenedor("nieto-hereda", "#!/bin/sh\n( sleep 30 ) &\nexit 0\n")
        t0 = time.time()
        res = av._lanzar([script], plazo=5)
        elapsed = time.time() - t0
        self.assertEqual(res.get("codigo"), 0)
        self.assertNotIn("timeout", res)
        self.assertLess(elapsed, 3)               # rápido: no espera al nieto (con pipe habría esperado el plazo)

    def test_m2_mkstemp_usa_la_raiz_brida_tmp(self):
        """El log del mantenedor se crea directamente bajo `rutas.BRIDA_TMP` y se retira al terminar."""
        temporal = os.path.join(self.base, "brida-tmp")
        os.makedirs(temporal, mode=0o700)
        real_mkstemp = tempfile.mkstemp
        visto = {}

        def espiar_mkstemp(*args, **kwargs):
            visto["dir"] = kwargs.get("dir")
            fd, ruta = real_mkstemp(*args, **kwargs)
            visto["ruta"] = ruta
            return fd, ruta

        with mock.patch.object(av.rutas, "BRIDA_TMP", temporal), \
                mock.patch.object(av.ejecucion.tempfile, "mkstemp", new=espiar_mkstemp):
            res = av._lanzar(["/bin/sh", "-c", "printf listo"], plazo=5)
        self.assertEqual(res.get("codigo"), 0)
        self.assertEqual(visto.get("dir"), temporal)
        self.assertEqual(os.path.dirname(visto["ruta"]), temporal)
        self.assertFalse(os.path.exists(visto["ruta"]))

    def test_m2_mkstemp_crea_brida_tmp_si_no_existe(self):
        """Importante 1: si `rutas.BRIDA_TMP` no existe todavía, `_lanzar` lo crea (0700) y valida
        antes de llamar a `mkstemp(dir=rutas.BRIDA_TMP)`."""
        temporal = os.path.join(self.base, "brida-tmp-inexistente")
        self.assertFalse(os.path.exists(temporal))
        with mock.patch.object(av.rutas, "BRIDA_TMP", temporal):
            res = av._lanzar(["/bin/sh", "-c", "printf creado"], plazo=5)
        self.assertEqual(res.get("codigo"), 0, res.get("salida"))
        self.assertEqual(res.get("salida"), "creado")
        self.assertTrue(os.path.isdir(temporal))
        self.assertEqual(os.lstat(temporal).st_mode & 0o777, 0o700)
        self.assertEqual(os.listdir(temporal), [])

    def test_m2_mkstemp_rechaza_brida_tmp_inseguro(self):
        """Importante 1: un `BRIDA_TMP` escribible por otros se rechaza cerrado antes de ejecutar nada."""
        temporal = os.path.join(self.base, "brida-tmp-abierto")
        os.makedirs(temporal, mode=0o777)
        os.chmod(temporal, 0o777)
        marca = os.path.join(self.base, "ejecutado")
        with mock.patch.object(av.rutas, "BRIDA_TMP", temporal):
            res = av._lanzar(["/bin/sh", "-c", f"touch {marca}"], plazo=5)
        self.assertIsNone(res.get("codigo"))
        self.assertIn("seguro", res.get("salida") or "")
        self.assertFalse(os.path.exists(marca))

    # ── El barrido reconoce los enlaces temporales reales de `_enlazar_atomic` ─────────────
    def test_el_barrido_retira_enlaces_temporales_reales(self):
        """Con `os.lstat` (no sigue el enlace) el barrido retira un `.actual.<pid>.tmp` viejo cuyo
        destino es reciente y un `.anterior.<pid>.tmp` viejo y colgante; el destino reciente
        sobrevive."""
        raiz = self.semilla()
        viejo = time.time() - av.VIEJO_PRIVADO - 10
        destino_reciente = os.path.join(raiz, "2.0.0")
        temporal_actual = os.path.join(raiz, f".actual.{os.getpid()}.tmp")
        os.symlink(destino_reciente, temporal_actual)
        os.utime(temporal_actual, (viejo, viejo), follow_symlinks=False)   # el ENLACE es viejo
        temporal_anterior = os.path.join(raiz, f".anterior.{os.getpid() + 1}.tmp")
        os.symlink(os.path.join(raiz, "no-existe"), temporal_anterior)    # colgante
        os.utime(temporal_anterior, (viejo, viejo), follow_symlinks=False)
        av._barrar_privados(raiz)
        self.assertFalse(os.path.lexists(temporal_actual))     # el enlace viejo con destino reciente se retira
        self.assertFalse(os.path.lexists(temporal_anterior))    # el colgante se retira (lstat no lanza)
        self.assertTrue(os.path.isdir(destino_reciente))        # el destino recente sobrevive

    # ── Un humo que sale con 0 pero no declara la versión no pasa ──────────────────────────
    def test_el_humo_que_no_declara_la_version_falla(self):
        """Un binario que sale con 0 pero no declara la candidata no pasa el humo: el ciclo
        aborta y el activo queda intacto."""
        ruta = self.mantenedor()
        raiz = self.semilla()
        self.fijar("mlx-serve", ruta)
        d = self.doble(raiz=raiz)
        d.humo_candidata_salida = ""          # sale con 0 pero no declara la versión
        sal = self.a(lanzar=d)
        self.assertEqual(sal["estado"], "fallido", sal.get("motivo"))
        self.assertIn("humo", sal.get("motivo") or "")
        self.assertEqual(self.activa(raiz), "2.0.0")   # el activo intacto

    # ── La versión del humo se compara como token completo, no por subcadena ───────────
    def test_humo_compara_version_como_token(self):
        """«1.1» no coincide con «1.10.0» (un prefijo falso no pasa); «v1.1» sí pasa para «1.1»
        (prefijo «v» admitido) y «1.2.0» pasa para «1.2.0» (coincidencia exacta)."""
        lanzar_prefijo = lambda orden, plazo: {"codigo": 0, "salida": "tool 1.10.0"}
        self.assertFalse(av._humo(lanzar_prefijo, "/bin/true", 5, esperada="1.1")[0])
        lanzar_v = lambda orden, plazo: {"codigo": 0, "salida": "tool v1.1"}
        self.assertTrue(av._humo(lanzar_v, "/bin/true", 5, esperada="1.1")[0])
        lanzar_exacta = lambda orden, plazo: {"codigo": 0, "salida": "1.2.0"}
        self.assertTrue(av._humo(lanzar_exacta, "/bin/true", 5, esperada="1.2.0")[0])

    # ── El staging huérfano se barre sea cual sea la candidata ────────────────────────────
    def test_el_barrido_retira_staging_huerfano_de_otra_candidata(self):
        """Un `<candidata>.incoming` de una tarea muerta se barre aunque la siguiente candidata
        tenga otro nombre (bajo el candado, todo `.incoming` que queda es huérfano)."""
        raiz = self.semilla()
        huerfano = os.path.join(raiz, "9.9.9.incoming")
        os.makedirs(huerfano)
        with open(os.path.join(huerfano, "VERSION"), "w", encoding="utf-8") as f:
            f.write("9.9.9\n")
        av._barrar_privados(raiz)
        self.assertFalse(os.path.exists(huerfano))              # el staging huérfano se retira


if __name__ == "__main__":
    unittest.main()
