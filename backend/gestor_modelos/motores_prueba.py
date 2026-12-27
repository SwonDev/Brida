"""Prueba de humo funcional de un motor de modelos antes de darlo por bueno.

La usan los actualizadores de motores (omlx-actualizar, qwegn-actualizar, strata-actualizar
y runtimes-locales): arranca un modelo REAL del catálogo con el motor
y el binario nuevos en un puerto aparte, pide unos tokens, mide tok/s y lo apaga. Nunca toca
los servicios de los modelos ni los overrides.

Para no desplazar nada ni cortar respuestas, solo prueba con la memoria libre: si hay algún
modelo cargado (servicio propio, gestor de un harness o proceso suelto) devuelve «aplazada» y
el actualizador lo deja para la siguiente pasada.

    from motores_prueba import probar
    estado, detalle = probar(motor="omlx", binario=".../omlx")   # ("ok"|"fallo"|"aplazada", texto)
"""
from __future__ import annotations

import contextlib
import json
import os
import signal
import subprocess
import time
import urllib.request

from gestor_modelos import causas_ajenas, evidencia_motores, procesos, prueba_vision
from gestor_modelos import rutas as _rutas
from gestor_modelos import atado, util


H = os.path.expanduser("~")
CTL = _rutas.orden_propia("modelos-control")
SERVIDOR = _rutas.orden_propia("mcode-servidor")
ACCESO = _rutas.ACCESO
CATALOGO = _rutas.CATALOGO
# El estado sale siempre de `rutas` (el declarado en raices.json o el que ya existe): con `GESTOR_PRUEBA` el
# guard de rutas.py valida la carpeta y apunta al sandbox; sin él, al estado real. Nunca una ruta literal.
REGISTRO = _rutas.estado("pruebas.jsonl")
PRUEBA_EN_CURSO = _rutas.estado("prueba-en-curso.json")
ESTADO = _rutas.estado("estado.json")
if os.environ.get("GESTOR_PRUEBA") is not None:
    CATALOGO = _rutas.CATALOGO


def _catalogo() -> dict:
    try:
        d = json.load(open(CATALOGO, encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return {k: v for k, v in d.get("modelos", d).items() if not v.get("ambiguo")}


def modelos_con_motor(motor: str) -> list[tuple[str, dict]]:
    """(id, spec del motor) de los modelos que pueden usar `motor`, del más ligero al más pesado."""
    res = []
    for ident, spec in _catalogo().items():
        sub = (spec.get("motores") or {}).get(motor)
        if sub:
            res.append((ident, {**spec, **sub}))
        elif spec.get("motor") == motor:
            res.append((ident, spec))
    return sorted(res, key=lambda t: float(t[1].get("pesos_gib") or 999))


def memoria_libre() -> tuple[bool, str]:
    try:
        e = json.loads(subprocess.run([CTL, "estado"], capture_output=True, text=True, timeout=30).stdout)
    except Exception as error:   # sin estado no se arriesga
        return False, f"no se pudo leer el estado de los modelos ({error})"
    cargados = [m["nombre"] for m in e.get("modelos", []) if m.get("activo")]
    if cargados or e.get("sueltos"):
        return False, "hay modelos cargados: " + ", ".join(cargados or ["procesos sueltos"])
    return True, ""


# Con lo que sale un actualizador que no ha podido probar ahora: no es un fallo y se repite en otra pasada.
EX_TEMPFAIL = 75


# Una sola prueba a la vez en todo el Mac (actualizadores, altas, reintentos, agente). Sigue siendo la ruta
# real a propósito, también en el modo aislado: el turno gobierna pruebas reales en todo el Mac, no es
# estado de prueba — aislarlo haría invisible una prueba real en marcha frente a la otra (revisión). Las
# pruebas que necesitan aislarlo las parchean a una ruta temporal (ver test_turno.py).
TURNO = _rutas.estado_real("prueba.lock")
# Mismo motivo que TURNO: el cerrojo de las cargas reales de mcode-servidor es global y real. Aislarlo
# toleraría una carga real en marcha; las pruebas lo parchean a una ruta temporal (ver test_turno.py).
CERROJO_CARGA = f"{H}/.config/modelos-locales/carga.lock"   # el de las cargas reales de mcode-servidor


@contextlib.contextmanager
def turno():
    """Toma el turno mientras dura el bloque. Entrega el motivo por el que hay que aplazar la prueba (otra prueba o una
    carga real en marcha) o None si puede empezar; no espera."""
    os.makedirs(os.path.dirname(TURNO), exist_ok=True)
    with util.cerrojo(TURNO, no_bloqueante=True, plazo_s=0.05) as propio:
        motivo = None if propio.adquirido else "hay otra prueba de modelos en curso"
        if not motivo:
            with contextlib.suppress(OSError), util.cerrojo(CERROJO_CARGA, no_bloqueante=True, plazo_s=0.05) as carga:
                if not carga.adquirido:
                    motivo = "se está cargando un modelo de verdad"
        yield motivo


def _con_turno(n_resultados: int):
    """Decorador: la prueba entera corre con el turno tomado; si no se puede tomar, se aplaza."""
    import functools

    def envolver(funcion):
        @functools.wraps(funcion)
        def dentro(*args, **kwargs):
            with turno() as motivo:
                if motivo:
                    return ("aplazada", motivo) + (None,) * (n_resultados - 2)
                return funcion(*args, **kwargs)
        return dentro
    return envolver


def marcar(proc: subprocess.Popen, motor: str | None, ident: str, puerto: int) -> None:
    """Deja escrito qué proceso es la prueba, para que mcode-servidor la cierre si la persona carga un modelo. El motor
    sustituye al proceso que lo lanzó y cambia su línea de órdenes; el momento de inicio, no. Desde aquí, si muere quien la hace,
    la prueba también."""
    atado.atar(proc)
    util.guardar_json(PRUEBA_EN_CURSO, {"grupo": proc.pid, "inicio": procesos.inicio(proc.pid), "motor": motor,
                                        "modelo": ident, "puerto": puerto})


def _marcada(proc: subprocess.Popen) -> bool:
    marca = util.leer_json(PRUEBA_EN_CURSO, {})
    return isinstance(marca, dict) and marca.get("grupo") == proc.pid


def desmarcar(proc: subprocess.Popen) -> None:
    if _marcada(proc):
        with contextlib.suppress(OSError):
            os.unlink(PRUEBA_EN_CURSO)


def cerrada_por_una_carga(proc: subprocess.Popen, espera_s: float = 0) -> bool:
    """¿La cerró mcode-servidor para cargar un modelo de verdad? Antes de la señal retira la marca: hay motores que al
    recibirla terminan con 0. `espera_s`: lo que se da al proceso para acabar de salir tras una petición cortada."""
    try:
        proc.wait(timeout=espera_s)
    except subprocess.TimeoutExpired:
        return False
    return proc.returncode in (-15, 143) or not _marcada(proc)


def cancelada(proc: subprocess.Popen, con_cargados: bool = False) -> bool:
    """¿La cerró mcode-servidor para cargar un modelo de verdad (SIGTERM ajeno) o se cargó
    alguno del catálogo mientras tanto? Con `con_cargados` (prueba de un modelo nuevo que cabe junto a lo
    cargado) solo cuenta el SIGTERM: lo demás ya lo decidió la guardia de `--probar-spec`."""
    if cerrada_por_una_carga(proc):
        return True
    if con_cargados:
        return False
    try:
        e = json.loads(subprocess.run([CTL, "estado"], capture_output=True, text=True, timeout=30).stdout)
        return any(m.get("activo") for m in e.get("modelos", []))
    except Exception:
        return False


def _puerto_libre(excluir: tuple[int, ...] = ()) -> int | None:
    return causas_ajenas.puerto_libre(excluir)


def _con_puerto(motor: str, intento) -> tuple[str, str, float | None]:
    """`intento(puerto)` en un puerto libre, y en otro si alguien se adelanta. Sin puertos o sin dueño no hay medida."""
    return (*causas_ajenas.con_puerto(motor, intento, elegir=_puerto_libre), None)[:3]


def _terminado(proc: subprocess.Popen, vigia: causas_ajenas.Vigia, con_cargados: bool) -> tuple[str, str] | None:
    """Por qué se cerró el servidor de prueba, o `None` si sigue en marcha."""
    if proc.poll() is None:
        return None
    if proc.returncode == EX_TEMPFAIL:
        return "aplazada", "no cabe sin apagar otro modelo"
    if cancelada(proc, con_cargados):
        return "aplazada", "un programa pidió un modelo durante la prueba"
    codigo = vigia.salida()
    return causas_ajenas.resultado(
        f"el servidor salió con {codigo}: {causas_ajenas.cola(vigia.registro)[-300:].strip()}",
        registro=vigia.registro, codigo=codigo)


def _get(url: str, timeout: float = 3):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.load(r)
    except Exception:
        return None


def _apagar(proc: subprocess.Popen) -> None:
    """Cierra el servidor de prueba y todo lo que haya lanzado (oMLX y MTPLX crean hijos)."""
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        return
    try:
        proc.wait(timeout=60)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.wait(timeout=10)


def _anotar(datos: dict) -> None:
    os.makedirs(os.path.dirname(REGISTRO), exist_ok=True)
    with open(REGISTRO, "a", encoding="utf-8") as f:
        # «humo»: prueba corta de arranque (incluye la carga en frío); no es una medida de rendimiento. Las medidas
        # representativas van aparte, en medidas.jsonl (gestor_modelos.medidas).
        f.write(json.dumps({"fecha": time.strftime("%F %T"), "tipo": "humo", **datos}, ensure_ascii=False) + "\n")


@_con_turno(2)
def probar(motor: str, binario: str | None = None, ident: str | None = None,
           max_tokens: int = 48) -> tuple[str, str]:
    """Arranca `ident` (o el modelo más ligero con `motor`) y comprueba que genera."""
    candidatos = modelos_con_motor(motor)
    if ident:
        candidatos = [c for c in candidatos if c[0] == ident]
    if not candidatos:
        return "aplazada", f"ningún modelo del catálogo usa {motor}"
    ident, spec = candidatos[0]
    libre, motivo = memoria_libre()
    if not libre:
        return "aplazada", motivo
    orden = [SERVIDOR, "--servir-modelo", ident, "--motor", motor, *(["--binario", binario] if binario else [])]
    return _ejecutar(orden, ident, spec, motor, binario, max_tokens)[:2]


def nadie_trabajando() -> tuple[bool, str]:
    """Para probar un modelo nuevo junto a lo cargado: ningún modelo respondiendo ni procesos sueltos."""
    try:
        e = json.loads(subprocess.run([CTL, "estado"], capture_output=True, text=True, timeout=30).stdout)
    except Exception as error:
        return False, f"no se pudo leer el estado de los modelos ({error})"
    ocupados = [m["nombre"] for m in e.get("modelos", []) if m.get("trabajando")]
    if ocupados or e.get("sueltos"):
        return False, "hay modelos respondiendo: " + ", ".join(ocupados or ["procesos sueltos"])
    return True, ""


# Para las altas se mide la generación sostenida: con 48 tokens pesa el arranque de la respuesta y la cifra
# sale baja (Inkling con MTPLX: 55 tok/s en la prueba de humo frente a 84 en uso real).
MENSAJE_SOSTENIDO = "Escribe los números del 1 al 150 en letra, separados por comas, sin nada más."


PREFIJO_RESPONDIENDO = "hay modelos respondiendo: "


@_con_turno(3)
def probar_spec(spec: dict, ident: str, max_tokens: int = 256,
                con_cargados: bool = True, concurrente: bool = False) -> tuple[str, str, float | None]:
    """Prueba un modelo que aún no está en el catálogo (gestor v2) con `mcode-servidor --probar-spec`. Con
    `con_cargados` se prueba aunque haya modelos cargados si ninguno está respondiendo: la guardia del servidor no
    libera nada y sale con 75 si no cabe. Devuelve (estado, detalle, tok/s medidos).

    `concurrente` (E2E): se mide aunque otro modelo esté respondiendo (nunca con procesos sueltos ni desplazando a
    nadie: la guardia del servidor es la misma). La cifra sale con la marca «medida con carga concurrente» y quien
    la pide debe repetirla en limpio."""
    import tempfile
    libre, motivo = nadie_trabajando() if con_cargados else memoria_libre()
    concurrencia = None
    if not libre and concurrente and con_cargados and motivo.startswith(PREFIJO_RESPONDIENDO) \
            and "procesos sueltos" not in motivo:
        libre, concurrencia = True, motivo[len(PREFIJO_RESPONDIENDO):]
    if not libre:
        return "aplazada", motivo, None
    fd, ruta = tempfile.mkstemp(prefix=f"prueba-{ident}-", suffix=".json", dir=os.path.dirname(REGISTRO))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({**spec, "id": ident}, f)
    try:
        orden = [SERVIDOR, "--probar-spec", ruta]
        estado, detalle, tok = _ejecutar(orden, ident, spec, spec.get("motor") or "?", spec.get("binario"),
                                         max_tokens, con_cargados=con_cargados, mensaje=MENSAJE_SOSTENIDO,
                                         concurrente=concurrencia)
        if concurrencia and estado == "ok":
            detalle += f" (medida con carga concurrente: {concurrencia} respondiendo)"
        return estado, detalle, tok
    finally:
        try:
            os.unlink(ruta)
        except OSError:
            pass


@_con_turno(3)
def probar_imagen_spec(spec: dict, ident: str, pasos: int = 4, lado: int = 512,
                       con_cargados: bool = True) -> tuple[str, str, float | None]:
    """Prueba un modelo de IMAGEN (gestor v2) con `mcode-servidor --probar-spec` y su motor (sd.cpp): misma
    guardia y misma cancelación que una prueba de chat. Genera una imagen pequeña de verdad por
    `/v1/images/generations` y comprueba que llega un PNG. Devuelve (estado, detalle, segundos por imagen)."""
    import tempfile
    # Los actualizadores (con_cargados=False) solo prueban con la memoria libre, como `probar()`.
    libre, motivo = nadie_trabajando() if con_cargados else memoria_libre()
    if not libre:
        return "aplazada", motivo, None
    fd, ruta = tempfile.mkstemp(prefix=f"prueba-{ident}-", suffix=".json", dir=os.path.dirname(REGISTRO))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({**spec, "id": ident, "contexto": 0, "kv_kib_por_token": 0}, f)
    motor = spec.get("motor") or "sd-cpp"
    try:
        return _con_puerto(motor, lambda puerto: _probar_imagen(ruta, spec, ident, motor, puerto, pasos, lado))
    finally:
        with contextlib.suppress(OSError):
            os.unlink(ruta)


def _probar_imagen(ruta: str, spec: dict, ident: str, motor: str, puerto: int, pasos: int,
                   lado: int) -> tuple[str, str, float | None]:
    import base64
    orden = [SERVIDOR, "--probar-spec", ruta, "--puerto", str(puerto)]
    if os.path.isfile(ACCESO):
        orden = [ACCESO, *orden]
    log = f"{os.path.dirname(REGISTRO)}/prueba-{motor}.log"
    inicio = time.monotonic()
    with open(log, "w", encoding="utf-8") as salida:
        proc = subprocess.Popen(orden, stdout=salida, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                start_new_session=True, cwd=_rutas.cwd_seguro())
    marcar(proc, motor, ident, puerto)
    vigia = causas_ajenas.Vigia(proc, puerto, registro=log)

    def fin(estado: str, detalle: str, segundos: float | None = None):
        _anotar({"motor": motor, "modelo": ident, "estado": estado, "detalle": detalle,
                 **({"s_por_imagen": round(segundos, 1)} if segundos else {})})
        return estado, detalle, segundos

    try:
        espera = int(spec.get("espera_s") or 300)
        while time.monotonic() - inicio < espera:
            if terminado := _terminado(proc, vigia, True):
                return fin(*terminado)
            if vigia.atiende() and (_get(f"http://127.0.0.1:{puerto}/v1/models") or {}).get("data"):
                break
            time.sleep(2)
        else:
            return fin("fallo", f"no arrancó en {espera} s")
        carga = time.monotonic() - inicio
        extra = json.dumps({"sample_params": {"sample_steps": int(pasos)}})
        cuerpo = json.dumps({"prompt": f"una manzana roja sobre una mesa de madera <sd_cpp_extra_args>{extra}"
                                       "</sd_cpp_extra_args>", "n": 1, "size": f"{lado}x{lado}",
                             "output_format": "png"}).encode()
        t0 = time.monotonic()
        try:
            with urllib.request.urlopen(urllib.request.Request(
                    f"http://127.0.0.1:{puerto}/v1/images/generations", cuerpo,
                    {"Content-Type": "application/json"}), timeout=900) as r:
                resp = json.load(r)
        except Exception as error:
            if cancelada(proc, True):
                return fin("aplazada", "un programa pidió un modelo durante la prueba")
            return fin(*causas_ajenas.resultado(f"arrancó pero no generó ({error})", error=error, registro=log))
        dur = time.monotonic() - t0
        try:
            png = base64.b64decode(((resp.get("data") or [{}])[0]).get("b64_json") or "")
        except ValueError:
            png = b""
        if not png.startswith(b"\x89PNG") or len(png) < 1024:
            return fin("fallo", "arrancó pero no devolvió una imagen válida")
        return fin("ok", f"{ident}: cargó en {carga:.0f} s y generó una imagen {lado}×{lado} en {dur:.0f} s "
                         f"({pasos} pasos)", dur)
    finally:
        _apagar(proc)
        desmarcar(proc)


def _ejecutar(orden: list[str], ident: str, spec: dict, motor: str, binario: str | None, max_tokens: int,
              **opciones) -> tuple[str, str, float | None]:
    return _con_puerto(motor, lambda puerto: _ejecutar_en([*orden, "--puerto", str(puerto)], ident, spec, motor, binario,
                                                          puerto, max_tokens, **opciones))


def _ejecutar_en(orden: list[str], ident: str, spec: dict, motor: str, binario: str | None, puerto: int,
                 max_tokens: int, con_cargados: bool = False,
                 mensaje: str = "Cuenta del 1 al 20 separando con comas.",
                 concurrente: str | None = None) -> tuple[str, str, float | None]:
    propia = {**prueba_vision.propios(spec, motor), **({"binario_forzado": binario} if binario else {})}
    ficha = {**spec, "motores": {motor: propia}}
    antes = evidencia_motores.identidad(ficha, motor) if spec.get("vision") else None
    if os.path.isfile(ACCESO):
        orden = [ACCESO, *orden]
    log = f"{os.path.dirname(REGISTRO)}/prueba-{motor}.log"
    os.makedirs(os.path.dirname(log), exist_ok=True)
    inicio = time.monotonic()
    with open(log, "w", encoding="utf-8") as salida:
        proc = subprocess.Popen(orden, stdout=salida, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                start_new_session=True, cwd=_rutas.cwd_seguro())
    marcar(proc, motor, ident, puerto)
    vigia = causas_ajenas.Vigia(proc, puerto, registro=log)
    try:
        espera = int(spec.get("espera_s") or 300)
        while time.monotonic() - inicio < espera:
            if res := _terminado(proc, vigia, con_cargados):
                _anotar({"motor": motor, "modelo": ident, "estado": res[0], "detalle": res[1]})
                return (*res, None)
            datos = (_get(f"http://127.0.0.1:{puerto}/v1/models") or {}).get("data") or [] if vigia.atiende() else []
            if datos:
                break
            time.sleep(2)
        else:
            _anotar({"motor": motor, "modelo": ident, "estado": "fallo", "detalle": "no arrancó a tiempo"})
            return "fallo", f"no arrancó en {espera} s", None
        carga = time.monotonic() - inicio
        # oMLX también anuncia los modelos de la caché de HF: se pide el del catálogo.
        ids = [d.get("id") for d in datos]
        modelo = ident if ident in ids else ("default_model" if spec.get("motor") == "mlx" else ids[0])
        if cancelada(proc, con_cargados):
            return "aplazada", "un programa cargó un modelo durante la prueba", None
        # oMLX y MLX cargan los pesos con la primera petición: una de 1 token para que la
        # medida sea de generación y no de carga.
        try:
            urllib.request.urlopen(urllib.request.Request(
                f"http://127.0.0.1:{puerto}/v1/chat/completions",
                json.dumps({"model": modelo, "max_tokens": 1, "messages": [{"role": "user", "content": "."}]}).encode(),
                {"Content-Type": "application/json"}), timeout=600).read()
        except Exception:
            pass   # el fallo de verdad lo dirá la petición medida
        carga = time.monotonic() - inicio
        cuerpo = json.dumps({"model": modelo, "max_tokens": max_tokens, "temperature": 0,
                             "messages": [{"role": "user", "content": mensaje}]}).encode()
        t0 = time.monotonic()
        try:
            with urllib.request.urlopen(urllib.request.Request(
                    f"http://127.0.0.1:{puerto}/v1/chat/completions", cuerpo,
                    {"Content-Type": "application/json"}), timeout=600) as r:
                resp = json.load(r)
        except Exception as error:
            if cancelada(proc, con_cargados):
                return "aplazada", "un programa pidió un modelo durante la prueba", None
            res = causas_ajenas.resultado(f"arrancó pero no generó ({error})", error=error, registro=log)
            _anotar({"motor": motor, "modelo": ident, "estado": res[0], "detalle": res[1]})
            return (*res, None)
        dur = time.monotonic() - t0
        msg = (resp.get("choices") or [{}])[0].get("message") or {}
        texto = (msg.get("content") or "") + (msg.get("reasoning_content") or msg.get("reasoning") or "")
        tokens = int((resp.get("usage") or {}).get("completion_tokens") or 0)
        if not texto.strip() or tokens == 0:
            _anotar({"motor": motor, "modelo": ident, "estado": "fallo", "detalle": "respuesta vacía"})
            return "fallo", "arrancó pero la respuesta llegó vacía", None
        detalle = f"{ident}: cargó en {carga:.0f} s y generó {tokens} tokens a {tokens / dur:.0f} tok/s"
        if prueba_vision.pendiente(ident, ficha, motor):
            vision = prueba_vision.medir(f"http://127.0.0.1:{puerto}/v1/chat/completions", modelo,
                                         prueba_vision.de_motor(ficha, motor))
            if vision["estado"] != prueba_vision.SIN_DATO or not cancelada(proc, con_cargados):
                prueba_vision.anotar(ident, motor, ficha, vision)
                prueba_vision.acreditar(ident, ficha, motor, vision, antes)
            if "aciertos" in vision:
                detalle += f"; imágenes: {vision['aciertos']} de {vision['total']}"
        _anotar({"motor": motor, "modelo": ident, "estado": "ok", "detalle": detalle,
                 "tok_s": round(tokens / dur, 1), "binario": binario,
                 **({"concurrente": concurrente} if concurrente else {})})
        return "ok", detalle, round(tokens / dur, 1)
    finally:
        _apagar(proc)
        desmarcar(proc)


def _solo_mirado(resultado: str) -> bool:
    """Lo que se apunta al mirar si hay versión nueva: dice cómo está el motor, y no ha pasado nada."""
    return resultado.startswith(("al día", "sin acceso al feed"))


def anotar_estado(motor: str, **campos) -> None:
    """Estado de cada motor para el menú de la barra (que nunca consulta internet): versión
    instalada, última publicada, resultado de la última actualización y de su prueba."""
    # Varios actualizadores escriben a la vez: sin cerrojo, uno pisaba el temporal o los datos del otro.
    os.makedirs(os.path.dirname(ESTADO), exist_ok=True)
    with util.cerrojo(ESTADO + ".lock"):
        datos = util.leer_json(ESTADO, {})
        if not isinstance(datos, dict):
            datos = {}
        fila, ahora = datos.setdefault(motor, {}), time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        # Mirar un motor no es que le pase nada: el suceso conserva su hora mientras nadie apunte otro o lo vuelva a probar.
        # Quien cuenta en `resultado` lo que va pasando («lleva 5 h») dice en `suceso` lo que no cambia.
        suceso = campos.pop("suceso", None) or campos.get("resultado")
        if suceso and not _solo_mirado(suceso) and ("prueba" in campos or suceso != fila.get("suceso", fila.get("resultado"))):
            campos.update(suceso=suceso, resultado_en=ahora)
        fila.update(campos, comprobado=ahora)
        util.guardar_json(ESTADO, datos, modo=0o644)


# Una versión que acaba de fallar espera: reintentarla cada hora gastaba siempre el único turno de la pasada y los
# demás motores no se actualizaban ni se restauraban nunca.
ESPERA_TRAS_FALLO_S = 6 * 3600
# Compilar ocupa el Mac un buen rato y con el mismo código falla igual: casi siempre hay que esperar a otra versión.
ESPERA_TRAS_COMPILAR_S = 48 * 3600
# Tres veces seguidas no es mala suerte: con esa versión y este Brida volvería a fallar siempre.
INTENTOS_POR_VERSION = 3


def _fallo(motor: str) -> dict:
    """El último fallo apuntado de un motor."""
    datos = util.leer_json(ESTADO, {})
    ficha = datos.get(motor) if isinstance(datos, dict) else None
    fallo = ficha.get("fallo") if isinstance(ficha, dict) else None
    return fallo if isinstance(fallo, dict) else {}


def _ya_fallo(fallo: dict, version: str) -> bool:
    """El mismo fallo de antes: esa versión, con lo que Brida hace hoy con los motores."""
    from .motores_vetos import huella_backend
    return fallo.get("version") == version and fallo.get("backend") == huella_backend()


def anotar_fallo(motor: str, version: str, error: Exception | str) -> bool:
    """Apunta que esa versión no se pudo poner. Dice si es la primera vez: repetirse no es un fallo nuevo."""
    from .motores_registro import AvisosSinArreglo
    from .motores_vetos import huella_backend
    previo = _fallo(motor)
    repetido = _ya_fallo(previo, version)
    veces = (_entero(previo.get("veces")) or 1) if repetido else 0
    fallo = {"version": version, "en": int(time.time()), "veces": veces + 1, "backend": huella_backend(), "motivo": str(error)[:300]}
    if isinstance(error, AvisosSinArreglo):
        fallo.update(causa=error.codigo, avisos=error.avisos[:20])
    anotar_estado(motor, resultado=f"{version}: {error}"[:400], fallo=fallo)
    return not repetido


def _entero(valor) -> int:
    return valor if isinstance(valor, int) and not isinstance(valor, bool) else 0


def espera_otra_version(motor: str, version: str) -> bool:
    """Si volver a intentar esa versión fallaría igual: hace falta que publiquen otra o que cambie Brida."""
    fallo = _fallo(motor)
    return _ya_fallo(fallo, version) and (fallo.get("causa") == "seguridad" or (_entero(fallo.get("veces")) or 1) >= INTENTOS_POR_VERSION)


def fallo_de(motor: str, version: str) -> dict | None:
    """Por qué no se pudo poner esa versión, si es lo último que pasó con ella."""
    fallo = _fallo(motor)
    return fallo if version and _ya_fallo(fallo, version) else None


def fallo_reciente(motor: str, version: str, espera: float | None = None) -> bool:
    """Si esa versión falló hace poco, o ya ha fallado todas las veces que se intenta: entonces espera a otra versión o a que cambie
    lo que Brida hace con los motores. La persona siempre puede pedirla."""
    fallo = _fallo(motor)
    if fallo.get("version") != version:
        return False
    if espera_otra_version(motor, version):
        return True
    en = fallo.get("en")
    return isinstance(en, (int, float)) and util.reciente(en, ESPERA_TRAS_FALLO_S if espera is None else espera)
