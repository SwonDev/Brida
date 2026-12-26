"""Salud de los pesos de los modelos: encuentra los archivos dañados y vuelve a bajar solo esos.

`vigilar` es la parte que corre sola, una vez por pasada del vigilante: en reposo comprueba un modelo por turno, y
enseguida el que no haya cargado por un archivo ilegible; lo dañado se repara o se avisa, según el ajuste
`reparar_modelos_solo`.

El archivo nuevo se baja a una zona intermedia dentro de la carpeta de su repositorio (mismo volumen), se comprueba
entero y solo entonces sustituye al dañado con un único `os.replace`. La zona tiene siempre el mismo nombre, así que un
corte se retoma desde los tramos ya comprobados. Mientras tanto el modelo sigue como estaba: si está en uso, falta
aceptar su licencia, no hay espacio o la transferencia se corta, no se toca y se dice por qué (`Aplazada`).
"""
from __future__ import annotations

import calendar
import contextlib
import os
import re
import shutil
import time
from collections.abc import Iterable

from . import cache_hf, idioma, rutas, util

ZONA = ".brida-reparacion"
RE_INSTANTANEA = re.compile(r"(?P<repo_dir>.+/models--(?P<repo>[^/]+--[^/]+))/snapshots/(?P<commit>[0-9a-f]{40})/(?P<ruta>.+)")
# Lo que dicen los motores al no poder leer un archivo de pesos (llama.cpp, safetensors, MLX y el propio sistema).
RE_ILEGIBLE = re.compile(
    r"SafetensorError|safetensors_rust|Error while deserializing header|Invalid json header|(?:Header|Metadata)\w*(?:Too|Buffer|Small)"
    r"|incomplete metadata|not within the file bounds|file is corrupted|corrupted or incomplete|invalid magic"
    r"|failed to read (?:magic|key-value|tensor)|gguf_init_from_\w+: failed|\[load_(?:safetensors|gguf)\]"
    r"|unexpected (?:end of file|EOF)|Input/output error|\bEIO\b", re.I)
TURNO_S = 2 * 3600                 # entre una comprobación en reposo y la siguiente
VIGENCIA_S = 30 * 24 * 3600        # cada modelo se vuelve a comprobar al mes
REINTENTO_S = 3600                 # tras una reparación que no pudo terminar
REINTENTO_BREVE_S = 600            # si solo esperaba a que el modelo quedara libre, o es un modelo que no cargó

AVISO_EN_ESPERA = "archivo_ilegible:"
AVISO_RESULTADO = "archivos_comprobados:"
VIGENCIA_RESULTADO_S = 24 * 3600
# Con que uno esté dañado ya se sabe la causa; que los demás estén bien no la descarta si otro no se puede mirar.
PRIORIDAD_VEREDICTO = ("archivos_danados", "archivos_sin_comprobar", "archivos_sin_huella", "archivos_bien")


class Aplazada(RuntimeError):
    """La reparación no puede terminar ahora. Nada ha cambiado en el modelo y lo descargado se conserva."""

    def __init__(self, codigo: str, **datos):
        super().__init__(datos["causa"] if codigo == "sin_volumen" else idioma.texto(f"reparacion_{codigo}", **datos))
        self.codigo = codigo


class SinOrigen(RuntimeError):
    """El archivo no viene de un repositorio con huella publicada: Brida no tiene de dónde volver a bajarlo."""


def pieza(archivo: str) -> dict:
    """De dónde sale un archivo de pesos de la caché de HF: `{repo, commit, ruta, sha256, blob, repo_dir}`."""
    blob = cache_hf.blob_de(archivo)
    m = RE_INSTANTANEA.fullmatch(blob.instantanea or "") if blob else None
    if not m or not blob.sha256 or m["repo_dir"] != blob.repo_dir:
        raise SinOrigen(idioma.texto("reparacion_sin_origen", archivo=os.path.basename(archivo)))
    return {"repo": m["repo"].replace("--", "/", 1), "commit": m["commit"], "ruta": m["ruta"],
            "sha256": blob.sha256, "blob": blob, "repo_dir": blob.repo_dir}


def _publicado(p: dict, token: str | None) -> int:
    """Los bytes del archivo según el Hub en su commit. Exige la misma huella y, si el repositorio pide aceptar una
    licencia, que la cuenta ya la tenga aceptada."""
    from . import hf
    try:
        info = hf.info_modelo(p["repo"], p["commit"], token)
        fila = next((a for a in info["archivos"] if a["ruta"] == p["ruta"]), None)
        if not fila or str(fila.get("sha256") or "").lower() != p["sha256"] or not fila.get("tam"):
            raise SinOrigen(idioma.texto("reparacion_publicado_distinto", archivo=p["ruta"], repo=p["repo"]))
        if info.get("gated"):   # los metadatos son públicos; el contenido, solo con la licencia aceptada
            with hf.abrir(hf.url(f"{p['repo']}/resolve/{p['commit']}/{p['ruta']}"), token=token,
                          cabeceras={"Range": "bytes=0-0"}, solo_hosts_pesos=True) as r:
                r.read(1)
    except hf.AccesoDenegado as e:
        raise Aplazada("licencia", repo=p["repo"], url=f"https://huggingface.co/{p['repo']}") from e
    except hf.ErrorRed as e:
        raise Aplazada("sin_red", repo=p["repo"]) from e
    return int(fila["tam"])


def bytes_publicados(archivos: list[str]) -> int | None:
    """Lo que ocupan enteros esos archivos según el Hub; None si no se puede saber de alguno. Lo que hay en el disco no
    vale: un archivo dañado puede estar cortado."""
    from . import hf
    total, fichas = 0, {}
    try:
        for p in map(pieza, archivos):
            clave = p["repo"], p["commit"]
            if clave not in fichas:
                fichas[clave] = {a["ruta"]: a["tam"] for a in hf.info_modelo(*clave)["archivos"]}
            if not (tam := fichas[clave].get(p["ruta"])):
                return None
            total += tam
    except (SinOrigen, hf.ErrorRemoto):
        return None
    return total or None


def _bajar(p: dict, tam: int, token: str | None, cancelado, avance) -> str:
    """El archivo entero y comprobado en la zona intermedia. Lo que ya hubiera de un intento anterior se aprovecha."""
    from . import autopiloto, espacio, hf, rangos
    zona = os.path.join(p["repo_dir"], ZONA)
    blob = os.path.join(hf._carpeta_repo(zona, p["repo"]), "blobs", p["sha256"])
    if os.path.isfile(blob) and (os.path.getsize(blob) != tam or hf.sha256_archivo(blob) != p["sha256"]):
        os.unlink(blob)   # `rangos` da por bueno un blob con su tamaño: aquí se exige también el contenido
    if os.path.isfile(blob):
        return blob
    hechos = rangos.bytes_hechos(os.path.dirname(blob))
    try:
        espacio.comprobar(p["repo_dir"], max(0, tam - hechos))
    except RuntimeError as e:
        raise Aplazada("sin_espacio", archivo=p["ruta"], motivo=str(e)) from e

    def progreso() -> bool:
        avance(rangos.bytes_hechos(os.path.dirname(blob)), tam)
        return cancelado()

    try:
        rangos.descargar_archivo(p["repo"], p["commit"], p["ruta"], p["sha256"], tam, zona, token, progreso,
                                 limitador=rangos.con_tope(rutas.ajuste("descarga_limite_mib_s")), solo_hosts_pesos=True)
    except hf.Cancelado as e:
        raise autopiloto._Cancelado() from e
    except hf.AccesoDenegado as e:
        raise Aplazada("licencia", repo=p["repo"], url=f"https://huggingface.co/{p['repo']}") from e
    except (hf.ErrorRemoto, OSError) as e:
        if causa := rutas.volumen_caido(p["repo_dir"]):
            raise Aplazada("sin_volumen", causa=causa) from e
        raise Aplazada("cortada", archivo=p["ruta"], motivo=str(e)[:200]) from e
    if hf.sha256_archivo(blob) != p["sha256"]:   # lo que se va a publicar se lee otra vez, ya en el disco
        os.unlink(blob)
        raise hf.ErrorIntegridad(idioma.texto("reparacion_no_coincide", archivo=p["ruta"]))
    return blob


def modelos_con(real: str) -> dict[str, list[str]]:
    """Los modelos del catálogo que leen ese archivo y con qué rutas: uno puede ser de varios, también entre repositorios."""
    from . import autopiloto
    salida: dict[str, list[str]] = {}
    for ident, spec in autopiloto.catalogo_pesos().items():
        for ruta in {os.path.expanduser(v) for c in ("ruta", "pesos") if isinstance(v := (spec or {}).get(c), str) and v}:
            if suyos := [a for a in autopiloto._archivos_modelo(ruta) if os.path.realpath(a) == real]:
                salida.setdefault(ident, []).extend(suyos)
    return salida


def nombre(ident: str) -> str:
    from . import autopiloto
    return str((autopiloto.catalogo_pesos().get(ident) or {}).get("nombre") or ident)


def _exigir_libre(idents: Iterable[str]) -> None:
    from . import autopiloto
    for ident in idents:
        if autopiloto.en_uso(ident):
            raise Aplazada("en_uso", modelo=nombre(ident))


def _promover(nuevo: str, p: dict) -> None:
    """Sustituye el contenido dañado por el comprobado, lo anota en todos los modelos que lo leen y retira la zona."""
    from . import autopiloto
    with open(nuevo, "rb") as f:
        os.fsync(f.fileno())
    cache_hf.sustituir(p["blob"].ruta, nuevo)
    for ident, archivos in modelos_con(os.path.realpath(p["blob"].ruta)).items():
        if ruta := autopiloto.ruta_modelo(ident):
            autopiloto.anotar_reparado(ident, ruta, archivos)
    shutil.rmtree(os.path.join(p["repo_dir"], ZONA), ignore_errors=True)


def reparar(ident: str, ruta: str, *, cancelado=lambda: False, avance=lambda hechos, total: None) -> dict:
    """Repara los archivos que la última comprobación encontró dañados y devuelve `{"reparados": [...]}`.

    Lanza `Aplazada` si ahora no se puede (se retoma en el siguiente intento), `SinOrigen` si no hay de dónde bajarlos y
    `hf.ErrorIntegridad` si lo que sirve el Hub tampoco coincide. En los tres casos el modelo queda como estaba."""
    from . import autopiloto, credenciales
    if causa := rutas.volumen_caido(ruta):
        raise Aplazada("sin_volumen", causa=causa)
    with util.cerrojo(autopiloto._dir("reparacion.lock"), no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            raise Aplazada("otra_en_curso")
        danados = autopiloto.archivos_danados(ident, ruta)
        piezas = [pieza(archivo) for archivo in danados]   # todas tienen origen antes de tocar ninguna
        for p in piezas:
            _exigir_libre(modelos_con(p["blob"].real))
        token = credenciales.leer("hf") if piezas else None
        tamanos = [_publicado(p, token) for p in piezas]
        total, hechos = sum(tamanos), 0
        for p, tam in zip(piezas, tamanos, strict=True):
            previos = hechos
            nuevo = _bajar(p, tam, token, cancelado, lambda n, _tam: avance(previos + n, total))
            _exigir_libre(modelos_con(p["blob"].real))   # la descarga pudo durar horas
            _promover(nuevo, p)
            hechos += tam
            avance(hechos, total)
    return {"reparados": [p["ruta"] for p in piezas], "bytes": sum(tamanos)}


def motivo_sin_origen(danados: list[str]) -> str | None:
    """Por qué no se pueden volver a bajar esos archivos, o `None` si todos tienen de dónde."""
    try:
        for archivo in danados:
            pieza(archivo)
    except SinOrigen as e:
        return str(e)
    return None


def ultimo_intento(ident: str) -> dict | None:
    """Cómo acabó la última reparación que no llegó a término: `{codigo, motivo, ts}`; `None` si no la hay."""
    from . import autopiloto
    t = autopiloto.trabajo_de_pesos("reparar_archivos", ident)
    if not t or t["activo"]:
        return None
    meta = t.get("meta") or {}
    ts = float(t.get("actualizado") or 0)
    if aplazado := meta.get("aplazado"):
        return {"codigo": aplazado.get("codigo"), "motivo": aplazado.get("motivo"), "ts": ts}
    if t.get("estado") == "completado":
        return None
    if t.get("estado") == "cancelado":
        return {"codigo": "cancelada", "motivo": idioma.texto("reparacion_cancelada"), "ts": ts}
    return {"codigo": "fallo", "motivo": (meta.get("error") or {}).get("mensaje") or idioma.texto("reparacion_interrumpida"),
            "ts": ts}


def ceder_el_paso() -> None:
    """Baja la prioridad de CPU y de disco de este proceso: comprobar pesos no puede notarse al usar el Mac."""
    import ctypes
    os.nice(10)
    ctypes.CDLL(None).setiopolicy_np(0, 0, 3)   # IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_THROTTLE


def archivo_ilegible(registro: str) -> bool:
    """Si el registro de un motor que no arrancó dice que no pudo leer un archivo de pesos."""
    return bool(RE_ILEGIBLE.search(registro or ""))


def _segundos(fecha: str | None) -> int:
    return calendar.timegm(time.strptime(fecha, "%Y-%m-%dT%H:%M:%SZ")) if fecha else 0


def _siguiente(ahora: float, cargados: set[str]) -> str | None:
    """El modelo que toca comprobar: antes los que nunca se han comprobado y luego el de la fecha más antigua. Una
    comprobación que acabó en error también cuenta como turno: el que falla siempre no deja sin él a los demás."""
    from . import autopiloto
    candidatos, fallidas = [], autopiloto.comprobaciones_fallidas()
    for ident, ficha in autopiloto.catalogo_pesos().items():
        ruta = os.path.expanduser(str((ficha or {}).get("ruta") or ""))
        if ident in cargados or not ruta or rutas.volumen_caido(ruta) or not os.path.exists(ruta):
            continue
        if not any(autopiloto._esperado(a) for a in autopiloto._archivos_modelo(ruta)):
            continue   # sin una huella publicada no hay con qué comparar
        hecho = _segundos(autopiloto.integridad(ident, ruta)["fecha"])
        if not util.reciente(hecho, VIGENCIA_S, ahora):
            candidatos.append((max(hecho, _segundos(fallidas.get(ident))), ident))
    return min(candidatos)[1] if candidatos else None


def _sospechosos() -> dict[str, float]:
    """Los que aún hay que comprobar. El que ya no está en el catálogo sale de la lista."""
    from . import autopiloto
    if not (dudosos := autopiloto.sospechosos()):
        return {}
    catalogo = autopiloto.catalogo_pesos()
    if catalogo:   # vacío también significa que no se ha podido leer
        for ident in dudosos.keys() - catalogo.keys():
            autopiloto.descartar_sospecha(ident)
    return {i: intento for i, intento in dudosos.items() if i in catalogo}


def _pedir_estropeados(est: dict, ahora: float) -> None:
    """Lo que se ve estropeado sin leerlo entero ya no se ofrece en el Estudio: nadie tropezará con ello, así que se comprueba solo."""
    from . import autopiloto, generar_recursos
    if util.reciente(est.get("integridad_a_la_vista"), REINTENTO_BREVE_S, ahora):
        return
    est["integridad_a_la_vista"] = ahora
    with contextlib.suppress(OSError, ValueError, KeyError, rutas.VolumenCaido):
        vistos = {os.path.realpath(autopiloto.ruta_modelo(i)) for i in (*autopiloto.sospechosos(), *autopiloto.modelos_danados())}
        for r in generar_recursos.danados():
            ident, ruta = r["id"], generar_recursos.donde(r)
            # Ya comprobado tal como está: o se está reparando, o no hay de dónde volver a bajarlo y ya se ha dicho.
            if os.path.realpath(ruta) not in vistos and not autopiloto.integridad(ident, ruta)["fecha"]:
                vistos.add(os.path.realpath(ruta))   # el mismo archivo puede salir en dos sitios
                autopiloto.sospechar(ident)


def _comprobar(est: dict, reposo: bool, cargados: set[str], ahora: float, avisar, quitar_aviso, registrar,
               lanzar) -> None:
    from . import autopiloto
    _pedir_estropeados(est, ahora)
    dudosos = _sospechosos()
    _avisar_en_espera(est, dudosos, cargados, avisar, quitar_aviso)
    actual = autopiloto.trabajo_de_pesos("verificar_hash")
    if actual and actual["activo"]:
        meta = actual.get("meta") or {}
        if meta.get("actor") == "vigilante" and not reposo and (meta.get("objetivo") or {}).get("id") not in dudosos:
            registrar("integridad: hay actividad; dejo la comprobación para cuando el Mac esté en reposo")
            autopiloto.cancelar(actual["id"])
        return
    if (reparacion := autopiloto.trabajo_de_pesos("reparar_archivos")) and reparacion["activo"]:
        return
    ident = next((i for i, intento in dudosos.items() if i not in cargados and not util.reciente(intento, REINTENTO_BREVE_S, ahora)
                  and not rutas.volumen_caido(autopiloto.ruta_modelo(i))), None)
    if ident:
        autopiloto.sospechar(ident, ahora)
    elif reposo and not util.reciente(est.get("integridad_turno"), TURNO_S, ahora):
        est["integridad_turno"] = ahora
        ident = _siguiente(ahora, cargados)
    if ident:
        registrar(f"integridad: compruebo los archivos de {ident}")
        autopiloto.iniciar_trabajo_de_pesos("verificar_hash", ident, "vigilante", lanzar=lanzar)


def _avisar_en_espera(est: dict, dudosos: dict[str, float], cargados: set[str], avisar, quitar_aviso) -> None:
    """Un modelo que no pudo leer sus pesos y sigue encendido no se comprueba hasta que se descargue: se dice."""
    for clave in [c for c in est.get("avisos") or {} if c.startswith(AVISO_EN_ESPERA)]:
        if clave.removeprefix(AVISO_EN_ESPERA) not in dudosos:
            quitar_aviso(est, clave)
    for ident in dudosos.keys() & cargados:
        avisar(est, AVISO_EN_ESPERA + ident, idioma.texto("aviso_modelo_en_espera", modelo=nombre(ident)))


def _atender_danados(est: dict, ahora: float, avisar, quitar_aviso, registrar, lanzar) -> None:
    from . import autopiloto
    from .asistente_reparacion import accion_arreglar
    danados = autopiloto.modelos_danados()
    for clave in [c for c in est.get("avisos") or {} if c.startswith("integridad:")]:
        if clave.removeprefix("integridad:") not in danados:
            quitar_aviso(est, clave)
    for ident, archivos in danados.items():
        t = autopiloto.trabajo_de_pesos("reparar_archivos", ident)
        if t and t["activo"]:
            continue
        sin_origen, ultimo = motivo_sin_origen(archivos), ultimo_intento(ident)
        espera = REINTENTO_BREVE_S if (ultimo or {}).get("codigo") == "en_uso" else REINTENTO_S
        toca = not ultimo or (ultimo["codigo"] != "cancelada" and not util.reciente(ultimo["ts"], espera, ahora))
        faltan = not all(os.path.exists(a) for a in archivos)   # quizá lo ha borrado la persona: solo se ofrece
        if not sin_origen and toca and not faltan and rutas.ajuste("reparar_modelos_solo"):
            registrar(f"integridad: reparo {len(archivos)} archivo(s) de {ident}")
            autopiloto.iniciar_trabajo_de_pesos("reparar_archivos", ident, "vigilante", lanzar=lanzar)
            continue
        motivo = sin_origen or (ultimo or {}).get("motivo") or idioma.texto("reparacion_disponible")
        avisar(est, f"integridad:{ident}", idioma.texto("aviso_modelo_danado", modelo=nombre(ident), motivo=motivo),
               accion=None if sin_origen else accion_arreglar("modelo_corrupto", ident))


def veredicto(modelos: dict[str, str], *, desde: float) -> str | None:
    """Qué se sabe de los archivos de esos modelos (`{id: ruta}`), como clave de su texto; `None` si alguno sigue sin
    comprobar desde `desde`."""
    from . import autopiloto
    vistos, fallidas, sospechosos = [], autopiloto.comprobaciones_fallidas(), autopiloto.sospechosos()
    for ident, ruta in modelos.items():
        ficha = autopiloto.integridad(ident, ruta)
        if ficha.get("verificada") and _segundos(ficha["fecha"]) >= int(desde):
            vistos.append("archivos_danados" if ficha["ok"] is False else
                          "archivos_sin_huella" if ficha["con_referencia"] < ficha["archivos"] else "archivos_bien")
        elif ident not in sospechosos and _segundos(fallidas.get(ident)) >= int(desde):   # si no, aún espera su turno
            vistos.append("archivos_sin_comprobar")
        else:
            return None
    return next(c for c in PRIORIDAD_VEREDICTO if c in vistos)


def _contar_lo_encontrado(est: dict, avisar) -> None:
    """Un aviso con el resultado de cada comprobación que se pidió por un fallo al generar. Mientras algo sigue dañado ya hay
    uno con su arreglo; de eso se dice cuándo ha quedado bien.

    La petición se olvida en la pasada siguiente: si esta no termina a tiempo, lo que se avise aquí se pierde."""
    from . import autopiloto
    contadas = est.setdefault("comprobaciones_contadas", {})
    for principal, p in autopiloto.comprobaciones_pedidas().items():
        borrado = not all(os.path.exists(r) or rutas.volumen_caido(r) for r in p["modelos"].values())
        if borrado or contadas.get(principal) == p["ts"]:   # de un modelo que ya no está no hay nada que contar
            autopiloto.olvidar_comprobacion(principal)
            contadas.pop(principal, None)
            continue
        visto = veredicto(p["modelos"], desde=p["ts"])
        if visto in (None, "archivos_danados"):
            continue
        reparaciones = [autopiloto.trabajo_de_pesos("reparar_archivos", ident) for ident in p["modelos"]]
        if visto in ("archivos_bien", "archivos_sin_huella") and any(
                t and float(t.get("creado") or 0) >= p["ts"] for t in reparaciones):
            visto = "archivos_reparados"
        avisar(est, AVISO_RESULTADO + principal, idioma.texto(visto, modelo=p["nombre"]), caduca=time.time() + VIGENCIA_RESULTADO_S)
        contadas[principal] = p["ts"]


def vigilar(est: dict, *, reposo: bool, cargados: set[str], avisar, quitar_aviso, registrar, ahora: float | None = None,
            lanzar=None) -> None:
    """Una pasada: atiende los modelos dañados que ya se conocen y, si toca, lanza la comprobación de otro."""
    ahora = time.time() if ahora is None else ahora
    _atender_danados(est, ahora, avisar, quitar_aviso, registrar, lanzar)
    _comprobar(est, reposo, cargados, ahora, avisar, quitar_aviso, registrar, lanzar)
    _contar_lo_encontrado(est, avisar)
