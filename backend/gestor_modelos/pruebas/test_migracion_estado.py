"""Migración del estado heredado al volumen y separación de secretos.

Prueba la vía real (`migracion_estado.migrar` y `revertir` en un subproceso con HOME y volumen temporales):
- copia el estado compartido y los registros públicos de firma a la biblioteca;
- deja `~/.local/state/modelos-motores` como carpeta real con solo los secretos (0700/0600);
- la copia `.heredado` conserva el estado público y ningún secreto;
- es idempotente, no publica nada a medias si falla la copia, se niega con un escritor activo o con un
  destino ajeno, y `revertir` devuelve el directorio original con los secretos actuales.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import unittest

from gestor_modelos import rutas
from gestor_modelos.pruebas._volumen_aislado import SIN_ANCLA, EntornoVolumen, _arbol, _entorno

# Contrato de secretos de Brida: nombres que NUNCA pueden salir del HOME, escritos a mano y sin pasar por el
# clasificador productivo (`rutas.es_sensible`), que es lo que se comprueba contra ellos.
SECRETOS_CONOCIDOS = {
    "cursor.key": "k" * 32,
    "firma-sello.json": "contenido-sello-sintetico",
    "haru-servicio.token": "token-haru-sintetico",
    "voz-servicio.token": "token-voz-sintetico",
    "vlm-servicio.token": "token-vlm-sintetico",
    "proxy-http-credencial.txt": "usuario:clave-http",
    "proxy-https-credencial.txt": "usuario:clave-https",
}


class TestMigracion(EntornoVolumen):
    @property
    def firmas(self):
        """Carpeta real de secretos: siempre la ruta antigua del HOME, nunca una copia."""
        return self.origen

    def _preparar(self):
        """Estado heredado realista en el HOME y volumen de datos válido."""
        raiz = self._volumen_datos("Datos")
        self.destino = os.path.join(raiz, "AI", "estado", "modelos-motores")
        self.origen = os.path.join(self.casa, ".local", "state", "modelos-motores")
        self.registros = self.destino
        os.makedirs(os.path.join(self.origen, "trabajos"))
        os.makedirs(os.path.join(self.origen, "subdir"))
        self._escribir(
            os.path.join(self.origen, "trabajos", "t1.json"), '{"origen": "heredado"}'
        )
        self._escribir(os.path.join(self.origen, "descargas.json"), '{"cola": []}')
        self._escribir(os.path.join(self.origen, "subdir", "x"), "x")
        clave = os.path.join(self.origen, "firma-brida.json")
        self._escribir(clave, '{"clave": "secreta"}', 0o600)
        self._escribir(clave + ".lock", "", 0o600)
        self._escribir(os.path.join(self.origen, "cursor.key"), "k" * 32, 0o600)
        os.symlink("firma-brida.json", os.path.join(self.origen, "enlace"))
        return raiz

    @staticmethod
    def _escribir(ruta, texto, modo=None):
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(texto)
        if modo is not None:
            os.chmod(ruta, modo)

    def _leer(self, ruta):
        with open(ruta, encoding="utf-8") as f:
            return f.read()

    def _secretos_en(self, raiz):
        """Oráculo independiente del clasificador productivo: nombres sensibles conocidos por contrato."""
        conocidos = {
            "cursor.key", "firma-sello.json", "haru-servicio.token", "voz-servicio.token",
            "vlm-servicio.token", "proxy-http-credencial.txt", "proxy-https-credencial.txt",
        }
        encontrados = []
        for base, _dirs, archivos in os.walk(raiz):
            for nombre in archivos:
                if nombre in conocidos or nombre.endswith("-servicio.token"):
                    encontrados.append(
                        os.path.relpath(os.path.join(base, nombre), raiz)
                    )
        return sorted(encontrados)

    def _contiene_texto(self, raiz, aguja):
        """Ruta del primer archivo bajo `raiz` cuyo contenido contiene `aguja`, o None."""
        for base, _dirs, archivos in os.walk(raiz):
            for nombre in archivos:
                ruta = os.path.join(base, nombre)
                if os.path.islink(ruta):
                    continue
                try:
                    with open(ruta, "rb") as archivo:
                        if aguja.encode("utf-8") in archivo.read():
                            return ruta
                except OSError:
                    continue
        return None

    def test_migra_el_compartido_al_volumen_y_las_firmas_se_quedan_en_el_HOME(self):
        self._preparar()

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "migrado", res)
        self.assertEqual(
            self._leer(os.path.join(self.destino, "trabajos", "t1.json")),
            '{"origen": "heredado"}',
        )
        self.assertTrue(os.path.isfile(os.path.join(self.destino, "descargas.json")))
        self.assertTrue(os.path.isfile(os.path.join(self.destino, "subdir", "x")))
        # Los registros públicos de firma se comparten; la clave del cursor no sale del HOME.
        for compartido in ("firma-brida.json", "firma-brida.json.lock"):
            self.assertTrue(
                os.path.isfile(os.path.join(self.destino, compartido)), compartido
            )
        self.assertFalse(os.path.lexists(os.path.join(self.destino, "cursor.key")))
        self.assertEqual(
            self._leer(os.path.join(self.registros, "firma-brida.json")),
            '{"clave": "secreta"}',
        )
        self.assertEqual(
            os.stat(os.path.join(self.registros, "firma-brida.json")).st_mode & 0o777,
            0o600,
        )
        # La carpeta del HOME sigue siendo real y solo guarda secretos.
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(os.stat(self.firmas).st_mode & 0o777, 0o700)
        self.assertEqual(
            os.stat(os.path.join(self.firmas, "cursor.key")).st_mode & 0o777, 0o600
        )
        # El registro público no es un archivo real en la carpeta de secretos: se expone como enlace
        # de compatibilidad hacia el volumen, no como copia local.
        self.assertTrue(os.path.islink(os.path.join(self.origen, "firma-brida.json")))
        # La copia heredada tiene el estado público y ningún secreto.
        copia = self.origen + ".heredado"
        self.assertTrue(os.path.isdir(copia) and not os.path.islink(copia))
        self.assertEqual(
            self._leer(os.path.join(copia, "firma-brida.json")), '{"clave": "secreta"}'
        )
        self.assertFalse(os.path.lexists(os.path.join(copia, "cursor.key")))
        self.assertEqual(self._secretos_en(copia), [])
        marca = json.loads(
            self._leer(os.path.join(self.destino, ".migracion-estado.json"))
        )
        self.assertEqual(marca["version"], "1")
        self.assertIn("enlace", marca["enlaces_omitidos"])
        self.assertIn(
            "firma-brida.json",
            marca["manifiesto"],
            "el manifiesto incluye los registros de firma compartidos",
        )

    def test_la_lista_contractual_de_secretos_esta_clasificada(self):
        """Si el clasificador dejara de reconocer un secreto conocido, esta prueba (y la de contenido) fallan."""
        for nombre in SECRETOS_CONOCIDOS:
            self.assertTrue(rutas.es_sensible(nombre), nombre)
            self.assertTrue(rutas.es_sensible(nombre + ".lock"), nombre + ".lock")

    def test_tras_migrar_no_queda_ningun_secreto_en_la_copia_ni_en_el_volumen(self):
        raiz = self._preparar()
        for nombre, contenido in SECRETOS_CONOCIDOS.items():
            self._escribir(os.path.join(self.origen, nombre), contenido, 0o600)

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "migrado", res)
        copia = self.origen + ".heredado"
        self.assertEqual(
            self._secretos_en(copia), [], "la copia heredada no puede contener secretos"
        )
        for nombre, contenido in SECRETOS_CONOCIDOS.items():
            self.assertFalse(os.path.lexists(os.path.join(copia, nombre)), nombre)
            self.assertFalse(
                os.path.lexists(os.path.join(self.destino, nombre)), nombre
            )
            self.assertEqual(self._leer(os.path.join(self.origen, nombre)), contenido)
            # Barrido por CONTENIDO (independiente del nombre) en la copia y en todo el volumen, no solo en AI.
            self.assertIsNone(
                self._contiene_texto(copia, contenido),
                f"{nombre} aparece dentro de la copia",
            )
            self.assertIsNone(
                self._contiene_texto(raiz, contenido),
                f"{nombre} aparece dentro de DiscoTrabajo",
            )
        self.assertEqual(
            self._secretos_en(raiz),
            [],
            "DiscoTrabajo no puede contener nombres secretos",
        )

    def test_recupera_caida_entre_renames_y_no_publica_secretos(self):
        self._preparar()
        codigo = r'''import os
from gestor_modelos import migracion_estado
origen = migracion_estado.rutas.estado_heredado()
copia = origen + migracion_estado.SUFIJO_COPIA
rename = os.rename
def caer(src, dst):
    if src == origen and dst == copia:
        rename(src, dst)
        os._exit(79)
    return rename(src, dst)
os.rename = caer
migracion_estado.migrar()
'''
        import subprocess
        import sys

        proc = subprocess.run(
            [sys.executable, "-c", codigo], env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 79, proc.stderr)
        journal = self.origen + ".separacion-secretos-v1.journal.json"
        self.assertTrue(os.path.isfile(journal), "el diario sobrevive a la caída")

        resultado = self._correr("migrar")["migrar"]

        self.assertEqual(resultado["estado"], "recuperado", resultado)
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertTrue(os.path.isfile(os.path.join(self.destino, "descargas.json")))
        self.assertFalse(os.path.lexists(os.path.join(self.destino, "cursor.key")))
        self.assertFalse(os.path.lexists(os.path.join(self.origen + ".heredado", "cursor.key")))
        self.assertFalse(os.path.exists(journal))

    def test_secreto_creado_durante_separacion_se_conserva_en_home_con_permisos(self):
        self._preparar()
        codigo = r'''import os
from gestor_modelos import migracion_estado
original = migracion_estado.os.rename
origen = migracion_estado.rutas.estado_heredado()
copia = origen + migracion_estado.SUFIJO_COPIA
def rename(src, dst):
    if src == origen and dst == copia:
        with open(os.path.join(origen, "firma-sello.json"), "w") as f:
            f.write("sello-inyectado")
        os.chmod(os.path.join(origen, "firma-sello.json"), 0o644)
    return original(src, dst)
migracion_estado.os.rename = rename
migracion_estado.migrar()
'''
        import subprocess
        import sys

        proc = subprocess.run(
            [sys.executable, "-c", codigo], env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        sello = os.path.join(self.origen, "firma-sello.json")
        self.assertEqual(self._leer(sello), "sello-inyectado")
        self.assertEqual(os.stat(sello).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(self.origen).st_mode & 0o777, 0o700)
        self.assertFalse(os.path.exists(os.path.join(self.destino, "firma-sello.json")))
        self.assertFalse(os.path.exists(os.path.join(self.origen + ".heredado", "firma-sello.json")))

    def test_los_consumidores_que_usan_la_ruta_antigua_encuentran_el_volumen(self):
        self._preparar()
        self._correr("migrar")

        self._correr("escribir_por_ruta_antigua")

        self.assertEqual(
            self._leer(os.path.join(self.destino, "trabajos", "heredado.json")),
            '{"via": "ruta-antigua"}',
        )
        self.assertEqual(
            self._leer(os.path.join(self.origen, "descargas.json")),
            '{"cola": []}',
            "la lectura por la ruta antigua sigue encontrando los datos",
        )

    def test_repetirla_no_copia_nada(self):
        self._preparar()
        self._correr("migrar")
        antes = _arbol(self.destino)

        segunda = self._correr("migrar")["migrar"]

        self.assertEqual(segunda["estado"], "ya_migrado")
        self.assertEqual(_arbol(self.destino), antes)

    def test_si_falla_la_copia_no_publica_nada_a_medias(self):
        self._preparar()
        bloqueado = os.path.join(self.origen, "trabajos", "t2.json")
        self._escribir(bloqueado, "{}")
        os.chmod(bloqueado, 0o000)  # la copia de este archivo falla

        res = self._correr("migrar")["migrar"]

        self.assertIn("error", res, res)
        self.assertFalse(
            os.path.lexists(self.destino), "el destino no aparece a medias"
        )
        self.assertTrue(
            os.path.isdir(self.origen) and not os.path.islink(self.origen),
            "la ruta antigua sigue siendo el directorio original",
        )
        self.assertFalse(os.path.lexists(self.origen + ".heredado"))
        temporal = self.destino + ".migrando-v1"
        self.assertTrue(
            os.path.isdir(temporal), "tras un fallo (no una caída) el temporal queda para reanudar"
        )
        self.assertEqual(
            json.loads(self._leer(self.origen + ".separacion-secretos-v1.journal.json"))["fase"],
            "copiando", "el diario atestigua que el temporal es propio",
        )
        # Resuelto el motivo, la siguiente ejecución descarta el temporal propio y completa: sin intervención.
        os.chmod(bloqueado, 0o600)
        otra = self._correr("migrar")["migrar"]
        self.assertEqual(otra["estado"], "migrado", otra)
        self.assertFalse(os.path.lexists(temporal))
        self.assertFalse(os.path.lexists(self.origen + ".separacion-secretos-v1.journal.json"))

    def test_se_niega_con_un_escritor_activo(self):
        self._preparar()

        res = self._correr("migrar_con_escritor")["migrar_con_escritor"]

        self.assertIn("escritores activos", res.get("mensaje", ""), res)
        self.assertFalse(os.path.lexists(self.destino))
        self.assertTrue(os.path.isdir(self.origen))

    def test_no_sobrescribe_un_destino_ajeno_sin_marca(self):
        raiz = self._preparar()
        ajeno = os.path.join(raiz, "AI", "estado", "modelos-motores")
        os.makedirs(ajeno)
        self._escribir(os.path.join(ajeno, "trabajos.json"), '{"ajeno": true}')

        res = self._correr("migrar")["migrar"]

        self.assertIn("sin la marca", res.get("mensaje", ""), res)
        self.assertEqual(
            self._leer(os.path.join(ajeno, "trabajos.json")), '{"ajeno": true}'
        )
        self.assertTrue(os.path.isdir(self.origen))

    def test_revertir_devuelve_el_directorio_con_las_firmas_actuales(self):
        raiz = self._preparar()
        self._correr("migrar")
        # Los registros públicos se escriben en la biblioteca; los secretos actuales viven en el HOME.
        self._escribir(
            os.path.join(self.registros, "firma-brida.json"),
            '{"clave": "nueva"}',
            0o600,
        )

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertFalse(os.path.lexists(self.origen + ".heredado"))
        self.assertEqual(
            self._leer(os.path.join(self.origen, "firma-brida.json")),
            '{"clave": "secreta"}',
        )
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(
            self._leer(os.path.join(self.registros, "firma-brida.json")),
            '{"clave": "nueva"}',
        )
        self.assertEqual(
            self._leer(os.path.join(self.origen, "trabajos", "t1.json")),
            '{"origen": "heredado"}',
        )
        # No se borra nada del volumen.
        self.assertEqual(
            self._leer(
                os.path.join(
                    raiz, "AI", "estado", "modelos-motores", "trabajos", "t1.json"
                )
            ),
            '{"origen": "heredado"}',
        )

    def test_revertir_se_niega_si_no_hay_migracion(self):
        self._preparar()

        res = self._correr("revertir")["revertir"]

        self.assertIn("no es la carpeta", res.get("mensaje", ""), res)
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))

    def test_el_plan_no_cambia_nada(self):
        self._preparar()
        antes = _arbol(self.casa)

        plan = self._correr("plan")["plan"]

        self.assertEqual(plan["origen_tipo"], "directorio")
        self.assertEqual(_arbol(self.casa), antes)

    def test_sin_volumen_no_migra_y_no_toca_el_HOME(self):
        self._preparar()
        shutil.rmtree(os.path.join(self.vols, "Datos"))  # sin volumen de datos válido
        antes = _arbol(self.casa)

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["error"], "SinNvme", res)
        self.assertEqual(_arbol(self.casa), antes)

    def test_tokens_y_credenciales_nunca_llegan_al_volumen(self):
        raiz = self._preparar()
        secretos = (
            "haru-servicio.token",
            "voz-servicio.token",
            "vlm-servicio.token",
            "proxy-http-credencial.txt",
            "proxy-https-credencial.txt",
        )
        for nombre in secretos:
            self._escribir(
                os.path.join(self.origen, nombre), "secreto-" + nombre, 0o600
            )

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "migrado", res)
        volumen = _arbol(os.path.join(raiz, "AI"))
        copia = self.origen + ".heredado"
        for nombre in secretos:
            self.assertFalse(
                os.path.lexists(os.path.join(self.destino, nombre)), nombre
            )
            self.assertFalse(os.path.lexists(os.path.join(copia, nombre)), nombre)
            self.assertFalse(
                any(nombre in ruta for ruta in volumen),
                f"{nombre} aparece en el volumen",
            )
            self.assertEqual(
                self._leer(os.path.join(self.firmas, nombre)), "secreto-" + nombre
            )
            self.assertEqual(
                os.stat(os.path.join(self.firmas, nombre)).st_mode & 0o777, 0o600
            )
        self.assertEqual(os.stat(self.firmas).st_mode & 0o777, 0o700)

    def test_todos_los_escritores_rechazan_enlace_en_la_ruta_de_firmas(self):
        raiz = self._volumen_datos("Datos")
        self.origen = os.path.join(self.casa, ".local", "state", "modelos-motores")
        self.destino = os.path.join(raiz, "AI", "estado", "modelos-motores")
        self.registros = self.destino
        os.makedirs(os.path.dirname(self.origen))
        trampa = os.path.join(raiz, "AI", "trampa-escritores")
        os.makedirs(trampa)
        os.symlink(trampa, self.origen)

        for escritor in (
            "writer_cursor",
            "writer_sello",
            "writer_haru",
            "writer_voz",
            "writer_vlm",
            "writer_proxy",
        ):
            with self.subTest(escritor=escritor):
                res = self._correr(escritor)[escritor]
                self.assertIn("enlace simbólico", res.get("mensaje", ""), res)
                self.assertEqual(
                    _arbol(trampa), [], f"{escritor} no debe alcanzar el volumen"
                )

        os.makedirs(os.path.dirname(self.destino), exist_ok=True)
        os.symlink(trampa, self.destino)
        for escritor in ("writer_registro", "writer_auditoria"):
            with self.subTest(escritor=escritor):
                res = self._correr(escritor)[escritor]
                self.assertIn("enlace simbólico", res.get("mensaje", ""), res)
                self.assertEqual(
                    _arbol(trampa), [], f"{escritor} no debe alcanzar el volumen"
                )

    def test_todos_los_escritores_rechazan_enlace_en_el_archivo_final(self):
        raiz = self._preparar()
        trampa = os.path.join(raiz, "AI", "trampa-archivos")
        os.makedirs(trampa)
        os.makedirs(self.firmas, exist_ok=True)
        # Sin migrar y con estado en el HOME, los registros públicos se escriben en ese estado.
        self.registros = self.origen
        archivos = {
            "writer_cursor": "cursor.key",
            "writer_registro": "firma-brida.json",
            "writer_auditoria": "firma-brida-auditoria.jsonl",
            "writer_sello": "firma-sello.json",
            "writer_haru": "haru-servicio.token",
            "writer_voz": "voz-servicio.token",
            "writer_vlm": "vlm-servicio.token",
            "writer_proxy": "proxy-http-credencial.txt",
        }
        for escritor, nombre in archivos.items():
            carpeta = (
                self.registros
                if escritor in ("writer_registro", "writer_auditoria")
                else self.firmas
            )
            destino_enlazado = os.path.join(carpeta, nombre)
            if os.path.lexists(destino_enlazado):
                os.unlink(destino_enlazado)
            os.symlink(os.path.join(trampa, nombre), destino_enlazado)

        resultados = self._correr(",".join(archivos))

        for escritor in archivos:
            with self.subTest(escritor=escritor):
                self.assertIn("error", resultados[escritor], resultados[escritor])
                self.assertIn(
                    "enlace simbólico",
                    resultados[escritor]["mensaje"],
                    resultados[escritor],
                )
        self.assertEqual(
            _arbol(trampa),
            [],
            "ningún escritor debe crear ni truncar el destino enlazado",
        )

    def test_fallo_de_auditoria_final_en_alta_y_revocacion_conserva_registro_y_autorizaciones(
        self,
    ):
        self._preparar()
        for operacion in (
            "alta_auditoria_final_falla",
            "revocacion_auditoria_final_falla",
        ):
            with self.subTest(operacion=operacion):
                resultado = self._correr(operacion)[operacion]
                self.assertEqual(resultado["error"]["codigo"], "auditoria", resultado)
                self.assertIn(
                    "falló la auditoría final", resultado["mensaje"], resultado
                )
                self.assertTrue(resultado["registro_identico"], resultado)
                self.assertEqual(resultado["asientos"], 2, resultado)
                self.assertEqual(resultado["invalidaciones"], 0, resultado)

    def test_publicacion_fallida_no_asienta_evento_de_exito(self):
        self._preparar()

        resultado = self._correr("alta_publicacion_falla")["alta_publicacion_falla"]

        self.assertEqual(resultado["error"]["codigo"], "estado", resultado)
        self.assertIn("publicar", resultado["mensaje"])
        self.assertNotIn(
            "clave_brida_registrada",
            resultado["auditoria"],
            "un fallo de publicación no puede dejar un evento de éxito en la auditoría",
        )

    def test_el_fallo_de_cualquier_auditoria_se_propaga(self):
        self._preparar()

        resultado = self._correr("writer_operaciones_fallo")["writer_operaciones_fallo"]

        self.assertEqual(resultado["error"], "OSError", resultado)
        self.assertIn("fallo sintético de auditoría", resultado["mensaje"])

    def test_migrar_valida_archivos_sensibles_antes_de_crear_destino_en_volumen(self):
        raiz = self._preparar()
        os.makedirs(self.firmas, exist_ok=True)
        trampa = os.path.join(raiz, "AI", "trampa-migracion")
        os.makedirs(trampa)
        os.symlink(
            os.path.join(trampa, "proxy.txt"),
            os.path.join(self.firmas, "proxy-http-credencial.txt"),
        )
        antes = _arbol(os.path.join(raiz, "AI"))

        resultado = self._correr("migrar")["migrar"]

        self.assertIn("enlace simbólico", resultado.get("mensaje", ""), resultado)
        self.assertEqual(
            _arbol(os.path.join(raiz, "AI")),
            antes,
            "migrar debe validar los sensibles antes de crear AI/estado",
        )

    def test_asegurar_firmas_rechaza_enlace_en_cualquier_componente_padre(self):
        raiz = self._preparar()
        state = os.path.join(self.casa, ".local", "state")
        guardado = state + ".directorio"
        os.rename(state, guardado)
        trampa = os.path.join(raiz, "AI", "trampa-padre")
        os.makedirs(trampa)
        os.symlink(trampa, state)

        res = self._correr("check_firmas")["check_firmas"]

        self.assertIn("enlace simbólico", res.get("mensaje", ""), res)
        self.assertEqual(_arbol(trampa), [])

    def test_asegurar_firmas_rechaza_home_si_es_un_enlace(self):
        self._preparar()
        real = self.casa + ".directorio"
        os.rename(self.casa, real)
        antes = _arbol(real)
        os.symlink(real, self.casa)

        res = self._correr("check_firmas")["check_firmas"]

        self.assertIn("enlace simbólico", res.get("mensaje", ""), res)
        self.assertEqual(_arbol(real), antes, "no escribe en el HOME detrás del enlace")

    def test_revertir_valida_la_copia_antes_de_sustituir(self):
        self._preparar()
        self._correr("migrar")
        firmas_heredadas = self.origen + ".heredado"
        intactas = firmas_heredadas + ".intactas"
        os.rename(firmas_heredadas, intactas)
        trampa = os.path.join(self._tmp, "trampa-firmas")
        os.makedirs(trampa)
        os.symlink(trampa, firmas_heredadas)
        estado_antes = self._leer(
            os.path.join(self.casa, ".local", "state", "brida-migracion.json")
        )

        res = self._correr("revertir")["revertir"]

        self.assertIn("copia pública", res.get("mensaje", ""), res)
        self.assertTrue(
            os.path.isdir(self.origen) and not os.path.islink(self.origen),
            "la carpeta real de secretos no debe tocarse",
        )
        self.assertTrue(os.path.isdir(intactas), "la copia no debe borrarse")
        self.assertEqual(
            self._leer(
                os.path.join(self.casa, ".local", "state", "brida-migracion.json")
            ),
            estado_antes,
        )
        self.assertEqual(_arbol(trampa), [])

    def test_revertir_no_toca_origen_si_queda_temporal_sensible(self):
        self._preparar()
        self._correr("migrar")
        self._escribir(
            os.path.join(self.firmas, "firma-brida.json.tmp-migracion"), "incompleto"
        )

        res = self._correr("revertir")["revertir"]

        self.assertIn("temporal", res.get("mensaje", ""))
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertTrue(os.path.isdir(self.origen + ".heredado"))

    def test_directorio_de_secretos_como_enlace_al_volumen_se_rechaza(self):
        raiz = self._volumen_datos("Datos")
        self.origen = os.path.join(self.casa, ".local", "state", "modelos-motores")
        self.destino = os.path.join(raiz, "AI", "estado", "modelos-motores")
        self.registros = self.destino
        os.makedirs(os.path.dirname(self.origen))
        trampa = os.path.join(raiz, "AI", "trampa-firmas")
        os.makedirs(trampa)
        os.symlink(trampa, self.origen)

        res = self._correr("migrar")["migrar"]

        self.assertIn("enlace", res.get("mensaje", ""), res)
        self.assertEqual(_arbol(trampa), [], "no se escribe nada a través del enlace")
        self.assertFalse(os.path.lexists(self.destino))
        self.assertTrue(
            os.path.islink(self.origen), "el enlace hostil debe seguir intacto"
        )
        self.assertEqual(os.readlink(self.origen), trampa)

    def test_revertir_funciona_sin_volumen_montado(self):
        raiz = self._preparar()
        self._correr("migrar")
        self._escribir(
            os.path.join(self.registros, "firma-brida.json"),
            '{"clave": "nueva"}',
            0o600,
        )
        shutil.rmtree(raiz)  # el volumen se desmonta

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertFalse(res["volumen_montado"])
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(
            self._leer(os.path.join(self.origen, "firma-brida.json")),
            '{"clave": "secreta"}',
        )
        self.assertEqual(
            self._leer(os.path.join(self.origen, "trabajos", "t1.json")),
            '{"origen": "heredado"}',
        )
        self.assertFalse(
            os.path.lexists(os.path.join(raiz, "AI")), "no se crea nada en el volumen"
        )
        self.assertFalse(os.path.lexists(self.origen + ".heredado"))

    def test_se_puede_volver_a_migrar_tras_revertir_sin_perder_lo_escrito(self):
        self._preparar()
        self._correr("migrar")
        # Mientras el estado está migrado, un escritor sigue escribiendo en el volumen.
        self._escribir(
            os.path.join(self.destino, "trabajos", "t3.json"), '{"nuevo": true}'
        )
        self.assertEqual(self._correr("revertir")["revertir"]["estado"], "revertido")
        # En uso normal pueden cambiar los registros públicos del HOME; la re-migración adopta la versión nueva.
        self._escribir(
            os.path.join(self.origen, "firma-nonces.json"),
            '{"nonce-nuevo": 123}',
            0o600,
        )
        self._escribir(
            os.path.join(self.origen, "firma-brida.json"), '{"clave": "rotada"}', 0o600
        )

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "migrado", res)
        apartado = res["destino_anterior_apartado"]
        self.assertTrue(
            os.path.basename(apartado).startswith(
                os.path.basename(self.destino) + ".revertida-"
            )
        )
        self.assertEqual(
            self._leer(os.path.join(apartado, "trabajos", "t3.json")), '{"nuevo": true}'
        )
        self.assertEqual(
            self._leer(os.path.join(self.destino, "trabajos", "t1.json")),
            '{"origen": "heredado"}',
        )
        self.assertEqual(
            self._leer(os.path.join(self.registros, "firma-nonces.json")),
            '{"nonce-nuevo": 123}',
        )
        self.assertEqual(
            self._leer(os.path.join(self.registros, "firma-brida.json")),
            '{"clave": "rotada"}',
        )
        self.assertEqual(
            self._leer(os.path.join(apartado, "trabajos", "t3.json")), '{"nuevo": true}'
        )
        self.assertTrue(
            os.path.isfile(os.path.join(apartado, "firma-brida.json")),
            "el registro de firma sustituido queda en el destino apartado",
        )
        self.assertTrue(
            os.path.isdir(self.origen) and not os.path.islink(self.origen),
            "el HOME sigue siendo una carpeta real de secretos",
        )

    def test_apartados_de_remigracion_son_unicos_en_ciclos_rapidos(self):
        self._preparar()
        apartados = []
        for indice in range(2):
            self._correr("migrar")
            self._correr("revertir")
            self._escribir(
                os.path.join(self.origen, "firma-brida.json"),
                '{"clave": "rotada-' + str(indice) + '"}',
                0o600,
            )
            resultado = self._correr("migrar")["migrar"]
            apartados.append(resultado["destino_anterior_apartado"])
            self._correr("revertir")
        self.assertEqual(len(set(apartados)), 2, apartados)
        self.assertTrue(all(os.path.isdir(p) for p in apartados), apartados)
        registros_apartados = [os.path.join(p, "firma-brida.json") for p in apartados]
        self.assertTrue(
            all(os.path.isfile(p) for p in registros_apartados),
            "cada destino apartado conserva sus firmas",
        )

    def test_remigrar_no_aparta_destino_si_la_copia_nueva_falla(self):
        self._preparar()
        self._correr("migrar")
        self._correr("revertir")
        apartado_preexistente = self.destino + ".revertida-fixture"
        os.makedirs(apartado_preexistente)
        bloqueado = os.path.join(self.origen, "no-legible.json")
        self._escribir(bloqueado, "{}")
        os.chmod(bloqueado, 0o000)

        res = self._correr("migrar")["migrar"]

        self.assertIn("error", res, res)
        self.assertTrue(
            os.path.isdir(self.destino), "el destino anterior sigue en su ubicación"
        )
        self.assertTrue(os.path.isdir(apartado_preexistente))
        self.assertEqual(
            self._leer(os.path.join(self.destino, "trabajos", "t1.json")),
            '{"origen": "heredado"}',
        )
        os.chmod(bloqueado, 0o600)

    def test_revertir_se_niega_con_un_escritor_activo_en_el_volumen(self):
        self._preparar()
        self._correr("migrar")

        res = self._correr("revertir_con_escritor_volumen")[
            "revertir_con_escritor_volumen"
        ]

        self.assertIn("escritores activos", res.get("mensaje", ""), res)
        self.assertTrue(
            os.path.isdir(self.origen) and not os.path.islink(self.origen),
            "la carpeta real de secretos sigue en su sitio",
        )

    def test_migrar_y_revertir_comparten_el_cerrojo_del_HOME(self):
        self._preparar()

        res = self._correr("migrar_con_cerrojo_tomado")["migrar_con_cerrojo_tomado"]

        self.assertIn("en curso", res.get("mensaje", ""), res)
        self.assertFalse(os.path.lexists(self.destino))

        self._correr("migrar")
        res = self._correr("revertir_con_cerrojo_tomado")["revertir_con_cerrojo_tomado"]

        self.assertIn("en curso", res.get("mensaje", ""), res)
        self.assertTrue(os.path.isdir(self.origen), "revertir no llegó a tocar nada")

    def test_un_sensible_anidado_detiene_la_migracion(self):
        self._preparar()
        self._escribir(
            os.path.join(self.origen, "subdir", "firma-sub.json"), "{}", 0o600
        )

        res = self._correr("migrar")["migrar"]

        self.assertIn("subcarpeta", res.get("mensaje", ""), res)
        self.assertFalse(os.path.lexists(self.destino))
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))


    # ---- Cierre -------------------------------------------------------------

    _CAIDA = r"""
import os, sys
from gestor_modelos import migracion_estado as m
origen = m.rutas.estado_heredado()
copia = origen + m.SUFIJO_COPIA
nuevo = origen + m.SUFIJO_SECRETOS_TEMPORAL
punto = sys.argv[1]
real = os.rename
def renombrar(src, dst, *a, **k):
    es_secreto = os.path.dirname(src) == origen and str(dst).startswith(nuevo + os.sep)
    if punto == "antes_de_mover_secretos" and es_secreto:
        os._exit(79)
    if punto == "antes_del_intercambio" and src == origen and dst == copia:
        os._exit(79)
    resultado = real(src, dst, *a, **k)
    if punto == "entre_renames" and src == origen and dst == copia:
        os._exit(79)
    if punto == "tras_intercambio" and src == nuevo and dst == origen:
        os._exit(79)
    return resultado
os.rename = renombrar
m.migrar()
"""

    def _caer_en(self, punto):
        proc = subprocess.run(
            [sys.executable, "-c", self._CAIDA, punto],
            env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 79, proc.stderr)
        self.assertTrue(
            os.path.isfile(self.origen + ".separacion-secretos-v1.journal.json"),
            "el diario sobrevive a la caída",
        )

    def _comprobar_recuperado(self, res):
        self.assertEqual(res["estado"], "recuperado", res)
        copia = self.origen + ".heredado"
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(os.stat(self.origen).st_mode & 0o777, 0o700)
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(
            os.stat(os.path.join(self.origen, "cursor.key")).st_mode & 0o777, 0o600
        )
        self.assertTrue(os.path.isfile(os.path.join(self.destino, "descargas.json")))
        self.assertEqual(self._secretos_en(copia), [])
        self.assertEqual(self._secretos_en(self.destino), [])
        self.assertFalse(os.path.lexists(self.origen + ".separando-secretos-v1"))
        self.assertFalse(os.path.lexists(self.origen + ".separacion-secretos-v1.journal.json"))
        self.assertTrue(
            os.path.islink(os.path.join(self.origen, "descargas.json")),
            "la recuperación deja los mismos enlaces de compatibilidad que migrar",
        )
        registro = json.loads(
            self._leer(os.path.join(self.casa, ".local", "state", "brida-migracion.json"))
        )
        self.assertEqual(registro["estado"], "migrada")
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "ya_migrado")

    def test_recupera_si_cae_antes_de_mover_el_primer_secreto(self):
        self._preparar()
        self._caer_en("antes_de_mover_secretos")
        self._comprobar_recuperado(self._correr("migrar")["migrar"])

    def test_recupera_si_cae_antes_del_primer_rename_de_carpetas(self):
        self._preparar()
        self._caer_en("antes_del_intercambio")
        self._comprobar_recuperado(self._correr("migrar")["migrar"])

    def test_recupera_si_cae_tras_el_segundo_rename_y_antes_de_registrar(self):
        self._preparar()
        self._caer_en("tras_intercambio")
        self._comprobar_recuperado(self._correr("migrar")["migrar"])

    def test_el_estado_avisa_de_una_separacion_pendiente(self):
        self._preparar()
        self._caer_en("entre_renames")

        plan = self._correr("plan")["plan"]

        self.assertTrue(plan["separacion_pendiente"], plan)

    def test_revertir_completa_una_separacion_interrumpida_y_no_deja_secretos_en_la_copia(self):
        self._preparar()
        self._caer_en("entre_renames")

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(self._leer(os.path.join(self.origen, "descargas.json")), '{"cola": []}')
        self.assertFalse(os.path.lexists(self.origen + ".heredado"))
        self.assertFalse(os.path.lexists(self.origen + ".separacion-secretos-v1.journal.json"))
        self.assertFalse(os.path.lexists(self.origen + ".separando-secretos-v1"))

    def test_una_excepcion_entre_los_dos_rename_restaura_la_carpeta_original(self):
        """A: con el origen ausente, el rollback devuelve la copia y no crea una carpeta vacía."""
        self._preparar()
        codigo = r"""
import os
from gestor_modelos import migracion_estado as m
origen = m.rutas.estado_heredado()
nuevo = origen + m.SUFIJO_SECRETOS_TEMPORAL
real = os.rename
def renombrar(src, dst, *a, **k):
    if src == nuevo and dst == origen:
        raise OSError(5, "fallo sintético entre los dos rename")
    return real(src, dst, *a, **k)
os.rename = renombrar
try:
    m.migrar()
except OSError as e:
    print("FALLO", e)
"""
        proc = subprocess.run(
            [sys.executable, "-c", codigo], env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("FALLO", proc.stdout)
        self.assertEqual(self._leer(os.path.join(self.origen, "descargas.json")), '{"cola": []}')
        self.assertEqual(
            self._leer(os.path.join(self.origen, "trabajos", "t1.json")), '{"origen": "heredado"}'
        )
        self.assertEqual(self._leer(os.path.join(self.origen, "subdir", "x")), "x")
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(self._leer(os.path.join(self.origen, "firma-brida.json")), '{"clave": "secreta"}')
        for sobrante in (".heredado", ".separando-secretos-v1", ".separacion-secretos-v1.journal.json"):
            self.assertFalse(os.path.lexists(self.origen + sobrante), sobrante)
        self.assertFalse(os.path.lexists(self.destino), "la publicación del volumen se deshace")
        self.assertFalse(
            os.path.lexists(os.path.join(self.casa, ".local", "state", "brida-migracion.json"))
        )
        # Y se puede volver a migrar con normalidad.
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")

    def test_un_secreto_con_permisos_abiertos_llega_al_HOME_con_0600(self):
        """El modo de un secreto antiguo (0644/0666) se corrige al separarlo."""
        self._preparar()
        abiertos = {"cursor.key": 0o644, "haru-servicio.token": 0o666, "proxy-http-credencial.txt": 0o644}
        for nombre, modo in abiertos.items():
            self._escribir(os.path.join(self.origen, nombre), "secreto-" + nombre)
            os.chmod(os.path.join(self.origen, nombre), modo)

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "migrado", res)
        for nombre in abiertos:
            ruta = os.path.join(self.origen, nombre)
            self.assertEqual(os.stat(ruta).st_mode & 0o777, 0o600, nombre)
        self.assertEqual(os.stat(self.origen).st_mode & 0o777, 0o700)

    def test_un_secreto_creado_en_mitad_de_la_separacion_no_queda_ni_en_la_copia_ni_en_el_volumen(self):
        """Refuerzo: además de conservarse en el HOME, no aparece por contenido fuera de él."""
        raiz = self._preparar()
        codigo = r"""
import os
from gestor_modelos import migracion_estado as m
origen = m.rutas.estado_heredado()
copia = origen + m.SUFIJO_COPIA
real = os.rename
def renombrar(src, dst, *a, **k):
    if src == origen and dst == copia:
        ruta = os.path.join(origen, "haru-servicio.token")
        with open(ruta, "w") as f:
            f.write("token-creado-en-medio")
        os.chmod(ruta, 0o644)
    return real(src, dst, *a, **k)
os.rename = renombrar
m.migrar()
"""
        proc = subprocess.run(
            [sys.executable, "-c", codigo], env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        ruta = os.path.join(self.origen, "haru-servicio.token")
        self.assertEqual(self._leer(ruta), "token-creado-en-medio")
        self.assertEqual(os.stat(ruta).st_mode & 0o777, 0o600)
        self.assertIsNone(self._contiene_texto(self.origen + ".heredado", "token-creado-en-medio"))
        self.assertIsNone(self._contiene_texto(raiz, "token-creado-en-medio"))

    def test_el_plan_informa_del_destino_sin_marca_y_migrar_dice_como_seguir(self):
        """Un estado previo sin marca bloquea `migrar` de forma segura y el plan dice qué hay y qué hacer."""
        raiz = self._preparar()
        ajeno = os.path.join(raiz, "AI", "estado", "modelos-motores")
        os.makedirs(os.path.join(ajeno, "detector-home"))
        self._escribir(os.path.join(ajeno, "actualizaciones.json"), '{"x": 1}')
        self._escribir(os.path.join(ajeno, "volumen-nvme.json"), '{"y": 2}')

        plan = self._correr("plan")["plan"]
        res = self._correr("migrar")["migrar"]

        self.assertEqual(plan["destino_situacion"], "ajeno", plan)
        self.assertEqual(
            plan["destino_ajeno"], ["actualizaciones.json", "detector-home", "volumen-nvme.json"]
        )
        self.assertNotIn("contenido", json.dumps(plan))
        self.assertIn("sin la marca", res.get("mensaje", ""), res)
        self.assertIn("mv ", res["mensaje"])
        self.assertIn(".previo", res["mensaje"])
        # Seguir el consejo desbloquea la migración sin perder los archivos previos.
        os.rename(ajeno, ajeno + ".previo")
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")
        self.assertEqual(self._leer(os.path.join(ajeno + ".previo", "actualizaciones.json")), '{"x": 1}')

    # ---- Caída entre publicar el registro de firmas y asentar su auditoría -----------------------

    _FIRMAS = r"""
import json, os, sys
from gestor_modelos import firmas, firmas_almacen, rutas
modo = sys.argv[1]
rutas.asegurar_firmas()
huella = "sha256:" + "a" * 32
entrada = firmas._entrada_clave("Brida instalada", "clave-publica-sintetica", huella, "2026-12-03 10:00:00")
registro = firmas._crear_registro([entrada], huella, alguna_vez=True)
def guardar():
    firmas._guardar_registro_con_auditoria(
        registro, accion="firma.brida.registrar", huella=huella,
        etiqueta="Brida instalada", evento="clave_brida_registrada")
if modo == "caer_tras_publicar":
    def caer(*a, **k):
        os._exit(77)
    firmas_almacen._anotar_auditoria = caer
elif modo == "caer_tras_auditar":
    real = rutas.eliminar_temporal_sensible
    def eliminar(ruta):
        if os.path.basename(ruta) == firmas.TRANSACCION_PENDIENTE:
            os._exit(78)
        return real(ruta)
    rutas.eliminar_temporal_sensible = eliminar
elif modo == "caer_antes_de_publicar":
    def caer(*a, **k):
        os._exit(79)
    rutas.reemplazar_sensible = caer
if modo.startswith("caer") or modo == "normal":
    guardar()
elif modo == "reconciliar":
    print(json.dumps({"r": firmas.reconciliar_transaccion_pendiente(), "r2": firmas.reconciliar_transaccion_pendiente()}))
"""

    def _firmas(self, modo):
        return subprocess.run(
            [sys.executable, "-c", SIN_ANCLA + self._FIRMAS, modo], env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )

    def _asientos(self):
        ruta = os.path.join(self.origen, "firma-brida-auditoria.jsonl")  # Estado vivo = HOME
        if not os.path.exists(ruta):
            return []
        return [json.loads(x) for x in self._leer(ruta).splitlines() if x.strip()]

    @property
    def _marca_transaccion(self):
        return os.path.join(self.origen, "firma-transaccion-pendiente.json")

    def test_caida_entre_publicar_y_auditar_se_reconcilia_con_un_asiento(self):
        self._preparar()

        caida = self._firmas("caer_tras_publicar")

        self.assertEqual(caida.returncode, 77, caida.stderr)
        self.assertNotEqual(self._leer(os.path.join(self.origen, "firma-brida.json")), '{"clave": "secreta"}',
                            "el registro quedó publicado")
        self.assertEqual(self._asientos(), [], "sin asiento: el fallo que se quiere cerrar")
        self.assertTrue(os.path.isfile(self._marca_transaccion), "la marca de transacción sobrevive")
        self.assertEqual(os.stat(self._marca_transaccion).st_mode & 0o777, 0o600)

        reconciliado = self._firmas("reconciliar")

        self.assertEqual(reconciliado.returncode, 0, reconciliado.stderr)
        self.assertEqual(json.loads(reconciliado.stdout), {"r": "completada", "r2": None})
        asientos = self._asientos()
        self.assertEqual(len(asientos), 1, asientos)
        self.assertEqual(asientos[0]["evento"], "clave_brida_registrada")
        self.assertTrue(asientos[0]["recuperado"])
        self.assertTrue(asientos[0]["transaccion"])
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_caida_tras_auditar_y_antes_de_borrar_la_marca_no_duplica_el_asiento(self):
        self._preparar()

        caida = self._firmas("caer_tras_auditar")

        self.assertEqual(caida.returncode, 78, caida.stderr)
        self.assertEqual(len(self._asientos()), 1)
        self.assertTrue(os.path.isfile(self._marca_transaccion))

        reconciliado = json.loads(self._firmas("reconciliar").stdout)

        self.assertEqual(reconciliado, {"r": "completada", "r2": None})
        self.assertEqual(len(self._asientos()), 1, "la reconciliación es idempotente")
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_caida_antes_de_publicar_descarta_la_marca_sin_asentar_nada(self):
        self._preparar()

        caida = self._firmas("caer_antes_de_publicar")

        self.assertEqual(caida.returncode, 79, caida.stderr)
        # El estado vivo es el HOME; «sin publicar» = el registro previo sigue intacto.
        self.assertEqual(self._leer(os.path.join(self.origen, "firma-brida.json")), '{"clave": "secreta"}')
        self.assertFalse(os.path.exists(os.path.join(self.destino, "firma-brida.json")))
        self.assertTrue(os.path.isfile(self._marca_transaccion))

        reconciliado = json.loads(self._firmas("reconciliar").stdout)

        self.assertEqual(reconciliado, {"r": "descartada", "r2": None})
        self.assertEqual(self._asientos(), [], "un cambio que no se publicó no puede dejar asiento de éxito")
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_la_publicacion_normal_deja_asiento_con_transaccion_y_sin_marca_pendiente(self):
        self._preparar()

        normal = self._firmas("normal")

        self.assertEqual(normal.returncode, 0, normal.stderr)
        asientos = self._asientos()
        self.assertEqual(len(asientos), 1)
        self.assertTrue(asientos[0]["transaccion"])
        self.assertNotIn("recuperado", asientos[0])
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_sin_volumen_el_alta_de_claves_devuelve_error_estructurado_y_no_lanza_SinNvme(self):
        """Con DiscoTrabajo desmontado, bloquear el registro no escapa como RuntimeError."""
        self._preparar()
        shutil.rmtree(os.path.join(self.vols, "Datos"))
        res = self._correr_codigo(
            "import json, hashlib\n"
            "from gestor_modelos import firmas, firmas_almacen, firmas_nucleo, rutas\n"
            "firmas_nucleo._der_clave = lambda c: c.encode()\n"
            "firmas_nucleo._huella_clave = lambda d: 'sha256:' + hashlib.md5(d).hexdigest()\n"
            "firmas_almacen._solo_usuario_local = lambda: True\n"
            "r = firmas.registrar_clave_local({'version_contrato': firmas.VERSION_CONTRATO,"
            " 'etiqueta': firmas.ETIQUETA_BRIDA_PRUEBAS, 'clave_publica': 'clave-nueva',"
            " 'confirmacion': {'firma': {'firmante': 'operador'}}})\n"
            "print(json.dumps({'codigo': (r.get('error') or {}).get('codigo')}))"
        )

        self.assertEqual(res, {"codigo": "registro"}, res)


    # ---- Máquina de estados reanudable; una prueba de caída por punto -----------------------------

    # Los puntos de caída se inyectan en las primitivas del sistema (`os.replace`, `os.rename`, `os.mkdir`,
    # `os.rmdir`, `os.unlink`, `os.symlink`, `shutil.copy2`), no en nombres internos del módulo: renombrar una
    # función no rompe la prueba y sí la rompe cambiar el comportamiento observable.
    _PRELUDIO_CAIDA = r"""
import json, os, sys, shutil
from gestor_modelos import migracion_estado as m
punto = sys.argv[1]
origen = m.rutas.estado_heredado()
copia = origen + m.SUFIJO_COPIA
nuevo = origen + m.SUFIJO_SECRETOS_TEMPORAL
staging = origen + m.SUFIJO_REVERSION_TEMPORAL
vuelta = origen + ".vuelta-v1"
diario = origen + m.SUFIJO_JOURNAL_SECRETOS
# Con un estado en el HOME `rutas.ESTADO` es el HOME; la migración publica en el volumen.
destino = m._destino()
temporal = destino + m.SUFIJO_TEMPORAL
marca = os.path.join(destino, m.MARCA)
registro = m._registro()
cuenta = {}

def envolver(obj, nombre, antes=None, despues=None, fallo=None):
    real = getattr(obj, nombre)
    def f(*a, **k):
        if antes and antes(*a, **k):
            os._exit(79)
        if fallo and fallo(*a, **k):
            raise OSError(5, "fallo sintético")
        r = real(*a, **k)
        if despues and despues(*a, **k):
            os._exit(79)
        return r
    setattr(obj, nombre, f)

def vez(clave, n):
    def p(*a, **k):
        cuenta[clave] = cuenta.get(clave, 0) + 1
        return cuenta[clave] == n
    return p

def todos(*ps):
    return lambda *a, **k: all(p(*a, **k) for p in ps)

def json_de(src, dst):
    # Antes del `replace` el contenido está en `src`; después, ya en `dst`.
    with open(src if os.path.exists(src) else dst, encoding="utf-8") as f:
        return json.load(f)

def reemplaza(ruta):
    return lambda src, dst, *a, **k: str(dst) == ruta

def fase_diario(nombre):
    return lambda src, dst, *a, **k: str(dst) == diario and json_de(src, dst)["fase"] == nombre

def registra(estado):
    return lambda src, dst, *a, **k: str(dst) == registro and json_de(src, dst)["estado"] == estado

def renombra(origen_, destino_):
    return lambda src, dst, *a, **k: src == origen_ and dst == destino_

def desde(carpeta):
    return lambda src, dst, *a, **k: os.path.dirname(str(src)) == carpeta

def hacia(carpeta):
    return lambda src, dst, *a, **k: str(dst).startswith(carpeta + os.sep)

def la_ruta(ruta):
    return lambda p, *a, **k: str(p) == ruta

def en(carpeta):
    return lambda p, *a, **k: os.path.dirname(str(p)) == carpeta

def descartada(src, dst, *a, **k):
    return src == destino and ".descartada-" in str(dst)
"""

    _CAIDA_PUNTO = _PRELUDIO_CAIDA + r"""
if punto.startswith("deshacer_") or punto.startswith("vuelta_"):
    if punto.startswith("deshacer_"):
        # Provoca la vuelta atrás: falla (sin caída) la escritura del registro de la migración.
        envolver(os, "replace", fallo=registra("migrada"))
    else:
        # Provoca la vuelta atrás con los enlaces de compatibilidad ya creados: falla el primer borrado del diario.
        envolver(os, "unlink", fallo=todos(la_ruta(diario), vez("diario", 1)))

if punto == "antes_del_diario":
    envolver(os, "replace", antes=fase_diario("copiando"))
elif punto == "diario_copiando":
    envolver(os, "replace", despues=fase_diario("copiando"))
elif punto == "copia_a_medias":
    envolver(shutil, "copy2", antes=vez("copia", 2))
elif punto == "tras_copia":
    envolver(os, "replace", antes=reemplaza(os.path.join(temporal, m.MARCA)))
elif punto == "tras_marca":
    envolver(os, "replace", despues=reemplaza(os.path.join(temporal, m.MARCA)))
elif punto == "diario_publicando":
    envolver(os, "replace", despues=fase_diario("publicando"))
elif punto == "tras_apartar":
    envolver(os, "rename", despues=lambda src, dst, *a, **k: src == destino and ".revertida-" in str(dst))
elif punto == "tras_publicar":
    envolver(os, "rename", despues=renombra(temporal, destino))
elif punto == "diario_separando":
    envolver(os, "replace", despues=fase_diario("separando"))
elif punto == "tras_mkdir_nuevo":
    envolver(os, "mkdir", despues=la_ruta(nuevo))
elif punto == "antes_de_mover_secretos":
    envolver(os, "rename", antes=todos(desde(origen), hacia(nuevo)))
elif punto == "antes_del_intercambio":
    envolver(os, "rename", antes=renombra(origen, copia))
elif punto == "entre_renames":
    envolver(os, "rename", despues=renombra(origen, copia))
elif punto == "tras_intercambio":
    envolver(os, "rename", despues=renombra(nuevo, origen))
elif punto == "registro_escrito":
    envolver(os, "replace", despues=registra("migrada"))
elif punto == "diario_enlazando":
    envolver(os, "replace", despues=fase_diario("enlazando"))
elif punto == "a_mitad_de_enlaces":
    envolver(os, "symlink", despues=lambda *a, **k: True)
elif punto == "tras_enlaces":
    envolver(os, "unlink", antes=la_ruta(diario))
elif punto == "tras_borrar_diario":
    envolver(os, "unlink", despues=la_ruta(diario))
elif punto == "deshacer_tras_diario":
    envolver(os, "replace", despues=fase_diario("deshaciendo"))
elif punto == "deshacer_tras_restaurar_home":
    envolver(os, "rename", antes=descartada)
elif punto == "deshacer_tras_despublicar":
    envolver(os, "rename", despues=descartada)
elif punto == "deshacer_tras_borrar_el_arbol":
    envolver(shutil, "rmtree", despues=lambda ruta, *a, **k: ".descartada-" in str(ruta))
# Vuelta atrás con los enlaces creados: cada paso de la primitiva de intercambio.
elif punto == "vuelta_tras_quitar_el_primer_enlace":
    envolver(os, "unlink", despues=todos(en(origen), vez("enlace", 1)))
elif punto == "vuelta_tras_crear_la_vuelta":
    envolver(os, "mkdir", despues=la_ruta(vuelta))
elif punto == "vuelta_tras_mover_el_primer_secreto":
    envolver(os, "rename", despues=todos(desde(origen), hacia(vuelta), vez("secreto", 1)))
elif punto == "vuelta_antes_de_rmdir_origen":
    envolver(os, "rmdir", antes=la_ruta(origen))
elif punto == "vuelta_tras_rmdir_origen":
    envolver(os, "rmdir", despues=la_ruta(origen))
elif punto == "vuelta_tras_rename_copia":
    envolver(os, "rename", despues=renombra(copia, origen))
elif punto == "vuelta_tras_devolver_el_primer_secreto":
    envolver(os, "rename", despues=todos(desde(vuelta), vez("devuelto", 1)))
elif punto == "vuelta_tras_rmdir_vuelta":
    envolver(os, "rmdir", despues=la_ruta(vuelta))
elif punto == "sin_caida":
    pass
else:
    raise SystemExit("punto desconocido " + punto)
m.migrar()
"""

    # Caídas de `revertir` (la migración ya está hecha): una por cada `rename`, `rmdir`, `unlink` y escritura.
    _CAIDA_REVERTIR = _PRELUDIO_CAIDA + r"""
if punto == "rev_antes_del_diario":
    envolver(os, "replace", antes=fase_diario("revirtiendo"))
elif punto == "rev_diario_revirtiendo":
    envolver(os, "replace", despues=fase_diario("revirtiendo"))
elif punto == "rev_tras_quitar_el_primer_enlace":
    envolver(os, "unlink", despues=todos(en(origen), vez("enlace", 1)))
elif punto == "rev_tras_crear_el_staging":
    envolver(os, "mkdir", despues=la_ruta(staging))
elif punto == "rev_a_mitad_de_los_secretos":
    envolver(os, "rename", despues=todos(desde(origen), hacia(staging), vez("secreto", 1)))
elif punto == "rev_antes_de_rmdir_origen":
    envolver(os, "rmdir", antes=la_ruta(origen))
elif punto == "rev_tras_rmdir_origen":
    envolver(os, "rmdir", despues=la_ruta(origen))
elif punto == "rev_tras_rename_copia":
    envolver(os, "rename", despues=renombra(copia, origen))
elif punto == "rev_a_mitad_de_la_devolucion":
    envolver(os, "rename", despues=todos(desde(staging), vez("devuelto", 1)))
elif punto == "rev_tras_rmdir_staging":
    envolver(os, "rmdir", despues=la_ruta(staging))
elif punto == "rev_diario_revertida":
    envolver(os, "replace", despues=fase_diario("revertida"))
elif punto == "rev_registro_escrito":
    envolver(os, "replace", despues=registra("revertida"))
elif punto == "rev_marca_actualizada":
    envolver(os, "replace", despues=reemplaza(marca))
elif punto == "rev_tras_borrar_diario":
    envolver(os, "unlink", despues=la_ruta(diario))
elif punto in ("rev_fallo_en_el_segundo_secreto", "rev_fallo_en_el_segundo_secreto_cli"):
    # Fallo de E/S (no caída) a mitad: el error lo dice y repetir termina.
    envolver(os, "rename", fallo=todos(desde(origen), hacia(staging), vez("secreto", 2)))
else:
    raise SystemExit("punto desconocido " + punto)
if punto.endswith("_cli"):
    sys.exit(m.main(["revertir", "--si"]))
try:
    m.revertir()
except Exception as e:
    print(json.dumps({"error": type(e).__name__, "mensaje": str(e), "notas": getattr(e, "__notes__", [])}))
    sys.exit(3)
"""

    @property
    def _diario(self):
        return self.origen + ".separacion-secretos-v1.journal.json"

    def _caer_en_punto(self, punto, *, con_diario=True):
        proc = subprocess.run(
            [sys.executable, "-c", self._CAIDA_PUNTO, punto],
            env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 79, f"{punto}: no cayó donde se pedía: {proc.stderr}")
        self.assertEqual(os.path.lexists(self._diario), con_diario, f"{punto}: diario tras la caída")

    def _comprobar_final(self, res, estado):
        """Tras recuperar: HOME de secretos, volumen sin secretos, enlaces, registro y sin restos; y se puede revertir."""
        self.assertEqual(res["estado"], estado, res)
        copia = self.origen + ".heredado"
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(os.stat(self.origen).st_mode & 0o777, 0o700)
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(os.stat(os.path.join(self.origen, "cursor.key")).st_mode & 0o777, 0o600)
        self.assertEqual(self._leer(os.path.join(self.destino, "descargas.json")), '{"cola": []}')
        self.assertEqual(self._secretos_en(copia), [])
        self.assertEqual(self._secretos_en(self.destino), [])
        for resto in (self.destino + ".migrando-v1", self.origen + ".separando-secretos-v1", self._diario):
            self.assertFalse(os.path.lexists(resto), resto)
        self.assertEqual(
            [n for n in os.listdir(os.path.dirname(self.destino)) if ".descartada-" in n], [])
        for nombre in ("descargas.json", "trabajos"):
            self.assertTrue(os.path.islink(os.path.join(self.origen, nombre)), f"falta el enlace de {nombre}")
            self.assertEqual(os.readlink(os.path.join(self.origen, nombre)), os.path.join(self.destino, nombre))
        registro = json.loads(self._leer(os.path.join(self.casa, ".local", "state", "brida-migracion.json")))
        self.assertEqual(registro["estado"], "migrada")
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "ya_migrado")
        revertido = self._correr("revertir")["revertir"]
        self.assertEqual(revertido["estado"], "revertido", revertido)
        self.assertEqual(self._leer(os.path.join(self.origen, "descargas.json")), '{"cola": []}')
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)

    def _caida_y_recuperacion(self, punto, estado, *, con_diario=True, previo=None):
        self._preparar()
        if previo:
            previo()
        self._caer_en_punto(punto, con_diario=con_diario)
        self._comprobar_final(self._correr("migrar")["migrar"], estado)

    def test_caida_antes_de_escribir_el_diario(self):
        """Sin diario aún no hay nada hecho; el segundo `migrar` migra sin pedir revisión manual."""
        self._caida_y_recuperacion("antes_del_diario", "migrado", con_diario=False)

    def test_caida_con_el_diario_copiando_escrito_y_nada_mas(self):
        self._caida_y_recuperacion("diario_copiando", "migrado")

    def test_caida_a_mitad_de_la_copia_descarta_el_temporal_propio(self):
        self._preparar()
        self._caer_en_punto("copia_a_medias")
        self.assertTrue(os.path.isdir(self.destino + ".migrando-v1"), "queda una copia a medias")
        self._comprobar_final(self._correr("migrar")["migrar"], "migrado")

    def test_caida_tras_copiar_y_antes_de_la_marca(self):
        self._caida_y_recuperacion("tras_copia", "migrado")

    def test_caida_con_la_marca_escrita_y_antes_de_publicar(self):
        self._caida_y_recuperacion("tras_marca", "migrado")

    def test_caida_con_el_diario_publicando_y_antes_de_publicar(self):
        """El árbol verificado del temporal se publica en la recuperación, sin volver a copiar."""
        self._caida_y_recuperacion("diario_publicando", "recuperado")

    def test_caida_tras_publicar_y_antes_de_separar(self):
        """Volumen publicado y HOME sin tocar; antes dejaba el segundo `migrar` en rc=1."""
        self._caida_y_recuperacion("tras_publicar", "recuperado")

    def test_caida_tras_apartar_el_destino_anterior_en_una_remigracion(self):
        def previo():
            self._correr("migrar")
            self._correr("revertir")
        self._preparar()
        previo()
        self._caer_en_punto("tras_apartar")
        self.assertFalse(os.path.lexists(self.destino), "el destino anterior ya está apartado")
        self._comprobar_final(self._correr("migrar")["migrar"], "recuperado")
        apartados = [n for n in os.listdir(os.path.dirname(self.destino)) if ".revertida-" in n]
        self.assertEqual(len(apartados), 1, apartados)

    def test_caida_con_el_diario_separando_escrito(self):
        self._caida_y_recuperacion("diario_separando", "recuperado")

    def test_caida_tras_crear_la_carpeta_nueva_de_secretos(self):
        self._caida_y_recuperacion("tras_mkdir_nuevo", "recuperado")

    def test_caida_antes_de_mover_el_primer_secreto_por_punto(self):
        self._caida_y_recuperacion("antes_de_mover_secretos", "recuperado")

    def test_caida_antes_del_primer_rename_de_carpetas_por_punto(self):
        self._caida_y_recuperacion("antes_del_intercambio", "recuperado")

    def test_caida_entre_los_dos_rename_por_punto(self):
        self._caida_y_recuperacion("entre_renames", "recuperado")

    def test_caida_tras_el_segundo_rename_por_punto(self):
        self._caida_y_recuperacion("tras_intercambio", "recuperado")

    def test_caida_tras_escribir_el_registro_y_antes_de_los_enlaces(self):
        self._caida_y_recuperacion("registro_escrito", "recuperado")

    def test_caida_con_el_diario_enlazando(self):
        self._caida_y_recuperacion("diario_enlazando", "recuperado")

    def test_caida_a_mitad_de_los_enlaces_de_compatibilidad(self):
        """Con el diario aún vivo, la recuperación crea los enlaces que faltan."""
        self._caida_y_recuperacion("a_mitad_de_enlaces", "recuperado")

    def test_caida_tras_los_enlaces_y_antes_de_borrar_el_diario(self):
        self._caida_y_recuperacion("tras_enlaces", "recuperado")

    def test_caida_tras_borrar_el_diario_deja_los_enlaces_ya_creados(self):
        """El diario se borra el último, así que no hay una ventana sin enlaces."""
        self._preparar()
        self._caer_en_punto("tras_borrar_diario", con_diario=False)
        for nombre in ("descargas.json", "trabajos"):
            self.assertTrue(os.path.islink(os.path.join(self.origen, nombre)), nombre)
        self._comprobar_final(self._correr("migrar")["migrar"], "ya_migrado")

    def test_migrar_recrea_los_enlaces_perdidos_aunque_ya_este_migrado(self):
        """Red de seguridad: una migración registrada sin enlaces los recupera en el siguiente `migrar`."""
        self._preparar()
        self._correr("migrar")
        for nombre in os.listdir(self.origen):
            if os.path.islink(os.path.join(self.origen, nombre)):
                os.unlink(os.path.join(self.origen, nombre))
        self.assertFalse(os.path.lexists(os.path.join(self.origen, "descargas.json")))

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "ya_migrado", res)
        self.assertIn("descargas.json", res["enlaces_compatibilidad_recreados"])
        self.assertEqual(
            os.readlink(os.path.join(self.origen, "descargas.json")), os.path.join(self.destino, "descargas.json")
        )
        self.assertEqual(os.stat(os.path.join(self.origen, "cursor.key")).st_mode & 0o777, 0o600)

    def test_vuelta_atras_cae_tras_escribir_el_diario_deshaciendo(self):
        self._caida_y_recuperacion("deshacer_tras_diario", "migrado")

    def test_vuelta_atras_cae_tras_restaurar_el_HOME(self):
        self._caida_y_recuperacion("deshacer_tras_restaurar_home", "migrado")

    def test_vuelta_atras_cae_tras_despublicar_el_volumen(self):
        """Despublicar es un `rename` atómico: una caída después no deja un destino «ajeno» a medio borrar."""
        self._caida_y_recuperacion("deshacer_tras_despublicar", "migrado")

    def test_vuelta_atras_cae_tras_borrar_el_arbol_descartado(self):
        self._caida_y_recuperacion("deshacer_tras_borrar_el_arbol", "migrado")

    def test_vuelta_atras_de_una_remigracion_restaura_el_destino_apartado_y_el_registro(self):
        self._preparar()
        self._correr("migrar")
        self._correr("revertir")
        self._caer_en_punto("deshacer_tras_despublicar")
        self.assertFalse(os.path.lexists(self.destino))
        self._comprobar_final(self._correr("migrar")["migrar"], "migrado")

    def test_cae_tambien_durante_la_propia_recuperacion(self):
        """Caída 1 entre los dos `rename`; la recuperación cae tras su `rename` del intercambio; la tercera termina."""
        self._preparar()
        self._caer_en_punto("antes_del_intercambio")
        self._caer_en_punto("tras_intercambio")
        self._comprobar_final(self._correr("migrar")["migrar"], "recuperado")

    def test_revertir_tras_una_caida_antes_de_publicar_la_deshace_y_no_pierde_nada(self):
        self._preparar()
        self._caer_en_punto("tras_marca")

        res = self._correr("revertir")["revertir"]

        self.assertIn("error", res, res)  # nada que revertir: la recuperación dejó el HOME intacto
        self.assertFalse(os.path.lexists(self._diario))
        self.assertFalse(os.path.lexists(self.destino + ".migrando-v1"))
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")

    def test_el_plan_muestra_la_fase_del_diario(self):
        self._preparar()
        self._caer_en_punto("tras_publicar")

        plan = self._correr("plan")["plan"]

        self.assertTrue(plan["separacion_pendiente"], plan)
        self.assertEqual(plan["migracion_fase"], "publicando", plan)

    def test_sin_volumen_revertir_no_descarta_el_temporal_ni_el_diario(self):
        """La recuperación de la fase `copiando` necesita el volumen: sin él falla cerrado y conserva el diario."""
        self._preparar()
        self._caer_en_punto("tras_marca")
        shutil.rmtree(os.path.join(self.vols, "Datos"))

        res = self._correr("revertir")["revertir"]

        self.assertIn("error", res, res)
        self.assertTrue(os.path.isfile(self._diario), "el diario se conserva")
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)


    def test_el_clasificador_cubre_nombres_de_secretos_en_espanol_y_api_key(self):
        """`secreto`, `passwd` y `api_key.txt` no pueden viajar al volumen."""
        for nombre in ("api_key.txt", "api-key.json", "secreto.json", "secretos.txt", "passwd", "mi-contrasena.txt",
                       "credenciales.json", "apikey.txt"):
            self.assertTrue(rutas.es_sensible(nombre), nombre)
        for nombre in ("descargas.json", "trabajos", "keyboard-layout.json", "estado.json", "firma-brida-auditoria.jsonl"):
            self.assertFalse(rutas.es_sensible(nombre), nombre)
        self.assertFalse(rutas.es_sensible("firma-brida.json"))

    def test_fijar_el_modo_de_un_secreto_no_traga_errores(self):
        """Un modo 0200 se corrige; si no se puede fijar 0600, se detiene en lugar de seguir en silencio."""
        from unittest import mock

        from gestor_modelos import migracion_estado as m

        ruta = os.path.join(self.casa, "secreto-de-prueba.token")
        self._escribir(ruta, "token")
        os.chmod(ruta, 0o200)
        m._asegurar_modo_secreto(ruta)
        self.assertEqual(os.stat(ruta).st_mode & 0o777, 0o600)

        os.chmod(ruta, 0o644)
        with mock.patch.object(m.os, "fchmod", side_effect=OSError(1, "no permitido")):
            with self.assertRaises(m.MigracionError):
                m._asegurar_modo_secreto(ruta)
        os.symlink(ruta, ruta + ".enlace")
        m._asegurar_modo_secreto(ruta + ".enlace")  # un enlace no se toca
        self.assertEqual(os.stat(ruta).st_mode & 0o777, 0o644)

    def test_un_secreto_ilegible_detiene_la_migracion_sin_tocar_nada(self):
        """Fallo cerrado: `validar_archivos_sensibles` rechaza un secreto 0200 antes de crear nada en el volumen."""
        self._preparar()
        ruta = os.path.join(self.origen, "voz-servicio.token")
        self._escribir(ruta, "token-voz")
        os.chmod(ruta, 0o200)

        res = self._correr("migrar")["migrar"]

        self.assertIn("error", res, res)
        self.assertFalse(os.path.lexists(self.destino))
        self.assertFalse(os.path.lexists(self._diario))
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        os.chmod(ruta, 0o600)

    def test_la_vuelta_atras_informa_si_la_compensacion_falla(self):
        """El error de la compensación no se traga; queda como nota del error original."""
        self._preparar()
        codigo = r"""
import json, os
from gestor_modelos import migracion_estado as m
real = m._deshacer_separacion
def falla(*a, **k):
    real(*a, **k)
    return "OSError: fallo sintético de la compensación"
m._deshacer_separacion = falla
real_json = m._escribir_json_atomico
def fallar(ruta, datos, *a, **k):
    if ruta == m._registro() and datos.get("estado") == "migrada":
        raise OSError(5, "fallo sintético al registrar")
    return real_json(ruta, datos, *a, **k)
m._escribir_json_atomico = fallar
try:
    m.migrar()
except OSError as e:
    print(json.dumps({"notas": getattr(e, "__notes__", [])}))
"""
        res = self._correr_codigo(codigo)
        self.assertTrue(any("compensación" in n for n in res["notas"]), res)
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")

    # ---- La transacción de firmas pendiente se cierra al arrancar el backend --------------

    def test_el_arranque_del_backend_asienta_la_transaccion_pendiente_sin_esperar_otra_alta(self):
        self._preparar()
        self.assertEqual(self._firmas("caer_tras_publicar").returncode, 77)
        self.assertEqual(self._asientos(), [])

        res = self._correr_codigo(
            "import json\nfrom gestor_modelos import app_api\n"
            "r = app_api.despachar(['firma', 'estado', '--json'])\n"
            "print(json.dumps({'pendiente': r.get('transaccion_pendiente')}))"
        )

        self.assertEqual(res, {"pendiente": False})
        asientos = self._asientos()
        self.assertEqual(len(asientos), 1, asientos)
        self.assertTrue(asientos[0]["recuperado"])
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_el_arranque_no_duplica_el_asiento_si_ya_estaba(self):
        self._preparar()
        self.assertEqual(self._firmas("caer_tras_auditar").returncode, 78)
        orden = ("import json\nfrom gestor_modelos import app_api\n"
                 "app_api.despachar(['firma', 'estado', '--json'])\nprint(json.dumps({}))")

        self._correr_codigo(orden)
        self._correr_codigo(orden)

        self.assertEqual(len(self._asientos()), 1)
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_sin_volumen_el_arranque_conserva_la_marca_y_estado_la_muestra(self):
        self._preparar()
        # El caso es un registro compartido en el volumen (migración hecha); con el estado en el HOME el registro
        # no depende del volumen y la transacción sí se puede comprobar.
        self._escribir(os.path.join(self.casa, ".local", "state", "brida-migracion.json"), '{"estado": "migrada"}')
        self.assertEqual(self._firmas("caer_tras_publicar").returncode, 77)
        shutil.rmtree(os.path.join(self.vols, "Datos"))

        res = self._correr_codigo(
            "import json\nfrom gestor_modelos import app_api, firmas\n"
            "r = app_api.despachar(['firma', 'estado', '--json'])\n"
            "print(json.dumps({'pendiente': r.get('transaccion_pendiente'), 'ok': isinstance(r, dict)}))"
        )

        self.assertEqual(res, {"pendiente": True, "ok": True}, res)
        self.assertTrue(os.path.isfile(self._marca_transaccion), "no se descarta una marca que no se puede comprobar")

    def test_la_reconciliacion_retira_los_temporales_de_transaccion_huerfanos(self):
        """El temporal de una ejecución muerta no queda en el volumen compartido."""
        self._preparar()
        self.assertEqual(self._firmas("caer_antes_de_publicar").returncode, 79)
        huerfano = os.path.join(self.origen, "firma-brida.json.transaccion-1-aa.tmp")
        self._escribir(huerfano, "{}", 0o600)

        self.assertEqual(json.loads(self._firmas("reconciliar").stdout), {"r": "descartada", "r2": None})

        self.assertFalse(os.path.lexists(huerfano))

    def test_el_error_de_auditoria_final_avisa_de_que_el_registro_puede_haber_cambiado(self):
        """Si falla también la restauración, el mensaje al llamador lo dice."""
        self._preparar()
        res = self._correr_codigo(
            "import json, os\nfrom gestor_modelos import firmas, firmas_almacen, rutas\n"
            "rutas.asegurar_firmas()\n"
            "huella = 'sha256:' + 'a' * 32\n"
            "entrada = firmas._entrada_clave('Brida instalada', 'clave-publica-sintetica', huella, '2026-12-03 10:00:00')\n"
            "registro = firmas._crear_registro([entrada], huella, alguna_vez=True)\n"
            "def mal(*a, **k):\n    raise OSError('auditoría caída')\n"
            "firmas_almacen._anotar_auditoria = mal\n"
            "real = rutas.eliminar_temporal_sensible\n"
            "def elimina(ruta):\n"
            "    if os.path.basename(ruta) in (firmas.TRANSACCION_PENDIENTE, 'firma-brida.json'):\n"
            "        raise OSError('no se puede borrar')\n"
            "    return real(ruta)\n"
            "rutas.eliminar_temporal_sensible = elimina\n"
            "try:\n"
            "    firmas._guardar_registro_con_auditoria(registro, accion='firma.brida.registrar', huella=huella,"
            " etiqueta='Brida instalada', evento='clave_brida_registrada')\n"
            "except firmas.ErrorAuditoriaFinal as e:\n"
            "    print(json.dumps({'mensaje': str(e)}))\n"
        )
        self.assertIn("puede haber quedado publicado", res["mensaje"])

    # ---- `revertir` reanudable --------------------------------------------------------

    def _preparar_con_secretos(self):
        """`_preparar` más dos tokens de servicio: tres secretos (`cursor.key` y los dos tokens) para que «a mitad
        del bucle» sea real. `firma-brida.json` y su lock son registros compartidos, no secretos."""
        raiz = self._preparar()
        self._escribir(os.path.join(self.origen, "haru-servicio.token"), "token-haru-sintetico", 0o600)
        self._escribir(os.path.join(self.origen, "voz-servicio.token"), "token-voz-sintetico", 0o600)
        return raiz

    def _caer_revirtiendo(self, punto, *, con_diario=True):
        """`revertir` cae (os._exit) en `punto`; la migración ya estaba hecha."""
        proc = subprocess.run(
            [sys.executable, "-c", self._CAIDA_REVERTIR, punto],
            env=_entorno(self.casa, self.cfg, self.vols),
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 79, f"{punto}: no cayó donde se pedía: {proc.stdout} {proc.stderr}")
        self.assertEqual(os.path.lexists(self._diario), con_diario, f"{punto}: diario tras la caída")

    def _comprobar_reversion(self, *, volumen=True):
        """Estado final de una reversión: carpeta real con el estado público y los secretos, sin restos ni enlaces
        al volumen, registro `revertida`, marca del volumen (si está montado) y volumen intacto."""
        copia = self.origen + ".heredado"
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        self.assertEqual(self._leer(os.path.join(self.origen, "descargas.json")), '{"cola": []}')
        self.assertEqual(self._leer(os.path.join(self.origen, "trabajos", "t1.json")), '{"origen": "heredado"}')
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(self._leer(os.path.join(self.origen, "firma-brida.json")), '{"clave": "secreta"}')
        for secreto, texto in (("cursor.key", "k" * 32), ("haru-servicio.token", "token-haru-sintetico"),
                               ("voz-servicio.token", "token-voz-sintetico")):
            self.assertEqual(self._leer(os.path.join(self.origen, secreto)), texto, secreto)
            self.assertEqual(os.stat(os.path.join(self.origen, secreto)).st_mode & 0o777, 0o600, secreto)
        for base, carpetas, archivos in os.walk(self.origen):
            for nombre in carpetas + archivos:
                ruta = os.path.join(base, nombre)
                if os.path.islink(ruta):
                    # Único enlace legítimo: el que `_preparar` dejó en el estado heredado (un dato del usuario que se
                    # conserva tal cual). Ningún enlace de compatibilidad hacia el volumen puede sobrevivir.
                    self.assertEqual(
                        (os.path.relpath(ruta, self.origen), os.readlink(ruta)), ("enlace", "firma-brida.json"),
                        f"enlace sin retirar tras la reversión: {ruta} -> {os.readlink(ruta)}",
                    )
        for resto in (copia, self.origen + ".revirtiendo-v1", self.origen + ".separando-secretos-v1",
                      self.origen + ".vuelta-v1", self._diario):
            self.assertFalse(os.path.lexists(resto), resto)
        registro = json.loads(self._leer(os.path.join(self.casa, ".local", "state", "brida-migracion.json")))
        self.assertEqual(registro["estado"], "revertida")
        if volumen:
            self.assertEqual(self._leer(os.path.join(self.destino, "descargas.json")), '{"cola": []}')
            self.assertEqual(json.loads(self._leer(os.path.join(self.destino, ".migracion-estado.json")))["estado"],
                             "revertida")
        self.assertEqual(self._secretos_en(self.destino) if volumen else [], [])

    def _caida_de_revertir(self, punto, *, con_diario=True, estado_reintento="revertido"):
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo(punto, con_diario=con_diario)

        res = self._correr("revertir")["revertir"]

        if estado_reintento == "revertido":
            self.assertEqual(res["estado"], "revertido", res)
            self.assertTrue(res.get("recuperado"), res)
        else:  # la caída fue tras borrar el diario: ya no hay nada que reanudar
            self.assertIn("nada que revertir", res.get("mensaje", ""), res)
        self._comprobar_reversion()
        # Y se puede volver a migrar (el destino revertido se aparta, no se pisa).
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")

    def test_revertir_cae_antes_de_escribir_el_diario(self):
        """Sin diario aún no hay efectos: el reintento revierte entero."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_antes_del_diario", con_diario=False)

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertFalse(res.get("recuperado"), res)
        self._comprobar_reversion()

    def test_revertir_cae_con_el_diario_revirtiendo_y_nada_mas(self):
        self._caida_de_revertir("rev_diario_revirtiendo")

    def test_revertir_cae_tras_quitar_el_primer_enlace_de_compatibilidad(self):
        self._caida_de_revertir("rev_tras_quitar_el_primer_enlace")

    def test_revertir_cae_tras_crear_el_staging(self):
        self._caida_de_revertir("rev_tras_crear_el_staging")

    def test_revertir_cae_a_mitad_del_bucle_de_secretos(self):
        """El secreto movido está en el staging y los otros siguen en origen: el reintento termina de moverlos."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_a_mitad_de_los_secretos")
        staging = self.origen + ".revirtiendo-v1"
        self.assertEqual(os.listdir(staging), ["cursor.key"])
        self.assertEqual(sorted(n for n in os.listdir(self.origen) if n.endswith(".token")),
                         ["haru-servicio.token", "voz-servicio.token"])

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertEqual(res["secretos_conservados"], ["cursor.key", "haru-servicio.token", "voz-servicio.token"])
        self._comprobar_reversion()

    def test_revertir_cae_antes_de_rmdir_del_origen(self):
        self._caida_de_revertir("rev_antes_de_rmdir_origen")

    def test_revertir_cae_tras_rmdir_del_origen_y_el_reintento_no_dice_nada_que_revertir(self):
        """Sin `origen`, los secretos en el staging y la copia aparte; antes quedaba atascado."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_tras_rmdir_origen")
        self.assertFalse(os.path.lexists(self.origen))
        self.assertTrue(os.path.isdir(self.origen + ".revirtiendo-v1"))

        res = self._correr("revertir")["revertir"]

        self.assertNotIn("nada que revertir", res.get("mensaje", ""), res)
        self.assertEqual(res["estado"], "revertido", res)
        self._comprobar_reversion()

    def test_revertir_cae_tras_rename_de_la_copia_a_origen(self):
        """`origen` ya es la copia pública y los secretos siguen en el staging."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_tras_rename_copia")
        self.assertFalse(os.path.lexists(os.path.join(self.origen, "cursor.key")))
        self.assertTrue(os.path.isfile(os.path.join(self.origen + ".revirtiendo-v1", "cursor.key")))

        self._comprobar_final_de_revertir_tras_caida()

    def _comprobar_final_de_revertir_tras_caida(self):
        res = self._correr("revertir")["revertir"]
        self.assertEqual(res["estado"], "revertido", res)
        self.assertTrue(res.get("recuperado"), res)
        self._comprobar_reversion()

    def test_revertir_cae_a_mitad_de_la_devolucion_de_secretos(self):
        self._caida_de_revertir("rev_a_mitad_de_la_devolucion")

    def test_revertir_cae_tras_rmdir_del_staging(self):
        self._caida_de_revertir("rev_tras_rmdir_staging")

    def test_revertir_cae_con_el_diario_revertida(self):
        self._caida_de_revertir("rev_diario_revertida")

    def test_revertir_cae_tras_escribir_el_registro_revertida(self):
        self._caida_de_revertir("rev_registro_escrito")

    def test_revertir_cae_tras_actualizar_la_marca_del_volumen(self):
        self._caida_de_revertir("rev_marca_actualizada")

    def test_revertir_cae_tras_borrar_el_diario(self):
        self._caida_de_revertir("rev_tras_borrar_diario", con_diario=False, estado_reintento="nada")

    def test_revertir_cae_durante_la_propia_recuperacion(self):
        """Caída 1 tras `rmdir(origen)`; la recuperación cae tras `rename(copia, origen)`; la tercera termina."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_tras_rmdir_origen")
        self._caer_revirtiendo("rev_tras_rename_copia")
        self._comprobar_final_de_revertir_tras_caida()

    def test_revertir_sin_volumen_termina_una_reversion_empezada(self):
        """El diario de reversión no necesita el volumen: el HOME queda restaurado y la marca se omite."""
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_tras_rmdir_origen")
        shutil.rmtree(os.path.join(self.vols, "Datos"))

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self.assertFalse(res["volumen_montado"])
        self.assertFalse(res["marca_del_volumen_actualizada"])
        self._comprobar_reversion(volumen=False)

    def test_migrar_termina_una_reversion_empezada_sin_migrar_a_continuacion(self):
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_a_mitad_de_los_secretos")

        res = self._correr("migrar")["migrar"]

        self.assertEqual(res["estado"], "recuperado", res)
        self.assertEqual(res["operacion"], "revertir", res)
        self._comprobar_reversion()
        self.assertEqual(self._correr("migrar")["migrar"]["estado"], "migrado")

    def test_el_plan_muestra_la_fase_y_la_operacion_de_una_reversion_pendiente(self):
        self._preparar_con_secretos()
        self._correr("migrar")
        self._caer_revirtiendo("rev_tras_rename_copia")

        plan = self._correr("plan")["plan"]

        self.assertTrue(plan["separacion_pendiente"], plan)
        self.assertEqual(plan["migracion_fase"], "revirtiendo", plan)
        self.assertEqual(plan["operacion_pendiente"], "revertir", plan)

    def test_un_fallo_de_entrada_salida_en_revertir_lo_dice_y_repetir_lo_termina(self):
        """El error no promete lo que no pasa: conserva el diario y dice que se termina al repetir."""
        self._preparar_con_secretos()
        self._correr("migrar")
        proc = subprocess.run(
            [sys.executable, "-c", self._CAIDA_REVERTIR, "rev_fallo_en_el_segundo_secreto"],
            env=_entorno(self.casa, self.cfg, self.vols), capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 3, proc.stderr)
        salida = json.loads(proc.stdout.strip().splitlines()[-1])
        self.assertTrue(any("se termina al repetir" in n for n in salida["notas"]), salida)
        self.assertTrue(os.path.isfile(self._diario), "el diario se conserva")

        res = self._correr("revertir")["revertir"]

        self.assertEqual(res["estado"], "revertido", res)
        self._comprobar_reversion()

    def test_la_orden_de_consola_muestra_el_aviso_de_que_se_termina_al_repetir(self):
        self._preparar_con_secretos()
        self._correr("migrar")

        proc = subprocess.run(
            [sys.executable, "-c", self._CAIDA_REVERTIR, "rev_fallo_en_el_segundo_secreto_cli"],
            env=_entorno(self.casa, self.cfg, self.vols), capture_output=True, text=True, timeout=60,
        )

        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("se termina al repetir", proc.stderr)

    def test_revertir_con_datos_publicos_en_la_carpeta_de_secretos_no_mueve_nada_ni_escribe_diario(self):
        self._preparar_con_secretos()
        self._correr("migrar")
        self._escribir(os.path.join(self.origen, "extra-publico.json"), "{}")
        antes = _arbol(self.origen)

        res = self._correr("revertir")["revertir"]

        self.assertIn("datos públicos o inesperados", res.get("mensaje", ""), res)
        self.assertEqual(_arbol(self.origen), antes)
        self.assertFalse(os.path.lexists(self._diario))
        self.assertFalse(os.path.lexists(self.origen + ".revirtiendo-v1"))

    # ---- Vuelta atrás con enlaces de compatibilidad --------------------------

    def _comprobar_hogar_original(self):
        """La vuelta atrás dejó el HOME como antes de migrar: una sola carpeta con todo, sin enlaces ni restos."""
        self.assertTrue(os.path.isdir(self.origen) and not os.path.islink(self.origen))
        for nombre in ("cursor.key", "firma-brida.json", "firma-brida.json.lock", "descargas.json"):
            self.assertTrue(os.path.isfile(os.path.join(self.origen, nombre)), nombre)
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        for nombre in os.listdir(self.origen):
            if os.path.islink(os.path.join(self.origen, nombre)):
                self.assertEqual(os.readlink(os.path.join(self.origen, nombre)), "firma-brida.json", nombre)
        for resto in (self.origen + ".vuelta-v1", self.origen + ".heredado", self.origen + ".separando-secretos-v1"):
            self.assertFalse(os.path.lexists(resto), resto)

    _MIGRAR_FALLA_EL_DIARIO = r"""
import json, os
from gestor_modelos import migracion_estado as m
diario = m.rutas.estado_heredado() + ".separacion-secretos-v1.journal.json"
real = os.unlink
def unlink(ruta, *a, **k):
    if str(ruta) == diario:  # el borrado del diario falla siempre (E/S): en la migración y en su vuelta atrás
        raise OSError(5, "fallo sintético al borrar el diario")
    return real(ruta, *a, **k)
os.unlink = unlink
try:
    m.migrar()
except Exception as e:
    print(json.dumps({"error": type(e).__name__, "notas": getattr(e, "__notes__", [])}))
"""

    def test_si_falla_el_borrado_del_diario_con_los_enlaces_creados_la_vuelta_atras_no_se_atasca(self):
        """Con los enlaces dentro de `origen`, `rmdir(origen)` fallaba (ENOTEMPTY) y los secretos quedaban
        repartidos entre `origen` y `.vuelta-v1`."""
        self._preparar_con_secretos()

        res = self._correr_codigo(self._MIGRAR_FALLA_EL_DIARIO)

        self.assertTrue(any("se reanuda al repetir" in n for n in res["notas"]), res)
        self._comprobar_hogar_original()
        self.assertTrue(os.path.isfile(self._diario), "el diario sigue: no se pudo borrar")
        # Reintento con `migrar`: termina la vuelta atrás y migra.
        self._comprobar_final(self._correr("migrar")["migrar"], "migrado")

    def test_tras_la_vuelta_atras_con_enlaces_atascada_revertir_deja_el_HOME_intacto(self):
        self._preparar_con_secretos()
        self._correr_codigo(self._MIGRAR_FALLA_EL_DIARIO)

        res = self._correr("revertir")["revertir"]

        self.assertIn("nada que revertir", res.get("mensaje", ""), res)
        self._comprobar_hogar_original()
        self.assertFalse(os.path.lexists(self._diario))
        self.assertFalse(os.path.lexists(self.destino), "el volumen quedó despublicado")

    def _caida_en_la_vuelta(self, punto):
        """Con tres secretos y los enlaces creados: caída dentro de la vuelta atrás y recuperación con `migrar`."""
        self._preparar_con_secretos()
        self._caer_en_punto(punto)

        self._comprobar_final(self._correr("migrar")["migrar"], "migrado")

        # `_comprobar_final` revierte al terminar: los tres secretos siguen en su carpeta y con su contenido.
        self.assertEqual(self._leer(os.path.join(self.origen, "haru-servicio.token")), "token-haru-sintetico")
        self.assertEqual(self._leer(os.path.join(self.origen, "voz-servicio.token")), "token-voz-sintetico")

    def test_vuelta_atras_con_enlaces_cae_tras_quitar_el_primer_enlace(self):
        self._caida_en_la_vuelta("vuelta_tras_quitar_el_primer_enlace")

    def test_vuelta_atras_con_enlaces_cae_tras_crear_la_carpeta_de_vuelta(self):
        self._caida_en_la_vuelta("vuelta_tras_crear_la_vuelta")

    def test_vuelta_atras_con_enlaces_cae_a_mitad_del_bucle_de_secretos(self):
        self._caida_en_la_vuelta("vuelta_tras_mover_el_primer_secreto")

    def test_vuelta_atras_con_enlaces_cae_antes_de_rmdir_del_origen(self):
        self._caida_en_la_vuelta("vuelta_antes_de_rmdir_origen")

    def test_vuelta_atras_con_enlaces_cae_tras_rmdir_del_origen(self):
        self._caida_en_la_vuelta("vuelta_tras_rmdir_origen")

    def test_vuelta_atras_con_enlaces_cae_tras_rename_de_la_copia(self):
        self._caida_en_la_vuelta("vuelta_tras_rename_copia")

    def test_vuelta_atras_con_enlaces_cae_a_mitad_de_la_devolucion(self):
        self._caida_en_la_vuelta("vuelta_tras_devolver_el_primer_secreto")

    def test_vuelta_atras_con_enlaces_cae_tras_rmdir_de_la_vuelta(self):
        self._caida_en_la_vuelta("vuelta_tras_rmdir_vuelta")

    def test_la_vuelta_atras_con_enlaces_cae_y_revertir_deja_el_HOME_intacto(self):
        """El otro camino de reintento: `revertir` completa la vuelta atrás y no encuentra nada que revertir."""
        self._preparar_con_secretos()
        self._caer_en_punto("vuelta_tras_rmdir_origen")

        res = self._correr("revertir")["revertir"]

        self.assertIn("nada que revertir", res.get("mensaje", ""), res)
        self._comprobar_hogar_original()
        self.assertFalse(os.path.lexists(self._diario))

    def test_un_secreto_con_el_mismo_nombre_a_ambos_lados_no_se_pisa_en_la_vuelta_atras(self):
        """Antes `rename` sobrescribía en silencio; ahora la vuelta atrás se detiene y conserva los dos."""
        from gestor_modelos import migracion_estado as m
        origen = os.path.join(self._tmp, "o")
        copia = os.path.join(self._tmp, "c")
        os.makedirs(origen)
        os.makedirs(copia)
        self._escribir(os.path.join(origen, "cursor.key"), "nuevo")
        self._escribir(os.path.join(copia, "cursor.key"), "tardio")

        error = m._deshacer_separacion(origen, copia, origen + ".nuevo")

        self.assertIn("existe a la vez", error or "")
        self.assertEqual(self._leer(os.path.join(origen + ".vuelta-v1", "cursor.key")), "nuevo")
        self.assertEqual(self._leer(os.path.join(origen, "cursor.key")), "tardio")

    # ---- Volumen sin montar con un diario pendiente ---------------------------

    def _revertir_sin_volumen_con_diario(self, punto, fase):
        self._preparar()
        self._caer_en_punto(punto)
        shutil.rmtree(os.path.join(self.vols, "Datos"))
        antes = _arbol(self.casa)

        res = self._correr("revertir")["revertir"]

        self.assertIn("error", res, res)
        self.assertIn("no está accesible", res["mensaje"], res)
        self.assertIn("volumen", res["mensaje"], res)
        self.assertNotIn("otro destino", res["mensaje"], res)
        self.assertEqual(_arbol(self.casa), antes, "no se toca nada")
        self.assertTrue(os.path.isfile(self._diario), "el diario se conserva")
        self.assertEqual(self._leer(os.path.join(self.origen, "cursor.key")), "k" * 32)
        self.assertEqual(self._correr("plan")["plan"]["migracion_fase"], fase, "el plan muestra la fase real")

    def test_revertir_sin_volumen_con_el_diario_copiando_dice_que_falta_el_volumen(self):
        self._revertir_sin_volumen_con_diario("diario_copiando", "copiando")

    def test_revertir_sin_volumen_con_el_diario_publicando_dice_que_falta_el_volumen(self):
        self._revertir_sin_volumen_con_diario("diario_publicando", "publicando")

    def test_revertir_sin_volumen_con_el_diario_separando_dice_que_falta_el_volumen(self):
        """Decía «es de otro destino»."""
        self._revertir_sin_volumen_con_diario("diario_separando", "separando")

    def test_revertir_sin_volumen_con_el_diario_enlazando_dice_que_falta_el_volumen(self):
        self._revertir_sin_volumen_con_diario("diario_enlazando", "enlazando")

    def test_revertir_sin_volumen_con_el_diario_deshaciendo_dice_que_falta_el_volumen(self):
        self._revertir_sin_volumen_con_diario("deshacer_tras_diario", "deshaciendo")

    def test_un_diario_de_otro_destino_con_el_volumen_montado_sigue_diciendo_otro_destino(self):
        self._preparar()
        self._caer_en_punto("diario_separando")
        datos = json.loads(self._leer(self._diario))
        otro = os.path.join(self.casa, "otro", "estado")
        os.makedirs(os.path.dirname(otro))
        datos["destino"] = otro
        self._escribir(self._diario, json.dumps(datos))

        res = self._correr("revertir")["revertir"]

        self.assertIn("otro destino", res.get("mensaje", ""), res)

    # ---- El arranque no bloquea órdenes ---------------------------------------

    def test_el_arranque_no_bloquea_ninguna_orden_si_otro_proceso_tiene_el_registro(self):
        """Con la marca pendiente y el bloqueo del registro retenido por otro proceso, `firma estado` responde en
        segundos con `transaccion_pendiente: true`; al soltarlo, la siguiente orden asienta una sola vez."""
        import time

        self._preparar()
        self.assertEqual(self._firmas("caer_tras_publicar").returncode, 77)
        orden = ("import json\nfrom gestor_modelos import app_api\n"
                 "r = app_api.despachar(['firma', 'estado', '--json'])\n"
                 "print(json.dumps({'pendiente': r.get('transaccion_pendiente')}))")
        titular = subprocess.Popen(
            [sys.executable, "-c",
             "import sys\nfrom gestor_modelos import firmas\n"
             "with firmas._bloquear_registro():\n    print('listo', flush=True)\n    sys.stdin.readline()\n"],
            env=_entorno(self.casa, self.cfg, self.vols), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        try:
            self.assertEqual(titular.stdout.readline().strip(), "listo")
            inicio = time.monotonic()

            res = self._correr_codigo(orden)

            self.assertLess(time.monotonic() - inicio, 5, "la orden no debe esperar el bloqueo del registro")
            self.assertEqual(res, {"pendiente": True})
            self.assertTrue(os.path.isfile(self._marca_transaccion), "la marca se conserva")
            self.assertEqual(self._asientos(), [])
        finally:
            titular.stdin.write("\n")
            titular.stdin.flush()
            titular.wait(timeout=30)

        self.assertEqual(self._correr_codigo(orden), {"pendiente": False})
        self.assertEqual(len(self._asientos()), 1)
        self.assertFalse(os.path.lexists(self._marca_transaccion))

    def test_una_alta_o_revocacion_sigue_esperando_el_bloqueo_sin_plazo(self):
        """Solo el arranque tiene plazo: `_bloquear_registro()` sin argumentos espera hasta obtenerlo."""
        self._preparar()
        res = self._correr_codigo(
            "import json, threading, time\nfrom gestor_modelos import firmas, firmas_almacen\n"
            "firmas_almacen.PLAZO_ARRANQUE_S = 0.01\n"
            "tomado = threading.Event(); soltar = threading.Event(); obtuvo = []\n"
            "def titular():\n"
            "    with firmas._bloquear_registro():\n"
            "        tomado.set(); soltar.wait(5)\n"
            "# `flock` es por descriptor: dos descriptores del mismo proceso se excluyen entre sí.\n"
            "t = threading.Thread(target=titular); t.start(); tomado.wait(5)\n"
            "try:\n"
            "    with firmas._bloquear_registro(0.1):\n"
            "        pass\n"
            "    plazo = 'obtenido'\n"
            "except firmas.RegistroOcupado:\n"
            "    plazo = 'ocupado'\n"
            "def esperar():\n"
            "    with firmas._bloquear_registro():\n"
            "        obtuvo.append(True)\n"
            "w = threading.Thread(target=esperar); w.start(); time.sleep(0.3)\n"
            "antes = list(obtuvo); soltar.set(); w.join(5); t.join(5)\n"
            "print(json.dumps({'plazo': plazo, 'antes': antes, 'despues': obtuvo}))"
        )
        self.assertEqual(res, {"plazo": "ocupado", "antes": [], "despues": [True]})


if __name__ == "__main__":
    unittest.main()
