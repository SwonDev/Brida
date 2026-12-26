"""Identificadores de volúmenes de red compartidos por el backend y la app."""

from __future__ import annotations

import ctypes
import ctypes.util
import fcntl
import hashlib
import json
import os
import platform
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config, motores
from gestor_modelos.pruebas import _parches_motores as parches_motores


def _statfs(tipo: str, punto: str, origen: str):
    datos = almacenamiento_config._StatFS()
    datos.f_fstypename = tipo.encode("ascii")
    datos.f_mntonname = os.fsencode(punto)
    datos.f_mntfromname = os.fsencode(origen)
    return datos


class IdentificadorVolumenRedTests(unittest.TestCase):
    def setUp(self):
        almacenamiento_config._vaciar_cache()
        self.addCleanup(almacenamiento_config._vaciar_cache)

    def test_normaliza_usuario_dominio_host_y_recurso_sin_decodificar_escapes(self):
        casos = (
            ("smbfs", "//usuario-prueba@192.0.2.10/DatosPrueba", "red:smbfs://192.0.2.10/DatosPrueba"),
            ("SMBFS", "//DOMINIO;usuario-prueba@EQUIPOREMOTO.LOCAL/Brida%20Datos", "red:smbfs://equiporemoto.local/Brida%20Datos"),
            ("nfs", "//SERVIDOR.LOCAL/export/Modelos", "red:nfs://servidor.local/export/Modelos"),
            ("afpfs", "//usuario@SERVIDOR/Archivo", "red:afpfs://servidor/Archivo"),
            ("webdav", "//usuario@SERVIDOR/Documentos", "red:webdav://servidor/Documentos"),
        )
        for tipo, origen, esperado in casos:
            with self.subTest(tipo=tipo, origen=origen):
                self.assertEqual(almacenamiento_config._identificador_de_red(tipo, origen), esperado)

    def test_tipos_no_de_red_no_producen_identificador(self):
        for tipo in ("apfs", "hfs", "exfat", "", "afp"):
            with self.subTest(tipo=tipo):
                self.assertIsNone(almacenamiento_config._identificador_de_red(tipo, "//host/recurso"))

    def test_identificador_red_normaliza_smb_al_comparar_y_no_coincide_con_uuid(self):
        esperado = "red:smbfs://equiporemoto.local/DatosPrueba"
        with mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value=esperado):
            self.assertTrue(almacenamiento_config._es_el_volumen_esperado(Path("/Volumes/DatosPrueba"), esperado))
            # SMB y AFP no distinguen mayúsculas ni escapes en el recurso.
            self.assertTrue(
                almacenamiento_config._es_el_volumen_esperado(
                    Path("/Volumes/DatosPrueba"), "red:smbfs://EQUIPOREMOTO.local/datosprueba"
                )
            )
            self.assertFalse(
                almacenamiento_config._es_el_volumen_esperado(
                    Path("/Volumes/DatosPrueba"), "red:smbfs://equiporemoto.local/OtraCarpeta"
                )
            )
            self.assertFalse(
                almacenamiento_config._es_el_volumen_esperado(
                    Path("/Volumes/DatosPrueba"), "00000000-0000-0000-0000-000000000001"
                )
            )
        with mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="red:smbfs://host/Recurso%20A"):
            self.assertTrue(almacenamiento_config._es_el_volumen_esperado(Path("/x"), "red:smbfs://host/recurso a"))
        with mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="red:nfs://srv/Export/X"):
            self.assertFalse(almacenamiento_config._es_el_volumen_esperado(Path("/x"), "red:nfs://srv/export/x"))
        with mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="AABB-CCDD"):
            self.assertFalse(
                almacenamiento_config._es_el_volumen_esperado(
                    Path("/Volumes/Disco"), "red:smbfs://equiporemoto.local/DatosPrueba"
                )
            )
            self.assertTrue(almacenamiento_config._es_el_volumen_esperado(Path("/Volumes/Disco"), "aabb-ccdd"))

    def _montaje_temporal(self):
        base = Path(tempfile.mkdtemp(dir=os.environ.get("BRIDA_TMP"))).resolve()
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        montaje = base / "DatosPrueba"
        raiz = montaje / "AI"
        raiz.mkdir(parents=True)
        return montaje, raiz

    def _simular_montaje(self, montaje: Path, raiz: Path, punto_statfs: str):
        datos = _statfs("smbfs", punto_statfs, "//usuario-prueba@192.0.2.10/DatosPrueba")
        stat_real = os.stat

        def stat_simulado(ruta, *args, **kwargs):
            resultado = stat_real(ruta, *args, **kwargs)
            nombre = os.fspath(ruta)
            if nombre == str(montaje) or nombre.startswith(str(montaje) + os.sep):
                campos = list(resultado)
                campos[2] = resultado.st_dev + 1
                return os.stat_result(campos)
            return resultado

        is_mount_real = Path.is_mount

        def is_mount_simulado(ruta):
            return ruta == montaje or is_mount_real(ruta)

        return (
            mock.patch.object(almacenamiento_config.os, "stat", side_effect=stat_simulado),
            mock.patch.object(Path, "is_mount", new=is_mount_simulado),
            mock.patch.object(almacenamiento_config, "_leer_statfs", return_value=datos),
        )

    def test_raiz_montada_red_exige_mismo_mountpoint_statfs_y_mismo_st_dev(self):
        montaje, raiz = self._montaje_temporal()
        identificador = "red:smbfs://192.0.2.10/DatosPrueba"
        asignacion = {"ruta": str(raiz), "uuid": identificador}

        stat_simulado, montaje_simulado, leer_statfs = self._simular_montaje(montaje, raiz, str(montaje))
        with (
            stat_simulado,
            montaje_simulado,
            leer_statfs,
            mock.patch.object(almacenamiento_config, "_uuid_nativo_del_volumen", return_value=None),
            mock.patch.object(almacenamiento_config, "verificar_token_red", return_value=None) as token,
            mock.patch.object(almacenamiento_config, "cargar", return_value={}),
        ):
            self.assertEqual(almacenamiento_config._raiz_montada(asignacion), raiz)
            token.assert_called_once_with(montaje, identificador)

        stat_simulado, montaje_simulado, leer_statfs = self._simular_montaje(montaje, raiz, str(montaje))
        with (
            stat_simulado,
            montaje_simulado,
            leer_statfs,
            mock.patch.object(almacenamiento_config, "_uuid_nativo_del_volumen", return_value=None),
            mock.patch.object(almacenamiento_config, "verificar_token_red", return_value="no coincide"),
            mock.patch.object(almacenamiento_config, "cargar", return_value={}),
        ):
            self.assertIsNone(almacenamiento_config._raiz_montada(asignacion))

        stat_simulado, montaje_simulado, leer_statfs = self._simular_montaje(montaje, raiz, str(montaje) + "/AI")
        with (
            stat_simulado,
            montaje_simulado,
            leer_statfs,
            mock.patch.object(almacenamiento_config, "_uuid_nativo_del_volumen", return_value=None),
            mock.patch.object(almacenamiento_config, "cargar", return_value={}),
        ):
            self.assertIsNone(almacenamiento_config._raiz_montada(asignacion))

    def test_raiz_de_disco_local_conserva_la_comparacion_de_uuid(self):
        montaje, raiz = self._montaje_temporal()
        uuid_real = "AABB-CCDD"
        stat_simulado, montaje_simulado, _ = self._simular_montaje(montaje, raiz, str(montaje))
        with (
            stat_simulado,
            montaje_simulado,
            mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value=uuid_real),
            mock.patch.object(almacenamiento_config, "cargar", return_value={}),
        ):
            self.assertEqual(almacenamiento_config._raiz_montada({"ruta": str(raiz), "uuid": uuid_real.lower()}), raiz)

    def test_uuid_nativo_de_ceros_se_considera_ausente(self):
        def devolver_uuid_cero(_ruta, _atributos, buffer, _longitud, _opciones):
            ctypes.memmove(buffer, bytes(20), 20)
            return 0

        with mock.patch.object(almacenamiento_config, "_GETATTRLIST", mock.Mock(side_effect=devolver_uuid_cero)):
            self.assertIsNone(almacenamiento_config._uuid_nativo_del_volumen(Path("/Volumes/DatosPrueba")))

    @unittest.skipUnless(sys.platform == "darwin", "el layout statfs comprobado es el de macOS")
    def test_layout_statfs_se_confirma_con_el_montaje_raiz(self):
        datos = almacenamiento_config._leer_statfs(Path("/"))
        self.assertIsNotNone(datos)
        self.assertEqual(ctypes.sizeof(almacenamiento_config._StatFS), 2168)
        self.assertEqual(almacenamiento_config._texto_statfs(datos.f_mntonname), "/")
        libc = ctypes.CDLL(ctypes.util.find_library("c") or None)
        self.assertTrue(hasattr(libc, "statfs"))
        if platform.machine() == "arm64":
            self.assertFalse(hasattr(libc, "statfs$INODE64"))
        self.assertIsNotNone(almacenamiento_config._STATFS)

    def test_guardia_de_motores_usa_la_identidad_declarada_y_no_una_ficha_caducada(self):
        """La raíz `nvme` se juzga contra `almacenamiento.json`: una ficha con otro identificador no decide nada."""
        punto = "/Volumes/DatosPrueba"
        config = {
            "version": 1,
            "adicionales": [],
            "troncal": {"nombre": "DatosPrueba", "ruta": punto, "uuid": "red:smbfs://192.0.2.10/DatosPrueba"},
        }
        with (
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", punto + "/AI"),
            parches_motores.parchear(motores, "registro", return_value={}),
            mock.patch.object(almacenamiento_config, "cargar", return_value=config),
            mock.patch.object(
                almacenamiento_config,
                "montaje_de",
                return_value={"punto": punto, "tipo": "smbfs", "origen": "//u@192.0.2.10/DatosPrueba"},
            ),
            mock.patch.object(almacenamiento_config, "estado_ruta", return_value=(almacenamiento_config.EXISTE, punto)),
            mock.patch.object(
                almacenamiento_config,
                "verificar_volumen",
                return_value={
                    "estado": almacenamiento_config.SIN_VERIFICAR,
                    "raiz": None,
                    "punto": Path(punto),
                    "motivo": "hay otro volumen en su lugar",
                },
            ),
        ):
            self.assertFalse(motores.volumen_confiable())


class CredencialesYTipoRedTests(unittest.TestCase):
    def setUp(self):
        almacenamiento_config._vaciar_cache()
        self.addCleanup(almacenamiento_config._vaciar_cache)

    def test_credenciales_fuera_y_rechazos(self):
        casos = (
            ("smbfs", "//com.apple.idms.appleid.prd.0000-00@192.0.2.10/DatosPrueba", "red:smbfs://192.0.2.10/DatosPrueba"),
            ("smbfs", "//usuario:clave@Host/Recurso%20A", "red:smbfs://host/Recurso%20A"),
            ("smbfs", "//host:445/Share", "red:smbfs://host:445/Share"),
            ("nfs", "10.0.0.1:/Export/X", "red:nfs://10.0.0.1/Export/X"),
            ("webdav", "https://usuario@Servidor/Docs", "red:webdav://servidor/Docs"),
            ("smbfs", "//u:pa/ss@host/share", None),  # la «/» de la clave no puede colar credenciales
            ("smbfs", "//usuario;dominio/host/share", None),
            ("smbfs", "//host:99999/share", None),
            ("smbfs", "//host:abc/share", None),
            ("smbfs", "//host/re:curso", None),
            ("smbfs", "//host/", None),
            ("smbfs", "//@/share", None),
        )
        for tipo, origen, esperado in casos:
            with self.subTest(origen=origen):
                identificador = almacenamiento_config._identificador_de_red(tipo, origen)
                self.assertEqual(identificador, esperado)
                if identificador:
                    self.assertNotIn("clave", identificador)
                    self.assertNotIn("@", identificador)

    def test_clave_canonica_igual_que_la_app(self):
        clave = almacenamiento_config._clave_de_red
        self.assertEqual(clave("red:smbfs://host/Recurso%20A"), "red:smbfs://host/recurso a")
        self.assertEqual(clave("red:smbfs://192.0.2.10/DatosPrueba"), "red:smbfs://192.0.2.10/datosprueba")
        self.assertEqual(clave("red:nfs://srv/Export/X"), "red:nfs://srv/Export/X")
        self.assertIsNone(clave("red:smbfs://host/a%2"))  # escape inválido
        self.assertIsNone(clave("red:smbfs://host/a%40b"))  # «@» escondido en un escape
        self.assertIsNone(clave("AABB-CCDD"))

    def test_red_usa_siempre_el_identificador_red_aunque_haya_uuid(self):
        datos = _statfs("smbfs", "/Volumes/DatosPrueba", "//usuario-prueba@192.0.2.10/DatosPrueba")
        with (
            mock.patch.object(almacenamiento_config, "_leer_statfs", return_value=datos),
            mock.patch.object(almacenamiento_config, "_uuid_nativo_del_volumen", return_value="AAAA-BBBB") as nativo,
        ):
            self.assertEqual(
                almacenamiento_config._uuid_del_volumen(Path(tempfile.gettempdir())), "red:smbfs://192.0.2.10/DatosPrueba"
            )
            nativo.assert_not_called()

    def test_cache_por_ruta_y_dispositivo_con_caducidad(self):
        datos = _statfs("apfs", "/", "/dev/disk3s1")
        carpeta = Path(tempfile.gettempdir())
        with (
            mock.patch.object(almacenamiento_config, "_leer_statfs", return_value=datos),
            mock.patch.object(almacenamiento_config, "_uuid_nativo_del_volumen", return_value="AAAA") as nativo,
        ):
            almacenamiento_config._uuid_del_volumen(carpeta)
            almacenamiento_config._uuid_del_volumen(carpeta)
            self.assertEqual(nativo.call_count, 1)
            reloj = almacenamiento_config.time.monotonic() + almacenamiento_config._TTL_IDENTIFICADOR_S + 1
            with mock.patch.object(almacenamiento_config.time, "monotonic", return_value=reloj):
                almacenamiento_config._uuid_del_volumen(carpeta)
            self.assertEqual(nativo.call_count, 2)

    def test_sin_abi_verificado_statfs_no_se_usa(self):
        with mock.patch.object(almacenamiento_config, "_STATFS", None):
            self.assertIsNone(almacenamiento_config._leer_statfs(Path("/")))


class TokenVolumenRedTests(unittest.TestCase):
    ID = "red:smbfs://192.0.2.10/DatosPrueba"

    def setUp(self):
        self.base = Path(tempfile.mkdtemp())
        self.addCleanup(
            lambda: (
                os.chmod(self.base / "montaje", 0o700) if (self.base / "montaje").exists() else None,
                shutil.rmtree(self.base, ignore_errors=True),
            )
        )
        self.montaje = self.base / "montaje"
        self.montaje.mkdir()
        self.registro = self.base / "config" / "volumenes-red.json"
        entorno = mock.patch.dict(os.environ, {"BRIDA_VOLUMENES_RED": str(self.registro)})
        entorno.start()
        self.addCleanup(entorno.stop)

    def _confiable(self, identificador=None):
        return almacenamiento_config.token_red_confiable(self.montaje, identificador or self.ID)

    def test_alta_crea_token_0600_y_guarda_solo_su_huella(self):
        self.assertTrue(self._confiable())
        token = self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED
        self.assertEqual(stat.S_IMODE(os.stat(token).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(self.registro).st_mode), 0o600)
        contenido = token.read_bytes().strip()
        self.assertEqual(len(contenido), 64)
        registro = json.loads(self.registro.read_text())
        self.assertNotIn(contenido.decode(), self.registro.read_text())
        self.assertEqual(
            registro["volumenes"]["red:smbfs://192.0.2.10/datosprueba"]["sha256"], hashlib.sha256(contenido).hexdigest()
        )

    def test_coincide_con_otra_forma_del_mismo_identificador(self):
        self.assertTrue(self._confiable())
        self.assertTrue(self._confiable("red:smbfs://192.0.2.10/datosprueba"))

    def test_token_distinto_falla_cerrado(self):
        self.assertTrue(self._confiable())
        (self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED).write_text("0" * 64 + "\n")
        self.assertFalse(self._confiable())

    def test_token_ausente_tras_el_alta_falla_cerrado_y_no_se_recrea(self):
        self.assertTrue(self._confiable())
        (self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED).unlink()
        self.assertFalse(self._confiable())
        self.assertFalse((self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED).exists())

    def test_volumen_de_solo_lectura_falla_cerrado_y_no_registra(self):
        os.chmod(self.montaje, 0o500)
        with self.assertLogs(almacenamiento_config.__name__, level="WARNING"):
            self.assertFalse(self._confiable())
        self.assertFalse(self.registro.exists())

    def test_token_existente_sin_registro_se_adopta(self):
        (self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED).write_text("a" * 64 + "\n")
        self.assertTrue(self._confiable())
        self.assertEqual((self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED).read_text(), "a" * 64 + "\n")
        self.assertTrue(self._confiable())

    def test_enlace_simbolico_como_token_se_sustituye_sin_tocar_su_destino(self):
        destino = self.base / "otro"
        destino.write_text("b" * 64)
        token = self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED
        os.symlink(destino, token)
        self.assertTrue(self._confiable())
        self.assertFalse(token.is_symlink())
        self.assertEqual(destino.read_text(), "b" * 64)

    def test_token_truncado_sin_registro_se_rehace(self):
        token = self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED
        for contenido in ("", "abc", "z" * 64):
            with self.subTest(contenido=contenido):
                if self.registro.exists():
                    self.registro.unlink()
                token.write_text(contenido)
                self.assertTrue(self._confiable())
                self.assertEqual(len(token.read_text().strip()), 64)
                self.assertTrue(self._confiable())

    def test_token_truncado_con_registro_falla_cerrado_y_no_se_borra(self):
        self.assertTrue(self._confiable())
        token = self.montaje / almacenamiento_config.ARCHIVO_TOKEN_RED
        token.write_text("abc")
        self.assertEqual(
            almacenamiento_config.verificar_token_red(self.montaje, self.ID),
            "su marca de identidad no coincide con la que conoce este Mac",
        )
        self.assertEqual(token.read_text(), "abc")

    def test_solo_lectura_da_motivo_accionable(self):
        os.chmod(self.montaje, 0o500)
        with self.assertLogs(almacenamiento_config.__name__, level="WARNING"):
            motivo = almacenamiento_config.verificar_token_red(self.montaje, self.ID)
        self.assertEqual(motivo, "el volumen es de solo lectura y no se pudo dejar su marca de identidad")

    def test_alta_bajo_cerrojo(self):
        guardar_real = almacenamiento_config._guardar_registro_red
        comprobaciones = []
        codigo_subproceso = """
import fcntl
import os
import sys

descriptor = os.open(sys.argv[1], os.O_RDWR | getattr(os, "O_NOFOLLOW", 0))
try:
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("BLOQUEADO")
    else:
        fcntl.flock(descriptor, fcntl.LOCK_UN)
        raise SystemExit(1)
finally:
    os.close(descriptor)
"""

        def guardar_bajo_espia(volumenes):
            ruta_cerrojo = Path(f"{self.registro}.lock")
            ruta_cerrojo.parent.mkdir(parents=True, exist_ok=True)
            flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
            descriptor = os.open(ruta_cerrojo, flags, 0o600)
            try:
                try:
                    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    comprobaciones.append("mismo proceso")
                else:
                    fcntl.flock(descriptor, fcntl.LOCK_UN)
                    resultado = subprocess.run(
                        [sys.executable, "-I", "-B", "-c", codigo_subproceso, str(ruta_cerrojo)],
                        capture_output=True, text=True, timeout=5,
                    )
                    self.assertEqual(resultado.returncode, 0, resultado.stderr)
                    self.assertEqual(resultado.stdout.strip(), "BLOQUEADO")
                    comprobaciones.append("subproceso")
            finally:
                os.close(descriptor)
            return guardar_real(volumenes)

        with mock.patch.object(almacenamiento_config, "_guardar_registro_red", side_effect=guardar_bajo_espia) as guardar:
            self.assertTrue(self._confiable())
        self.assertTrue(guardar.called)
        self.assertEqual(guardar.call_count, 1)
        self.assertEqual(len(comprobaciones), 1)
        self.assertTrue(Path(f"{self.registro}.lock").exists())
        descriptor = os.open(f"{self.registro}.lock", os.O_RDWR | getattr(os, "O_NOFOLLOW", 0))
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        finally:
            os.close(descriptor)

    def test_guardia_de_motores_exige_token_en_red(self):
        """En red, `verificar_volumen` exige la marca; la guardia de motores hereda su veredicto sin dudarlo."""
        punto = str(self.montaje)
        config = {"version": 1, "adicionales": [], "troncal": {"nombre": "montaje", "ruta": punto, "uuid": self.ID}}
        base = {"raiz": Path(punto), "punto": Path(punto)}
        montaje = {"punto": punto, "tipo": "smbfs", "origen": "//u@h/r"}
        # El montaje es simulado: se fija la sonda tri-estado (estado del recorrido y accesibilidad) para medir
        # únicamente el veredicto de `verificar_volumen`. La migración de la ficha queda fuera: no es lo que mide.
        with parches_motores.parchear(motores, "migrar_ficha_volumen", lambda: {"estado": "ausente"}), \
                mock.patch.object(motores.rutas, "aislado", return_value=False), \
                mock.patch.object(motores.rutas, "NVME", punto + "/AI"), \
                mock.patch.object(almacenamiento_config, "cargar", return_value=config), \
                mock.patch.object(almacenamiento_config, "montaje_de", return_value=montaje), \
                mock.patch.object(almacenamiento_config, "ruta_accesible", return_value=True), \
                mock.patch.object(almacenamiento_config, "real_de_la_ruta",
                                  return_value=(almacenamiento_config.EXISTE, punto + "/AI")), \
                mock.patch.object(almacenamiento_config, "estado_ruta",
                                  return_value=(almacenamiento_config.EXISTE, punto)), \
                mock.patch.object(almacenamiento_config, "verificar_volumen",
                                  return_value={**base, "estado": almacenamiento_config.SIN_VERIFICAR,
                                                "motivo": "su marca de identidad no coincide"}):
            self.assertFalse(motores.volumen_confiable())
        almacenamiento_config._vaciar_cache()  # la caché corta de identidad no puede ocultar el veredicto nuevo
        with parches_motores.parchear(motores, "migrar_ficha_volumen", lambda: {"estado": "ausente"}), \
                mock.patch.object(motores.rutas, "aislado", return_value=False), \
                mock.patch.object(motores.rutas, "NVME", punto + "/AI"), \
                mock.patch.object(almacenamiento_config, "cargar", return_value=config), \
                mock.patch.object(almacenamiento_config, "montaje_de", return_value=montaje), \
                mock.patch.object(almacenamiento_config, "ruta_accesible", return_value=True), \
                mock.patch.object(almacenamiento_config, "real_de_la_ruta",
                                  return_value=(almacenamiento_config.EXISTE, punto + "/AI")), \
                mock.patch.object(almacenamiento_config, "estado_ruta",
                                  return_value=(almacenamiento_config.EXISTE, punto)), \
                mock.patch.object(almacenamiento_config, "verificar_volumen",
                                  return_value={**base, "estado": almacenamiento_config.CONECTADO}):
            self.assertTrue(motores.volumen_confiable())


class NombreVisibleTests(unittest.TestCase):
    def setUp(self):
        sin_biblioteca = mock.patch.object(motores.rutas, "NVME", f"/Volumes/{motores.rutas.NVME_NO_MONTADO}/AI")
        sin_biblioteca.start()
        self.addCleanup(sin_biblioteca.stop)

    def test_formas_con_y_sin_troncal(self):
        config = {"version": 1, "troncal": {"nombre": "  DatosPrueba ", "ruta": "/Volumes/DatosPrueba", "uuid": "x"}}
        esperado_con = {
            "frase": "DatosPrueba",
            "titulo": "DatosPrueba",
            "inicio": "DatosPrueba",
            "en": "en DatosPrueba",
            "a": "a DatosPrueba",
            "de": "de DatosPrueba",
        }
        esperado_sin = {
            "frase": "el almacenamiento de datos",
            "titulo": "Almacenamiento de datos",
            "inicio": "El almacenamiento de datos",
            "en": "en el almacenamiento de datos",
            "a": "al almacenamiento de datos",
            "de": "del almacenamiento de datos",
        }
        for forma in esperado_con:
            self.assertEqual(almacenamiento_config.nombre_visible(forma, config), esperado_con[forma])
            self.assertEqual(almacenamiento_config.nombre_visible(forma, {}), esperado_sin[forma])
            self.assertEqual(
                almacenamiento_config.nombre_visible(forma, {"troncal": {"nombre": " "}}), esperado_sin[forma]
            )
        with self.assertRaises(ValueError):
            almacenamiento_config.nombre_visible("otra", {})

    def test_se_lee_en_cada_llamada(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value={"troncal": {"nombre": "Uno"}}):
            self.assertEqual(almacenamiento_config.nombre_visible("inicio"), "Uno")
        with mock.patch.object(almacenamiento_config, "cargar", return_value={}):
            self.assertEqual(almacenamiento_config.nombre_visible("inicio"), "El almacenamiento de datos")


if __name__ == "__main__":
    unittest.main()


class TroncalDeRedTests(unittest.TestCase):
    """Con troncal de red, rutas deja los runtimes dedicados en el disco del Mac."""

    def test_troncal_de_red_segun_el_identificador(self):
        casos = {
            "red:smbfs://192.0.2.10/datosprueba": True,
            "RED:afpfs://host/recurso": True,
            "6A1B2C3D-0000-4000-8000-000000000000": False,
            "": False,
        }
        for uuid, esperado in casos.items():
            with self.subTest(uuid=uuid):
                config = {"troncal": {"nombre": "X", "ruta": "/Volumes/X", "uuid": uuid}}
                self.assertIs(almacenamiento_config.troncal_de_red(config), esperado)

    def test_sin_troncal_o_con_forma_invalida_no_es_de_red(self):
        for config in ({}, {"troncal": None}, {"troncal": "red:smbfs://h/r"}, {"troncal": {"uuid": 7}}):
            with self.subTest(config=config):
                self.assertFalse(almacenamiento_config.troncal_de_red(config))

    def test_no_toca_el_volumen(self):
        config = {"troncal": {"uuid": "red:smbfs://192.0.2.10/datosprueba", "ruta": "/Volumes/DatosPrueba"}}
        with (
            mock.patch.object(almacenamiento_config, "ruta_accesible", side_effect=AssertionError("sondeo")),
            mock.patch.object(almacenamiento_config, "montajes", side_effect=AssertionError("montajes")),
        ):
            self.assertTrue(almacenamiento_config.troncal_de_red(config))
