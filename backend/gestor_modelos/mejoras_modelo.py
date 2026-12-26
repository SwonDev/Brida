"""Las piezas que un modelo aún no usa, activadas y quitadas con un clic: su visión y su borrador especulativo.

`mejora-modelo --json-stdin {"version_contrato":1,"modelo_id","clase":"vision"|"borrador","activar"}` prepara: dice qué
archivo es, cuánto hay que bajar y su huella. Con `confirmacion` y su firma, lo hace en un trabajo:

- **Activar** prueba el modelo tal como está y después con la pieza, con la misma petición: de ahí salen la velocidad de
  antes y la de ahora. Si con ella no funciona, no se toca nada. Si hay modelos respondiendo o no cabe, espera y lo
  reintenta el vigilante. Una pieza que no está en el disco la baja la cola de descargas de siempre.
- **Quitar** devuelve los ajustes que había. El archivo se queda, así que volver a activarla no baja nada.

Con `"solo_en_disco": true`, si la pieza no está en este Mac no se prepara nada: lo pide quien no ha preguntado por la bajada.

Una mejora y una actualización del mismo modelo no se cruzan: la que llega segunda responde que está ocupado. Al cambiar de
versión, `adaptar` se lleva la pieza o la retira si la nueva no la publica.

`mejoras-modelo.json` guarda, por modelo, qué se activó, con qué valores estaba antes y las dos velocidades.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import time

from . import (actualizaciones, actualizar_modelo, alta, bibliotecas, desinstalar_motor, idioma, prueba_vision, rutas,
               trabajos, util)
from .almacenamiento_config import inaccesible
from .artefactos import NOMBRE_DRAFT, NOMBRE_MMPROJ, cabecera_gguf

VERSION_CONTRATO = 1
TIPO = "mejora_modelo"
CAMPOS = {"vision": ("mmproj", "vision"), "borrador": ("draft_gguf", "spec_type")}
NOMBRES = {"vision": NOMBRE_MMPROJ, "borrador": NOMBRE_DRAFT}
# Los que arrancan con la orden de llama.cpp. Otros también admiten estas piezas, pero Brida aún no sabe ponérselas.
MOTORES = frozenset({"llamacpp", "llamacpp-prism"})
# `--spec-type` de llama.cpp según la arquitectura del borrador; sin él, el motor carga el borrador y no lo usa.
ESPECULACION = (("dflash2", "draft-dflash2"), ("dflash", "draft-dflash"), ("dspark", "draft-dspark"),
                ("eagle", "draft-eagle3"), ("mtp", "draft-mtp"))
RE_INSTANTANEA = re.compile(r".*/models--[^/]+/snapshots/[0-9a-f]{40}(?=/)")
# Veces que se apaga un modelo cargado para una prueba que luego no se puede hacer; después se espera a que se descargue solo.
MAX_APAGADOS = 2
# Lo que no forma parte de cómo arranca el modelo, y el respaldo: taparía que con la pieza no funciona.
FUERA_DE_LA_PRUEBA = frozenset({"motores", "notas", "origen_descarga", "motor_elegido", "tok_s_medido", "origen",
                                "compartido", "respaldo"})


def _ruta() -> str:
    return rutas.estado("mejoras-modelo.json")


def _registro() -> dict:
    datos = util.leer_json(_ruta(), {})
    return datos if isinstance(datos, dict) else {}


def _anotado(ident: str, clase: str) -> dict:
    fila = (_registro().get(ident) or {}).get(clase)
    return fila if isinstance(fila, dict) else {}


def _anotar(ident: str, clase: str, **campos) -> None:
    with util.cerrojo(_ruta() + ".lock"):
        datos = _registro()
        datos.setdefault(ident, {}).setdefault(clase, {}).update(campos)
        util.guardar_json(_ruta(), datos)


def _cambio() -> util.cerrojo:
    """Quien activa y quien quita deciden de uno en uno: lo que la persona rechaza no se activa por detrás."""
    return util.cerrojo(_ruta() + ".cambio.lock")


def _existe(ruta) -> bool:
    """Si el disco no responde no se da por perdida."""
    ruta = os.path.expanduser(str(ruta or ""))
    return bool(ruta) and (inaccesible(ruta) or os.path.isfile(ruta))


def _catalogo() -> dict:
    from . import estado_sistema
    return estado_sistema._catalogo() or {}


# ── Cómo está cada pieza ──────────────────────────────────────────────────────────────────────────────────────
def motor_de(spec: dict) -> str:
    return str(spec.get("motor_elegido") or spec.get("motor") or "")


def la_usa(spec: dict, clase: str) -> bool:
    motor = motor_de(spec)
    propia = prueba_vision.de_motor(spec, motor)
    if motor in MOTORES:   # un archivo que ya no está se omite al arrancar, sin avisar
        return bool(propia.get("vision")) and _existe(propia.get("mmproj")) if clase == "vision" \
            else _existe(propia.get("draft_gguf"))
    # Los demás llevan la visión dentro de los pesos o la leen sin pedirla aparte.
    return bool(propia.get("vision") or propia.get("mmproj") if clase == "vision" else propia.get("draft"))


def activada(ident: str, spec: dict, clase: str) -> dict | None:
    """Lo anotado al activarla desde Brida, si el modelo la sigue usando."""
    fila = _anotado(ident, clase)
    return fila if fila.get("activa") and fila.get("motor") == motor_de(spec) and la_usa(spec, clase) else None


def _espera(ident: str) -> dict:
    fila = (util.leer_json(alta.PENDIENTES, {}) or {}).get(ident)
    return fila if isinstance(fila, dict) else {}


def en_espera(ident: str, clase: str) -> bool:
    fila = _espera(ident)
    return fila.get("tipo") == "mejora" and fila.get("clase") == clase


def en_disco(ident: str, spec: dict, clase: str) -> str | None:
    """La pieza que ya está en este Mac: la que declara el catálogo, la que se usó antes o la de su descarga."""
    propia = prueba_vision.de_motor(spec, motor_de(spec))
    declaradas = [propia.get("mmproj")] if clase == "vision" else spec.get("borradores_disponibles") or []
    candidatas = [*declaradas, _anotado(ident, clase).get("ruta"), *_de_su_descarga(propia.get("pesos"), clase)]
    for ruta in (os.path.expanduser(r) for r in candidatas if isinstance(r, str) and r):
        if not inaccesible(ruta) and os.path.isfile(ruta):
            return ruta
    return None


def _de_su_descarga(pesos, clase: str) -> list[str]:
    pesos = os.path.expanduser(pesos) if isinstance(pesos, str) else ""
    carpeta = RE_INSTANTANEA.match(pesos)
    if not carpeta or inaccesible(carpeta[0]):
        return []
    del_modelo = re.sub(r"-\d{5}-of-\d{5}\.gguf$", "", pesos)
    return sorted(ruta for base, _, nombres in os.walk(carpeta[0]) for n in nombres
                  if n.lower().endswith(".gguf") and not (ruta := os.path.join(base, n)).startswith(del_modelo)
                  and NOMBRES[clase].search(os.path.relpath(ruta, carpeta[0])))


def especulacion(ruta: str) -> str:
    """El tipo de decodificación especulativa de un borrador: por su cabecera y, si no dice nada, por su nombre."""
    arquitectura = str(cabecera_gguf(ruta).get("general.architecture") or "").lower()
    for texto in (arquitectura, os.path.basename(ruta).lower()):
        if tipo := next((t for marca, t in ESPECULACION if marca in texto), None):
            return tipo
    return "draft-simple"


# ── Preparar ──────────────────────────────────────────────────────────────────────────────────────────────────
def _sal(estado: str, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None, **campos}


def _fallo(codigo: str, clave: str, **campos) -> dict:
    return _sal("error", error={"codigo": codigo, "mensaje": idioma.texto(clave)}, **campos)


def _por_bajar(ident: str, spec: dict, clase: str, info_hf) -> dict | None:
    """La pieza que anotó la última comprobación, con su tamaño de ahora. Se prefiere la revisión instalada: la última
    del repositorio puede ser de otros pesos."""
    cache = util.leer_json(actualizaciones.CACHE, {}) or {}
    mejoras = ((cache.get("local") or {}).get(ident) or {}).get("mejoras") or []
    archivo = next((m.get("archivo") for m in mejoras if isinstance(m, dict) and m.get("clase") == clase), None)
    hf = actualizaciones._hf_de(spec, esperada=True)
    if not archivo or not hf:
        return None
    for revision in (hf[1], None):
        info = info_hf(hf[0], revision)
        fila = next((a for a in info.get("archivos") or [] if a.get("ruta") == archivo), None)
        if fila:
            return {"repo": hf[0], "revision": info["sha"], "archivo": archivo, "bytes": int(fila.get("tam") or 0),
                    "sha256": fila.get("sha256")}
    return None


def preparar(datos, *, info_hf=None) -> dict:
    datos = datos if isinstance(datos, dict) else {}
    ident, clase, activar = datos.get("modelo_id"), datos.get("clase"), datos.get("activar")
    if datos.get("version_contrato") != VERSION_CONTRATO or clase not in CAMPOS or not isinstance(activar, bool) \
            or not actualizar_modelo.ID.fullmatch(str(ident or "")):
        return _fallo("entrada", "mejora_entrada")
    spec = _catalogo().get(ident)
    if not isinstance(spec, dict):
        return _fallo("modelo", "mejora_sin_modelo")
    comun = {"modelo_id": ident, "clase": clase, "activar": activar, "motor": motor_de(spec)}
    if con_otro_cambio(ident):
        return _fallo("ocupado", "mejora_ocupado")
    if not activar:
        fila = activada(ident, spec, clase)
        if not fila and not en_espera(ident, clase):
            return _fallo("no_activa", "mejora_no_activa")
        pieza = {"ruta": (fila or {}).get("ruta"), "bytes": 0}
        efectos = [idioma.texto("mejora_efecto_quitar")]
    else:
        if motor_de(spec) not in MOTORES:
            return _fallo("motor", "mejora_otro_motor")
        if la_usa(spec, clase):
            return _fallo("ya_activa", "mejora_ya_activa")
        if _espera(ident):
            return _fallo("ocupado", "mejora_ocupado")
        if ruta := en_disco(ident, spec, clase):
            pieza = {"ruta": ruta, "bytes": 0}
        elif datos.get("solo_en_disco") is True:
            return _fallo("hay_que_bajarla", "mejora_hay_que_bajarla")
        else:
            try:
                pieza = _por_bajar(ident, spec, clase, info_hf or actualizar_modelo._info_hf_real)
            except Exception:   # noqa: BLE001 — sin red o sin respuesta del repositorio
                return _fallo("red", "mejora_sin_red")
            if not pieza:
                return _fallo("sin_pieza", "mejora_sin_pieza")
        efectos = [idioma.texto("mejora_efecto_probar"), idioma.texto("mejora_efecto_reversible")]
    huella = actualizar_modelo._huella({**comun, "pieza": pieza})
    return _sal("preparado", **comun, archivo=os.path.basename(pieza.get("ruta") or pieza.get("archivo") or "") or None,
                repo=pieza.get("repo"), efectos=efectos, _pieza=pieza,
                bytes_a_descargar=pieza["bytes"] or (None if pieza.get("repo") else 0),   # None: no se sabe cuánto ocupa
                confirmacion={"requerida": True, "huella": huella, "confirmado": False})


def _publica(sal: dict) -> dict:
    return {k: v for k, v in sal.items() if not k.startswith("_")}


# ── Hacerlo ───────────────────────────────────────────────────────────────────────────────────────────────────
def en_marcha(ident: str, descargas_mod=None) -> bool:
    """Si hay un cambio de este modelo vivo. El de un proceso que ya no existe no lo bloquea."""
    suyos = (t for t in trabajos.listar() if t.get("tipo") == TIPO and (t.get("meta") or {}).get("modelo_id") == ident)
    return any(estado(t["id"], descargas_mod=descargas_mod)["estado"] not in actualizar_modelo.TERMINALES for t in suyos)


def espera_o_en_marcha(ident: str, descargas_mod=None) -> bool:
    """Lo que mira una actualización antes de empezar."""
    return _espera(ident).get("tipo") == "mejora" or en_marcha(ident, descargas_mod)


def con_otro_cambio(ident: str, descargas_mod=None) -> bool:
    """Si el modelo se está actualizando o espera a probarse por otra cosa."""
    return _espera(ident).get("tipo", "mejora") != "mejora" or actualizar_modelo.en_marcha(ident, descargas_mod)


def ejecutar(datos, *, info_hf=None, descargas_mod=None, lanzar=None) -> dict:
    from . import descargas, firmas, reversibles
    dm = descargas_mod or descargas
    sal = preparar(datos, info_hf=info_hf)
    conf = datos.get("confirmacion") if isinstance(datos, dict) else None
    if sal["estado"] != "preparado" or conf is None:
        return _publica(sal)
    huella, pieza = sal["confirmacion"]["huella"], sal["_pieza"]
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {**_fallo("confirmacion", "mejora_cambio"), "confirmacion": sal["confirmacion"]}
    if error := firmas.verificar(conf, accion="mejora_modelo.cambiar", huella=huella):
        return {**_publica(sal), "estado": "error", "error": error}
    meta = {k: sal[k] for k in ("modelo_id", "clase", "activar", "archivo", "bytes_a_descargar")}
    with util.cerrojo(actualizar_modelo.cerrojo()):
        if en_marcha(sal["modelo_id"], dm) or con_otro_cambio(sal["modelo_id"], dm):
            return _fallo("ocupado", "mejora_ocupado")
        if pieza.get("repo"):
            cola = dm.encolar({"origen": "hf", "repo": pieza["repo"], "revision": pieza["revision"],
                               "archivos_fijos": [pieza["archivo"]],
                               "mejora": {"modelo_id": sal["modelo_id"], "clase": sal["clase"]}},
                              {"que": f"{sal['modelo_id']} · {sal['archivo']}", "bytes": pieza["bytes"]})
            meta["id"] = cola["id"]
        t = trabajos.registrar(TIPO, {**meta, "ruta": pieza.get("ruta"), "en_cola": bool(pieza.get("repo"))})
        if pieza.get("repo"):
            trabajos.iniciar(t["id"], pid=os.getpid())
            dm.lanzar_trabajador()
        else:
            (lanzar or (lambda jid: reversibles._lanzar(jid, "gestor_modelos.mejoras_modelo")))(t["id"])
    return {**estado(t["id"], descargas_mod=dm), "confirmacion": {**sal["confirmacion"], "confirmado": True}}


def _cargado(ident: str) -> dict:
    """Cómo está el modelo ahora mismo según `modelos-control estado`; vacío si no está cargado o no se sabe."""
    try:
        salida = subprocess.run([rutas.orden_propia("modelos-control"), "estado"], capture_output=True, text=True,
                                timeout=60, stdin=subprocess.DEVNULL).stdout
        filas = json.loads(salida).get("modelos") or []
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return {}
    return next((m for m in filas if m.get("id") == ident and m.get("activo")), {})


def _control(orden: str, ident: str) -> None:
    subprocess.run([rutas.orden_propia("modelos-control"), orden, ident], capture_output=True, timeout=900,
                   stdin=subprocess.DEVNULL)


def _sincronizar() -> bool:
    """Lleva los ajustes al catálogo y a los servicios. Si no acaba, ya están guardados: los recogerá la próxima vez."""
    if rutas.aislado():
        alta.publicar()
        return True
    try:
        return desinstalar_motor._sincronizar()
    except (OSError, subprocess.SubprocessError):
        return False


def _sincronizada(ident: str, clase: str, activa: bool) -> bool:
    """Si el catálogo ya refleja el cambio. `modelos-sincronizar` sale con 0 aunque un paso falle u omita la pasada."""
    return _sincronizar() and la_usa(_catalogo().get(ident) or {}, clase) is activa


def aplicar(ident: str, clase: str, ruta: str, *, al_progreso=None, trabajo: str | None = None,
            de_espera: bool = False) -> dict:
    """Prueba el modelo sin la pieza y con ella y, si funciona, la deja puesta. El resultado, como el de un alta; si venía
    de una espera (`de_espera`) y la persona la ha rechazado, `cancelado`."""
    import motores_prueba
    spec = _catalogo().get(ident) or {}
    motor, espera = motor_de(spec), _espera(ident)
    en_ajustes = ident in (util.leer_json(rutas.OVERRIDES, {}) or {})
    decir = al_progreso or (lambda _texto: None)

    def fin(estado: str, clave: str) -> dict:
        return {"estado": estado, "ident": ident, "detalle": idioma.texto(clave)}

    def rechazada() -> bool:
        return de_espera and not en_espera(ident, clase)

    def acabar(estado: str, clave: str) -> dict:
        with _cambio():
            if rechazada():
                return fin("cancelado", "mejora_cancelada")
            if en_espera(ident, clase):
                alta.quitar_pendiente(ident)
            return fin(estado, clave)

    def esperar(apagado: bool = False) -> dict:
        with _cambio():
            if rechazada():
                return fin("cancelado", "mejora_cancelada")
            if _espera(ident).get("tipo", "mejora") != "mejora":
                return fin("fallo", "mejora_ocupado")   # solo cabe una espera por modelo
            alta.guardar_pendiente(ident, {"tipo": "mejora", "clase": clase, "ruta": ruta, "trabajo": trabajo,
                                           "apagados": int(espera.get("apagados") or 0) + apagado})
            return fin("pendiente", "mejora_en_espera")

    if la_usa(spec, clase):   # se cortó después de guardarla y antes de borrar la espera
        if en_espera(ident, clase):
            alta.quitar_pendiente(ident)
        return fin("ok", "mejora_activada")
    if rechazada():
        return fin("cancelado", "mejora_cancelada")
    if motor not in MOTORES or not os.path.isfile(ruta):
        return acabar("fallo", "mejora_cambio")
    if not motores_prueba.nadie_trabajando()[0]:   # antes de apagarlo: la prueba se aplazaría igual
        return esperar()
    if cargado := _cargado(ident):
        with motores_prueba.turno() as otra_prueba:
            pass
        if cargado.get("trabajando") or otra_prueba or int(espera.get("apagados") or 0) >= MAX_APAGADOS:
            return esperar()
    actual = {k: v for k, v in prueba_vision.de_motor(spec, motor).items() if k not in FUERA_DE_LA_PRUEBA}
    piezas = {"mmproj": ruta, "vision": True} if clase == "vision" else \
        {"draft_gguf": ruta, "spec_type": especulacion(ruta)}
    # La guardia de memoria solo cuenta los pesos del modelo: sin esto dejaría cargar más de lo que cabe.
    reserva, anotada = round(os.path.getsize(ruta) / 1024**3, 2), _anotado(ident, clase)
    if reserva:
        piezas["reserva_memoria_gib"] = _reserva_con(reserva, clase, anotada, actual)
    if cargado:   # dos copias del mismo modelo no suelen caber
        _control("descargar", ident)
    try:
        decir(idioma.texto("mejora_midiendo_antes"))
        resultado, _, antes = motores_prueba.probar_spec(actual, ident)
        if resultado == "aplazada":
            return esperar(bool(cargado))
        decir(idioma.texto("mejora_probando"))
        nueva = {**actual, **piezas}
        resultado, _, ahora = motores_prueba.probar_spec(nueva, ident)
        if resultado == "aplazada":
            return esperar(bool(cargado))
        if resultado != "ok":
            return acabar("fallo", "mejora_no_funciona")
        if clase == "vision" and prueba_vision.resultado(ident, nueva, motor)["estado"] == prueba_vision.NO_APTO:
            return acabar("fallo", "mejora_no_ve")
        with _cambio():
            if rechazada():
                return fin("cancelado", "mejora_cancelada")
            if en_espera(ident, clase):
                alta.quitar_pendiente(ident)
            # Se eliminó o cambió de motor durante la prueba. Los ajustes lo saben antes que el catálogo.
            if motor_de(_catalogo().get(ident) or {}) != motor \
                    or en_ajustes and ident not in (util.leer_json(rutas.OVERRIDES, {}) or {}):
                return fin("fallo", "mejora_cambio")
            _poner(ident, clase, motor, ruta, piezas, actual, reserva=reserva, antes_tok_s=antes, ahora_tok_s=ahora)
            return fin("ok", "mejora_activada" if _sincronizada(ident, clase, True) else "mejora_activada_luego")
    finally:
        if cargado:
            _control("cargar", ident)


def _propia(entrada: dict, motor: str) -> dict:
    """Donde se guarda lo de un motor: en su parte si el modelo tiene varios, porque manda sobre lo común."""
    motores = entrada.get("motores")
    return motores[motor] if isinstance(motores, dict) and isinstance(motores.get(motor), dict) else entrada


def _lleva(ajustes: dict, clase: str, fila: dict) -> bool:
    """Si esos ajustes siguen teniendo la pieza anotada. No la tienen si el modelo se eliminó y volvió, o si el catálogo va
    por detrás."""
    return bool(fila.get("activa") and ajustes.get(CAMPOS[clase][0]) == fila.get("ruta")
                and (clase != "vision" or ajustes.get("vision")))


def _reserva_con(pieza: float, clase: str, fila: dict, *ajustes: dict) -> float:
    """La memoria que hay que reservar con la pieza puesta, sobre los primeros `ajustes` que digan alguna. La que ya se sumó
    por ella se cambia por la nueva."""
    base = next((a for a in ajustes if a.get("reserva_memoria_gib") is not None), {})
    suya = float(fila.get("reserva") or 0) if _lleva(base, clase, fila) else 0
    return round(max(0, float(base.get("reserva_memoria_gib") or 0) - suya) + pieza, 2)


def _poner(ident: str, clase: str, motor: str, ruta: str, piezas: dict, probado: dict, **datos) -> None:
    def cambio(ajustes: dict) -> None:
        entrada = ajustes.setdefault(ident, {})
        propia, anotada = _propia(entrada, motor), _anotado(ident, clase)
        if _lleva(propia, clase, anotada):   # se perdió su archivo o el catálogo va por detrás: se parte de como estaba antes
            _devolver(entrada, clase, {**anotada, "ident": ident})
        previo = {campo: propia[campo] for campo in CAMPOS[clase] if campo in propia}
        if datos["reserva"]:   # sobre los ajustes de ahora: el catálogo con el que se probó puede ir por detrás
            piezas["reserva_memoria_gib"] = _reserva_con(datos["reserva"], clase, anotada, propia, entrada, probado)
        propia.update(piezas)
        # Con la pieza en la descarga del modelo, sus actualizaciones tienen que traerla también.
        origen, sumado = entrada.get("origen_descarga") or {}, False
        carpeta = bibliotecas.snapshot(origen["repo"], origen["commit"]) + "/" if origen.get("commit") else None
        if carpeta and ruta.startswith(carpeta) and isinstance(origen.get("archivos"), list):
            relativa = ruta[len(carpeta):]
            if relativa not in origen["archivos"]:
                origen["archivos"].append(relativa)
                sumado = True
        # Antes de guardar los ajustes: si se corta aquí, no cuenta como activada porque el modelo aún no la usa.
        ahora = int(time.time())
        _anotar(ident, clase, activa=True, ruta=ruta, motor=motor, desde=ahora, medido=ahora, previo=previo, sumado=sumado,
                **datos)

    desinstalar_motor._modificar_ajustes(cambio)


def _devolver(entrada: dict, clase: str, fila: dict) -> None:
    """Deja los ajustes de un modelo como estaban antes de activar la pieza."""
    propia, previo = _propia(entrada, fila["motor"]), fila.get("previo") or {}
    pesos = str(propia.get("pesos") or entrada.get("pesos") or (_catalogo().get(fila.get("ident")) or {}).get("pesos") or "")
    for campo in CAMPOS[clase]:
        if campo not in previo:
            propia.pop(campo, None)
        elif previo[campo] != fila["ruta"]:   # si es la misma pieza, una actualización pudo moverla
            propia[campo] = previo[campo]
    # Junto a los pesos, el catálogo la encontraría sola y volvería a encender la visión.
    if clase == "vision" and "vision" not in previo and os.path.dirname(fila["ruta"]) == os.path.dirname(pesos):
        propia["vision"] = False
    if fila.get("reserva"):
        queda = round(float(propia.get("reserva_memoria_gib") or 0) - fila["reserva"], 2)
        if queda > 0:
            propia["reserva_memoria_gib"] = queda
        else:
            propia.pop("reserva_memoria_gib", None)
    archivos = (entrada.get("origen_descarga") or {}).get("archivos")
    if fila.get("sumado") and isinstance(archivos, list):
        archivos[:] = [a for a in archivos if not fila["ruta"].endswith("/" + a)]


def quitar(ident: str, clase: str) -> dict:
    """Vuelve a los ajustes de antes de activarla. Si el modelo está respondiendo, se nota la próxima vez que cargue."""
    def fin(estado: str, clave: str) -> dict:
        return {"estado": estado, "ident": ident, "detalle": idioma.texto(clave)}

    with _cambio():
        if en_espera(ident, clase):
            tid = _espera(ident).get("trabajo")
            alta.quitar_pendiente(ident)
            cerrar(tid, fin("cancelado", "mejora_cancelada"))
            return fin("ok", "mejora_cancelada")
        fila = activada(ident, _catalogo().get(ident) or {}, clase)
        if not fila:
            return fin("fallo", "mejora_no_activa")

        def cambio(ajustes: dict) -> None:
            if isinstance(entrada := ajustes.get(ident), dict):
                _devolver(entrada, clase, {**fila, "ident": ident})
                if not entrada:
                    del ajustes[ident]

        desinstalar_motor._modificar_ajustes(cambio)
        _anotar(ident, clase, activa=False)
        if not _sincronizada(ident, clase, False):
            return fin("ok", "mejora_quitada_sin_aplicar")
    cargado = _cargado(ident)
    if cargado and not cargado.get("trabajando"):
        _control("descargar", ident)
        _control("cargar", ident)
    return fin("ok", "mejora_quitada_luego" if cargado.get("trabajando") else "mejora_quitada")


# ── Al cambiar de versión ─────────────────────────────────────────────────────────────────────────────────────
def _activas(ident: str) -> list[tuple[str, dict]]:
    return [(clase, fila) for clase, fila in (_registro().get(ident) or {}).items()
            if clase in CAMPOS and isinstance(fila, dict) and fila.get("activa")]


def opcionales(ident: str, archivos: list[str]) -> set[str]:
    """De los archivos de un modelo, las piezas que se le sumaron: sin ellas la versión nueva vale igual."""
    return {a for a in archivos for _, fila in _activas(ident) if fila.get("sumado") and fila["ruta"].endswith("/" + a)}


def adaptar(ident: str, entrada: dict, viejo: str, nuevo: str) -> dict[str, dict]:
    """Ajusta `entrada`, que ya apunta a la carpeta de la versión nueva: la pieza que no trae se retira. Devuelve lo que hay
    que anotar de cada una cuando la versión se dé por buena."""
    cambios: dict[str, dict] = {}
    for clase, fila in _activas(ident):
        dentro = fila["ruta"].startswith(viejo + "/")
        ruta = nuevo + fila["ruta"][len(viejo):] if dentro else fila["ruta"]
        previo = alta._cambiar_rutas(fila.get("previo") or {}, viejo, nuevo)
        if _existe(ruta):
            cambios[clase] = {"ruta": ruta, "previo": previo}
        else:
            _devolver(entrada, clase, {**fila, "ruta": ruta, "previo": previo, "ident": ident})
            cambios[clase] = {"activa": False}
    return cambios


def anotar_version(ident: str, cambios: dict[str, dict], motor: str, tok_s) -> None:
    """Las cifras de otra versión no valen para esta. La de su prueba es con la pieza; sin ella no se ha medido."""
    for clase, campos in cambios.items():
        suya = _anotado(ident, clase).get("motor") == motor
        _anotar(ident, clase, **campos, antes_tok_s=None, ahora_tok_s=tok_s if suya else None, medido=int(time.time()))


# ── El trabajo ────────────────────────────────────────────────────────────────────────────────────────────────
def cerrar(jid, r: dict) -> None:
    """Deja el trabajo con el resultado de la prueba, también si llega horas después, tras una espera."""
    from . import descargas
    t = trabajos.leer(str(jid)) if jid else None
    if not t or t.get("tipo") != TIPO:
        return
    final = {"fallo": "fallido", "cancelado": "cancelado"}.get(r["estado"], "completado")
    if (t.get("meta") or {}).get("en_cola"):
        try:
            descargas._actualizar(str(jid), mensaje=r["detalle"], estado={
                "ok": "hecho", "pendiente": "pendiente", "cancelado": "cancelado"}.get(r["estado"], "fallo"))
        except rutas.VolumenCaido:   # la fila se queda como está; el resultado consta en el registro
            pass
    meta = {**(trabajos.leer(str(jid)) or t).get("meta", {}), "paso": r["detalle"], "tecnico": r.get("tecnico"),
            "aplazado": {"motivo": r["detalle"]} if r["estado"] == "pendiente" else None,
            "error": {"codigo": "mejora", "mensaje": r["detalle"]} if final == "fallido" else None}
    trabajos.actualizar(str(jid), estado=final, meta=meta)


def ejecutar_trabajo(jid: str) -> dict:
    from . import procesos
    t = trabajos.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    trabajos.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})

    def decir(texto: str) -> None:
        meta["paso"] = texto
        trabajos.actualizar(jid, meta=meta)

    try:
        r = aplicar(meta["modelo_id"], meta["clase"], meta["ruta"], al_progreso=decir, trabajo=jid) if meta["activar"] else \
            quitar(meta["modelo_id"], meta["clase"])
    except Exception as error:   # noqa: BLE001 — un trabajo termina siempre, y dice cómo
        r = {"estado": "fallo", "detalle": idioma.texto("mejora_interrumpida"), "tecnico": type(error).__name__}
    cerrar(jid, r)
    return {"job_id": jid, "estado": trabajos.leer(jid)["estado"]}


def estado(job_id, *, descargas_mod=None) -> dict | None:
    from . import descargas
    t = trabajos.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = dict(t.get("meta") or {})
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(t["estado"], t["estado"])
    cola = next((x for x in (descargas_mod or descargas).cola() if str(x.get("id")) == str(job_id)), None) \
        if meta.get("en_cola") else None
    if cola and actual in ("aceptado", "ejecutando", "cancelando"):
        actual = actualizar_modelo.MAPA_COLA.get(cola.get("estado"), "ejecutando")
        meta.update(paso=cola.get("mensaje"),
                    aplazado={"motivo": cola.get("mensaje")} if cola.get("estado") == "pendiente" else None,
                    error={"codigo": "mejora", "mensaje": cola.get("mensaje")} if actual == "fallido" else None)
        if actual in actualizar_modelo.TERMINALES:   # la cola olvida lo terminado a las 24 h
            trabajos.actualizar(str(job_id), estado=actual, meta=meta)
    elif actual == "ejecutando" and (meta.get("en_cola") or not trabajos.vivo(t)) \
            or actual == "aceptado" and time.time() - t["creado"] > actualizar_modelo.ARRANQUE_S:  # nadie lo está haciendo; reloj: arrancando
        actual = "fallido"
        meta["error"] = {"codigo": "mejora", "mensaje": idioma.texto("mejora_interrumpida")}
    return _sal(actual, job_id=str(job_id), tipo=TIPO, modelo_id=meta.get("modelo_id"), clase=meta.get("clase"),
                activar=meta.get("activar"), archivo=meta.get("archivo"),
                bytes_a_descargar=meta.get("bytes_a_descargar"), bytes_hechos=(cola or {}).get("bytes_hechos"),
                paso=meta.get("paso"), aplazado=meta.get("aplazado"),
                cancelable=(cola or {}).get("estado") in ("en cola", "preparando", "descargando", "pausada"),
                **({"error": meta["error"]} if meta.get("error") else {}))


def cancelar(job_id, *, descargas_mod=None) -> dict | None:
    from . import descargas
    dm = descargas_mod or descargas
    sal = estado(job_id, descargas_mod=dm)
    if sal is None or not sal["cancelable"]:
        return sal and {**sal, "error": {"codigo": "no_cancelable", "mensaje": idioma.texto("mejora_no_cancelable")}}
    dm.cancelar(str(job_id))
    trabajos.actualizar(str(job_id), estado="cancelado")
    return estado(job_id, descargas_mod=dm)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser()
    a.add_argument("--job", required=True)
    ejecutar_trabajo(a.parse_args().job)
