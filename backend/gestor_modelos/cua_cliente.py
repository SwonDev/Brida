"""Sesión de control del Mac: una app, una sesión a la vez, con plazo, cancelación y cierre seguro.

Un supervisor propio, separado de quien lo pide, es el dueño del driver mientras dura la sesión. Le da un manifiesto que
niega todo lo que no sea manejar esa app, juzga cada acción con `mac_consecuencias` y escucha en un socket privado.
Se cierra con la orden de parar, por inactividad, al vencer el plazo o si termina Brida, quien la pidió o el driver; si
muere él, la siguiente consulta retira lo que quede. Sin Brida en marcha no se abre: es quien enseña el aviso y «Parar». El archivo de sesión es el que lee `cua_driver.estado`.
"""
from __future__ import annotations

import contextlib
import fcntl
import itertools
import json
import os
import secrets
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

from . import cua_driver, idioma, mac_consecuencias as consecuencias, mac_ventana as ventana, procesos, rutas, util
from .tabla_procesos import procesos_bsd

DURACION_S = 3600
INACTIVIDAD_S = 600
VIGENCIA_PERMISO_S = 600     # lo que vale lo que la persona vio antes de aprobar
PLAZO_ARRANQUE_S = 60
PLAZO_ACCION_S = 45
PLAZO_CERRAR_S = 4           # si el supervisor no atiende la orden de cerrar, se le para
ESPERA_CIERRE_S = 3
MAX_LINEA = 16 << 20
MAX_PETICION = 64 << 10
MAX_ELEMENTOS = 1500
MAX_TEXTO = 4000
MAX_TEXTO_BREVE = 60            # caracteres de un texto en lo que se responde al modelo, que ya lo conoce
MAX_CONTENIDO_VISTO = 16_000    # caracteres de campos en una aprobación; si no caben todos, la aprobación lo dice
HERRAMIENTAS = ("launch_app", "list_windows", "get_window_state", "click", "type_text", "set_value", "press_key", "scroll")
FUERA_DEL_MANIFIESTO = "get_screen_size"   # lectura inocua: si el driver la deja pasar, no está acotado
_RECHAZOS_DEL_MANIFIESTO = frozenset({"permission_denied", "bounded_resource_outside_manifest"})
_ANFITRION = "__CFBundleIdentifier"
_ACCIONES = frozenset({"pulsar", "escribir", "elegir", "tecla", "desplazar"})


class ErrorSesion(RuntimeError):
    """Un fallo con código estable y un motivo que se puede enseñar."""

    def __init__(self, codigo: str, mensaje: str | None = None, **valores):
        self.codigo = codigo
        super().__init__(mensaje or idioma.texto(f"mac_{codigo}", **valores))

    def a_dict(self) -> dict:
        return {"codigo": self.codigo, "mensaje": str(self)}


# ── Manifiesto ───────────────────────────────────────────────────────────────────────────────────

def manifiesto(bundle_id: str, *, duracion_s: int = DURACION_S, inactividad_s: int = INACTIVIDAD_S) -> dict:
    """Lo único que puede hacer el driver: manejar las ventanas de una app. Lo que no se nombra está prohibido."""
    return {"version": 3, "expires_after": f"{duracion_s}s", "idle_timeout": f"{min(inactividad_s, duracion_s)}s",
            "resources": {"apps": [{"bundle_id": bundle_id, "launch": True, "windows": "all"}],
                          "desktop": {"display": False}},
            "allow": {"tools": list(HERRAMIENTAS)}}


# ── Driver por la entrada y la salida estándar ───────────────────────────────────────────────────

class Driver:
    """Cliente mínimo de MCP para el proceso del driver: una petición, una respuesta, y se puede cortar."""

    def __init__(self, orden: list[str], entorno: dict):
        self._proceso = subprocess.Popen(orden, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                         env=entorno, cwd=rutas.cwd_seguro(), start_new_session=True)
        self.pid = self._proceso.pid
        self._ids = itertools.count(1)
        self._pendientes: dict[int, list] = {}
        self._turno = threading.Lock()
        self._cortado = False
        threading.Thread(target=self._leer, daemon=True).start()

    def _leer(self) -> None:
        with contextlib.suppress(OSError, ValueError):
            while linea := self._proceso.stdout.readline(MAX_LINEA):
                try:
                    mensaje = json.loads(linea)
                except ValueError:
                    continue
                with self._turno:
                    espera = self._pendientes.pop(mensaje.get("id"), None) if isinstance(mensaje, dict) else None
                if espera is not None:
                    espera[1] = mensaje
                    espera[0].set()
        self.cortar()

    def cortar(self) -> None:
        """Despierta a quien espera: el driver ya no va a contestar."""
        with self._turno:
            self._cortado = True
            esperas, self._pendientes = list(self._pendientes.values()), {}
        for espera in esperas:
            espera[0].set()

    def pedir(self, metodo: str, parametros: dict, plazo: float) -> dict:
        espera = [threading.Event(), None]
        with self._turno:
            if self._cortado:
                raise ErrorSesion("terminada")
            ident = next(self._ids)
            self._pendientes[ident] = espera
            self._escribir({"jsonrpc": "2.0", "id": ident, "method": metodo, "params": parametros})
        if not espera[0].wait(plazo):
            with self._turno:
                self._pendientes.pop(ident, None)
            raise ErrorSesion("sin_respuesta")
        if espera[1] is None:
            raise ErrorSesion("terminada")
        if "error" in espera[1]:
            raise ErrorSesion("driver", detalle=ventana.limpio(str((espera[1]["error"] or {}).get("message")), 200))
        return espera[1].get("result") or {}

    def _escribir(self, mensaje: dict) -> None:
        try:
            self._proceso.stdin.write(json.dumps(mensaje, ensure_ascii=False).encode() + b"\n")
            self._proceso.stdin.flush()
        except (OSError, ValueError):
            raise ErrorSesion("terminada") from None

    def saludar(self) -> None:
        self.pedir("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                  "clientInfo": {"name": "cliente-mcp", "version": "1"}}, PLAZO_ARRANQUE_S)
        with self._turno:
            self._escribir({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def herramienta(self, nombre: str, argumentos: dict, plazo: float = PLAZO_ACCION_S) -> tuple[bool, dict]:
        """Llama a una herramienta; devuelve si fue bien y sus datos."""
        respuesta = self.pedir("tools/call", {"name": nombre, "arguments": argumentos}, plazo)
        datos = respuesta.get("structuredContent")
        datos = datos if isinstance(datos, dict) else {}
        if respuesta.get("isError") and not datos:
            datos = {"mensaje": " ".join(str(c.get("text")) for c in respuesta.get("content") or [] if isinstance(c, dict))}
        return not respuesta.get("isError"), datos

    def terminar(self) -> None:
        self.cortar()
        # Cerrar la entrada espera a quien esté escribiendo; la señal, no.
        for senal in (signal.SIGTERM, signal.SIGKILL):
            with contextlib.suppress(ProcessLookupError, PermissionError):
                os.killpg(self.pid, senal)
            with contextlib.suppress(subprocess.TimeoutExpired):
                self._proceso.wait(ESPERA_CIERRE_S)
                break
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(self.pid, signal.SIGKILL)   # hijos que ignoraran la primera señal


def _rechazo(datos: dict) -> tuple[str, str]:
    rechazo = datos.get("refusal") if isinstance(datos.get("refusal"), dict) else datos
    return str(rechazo.get("code") or ""), ventana.limpio(str(rechazo.get("message") or datos.get("mensaje") or ""), 200)


# ── Supervisor ───────────────────────────────────────────────────────────────────────────────────

class Supervisor:
    def __init__(self, config: dict):
        self.config = config
        self.app = {"bundle_id": config["bundle_id"], "nombre": config["nombre"]}
        self.driver: Driver | None = None
        self.carpeta = ""
        self.oyente: socket.socket | None = None
        self.pid_app = 0
        self.captura: dict | None = None
        self.ventana: dict | None = None
        self.permisos: dict[str, dict] = {}   # lo que espera a la persona: cada código vale para un plan y una vez
        self.escritos: dict[tuple, str] = {}   # lo que contiene cada campo que ha escrito esta sesión
        self.a_medias: set[tuple] = set()      # los de una línea que guardarán lo escrito al perder el foco
        self.accion: dict | None = None
        self.ultimo_uso = time.monotonic()
        self.inicio = time.monotonic()
        self.fin = threading.Event()
        self._una = threading.Lock()       # las acciones van de una en una; parar no espera turno
        self._archivo = threading.Lock()   # tras cerrar, ninguna acción rezagada vuelve a escribir la sesión

    # ── Arranque y cierre ──
    def abrir(self) -> None:
        self.carpeta = _carpeta_privada()
        ruta = os.path.join(self.carpeta, "manifiesto.json")   # JSON es YAML válido, que es lo que lee el driver
        util.guardar_json(ruta, manifiesto(self.app["bundle_id"], duracion_s=self.config["duracion_s"],
                                           inactividad_s=self.config["inactividad_s"]), 0o600)
        entorno = cua_driver.entorno_driver({
            "CUA_DRIVER_EMBEDDED": "1", "CUA_DRIVER_PERMISSION_MODE": "bounded",
            "CUA_DRIVER_CAPABILITY_MANIFEST_FILE": ruta, "CUA_DRIVER_CAPABILITY_MANIFEST_APPROVED": "1"})
        anfitrion = self.config.get("anfitrion")
        self.driver = Driver(cua_driver.argv_sesion(self.config["driver"], anfitrion), entorno)
        self._guardar_sesion()   # desde ya: si el supervisor muere arrancando, alguien sabrá qué driver retirar
        self.driver.saludar()
        bien, datos = self.driver.herramienta(FUERA_DEL_MANIFIESTO, {}, PLAZO_ARRANQUE_S)
        if bien or _rechazo(datos)[0] not in _RECHAZOS_DEL_MANIFIESTO:
            raise ErrorSesion("sin_limites")
        datos = self._llamar("launch_app", {"bundle_id": self.app["bundle_id"]}, PLAZO_ARRANQUE_S)
        self.pid_app = datos.get("pid") if isinstance(datos.get("pid"), int) else 0
        if self.pid_app <= 0:
            raise ErrorSesion("app_no_abre", app=self.app["nombre"])
        self.oyente = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.oyente.bind(self._enchufe())
        os.chmod(self._enchufe(), 0o600)
        self.oyente.listen(8)
        self._guardar_sesion()

    def _enchufe(self) -> str:
        return os.path.join(self.carpeta, "s")

    def _guardar_sesion(self) -> None:
        with self._archivo:
            if self.fin.is_set():
                raise ErrorSesion("terminada")
            util.guardar_json(_ruta_sesion(), {
                "version_contrato": 1, "pid": self.driver.pid, "driver": self.config["driver"],
                "inicio": procesos.inicio(self.driver.pid),
                "supervisor": {"pid": os.getpid(), "inicio": procesos.inicio(os.getpid())},
                "carpeta": self.carpeta, "enchufe": self._enchufe() if self.oyente else None,
                "app": self.app, "desde": self.config["desde"], "accion": self.accion}, 0o600)

    def cerrar(self) -> None:
        with self._archivo:
            self.fin.set()
        if self.driver is not None:
            self.driver.terminar()
        if self.oyente is not None:
            self.oyente.close()
        sesion = util.leer_json(_ruta_sesion(), None)
        if isinstance(sesion, dict) and (sesion.get("supervisor") or {}).get("pid") == os.getpid():
            with contextlib.suppress(FileNotFoundError):
                os.unlink(_ruta_sesion())
        if self.carpeta:
            shutil.rmtree(self.carpeta, ignore_errors=True)

    # ── Bucle ──
    def atender(self) -> None:
        """Escucha hasta que algo termine la sesión: la orden, un plazo, Brida o el driver."""
        cola = select.kqueue()
        try:
            for pid in (self.driver.pid, *(proceso["pid"] for proceso in self.config["vigilados"])):
                try:
                    cola.control([select.kevent(pid, select.KQ_FILTER_PROC, select.KQ_EV_ADD, select.KQ_NOTE_EXIT)], 0, 0)
                except ProcessLookupError:
                    return
            if not all(_es_el_mismo(proceso) for proceso in self.config["vigilados"]):
                return
            cola.control([select.kevent(self.oyente.fileno(), select.KQ_FILTER_READ, select.KQ_EV_ADD)], 0, 0)
            while not self.fin.is_set():
                ahora = time.monotonic()
                quedan = min(self.inicio + self.config["duracion_s"] - ahora,
                             self.ultimo_uso + self.config["inactividad_s"] - ahora)
                if quedan <= 0:
                    return
                for evento in cola.control(None, 4, min(quedan, 1.0)):
                    if evento.filter == select.KQ_FILTER_PROC:
                        return
                    conexion, _ = self.oyente.accept()
                    threading.Thread(target=self._conexion, args=(conexion,), daemon=True).start()
        finally:
            cola.close()

    def _conexion(self, conexion: socket.socket) -> None:
        # Lo que se aprueba lleva dentro lo que hay escrito en la ventana: se redacta ya en el idioma de la persona.
        with conexion, contextlib.suppress(OSError), idioma.en_el_de_la_persona():
            conexion.settimeout(5)
            try:
                peticion = _recibir(conexion)
                respuesta = {"datos": self.responder(peticion), "error": None}
            except ErrorSesion as e:
                respuesta = {"datos": None, "error": e.a_dict()}
            except (ValueError, KeyError, TypeError):
                respuesta = {"datos": None, "error": {"codigo": "entrada", "mensaje": idioma.texto("mac_entrada")}}
            conexion.settimeout(5)
            conexion.sendall(json.dumps(respuesta, ensure_ascii=False).encode() + b"\n")
            if respuesta["error"] is None and peticion.get("op") == "cerrar":
                self.fin.set()

    def responder(self, peticion: dict) -> dict:
        operacion = peticion.get("op")
        if operacion == "cerrar":
            self.driver.cortar()   # suelta ya la acción que esté en curso
            return {"cerrada": True}
        if operacion not in ("ver", "previa", "actuar", "confirmar"):
            raise ErrorSesion("entrada")
        if not self._una.acquire(timeout=PLAZO_ACCION_S):
            raise ErrorSesion("sin_respuesta")
        try:
            self.ultimo_uso = time.monotonic()
            return getattr(self, "_" + operacion)(peticion)
        finally:
            self.ultimo_uso = time.monotonic()
            self._una.release()

    # ── Ventanas ──
    def _llamar(self, herramienta: str, argumentos: dict, plazo: float = PLAZO_ACCION_S) -> dict:
        bien, datos = self.driver.herramienta(herramienta, argumentos, plazo)
        if bien:
            return datos
        codigo, mensaje = _rechazo(datos)
        if codigo == "security_prompt_protected":
            raise ErrorSesion("aviso_del_sistema")
        if codigo in _RECHAZOS_DEL_MANIFIESTO:
            raise ErrorSesion("fuera_de_limites", app=self.app["nombre"])
        if codigo.startswith("background_") or codigo == "target_focus_unconfirmed":
            raise ErrorSesion("segundo_plano", app=self.app["nombre"])
        raise ErrorSesion("driver", detalle=mensaje or codigo or herramienta)

    def _ventanas(self) -> list[dict]:
        datos = self._llamar("list_windows", {"pid": self.pid_app})
        return [{"id": v["window_id"], "titulo": ventana.limpio(v.get("title"))} for v in datos.get("windows") or []
                if v.get("pid") == self.pid_app and isinstance(v.get("window_id"), int) and not v.get("layer")]

    def _capturar(self, ident: int) -> dict:
        return ventana.con_textos_interiores(self._llamar("get_window_state", {
            "pid": self.pid_app, "window_id": ident, "include_screenshot": False, "tree_format": "elements",
            "max_elements": MAX_ELEMENTOS}))

    def _ver(self, peticion: dict) -> dict:
        abiertas = self._ventanas()
        if not abiertas:
            raise ErrorSesion("sin_ventana", app=self.app["nombre"])
        pedida = peticion.get("ventana")
        actual = self.ventana["id"] if self.ventana else None
        elegida = next((v for v in abiertas if v["id"] == (pedida if pedida is not None else actual)), None)
        if elegida is None:
            if pedida is not None:
                raise ErrorSesion("ventana_cerrada")
            elegida = abiertas[0]
        self.captura, self.ventana = self._capturar(elegida["id"]), elegida
        contenido = "textos" if peticion.get("contenido") == "textos" else "controles"
        desde = peticion.get("desde")
        return {"app": self.app["nombre"], "ventana": elegida,
                "otras_ventanas": [v for v in abiertas if v is not elegida][:5],
                **ventana.pagina(self.captura, contenido=contenido, navegador=self.config["navegador"],
                                 buscar=str(peticion.get("buscar") or ""),
                                 desde=desde if isinstance(desde, int) and desde > 0 else 0)}

    # ── Acciones ──
    def _objetivo(self, peticion: dict) -> dict | None:
        """El control de la última vista al que apunta la referencia, o `None` si la acción va a la ventana."""
        referencia = peticion.get("control")
        if referencia is None:
            if peticion["accion"] in ("tecla", "desplazar"):
                return None
            raise ErrorSesion("falta_control")
        elementos = (self.captura or {}).get("elements") or []
        elemento = next((e for e in elementos if f"e{e.get('element_index')}" == referencia), None)
        if elemento is None:
            raise ErrorSesion("control_no_visto")
        return elemento

    def _preparar(self, peticion: dict) -> dict:
        """Comprueba la petición, busca su control en la ventana de ahora y la juzga."""
        tipo = peticion.get("accion")
        if tipo not in _ACCIONES:
            raise ErrorSesion("entrada")
        if self.ventana is None:
            raise ErrorSesion("mira_antes")
        texto, tecla = ventana.con_saltos(str(peticion.get("texto") or "")), str(peticion.get("tecla") or "")
        if tipo in ("escribir", "elegir") and not 0 < len(texto) <= MAX_TEXTO or tipo == "tecla" and tecla not in consecuencias.TECLAS:
            raise ErrorSesion("entrada")
        elemento = self._objetivo(peticion)
        # Cada acción lleva solo lo suyo: un campo de más haría juzgar o recordar algo que no se va a hacer.
        return self._en_la_ventana_de_ahora({
            "accion": tipo, "texto": texto if tipo in ("escribir", "elegir") else "", "tecla": tecla if tipo == "tecla" else "",
            "sustituir": tipo == "escribir" and peticion.get("sustituir") is True,
            "direccion": "arriba" if peticion.get("direccion") == "arriba" else "abajo", "ventana": self.ventana,
            "elemento": elemento, "distinto": ventana.distintivo(elemento, self.captura) if elemento else {}})

    def _en_la_ventana_de_ahora(self, plan: dict) -> dict:
        """El plan sobre una captura nueva: nunca se juzga, se enseña ni se ejecuta con una vista vieja."""
        captura = self._capturar(plan["ventana"]["id"])
        elemento = antes = plan["elemento"]
        if antes is not None:
            elemento = ventana.localizar(antes, plan["distinto"], captura)
            if elemento is None or elemento.get("url") != antes.get("url"):
                raise ErrorSesion("ha_cambiado")
            if elemento.get("enabled") is False:
                raise ErrorSesion("desactivado")
        plan = {**plan, "elemento": elemento, "distinto": ventana.distintivo(elemento, captura) if elemento else {}}
        clave = self._clave(plan)
        # Tabulador saca el foco del campo que lo recibe; lo demás, de cualquier otro.
        ajenos = self.a_medias if plan["tecla"] == "tabulador" else self.a_medias - {clave}
        juicio = consecuencias.accion(
            plan["accion"], elemento, texto=plan["texto"], tecla=plan["tecla"], sustituir=plan["sustituir"],
            contexto=consecuencias.Contexto(
                web=self.config["navegador"] or elemento is None and ventana.en_una_pagina(captura),
                propio=clave in self.escritos and self.escritos[clave] == (elemento or {}).get("value"), a_medias=bool(ajenos)))
        if juicio.nivel == consecuencias.VETADA:
            raise ErrorSesion(f"veto_{juicio.motivo}")
        return {**plan, "juicio": juicio, "clave": clave, "guarda_otros": bool(ajenos), "campos": ventana.campos_con_contenido(captura),
                "incompleta": bool(captura.get("truncated")),
                # Sin control, la acción la recibe lo que tenga el foco: tiene que seguir igual toda la ventana.
                "vista": [ventana.contenido(e) for e in captura.get("elements") or []] if elemento is None else []}

    @staticmethod
    def _clave(plan: dict) -> tuple:
        elemento = plan["elemento"]
        return (plan["ventana"]["id"], ventana.identidad(elemento), *plan["distinto"].values()) if elemento else ()

    def _permiso(self, peticion: dict, *, gastar: bool = False) -> dict:
        codigo = peticion.get("permiso")
        plan = self.permisos.get(codigo) if isinstance(codigo, str) else None
        if plan is None or time.monotonic() - plan["hora"] > VIGENCIA_PERMISO_S:
            raise ErrorSesion("sin_aprobar")
        if gastar:
            del self.permisos[codigo]
        return plan

    def _previa(self, peticion: dict) -> dict:
        """Lo que la persona lee antes de aprobar: el plan que guarda ese código, y no otro."""
        plan = self._permiso(peticion)
        return {"app": self.app["nombre"], "ventana": plan["ventana"]["titulo"], "accion": _para_aprobar(plan),
                "motivo": idioma.texto(f"mac_motivo_{plan['juicio'].motivo or 'confirma'}"), "contenido": _contenido(plan)}

    def _actuar(self, peticion: dict) -> dict:
        plan = self._preparar(peticion)
        if plan["juicio"].nivel != consecuencias.LIBRE:
            codigo = secrets.token_hex(8)
            self.permisos[codigo] = {**plan, "hora": time.monotonic()}
            raise ErrorSesion("pide_permiso", accion=describir(plan, MAX_TEXTO_BREVE), permiso=codigo)
        return self._ejecutar(plan)

    def _confirmar(self, peticion: dict) -> dict:
        aprobado = self._permiso(peticion, gastar=True)
        actual = next((v for v in self._ventanas() if v["id"] == aprobado["ventana"]["id"]), None)
        if actual is None:
            raise ErrorSesion("ventana_cerrada")
        plan = self._en_la_ventana_de_ahora(aprobado)
        if actual["titulo"] != aprobado["ventana"]["titulo"] or _lo_que_se_aprueba(plan) != _lo_que_se_aprueba(aprobado):
            raise ErrorSesion("ha_cambiado")
        return self._ejecutar(plan)

    def _ejecutar(self, plan: dict) -> dict:
        elemento = plan["elemento"]
        destino = ({"element_token": elemento["element_token"]} if elemento
                   else {"pid": self.pid_app, "window_id": plan["ventana"]["id"]})
        self.permisos.clear()   # la app va a cambiar: lo que esperaba permiso se pidió con otra cosa delante
        self.accion = {"tipo": plan["accion"], "nombre": ventana.nombre(elemento) if elemento else ""}
        self._guardar_sesion()
        if plan["accion"] == "pulsar":
            datos = self._llamar("click", destino)
        elif plan["accion"] == "escribir":
            datos = (self._llamar("set_value", {**destino, "value": plan["texto"]}) if plan["sustituir"]
                     else self._llamar("type_text", {**destino, "text": plan["texto"]}))
        elif plan["accion"] == "elegir":
            datos = self._llamar("set_value", {**destino, "value": plan["texto"]})
        elif plan["accion"] == "tecla":
            datos = self._llamar("press_key", {**destino, "key": consecuencias.TECLAS[plan["tecla"]]})
        else:
            datos = self._llamar("scroll", {**destino, "direction": {"arriba": "up", "abajo": "down"}[plan["direccion"]],
                                            "by": "page", "amount": 1})
        self._anotar_escrito(plan)
        # El driver dice si pudo comprobar el efecto; si no, hay que volver a mirar antes de darlo por hecho.
        return {"hecho": describir(plan, MAX_TEXTO_BREVE), "comprobado": datos.get("effect") == "confirmed"}

    def _anotar_escrito(self, plan: dict) -> None:
        """Recuerda qué campos contienen solo lo que escribió la sesión, y cuáles esperan a perder el foco para guardarlo."""
        elemento, clave = plan["elemento"], plan["clave"]
        if plan["juicio"].nivel != consecuencias.LIBRE:
            self.a_medias.clear()   # la persona ha visto lo que había en los campos y lo ha aprobado
        if (elemento or {}).get("role") not in consecuencias.CAMPOS \
                or not (plan["accion"] == "escribir" or plan["tecla"] == "borrar"):
            return
        propio = self.escritos.pop(clave, None)
        antes = "" if plan["sustituir"] else elemento.get("value") or ""
        if plan["juicio"].nivel == consecuencias.LIBRE and elemento["role"] != "AXTextArea" and not consecuencias.es_busqueda(elemento):
            self.a_medias.add(clave)
        if antes and antes != propio:
            return
        with contextlib.suppress(ErrorSesion):   # la acción ya está hecha: si no se puede leer, el campo se trata como ajeno
            ahora = ventana.localizar(elemento, plan["distinto"], self._capturar(plan["ventana"]["id"]))
            valor = (ahora or {}).get("value")
            # Si hay algo más que lo escrito, lo puso la persona o la app mientras tanto.
            if isinstance(valor, str) and plan["texto"] in ventana.con_saltos(valor) \
                    and len(valor.strip()) <= len(antes) + len(plan["texto"]):
                self.escritos[clave] = valor


def describir(plan: dict, maximo: int = MAX_TEXTO) -> str:
    texto = plan["texto"] if len(plan["texto"]) <= maximo else plan["texto"][:maximo - 1] + "…"
    control = ventana.nombre(plan["elemento"]) if plan["elemento"] else ""
    tecla = idioma.texto(f"mac_tecla_{plan['tecla']}") if plan["tecla"] else ""
    hace = "sustituir" if plan["accion"] == "escribir" and plan["sustituir"] else plan["accion"]
    sin_nombre = "" if control else "_sin_nombre"
    frase = idioma.texto(f"mac_hace_{hace}{sin_nombre}", control=control, texto=ventana.visible(texto), tecla=tecla)
    if not (distinto := plan["distinto"]):
        return frase
    return idioma.texto("mac_junto_a" if distinto["junto_a"] else "mac_repetido", accion=frase, otro=distinto["junto_a"],
                        orden=distinto["orden"], total=distinto["total"])


def _lo_que_se_aprueba(plan: dict) -> tuple:
    """Todo lo que la persona tuvo delante al decidir: si algo cambia, lo aprobado ya no es esto."""
    elemento = plan["elemento"]
    return (plan["juicio"], elemento and ventana.contenido(elemento), plan["vista"], plan["incompleta"],
            [ventana.contenido(campo) for campo in plan["campos"]] if _alcanza_a_la_ventana(plan) else [])


def _alcanza_a_la_ventana(plan: dict) -> bool:
    """Si la acción puede enviar, comprar o guardar lo que haya en los demás campos, y no solo lo de su control."""
    if plan["guarda_otros"] or plan["juicio"].motivo in ("envia", "confirma"):
        return True
    return plan["accion"] in ("pulsar", "tecla") and (plan["elemento"] or {}).get("role") not in consecuencias.CON_ESTADO


def _para_aprobar(plan: dict) -> str:
    """La acción y, si su control tiene un estado, el que tiene ahora."""
    elemento = plan["elemento"] or {}
    valor = elemento.get("value")
    if elemento.get("role") not in consecuencias.CON_ESTADO or valor in (None, ""):
        return describir(plan)
    estados = {"0": "mac_casilla_desactivada", "1": "mac_casilla_activada"}
    visto = idioma.texto(estados[str(valor)]) if str(valor) in estados else ventana.limpio(str(valor))
    return idioma.texto("mac_ahora", accion=describir(plan), valor=visto)


def _contenido(plan: dict) -> str:
    """Lo que hay escrito en los campos que alcanza la acción, entero, y un aviso si algo no se puede enseñar."""
    toda = _alcanza_a_la_ventana(plan)
    elemento = plan["elemento"]
    campos = plan["campos"] if toda else ventana.campos_con_contenido({"elements": [elemento] if elemento else []})
    lineas, quedan = [], MAX_CONTENIDO_VISTO
    for i, campo in enumerate(campos):
        if quedan <= 0:
            lineas.append(idioma.texto("mac_campos_de_mas", faltan=len(campos) - i))
            break
        nombre = ventana.nombre(campo) or idioma.texto("mac_campo_sin_nombre")
        if consecuencias.es_secreto(campo):
            lineas.append(idioma.texto("mac_campo_secreto", campo=nombre))
        else:
            valor = ventana.visible(ventana.con_saltos(str(campo["value"])))
            cabe = valor[:quedan]
            lineas.append(idioma.texto("mac_campo", campo=nombre, valor=cabe) if cabe == valor else
                          idioma.texto("mac_campo_cortado", campo=nombre, valor=cabe, faltan=len(valor) - len(cabe)))
        quedan -= len(lineas[-1])
    partes = [idioma.texto("mac_contenido"), *lineas] if lineas else []
    if toda and not lineas and plan["juicio"].motivo == "envia":
        partes.append(idioma.texto("mac_sin_contenido"))
    if toda and plan["incompleta"]:
        partes.append(idioma.texto("mac_vista_incompleta"))
    return "".join("\n" + parte for parte in partes)


def _carpeta_privada() -> str:
    """Carpeta 0700 con una ruta corta: la de un socket Unix no pasa de 104 octetos."""
    for base in (None, "/tmp"):
        carpeta = tempfile.mkdtemp(prefix="mac-", dir=base)
        if len(os.path.join(carpeta, "s").encode()) < 100:
            return carpeta
        os.rmdir(carpeta)
    raise ErrorSesion("driver", detalle="socket")


def _recibir(conexion: socket.socket) -> dict:
    datos = b""
    while not datos.endswith(b"\n"):
        trozo = conexion.recv(65536)
        if not trozo or len(datos) + len(trozo) > MAX_PETICION:
            raise ValueError("petición incompleta o demasiado grande")
        datos += trozo
    peticion = json.loads(datos)
    if not isinstance(peticion, dict):
        raise ValueError("la petición no es un objeto")
    return peticion


def supervisar() -> int:
    """Proceso del supervisor: lee su configuración, abre la sesión, avisa a quien la pidió y atiende hasta el final."""
    config = json.loads(sys.stdin.readline())
    aviso = os.fdopen(os.dup(1), "w", encoding="utf-8")
    nulo = os.open(os.devnull, os.O_RDWR)
    for descriptor in (0, 1, 2):
        os.dup2(nulo, descriptor)
    supervisor = Supervisor(config)

    def parar(*_):
        if not supervisor.fin.is_set():   # si ya se está cerrando, que termine de limpiar
            supervisor.fin.set()
            raise SystemExit(0)

    for senal in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(senal, parar)
    cerrojo = os.open(_ruta_cerrojo(), os.O_CREAT | os.O_RDWR, 0o600)
    error = None
    try:
        try:
            fcntl.flock(cerrojo, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise ErrorSesion("ocupada") from None
        try:
            supervisor.abrir()
            print(json.dumps({"error": None}), file=aviso, flush=True)
            aviso.close()
            supervisor.atender()
        finally:
            supervisor.cerrar()
    except ErrorSesion as e:
        error = e.a_dict()
    except OSError as e:
        error = ErrorSesion("driver", detalle=e.strerror or type(e).__name__).a_dict()
    finally:
        os.close(cerrojo)
    if error is not None and not aviso.closed:
        with contextlib.suppress(OSError):
            print(json.dumps({"error": error}, ensure_ascii=False), file=aviso, flush=True)
    return 0 if error is None else 1


# ── Quien pide la sesión ─────────────────────────────────────────────────────────────────────────

def _ruta_sesion() -> str:
    return rutas.estado(cua_driver._RUTA_SESION)


def _ruta_cerrojo() -> str:
    return rutas.estado("cua-driver-sesion.lock")


def _es_el_mismo(proceso: dict | None) -> bool:
    """¿Sigue vivo ese proceso y no otro que heredó su PID?"""
    pid = (proceso or {}).get("pid")
    return isinstance(pid, int) and pid > 1 and proceso.get("inicio") is not None \
        and procesos.inicio(pid) == proceso["inicio"] and not procesos.es_zombi(pid)


def sesion() -> dict | None:
    """La sesión abierta. Si su supervisor murió sin poder cerrar, retira lo que dejó y no hay sesión."""
    datos = util.leer_json(_ruta_sesion(), None)
    if not isinstance(datos, dict):
        return None
    if _es_el_mismo(datos.get("supervisor")):
        return datos
    _retirar_restos(datos)
    return None


def _retirar_restos(datos: dict) -> None:
    with util.cerrojo(rutas.estado("cua-driver-restos.lock")):
        actual = util.leer_json(_ruta_sesion(), None)
        if not isinstance(actual, dict) or actual.get("supervisor") != datos.get("supervisor"):
            return   # otra consulta ya lo retiró, o hay una sesión nueva
        if _es_el_mismo({"pid": datos.get("pid"), "inicio": datos.get("inicio")}):
            with contextlib.suppress(ProcessLookupError, PermissionError):
                os.killpg(datos["pid"], signal.SIGKILL)
        carpeta = datos.get("carpeta")
        if isinstance(carpeta, str) and os.path.basename(carpeta).startswith("mac-") and not os.path.islink(carpeta):
            shutil.rmtree(carpeta, ignore_errors=True)
        with contextlib.suppress(FileNotFoundError):
            os.unlink(_ruta_sesion())


def _duenio() -> dict | None:
    """La app que está detrás de esta orden: el antepasado más alto por debajo de launchd."""
    pid, elegido = os.getppid(), None
    while pid > 1:
        if (marca := procesos.inicio(pid)) is not None:
            elegido = {"pid": pid, "inicio": marca}
        pid = (procesos_bsd([pid]).get(pid) or (0,))[0]
    return elegido


def brida() -> dict | None:
    """El proceso de la app Brida, si está en marcha. Ni la barra de menús ni las órdenes del backend cuentan."""
    propia = rutas.app_contenedora()
    paquetes = [propia] if propia else [os.path.join(carpeta, "Brida.app") for carpeta in rutas.CARPETAS_APLICACIONES]
    ejecutables = {os.path.realpath(os.path.join(paquete, "Contents", "MacOS", "Brida")) for paquete in paquetes}
    for pid in procesos_bsd():
        if procesos.ruta_ejecutable(pid) in ejecutables and (marca := procesos.inicio(pid)) is not None:
            return {"pid": pid, "inicio": marca}
    return None


def abrir(bundle_id: str, nombre: str, *, navegador: bool = True, duracion_s: int = DURACION_S,
          inactividad_s: int = INACTIVIDAD_S, duenio: dict | None = None) -> dict:
    """Abre la sesión sobre una app. Falla si ya hay otra, si Brida no está en marcha, si falta el driver o si no se deja
    acotar. En un `navegador`, todo lo que no sea desplazarse pide permiso."""
    juicio = consecuencias.app(bundle_id)
    if juicio.nivel != consecuencias.LIBRE:
        raise ErrorSesion(f"veto_{juicio.motivo}", app=nombre)
    if sesion() is not None:
        raise ErrorSesion("ocupada")
    en_marcha = brida()
    if en_marcha is None:
        raise ErrorSesion("sin_brida")
    copia = cua_driver.detectar()["copia"]
    if copia is None:
        raise ErrorSesion("sin_driver")
    config = {"bundle_id": bundle_id, "nombre": nombre, "driver": copia["ruta"], "anfitrion": os.environ.get(_ANFITRION),
              "duracion_s": duracion_s, "inactividad_s": inactividad_s, "navegador": navegador,
              "vigilados": [en_marcha, *filter(None, [duenio or _duenio()])],
              "desde": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    os.makedirs(os.path.dirname(_ruta_sesion()), exist_ok=True)
    proceso = subprocess.Popen(rutas.orden_python("gestor_modelos.cua_cliente", "--supervisor"), stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True,
                               cwd=rutas.cwd_seguro(), env=_entorno_supervisor())
    try:
        proceso.stdin.write(json.dumps(config).encode() + b"\n")
        proceso.stdin.close()
        listos, _, _ = select.select([proceso.stdout], [], [], PLAZO_ARRANQUE_S * 2)
        respuesta = json.loads(proceso.stdout.readline() or b"null") if listos else None
    except (OSError, ValueError):
        respuesta = None
    finally:
        proceso.stdout.close()
    if not isinstance(respuesta, dict):
        with contextlib.suppress(ProcessLookupError):
            proceso.terminate()
        with contextlib.suppress(subprocess.TimeoutExpired):
            proceso.wait(ESPERA_CIERRE_S * 3)
        sesion()   # retira lo que quedara a medias
        raise ErrorSesion("sin_respuesta")
    if respuesta["error"]:
        proceso.wait()
        raise ErrorSesion(**respuesta["error"])
    return sesion() or {}


def _entorno_supervisor() -> dict:
    paquete = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    return {**os.environ, "PYTHONPATH": paquete}


def pedir(operacion: str, *, plazo: float = PLAZO_ACCION_S * 3, **campos) -> dict:
    """Pide algo a la sesión abierta y espera su respuesta."""
    abierta = sesion()
    if abierta is None or not abierta.get("enchufe"):
        raise ErrorSesion("sin_sesion")
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conexion:
            conexion.settimeout(plazo)
            conexion.connect(abierta["enchufe"])
            conexion.sendall(json.dumps({"op": operacion, **campos}, ensure_ascii=False).encode() + b"\n")
            with conexion.makefile("rb") as lectura:
                respuesta = json.loads(lectura.readline(MAX_LINEA))
    except (OSError, ValueError):
        raise ErrorSesion("terminada") from None
    if respuesta["error"]:
        raise ErrorSesion(**respuesta["error"])
    return respuesta["datos"]


def cerrar() -> dict:
    """Termina la sesión y no vuelve hasta que no queda nada de ella. Sin sesión, no hace nada."""
    abierta = sesion()
    if abierta is None:
        return {"cerrada": False}
    supervisor, espera = abierta["supervisor"], ESPERA_CIERRE_S * 3
    try:
        pedir("cerrar", plazo=PLAZO_CERRAR_S)
    except ErrorSesion:   # aún no escucha o está bloqueado
        espera = ESPERA_CIERRE_S
        if _es_el_mismo(supervisor):
            with contextlib.suppress(ProcessLookupError):
                os.kill(supervisor["pid"], signal.SIGTERM)
    limite = time.monotonic() + espera
    while _es_el_mismo(supervisor) and time.monotonic() < limite:
        time.sleep(0.05)
    if _es_el_mismo(supervisor):
        with contextlib.suppress(ProcessLookupError):
            os.kill(supervisor["pid"], signal.SIGKILL)
        while _es_el_mismo(supervisor):
            time.sleep(0.05)
    sesion()   # si no pudo limpiar él, se limpia aquí
    return {"cerrada": True}


if __name__ == "__main__":
    sys.exit(supervisar() if sys.argv[1:] == ["--supervisor"] else 2)
