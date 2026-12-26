"""Lo que los motores ocupan y se puede liberar, como elementos de `limpieza`: motores sin usar, sus versiones
anteriores, las cachés de paquetes con las que se instalaron y las conversaciones que guardan.

Todo se rehace o se vuelve a descargar, y está fuera del almacén de modelos: se borra del todo, sin pasar por la
Papelera, que no liberaría nada. Cada elemento lleva las rutas exactas que se borran. Las de un motor que se propone
desinstalar no salen además por separado, así que nada se cuenta dos veces."""

from __future__ import annotations

import contextlib
import os
import re
import time

from . import (borrado_temporales, conversaciones_disco, desinstalar_motor, idioma, motores, motores_desinstalados, rutas,
               tamano_real, util)

TIPOS = ("motor", "version_anterior_motor", "cache_paquetes", "conversaciones")
TAMANOS = rutas.estado("tamanos-motores.json")
VIGENCIA_S = 7 * 86400


def _medido(clave: str, piezas: list[str]) -> int:
    """`tamano_real.liberable`, recordado mientras las carpetas sean las mismas: un entorno tiene decenas de miles de
    archivos y no cambia desde que se instala."""
    firma = []
    for ruta in piezas:
        with contextlib.suppress(OSError):
            info = os.lstat(ruta)
            firma.append([ruta, info.st_ino, info.st_mtime_ns])
    datos = util.leer_json(TAMANOS, {})
    datos = datos if isinstance(datos, dict) else {}
    previo = datos.get(clave)
    if isinstance(previo, dict) and previo.get("firma") == firma and util.reciente(previo.get("ts"), VIGENCIA_S):
        return int(previo["bytes"])
    total = tamano_real.liberable(*piezas)
    with contextlib.suppress(OSError):   # con el disco lleno se mide otra vez la próxima
        util.guardar_json(TAMANOS, {**datos, clave: {"firma": firma, "bytes": total, "ts": time.time()}})
    return total


def _elemento(tipo: str, ruta: str, piezas: list[str], bytes_: int, *, nombre: str, motivo: str, pierde: str, **campos) -> dict:
    return {"tipo": tipo, "ruta": ruta, "bytes": bytes_, "riesgo": "bajo", "motivo": motivo, "ejecutable": True,
            "motivo_no_ejecutable": None, "conserva": None, "modelo_id": None, "nombre": nombre, "ultimo_uso": None,
            "pierde": pierde, "_piezas": piezas, **campos}


def _instalados() -> list[tuple[str, dict]]:
    return [(ident, m) for ident, m in motores.registro().items()
            if not m.get("desinstalado") and motores.instalado(ident)
            and desinstalar_motor.motivo_no_desinstalable(ident, m) is None
            and rutas.volumen_caido(desinstalar_motor._raiz(ident, m)) is None]


def _raiz_versiones(ident: str, m: dict) -> str:
    """La carpeta donde está una por versión: Magnitude las tiene un nivel más abajo."""
    raiz = desinstalar_motor._raiz(ident, m)
    return os.path.join(raiz, "cli") if ident == "magnitude" else raiz


def _pierde_motor(ident: str, m: dict, juntos: frozenset[str] = frozenset()) -> dict:
    """Qué cambia al quitarlo con los de `juntos`: con qué motor sigue cada modelo, cuáles se quedan sin ninguno y qué
    deja de poderse. `_consecuencias` es lo mismo en datos, para que la confirmación valga solo para eso."""
    def unidos(nombres: list[str]) -> str:
        return ", ".join(nombres[:3]) + ("…" if len(nombres) > 3 else "")

    modelos = desinstalar_motor._modelos(ident, m, juntos)
    siguen = [f"{x['nombre']} ({x['nombre_motor_despues']})" for x in modelos if x["motor_despues"]]
    sin_otro = [x["nombre"] for x in modelos if not x["motor_despues"]]
    frases = []
    if siguen:
        frases.append(idioma.texto("espacio_motor_siguen", modelos=unidos(siguen)))
    if sin_otro:
        frases.append(idioma.texto("espacio_motor_pierde_modelos", modelos=unidos(sin_otro)))
    if deja := desinstalar_motor._deja_de_poderse(ident, juntos):
        frases.append(idioma.texto("terminal_deja", modalidades=", ".join(deja)))
    return {"pierde": " ".join(frases) or idioma.texto("espacio_motor_pierde"),
            "_consecuencias": [[[x["id"], x["motor_despues"]] for x in modelos], deja], "_juntos": juntos}


def con_seleccion(elegidos: list[dict]) -> list[dict]:
    """Los elementos elegidos, con lo que se pierde al quitar todos sus motores a la vez: ninguno puede sustituir a otro."""
    motores_elegidos = frozenset(e["motor"] for e in elegidos if e["tipo"] == "motor")
    registro = motores.registro() if len(motores_elegidos) > 1 else {}
    return [{**e, **_pierde_motor(e["motor"], registro[e["motor"]], motores_elegidos - {e["motor"]})}
            if e["tipo"] == "motor" and e["motor"] in registro else e for e in elegidos]


def _programas_del_catalogo(datos) -> set[str]:
    """Las rutas que nombra el catálogo, sin enlaces: el programa de un modelo puede ser una versión concreta de un motor."""
    if isinstance(datos, dict | list):
        return {r for valor in (datos.values() if isinstance(datos, dict) else datos) for r in _programas_del_catalogo(valor)}
    return {os.path.realpath(os.path.expanduser(datos))} if isinstance(datos, str) and datos.startswith(("/", "~/")) else set()


def _versiones_viejas(ident: str, m: dict) -> list[str]:
    """Las versiones que no están en uso, tampoco por la ficha de un modelo, y el enlace a la anterior."""
    raiz = _raiz_versiones(ident, m)
    actual = os.path.join(raiz, "actual")
    if not os.path.islink(actual):   # sin saber cuál se usa no sobra ninguna
        return []
    anterior = os.path.join(raiz, "anterior")
    de_vuelta = os.readlink(anterior) if os.path.islink(anterior) else ""
    # Los mantenedores dejan su origen; el registro pudo olvidar una versión, que se reconoce por su número. Lo demás que
    # haya en `anterior` puede ser una compilación de la persona.
    propias = set(motores._versiones_propias(ident))
    if m.get("gestion") == "registro" and re.fullmatch(r"v?\d[^/]*", de_vuelta):
        propias.add(de_vuelta)
    activa = os.path.realpath(actual)
    viejas = [e.path for e in os.scandir(raiz) if e.is_dir(follow_symlinks=False) and not e.name.startswith(".")
              and os.path.realpath(e.path) != activa and not activa.startswith(os.path.realpath(e.path) + os.sep)
              and desinstalar_motor._es_version(e.path, propias)]
    nombradas = _programas_del_catalogo(desinstalar_motor._catalogo())
    # Una más nueva que la de ahora no es una vieja: está a la espera de su prueba, salvo que ya la fallara.
    estado = (util.leer_json(rutas.estado("estado.json"), {}) or {}).get(ident) or {}
    fallida = str((estado.get("fallo") or {}).get("version") or "")   # tras actualizarse bien, "fallo" es nulo
    viejas = [v for v in viejas if os.path.basename(v) == fallida
              or not motores.es_posterior(os.path.basename(v), os.path.basename(activa))]
    viejas = [v for v in viejas if not any(r.startswith(os.path.realpath(v) + os.sep) for r in nombradas)]
    sobra = os.path.islink(anterior) and os.path.realpath(anterior) in {os.path.realpath(v) for v in viejas}
    return sorted(viejas) + ([anterior] if sobra else [])


def elementos(tipos: set[str], dias_sin_uso: float) -> list[dict]:
    """Los elementos de esos tipos. `motor` solo propone los que llevan `dias_sin_uso` días instalados y sin usarse, y no
    están en marcha."""
    salida: list[dict] = []
    if not tipos & set(TIPOS):
        return salida
    catalogo = desinstalar_motor._catalogo()
    corte = time.time() - dias_sin_uso * 86400
    quedan = []
    for ident, m in _instalados():
        uso = desinstalar_motor.ultimo_uso(ident, catalogo)
        # reloj: sin saber su edad no se borra
        reciente = max(uso or 0, desinstalar_motor.instalado_desde(ident, _raiz_versiones(ident, m))) >= corte
        if "motor" not in tipos or reciente or motores_desinstalados.de(ident) or desinstalar_motor.en_uso(ident, m):
            quedan.append((ident, m))
            continue
        piezas, _ = desinstalar_motor.piezas(ident, m)
        nombre = str(m.get("nombre") or ident)
        salida.append(_elemento(
            "motor", desinstalar_motor._raiz(ident, m), piezas, _medido(f"motor:{ident}", piezas), nombre=nombre,
            motivo=idioma.texto("espacio_motor_sin_uso" if uso else "espacio_motor_sin_registro"),
            motor=ident, ultimo_uso=uso, **_pierde_motor(ident, m)))
    if "version_anterior_motor" in tipos:
        for ident, m in quedan:
            if viejas := _versiones_viejas(ident, m):
                nombre = str(m.get("nombre") or ident)
                salida.append(_elemento(
                    "version_anterior_motor", viejas[0], viejas, _medido(f"anterior:{ident}", viejas), nombre=nombre,
                    motivo=idioma.texto("espacio_version_anterior", versiones=", ".join(
                        os.path.basename(p) for p in viejas if not os.path.islink(p))),
                    pierde=idioma.texto("espacio_version_anterior_pierde"), motor=ident))
    if "cache_paquetes" in tipos:
        carpetas = [ruta for ident, m in quedan for ruta in (os.path.join(desinstalar_motor._raiz(ident, m), ".cache"),)
                  if os.path.isdir(ruta) and not os.path.islink(ruta)]
        if carpetas and (total := _medido("cache_paquetes", carpetas)):
            salida.append(_elemento("cache_paquetes", carpetas[0], carpetas, total, nombre=idioma.texto("espacio_cache_nombre"),
                                    motivo=idioma.texto("espacio_cache_motivo"), pierde=idioma.texto("espacio_cache_pierde")))
    if "conversaciones" in tipos:
        salida += _conversaciones(catalogo, {e["motor"] for e in salida if e["tipo"] == "motor"})
    return salida


def _conversaciones(catalogo: dict, fuera: set[str]) -> list[dict]:
    from . import retencion

    registro, salida = motores.registro(), []
    for fila in conversaciones_disco.carpetas(catalogo):
        dentro = conversaciones_disco.contenido(fila)
        total = tamano_real.liberable(*dentro)
        if fila["motor"] in fuera or not total:
            continue
        motor = str((registro.get(fila["motor"]) or {}).get("nombre") or fila["motor"])
        spec = catalogo.get(fila["modelo"]) or {}
        sin_modelo = bool(catalogo) and fila["modelo"] not in (None, *catalogo)
        clase = "_ajenas" if fila.get("ajena") else "_huerfanas" if fila.get("huerfana") else ""
        salida.append(_elemento(
            "conversaciones", fila["ruta"], dentro, total,
            nombre=str(spec.get("nombre") or fila["modelo"] or motor),
            motivo=idioma.texto(f"espacio_conversaciones{'_sin_modelo' if sin_modelo else clase}", motor=motor),
            pierde=idioma.texto(f"espacio_conversaciones{clase}_pierde"), modelo_id=fila["modelo"], motor=fila["motor"],
            ultimo_uso=retencion.ultimo_uso(fila["modelo"]) if fila["modelo"] else None))
    return salida


def borrar(e: dict) -> tuple[bool, int]:
    """Libera un elemento y dice `(si ya está hecho, cuánto ocupaba)`; `False` es que espera a que deje de usarse."""
    if e["tipo"] == "motor":
        hecho = desinstalar_motor.desinstalar(e["motor"], juntos=e["_juntos"], registrar=False)
        if hecho["estado"] == "error":
            raise ValueError(hecho["error"]["mensaje"])
        return hecho["estado"] == motores_desinstalados.HECHO, e["bytes"]
    if e["tipo"] == "conversaciones":
        ocupaba = conversaciones_disco.vaciar(e["ruta"])
        return ocupaba is not None, ocupaba or e["bytes"]
    if e["tipo"] == "version_anterior_motor":
        m = motores.registro().get(e["motor"]) or {}
        usadas = motores._versiones_en_uso(_raiz_versiones(e["motor"], m))
        if usadas is None or usadas & {os.path.basename(p) for p in e["_piezas"]}:
            raise ValueError(idioma.texto("espacio_version_en_uso"))
        for ruta in e["_piezas"]:
            borrado_temporales.borrar_arbol(ruta)
        _olvidar_versiones(e["motor"], {os.path.basename(p) for p in e["_piezas"]})
        return True, e["bytes"]
    if _instalando():
        raise ValueError(idioma.texto("espacio_cache_en_uso"))
    procesos = motores._listar_procesos()
    if any(os.path.dirname(ruta) + os.sep in procesos for ruta in e["_piezas"]):   # un motor en marcha escribe en la suya
        raise ValueError(idioma.texto("espacio_cache_en_uso"))
    for ruta in e["_piezas"]:
        borrado_temporales.borrar_arbol(ruta)
    return True, e["bytes"]


def _olvidar_versiones(ident: str, quitadas: set[str]) -> None:
    datos = util.leer_json(motores.INSTALADOS, {}) or {}
    fila = datos.get(ident)
    if isinstance(fila, dict) and quitadas & set(fila.get("versiones") or []):
        fila["versiones"] = [v for v in fila["versiones"] if v not in quitadas]
        util.guardar_json(motores.INSTALADOS, datos)


def _instalando() -> bool:
    from . import trabajos

    return any(t.get("tipo") == "instalar_motor" and t.get("estado") not in trabajos.ESTADOS_TERMINALES and trabajos.vivo(t)
               for t in trabajos.listar())
