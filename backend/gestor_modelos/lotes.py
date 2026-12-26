"""Descargas conjuntas con nombre: lo que hace falta para usar algo que aún no está instalado.

`generar componentes` parte de un modelo instalado y busca lo que le falta. Un lote parte de lo que la persona quiere usar y
dice qué piezas necesita, cuáles faltan y con qué condiciones. La descarga es la misma: un grupo de planes con una sola
confirmación (`componentes.preparar_grupo`).

Cada proveedor devuelve `titulo`, `necesarios`, `faltan` (nombre, carpeta, repo, ruta, revision y bytes; sin `ruta` es el
repositorio entero de una lista cerrada) y `condiciones` (repo, licencia, url, `uso_comercial` «libre», «con_limite», «no» o
«desconocido», y `acceso`: si antes hay que aceptarlas en Hugging Face con la cuenta propia).
"""
from __future__ import annotations

import math
import re

from . import fish_conversacion, idioma, licencias_modelos, motores, pesos_presentes, sherry_conversacion

RE_LOTE = re.compile(r"[a-z0-9][a-z0-9:@-]{0,80}\Z")
FISH = "fish-realtime"
SHERRY, SHERRY_ENTERA = "sherry-voz", "sherry-entera"
MAGENTA = "magenta-rt"
TRELLIS, IDOL = "trellis-malla", "idol-splat"
# Lote → motor, papeles de su lista cerrada de pesos y nombre visible.
DE_MOTOR = {FISH: (fish_conversacion.MOTOR, fish_conversacion.PAPELES, "Fish Realtime1-Mini"),
            MAGENTA: ("magenta-rt", ("magenta_rt_a2a",), "Magenta RealTime 3"),
            TRELLIS: ("trellis-silicon", ("trellis2", "ss_dec", "remover", "condicionador"), "TRELLIS.2 4B"),
            IDOL: ("idol-sdk", ("idol", "dinov3", "flux2_vae"), "Idol")}
RE_PLANTILLA = re.compile(r"plantilla:([a-z0-9][a-z0-9-]{0,40})@v([1-9][0-9]{0,2})\Z")
LICENCIAS_LIBRES = ("apache-2.0", "mit", "bsd-2-clause", "bsd-3-clause", "cc0-1.0", "unlicense", "isc")
RE_FLUJO = re.compile(r"flujo:(flujo-[a-z0-9-]{1,35})\Z")


def describir(lote) -> dict:
    """Las piezas y condiciones de un lote. `ValueError` si no existe."""
    if not isinstance(lote, str) or not RE_LOTE.match(lote):
        raise ValueError(idioma.texto("lote_no_valido"))
    if lote == SHERRY:
        return _de_sherry()
    if lote == SHERRY_ENTERA:
        return _de_sherry_entera()
    if lote in DE_MOTOR:
        return _de_motor(*DE_MOTOR[lote])
    if g := RE_PLANTILLA.match(lote):
        return _de_plantilla(g.group(1), int(g.group(2)))
    if g := RE_FLUJO.match(lote):
        return _de_flujo(g.group(1))
    raise ValueError(idioma.texto("lote_no_valido"))


def _de_motor(motor: str, papeles: tuple[str, ...], titulo: str) -> dict:
    """Los pesos de la lista cerrada de un motor. Aquí basta con que estén enteros: su contenido se comprueba al
    descargarlos y otra vez al usarlos."""
    necesarios, faltan, condiciones = [], [], []
    for bloque in motores.registro()[motor].get("pesos") or []:
        if bloque.get("papel") not in papeles:
            continue
        pieza = {"nombre": bloque["repo"].rsplit("/", 1)[1], "carpeta": None, "repo": bloque["repo"], "ruta": None,
                 "revision": bloque["commit"], "bytes": sum(a["bytes"] for a in bloque["archivos"])}
        if bloque.get("catalogo_modelo") is not True:   # el planificador solo lo reconoce si se dice para qué motor es
            pieza["para_motor"] = motor
        necesarios.append(pieza)
        if not pesos_presentes.del_bloque(bloque):
            faltan.append(pieza)
        condicion = {"repo": bloque["repo"], "licencia": bloque["licencia"], "url": bloque["licencia_url"],
                     "uso_comercial": bloque["uso_comercial"],
                     "acceso": bool(bloque.get("gated") or bloque.get("requiere_aceptacion"))}
        condiciones.append(_con_restriccion(condicion))
    return {"titulo": titulo, "necesarios": necesarios, "faltan": faltan, "condiciones": condiciones,
            "motor_falta": None if motores.instalado(motor) or not motores.instalable(motor) else motor}


def _de_sherry() -> dict:
    """La voz del Asistente, y el dictado si la persona aún no tiene ninguno. Donde Sherry cabe entera y su Qwen4 ya está, también
    su oído: son 4 GB. El Qwen4, si falta, no se cuela en esta descarga: serían 62 GB más por hablar."""
    d = _de_motor(sherry_conversacion.MOTOR, sherry_conversacion.piezas(), "SherryOmni 1.0")
    if not sherry_conversacion.cabe_entera() or not sherry_conversacion.qwen4():
        return d
    entera = _de_sherry_entera()
    vistas = {(p["repo"], p.get("para_motor")) for p in d["necesarios"]}
    for k in ("necesarios", "faltan"):
        d[k] = d[k] + [p for p in entera[k] if (p["repo"], p.get("para_motor")) not in vistas]
    return {**d, "motor_falta": d["motor_falta"] or entera["motor_falta"],
            "condiciones": d["condiciones"] + [c for c in entera["condiciones"] if c not in d["condiciones"]]}


def _de_sherry_entera() -> dict:
    """La voz, de mlx-audio, y el oído y el Qwen4, de su llama.cpp. El Qwen4 vale de cualquier revisión de su repositorio."""
    voz = _de_motor(sherry_conversacion.MOTOR, (sherry_conversacion.VOZ,), "SherryOmni 1.0")
    oido = _de_motor(sherry_conversacion.MOTOR_OIDO, (sherry_conversacion.OIDO, sherry_conversacion.QWEN4), "SherryOmni 1.0")
    for pieza in oido["necesarios"]:                       # la voz y el oído salen del mismo repositorio: hay que decir de cuál son
        pieza["para_motor"] = sherry_conversacion.MOTOR_OIDO
    if sherry_conversacion.qwen4():
        oido["faltan"] = [p for p in oido["faltan"] if p["repo"] == sherry_conversacion.MODELO]
    motor = next((m for m in (voz["motor_falta"], oido["motor_falta"]) if m), None)
    return {"titulo": voz["titulo"], "motor_falta": motor,
            **{k: voz[k] + oido[k] for k in ("necesarios", "faltan", "condiciones")}}


def _con_restriccion(condicion: dict) -> dict:
    """Añade a la condición lo que la licencia restringe y si la región del sistema lo permite."""
    ficha = licencias_modelos.ficha(condicion["licencia"], repo=condicion.get("repo"))
    if not ficha["aviso"]:
        return condicion
    return {**condicion, "aviso": ficha["aviso"],
            "territorios_excluidos": ficha["territorios_excluidos"] or None,
            "permitido_en_region": ficha["permitido_en_region"], "region": ficha["region"]}


def _de_plantilla(ident: str, version: int) -> dict:
    """El modelo oficial de una plantilla de ComfyUI con sus componentes: lo que ya hay instalado, valga del origen que
    valga, no se vuelve a pedir."""
    from . import componentes, generar
    p = generar.plantillas().get((ident, version))
    oficial = (p or {}).get("modelo_oficial")
    if not (oficial or {}).get("repo"):   # todas dicen cómo se llama su modelo; solo se descarga el que dice de dónde
        raise ValueError(idioma.texto("lote_no_valido"))
    inventario = generar.recursos()
    piezas = componentes._por_plantillas({}, [p], inventario, None, None)
    modelo = {**{k: oficial[k] for k in ("carpeta", "repo", "ruta", "revision", "bytes")}, "nombre": oficial["archivo"]}
    instalado = any(generar._modelo_sirve_para(r, p) for r in inventario)
    condicion = _con_restriccion({"repo": oficial["repo"], "licencia": oficial["licencia"]["nombre"],
                                  "url": oficial["licencia"]["url"],
                                  "uso_comercial": oficial["licencia"]["uso_comercial"],
                                  "acceso": oficial["licencia"]["acceso"]})
    return {"titulo": oficial["nombre"], "necesarios": [modelo, *piezas["necesarios"]],
            "faltan": ([] if instalado else [modelo]) + piezas["faltan"], "condiciones": [condicion]}


def _de_flujo(ident: str) -> dict:
    """Los pesos de un flujo oficial de ComfyUI ya importado. ComfyUI no publica con qué licencia sale cada uno: hasta que el
    plan la consulte (`con_lo_del_plan`) solo se dice de qué repositorio viene."""
    from . import flujos_comfyui
    p = flujos_comfyui.ultima(ident)
    if p is None:
        raise ValueError(idioma.texto("flujo_sin_importar"))
    necesarios = flujos_comfyui.necesita(p)
    faltan = [n for n in necesarios if not n.get("instalado")]
    if sin_origen := [n["nombre"] or n["carpeta"] for n in faltan if not n.get("repo")]:
        raise ValueError(idioma.texto("flujo_sin_origen", detalle=", ".join(sin_origen)))
    return {"titulo": p["descripcion"], "necesarios": necesarios, "faltan": faltan,
            "condiciones": [{"repo": r, "licencia": r, "url": f"https://huggingface.co/{r}", "uso_comercial": "desconocido",
                             "acceso": False} for r in dict.fromkeys(n["repo"] for n in faltan)]}


def con_lo_del_plan(lote: str, sal: dict) -> dict:
    """Completa la respuesta de un flujo con lo que solo se sabe tras consultar Hugging Face: la licencia que declara cada
    repositorio, si pide aceptar condiciones y si la memoria de este Mac se queda corta."""
    g = RE_FLUJO.match(lote)
    if not g or sal["estado"] != "preparado":
        return sal
    planes = {p["repo"]: p for p in sal["planes"]}
    condiciones = []
    for c in sal["condiciones"]:
        licencia = planes[c["repo"]]["licencia"]
        condiciones.append({**c, "licencia": f"{licencia or idioma.texto('lote_sin_licencia')} · {c['repo']}",
                            "uso_comercial": "libre" if licencia in LICENCIAS_LIBRES else "desconocido",
                            "acceso": planes[c["repo"]]["acceso"]})
    return {**sal, "condiciones": condiciones, "aviso": _aviso_de_memoria(g.group(1), sal)}


def _aviso_de_memoria(ident: str, sal: dict) -> str | None:
    """La misma cuenta que hará el Estudio antes de generar, con los tamaños del plan para lo que aún no está."""
    from . import flujos_comfyui, generar, procesos
    p = flujos_comfyui.ultima(ident)
    tamanos = {r["id"]: r["bytes"] for r in generar.recursos()}
    pesos = [{"id": n["instalado"], "bytes": tamanos.get(n["instalado"], 0)} for n in sal["necesarios"] if n.get("instalado")]
    pesos += [{"id": plan["archivo"], "bytes": plan["bytes"]} for plan in sal["planes"]]
    necesita = generar.necesidad_bytes({"motor_id": "comfyui", "tipo": p["tipo"], "parametros": {
        k: regla["defecto"] for k, regla in p["parametros"].items() if "defecto" in regla},
        "componentes": {f"pieza_{i}": x for i, x in enumerate(pesos)}}) / 1024 ** 3
    total = procesos.ram_total_gib()
    return idioma.texto("flujo_memoria", necesita=str(math.ceil(necesita)), total=str(total)) if necesita > total else None
