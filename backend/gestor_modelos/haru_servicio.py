"""Conversación full-duplex como servicio en loopback, bajo demanda, con Haru-4B (haru-mlx) o, si la persona lo elige, con Fish
Realtime1-Mini (`fish_conversacion`).

`haru-servicio iniciar --json-stdin` `{version_contrato: 1, referencia, consentimiento, sistema?, modelo?,
texto_referencia?}`:
- `modelo`: `haru` (el predeterminado); `fish`, que además pide `texto_referencia`: lo que se dice en la grabación; o
  `sherry` (`sherry_conversacion`), que tiene voces propias y no usa grabación: admite `voz` y, según quién `contesta`,
  `nombres` y `solo_voz` (`asistente`, el predeterminado) o `sistema` (`sherry`: conversa ella, sin herramientas). Con el
  Asistente, si cabe, Sherry es también su modelo mientras se habla: la respuesta trae `modelo_asistente` `{url, id, contexto}`, la
  dirección a la que omp tiene que preguntar. Con `sherry` puede salir `aplazado` con `preparando` (de 0 a 1): sus piezas se están
  creando y hay que repetir;
- `referencia`: la voz con la que hablará Haru (Haru no trae voces): WAV, FLAC o MP3 de hasta 64 MB bajo
  AI/generaciones del almacenamiento (el fabricante recomienda de unos segundos a 3 min de habla limpia; haru_mlx usa como mucho
  `reference_seconds`); como reproduce la voz de una persona, exige `consentimiento` «propia» o «autorizada»;
- `sistema`: instrucciones de la conversación (hasta 2000 caracteres), con las exclusiones fijas (menores con
  contenido sexual; y, como la voz es de una persona real, nada sexual);
- arranca solo si el motor está instalado, sus pesos están en el almacenamiento y cabe en memoria sin desplazar a nadie.
Devuelve la URL del WebSocket (`/v1/duplex`) y el token de la sesión (cabecera `X-Gestor-Token`). Se apaga solo tras
`REPOSO_S` sin conexiones; `parar` y `estado` como el servicio de voz.

Exclusiones: las de `generar` en `sistema` y, como la voz es de una persona real, nada sexual. En la conversación, el
ejecutor comprueba con los mismos patrones el texto que va diciendo Haru, por palabras completas, antes de enviar el
audio de cada trama, y corta si coincide. Límite que se documenta: lo que dice el usuario no se filtra, y una palabra
excluida puede sonar una trama (133 ms) antes de completarse si su audio se adelanta a su texto.
"""
from __future__ import annotations

import contextlib
import json
import os
import secrets
import shutil
import signal
import subprocess
import time

from . import cantidades, fish_conversacion, idioma, procesos, rutas, sherry_conversacion, sherry_modelo, util, voz_servicio
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
REPOSO_S = 600
# Sherry entera ocupa 34 GB: si la app se cierra o falla, no se quedan diez minutos esperándola.
REPOSO_SHERRY_S = 60
ESPERA_ARRANQUE_S = 300
MAX_SISTEMA = 2000
CABECERA = "X-Gestor-Token"
HARU = "haru"
CLAVES = {"version_contrato", "referencia", "consentimiento", "sistema", "modelo", "texto_referencia"}
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "haru_servicio_ejecutor.py")


def _estado_ruta() -> str:
    return rutas.estado("haru-servicio.json")


def _token_ruta() -> str:
    # En el estado del gestor (disco interno), no en el almacenamiento de datos: ese volumen no aplica propietarios.
    ruta = rutas.estado("haru-servicio.token")
    rutas.asegurar_firmas()  # carpeta de firmas del HOME, 0700
    return ruta

def _guardar_token(token: str) -> None:
    rutas.escribir_sensible(_token_ruta(), token, 0o600)


def _carpeta() -> str:
    return os.path.join(rutas.GENERACIONES, ".haru")


def _salida(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "url_tiempo_real": None, "cabecera_token": CABECERA,
            "token": None, "modelo": None, "pid": None, "reposo_s": REPOSO_S, "muestreo_hz": 24000,
            "muestras_por_trama": 3200, "aplazado": None, "error": None}
    base.update(campos)
    return base


def estado() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if not reg:
        return _salida("parado")
    if not voz_servicio._vivo(reg):
        return parar()          # se apagó solo (reposo): no quedan ni el token ni la copia de la voz
    token_ruta = _token_ruta()
    token = open(token_ruta, encoding="utf-8").read().strip() if os.path.isfile(token_ruta) else None
    return _salida("activo", url_tiempo_real=f"ws://127.0.0.1:{reg['puerto']}/v1/duplex", token=token,
                   modelo=reg.get("modelo"), pid=reg["pid"])


def _validar(datos) -> tuple[str, str, str, str, str]:
    """La referencia, su consentimiento, las instrucciones, el modelo y lo que dice la grabación."""
    from . import eleccion_generacion, generar
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or set(datos) - CLAVES \
            or datos.get("modelo", HARU) not in (HARU, fish_conversacion.ID):
        raise generar.ErrorEntrada("entrada", "{version_contrato: 1, referencia, consentimiento, sistema?, modelo?, "
                                              "texto_referencia?}")
    if datos.get("consentimiento") not in generar.CONSENTIMIENTOS:
        raise generar.ErrorEntrada("consentimiento", "la voz de la conversación es la de la referencia: "
                                                     "consentimiento «propia» o «autorizada»")
    sistema = generar._texto(datos, "sistema", False)
    if len(sistema) > MAX_SISTEMA:
        raise generar.ErrorEntrada("entrada", f"sistema: hasta {MAX_SISTEMA} caracteres")
    modelo = datos.get("modelo", HARU)
    dicho = generar._texto(datos, "texto_referencia", False).strip() if modelo == fish_conversacion.ID else ""
    if modelo == fish_conversacion.ID and not 0 < len(dicho) <= fish_conversacion.MAX_TEXTO_REFERENCIA:
        raise generar.ErrorEntrada("entrada", idioma.texto("fish_texto_referencia"))
    if generar.comprobar_contenido([sistema, dicho], []) or any(generar.es_sexual(generar._normal(t)) for t in (sistema, dicho)):
        raise generar.ErrorEntrada("contenido", "la conversación usa la voz de una persona real: sin contenido sexual")
    ruta = datos.get("referencia")
    if isinstance(ruta, str) and eleccion_generacion.RE_ENTRADA.match(ruta):   # el id de lo que se generó o se añadió
        try:
            ruta = eleccion_generacion.ruta_de(ruta, "audio")
        except eleccion_generacion.SinPropuesta as falta:
            raise generar.ErrorEntrada("entrada", str(falta)) from None
    if not isinstance(ruta, str) or os.path.islink(ruta):
        raise generar.ErrorEntrada("entrada", "referencia: una ruta (sin enlaces)")
    real, raiz = os.path.realpath(ruta), os.path.realpath(rutas.GENERACIONES)
    if os.path.commonpath([real, raiz]) != raiz or not os.path.isfile(real) \
            or not 0 < os.path.getsize(real) <= generar.MAX_AUDIO_BYTES or not generar._tipo_audio(real):
        raise generar.ErrorEntrada("entrada", f"referencia: WAV, FLAC o MP3 de hasta {cantidades.disco(generar.MAX_AUDIO_BYTES)} bajo "
                                   f"AI/generaciones {nombre_visible('de')}")
    return real, datos["consentimiento"], sistema, modelo, dicho


def memoria_bytes(carpeta: str) -> int:
    """Lo que ocupa Haru cargado: sus pesos y el espacio de trabajo."""
    ocupa = sum(os.path.getsize(ruta) for n in os.listdir(carpeta) if os.path.isfile(ruta := os.path.join(carpeta, n)))
    return int(ocupa * 1.4 + 3 * 1024 ** 3)


def _validar_sherry(datos) -> dict | None:
    """Qué se le pide a Sherry, que no usa grabación; `None` si se pide otro modelo."""
    from . import generar
    if not isinstance(datos, dict) or datos.get("modelo") != sherry_conversacion.ID:
        return None
    contesta = datos.get("contesta", sherry_conversacion.ASISTENTE)
    propio = {sherry_conversacion.ASISTENTE: {"nombres", "solo_voz"}, sherry_conversacion.SHERRY: {"sistema"}}.get(contesta) \
        if isinstance(contesta, str) else None
    if datos.get("version_contrato") != VERSION_CONTRATO or not propio or type(datos.get("solo_voz", False)) is not bool \
            or set(datos) - {"version_contrato", "modelo", "contesta", "voz"} - propio:
        raise generar.ErrorEntrada("entrada", "{version_contrato: 1, modelo: sherry, contesta?: asistente|sherry, voz?, "
                                              "nombres? y solo_voz? (asistente), sistema? (sherry)}")
    voz, nombres = sherry_conversacion.validar(datos)
    sistema = generar._texto(datos, "sistema", False)
    if len(sistema) > MAX_SISTEMA:
        raise generar.ErrorEntrada("entrada", f"sistema: hasta {MAX_SISTEMA} caracteres")
    if motivo := generar.comprobar_contenido([sistema], []):
        raise generar.ErrorEntrada("contenido", str(motivo))
    return {"contesta": contesta, "voz": voz, "nombres": nombres, "sistema": sistema, "solo_voz": datos.get("solo_voz", False)}


def _preparar_sherry(pedido: dict, memoria) -> dict:
    if pedido["contesta"] == sherry_conversacion.SHERRY:
        return sherry_conversacion.preparar_entera(pedido["voz"])
    return sherry_conversacion.preparar_asistente(pedido["voz"], pedido["nombres"], solo_voz=pedido["solo_voz"], memoria=memoria)


def _preparar_haru() -> dict:
    from . import generar, motores
    binario = motores.binario("haru-mlx")
    if not binario or not os.path.isfile(binario):
        raise generar.ErrorEntrada("motor", "haru-mlx no está instalado")
    try:
        carpeta = generar._pesos_motor("haru-mlx")["haru"]
    except RuntimeError as e:
        raise generar.ErrorEntrada("recurso", str(e)[:300]) from e
    return {"python": binario, "modelo": "higurashi-ai/Haru-4B",
            "memoria_bytes": memoria_bytes(carpeta),
            "conf": {"conversador": HARU, "modelo": carpeta,
                     "codigo": os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(binario))), "haru")}}


def iniciar(datos, *, lanzar=None, memoria=None) -> dict:
    """Arranca el servicio con el cerrojo de turno de su motor tomado (el mismo que toma `_turno` de una
    generación) durante el arranque, cubierto por la reserva de carga: si la carga lo tiene, espera como mucho
    `SERVICIO_TURNO_ESPERA_S` y luego devuelve aplazado. El hijo recibe el fd con pass_fds y lo cierra al empezar a
    servir; desde ahí toma el propio cerrojo —con el camino de `cerrojo`— durante cada conversación."""
    from . import generar, motores
    try:
        de_sherry = _validar_sherry(datos)
        real, consentimiento, sistema, conversador, dicho = de_sherry and (None, None, de_sherry["sistema"], sherry_conversacion.ID, "") \
            or _validar(datos)
    except generar.ErrorEntrada as e:
        return _salida("parado", error={"codigo": e.codigo, "mensaje": str(e)})
    if estado()["estado"] == "activo":
        return _salida("parado", error={"codigo": "ocupado", "mensaje": idioma.texto("conversacion_activa")})
    motor = {fish_conversacion.ID: fish_conversacion.MOTOR, sherry_conversacion.ID: sherry_conversacion.MOTOR}.get(
        conversador, "haru-mlx")
    # Cerrojo de turno del servicio (el mismo que toma `_turno` de una generación con su motor): se toma antes
    # de cualquier otro trabajo, durante el arranque del servicio, y se pasa al hijo con pass_fds para que se
    # libere en cuanto el hijo empiece a servir; desde entonces el hijo lo toma por conversación. Mientras lo hay,
    # la carga no puede pasar la reserva; ver `carga._reserva_generacion`.
    fd = generar.cerrojo_de_servicio(motor)
    if fd is None:
        return _salida("aplazado", aplazado={"motivo": idioma.texto("conversacion_motor_en_uso", motor=motor)})
    try:
        try:
            listo = _preparar_sherry(de_sherry, memoria or generar.memoria_suficiente) if de_sherry else \
                fish_conversacion.preparar() if conversador == fish_conversacion.ID else _preparar_haru()
        except generar.ErrorEntrada as e:
            return _salida("parado", error={"codigo": e.codigo, "mensaje": str(e)})
        except sherry_conversacion.EnPreparacion as e:
            return _salida("aplazado", aplazado={"motivo": str(e), "preparando": e.parte})
        python, modelo = listo["python"], listo["modelo"]
        # Sherry entera carga otro Qwen4 y se mide como cualquier creación; hablar con el modelo de siempre, no.
        de_viva_voz = bool(de_sherry) and de_sherry["contesta"] == sherry_conversacion.ASISTENTE and not listo.get("modelo_asistente")
        ok, motivo = (memoria or (generar.memoria_para_hablar if de_viva_voz else generar.memoria_suficiente))(listo["memoria_bytes"])
        if not ok:
            return _salida("aplazado", aplazado={"motivo": motivo if de_viva_voz else f"{motivo}; no se desplazó a nadie"})
        puerto = voz_servicio._puerto()
        if not puerto:
            return _salida("parado", error={"codigo": "puerto", "mensaje": "no hay puerto libre en 8740-8759"})
        del_asistente = None
        if listo.get("modelo_asistente"):
            puerto_modelo, clave_modelo = voz_servicio._puerto(puerto), secrets.token_urlsafe(32)
            if not puerto_modelo:
                return _salida("parado", error={"codigo": "puerto", "mensaje": "no hay puerto libre en 8740-8759"})
            listo["conf"] |= {"puerto_modelo": puerto_modelo, "clave_modelo": clave_modelo}
            del_asistente = {"url": f"http://127.0.0.1:{puerto_modelo}/{clave_modelo}/v1", "id": sherry_modelo.ID,
                             "contexto": sherry_modelo.CONTEXTO}
        os.makedirs(_carpeta(), mode=0o700, exist_ok=True)
        referencia = None
        if real:
            referencia = os.path.join(_carpeta(), "referencia" + os.path.splitext(real)[1].lower())
            shutil.copyfile(real, referencia)
            os.chmod(referencia, 0o600)
        token = secrets.token_urlsafe(32)
        _guardar_token(token)
        conf = {**listo["conf"], "puerto": puerto, "token": token, "referencia": referencia, "texto_referencia": dicho,
                "sistema": sistema, "reposo_s": REPOSO_SHERRY_S if de_sherry else REPOSO_S,
                # Con la voz de una persona real, nada sexual (cubre también menores con contenido sexual); con una voz que
                # no es de nadie, solo lo que no se dice nunca.
                "exclusiones": generar.patrones_sexuales() if real else generar.patrones_menores(),
                # Cerrojo de turno: `iniciar` lo cubre durante el arranque y lo pasa al hijo con pass_fds; el hijo
                # cierra ese fd al empezar a servir y toma el propio cerrojo en cada conversación.
                "cerrojo": generar._cerrojo_motor(motor), "cerrojo_fd": fd.descriptor}
        env = generar.entorno_generacion(_carpeta(), HF_HUB_OFFLINE="1",
                                         **motores.entorno_aislado(os.path.join(_carpeta(), "aislado")))
        if lanzar:
            pid = lanzar(python, conf, env)
        else:
            with util.abrir_privado(os.path.join(env["TMPDIR"], "haru-servicio.log"), "w") as log:
                proc = subprocess.Popen([python, "-I", "-B", EJECUTOR], env=env, stdin=subprocess.PIPE, stdout=log,
                                        stderr=subprocess.STDOUT, cwd=env["TMPDIR"], start_new_session=True, text=True,
                                        pass_fds=(fd.descriptor,))
            proc.stdin.write(json.dumps(conf, ensure_ascii=False))
            proc.stdin.close()
            pid = proc.pid
            inicio = time.monotonic()
            while time.monotonic() - inicio < ESPERA_ARRANQUE_S and not procesos.escucha(puerto):
                if proc.poll() is not None:
                    parar()
                    return _salida("parado", error={"codigo": "arranque", "mensaje": idioma.texto("conversacion_salio", codigo=proc.returncode)})
                time.sleep(0.5)
            if not procesos.escucha_el_proceso(puerto, pid):
                parar_proc = proc
                with contextlib.suppress(OSError):
                    os.killpg(parar_proc.pid, signal.SIGTERM)
                parar()
                return _salida("parado", error={"codigo": "puerto", "mensaje": "otro proceso ocupó el puerto del servicio; "
                                                                              "no se le da el token"})
        util.guardar_json(_estado_ruta(), {"pid": pid, "inicio": procesos.inicio(pid), "puerto": puerto,
                                           "conversador": conversador, "modelo": modelo, "consentimiento": consentimiento,
                                           "arrancado": time.strftime("%F %T")}, 0o600)
        return _salida("activo", url_tiempo_real=f"ws://127.0.0.1:{puerto}/v1/duplex", token=token,
                       modelo=modelo, pid=pid, **({"modelo_asistente": del_asistente} if del_asistente else {}))

    finally:
        # El fd se pasó al hijo con pass_fds: el hijo cierra su propia copia en cuanto empieza a servir y el flock
        # se libera entonces; el cierre de la copia del gestor es la última que asegura la liberación. NO se hace
        # LOCK_UN aquí: eso liberaría el flock del hijo antes de tiempo.
        generar.soltar_cerrojo_servicio(fd)


def parar() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if reg and voz_servicio._vivo(reg):
        try:
            os.killpg(int(reg["pid"]), signal.SIGTERM)
        except OSError:
            pass
        for _ in range(40):
            if not procesos.vivo(int(reg["pid"])):
                break
            time.sleep(0.25)
    with contextlib.suppress(OSError):
        os.unlink(_token_ruta())
    for n in tuple(x for x in (os.listdir(_carpeta()) if os.path.isdir(_carpeta()) else []) if x.startswith("referencia")):
        try:
            os.unlink(os.path.join(_carpeta(), n))
        except OSError:
            pass
    try:
        os.unlink(_estado_ruta())
    except OSError:
        pass
    return _salida("parado")
