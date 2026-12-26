"""Voz en tiempo real (dictado y voz hablada por mlx-audio) como servicio en loopback, bajo demanda.

`voz-servicio iniciar --json` arranca `voz_servicio_ejecutor.py` en el entorno de mlx-audio, solo si:
- mlx-audio está instalado;
- hay un modelo de dictado en la caché de HF (`voz_eleccion` elige cuál, y también la voz que responde);
- cabe en memoria sin desplazar a nadie (la misma puerta que `generar`), con los dos modelos sumados.

Devuelve la URL del WebSocket y el token de esta sesión (cabecera `X-Gestor-Token`). El servicio se apaga solo tras
`REPOSO_S` sin uso; `voz-servicio parar --json` lo para antes y `voz-servicio estado --json` dice si está vivo.
El token es efímero: vive en un archivo 0600 del HOME (carpeta privada de secretos, nunca el volumen) mientras el servicio vive y no es ninguna credencial del
usuario.

`voz-servicio iniciar-tts --json` arranca el mismo servicio solo con la voz elegida (TTS caliente para la voz manos libres): el audio va en la respuesta de
`/v1/audio/speech`, en memoria, sin trabajo efímero. Si el servicio vivo no sirve lo que se pide, o la elección cambió, se para y se arranca de nuevo.

`dictado` y `tts` describen lo que sirve: alias para las peticiones, modelo, nombre, voces, voz e idioma. Quien llama los
usa tal cual y no necesita conocer ninguna familia de modelos."""
from __future__ import annotations

import contextlib
import json
import os
import secrets
import signal
import socket
import subprocess
import time

from . import bibliotecas, idioma, procesos, rutas, util, voz_eleccion
from .almacenamiento_config import nombre_visible
from .voz_ejecutor import TIPOS_MODELO

VERSION_CONTRATO = 1
PUERTOS = range(8740, 8760)
REPOSO_S = 600
ESPERA_ARRANQUE_S = 180
DESCARGA_S = 120
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voz_servicio_ejecutor.py")
CABECERA = "X-Gestor-Token"


def _estado_ruta() -> str:
    return rutas.estado("voz-servicio.json")


def _token_ruta() -> str:
    # En el estado del gestor (disco interno), no en la biblioteca: ese volumen no aplica propietarios.
    ruta = rutas.estado("voz-servicio.token")
    rutas.asegurar_firmas()  # carpeta de firmas del HOME, 0700
    return ruta

def _guardar_token(token: str) -> None:
    rutas.escribir_sensible(_token_ruta(), token, 0o600)


def _salida(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "url_tiempo_real": None, "url_http": None,
            "cabecera_token": CABECERA, "token": None, "modelo": None, "pid": None, "reposo_s": REPOSO_S,
            "aplazado": None, "error": None, "modelo_tts": None, "voces_tts": [], "dictado": None, "tts": None}
    base.update(campos)
    return base


def _vivo(registro: dict) -> bool:
    pid = int(registro.get("pid") or 0)
    if pid <= 0 or not procesos.vivo(pid):
        return False
    return procesos.inicio(pid) == registro.get("inicio") and procesos.escucha(int(registro.get("puerto") or 0))


def _puerto(ademas_de: int | None = None) -> int | None:
    for p in PUERTOS:
        if p == ademas_de:
            continue
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", p)) != 0:
                return p
    return None


def _elegidos(solo_tts: bool) -> tuple[dict | None, dict | None]:
    """Las fichas del dictado y de la voz que tocan ahora."""
    from . import generar
    instalados = generar.recursos()
    return (None if solo_tts else voz_eleccion.elegir("dictado", recursos=instalados),
            voz_eleccion.elegir("tts", recursos=instalados))


def _snapshot(modelo: str) -> str:
    repo, rev = modelo[3:].split("@", 1)
    return bibliotecas.snapshot(repo, rev)


def _activo(reg: dict, token: str | None) -> dict:
    dictado, tts = reg.get("dictado"), reg.get("tts")
    return _salida("activo", url_tiempo_real=f"ws://127.0.0.1:{reg['puerto']}/v1/realtime" if dictado else None,
                   url_http=f"http://127.0.0.1:{reg['puerto']}", token=token, modelo=reg.get("modelo"),
                   pid=reg["pid"], modelo_tts=(tts or {}).get("alias"), voces_tts=list((tts or {}).get("voces") or []),
                   dictado=dictado, tts=tts)


def estado() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if not reg or not _vivo(reg):
        return _salida("parado")
    token = open(_token_ruta(), encoding="utf-8").read().strip() if os.path.isfile(_token_ruta()) else None
    return _activo(reg, token)


def iniciar(*, lanzar=None, memoria=None) -> dict:
    """Arranca con el cerrojo de la migración de runtimes tomado: si se está moviendo mlx-audio a la biblioteca, no arranca;
    y si arranca antes, la migración lo ve activo y se aplaza. Además toma el cerrojo de turno de mlx-audio
    (el mismo que una generación) durante el arranque —lo cubre la reserva de carga— y lo pasa al hijo con pass_fds
    para que se libere en cuanto el hijo empiece a servir; desde ahí el hijo lo toma solo por carga del modelo."""
    return _con_cerrojo(lambda: _iniciar(lanzar=lanzar, memoria=memoria, solo_tts=False))


def iniciar_tts(*, lanzar=None, memoria=None) -> dict:
    """El servicio con la voz sola, para decir respuestas sin un proceso ni un WAV por frase."""
    return _con_cerrojo(lambda: _iniciar(lanzar=lanzar, memoria=memoria, solo_tts=True))


def iniciar_banco(trabajo: str, dictado: dict | None, tts: dict | None, *, lanzar=None, memoria=None) -> dict:
    """El servicio con los modelos que mide `voz_banco`. Mientras vive, `iniciar` e `iniciar_tts` esperan.
    Si alguien está arrancando la voz, espera a que acabe y no la toca."""
    return _con_cerrojo(lambda: _iniciar(lanzar=lanzar, memoria=memoria, fichas=(dictado, tts), banco=trabajo),
                        espera_s=ESPERA_ARRANQUE_S, banco=trabajo)


def parar_banco(trabajo: str) -> None:
    """Para el servicio solo si es el de esa medida. Con el cerrojo de arranque: si el suyo murió, una persona puede
    estar arrancando otro. Sin el cerrojo no se toca nada; el servicio se apaga solo al quedar en reposo."""
    from . import migracion
    with migracion.cerrojo_de_arranque(espera_s=ESPERA_ARRANQUE_S) as libre:
        if libre and (util.leer_json(_estado_ruta(), None) or {}).get("banco") == trabajo:
            parar()


def en_banco() -> str | None:
    """El trabajo de medida que usa el servicio ahora. Un servicio que dejó un banco interrumpido no cuenta."""
    from . import trabajos
    reg = util.leer_json(_estado_ruta(), None) or {}
    if not reg.get("banco") or not _vivo(reg):
        return None
    trabajo = trabajos.leer(str(reg["banco"]))
    return reg["banco"] if trabajo and trabajo.get("estado") == "en_curso" and trabajos.vivo(trabajo) else None


def bytes_residentes() -> int:
    """Los pesos que sirve el servicio vivo (dictado y voz)."""
    reg = util.leer_json(_estado_ruta(), None) or {}
    return sum(int((reg.get(uso) or {}).get("bytes") or 0) for uso in voz_eleccion.USOS) if reg and _vivo(reg) else 0


def _sirve(reg: dict, solo_tts: bool, dictado: dict | None, tts: dict | None) -> bool:
    """Si el servicio vivo ya tiene los modelos y la voz elegidos para este uso."""
    def igual(uso: str, ficha: dict | None) -> bool:
        viva = reg.get(uso) or {}
        return all(viva.get(k) == (ficha or {}).get(k) for k in ("modelo", "voz"))
    return igual("tts", tts) and (solo_tts or (bool(dictado) and igual("dictado", dictado)))


def _con_cerrojo(accion, espera_s: float = 0.05, banco: str | None = None) -> dict:
    from . import migracion, voz_banco
    with migracion.cerrojo_de_arranque(espera_s) as libre:
        if not libre:
            if voz_banco.activo() not in (None, banco):   # una medida arranca o para el suyo, quizá aún sin registrar
                return _salida("aplazado", aplazado={"motivo": idioma.texto("voz_midiendo")})
            return _salida("parado", error={"codigo": "migracion",
                                            "mensaje": f"se está moviendo mlx-audio {nombre_visible('a')}; inténtalo cuando termine"})
        return accion()


def _iniciar(*, lanzar=None, memoria=None, solo_tts: bool = False, fichas=None, banco: str | None = None) -> dict:
    from . import generar, motores
    if banco is None and en_banco():
        return _salida("aplazado", aplazado={"motivo": idioma.texto("voz_midiendo")})
    actual = estado()
    if actual["estado"] == "activo":
        if banco:   # el banco nunca toca un servicio que ya estaba en marcha: espera
            return _salida("aplazado", aplazado={"codigo": "en_uso", "motivo": idioma.texto("voz_banco_en_uso")})
        if _sirve(util.leer_json(_estado_ruta(), None) or {}, solo_tts, *_elegidos(solo_tts)):
            return actual
        parar()   # arrancó para otro uso o con otros modelos: se rehace con lo que hace falta ahora
    # Cerrojo de turno del servicio (el mismo de una generación con mlx-audio): se toma antes de cualquier
    # otro trabajo, durante el arranque del servicio, y se pasa al hijo con pass_fds para que el hijo lo suelte
    # en cuanto empiece a servir; el hijo vuelve a tomarlo por carga del modelo. Mientras lo hay, la carga no
    # puede pasar la reserva y las generaciones se aplaza; ver `carga._reserva_generacion`.
    fd = generar.cerrojo_de_servicio("mlx-audio")
    if fd is None:
        return _salida("aplazado", aplazado={"motivo": "«mlx-audio» está en uso por una carga, una generación o un "
                                                     "servicio de voz; espere a que termine y reintente"})
    try:
        binario = motores.binario("mlx-audio")
        python = os.path.join(os.path.dirname(binario or ""), "python")
        if not binario or not os.path.isfile(python):
            return _salida("parado", error={"codigo": "motor", "mensaje": "mlx-audio no está instalado"})
        dictado, tts = fichas or _elegidos(solo_tts)
        if solo_tts and not tts:
            return _salida("parado", error={"codigo": "recurso", "mensaje": idioma.texto("voz_falta_tts")})
        if not solo_tts and not dictado and banco is None:
            return _salida("parado", error={"codigo": "recurso", "mensaje": idioma.texto("voz_falta_dictado")})
        servidos = [f for f in (dictado, tts) if f]
        modelos = {f["alias"]: _snapshot(f["modelo"]) for f in servidos}
        tipos = {tts["alias"]: TIPOS_MODELO[tts["familia"]]} if tts else {}
        # La puerta mide todo lo que el servicio puede llegar a tener cargado a la vez.
        necesita = generar.necesidad_bytes({"tipo": "audio_voz",
                                            "modelo": {"bytes": sum(f["bytes"] for f in servidos)}})
        ok, motivo = (memoria or generar.memoria_suficiente)(necesita)
        if not ok:
            return _salida("aplazado", aplazado={"motivo": f"{motivo}; no se desplazó a nadie"})
        puerto = _puerto()
        if not puerto:
            return _salida("parado", error={"codigo": "puerto", "mensaje": "no hay puerto libre en 8740-8759"})
        token = secrets.token_urlsafe(32)
        os.makedirs(os.path.dirname(_token_ruta()), mode=0o700, exist_ok=True)
        _guardar_token(token)
        conf = {"puerto": puerto, "token": token, "modelos": modelos, "tipos": tipos,
                "tiempo_real": dictado["alias"] if dictado else None, "reposo_s": REPOSO_S, "descarga_s": DESCARGA_S,
                # Cerrojo de turno: `_iniciar` lo cubre durante el arranque y lo pasa al hijo con pass_fds; el hijo
                # cierra ese fd al empezar a servir y toma el propio cerrojo en cada carga del modelo.
                "cerrojo": generar._cerrojo_motor("mlx-audio"), "cerrojo_fd": fd.descriptor}
        env = generar.entorno_mlx_audio(os.path.join(rutas.GENERACIONES, ".mlx-audio"),
                                        binario=motores.binario("mlx-audio"))
        registro_log = os.path.join(env["TMPDIR"], "voz-servicio.log")
        if lanzar:
            pid = lanzar(python, conf, env)
        else:
            with util.abrir_privado(registro_log, "w") as log:
                proc = subprocess.Popen([python, "-I", "-B", EJECUTOR], env=env, stdin=subprocess.PIPE, stdout=log,
                                        stderr=subprocess.STDOUT, cwd=env["TMPDIR"], start_new_session=True,
                                        text=True, pass_fds=(fd.descriptor,))
            proc.stdin.write(json.dumps(conf))
            proc.stdin.close()
            pid = proc.pid
            inicio = time.monotonic()
            while time.monotonic() - inicio < ESPERA_ARRANQUE_S and not procesos.escucha(puerto):
                if proc.poll() is not None:
                    os.unlink(_token_ruta())
                    return _salida("parado", error={"codigo": "arranque",
                                                    "mensaje": f"el servicio de voz salió con {proc.returncode}"})
                time.sleep(0.5)
            if not procesos.escucha_el_proceso(puerto, pid):
                with contextlib.suppress(OSError):
                    os.killpg(pid, signal.SIGTERM)
                with contextlib.suppress(OSError):
                    os.unlink(_token_ruta())
                return _salida("parado", error={"codigo": "puerto", "mensaje": "otro proceso ocupó el puerto del servicio; "
                                                                          "no se le da el token"})
        reg = {"pid": pid, "inicio": procesos.inicio(pid), "puerto": puerto, "modelo": servidos[0]["modelo"],
               "dictado": dictado, "tts": tts, "banco": banco, "arrancado": time.strftime("%F %T")}
        util.guardar_json(_estado_ruta(), reg, 0o600)
        return _activo(reg, token)
    finally:
        # El fd se pasó al hijo con pass_fds: el hijo cierra su propia copia en cuanto empieza a servir y el flock
        # se libera entonces; el cierre de la copia del gestor es la última que asegura la liberación. NO se hace
        # LOCK_UN aquí: eso liberaría el flock del hijo antes de tiempo.
        generar.soltar_cerrojo_servicio(fd)


def parar() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if reg and _vivo(reg):
        try:
            os.killpg(int(reg["pid"]), signal.SIGTERM)
        except OSError:
            pass
        for _ in range(40):
            if not procesos.vivo(int(reg["pid"])):
                break
            time.sleep(0.25)
    for ruta in (_estado_ruta(), _token_ruta()):
        try:
            os.unlink(ruta)
        except OSError:
            pass
    return _salida("parado")
