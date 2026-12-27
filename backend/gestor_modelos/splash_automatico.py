"""Splash siempre al día: la última versión estable se instala y es la que se usa, sola.

Splash es uno de los motores principales del Mac y nada automático lo retiene: ni una incidencia abierta, ni un aviso, ni
un veto guardado, ni una prueba que todavía no se ha podido hacer. Solo lo paran una fijación que haya puesto ella, que lo
haya desinstalado o que use una versión suya.

- La versión nueva se descarga, se comprueba su huella y pasa a ser `actual`; la que había queda en `anterior`.
- Un servidor en marcha no se corta: sigue con la suya hasta que nadie lo use (`modelos-vigilante` lo recarga entonces) y
  el siguiente encendido ya va con la nueva.
- Si la nueva no arranca o no contesta con un modelo de la persona, Brida vuelve a la que funcionaba, lo dice en Motores y
  lo intenta otra vez en la pasada siguiente. El gestor hace lo mismo cuando falla al encender un modelo.

Lo ejecuta `splash-actualizar`, que lanza el vigilante. Sin secretos ni `launchctl print`.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import shutil
import subprocess
import tarfile
import time

from gestor_modelos import humo_fixtures, rutas, util

H = os.path.expanduser("~")
MOTOR = "splash"
REPO = "incoai/splash"
RAIZ = f"{rutas.RUNTIMES_DEDICADOS}/splash"
DIR = rutas.ESTADO
GITHUB_CACHE = f"{DIR}/splash-github.json"
AUDIT = f"{DIR}/splash-decisiones.jsonl"
LOG = rutas.LOG_SPLASH

CADENCIA_S = 6 * 3600   # cada cuánto se mira si hay versión nueva y se reintenta la que falló
ENTRE_INTENTOS_S = 900   # si una pasada no llega a terminar, por ejemplo sin conexión
INTENTO = f"{DIR}/splash-intento.json"
SIN_CONTESTAR = f"{DIR}/splash-sin-contestar.json"   # modelo → la versión con la que no contestó y cuándo
SMOKE_FIXTURE_ID = "splash-735"
SMOKE_FIXTURES = os.path.join(os.path.dirname(__file__), "fixtures_prueba")
# Un gestor de una Brida anterior que siga en marcha solo enciende las versiones anotadas aquí.
PERMITIDAS_ANTES = f"{RAIZ}/.corregidas.json"


# ── utilidades de estado (sin secretos; solo rutas y decisiones) ────────────────────────────────────────────


def log(msg: str) -> None:
    linea = f"[{time.strftime('%F %T')}] {msg}"
    print(linea, flush=True)
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(linea + "\n")
    except OSError:
        pass


def leer(ruta: str, defecto):
    try:
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return defecto


def guardar(ruta: str, datos) -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    tmp = ruta + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=1)
    os.replace(tmp, ruta)


def audit(evento: str, **campos) -> None:
    """Registro append-only de decisiones; nunca contiene credenciales ni entorno."""
    try:
        os.makedirs(os.path.dirname(AUDIT), exist_ok=True)
        with open(AUDIT, "a", encoding="utf-8") as f:
            f.write(
                json.dumps(
                    {"fecha": time.strftime("%F %T"), "evento": evento, **campos},
                    ensure_ascii=False,
                )
                + "\n"
            )
    except OSError:
        pass


# ── versiones publicadas e instaladas ─────────────────────────────────────────────────────────────────────


def numeros(v: str) -> tuple:
    return tuple(int(x) for x in re.findall(r"\d+", v))


def estables(rels: list[dict]) -> list[dict]:
    """Solo releases estables con tag numérico, de la más nueva a la más vieja."""
    out = []
    for r in rels or []:
        tag = str(r.get("tag_name") or "")
        if (
            r.get("draft")
            or r.get("prerelease")
            or not re.fullmatch(r"[0-9][0-9.]*", tag)
            or ".." in tag
        ):
            continue
        out.append(r)
    return sorted(
        out,
        key=lambda r: (numeros(r["tag_name"]), r.get("published_at") or ""),
        reverse=True,
    )


def enlace(cual: str) -> str | None:
    ruta = f"{RAIZ}/{cual}"
    return os.readlink(ruta) if os.path.islink(ruta) else None


def apuntar(cual: str, carpeta: str) -> None:
    tmp = f"{RAIZ}/.{cual}.tmp"
    if os.path.lexists(tmp):
        os.unlink(tmp)
    os.symlink(carpeta, tmp)
    os.replace(tmp, f"{RAIZ}/{cual}")


def instaladas() -> list[str]:
    try:
        return sorted(
            (
                d
                for d in os.listdir(RAIZ)
                if re.fullmatch(r"[0-9.]+", d)
                and os.path.isfile(f"{RAIZ}/{d}/ORIGEN.txt")
            ),
            key=numeros,
        )
    except OSError:
        return []


def descargar_sin_ejecutar(version: str, asset: dict) -> bool:
    """Tarball oficial → sha256 del `digest` de GitHub → desempaquetado con filtro «data», sin ejecutar nada."""
    from gestor_modelos import motores

    destino, etapa = f"{RAIZ}/{version}", f"{RAIZ}/.etapa-{version}"
    shutil.rmtree(etapa, ignore_errors=True)
    os.makedirs(etapa)
    try:
        archivo = f"{etapa}/{asset['name']}"
        motores._descargar(
            asset["browser_download_url"],
            archivo,
            asset["digest"][7:].lower(),
            int(asset["size"]),
        )
        with tarfile.open(archivo) as t:
            t.extractall(etapa, filter="data")
        os.unlink(archivo)
        dentro = [d for d in os.listdir(etapa) if os.path.isdir(f"{etapa}/{d}")]
        if len(dentro) != 1 or not os.path.isfile(
            f"{etapa}/{dentro[0]}/install/launcher.py"
        ):
            raise RuntimeError(
                f"el paquete no tiene la estructura esperada ({dentro[:3]})"
            )
        os.rename(f"{etapa}/{dentro[0]}", f"{etapa}/splash")
        with open(f"{etapa}/ORIGEN.txt", "w", encoding="utf-8") as f:
            f.write(
                f"Splash {version} ({REPO}), asset {asset['name']} sha256 {asset['digest'][7:]} (digest de la API "
                f"de GitHub). Descargado el {time.strftime('%F')}.\n"
            )
        os.replace(etapa, destino)
        return True
    except Exception as e:  # noqa: BLE001
        log(f"⛔ {version}: no la dejo instalada ({e})")
        return False
    finally:
        shutil.rmtree(etapa, ignore_errors=True)


def asset_macos(rel: dict):
    return next(
        (
            a
            for a in rel.get("assets") or []
            if re.fullmatch(
                r"splash-[0-9.]+-arm64-macos26\.tar\.gz", str(a.get("name") or "")
            )
            and str(a.get("digest") or "").startswith("sha256:")
        ),
        None,
    )


def api(ruta: str, abrir=None):
    from . import cliente_github
    return cliente_github.obtener(f"https://api.github.com/{ruta}", abrir=abrir, plazo=30)


def publicadas(consultar=None, ahora: float | None = None, forzar: bool = False) -> list[dict]:
    """Las versiones estables, de la más nueva a la más vieja. Entre consultas a GitHub vale lo guardado."""
    ahora = time.time() if ahora is None else ahora
    previo = leer(GITHUB_CACHE, {})
    if forzar or previo.get("releases") is None or not util.reciente(previo.get("comprobado"), CADENCIA_S, ahora):
        campos = ("tag_name", "published_at", "draft", "prerelease", "assets")
        previo = {"comprobado": ahora, "releases": [
            {k: r.get(k) for k in campos} for r in (consultar or api)(f"repos/{REPO}/releases?per_page=10")]}
        guardar(GITHUB_CACHE, previo)
    return estables(previo["releases"])


# ── comprobar una versión ─────────────────────────────────────────────────────────────────────────────────


def python_de(version: str) -> str:
    return f"{RAIZ}/{version}/splash/python/bin/python3"


def comprobar_humo(version: str) -> tuple[bool | None, str]:
    """¿Arranca en este Mac? Ejecuta su `model-check` con un GGUF pequeño, sin cargar ningún modelo. `None` si no se ha
    podido comprobar, que no dice nada de la versión."""
    binario = f"{RAIZ}/{version}/splash/engine/splash"
    if not os.path.isfile(binario) or rutas.permiso_ruta(binario, os.X_OK, archivo=True) != rutas.SI:
        return False, "falta el ejecutable Splash de la versión"
    try:
        fixture = humo_fixtures.cargar(SMOKE_FIXTURE_ID, raiz=SMOKE_FIXTURES)
    except (humo_fixtures.FixtureAusente, humo_fixtures.FixtureInvalida) as error:
        return None, f"fixture de model-check inválida: {error}"
    config = fixture.ruta_archivo("config")
    if config is None:
        return None, "el manifiesto de model-check no declara el archivo config"
    try:
        resultado = subprocess.run(
            [binario, "model-check", "gguf", "none", config, fixture.ruta_modelo()],
            capture_output=True,
            text=True,
            timeout=180,
            stdin=subprocess.DEVNULL,
            cwd=RAIZ,
            env={
                "HOME": H,
                "TMPDIR": DIR,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            },
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return None, f"model-check no pudo terminar ({type(error).__name__})"
    if resultado.returncode != 0:
        return False, f"model-check devolvió {resultado.returncode}"
    return True, "model-check confirmó el GGUF pequeño"


def probar(version: str, anterior: str) -> tuple[str, str]:
    """(«ok» | «fallo» | «aplazada», motivo) de una versión que va a sustituir a `anterior`: si arranca y si contesta con
    los modelos de la persona, con su contexto y con imágenes, en otro puerto y sin tocar lo que está en marcha."""
    from . import paridad_motores
    bien, motivo = comprobar_humo(version)
    if not bien:
        return "aplazada" if bien is None else "fallo", motivo
    return paridad_motores.responde(MOTOR, python_de(version), python_de(anterior))


# ── la pasada ─────────────────────────────────────────────────────────────────────────────────────────────


def usar(version: str) -> None:
    """Pasa a ser la activa. Los servidores en marcha siguen con la suya."""
    vieja = enlace("actual")
    if vieja and vieja != version:
        apuntar("anterior", vieja)
    guardar(PERMITIDAS_ANTES, sorted({*instaladas(), version}, key=numeros))
    apuntar("actual", version)
    audit("activada", version=version, antes=vieja)


def texto_vuelta(mala: str, buena: str, motivo: str) -> str:
    """Lo que se anota cuando la nueva falla; `motores_situacion` lo cuenta en la ficha."""
    return f"vuelta de {mala} a {buena}: {motivo}"[:300]


def _fallo_guardado() -> str | None:
    """La versión que falló la última vez que se intentó."""
    from . import motores_prueba
    return motores_prueba._fallo(MOTOR).get("version")


def _anotar_fallo(version: str | None, motivo: str = "") -> None:
    from . import motores_prueba
    motores_prueba.anotar_estado(MOTOR, fallo={"version": version, "en": int(time.time()), "motivo": motivo} if version else None)


def pendiente(resultado: str) -> bool:
    """¿Lo que devolvió `ciclo` es que la nueva espera a poder probarse?"""
    return " lista, pendiente de prueba (" in resultado


def anotar_vuelta(mala: str, buena: str, motivo: str) -> None:
    """Brida ha vuelto a la anterior porque la activa no funcionó con un modelo de la persona."""
    from . import motores_prueba
    motores_prueba.anotar_estado(MOTOR, instalada=buena, resultado=texto_vuelta(mala, buena, motivo),
                                 fallo={"version": mala, "en": int(time.time()), "motivo": motivo})
    audit("vuelta", version=mala, sigue=buena, motivo=motivo)


def recuperar(motor: str | None, encender, motivo: str = "no arrancó al encender un modelo") -> bool:
    """El servicio de un modelo no funciona con la versión activa: se intenta con la anterior. Si con ella sí, se queda y
    la ficha lo dice; si tampoco, no es culpa de la versión y todo sigue como estaba. `encender` lo reinicia y dice si
    funciona. Su gemelo es `motores::siempre_ultima::recuperar`."""
    from . import procedencia
    mala, buena = enlace("actual"), enlace("anterior")
    if motor != MOTOR or not mala or buena in (None, mala) or buena not in instaladas() or procedencia.es_suya(RAIZ):
        return False
    log(f"{mala} {motivo}; lo intento con {buena}")
    apuntar("actual", buena)
    if encender():
        anotar_vuelta(mala, buena, motivo)
        return True
    apuntar("actual", mala)
    return False


def ciclo(forzar: bool = False, ahora: float | None = None, consultar=None, *, pedido: bool = False) -> str:
    """Una pasada: pone la última estable. Devuelve lo que se anota en el estado del motor. Con `pedido` la persona quiere
    la versión de Brida aunque ahora use una suya o no se pueda probar todavía."""
    from . import procedencia
    from .almacenamiento_config import inaccesible

    if inaccesible(os.path.dirname(RAIZ)):
        return "su almacenamiento no responde"
    if not pedido and (motivo := procedencia.motivo(MOTOR, RAIZ, "Splash")):
        return motivo
    ultima = next(iter(publicadas(consultar, ahora, forzar)), None)
    if ultima is None:
        return "no hay ninguna versión estable publicada"
    version, actual = ultima["tag_name"], enlace("actual")
    if version not in instaladas():
        asset = asset_macos(ultima)
        if not asset or not descargar_sin_ejecutar(version, asset):
            return f"no pude instalar {version}"
        log(f"Splash {version} descargado y verificado")
    with contextlib.suppress(FileNotFoundError):
        os.unlink(f"{RAIZ}/.bloqueo.json")   # de cuando Brida lo retenía
    if actual == version:
        return f"al día: {version}"
    if actual and actual in instaladas():
        resultado, motivo = probar(version, actual)
        # Una que ya falló aquí no se vuelve a poner sin probarla: dejaría a la persona sin modelo en cada pasada.
        if resultado == "aplazada" and _fallo_guardado() == version and not pedido:   # no poder probarla ahora no es que falle otra vez
            log(f"{version} lista; su prueba espera ({motivo}) y sigue {actual}")
            return f"{version} lista, pendiente de prueba ({motivo})"[:300]
        if resultado == "fallo":
            _anotar_fallo(version, motivo)
            audit("vuelta", version=version, sigue=actual, motivo=motivo)
            log(f"{version} no funciona; sigue {actual}: {motivo}")
            return texto_vuelta(version, actual, motivo)
    usar(version)
    _anotar_fallo(None)
    log(f"{version} activa")
    return f"actualizado de {actual} a {version}" if actual else f"al día: {version}"


def reinstalar() -> None:
    """La persona vuelve a instalar Splash, o pasa de su versión a la de Brida."""
    from . import motores
    resultado = ciclo(forzar=True, pedido=True)
    if not enlace("actual"):
        raise motores.SinMotor(resultado)


def quizas_actualizar(*, por_recargar: bool = False, ahora: float | None = None, lanzar=None) -> bool:
    """Lanza la pasada en segundo plano si toca, esté o no ocupado el Mac: no corta ninguna respuesta. También instala
    Splash en un Mac nuevo. Solo la frena lo que haya decidido la persona. `por_recargar`: un modelo que nadie usa sigue
    con otra versión, así que toca ya."""
    from . import actualizaciones_elemento as ae, mantenedores, motores, motores_desinstalados, motores_prueba, procedencia
    ahora = time.time() if ahora is None else ahora
    ficha = motores.registro().get(MOTOR) or {}
    politica = lambda elemento, cat: ae._politica_de(ae._leer(), elemento, cat)  # noqa: E731
    # Lo que anotó una Brida que lo retenía no cuenta como mirado; lo que espera a poder probarse, tampoco.
    anotado = str(mantenedores._anotado(MOTOR).get("resultado") or "")
    por_probar = pendiente(anotado)
    retenido = por_probar or anotado.startswith(("bloqueado", "se conserva"))
    if util.reciente(leer(INTENTO, {}).get("en"), ENTRE_INTENTOS_S, ahora):
        return False
    if (not retenido and not por_recargar and util.reciente(mantenedores.mirado(MOTOR, mantenedores.MOTORES[MOTOR].orden), CADENCIA_S, ahora)
            or motores_desinstalados.ilegible() or mantenedores._freno(MOTOR, ficha, politica)
            or not motores.cumple_requisitos(ficha) or procedencia.es_suya(RAIZ)):
        return False
    guardar(INTENTO, {"en": ahora})
    if por_probar and not motores_prueba.nadie_trabajando()[0]:   # sigue sin poder probarse: ni se lanza
        return False
    (lanzar or subprocess.Popen)(
        [rutas.orden_propia("splash-actualizar")], start_new_session=True, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=rutas.cwd_seguro())
    return True


def _funciona(ident: str, spec: dict, desde: float) -> bool:
    """Espera a que el servicio de `ident` atienda y comprueba que contesta y, si ve imágenes, que las sigue viendo."""
    from . import carga, convivencia, prueba_vision, registro_puertos
    arranque = registro_puertos.Arranque(spec["servicio"])
    for _ in range(int(spec.get("espera_s") or 240)):
        estado = carga._activo(ident)
        if estado["salud"]:
            break
        if arranque.cerrado() or convivencia.espera_desde(ident, desde):
            return False
        time.sleep(1)
    else:
        return False
    if not carga._responder(ident, estado["puerto"])["responde"]:
        return False
    return not spec.get("vision") or prueba_vision.medir(
        f"http://127.0.0.1:{estado['puerto']}/v1/chat/completions", ident, spec,
        escenas=prueba_vision.ESCENAS[:1])["estado"] != prueba_vision.NO_APTO


def recargar() -> list[str]:
    """Los modelos con servicio propio que siguen con otra versión y que nadie usa pasan a la activa. Se comprueba que
    contestan de verdad y, si no, Brida vuelve a la que funcionaba. Devuelve los que ha recargado."""
    from . import carga, convivencia, estado, procesos, servicio_launchd
    hechos, sin_contestar = [], leer(SIN_CONTESTAR, {})
    for ident, spec in estado.catalogo().items():
        if spec.get("motor") != MOTOR or not spec.get("propio"):
            continue
        # Si no contestó con ninguna de las dos, repetirlo en cada pasada solo le quitaría el modelo a la persona.
        fallo = sin_contestar.get(ident) or {}
        if fallo.get("version") == enlace("actual") and util.reciente(fallo.get("en"), CADENCIA_S, time.time()):
            continue
        activo = carga._activo(ident)
        if (not activo["salud"] or not any(con_otra_version(procesos.orden_de(p)) for p in procesos.oyentes(activo["puerto"]))
                or carga.contestando(ident, activo) or procesos.con_clientes(activo["puerto"])):
            continue

        def encender(ident=ident, spec=spec) -> bool:
            desde = time.time()
            return servicio_launchd.encender(spec["servicio"], reiniciar=True, plazo=30)[0] == 0 \
                and _funciona(ident, spec, desde)

        try:
            with rutas.cerrojo_servicio(spec["servicio"], plazo=rutas.CERROJO_ARRANQUE_S):
                desde = time.time()
                # Sin sitio no es que no funcione: el siguiente encendido lo volverá a intentar.
                if not encender() and not convivencia.espera_desde(ident, desde):
                    version = enlace("actual")
                    if not recuperar(MOTOR, encender, "no contestó con un modelo de la persona"):
                        guardar(SIN_CONTESTAR, {**sin_contestar, ident: {"version": version, "en": time.time()}})
        except rutas.ServicioEnCurso:
            continue
        hechos.append(ident)
        log(f"{ident}: recargado con Splash {enlace('actual')}")
    return hechos


def con_otra_version(orden: str) -> bool:
    """¿Esta orden en marcha es de un Splash que ya no es el activo?"""
    raiz, activa = re.escape(os.path.realpath(RAIZ)), enlace("actual")
    en_marcha = re.search(rf"{raiz}/([0-9][0-9.]*)/splash/", orden)
    return bool(activa and en_marcha and en_marcha[1] != activa)
