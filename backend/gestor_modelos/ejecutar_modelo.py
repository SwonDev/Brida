"""Ejecuta un modelo sin motor propio: una petición, un proceso aislado y un resultado comprobado.

`iniciar` valida las entradas, copia los archivos a una carpeta privada y lanza un trabajo en su propio grupo de procesos.
El trabajo vuelve a comprobar el modelo, arranca `ejecutor_transformers` dentro del recinto de `aislamiento` y solo
publica lo que cumple el tipo de resultado de la receta. Hay una ejecución a la vez.
"""
from __future__ import annotations

import contextlib
import json
import math
import os
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time

from . import aislamiento, cantidades, idioma, memoria, modelo_ejecutable as me, motores, procesos, receta_modelo, rutas, tareas_transformers, trabajos, util
from .generar import _tipo_audio, _tipo_imagen

TIPO = "ejecutar_modelo"
CONSERVAR = 20
MAX_PETICION = 256 << 10
MAX_LINEA = 8 << 20
MAX_RESULTADO_TEXTO = 400_000
MAX_ESCRITO = 2 << 30        # lo que puede escribir un modelo durante una ejecución, borre o no lo que escribe
CADENCIA_VIGILANTE_S = 1.0
TOKENS = (1, 4096)
TOKENS_POR_DEFECTO = 256
_EXTENSIONES = {"image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp", "audio/wav": ".wav",
                "audio/flac": ".flac", "audio/mpeg": ".mp3"}


class EntradaNoValida(ValueError):
    def __init__(self, codigo: str, **valores):
        self.codigo = codigo
        super().__init__(idioma.texto(f"ejecucion_{codigo}", **valores))


class FueraDelRecinto(ValueError):
    """El modelo intentó publicar algo que no es un archivo suyo."""


def _raiz() -> str:
    return rutas.estado("ejecuciones-modelo")


def _turno() -> util.cerrojo:
    return util.cerrojo(os.path.join(_raiz(), ".cerrojo"))


def _carpeta(jid: str) -> str:
    return os.path.join(_raiz(), jid)


def _error(codigo: str, mensaje: str) -> dict:
    return {"version_contrato": 1, "trabajo": None, "error": {"codigo": codigo, "mensaje": mensaje}}


# ── Entradas ───────────────────────────────────────────────────────────────────────────────────────────────────────

def _copiar_archivo(puerto: dict, origen, destino: str) -> str:
    """Copia la imagen o el audio elegidos. El tipo lo dicen sus bytes, no su nombre."""
    nombre = puerto["nombre"]
    if not isinstance(origen, str) or not os.path.isabs(origen):
        raise EntradaNoValida("entrada_archivo", nombre=nombre)
    try:
        descriptor = os.open(origen, os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        raise EntradaNoValida("entrada_archivo", nombre=nombre) from None
    with os.fdopen(descriptor, "rb") as entrada:
        estado = os.fstat(entrada.fileno())
        if not stat.S_ISREG(estado.st_mode) or not 0 < estado.st_size <= puerto["maximo"]:
            raise EntradaNoValida("entrada_archivo_grande", nombre=nombre, maximo=cantidades.disco(puerto["maximo"], idioma.resolver()))
        copia = os.path.join(destino, nombre)
        with open(copia, "xb") as salida:
            shutil.copyfileobj(entrada, salida, 1 << 20)
    tipo = (_tipo_imagen if puerto["tipo"] == "imagen" else _tipo_audio)(copia)
    if tipo is None or tipo[0] not in puerto["formatos"]:
        raise EntradaNoValida("entrada_formato", nombre=nombre)
    final = copia + _EXTENSIONES[tipo[0]]
    os.rename(copia, final)
    return final


def _entrada(puerto: dict, valor, destino: str):
    nombre, maximo = puerto["nombre"], puerto["maximo"]
    if puerto["tipo"] == "texto":
        if not isinstance(valor, str) or not valor.strip() or len(valor) > maximo:
            raise EntradaNoValida("entrada_texto", nombre=nombre, maximo=maximo)
        return valor
    if puerto["tipo"] == "lista_textos":
        if not isinstance(valor, list) or not 1 <= len(valor) <= maximo \
                or not all(isinstance(v, str) and v.strip() and len(v) <= 200 for v in valor):
            raise EntradaNoValida("entrada_lista", nombre=nombre, maximo=maximo)
        return valor
    return _copiar_archivo(puerto, valor, destino)


def _preparar_entradas(receta: dict, valores: dict, destino: str) -> dict:
    puertos = {p["nombre"]: p for p in receta["entradas"]}
    if not set(valores) <= set(puertos):
        raise EntradaNoValida("entradas_desconocidas", admitidas=", ".join(puertos))
    return {nombre: _entrada(p, valores.get(nombre), destino) for nombre, p in puertos.items()
            if nombre in valores or p.get("obligatoria", True)}


# ── Resultado: lo que sale del recinto no se cree, se comprueba ───────────────────────────────────────────────────

def _texto(valor, maximo: int) -> str:
    if not isinstance(valor, str):
        raise ValueError("texto")
    return "".join(c for c in valor[:maximo] if c.isprintable() or c in "\n\t")


def _numero(valor) -> float | None:
    if valor is None:
        return None
    try:
        if not isinstance(valor, bool) and isinstance(valor, (int, float)) and math.isfinite(valor):
            return round(float(valor), 6)
    except OverflowError:   # un entero que no cabe en un decimal
        pass
    raise ValueError("número")


def _elemento(tipo: str, dato: dict) -> dict:
    limpio = {"etiqueta": _texto(dato["etiqueta"], 200), "puntuacion": _numero(dato["puntuacion"])}
    if tipo == "entidades":
        limpio["texto"] = _texto(dato["texto"], 500)
    if tipo == "regiones":
        caja = [min(1.0, max(0.0, _numero(x))) for x in dato["caja"]]
        if len(caja) != 4:
            raise ValueError("caja")
        limpio["caja"] = caja
    return limpio


def _publicar_archivo(nombre, tipo: str, origen: str, destino: str, maximo: int) -> str:
    """Copia el archivo fuera del recinto si es uno normal, suyo y del tipo prometido.

    El modelo puede cambiar por enlaces su carpeta de salida y la de trabajo: `origen` llega resuelta y no se sigue
    ninguno en todo el camino."""
    if not isinstance(nombre, str) or os.path.basename(nombre) != nombre or nombre in ("", ".", ".."):
        raise FueraDelRecinto(nombre)
    try:
        descriptor = os.open(os.path.join(origen, nombre), os.O_RDONLY | os.O_NOFOLLOW_ANY | os.O_NONBLOCK)
    except OSError as error:
        raise FueraDelRecinto(nombre) from error
    with os.fdopen(descriptor, "rb") as entrada:
        estado = os.fstat(entrada.fileno())
        if not stat.S_ISREG(estado.st_mode) or estado.st_nlink != 1:
            raise FueraDelRecinto(nombre)
        if not 0 < estado.st_size <= maximo:
            raise ValueError("tamaño")
        copia = os.path.join(destino, "resultado")
        with open(copia, "xb") as salida:
            shutil.copyfileobj(entrada, salida, 1 << 20)
    real = (_tipo_imagen if tipo == "imagen" else _tipo_audio)(copia)
    if real is None:
        raise ValueError("formato")
    final = copia + _EXTENSIONES[real[0]]
    os.rename(copia, final)
    return final


def comprobar_resultado(dato, tipo: str, origen: str, destino: str, maximo: int) -> dict:
    """El resultado con solo los campos conocidos de su tipo. Lanza `ValueError` si no lo cumple."""
    if not isinstance(dato, dict) or dato.get("tipo") != tipo:
        raise ValueError("tipo")
    if tipo == "texto":
        return {"tipo": tipo, "texto": _texto(dato["texto"], MAX_RESULTADO_TEXTO), "puntuacion": _numero(dato.get("puntuacion"))}
    if tipo in ("etiquetas", "entidades", "regiones"):
        return {"tipo": tipo, "elementos": [_elemento(tipo, x) for x in dato["elementos"][:200]]}
    if tipo == "vector":
        valores = [_numero(x) for x in dato["valores"][:65536]]
        return {"tipo": tipo, "dimension": len(valores), "valores": valores}
    zonas = [{"etiqueta": _texto(z["etiqueta"], 200), "color": _texto(z["color"], 7), "puntuacion": _numero(z["puntuacion"])}
             for z in (dato.get("zonas") or [])[:40]]
    return {"tipo": tipo, "archivo": _publicar_archivo(dato["archivo"], tipo, origen, destino, maximo), "zonas": zonas}


# ── Trabajo ────────────────────────────────────────────────────────────────────────────────────────────────────────

def _limpiar_antiguas() -> None:
    carpetas = sorted((e for e in os.scandir(_raiz()) if e.is_dir(follow_symlinks=False)), key=lambda e: e.stat().st_mtime)
    for vieja in carpetas[:-CONSERVAR]:
        if not trabajos.vivo(trabajos.leer(vieja.name) or {}):
            shutil.rmtree(vieja.path, ignore_errors=True)


def _lanzar(jid: str) -> int:
    return subprocess.Popen(rutas.orden_python("gestor_modelos.ejecutar_modelo", "--job", jid), start_new_session=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            cwd=rutas.cwd_seguro()).pid


def _exigir(repo) -> me.Preparado:
    modelo = me.exigir(repo)
    libre, necesita = memoria.disponible_para_generar()["libre_gib"], modelo.receta["limites"]["memoria_gib"]
    if libre is not None and libre < necesita:
        raise me.NoEjecutable("sin_memoria", necesita=cantidades.cifra(necesita, idioma.resolver()), libre=cantidades.cifra(max(libre, 0), idioma.resolver()))
    return modelo


def iniciar(datos: dict) -> dict:
    """`{"repo", "max_tokens"?, <entrada>: valor…}` → el trabajo en marcha. Las entradas son las que devuelve `ver`."""
    valores = {k: v for k, v in datos.items() if k not in ("repo", "max_tokens")}
    tokens = datos.get("max_tokens", TOKENS_POR_DEFECTO)
    if isinstance(tokens, bool) or not isinstance(tokens, int) or not TOKENS[0] <= tokens <= TOKENS[1]:
        return _error("entrada", idioma.texto("ejecucion_tokens", minimo=TOKENS[0], maximo=TOKENS[1]))
    try:
        modelo = _exigir(datos.get("repo"))
    except (me.NoEjecutable, receta_modelo.RecetaInvalida) as error:
        return _error("no_ejecutable", str(error))
    receta = modelo.receta
    os.makedirs(_raiz(), mode=0o700, exist_ok=True)
    with _turno():
        anteriores = [t for t in trabajos.listar() if t.get("tipo") == TIPO]
        if any(map(trabajos.vivo, anteriores)):
            return _error("ocupado", idioma.texto("ejecucion_ocupado"))
        for anterior in anteriores:
            _parar_huerfano(anterior)
        _limpiar_antiguas()
        jid = trabajos.nuevo_id()
        trabajo = os.path.join(_carpeta(jid), "trabajo")
        for carpeta in (_carpeta(jid), trabajo, os.path.join(trabajo, "entradas"), os.path.join(trabajo, "salida")):
            os.mkdir(carpeta, 0o700)
        try:
            entradas = _preparar_entradas(receta, valores, os.path.join(trabajo, "entradas"))
        except EntradaNoValida as error:
            shutil.rmtree(_carpeta(jid), ignore_errors=True)
            return _error("entrada", str(error))
        receta_modelo.guardar(receta, codigo=modelo.codigo)
        util.guardar_json(os.path.join(_carpeta(jid), "peticion.json"),
                          {"repo": receta["modelo"]["repo"], "entradas": entradas, "max_tokens": tokens})
        trabajos.registrar(TIPO, {"id": jid, "repo": receta["modelo"]["repo"], "tarea": receta["ejecutor"]["tarea"],
                                  "nombre": receta["modelo"]["repo"].split("/")[1]})
        trabajos.iniciar(jid, pid=_lanzar(jid))
    return estado(jid)


def _entorno(datos: str) -> dict:
    temporal, hf = os.path.join(datos, "tmp"), os.path.join(datos, "hf")
    os.makedirs(temporal, mode=0o700, exist_ok=True)
    return {"PATH": "/usr/bin:/bin", "HOME": datos, "TMPDIR": temporal, "LANG": "en_US.UTF-8", "HF_HOME": hf,
            "HF_MODULES_CACHE": os.path.join(hf, "modules"), "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
            "TOKENIZERS_PARALLELISM": "false", "PYTHONDONTWRITEBYTECODE": "1", "MPLCONFIGDIR": temporal}


def orden_ejecutor(python: str, modelo: me.Preparado, datos: str) -> list[str]:
    """El código del modelo lee su carpeta, menos lo que la persona no ha visto, y sus archivos del almacén común."""
    ejecutor = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ejecutor_transformers.py")
    return [*aislamiento.orden(datos=datos, subprocesos=False, vedado={
        f"VEDADO{i}": ruta for i, ruta in enumerate(modelo.vedados())}, lectura={
        "INSTALACION": os.path.dirname(os.path.dirname(python)),
        "PYTHON": os.path.dirname(os.path.dirname(os.path.realpath(python))),
        "MODELO": me.carpeta_repo(modelo.receta["modelo"]["repo"]), "EJECUTOR": ejecutor,
        **{f"COMUN{i}": ruta for i, ruta in enumerate(modelo.comunes())}}), python, "-I", "-B", ejecutor]


class _Ejecucion:
    """El proceso del modelo: sus límites, su cancelación y sus eventos. El recinto no le deja crear otros, así que basta
    con matarlo a él. `corte` dice por qué se le paró: `cancelado`, `plazo`, `memoria` o `disco`."""

    def __init__(self, orden: list[str], entorno: dict, datos: str, limites: dict):
        self.corte: str | None = None
        self.proceso = subprocess.Popen(orden, env=entorno, cwd=datos, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, process_group=0)
        self._terminada = threading.Event()
        threading.Thread(target=self._vigilar, args=(limites["plazo_s"], tope_memoria_gib(limites["memoria_gib"])), daemon=True).start()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self._terminada.set()
        self.proceso.kill()
        self.proceso.wait()

    def _vigilar(self, plazo_s: float, memoria_gib: float) -> None:
        limite = time.monotonic() + plazo_s
        while not self._terminada.wait(max(0.0, min(CADENCIA_VIGILANTE_S, limite - time.monotonic()))):
            if time.monotonic() >= limite:
                return self.cortar("plazo")
            if (procesos.huella_gib(self.proceso.pid) or 0) > memoria_gib:
                return self.cortar("memoria")
            if (procesos.escrito_bytes(self.proceso.pid) or 0) > MAX_ESCRITO:
                return self.cortar("disco")

    def cortar(self, motivo: str) -> None:
        self.corte = self.corte or motivo
        self.proceso.kill()

    def eventos(self, peticion: dict):
        """Los eventos que emite, hasta que termina. La entrada queda abierta: si este proceso muere, el modelo también."""
        try:
            self.proceso.stdin.write(json.dumps(peticion).encode() + b"\n")
            self.proceso.stdin.flush()
        except BrokenPipeError:
            return
        while linea := self.proceso.stdout.readline(MAX_LINEA):
            try:
                evento = json.loads(linea, parse_constant=lambda _: None)
            except (ValueError, RecursionError):
                continue
            if isinstance(evento, dict):
                yield evento


def tope_memoria_gib(prevista: float) -> float:
    """Cuánta memoria se le deja ocupar: el doble de lo previsto, sin acercarse a la del Mac."""
    return min(prevista * 2 + 4, procesos.ram_total_gib() * 0.8)


def _fallo(jid: str, codigo: str, **valores) -> str:
    mensaje = idioma.texto(f"ejecucion_{codigo}", **valores)
    trabajos.actualizar(jid, estado="fallido", mensaje=mensaje, codigo=codigo)
    return mensaje


def _correr(jid: str, peticion: dict, preparar_cancelacion) -> None:
    modelo = _exigir(peticion["repo"])
    receta = modelo.receta
    ident = receta_modelo.guardar(receta, codigo=modelo.codigo)
    huella = receta_modelo.huella(receta_modelo.leer(ident))
    datos = os.path.realpath(os.path.join(_carpeta(jid), "trabajo"))
    salida = os.path.join(datos, "salida")
    ultimo, dispositivo, sin_gpu = {}, None, None
    trabajos.actualizar(jid, fase="cargando")
    python = motores.binario(me.MOTOR)
    with _Ejecucion(orden_ejecutor(python, modelo, datos), _entorno(datos), datos,
                    receta["limites"]) as ejecucion:
        preparar_cancelacion(ejecucion)
        for evento in ejecucion.eventos({"modelo": os.path.realpath(modelo.carpeta), "tarea": receta["ejecutor"]["tarea"],
                                         "entradas": peticion["entradas"], "salida": salida, "codigo": bool(modelo.codigo),
                                         "max_tokens": peticion["max_tokens"]}):
            if evento.get("evento") == "listo":   # aún no ha cargado nada del modelo
                trabajos.actualizar(jid, modelo={"pid": ejecucion.proceso.pid, "inicio": procesos.inicio(ejecucion.proceso.pid)})
            elif evento.get("evento") == "cargado":
                dispositivo = "cpu" if evento.get("dispositivo") == "cpu" else "mps"
                trabajos.actualizar(jid, fase="ejecutando", dispositivo=dispositivo)
            elif evento.get("evento") == "sin_gpu":
                sin_gpu = True
            elif evento.get("evento") in ("hecho", "error"):
                ultimo = evento
                break

    def anotar(superada: bool, motivo: str | None = None) -> None:
        receta_modelo.anotar_humo(ident, huella, superada=superada, version_motor=motores.version_instalada(me.MOTOR),
                                  dispositivo=dispositivo, motivo=motivo)

    if ejecucion.corte == "cancelado":
        trabajos.actualizar(jid, estado="cancelado", mensaje="")
    elif ejecucion.corte:
        anotar(False, _fallo(jid, ejecucion.corte, minutos=round(receta["limites"]["plazo_s"] / 60),
                             memoria=round(tope_memoria_gib(receta["limites"]["memoria_gib"])), disco=cantidades.disco(MAX_ESCRITO, idioma.resolver())))
    elif ultimo.get("evento") == "hecho":
        try:
            resultado = comprobar_resultado(ultimo.get("resultado"), receta["salidas"][0]["tipo"], salida, _carpeta(jid),
                                            receta["limites"]["salida_bytes"])
            segundos, memoria_gib = _numero(ultimo.get("segundos")), _numero(ultimo.get("memoria_gib"))
        except FueraDelRecinto:
            receta_modelo.poner_en_cuarentena(ident)
            me.retirar_permiso(peticion["repo"])
            _fallo(jid, "fuera_del_recinto")
            return
        except (KeyError, TypeError, ValueError, AttributeError):
            anotar(False, _fallo(jid, "resultado_no_valido"))
            return
        util.guardar_json(os.path.join(_carpeta(jid), "resultado.json"), resultado)
        anotar(True)
        trabajos.actualizar(jid, estado="completado", dispositivo=dispositivo, segundos=segundos, memoria_gib=memoria_gib,
                            mensaje=idioma.texto("ejecucion_sin_gpu") if sin_gpu else "")
    elif ultimo.get("codigo") == "entrada_hueco":
        _fallo(jid, "entrada_hueco")
    else:
        detalle = " ".join(_texto(str(ultimo.get("mensaje") or ""), 300).split())
        anotar(False, _fallo(jid, "fallo_del_modelo", detalle=detalle) if detalle else _fallo(jid, "cierre_inesperado"))


def trabajo(jid: str) -> int:
    """El proceso de una ejecución. La petición se borra al leerla y la carpeta del modelo, al terminar."""
    ruta = os.path.join(_carpeta(jid), "peticion.json")
    with _turno():   # hasta que `iniciar` ha anotado el proceso: los dos escriben el mismo registro
        peticion = util.leer_json(ruta, None)
    if not isinstance(peticion, dict):
        return 2
    os.unlink(ruta)
    en_marcha: list[_Ejecucion] = []
    cancelada = threading.Event()

    def cancelar(*_) -> None:
        cancelada.set()
        for ejecucion in en_marcha:
            ejecucion.cortar("cancelado")

    def preparar_cancelacion(ejecucion: _Ejecucion) -> None:
        en_marcha.append(ejecucion)
        if cancelada.is_set():
            ejecucion.cortar("cancelado")

    signal.signal(signal.SIGTERM, cancelar)
    try:
        _correr(jid, peticion, preparar_cancelacion)
    except (OSError, ValueError) as error:
        trabajos.actualizar(jid, estado="fallido", mensaje=str(error)[:400], codigo="no_ejecutable")
    finally:
        shutil.rmtree(os.path.join(_carpeta(jid), "trabajo"), ignore_errors=True)
    return 0


def _parar_huerfano(t: dict) -> None:
    """Para al modelo cuyo trabajo ha muerto. Termina solo al cerrarse su entrada, salvo que su código lo impida, y sin el
    trabajo nadie le pone límites."""
    modelo = t.get("modelo")
    if modelo and modelo["inicio"] is not None and not trabajos.vivo(t) and procesos.inicio(modelo["pid"]) == modelo["inicio"]:
        with contextlib.suppress(ProcessLookupError):
            os.kill(modelo["pid"], signal.SIGKILL)


def estado(jid: str) -> dict:
    t = trabajos.leer(jid)
    if t is None or t.get("tipo") != TIPO:
        return _error("no_existe", idioma.texto("ejecucion_trabajo_desconocido"))
    if t["estado"] == "cancelando":
        t = trabajos.confirmar_cancelacion(jid)
    elif t["estado"] not in trabajos.ESTADOS_TERMINALES and not trabajos.vivo(t):
        t = trabajos.leer(jid)   # pudo terminar entre las dos lecturas
        if t["estado"] not in trabajos.ESTADOS_TERMINALES:
            t = trabajos.actualizar(jid, estado="fallido", mensaje=idioma.texto("ejecucion_cierre_inesperado"))
    _parar_huerfano(t)
    meta = t.get("meta") or {}
    resultado = util.leer_json(os.path.join(_carpeta(jid), "resultado.json"), None) if t["estado"] == "completado" else None
    return {"version_contrato": 1, "error": None, "trabajo": {
        "id": jid, "repo": meta.get("repo"), "nombre": meta.get("nombre"), "tarea": meta.get("tarea"), "estado": t["estado"],
        "fase": t.get("fase"), "mensaje": t.get("mensaje") or None, "dispositivo": t.get("dispositivo"),
        "segundos": t.get("segundos"), "memoria_gib": t.get("memoria_gib"), "creado": t.get("creado"), "resultado": resultado}}


def cancelar(jid: str) -> dict:
    if estado(jid)["error"] is None and trabajos.cancelar(jid):
        trabajos.confirmar_cancelacion(jid, esperar=5.0)
    return estado(jid)


def reciente(repo: str) -> dict | None:
    """La última ejecución del modelo, si sigue en marcha o conserva su resultado: quien abre la ficha la retoma,
    aunque la lanzara el Asistente."""
    propias = [t for t in trabajos.listar() if t.get("tipo") == TIPO and (t.get("meta") or {}).get("repo") == repo]
    if not propias:
        return None
    t = estado(max(propias, key=lambda t: t.get("creado") or 0)["id"])["trabajo"]
    return t if t and (t["resultado"] or t["estado"] not in trabajos.ESTADOS_TERMINALES) else None


# ── Lo mismo, a la medida de un modelo de lenguaje ─────────────────────────────────────────────────────────────────

POR_PAGINA = 5


def consultar(datos: dict) -> dict:
    """Los modelos cuyo nombre contiene `texto`, de cinco en cinco: si se pueden ejecutar, qué piden y qué devuelven."""
    texto, desde = datos.get("texto", ""), datos.get("desde", 0)
    if not isinstance(texto, str) or isinstance(desde, bool) or not isinstance(desde, int) or desde < 0:
        return {"version_contrato": 1, "modelos": [], "total": 0,
                "error": {"codigo": "entrada", "mensaje": idioma.texto("ejecucion_orden")}}
    listado = me.listar()
    modelos = [m for m in listado["modelos"] if texto.strip().lower() in m["repo"].lower()]
    filas = []
    for m in modelos[desde:desde + POR_PAGINA]:
        entradas, resultado = tareas_transformers.TAREAS.get(m["tarea"] if m["estado"] == "lista" else None, ((), None))
        filas.append({"repo": m["repo"], "tarea": m["tarea"], "ejecutable": m["ejecutable"],
                      "motor": m["motor"] and m["motor"]["nombre"], "motivo": m["motivo"],
                      "entradas": [e["nombre"] for e in entradas], "resultado": resultado})
    return {"version_contrato": 1, "modelos": filas, "total": len(modelos), "error": listado["error"]}


def _principio(texto: str, octetos: int) -> str:
    """Lo que cabe en `octetos`: el límite de una herramienta se mide en UTF-8, no en letras."""
    return texto.encode()[:octetos].decode(errors="ignore")


def resultado(jid: str) -> dict:
    """Cómo va una ejecución y el principio de su resultado. El completo se ve en Brida."""
    respuesta = estado(jid)
    if respuesta["error"]:
        return respuesta
    t = respuesta["trabajo"]
    completo = t["resultado"] or {}
    breve = {"tipo": completo.get("tipo")}
    if "texto" in completo:
        texto = _principio(completo["texto"], 900)
        breve.update(texto=texto, recortado=texto != completo["texto"])
    elif "elementos" in completo:
        breve.update(elementos=[{k: v if k != "etiqueta" else _principio(v, 60) for k, v in e.items() if k in ("etiqueta", "puntuacion")}
                                for e in completo["elementos"][:10]], total=len(completo["elementos"]))
    elif "dimension" in completo:
        breve.update(dimension=completo["dimension"])
    return {"version_contrato": 1, "error": None, "trabajo": {
        **{k: t[k] for k in ("id", "repo", "tarea", "estado", "fase", "mensaje")}, "resultado": breve if completo else None}}


def ver(datos: dict) -> dict:
    """`{"repo"}` devuelve la ficha entera, que pinta la app; `{"texto", "desde"}` y `{"ejecucion"}`, resúmenes."""
    if "ejecucion" in datos:
        return resultado(str(datos["ejecucion"]))
    if "repo" in datos:
        ficha = me.ver(datos["repo"])
        return {**ficha, "trabajo": reciente(datos["repo"]) if ficha["modelo"] else None}
    return consultar(datos)


ORDENES_CON_ENTRADA = {"ver": ver, "iniciar": iniciar, "autorizar": me.autorizar, "revocar": me.revocar}

ORDENES_DE_TRABAJO = {"estado": estado, "cancelar": cancelar}


def despachar(argv: list[str], leer_entrada) -> dict:
    """`modelo-ejecucion …`: el veredicto de cada modelo, sus ejecuciones y el permiso para el código que traiga."""
    if argv[1:] == ["listar", "--json"]:
        return me.listar()
    if len(argv) == 3 and argv[1] in ORDENES_CON_ENTRADA and argv[2] == "--json-stdin":
        datos = leer_entrada()
        try:
            return ORDENES_CON_ENTRADA[argv[1]](datos if isinstance(datos, dict) else {})
        except (me.NoEjecutable, receta_modelo.RecetaInvalida) as error:
            return {"version_contrato": 1, "modelo": None, "trabajo": None,
                    "error": {"codigo": error.codigo, "mensaje": str(error)}}
    if len(argv) == 4 and argv[1] in ORDENES_DE_TRABAJO and argv[3] == "--json":
        return ORDENES_DE_TRABAJO[argv[1]](argv[2])
    raise ValueError(idioma.texto("ejecucion_orden"))


if __name__ == "__main__":
    sys.exit(trabajo(sys.argv[2]) if len(sys.argv) == 3 and sys.argv[1] == "--job" else 2)
