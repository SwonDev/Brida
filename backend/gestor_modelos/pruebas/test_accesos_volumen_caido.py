"""Accesos a volúmenes con la primitiva delante: con un recurso de red caído no se toca nada y se falla cerrado; con el
volumen accesible, todo dice lo mismo que antes (p. ej. «Falta el programa» si de verdad falta)."""

from __future__ import annotations

import builtins
import contextlib
import errno
import importlib.util
import io
import json
import os
import socket
import sys
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

from gestor_modelos.pruebas import casos_deteccion as banco
from gestor_modelos import (actualizaciones, almacenamiento, almacenamiento_config as ac, app_api, estado, generar,
                            lanzador_nanoattention, lmstudio, motores, rutas)
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas.test_montajes_accesibles import _Base
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
RED = "red:smbfs://192.0.2.10/DatosPrueba"


def _cargar_modulo(nombre, ruta):
    spec = importlib.util.spec_from_loader(nombre, SourceFileLoader(nombre, ruta))
    if spec is None or spec.loader is None:
        raise ImportError(f"No se pudo cargar el módulo de pruebas: {ruta}")
    modulo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(modulo)
    return modulo
# Llamadas de E/S que, además de stat/lstat/ismount/isdir, cuentan como «tocar» el montaje caído.
_LLAMADAS_ESPIADAS = ("scandir", "listdir", "open", "statvfs", "access", "readlink")

class _Espia(_Base):
    """El espía de la base ampliado a listar, abrir (os.open y open), statvfs, access y readlink."""

    def _vigilar_toques(self):
        parches, tocadas = super()._vigilar_toques()

        def anotar(nombre, ruta):
            if isinstance(ruta, (str, bytes, os.PathLike)):
                texto = os.fsdecode(os.fspath(ruta))
                if texto.startswith(self.caido):
                    tocadas.append((nombre, texto))

        for nombre in _LLAMADAS_ESPIADAS:
            real = getattr(os, nombre)

            def espia(*args, _real=real, _nombre=nombre, **kwargs):
                if args:
                    anotar(_nombre, args[0])
                return _real(*args, **kwargs)
            parches.append(mock.patch.object(os, nombre, espia))
        abrir_real = builtins.open

        def abrir(archivo, *args, **kwargs):
            anotar("open", archivo)
            return abrir_real(archivo, *args, **kwargs)
        parches.append(mock.patch.object(builtins, "open", abrir))
        return parches, tocadas


class _Caido(_Espia):
    """Montaje SMB caído (sondeo falso: nunca sale a la red) y espía de cualquier toque bajo él."""

    def setUp(self):
        super().setUp()
        sondeo = mock.patch.object(ac, "_responde", return_value=False)
        self.sondeo = sondeo.start()
        self.addCleanup(sondeo.stop)

    def _sin_tocar(self, funcion, *args, **kwargs):
        parches, tocadas = self._vigilar_toques()
        for parche in parches:
            parche.start()
        try:
            resultado = funcion(*args, **kwargs)
        finally:
            for parche in parches:
                parche.stop()
        self.assertEqual(tocadas, [], "se tocó el montaje caído")
        return resultado


class EstadoRutaTests(_Caido):
    def test_tres_estados(self):
        local = os.path.join(self.base, "USB")
        os.makedirs(local)
        self.assertEqual(ac.estado_ruta(local), (ac.EXISTE, os.path.realpath(local)))
        self.assertEqual(ac.estado_ruta(os.path.join(local, "no-esta")), (ac.FALTA, None))
        self.assertEqual(self._sin_tocar(ac.estado_ruta, os.path.join(self.caido, "AI")), (ac.INACCESIBLE, None))
        self.assertFalse(ac.inaccesible(os.path.join(local, "no-esta")))   # faltar no es «no responde»

    def test_enlace_local_hacia_la_red_caida(self):
        enlace = os.path.join(self.base, "actual")
        os.symlink(os.path.join(self.caido, "runtimes", "v1"), enlace)
        self.assertTrue(self._sin_tocar(ac.inaccesible, os.path.join(enlace, "bin", "motor")))
        # Sin seguir el último tramo, el enlace en sí está en el disco del Mac: se puede mirar con islink.
        estado_enlace, real = self._sin_tocar(ac.estado_ruta, enlace, seguir_final=False)
        self.assertEqual(estado_enlace, ac.EXISTE)
        self.assertTrue(os.path.islink(real))
        self.assertEqual(ac.realpath_seguro(enlace), None)


class VigilanteTests(_Caido):
    @classmethod
    def setUpClass(cls):
        cls.vg = _cargar_modulo("modelos_vigilante_accesos", os.path.join(LIB, "bin", "modelos-vigilante"))

    def _servicios(self, binario):
        vg = self.vg
        est = {"avisos": {"binario:m": {"texto": "anterior"}}}
        cat = {"m": {"propio": True, "servicio": "ai.prueba.m", "puerto": 1, "motor": "x", "binario": binario}}
        with mock.patch.object(vg.mc, "servidores", return_value=[]), \
                parches_motores.parchear(vg, "launchd", return_value=(None, None)), \
                parches_motores.parchear(vg, "quieto_s", return_value=0), parches_motores.parchear(vg, "notificar"):
            self._sin_tocar(vg.vigilar_servicios, est, cat)
        return est["avisos"]

    def test_binario_en_red_caida_ni_avisa_ni_retira(self):
        avisos = self._servicios(os.path.join(self.caido, "runtimes", "motor"))
        self.assertEqual(avisos["binario:m"], {"texto": "anterior"})

    def test_binario_que_falta_de_verdad_sigue_avisando(self):
        avisos = self._servicios(os.path.join(self.base, "USB", "no-esta"))
        self.assertIn("Falta el programa", avisos["binario:m"]["texto"])

    def test_detectar_hf_con_la_cache_caida(self):
        with mock.patch.object(self.vg, "HUB", os.path.join(self.caido, "huggingface", "hub")):
            self.assertEqual(self._sin_tocar(self.vg.detectar_hf, {}), [])


class MotoresTests(_Caido):
    def test_bloqueados_falla_cerrado_y_conserva_lo_de_siempre(self):
        local = os.path.join(self.base, "USB", "rt")
        os.makedirs(local)
        reg = {"caido": {"raiz": os.path.join(self.caido, "runtimes", "caido")}, "local": {"raiz": local},
               "bloq": {"bloqueo": {"issue": "#1"}, "raiz": local}}
        with parches_motores.parchear(motores, "registro", return_value=reg):
            res = self._sin_tocar(estado._motores_bloqueados)
        self.assertEqual(res["caido"], "no disponible: su almacenamiento no responde")
        self.assertEqual(res["local"], "sin probar todavía")
        self.assertEqual(res["bloq"], "sin probar todavía")

    def test_instalado_de_un_servicio_en_red_caida(self):
        reg = {"srv": {"gestion": "servicio", "binario": os.path.join(self.caido, "bin", "srv")}}
        with parches_motores.parchear(motores, "registro", return_value=reg):
            self.assertFalse(self._sin_tocar(motores.instalado, "srv"))


class PantallasTests(_Caido):
    def test_almacenamiento_no_montado_sin_tocar(self):
        with mock.patch.object(almacenamiento, "RAIZ", os.path.join(self.caido, "AI")):
            self.assertFalse(self._sin_tocar(almacenamiento.montado))
            res = self._sin_tocar(almacenamiento.almacenamiento)
        self.assertEqual(res["error"]["codigo"], "no_montado")

    def test_recorrido_sin_seguir_enlaces_igual_que_os_walk(self):
        arbol = os.path.join(self.base, "arbol")
        os.makedirs(os.path.join(arbol, "a", "b"))
        Path(arbol, "a", "x.json").write_text("{}", encoding="utf-8")
        os.symlink(os.path.join(self.caido, "runtimes"), os.path.join(arbol, "a", "actual"))
        esperado = [(r, sorted(d), sorted(n)) for r, d, n in os.walk(arbol) if not r.endswith("actual")]
        obtenido = self._sin_tocar(lambda: [(r, sorted(d), sorted(n))
                                            for r, d, n in almacenamiento._recorrer_sin_seguir(arbol)])
        # El enlace va con los archivos (quien llama los descarta igual que antes) y nunca se mira su destino.
        self.assertEqual([(r, d) for r, d, _ in obtenido], [(r, [x for x in d if x != "actual"])
                                                            for r, d, _ in esperado])
        self.assertIn("actual", dict((r, n) for r, _, n in obtenido)[os.path.join(arbol, "a")])

    def test_espacio_del_destino_en_red_caida(self):
        self.assertIsNone(self._sin_tocar(app_api._bytes_disponibles, os.path.join(self.caido, "AI", "models", "x")))
        with mock.patch.object(rutas, "NVME", os.path.join(self.caido, "AI")):
            self.assertFalse(self._sin_tocar(app_api._volumen_montado))

    def test_exigir_nvme_rechaza_un_almacenamiento_que_no_responde(self):
        with mock.patch.object(rutas, "NVME", os.path.join(self.caido, "AI")), \
                mock.patch.object(rutas, "ESTADO", os.path.join(self.base, "estado")), \
                mock.patch.object(rutas, "ESTADO_PARTIDO", None), mock.patch.object(rutas, "RAICES_ERROR", None):
            with self.assertRaisesRegex(rutas.SinNvme, r"no responde\. Revisa su conexión y pulsa Reintentar\.$"):
                self._sin_tocar(rutas.exigir_nvme)


class EspiaTests(_Caido):
    def test_el_espia_ve_listar_abrir_y_leer_enlaces(self):
        # Sin esto, una regresión que hiciera listdir/open/readlink sobre el montaje caído pasaría en verde.
        Path(self.caido, "x").write_text("1", encoding="utf-8")
        parches, tocadas = self._vigilar_toques()
        for parche in parches:
            parche.start()
        try:
            os.listdir(self.caido)
            with open(os.path.join(self.caido, "x"), encoding="utf-8"):
                pass
            os.close(os.open(os.path.join(self.caido, "x"), os.O_RDONLY))
            os.access(self.caido, os.R_OK)
            os.statvfs(self.caido)
            with self.assertRaises(OSError):
                os.readlink(os.path.join(self.caido, "x"))
            list(os.scandir(self.caido))
        finally:
            for parche in parches:
                parche.stop()
        self.assertEqual(sorted({n for n, _ in tocadas} & set(_LLAMADAS_ESPIADAS)), sorted(_LLAMADAS_ESPIADAS))


class TransporteTests(_Espia):
    """El sondeo dijo «responde», pero el núcleo devuelve un error de transporte al tocarlo (cable fuera a medias)."""

    def setUp(self):
        super().setUp()
        sondeo = mock.patch.object(ac, "_responde", return_value=True)
        self.sondeo = sondeo.start()
        self.addCleanup(sondeo.stop)

    def _lstat_que_falla(self, codigo):
        real = os.lstat

        def lstat(ruta, *args, **kwargs):
            if os.fspath(ruta).startswith(self.caido):
                raise OSError(codigo, os.strerror(codigo))
            return real(ruta, *args, **kwargs)
        return mock.patch("os.lstat", side_effect=lstat)

    def test_errno_de_transporte_es_inaccesible_y_marca_el_montaje_caido(self):
        ruta = os.path.join(self.caido, "AI", "models")
        for codigo in (errno.EIO, errno.ETIMEDOUT, errno.ESTALE):
            ac._CACHE_SONDEO.clear()
            with self.subTest(errno=errno.errorcode[codigo]), self._lstat_que_falla(codigo):
                self.assertEqual(ac.estado_ruta(ruta), (ac.INACCESIBLE, None))
        # La siguiente consulta falla cerrada desde la caché, sin volver a sondear ni a tocar.
        self.sondeo.reset_mock()
        self.assertTrue(ac.inaccesible(ruta))
        self.sondeo.assert_not_called()

    def test_enoent_sigue_siendo_falta(self):
        with self._lstat_que_falla(errno.ENOENT):
            self.assertEqual(ac.estado_ruta(os.path.join(self.caido, "AI")), (ac.FALTA, None))
        self.assertFalse(ac.inaccesible(os.path.join(self.caido, "AI")))


class TokenSinRespuestaTests(_Espia):
    """Un fallo de transporte al leer `.brida-volumen` nunca borra ni rehace la marca ni da el volumen por suplantado."""

    def setUp(self):
        super().setUp()
        registro = os.path.join(self.base, "registro", "volumenes-red.json")
        entorno = mock.patch.dict(os.environ, {"BRIDA_VOLUMENES_RED": registro})
        entorno.start()
        self.addCleanup(entorno.stop)
        self.registro = Path(registro)
        self.marca = Path(self.caido, ac.ARCHIVO_TOKEN_RED)

    def _open_que_falla(self, codigo=errno.EIO):
        real = os.open

        def abrir(ruta, *args, **kwargs):
            if os.fspath(ruta) == str(self.marca):
                raise OSError(codigo, os.strerror(codigo))
            return real(ruta, *args, **kwargs)
        return mock.patch.object(ac.os, "open", side_effect=abrir)

    def test_con_registro_eio_es_no_responde(self):
        self.marca.write_text("a" * 64 + "\n", encoding="utf-8")
        self.assertIsNone(ac.verificar_token_red(Path(self.caido), RED))   # alta: adopta la marca
        with self._open_que_falla(errno.ETIMEDOUT):
            self.assertEqual(ac.verificar_token_red(Path(self.caido), RED), ac.MOTIVO_NO_RESPONDE)
        self.assertEqual(self.marca.read_text(encoding="utf-8"), "a" * 64 + "\n")

    def test_sin_registro_eio_no_borra_ni_da_de_alta(self):
        self.marca.write_text("dañada", encoding="utf-8")
        with self._open_que_falla():
            self.assertEqual(ac.verificar_token_red(Path(self.caido), RED), ac.MOTIVO_NO_RESPONDE)
        self.assertEqual(self.marca.read_text(encoding="utf-8"), "dañada")
        self.assertFalse(self.registro.exists())

    def test_marca_invalida_con_el_recurso_caido_no_se_borra(self):
        self.marca.write_text("dañada", encoding="utf-8")
        with mock.patch.object(ac, "responde_ahora", return_value=False):
            self.assertEqual(ac.verificar_token_red(Path(self.caido), RED), ac.MOTIVO_NO_RESPONDE)
        self.assertEqual(self.marca.read_text(encoding="utf-8"), "dañada")

    def test_marca_invalida_con_el_recurso_vivo_se_rehace_como_siempre(self):
        self.marca.write_text("dañada", encoding="utf-8")
        with mock.patch.object(ac, "responde_ahora", return_value=True):
            self.assertIsNone(ac.verificar_token_red(Path(self.caido), RED))
        self.assertEqual(len(self.marca.read_text(encoding="utf-8").strip()), 64)
        self.assertTrue(self.registro.exists())

    def _verificar(self, **parches):
        raiz = os.path.join(self.caido, "AI")
        os.makedirs(raiz, exist_ok=True)
        es_montaje = Path.is_mount
        base = {"_leer_statfs": type("D", (), {"f_mntonname": os.fsencode(self.caido)})(),
                "_es_el_volumen_esperado": True, "verificar_token_red": None}
        base.update(parches)
        # El anfitrión del montaje falso responde de verdad: un servidor TCP efímero en loopback que la
        # sonda real sondea, nunca un doble que siempre dice «ok». El re-sondeo posterior lo marca
        # `responde_ahora`, que los casos de fallo clavan a False («dejó de responder entre tanto»).
        servidor = socket.socket()
        servidor.bind(("127.0.0.1", 0))
        servidor.listen(1)
        self.addCleanup(servidor.close)
        tabla = [{**self.tabla[0], "origen": f"//u@127.0.0.1:{servidor.getsockname()[1]}/BibliotecaCompartida"},
                 self.tabla[1]]
        with mock.patch.object(ac, "montajes", return_value=tabla), \
                mock.patch.object(Path, "is_mount", new=lambda p: str(p) == self.caido or es_montaje(p)), \
                mock.patch.object(ac, "_leer_statfs", return_value=base["_leer_statfs"]), \
                mock.patch.object(ac, "_es_el_volumen_esperado", return_value=base["_es_el_volumen_esperado"]), \
                mock.patch.object(ac, "verificar_token_red", return_value=base["verificar_token_red"]), \
                mock.patch.object(ac, "responde_ahora", return_value=False):
            return ac.verificar_volumen({"ruta": raiz, "uuid": RED})

    def test_verificar_volumen_que_deja_de_responder_es_no_conectado(self):
        for parches in ({"verificar_token_red": ac.MOTIVO_NO_RESPONDE}, {"_leer_statfs": None},
                        {"_es_el_volumen_esperado": False}):
            with self.subTest(**{k: str(v) for k, v in parches.items()}):
                estado_vol = self._verificar(**parches)
                self.assertEqual((estado_vol["estado"], estado_vol["motivo"]), (ac.NO_CONECTADO, "no responde"))
        self.assertEqual(self._verificar()["estado"], ac.CONECTADO)


class CajaYUnicodeTests(_Espia):
    def test_montaje_de_sin_distinguir_caja_ni_forma_unicode(self):
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": "/Volumes/DatosPrueba", "tipo": "smbfs", "origen": "//u@192.0.2.10/DatosPrueba"},
                 {"punto": "/Volumes/Diseño", "tipo": "smbfs", "origen": "//u@192.0.2.10/Diseno"}]
        self.assertEqual(ac.montaje_de("/Volumes/datosprueba/AI", tabla)["tipo"], "smbfs")
        self.assertEqual(ac.montaje_de("/VOLUMES/DATOSPRUEBA", tabla)["tipo"], "smbfs")
        self.assertEqual(ac.montaje_de("/Volumes/Diseño/x", tabla)["punto"], "/Volumes/Diseño")
        self.assertEqual(ac.montaje_de("/Volumes/DatosPrueba2", tabla)["punto"], "/")

    def test_ruta_con_otra_caja_bajo_el_montaje_caido_no_se_toca(self):
        tocadas, real = [], os.lstat

        def lstat(ruta, *args, **kwargs):
            if os.fspath(ruta).lower().startswith(self.caido.lower()):
                tocadas.append(os.fspath(ruta))
            return real(ruta, *args, **kwargs)
        with mock.patch.object(ac, "_responde", return_value=False), mock.patch("os.lstat", side_effect=lstat):
            self.assertTrue(ac.inaccesible(os.path.join(self.base, "caido", "AI")))
        self.assertEqual(tocadas, [])


class CatalogoTests(_Caido):
    @classmethod
    def setUpClass(cls):
        cls.cat = _cargar_modulo("mcode_catalogo_accesos", os.path.join(LIB, "bin", "mcode-catalogo"))

    def _catalogar(self, anterior, *, modelos, overrides=None, servicios=None):
        """El catálogo que deja la orden entera, sin tocar el volumen caído, y lo que dice por stderr."""
        carpeta = Path(self.base, "catalogo")
        carpeta.mkdir(exist_ok=True)
        rutas_json = {"SALIDA": anterior, "OVERRIDES": overrides or {}, "SERVICIOS": servicios or {}}
        parches = [mock.patch.object(self.cat, "MODELOS", str(modelos)), mock.patch.object(self.cat, "SIN_RESPUESTA", []),
                   mock.patch.object(self.cat, "lmstudio_externo", None), mock.patch.object(sys, "argv", ["mcode-catalogo"])]
        for nombre, datos in rutas_json.items():
            ruta = carpeta / f"{nombre.lower()}.json"
            ruta.write_text(datos if isinstance(datos, str) else json.dumps(datos), encoding="utf-8")
            parches.append(mock.patch.object(self.cat, nombre, str(ruta)))
        with contextlib.ExitStack() as pila, contextlib.redirect_stderr(io.StringIO()) as avisos, \
                contextlib.redirect_stdout(io.StringIO()):
            for parche in parches:
                pila.enter_context(parche)
            self.assertEqual(self._sin_tocar(self.cat.main), 0)
        texto = (carpeta / "salida.json").read_text(encoding="utf-8")
        return (texto if isinstance(anterior, str) else json.loads(texto)), avisos.getvalue()

    def _biblioteca(self, *nombres):
        """Una biblioteca que responde, con un GGUF en cada carpeta."""
        modelos = Path(self.base, "biblioteca", "models")
        modelos.mkdir(parents=True, exist_ok=True)
        for nombre in nombres:
            (modelos / nombre).mkdir(parents=True, exist_ok=True)
            (modelos / nombre / "pesos.gguf").write_bytes(banco.gguf())
        return modelos

    def test_un_ajuste_de_un_modelo_que_no_estaba_no_detiene_el_catalogo(self):
        cat, avisos = self._catalogar({}, modelos=self._biblioteca("aqui"),
                                      overrides={"sin-descargar": {"motor": "mlx", "ruta": f"{self.caido}/sin-descargar"}},
                                      servicios={"aqui": {"puerto": 8811}})
        self.assertEqual(list(cat), ["aqui"])
        self.assertEqual(cat["aqui"]["compartido"], {"puerto": 8811})
        self.assertIn("no responde", avisos)

    def test_los_modelos_del_disco_caido_conservan_su_entrada_y_los_demas_se_rehacen(self):
        ajustado = {"motor": "llamacpp", "pesos": f"{self.caido}/ajustado.gguf", "origen": "override", "contexto": 7}
        escaneado = {"motor": "llamacpp", "pesos": f"{self.caido}/x/x.gguf", "origen": "escaneo", "contexto": 8}
        dudoso = {"motor": "llamacpp", "ambiguo": True, "candidatos": [f"{self.caido}/d/a.gguf"], "origen": "escaneo"}
        anterior = {"ajustado": ajustado, "escaneado": escaneado, "dudoso": dudoso,
                    "retirado": {"motor": "llamacpp", "pesos": f"{self.base}/ya-no-esta.gguf", "origen": "escaneo"},
                    "ajuste-quitado": {**ajustado, "contexto": 9},
                    "ajeno": {"motor": "lmstudio", "proxy_externo": True, "ruta": f"{self.caido}/lm", "origen": "lmstudio"}}
        # El escaneo encuentra «ajustado» en la biblioteca, pero su ajuste dice que los pesos están en el disco caído.
        cat, _ = self._catalogar(anterior, modelos=self._biblioteca("aqui", "ajustado"),
                                 overrides={"ajustado": {"pesos": f"{self.caido}/ajustado.gguf", "contexto": 7}})
        self.assertEqual({k: v for k, v in cat.items() if k != "aqui"},
                         {"ajustado": ajustado, "escaneado": escaneado, "dudoso": dudoso})
        self.assertEqual(cat["aqui"]["motor"], "llamacpp")

    def test_con_la_biblioteca_caida_se_rehace_lo_de_otros_discos(self):
        anterior = {"m": {"motor": "llamacpp", "pesos": f"{self.caido}/AI/models/m/m.gguf", "origen": "perfil"}}
        local = Path(self.base, "local.gguf")
        local.write_bytes(b"GGUF")
        cat, _ = self._catalogar(anterior, modelos=f"{self.caido}/AI/models",
                                 overrides={"local": {"motor": "llamacpp", "pesos": str(local), "contexto": 4096}},
                                 servicios={"m": {"puerto": 8812}, "local": {"puerto": 8813}})
        self.assertEqual(cat["m"], {**anterior["m"], "compartido": {"puerto": 8812}})
        self.assertEqual(cat["local"]["compartido"], {"puerto": 8813})

    def test_un_ajuste_sin_ruta_no_pierde_a_un_modelo_de_la_biblioteca_caida(self):
        # Todo modelo ajustado queda con origen «override», aunque sus pesos los encontrara el escaneo.
        m = {"motor": "llamacpp", "pesos": f"{self.caido}/AI/models/m/m.gguf", "contexto": 4096, "origen": "override"}
        cat, _ = self._catalogar({"m": m, "ajuste-quitado": m}, modelos=f"{self.caido}/AI/models",
                                 overrides={"m": {"contexto": 4096}, "nunca-estuvo": {"contexto": 1}})
        self.assertEqual(cat, {"m": m})

    def test_un_enlace_de_la_biblioteca_al_disco_caido_solo_afecta_a_su_modelo(self):
        modelos = self._biblioteca("aqui")
        (modelos / "lejos").symlink_to(f"{self.caido}/lejos")
        (modelos / "enlazado").mkdir()
        (modelos / "enlazado" / "pesos.gguf").symlink_to(f"{self.caido}/pesos.gguf")
        lejos = {"motor": "llamacpp", "pesos": f"{modelos}/lejos/pesos.gguf", "origen": "escaneo"}
        enlazado = {"motor": "llamacpp", "pesos": f"{modelos}/enlazado/pesos.gguf", "origen": "escaneo"}
        cat, _ = self._catalogar({"lejos": lejos, "enlazado": enlazado}, modelos=modelos)
        self.assertEqual((cat.pop("lejos"), cat.pop("enlazado"), list(cat)), (lejos, enlazado, ["aqui"]))

    def test_con_el_disco_caido_la_copia_de_otro_disco_no_se_queda_con_el_nombre(self):
        modelos = self._biblioteca()
        for nombre in ("Foo-MLX", "Bar-MLX"):
            (modelos / nombre).mkdir(parents=True)
            (modelos / nombre / "config.json").write_text('{"quantization": {}}', encoding="utf-8")
            (modelos / nombre / "a.safetensors").write_bytes(banco.safetensors())
        (modelos / "Foo-GGUF").symlink_to(f"{self.caido}/Foo-GGUF")
        foo = {"motor": "llamacpp", "pesos": f"{modelos}/Foo-GGUF/foo.gguf", "origen": "escaneo"}
        cat, _ = self._catalogar({"foo": foo, "foo-mlx": {"motor": "mlx", "ruta": f"{modelos}/Foo-MLX"}}, modelos=modelos,
                                 servicios={"foo": {"puerto": 8811}, "foo-mlx": {"puerto": 8812}})
        self.assertEqual({k: (v["motor"], (v.get("compartido") or {}).get("puerto")) for k, v in cat.items()},
                         {"foo": ("llamacpp", 8811), "foo-mlx": ("mlx", 8812), "bar": ("mlx", None)})

    def test_un_archivo_enlazado_al_disco_caido_conserva_el_modelo_sin_tocarlo(self):
        modelos = self._biblioteca("aqui")
        (modelos / "Foo-MLX").mkdir()
        for archivo in ("config.json", "a.safetensors"):
            (modelos / "Foo-MLX" / archivo).symlink_to(f"{self.caido}/{archivo}")
        foo = {"motor": "mlx", "ruta": f"{modelos}/Foo-MLX", "origen": "escaneo", "contexto": 7}
        cat, avisos = self._catalogar({"foo": foo}, modelos=modelos)
        self.assertEqual((cat.pop("foo"), list(cat)), (foo, ["aqui"]))
        self.assertIn("no responde", avisos)

    def test_si_el_catalogo_anterior_no_se_lee_no_se_pierden_sus_modelos(self):
        texto, avisos = self._catalogar("{roto", modelos=self._biblioteca("aqui"),
                                        overrides={"x": {"ruta": f"{self.caido}/x"}})
        self.assertEqual(texto, "{roto")
        self.assertIn("no lo reescribo", avisos)

    def test_override_con_pesos_en_red_caida_no_se_purga_ni_se_toca(self):
        cat = self.cat
        with parches_motores.parchear(cat, "SIN_RESPUESTA", []):
            self.assertTrue(cat.no_responde(os.path.join(self.caido, "AI", "models", "m.gguf")))
            self.assertFalse(cat.no_responde(os.path.join(self.base, "USB", "no-esta")))
            self.assertEqual(len(cat.SIN_RESPUESTA), 1)


class ActualizacionesTests(_Caido):
    def test_conserva_la_lista_y_no_adelanta_la_marca(self):
        cache = os.path.join(self.base, "actualizaciones.json")
        previo = {"ts": 1000.0, "modelos": [{"id": "m", "estado": "al_dia"}], "peticiones": 3}
        Path(cache).write_text(json.dumps(previo), encoding="utf-8")
        with mock.patch.object(actualizaciones, "CACHE", cache), \
                mock.patch.object(rutas, "NVME", os.path.join(self.caido, "AI")):
            datos = self._sin_tocar(actualizaciones.comprobar, llamadas=object(), ahora=5000.0)
            lanzar = mock.Mock()
            self.assertFalse(actualizaciones.quizas_comprobar(True, ahora=10 ** 9, lanzar=lanzar))
            lanzar.assert_not_called()
        guardado = json.loads(Path(cache).read_text(encoding="utf-8"))
        self.assertEqual(guardado["modelos"], previo["modelos"])
        self.assertEqual(guardado["ts"], 1000.0)
        self.assertEqual(datos["omitida"], "el almacenamiento de datos no responde")


class MotoresActivosTests(_Caido):
    def _registro(self, carpeta):
        reg = {"rt": {"gestion": "registro", "binario": "bin/motor"}}
        return parches_motores.parchear(motores, "registro", return_value=reg), \
            parches_motores.parchear(motores, "resolver", side_effect=lambda i: i), \
            parches_motores.parchear(motores, "carpeta", return_value=carpeta), \
            parches_motores.parchear(motores, "en_nvme", return_value=False)

    def test_version_y_binario_en_red_caida_sin_tocar(self):
        a, b, c, d = self._registro(os.path.join(self.caido, "runtimes", "rt"))
        with a, b, c, d:
            self.assertIsNone(self._sin_tocar(motores.version_instalada, "rt"))
            self.assertIsNone(self._sin_tocar(motores.binario_activo, "rt"))
            self.assertTrue(self._sin_tocar(motores.sin_respuesta, "rt"))

    def test_enlace_actual_local_hacia_la_red_caida(self):
        carpeta = os.path.join(self.base, "USB", "rt")
        os.makedirs(carpeta)
        os.symlink(os.path.join(self.caido, "runtimes", "v1"), os.path.join(carpeta, "actual"))
        a, b, c, d = self._registro(carpeta)
        with a, b, c, d:
            # El enlace está en el disco del Mac: su versión se lee como siempre; el binario, no.
            self.assertEqual(self._sin_tocar(motores.version_instalada, "rt"), os.path.join(self.caido, "runtimes", "v1"))
            self.assertIsNone(self._sin_tocar(motores.binario_activo, "rt"))
            self.assertTrue(motores.sin_respuesta("rt"))

    def test_motor_local_sigue_igual(self):
        # En el disco del Mac (fuera de todo montaje simulado): solo valen destinos locales o verificados,
        # y el «USB» de la tabla es un volumen sin declarar (confianza «conflicto»).
        carpeta = os.path.join(self.base, "local", "rt")
        os.makedirs(os.path.join(carpeta, "v1", "bin"))
        binario = Path(carpeta, "v1", "bin", "motor")
        binario.write_text("#!/bin/sh\n", encoding="utf-8")
        binario.chmod(0o755)
        os.symlink("v1", os.path.join(carpeta, "actual"))
        a, b, c, d = self._registro(carpeta)
        with a, b, c, d:
            self.assertEqual(motores.version_instalada("rt"), "v1")
            self.assertEqual(motores.binario_activo("rt"), os.path.join(carpeta, "actual", "bin", "motor"))
            self.assertFalse(motores.sin_respuesta("rt"))

    def test_motor_en_volumen_sin_declarar_no_se_usa(self):
        """El mismo motor en un volumen conectado pero no declarado no se arranca: falla cerrado."""
        carpeta = os.path.join(self.base, "USB", "rt")
        os.makedirs(os.path.join(carpeta, "v1", "bin"))
        binario = Path(carpeta, "v1", "bin", "motor")
        binario.write_text("#!/bin/sh\n", encoding="utf-8")
        binario.chmod(0o755)
        os.symlink("v1", os.path.join(carpeta, "actual"))
        a, b, c, d = self._registro(carpeta)
        with a, b, c, d:
            self.assertEqual(motores.version_instalada("rt"), "v1")
            self.assertIsNone(motores.binario_activo("rt"))


class RecursosYRutasTests(_Caido):
    def test_recursos_de_imagen_y_audio_con_la_red_caida(self):
        with mock.patch.object(rutas, "IMAGEN", os.path.join(self.caido, "AI", "imagen")), \
                mock.patch.object(rutas, "HF_HUB", os.path.join(self.caido, "AI", "huggingface", "hub")):
            self.assertEqual(self._sin_tocar(generar.recursos), [])
            self.assertEqual(self._sin_tocar(generar.recursos_audio, rutas.HF_HUB), [])

    def test_lmstudio_no_resuelve_en_la_red_caida(self):
        ruta = os.path.join(self.caido, "lmstudio", "models")
        self.assertEqual(self._sin_tocar(lmstudio._real, ruta), ruta)
        local = os.path.join(self.base, "USB")
        os.makedirs(local)
        self.assertEqual(lmstudio._real(local), os.path.realpath(local))

    def test_dentro_nvme_falla_cerrado(self):
        with mock.patch.object(rutas, "NVME", os.path.join(self.caido, "AI")):
            self.assertFalse(self._sin_tocar(rutas.dentro_nvme, os.path.join(self.caido, "AI", "models", "m")))
        with mock.patch.object(rutas, "NVME", os.path.join(self.base, "USB")):
            self.assertFalse(self._sin_tocar(rutas.dentro_nvme, os.path.join(self.caido, "AI", "m")))

    def test_nanoattention_no_arranca_sobre_la_red_caida(self):
        with self.assertRaisesRegex(lanzador_nanoattention.NoArrancaError, "no responde"):
            self._sin_tocar(lanzador_nanoattention.comando, {"ruta": os.path.join(self.caido, "m")}, "m", 18000,
                            raiz=os.path.join(self.base, "USB"))


class ArranqueTests(_Caido):
    @classmethod
    def setUpClass(cls):
        cls.smc = _cargar_modulo("mcode_servidor_accesos", os.path.join(LIB, "bin", "mcode-servidor"))

    def test_no_arranca_sobre_un_almacenamiento_que_no_responde(self):
        spec = {"motor": "llamacpp", "binario": "/usr/bin/true", "ruta": os.path.join(self.caido, "AI", "models", "m")}
        with self.assertRaisesRegex(RuntimeError, "no responde"):
            self._sin_tocar(self.smc.rechazar_si_no_responde, spec)
        self.smc.rechazar_si_no_responde({**spec, "ruta": os.path.join(self.base, "USB", "no-esta")})

    def test_piezas_nuevas_del_arranque_tambien_se_rechazan(self):
        base = {"motor": "sd-cpp", "binario": "/usr/bin/true", "ruta": os.path.join(self.base, "USB", "m")}
        for clave in ("draft_gguf", "vae", "raiz_imagen", "python", "wrapper"):
            with self.subTest(clave=clave), self.assertRaisesRegex(RuntimeError, "no responde"):
                self._sin_tocar(self.smc.rechazar_si_no_responde, {**base, clave: os.path.join(self.caido, clave)})
        self.smc.rechazar_si_no_responde(base)

    def test_un_acceso_colgado_al_preparar_no_retiene_el_servidor(self):
        # El cable se suelta tras la sonda: el primer stat se cuelga. _arrancar vuelve con el motivo dentro del
        # plazo (y suelta los cerrojos que tiene su llamador) en vez de quedarse esperando.
        import threading
        import time
        liberar = threading.Event()
        self.addCleanup(liberar.set)
        falso = mock.Mock()
        falso.comando_backend.side_effect = lambda *_: (liberar.wait(30), ["/usr/bin/true"])[1]
        inicio = time.monotonic()
        with entorno.sustituir_en_modulos(self.smc, "PLAZO_PREPARAR_ARRANQUE_S", 0.2):
            ok, motivo = self.smc.Gestor._arrancar(falso, "m", {"motor": "llamacpp"})
        self.assertFalse(ok)
        self.assertIn("no respondió", motivo)
        self.assertLess(time.monotonic() - inicio, 5)
        falso.parar_backend.assert_not_called()

    def test_preparar_conserva_errores_y_resultado(self):
        with self.assertRaisesRegex(RuntimeError, "no responde"):
            self.smc.con_plazo_duro(lambda: self.smc.rechazar_si_no_responde(
                {"binario": "/usr/bin/true", "ruta": os.path.join(self.caido, "m")}), 5)
        with self.assertRaises(KeyError):
            self.smc.con_plazo_duro(lambda: {}["falta"], 5)
        self.assertEqual(self.smc.con_plazo_duro(lambda: ["/usr/bin/true"], 5), ["/usr/bin/true"])


class VigilanteColgadoTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.vg = _cargar_modulo("modelos_vigilante_accesos_colgado", os.path.join(LIB, "bin", "modelos-vigilante"))

    def test_no_acumula_hilos_mientras_sigue_colgado(self):
        import threading
        liberar = threading.Event()
        self.addCleanup(liberar.set)
        llamadas = []

        def revisar_lento():
            llamadas.append(1)
            liberar.wait(30)
            return "tarde"

        with mock.patch.object(self.vg, "log"):
            self.assertEqual(self.vg.con_plazo(revisar_lento, 0.1), (False, None))
            for _ in range(3):   # pasadas siguientes con el almacenamiento aún colgado
                self.assertEqual(self.vg.con_plazo(revisar_lento, 0.1), (False, None))
            self.assertEqual(len(llamadas), 1)
            liberar.set()
            self.vg._COLGADOS["revisar_lento"].join(5)
            # Cuando el colgado termina, la siguiente pasada vuelve a revisar con normalidad.
            self.assertEqual(self.vg.con_plazo(revisar_lento, 5), (True, "tarde"))
            self.assertEqual(len(llamadas), 2)

    def test_la_notificacion_no_espera_ni_tumba_la_pasada(self):
        # Con el cable desenchufado, osascript se colgó más de 10 s (Launch Services tocaba el montaje) y su
        # TimeoutExpired abortó la pasada antes de reescribir almacenamientos.json.
        import time
        lanzados = []
        with mock.patch.object(self.vg.subprocess, "Popen", side_effect=lambda *a, **k: lanzados.append(a) or mock.Mock()), \
             mock.patch.object(self.vg.subprocess, "run", side_effect=AssertionError("no debe esperar a osascript")):
            inicio = time.monotonic()
            self.vg.notificar("Modelos locales", "DatosPrueba no está conectado")
            self.assertLess(time.monotonic() - inicio, 1)
        self.assertEqual(lanzados[0][0][0], "osascript")
        self.assertIn("DatosPrueba no está conectado", lanzados[0][0])
        with mock.patch.object(self.vg.subprocess, "Popen", side_effect=OSError("sin osascript")), \
             mock.patch.object(self.vg, "log") as registro:
            self.vg.notificar("Modelos locales", "aviso")   # no lanza
        registro.assert_called_once()


if __name__ == "__main__":
    unittest.main()
