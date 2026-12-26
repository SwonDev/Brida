"""«Construir con piezas» dentro de `generar`: un modelo de lenguaje escribe el objeto, Sculta lo compila y Brida lo revisa.

Es una generación como las demás (trabajo, receta, efímera hasta guardarla, Galería), con tres cosas propias:
- el modelo es uno de los de texto del Mac, no una pieza del inventario de imagen;
- cada versión se queda en la carpeta del trabajo, y `construccion.json` (0600) las cuenta: lo que ha visto el modelo sale
  de lo que pidió la persona, así que no va al registro de trabajos;
- un cambio es otra construcción que parte de una versión de la anterior (`partida`).
"""
from __future__ import annotations

import contextlib
import json
import os
import queue
import re
import shutil
import threading
import time
import urllib.error
import urllib.request

from . import claves_motor, construir_piezas, idioma, modelo_omision, motores, nombres_modelo, rutas, taller_sculta, usdz_de_glb, util
from .generar_procesos import _copiar_entradas, _sha_archivo
from .generar_reglas import ID_JOB, VERSION_CONTRATO, Cancelado, ErrorEntrada
from .generar_turno import _Trabajo

MOTOR, MODO, EJECUTOR = "sculta", "piezas", "piezas"
ROLES = ("imagen", "imagen_2", "imagen_3", "imagen_4", "imagen_5")
RESULTADO = "objeto"
ARCHIVO = "construccion.json"
SILENCIO_S = 300          # sin una sola respuesta del modelo: se da por colgado
TOPE_PENSADO = 32000      # letras pensadas sin empezar a contestar: ya no va a hacerlo, y se le vuelve a preguntar sin pensar
CASI_TAN_GRANDE = 0.4     # del peso del más capaz: ahí el que ya está encendido construye igual de bien y antes
_IDIOMAS = {"es": "español", "en": "inglés", "zh-Hans": "chino simplificado"}
_RE_VERSION = re.compile(r"version-\d{2}\Z")


# ── La petición ──────────────────────────────────────────────────────────────────────────────────────────────────
def modelos(*, ve: bool = False, filas: list[dict] | None = None) -> list[dict]:
    """Los modelos con los que se puede construir, el preferido primero. Con `ve`, solo los que ven imágenes."""
    from . import texto_estudio
    filas = texto_estudio.listar_modelos() if filas is None else filas
    orden = modelo_omision.ordenados({f["ident"]: f for f in filas}, vision=ve)
    return sorted((f for f in filas if f["ident"] in orden), key=lambda f: orden.index(f["ident"]))


def _preferido(candidatos: list[dict]) -> dict | None:
    """El más capaz de los que ven, o de todos si no ve ninguno. Son muchas preguntas seguidas: si hay uno encendido casi tan
    grande, se empieza ya con ese en vez de esperar a que se encienda otro más lento."""
    filas = [f for f in candidatos if f["vision"]] or candidatos
    if not filas:
        return None
    return next((f for f in filas if f.get("cargado") and (f["pesos_gib"] or 0) >= CASI_TAN_GRANDE * (filas[0]["pesos_gib"] or 0)), filas[0])


def elegir_modelo(pedido: str | None, *, con_imagenes: bool, filas: list[dict] | None = None) -> dict:
    """El que pide la persona o el mejor de los que tiene. Si hay para elegir, uno que vea: así revisa lo que hace."""
    candidatos = modelos(filas=filas)
    if pedido:
        buscado = pedido.strip().lower()
        fila = next((f for f in candidatos if buscado in (f["ident"].lower(), f["nombre"].lower())), None) \
            or next((f for f in candidatos if buscado and buscado in f["nombre"].lower()), None)
        if fila is None:
            raise ErrorEntrada("recurso", idioma.texto("generar_modelo_no_sirve", modelo=pedido[:80]))
    else:
        fila = _preferido(candidatos)
        if fila is None:
            raise ErrorEntrada("recurso", idioma.texto("piezas_sin_modelo"))
    if con_imagenes and not fila["vision"]:
        raise ErrorEntrada("recurso", idioma.texto("piezas_modelo_no_ve", modelo=nombres_modelo.visible(fila["nombre"])))
    return fila


def _partida(valor) -> dict | None:
    """La versión de la que parte un cambio: su guion y lo que se había pedido hasta entonces."""
    if valor is None:
        return None
    if not isinstance(valor, dict) or set(valor) != {"job_id", "version"} or not ID_JOB.fullmatch(str(valor["job_id"])):
        raise ErrorEntrada("entrada", "partida: {job_id, version}")
    carpeta = carpeta_de(valor["job_id"])
    datos = _leer(carpeta) if carpeta else None
    receta = util.leer_json(os.path.join(carpeta or "", "receta.json"), None) if carpeta else None
    version = next((v for v in (datos or {}).get("versiones") or [] if v.get("numero") == valor["version"]), None)
    if version is None or not isinstance(receta, dict):
        raise ErrorEntrada("recurso", idioma.texto("piezas_sin_partida"))
    try:
        with open(os.path.join(carpeta, f"{version['archivo']}.sculta"), encoding="utf-8") as f:
            guion = f.read()
    except OSError:
        raise ErrorEntrada("recurso", idioma.texto("piezas_sin_partida")) from None
    return {"job_id": valor["job_id"], "version": valor["version"], "guion": guion, "receta": receta}


def _las_de_antes(receta: dict, plantilla: dict) -> list[dict]:
    """Las imágenes de un encargo anterior que siguen siendo las mismas, comprobadas como si se pidieran ahora."""
    from .generar_validacion import _entradas
    res = []
    for e in receta.get("entradas") or []:
        if not isinstance(e, dict) or e.get("rol") not in ROLES or not isinstance(e.get("ruta"), str):
            continue
        with contextlib.suppress(ErrorEntrada, OSError):
            nueva = _entradas({"entradas": [{"rol": e["rol"], "ruta": e["ruta"]}]}, {**plantilla, "entradas_requeridas": [e["rol"]]})
            res += [n for n in nueva if n["sha256"] == e.get("sha256")]
    return res


def validar(datos: dict, plantilla: dict, *, filas: list[dict] | None = None) -> dict:
    """Lo propio de una construcción, una vez comprobados el motor y la plantilla. Devuelve lo que aporta a la receta."""
    from .generar_validacion import _entradas, _texto
    prompt = _texto(datos, "prompt", False).strip()
    partida = _partida(datos.get("partida"))
    dadas = datos.get("entradas") or []
    roles = [e.get("rol") for e in dadas if isinstance(e, dict)] if isinstance(dadas, list) else []
    if set(roles) - set(ROLES):
        raise ErrorEntrada("entrada", f"entradas: hasta {len(ROLES)} imágenes ({', '.join(ROLES)})")
    entradas = _entradas(datos, {**plantilla, "entradas_requeridas": roles})
    if partida and not entradas:   # las imágenes del encargo siguen valiendo mientras estén en su sitio
        entradas = _las_de_antes(partida["receta"], plantilla)
    if not prompt and (partida or not entradas):
        raise ErrorEntrada("entrada", idioma.texto("piezas_falta_encargo"))
    pedido = datos.get("modelo")
    if pedido is not None and (not isinstance(pedido, dict) or set(pedido) != {"id"} or not isinstance(pedido["id"], str)):
        raise ErrorEntrada("entrada", "modelo: {id}")
    fila = elegir_modelo((pedido or {}).get("id"), con_imagenes=bool(entradas) and not partida, filas=filas)
    anterior = (partida or {}).get("receta") or {}
    encargo = "\n".join(filter(None, [anterior.get("encargo") or anterior.get("prompt"),
                                      # La versión 0 de un cambio es el objeto de antes de hacerlo: ese cambio se ha deshecho.
                                      f"Cambio ya hecho: {anterior['prompt']}" if anterior.get("partida") and partida["version"] else None])) \
        if partida else prompt
    return {"prompt": prompt, "encargo": encargo, "entradas": entradas if fila["vision"] else [],
            "modelo": {"id": fila["ident"], "nombre": nombres_modelo.visible(fila["nombre"]), "ve": bool(fila["vision"]),
                       "bytes": int(float(fila["pesos_gib"] or 0) * 1024 ** 3)},
            "partida": {k: partida[k] for k in ("job_id", "version")} if partida else None,
            "guion_partida": partida["guion"] if partida else ""}


# ── Hablar con el modelo ─────────────────────────────────────────────────────────────────────────────────────────
class Conversacion:
    """Las peticiones al modelo elegido: lo enciende si hace falta y lee su respuesta según la escribe, para poder parar a
    mitad de frase."""

    def __init__(self, trabajo: _Trabajo, ident: str, nombre: str, *, encender=None, servido=None, abrir=None):
        from . import carga, estado
        self.trabajo, self.ident, self.nombre = trabajo, ident, nombre
        self._encender = encender or carga.encender_al_usar
        self._servido = servido or (lambda: carga.servido(ident, estado.catalogo().get(ident) or {}))
        self._abrir = abrir or claves_motor.abrir
        self.tokens = 0

    def _puerto(self) -> int:
        donde = self._servido()
        if not donde["cargado"]:
            self.trabajo.publicar(paso=idioma.texto("piezas_encendiendo", modelo=self.nombre))
            r = self._encender(self.ident, self.nombre)
            donde = self._servido()
            if not donde["cargado"]:
                raise RuntimeError((r.get("error") or {}).get("mensaje") or idioma.texto("texto_no_encendio", nombre=self.nombre))
        return int(donde["puerto"])

    def comprobar(self) -> None:
        """Lo que haya pedido la persona mientras tanto: cancelar o quedarse con lo que hay."""
        self.trabajo.comprobar()
        if ((self.trabajo.tm.leer(self.trabajo.jid) or {}).get("meta") or {}).get("quedarse"):
            raise construir_piezas.Parada()

    def __call__(self, mensajes, *, esfuerzo: str, tope: int, al_texto=None) -> str:
        self.comprobar()
        cuerpo = {"model": self.ident, "messages": mensajes, "max_tokens": tope, "stream": True, "reasoning_effort": esfuerzo,
                  "stream_options": {"include_usage": True}}
        for intento in (1, 2):
            peticion = urllib.request.Request(f"http://127.0.0.1:{self._puerto()}/v1/chat/completions", method="POST",
                                              data=json.dumps(cuerpo).encode(), headers={"Content-Type": "application/json"})
            try:
                return self._leer(peticion, al_texto)
            except urllib.error.HTTPError as e:
                if e.code in (400, 413, 422):   # repetirlo daría lo mismo: casi siempre es que no le cabe
                    raise RuntimeError(idioma.texto("piezas_no_le_cabe", modelo=self.nombre)) from None
                if intento == 2:
                    raise RuntimeError(idioma.texto("piezas_modelo_callado", modelo=self.nombre)) from None
            except OSError:   # el modelo se apagó entre dos preguntas: se enciende otra vez, una sola
                if intento == 2:
                    raise RuntimeError(idioma.texto("piezas_modelo_callado", modelo=self.nombre)) from None
        raise AssertionError

    def _leer(self, peticion, al_texto) -> str:
        cola: queue.Queue = queue.Queue()
        cerrar = threading.Event()

        def recibir():
            try:
                with self._abrir(peticion, SILENCIO_S) as r:
                    for linea in r:
                        if cerrar.is_set():
                            return
                        cola.put(linea)
                cola.put(None)
            except Exception as e:   # noqa: BLE001 — lo cuenta quien espera
                cola.put(e)
        threading.Thread(target=recibir, daemon=True).start()
        texto, pensado, ultimo = "", 0, time.monotonic()
        try:
            while True:
                try:
                    linea = cola.get(timeout=0.5)
                except queue.Empty:
                    self.comprobar()
                    if time.monotonic() - ultimo > SILENCIO_S:
                        raise OSError("silencio") from None
                    continue
                if linea is None:
                    return texto
                if isinstance(linea, urllib.error.HTTPError):
                    raise linea
                if isinstance(linea, Exception):
                    raise OSError(type(linea).__name__) from linea
                if time.monotonic() - ultimo > 0.5:
                    self.comprobar()
                    ultimo = time.monotonic()
                nuevo, mudo = self._trozo(linea)
                texto, pensado = texto + nuevo, pensado + mudo
                if not texto and pensado > TOPE_PENSADO:
                    return ""
                if al_texto and texto:
                    al_texto(texto)
        finally:
            cerrar.set()

    def _trozo(self, linea: bytes) -> tuple[str, int]:
        """Lo que contesta esa línea y cuántas letras trae de lo que piensa sin decirlo."""
        if not linea.startswith(b"data:"):
            return "", 0
        try:
            d = json.loads(linea[5:])
        except ValueError:
            return "", 0
        self.tokens += int((d.get("usage") or {}).get("completion_tokens") or 0)
        deltas = [c.get("delta") or {} for c in d.get("choices") or []]
        return "".join(str(x.get("content") or "") for x in deltas), \
            sum(len(str(x.get("reasoning_content") or x.get("reasoning") or "")) for x in deltas)


# ── El trabajo ───────────────────────────────────────────────────────────────────────────────────────────────────
class _Diario:
    """`construccion.json`: lo que se ve mientras se construye y lo que queda después."""

    def __init__(self, carpeta: str, trabajo: _Trabajo, vueltas: int):
        self.carpeta, self.trabajo = carpeta, trabajo
        self.datos = {"fase": "encendiendo", "empezada": time.time(), "vuelta": 0, "vueltas": vueltas, "vivo": None, "piezas": 0, "elegida": None,
                      "motivo": None, "versiones": []}
        self.escribir()

    def escribir(self) -> None:
        ruta = os.path.join(self.carpeta, ARCHIVO)
        with util.abrir_privado(ruta + ".tmp", "w") as f:
            json.dump(self.datos, f, ensure_ascii=False, indent=1)
        os.replace(ruta + ".tmp", ruta)

    def __call__(self, que: str, **d) -> None:
        if que == "fase":
            self.datos.update(fase=d["fase"], vuelta=d["vuelta"])
            self.trabajo.publicar(fase="generando", paso=idioma.texto(f"piezas_{d['fase']}"),
                                  progreso={"hechos": d["vuelta"], "total": self.datos["vueltas"] + 1, "unidad": "vueltas"})
        elif que == "vivo":
            self.datos.update(vivo=d["imagen"], piezas=d["piezas"])
        else:
            v, mejor = d["version"], d["mejor"]
            c = v.compilado
            self.datos["versiones"].append({
                "numero": v.numero, "archivo": v.archivo, "segundos": v.segundos, "piezas": len(c.piezas), "cerradas": c.cerradas,
                "triangulos": c.triangulos, "faltan": len(c.apartadas), "sueltas": len(c.sueltas), "sirve": c.sirve, "gana": v.gana,
                "cambios": v.cambios})
            self.datos.update(elegida=mejor.numero if mejor else None, vivo=None)
        self.escribir()


def ejecutar(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str, *, taller=None, conversacion=None) -> list[dict]:
    """El adaptador de `generar`: construye y deja en `objeto.glb` y `objeto.png` la mejor versión."""
    binario = motores.binario(MOTOR)
    if taller is None and (not binario or not os.path.isfile(binario)):
        raise RuntimeError(idioma.texto("motor_falta_instalar", nombre="Sculta"))
    p, modelo = receta["parametros"], receta["modelo"]
    diario = _Diario(carpeta, trabajo, p["vueltas"])
    hablar = conversacion or Conversacion(trabajo, modelo["id"], modelo["nombre"])
    copias = _copiar_entradas(receta, trabajo.jid)
    propio = None if taller else taller_sculta.Taller(binario, carpeta)
    try:
        trabajo.marca("listo")
        referencias = [os.path.join(rutas.GENERACIONES, "entradas", copias[r]) for r in ROLES if r in copias]
        partida = receta.get("guion_partida") or ""
        try:
            hecho = construir_piezas.Constructor(
                taller or propio, hablar, encargo=receta["encargo"], referencias=referencias,
                ve=modelo["ve"], idioma=_IDIOMAS.get(idioma.de_la_persona(), "español"), vueltas=p["vueltas"], minutos=p["minutos"],
                cambio=receta["prompt"] if partida else "", partida=partida, avisar=diario).construir()
        except construir_piezas.NadaQueEnsenar as e:
            if str(e) == "parada":
                raise Cancelado() from None
            raise RuntimeError(idioma.texto("piezas_nada", modelo=modelo["nombre"])) from None
        except construir_piezas.CambioSinHacer as e:
            if str(e) == "parada":
                raise Cancelado() from None
            raise RuntimeError(idioma.texto("piezas_sin_cambio", modelo=modelo["nombre"])) from None
        except taller_sculta.FalloTaller:
            raise RuntimeError(idioma.texto("piezas_programa")) from None
        diario.datos.update(motivo=hecho.motivo, fase="terminado", vivo=None)
        salidas = _poner(carpeta, hecho.mejor.archivo)
        diario.escribir()
        trabajo.marca("fin", sobrescribir=True)
        c = hecho.mejor.compilado
        trabajo.metricas_motor = {"generacion_s": hecho.segundos, "vueltas": hecho.vueltas, "piezas": len(c.piezas),
                                  "cerradas": c.cerradas, "triangulos": c.triangulos,
                                  "vertices": sum(int(x.get("verts") or 0) for x in c.piezas.values()),
                                  "tokens": getattr(hablar, "tokens", None)}
        return salidas
    finally:
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)
        if propio:
            propio.cerrar()
        for resto in ("vivo.png", "vivo-siguiente.png", "vivo.glb", "vivo.sculta"):
            with contextlib.suppress(OSError):
                os.unlink(os.path.join(carpeta, resto))


def _poner(carpeta: str, archivo: str) -> list[dict]:
    """Esa versión como resultado del trabajo: primero el objeto, después su imagen."""
    salidas = []
    for origen, extension, mime in ((f"{archivo}.glb", ".glb", "model/gltf-binary"), (f"{archivo}-mini.png", ".png", "image/png")):
        ruta, destino = os.path.join(carpeta, origen), os.path.join(carpeta, RESULTADO + extension)
        if not os.path.isfile(ruta):
            continue
        shutil.copyfile(ruta, destino + ".tmp")
        os.chmod(destino + ".tmp", 0o600)
        os.replace(destino + ".tmp", destino)
        salidas.append({"ruta": destino, "mime": mime, "bytes": os.path.getsize(destino), "sha256": _sha_archivo(destino)})
    return salidas


# ── Lo que se pide después ───────────────────────────────────────────────────────────────────────────────────────
def carpeta_de(job_id: str) -> str | None:
    """La carpeta de una construcción, esté guardada o no."""
    from . import generaciones, trabajos
    meta = (trabajos.leer(job_id) or {}).get("meta") or {}
    if meta.get("carpeta") and os.path.isdir(meta["carpeta"]):
        return meta["carpeta"]
    return next((c["carpeta"] for c in generaciones.carpetas() if c["job_id"] == job_id), None)


def _leer(carpeta: str) -> dict | None:
    datos = util.leer_json(os.path.join(carpeta, ARCHIVO), None)
    if not isinstance(datos, dict) or not isinstance(datos.get("versiones"), list):
        return None
    datos["versiones"] = [v for v in datos["versiones"] if isinstance(v, dict) and _RE_VERSION.fullmatch(str(v.get("archivo")))]
    return datos


def estado(carpeta: str | None) -> dict | None:
    """Lo que ve la app: las versiones con sus rutas. En el disco van relativas, para que valgan al mover la carpeta."""
    datos = _leer(carpeta) if carpeta else None
    if datos is None:
        return None

    def ruta(nombre: str | None) -> str | None:
        r = os.path.join(carpeta, nombre) if nombre else ""
        return r if r and os.path.isfile(r) else None
    versiones = [{**{k: v.get(k) for k in ("numero", "segundos", "piezas", "cerradas", "triangulos", "faltan", "sueltas", "sirve", "gana", "cambios")},
                  "malla": ruta(f"{v['archivo']}.glb") if v.get("sirve") else None, "imagen": ruta(f"{v['archivo']}-mini.png"),
                  "vistas": ruta(f"{v['archivo']}.png")} for v in datos["versiones"]]
    receta = util.leer_json(os.path.join(carpeta, "receta.json"), None)
    pedidas = [str(e.get("ruta")) for e in (receta.get("entradas") if isinstance(receta, dict) else None) or [] if isinstance(e, dict)]
    return {**{k: datos.get(k) for k in ("fase", "empezada", "vuelta", "vueltas", "piezas", "elegida", "motivo")},
            "con_imagenes": len(pedidas), "imagenes": [r for r in pedidas if os.path.isfile(r)],
            "vivo": ruta("vivo.png" if datos.get("vivo") else None), "versiones": versiones}


def _pedida(datos, campos: set[str]) -> tuple[str, dict]:
    if isinstance(datos, dict) and "version" in campos:
        datos.setdefault("version", None)
    if not isinstance(datos, dict) or set(datos) != campos or datos.get("version_contrato") != VERSION_CONTRATO \
            or not ID_JOB.fullmatch(str(datos.get("job_id"))):
        raise ErrorEntrada("entrada", f"campos: {', '.join(sorted(campos))}")
    carpeta = carpeta_de(datos["job_id"])
    leido = _leer(carpeta) if carpeta else None
    if leido is None:
        raise ErrorEntrada("trabajo", idioma.texto("piezas_sin_partida"))
    return carpeta, leido


def _version(leido: dict, numero) -> dict:
    v = next((v for v in leido["versiones"] if v.get("numero") == numero and v.get("sirve")), None)
    if v is None:
        raise ErrorEntrada("entrada", idioma.texto("piezas_sin_version"))
    return v


def quedarse(datos, *, trabajos_mod=None) -> dict:
    """`generar quedarse --json-stdin` `{version_contrato, job_id}`: deja de mejorar y se queda con la mejor hasta ahora."""
    from . import generar_trabajos, trabajos
    tm = trabajos_mod or trabajos
    try:
        _pedida(datos, {"version_contrato", "job_id"})
    except ErrorEntrada as e:
        return generar_trabajos._error(e.codigo, str(e))
    t = tm.leer(datos["job_id"]) or {}
    if t.get("estado") == "en_curso":
        tm.actualizar(t["id"], meta={**(t.get("meta") or {}), "quedarse": True})
    return generar_trabajos.estado(datos["job_id"], trabajos_mod=tm)


def elegir_version(datos, *, trabajos_mod=None) -> dict:
    """`generar version --json-stdin` `{version_contrato, job_id, version?}`: esa versión pasa a ser el resultado. Sin `version`,
    solo cuenta el objeto como está, también si se guardó hace tanto que ya no hay registro de su trabajo."""
    from . import generar_trabajos, trabajos
    from .generar_reglas import ESTADOS_TERMINALES
    tm = trabajos_mod or trabajos
    try:
        carpeta, leido = _pedida(datos, {"version_contrato", "job_id", "version"})
        t = tm.leer(datos["job_id"]) or {}
        if datos["version"] is None:
            return generar_trabajos.estado(t["id"], trabajos_mod=tm) if t else _sin_registro(datos["job_id"], carpeta)
        version = _version(leido, datos["version"])
        if t and t.get("estado") not in ESTADOS_TERMINALES:
            raise ErrorEntrada("estado", idioma.texto("piezas_en_marcha"))
    except ErrorEntrada as e:
        return generar_trabajos._error(e.codigo, str(e))
    salidas = _poner(carpeta, version["archivo"])
    ruta = os.path.join(carpeta, "receta.json")
    receta = util.leer_json(ruta, None)
    if isinstance(receta, dict):
        metricas = {**(receta.get("metricas") or {}), **{k: version[k] for k in ("piezas", "cerradas", "triangulos")}}
        with util.abrir_privado(ruta, "w") as f:
            json.dump({**receta, "salidas": salidas, "metricas": metricas}, f, ensure_ascii=False, indent=1)
    with util.abrir_privado(os.path.join(carpeta, ARCHIVO), "w") as f:
        json.dump({**leido, "elegida": version["numero"]}, f, ensure_ascii=False, indent=1)
    if t:
        tm.actualizar(t["id"], meta={**(t.get("meta") or {}), "salidas": salidas})
        return generar_trabajos.estado(t["id"], trabajos_mod=tm)
    return _sin_registro(datos["job_id"], carpeta)


def _sin_registro(job_id: str, carpeta: str) -> dict:
    """El estado de un objeto guardado cuyo trabajo ya no está en el registro: sale de su receta."""
    from . import generar_trabajos
    receta = util.leer_json(os.path.join(carpeta, "receta.json"), None) or {}
    salidas = [{**s, "ruta": os.path.join(carpeta, os.path.basename(str(s.get("ruta"))))} for s in receta.get("salidas") or []]
    return generar_trabajos._salida("completado", job_id=job_id, salidas=salidas, carpeta=carpeta, metricas=receta.get("metricas"),
                                    guardada=receta.get("terminada"), construccion=estado(carpeta))


def exportar(datos, *, taller=None) -> dict:
    """`generar exportar --json-stdin` `{version_contrato, job_id, version, formato}`: la versión, en ese formato, dentro de la
    carpeta del trabajo. Quien la pide la lleva a su sitio."""
    sal = {"version_contrato": VERSION_CONTRATO, "ruta": None, "bytes": None, "formato": None, "error": None}
    try:
        carpeta, leido = _pedida(datos, {"version_contrato", "job_id", "version", "formato"})
        formato = str(datos["formato"]).lower()
        if formato not in taller_sculta.FORMATOS:
            raise ErrorEntrada("entrada", f"formato: {', '.join(taller_sculta.FORMATOS)}")
        numero = leido.get("elegida") if datos["version"] is None else datos["version"]
        archivo = _version(leido, numero)["archivo"]
        os.makedirs(os.path.join(carpeta, "exportadas"), mode=0o700, exist_ok=True)
        destino = os.path.join("exportadas", f"{archivo}.{formato}")
        if formato == "glb":
            ruta = os.path.join(carpeta, destino)
            shutil.copyfile(os.path.join(carpeta, f"{archivo}.glb"), ruta)
        elif formato == "usdz":   # el de Sculta pierde los colores de una pieza con varios
            ruta = os.path.join(carpeta, destino)
            with open(os.path.join(carpeta, f"{archivo}.glb"), "rb") as f:
                datos_usdz = usdz_de_glb.convertir(f.read())
            with open(os.open(ruta, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
                f.write(datos_usdz)
        else:
            binario = motores.binario(MOTOR)
            if taller is None and not binario:
                raise ErrorEntrada("motor", idioma.texto("motor_falta_instalar", nombre="Sculta"))
            propio = None if taller else taller_sculta.Taller(binario, carpeta)
            try:
                ruta = (taller or propio).exportar(archivo, formato, destino)
            finally:
                if propio:
                    propio.cerrar()
        os.chmod(ruta, 0o600)
        return {**sal, "ruta": ruta, "bytes": os.path.getsize(ruta), "formato": formato}
    except ErrorEntrada as e:
        return {**sal, "error": {"codigo": e.codigo, "mensaje": str(e)}}
    except (OSError, ValueError, taller_sculta.FalloTaller):
        return {**sal, "error": {"codigo": "ejecucion", "mensaje": idioma.texto("piezas_sin_exportar", formato=str(datos["formato"]).upper()[:10])}}
