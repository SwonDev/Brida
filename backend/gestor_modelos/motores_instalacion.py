"""Instalación y reinstalación de motores: etapas, adopción de instalaciones legadas, reprueba y limpieza.

La instalación por etapas está adaptada de atomic-chat-core (`src/engine-builds/install.ts:57-159`, MIT).
"""

from __future__ import annotations

import os
import platform
import re
import shutil
import subprocess
import time

from . import idioma, rutas, util
from . import decisiones_motores, motores_desinstalados, procedencia
from .tabla_procesos import salida_ps

from .motores_registro import (
    Aplazada,
    COMMIT,
    Desinstalado,
    ENTORNO_PYTHON,
    FaltanHerramientasApple,
    INSTALADOS,
    NOMBRE_SEGURO,
    PruebaNoSuperada,
    SinMotor,
    _clave_version,
    _estable_o_compilacion,
    _nombre_seguro,
    _sin_v,
    _versiones_propias,
    registro,
    resolver,
    se_compila,
)
from .motores_destino import _exigir_destino, _no_responde_enlace, carpeta
from .motores_vetos import (
    _anotar_malo,
    _asegurar_vetos,
    _rehabilitar,
    _vetada,
    _veto_alcanza,
    _veto_cve,
    bloqueo_vigente,
    candado_vetos,
    restaurar_pin,
    revertir_pin,
    versiones_malas,
    veto_vigente,
    vetos,
)
from .motores_mantenimiento import _canal_movil, congelada, version_verificada
from .motores_versiones import ultima_version, version_exacta
from .motores_entorno import _verificar_atestacion_github, entorno_instalacion, fase_motor
from .motores_construccion import (
    _comprobar_avisos_lock,
    _descargar,
    _extraer_paquete,
    _instalar_entorno,
    _instalar_nativo_release,
    _instalar_servidor,
)
from .motores_estado import (
    _activar,
    _foto_enlaces,
    _huella_destino,
    _meta_propio,
    _restaurar_enlaces,
    binario_instalado,
    instalado,
)


def reprobar_version(ident: str, version: str, probar, *, info: dict | None = None, al_progreso=None) -> dict:
    """Reprueba en staging una versión vetada (instalación completa y humo real). Si pasa, se activa y el veto se retira
    con su auditoría; si falla, la versión sigue mala y la instalada no se toca. `probar(binario)` es el humo."""
    version = str(version or "")
    info = dict(info or version_exacta(ident, version))
    if _sin_v(info.get("version")) != _sin_v(version):
        raise SinMotor(f"la reprueba de {ident} {version} resolvió otra versión ({info.get('version')}); no se hace")
    cve = _veto_cve(ident, info["version"])
    if cve:
        raise SinMotor(f"{ident} {version}: vetada por seguridad ({cve.get('motivo') or 'CVE'}); no se reprueba")
    m = registro().get(resolver(ident)) or {}
    # El destino se valida antes de tocar nada suyo; un montaje colgado o en red no se sondea ni se prueba.
    _exigir_destino(ident, "no se reprueba allí")
    instalada = os.path.join(carpeta(ident), info["version"], m.get("binario") or "")
    if info["version"] in _versiones_propias(ident) and os.path.isfile(instalada):
        # La versión ya está en disco (era propia): no hay artefacto nuevo que preparar; se repite el humo completo
        # sobre su binario y, solo si pasa, se retira el veto. El veto solo se retira si el destino que se probó
        # sigue siendo el mismo cuando se va a retirar; si cambió, el humo no vale para este destino.
        huella = _huella_destino(ident, info["version"])
        estado, detalle = probar(instalada)
        if estado == "aplazada":
            raise Aplazada(f"{m.get('nombre', ident)} {version}: prueba aplazada ({detalle})")
        if estado != "ok":
            _anotar_malo(ident, info["version"], f"la reprueba falló: {detalle}")
            raise SinMotor(f"{m.get('nombre', ident)} {version}: la reprueba no pasó ({detalle})")
        with candado_vetos():
            # El veto de seguridad se vuelve a mirar bajo el mismo cerrojo, sin ventana: si otro proceso lo puso
            # mientras duraba el humo, no se retira nada y la versión no se rehabilita.
            if _veto_cve(ident, info["version"]):
                raise SinMotor(f"{ident} {version}: vetada por seguridad mientras se reprueba; no se rehabilita")
            if _huella_destino(ident, info["version"]) != huella:
                raise SinMotor(f"{ident} {version}: el destino cambió mientras se repruebaba; no se rehabilita")
            _rehabilitar(ident, info["version"], "reprobada: el humo pasó", True, candado=False)
        return {"version": info["version"], "ruta": instalada, "detalle": detalle, "rehabilitada": True}
    resultado = instalar(ident, probar, info, al_progreso=al_progreso, marcar_mala=True)
    return {**resultado, "rehabilitada": info["version"] not in versiones_malas(ident)}


def exigir_pin_release(m: dict, info: dict) -> None:
    """Exige identidad fijada por versión para assets nativos; el sidecar de la release no es una raíz de confianza."""
    origen = m.get("origen") or {}
    version = _sin_v(info.get("version"))
    if not version:
        raise SinMotor(f"{m.get('nombre', '')}: la release no declara versión; no se instala")
    commit_fijado = (origen.get("commit_fijado") or {}).get(version)
    fijada = (origen.get("sha256_fijado") or {}).get(version)
    nativo = origen.get("binario_release") or {}
    digest_nativo = (nativo.get("sha256_fijado") or {}).get(version)
    if nativo:
        if not isinstance(commit_fijado, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", commit_fijado):
            raise SinMotor(
                f"{m.get('nombre', '')} {info.get('version')}: el registro no fija el commit de esta release; no se instala"
            )
        if not isinstance(digest_nativo, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest_nativo):
            raise SinMotor(
                f"{m.get('nombre', '')} {info.get('version')}: el registro no fija el SHA-256 del binario nativo; no se instala"
            )
    if commit_fijado and str(info.get("commit") or "").lower() != str(commit_fijado).lower():
        raise SinMotor(
            f"{m.get('nombre', '')} {info.get('version')}: el commit de la release no coincide con el fijado en el "
            "registro; no se instala"
        )
    if fijada and str(info.get("sha256") or "").lower() != str(fijada).lower():
        raise SinMotor(
            f"{m.get('nombre', '')} {info.get('version')}: el SHA-256 publicado no coincide con el fijado en el "
            "registro; no se instala"
        )
    observado_nativo = info.get("nativo_sha256")
    if digest_nativo and observado_nativo and str(observado_nativo).lower() != str(digest_nativo).lower():
        raise SinMotor(
            f"{m.get('nombre', '')} {info.get('version')}: el SHA-256 del binario nativo no coincide con el fijado "
            "en el registro; no se instala"
        )


def exigir_herramientas_apple(m: dict) -> None:
    if (m.get("requiere") or {}).get("herramientas_apple") and not rutas.herramientas_desarrollo():
        raise FaltanHerramientasApple(m.get("nombre", ""))


def _exigir_requisitos(m: dict) -> None:
    requiere = m.get("requiere") or {}
    minimo, arquitectura = requiere.get("macos"), requiere.get("arquitectura")
    if arquitectura and platform.machine() != arquitectura:
        raise SinMotor(f"{m.get('nombre', '')} solo funciona en Apple Silicon ({arquitectura})")
    if minimo and _clave_version(platform.mac_ver()[0])[:4] < _clave_version(minimo)[:4]:
        raise SinMotor(f"{m.get('nombre', '')} requiere macOS {minimo} o posterior")
    exigir_herramientas_apple(m)


def cumple_requisitos(m: dict) -> bool:
    try:
        _exigir_requisitos(m)
    except SinMotor:
        return False
    return True


def _exigir_firma(m: dict, ejecutable: str) -> None:
    """Con `origen.equipo`, el binario descargado tiene que llevar una firma Developer ID íntegra de ese equipo.
    Se comprueba ANTES de ejecutarlo por primera vez."""
    equipo = (m.get("origen") or {}).get("equipo")
    if not equipo:
        return
    requisito = f'anchor apple generic and certificate leaf[subject.OU] = "{equipo}"'
    r = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", f"-R={requisito}", ejecutable],
                       capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise SinMotor(f"{m.get('nombre', '')}: la firma del binario no es del equipo {equipo}; no se ejecuta")


def _ayuda(m: dict, etapa: str, ejecutable: str) -> None:
    """`--help` responde. En los entornos Python la orden puede ser una lista (`main.py --help`), relativa a la etapa."""
    orig = m.get("origen") or {}
    ayuda = orig.get("ayuda", "--help")
    args = [os.path.join(etapa, a) if a.endswith(".py") else a for a in ayuda] if isinstance(ayuda, list) else [ayuda]
    env = entorno_instalacion() if orig.get("tipo") in ENTORNO_PYTHON or orig.get("formato") == "rueda" else None
    orden = [ejecutable, *args]
    if m.get("humo") == "uzu":  # también `--help` va encerrado: sin ello uzu escribe en el HOME real
        from . import lanzador_uzu

        orden = lanzador_uzu.encerrado(lanzador_uzu.entorno_servidor(), orden)
    r = subprocess.run(orden, capture_output=True, text=True, timeout=300, env=env, cwd=etapa)
    if orig.get("espera_ayuda", "") not in (r.stdout + r.stderr):
        raise SinMotor(f"{m['binario']} no arranca ({(r.stderr or r.stdout).strip()[-200:]})")


def _exigir_congelada(ident: str, m: dict, info: dict) -> None:
    """Hace cumplir `origen.congelada` en el límite de instalación: aunque el llamador pase una versión explícita, un
    motor congelado solo admite su release fijada (reinstalar la misma). Una congelada sin motivo documentado falla
    cerrada, y una congelada sin `version_fijada` no deja avanzar el canal. Se comprueba antes de tocar el disco,
    así que un rechazo no deja carpetas, enlaces ni estado."""
    origen = m.get("origen") or {}
    nombre = m.get("nombre", ident)
    motivo = congelada(origen)
    if motivo is None:
        return
    valor = origen.get("version_fijada")
    if not isinstance(valor, str) or not valor.strip():
        raise SinMotor(f"{nombre} declara origen.congelada pero no tiene version_fijada; no se instala ni se avanza")
    fijada = _sin_v(valor)
    if _sin_v(info.get("version")) != fijada:
        raise SinMotor(
            f"{nombre} está congelado en {fijada} ({motivo}); "
            f"no se instala {info.get('version')}. Para moverlo hay que retirar origen.congelada del registro"
        )


def instalar(ident: str, probar, version: dict | None = None, al_progreso=None, marcar_mala: bool = False,
             veto_aceptado: dict | None = None, rehacer: bool = False, pedido: bool = False) -> dict:
    """Instala (o actualiza) un motor de gestión «registro». `probar(ruta_binario) -> (estado, detalle)` hace la
    prueba real; solo con «ok» se activa. Devuelve {version, ruta, detalle}. Lanza SinMotor si no procede y
    Aplazada si la prueba no se pudo hacer ahora. Con `marcar_mala` (actualizador: el modelo de la prueba ya
    funcionaba con la versión instalada) un fallo deja la versión anotada como mala; en una primera instalación
    no, porque el fallo puede ser del modelo y no del motor.

    `veto_aceptado` es el veto (`veto_vigente`) que la persona aceptó: la versión se instala aunque lo tenga o aunque
    su prueba falle, y la decisión queda guardada. Una versión ya decidida se reinstala sin volver a preguntar.

    Con `rehacer` la versión que ya está se vuelve a instalar entera (le falta una dependencia); la carpeta averiada
    solo se retira cuando la nueva pasa la prueba.

    `pedido` dice que lo pide la persona. Sin él, un motor que ella desinstaló no se instala."""
    m = registro().get(ident)
    if not m or m.get("gestion") != "registro":
        raise SinMotor(f"«{ident}» no se instala desde el registro")
    if not pedido:
        exigir_no_desinstalado(ident, m)
    _exigir_requisitos(m)
    bloqueo = bloqueo_vigente(ident, m)
    bloqueado = SinMotor(f"{m.get('nombre', ident)} está bloqueado hasta que el fabricante corrija "
                         f"{(bloqueo or {}).get('issue', 'su fallo')}")
    if bloqueo and not (veto_aceptado or decisiones_motores.de(ident)):
        raise bloqueado   # sin nada decidido no hace falta consultar la red para saberlo
    info = version or ultima_version(ident)
    if not veto_aceptado and veto_vigente(ident, info["version"]):
        veto_aceptado = decisiones_motores.vigente(ident, info["version"])
    if bloqueo and not veto_aceptado:
        raise bloqueado
    _exigir_congelada(ident, m, info)
    exigir_pin_release(m, info)
    _nombre_seguro(info["version"], "nombre de versión")
    _nombre_seguro(info["asset"], "nombre de archivo")
    base = carpeta(ident)
    # El destino se valida antes de tocar nada suyo (isfile/lexists/realpath incluidos).
    _exigir_destino(ident, "los runtimes dedicados solo se instalan allí; no se instala en ~")
    if not pedido and (motivo := procedencia.motivo(ident, base, m.get("nombre"), propias=_versiones_propias(ident))):
        raise SinMotor(motivo)
    final = os.path.join(base, info["version"])
    cve = None if veto_aceptado else _veto_cve(ident, info["version"])
    if cve:
        # Un veto de seguridad no se levanta con un humo (no demuestra la mitigación); solo una versión nueva.
        raise SinMotor(
            f"{m.get('nombre', ident)} {info['version']} está vetada por seguridad "
            f"({cve.get('motivo') or 'CVE'}); actualiza el motor, no se reinstala esta versión"
        )
    propia = info["version"] in _versiones_propias(ident)
    if propia and not rehacer and os.path.isfile(binario_instalado(ident, m, final)):
        # Ya instalada y verificada antes por este registro (una carpeta que no instaló él no cuenta). Si está
        # vetada, no se vuelve a enlazar sin humo: se prueba y solo entonces se rehabilita con auditoría.
        if veto_aceptado:
            ruta = binario_instalado(ident, m, final)
            huella = _huella_destino(ident, info["version"])
            paso, detalle = _probar_aceptada(ident, m, info, probar, ruta)
            _activar(ident, info["version"], huella=huella, aceptado=veto_aceptado)
            if paso:
                _retirar_veto_superado(ident, info["version"])
            return {"version": info["version"], "ruta": ruta, "detalle": detalle}
        if _vetada(info["version"], versiones_malas(ident), ident):
            ruta = binario_instalado(ident, m, final)
            veto_previo = _meta_propio(ident, info["version"])
            huella = _huella_destino(ident, info["version"])  # la identidad resuelta, antes del humo
            estado, detalle = probar(ruta)
            if estado == "aplazada":
                raise Aplazada(f"{m['nombre']} {info['version']}: prueba aplazada ({detalle})")
            if estado != "ok":
                _anotar_malo(ident, info["version"], f"la reprueba falló: {detalle}")
                raise PruebaNoSuperada(f"{m['nombre']} {info['version']}: la prueba no pasó ({detalle})")
            with candado_vetos():
                # El orden importa y todo va bajo el mismo cerrojo. Primero se comprueba que el destino sigue siendo
                # el que pasó el humo y se activa; solo si la activación termina bien se retira el veto. Si algo
                # falla, el veto se conserva y el enlace se devuelve a como estaba: una versión vetada no queda
                # expuesta ni se rehabilita por una prueba que se hizo sobre otro destino. El veto de seguridad se
                # vuelve a mirar aquí: si apareció durante el humo, no se retira nada y no se enlaza.
                if _veto_cve(ident, info["version"]):
                    raise SinMotor(
                        f"{ident} {info['version']}: vetada por seguridad mientras se instalaba; "
                        "no se rehabilita ni se activa"
                    )
                foto = _foto_enlaces(ident)
                try:
                    _activar(ident, info["version"], huella=huella, veto_previo=veto_previo, candado=False)
                    _rehabilitar(ident, info["version"], "reprobada: el humo pasó", True, candado=False)
                except BaseException:
                    _restaurar_enlaces(ident, foto)
                    raise
            return {"version": info["version"], "ruta": ruta, "detalle": detalle, "rehabilitada": True}
        _activar(ident, info["version"])
        return {"version": info["version"], "ruta": binario_instalado(ident, m, os.path.join(base, "actual")),
                "detalle": "ya estaba"}
    if os.path.lexists(final) and not (propia and rehacer):
        activa = os.path.join(base, "actual")
        if os.path.islink(activa) and os.readlink(activa) == info["version"]:
            # La versión activa que dejó un actualizador legado se adopta tras verificarla; no se reinstala.
            adoptada = adoptar_legado(ident)
            if adoptada:
                return adoptada
        raise SinMotor(f"ya hay una carpeta «{info['version']}» en {base} que no instaló este registro; no la toco")
    with fase_motor(ident):
        os.makedirs(base, exist_ok=True)
        etapa = final + ".incoming"
        if os.path.isdir(etapa):
            shutil.rmtree(etapa)  # restos de un intento anterior: solo nuestra carpeta de etapa
        os.makedirs(etapa)
        return _instalar_en_etapa(ident, m, info, base, final, etapa, probar, al_progreso, marcar_mala, veto_aceptado)


def exigir_no_desinstalado(ident: str, m: dict | None = None) -> None:
    """Lanza `Desinstalado` si lo automático no debe instalar `ident`: la persona lo quitó o, con su lista ilegible,
    podría haberlo quitado."""
    m = m if m is not None else registro().get(ident) or {}
    if m.get("desinstalado") or (motores_desinstalados.ilegible() and not instalado(ident)):
        raise Desinstalado(ident, m.get("nombre"))


def _probar_aceptada(ident: str, m: dict, info: dict, probar, ejecutable: str) -> tuple[bool, str]:
    """La prueba de una versión que la persona decidió usar: informa, pero no impide activarla. Aplazarla sí la
    detiene, porque entonces no hay nada que contar todavía."""
    estado, detalle = probar(ejecutable)
    if estado == "aplazada":
        raise Aplazada(f"{m['nombre']} {info['version']}: prueba aplazada ({detalle})")
    if estado == "ok":
        return True, detalle
    return False, idioma.texto("motor_usado_sin_prueba", detalle=detalle)


def _retirar_veto_superado(ident: str, version: str) -> None:
    """Si lo que frenaba la versión era solo un fallo suyo y ahora la prueba pasa, el veto sobra. Un bloqueo, un
    aviso de seguridad o unos vetos ilegibles no se levantan con una prueba."""
    if (veto_vigente(ident, version) or {}).get("causa") in (None, "bloqueo", "cve", "ilegible"):
        return
    with candado_vetos():
        _rehabilitar(ident, version, "la prueba pasó al usarla por decisión de la persona", False, candado=False)


# Motores cuya instalación previa dejó un actualizador legado. Cada uno declara cómo verificar su CLI, sin descargar
# nada; la prueba de chat queda para la ventana del humo real.
VERIFICADOR_CLI = {"ollama": "verificar_cli_ollama"}


NOMBRE_VERSION = re.compile(r"v?[0-9]+(\.[0-9]+){1,3}")


ORIGEN_LEGADO = re.compile(r"asset oficial (?P<asset>[A-Za-z0-9._-]+) sha256 (?P<sha>[0-9a-f]{64})")


def _verificador_cli(ident: str):
    nombre = VERIFICADOR_CLI.get(ident)
    if not nombre:
        return None
    from . import humo_motores

    return getattr(humo_motores, nombre)


def _comprobar_legada(ident: str, m: dict, base: str, version: str, verificar) -> tuple[str, str, str]:
    """(sha256, url, detalle) de una versión que dejó un actualizador legado en `base`: carpeta real, CLI verificado y
    ORIGEN.txt del mismo repo y asset que el registro. Si no cumple, lanza SinMotor."""
    origen = m.get("origen") or {}
    final = os.path.join(base, version)
    if not NOMBRE_VERSION.fullmatch(version) or os.path.islink(final) or not os.path.isdir(final):
        raise SinMotor(f"{m.get('nombre', ident)} {version}: no es una carpeta de versión")
    estado, detalle = verificar(binario_instalado(ident, m, final), final)
    if estado != "ok":
        raise SinMotor(f"{m.get('nombre', ident)} {version}: no se adopta ({detalle})")
    try:
        with open(os.path.join(final, "ORIGEN.txt"), encoding="utf-8") as f:
            texto = f.read()
    except OSError as error:
        raise SinMotor(f"{m.get('nombre', ident)} {version}: falta ORIGEN.txt; no se adopta") from error
    repo = str(origen.get("repo") or "")
    datos = ORIGEN_LEGADO.search(texto)
    if (
        not datos
        or f"{version} ({repo})" not in texto
        or not re.fullmatch(str(origen.get("asset") or ""), datos["asset"])
    ):
        raise SinMotor(f"{m.get('nombre', ident)} {version}: ORIGEN.txt no coincide con el origen del registro")
    return datos["sha"], f"https://github.com/{repo}/releases/download/{version}/{datos['asset']}", detalle


def adoptar_legado(ident: str) -> dict | None:
    """Adopta la versión activa («actual») que dejó un actualizador legado en la carpeta de un motor de registro y que
    este registro no instaló, y también la anterior si cumple lo mismo (la vuelta atrás exige que la anterior sea
    propia). No descarga nada. Idempotente: si la activa ya es propia, devuelve None."""
    m = registro().get(ident) or {}
    verificar = _verificador_cli(ident)
    if m.get("desinstalado"):   # lo que quede de él se está borrando
        return None
    if m.get("gestion") != "registro" or verificar is None or (m.get("origen") or {}).get("tipo") != "github-release":
        return None
    # El destino se valida ANTES de tocar la carpeta. `islink`/`readlink` de `actual` hacen `lstat` sobre el
    # primer tramo, y con un montaje colgado eso bloquea el hilo: la sonda tri-estado va delante de todo.
    _exigir_destino(ident, "no adopto su árbol legado")
    base = carpeta(ident)
    if _no_responde_enlace(base):
        return None
    activa = os.path.join(base, "actual")
    if _no_responde_enlace(activa) or not os.path.islink(activa):
        return None
    version = os.readlink(activa)
    if not NOMBRE_VERSION.fullmatch(version) or version in _versiones_propias(ident):
        return None
    if _vetada(version, versiones_malas(ident), ident):
        raise SinMotor(f"{m.get('nombre', ident)} {version}: está vetada; no se adopta como instalación")
    sha, url, detalle = _comprobar_legada(ident, m, base, version, verificar)
    previas = []
    anterior = os.path.join(base, "anterior")
    if not _no_responde_enlace(anterior) and os.path.islink(anterior) and os.readlink(anterior) != version:
        try:
            _comprobar_legada(ident, m, base, os.readlink(anterior), verificar)
        except SinMotor:
            pass  # sin ella, la vuelta atrás responde «no disponible» en vez de adoptar a ciegas
        else:
            previas.append(os.readlink(anterior))
    inst = util.leer_json(INSTALADOS, {}) or {}
    previo = inst.get(ident) or {}
    propias = [v for v in previo.get("versiones") or [] if v not in (version, *previas)] + previas + [version]
    prueba = f"adoptada del actualizador legado: {detalle}; origen en ORIGEN.txt"
    inst[ident] = {
        **previo,
        "version": version,
        "sha256": sha,
        "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "origen": url,
        "prueba": prueba,
        "versiones": propias,
    }
    with candado_vetos():
        _asegurar_vetos()
        util.guardar_json(INSTALADOS, inst)
    return {"version": version, "ruta": binario_instalado(ident, m, os.path.join(base, "actual")), "detalle": prueba}


def adoptar_legados() -> list[str]:
    """Adopta las instalaciones legadas de los motores que lo necesiten. Lo llaman motores-registro-actualizar y el
    actualizador legado retirado; devuelve los avisos de la pasada."""
    avisos = []
    for ident in VERIFICADOR_CLI:
        try:
            adoptada = adoptar_legado(ident)
        except (SinMotor, OSError) as error:
            avisos.append(f"{ident}: no se adopta todavía ({error})")
            continue
        if adoptada:
            avisos.append(f"{ident} {adoptada['version']}: adoptada como instalación del registro")
    return avisos


def _instalar_en_etapa(ident, m, info, base, final, etapa, probar, al_progreso, marcar_mala,
                       veto_aceptado=None) -> dict:
    extra = {}
    hay_sana = instalado(ident)
    averiada = os.path.join(base, f".averiada-{info['version']}")
    # El veto que pueda aparecer mientras dura el humo se detecta comparando este estado con el de la
    # activación, que se hace en la misma sección crítica que la comprobación.
    veto_previo = None if veto_aceptado else _meta_propio(ident, info["version"])
    # La persona aceptó los avisos con los que se retuvo esta versión, no un veto: si ahora trae otros, no los ha visto.
    solo_avisos = bool(veto_aceptado and veto_aceptado.get("cves")) and veto_aceptado.get("causa") == "cve" and veto_vigente(ident, info["version"]) is None
    mirar_avisos = {"actualizar": hay_sana and (solo_avisos or not veto_aceptado)}
    if solo_avisos:
        mirar_avisos["aceptados"] = list(veto_aceptado.get("cves") or [])
    try:
        origen = m.get("origen") or {}
        if se_compila(origen):
            from . import motores_compilacion

            extra = motores_compilacion.instalar(m, info, etapa, al_progreso)
            ejecutable = os.path.join(etapa, m["binario"])
        elif origen.get("tipo") in ENTORNO_PYTHON or origen.get("formato") == "rueda":
            extra = _instalar_entorno(m, info, etapa, al_progreso)
            _comprobar_avisos_lock(m, info, base, etapa, extra, **mirar_avisos)
            binario_rel = m["binario"]
            nativo = origen.get("binario_release")
            if nativo:
                # ACE Music: el programa nativo vive en la release de la etiqueta, no en el lock de Python.
                extra.update(_instalar_nativo_release(m, info, etapa, nativo, al_progreso))
            ejecutable = os.path.join(etapa, binario_rel)
            if not os.path.isfile(ejecutable):
                raise SinMotor(f"el entorno no trae {binario_rel}")
        else:
            if al_progreso:
                al_progreso(f"descargando {m['nombre']} {info['version']}")
            paquete = os.path.join(etapa, info["asset"])
            _descargar(info["url"], paquete, info["sha256"], info["tam"])
            if origen.get("atestacion_github"):
                _verificar_atestacion_github(origen["repo"], paquete)
            _extraer_paquete(paquete, etapa)
            os.unlink(paquete)
            binario_rel = m["binario"]
            if m.get("descriptor"):
                from . import motores_descriptor

                motores_descriptor.preparar_binario(etapa, binario_rel)
            ejecutable = os.path.join(etapa, binario_rel)
            if not os.path.isfile(ejecutable):
                raise SinMotor(f"el paquete no trae {binario_rel}")
            os.chmod(ejecutable, os.stat(ejecutable).st_mode | 0o111)
            if origen.get("servidor"):
                extra = _instalar_servidor(m, info, etapa, al_progreso)
                _comprobar_avisos_lock(m, info, base, etapa, extra, **mirar_avisos)
        _exigir_firma(m, ejecutable)
        if not m.get("descriptor") and not se_compila(origen):  # esos solo se ejecutan en el recinto de su prueba
            _ayuda(m, etapa, ejecutable)
        if al_progreso:
            detalle_prueba = (
                "(arranque en loopback, sin modelo)"
                if m.get("humo") == "omlx"
                else "(arranque y nodos, sin modelo)"
                if m.get("humo")
                else "con un modelo real"
            )
            al_progreso(f"probando {m['nombre']} {detalle_prueba}")
        if veto_aceptado:
            paso, detalle = _probar_aceptada(ident, m, info, probar, ejecutable)
            estado = "ok"
        else:
            estado, detalle = probar(ejecutable)
        if estado == "aplazada":
            raise Aplazada(f"{m['nombre']} {info['version']}: prueba aplazada ({detalle})")
        if estado != "ok":
            if marcar_mala:
                # «rechazada» es un rechazo de paridad (la versión rinde menos), no un fallo de humo.
                causa = detalle if estado == "rechazada" else f"la prueba de humo falló: {detalle}"
                _anotar_malo(ident, info["version"], causa)
            _revertir_pin_si_toca(ident, m, info, detalle)
            raise PruebaNoSuperada(f"{m['nombre']} {info['version']}: la prueba no pasó ({detalle})")
        shutil.rmtree(averiada, ignore_errors=True)
        if os.path.lexists(final):   # solo al rehacerla: `instalar` no llega aquí con una carpeta que no sea suya
            os.replace(final, averiada)
        try:
            os.replace(etapa, final)
        except OSError:
            if os.path.isdir(averiada):
                os.replace(averiada, final)
            raise
    except BaseException:
        shutil.rmtree(etapa, ignore_errors=True)
        raise
    # La versión ya está completa en su carpeta definitiva; su huella se toma ahora y la activación vuelve a
    # comprobar veto y destino bajo el mismo candado, sin ventana entre las dos. Si la activación falla, la carpeta
    # que acabamos de dejar ahí no se queda a medias: bloquearía los intentos siguientes como si fuera ajena.
    try:
        huella = _huella_destino(ident, info["version"])
        _activar(ident, info["version"], huella=huella, veto_previo=veto_previo, aceptado=veto_aceptado)
    except BaseException:
        shutil.rmtree(final, ignore_errors=True)
        if os.path.isdir(averiada):
            os.replace(averiada, final)
        raise
    shutil.rmtree(averiada, ignore_errors=True)
    if (m.get("origen") or {}).get("tipo") == "github-commit":
        # El humo del pin nuevo pasó y ya está activo; la reversión anterior no debe seguir mandando sobre el canal.
        restaurar_pin(ident)
    inst = util.leer_json(INSTALADOS, {}) or {}
    propias = [v for v in ((inst.get(ident) or {}).get("versiones") or []) if v != info["version"]] + [info["version"]]
    verificada = {}
    if _canal_movil(m):
        # El humo acaba de pasar, así que esta versión es la nueva «última verificada» (nunca baja sola) y la anterior
        # queda anotada junto a la carpeta `anterior` para la vuelta atrás.
        previa = version_verificada(ident)
        nueva = _sin_v(info["version"])
        if _estable_o_compilacion(nueva) and (not previa or _clave_version(nueva) > _clave_version(previa)):
            verificada = {"verificada": nueva, "verificada_anterior": previa}
        elif previa:
            verificada = {
                "verificada": previa,
                "verificada_anterior": (inst.get(ident) or {}).get("verificada_anterior"),
            }
    inst[ident] = {
        "version": info["version"],
        "sha256": info["sha256"],
        "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "origen": info["url"],
        "prueba": detalle,
        "versiones": propias,
        **extra,
        **verificada,
    }
    with candado_vetos():
        _asegurar_vetos()
        util.guardar_json(INSTALADOS, inst)
    if veto_aceptado:
        if paso:
            _retirar_veto_superado(ident, info["version"])
    elif any(_veto_alcanza(meta, info["version"], ident) for meta in vetos(ident).values()):
        # Una versión vetada que se instala y pasa el humo deja de estar vetada (reprueba o instalación a mano),
        # también si el veto lleva la «v» y la versión no. Va bajo el candado común, como el resto de mutaciones.
        with candado_vetos():
            _rehabilitar(ident, info["version"], "el humo de la instalación pasó", True, candado=False)
    _limpiar(
        ident,
        conservar={
            info["version"],
            os.readlink(os.path.join(base, "anterior")) if os.path.islink(os.path.join(base, "anterior")) else "",
        },
    )
    return {"version": info["version"],
            "ruta": binario_instalado(ident, m, os.path.join(base, "actual")), "detalle": detalle}


def _commit_instalado(ident: str) -> str | None:
    """Commit de la versión que está instalada y activa de `ident`, si su origen lo fija.

    Sale del estado del registro: `instalados[ident].commit` o el `.../commit/<sha>` de su URL de origen. Es el
    punto al que vuelve el pin cuando el humo del commit nuevo falla.
    """
    entrada = (util.leer_json(INSTALADOS, {}) or {}).get(ident) or {}
    commit = entrada.get("commit") if isinstance(entrada, dict) else None
    if isinstance(commit, str) and COMMIT.fullmatch(commit.lower()):
        return commit.lower()
    origen = entrada.get("origen") if isinstance(entrada, dict) else None
    if isinstance(origen, str):
        candidato = origen.rsplit("/commit/", 1)[-1].lower() if "/commit/" in origen else ""
        if COMMIT.fullmatch(candidato):
            return candidato
    return None


def _revertir_pin_si_toca(ident: str, m: dict, info: dict, detalle: str) -> bool:
    """Si el humo de un pin `github-commit` falla, el canal vuelve al commit que estaba instalado.

    Solo actúa cuando el origen es un commit fijado, el commit nuevo no es el anterior y el anterior se conoce: una
    primera instalación fallida no tiene a dónde volver. No reescribe `motores.json` (es recurso del paquete); deja
    la reversión en el estado y anota el commit malo, como ya se hacía.
    """
    if (m.get("origen") or {}).get("tipo") != "github-commit":
        return False
    nuevo = str(info.get("commit") or "").lower()
    anterior = _commit_instalado(ident)
    if not COMMIT.fullmatch(nuevo) or not anterior or anterior == nuevo:
        return False
    return revertir_pin(ident, nuevo, anterior, f"el humo de c-{nuevo[:7]} no pasó: {detalle}")


def _listar_procesos() -> str:
    """Órdenes completas de los procesos vivos (una por línea). `exacta`: la raíz de la versión se compara byte a
    byte, y una orden con bytes no UTF-8 no debe romper la lista ni perder la coincidencia (tabla_procesos)."""
    return salida_ps(["/bin/ps", "-axww", "-o", "command="], exacta=True, timeout=15, check=True)


def _versiones_en_uso(base: str) -> set[str] | None:
    """Versiones de `base` cuyo ejecutable resuelve en un proceso vivo (un servidor de horas no pierde su carpeta al
    subir de versión dos veces seguidas: preservar sesiones abiertas). Sin poder mirar los procesos devuelve None y
    `_limpiar` no retira nada (falla cerrado)."""
    try:
        texto = _listar_procesos()
    except (OSError, subprocess.SubprocessError):
        return None
    raices = {base, os.path.realpath(base)}
    real = os.path.realpath(base)
    usadas: set[str] = set()
    for linea in texto.splitlines():
        for token in linea.split():
            if not any(token == r or token.startswith(r + os.sep) for r in raices):
                continue
            partes = os.path.relpath(os.path.realpath(token), real).split(os.sep)
            if partes and partes[0] not in ("", ".", "..", "actual", "anterior"):
                usadas.add(partes[0])
    return usadas


def _limpiar(ident: str, conservar: set[str]) -> None:
    """Conserva la versión activa y la anterior; retira SOLO las versiones más viejas que instaló este registro
    (anotadas en motores-instalados.json). Una carpeta que no instaló él no se toca nunca."""
    base = carpeta(ident)
    inst = util.leer_json(INSTALADOS, {}) or {}
    propias = _versiones_propias(ident)
    en_uso = _versiones_en_uso(base)
    quedan = []
    for version in propias:
        ruta = os.path.join(base, version)
        if (
            version in conservar
            or not NOMBRE_SEGURO.fullmatch(version)
            or os.path.islink(ruta)
            or en_uso is None
            or version in en_uso
        ):
            quedan.append(version)
            continue
        if os.path.isdir(ruta):
            shutil.rmtree(ruta, ignore_errors=True)
    if ident in inst and quedan != propias:
        inst[ident]["versiones"] = quedan
        util.guardar_json(INSTALADOS, inst)
