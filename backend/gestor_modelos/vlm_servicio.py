"""Chat efímero (texto + imagen) con un modelo local, en loopback y bajo demanda.

Verbos (`vlm-servicio …`):
- `iniciar --json-stdin` `{version_contrato: 1, modelo?}`: carga en su servicio uno de los modelos instalados que
  publica `modelos` (por omisión, `defecto`). Arranca solo si no hay una generación ni una migración en curso y cabe sin
  desplazar a nadie. Devuelve la URL (`/v1/chat`) y el token (cabecera `X-Gestor-Token`). Se apaga solo tras `REPOSO_S`
  sin peticiones y libera la memoria. Hay dos caminos:
  - los de `MODELOS`, probados con mlx-vlm, los carga el propio servicio con ese runtime. Además de lo que ya está
    cargado se reserva la huella de Inkling 2 Mini (pesos y KV a su contexto) si no está cargado, para que cargarlo
    después no obligue a modelos-mcode a desplazar nada;
  - cualquier otro modelo de texto del catálogo lo sirve `mcode-servidor` con su motor, y el servicio reenvía. Si ya
    está cargado, se usa ese; si no, se carga en este servicio, sin apagar ningún otro.
- `chat --json-stdin` `{version_contrato: 1, modelo?, mensajes, max_tokens?, razonamiento?, temperatura?}`: lo mismo
  que `POST /v1/chat` del servicio, para quien no quiera hablar con él directamente; arranca el servicio si hace falta.
- `parar --json`, `estado --json`.

`guarda_contenido: false`: el chat no guarda nada. Ni los mensajes, ni las imágenes, ni las respuestas llegan a
registros, trabajos ni estado; las imágenes en data URI se borran al responder.
"""
from __future__ import annotations

import contextlib
import json
import os
import secrets
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

from . import cantidades, memoria, procesos, rutas, util, voz_servicio
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
REPOSO_S = 300
ESPERA_ARRANQUE_S = 300
TIMEOUT_CHAT_S = 900
CABECERA = "X-Gestor-Token"
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "vlm_servicio_ejecutor.py")
# Probados con mlx-vlm 0.8.1 (base/estado/b20/resultado-vlm-*.json). Inkling 2 Mini uncensored (oQ8 de oMLX) no
# carga en mlx-vlm: no se ofrece.
MODELOS = {
    "inkling-2-mini": {"nombre": "Inkling 2 Mini", "pico_gib": 21.6, "nota": "el de más calidad que cabe junto a Inkling"},
    "qwen3.5-0.8b": {"nombre": "Qwen3.5 0.8B", "pico_gib": 2.7, "nota": "rápido y ligero; describe peor"},
}
NO_CABE = 75   # con lo que sale `mcode-servidor --servir-modelo` si el modelo no cabe sin apagar otro


def _estado_ruta() -> str:
    return rutas.estado("vlm-servicio.json")


def _token_ruta() -> str:
    ruta = rutas.estado("vlm-servicio.token")
    rutas.asegurar_firmas()  # carpeta de firmas del HOME, 0700
    return ruta

def _guardar_token(token: str) -> None:
    rutas.escribir_sensible(_token_ruta(), token, 0o600)


def _temporal() -> str:
    return os.path.join(rutas.GENERACIONES, ".vlm")


def _con_mlx_vlm(ident: str) -> bool:
    from . import motores
    return ident in MODELOS and os.path.isfile(motores.binario("mlx-vlm") or "") and bool(_snapshot(ident))


def _del_catalogo(*, mirar: bool = False) -> dict[str, dict]:
    """Los modelos de texto instalados que no carga este servicio con mlx-vlm, los de más peso primero. Con `mirar` se
    pregunta además cuáles están cargados y dónde."""
    from . import texto_estudio
    filas = [f for f in texto_estudio.listar_modelos(servido=None if mirar else texto_estudio.sin_mirar) if not _con_mlx_vlm(f["ident"])]
    return {f["ident"]: f for f in sorted(filas, key=lambda f: -(f["pesos_gib"] or 0))}


def modelos() -> list[dict]:
    """Con qué se puede conversar en este Mac: solo lo instalado."""
    return ([{"id": k, **v} for k, v in MODELOS.items() if _con_mlx_vlm(k)]
            + [{"id": k, "nombre": f["nombre"], "pico_gib": f["pesos_gib"], "nota": None}
               for k, f in _del_catalogo().items()])


def _salida(estado: str, **campos) -> dict:
    instalados = modelos()
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "url": None, "cabecera_token": CABECERA,
            "token": None, "modelo": None, "pid": None, "reposo_s": REPOSO_S, "guarda_contenido": False,
            "modelos": instalados,
            "defecto": instalados[0]["id"] if instalados else None,
            "aplazado": None, "error": None}
    base.update(campos)
    return base


def estado() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if not reg:
        return _salida("parado")
    if not voz_servicio._vivo(reg):
        return parar()          # se apagó solo (reposo): no queda ni el token
    token_ruta = _token_ruta()
    token = open(token_ruta, encoding="utf-8").read().strip() if os.path.isfile(token_ruta) else None
    return _salida("activo", url=f"http://127.0.0.1:{reg['puerto']}/v1/chat", token=token, modelo=reg.get("modelo"),
                   pid=reg["pid"], max_tokens=reg.get("max_tokens"))


def _tope_declarado(puerto: int, token: str) -> int | None:
    """Máximo de tokens de salida que declara el ejecutor (`/v1/salud`); None si no responde."""
    peticion = urllib.request.Request(f"http://127.0.0.1:{puerto}/v1/salud", headers={CABECERA: token})
    try:
        with urllib.request.urlopen(peticion, timeout=5) as respuesta:
            tope = json.loads(respuesta.read().decode("utf-8")).get("max_tokens")
    except (OSError, ValueError, AttributeError):
        return None
    return tope if isinstance(tope, int) and not isinstance(tope, bool) and tope > 0 else None


def _snapshot(ident: str) -> str | None:
    from .actualizaciones import _hf_de
    spec = (util.leer_json(rutas.CATALOGO, {}) or {}).get(ident) or {}
    hf = _hf_de(spec)
    carpeta = os.path.realpath(hf[2]) if hf and hf[2] else None
    nvme = os.path.realpath(rutas.NVME)
    if not carpeta or not os.path.isfile(os.path.join(carpeta, "config.json")) \
            or os.path.commonpath([carpeta, nvme]) != nvme:
        return None
    return carpeta


def reserva_inkling(*, menu=None, catalogo=None) -> float:
    """GiB que se reservan para Inkling 2 Mini si no está cargado (sus pesos y el KV a su contexto del catálogo); 0 si
    ya está cargado (ya cuenta en la memoria cableada)."""
    from . import estado as _estado
    cat = catalogo if catalogo is not None else (util.leer_json(rutas.CATALOGO, {}) or {})
    spec = cat.get("inkling-2-mini") or {}
    if not spec:
        return 0.0
    try:
        modelos = (menu if menu is not None else _estado.estado_menu()).get("modelos") or []
    except Exception:   # noqa: BLE001 — sin saberlo, se reserva (falla cerrado)
        modelos = []
    if any(m.get("id") == "inkling-2-mini" and m.get("activo") for m in modelos):
        return 0.0
    kv = float(spec.get("kv_kib_por_token") or 0) * int(spec.get("contexto") or 0) / 1024 ** 2
    return float(spec.get("pesos_gib") or 0) + kv


def hay_sitio(ident: str, *, reserva=None) -> tuple[bool, str]:
    """Presión normal y RAM sin cablear para el pico medido del VLM, la reserva de Inkling y lo que se deja a las apps."""
    presion, wired, total = procesos.presion_memoria(), procesos.wired_gib(), procesos.ram_total_gib()
    if presion not in (None, 1):
        return False, f"presión de memoria {presion}"
    if wired is None or not total:
        return False, "no se pudo medir la memoria"
    reservado = reserva_inkling() if reserva is None else reserva
    libre = total - wired - memoria.margen_sistema_gib(presion, total) - reservado
    necesita = MODELOS[ident]["pico_gib"] * 1.15
    if libre < necesita:
        return False, (f"hacen falta {cantidades.memoria(necesita)} y quedan {cantidades.memoria(max(libre, 0))} tras reservar "
                       f"{cantidades.memoria(reservado)} para Inkling 2 Mini")
    return True, ""


def _validar(datos) -> str:
    from . import generar, idioma
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "modelo"}:
        raise generar.ErrorEntrada("entrada", "{version_contrato: 1, modelo?}")
    modelo = datos.get("modelo") or _salida("parado")["defecto"]
    if not modelo:
        raise generar.ErrorEntrada("recurso", idioma.texto("chat_sin_modelo"))
    if modelo not in MODELOS and modelo not in (admitidos := _del_catalogo()):
        raise generar.ErrorEntrada("modelo", f"modelo: uno de {', '.join([*MODELOS, *admitidos])}")
    return modelo


def _puente(ident: str, puerto: int) -> dict:
    """Cómo llega el servicio a un modelo de `mcode-servidor`: al que ya está cargado, o a uno que carga él."""
    from . import atado, claves_motor, estado as _estado, idioma, registro_puertos, tabla_procesos
    fila = _del_catalogo(mirar=True)[ident]
    puente = {"puerto": fila["puerto"], "contexto": fila["contexto"], "ruta_lsof": tabla_procesos.ruta_lsof(),
              "sin_vision": None if fila["vision"] else idioma.texto("chat_sin_vision")}
    # La conversación solo va a un proceso de Brida confirmado: el servicio del modelo o la instancia que lo tiene. Que
    # alguien se anuncie en ese puerto no basta; sin confirmarlo se carga uno propio.
    if fila["cargado"] and (registro_puertos.puerto_propietario(ident, fila["puerto"])
                            or _estado.escucha_la_instancia(fila["puerto"])):
        if pid := next(iter(procesos.oyentes(fila["puerto"]) or ()), None):
            inicio = procesos.salida_ps_pid(pid, "lstart=", timeout=5, env={**os.environ, "LC_ALL": "C"}).strip()
            return {**puente, "archivo_clave": claves_motor.archivo_token(fila["puerto"]), "dueno": [pid, inicio]}
    # Con el motor explícito, `mcode-servidor` nunca apaga otro modelo para hacer sitio: si no cabe, sale con NO_CABE.
    orden = [rutas.orden_propia("mcode-servidor"), "--servir-modelo", ident, "--puerto", str(puerto), "--motor", fila["motor"]]
    return {**puente, "puerto": puerto, "archivo_clave": claves_motor.archivo_token(puerto), "espera_s": ESPERA_ARRANQUE_S,
            "vigia": atado.VIGIA,
            "orden": [rutas.ACCESO, *orden] if os.path.isfile(rutas.ACCESO) else orden}


def _ultima_linea(registro: str) -> str:
    with open(registro, encoding="utf-8", errors="replace") as f:
        return next((linea.strip() for linea in reversed(f.readlines()) if linea.strip()), "")


def iniciar(datos, *, lanzar=None, sitio=None) -> dict:
    from . import generar, migracion
    # Antes de tomar el cerrojo de arranque: dentro, ese mismo cerrojo contaría como «migración en curso».
    if estado()["estado"] != "activo" and (ocupado := generar.en_uso()):
        return _salida("aplazado", aplazado={"motivo": "hay una generación en curso: " + ", ".join(ocupado)})
    with migracion.cerrojo_de_arranque() as libre:
        if not libre:
            return _salida("parado", error={"codigo": "migracion", "mensaje": "hay una migración de runtimes en curso"})
        return _iniciar(datos, lanzar=lanzar, sitio=sitio)


def _iniciar(datos, *, lanzar=None, sitio=None) -> dict:
    from . import codigo_modelo, generar, idioma, motores
    try:
        modelo = _validar(datos)
    except generar.ErrorEntrada as e:
        return _salida("parado", error={"codigo": e.codigo, "mensaje": str(e)})
    actual = estado()
    if actual["estado"] == "activo":
        if actual["modelo"] == modelo:
            return actual
        return _salida("parado", error={"codigo": "ocupado", "mensaje": f"el servicio ya tiene cargado {actual['modelo']}: "
                                                                        "páralo para cambiar de modelo"})
    puente, carpeta = None, None
    puerto = voz_servicio._puerto()
    reenviado = modelo in _del_catalogo()
    if not reenviado:
        binario = motores.binario("mlx-vlm")
        if not binario or not os.path.isfile(binario):
            return _salida("parado", error={"codigo": "motor", "mensaje": "mlx-vlm no está instalado"})
        carpeta = _snapshot(modelo)
        if not carpeta:
            return _salida("parado", error={"codigo": "recurso", "mensaje": f"los pesos de {modelo} no están {nombre_visible('en')}"})
        ok, motivo = (sitio or hay_sitio)(modelo)
        if not ok:
            return _salida("aplazado", aplazado={"motivo": f"{motivo}; no se desplazó a nadie"})
        try:
            codigo_modelo.exigir_sin_codigo(carpeta)
        except ValueError as e:
            return _salida("parado", error={"codigo": "codigo", "mensaje": str(e)})
    else:
        binario = sys.executable
        libre = voz_servicio._puerto(ademas_de=puerto)
        puente = _puente(modelo, libre) if puerto and libre else None
    if not puerto or (reenviado and not puente):
        return _salida("parado", error={"codigo": "puerto", "mensaje": "no hay puerto libre en 8740-8759"})
    os.makedirs(_temporal(), mode=0o700, exist_ok=True)
    token = secrets.token_urlsafe(32)
    _guardar_token(token)
    spec = (util.leer_json(rutas.CATALOGO, {}) or {}).get(modelo) or {}
    conf = {"puente": puente, "puerto": puerto, "token": token, "modelo": carpeta, "nombre": modelo, "reposo_s": REPOSO_S,
            "raices": [rutas.GENERACIONES, os.path.join(rutas.NVME, "cache", "brida-miniaturas")],
            "temporal": os.path.join(_temporal(), "imagenes"),
            "razonamiento": spec.get("razonamiento_plantilla") if isinstance(spec.get("razonamiento_plantilla"), dict) else None,
            # Las dos exclusiones fijas: menores junto a contenido sexual.
            "exclusiones": {"menores": generar.patrones_menores(), "sexual": generar.patrones_sexuales()}}
    if puente:
        # `mcode-servidor` prepara el entorno del motor, como en cualquier otra carga.
        env = {**os.environ, "TMPDIR": os.path.join(_temporal(), "tmp")}
        os.makedirs(env["TMPDIR"], mode=0o700, exist_ok=True)
    else:
        env = generar.entorno_generacion(_temporal(), binario=binario, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    if lanzar:
        pid = lanzar(binario, conf, env)
    else:
        registro = os.path.join(env["TMPDIR"], "vlm-servicio.log")
        with util.abrir_privado(registro, "w") as log:
            proc = subprocess.Popen([binario, "-I", EJECUTOR], env=env, stdin=subprocess.PIPE, stdout=log,
                                    stderr=subprocess.STDOUT, cwd=env["TMPDIR"], start_new_session=True, text=True)
        proc.stdin.write(json.dumps(conf, ensure_ascii=False))
        proc.stdin.close()
        pid = proc.pid
        inicio = time.monotonic()
        while time.monotonic() - inicio < ESPERA_ARRANQUE_S and not procesos.escucha(puerto):
            if proc.poll() is not None:
                parar()
                if puente and proc.returncode == NO_CABE:
                    return _salida("aplazado", aplazado={"motivo": idioma.texto("chat_no_cabe")})
                detalle = _ultima_linea(registro) if puente else ""
                return _salida("parado", error={"codigo": "arranque",
                                                "mensaje": detalle or f"el modelo salió con {proc.returncode}"})
            time.sleep(0.5)
        if not procesos.escucha_el_proceso(puerto, pid):
            with contextlib.suppress(OSError):
                os.killpg(proc.pid, signal.SIGTERM)
            parar()
            return _salida("parado", error={"codigo": "puerto", "mensaje": "otro proceso ocupó el puerto del servicio; "
                                                                          "no se le da el token"})
    tope = _tope_declarado(puerto, token)
    util.guardar_json(_estado_ruta(), {"pid": pid, "inicio": procesos.inicio(pid), "puerto": puerto, "modelo": modelo,
                                       "max_tokens": tope, "arrancado": time.strftime("%F %T")}, 0o600)
    return _salida("activo", url=f"http://127.0.0.1:{puerto}/v1/chat", token=token, modelo=modelo, pid=pid,
                   max_tokens=tope)


def parar() -> dict:
    reg = util.leer_json(_estado_ruta(), None) or {}
    if reg and voz_servicio._vivo(reg):
        with contextlib.suppress(OSError):
            os.killpg(int(reg["pid"]), signal.SIGTERM)
        for _ in range(40):
            if not procesos.vivo(int(reg["pid"])):
                break
            time.sleep(0.25)
    with contextlib.suppress(OSError):
        os.unlink(_token_ruta())
    carpeta = os.path.join(_temporal(), "imagenes")
    for n in os.listdir(carpeta) if os.path.isdir(carpeta) else []:
        with contextlib.suppress(OSError):
            os.unlink(os.path.join(carpeta, n))
    with contextlib.suppress(OSError):
        os.unlink(_estado_ruta())
    return _salida("parado")


def chat(datos, *, enviar=None, lanzar=None, sitio=None) -> dict:
    """`vlm-servicio chat`: arranca el servicio si hace falta y le pasa la conversación. Nada se guarda."""
    base = {"version_contrato": VERSION_CONTRATO, "estado": "error", "modelo": None, "respuesta": None,
            "razonamiento": None, "truncado": False, "metricas": None, "guarda_contenido": False, "aplazado": None,
            "error": None}
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        return {**base, "error": {"codigo": "entrada", "mensaje": "version_contrato: 1"}}
    cuerpo = {k: v for k, v in datos.items() if k not in ("version_contrato", "modelo")}
    # El ejecutor de VLM tiene un contrato cerrado y no conoce objetos anidados. Se
    # aplanan TODOS los campos del perfil, incluidos los nuevos, y el cuerpo nunca
    # conserva el objeto `perfil`. Los campos que ya vienen sueltos mandan.
    perfil = cuerpo.pop("perfil", None)
    if isinstance(perfil, dict):
        for clave in ("temperatura", "top_p", "top_k", "repeticion", "min_p",
                      "semilla", "presencia", "frecuencia", "max_tokens",
                      "sistema", "plantilla", "origen_plantilla"):
            if clave in perfil and clave not in cuerpo:
                cuerpo[clave] = perfil[clave]
    # Sin `modelo`, el que ya esté cargado (si lo hay); solo un modelo distinto y nombrado pide parar antes.
    modelo = datos.get("modelo") or (estado().get("modelo") if estado()["estado"] == "activo" else None)
    s = iniciar({"version_contrato": 1, **({"modelo": modelo} if modelo else {})}, lanzar=lanzar, sitio=sitio)
    if s["estado"] != "activo":
        return {**base, "estado": s["estado"], "aplazado": s.get("aplazado"), "error": s.get("error")}
    try:
        codigo, r = (enviar or _enviar)(s["url"], s["token"], cuerpo)
    except (urllib.error.URLError, OSError, ValueError) as e:
        return {**base, "modelo": s["modelo"], "error": {"codigo": "servicio", "mensaje": f"el servicio no respondió "
                                                                                         f"({type(e).__name__})"}}
    r = r if isinstance(r, dict) else {}
    return {**base, "estado": "ok" if codigo == 200 and not r.get("error") else "error", "modelo": s["modelo"],
            **{k: r.get(k) for k in ("respuesta", "razonamiento", "metricas") if k in r},
            "truncado": bool(r.get("truncado")), "error": r.get("error")}


def _enviar(url: str, token: str, cuerpo: dict) -> tuple[int, dict]:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(url, data=json.dumps(cuerpo).encode(), method="POST",
                                 headers={"Content-Type": "application/json", CABECERA: token})
    try:
        with opener.open(req, timeout=TIMEOUT_CHAT_S) as r:
            return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.load(e)
        except ValueError:
            return e.code, {"error": {"codigo": "servicio", "mensaje": f"HTTP {e.code}"}}
