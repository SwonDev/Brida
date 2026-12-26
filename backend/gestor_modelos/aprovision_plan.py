"""Qué falta para que Brida haga lo que la persona ha elegido: modelos, motores, espacio y licencias.

Compara el catálogo de puesta en marcha con lo que ya hay en el Mac. No usa la red, no descarga y no escribe. La `huella`
liga el sí de la persona a lo que se le enseñó: los modelos exactos, sus motores y las licencias que acepta.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil

from . import (almacenamiento_config, autoaprovision_catalogo as catalogo, bibliotecas, espacio, hardware, idioma,
               licencias_modelos, pesos_locales, rangos, rutas)

VERSION_CONTRATO = 1
CAPAZ, LIGERA = "capaz", "ligera"
LISTA, POR_INSTALAR, NO_CABE, RECHAZADA, NO_PERMITIDA = ("lista", "por_instalar", "no_cabe", "licencia_rechazada",
                                                      "no_permitida_en_region")
# Qué plantillas del Estudio demuestran cada capacidad (tipo y modo; sin modo, cualquiera de ese tipo).
PLANTILLAS = {"imagen": ("imagen", "txt2img"), "video": ("video", None), "tts": ("audio_voz", "tts"),
              "clonacion": ("audio_voz", "clonacion"), "stt": ("audio_voz", "stt"), "musica": ("musica", "txt2music"),
              "3d": ("3d", None)}
# Tener solo un modelo de una generación superada no da la capacidad por cubierta.
FAMILIAS_SUPERADAS = {"sd15", "sdxl", "whisper"}


def motor_real(ident: str) -> str:
    """El motor que hay que instalar: un servicio de Brida puede apoyarse en otro del registro."""
    from . import motores
    return ((motores.registro().get(ident) or {}).get("origen") or {}).get("motor_base") or ident


def motor_instalado(ident: str) -> bool:
    from . import motores
    return motores.instalado(motor_real(ident))


def pesos_completos(candidato: dict) -> bool:
    return not archivos_que_faltan(candidato)


def carpeta_comfyui(ruta: str) -> str:
    """La carpeta de modelos de ComfyUI en la que va un componente: la que lo contiene en su repo."""
    return os.path.basename(os.path.dirname(ruta))


def _a_la_vista_de_comfyui(pieza: dict, archivo: dict) -> bool:
    blob = os.path.realpath(pesos_locales.en_cache(pieza, archivo))
    carpetas = (os.path.join(b.imagen, carpeta_comfyui(archivo["ruta"]), "huggingface") for b in bibliotecas.todas())
    return any(os.path.realpath(os.path.join(c, n)) == blob for c in carpetas for n in rutas.scandir_nombres_acotado(c)[0])


def modelo_listo(candidato: dict) -> bool:
    """Sus archivos están completos y donde los busca su motor; si es de chat, Brida ya lo tiene dado de alta."""
    if not pesos_completos(candidato):
        return False
    if candidato["motor"] == "comfyui":
        return all(_a_la_vista_de_comfyui(p, a) for p in catalogo.piezas(candidato) for a in p["archivos"])
    return "chat" not in candidato["modalidades"] or _dado_de_alta(candidato)


def _dado_de_alta(candidato: dict) -> bool:
    from . import descargas
    return descargas._ya_dado_de_alta(candidato["fuente"]["repo"], candidato["fuente"]["revision"]) is not None


def _chat_cubierto(vision: bool, cortados: list[dict]) -> str | None:
    from . import descargas, motores, texto_estudio
    a_medias = {descargas._ya_dado_de_alta(c["fuente"]["repo"], c["fuente"]["revision"])
                for c in cortados if "chat" in c["modalidades"]}
    for m in texto_estudio.listar_modelos(servido=texto_estudio.sin_mirar):
        if m["ident"] not in a_medias and (m["vision"] or not vision) and any(motores.instalado(i) for i in m["motores"]):
            return m["nombre"]
    return None


def _estudio_cubierto(capacidad: str, inventario: list[dict]) -> str | None:
    from . import componentes, generar, lotes, motores
    tipo, modo = PLANTILLAS[capacidad]
    for p in generar.plantillas().values():
        if p["tipo"] != tipo or modo not in (None, p["modo"]) or not motores.instalado(p["motor"]):
            continue
        if not all(componentes.candidatos(regla, inventario, detectar_fn=lambda _: {})
                   for regla in (p.get("componentes") or {}).values()):
            continue
        if not p.get("requiere_modelo", True):
            # Un motor de 3D que trae su propio modelo: sin sus pesos, que se descargan aparte, todavía no hace nada.
            lote = lotes.describir(p["id"]) if p["id"] in lotes.DE_MOTOR else None
            if lote and not lote["faltan"]:
                return lote["titulo"]
            continue
        modelo = next((r for r in inventario if r.get("familia") not in FAMILIAS_SUPERADAS
                       and generar._modelo_sirve_para(r, p)), None)
        if modelo:
            return modelo["nombre"]
    return None


def _cortados() -> list[dict]:
    """Los modelos del catálogo que están en el disco a medias: les falta parte de algún archivo y no cargan."""
    return [c for c in catalogo.cargar()["candidatos"] if not pesos_completos(c)]


def _enteros(inventario: list[dict], cortados: list[dict]) -> list[dict]:
    fuentes = {(c["fuente"]["repo"], c["fuente"]["revision"]) for c in cortados}
    return [r for r in inventario if (r.get("repo") or r.get("nombre"), r.get("revision")) not in fuentes]


def _cubierta(capacidad: str, inventario: list[dict], cortados: list[dict]) -> str | None:
    """El nombre de lo que ya sirve para `capacidad` en este Mac, o `None`."""
    if capacidad in ("chat", "vlm"):
        return _chat_cubierto(capacidad == "vlm", cortados)
    if capacidad == "embeddings":
        from . import pesos_presentes
        return "EmbeddingGemma 2" if pesos_presentes.servicio_listo("egemma") else None
    return _estudio_cubierto(capacidad, inventario)


def _libre(carpeta: str) -> tuple[int, int] | None:
    """(volumen, bytes libres) de donde irá algo; `None` si ese almacenamiento no responde."""
    if rutas.inaccesible(carpeta):
        return None
    real = espacio._directorio_existente(carpeta)
    return os.stat(real).st_dev, shutil.disk_usage(real).free


def biblioteca_por_crear() -> str | None:
    """La carpeta de este Mac que se propone a quien aún no ha elegido dónde guardar los modelos; `None` si ya eligió.

    Un disco elegido que ahora no está conectado no cuenta como «sin elegir»: se pide conectarlo, no se cambia de sitio.
    """
    if not almacenamiento_config.sin_elegir():
        return None
    biblioteca = str(almacenamiento_config.raiz_modelos("/", rutas.H))
    return biblioteca if rutas.rechazo_de_biblioteca(biblioteca) is None else None


def _espacio(modelos_bytes: int, motores_bytes: int, por_crear: str | None = None) -> dict:
    """Si cabe, volumen a volumen: los modelos y los motores pueden ir a discos distintos."""
    if por_crear is None:
        try:
            rutas.exigir_nvme()
        except rutas.SinNvme:
            return {"disponible_bytes": None, "faltan_bytes": 0, "cabe": False, "motivo": "almacenamiento"}
    modelos, motores = (por_crear, por_crear) if por_crear else (rutas.HF_HUB, rutas.RUNTIMES)
    por_volumen: dict[int, list[int]] = {}
    for carpeta, cuanto in ((modelos, modelos_bytes), (motores, motores_bytes)):
        libre = _libre(carpeta)
        if libre is None:
            return {"disponible_bytes": None, "faltan_bytes": 0, "cabe": False, "motivo": "almacenamiento"}
        por_volumen.setdefault(libre[0], [libre[1], 0])[1] += cuanto
    # Lo que hay que liberar cuenta el sitio que se deja libre para que el Mac siga yendo bien.
    faltan = max(espacio.requerido_bytes(pide) - libre if pide else 0 for libre, pide in por_volumen.values())
    return {"disponible_bytes": _libre(modelos)[1], "faltan_bytes": max(0, faltan), "cabe": faltan <= 0,
            "motivo": None if faltan <= 0 else "espacio"}


def archivos_que_faltan(candidato: dict) -> list[dict]:
    """Un modelo de chat sin dar de alta se necesita en la biblioteca vigente: el alta la hace la cola, que lee de ahí."""
    solo_vigente = "chat" in candidato["modalidades"] and not _dado_de_alta(candidato)
    return [a for p in catalogo.piezas(candidato) for a in pesos_locales.faltan(p, solo_vigente=solo_vigente)]


def bytes_de_otro_volumen(encontrados: dict[str, str], destino: str | None = None) -> int:
    """Lo que ocupará aprovechar archivos de este Mac: clonar dentro del mismo volumen no ocupa; traerlos de otro, sí."""
    volumen = _libre(destino or rutas.HF_HUB)
    return sum(os.path.getsize(r) for r in encontrados.values() if volumen and os.stat(r).st_dev != volumen[0])


def _modelo(c: dict, encontrados: dict[str, str]) -> dict:
    """La fila de un modelo: cuánto ocupa entero, cuánto hay que bajar y cuánto se aprovecha de este Mac."""
    faltan = archivos_que_faltan(c)
    otros = [a for a in faltan if pesos_locales._huella(a) in encontrados]
    hechos = sum(rangos.bytes_de(pesos_locales.blob(p, a)) for p in catalogo.piezas(c) for a in p["archivos"]
                 if a in faltan and a not in otros)
    licencia = {"nombre": c["licencia"]["nombre"], "url": c["licencia"]["url"]}
    avisos: list[str] = []
    for pieza in catalogo.piezas(c):
        aviso = licencias_modelos.aviso_region_incierta(
            pieza["licencia"]["identificador"], repo=pieza["fuente"]["repo"])
        if aviso and aviso not in avisos:
            avisos.append(aviso)
    if avisos:
        licencia["aviso"] = " ".join(avisos)
    return {"id": c["id"], "nombre": c["nombre"], "motor": c["motor"], "repo": c["fuente"]["repo"],
            "revision": c["fuente"]["revision"], "bytes": c["tamano_bytes"],
            "falta_bytes": sum(a["bytes"] for a in faltan) - sum(a["bytes"] for a in otros) - hechos,
            "reutilizado_bytes": sum(a["bytes"] for a in otros),
            "licencia": licencia}


def _licencias(candidatos: list[dict], aceptadas: dict[str, str]) -> list[dict]:
    """Las que exigen el sí de la persona, una vez cada una. Una ya aceptada con ese mismo texto no se vuelve a pedir."""
    filas: dict[str, dict] = {}
    for c in candidatos:
        for pieza in catalogo.piezas(c):
            lic = pieza["licencia"]
            if lic["consentimiento"] == "ninguno":
                continue
            fila = filas.setdefault(lic["identificador"], {
                "id": lic["identificador"], "nombre": lic["nombre"], "url": lic["url"],
                "condicion": idioma.texto(lic["condicion"]), "sha256": lic["texto_sha256"], "bytes": lic["texto_bytes"],
                "revision": pieza["fuente"]["revision"], "modelos": [],
                "aceptada": aceptadas.get(lic["identificador"]) == lic["texto_sha256"]})
            ficha = licencias_modelos.ficha(lic["identificador"], repo=pieza["fuente"]["repo"])
            if ficha["aviso"]:
                fila["aviso"] = ficha["aviso"]
                fila["territorios_excluidos"] = ficha["territorios_excluidos"] or None
                fila["permitido_en_region"] = ficha["permitido_en_region"]
                if ficha["aviso"] not in fila["condicion"]:
                    fila["condicion"] = f"{fila['condicion']} {ficha['aviso']}"
            fila["modelos"].append(c["nombre"])
    return list(filas.values())


def huella(capacidades: list[dict], candidatos: list[dict], motores: list[dict], por_crear: str | None = None) -> str:
    datos = {"capacidades": sorted([c["id"], c["candidato"]] for c in capacidades if c["candidato"]),
             "candidatos": catalogo.huella(candidatos), "motores": sorted(m["id"] for m in motores)}
    if por_crear:
        datos["biblioteca"] = por_crear
    texto = json.dumps(datos, sort_keys=True, separators=(",", ":"))
    return "sha256:" + hashlib.sha256(texto.encode()).hexdigest()[:32]


def _opciones(eleccion: dict, elegido: dict) -> list[dict]:
    """El más capaz y el más ligero, para que la persona cambie de uno a otro."""
    return [{"id": ident, "modelo": c["nombre"], "bytes": c["tamano_bytes"], "elegida": c["id"] == elegido["id"]}
            for ident, c in zip((CAPAZ, LIGERA), eleccion["opciones"])]


def planificar(capacidades, rechazadas=(), ligeras=(), *, aceptadas: dict[str, str] | None = None,
               ram_gib: float | None = None) -> dict:
    """El plan para `capacidades`. `ligeras`: en cuáles prefiere la persona el modelo que menos ocupa. `aceptadas`:
    `{licencia: sha256 del texto}` que ya aceptó."""
    from . import generar, motores
    pedidas = [c for c in catalogo.CAPACIDADES if c in set(capacidades)]
    if not pedidas or len(pedidas) != len(set(capacidades)) or not set(ligeras) <= set(catalogo.CAPACIDADES):
        raise ValueError("capacidades")
    ram = hardware.perfil()["ram_gib"] if ram_gib is None else ram_gib
    elegidos = catalogo.elegir(ram, pedidas, rechazadas, ligeras)
    cortados = _cortados()
    inventario = _enteros(generar.recursos(), cortados) if set(pedidas) & set(PLANTILLAS) else []
    filas, candidatos = [], {}
    for capacidad in pedidas:
        c = elegidos[capacidad]["candidato"]
        fila = {"id": capacidad, "candidato": None, "modelo": None, "estado": LISTA, "memoria_minima_gib": None,
                "opciones": []}
        if c and modelo_listo(c) and motor_instalado(c["motor"]):
            fila["modelo"] = c["nombre"]
        elif existente := _cubierta(capacidad, inventario, cortados):
            fila["modelo"] = existente
        elif c:
            fila.update(estado=POR_INSTALAR, candidato=c["id"], modelo=c["nombre"], opciones=_opciones(elegidos[capacidad], c))
            candidatos[c["id"]] = c
        else:
            motivo = elegidos[capacidad]["motivo"]
            fila.update(estado=NO_CABE if motivo == "no_cabe" else NO_PERMITIDA if motivo == "no_permitida_en_region"
                        else RECHAZADA, memoria_minima_gib=elegidos[capacidad]["memoria_minima_gib"])
        filas.append(fila)
    elegidos_unicos = list(candidatos.values())
    encontrados = pesos_locales.buscar([a for c in elegidos_unicos for a in archivos_que_faltan(c)]) if elegidos_unicos else {}
    modelos = [_modelo(c, encontrados) for c in elegidos_unicos]
    faltan = {motor_real(c["motor"]): c["motor"] for c in elegidos_unicos if not motor_instalado(c["motor"])}
    # El paréntesis del nombre explica el motor por dentro y solo está en español.
    filas_motor = [{"id": real, "nombre": ((motores.registro().get(real) or {}).get("nombre") or real).partition(" (")[0],
                    **catalogo.tamano_motor(ident)} for real, ident in faltan.items()]
    por_crear = biblioteca_por_crear()
    copiados = bytes_de_otro_volumen(encontrados, por_crear)
    baja_modelos = sum(m["falta_bytes"] for m in modelos)
    ocupa_motores = sum(m["ocupa_bytes"] for m in filas_motor)
    return {"version_contrato": VERSION_CONTRATO, "estado": "listo" if not modelos else "pendiente", "error": None,
            "capacidades": filas, "motores": filas_motor, "modelos": modelos,
            "licencias": _licencias(elegidos_unicos, aceptadas or {}),
            "descarga_bytes": baja_modelos + sum(m["descarga_bytes"] for m in filas_motor),
            "ocupa_bytes": baja_modelos + copiados + ocupa_motores,
            "biblioteca_por_crear": por_crear, **_espacio(baja_modelos + copiados, ocupa_motores, por_crear),
            "huella": huella(filas, elegidos_unicos, filas_motor, por_crear)}
