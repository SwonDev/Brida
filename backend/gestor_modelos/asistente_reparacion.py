"""Diagnósticos tipados y reparaciones reversibles del Asistente.

La intención es que todo sea automático, autodetectable y autorreparable: cuando algo falla, el Asistente lo diagnostica y
ofrece un plan que se puede aplicar con una sola confirmación y deshacer después. Este módulo es solo el backend; la app lo
enseña en «Arreglar con el Asistente».

Catálogo cerrado de diagnósticos:

- `descarga_fallida`: una descarga quedó en «fallo» (plan conservado o re-preparado).
- `descarga_atascada`: una descarga lleva más de cinco minutos sin actualizar su avance.
- `motor_caido`: el servicio de un modelo salió con error o su proceso ya no existe.
- `motor_colgado`: el servicio está en marcha pero `/health` no responde.
- `mcode_parado`: el gestor `mcode-servidor` no está en marcha y launchd no lo relanzó.
- `generacion_memoria`: una generación falló o se aplazó por memoria.
- `voz_caida`: el registro del servicio de voz apunta a un proceso muerto.
- `haru_caido`: lo mismo para Haru, con la referencia de voz que conserva su carpeta privada.
- `nvme_no_montado`: el almacenamiento de datos no está disponible para escribir (desconectado, en conflicto o
  colgado, según `almacenamiento_config.identidad_raiz`).
- `cache_corrupta`: un JSON de estado o un enlace de la caché de HF no se puede leer.
- `permisos`: el estado del gestor tiene permisos más abiertos de lo que corresponde (0700/0600).
- `modelo_incompatible`: el motor elegido no está instalado o no figura entre los del modelo.
- `modelo_corrupto`: el SHA-256 de algún archivo de un modelo no coincide con el publicado.
- `dependencia_faltante`: el motor de un modelo falta entero, o su registro termina en una dependencia que no carga.
- `puerto_ocupado`: el puerto de un modelo lo tiene otro proceso.
- `endpoint_equivocado`: el servicio de un modelo responde en un puerto distinto del anotado.
- `acceso_por_renovar`: «Acceso almacenamiento» es de una versión anterior: abre cualquier programa o no conoce las tareas de
  esta.

Los tres últimos sustituyen a `motor_caido`, `motor_colgado` y `modelo_incompatible` cuando se ve su causa concreta.

Cada diagnóstico trae su detección (solo lecturas, idempotente), sus datos, su causa probable y una
reparación reversible: un plan previo con «qué hará» y «qué deshace», una confirmación ligada a la huella
del plan y una comprobación DESPUÉS de aplicar. Si la comprobación falla, se deshace lo hecho y se dice.
La única firma que se pide es la del plan (`firmas.ACCIONES["asistente.reparacion"]`); los pasos internos
son operaciones tipadas de un catálogo cerrado (`ACCIONES`), nunca shell libre ni rutas de la entrada.

Reutiliza lo que ya existe, sin una segunda reparación:
- El servicio `mcode-servidor` y sus agentes de modelo se relanzan con `launchctl`.
- Avisos: cada instancia publica un `aviso` con `origen: "asistente"` para que el vigilante/menú lo enseñe sin reimplementar
  la regla.
- La reparación de memoria solo libera un modelo OCIOSO (sin usuarios ni peticiones en vuelo) y explica la reserva de chats;
  nunca desplaza a nadie.
- El cambio de motor escribe el override con `alta.reemplazar_override` y pasa por `modelos-sincronizar`, deja su rastro en
  `operaciones` y se revierte con el override anterior.

Contrato: `version_contrato: 1`, `estado`, `error: {codigo, mensaje} | None`. Los planes viven en el
almacén de planes común (`planes.py`: un solo uso, 15 min, huella sha256) y las aplicaciones en
`estado/asistente/reparaciones/<id>.json` (0600). Nada de la entrada elige rutas, acciones ni motores:
el catálogo las fija y la aplicación vuelve a diagnosticar antes de tocar nada (plan obsoleto si cambió).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import time
import uuid

from . import (averias_motor, avisos, cantidades, evidencia_motores, idioma, idioma_frases, motores, nombres_modelo, planes, prueba_vision,
               rutas, util)

VERSION_CONTRATO = 1
TIPO_PLAN = "reparacion"
TIPO_APLICACION = "asistente_reparacion"
ACCION_FIRMA = "asistente.reparacion"

DIAGNOSTICOS = (
    "descarga_fallida",
    "descarga_atascada",
    "motor_caido",
    "motor_colgado",
    "mcode_parado",
    "generacion_memoria",
    "voz_caida",
    "haru_caido",
    "nvme_no_montado",
    "cache_corrupta",
    "permisos",
    "modelo_incompatible",
    "modelo_corrupto",
    "dependencia_faltante",
    "puerto_ocupado",
    "endpoint_equivocado",
    "acceso_por_renovar",
)

MAX_INSTANCIAS = 60
MAX_PASOS = 8
MAX_DETALLE = 400
VENTANA_FALLO_S = 24 * 3600
UMBRAL_ATASCO_S = 300
ESPERA_SERVICIO_S = 45
ESPERA_CARGA_S = 180
MAX_CACHE_DIRS = 200
MAX_CACHE_ROTOS = 20
MAX_ARCHIVOS_ESTADO = 400
VIDA_DESHACER_S = 7 * 24 * 3600          # el registro de la vuelta atrás caduca; no se repite para siempre
_ETIQUETAS = "|".join(re.escape(e) for e in (rutas.ETIQUETA, rutas.ETIQUETA_HEREDADA) if e)
RE_ETIQUETA = re.compile(rf"(?:{_ETIQUETAS})\.[A-Za-z0-9._-]{{1,80}}\Z")
RE_UUID = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\Z")
RE_ID = re.compile(r"[A-Za-z0-9_-]{1,64}\Z")
RE_INSTANCIA = re.compile(r"[a-z_]{3,40}:[A-Za-z0-9._:@-]{1,160}\Z")
RE_PLAN = re.compile(r"[A-Za-z0-9_-]{1,128}\Z")
RE_SECRETO = re.compile(r"(hf_[A-Za-z0-9]{8,}|Bearer\s+\S+|token[=:]\s*\S+|https?://\S+)", re.I)
ARCHIVOS_ESTADO = (
    "descargas.json",
    "memoria-modelos.json",
    "actualizaciones-elementos.json",
    "menu-pids.json",
    "conexiones.json",
)
ARCHIVOS_PRIVADOS = (
    "descargas.json",
    "memoria-modelos.json",
    "actualizaciones-elementos.json",
    "firma-brida.json",
    "firma-nonces.json",
)


class ErrorEntrada(ValueError):
    """Entrada no válida; el mensaje es nuestro y nunca incluye datos del usuario sin sanear."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def _limpio(valor, maximo: int = MAX_DETALLE) -> str:
    texto = RE_SECRETO.sub("***", str(valor or "")).strip()
    return "".join(c for c in texto if c.isprintable() or c == " ")[:maximo]


def _entero(valor) -> int | None:
    return int(valor) if isinstance(valor, int) and not isinstance(valor, bool) and valor >= 0 else None


def _numero(valor) -> float | None:
    return float(valor) if isinstance(valor, (int, float)) and not isinstance(valor, bool) else None


def _ahora_iso(ts: float | None = None) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() if ts is None else ts))


def _huella(obj) -> str:
    canonico = json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return "sha256:" + hashlib.sha256(canonico.encode()).hexdigest()


def _clave(texto: str) -> str:
    clave = re.sub(r"[^A-Za-z0-9._:@-]+", "-", str(texto))[:120].strip("-")
    return clave or "x"


def id_instancia(codigo: str, clave: str) -> str:
    """El identificador del diagnóstico `codigo` de ese modelo, motor o archivo."""
    return f"{codigo}:{_clave(clave)}"


def accion_arreglar(codigo: str, clave: str) -> str:
    """La acción de un clic que abre ese diagnóstico. Todo aviso que ofrezca arreglar algo la compone aquí."""
    return f"arreglar:{id_instancia(codigo, clave)}"


def _clave_ruta(ruta: str) -> str:
    return hashlib.sha256(os.path.abspath(ruta).encode()).hexdigest()[:16]


# ── Catálogo estático (título, causa probable y severidad de cada diagnóstico) ────────────────────────────
CATALOGO = {
    "descarga_fallida": {
        "titulo": "Descarga fallida",
        "severidad": "error",
        "causa": "la transferencia terminó con error (red, hueco en el Hub o un archivo que no cuadra) y la "
                 "cola quedó en «fallo»",
    },
    "descarga_atascada": {
        "titulo": "Descarga atascada",
        "severidad": "error",
        "causa": "el proceso de la descarga sigue vivo pero no actualiza su avance: la conexión se quedó "
                 "colgada o el trabajador espera a un motor",
    },
    "motor_caido": {
        "titulo": "Motor caído",
        "severidad": "error",
        "causa": "el servicio del modelo salió con error o su proceso desapareció; launchd no lo ha relanzado",
    },
    "motor_colgado": {
        "titulo": "Motor colgado",
        "severidad": "error",
        "causa": "el servicio está en marcha pero no responde: el motor está bloqueado o a medio arrancar",
    },
    "mcode_parado": {
        "titulo": "mcode-servidor parado",
        "severidad": "error",
        "causa": "el gestor no está en marcha y launchd no lo ha relanzado (la última parada salió con 0)",
    },
    "generacion_memoria": {
        "titulo": "Generación sin memoria",
        "severidad": "error",
        "causa": "la guardia de memoria no dejó sitio: los chats cargados reservan lo que la generación necesita "
                 "y no se desplaza a nadie",
    },
    "voz_caida": {
        "titulo": "Servicio de voz caído",
        "severidad": "error",
        "causa": "el registro del servicio de voz apunta a un proceso que ya no existe o a un puerto que no escucha",
    },
    "haru_caido": {
        "titulo": "Haru caído",
        "severidad": "error",
        "causa": "el registro de Haru apunta a un proceso que ya no existe; el ejecutor se apagó o lo cerró algo",
    },
    "nvme_no_montado": {
        "titulo": "Almacenamiento no conectado",
        "severidad": "error",
        "causa": "el disco de los pesos no está conectado, hay otro en su lugar o no responde",
    },
    "cache_corrupta": {
        "titulo": "Caché corrupta",
        "severidad": "aviso",
        "causa": "un archivo de estado o un enlace de la caché de HF quedó a medias y su lectura falla",
    },
    "permisos": {
        "titulo": "Permisos del estado",
        "severidad": "aviso",
        "causa": "el estado del gestor tiene permisos de grupo u otros: debería ser 0700 en carpetas y 0600 en archivos",
    },
    "modelo_incompatible": {
        "titulo": "Modelo incompatible con su motor",
        "severidad": "aviso",
        "causa": "el motor elegido no está instalado o no figura entre los motores del modelo",
    },
    # Los textos de estos están en `idioma` (`averia_<código>_titulo` y `_causa`): los pone `ficha`.
    "modelo_corrupto": {"severidad": "error"},
    "dependencia_faltante": {"severidad": "error"},
    "puerto_ocupado": {"severidad": "error"},
    "endpoint_equivocado": {"severidad": "error"},
    "acceso_por_renovar": {"severidad": "aviso"},
}


def ficha(codigo: str) -> dict:
    """Título, causa y severidad de un diagnóstico, en el idioma elegido."""
    return {**CATALOGO[codigo], **{campo: idioma.texto(f"averia_{codigo}_{campo}") for campo in ("titulo", "causa")
                                   if idioma.existe(f"averia_{codigo}_{campo}")}}


def _texto_reparacion(codigo: str, campo: str, clave: str) -> str:
    return REPARACIONES[codigo].get(campo) or idioma.texto(f"averia_{codigo}_{clave}")


# ── Entorno: todas las lecturas y los efectos, sustituibles en las pruebas ────────────────────────────────
class Entorno:
    """Lecturas reales del sistema y de los módulos del gestor.

    Es la única superficie que las pruebas sustituyen: un doble hereda de aquí y cambia los métodos que
    necesita, sin arrancar motores, servicios ni sondear puertos reales. Los efectos (ACCIONES) se
    inyectan aparte con `ejecutor=` para que la batería pueda simular cada fallo.
    """

    espera_servicio_s = ESPERA_SERVICIO_S
    espera_carga_s = ESPERA_CARGA_S
    dormir = staticmethod(time.sleep)

    def ahora(self) -> float:
        return time.time()

    # Registros y catálogo
    def descargas(self) -> list:
        from . import descargas
        return descargas.cola()

    def trabajos(self) -> list:
        from . import trabajos
        return trabajos.listar()

    def catalogo(self) -> dict:
        from . import estado
        return estado.catalogo()

    def registro_motores(self) -> dict:
        return motores.registro()

    def motor_instalado(self, ident: str) -> bool:
        return bool(motores.instalado(ident))

    def relevos(self, ident: str, spec: dict, candidatos: list[str]) -> list[str]:
        """Los que pueden sustituir al motor de ese modelo: primero los que ya han demostrado que lo sirven."""
        utiles = [m for m in candidatos if not evidencia_motores.motivo_descarte(ident, spec, m)]
        return sorted(utiles, key=lambda m: evidencia_motores.motivo_bloqueo(ident, spec, m) is not None)

    def motor_reinstalable(self, ident: str) -> bool:
        return averias_motor.reinstalable(ident)

    def motores_borrados(self) -> list[str]:
        return averias_motor.borrados()

    def registro_motor(self, motor: str, etiqueta: str | None) -> str:
        return averias_motor.registro_de(motor, etiqueta)

    def instalacion(self, motor: str) -> dict:
        return averias_motor.instalacion(motor)

    def overrides(self) -> dict:
        datos = util.leer_json(rutas.OVERRIDES, {}) or {}
        return datos if isinstance(datos, dict) else {}

    def menu(self) -> dict:
        from . import estado
        return estado.estado_menu()

    def carga_diagnostico(self, ident: str) -> dict:
        from . import carga
        return carga.diagnostico(ident)

    def reserva_chats(self) -> dict:
        from . import memoria
        return memoria.reserva_chats()

    def disponible_memoria(self) -> dict:
        from . import memoria
        return memoria.disponible_para_generar()

    def acceso_por_renovar(self) -> str | None:
        from . import acceso_almacenamiento
        return acceso_almacenamiento.por_renovar()

    def modelos_danados(self) -> dict:
        from . import autopiloto
        return autopiloto.modelos_danados()

    def bytes_danados(self, ident: str) -> int | None:
        """Lo que ocupan enteros los archivos que habría que volver a bajar; None si no se puede saber."""
        from . import reparacion_pesos
        return reparacion_pesos.bytes_publicados(self.modelos_danados().get(ident, []))

    def bytes_motor(self, motor: str) -> int:
        """Lo que ocupa la instalación actual del motor; la nueva será parecida."""
        from . import limpieza
        return limpieza._bytes(os.path.realpath(os.path.join(motores.carpeta(motor), "actual")))

    def reparacion_pesos(self, ident: str) -> dict:
        """`{activo, hechos, motivo}` de la última reparación de los archivos de ese modelo; `{}` si no ha habido."""
        from . import autopiloto, reparacion_pesos
        t = autopiloto.trabajo_de_pesos("reparar_archivos", ident)
        if not t:
            return {}
        progreso = (t.get("meta") or {}).get("progreso") or {}
        return {"activo": t["activo"], "hechos": progreso.get("hechos") if progreso.get("unidad") == "bytes" else 0,
                "motivo": (reparacion_pesos.ultimo_intento(ident) or {}).get("motivo")}

    # Procesos y servicios
    def vivo(self, pid) -> bool:
        from . import procesos
        return procesos.vivo(int(pid)) if isinstance(pid, int) and not isinstance(pid, bool) and pid > 0 else False

    def inicio(self, pid):
        from . import procesos
        return procesos.inicio(int(pid)) if isinstance(pid, int) and not isinstance(pid, bool) and pid > 0 else None

    def escucha(self, puerto) -> bool:
        from . import procesos
        return bool(procesos.escucha(int(puerto))) if isinstance(puerto, int) and not isinstance(puerto, bool) else False

    def ocupante(self, puerto, pid=None) -> int | None:
        """Quién escucha en el puerto, si no es el propio servicio (`pid`) ni un proceso suyo."""
        from . import procesos
        if not self.escucha(puerto):
            return None
        otro = next(iter(procesos.oyentes(puerto) or ()), None)
        return None if otro is None or (pid and procesos.escucha_el_proceso(puerto, pid) is not False) else otro

    def programa(self, pid) -> str:
        from . import procesos
        return procesos.nombre_de(pid)

    def puerto_real(self, pid, esperado) -> int | None:
        from . import procesos
        return procesos.puerto_real(pid, esperado)

    def salud(self, puerto):
        from . import procesos
        if not isinstance(puerto, int) or isinstance(puerto, bool):
            return None
        return procesos.http_json(int(puerto), "/health", 2.0)

    def agente(self, etiqueta: str) -> dict:
        """Estado de un LaunchAgent de launchd, con tres campos: cargado, estado, pid y último código."""
        if not isinstance(etiqueta, str) or not RE_ETIQUETA.fullmatch(etiqueta):
            return {"cargado": False, "estado": "desconocido", "pid": None, "ultimo_codigo": None, "runs": None}
        try:
            r = subprocess.run(["/bin/launchctl", "print", f"gui/{os.getuid()}/{etiqueta}"],
                               capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            return {"cargado": False, "estado": "desconocido", "pid": None, "ultimo_codigo": None, "runs": None}
        if r.returncode != 0:
            return {"cargado": False, "estado": "desconocido", "pid": None, "ultimo_codigo": None, "runs": None}
        estado = "desconocido"
        pid = None
        ultimo = None
        runs = None
        for linea in (r.stdout or "").splitlines():
            if coincidencia := re.match(r"\s*state = (\S+)", linea):
                estado = coincidencia.group(1)
            elif coincidencia := re.match(r"\s*pid = (\d+)", linea):
                pid = int(coincidencia.group(1))
            elif coincidencia := re.match(r"\s*last exit code = (\S+)", linea):
                ultimo = int(coincidencia.group(1)) if coincidencia.group(1).isdigit() else None
            elif coincidencia := re.match(r"\s*runs = (\d+)", linea):
                runs = int(coincidencia.group(1))
        return {"cargado": True, "estado": estado, "pid": pid, "ultimo_codigo": ultimo, "runs": runs}

    def plist_existe(self, etiqueta: str) -> bool:
        if not isinstance(etiqueta, str) or not RE_ETIQUETA.fullmatch(etiqueta):
            return False
        return os.path.isfile(os.path.expanduser(f"~/Library/LaunchAgents/{etiqueta}.plist"))

    def registro(self, nombre: str):
        return util.leer_json(rutas.estado(nombre), None)

    # Rutas del estado
    def ruta_estado(self, nombre: str) -> str:
        return rutas.estado(nombre)

    def raiz_estado(self) -> str:
        return rutas.ESTADO

    def raiz_hf(self) -> str:
        return rutas.HF_HUB

    def raiz_generaciones(self) -> str:
        return rutas.GENERACIONES

    def planes_json(self) -> list[str]:
        return _json_de(os.path.join(rutas.ESTADO, "planes"))

    def trabajos_json(self) -> list[str]:
        return _json_de(os.path.join(rutas.ESTADO, "trabajos"))

    def json_crudo(self, ruta: str) -> dict:
        try:
            with open(ruta, encoding="utf-8") as f:
                return {"estado": "ok", "valor": json.load(f)}
        except FileNotFoundError:
            return {"estado": "falta", "valor": None}
        except (OSError, ValueError):
            return {"estado": "roto", "valor": None}

    def modo(self, ruta: str):
        try:
            return stat.S_IMODE(os.lstat(ruta).st_mode)
        except OSError:
            return None

    def es_enlace(self, ruta: str) -> bool:
        try:
            return stat.S_ISLNK(os.lstat(ruta).st_mode)
        except OSError:
            return False

    def es_montaje(self, punto: str) -> bool:
        return os.path.ismount(punto)

    def identidad_volumen(self) -> dict:
        """Identidad de la raíz `nvme` efectiva (C0): la misma que decide `motores.volumen_confiable`.

        Ya no se lee `volumen-nvme.json`, que dejó de ser fuente de verdad: `motores.identidad_nvme` la migra una
        vez y pregunta a `almacenamiento_config.identidad_raiz`. No toca un volumen de red que no responde: la
        sonda tri-estado sale `colgado` dentro del plazo.
        """
        return motores.identidad_nvme()

    def volumen(self) -> dict:
        identidad = self.identidad_volumen()
        punto = identidad.get("punto") or os.path.dirname(rutas.NVME)
        return {"uuid": self.identificador_volumen(), "punto": punto}

    def identificador_volumen(self) -> str | None:
        """Identificador del volumen declarado para la raíz (UUID local o `red:<tipo>://…`), o ``None``."""
        from . import almacenamiento_config
        declaracion = almacenamiento_config.declaracion_de(rutas.NVME)
        identificador = declaracion.get("uuid") if isinstance(declaracion, dict) else None
        return identificador if isinstance(identificador, str) and identificador else None

    def nvme_montado(self) -> bool:
        return bool(motores.nvme_montado())

    def hf_rotos(self) -> list[dict]:
        """Enlaces rotos y blobs .incomplete viejos de la caché de HF; recorrido acotado."""
        raiz = rutas.HF_HUB
        if not os.path.isdir(raiz):
            return []
        salida: list[dict] = []
        try:
            modelos = sorted(n for n in os.listdir(raiz) if n.startswith("models--"))[:MAX_CACHE_DIRS]
        except OSError:
            return []
        for nombre in modelos:
            snapshots = os.path.join(raiz, nombre, "snapshots")
            if os.path.isdir(snapshots):
                try:
                    revisiones = sorted(os.listdir(snapshots))[:20]
                except OSError:
                    revisiones = []
                for revision in revisiones:
                    carpeta = os.path.join(snapshots, revision)
                    if not os.path.isdir(carpeta):
                        continue
                    try:
                        archivos = sorted(os.listdir(carpeta))[:200]
                    except OSError:
                        continue
                    for archivo in archivos:
                        ruta = os.path.join(carpeta, archivo)
                        if os.path.islink(ruta) and not os.path.exists(ruta):
                            salida.append({"tipo": "enlace_roto", "ruta": ruta, "raiz": raiz})
                            if len(salida) >= MAX_CACHE_ROTOS:
                                return salida
            blobs = os.path.join(raiz, nombre, "blobs")
            if os.path.isdir(blobs):
                try:
                    incompletos = sorted(n for n in os.listdir(blobs) if n.endswith(".incomplete"))[:200]
                except OSError:
                    incompletos = []
                for archivo in incompletos:
                    ruta = os.path.join(blobs, archivo)
                    try:
                        edad = time.time() - os.path.getmtime(ruta)
                    except OSError:
                        continue
                    # reloj: sin saber su edad no se borra
                    if edad > VENTANA_FALLO_S:
                        salida.append({"tipo": "incompleto", "ruta": ruta, "raiz": raiz})
                        if len(salida) >= MAX_CACHE_ROTOS:
                            return salida
        return salida


def _json_de(directorio: str) -> list[str]:
    try:
        nombres = sorted(n for n in os.listdir(directorio) if n.endswith(".json"))[:MAX_ARCHIVOS_ESTADO]
    except OSError:
        return []
    return [os.path.join(directorio, n) for n in nombres]


def _dentro(ruta: str, raiz: str) -> bool:
    """Contención léxica (sin seguir enlaces): la ruta tiene que colgar de la raíz dada."""
    if not isinstance(ruta, str) or not isinstance(raiz, str):
        return False
    ruta, raiz = os.path.abspath(ruta), os.path.abspath(raiz)
    try:
        return os.path.commonpath([ruta, raiz]) == raiz
    except ValueError:
        return False


def _sin_enlaces_bajo(ruta: str, raiz: str) -> bool:
    """Ni la raíz ni ningún componente entre la raíz y la ruta son enlaces simbólicos."""
    if os.path.islink(raiz):
        return False
    actual = raiz
    for parte in os.path.relpath(os.path.abspath(ruta), os.path.abspath(raiz)).split(os.sep):
        if parte == ".":
            continue
        actual = os.path.join(actual, parte)
        if os.path.islink(actual):
            return False
    return True


def _ruta_de_permisos_admitida(ruta) -> bool:
    """Permisos solo dentro del estado compartido o de las firmas del HOME (0700), y nunca a través de un enlace."""
    if not isinstance(ruta, str):
        return False
    for raiz in (rutas.ESTADO, rutas.carpeta_firmas()):
        if _dentro(ruta, raiz):
            if raiz == rutas.carpeta_firmas():
                try:
                    rutas.asegurar_firmas(crear=False, corregir_modo=False)
                except OSError:
                    return False
            return _sin_enlaces_bajo(ruta, raiz)
    return False


def _instancia(codigo: str, clave: str, datos: dict, objetivo: dict, *, causa=None, reparable=True,
               motivo=None, titulo: str | None = None) -> dict:
    base = ficha(codigo)
    if titulo:
        base = {**base, "titulo": titulo}
    ident = id_instancia(codigo, clave)
    rep = REPARACIONES[codigo]
    es_reparable = bool(reparable and rep["accion"])
    instancia = {
        "id": ident,
        "codigo": codigo,
        "titulo": base["titulo"],
        "severidad": base["severidad"],
        "detectado": True,
        "datos": datos,
        "causa_probable": _limpio(causa or base["causa"]),
        "reparable": es_reparable,
        "motivo_no_reparable": None if es_reparable else _limpio(motivo or "no hay una reparación segura"),
        "reparacion": {"accion": rep["accion"], "resumen": _texto_reparacion(codigo, "resumen", "arreglo"),
                       "descarga": rep["descarga"] is not None}
        if es_reparable else None,
        "objetivo": objetivo,
        "huella": _huella({"codigo": codigo, "objetivo": objetivo}),
    }
    instancia["aviso"] = {
        "texto": _limpio(f"{base['titulo']}: {datos.get('resumen') or instancia['causa_probable']}", 280),
        "severidad": "error" if base["severidad"] == "error" else "aviso",
        "origen": "asistente",
        "accion": accion_arreglar(codigo, clave),
    }
    return instancia


# ── Detección ─────────────────────────────────────────────────────────────────────────────────────────────
def _fila_descarga(e: Entorno, tid: str) -> dict:
    for t in e.descargas():
        if isinstance(t, dict) and t.get("id") == tid:
            return t
    return {}


def _resumen_descarga(t: dict) -> str:
    r = t.get("resumen") if isinstance(t.get("resumen"), dict) else {}
    partes = [str(r.get(k) or "").strip() for k in ("nombre", "archivo", "repo", "modelo")]
    return " · ".join(p for p in partes if p)[:200] or "una descarga"


def _detectar_descargas(e: Entorno, ahora: float) -> list[dict]:
    salida = []
    for t in e.descargas():
        if not isinstance(t, dict):
            continue
        tid = t.get("id")
        if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
            continue
        estado = str(t.get("estado") or "")
        actualizado = _numero(t.get("actualizado")) or 0.0
        edad = max(0.0, ahora - actualizado)
        datos = {
            "id": tid, "estado": estado, "resumen": _resumen_descarga(t),
            "mensaje": _limpio(t.get("mensaje")), "bytes_hechos": _entero(t.get("bytes_hechos")),
            "bytes_total": _entero(t.get("bytes_total")), "actualizado": actualizado,
            "origen": (t.get("entrada") or {}).get("origen") if isinstance(t.get("entrada"), dict) else None,
        }
        objetivo = {"tipo": "descarga", "id": tid}
        # reloj: un fallo se sigue enseñando
        if estado == "fallo" and edad <= VENTANA_FALLO_S:
            salida.append(_instancia("descarga_fallida", f"descarga-{tid}", datos, objetivo))
        # reloj: sin saber cuánto lleva no se da por atascada
        elif estado in ("descargando", "verificando") and edad > UMBRAL_ATASCO_S:
            datos["sin_avance_s"] = int(edad)
            salida.append(_instancia("descarga_atascada", f"descarga-{tid}", datos, objetivo))
    return salida


def _corriendo(agente: dict, e: Entorno) -> bool:
    pid = agente.get("pid")
    return agente.get("estado") == "running" and isinstance(pid, int) and e.vivo(pid)


def _motor_de(spec: dict) -> str | None:
    motor = spec.get("motor_elegido") or spec.get("motor")
    return motor if isinstance(motor, str) and motor and motor != "externo" else None


def _detectar_dependencias(e: Entorno, ahora: float) -> list[dict]:
    """Una avería por motor, con los modelos que lo usan: se arregla una vez para todos."""
    catalogo, registro = e.catalogo() or {}, e.registro_motores() or {}
    por_motor: dict[str, dict] = {}
    for ident in sorted(catalogo)[:200]:
        spec = catalogo.get(ident) or {}
        motor = _motor_de(spec)
        if motor not in registro:
            continue
        vista = por_motor.setdefault(motor, {"modelos": [], "pieza": None, "en_uso": False,
                                             "ausente": not e.motor_instalado(motor)})
        vista["modelos"].append(str(spec.get("nombre") or ident))
        if not vista["ausente"]:
            etiqueta = spec.get("servicio")
            if _corriendo(e.agente(etiqueta), e):
                vista["en_uso"] = True
            else:
                vista["pieza"] = vista["pieza"] or averias_motor.pieza_ausente(e.registro_motor(motor, etiqueta))
    for motor in e.motores_borrados():   # los del Estudio no los nombra ningún modelo del catálogo
        por_motor.setdefault(motor, {"modelos": [], "pieza": None, "en_uso": False, "ausente": True})
    salida = []
    for motor, vista in por_motor.items():
        reinstalable = e.motor_reinstalable(motor)
        if not vista["pieza"] and not (vista["ausente"] and reinstalable):
            continue   # un motor que falta y Brida no instala es `modelo_incompatible`
        nombre = str(registro[motor].get("nombre") or motor)
        modelos = ", ".join(vista["modelos"][:3]) + (" …" if len(vista["modelos"]) > 3 else "")
        causa = (idioma.texto("averia_pieza_ausente", motor=nombre, pieza=vista["pieza"], modelos=modelos)
                 if vista["pieza"] else averias_motor.causa_borrado(motor) if not vista["modelos"] else idioma.texto("averia_motor_ausente", motor=nombre, modelos=modelos))
        motivo = (idioma.texto("averia_motor_en_uso", motor=nombre) if vista["en_uso"] else
                  None if reinstalable else motores.motivo_no_instalable(motor) or idioma.texto("averia_sin_disco"))
        datos = {"motor": motor, "nombre": nombre, "modelos": vista["modelos"][:20], "pieza": vista["pieza"],
                 "instalacion_previa": e.instalacion(motor).get("id"), "resumen": causa}
        salida.append(_instancia("dependencia_faltante", motor, datos, {"tipo": "runtime", "motor": motor},
                                 causa=causa, reparable=motivo is None, motivo=motivo,
                                 titulo=None if vista["pieza"] else idioma.texto("averia_motor_borrado_titulo")))
    return salida


def _causa_de_puerto(e: Entorno, spec: dict, corriendo: bool, datos: dict, objetivo: dict) -> dict | None:
    """El puerto lo tiene otro proceso, o el servicio está en otro: lo que explica que el modelo no responda."""
    ident, puerto, pid = objetivo["modelo"], objetivo["puerto"], datos["pid"] if corriendo else None
    modelo = str(spec.get("nombre") or ident)
    if ajeno := e.ocupante(puerto, pid):
        programa = _limpio(e.programa(ajeno), 80) or idioma.texto("averia_otro_programa")
        causa = idioma.texto("averia_puerto_ajeno", modelo=modelo, puerto=puerto, programa=programa, pid=ajeno)
        return _instancia("puerto_ocupado", ident, {**datos, "nombre": modelo, "ocupante": {"pid": ajeno, "programa": programa},
                                                   "resumen": causa}, objetivo, causa=causa)
    real = e.puerto_real(pid, puerto) if corriendo else None
    if real and e.salud(real) is not None:
        causa = idioma.texto("averia_puerto_distinto", modelo=modelo, puerto=puerto, real=real)
        return _instancia("endpoint_equivocado", ident, {**datos, "nombre": modelo, "puerto_real": real, "resumen": causa},
                          {**objetivo, "puerto_real": real}, causa=causa)
    return None


def _detectar_motores(e: Entorno, ahora: float) -> list[dict]:
    salida = []
    catalogo, registro = e.catalogo() or {}, e.registro_motores() or {}
    for ident in sorted(catalogo)[:200]:
        spec = catalogo.get(ident) or {}
        etiqueta, puerto = spec.get("servicio"), spec.get("puerto")
        if not isinstance(etiqueta, str) or not RE_ETIQUETA.fullmatch(etiqueta) or not isinstance(puerto, int):
            continue
        agente = e.agente(etiqueta)
        if not agente.get("cargado"):
            continue
        corriendo = _corriendo(agente, e)
        datos = {"modelo": ident, "etiqueta": etiqueta, "puerto": puerto, "pid": agente.get("pid"),
                 "estado_launchd": agente.get("estado"), "ultimo_codigo": agente.get("ultimo_codigo"),
                 "veces": agente.get("runs"), "resumen": f"{idioma_frases.dicho(spec.get('nombre') or ident)} ({etiqueta})"}
        objetivo = {"tipo": "servicio", "modelo": ident, "etiqueta": etiqueta, "puerto": puerto}
        if corriendo and e.salud(puerto) is not None:
            continue
        if concreta := _causa_de_puerto(e, spec, corriendo, datos, objetivo):
            salida.append(concreta)
            continue
        if corriendo:
            salida.append(_instancia("motor_colgado", ident, datos, objetivo))
            continue
        motor = _motor_de(spec)
        if motor in registro and averias_motor.pieza_ausente(e.registro_motor(motor, etiqueta)):
            continue   # es `dependencia_faltante`
        if isinstance(agente.get("ultimo_codigo"), int) and agente["ultimo_codigo"] != 0:
            salida.append(_instancia("motor_caido", ident, datos, objetivo,
                                     causa="el servicio salió con código "
                                           f"{agente['ultimo_codigo']} y launchd no lo ha relanzado"))
        elif agente.get("estado") == "running" and not corriendo:
            salida.append(_instancia("motor_caido", ident, datos, objetivo,
                                     causa="launchd cree que el servicio está en marcha pero su proceso ya no existe"))
    return salida


def _mcode() -> str:
    """La etiqueta con la que launchd conoce al gestor de motores en este Mac."""
    return rutas.etiqueta_servicio("mcode-servidor")


def _detectar_mcode(e: Entorno, ahora: float) -> list[dict]:
    if not e.plist_existe(_mcode()):
        return []
    agente = e.agente(_mcode())
    corriendo = agente.get("estado") == "running" and isinstance(agente.get("pid"), int) \
        and e.vivo(agente.get("pid"))
    if corriendo or rutas.hay_parada_deliberada(_mcode()) or averias_motor.gestor_por_su_cuenta():
        return []
    datos = {"etiqueta": _mcode(), "cargado": bool(agente.get("cargado")), "estado_launchd": agente.get("estado"),
             "pid": agente.get("pid"), "ultimo_codigo": agente.get("ultimo_codigo"), "veces": agente.get("runs")}
    puertos = averias_motor.puertos_del_gestor()
    for puerto in puertos:   # al abrirse se muda a otro; si sigue parado, es que no había ninguno libre
        if ajeno := e.ocupante(puerto):
            programa = _limpio(e.programa(ajeno), 80) or idioma.texto("averia_otro_programa")
            if puerto in puertos[1:] and programa in averias_motor.MOTORES_DEL_GESTOR:
                continue
            causa = idioma.texto("averia_gestor_puerto", puerto=puerto, programa=programa, pid=ajeno)
            return [_instancia("mcode_parado", "servidor", {**datos, "puerto": puerto, "resumen": causa,
                                                            "ocupante": {"pid": ajeno, "programa": programa}},
                               {"tipo": "mcode", "etiqueta": _mcode()}, causa=causa,
                               titulo=idioma.texto("averia_gestor_puerto_titulo"))]
    return [_instancia("mcode_parado", "servidor", {**datos, "resumen": "el gestor mcode-servidor"}, {"tipo": "mcode", "etiqueta": _mcode()},
                       causa=idioma.texto("averia_gestor_parado"))]


def _liberables(e: Entorno) -> list[dict]:
    """Modelos cargados y OCIOSOS, de mayor a menor: lo único que la reparación puede liberar."""
    menu = e.menu() or {}
    salida = []
    for m in menu.get("modelos") or []:
        if not isinstance(m, dict) or not m.get("activo") or m.get("trabajando") or m.get("usuarios"):
            continue
        gib = _numero(m.get("ram_gib"))
        if gib is None or gib <= 0:
            continue
        salida.append({"id": m.get("id"), "gib": round(gib, 2), "contexto": m.get("contexto")})
    salida.sort(key=lambda x: -x["gib"])
    return [x for x in salida if isinstance(x.get("id"), str)]


def _detectar_memoria(e: Entorno, ahora: float) -> list[dict]:
    liberables = _liberables(e)
    salida = []
    for t in e.trabajos():
        if not isinstance(t, dict) or t.get("tipo") != "generar":
            continue
        estado = str(t.get("estado") or "")
        if estado not in ("fallido", "completado"):
            continue
        actualizado = _numero(t.get("actualizado")) or _numero(t.get("creado")) or 0.0
        # reloj: un fallo se sigue enseñando
        if max(0.0, ahora - actualizado) > VENTANA_FALLO_S:
            continue
        meta = t.get("meta") if isinstance(t.get("meta"), dict) else {}
        texto = json.dumps({"mensaje": t.get("mensaje"), "error": meta.get("error"),
                            "aplazado": meta.get("aplazado")}, ensure_ascii=False).lower()
        if not any(pista in texto for pista in ("memoria", "no se desplazó", "no cabe", "presión")):
            continue
        receta = meta.get("receta") if isinstance(meta.get("receta"), dict) else {}
        modelo = (receta.get("modelo") or {}).get("id") if isinstance(receta.get("modelo"), dict) else None
        jid = t.get("id")
        if not isinstance(jid, str) or not RE_ID.fullmatch(jid):
            continue
        error, aplazado = (meta.get(c) if isinstance(meta.get(c), dict) else {} for c in ("error", "aplazado"))
        motivo = error.get("mensaje") or t.get("mensaje") or aplazado.get("motivo")
        necesita = None
        try:
            from . import generar
            necesita = round(generar.necesidad_bytes(receta) / 1024 ** 3, 2)
        except Exception:   # noqa: BLE001 — sin receta completa no se inventa la necesidad
            necesita = None
        datos = {"job_id": jid, "modelo": _limpio(modelo, 120), "estado": estado,
                 "motivo": _limpio(motivo, 240), "necesita_gib": necesita,
                 "liberables": [x["id"] for x in liberables[:5]], "resumen": f"la generación {jid} ({modelo})"}
        reparable = bool(liberables)
        objetivo = {"tipo": "memoria", "job_id": jid,
                    "liberar": liberables[0]["id"] if liberables else None}
        salida.append(_instancia(
            "generacion_memoria", jid, datos, objetivo, reparable=reparable,
            motivo=None if reparable else
            "no hay ningún modelo cargado y ocioso que liberar; cierra una conversación o espera a que termine"))
    return salida


def _vivo_registro(registro: dict, e: Entorno) -> bool:
    pid = registro.get("pid")
    if not isinstance(pid, int) or not e.vivo(pid):
        return False
    if registro.get("inicio") is not None and e.inicio(pid) != registro.get("inicio"):
        return False
    return e.escucha(registro.get("puerto"))


def _detectar_voz(e: Entorno, ahora: float) -> list[dict]:
    registro = e.registro("voz-servicio.json")
    if not isinstance(registro, dict) or not registro or registro.get("banco") or _vivo_registro(registro, e):
        return []   # el banco de voces arranca y para el suyo: relanzarlo no devuelve nada a la persona
    tts = registro.get("tts") if isinstance(registro.get("tts"), dict) else {}
    modo = "tiempo_real" if registro.get("dictado") else "tts"
    reparable = e.motor_instalado("mlx-audio")
    datos = {"pid": registro.get("pid"), "puerto": registro.get("puerto"), "modelo": _limpio(registro.get("modelo"), 120),
             "modelo_tts": _limpio(tts.get("alias"), 120), "tiempo_real": bool(registro.get("dictado")),
             "arrancado": _limpio(registro.get("arrancado"), 40), "modo": modo,
             "resumen": "el servicio de voz"}
    return [_instancia("voz_caida", "servicio", datos, {"tipo": "voz", "modo": modo}, reparable=reparable,
                       motivo=None if reparable else "mlx-audio no está instalado: instálalo antes de relanzar la voz")]


def _referencia_haru(e: Entorno):
    carpeta = os.path.join(e.raiz_generaciones(), ".haru")
    try:
        nombres = sorted(n for n in os.listdir(carpeta) if n.startswith("referencia") and "." in n)
    except OSError:
        return None
    for nombre in nombres:
        ruta = os.path.join(carpeta, nombre)
        if os.path.isfile(ruta) and not os.path.islink(ruta):
            return ruta
    return None


def _detectar_haru(e: Entorno, ahora: float) -> list[dict]:
    registro = e.registro("haru-servicio.json")
    if not isinstance(registro, dict) or not registro or _vivo_registro(registro, e):
        return []
    referencia = _referencia_haru(e)
    consentimiento = registro.get("consentimiento")
    # Fish ocupa más de 60 GB: volver a cargarlo es cosa de quien conversa, no de una reparación.
    es_haru = registro.get("conversador", "haru") == "haru"
    reparable = es_haru and bool(referencia) and consentimiento in ("propia", "autorizada") \
        and e.motor_instalado("haru-mlx")
    motivo = ("la conversación era con Fish Realtime: vuelve a iniciarla desde Voz" if not es_haru
              else "falta la copia privada de la referencia: vuelve a abrir la conversación de Haru" if not referencia
              else "haru-mlx no está instalado" if not e.motor_instalado("haru-mlx")
              else "el consentimiento guardado no permite relanzar la voz")
    datos = {"pid": registro.get("pid"), "puerto": registro.get("puerto"), "modelo": _limpio(registro.get("modelo"), 120),
             "consentimiento": _limpio(consentimiento, 20), "referencia": referencia,
             "arrancado": _limpio(registro.get("arrancado"), 40), "resumen": "el servicio de Haru"}
    return [_instancia("haru_caido", "servicio", datos,
                       {"tipo": "haru", "referencia": referencia, "consentimiento": consentimiento},
                       reparable=reparable, motivo=None if reparable else motivo)]


def _detectar_nvme(e: Entorno, ahora: float) -> list[dict]:
    """Diagnóstico del almacenamiento de datos con la identidad, no con la ficha caducada.

    Con la biblioteca configurada `verificada` (o el disco del Mac, `local`) no hay nada que diagnosticar: ya no se
    propone «el almacenamiento de datos no está montado» por ver un montaje en la ruta. Solo salen instancias cuando
    la confianza no sirve para escribir, y cada una dice el motivo real: `conflicto` (otro volumen en el punto de
    montaje), `desconectado` (no está montado) o `colgado` (la sonda no respondió en plazo). El montaje por UUID solo
    se ofrece cuando el identificador declarado es un UUID local: un volumen de red no se monta con `diskutil mount`.
    """
    from . import almacenamiento_config
    identidad = e.identidad_volumen()
    confianza = identidad.get("confianza")
    if confianza in almacenamiento_config.CONFIANZAS_CONFIABLES:
        return []
    punto = identidad.get("punto")
    uuid_ = e.identificador_volumen()
    motivo_por_confianza = {
        almacenamiento_config.CONFLICTO: "hay otro volumen en la ruta del almacenamiento de datos: no se desmonta "
                                          "solo, revisa los volúmenes conectados",
        almacenamiento_config.COLGADO: "el volumen del almacenamiento de datos no responde; comprueba la conexión",
        almacenamiento_config.DESCONECTADO: "el volumen del almacenamiento de datos no está montado",
    }
    motivo = identidad.get("motivo") or motivo_por_confianza.get(confianza, "el almacenamiento de datos no es "
                                                                            "confiable")
    reparable = (confianza == almacenamiento_config.DESCONECTADO and isinstance(uuid_, str)
                 and bool(RE_UUID.fullmatch(uuid_)))
    datos = {"punto": punto, "uuid": uuid_, "confianza": confianza, "declarado": identidad.get("declarado"),
             "tipo": identidad.get("tipo"), "volumen": identidad.get("volumen"),
             "resumen": f"el almacenamiento de datos ({confianza})"}
    return [_instancia("nvme_no_montado", "volumen", datos,
                       {"tipo": "volumen", "uuid": uuid_, "punto": punto},
                       reparable=reparable,
                       motivo=None if reparable else f"{motivo}. No hay una reparación segura automática")]


def _detectar_cache(e: Entorno, ahora: float) -> list[dict]:
    salida = []
    candidatos = [(e.ruta_estado(n), "estado", e.raiz_estado()) for n in ARCHIVOS_ESTADO]
    candidatos += [(r, "plan", e.raiz_estado()) for r in e.planes_json()]
    candidatos += [(r, "trabajo", e.raiz_estado()) for r in e.trabajos_json()]
    for ruta, clase, raiz in candidatos[:MAX_ARCHIVOS_ESTADO]:
        estado = e.json_crudo(ruta)
        if estado.get("estado") != "roto":
            continue
        datos = {"clase": clase, "ruta": ruta, "nombre": os.path.basename(ruta),
                 "resumen": f"{clase} ilegible: {os.path.basename(ruta)}"}
        salida.append(_instancia("cache_corrupta", _clave_ruta(ruta), datos,
                                 {"tipo": "cache", "clase": clase, "ruta": ruta, "raiz": raiz}))
    for roto in e.hf_rotos()[:MAX_CACHE_ROTOS]:
        ruta = roto.get("ruta")
        if not isinstance(ruta, str):
            continue
        datos = {"clase": "hf", "tipo_roto": roto.get("tipo"), "ruta": ruta, "nombre": os.path.basename(ruta),
                 "resumen": f"caché de HF: {roto.get('tipo')} en {os.path.basename(ruta)}"}
        salida.append(_instancia("cache_corrupta", _clave_ruta(ruta), datos,
                                 {"tipo": "cache", "clase": "hf", "ruta": ruta, "raiz": roto.get("raiz")}))
    return salida


def _detectar_permisos(e: Entorno, ahora: float) -> list[dict]:
    salida = []
    raiz = e.raiz_estado()
    modo = e.modo(raiz)
    if isinstance(modo, int) and (modo & 0o077) and not e.es_enlace(raiz):
        datos = {"tipo": "carpeta", "ruta": raiz, "modo_actual": modo, "modo_esperado": 0o700,
                 "modo_actual_texto": oct(modo), "resumen": "la carpeta de estado"}
        salida.append(_instancia("permisos", _clave_ruta(raiz), datos,
                                 {"tipo": "permisos", "ruta": raiz, "modo_actual": modo, "modo_esperado": 0o700}))
    # Las firmas viven en el HOME, fuera de la raíz de estado: su carpeta también debe ser 0700.
    firmas = rutas.carpeta_firmas()
    modo_firmas = e.modo(firmas)
    if isinstance(modo_firmas, int) and (modo_firmas & 0o077) and not e.es_enlace(firmas):
        datos = {"tipo": "carpeta", "ruta": firmas, "modo_actual": modo_firmas, "modo_esperado": 0o700,
                 "modo_actual_texto": oct(modo_firmas), "resumen": "la carpeta de firmas"}
        salida.append(_instancia("permisos", _clave_ruta(firmas), datos,
                                 {"tipo": "permisos", "ruta": firmas, "modo_actual": modo_firmas, "modo_esperado": 0o700}))
    for nombre in ARCHIVOS_PRIVADOS:
        ruta = e.ruta_estado(nombre)
        modo = e.modo(ruta)
        if not isinstance(modo, int) or e.es_enlace(ruta) or not (modo & 0o077):
            continue
        datos = {"tipo": "archivo", "ruta": ruta, "modo_actual": modo, "modo_esperado": 0o600,
                 "modo_actual_texto": oct(modo), "resumen": nombre}
        salida.append(_instancia("permisos", _clave_ruta(ruta), datos,
                                 {"tipo": "permisos", "ruta": ruta, "modo_actual": modo, "modo_esperado": 0o600}))
    return salida


def _detectar_incompatibles(e: Entorno, ahora: float) -> list[dict]:
    catalogo = e.catalogo() or {}
    registro = e.registro_motores() or {}
    overrides = e.overrides() or {}
    salida = []
    for ident in sorted(catalogo)[:200]:
        spec = catalogo.get(ident) or {}
        motor = _motor_de(spec)
        if motor is None:
            continue
        motores_modelo = sorted((spec.get("motores") or {}).keys())
        if motor not in registro:
            causa = f"el motor «{motor}» no está en el registro del gestor"
        elif not e.motor_instalado(motor):
            if registro[motor].get("desinstalado"):
                continue   # lo quitó la persona: no es una avería, y la ficha del modelo ofrece instalarlo
            if e.motor_reinstalable(motor):
                continue   # es `dependencia_faltante`: se conserva el motor elegido
            causa = f"el motor «{motor}» no está instalado"
        elif motores_modelo and motor not in motores_modelo:
            causa = f"el motor «{motor}» no figura entre los motores del modelo"
        else:
            continue
        instalados = [m for m in motores_modelo if m != motor and m in registro and e.motor_instalado(m)]
        candidatos = e.relevos(ident, spec, [m for m in instalados if prueba_vision.elegible(ident, spec, m)])
        anterior = overrides.get(ident) if isinstance(overrides.get(ident), dict) else None
        reparable = bool(candidatos) and anterior is not None
        motivo = ("el modelo no viene de un override del gestor: instala el motor que le falta"
                  if anterior is None else evidencia_motores.motivo_descarte(ident, spec, instalados[0])
                  or prueba_vision.motivo(instalados[0], prueba_vision.resultado(ident, spec, instalados[0]))
                  if instalados and not candidatos
                  else "no hay otro motor instalado entre los del modelo")
        datos = {"modelo": ident, "motor": motor, "motores": motores_modelo, "candidatos": candidatos,
                 "motivo": causa, "resumen": f"{idioma_frases.dicho(spec.get('nombre') or ident)}: {motor}"}
        salida.append(_instancia(
            "modelo_incompatible", ident, datos,
            {"tipo": "motor", "modelo": ident, "motor_actual": motor,
             "motor_nuevo": candidatos[0] if candidatos else None, "anterior": anterior},
            causa=causa, reparable=reparable, motivo=None if reparable else motivo))
    return salida


def _detectar_corruptos(e: Entorno, ahora: float) -> list[dict]:
    from . import reparacion_pesos
    salida = []
    for ident, archivos in sorted(e.modelos_danados().items()):
        nombres = [os.path.basename(a) for a in archivos]
        motivo = reparacion_pesos.motivo_sin_origen(archivos)
        datos = {"modelo": ident, "archivos": nombres[:20],
                 "resumen": f"{idioma_frases.dicho(reparacion_pesos.nombre(ident))} · {', '.join(nombres[:3])}"}
        salida.append(_instancia("modelo_corrupto", ident, datos, {"tipo": "pesos", "modelo": ident},
                                 reparable=motivo is None, motivo=motivo))
    return salida


def _detectar_acceso(e: Entorno, ahora: float) -> list[dict]:
    if rutas.acceso_rechazado():   # renovar el auxiliar no lo arregla: lo que está mal es la app
        causa = idioma.texto("averia_acceso_app_alterada")
        return [_instancia("acceso_por_renovar", "acceso", {"nombre": "Brida", "resumen": causa}, {"tipo": "auxiliar"},
                           causa=causa, reparable=False, motivo=causa, titulo=idioma.texto("averia_app_alterada_titulo"))]
    motivo = e.acceso_por_renovar()
    if not motivo:
        return []
    return [_instancia("acceso_por_renovar", "acceso", {"nombre": rutas.ACCESO_NOMBRE_APP}, {"tipo": "auxiliar"},
                       causa=idioma.texto(f"averia_acceso_{motivo}"))]


_DETECTORES = {
    "descarga_fallida": _detectar_descargas,
    "descarga_atascada": _detectar_descargas,
    "motor_caido": _detectar_motores,
    "motor_colgado": _detectar_motores,
    "mcode_parado": _detectar_mcode,
    "generacion_memoria": _detectar_memoria,
    "voz_caida": _detectar_voz,
    "haru_caido": _detectar_haru,
    "nvme_no_montado": _detectar_nvme,
    "cache_corrupta": _detectar_cache,
    "permisos": _detectar_permisos,
    "modelo_incompatible": _detectar_incompatibles,
    "modelo_corrupto": _detectar_corruptos,
    "dependencia_faltante": _detectar_dependencias,
    "puerto_ocupado": _detectar_motores,
    "endpoint_equivocado": _detectar_motores,
    "acceso_por_renovar": _detectar_acceso,
}


# ── Planes: qué hace y qué deshace cada reparación ────────────────────────────────────────────────────────
def _paso(accion: str, resumen: str, datos: dict) -> dict:
    return {"accion": accion, "resumen": resumen, "datos": datos}


def _pasos_descarga_fallida(inst: dict, e: Entorno) -> list[dict]:
    tid = inst["objetivo"]["id"]
    return [_paso("descargas.reintentar",
                  "Reintentar la descarga desde su plan y los tramos ya verificados (no borra nada)",
                  {"id": tid})]


def _deshace_descarga_fallida(inst: dict, e: Entorno) -> list[dict]:
    tid = inst["objetivo"]["id"]
    return [_paso("descargas.deshacer_reintento",
                  "Devolver la descarga a «fallo» con su mensaje anterior; los tramos se conservan",
                  {"id": tid, "mensaje_anterior": _limpio(inst["datos"].get("mensaje"), 300)})]


def _pasos_descarga_atascada(inst: dict, e: Entorno) -> list[dict]:
    tid = inst["objetivo"]["id"]
    return [_paso("descargas.destrabar",
                  "Pausar y reanudar la transferencia para que el trabajador retome desde los tramos",
                  {"id": tid})]


def _deshace_descarga_atascada(inst: dict, e: Entorno) -> list[dict]:
    tid = inst["objetivo"]["id"]
    return [_paso("descargas.pausar",
                  "Volver a pausarla; los tramos se conservan (no restaura el estado atascado anterior)",
                  {"id": tid})]


def _pasos_servicio(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("servicio.reiniciar",
                  f"Reiniciar el servicio {o['etiqueta']} con launchctl; el modelo y su configuración "
                  "no cambian",
                  {"etiqueta": o["etiqueta"], "puerto": o["puerto"], "modelo": o["modelo"]})]


def _deshace_servicio(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("servicio.parar",
                  f"Devolver el servicio {o['etiqueta']} al estado anterior: nunca descarga un agente que ya "
                  "estaba cargado; si el bootstrap de la reparación lo cargó, lo descarga; si estaba en marcha "
                  "antes o lo usan los workers, no lo toca",
                  {"etiqueta": o["etiqueta"], "puerto": o["puerto"], "cargado_antes": True,
                   "corriendo_antes": inst["datos"].get("estado_launchd") == "running"})]


def _pasos_mcode(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("mcode.reiniciar",
                  "Relanzar mcode-servidor con launchctl; no toca modelos ni conversaciones",
                  {"etiqueta": _mcode()})]


def _deshace_mcode(inst: dict, e: Entorno) -> list[dict]:
    cargado = bool(inst["datos"].get("cargado"))
    accion = "mcode.parar" if cargado else "mcode.descargar"
    resumen = ("Devolver mcode a su estado anterior: si estaba cargado antes, NUNCA se descarga; si lo usan los "
               "workers, no se toca") if cargado else               "Descargar el LaunchAgent que la reparación cargó (no estaba cargado antes), si no está en uso"
    return [_paso(accion, resumen, {"etiqueta": _mcode(), "cargado_antes": cargado,
                                    "corriendo_antes": inst["datos"].get("estado_launchd") == "running"})]


def _pasos_memoria(inst: dict, e: Entorno) -> list[dict]:
    modelo = inst["objetivo"]["liberar"]
    return [_paso("carga.liberar",
                  f"Liberar el modelo ocioso «{modelo}» (sin usuarios ni peticiones en vuelo) para dejar sitio "
                  "a la generación; no se desplaza a nadie",
                  {"modelo": modelo})]


def _deshace_memoria(inst: dict, e: Entorno) -> list[dict]:
    modelo = inst["objetivo"]["liberar"]
    return [_paso("carga.cargar", f"Volver a cargar «{modelo}» con su contexto configurado",
                  {"modelo": modelo})]


def _pasos_voz(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("voz.iniciar", "Relanzar el servicio de voz con el modo que tenía registrado",
                  {"modo": inst["objetivo"]["modo"]})]


def _deshace_voz(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("voz.parar", "Parar el servicio de voz: vuelve a quedar caído, como antes", {})]


def _pasos_haru(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("haru.iniciar",
                  "Relanzar Haru con la referencia y el consentimiento que ya estaban registrados",
                  {"referencia": o["referencia"], "consentimiento": o["consentimiento"]})]


def _deshace_haru(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("haru.parar", "Parar Haru: vuelve a quedar caído, como antes", {})]


def _pasos_nvme(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("volumen.montar",
                  f"Montar el volumen {o['uuid']} en {o['punto']} con diskutil (sin tocar su contenido)",
                  {"uuid": o["uuid"], "punto": o["punto"]})]


def _deshace_nvme(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("volumen.desmontar", "Desmontar el volumen: vuelve a quedar sin montar, como antes",
                  {"punto": inst["objetivo"]["punto"]})]


def _pasos_cache(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("cache.cuarentena",
                  "Mover el archivo ilegible a la cuarentena del gestor (no se borra; se puede restaurar)",
                  {"ruta": o["ruta"], "raiz": o["raiz"], "clase": o["clase"]})]


def _deshace_cache(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("cache.restaurar", "Devolver el archivo desde la cuarentena a su ruta original",
                  {"ruta": o["ruta"], "raiz": o["raiz"], "clase": o["clase"]})]


def _pasos_permisos(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("permisos.corregir",
                  f"Dejar {o['ruta']} en {oct(o['modo_esperado'])} (antes {oct(o['modo_actual'])})",
                  {"ruta": o["ruta"], "modo_actual": o["modo_actual"], "modo_esperado": o["modo_esperado"]})]


def _deshace_permisos(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("permisos.restaurar", f"Devolver los permisos anteriores ({oct(o['modo_actual'])})",
                  {"ruta": o["ruta"], "modo_actual": o["modo_actual"], "modo_esperado": o["modo_esperado"]})]


def _pasos_motor(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("motor.cambiar",
                  f"Cambiar «{o['modelo']}» de {o['motor_actual']} a {o['motor_nuevo']}: escribe el override y "
                  "sincroniza catálogo y servicios",
                  {"modelo": o["modelo"], "motor_actual": o["motor_actual"],
                   "motor_nuevo": o["motor_nuevo"], "anterior": o["anterior"]})]


def _deshace_motor(inst: dict, e: Entorno) -> list[dict]:
    o = inst["objetivo"]
    return [_paso("motor.restaurar",
                  f"Restaurar el motor anterior de «{o['modelo']}» ({o['motor_actual']})",
                  {"modelo": o["modelo"], "anterior": o["anterior"],
                   "motor_anterior": o["motor_actual"], "motor_nuevo": o["motor_nuevo"]})]


def _pasos_corrupto(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("pesos.reparar",
                  f"Volver a bajar {', '.join(inst['datos']['archivos'])} a una zona aparte, comprobar su huella y solo "
                  "entonces sustituir el archivo dañado; el resto del modelo no se toca",
                  {"modelo": inst["objetivo"]["modelo"]})]


def _deshace_corrupto(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("pesos.cancelar",
                  "Cancelar la reparación si sigue en marcha; el modelo se queda como estaba y lo descargado se conserva",
                  {"modelo": inst["objetivo"]["modelo"]})]


def _pasos_dependencia(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("runtime.reinstalar", idioma.texto("averia_paso_reinstalar", motor=inst["datos"]["nombre"]),
                  {"motor": inst["objetivo"]["motor"]})]


def _deshace_dependencia(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("runtime.cancelar", idioma.texto("averia_deshace_reinstalar"), {"motor": inst["objetivo"]["motor"]})]


def _pasos_puerto(inst: dict, e: Entorno) -> list[dict]:
    o, modelo = inst["objetivo"], inst["datos"]["nombre"]
    return [_paso("puerto.mover", idioma.texto("averia_paso_mover", modelo=modelo, puerto=o["puerto"]),
                  {"modelo": o["modelo"]})]


def _pasos_endpoint(inst: dict, e: Entorno) -> list[dict]:
    o, modelo = inst["objetivo"], inst["datos"]["nombre"]
    return [_paso("puerto.corregir", idioma.texto("averia_paso_corregir", modelo=modelo, real=o["puerto_real"]),
                  {"modelo": o["modelo"], "puerto": o["puerto_real"]})]


def _deshace_puerto(inst: dict, e: Entorno) -> list[dict]:
    o, modelo = inst["objetivo"], inst["datos"]["nombre"]
    return [_paso("puerto.restaurar", idioma.texto("averia_deshace_puerto", modelo=modelo, puerto=o["puerto"]),
                  {"modelo": o["modelo"]})]


def _pasos_acceso(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("acceso.renovar", idioma.texto("averia_paso_acceso"), {})]


def _deshace_acceso(inst: dict, e: Entorno) -> list[dict]:
    return [_paso("acceso.restaurar", idioma.texto("averia_deshace_acceso"), {})]


def _lo_que_baja(que: str, bytes_: int | None, *, estimado: bool = False) -> dict:
    """`tamano` se lee tal cual en la aprobación: si es una estimación lleva «≈», y si nadie lo sabe se dice."""
    if not bytes_:
        return {"que": que, "bytes": None, "tamano": idioma.texto("averia_tamano_desconocido")}
    cifra = cantidades.disco(bytes_, idioma.resolver())
    return {"que": que, "bytes": bytes_, "tamano": f"≈ {cifra}" if estimado else cifra}


def _descarga_pendiente(inst: dict, e: Entorno) -> dict:
    d = inst["datos"]
    falta = d["bytes_total"] - (d["bytes_hechos"] or 0) if d["bytes_total"] else None
    return _lo_que_baja(d["resumen"], falta)


def _descarga_pesos(inst: dict, e: Entorno) -> dict:
    return _lo_que_baja(inst["datos"]["resumen"], e.bytes_danados(inst["objetivo"]["modelo"]))


def _descarga_motor(inst: dict, e: Entorno) -> dict:
    return _lo_que_baja(inst["datos"]["nombre"], e.bytes_motor(inst["objetivo"]["motor"]), estimado=True)


# `descarga` dice qué traería de Internet y cuánto ocupa; `None`, que la reparación no sale del Mac.
# `solo_la_persona`: el Asistente no la hace por su cuenta, aunque no salga del Mac, porque cambia un permiso que ella dio.
# Sin `resumen`, el texto es el de `idioma` (`averia_<código>_arreglo`). El de la comprobación es siempre `averia_<código>_comprueba`.
REPARACIONES = {
    "descarga_fallida": {
        "accion": "descargas.reintentar", "descarga": _descarga_pendiente,
        "resumen": "Reintentar la descarga desde sus tramos guardados",
        "pasos": _pasos_descarga_fallida, "deshace": _deshace_descarga_fallida,
    },
    "descarga_atascada": {
        "accion": "descargas.destrabar", "descarga": _descarga_pendiente,
        "resumen": "Pausar y reanudar la transferencia atascada",
        "pasos": _pasos_descarga_atascada, "deshace": _deshace_descarga_atascada,
    },
    "motor_caido": {
        "accion": "servicio.reiniciar", "descarga": None,
        "resumen": "Relanzar el servicio del modelo con launchctl",
        "pasos": _pasos_servicio, "deshace": _deshace_servicio,
    },
    "motor_colgado": {
        "accion": "servicio.reiniciar", "descarga": None,
        "resumen": "Reiniciar el servicio del modelo colgado",
        "pasos": _pasos_servicio, "deshace": _deshace_servicio,
    },
    "mcode_parado": {
        "accion": "mcode.reiniciar", "descarga": None,
        "resumen": "Relanzar mcode-servidor",
        "pasos": _pasos_mcode, "deshace": _deshace_mcode,
    },
    "generacion_memoria": {
        "accion": "carga.liberar", "descarga": None,
        "resumen": "Liberar un modelo ocioso para dejar sitio",
        "pasos": _pasos_memoria, "deshace": _deshace_memoria,
    },
    "voz_caida": {
        "accion": "voz.iniciar", "descarga": None,
        "resumen": "Relanzar el servicio de voz",
        "pasos": _pasos_voz, "deshace": _deshace_voz,
    },
    "haru_caido": {
        "accion": "haru.iniciar", "descarga": None,
        "resumen": "Relanzar Haru con su referencia privada",
        "pasos": _pasos_haru, "deshace": _deshace_haru,
    },
    "nvme_no_montado": {
        "accion": "volumen.montar", "descarga": None,
        "resumen": "Montar el volumen de datos por su UUID",
        "pasos": _pasos_nvme, "deshace": _deshace_nvme,
    },
    "cache_corrupta": {
        "accion": "cache.cuarentena", "descarga": None,
        "resumen": "Poner en cuarentena el archivo ilegible",
        "pasos": _pasos_cache, "deshace": _deshace_cache,
    },
    "permisos": {
        "accion": "permisos.corregir", "descarga": None,
        "resumen": "Ajustar los permisos del estado",
        "pasos": _pasos_permisos, "deshace": _deshace_permisos,
    },
    "modelo_incompatible": {
        "accion": "motor.cambiar", "descarga": None,
        "resumen": "Cambiar el modelo al motor compatible ya instalado",
        "pasos": _pasos_motor, "deshace": _deshace_motor,
    },
    "modelo_corrupto": {
        "accion": "pesos.reparar", "descarga": _descarga_pesos, "pasos": _pasos_corrupto, "deshace": _deshace_corrupto,
    },
    "dependencia_faltante": {
        "accion": "runtime.reinstalar", "descarga": _descarga_motor, "pasos": _pasos_dependencia, "deshace": _deshace_dependencia,
    },
    "puerto_ocupado": {"accion": "puerto.mover", "descarga": None, "pasos": _pasos_puerto,
                       "deshace": _deshace_puerto},
    "endpoint_equivocado": {"accion": "puerto.corregir", "descarga": None, "pasos": _pasos_endpoint,
                       "deshace": _deshace_puerto},
    "acceso_por_renovar": {"accion": "acceso.renovar", "descarga": None, "pasos": _pasos_acceso, "deshace": _deshace_acceso,
                              "solo_la_persona": True},
}


# ── Comprobación posterior (y de la vuelta atrás) ────────────────────────────────────────────────────────
def _esperar(comprobar, plazo_s: float, e: Entorno) -> dict:
    limite = time.monotonic() + max(0.0, float(plazo_s))
    dormir = getattr(e, "dormir", time.sleep)
    while True:
        resultado = comprobar()
        if not isinstance(resultado, dict):
            resultado = {"ok": False, "detalle": "comprobación no válida"}
        if resultado.get("ok") or resultado.get("definitivo") or time.monotonic() >= limite:
            return resultado
        dormir(1.0)


def _ver_descarga_fallida(inst: dict, e: Entorno, deshacer: bool) -> dict:
    fila = _fila_descarga(e, inst["objetivo"]["id"])
    estado = fila.get("estado")
    if deshacer:
        return {"ok": estado in ("cancelado", "pausada", "fallo"), "detalle": idioma.texto("visto_descarga", estado=estado)}
    avance = _numero(fila.get("actualizado")) or 0.0
    ok = bool(fila) and estado != "fallo" and avance > (inst["datos"].get("actualizado") or 0.0)
    return {"ok": ok, "detalle": idioma.texto("visto_descarga_avanza" if ok else "visto_descarga_quieta", estado=estado)}


def _ver_descarga_atascada(inst: dict, e: Entorno, deshacer: bool) -> dict:
    fila = _fila_descarga(e, inst["objetivo"]["id"])
    estado = fila.get("estado")
    if deshacer:
        return {"ok": estado == "pausada", "detalle": idioma.texto("visto_descarga", estado=estado)}
    avance = _numero(fila.get("actualizado")) or 0.0
    ok = bool(fila) and avance > (inst["datos"].get("actualizado") or 0.0)
    return {"ok": ok, "detalle": idioma.texto("visto_descarga_avanza" if ok else "visto_descarga_quieta", estado=estado)}


def _ver_servicio(inst: dict, e: Entorno, deshacer: bool) -> dict:
    etiqueta, puerto = inst["objetivo"]["etiqueta"], inst["objetivo"]["puerto"]

    def comprobar() -> dict:
        agente = e.agente(etiqueta)
        corriendo = agente.get("estado") == "running" and isinstance(agente.get("pid"), int) \
            and e.vivo(agente.get("pid"))
        if deshacer:
            return {"ok": not corriendo, "detalle": idioma.texto("visto_servicio_en_marcha" if corriendo else "visto_servicio_parado")}
        if not corriendo:
            return {"ok": False, "detalle": idioma.texto("visto_servicio_no_arranca")}
        responde = e.salud(puerto) is not None
        return {"ok": responde, "detalle": idioma.texto("visto_servicio_responde" if responde else "visto_servicio_mudo")}

    return _esperar(comprobar, getattr(e, "espera_servicio_s", ESPERA_SERVICIO_S), e)


def _ver_mcode(inst: dict, e: Entorno, deshacer: bool) -> dict:
    etiqueta = inst["objetivo"]["etiqueta"]

    def comprobar() -> dict:
        agente = e.agente(etiqueta)
        corriendo = agente.get("estado") == "running" and isinstance(agente.get("pid"), int) \
            and e.vivo(agente.get("pid"))
        if deshacer:
            return {"ok": not corriendo, "detalle": idioma.texto("visto_gestor_sigue" if corriendo else "visto_gestor_parado")}
        return {"ok": corriendo, "detalle": idioma.texto("visto_gestor_en_marcha" if corriendo else "visto_gestor_no_arranca")}

    return _esperar(comprobar, getattr(e, "espera_servicio_s", ESPERA_SERVICIO_S), e)


def _ver_memoria(inst: dict, e: Entorno, deshacer: bool) -> dict:
    modelo = inst["objetivo"]["liberar"]
    nombre = nombres_modelo.visible(modelo)

    def comprobar() -> dict:
        cargado = bool((e.carga_diagnostico(modelo) or {}).get("cargado"))
        if deshacer:
            return {"ok": cargado, "detalle": idioma.texto("visto_modelo_cargado" if cargado else "visto_modelo_libre", modelo=nombre)}
        return {"ok": not cargado, "detalle": idioma.texto(
            "visto_modelo_sigue_cargado" if cargado else "visto_modelo_libre", modelo=nombre)}

    return _esperar(comprobar, getattr(e, "espera_carga_s", ESPERA_CARGA_S), e)


def _ver_registro_servicio(nombre: str, inst: dict, e: Entorno, deshacer: bool) -> dict:
    def comprobar() -> dict:
        registro = e.registro(nombre)
        activo = isinstance(registro, dict) and bool(registro) and _vivo_registro(registro, e)
        if deshacer:
            return {"ok": not activo, "detalle": idioma.texto("visto_servicio_en_marcha" if activo else "visto_servicio_parado")}
        return {"ok": activo, "detalle": idioma.texto("visto_servicio_responde" if activo else "visto_servicio_no_arranca")}

    return _esperar(comprobar, getattr(e, "espera_servicio_s", ESPERA_SERVICIO_S), e)


def _ver_voz(inst: dict, e: Entorno, deshacer: bool) -> dict:
    return _ver_registro_servicio("voz-servicio.json", inst, e, deshacer)


def _ver_haru(inst: dict, e: Entorno, deshacer: bool) -> dict:
    return _ver_registro_servicio("haru-servicio.json", inst, e, deshacer)


def _ver_nvme(inst: dict, e: Entorno, deshacer: bool) -> dict:
    montado = bool(e.nvme_montado())
    if deshacer:
        return {"ok": not montado, "detalle": idioma.texto("visto_disco_conectado" if montado else "visto_disco_expulsado")}
    return {"ok": montado, "detalle": idioma.texto("visto_disco_conectado" if montado else "visto_disco_sin_conectar")}


def _ver_cache(inst: dict, e: Entorno, deshacer: bool) -> dict:
    o = inst["objetivo"]
    ruta = o["ruta"]
    if o.get("clase") == "hf":
        roto = any(isinstance(x, dict) and x.get("ruta") == ruta for x in e.hf_rotos())
    else:
        roto = e.json_crudo(ruta).get("estado") == "roto"
    if deshacer:
        return {"ok": roto, "detalle": idioma.texto("visto_archivo_como_antes" if roto else "visto_archivo_no_vuelve")}
    return {"ok": not roto, "detalle": idioma.texto("visto_archivo_ilegible" if roto else "visto_archivo_se_lee")}


def _ver_permisos(inst: dict, e: Entorno, deshacer: bool) -> dict:
    o = inst["objetivo"]
    esperado = o["modo_actual"] if deshacer else o["modo_esperado"]
    actual = e.modo(o["ruta"])
    if not isinstance(actual, int):
        return {"ok": False, "detalle": idioma.texto("visto_sin_permisos")}
    return {"ok": actual == esperado, "detalle": idioma.texto(
        "visto_permisos_bien" if actual == esperado else "visto_permisos_mal", actual=f"{actual:o}", esperado=f"{esperado:o}")}


def _ver_motor(inst: dict, e: Entorno, deshacer: bool) -> dict:
    o = inst["objetivo"]
    overrides = e.overrides()
    entrada = overrides.get(o["modelo"]) if isinstance(overrides, dict) else None
    motor = entrada.get("motor_elegido") if isinstance(entrada, dict) else None
    esperado = o["motor_actual"] if deshacer else o["motor_nuevo"]
    def nombre(ident: str | None) -> str:
        return averias_motor.nombre_motor(ident) if ident else idioma.texto("visto_sin_motor")

    return {"ok": motor == esperado, "detalle": idioma.texto(
        "visto_motor" if motor == esperado else "visto_motor_otro", motor=nombre(motor), esperado=nombre(esperado))}


def _ver_corrupto(inst: dict, e: Entorno, deshacer: bool) -> dict:
    """La descarga puede durar horas: basta con que esté en marcha. Si se aplaza o falla, se dice el motivo."""
    from . import reparacion_pesos
    ident = inst["objetivo"]["modelo"]
    modelo = reparacion_pesos.nombre(ident)

    def comprobar() -> dict:
        r = e.reparacion_pesos(ident)
        if deshacer:
            return {"ok": not r.get("activo"), "detalle": idioma.texto(
                "reparacion_en_marcha", modelo=modelo) if r.get("activo") else idioma.texto("reparacion_cancelada")}
        if r.get("activo"):
            return {"ok": bool(r.get("hechos")), "en_marcha": True,
                    "detalle": idioma.texto("reparacion_en_marcha", modelo=modelo)}
        if r.get("motivo") or ident in e.modelos_danados():
            return {"ok": False, "definitivo": True,
                    "detalle": r.get("motivo") or idioma.texto("reparacion_interrumpida")}
        return {"ok": True, "detalle": idioma.texto("reparacion_hecha", modelo=modelo)}

    visto = _esperar(comprobar, getattr(e, "espera_servicio_s", ESPERA_SERVICIO_S), e)
    return {"ok": visto["ok"] or bool(visto.get("en_marcha")), "detalle": visto["detalle"]}


def _ver_dependencia(inst: dict, e: Entorno, deshacer: bool) -> dict:
    """Instalar tarda minutos: basta con que esté en marcha. Si no llega a empezar o falla, se dice por qué."""
    motor, nombre = inst["objetivo"]["motor"], inst["datos"]["nombre"]

    def comprobar() -> dict:
        vista = e.instalacion(motor)
        if deshacer:
            return {"ok": not vista.get("activo"), "detalle": idioma.texto(
                "averia_reinstalando" if vista.get("activo") else "averia_instalacion_terminada", motor=nombre)}
        if vista.get("activo"):
            return {"ok": True, "detalle": idioma.texto("averia_reinstalando", motor=nombre)}
        nueva = vista.get("id") != inst["datos"]["instalacion_previa"]
        if nueva and vista.get("error"):
            return {"ok": False, "definitivo": True, "detalle": vista["error"]}
        return {"ok": nueva and e.motor_instalado(motor), "detalle": idioma.texto(
            "averia_reinstalado" if nueva else "averia_reinstalacion_sin_empezar", motor=nombre)}

    return _esperar(comprobar, getattr(e, "espera_servicio_s", ESPERA_SERVICIO_S), e)


def _ver_puerto(inst: dict, e: Entorno, deshacer: bool) -> dict:
    o = inst["objetivo"]
    actual = ((e.catalogo() or {}).get(o["modelo"]) or {}).get("puerto")
    if deshacer:
        ok = actual == o["puerto"]
    elif "puerto_real" in o:
        ok = actual == o["puerto_real"] and e.salud(actual) is not None
    else:
        ok = isinstance(actual, int) and actual != o["puerto"]
    return {"ok": ok, "detalle": idioma.texto("averia_puerto_actual", puerto=actual)}


def _ver_acceso(inst: dict, e: Entorno, deshacer: bool) -> dict:
    motivo = e.acceso_por_renovar()
    return {"ok": bool(motivo) == deshacer,
            "detalle": idioma.texto(f"averia_acceso_{motivo}" if motivo else "visto_acceso_al_dia")}


VERIFICACIONES = {
    "descarga_fallida": _ver_descarga_fallida,
    "descarga_atascada": _ver_descarga_atascada,
    "motor_caido": _ver_servicio,
    "motor_colgado": _ver_servicio,
    "mcode_parado": _ver_mcode,
    "generacion_memoria": _ver_memoria,
    "voz_caida": _ver_voz,
    "haru_caido": _ver_haru,
    "nvme_no_montado": _ver_nvme,
    "cache_corrupta": _ver_cache,
    "permisos": _ver_permisos,
    "modelo_incompatible": _ver_motor,
    "modelo_corrupto": _ver_corrupto,
    "dependencia_faltante": _ver_dependencia,
    "puerto_ocupado": _ver_puerto,
    "endpoint_equivocado": _ver_puerto,
    "acceso_por_renovar": _ver_acceso,
}


def _verificar(inst: dict, e: Entorno, deshacer: bool) -> dict:
    funcion = VERIFICACIONES.get(inst.get("codigo"))
    if funcion is None:
        return {"ok": False, "detalle": idioma.texto("visto_nada_que_mirar")}
    try:
        return funcion(inst, e, deshacer)
    except Exception:   # noqa: BLE001 — una comprobación rota nunca se cuenta como buena
        return {"ok": False, "detalle": idioma.texto("visto_no_se_pudo")}


# ── Diagnóstico y plan ───────────────────────────────────────────────────────────────────────────────────
def _error(codigo: str, mensaje: str, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": _limpio(mensaje, 300)}, **campos}


def _numerar(pasos: list[dict]) -> list[dict]:
    salida = []
    for numero, paso in enumerate(pasos, 1):
        if not isinstance(paso, dict) or paso.get("accion") not in ACCIONES:
            raise ErrorEntrada("plan", "el plan contiene una operación que no existe en el catálogo")
        datos = paso.get("datos") if isinstance(paso.get("datos"), dict) else {}
        salida.append({"orden": numero, "accion": paso["accion"],
                       "resumen": _limpio(paso.get("resumen")), "datos": datos})
    if len(salida) > MAX_PASOS:
        raise ErrorEntrada("plan", "el plan tiene demasiados pasos")
    return salida


def _publico(inst: dict) -> dict:
    return {k: inst.get(k) for k in ("id", "codigo", "titulo", "severidad", "datos", "causa_probable",
                                     "objetivo", "huella", "aviso")}


def diagnosticar(*, codigo: str | None = None, entorno: Entorno | None = None) -> dict:
    """Catálogo completo o filtrado por código. Solo lee; nunca escribe ni arranca nada."""
    e = entorno or Entorno()
    if codigo is not None and codigo not in DIAGNOSTICOS:
        raise ErrorEntrada("diagnostico", "ese diagnóstico no existe en el catálogo")
    ahora = float(e.ahora())
    instancias: list[dict] = []
    errores: list[dict] = []
    vistas: dict = {}   # varios códigos comparten detector: se mira una vez
    for nombre in DIAGNOSTICOS:
        if codigo is not None and nombre != codigo:
            continue
        try:
            detector = _DETECTORES[nombre]
            if detector not in vistas:
                vistas[detector] = detector(e, ahora)
            detectadas = vistas[detector]
        except Exception:   # noqa: BLE001 — una sonda rota no tumba el catálogo
            errores.append({"codigo": nombre, "mensaje": "no se pudo comprobar"})
            continue
        instancias.extend(i for i in detectadas if i.get("codigo") == nombre)
    orden = {"error": 0, "aviso": 1, "info": 2}
    instancias.sort(key=lambda i: (orden.get(i["severidad"], 9), i["codigo"], i["id"]))
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "capturado": _ahora_iso(ahora),
        "diagnosticos": instancias[:MAX_INSTANCIAS],
        "catalogo": [{"codigo": c, **ficha(c)} for c in DIAGNOSTICOS if codigo is None or c == codigo],
        "errores": errores,
        "error": None,
    }


class _SoloUnModelo:
    """El mismo entorno con el catálogo reducido a un modelo: no se pregunta por los demás servicios."""

    def __init__(self, entorno: Entorno, ident: str):
        self._entorno, self._ident = entorno, ident

    def __getattr__(self, nombre):
        return getattr(self._entorno, nombre)

    def catalogo(self) -> dict:
        return {k: v for k, v in (self._entorno.catalogo() or {}).items() if k == self._ident}


def accion_de_modelo(ident: str, *, entorno: Entorno | None = None) -> str | None:
    """La acción de un clic para un modelo que no arranca, según la causa que se vea ahora; `None` si no hay ninguna."""
    e = _SoloUnModelo(entorno or Entorno(), ident)
    vistas = _detectar_motores(e, e.ahora()) + _detectar_dependencias(e, e.ahora())
    return next((i["aviso"]["accion"] for i in vistas if i["reparable"]), None)


def _buscar_instancia(e: Entorno, ident: str) -> dict | None:
    if not isinstance(ident, str) or not ident:
        raise ErrorEntrada("objetivo", "falta el identificador del diagnóstico")
    if ident in DIAGNOSTICOS:
        detectadas = _DETECTORES[ident](e, e.ahora())
        return next((i for i in detectadas if i.get("codigo") == ident), None)
    if not RE_INSTANCIA.fullmatch(ident):
        raise ErrorEntrada("objetivo", "el identificador del diagnóstico no es válido")
    codigo = ident.split(":", 1)[0]
    if codigo not in DIAGNOSTICOS:
        raise ErrorEntrada("objetivo", "ese diagnóstico no existe en el catálogo")
    detectadas = _DETECTORES[codigo](e, e.ahora())
    return next((i for i in detectadas if i.get("id") == ident and i.get("codigo") == codigo), None)


def plan_reparacion(ident: str, *, descarga: bool | None = None, entorno: Entorno | None = None) -> dict:
    """Prepara el plan reversible de una instancia detectada; no ejecuta nada.

    `descarga` es lo que quien lo pide va a consentir: si la reparación baja algo y no lo sabe, o al revés, no hay
    plan. Sin él, el plan dice en `descarga` lo que bajaría.
    """
    e = entorno or Entorno()
    try:
        inst = _buscar_instancia(e, ident)
    except ErrorEntrada:
        raise
    except Exception:   # noqa: BLE001
        return _error("diagnostico", "no se pudo comprobar ese diagnóstico")
    if inst is None:
        return _error("no_detectado", "ese diagnóstico ya no está presente: vuelve a diagnosticar")
    if not inst["reparable"]:
        return _error("no_reparable", inst["motivo_no_reparable"] or "no hay una reparación segura")
    codigo = inst["codigo"]
    rep = REPARACIONES[codigo]
    if descarga is not None and rep.get("solo_la_persona"):
        return _error("solo_la_persona", idioma.texto("averia_solo_la_persona"))
    try:
        pasos = _numerar(rep["pasos"](inst, e))
        deshace = _numerar(rep["deshace"](inst, e))
    except ErrorEntrada as exc:
        return _error("plan", str(exc))
    if len(pasos) != len(deshace):
        return _error("plan", "el plan no tiene una inversa por paso")
    trae = rep["descarga"](inst, e) if rep["descarga"] else None
    if descarga is not None and descarga != bool(trae):
        return _error("descarga", idioma.texto("averia_descarga_aparte", que=trae["que"], tamano=trae["tamano"])
                      if trae else idioma.texto("averia_sin_descarga"))
    contenido = {
        "version_contrato": VERSION_CONTRATO,
        "tipo": TIPO_PLAN,
        "diagnostico": _publico(inst),
        "pasos": pasos,
        "deshace": deshace,
        "descarga": trae,
        "reversible": True,
        "requiere_confirmacion": True,
        "verificacion": idioma.texto(f"averia_{codigo}_comprueba"),
    }
    try:
        rec = planes.guardar(contenido)
    except Exception:   # noqa: BLE001 — sin almacén de planes no hay confirmación ligada
        return _error("plan", "no se pudo guardar el plan para confirmarlo")
    huella = "sha256:" + str(rec["huella"])
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "preparado",
        "tipo": TIPO_PLAN,
        "plan_id": rec["plan_id"],
        "expira_en": rec["expira_en"],
        "huella": huella,
        "diagnostico": _publico(inst),
        "pasos": pasos,
        "deshace": deshace,
        "descarga": trae,
        "verificacion": contenido["verificacion"],
        "reversible": True,
        "requiere_confirmacion": True,
        "confirmacion": {"requerida": True, "huella": huella, "confirmado": False},
        "error": None,
    }


# ── Operaciones tipadas: el catálogo cerrado que puede ejecutar una reparación ────────────────────────────
def _dominio(etiqueta) -> str | None:
    if not isinstance(etiqueta, str) or not RE_ETIQUETA.fullmatch(etiqueta):
        return None
    return f"gui/{os.getuid()}/{etiqueta}"


def _accion_descargas_reintentar(datos: dict) -> dict:
    from . import descargas
    tid = datos.get("id")
    if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
        return {"ok": False, "detalle": "identificador de descarga no válido"}
    try:
        if impedimento := descargas.impide_reintentar(tid):
            return {"ok": False, "detalle": impedimento, "datos": {"efecto_parcial": False}}
        mensaje = descargas.reintentar(tid)
    except Exception:   # noqa: BLE001 — pudo dejar la fila en marcha antes de fallar
        return {"ok": False, "detalle": "la operación no se pudo completar",
                "datos": {"efecto_parcial": True}}
    if not mensaje:
        return {"ok": False, "detalle": "la descarga no está en «fallo» o ya no existe",
                "datos": {"efecto_parcial": False}}
    return {"ok": True, "detalle": mensaje, "datos": {"efecto_parcial": True}}


def _accion_descargas_deshacer_reintento(datos: dict) -> dict:
    from . import descargas
    tid = datos.get("id")
    if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
        return {"ok": False, "detalle": "identificador de descarga no válido"}
    mensaje = descargas.deshacer_reintento(tid, _limpio(datos.get("mensaje_anterior"), 300))
    if not mensaje:
        return {"ok": False, "detalle": "la descarga ya terminó o no se puede deshacer"}
    return {"ok": True, "detalle": mensaje}


def _accion_descargas_cancelar(datos: dict) -> dict:
    from . import descargas
    tid = datos.get("id")
    if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
        return {"ok": False, "detalle": "identificador de descarga no válido"}
    # Una sola lectura dentro de `cancelar`: si la fila desapareció o ya era terminal, devuelve el texto
    # traducido de «sin descarga» y la acción responde `ok: False` (sin carrera entre dos lecturas).
    detalle = descargas.cancelar(tid)
    if detalle == idioma.texto("accion_sin_descarga"):
        return {"ok": False, "detalle": "la descarga ya terminó y no se puede cancelar"}
    return {"ok": True, "detalle": detalle}


def _accion_descargas_destrabar(datos: dict) -> dict:
    from . import descargas
    tid = datos.get("id")
    if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
        return {"ok": False, "detalle": "identificador de descarga no válido"}
    if not descargas.pausar(tid):
        return {"ok": False, "detalle": "la descarga no admite pausa en su estado actual"}
    try:
        reanudada = descargas.reanudar(tid)
    except Exception:   # noqa: BLE001 — quedó pausada: eso ya es un efecto parcial
        reanudada = False
    if not reanudada:
        return {"ok": False, "detalle": "no se pudo reanudar la descarga",
                "datos": {"efecto_parcial": True}}
    return {"ok": True, "detalle": "descarga pausada y reanudada desde los tramos guardados",
            "datos": {"efecto_parcial": True}}


def _accion_descargas_pausar(datos: dict) -> dict:
    from . import descargas
    tid = datos.get("id")
    if not isinstance(tid, str) or not RE_ID.fullmatch(tid):
        return {"ok": False, "detalle": "identificador de descarga no válido"}
    mensaje = descargas.pausar(tid)
    return {"ok": bool(mensaje), "detalle": mensaje or "la descarga no admite pausa ahora"}


def _launchctl(*argumentos: str) -> subprocess.CompletedProcess:
    return subprocess.run(["/bin/launchctl", *argumentos], capture_output=True, text=True, timeout=30)


def _plist_agente(etiqueta: str) -> str:
    return os.path.expanduser(f"~/Library/LaunchAgents/{etiqueta}.plist")


def _estado_agente(etiqueta: str) -> dict:
    """Lectura de launchctl print: cargado, estado y PID. Nunca señaliza ni muta."""
    dominio = _dominio(etiqueta)
    if not dominio:
        return {"cargado": False, "estado": "etiqueta_no_valida", "pid": None}
    r = _launchctl("print", dominio)
    if r.returncode != 0:
        return {"cargado": False, "estado": "no_cargado", "pid": None}
    estado, pid = "desconocido", None
    for linea in (r.stdout or "").splitlines():
        if coincidencia := re.match(r"\s*state = (\S+)", linea):
            estado = coincidencia.group(1)
        elif coincidencia := re.match(r"\s*pid = (\d+)", linea):
            pid = int(coincidencia.group(1))
    return {"cargado": True, "estado": estado, "pid": pid}


def _servicio_en_uso(puerto) -> bool:
    """Un servicio de modelo está en uso si su /health declara peticiones o sesiones en vuelo."""
    from . import procesos
    if not isinstance(puerto, int) or isinstance(puerto, bool):
        return False
    try:
        salud = procesos.http_json(puerto, "/health", 2.0)
    except Exception:   # noqa: BLE001
        return False
    return bool(isinstance(salud, dict) and (int(salud.get("en_vuelo") or 0) > 0
                                             or int(salud.get("sesiones") or 0) > 0))


def _mcode_en_uso() -> bool:
    """mcode está en uso si alguna instancia registrada tiene peticiones o sesiones en vuelo (fallo cerrado)."""
    from . import estado, procesos
    try:
        for _nombre, (puerto, _backend) in (estado.instancias() or {}).items():
            salud = procesos.http_json(int(puerto), "/health", 2.0)
            if isinstance(salud, dict) and (int(salud.get("en_vuelo") or 0) > 0
                                            or int(salud.get("sesiones") or 0) > 0):
                return True
    except Exception:   # noqa: BLE001
        return True   # sin saber si está en uso, no se tumba nada
    return False


def _parar_mcode_servidor() -> dict:
    ruta = rutas.orden_propia("mcode-servidor")
    if not os.path.isfile(ruta):
        return {"ok": False, "detalle": "no se encontró mcode-servidor para pedirle la parada"}
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    try:
        r = subprocess.run([*lanzador, ruta, "--parar"], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return {"ok": False, "detalle": "mcode-servidor no atendió la parada"}
    return {"ok": r.returncode == 0, "detalle": "gestor parado con --parar" if r.returncode == 0
            else "mcode-servidor rechazó la parada"}


def _reiniciar_agente(etiqueta: str) -> dict:
    """Relanza un LaunchAgent registrando el estado previo y si hizo falta cargarlo (bootstrap)."""
    dominio = _dominio(etiqueta)
    if not dominio:
        return {"ok": False, "detalle": "etiqueta de servicio no válida"}
    antes = _estado_agente(etiqueta)
    r = _launchctl("kickstart", "-k", dominio)
    bootstrap = False
    if r.returncode != 0:
        plist = _plist_agente(etiqueta)
        if os.path.isfile(plist) and _launchctl("bootstrap", f"gui/{os.getuid()}", plist).returncode == 0:
            bootstrap = True
            r = _launchctl("kickstart", "-k", dominio)
    datos = {"etiqueta": etiqueta, "cargado_antes": bool(antes.get("cargado")),
             "corriendo_antes": antes.get("estado") == "running", "bootstrap": bootstrap}
    ok = r.returncode == 0
    if ok or bootstrap:
        datos["efecto_parcial"] = True
    else:
        # Sin bootstrap, solo hay efecto si el intento cambió el estado del agente; si no
        # cambió nada, su inversa (parar o descargar el gestor) sería un efecto nuevo.
        despues = _estado_agente(etiqueta)
        datos["efecto_parcial"] = (bool(despues.get("cargado")) != bool(antes.get("cargado"))
                                   or despues.get("estado") != antes.get("estado"))
    return {"ok": ok, "detalle": "servicio reiniciado" if ok else "launchd rechazó el reinicio",
            "datos": datos}


def _accion_servicio_reiniciar(datos: dict) -> dict:
    return _reiniciar_agente(datos.get("etiqueta"))


def _accion_servicio_parar(datos: dict) -> dict:
    """Inversa de un reinicio de servicio: comprueba el estado actual y el previo antes de tocar nada.

    - Si la reparación hizo bootstrap, descarga el agente (lo que cargó) en lugar de matarlo.
    - Si el agente estaba cargado antes, nunca se descarga; si lo usan los workers o ya estaba en marcha
      antes, no se toca y se explica que no hubo efecto que deshacer (la respuesta lleva `revertido: false`).
    """
    etiqueta = datos.get("etiqueta")
    dominio = _dominio(etiqueta)
    if not dominio:
        return {"ok": False, "detalle": "etiqueta de servicio no válida"}
    if datos.get("bootstrap"):
        return _accion_servicio_descargar({"etiqueta": etiqueta, "puerto": datos.get("puerto"),
                                           "cargado_antes": datos.get("cargado_antes", False)})
    actual = _estado_agente(etiqueta)
    if not actual.get("cargado"):
        return {"ok": False, "detalle": "el servicio ya no está cargado o cambió desde la reparación; no se toca"}
    if _servicio_en_uso(datos.get("puerto")):
        return {"ok": False, "detalle": "el servicio está en uso; no se para"}
    if datos.get("corriendo_antes") and actual.get("estado") == "running":
        return {"ok": False, "detalle": "ya estaba en marcha antes de la reparación; no hubo efecto previo "
                                        "que deshacer"}
    if actual.get("estado") != "running":
        return {"ok": False, "detalle": "el servicio ya no está en marcha; no hubo efecto previo que deshacer"}
    r = _launchctl("kill", "TERM", dominio)
    if r.returncode == 0:
        return {"ok": True, "detalle": "servicio detenido"}
    if "Could not find service" in (r.stderr or "") or "No such process" in (r.stderr or ""):
        return {"ok": True, "detalle": "el servicio ya no estaba en marcha"}
    return {"ok": False, "detalle": "launchd rechazó la parada"}


def _accion_servicio_descargar(datos: dict) -> dict:
    """Descarga el LaunchAgent SOLO si la reparación lo cargó (bootstrap) y no está en uso."""
    etiqueta = datos.get("etiqueta")
    dominio = _dominio(etiqueta)
    if not dominio:
        return {"ok": False, "detalle": "etiqueta de servicio no válida"}
    if datos.get("cargado_antes") is True:
        return {"ok": False, "detalle": "el servicio ya estaba cargado antes; no se descarga"}
    if datos.get("cargado_antes") is not False:
        return {"ok": False, "detalle": "no consta que el servicio estuviera descargado antes; no se descarga"}
    if _servicio_en_uso(datos.get("puerto")):
        return {"ok": False, "detalle": "el servicio está en uso; no se descarga"}
    actual = _estado_agente(etiqueta)
    if not actual.get("cargado"):
        return {"ok": False, "detalle": "el LaunchAgent ya no está cargado"}
    r = _launchctl("bootout", dominio)
    if r.returncode == 0:
        return {"ok": True, "detalle": "LaunchAgent descargado (se deshizo el bootstrap)"}
    if "Could not find service" in (r.stderr or "") or "No such process" in (r.stderr or ""):
        return {"ok": True, "detalle": "el LaunchAgent ya no estaba cargado"}
    return {"ok": False, "detalle": "launchd rechazó la descarga"}


def _accion_mcode_reiniciar(datos: dict) -> dict:
    if datos.get("etiqueta", _mcode()) != _mcode():
        return {"ok": False, "detalle": "etiqueta de gestor no válida"}
    return _reiniciar_agente(_mcode())


def _accion_mcode_parar(datos: dict) -> dict:
    """Inversa de un reinicio de mcode: comprueba el estado actual, el previo y el uso antes de tocar nada.

    Si la reparación hizo bootstrap, descarga el agente que cargó. Si mcode ya estaba cargado antes, NUNCA
    se descarga (ni bootout): como mucho, si no está en uso y antes no estaba en marcha, se pide `--parar`;
    si lo usan los workers o ya estaba en marcha antes, no se toca y `revertido` será false.
    """
    if datos.get("etiqueta", _mcode()) != _mcode():
        return {"ok": False, "detalle": "etiqueta de gestor no válida"}
    if datos.get("bootstrap"):
        return _accion_mcode_descargar({"etiqueta": _mcode(),
                                        "cargado_antes": datos.get("cargado_antes", False)})
    actual = _estado_agente(_mcode())
    if not actual.get("cargado"):
        return {"ok": False, "detalle": "mcode ya no está cargado o cambió desde la reparación; no se toca"}
    if datos.get("cargado_antes") is False:
        return {"ok": False, "detalle": "mcode no estaba cargado antes; la inversa sería descargarlo, no pararlo"}
    if _mcode_en_uso():
        return {"ok": False, "detalle": "mcode está en uso por los workers; no se para ni se descarga"}
    if datos.get("corriendo_antes") and actual.get("estado") == "running":
        return {"ok": False, "detalle": "ya estaba en marcha antes de la reparación; no hubo efecto previo "
                                        "que deshacer"}
    if actual.get("estado") != "running":
        return {"ok": False, "detalle": "mcode ya no está en marcha; no hubo efecto previo que deshacer"}
    return _parar_mcode_servidor()


def _accion_mcode_descargar(datos: dict) -> dict:
    """Descarga el LaunchAgent de mcode SOLO si la reparación lo cargó (bootstrap) y no está en uso."""
    if datos.get("etiqueta", _mcode()) != _mcode():
        return {"ok": False, "detalle": "etiqueta de gestor no válida"}
    if datos.get("cargado_antes") is True:
        return {"ok": False, "detalle": "mcode ya estaba cargado antes; NUNCA se descarga (ni bootout)"}
    if datos.get("cargado_antes") is not False:
        return {"ok": False, "detalle": "no consta que mcode estuviera descargado antes; no se descarga"}
    if _mcode_en_uso():
        return {"ok": False, "detalle": "mcode está en uso por los workers; no se descarga"}
    actual = _estado_agente(_mcode())
    if not actual.get("cargado"):
        return {"ok": False, "detalle": "el LaunchAgent de mcode ya no está cargado"}
    r = _launchctl("bootout", _dominio(_mcode()))
    if r.returncode == 0:
        return {"ok": True, "detalle": "LaunchAgent de mcode descargado (se deshizo el bootstrap)"}
    if "Could not find service" in (r.stderr or "") or "No such process" in (r.stderr or ""):
        return {"ok": True, "detalle": "el LaunchAgent ya no estaba cargado"}
    return {"ok": False, "detalle": "launchd rechazó la descarga"}


def _accion_carga_liberar(datos: dict) -> dict:
    from . import carga
    modelo = datos.get("modelo")
    if not isinstance(modelo, str) or not RE_ID.fullmatch(modelo):
        return {"ok": False, "detalle": "modelo no válido"}
    try:
        diagnostico = carga.diagnostico(modelo)
    except Exception:   # noqa: BLE001
        return {"ok": False, "detalle": "no se pudo comprobar el modelo"}
    if diagnostico.get("bloqueos"):
        return {"ok": False, "detalle": "el modelo tiene un bloqueo: no se libera"}
    if not diagnostico.get("cargado"):
        return {"ok": True, "detalle": "el modelo ya estaba libre"}
    if int(diagnostico.get("en_vuelo") or 0) > 0 or diagnostico.get("usuarios"):
        return {"ok": False, "detalle": "el modelo está respondiendo: no se desplaza"}
    try:
        resultado = carga.iniciar("liberar", modelo, diagnostico)
    except Exception:   # noqa: BLE001
        return {"ok": False, "detalle": "no se pudo iniciar la liberación"}
    if resultado.get("error"):
        return {"ok": False, "detalle": "la liberación no se pudo aceptar"}
    return {"ok": True, "detalle": "liberación aceptada", "datos": {"job_id": resultado.get("job_id")}}


def _accion_carga_cargar(datos: dict) -> dict:
    from . import carga
    modelo = datos.get("modelo")
    if not isinstance(modelo, str) or not RE_ID.fullmatch(modelo):
        return {"ok": False, "detalle": "modelo no válido"}
    try:
        diagnostico = carga.diagnostico(modelo)
    except Exception:   # noqa: BLE001
        return {"ok": False, "detalle": "no se pudo comprobar el modelo"}
    if diagnostico.get("bloqueos"):
        return {"ok": False, "detalle": "el modelo tiene un bloqueo: no se carga"}
    if diagnostico.get("cargado"):
        return {"ok": True, "detalle": "el modelo ya estaba cargado"}
    try:
        resultado = carga.iniciar("cargar", modelo, diagnostico)
    except Exception:   # noqa: BLE001
        return {"ok": False, "detalle": "no se pudo iniciar la carga"}
    if resultado.get("error"):
        return {"ok": False, "detalle": "la carga no se pudo aceptar"}
    return {"ok": True, "detalle": "carga aceptada", "datos": {"job_id": resultado.get("job_id")}}


def _accion_voz_iniciar(datos: dict) -> dict:
    from . import voz_servicio
    modo = datos.get("modo")
    if modo not in ("tiempo_real", "tts"):
        return {"ok": False, "detalle": "modo de voz no válido"}
    resultado = voz_servicio.iniciar() if modo == "tiempo_real" else voz_servicio.iniciar_tts()
    if resultado.get("estado") != "activo":
        return {"ok": False, "detalle": "el servicio de voz no arrancó"}
    return {"ok": True, "detalle": "servicio de voz activo"}


def _accion_voz_parar(datos: dict) -> dict:
    from . import voz_servicio
    voz_servicio.parar()
    return {"ok": True, "detalle": "servicio de voz parado"}


def _haru_carpeta() -> str:
    return os.path.join(rutas.GENERACIONES, ".haru")


def _haru_papelera() -> str:
    return os.path.join(_haru_carpeta(), "papelera")


def _restaurar_referencia(referencia: str, respaldo: str) -> None:
    """Si `haru_servicio.parar` (o un arranque fallido) borró la copia, la devuelve desde la copia fechada."""
    if not os.path.exists(referencia) and os.path.isfile(respaldo):
        shutil.copyfile(respaldo, referencia)
        os.chmod(referencia, 0o600)


def _accion_haru_iniciar(datos: dict) -> dict:
    from . import haru_servicio
    referencia, consentimiento = datos.get("referencia"), datos.get("consentimiento")
    carpeta = os.path.realpath(_haru_carpeta())
    if not isinstance(referencia, str) or not _dentro(os.path.realpath(referencia), carpeta) \
            or not os.path.isfile(referencia) or os.path.islink(referencia):
        return {"ok": False, "detalle": "la referencia privada de Haru ya no está"}
    if consentimiento not in ("propia", "autorizada"):
        return {"ok": False, "detalle": "el consentimiento registrado no permite relanzar Haru"}
    # `haru_servicio.iniciar` copia el archivo que recibe a `.haru/referencia.*`. La copia privada NO se
    # sustituye a ciegas: antes de tocar nada se guarda una copia fechada en la papelera de Haru y, si el
    # arranque falla o `parar` borra la copia, se restaura desde ella. La copia fechada no se borra.
    sello = time.strftime("%Y%m%dT%H%M%S") + "-" + uuid.uuid4().hex[:8]
    extension = os.path.splitext(referencia)[1].lower() or ".wav"
    respaldo_dir = os.path.join(_haru_papelera(), sello)
    respaldo = os.path.join(respaldo_dir, f"referencia{extension}")
    temporal = os.path.join(carpeta, f"reparacion-{sello}{extension}")
    try:
        os.makedirs(respaldo_dir, mode=0o700, exist_ok=True)
        os.chmod(respaldo_dir, 0o700)
        shutil.copyfile(referencia, respaldo)
        os.chmod(respaldo, 0o600)
        shutil.copyfile(referencia, temporal)
        os.chmod(temporal, 0o600)
    except OSError:
        return {"ok": False, "detalle": "no se pudo guardar la copia fechada de la referencia"}
    try:
        try:
            resultado = haru_servicio.iniciar({"version_contrato": 1, "referencia": temporal,
                                               "consentimiento": consentimiento})
        except Exception:   # noqa: BLE001 — un fallo de arranque no puede destruir la referencia
            _restaurar_referencia(referencia, respaldo)
            return {"ok": False, "detalle": "Haru no arrancó; la referencia queda intacta y su copia fechada "
                                            "en la papelera"}
    finally:
        try:
            os.unlink(temporal)
        except OSError:
            pass
    if resultado.get("estado") != "activo":
        _restaurar_referencia(referencia, respaldo)
        return {"ok": False, "detalle": "Haru no arrancó; la referencia queda intacta y su copia fechada "
                                        "en la papelera"}
    return {"ok": True, "detalle": "Haru activo", "datos": {"respaldo": respaldo}}


def _accion_haru_parar(datos: dict) -> dict:
    from . import haru_servicio
    haru_servicio.parar()
    respaldo = datos.get("respaldo")
    papelera = os.path.realpath(_haru_papelera())
    if isinstance(respaldo, str) and _dentro(os.path.realpath(respaldo), papelera) \
            and os.path.isfile(respaldo) and not os.path.islink(respaldo):
        extension = os.path.splitext(respaldo)[1].lower() or ".wav"
        _restaurar_referencia(os.path.join(_haru_carpeta(), f"referencia{extension}"), respaldo)
        # La copia fechada se conserva: es la papelera de la referencia, no un temporal.
    return {"ok": True, "detalle": "Haru parado; la referencia se conserva (o se restauró de su copia fechada)"}


def _punto_nvme() -> str:
    return os.path.abspath(os.path.dirname(rutas.NVME))


def _accion_volumen_montar(datos: dict) -> dict:
    uuid_, punto = datos.get("uuid"), datos.get("punto")
    if not isinstance(uuid_, str) or not RE_UUID.fullmatch(uuid_):
        return {"ok": False, "detalle": "UUID de volumen no válido"}
    if not isinstance(punto, str) or os.path.abspath(punto) != _punto_nvme():
        return {"ok": False, "detalle": "punto de montaje no válido"}
    r = subprocess.run(["/usr/sbin/diskutil", "mount", uuid_], capture_output=True, text=True, timeout=120)
    return {"ok": r.returncode == 0, "detalle": "volumen montado" if r.returncode == 0
            else "diskutil no pudo montar el volumen"}


def _accion_volumen_desmontar(datos: dict) -> dict:
    punto = datos.get("punto")
    if not isinstance(punto, str) or os.path.abspath(punto) != _punto_nvme():
        return {"ok": False, "detalle": "punto de montaje no válido"}
    r = subprocess.run(["/usr/sbin/diskutil", "unmount", os.path.abspath(punto)],
                       capture_output=True, text=True, timeout=120)
    return {"ok": r.returncode == 0, "detalle": "volumen desmontado" if r.returncode == 0
            else "diskutil no pudo desmontar el volumen"}


def _base_cuarentena(raiz: str) -> str | None:
    raiz = os.path.abspath(raiz) if isinstance(raiz, str) else ""
    if raiz == os.path.abspath(rutas.ESTADO):
        return os.path.join(raiz, "asistente", "cuarentena")
    if raiz == os.path.abspath(rutas.HF_HUB):
        return os.path.join(raiz, ".cuarentena-asistente")
    return None


def _accion_cache_cuarentena(datos: dict) -> dict:
    ruta, raiz = datos.get("ruta"), datos.get("raiz")
    if not isinstance(ruta, str) or not isinstance(raiz, str) or not _dentro(ruta, raiz):
        return {"ok": False, "detalle": "ruta de caché no válida"}
    base = _base_cuarentena(raiz)
    if base is None:
        return {"ok": False, "detalle": "la raíz de la caché no es del gestor"}
    if not os.path.lexists(ruta) or (os.path.isdir(ruta) and not os.path.islink(ruta)):
        return {"ok": False, "detalle": "el archivo ilegible ya no está"}
    sello = time.strftime("%Y%m%dT%H%M%S") + "-" + uuid.uuid4().hex[:8]
    destino_dir = os.path.join(base, sello)
    os.makedirs(destino_dir, mode=0o700, exist_ok=True)
    try:
        os.chmod(destino_dir, 0o700)
    except OSError:
        pass
    destino = os.path.join(destino_dir, os.path.basename(ruta))
    if os.path.lexists(destino):
        return {"ok": False, "detalle": "ya hay un archivo con ese nombre en la cuarentena"}
    os.replace(ruta, destino)
    return {"ok": True, "detalle": "archivo movido a la cuarentena", "datos": {"destino": destino}}


def _accion_cache_restaurar(datos: dict) -> dict:
    ruta, destino, raiz = datos.get("ruta"), datos.get("destino"), datos.get("raiz")
    if not isinstance(ruta, str) or not isinstance(destino, str) or not isinstance(raiz, str):
        return {"ok": False, "detalle": "datos de restauración no válidos"}
    en_cuarentena = (_dentro(destino, os.path.join(rutas.ESTADO, "asistente", "cuarentena"))
                     or _dentro(destino, os.path.join(rutas.HF_HUB, ".cuarentena-asistente")))
    if not _dentro(ruta, raiz) or not en_cuarentena:
        return {"ok": False, "detalle": "la cuarentena o su destino no son del gestor"}
    if not os.path.lexists(destino):
        return {"ok": False, "detalle": "el archivo de la cuarentena ya no está"}
    if os.path.lexists(ruta):
        return {"ok": False, "detalle": "ya hay un archivo nuevo en la ruta original"}
    os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
    os.replace(destino, ruta)
    padre = os.path.dirname(destino)
    for _ in range(3):
        try:
            os.rmdir(padre)
        except OSError:
            break
        padre = os.path.dirname(padre)
    return {"ok": True, "detalle": "archivo restaurado"}


def _accion_permisos_corregir(datos: dict) -> dict:
    ruta, modo = datos.get("ruta"), datos.get("modo_esperado")
    if not _ruta_de_permisos_admitida(ruta) or os.path.islink(ruta):
        return {"ok": False, "detalle": "ruta de estado no válida"}
    if modo not in (0o700, 0o600):
        return {"ok": False, "detalle": "modo esperado no válido"}
    if not os.path.exists(ruta):
        return {"ok": False, "detalle": "la ruta ya no existe"}
    try:
        os.chmod(ruta, int(modo))
    except OSError:
        return {"ok": False, "detalle": "no se pudieron cambiar los permisos"}
    return {"ok": True, "detalle": f"permisos {oct(int(modo))}"}


def _accion_permisos_restaurar(datos: dict) -> dict:
    ruta, modo = datos.get("ruta"), datos.get("modo_actual")
    if not _ruta_de_permisos_admitida(ruta) or os.path.islink(ruta):
        return {"ok": False, "detalle": "ruta de estado no válida"}
    if not isinstance(modo, int) or isinstance(modo, bool) or not 0 <= modo <= 0o777:
        return {"ok": False, "detalle": "modo anterior no válido"}
    if not os.path.exists(ruta):
        return {"ok": False, "detalle": "la ruta ya no existe"}
    try:
        os.chmod(ruta, modo)
    except OSError:
        return {"ok": False, "detalle": "no se pudieron restaurar los permisos"}
    return {"ok": True, "detalle": f"permisos {oct(modo)}"}


def _sincronizar_modelos() -> bool:
    if rutas.aislado():
        return False
    script = rutas.orden_propia("modelos-sincronizar")
    if not os.path.isfile(script):
        return False
    argv = [rutas.ACCESO, script] if os.path.isfile(rutas.ACCESO) else [script]
    try:
        r = subprocess.run(argv, capture_output=True, timeout=300)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def _accion_motor_cambiar(datos: dict) -> dict:
    from . import alta, motores as _motores, operaciones
    modelo, motor_nuevo, anterior = datos.get("modelo"), datos.get("motor_nuevo"), datos.get("anterior")
    if not isinstance(modelo, str) or not RE_ID.fullmatch(modelo):
        return {"ok": False, "detalle": "modelo no válido"}
    if not isinstance(anterior, dict) or not isinstance(anterior.get("motores"), dict):
        return {"ok": False, "detalle": "no hay una entrada anterior del modelo que se pueda cambiar"}
    actuales = util.leer_json(rutas.OVERRIDES, {}) or {}
    if not isinstance(actuales, dict) or not isinstance(actuales.get(modelo), dict):
        return {"ok": False, "detalle": "el modelo no viene de un override del gestor"}
    if not isinstance(motor_nuevo, str) or motor_nuevo not in anterior["motores"]:
        return {"ok": False, "detalle": "el motor nuevo no está entre los del modelo"}
    if _motores.registro().get(motor_nuevo) is None or not _motores.instalado(motor_nuevo):
        return {"ok": False, "detalle": "el motor nuevo no está instalado"}
    try:
        # El motor lo elige Brida (asistente de reparación), así que se marca «auto» para que el
        # fallback pueda degradarlo; un pin de usuario no se pisa.
        alta.reemplazar_override(modelo, {**anterior, "motor_elegido": motor_nuevo, "origen_motor": "auto"})
    except (OSError, ValueError):
        return {"ok": False, "detalle": "no se pudo escribir el override del modelo"}
    if not _sincronizar_modelos():
        return {"ok": False, "detalle": "no se pudo sincronizar el catálogo y los servicios",
                "datos": {"efecto_parcial": True}}
    try:
        operaciones.registrar_ajuste("motor", {"ident": modelo, "motor": motor_nuevo},
                                     datos.get("motor_actual"), actor="asistente")
    except OSError:
        pass   # el ajuste ya está aplicado; un fallo del historial no lo deshace
    return {"ok": True, "detalle": f"motor de {modelo}: {motor_nuevo}",
            "datos": {"efecto_parcial": True}}


def _accion_motor_restaurar(datos: dict) -> dict:
    from . import alta, operaciones
    modelo, anterior = datos.get("modelo"), datos.get("anterior")
    if not isinstance(modelo, str) or not RE_ID.fullmatch(modelo) or not isinstance(anterior, dict):
        return {"ok": False, "detalle": "datos de restauración no válidos"}
    if not isinstance(anterior.get("motores"), dict) or not (anterior.get("motor_elegido") or anterior.get("motor")):
        return {"ok": False, "detalle": "la entrada anterior del modelo no es válida"}
    actuales = util.leer_json(rutas.OVERRIDES, {}) or {}
    if not isinstance(actuales, dict) or not isinstance(actuales.get(modelo), dict):
        return {"ok": False, "detalle": "el modelo no viene de un override del gestor"}
    vigente = actuales.get(modelo)
    reparado = datos.get("motor_nuevo")
    esperado = ({**anterior, "motor_elegido": reparado, "origen_motor": "auto"}
                if isinstance(reparado, str) else None)
    if not isinstance(esperado, dict) or vigente != esperado:
        return {"ok": False, "detalle": "la entrada del modelo cambió después de la reparación (contexto u "
                                        "otros campos); no se pisa un cambio posterior"}
    try:
        alta.reemplazar_override(modelo, anterior)
    except (OSError, ValueError):
        return {"ok": False, "detalle": "no se pudo restaurar el override del modelo"}
    if not _sincronizar_modelos():
        return {"ok": False, "detalle": "no se pudo sincronizar el catálogo y los servicios"}
    try:
        operaciones.registrar_ajuste("motor", {"ident": modelo, "motor": datos.get("motor_anterior")},
                                     datos.get("motor_nuevo"), actor="asistente")
    except OSError:
        pass
    return {"ok": True, "detalle": f"motor de {modelo} restaurado"}


def _accion_rutas_reparar(datos: dict) -> dict:
    """Repara las rutas muertas de runtimes y almacenamiento (la acción «Reparar» del aviso y del
    Asistente). Aplica la reparación; el aviso se emite o se retira según el estado final."""
    from . import reparar_rutas
    salida = reparar_rutas.aplicar()
    if salida.get("error"):
        return {"ok": False, "detalle": salida["error"]["mensaje"]}
    return {"ok": True, "detalle": salida.get("mensaje") or "rutas reparadas"}


def _accion_pesos_reparar(datos: dict) -> dict:
    from . import autopiloto
    ident = datos.get("modelo")
    if ident not in autopiloto.modelos_danados():
        return {"ok": False, "detalle": "ese modelo no tiene archivos dañados"}
    jid = autopiloto.iniciar_trabajo_de_pesos("reparar_archivos", ident, "usuario")
    return {"ok": True, "detalle": "reparación de los archivos en marcha", "datos": {"job_id": jid}}


def _accion_pesos_cancelar(datos: dict) -> dict:
    from . import autopiloto
    t = autopiloto.trabajo_de_pesos("reparar_archivos", str(datos.get("modelo") or ""))
    if t and t["activo"]:
        autopiloto.cancelar(t["id"])
        return {"ok": True, "detalle": "reparación cancelada; el modelo no ha cambiado"}
    return {"ok": True, "detalle": "la reparación ya había terminado"}


def _accion_acceso(cambiar) -> dict:
    from . import acceso_almacenamiento
    try:
        cambiar(acceso_almacenamiento)
    except (acceso_almacenamiento.ErrorAuxiliar, OSError) as error:
        return {"ok": False, "detalle": str(error)}
    return {"ok": True, "detalle": idioma.texto("averia_acceso_permiso")}


ACCIONES = {
    "descargas.reintentar": _accion_descargas_reintentar,
    "descargas.deshacer_reintento": _accion_descargas_deshacer_reintento,
    "descargas.cancelar": _accion_descargas_cancelar,
    "descargas.destrabar": _accion_descargas_destrabar,
    "descargas.pausar": _accion_descargas_pausar,
    "servicio.reiniciar": _accion_servicio_reiniciar,
    "servicio.parar": _accion_servicio_parar,
    "servicio.descargar": _accion_servicio_descargar,
    "mcode.reiniciar": _accion_mcode_reiniciar,
    "mcode.parar": _accion_mcode_parar,
    "mcode.descargar": _accion_mcode_descargar,
    "carga.liberar": _accion_carga_liberar,
    "carga.cargar": _accion_carga_cargar,
    "voz.iniciar": _accion_voz_iniciar,
    "voz.parar": _accion_voz_parar,
    "haru.iniciar": _accion_haru_iniciar,
    "haru.parar": _accion_haru_parar,
    "volumen.montar": _accion_volumen_montar,
    "volumen.desmontar": _accion_volumen_desmontar,
    "cache.cuarentena": _accion_cache_cuarentena,
    "cache.restaurar": _accion_cache_restaurar,
    "permisos.corregir": _accion_permisos_corregir,
    "permisos.restaurar": _accion_permisos_restaurar,
    "motor.cambiar": _accion_motor_cambiar,
    "motor.restaurar": _accion_motor_restaurar,
    "rutas.reparar": _accion_rutas_reparar,
    "pesos.reparar": _accion_pesos_reparar,
    "pesos.cancelar": _accion_pesos_cancelar,
    "runtime.reinstalar": averias_motor.reinstalar,
    "runtime.cancelar": averias_motor.cancelar_reinstalacion,
    "puerto.mover": averias_motor.mover_puerto,
    "puerto.corregir": averias_motor.corregir_puerto,
    "puerto.restaurar": averias_motor.restaurar_puerto,
    "acceso.renovar": lambda _datos: _accion_acceso(lambda aa: aa.renovar()),
    "acceso.restaurar": lambda _datos: _accion_acceso(lambda aa: aa.restaurar()),
}


def _real(accion: str, datos: dict) -> dict:
    funcion = ACCIONES.get(accion)
    if funcion is None:
        return {"ok": False, "detalle": "operación no permitida"}
    try:
        return funcion(datos if isinstance(datos, dict) else {})
    except Exception:   # noqa: BLE001 — el motivo interno no se filtra al cliente
        return {"ok": False, "detalle": "la operación no se pudo completar"}


# ── Aplicar y deshacer ──────────────────────────────────────────────────────────────────────────────────
class _Fallo(Exception):
    def __init__(self, registro: dict):
        super().__init__(registro.get("detalle") or "paso fallido")
        self.registro = registro
        self.hechos: list[dict] = []


# Cada acción declara si su fallo deja un efecto parcial (`efecto_parcial` en los datos). No se deduce del
# nombre: un reinicio puede fallar sin tocar nada y su inversa (parar el gestor) sería un efecto nuevo y no
# autorizado. Sin declaración, el paso fallido se considera atómico y no se invierte.


def _ejecutar(pasos: list[dict], ejecutor) -> list[dict]:
    hechos: list[dict] = []
    for paso in pasos:
        accion = paso.get("accion")
        datos = paso.get("datos") if isinstance(paso.get("datos"), dict) else {}
        if accion not in ACCIONES:
            fallo = _Fallo({"accion": str(accion), "ok": False, "detalle": "operación no permitida",
                            "datos": {}, "efecto_parcial": False})
            fallo.hechos = hechos
            raise fallo
        resultado = (ejecutor or _real)(accion, datos)
        if not isinstance(resultado, dict):
            resultado = {"ok": False, "detalle": "respuesta no válida"}
        datos_resultado = resultado.get("datos") if isinstance(resultado.get("datos"), dict) else {}
        parcial = datos_resultado.get("efecto_parcial") is True
        hecho = {"accion": accion, "ok": bool(resultado.get("ok")),
                 "detalle": _limpio(resultado.get("detalle")),
                 "datos": datos_resultado,
                 "efecto_parcial": parcial}
        hechos.append(hecho)
        if not hecho["ok"]:
            fallo = _Fallo(hecho)
            fallo.hechos = hechos
            raise fallo
    return hechos


def _undo_step(undo: dict, hecho: dict) -> dict:
    """La inversa de un paso, con los datos que solo se conocen después de ejecutarlo (cuarentena, respaldo)."""
    datos = dict(undo.get("datos") or {})
    if undo.get("accion") == "cache.restaurar":
        destino = (hecho.get("datos") or {}).get("destino")
        if isinstance(destino, str):
            datos["destino"] = destino
    if undo.get("accion") == "haru.parar":
        respaldo = (hecho.get("datos") or {}).get("respaldo")
        if isinstance(respaldo, str):
            datos["respaldo"] = respaldo
    if undo.get("accion") == "puerto.restaurar":
        datos.update({k: v for k, v in (hecho.get("datos") or {}).items() if k in ("anterior", "vigente")})
    if undo.get("accion") in ("servicio.parar", "servicio.descargar", "mcode.parar", "mcode.descargar"):
        for clave in ("bootstrap", "cargado_antes", "corriendo_antes"):
            if clave in (hecho.get("datos") or {}):
                datos[clave] = hecho["datos"][clave]
    return {"orden": 0, "accion": undo.get("accion"), "resumen": _limpio(undo.get("resumen")), "datos": datos}


def _undo_completo(pasos: list[dict], deshace: list[dict], hechos: list[dict]) -> list[dict]:
    """Las inversas de TODOS los pasos completados, en orden inverso (lo que se guarda para deshacer)."""
    if len(pasos) != len(deshace):
        raise ErrorEntrada("plan", "el plan no tiene una inversa por paso")
    salida = []
    for indice in reversed(range(min(len(pasos), len(hechos)))):
        if hechos[indice].get("ok"):
            salida.append(_undo_step(deshace[indice], hechos[indice]))
    for numero, paso in enumerate(salida, 1):
        paso["orden"] = numero
    return salida


def _revertir(pasos: list[dict], deshace: list[dict], hechos: list[dict], ejecutor) -> tuple[bool, list[dict]]:
    """Invierte SOLO los pasos completados y los fallidos que declaran efecto parcial, en orden inverso.

    Un paso que falló sin efecto parcial no se ha aplicado: ejecutar su inversa sería un efecto nuevo y no
    autorizado (el caso de `mcode.reiniciar` fallido seguido de `mcode.parar`, que descargaría el gestor).
    """
    if len(pasos) != len(deshace):
        return False, []
    seleccion = []
    for indice, hecho in enumerate(hechos[:len(pasos)]):
        if hecho.get("ok") or hecho.get("efecto_parcial"):
            seleccion.append(indice)
    pasos_undo = []
    for indice in reversed(seleccion):
        pasos_undo.append(_undo_step(deshace[indice], hechos[indice]))
    for numero, paso in enumerate(pasos_undo, 1):
        paso["orden"] = numero
    if not pasos_undo:
        return True, []
    try:
        return True, _ejecutar(pasos_undo, ejecutor)
    except _Fallo as fallo:
        return False, fallo.hechos


def _confirmacion(confirmacion, huella: str) -> dict | None:
    if not isinstance(huella, str) or not huella.startswith("sha256:"):
        return {"codigo": "confirmacion", "mensaje": "la huella del plan no es válida"}
    if not isinstance(confirmacion, dict) or confirmacion.get("confirmado") is not True \
            or confirmacion.get("huella") != huella:
        return {"codigo": "confirmacion", "mensaje": "hace falta la confirmación ligada a la huella del plan"}
    from . import firmas
    return firmas.verificar(confirmacion, accion=ACCION_FIRMA, huella=huella)


def _aplicacion_dir() -> str:
    return os.path.join(rutas.ESTADO, "asistente", "reparaciones")


def _guardar_aplicacion(registro: dict) -> None:
    os.makedirs(_aplicacion_dir(), mode=0o700, exist_ok=True)
    ruta = os.path.join(_aplicacion_dir(), f"{registro['aplicacion_id']}.json")
    util.guardar_json(ruta, registro, modo=0o600)
    util.anexar_jsonl(os.path.join(rutas.ESTADO, "asistente-reparaciones.jsonl"),
                      {"aplicacion_id": registro["aplicacion_id"], "plan_id": registro.get("plan_id"),
                       "codigo": (registro.get("diagnostico") or {}).get("codigo"),
                       "estado": registro.get("estado"),
                       "verificacion": (registro.get("verificacion") or {}).get("ok"),
                       "pasos": [p.get("accion") for p in registro.get("pasos") or []],
                       "actor": "asistente"})


def _cargar_aplicacion(aplicacion_id: str) -> dict | None:
    if not isinstance(aplicacion_id, str) or not RE_ID.fullmatch(aplicacion_id):
        return None
    datos = util.leer_json(os.path.join(_aplicacion_dir(), f"{aplicacion_id}.json"), None)
    if not isinstance(datos, dict) or datos.get("aplicacion_id") != aplicacion_id:
        return None
    return datos


def aplicar_reparacion(plan_id: str, datos, *, entorno: Entorno | None = None, ejecutor=None) -> dict:
    """Aplica un plan confirmado: vuelve a diagnosticar, consume el plan, ejecuta y comprueba."""
    if not isinstance(plan_id, str) or not RE_PLAN.fullmatch(plan_id):
        return _error("plan", "el identificador del plan no es válido")
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        return _error("entrada", "la entrada debe ser un objeto con version_contrato 1")
    if set(datos) - {"version_contrato", "confirmacion"}:
        return _error("entrada", "campos no admitidos en la entrada")
    rec = planes.cargar(plan_id)
    if not isinstance(rec, dict):
        return _error("plan", "el plan no existe o ya se usó")
    contenido = rec.get("plan") if isinstance(rec.get("plan"), dict) else {}
    if contenido.get("version_contrato") != VERSION_CONTRATO or contenido.get("tipo") != TIPO_PLAN:
        return _error("plan", "ese plan no es una reparación del Asistente")
    diagnostico = contenido.get("diagnostico") if isinstance(contenido.get("diagnostico"), dict) else {}
    huella = "sha256:" + str(rec.get("huella"))
    e = entorno or Entorno()
    # Antes de comprobar la firma: hacerlo cierra a 0700 la carpeta de estado, que puede ser la avería que se repara.
    fallo_al_mirar, inst = False, None
    try:
        inst = _buscar_instancia(e, str(diagnostico.get("id") or ""))
    except Exception:   # noqa: BLE001
        fallo_al_mirar = True
    problema = _confirmacion(datos.get("confirmacion"), huella)
    if problema:
        return _error(problema["codigo"], problema["mensaje"])
    if fallo_al_mirar:
        return _error("diagnostico", "no se pudo volver a comprobar el diagnóstico")
    if inst is None or inst.get("huella") != diagnostico.get("huella"):
        return _error("obsoleto", "el estado cambió desde que se preparó el plan: vuelve a diagnosticar")
    if not inst.get("reparable"):
        return _error("no_reparable", inst.get("motivo_no_reparable") or "ya no hay una reparación segura")
    rep = REPARACIONES.get(inst["codigo"])
    if rep is None:
        return _error("plan", "ese diagnóstico no tiene reparación")
    try:
        pasos = _numerar(rep["pasos"](inst, e))
        deshace = _numerar(rep["deshace"](inst, e))
    except ErrorEntrada as exc:
        return _error("plan", str(exc))
    if len(pasos) != len(deshace):
        return _error("plan", "el plan no tiene una inversa por paso")
    if pasos != contenido.get("pasos"):
        return _error("obsoleto", "el plan no coincide con el estado actual: vuelve a diagnosticar")
    if not planes.consumir(plan_id, rec.get("huella")):
        return _error("obsoleto", "el plan caducó o ya se usó")
    try:
        hechos = _ejecutar(pasos, ejecutor)
    except _Fallo as fallo:
        revertido, deshechos = _revertir(pasos, deshace, fallo.hechos, ejecutor)
        reversion = {"aplicada": revertido,
                     "detalle": "; ".join(h.get("detalle") for h in deshechos if h.get("detalle")) or None}
        return _error("paso", f"no se pudo aplicar el plan: {fallo.registro.get('detalle')}",
                      plan_id=plan_id, revertido=revertido, reversion=reversion,
                      pasos=fallo.hechos + deshechos)
    verificacion = _verificar(inst, e, False)
    if not verificacion.get("ok"):
        revertido, deshechos = _revertir(pasos, deshace, hechos, ejecutor)
        reversion = {"aplicada": revertido,
                     "detalle": "; ".join(h.get("detalle") for h in deshechos if h.get("detalle")) or None}
        return _error("verificacion", idioma.texto("reparacion_sin_comprobar", detalle=verificacion.get("detalle")),
                      plan_id=plan_id, revertido=revertido, reversion=reversion,
                      pasos=hechos + deshechos, verificacion=verificacion)
    avisos.retirar_reparado(inst)
    undo = _undo_completo(pasos, deshace, hechos)
    aplicacion_id = uuid.uuid4().hex
    huella_undo = _huella({"aplicacion_id": aplicacion_id, "pasos": undo})
    registro = {
        "version_contrato": VERSION_CONTRATO,
        "tipo": TIPO_APLICACION,
        "aplicacion_id": aplicacion_id,
        "plan_id": plan_id,
        "diagnostico": diagnostico,
        "pasos": hechos,
        "verificacion": verificacion,
        "deshacer": {"pasos": undo, "huella": huella_undo},
        "estado": "aplicado",
        "creado": _ahora_iso(),
        "expira_en": _ahora_iso(time.time() + VIDA_DESHACER_S),
    }
    try:
        _guardar_aplicacion(registro)
        disponible, aviso = True, None
    except OSError:
        disponible, aviso = False, "la reparación se aplicó pero no se pudo guardar el registro para deshacerla"
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "aplicado",
        "plan_id": plan_id,
        "aplicacion_id": aplicacion_id,
        "diagnostico": diagnostico,
        "pasos": hechos,
        "verificacion": verificacion,
        "deshacer": {"disponible": disponible, "huella": huella_undo, "pasos": undo},
        "aviso": aviso,
        "error": None,
    }


def deshacer_reparacion(aplicacion_id: str, datos, *, entorno: Entorno | None = None, ejecutor=None) -> dict:
    """Aplica la vuelta atrás registrada por una reparación ya aplicada y comprueba el estado inverso.

    El registro se reclama (`deshaciendo`) ANTES de ejecutar: si el proceso se corta o el guardado final falla,
    un segundo intento no repite los efectos. El registro caduca a los siete días.
    """
    if not isinstance(aplicacion_id, str) or not RE_ID.fullmatch(aplicacion_id):
        return _error("aplicacion", "el identificador de la aplicación no es válido")
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or datos.get("deshacer") is not True:
        return _error("entrada", "hace falta {version_contrato: 1, deshacer: true, confirmacion}")
    if set(datos) - {"version_contrato", "deshacer", "confirmacion"}:
        return _error("entrada", "campos no admitidos en la entrada")
    registro = _cargar_aplicacion(aplicacion_id)
    if registro is None:
        return _error("aplicacion", "no existe ese registro de reparación")
    if registro.get("estado") != "aplicado":
        return _error("aplicacion", "esa reparación no se puede deshacer en su estado actual")
    expira = registro.get("expira_en")
    if not isinstance(expira, str) or _ahora_iso() > expira:
        return _error("aplicacion", "el registro de deshacer caducó (o no tiene caducidad): no se repite")
    undo = registro.get("deshacer") if isinstance(registro.get("deshacer"), dict) else {}
    pasos = undo.get("pasos")
    huella = undo.get("huella")
    if not isinstance(pasos, list) or not isinstance(huella, str):
        return _error("aplicacion", "el registro no tiene una vuelta atrás válida")
    problema = _confirmacion(datos.get("confirmacion"), huella)
    if problema:
        return _error(problema["codigo"], problema["mensaje"], huella=huella, pasos=pasos)
    # Reclamar la vuelta atrás antes de ejecutar. Si el guardado falla, no se ejecuta nada; si el proceso
    # se corta después, el registro queda «deshaciendo» y un segundo intento no repite los efectos.
    registro["estado"] = "deshaciendo"
    registro["deshacer_en"] = _ahora_iso()
    try:
        _guardar_aplicacion(registro)
    except OSError:
        return _error("aplicacion", "no se pudo reservar la vuelta atrás; no se ejecutó nada")
    e = entorno or Entorno()
    try:
        hechos = _ejecutar(pasos, ejecutor)
    except _Fallo as fallo:
        registro["estado"] = "fallo_deshacer"
        registro["error_deshacer"] = _limpio(fallo.registro.get("detalle"))
        try:
            _guardar_aplicacion(registro)
        except OSError:
            pass
        return _error("paso", f"no se pudo deshacer: {fallo.registro.get('detalle')}",
                      aplicacion_id=aplicacion_id, pasos=fallo.hechos,
                      reversion={"aplicada": False, "detalle": _limpio(fallo.registro.get("detalle"))})
    inst = registro.get("diagnostico") if isinstance(registro.get("diagnostico"), dict) else {}
    verificacion = _verificar(inst, e, True)
    registro["estado"] = "deshecho" if verificacion.get("ok") else "deshecho_sin_verificar"
    registro["deshecho_en"] = _ahora_iso()
    registro["verificacion_deshacer"] = verificacion
    try:
        _guardar_aplicacion(registro)
    except OSError:
        return _error("registro", "se deshizo, pero no se pudo cerrar el registro; no se repite",
                      aplicacion_id=aplicacion_id, pasos=hechos, verificacion_deshacer=verificacion)
    if not verificacion.get("ok"):
        return _error("verificacion", idioma.texto("deshecho_sin_comprobar", detalle=verificacion.get("detalle")),
                      aplicacion_id=aplicacion_id, pasos=hechos, verificacion_deshacer=verificacion)
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "deshecho",
        "aplicacion_id": aplicacion_id,
        "pasos": hechos,
        "verificacion": verificacion,
        "error": None,
    }
