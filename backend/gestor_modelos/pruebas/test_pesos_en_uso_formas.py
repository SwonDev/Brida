# portabilidad: fixture sintético — repositorios, carpetas y servicios inventados en una caché temporal
"""Las formas menos obvias de usar un modelo, y lo que pasa si alguien empieza a usarlo mientras se borra."""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import shutil
import socket
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento, gestion, idioma, limpieza, pesos_en_uso, rutas
from gestor_modelos.pruebas import test_pesos_en_uso as comun

NUEVA, VIEJA, TROZO1, TROZO2 = comun.NUEVA, comun.VIEJA, comun.TROZO1, comun.TROZO2


def _sha(ruta: str) -> str:
    return hashlib.sha256(Path(ruta).read_bytes()).hexdigest()


class TestOtrasFormas(comun.Base):
    """Un peso que ningún repositorio enlaza. Cada prueba comprueba antes que, sin ese uso, se ofrecería."""

    def setUp(self):
        super().setUp()
        self.suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        self.assertEqual(self._toca(self.suelto), [self.suelto])

    def _en_uso(self):
        self.assertEqual(self._toca(self.suelto), [])

    def _plist(self, **datos):
        with open(f"{self.agentes}/otro.programa.plist", "wb") as f:
            plistlib.dump(datos, f)

    def test_enlace_en_una_subcarpeta_del_modelo(self):
        carpeta = f"{self.v}/aparte/m"
        os.makedirs(carpeta)
        Path(carpeta, "m.gguf").write_bytes(b"pesos")
        self._enlace(self.suelto, f"{carpeta}/ngram/tabla.gguf")
        self._catalogo(m={"pesos": f"{carpeta}/m.gguf"})
        self._en_uso()

    def test_subcarpeta_enlazada_dentro_de_la_carpeta_del_catalogo(self):
        self._enlace(self.suelto, f"{self.v}/tablas/tabla.gguf")
        self._enlace(f"{self.v}/tablas", f"{self.v}/aparte/m/ngram")
        self._catalogo(m={"ruta": f"{self.v}/aparte/m"})
        self._en_uso()

    def test_la_receta_nombra_la_carpeta_y_el_catalogo_tambien(self):
        self._enlace(self.suelto, f"{self.v}/aparte/m/ngram/tabla.gguf")
        Path(self.v, "receta.json").write_text(json.dumps({"dir": f"{self.v}/aparte/m"}))
        self._catalogo(m={"receta": f"{self.v}/receta.json", "ruta": f"{self.v}/aparte/m"})
        self._en_uso()

    def test_guion_de_un_servicio(self):
        Path(self.v, "arrancar.sh").write_text(f'#!/bin/sh\nexec motor -m "{self.suelto}"\n')
        self._plist(ProgramArguments=["/bin/sh", f"{self.v}/arrancar.sh"])
        self._en_uso()

    def test_ruta_relativa_a_la_carpeta_de_trabajo_del_servicio(self):
        self._enlace(self.suelto, f"{self.v}/trabajo/modelos/m.gguf")
        self._plist(WorkingDirectory=f"{self.v}/trabajo", ProgramArguments=["motor", "-m", "modelos/m.gguf"])
        self._en_uso()

    def test_casa_por_su_variable(self):
        with mock.patch.dict(os.environ, HOME=self.v):
            for i, escrita in enumerate(("$HOME/atajo.gguf", "${HOME}/atajo.gguf")):
                with self.subTest(escrita):
                    enlace = self._enlace(self.suelto, f"{self.v}/atajo.gguf")
                    Path(self.conf, "motor.conf").write_text(f"MODELO={escrita}\n")
                    self._en_uso()
                    os.unlink(enlace)

    def test_nombres_dificiles(self):
        for nombre in ("Disco de Juan's", "Año nuevo", "Mis modelos de lenguaje de este año (copia)", "a, b; c"):
            enlace = self._enlace(self.suelto, f"{self.v}/{nombre}/m.gguf")
            with self.subTest(nombre, donde="catálogo"):
                self._catalogo(m={"pesos": enlace})
                self._en_uso()
                self._catalogo()
            with self.subTest(nombre, donde="servicio"):
                self._plist(ProgramArguments=["motor", "-m", enlace])
                self._en_uso()
                os.unlink(f"{self.agentes}/otro.programa.plist")
            with self.subTest(nombre, donde="configuración"):
                Path(self.conf, "motor.json").write_text(json.dumps({"modelo": enlace}))
                self._en_uso()
                os.unlink(f"{self.conf}/motor.json")
            with self.subTest(nombre, donde="proceso"), \
                    mock.patch.object(pesos_en_uso, "salida_ps", lambda *a, **k: f"/x/motor -m {enlace} --port 80\n"):
                self._en_uso()
            os.unlink(enlace)

    def test_configuracion_que_es_un_enlace(self):
        Path(self.v, "motor.toml").write_text(f'modelo = "{self.suelto}"\n')
        self._enlace(f"{self.v}/motor.toml", f"{self.conf}/motor.toml")
        self._en_uso()

    def test_ruta_del_volumen_de_datos(self):
        """`/System/Volumes/Data/…` y `/…` son el mismo archivo con dos nombres."""
        otra = "/System/Volumes/Data" + self.suelto
        if not os.path.exists(otra):
            self.skipTest("esta carpeta no está en el volumen de datos")
        self._catalogo(m={"pesos": otra})
        self._en_uso()

    def test_montaje_dentro_de_la_propia_cache(self):
        self._enlace(self.suelto, f"{self.cache.hub}/montajes/m/{TROZO2}")
        self._en_uso()

    def test_lo_que_no_se_puede_leer_no_se_da_por_libre(self):
        ilegible = f"{self.v}/modelos/montajes/privado"
        self._enlace(self.suelto, f"{ilegible}/m.gguf")
        os.chmod(ilegible, 0)
        self.addCleanup(os.chmod, ilegible, 0o700)
        self._en_uso()

    def test_un_servicio_que_no_se_puede_leer(self):
        self._plist(ProgramArguments=["motor", "-m", self.suelto])
        os.chmod(f"{self.agentes}/otro.programa.plist", 0)
        self._en_uso()

    def test_una_tuberia_no_deja_la_lectura_esperando(self):
        os.mkfifo(f"{self.v}/receta.json")
        os.mkfifo(f"{self.agentes}/otro.plist")
        self._catalogo(m={"receta": f"{self.v}/receta.json"})
        lectura = threading.Thread(target=self._propuestas, daemon=True)
        lectura.start()
        lectura.join(20)
        self.assertFalse(lectura.is_alive())

    def test_un_programa_con_un_socket_en_su_orden_no_impide_saber_quien_usa_que(self):
        # `mysqld --socket=…`, Docker o un túnel SSH: abrirlo falla, pero no es un archivo que pueda nombrar un modelo.
        with tempfile.TemporaryDirectory(dir="/tmp") as corta, socket.socket(socket.AF_UNIX) as enchufe:
            enchufe.bind(f"{corta}/s")
            self._plist(ProgramArguments=["servidor", f"--socket={corta}/s", f"{corta}/s"])
            self.assertEqual(self._toca(self.suelto), [self.suelto])

    def test_demasiadas_configuraciones_para_leerlas_todas(self):
        for nombre in "ab":
            Path(self.conf, f"{nombre}.toml").write_text("x = 1\n")
        self.assertEqual(self._toca(self.suelto), [self.suelto])
        with mock.patch.object(almacenamiento, "MAX_ARCHIVOS", 1):
            self._en_uso()

    def test_una_configuracion_que_no_se_puede_leer(self):
        Path(self.conf, "motor.toml").write_text("x = 1\n")
        os.chmod(f"{self.conf}/motor.toml", 0)
        self._en_uso()


class TestRepositorioPorSuNombre(comun.Base):
    def setUp(self):
        super().setUp()
        self.vieja = self.cache.repo("org/m", {"m.gguf": b"antes" * 90}, commit=VIEJA)
        self.nueva = self.cache.repo("org/m", {"m.gguf": b"ahora" * 90}, commit=NUEVA)
        self._catalogo(m={"pesos": f"{self.nueva}/m.gguf"})

    def test_sin_nadie_mas_la_anterior_se_ofrece(self):
        self.assertEqual(self._toca(self.vieja), [self.vieja])

    def test_un_servicio_en_binario_que_la_fija(self):
        with open(f"{self.agentes}/otro.programa.plist", "wb") as f:
            plistlib.dump({"ProgramArguments": ["motor", "--model", "org/m", "--revision", VIEJA]}, f, fmt=plistlib.FMT_BINARY)
        self.assertEqual(self._toca(self.vieja), [])

    def test_un_proceso_que_la_nombra(self):
        with mock.patch.object(pesos_en_uso, "salida_ps", lambda *a, **k: "/x/python -m mlx_lm.server --model org/m\n"):
            self.assertEqual(self._toca(self.vieja), [])
        self._catalogo()
        with mock.patch.object(pesos_en_uso, "salida_ps", lambda *a, **k: "/x/python -m mlx_lm.server --model org/m\n"):
            self.assertEqual(self._toca(os.path.dirname(os.path.dirname(self.vieja))), [])

    def test_otro_repositorio_enlaza_un_archivo_de_este(self):
        otro = self.cache.repo("org/otro", {"x.gguf": b"otro" * 90}, commit=NUEVA)
        self._enlace(f"{self.vieja}/m.gguf", f"{otro}/borrador.gguf")
        self.assertEqual(self._toca(self.vieja), [])


class TestCarreras(comun.Base):
    """Entre mirar y borrar puede pasar de todo. Se aprueba algo que sobra y, antes de quitarlo, alguien empieza a usarlo."""

    def setUp(self):
        super().setUp()
        self.vieja = self.cache.repo("org/m", {"m.gguf": b"antes" * 90}, commit=VIEJA)
        self.nueva = self.cache.repo("org/m", {"m.gguf": b"ahora" * 90}, commit=NUEVA)
        self._catalogo(m={"pesos": f"{self.nueva}/m.gguf"})
        self.sueltos = [self.cache.guardar_comun(f"suelto {i}".encode() * 90) for i in range(2)]
        self.blob = self.cache.blob("org/m", b"antes" * 90)

    def _limpiar(self, elementos, **cambios):
        kw = {"propuesta": lambda: elementos, "sin_uso": lambda d: [], "anteriores": lambda: [], "duplicados": lambda: [],
              "propios": lambda *a: [], "textos": [], "descarga_viva": lambda: False, **cambios}
        vista = limpieza.preparar({"version_contrato": 1}, **kw)["elementos"]
        self.assertTrue(all(e["ejecutable"] for e in vista), vista)
        datos = {"version_contrato": 1, "seleccion": [e["id"] for e in vista]}
        huella = limpieza.preparar(datos, **kw)["confirmacion"]["huella"]
        return limpieza.ejecutar({**datos, "confirmacion": {"confirmado": True, "huella": huella}}, **kw)

    def _al_borrar(self, *cosas):
        """Hace cada cosa justo antes de quitar el primer, el segundo… archivo."""
        borrar, cosas = limpieza._borrar, list(cosas)

        def con_carrera(*a, **k):
            if cosas:
                cosas.pop(0)()
            return borrar(*a, **k)
        return mock.patch.object(limpieza, "_borrar", con_carrera)

    def _elemento(self, ruta, tipo="blob_sin_repo", **mas):
        return {"tipo": tipo, "ruta": ruta, "bytes": 100, "riesgo": "bajo", "motivo": "x", **mas}

    def test_el_segundo_elemento_se_mira_otra_vez(self):
        enlaces = {s: f"{self.v}/modelos/montajes/m/{i}.gguf" for i, s in enumerate(self.sueltos)}

        def usar_el_otro():
            for s in self.sueltos:
                self._enlace(s, enlaces[s])
        with self._al_borrar(usar_el_otro):
            sal = self._limpiar([self._elemento(s) for s in self.sueltos])
        self.assertEqual((len(sal["borrados"]), len(sal["omitidos"])), (1, 1), sal)
        self.assertEqual(sum(map(os.path.isfile, self.sueltos)), 1)

    def test_lo_que_no_da_tiempo_a_mirar_se_queda(self):
        with mock.patch.object(limpieza, "_PLAZO_S", -1):
            sal = self._limpiar([self._elemento(self.sueltos[0])])
        self.assertEqual([o["motivo"] for o in sal["omitidos"]], [idioma.texto("limpieza_sin_tiempo")])
        self.assertTrue(os.path.isfile(self.sueltos[0]))

    def test_una_descarga_que_reutiliza_el_blob(self):
        viejo = self._elemento(self.vieja, "revision_antigua", partes=[self.blob])
        en_uso = limpieza.en_uso

        def llega_otra(*a, **k):
            motivo = en_uso(*a, **k)
            otra = f"{os.path.dirname(self.vieja)}/{'c' * 40}"
            if not os.path.isdir(otra):
                self._enlace(os.path.relpath(self.blob, otra), f"{otra}/m.gguf")
            return motivo
        with mock.patch.object(limpieza, "en_uso", llega_otra):
            sal = self._limpiar([viejo])
        self.assertEqual((sal["borrados"], [o["motivo"] for o in sal["omitidos"]]), ([], [
            idioma.texto("limpieza_enlazada", quien=idioma.texto("comparte_revision"))]), sal)
        self.assertTrue(os.path.isfile(self.blob))

    def test_sin_papelera_lo_que_se_abre_a_ultima_hora_vuelve_a_su_sitio(self):
        abiertos = []
        self.addCleanup(lambda: [f.close() for f in abiertos])
        with mock.patch.object(limpieza, "_papelera", lambda carpeta: None), \
                self._al_borrar(lambda: abiertos.append(open(self.sueltos[0], "rb"))):
            sal = self._limpiar([self._elemento(self.sueltos[0])])
        self.assertEqual((sal["borrados"], len(sal["omitidos"])), ([], 1), sal)
        self.assertTrue(os.path.isfile(self.sueltos[0]))

    def test_la_revision_anterior_se_mira_otra_vez_tras_confirmar(self):
        from gestor_modelos import actualizar_modelo, firmas
        trabajo = {"id": "t", "tipo": "actualizar_modelo", "estado": "completado", "actualizado": 1,
                   "meta": {"modelo_id": "m", "anterior_final": {"ruta": self.vieja, "revision": VIEJA}}}
        pedido = {"version_contrato": 1, "modelo_id": "m"}

        def confirmar(*a, **k):
            self._enlace(f"{self.vieja}/m.gguf", f"{self.v}/modelos/montajes/x/m.gguf")
        with mock.patch.object(actualizar_modelo.trabajos, "listar", lambda: [trabajo]), \
                mock.patch.object(firmas, "verificar", confirmar):
            huella = actualizar_modelo.borrar_anterior(pedido)["confirmacion"]["huella"]
            sal = actualizar_modelo.borrar_anterior({**pedido, "confirmacion": {"confirmado": True, "huella": huella}})
        self.assertEqual((sal["error"] or {}).get("codigo"), "en_uso", sal)
        self.assertTrue(os.path.isfile(f"{self.vieja}/m.gguf"))

    def _duplicado(self, carpeta="models/copia"):
        copia = f"{self.raiz}/{carpeta}/m.gguf"
        os.makedirs(os.path.dirname(copia))
        shutil.copyfile(self.sueltos[0], copia)
        with mock.patch.object(limpieza, "DUPLICADOS", f"{self.v}/duplicados.json"):
            limpieza.verificar_duplicados(conocidos={_sha(self.sueltos[0]): self.sueltos[0]},
                                          candidatos=[(copia, self.sueltos[0])])
        return copia

    def test_un_duplicado_sin_su_copia_no_se_ofrece(self):
        copia = self._duplicado()
        with mock.patch.object(limpieza, "DUPLICADOS", f"{self.v}/duplicados.json"):
            self.assertEqual([d["ruta"] for d in limpieza._duplicados()], [copia])
            datos = json.loads(Path(limpieza.DUPLICADOS).read_text())
            Path(limpieza.DUPLICADOS).write_text(json.dumps({copia: {k: v for k, v in datos[copia].items() if k != "firma"}}))
            self.assertEqual(limpieza._duplicados(), [], "comparada por una versión que no guardaba con qué")
            Path(limpieza.DUPLICADOS).write_text(json.dumps(datos))
            os.utime(copia, (1, 1))   # se ha escrito encima
            self.assertEqual(limpieza._duplicados(), [])
            os.unlink(self.sueltos[0])
            self.assertEqual(limpieza._duplicados(), [])

    def test_las_dos_copias_a_la_vez_dejan_una(self):
        copia = self._duplicado()
        elementos = [self._elemento(self.sueltos[0]), self._elemento(copia, "duplicado", conserva=self.sueltos[0])]
        sal = self._limpiar(elementos)
        self.assertEqual((len(sal["borrados"]), [o["motivo"] for o in sal["omitidos"]]),
                         (1, [idioma.texto("limpieza_unica_copia")]), sal)
        self.assertEqual(sum(map(os.path.isfile, (copia, self.sueltos[0]))), 1)

    def test_la_copia_que_abre_el_estudio_no_sobra(self):
        copia = self._duplicado("imagen/loras")
        kw = {"propuesta": lambda: [self._elemento(copia, "duplicado", conserva=self.sueltos[0])], "sin_uso": lambda d: [],
              "anteriores": lambda: [], "duplicados": lambda: [], "propios": lambda *a: [], "textos": [], "descarga_viva": lambda: False}
        fila = limpieza.preparar({"version_contrato": 1}, **kw)["elementos"][0]
        self.assertEqual(fila["motivo_no_ejecutable"], idioma.texto("limpieza_imagen_unica"))

    def test_un_borrado_a_medias_no_se_lleva_lo_que_no_se_midio(self):
        """Una parte que no estaba al medir y aparece después es de otro."""
        elemento = self._elemento(self.vieja, "revision_antigua", partes=[self.blob])
        medir = limpieza._medir

        def sin_la_parte(rutas_):
            return {r: i for r, i in medir(rutas_).items() if r != self.blob}
        with mock.patch.object(limpieza, "_medir", sin_la_parte):
            self._limpiar([elemento])
        self.assertTrue(os.path.lexists(self.blob))


class TestSinSaberlo(comun.Base):
    def test_no_se_dice_que_nadie_lo_usa(self):
        self.cache.repo("org/m", {"m.gguf": b"pesos" * 90}, commit=NUEVA)
        self.assertTrue(almacenamiento.calcular()["huggingface"][0]["huerfano"])
        with mock.patch.object(pesos_en_uso, "leer", side_effect=OSError(5, "no responde")):
            lectura = almacenamiento.calcular()
        ficha = lectura["huggingface"][0]
        self.assertEqual((ficha["huerfano"], ficha["usado_por"], lectura["huerfanos"]),
                         (False, [{"consumidor": idioma.texto("comparte_desconocido")}], []))


class TestEliminarUnModelo(comun.Base):
    """Eliminar o mover un modelo desde el inventario o desde el Asistente, con sus pesos dentro del almacén."""

    def setUp(self):
        super().setUp()
        self.cache = comun.CacheDeMentira(f"{self.raiz}/huggingface/hub")
        for modulo, nombre, valor in ((rutas, "HF_HUB", self.cache.hub), (gestion, "raiz", lambda: os.path.realpath(self.raiz)),
                                      (gestion, "_estado_servidor", lambda: {"modelos": []}),
                                      (gestion, "_consumidores_texto", lambda: []), (gestion, "_publicar", lambda: None),
                                      (limpieza, "_referencias_hf", lambda historial=True: set())):
            parche = mock.patch.object(modulo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.revision = self.cache.repo("org/a", {"a.gguf": b"uno" * 90, "tabla.gguf": b"tabla" * 90}, commit=NUEVA)
        self.a = {"pesos": f"{self.revision}/a.gguf", "draft": f"{self.revision}/tabla.gguf"}

    def _eliminar(self, **catalogo):
        self._catalogo(a=self.a, **catalogo)
        info, c, _ = gestion._calcular("eliminar", "a", "definitivo")
        self.assertEqual(info["bloqueos"], [])
        gestion._borrar_definitivo(c)
        gestion._cerrar_residuos(c)
        return info

    def test_solo_se_va_entero(self):
        self._eliminar()
        self.assertFalse(os.path.exists(self.cache.carpeta("org/a")))

    def test_su_propio_montaje_no_lo_impide(self):
        self._enlace(f"{self.revision}/a.gguf", f"{self.v}/modelos/montajes/a/a.gguf")
        self._eliminar()
        self.assertFalse(os.path.exists(self.cache.carpeta("org/a")))

    def test_el_segundo_trozo_del_montaje_de_otro_se_queda(self):
        montaje = f"{self.raiz}/montajes/b"
        os.makedirs(montaje)
        Path(montaje, TROZO1).write_bytes(b"trozo uno")
        self._enlace(f"{self.revision}/tabla.gguf", f"{montaje}/{TROZO2}")
        info = self._eliminar(b={"nombre": "Be", "pesos": f"{montaje}/{TROZO1}"})
        self.assertTrue(os.path.isfile(f"{montaje}/{TROZO2}"), info)

    def test_la_vision_que_otro_enlaza_sin_nombrarla(self):
        montaje = f"{self.v}/fuera/b"
        os.makedirs(montaje)
        Path(montaje, "b.gguf").write_bytes(b"pesos de b")
        self._enlace(f"{self.revision}/tabla.gguf", f"{montaje}/mmproj.gguf")
        info = self._eliminar(b={"nombre": "Be", "pesos": f"{montaje}/b.gguf"})
        self.assertTrue(os.path.isfile(f"{montaje}/mmproj.gguf"), info)
        self.assertIn(idioma.texto("comparte_modelo", nombre="b"), str(info["compartidos"]))

    def test_ensena_el_servicio_ajeno_que_llega_por_un_enlace(self):
        enlace = self._enlace(f"{self.revision}/a.gguf", f"{self.v}/otro/m.gguf")
        with open(f"{self.agentes}/otro.programa.plist", "wb") as f:
            plistlib.dump({"ProgramArguments": ["motor", "-m", enlace]}, f, fmt=plistlib.FMT_BINARY)
        self._catalogo(a=self.a)
        info, _, _ = gestion._calcular("eliminar", "a", "definitivo")
        self.assertIn("otro.programa", " ".join(info["consumidores"]["configuraciones"]))

    def test_un_programa_en_marcha_que_lo_nombra_lo_impide(self):
        self._catalogo(a=self.a)
        with mock.patch.object(pesos_en_uso, "salida_ps", lambda *a, **k: f"/x/otro-motor -m {self.revision}/a.gguf\n"):
            info, _, _ = gestion._calcular("eliminar", "a", "definitivo")
        self.assertIn("otro-motor", str(info["bloqueos"]))

    def test_dos_tamanos_en_la_misma_carpeta_se_borran_por_separado(self):
        carpeta = f"{self.raiz}/models/dos"
        os.makedirs(carpeta)
        for n in "ab":
            Path(carpeta, f"m-{n}.gguf").write_bytes(n.encode() * 900)
        self.a = {"pesos": f"{carpeta}/m-a.gguf"}
        self._eliminar(b={"pesos": f"{carpeta}/m-b.gguf"})
        self.assertEqual(os.listdir(carpeta), ["m-b.gguf"])

    def test_sin_saber_quien_mas_lo_usa_no_se_elimina(self):
        self._catalogo(a=self.a)
        with mock.patch.object(pesos_en_uso, "leer", side_effect=OSError(5, "no responde")), \
                self.assertRaises(gestion.Rechazo) as e:
            gestion._calcular("eliminar", "a", "definitivo")
        self.assertEqual(e.exception.codigo, "uso_desconocido")

    def test_dos_tamanos_de_la_misma_revision_se_borran_por_separado(self):
        """La ruta de cada uno lleva dentro la misma revisión, y eso no es usarla entera."""
        self.a = {"pesos": f"{self.revision}/a.gguf"}
        self._eliminar(b={"pesos": f"{self.revision}/tabla.gguf"})
        self.assertEqual(os.listdir(self.revision), ["tabla.gguf"])

    def test_otro_lo_carga_por_su_nombre(self):
        info = self._eliminar(b={"modelo_hf": "org/a"})
        self.assertTrue(os.path.isfile(f"{self.revision}/a.gguf"), info)

    def test_la_revision_de_otra_pieza_no_cuenta_como_la_suya(self):
        self.cache.repo("org/d", {"d.gguf": b"borrador" * 90}, commit=VIEJA)
        for otra in ({"draft": f"org/d@{VIEJA}"}, {"commit_del_motor": "c" * 40}):
            with self.subTest(otra):
                self._eliminar(b={"modelo_hf": "org/a", **otra})
                self.assertTrue(os.path.isfile(f"{self.revision}/a.gguf"))

    def test_otro_que_solo_dice_de_que_modelo_es(self):
        """Tiene sus propios pesos: el nombre es una etiqueta y no retiene los de los demás."""
        pesos = Path(self.v, "b.gguf")
        pesos.write_bytes(b"los de b")
        self._eliminar(b={"modelo_hf": "org/a", "pesos": str(pesos)}, c={"modelo_hf": "org/a", "motores": {"splash": {"pesos": str(pesos)}}})
        self.assertFalse(os.path.exists(self.cache.carpeta("org/a")))

    def test_el_adaptador_que_hay_junto_a_un_modelo(self):
        for i, vecino in enumerate(("adaptador.gguf", "adapter-m.gguf", "m-lora.gguf")):
            with self.subTest(vecino):
                self.assertTrue(self._auxiliar(f"{self.raiz}/models/{i}", vecino))

    def test_el_nombre_de_la_biblioteca_no_hace_auxiliar_a_un_modelo(self):
        self.assertFalse(self._auxiliar(f"{self.raiz}/models/vision y tablas/m", "otro.gguf"))
        self.assertFalse(self._auxiliar(f"{self.raiz}/models/explorador", "explorador.gguf"))

    def _auxiliar(self, carpeta: str, vecino: str) -> bool:
        """Si un archivo que nadie nombra cuenta como parte del modelo que tiene al lado."""
        os.makedirs(carpeta)
        for n in ("b.gguf", vecino):
            Path(carpeta, n).write_bytes(n.encode() * 90)
        self._catalogo(b={"pesos": f"{carpeta}/b.gguf"})
        return bool(pesos_en_uso.leer().quien(f"{carpeta}/{vecino}"))


if __name__ == "__main__":
    unittest.main()
