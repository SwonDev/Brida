"""Qué modelo y qué receta se usan al generar cuando la persona no los elige.

La regla es una sola para el Estudio y para el Asistente: `generar-recursos` publica su resultado en
`predeterminados` y `generar proponer` la aplica a una petición concreta. Lo que devuelve `proponer` es la
petición completa de `generar`, ya validada, con el motivo de la elección y la carpeta de destino.

- `generar proponer --json-stdin`: prepara una generación sin lanzarla. Nunca recibe ni devuelve rutas del
  usuario: las imágenes y los audios de partida se piden por su id.
- `generar entradas --json-stdin`: las imágenes y los audios que sirven de partida (la Galería y lo que la
  persona añadió desde el Estudio), con ese id.
"""
from __future__ import annotations

import os
import re
import time

from . import bibliotecas, flujos_comfyui, generaciones, generar, generar_construccion, idioma, rutas

VERSION_CONTRATO = 1
ROLES = generar.ROLES_ENTRADA
# Campo de la petición → parámetros de receta que lo cumplen, por orden de preferencia.
NUMEROS = {"semilla": ("seed",), "ancho": ("ancho",), "alto": ("alto",), "segundos": ("duracion", "fotogramas"),
           "velocidad": ("velocidad",), "cambio": ("denoise",), "ampliar": ("factor", "escala_final"),
           "cantidad": ("lote",)}
OPCIONES = {"voz": "voz", "idioma": "idioma", "instrumentos": "papel"}
TEXTOS = {"negativo": ("admite_negativo",), "letra": ("admite_letra", "requiere_letra"),
          "instrucciones": ("admite_instrucciones",), "texto_referencia": ("requiere_texto_referencia",)}
CAMPOS = {"version_contrato", "tipo", "modo", "modelo", "flujo", "prompt", "instrumental", "entradas", "repetir", "lora",
          "consentimiento", "partida", *NUMEROS, *OPCIONES, *TEXTOS}
# Para transcribir, lo que recomienda el registro de motores (`modelos_recomendados.stt`) y su alternativa.
PREFERENCIA_STT = ("voxtral-stt", "whisper-stt", "parakeet-stt")
# Familias de imagen con relevo: solo se eligen solas si no hay otra lista.
FAMILIAS_CON_RELEVO = ("sd15", "sdxl", "flux")
RE_ENTRADA = re.compile(r"[0-9A-Za-z-]{6,64}\Z")
MAX_ENTRADAS = 200
_CALIDADES = (("fp32", 6), ("f32", 6), ("fp16", 5), ("f16", 5), ("fp8", 4), ("int8", 4), ("q8", 4), ("8bit", 4),
              ("q6", 3), ("6bit", 3), ("q5", 2), ("5bit", 2), ("q4", 1), ("int4", 1), ("4bit", 1))
# Cómo llama cada familia de modelos a un idioma: por su código, por su nombre en inglés o con una letra.
_IDIOMAS = {"es": ("spanish", "e"), "en": ("english", "a"), "fr": ("french", "f"), "de": ("german",),
            "it": ("italian", "i"), "pt": ("portuguese", "p"), "ja": ("japanese", "j"), "zh": ("chinese", "z"),
            "ko": ("korean",), "ru": ("russian",), "hi": ("hindi", "h")}
_RE_AUMENTO = re.compile(r"(?<![0-9])([2348])x|x([2348])(?![0-9])", re.I)


# Sin `modo`, lo dice lo que se aporta: por tipo, el primero cuyos campos o entradas están todos.
MODOS = {"imagen": ((("mascara",), "inpaint"), (("ampliar",), "upscale"), (("imagen",), "img2img"), ((), "txt2img")),
         "video": ((("imagen_final",), "flf2vid"), (("imagen",), "img2vid"), ((), "txt2vid")),
         "musica": ((("audio", "instrumentos"), "acompanamiento"), (("audio",), "cover"), ((), "txt2music")),
         "audio": ((("audio",), "audio2audio"), ((), "txt2audio"))}


class SinPropuesta(ValueError):
    """La petición se entiende, pero ahora no se puede cumplir; el texto dice qué falta."""


# ── La regla de elección ─────────────────────────────────────────────────────────────────────────────────────
def _calidad(recurso: dict | None) -> int:
    cuantizacion = str((recurso or {}).get("cuantizacion") or "").lower()
    return next((valor for clave, valor in _CALIDADES if clave in cuantizacion), 0)


def _referencia(plantilla: dict) -> str:
    return f"{plantilla['id']}@v{plantilla['version']}"


def _faltan_piezas(recurso: dict | None, plantilla: dict, instalados: set) -> bool:
    piezas = ((recurso or {}).get("componentes") or {}).get(_referencia(plantilla)) or {}
    return piezas.get("estado") == "faltan" or any(
        lora["id"] not in instalados for lora in plantilla.get("loras_obligatorias") or [])


def _cabe(recurso: dict | None, plantilla: dict) -> bool | None:
    return (((recurso or {}).get("requisitos_por_plantilla") or {}).get(plantilla["id"]) or {}).get("cabe_ahora")


def _recomendacion(recurso: dict | None, plantilla: dict, contrato: dict) -> int:
    """0 si es lo que Brida recomienda: la música, por la memoria de este Mac; la transcripción, por el registro."""
    if plantilla["modo"] == "stt":
        return PREFERENCIA_STT.index(plantilla["id"]) if plantilla["id"] in PREFERENCIA_STT else len(PREFERENCIA_STT)
    motor = (contrato.get("recomendacion_musica") or {}).get("motor")
    if plantilla["tipo"] != "musica" or not motor:
        return 1
    return int(plantilla["motor"] != motor and not (motor == "acestep" and (recurso or {}).get("familia") == "ace_step15"))


def _orden(recurso: dict | None, plantilla: dict, contrato: dict, instalados: set) -> tuple:
    motor = (contrato.get("motores") or {}).get(plantilla["motor"]) or {}
    return (not motor.get("instalado"), _faltan_piezas(recurso, plantilla, instalados),
            _recomendacion(recurso, plantilla, contrato), {True: 0, None: 1, False: 2}[_cabe(recurso, plantilla)],
            (recurso or {}).get("familia") in FAMILIAS_CON_RELEVO, -_calidad(recurso), recurso is None, str((recurso or {}).get("nombre") or ""),
            str((recurso or {}).get("id") or ""))


def candidatos(contrato: dict, tipo: str, modo: str) -> list[tuple[dict | None, dict]]:
    """[(recurso o None, plantilla)] que sirven para ese modo, el mejor primero."""
    plantillas = {_referencia(p): p for p in contrato["plantillas"]
                  if (p["tipo"], p["modo"]) == (tipo, modo)}
    instalados = {r["id"] for r in contrato["recursos"]}
    pares: list[tuple[dict | None, dict]] = [
        (r, plantillas[clave]) for r in contrato["recursos"]
        if r.get("carpeta") != "loras" and r.get("verificado") is not False
        for clave in r.get("plantillas") or [] if clave in plantillas]
    pares += [(None, p) for p in plantillas.values() if not p.get("requiere_modelo", True)]
    return sorted(pares, key=lambda par: _orden(*par, contrato, instalados))


def predeterminados(contrato: dict) -> dict:
    """`{"imagen.txt2img": {"modelo", "plantilla", "listo"}}`: lo que se usa en cada modo si nadie elige otra cosa, y
    si tiene ya su motor y todas sus piezas."""
    sal, instalados = {}, {r["id"] for r in contrato["recursos"]}
    for tipo, modo in dict.fromkeys((p["tipo"], p["modo"]) for p in contrato["plantillas"]):
        if elegidos := candidatos(contrato, tipo, modo):
            recurso, plantilla = elegidos[0]
            sal[f"{tipo}.{modo}"] = {"modelo": recurso["id"] if recurso else None, "plantilla": _referencia(plantilla),
                                       "listo": not any(_orden(recurso, plantilla, contrato, instalados)[:2])}
    return sal


# ── Imágenes y audios de partida ─────────────────────────────────────────────────────────────────────────────
def _clase(ruta: str) -> str | None:
    try:
        return "imagen" if generar._tipo_imagen(ruta) else "audio" if generar._tipo_audio(ruta) else None
    except OSError:
        return None


def _de_galeria(carpeta: dict) -> list[str]:
    """Las salidas que siguen en su sitio de una generación guardada."""
    receta = generaciones._leer_receta(carpeta["carpeta"]) or {}
    return [s["ruta"] for s in generaciones._salidas(receta, carpeta["carpeta"], carpeta["carpeta"]) if s["existe"]]


def _de_entradas(ident: str) -> list[str]:
    """Los archivos que la persona añadió desde el Estudio con ese id."""
    carpeta = os.path.join(rutas.GENERACIONES, "entradas", ident)
    if os.path.islink(carpeta) or not os.path.isdir(carpeta):
        return []
    archivos = (os.path.join(carpeta, nombre) for nombre in sorted(os.listdir(carpeta)) if not nombre.startswith("."))
    return [ruta for ruta in archivos if os.path.isfile(ruta) and not os.path.islink(ruta)]


def entradas(datos) -> dict:
    """`generar entradas --json-stdin`: lo que sirve de partida, lo más reciente primero."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "clase"} or datos.get("clase") not in (None, "imagen", "audio"):
        return {"version_contrato": VERSION_CONTRATO, "elementos": [],
                "error": {"codigo": "entrada", "mensaje": "clase: imagen o audio"}}
    vistas = [(c["job_id"], "galeria", _de_galeria(c)) for c in generaciones.carpetas()]
    ya = {ident for ident, _, _ in vistas}
    raiz = os.path.join(rutas.GENERACIONES, "entradas")
    nombres = os.listdir(raiz) if os.path.isdir(raiz) and not os.path.islink(raiz) else []
    vistas += [(n, "estudio", _de_entradas(n)) for n in nombres if RE_ENTRADA.match(n) and n not in ya]
    elementos = []
    for ident, origen, archivos in vistas:
        for ruta in archivos:
            clase = _clase(ruta)
            if clase is None or datos.get("clase") not in (None, clase):
                continue
            st = os.stat(ruta)
            elementos.append((st.st_mtime, {"id": ident, "clase": clase, "de": origen, "bytes": st.st_size,
                                            "fecha": time.strftime("%Y-%m-%d %H:%M", time.localtime(st.st_mtime))}))
            break
    elementos.sort(key=lambda e: (-e[0], e[1]["id"]))
    return {"version_contrato": VERSION_CONTRATO, "elementos": [e for _, e in elementos[:MAX_ENTRADAS]], "error": None}


def ruta_de(ident: str, clase: str) -> str:
    """El archivo de esa clase de una generación guardada o de lo que la persona añadió en el Estudio."""
    guardada = next((c for c in generaciones.carpetas() if c["job_id"] == ident), None)
    archivos = _de_galeria(guardada) if guardada else _de_entradas(ident) if RE_ENTRADA.match(ident) else []
    ruta = next((r for r in archivos if _clase(r) == clase), None)
    if ruta is None:
        raise SinPropuesta(idioma.texto(f"generar_sin_{clase}", id=ident))
    return ruta


# ── De la petición corta a la de `generar` ───────────────────────────────────────────────────────────────────
def _ajustado(valor: float, regla: dict, fps: float | None = None):
    """El valor más cercano que admite la regla de la receta: límites, múltiplos y rejilla de fotogramas."""
    if regla.get("tipo") == "real":
        return round(min(regla["max"], max(regla["min"], float(valor))), 3)
    if fps:
        valor = valor * fps
    base, paso = regla.get("rejilla") or (0, int(regla.get("multiplo") or 1))
    menor, mayor = -((base - regla["min"]) // paso), (regla["max"] - base) // paso
    return base + paso * int(min(mayor, max(menor, round((valor - base) / paso))))


def _idioma_de(pedido: str, admitidos: list) -> str | None:
    """El nombre que da ese modelo al idioma pedido, o None si no lo admite."""
    pedido = pedido.strip().lower()
    codigo = next((c for c, otros in _IDIOMAS.items() if pedido == c or pedido in otros[:1]), pedido)
    nombres = (codigo, *_IDIOMAS.get(codigo, ()))
    return next((a for a in admitidos if str(a).lower() in nombres), None)


def _admitidos(regla: dict, recurso: dict | None) -> list:
    if regla.get("tipo") == "del_modelo":
        return list((recurso or {}).get(regla["lista"]) or [])
    return list(regla.get("valores") or [])


def _parametros(datos: dict, recurso: dict | None, plantilla: dict) -> tuple[dict, list[str]]:
    """(parámetros, lo pedido que esa receta no puede cumplir)."""
    reglas, res, sin_efecto = plantilla.get("parametros") or {}, {}, []
    for campo, nombres in NUMEROS.items():
        if datos.get(campo) is None:
            continue
        nombre = next((n for n in nombres if n in reglas), None)
        if nombre is None:
            sin_efecto.append(campo)
        elif nombre == "seed":
            res[nombre] = datos[campo]
        elif nombre == "escala_final":
            aumento = _RE_AUMENTO.search(str((recurso or {}).get("nombre") or "") + " " + str((recurso or {}).get("id")))
            if aumento is None:
                sin_efecto.append(campo)
            else:
                res[nombre] = _ajustado(datos[campo] / int(aumento.group(1) or aumento.group(2)), reglas[nombre])
        else:
            res[nombre] = _ajustado(datos[campo], reglas[nombre],
                                    plantilla.get("fps") if nombre == "fotogramas" else None)
    for campo, nombre in OPCIONES.items():
        if datos.get(campo) is None:
            continue
        admitidos = _admitidos(reglas[nombre], recurso) if nombre in reglas else []
        pedido = datos[campo].strip().lower()
        valor = _idioma_de(pedido, admitidos) if campo == "idioma" else \
            next((a for a in admitidos if str(a).lower() == pedido), None) \
            or next((a for a in admitidos if pedido and pedido in str(a).lower()), None)
        if valor is None:
            sin_efecto.append(campo)
        else:
            res[nombre] = valor
    if "voz" in reglas and "voz" not in res and len(res.get("idioma") or "") == 1:
        # Las voces de una letra por idioma («ef_dora», «af_heart») solo suenan bien en el suyo.
        propia = next((v for v in _admitidos(reglas["voz"], recurso) if v.startswith(res["idioma"])), None)
        preferida = next((v for v in reglas["voz"].get("preferidos") or [] if v.startswith(res["idioma"])), None)
        if propia:
            res["voz"] = preferida if preferida in _admitidos(reglas["voz"], recurso) else propia
    if datos.get("instrumental") and "instrumental" in reglas:
        res["instrumental"] = "sí"
    return res, sin_efecto


def _textos(datos: dict, plantilla: dict) -> tuple[dict, list[str]]:
    res, sin_efecto = {}, []
    if datos.get("prompt"):
        if plantilla.get("requiere_prompt", True):
            res["prompt"] = datos["prompt"]
        else:
            sin_efecto.append("prompt")
    for campo, permisos in TEXTOS.items():
        if datos.get(campo):
            if any(plantilla.get(p) for p in permisos):
                res[campo] = datos[campo]
            else:
                sin_efecto.append(campo)
    if plantilla.get("requiere_letra") and not res.get("letra"):
        res["letra"] = "[instrumental]"
    return res, sin_efecto


def _que_se_llame(pedido: str, recursos: list) -> list[dict]:
    """Los recursos que la persona puede estar nombrando: por su nombre entero o, si no hay, por una parte."""
    pedido = pedido.strip().lower()
    nombres = {r["id"]: [str(r.get(k) or "").lower() for k in ("id", "nombre", "archivo")] for r in recursos}
    return [r for r in recursos if pedido in nombres[r["id"]]] \
        or [r for r in recursos if any(pedido in n for n in nombres[r["id"]])]


def _compatible(lora: dict | None, recurso: dict | None) -> bool:
    return bool(lora and recurso) and any(c["modelo"] == recurso["id"] for c in lora.get("compatible_con") or [])


def _lora_pedida(nombre: str, recurso: dict | None, contrato: dict) -> dict | None:
    loras = [r for r in contrato["recursos"] if r.get("carpeta") == "loras" and _compatible(r, recurso)]
    return next(iter(_que_se_llame(nombre, loras)), None)


def _elegir(datos: dict, contrato: dict) -> tuple[dict | None, dict, str]:
    """(recurso, plantilla, motivo) de la petición, o qué falta."""
    if datos.get("flujo"):
        plantilla = flujos_comfyui.ultima(datos["flujo"])
        if plantilla is None:
            raise SinPropuesta(idioma.texto("flujo_sin_importar"))
        return None, {**plantilla, "fps": generar.fps_de_plantilla(plantilla)}, idioma.texto("generar_motivo_pedido")
    posibles = candidatos(contrato, datos["tipo"], datos["modo"])
    pedido = str(datos.get("modelo") or "").strip()
    if pedido:
        nombrados = {r["id"] for r in _que_se_llame(pedido, [r for r, _ in posibles if r])}
        posibles = [par for par in posibles if par[0] and par[0]["id"] in nombrados]
        if not posibles:
            raise SinPropuesta(idioma.texto("generar_modelo_no_sirve", modelo=str(datos["modelo"])[:80]))
    if not posibles:
        raise SinPropuesta(idioma.texto("generar_sin_modelo"))
    # Entre los que valen, primero los que cumplen más de lo pedido (idioma, voz, letra, negativo, LoRA…).
    def sin_cumplir(par):
        return len(_parametros(datos, *par)[1]) + len(_textos(datos, par[1])[1]) \
            + bool(datos.get("lora") and not _lora_pedida(datos["lora"], par[0], contrato))
    recurso, plantilla = min(posibles, key=sin_cumplir)
    otros = len({r["id"] for r, _ in posibles if r})
    if pedido:
        clave = "pedido"
    elif recurso is None:
        clave = "motor"
    elif otros == 1:
        clave = "unico"
    elif _recomendacion(recurso, plantilla, contrato) == 0:
        clave = "recomendado"
    else:
        clave = "cabe" if _cabe(recurso, plantilla) else "mejor"
    return recurso, plantilla, idioma.texto(f"generar_motivo_{clave}", n=str(otros), motor=plantilla["motor"])


def _huella(recurso: dict) -> str:
    return recurso.get("sha256") or generar._sha_cacheado(bibliotecas.imagen(recurso["id"]))


def _piezas(recurso: dict | None, plantilla: dict) -> dict:
    """La pieza preferida de cada clase cuando hay varias instaladas; con una sola la elige `generar`."""
    reglas = (generar.plantilla_guardada(plantilla["id"], plantilla["version"]) or {}).get("componentes") or {}
    inventario = generar.recursos() if reglas else []
    principal = next((r for r in inventario if recurso and r["id"] == recurso["id"]), None)
    piezas = {}
    for nombre, regla in reglas.items():
        pares = generar.candidatos_de_pieza(nombre, regla, inventario, principal)
        if len(pares) > 1:
            piezas[nombre] = {"id": pares[0][1]["id"], "sha256": _huella(pares[0][1])}
    return piezas


def _loras(datos: dict, recurso: dict | None, plantilla: dict, contrato: dict) -> tuple[list[dict], int | None]:
    """La LoRA pedida y las que la receta exige o recomienda y están instaladas, con los pasos que sugieren."""
    por_id = {r["id"]: r for r in contrato["recursos"] if r.get("carpeta") == "loras"}
    elegidas, pasos = [], None
    for exigida, lora in [(True, x) for x in plantilla.get("loras_obligatorias") or []] \
            + [(False, x) for x in plantilla.get("loras_recomendadas") or []]:
        instalada = por_id.get(lora["id"])
        if not _compatible(instalada, recurso):
            if exigida:
                raise SinPropuesta(idioma.texto("generar_falta_lora", lora=lora["nombre"]))
            continue
        elegidas.append({"id": instalada["id"], "sha256": _huella(instalada),
                         "peso_modelo": float(lora.get("peso_recomendado") or 1.0)})
        pasos = lora.get("pasos_sugeridos") or pasos
    if datos.get("lora"):
        pedida = _lora_pedida(datos["lora"], recurso, contrato) if plantilla.get("admite_loras") else None
        if pedida is None:
            raise SinPropuesta(idioma.texto("generar_lora_no_sirve", lora=datos["lora"][:80],
                                            modelo=str((recurso or {}).get("nombre") or plantilla["motor"])))
        if pedida["id"] not in {lora["id"] for lora in elegidas}:
            elegidas.append({"id": pedida["id"], "sha256": _huella(pedida),
                             "peso_modelo": float(pedida.get("peso_recomendado") or 1.0)})
    return elegidas, pasos


def _nueva(datos: dict, contrato: dict) -> tuple[dict, dict | None, dict, str, list[str]]:
    recurso, plantilla, motivo = _elegir(datos, contrato)
    parametros, sin_efecto = _parametros(datos, recurso, plantilla)
    if "voz" in sin_efecto and (voces := (recurso or {}).get("voces")):
        raise SinPropuesta(idioma.texto("generar_voz_no_hay", voz=datos["voz"][:60], voces=", ".join(map(str, voces[:80]))))
    textos, sobran = _textos(datos, plantilla)
    loras, pasos = _loras(datos, recurso, plantilla, contrato)
    if pasos and "pasos" in plantilla["parametros"]:
        parametros["pasos"] = _ajustado(pasos, plantilla["parametros"]["pasos"])
    peticion = {"version_contrato": generar.VERSION_CONTRATO, "tipo": plantilla["tipo"], "modo": plantilla["modo"],
                "motor_id": plantilla["motor"], "plantilla": {"id": plantilla["id"], "version": plantilla["version"]},
                **textos, "parametros": parametros}
    if recurso:
        peticion["modelo"] = {"id": recurso["id"], "sha256": _huella(recurso)} if recurso["motor"] == "comfyui" \
            else {"id": recurso["id"], "revision": recurso["revision"]}
    if loras:
        peticion["loras"] = loras
    if piezas := _piezas(recurso, plantilla):
        peticion["componentes"] = piezas
    dadas = datos.get("entradas") or {}
    de_imagen = plantilla["tipo"] in ("imagen", "video", "3d")
    clases = {rol: "imagen" if de_imagen and rol != "audio" else "audio" for rol in ROLES}
    roles = plantilla.get("entradas_requeridas") or []
    for rol in roles:
        if not dadas.get(rol):
            raise SinPropuesta(idioma.texto(f"generar_falta_{clases[rol]}"))
    if roles:
        peticion["entradas"] = [{"rol": rol, "ruta": ruta_de(dadas[rol], clases[rol])} for rol in roles]
    return peticion, recurso, plantilla, motivo, sin_efecto + sobran + [r for r in dadas if r not in roles]


def _de_piezas(datos: dict, contrato: dict) -> tuple[dict, dict | None, dict, str, list[str]]:
    """Un objeto construido por piezas, desde cero o a partir de otro: el modelo es uno de los de texto."""
    plantilla = next((p for _, p in candidatos(contrato, "3d", generar_construccion.MODO)), None)
    if plantilla is None:
        raise SinPropuesta(idioma.texto("generar_sin_modelo"))
    dadas = {rol: i for rol, i in (datos.get("entradas") or {}).items() if i}
    peticion = {"version_contrato": generar.VERSION_CONTRATO, "tipo": "3d", "modo": plantilla["modo"], "motor_id": plantilla["motor"],
                "plantilla": {"id": plantilla["id"], "version": plantilla["version"]}, "prompt": datos.get("prompt") or "", "parametros": {}}
    if dadas:
        peticion["entradas"] = [{"rol": rol, "ruta": ruta_de(i, "imagen")} for rol, i in dadas.items() if rol in generar_construccion.ROLES]
    if datos.get("partida"):
        carpeta = generar_construccion.carpeta_de(datos["partida"]) if generar.ID_JOB.fullmatch(datos["partida"]) else None
        peticion["partida"] = {"job_id": datos["partida"], "version": (generar_construccion.estado(carpeta) or {}).get("elegida")}
    fila = generar_construccion.elegir_modelo(datos.get("modelo"), con_imagenes=bool(dadas))
    peticion["modelo"] = {"id": fila["ident"]}
    clave = "pedido" if datos.get("modelo") else "mejor"
    return peticion, {"id": fila["ident"], "nombre": fila["nombre"]}, plantilla, idioma.texto(
        f"generar_motivo_{clave}", n=str(len(generar_construccion.modelos())), motor=plantilla["motor"]), \
        [r for r in dadas if r not in generar_construccion.ROLES] + [c for c in NUMEROS if datos.get(c) is not None]


def _repetida(datos: dict, contrato: dict) -> tuple[dict, dict | None, dict, str, list[str]]:
    """La petición que dio lugar a una generación guardada, con otra semilla salvo que se pida la misma."""
    guardada = next((c for c in generaciones.carpetas() if c["job_id"] == datos["repetir"]), None)
    receta = generaciones._leer_receta(guardada["carpeta"]) if guardada else None
    if not receta or not isinstance(receta.get("plantilla"), dict):
        raise SinPropuesta(idioma.texto("generar_sin_receta", id=str(datos["repetir"])[:40]))
    ref = {k: receta["plantilla"].get(k) for k in ("id", "version")}
    plantilla = next((p for p in contrato["plantillas"] if (p["id"], p["version"]) == (ref["id"], ref["version"])), None) \
        or generar.plantilla_guardada(ref["id"], ref["version"])
    if plantilla is None:
        raise SinPropuesta(idioma.texto("generar_receta_antigua"))
    peticion = {"version_contrato": generar.VERSION_CONTRATO, "plantilla": ref,
                **{k: receta.get(k) for k in ("tipo", "modo", "motor_id")},
                **{k: receta[k] for k in (*generar.TEXTOS, "contenido_adultos", "aceleracion")
                   if receta.get(k) not in (None, "")},
                "parametros": {k: v for k, v in (receta.get("parametros") or {}).items() if k in plantilla["parametros"]},
                "loras": [{k: v for k, v in lora.items() if k in ("id", "sha256", "peso_modelo", "peso_clip", "modelo")}
                          for lora in receta.get("loras") or []],
                "entradas": [{k: e[k] for k in ("rol", "ruta", "origen_job_id") if k in e} for e in receta.get("entradas") or []],
                "componentes": {k: {"id": v.get("id"), "sha256": v.get("sha256")}
                                for k, v in (receta.get("componentes") or {}).items()}}
    recurso = None
    if receta.get("modo") == generar_construccion.MODO:
        peticion.pop("encargo", None)
        peticion.update(modelo={"id": receta["modelo"]["id"]}, **({"partida": receta["partida"]} if receta.get("partida") else {}))
        recurso = {k: receta["modelo"].get(k) for k in ("id", "nombre")}
    elif plantilla.get("requiere_modelo", True):
        modelo = receta.get("modelo") or {}
        recurso = next((r for r in contrato["recursos"] if r["id"] == modelo.get("id")), None)
        if recurso is None:
            raise SinPropuesta(idioma.texto("generar_modelo_no_sirve", modelo=str(modelo.get("id"))[:80]))
        clave = "sha256" if receta["motor_id"] == "comfyui" else "revision"
        peticion["modelo"] = {"id": recurso["id"], clave: modelo.get(clave)}
    if "seed" in plantilla["parametros"]:
        peticion["parametros"].pop("seed", None)
    cambios, sin_efecto = _parametros(datos, recurso, plantilla)
    textos, sobran = _textos({k: datos.get(k) for k in ("prompt", *TEXTOS)}, plantilla)
    peticion["parametros"].update(cambios)
    if peticion.get("letra"):
        textos = {k: v for k, v in textos.items() if k != "letra" or datos.get("letra")}
    peticion.update(textos)
    return peticion, recurso, plantilla, idioma.texto("generar_motivo_repetir"), sin_efecto + sobran


def _modo(datos: dict) -> str | None:
    aportado = {campo for campo in datos if datos[campo] is not None} | {r for r, i in (datos.get("entradas") or {}).items() if i}
    return next((modo for campos, modo in MODOS.get(datos.get("tipo"), ()) if aportado.issuperset(campos)), None)


def _comprobar(datos) -> None:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        raise generar.ErrorEntrada("entrada", "falta version_contrato 1")
    if sobra := set(datos) - CAMPOS:
        raise generar.ErrorEntrada("entrada", f"campos desconocidos: {', '.join(sorted(sobra))[:200]}")
    for campo in ("tipo", "modo", "modelo", "flujo", "prompt", "repetir", "lora", "consentimiento", "partida", *TEXTOS, *OPCIONES):
        if not isinstance(datos.get(campo, ""), (str, type(None))):
            raise generar.ErrorEntrada("entrada", f"{campo} debe ser un texto")
    for campo in NUMEROS:
        valor = datos.get(campo)
        if valor is not None and (isinstance(valor, bool) or not isinstance(valor, (int, float)) or not 0 <= valor < 2 ** 53):
            raise generar.ErrorEntrada("entrada", f"{campo} debe ser un número positivo")
    dadas = datos.get("entradas")
    if dadas is not None and (not isinstance(dadas, dict) or set(dadas) - set(ROLES)
                              or any(not isinstance(v, str) for v in dadas.values())):
        raise generar.ErrorEntrada("entrada", f"entradas: {{{', '.join(ROLES)}}} con el id de cada una")
    if datos.get("consentimiento") not in (None, *generar.CONSENTIMIENTOS):
        raise generar.ErrorEntrada("entrada", f"consentimiento: {' o '.join(generar.CONSENTIMIENTOS)}")
    if not datos.get("repetir") and not datos.get("flujo") and (datos.get("modo") or _modo(datos)) not in generar.TIPOS_ETAPA.get(datos.get("tipo"), ()):
        raise generar.ErrorEntrada("entrada", "tipo y modo: uno de los que admite generar")


def _salida(**campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "peticion": None, "modelo": None, "plantilla": None, "motivo": None,
            "destino": None, "aviso": None, "sin_efecto": [], "impedimento": None, "error": None, **campos}


def proponer(datos, *, contrato: dict | None = None) -> dict:
    """`generar proponer --json-stdin`: la petición de `generar` que cumple lo pedido, sin lanzarla."""
    try:
        _comprobar(datos)
        datos = {**datos, "modo": datos.get("modo") or _modo(datos)}
        contrato = contrato or generar.recursos_contrato()
        if contrato.get("error"):
            return _salida(error=contrato["error"])
        peticion, recurso, plantilla, motivo, sin_efecto = (
            _repetida if datos.get("repetir") else _de_piezas if datos["modo"] == generar_construccion.MODO else _nueva)(datos, contrato)
        if plantilla.get("requiere_consentimiento"):
            if not datos.get("consentimiento"):
                raise SinPropuesta(idioma.texto("generar_pide_consentimiento"))
            peticion["consentimiento"] = datos["consentimiento"]
        if not (contrato["motores"].get(plantilla["motor"]) or {}).get("instalado"):
            raise SinPropuesta(idioma.texto("generar_falta_motor", motor=plantilla["motor"]))
        aviso = idioma.texto("generar_no_cabe") if _cabe(recurso, plantilla) is False else None
        receta, _, _ = generar.validar(peticion)
        # La semilla sorteada y los valores por defecto quedan fijados: se genera justo lo que se enseña.
        peticion["parametros"] = receta["parametros"]
    except generar.FaltaComponente:
        return _salida(impedimento=idioma.texto("generar_faltan_piezas",
                                                herramienta="flujo_descargar" if datos.get("flujo") else "generacion_componentes",
                                                modelo=str((recurso or {}).get("nombre") or plantilla["descripcion"])),
                       modelo={"id": (recurso or {}).get("id"), "nombre": (recurso or {}).get("nombre")},
                       plantilla=peticion["plantilla"])
    except SinPropuesta as e:
        return _salida(impedimento=str(e))
    except generar.ErrorEntrada as e:
        return _salida(error={"codigo": e.codigo, "mensaje": str(e)})
    return _salida(
        peticion=peticion, motivo=motivo, aviso=aviso, sin_efecto=sin_efecto, plantilla=peticion["plantilla"],
        modelo={"id": (recurso or {}).get("id"), "nombre": (recurso or {}).get("nombre") or plantilla["motor"]},
        destino=os.path.join("generaciones", peticion["tipo"], time.strftime("%Y-%m-%d")))
