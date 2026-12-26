"""El estado y los registros de firma van al volumen; secretos al HOME.

- Sin volumen de datos válido (ninguno, uno sin marcadores, o dos) nada se crea: ni en el HOME ni en
  un placeholder. La raíz no cae a `~/` ni a otro volumen con `AI/`.
- Con un volumen válido, el estado compartido cuelga de él y no del HOME.
- Las claves privadas, tokens y credenciales se quedan en el HOME 0700; los registros/auditoría de firma
  se comparten en el estado de la biblioteca.

La migración del estado heredado tiene su propia prueba: `test_migracion_estado`.
Cada caso corre en un subproceso con HOME, configuración y raíz de volúmenes propios dentro de un
directorio temporal: ninguna prueba toca el HOME real ni el volumen real.
"""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
import unittest
from pathlib import Path

from gestor_modelos.pruebas._volumen_aislado import LIB, EntornoVolumen, _arbol, _correr, _entorno


class TestSinVolumenDeDatos(EntornoVolumen):
    def _comprobar_sin_volumen_valido(self):
        # Un volumen de prueba es propiedad del usuario; elimina ACL heredadas antes de imitar /Volumes, que no
        # permite crear entradas. chmod -N afecta solo al directorio sintético de este caso.
        os.chmod(self.vols, 0o555)
        subprocess.run(["/bin/chmod", "-N", self.vols], check=True, capture_output=True)
        origen = os.path.join(self.casa, ".local", "state", "modelos-motores")
        os.makedirs(origen, mode=0o700)
        with open(os.path.join(origen, "cursor.key"), "w", encoding="utf-8") as archivo:
            archivo.write("clave-sintetica")
        antes = _arbol(self.vols)
        casa_antes = _arbol(self.casa)

        res = self._correr("estado,exigir,migrar,makedirs,escribir")

        self.assertIn("__nvme_no_montado__", res["nvme"])
        # La ruta del estado cuelga del placeholder: nunca del HOME, y el import no falla.
        self.assertIn("__nvme_no_montado__", res["estado_dir"])
        self.assertFalse(res["estado_dir"].startswith(self.casa))
        for op in ("exigir", "migrar"):
            self.assertEqual(res[op].get("error"), "SinNvme", f"{op}: {res[op]}")
        self.assertIn(
            "error", res["makedirs"], "el escritor seguro no debe crear el placeholder"
        )
        self.assertIn("error", res["escribir"], "escribir en el estado debe fallar")
        self.assertEqual(_arbol(self.vols), antes, "no debe crearse nada en el volumen")
        self.assertEqual(
            _arbol(self.casa), casa_antes, "no debe tocarse el estado heredado del HOME"
        )

    def test_un_volumen_con_AI_sin_marcadores_no_sirve(self):
        os.makedirs(
            os.path.join(self.vols, "Otro", "AI")
        )  # un volumen cualquiera con «AI/»
        self._comprobar_sin_volumen_valido()

    def test_un_AI_sustituto_sin_marcadores_no_sirve(self):
        os.makedirs(
            os.path.join(self.vols, "AI", "AI")
        )  # un volumen llamado «AI», sin marcadores de Brida
        self._comprobar_sin_volumen_valido()

    def test_sin_ningun_volumen_no_se_crea_nada(self):
        os.chmod(self.vols, 0o555)
        subprocess.run(["/bin/chmod", "-N", self.vols], check=True, capture_output=True)
        res = self._correr("makedirs,escribir")
        self.assertIn("error", res["makedirs"])
        self.assertIn("error", res["escribir"])
        self.assertEqual(_arbol(self.casa), [])

    def test_dos_volumenes_validos_no_se_eligen_por_azar(self):
        self._volumen_datos("Datos")
        self._volumen_datos("Copia")
        os.chmod(self.vols, 0o555)
        res = self._correr("escribir,exigir")
        self.assertIn("__nvme_no_montado__", res["nvme"])
        self.assertIn("error", res["escribir"])
        self.assertEqual(res["exigir"]["error"], "SinNvme")
        self.assertEqual(_arbol(self.casa), [])


    def test_un_marcador_que_existe_nunca_es_destino_de_escritura(self):
        """Un proceso con permisos (root) podría crear `/Volumes/__nvme_no_montado__`; aunque exista, es el marcador
        de «sin volumen» y el escritor común se niega antes de crear nada."""
        os.chmod(self.vols, 0o755)
        self.assertTrue(os.path.isdir(self.placeholder))  # `setUp` lo deja creado, como si lo hubiera creado root
        marcador_antes = _arbol(self.placeholder)
        casa_antes = _arbol(self.casa)

        res = self._correr("exigir,makedirs,escribir", env_extra={"RUTAS_TEST_SIN_VOLUMEN": "0"})

        self.assertEqual(res["nvme"], self.placeholder)
        for op in ("exigir", "makedirs", "escribir"):
            # Normalizar el resultado antes de la aserción: si la mutación hace que la operación
            # devuelva texto en lugar de lanzar, la prueba debe fallar con un mensaje claro (qué
            # pasó), no con un AttributeError opaco.
            res_op = res[op]
            if not isinstance(res_op, dict):
                self.fail(f"{op}: se esperaba un dict con 'error', llegó: {res_op!r}")
            self.assertEqual(res_op.get("error"), "SinNvme", f"{op}: {res_op}")
        self.assertEqual(_arbol(self.placeholder), marcador_antes, "no debe crearse nada bajo el marcador")
        self.assertEqual(_arbol(self.casa), casa_antes)


class TestSecretosEnModoPruebaYProduccion(EntornoVolumen):
    """En modo prueba los secretos viven dentro del sandbox sea cual sea HOME; en producción, en el HOME."""

    _ESCRITORES = "writer_cursor,writer_proxy,writer_sello,writer_haru,writer_voz,writer_vlm"

    def setUp(self):
        super().setUp()
        self._volumen_datos("Datos")
        self.gestor_prueba = os.path.join(self.vols, ".brida-tmp", "pruebas-gestor", "caso")
        os.makedirs(self.gestor_prueba)
        self.gestor_prueba = os.path.realpath(self.gestor_prueba)

    def _secretos_bajo(self, raiz):
        from gestor_modelos import rutas

        return sorted(
            os.path.relpath(os.path.join(base, n), raiz)
            for base, _d, archivos in os.walk(raiz)
            for n in archivos
            if rutas.es_sensible(n)
        )

    def test_en_modo_prueba_ningun_secreto_aparece_bajo_el_home_y_todos_quedan_en_el_sandbox(self):
        # `self.casa` hace de HOME real: GESTOR_PRUEBA con ese HOME es válido, pero no recibe nada.
        res = self._correr(self._ESCRITORES, env_extra={"GESTOR_PRUEBA": self.gestor_prueba})
        for op in self._ESCRITORES.split(","):
            self.assertIn(res[op], ("ok",), f"{op}: {res[op]}")
        privada = os.path.join(self.gestor_prueba, "firmas-privadas")
        self.assertEqual(res["firmas_dir"], privada)
        self.assertEqual(_arbol(self.casa), [], "el HOME de referencia recibió escrituras")
        esperados = {
            "cursor.key", "firma-sello.json", "haru-servicio.token", "voz-servicio.token", "vlm-servicio.token",
            "proxy-http-credencial.txt",
        }
        self.assertTrue(esperados <= set(self._secretos_bajo(privada)), self._secretos_bajo(privada))
        self.assertEqual(os.stat(privada).st_mode & 0o777, 0o700)
        for nombre in self._secretos_bajo(privada):
            self.assertEqual(os.stat(os.path.join(privada, nombre)).st_mode & 0o777, 0o600, nombre)
        # Ni en el estado compartido del sandbox ni en el volumen de datos.
        fuera = [n for n in self._secretos_bajo(self.gestor_prueba) if not n.startswith("firmas-privadas" + os.sep)]
        self.assertEqual(fuera, [])
        self.assertEqual(self._secretos_bajo(os.path.join(self.vols, "Datos")), [])

    def test_la_carpeta_privada_del_sandbox_no_se_recorre_a_traves_de_un_enlace(self):
        trampa = os.path.join(self._tmp, "trampa")
        os.makedirs(trampa)
        os.symlink(trampa, os.path.join(self.gestor_prueba, "firmas-privadas"))
        res = self._correr("writer_cursor,writer_proxy", env_extra={"GESTOR_PRUEBA": self.gestor_prueba})
        for op in ("writer_cursor", "writer_proxy"):
            self.assertIn("error", res[op], f"{op}: escribió a través de un enlace: {res[op]}")
        self.assertEqual(os.listdir(trampa), [])

    def test_la_carpeta_del_sandbox_cuenta_como_privada_con_propietario_comprobado(self):
        privada = os.path.join(self.gestor_prueba, "firmas-privadas")
        res = self._correr_codigo(
            "import json, os\nfrom gestor_modelos import rutas\n"
            "print(json.dumps({'sandbox': rutas.es_ruta_privada_home(os.path.join(rutas.carpeta_firmas(), 'cursor.key')),"
            " 'compartido': rutas.es_ruta_privada_home(os.path.join(rutas.ESTADO, 'trabajos.json'))}))",
            env_extra={"GESTOR_PRUEBA": self.gestor_prueba},
        )
        self.assertEqual(res, {"sandbox": True, "compartido": False})
        self.assertFalse(os.path.lexists(privada), "preguntar por la ruta no crea nada")

    def test_la_carpeta_privada_existente_queda_en_0700_tras_escribir(self):
        """escribir_sensible corrige el modo de una carpeta privada preexistente.

        La prueba escribe sobre una carpeta privada ya creada con 0755, sin llamar a asegurar_firmas
        primero: si escribir_sensible no corrige el modo, la carpeta queda en 0755.
        """
        privada = os.path.join(self.gestor_prueba, "firmas-privadas")
        os.makedirs(privada, mode=0o755)
        os.chmod(privada, 0o755)
        res = self._correr_codigo(
            "import json, os, stat\nfrom gestor_modelos import rutas\n"
            "rutas.escribir_sensible(rutas.estado_firmas('cursor.key'), 'clave-sintetica')\n"
            "print(json.dumps({'modo': stat.S_IMODE(os.stat(rutas.FIRMAS_PRUEBA).st_mode)}))",
            env_extra={"GESTOR_PRUEBA": self.gestor_prueba},
        )
        self.assertEqual(res["modo"], 0o700, res)
        self.assertEqual(
            stat.S_IMODE(os.stat(os.path.join(privada, "cursor.key")).st_mode), 0o600
        )

    def test_estado_firmas_es_la_carpeta_privada_del_sandbox_en_modo_prueba(self):
        """En modo prueba, ESTADO_FIRMAS es la carpeta privada del sandbox, no el HOME."""
        from gestor_modelos import rutas
        self.assertTrue(rutas.PRUEBA)
        self.assertEqual(rutas.ESTADO_FIRMAS, rutas.FIRMAS_PRUEBA)
        self.assertTrue(
            rutas.FIRMAS_PRUEBA.startswith(rutas.PRUEBA),
            f"FIRMAS_PRUEBA {rutas.FIRMAS_PRUEBA} fuera de {rutas.PRUEBA}",
        )

    def test_en_produccion_los_secretos_siguen_en_el_home_y_nunca_en_el_volumen(self):
        raiz = os.path.join(self.vols, "Datos")
        res = self._correr(self._ESCRITORES)
        for op in self._ESCRITORES.split(","):
            self.assertEqual(res[op], "ok", f"{op}: {res[op]}")
        base = os.path.join(self.casa, ".local", "state", "modelos-motores")
        self.assertEqual(res["firmas_dir"], base)
        self.assertEqual(os.stat(base).st_mode & 0o777, 0o700)
        secretos = self._secretos_bajo(base)
        self.assertTrue(
            {"cursor.key", "firma-sello.json", "haru-servicio.token", "proxy-http-credencial.txt"} <= set(secretos), secretos
        )
        for nombre in secretos:
            self.assertEqual(os.stat(os.path.join(base, nombre)).st_mode & 0o777, 0o600, nombre)
        self.assertEqual(self._secretos_bajo(raiz), [], "ningún secreto en el volumen de datos")
        self.assertFalse(os.path.lexists(os.path.join(base, "firmas-privadas")))


class TestVolumenDeDatosValido(EntornoVolumen):
    def test_clasificador_distingue_tokens_de_nombres_legitimos(self):
        from gestor_modelos import rutas

        self.assertTrue(rutas.es_sensible("haru-servicio.token"))
        self.assertTrue(rutas.es_sensible("proxy_auth-token.txt"))
        self.assertFalse(rutas.es_sensible("tokenizer.json"))

    def test_home_con_alias_sin_resolver_se_abre_sin_seguir_aliases(self):
        """Un HOME que contiene un alias (como /var -> /private/var) no debe confundir el anclaje.

        La prueba crea su propio alias dentro del temporal, sin depender de que TMPDIR esté bajo /var,
        así nunca se omite en silencio.
        """
        self._volumen_datos("Datos")
        real = os.path.join(self._tmp, "home-real")
        os.makedirs(real)
        alias = os.path.join(self._tmp, "var-alias")
        os.symlink(real, alias)
        home_var = os.path.join(alias, "casa")
        os.makedirs(home_var)
        try:
            self.assertNotEqual(
                home_var,
                os.path.realpath(home_var),
                "el fixture debe conservar el alias sin resolver",
            )
            resultado = _correr("writer_cursor", home_var, self.cfg, self.vols)[
                "writer_cursor"
            ]
            self.assertEqual(resultado, "ok")
            cursor = os.path.join(
                home_var, ".local", "state", "modelos-motores", "cursor.key"
            )
            self.assertTrue(os.path.isfile(cursor))
            self.assertEqual(os.stat(cursor).st_mode & 0o777, 0o600)
        finally:
            shutil.rmtree(home_var, ignore_errors=True)

    def test_el_estado_compartido_cuelga_del_volumen_y_no_del_home(self):
        raiz = self._volumen_datos("Datos")
        os.makedirs(os.path.join(self.vols, "Otro", "AI"))  # ignorado: sin marcadores

        res = self._correr("estado,ruta_compartida")

        self.assertEqual(res["nvme"], os.path.join(raiz, "AI"))
        self.assertEqual(
            res["estado"],
            os.path.join(raiz, "AI", "estado", "modelos-motores", "trabajos"),
        )
        self.assertEqual(
            res["ruta_compartida"],
            os.path.join(raiz, "AI", "estado", "modelos-motores", "trabajos.json"),
        )
        self.assertEqual(
            _arbol(self.casa), [], "las rutas no crean nada, y no escriben en el HOME"
        )

    def test_los_registros_de_firma_cuelgan_del_volumen(self):
        raiz = self._volumen_datos("Datos")
        res = self._correr("firmas,ruta_lock_firma")
        directorio = os.path.join(raiz, "AI", "estado", "modelos-motores")
        self.assertEqual(res["firmas"], os.path.join(directorio, "firma-brida.json"))
        self.assertEqual(
            res["ruta_lock_firma"], os.path.join(directorio, "firma-brida.json.lock")
        )
        self.assertTrue(
            res["firmas"].startswith(raiz),
            "los registros de firma se comparten en DiscoTrabajo",
        )

    def test_criterio_firmas_completo_separa_registros_compartidos_y_secretos(self):
        raiz = self._volumen_datos("Datos")

        rutas = self._correr("rutas_firmas")["rutas_firmas"]

        for nombre in (
            "firma-brida.json",
            "firma-brida-auditoria.jsonl",
            "firma-nonces.json",
            "firma-operador.json",
        ):
            self.assertTrue(rutas[nombre].startswith(os.path.join(raiz, "AI")), nombre)
        secretos_base = os.path.join(self.casa, ".local", "state", "modelos-motores")
        for nombre in ("firma-sello.json", "cursor.key", "proxy-http-credencial.txt"):
            self.assertEqual(os.path.dirname(rutas[nombre]), secretos_base, nombre)
        self.assertFalse(
            os.path.lexists(os.path.join(self.casa, ".local", "state", "brida-firmas"))
        )

    def test_escribir_un_registro_no_cambia_permisos_del_estado_compartido(self):
        self._volumen_datos("Datos")
        res = self._correr("writer_registro_permisos")
        self.assertEqual(res["writer_registro_permisos"], 0o755)

    def test_el_bloqueo_del_registro_de_firmas_crea_su_lock_en_el_volumen(self):
        raiz = self._volumen_datos("Datos")
        res = self._correr("bloquear_firmas")
        self.assertEqual(res["bloquear_firmas"], "ok", res)
        directorio = os.path.join(raiz, "AI", "estado", "modelos-motores")
        self.assertEqual(os.stat(directorio).st_mode & 0o777, 0o700)
        self.assertTrue(
            os.path.isfile(os.path.join(directorio, "firma-brida.json.lock"))
        )
        self.assertEqual(
            _arbol(self.casa), [], "el registro compartido no crea archivos en el HOME"
        )


class TestHomeAjenoSinVolumenConfigurado(EntornoVolumen):
    """Un HOME desechable con el volumen solo autodetectado no comparte el registro real de firmas.

    Antes el registro de claves vivía en el HOME: una prueba de integración con HOME temporal (la de
    `ContratoFirmaTests`, o una biblioteca superpuesta) arrancaba sin clave. Con el estado compartido en el
    volumen, ese HOME leía y escribía el registro real. Aquí no hay `raices.json` (el volumen se autodetecta, de
    solo lectura en estas pruebas): el estado compartido debe colgar del HOME ajeno.
    """

    _CODIGO = (
        "import json, os\n"
        "from gestor_modelos import firmas, rutas\n"
        "print(json.dumps({'ajeno': rutas.home_ajeno(), 'estado': rutas.ESTADO,\n"
        "  'registro': rutas.estado('firma-brida.json'), 'auditoria': rutas.estado('firma-brida-auditoria.jsonl'),\n"
        "  'trabajos': rutas.estado('trabajos.json'), 'secreto': rutas.estado('firma-sello.json'),\n"
        "  'registrada': firmas.estado()['registrada']}))\n"
    )

    def _correr_con_raices(self, raices=None) -> dict:
        """Corre el fragmento con HOME ajeno; `raices` es el contenido de raices.json (None = sin archivo)."""
        env = _entorno(self.casa, self.cfg, self.vols)  # deja un raices.json con «nvme»: se sustituye o se quita
        ruta = os.path.join(self.cfg, "raices.json")
        if raices is None:
            os.remove(ruta)
        else:
            with open(ruta, "w", encoding="utf-8") as archivo:
                json.dump(raices, archivo)
        proc = subprocess.run(
            [sys.executable, "-c", self._CODIGO], env=env, capture_output=True, text=True, timeout=60, cwd=self._tmp
        )
        if proc.returncode != 0:
            raise AssertionError(f"el subproceso falló (rc={proc.returncode}): {proc.stderr}")
        return json.loads(proc.stdout.strip().splitlines()[-1])

    def test_el_estado_y_el_registro_de_firmas_cuelgan_del_home_ajeno_y_no_del_volumen(self):
        res = self._correr_con_raices(None)
        casa_estado = os.path.join(self.casa, ".local", "state", "modelos-motores-aislado")
        self.assertTrue(res["ajeno"])
        self.assertEqual(res["estado"], casa_estado)
        self.assertEqual(res["registro"], os.path.join(casa_estado, "firma-brida.json"))
        self.assertEqual(res["auditoria"], os.path.join(casa_estado, "firma-brida-auditoria.jsonl"))
        self.assertEqual(res["trabajos"], os.path.join(casa_estado, "trabajos.json"))
        # Los secretos siguen en el HOME privado, nunca en la carpeta del estado compartido.
        self.assertEqual(
            res["secreto"], os.path.join(self.casa, ".local", "state", "modelos-motores", "firma-sello.json")
        )
        self.assertFalse(res["registrada"], "un HOME ajeno no hereda la clave registrada del volumen real")
        self.assertEqual(_arbol(self.casa), [], "consultar las rutas no crea nada en el HOME")

    def test_un_estado_explicito_en_raices_json_manda_sobre_el_aislamiento(self):
        destino = os.path.join(self._tmp, "estado-elegido")
        os.makedirs(destino)
        self.assertEqual(self._correr_con_raices({"estado": destino})["estado"], destino)

    def test_un_volumen_configurado_conserva_el_estado_compartido_en_el_volumen(self):
        raiz = self._volumen_datos("Datos")
        res = self._correr_con_raices({"nvme": os.path.join(raiz, "AI")})
        self.assertEqual(res["estado"], os.path.join(raiz, "AI", "estado", "modelos-motores"))


class TestSinRutasPersonalesFijas(unittest.TestCase):
    def test_el_codigo_no_fija_ni_el_usuario_ni_el_volumen_del_autor(self):
        codigo = (Path(LIB) / "gestor_modelos" / "rutas.py").read_text(encoding="utf-8")
        for literal in ("/Users/", '"/Volumes/'):
            self.assertNotIn(literal, codigo, f"rutas.py no debe fijar «{literal}»")


if __name__ == "__main__":
    unittest.main()
