"""De «descubierto» a «integrado», para motores con API compatible con OpenAI.

Solo se activa sin preguntar lo que está en el catálogo de confianza (`catalogo_motores.de_confianza`): versión y
sha256 fijados, comprobados contra la publicación, y atestación de GitHub si el proyecto la ofrece. Lo demás se
propone sin descargar ni ejecutar nada y espera una confirmación firmada (`motores_integrados.activar`).

`integrar` aplica las reglas de `motores_descriptor`, descarga y verifica con el instalador de siempre
(`motores.instalar`) y prueba el motor con `adaptador_generico` (sandbox sin red saliente). Si pasa, queda
«integrado»; si no, «no compatible» con la causa y sin nada en disco. Si escucha fuera de este Mac, en la prueba o
después, queda «cuarentena» (`cuarentenar`) y no vuelve a arrancar.

Un motor integrado es una entrada más de `motores.registro()` (gestión «registro», versión congelada): catálogo,
altas, comparador, actualizaciones y API unificada lo tratan como a los curados.
"""
from __future__ import annotations

import base64
import hashlib
import os
import re
import shutil
import time

from . import cantidades, idioma, motores, motores_desinstalados, prueba_vision, rutas, util
from .motores_descriptor import (LICENCIAS, MAX_GIB_PRUEBA, MIN_ESTRELLAS, RE_REPO, assets_candidatos,
                                 cumple_requisitos, deducir, huella, identificador, puerta, release_estable, validar)

ARCHIVO = rutas.estado("motores-integrados.json")
REEVALUAR_S = 7 * 86400      # un rechazo o una propuesta no se vuelven a consultar antes
MAX_POR_PASADA = 3
CONGELADA = "versión fijada al integrarlo: solo cambia con un pin nuevo del catálogo de confianza"
# Un modelo con puerto o servicio propio lo usan clientes directos, que no tienen el token del puente.
PUERTO_PROPIO = ("puerto", "servicio", "compartido", "puerto_proxy")


# ── Estado ────────────────────────────────────────────────────────────────────────────────────────
def leer() -> dict:
    datos = util.leer_json(ARCHIVO, {}) or {}
    fichas = datos.get("motores") if isinstance(datos, dict) and isinstance(datos.get("motores"), dict) else None
    return {"automatica": not isinstance(datos, dict) or datos.get("automatica") is not False,
            "motores": {k: v for k, v in (fichas or {}).items() if isinstance(v, dict)}}


def modificar(cambio) -> None:
    with util.cerrojo(ARCHIVO + ".lock"):
        datos = leer()
        cambio(datos)
        util.guardar_json(ARCHIVO, datos)


def anotar(ident: str, estado: str, causa: str | None = None, **campos) -> dict:
    ficha = {}

    def cambio(datos):
        ficha.update({**(datos["motores"].get(ident) or {}), **campos, "estado": estado, "causa": causa,
                      "fecha": time.time()})
        datos["motores"][ident] = ficha

    modificar(cambio)
    return ficha


def _restaurar(ident: str, ficha: dict, **cambios) -> dict:
    ficha = {**ficha, **cambios}
    modificar(lambda datos: datos["motores"].update({ident: ficha}))
    return ficha


# ── Registro ──────────────────────────────────────────────────────────────────────────────────────
def entrada_registro(ficha: dict, curado: dict | None = None) -> dict:
    """`curado` es la ficha del registro cuando se trata de una versión nueva de un motor que Brida ya sigue."""
    from . import motores_seguimiento
    d = validar(ficha.get("descriptor"))
    version = motores._sin_v(ficha.get("version"))
    if not motores.VERSION_ESTABLE.fullmatch(version):
        raise motores.SinMotor("la versión integrada no es estable")
    compilado = d["verificacion"]["tipo"] == "commit_exacto"
    if compilado and not curado:
        raise motores.SinMotor("solo se compila un motor con su receta en el registro")
    return {
        "nombre": d["nombre"], "tipo": "chat", "formatos": d["formatos"], "modalidades": ["texto"],
        "gestion": "registro", "clase": "runtime_dedicado", "binario": d["binario"], "licencia": d["licencia"],
        "origen": motores_seguimiento.origen_compilado(curado, ficha.get("fuente"), f"v{version}", CONGELADA) if compilado else
                  {"tipo": "github-release", "repo": d["repo"], "asset": d["asset"], "verificacion": "digest",
                   "version_fijada": version, "congelada": {"motivo": CONGELADA},
                   **({"atestacion_github": True} if ficha.get("atestacion") else {})},
        "descriptor": d,
        "nota": f"Integrado desde github.com/{d['repo']} tras verificar su "
                f"{'código y compilarlo' if compilado else 'sha256 y probarlo'} en este Mac sin red saliente.",
    }


def entradas(curados: dict) -> dict:
    """Motores integrados (o en prueba) como entradas del registro. Nunca pisan una entrada curada ni su repo, salvo la
    del motor que Brida sigue porque aún no tenía servidor."""
    from . import motores_seguimiento
    fichas = leer()["motores"]
    if not fichas:
        return {}
    seguidos = {ident: repo for repo, (ident, _) in motores_seguimiento.seguidos(curados).items()}
    repos = {str((m.get("origen") or {}).get("repo") or "").lower() for m in curados.values() if isinstance(m, dict)}
    salida = {}
    for ident, ficha in fichas.items():
        if ficha.get("estado") not in ("probando", "integrado") or (ident in curados and ident not in seguidos):
            continue
        try:
            entrada = entrada_registro(ficha, curados.get(ident))
        except motores.SinMotor:
            continue
        if ident in seguidos:
            if entrada["descriptor"]["repo"].lower() == seguidos[ident]:
                salida[ident] = entrada
        elif ident == identificador(entrada["origen"]["repo"]) and entrada["origen"]["repo"].lower() not in repos:
            salida[ident] = entrada
    return salida


def datos_motor(ident: str) -> str:
    """HOME, cachés y temporales propios del motor: en el volumen de datos, nunca en ~."""
    return os.path.join(rutas.NVME, "motores-datos", ident)


# ── Modelos ───────────────────────────────────────────────────────────────────────────────────────
def spec_para(ident: str, spec_modelo: dict, formatos: list[str], binario: str,
              arquitecturas: list[str] | None = None) -> dict | None:
    """La parte de `motores.<ident>` de un modelo que este motor puede servir, o None. Con `arquitecturas`, solo esas."""
    if arquitecturas is not None:
        from . import motores_seguimiento
        if motores_seguimiento.arquitectura(spec_modelo) not in arquitecturas:
            return None
    for sub in [spec_modelo, *(spec_modelo.get("motores") or {}).values()]:
        if not isinstance(sub, dict) or sub.get("adaptador") == "generico":
            continue
        pesos, ruta, motor = str(sub.get("pesos") or ""), str(sub.get("ruta") or ""), sub.get("motor")
        if "gguf" in formatos and motor == "llamacpp" and pesos.endswith(".gguf"):
            return {"motor": ident, "adaptador": "generico", "binario": binario, "ruta": pesos}
        if "mlx" in formatos and motor in ("omlx", "mtplx", "mlx") and ruta:
            return {"motor": ident, "adaptador": "generico", "binario": binario, "ruta": ruta}
    return None


def _carpeta_hf(repo: str) -> str:
    return os.path.join(rutas.HF_HUB, "models--" + repo.replace("/", "--"))


def _spec_prueba(ident: str, d: dict) -> tuple[str, dict] | str:
    """(id) del modelo más ligero con el que probar; si no hay ninguno, el motivo. El modelo declarado se descarga solo si
    no hay uno instalado, y lo que se baja para la prueba queda anotado para borrarlo. Un motor seguido se prueba con un
    modelo de la persona, pese lo que pese: por ellos se propuso."""
    admitidas = (leer()["motores"].get(ident) or {}).get("arquitecturas")
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    modelos = sorted(((k, v) for k, v in catalogo.get("modelos", catalogo).items() if isinstance(v, dict)),
                     key=lambda t: float(t[1].get("pesos_gib") or 999))
    for modelo, spec in modelos:
        propia = spec_para(ident, spec, d["formatos"], "", admitidas)
        if propia and (admitidas is not None or float(spec.get("pesos_gib") or 999) <= MAX_GIB_PRUEBA):
            base = {k: v for k, v in spec.items()
                    if k not in ("motores", "motor_elegido", "compartido", *prueba_vision.CAMPOS_PESOS)}
            return modelo, {**base, **propia, "contexto": 4096}
    prueba = d["modelo_prueba"]
    if not prueba:
        return f"esperando un modelo compatible de hasta {cantidades.disco(MAX_GIB_PRUEBA * cantidades.GIB)} para probarlo"
    from . import hf
    if not os.path.isdir(_carpeta_hf(prueba["repo"])):
        # Antes de bajar, para que un corte no deje huérfanos; sin tocar el estado (puede ser una actualización).
        modificar(lambda datos: datos["motores"][ident].update(descargado=prueba["repo"]))
    ruta = hf.descargar(prueba["repo"], prueba["revision"], prueba["patrones"])
    return "prueba-" + ident, {"motor": ident, "adaptador": "generico", "ruta": ruta, "pesos_gib": prueba["gib"],
                               "contexto": 4096}


def _borrar_modelo_prueba(ident: str) -> None:
    repo = (leer()["motores"].get(ident) or {}).get("descargado")
    if repo and RE_REPO.fullmatch(str(repo)) and ".." not in repo:
        shutil.rmtree(_carpeta_hf(repo), ignore_errors=True)
        modificar(lambda datos: datos["motores"][ident].pop("descargado", None))


def _enlazar_modelos(ident: str, d: dict | None) -> dict[str, dict]:
    """Añade (con `d`) o retira (sin él) este motor en los modelos dados de alta. Al retirar, el que lo tuviera
    elegido vuelve a su motor anterior. Devuelve las specs cambiadas (el catálogo se regenera después, no ya)."""
    from . import alta
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    admitidas = (leer()["motores"].get(ident) or {}).get("arquitecturas")
    cambiados = {}
    for modelo, entrada in (util.leer_json(rutas.OVERRIDES, {}) or {}).items():
        if not isinstance(entrada, dict) or not isinstance(entrada.get("motores"), dict):
            continue
        mapa = dict(entrada["motores"])
        publicada = catalogo.get("modelos", catalogo).get(modelo) or entrada
        if d:
            if any(publicada.get(k) for k in PUERTO_PROPIO):
                continue
            propia = spec_para(ident, publicada, d["formatos"],
                               os.path.join(motores.carpeta(ident), "actual", d["binario"]), admitidas)
            if not propia or ident in mapa:
                continue
            mapa[ident] = propia
        elif mapa.pop(ident, None) is None:
            continue
        nueva = {**entrada, "motores": mapa}
        if nueva.get("motor_elegido") == ident:
            nueva.pop("motor_elegido")
            if mapa:
                ficha = {**publicada, "motores": mapa}
                nueva["motor_elegido"] = min(mapa, key=lambda m: prueba_vision.orden(modelo, ficha, m))
        alta.reemplazar_override(modelo, nueva)
        cambiados[modelo] = {**publicada, **nueva}
    if cambiados:
        alta.publicar()
    return cambiados


# ── Cuarentena ────────────────────────────────────────────────────────────────────────────────────
def _get_repo(repo: str) -> tuple[dict, list, str]:
    base = f"{motores.API_GITHUB}repos/{repo}"
    readme = motores._get_json(f"{base}/readme")
    return (motores._get_json(base), motores._get_json(f"{base}/releases?per_page=20"),
            base64.b64decode(str(readme.get("content") or "")[:2_000_000]).decode("utf-8", "replace"))


def _probar_real(spec: dict, modelo: str) -> tuple[str, str]:
    from . import motores_prueba
    return motores_prueba.probar_spec(spec, modelo, max_tokens=64)[:2]


def probar_instalado(ident: str, binario: str) -> tuple[str, str]:
    """La prueba de la integración sobre una versión ya en disco: es la que pide la vuelta atrás del registro."""
    ficha = leer()["motores"].get(ident) or {}
    try:
        elegido = _spec_prueba(ident, validar(ficha.get("descriptor")))
    except Exception as e:  # noqa: BLE001 — una descarga caída no dice nada del motor
        return "aplazada", f"no se pudo descargar el modelo de prueba: {type(e).__name__}"
    if isinstance(elegido, str):
        return "aplazada", elegido
    modelo, spec = elegido
    try:
        return _probar_real({**spec, "binario": binario}, modelo)
    finally:
        _borrar_modelo_prueba(ident)


def _borrar_instalacion(ident: str) -> None:
    from . import motores_seguimiento
    if not re.fullmatch(r"gen-[a-z0-9-]{1,60}", ident) and ident not in {i for i, _ in motores_seguimiento.seguidos().values()}:
        raise motores.SinMotor("identificador no válido")
    _borrar_modelo_prueba(ident)
    for carpeta in (os.path.join(rutas.RUNTIMES_DEDICADOS, ident), datos_motor(ident)):
        shutil.rmtree(carpeta, ignore_errors=True)
    inst = util.leer_json(motores.INSTALADOS, {}) or {}
    if inst.pop(ident, None) is not None:
        util.guardar_json(motores.INSTALADOS, inst)


def confianza() -> dict[str, dict]:
    """repo en minúsculas → pin con atestación GitHub declarada y datos íntegros."""
    from . import catalogo_motores
    return {repo.lower(): {**pin, "repo": repo} for repo, pin in catalogo_motores.de_confianza().items()
            if motores.es_version_estable(pin.get("version"))
            and re.fullmatch(r"[0-9a-f]{64}", str(pin.get("sha256")))
            and pin.get("atestacion") is True}


def _pendiente_del_catalogo(pin: dict | None, ficha: dict) -> bool:
    """El pin pide una versión distinta de la integrada y que todavía no se ha intentado."""
    return bool(pin) and motores._sin_v(pin["version"]) not in (ficha.get("version"), ficha.get("fallida"))


def integrar(repo: str, *, get_repo=None, info_hf=None, probar=None, ahora=None) -> dict:
    """Un candidato hasta donde se pueda sin preguntar. Devuelve su ficha de estado."""
    from . import motores_seguimiento
    seguido = motores_seguimiento.de_repo(repo)
    ident = seguido[0] if seguido else identificador(repo)
    previa = leer()["motores"].get(ident) or {}
    if motores_desinstalados.de(ident) is not None:
        return previa
    pin = confianza().get(repo.lower())
    actual = previa if previa.get("estado") == "integrado" else None
    # Lo retirado y lo puesto en cuarentena no vuelve solo; lo integrado solo se mueve con un pin nuevo.
    if previa.get("estado") in ("retirado", "cuarentena") or (actual and not _pendiente_del_catalogo(pin, previa)):
        return previa

    def descartar(causa: str, **campos) -> dict:
        if actual:   # una versión nueva que no sirve no toca la que funciona
            return _restaurar(ident, actual, causa=f"sigue en la {actual['version']}: {causa}",
                              fallida=motores._sin_v(pin["version"]))
        # La confirmación era para un intento: sin retirarla, la pasada diaria lo descargaría y probaría sin fin.
        return anotar(ident, "no_compatible", causa, **campos, autorizado=None)

    try:
        info, releases, readme = (get_repo or _get_repo)(repo)
    except Exception as e:  # noqa: BLE001 — sin red no se decide nada
        return {**previa, "estado": previa.get("estado") or "propuesto", "causa": f"GitHub: {type(e).__name__}"}
    campos = {"repo": repo, "procedencia": {"url": f"https://github.com/{repo}", "estrellas":
                                            info.get("stargazers_count"), "licencia":
                                            (info.get("license") or {}).get("spdx_id")}}
    if pin:
        releases = [r for r in releases if motores._sin_v(r.get("tag_name")) == motores._sin_v(pin["version"])]
    release = release_estable(releases)
    if seguido and release:
        try:
            campos.update(motores_seguimiento.novedad(seguido[1], release, readme))
        except motores.SinMotor as e:
            return descartar(str(e), **campos)
        except Exception as e:  # noqa: BLE001 — sin red no se decide nada
            return {**previa, "estado": previa.get("estado") or "propuesto", "causa": f"GitHub: {type(e).__name__}"}
    motivos = puerta(info, releases, readme, ahora=ahora, curado=bool(seguido))
    if motivos:
        return descartar("; ".join(motivos), **campos)
    fuente = campos.get("fuente")
    asset = None if fuente else assets_candidatos(release)[0]
    # Compilado, lo que se confirma es el código: su árbol y la cadena con la que se compila.
    sha256 = hashlib.sha256(f"{fuente['arbol']}\n{fuente['cadena']['sha256']}".encode()).hexdigest() if fuente \
        else asset["digest"][7:].lower()
    if pin and sha256 != pin["sha256"]:
        return descartar("el sha256 publicado no coincide con el fijado en el catálogo de confianza", **campos)
    try:
        if info_hf is None:
            from . import hf
            info_hf = hf.info_modelo
        d = deducir(info, release, readme, info_hf=info_hf)
    except motores.SinMotor as e:
        return descartar(str(e), **campos)
    numero = motores._sin_v(release["tag_name"])
    campos.update(descriptor=d, version=numero, huella=huella(repo, numero, sha256),
                  atestacion=bool(pin and pin.get("atestacion")),
                  verificacion={"sha256": sha256, "tipo": (
                      "catálogo de confianza" + (" y atestación de GitHub" if pin.get("atestacion") else "")
                      if pin else "commit fijado y compilado en este Mac" if fuente else "sha256 publicado por GitHub")})
    falta = cumple_requisitos(d["requisitos"])
    if falta:
        return descartar(falta, **campos)
    # Se vuelve a leer: la persona puede haber confirmado mientras se evaluaba, y eso no se pisa.
    if not pin and (leer()["motores"].get(ident) or {}).get("autorizado") != campos["huella"]:
        if seguido:
            from . import comparativa_motores
            comparativa_motores.avisar(f"seguido-{ident}-{numero}", idioma.texto(
                "motor_seguido_listo", nombre=seguido[1]["nombre"], version=numero))
        return anotar(ident, "propuesto", "esperando tu confirmación", **campos)

    def aplazar(causa: str) -> dict:
        return _restaurar(ident, actual) if actual else anotar(ident, "propuesto", causa)

    if not actual:
        anotar(ident, "propuesto", **campos)
    try:
        elegido = _spec_prueba(ident, d)
    except Exception as e:  # noqa: BLE001 — una descarga caída no dice nada del motor
        return aplazar(f"no se pudo descargar el modelo de prueba: {type(e).__name__}")
    if isinstance(elegido, str):
        return aplazar(elegido)
    modelo, spec = elegido
    anotar(ident, "probando", **campos)
    version = {"version": f"c-{fuente['commit'][:7]}", "asset": f"{repo.split('/')[1]}-{numero}", "tipo": "github-commit",
               "url": f"https://github.com/{repo}/commit/{fuente['commit']}", "tam": fuente["cadena"]["bytes"],
               "sha256": None, "commit": fuente["commit"]} if fuente else {
                   "version": numero, "asset": asset["name"], "url": asset["browser_download_url"],
                   "tam": int(asset.get("size") or 0), "sha256": sha256}
    try:
        resultado = motores.instalar(
            ident, lambda binario: (probar or _probar_real)({**spec, "binario": binario}, modelo), version)
    except motores.Aplazada as e:
        return aplazar(str(e))
    except Exception as e:  # noqa: BLE001 — cualquier fallo deja el candidato fuera y el disco limpio
        if leer()["motores"][ident]["estado"] == "cuarentena":
            _borrar_instalacion(ident)
            return leer()["motores"][ident]
        if actual or seguido:   # la versión que ya tenía la persona se queda
            _borrar_modelo_prueba(ident)
        else:
            _borrar_instalacion(ident)
        return descartar(str(e)[:300] or type(e).__name__)
    _borrar_modelo_prueba(ident)
    if leer()["motores"][ident]["estado"] == "cuarentena":
        return leer()["motores"][ident]
    ficha = anotar(ident, "integrado", prueba={"modelo": modelo, "detalle": resultado["detalle"]}, autorizado=None,
                    fallida=None)
    from . import comparativa_motores
    for modelo, spec in _enlazar_modelos(ident, d).items():
        comparativa_motores.programar(modelo, f"motor nuevo integrado: {d['nombre']} {numero}",
                                      catalog={modelo: spec})
    return ficha


def cuarentenar(ident: str, causa: str) -> None:
    """Fuera del registro y de los modelos, con aviso. Lo instalado se queda para mirarlo hasta que se retire."""
    from . import comparativa_motores
    ficha = anotar(ident, "cuarentena", causa, autorizado=None)
    nombre = (ficha.get("descriptor") or {}).get("nombre") or ident
    comparativa_motores.avisar(f"cuarentena-{ident}-{int(ficha['fecha'])}",
                               f"{nombre} se ha parado y está en cuarentena: {causa}")
    _enlazar_modelos(ident, None)


def retirar(ident: str) -> dict:
    """Vuelta atrás completa (o descarte de una propuesta): fuera de los modelos, del disco y del registro. Queda
    anotado para no volver a proponerlo."""
    ficha = leer()["motores"].get(ident)
    if not ficha:
        raise motores.SinMotor("ese motor no se integró automáticamente")
    if motores._versiones_en_uso(os.path.join(rutas.RUNTIMES_DEDICADOS, ident)) != set():
        raise motores.SinMotor("está sirviendo un modelo (o no se puede comprobar); para ese servidor y reinténtalo")
    modelos = _enlazar_modelos(ident, None)
    _borrar_instalacion(ident)
    return {**anotar(ident, "retirado", "retirado por la persona", autorizado=None),
            "modelos_actualizados": sorted(modelos)}


def confirmado(ficha: dict) -> bool:
    """La confirmación vale para esos bytes: si la publicación cambió, la huella ya no coincide."""
    return bool(ficha.get("autorizado")) and ficha.get("autorizado") == ficha.get("huella")


def confirmados(fichas: dict) -> list[str]:
    return [f["repo"] for f in fichas.values() if f.get("estado") == "propuesto" and confirmado(f) and f.get("repo")]


def integrar_pendientes(*, novedades_cache=None, **dobles) -> list[dict]:
    """Lo confirmado, lo del catálogo de confianza y los candidatos de `motores-descubrir` sin decisión, unos pocos
    por pasada. Con la búsqueda apagada, solo lo que la persona ya confirmó."""
    from . import motores_seguimiento, novedades
    estado = leer()
    seguidos = motores_seguimiento.seguidos()
    curados = novedades._repos_gestionados() - set(seguidos)
    pins = confianza()
    candidatos = confirmados(estado["motores"])
    if estado["automatica"]:
        candidatos += [pin["repo"] for pin in pins.values()] + [m["origen"]["repo"] for _, m in seguidos.values()]
        candidatos += [n["repo"] for n in (novedades.leer_cache_motores() if novedades_cache is None
                                           else novedades_cache)
                       if n.get("categoria") == "motor_texto" and not n.get("archivado")
                       and n.get("licencia") in LICENCIAS and int(n.get("estrellas") or 0) >= MIN_ESTRELLAS
                       and isinstance(n.get("repo"), str)]
    hechos, vistos = [], set()
    for repo in candidatos:
        if not RE_REPO.fullmatch(repo) or repo.lower() in curados | vistos:
            continue
        vistos.add(repo.lower())
        ident = seguidos[repo.lower()][0] if repo.lower() in seguidos else identificador(repo)
        ficha = estado["motores"].get(ident) or {}
        situacion = ficha.get("estado")
        if (situacion in ("retirado", "cuarentena")
                or (situacion == "integrado" and not _pendiente_del_catalogo(pins.get(repo.lower()), ficha))
                or (situacion in ("no_compatible", "propuesto") and not confirmado(ficha)
                    and repo.lower() not in pins and util.reciente(ficha.get("fecha"), REEVALUAR_S))):
            continue
        hechos.append(integrar(repo, **dobles))
        if len(hechos) >= MAX_POR_PASADA:
            break
    return hechos
