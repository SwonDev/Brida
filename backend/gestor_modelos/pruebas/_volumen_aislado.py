"""Ayudas compartidas: cada operación corre en un subproceso con HOME, configuración y volúmenes propios.

No es un archivo de pruebas (no empieza por `test_`): lo importan `test_rutas_nvme` y `test_migracion_estado`.
Ninguna prueba toca el HOME real ni el volumen real: todo vive en un directorio temporal.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
# Estos subprocesos simulan producción con un HOME sintético. Sin ancla dentro del propio proceso (centinela de
# `firmas`, nunca por entorno): así jamás consultan ni ejecutan la Brida instalada de la cuenta.
SIN_ANCLA = """
from gestor_modelos import firmas_registro as _firmas_sin_ancla
_firmas_sin_ancla._PROVEEDOR_ANCLA = _firmas_sin_ancla.SIN_ANCLA
"""

_SIN_VOLUMEN = SIN_ANCLA + """
import os
from gestor_modelos import rutas
if os.environ.get("RUTAS_TEST_SIN_VOLUMEN") == "1":
    import shutil
    shutil.rmtree(os.path.dirname(rutas.NVME), ignore_errors=True)
"""

# Script del subproceso: ejecuta las operaciones pedidas (separadas por comas) y devuelve un JSON con cada
# resultado o, si fallan, el tipo y el mensaje del error.
_CHILD = r"""
import json, os, sys
import hashlib
from gestor_modelos import rutas, migracion_estado, firmas, firmas_almacen, firmas_autorizacion, firmas_nucleo, explorar, credenciales, haru_servicio, voz_servicio, vlm_servicio
__SIN_VOLUMEN__
res = {"nvme": rutas.NVME, "estado_dir": rutas.ESTADO, "firmas_dir": rutas.carpeta_firmas()}
for op in sys.argv[1].split(","):
    try:
        if op == "estado":
            res[op] = rutas.estado("trabajos")
        elif op == "firmas":
            res[op] = rutas.estado_firmas("firma-brida.json")
        elif op == "rutas_firmas":
            nombres = (
                "firma-brida.json", "firma-brida-auditoria.jsonl", "firma-nonces.json", "firma-operador.json",
                "firma-sello.json", "cursor.key", "proxy-http-credencial.txt",
            )
            res[op] = {nombre: rutas.estado_firmas(nombre) for nombre in nombres}
        elif op == "ruta_lock_firma":
            res[op] = rutas.estado("firma-brida.json.lock")
        elif op == "ruta_compartida":
            res[op] = rutas.estado("trabajos.json")
        elif op == "exigir":
            rutas.exigir_nvme()
            res[op] = "ok"
        elif op == "makedirs":
            # Ejercita la API de escritura del gestor, sin intentar recrear el placeholder con os.makedirs directo.
            rutas.escribir_sensible(rutas.estado("trabajos.json"), "{}")
            res[op] = "escrito"
        elif op == "escribir":
            rutas.escribir_sensible(rutas.estado("trabajos.json"), "{}")
            res[op] = "escrito"
        elif op == "escribir_por_ruta_antigua":
            # Un consumidor antiguo que escribe la ruta literal del HOME; el enlace de compatibilidad
            # de la carpeta pública lo lleva al volumen.
            ruta = os.path.join(os.path.expanduser("~"), ".local", "state", "modelos-motores",
                                "trabajos", "heredado.json")
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            with open(ruta, "w", encoding="utf-8") as f:
                f.write('{"via": "ruta-antigua"}')
            res[op] = "escrito"
        elif op == "plan":
            res[op] = migracion_estado.estado()
        elif op == "migrar":
            res[op] = migracion_estado.migrar()
        elif op == "revertir":
            res[op] = migracion_estado.revertir()
        elif op == "bloquear_firmas":
            with firmas._bloquear_registro():
                pass
            res[op] = "ok"
        elif op == "check_firmas":
            rutas.asegurar_firmas()
            res[op] = "ok"
        elif op == "writer_cursor":
            explorar._clave_cursor()
            res[op] = "ok"
        elif op == "writer_registro":
            firmas._guardar_registro({"claves": [], "huella_principal": None})
            res[op] = "ok"
        elif op == "writer_registro_permisos":
            os.makedirs(rutas.ESTADO, mode=0o700, exist_ok=True)
            os.chmod(rutas.ESTADO, 0o755)
            firmas._guardar_registro({"claves": [], "huella_principal": None})
            import stat
            res[op] = stat.S_IMODE(os.stat(rutas.ESTADO).st_mode)
        elif op == "writer_auditoria":
            res[op] = firmas._anotar_auditoria("prueba", accion="prueba", huella="sha256:prueba", etiqueta=None)
        elif op == "writer_operaciones_fallo":
            from gestor_modelos import operaciones
            def fallar(_evento):
                raise OSError("fallo sintético de auditoría")
            operaciones._anotar = fallar
            firmas._anotar_operador("prueba")
            res[op] = "ok"
        elif op == "writer_sello":
            firmas._clave_sello()
            res[op] = "ok"
        elif op in ("writer_haru", "writer_voz", "writer_vlm"):
            servicio = {"writer_haru": haru_servicio, "writer_voz": voz_servicio, "writer_vlm": vlm_servicio}[op]
            servicio._guardar_token("token-sintetico-de-prueba")
            res[op] = "ok"
        elif op == "writer_proxy":
            # Selecciona la rama de fichero del sandbox, sin Llavero y sin cambiar las rutas de HOME.
            credenciales._proxy_en_archivo = lambda: True
            credenciales.guardar_proxy("http://usuario:clave@proxy.example", "http")
            res[op] = "ok"
        elif op in ("alta_auditoria_final_falla", "revocacion_auditoria_final_falla"):
            # Reproduce la transacción pública completa: el segundo asiento (el final) falla.
            rutas.asegurar_firmas()
            der_por_clave = {"clave-nueva": b"clave-nueva", "clave-operador": b"clave-operador"}
            firmas_nucleo._der_clave = lambda clave: der_por_clave.get(clave)
            firmas_nucleo._huella_clave = lambda der: "sha256:" + hashlib.md5(der).hexdigest()
            huella = firmas_nucleo._huella_clave(b"clave-nueva")
            operador_fp = firmas_nucleo._huella_clave(b"clave-operador")
            firmas_almacen._solo_usuario_local = lambda: True
            firmas_nucleo._registro_operador = lambda: {"clave_publica": "clave-operador", "huella_clave": operador_fp}
            firmas_autorizacion._comprobar_operador_local = lambda *a, **k: (None, {"huella_clave": operador_fp})
            if op.startswith("alta"):
                anterior = firmas._registro_vacio()
            else:
                entrada = firmas._entrada_clave(firmas.ETIQUETA_BRIDA_PRUEBAS, "clave-nueva", huella, "2026-12-03")
                anterior = firmas._crear_registro([entrada], None, alguna_vez=True)
            firmas._guardar_registro(anterior)
            ruta_registro = rutas.estado_firmas(firmas.ESTADO)
            with open(ruta_registro, "rb") as archivo:
                bytes_antes = archivo.read()
            contador = {"asientos": 0}
            def auditar_falla_final(*args, **kwargs):
                contador["asientos"] += 1
                if contador["asientos"] == 2:
                    raise OSError("fallo sintético en auditoría final")
                return True
            firmas_almacen._anotar_auditoria = auditar_falla_final
            invalidados = []
            firmas_autorizacion._invalidar_autorizaciones = lambda: invalidados.append(True) or "invalidado"
            if op.startswith("alta"):
                resultado = firmas.registrar_clave_local({
                    "version_contrato": firmas.VERSION_CONTRATO,
                    "etiqueta": firmas.ETIQUETA_BRIDA_PRUEBAS,
                    "clave_publica": "clave-nueva",
                    "confirmacion": {"firma": {"firmante": "operador"}},
                })
            else:
                resultado = firmas.revocar_clave_local({
                    "version_contrato": firmas.VERSION_CONTRATO,
                    "huella_clave": huella,
                    "confirmacion": {"firma": {"firmante": "operador"}},
                })
            with open(ruta_registro, "rb") as archivo:
                bytes_despues = archivo.read()
            res[op] = {"error": resultado.get("error"), "mensaje": resultado.get("error", {}).get("mensaje"),
                       "registro_identico": bytes_antes == bytes_despues, "asientos": contador["asientos"],
                       "invalidaciones": len(invalidados)}
        elif op == "alta_publicacion_falla":
            # La publicación del registro falla: no puede quedar un evento de éxito en la auditoría.
            rutas.asegurar_firmas()
            der_por_clave = {"clave-nueva": b"clave-nueva", "clave-operador": b"clave-operador"}
            firmas_nucleo._der_clave = lambda clave: der_por_clave.get(clave)
            firmas_nucleo._huella_clave = lambda der: "sha256:" + hashlib.md5(der).hexdigest()
            operador_fp = firmas_nucleo._huella_clave(b"clave-operador")
            firmas_almacen._solo_usuario_local = lambda: True
            firmas_nucleo._registro_operador = lambda: {"clave_publica": "clave-operador", "huella_clave": operador_fp}
            firmas_autorizacion._comprobar_operador_local = lambda *a, **k: (None, {"huella_clave": operador_fp})
            firmas._guardar_registro(firmas._registro_vacio())

            def publicar_falla(*_args, **_kwargs):
                raise OSError("fallo sintético de publicación")

            firmas.rutas.reemplazar_sensible = publicar_falla
            resultado = firmas.registrar_clave_local({
                "version_contrato": firmas.VERSION_CONTRATO,
                "etiqueta": firmas.ETIQUETA_BRIDA_PRUEBAS,
                "clave_publica": "clave-nueva",
                "confirmacion": {"firma": {"firmante": "operador"}},
            })
            try:
                with open(rutas.estado_firmas(firmas.AUDITORIA), encoding="utf-8") as archivo:
                    auditoria = archivo.read()
            except FileNotFoundError:
                auditoria = ""
            res[op] = {"error": resultado.get("error"),
                       "mensaje": resultado.get("error", {}).get("mensaje"),
                       "auditoria": auditoria}
        elif op == "migrar_con_escritor":
            # Un escritor vivo: tiene tomado el lock de su estado mientras se intenta migrar.
            import fcntl
            ruta = os.path.join(os.path.expanduser("~"), ".local", "state", "modelos-motores", "escritor.lock")
            fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                res[op] = migracion_estado.migrar()
            finally:
                os.close(fd)
        elif op == "revertir_con_escritor_volumen":
            # Un escritor vivo en el volumen: tiene tomado el lock de su estado mientras se intenta revertir.
            import fcntl
            ruta = os.path.join(rutas.ESTADO, "escritor.lock")
            os.makedirs(rutas.ESTADO, exist_ok=True)
            fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                res[op] = migracion_estado.revertir()
            finally:
                os.close(fd)
        elif op in ("migrar_con_cerrojo_tomado", "revertir_con_cerrojo_tomado"):
            # Otra migración en curso: el cerrojo del HOME está tomado mientras se intenta la operación.
            import fcntl
            ruta = migracion_estado._cerrojo_ruta()
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                res[op] = (migracion_estado.migrar if op.startswith("migrar") else migracion_estado.revertir)()
            finally:
                os.close(fd)
    except Exception as e:
        res[op] = {"error": type(e).__name__, "mensaje": str(e)}
print(json.dumps(res))
"""


def _entorno(casa: str, cfg: str, vols: str) -> dict:
    env = {
        k: v for k, v in os.environ.items() if not k.startswith(("GESTOR_", "BRIDA_"))
    }
    candidatos = []
    for nombre in sorted(os.listdir(vols)):
        raiz = os.path.join(vols, nombre)
        if os.path.isdir(os.path.join(raiz, "AI")) and os.path.isdir(
            os.path.join(raiz, "DATOS_ANTIGUOS", "Brida")
        ):
            candidatos.append(os.path.join(raiz, "AI"))
    # Las pruebas usan la configuración pública de raíces para apuntar al volumen sintético.
    # La detección de montaje se prueba por separado inyectando la raíz y el predicado.
    sin_volumen = len(candidatos) != 1
    nvme = (
        candidatos[0]
        if not sin_volumen
        else os.path.join(vols, "__nvme_no_montado__", "AI")
    )
    os.makedirs(cfg, exist_ok=True)
    with open(os.path.join(cfg, "raices.json"), "w", encoding="utf-8") as archivo:
        json.dump({"nvme": nvme}, archivo)
    env.update(
        HOME=casa,
        BRIDA_CONFIG_DIR=cfg,
        BRIDA_TMP=os.path.join(vols, ".brida-tmp"),
        RUTAS_TEST_SIN_VOLUMEN="1" if sin_volumen else "0",
        PYTHONPATH=LIB,
        PYTHONDONTWRITEBYTECODE="1",
    )
    return env


def _correr(ops: str, casa: str, cfg: str, vols: str, env_extra: dict | None = None) -> dict:
    env = _entorno(casa, cfg, vols)
    env.update(env_extra or {})
    proc = subprocess.run(
        [sys.executable, "-c", _CHILD.replace("__SIN_VOLUMEN__", _SIN_VOLUMEN), ops],
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )
    if proc.returncode != 0:
        raise AssertionError(
            f"el subproceso falló (rc={proc.returncode}): {proc.stderr}"
        )
    return json.loads(proc.stdout)


def _arbol(raiz: str) -> list[str]:
    """Todas las entradas bajo `raiz`, para comprobar que no se creó ni cambió nada."""
    salida = []
    for base, dirs, archivos in os.walk(raiz):
        dirs[:] = [nombre for nombre in dirs if nombre != "__nvme_no_montado__"]
        for nombre in dirs + archivos:
            salida.append(os.path.relpath(os.path.join(base, nombre), raiz))
    return sorted(salida)


class EntornoVolumen(unittest.TestCase):
    """HOME y volúmenes temporales propios para cada prueba."""

    def setUp(self):
        # Se conserva TMPDIR por defecto, pero todas las rutas del volumen sintético se canonizan para que
        # el recorrido no-follow no confunda /tmp (alias de /private/tmp en macOS) con un enlace de la biblioteca.
        self._tmp = os.path.realpath(tempfile.mkdtemp(prefix="rutas-nvme-"))
        self.casa = os.path.join(self._tmp, "casa")
        self.cfg = os.path.join(self._tmp, "cfg")
        self.vols = os.path.join(self._tmp, "vols")
        os.makedirs(self.casa)
        os.makedirs(self.cfg)
        os.makedirs(self.vols)
        self.placeholder = os.path.join(self.vols, "__nvme_no_montado__", "AI")
        os.makedirs(self.placeholder)

    def tearDown(self):
        # Los directorios sin permiso de escritura se restauran antes de borrar.
        for base, _dirs, _archivos in os.walk(self._tmp):
            os.chmod(base, 0o755)
        shutil.rmtree(self._tmp, ignore_errors=True)

    def _volumen_datos(self, nombre="Datos"):
        raiz = os.path.join(self.vols, nombre)
        os.makedirs(os.path.join(raiz, "AI"))
        os.makedirs(os.path.join(raiz, "DATOS_ANTIGUOS", "Brida"))
        return raiz

    def _correr(self, ops: str, env_extra: dict | None = None) -> dict:
        return _correr(ops, self.casa, self.cfg, self.vols, env_extra)

    def _correr_codigo(self, codigo: str, env_extra: dict | None = None) -> dict:
        """Ejecuta un fragmento de Python en un subproceso aislado y devuelve la última línea como JSON."""
        env = _entorno(self.casa, self.cfg, self.vols)
        env.update(env_extra or {})
        proc = subprocess.run(
            [sys.executable, "-c", _SIN_VOLUMEN + "\n" + codigo],
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        if proc.returncode != 0:
            raise AssertionError(
                f"el subproceso falló (rc={proc.returncode}): {proc.stderr}"
            )
        return json.loads(proc.stdout.strip().splitlines()[-1])
