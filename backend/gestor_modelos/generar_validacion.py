"""Validación de peticiones y receta de generación: entradas, LoRA, componentes, parámetros y contenido."""
from __future__ import annotations

import os
import unicodedata

from . import bibliotecas, cantidades, flf2v, motores, rutas, util
from .almacenamiento_config import nombre_visible
from .generar_familias import (
    _candidatos_codificador_h3, _candidatos_modelo_bajo, _cuantizacion_recurso, _es_peso_de_difusion, _sha_cacheado,
)
from .generar_procesos import _sha_archivo
from .generar_recursos import _enlazar_cache, recursos
from .generar_reglas import (
    ACELERACIONES_MFLUX, CAMPOS, CONSENTIMIENTOS, MAX_AUDIO_BYTES, MAX_ENTRADA_BYTES, MAX_INSTRUCCIONES, MAX_PROMPT,
    MOTORES, REPO_HF, REVISION, ROLES_ENTRADA, SHA256, TIPOS_ETAPA, VERSION_CONTRATO, ErrorEntrada, FaltaComponente,
    ID_JOB, ID_PLANTILLA, _normal, _parametros, comprobar_contenido, es_sexual, plantilla_guardada,
)

def _texto(datos: dict, campo: str, obligatorio: bool) -> str:
    v = datos.get(campo, "" if not obligatorio else None)
    if not isinstance(v, str) or (obligatorio and not v.strip()) or len(v) > MAX_PROMPT \
            or any(unicodedata.category(c) in ("Cc", "Cf") and c not in "\n\t" for c in v):
        raise ErrorEntrada("entrada", f"{campo}: texto de hasta {MAX_PROMPT} caracteres, sin caracteres de control")
    return v


_FIRMAS = ((b"\x89PNG\r\n\x1a\n", "image/png", ".png"), (b"\xff\xd8\xff", "image/jpeg", ".jpg"))


def _tipo_imagen(ruta: str) -> tuple[str, str] | None:
    """(mime, extensión) por los primeros bytes (no por el nombre): PNG, JPEG o WebP."""
    with open(ruta, "rb") as f:
        cabeza = f.read(12)
    for firma, mime, ext in _FIRMAS:
        if cabeza.startswith(firma):
            return mime, ext
    if cabeza[:4] == b"RIFF" and cabeza[8:12] == b"WEBP":
        return "image/webp", ".webp"
    return None


def _tipo_audio(ruta: str) -> tuple[str, str] | None:
    """(Mime, extensión) por los primeros bytes: WAV, FLAC o MP3 (lo que decodifica mlx-audio sin ffmpeg)."""
    with open(ruta, "rb") as f:
        c = f.read(12)
    if c[:4] == b"RIFF" and c[8:12] == b"WAVE":
        return "audio/wav", ".wav"
    if c[:4] == b"fLaC":
        return "audio/flac", ".flac"
    if c[:3] == b"ID3" or (len(c) > 1 and c[0] == 0xFF and (c[1] & 0xE0) == 0xE0 and (c[1] & 0x06) != 0):
        return "audio/mpeg", ".mp3"
    return None


def _entradas(datos: dict, plantilla: dict) -> list[dict]:
    """Imágenes de entrada (img2img, inpaint, upscale). Solo rutas bajo <biblioteca>/generaciones (salidas anteriores o
    la carpeta `entradas`), archivos normales, ≤32 MB y de tipo real PNG, JPEG o WebP. Los roles tienen que ser
    exactamente los de la plantilla."""
    v = datos.get("entradas", [])
    if not isinstance(v, list):
        raise ErrorEntrada("entrada", "entradas debe ser una lista")
    requeridas = list(plantilla.get("entradas_requeridas") or [])
    roles = []
    res = []
    raiz = os.path.realpath(rutas.GENERACIONES)
    for e in v:
        if not isinstance(e, dict) or set(e) not in ({"rol", "ruta"}, {"rol", "ruta", "origen_job_id"}) \
                or e.get("rol") not in ROLES_ENTRADA \
                or not isinstance(e.get("ruta"), str) or len(e["ruta"]) > 1024:
            raise ErrorEntrada("entrada", f"entradas: [{{rol: {'|'.join(ROLES_ENTRADA)}, ruta, origen_job_id opcional}}]")
        origen = e.get("origen_job_id")
        if origen is not None and (not isinstance(origen, str) or not ID_JOB.fullmatch(origen)):
            raise ErrorEntrada("entrada", "entradas[].origen_job_id: identificador de generación no válido")
        real = os.path.realpath(e["ruta"])
        if os.path.commonpath([real, raiz]) != raiz or real == raiz or not os.path.isfile(real) \
                or os.path.islink(e["ruta"]):
            raise ErrorEntrada("entrada", f"{e['rol']}: solo archivos bajo AI/generaciones {nombre_visible('de')}")
        tam = os.path.getsize(real)
        if plantilla.get("tipo") in ("audio_voz", "musica", "audio", "sfx") or e["rol"] == "audio":
            tipo = _tipo_audio(real) if 0 < tam <= MAX_AUDIO_BYTES else None
            if not tipo:
                raise ErrorEntrada("entrada", f"{e['rol']}: WAV, FLAC o MP3 de hasta {cantidades.disco(MAX_AUDIO_BYTES)}")
            if plantilla.get("motor") == "magenta-rt" and tipo[0] != "audio/wav":
                # Magenta RealTime lee WAV (load_audio usa wavfile.read); FLAC y MP3 se encolarían y fallarían tarde.
                raise ErrorEntrada("entrada", f"{e['rol']}: solo WAV de hasta {cantidades.disco(MAX_AUDIO_BYTES)} (Magenta RealTime lee WAV)")
        else:
            tipo = _tipo_imagen(real) if 0 < tam <= MAX_ENTRADA_BYTES else None
            if not tipo:
                raise ErrorEntrada("entrada", f"{e['rol']}: PNG, JPEG o WebP de hasta {cantidades.disco(MAX_ENTRADA_BYTES)}")
        roles.append(e["rol"])
        entrada = {"rol": e["rol"], "ruta": real, "mime": tipo[0], "extension": tipo[1], "bytes": tam,
                   "sha256": _sha_archivo(real)}
        if origen is not None:
            entrada["origen_job_id"] = origen
        res.append(entrada)
    if sorted(roles) != sorted(requeridas):
        raise ErrorEntrada("entrada", "esta plantilla necesita las entradas: " + (", ".join(requeridas) or "ninguna"))
    return res


def _loras(datos: dict, plantilla: dict, familia: str | None, inventario: list[dict]) -> list[tuple[dict, dict]]:
    """Pila sin límite fijo de LoRAs compatibles, cada una con su sha256 y sus pesos."""
    v = datos.get("loras", [])
    if not isinstance(v, list):
        raise ErrorEntrada("entrada", "loras debe ser una lista")
    if not v:
        return []
    if not plantilla.get("admite_loras"):
        raise ErrorEntrada("plantilla", "esta plantilla no aplica LoRA")
    res, vistas = [], set()
    # Con dos modelos (Wan 2.2 A14B, ruido alto y bajo) cada LoRA dice a cuál va (`modelo`), y sus familias
    # válidas son las de ese modelo.
    lm = plantilla.get("lora_modelos") or {}
    claves = {"id", "sha256", "peso_modelo", "peso_clip"} | ({"modelo"} if lm else set())
    for l in v:
        if not isinstance(l, dict) or set(l) - claves or not isinstance(l.get("id"), str):
            raise ErrorEntrada("entrada", "loras: [{id, sha256, peso_modelo, peso_clip" + (", modelo}]" if lm else "}]"))
        destino = l.get("modelo")
        if lm and destino not in lm:
            raise ErrorEntrada("entrada", f"loras[].modelo: {' o '.join(lm)} (a qué modelo se aplica)")
        pesos = {}
        for clave, defecto in (("peso_modelo", 1.0), ("peso_clip", 1.0)):
            p = l.get(clave, defecto)
            if isinstance(p, bool) or not isinstance(p, (int, float)) or not -2.0 <= p <= 2.0:
                raise ErrorEntrada("entrada", f"{clave}: número entre -2 y 2")
            pesos[clave] = float(p)
        r = next((x for x in inventario if x["id"] == l["id"] and x["carpeta"] == "loras"), None)
        if not r:
            raise ErrorEntrada("recurso", f"esa LoRA no está instalada: {l['id'][:120]}")
        if (r["id"], destino) in vistas:
            raise ErrorEntrada("entrada", "la misma LoRA dos veces")
        vistas.add((r["id"], destino))
        sha = str(l.get("sha256") or "").lower()
        real = r.get("sha256") or _sha_cacheado(bibliotecas.imagen(r["id"]))
        if not SHA256.fullmatch(sha) or real != sha:
            raise ErrorEntrada("hash", f"la huella de la LoRA no coincide: {r['nombre'][:80]}")
        validas = list(lm[destino]["familias"]) if lm else [familia]
        if not r.get("familia") or r.get("familia") not in validas:
            raise ErrorEntrada("plantilla", f"la LoRA «{r['nombre'][:80]}» es de {r.get('familia') or 'familia '
                               'desconocida'} y " + (f"el modelo {destino} es de {', '.join(validas)}" if lm
                                                      else f"el modelo de {familia}"))
        if lm:
            pesos["modelo"] = destino
        res.append(({**r, "sha256": real}, pesos))
    return res


def candidatos_de_pieza(nombre: str, regla: dict, inventario: list[dict], principal: dict | None) -> list[tuple[int, dict]]:
    """[(rango, recurso)] de lo instalado que vale como esa pieza de ese modelo, el mejor primero."""
    from . import componentes as comp
    # El mismo comparador que usa `generar componentes` para decidir qué falta.
    pares = comp.candidatos(regla, inventario)
    if principal is None or nombre not in ("codificador", "modelo_bajo"):
        return pares
    validos = _candidatos_modelo_bajo(regla, principal, inventario) if nombre == "modelo_bajo" else \
        _candidatos_codificador_h3(principal, [r for _, r in pares])
    return [(rango, r) for rango, r in pares if r in validos]


def _componentes(datos: dict, plantilla: dict, inventario: list[dict], modelo_principal: dict | None = None) -> dict:
    """Piezas que la plantilla necesita además del modelo (codificador de texto, VAE de vídeo y de audio en MiniMax
    H3). Con un único candidato instalado se elige solo; con varios, la petición lo nombra. Siempre con su sha256."""
    regla_total = plantilla.get("componentes") or {}
    dados = datos.get("componentes") or {}
    if not isinstance(dados, dict) or set(dados) - set(regla_total):
        raise ErrorEntrada("entrada", f"componentes: {', '.join(regla_total) or 'ninguno en esta plantilla'}")
    res = {}
    for nombre, regla in regla_total.items():
        pares = candidatos_de_pieza(nombre, regla, inventario, modelo_principal)
        candidatos = [r for _, r in pares]
        if nombre == "modelo_bajo" and not candidatos and modelo_principal \
                and str(modelo_principal.get("familia") or "").endswith("_alto"):
            cuantizacion = _cuantizacion_recurso(modelo_principal)
            detalle = f" con cuantización {cuantizacion}" if cuantizacion else " con cuantización identificable"
            raise FaltaComponente(f"falta el experto de ruido bajo{detalle}; los dos expertos A14B deben coincidir")
        pedido = dados.get(nombre)
        if pedido is not None:
            if not isinstance(pedido, dict) or set(pedido) - {"id", "sha256"} or not isinstance(pedido.get("id"), str):
                raise ErrorEntrada("entrada", f"componentes.{nombre}: {{id, sha256}}")
            r = next((c for c in candidatos if c["id"] == pedido["id"]), None)
            if not r:
                raise ErrorEntrada("recurso", f"componentes.{nombre}: no está instalado o no es de esa clase")
            real = r.get("sha256") or _sha_cacheado(bibliotecas.imagen(r["id"]))
            if str(pedido.get("sha256") or "").lower() != real:
                raise ErrorEntrada("hash", f"componentes.{nombre}: la huella no coincide")
        elif not candidatos:
            raise FaltaComponente(f"falta el componente {nombre} ({regla['carpeta']}, "
                               f"{regla.get('familia') or (regla.get('oficiales') or ['?'])[0]}): "
                               "«generar componentes» lo descarga")
        elif len(candidatos) == 1 or (regla.get("oficiales") and pares[0][0] < pares[1][0]):
            # Con reglas de `componentes` se elige solo el preferido (el oficial antes que una cuantización
            # equivalente).
            r = candidatos[0]
            real = r.get("sha256") or _sha_cacheado(bibliotecas.imagen(r["id"]))
        else:
            raise ErrorEntrada("entrada", f"hay varios {nombre} instalados: elige uno en componentes.{nombre}")
        r = _enlazar_cache(r)   # Una pieza solo de la caché de HF se enlaza en su carpeta de ComfyUI
        res[nombre] = {"id": r["id"], "sha256": real, "bytes": r["bytes"]}
    return res


def _megapixeles_de_entrada(regla: dict, entradas: list[dict]) -> float:
    """Los megapíxeles (de 2^20) de la imagen de entrada, dentro de los límites de la plantilla. Con su cifra exacta una
    imagen que ya está en la rejilla no se vuelve a muestrear: editarla en varias vueltas no la degrada. No depende de la
    orientación EXIF, que ComfyUI aplica al abrirla."""
    ruta = next((e["ruta"] for e in entradas if e["rol"] == regla["entrada"]), None)
    lados = util.dimensiones_imagen(ruta) if ruta else None
    if not lados or min(lados) < 1:
        raise ErrorEntrada("entrada", f"entradas.{regla['entrada']}: no se puede leer el tamaño de la imagen")
    return min(float(regla["max"]), max(float(regla["min"]), lados[0] * lados[1] / 2 ** 20))


def _receta_de_piezas(datos: dict, plantilla: dict, *, adultos: bool, efimero: bool, origen: str | None) -> dict:
    """La receta de «Construir con piezas»: su modelo es de texto y no sale del inventario de generación."""
    from . import generar_construccion
    if sobra := {k for k in CAMPOS - {"version_contrato", "tipo", "modo", "motor_id", "plantilla", "modelo", "prompt", "parametros", "entradas",
                                      "contenido_adultos", "efimero", "origen", "partida"} if datos.get(k)}:
        raise ErrorEntrada("entrada", f"esta plantilla no usa: {', '.join(sorted(sobra))}")
    propio = generar_construccion.validar(datos, plantilla)
    textos = [propio["prompt"], propio["encargo"]]
    if motivo := comprobar_contenido(textos, []):
        raise ErrorEntrada("contenido", motivo)
    if not adultos and any(es_sexual(_normal(t)) for t in textos):
        raise ErrorEntrada("contenido", "contenido para adultos desactivado en esta petición")
    return {"version_contrato": VERSION_CONTRATO, "tipo": plantilla["tipo"], "modo": plantilla["modo"], "motor_id": plantilla["motor"],
            "plantilla": {k: plantilla[k] for k in ("id", "version", "sha256")}, **propio,
            "parametros": _parametros(plantilla["parametros"], datos.get("parametros")), "loras": [], "componentes": {},
            "contenido_adultos": adultos, "efimero": efimero, "origen": origen}


def validar(datos) -> tuple[dict, dict, dict | None]:
    """(receta, plantilla, recurso del modelo o None). Lanza ErrorEntrada con su código."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        raise ErrorEntrada("entrada", "falta version_contrato 1")
    sobra = set(datos) - CAMPOS
    if sobra:
        raise ErrorEntrada("entrada", f"campos desconocidos: {', '.join(sorted(sobra))[:200]}")
    tipo, modo = datos.get("tipo"), datos.get("modo")
    if tipo not in TIPOS_ETAPA:
        raise ErrorEntrada("no_disponible", f"tipo «{str(tipo)[:20]}» todavía no disponible (hoy: imagen)")
    if modo not in TIPOS_ETAPA[tipo]:
        raise ErrorEntrada("no_disponible", f"modo «{str(modo)[:20]}» todavía no disponible "
                                            f"(hoy: {', '.join(TIPOS_ETAPA[tipo])})")
    # El prompt no se exige de forma fija: la obligación la declara cada plantilla con
    # `requiere_prompt`. En 3d (img2mesh/img2splat) la generan la imagen de referencia y el motor
    # TRELLIS.2-4B, así que sus plantillas declaran `requiere_prompt` en false.
    motor = datos.get("motor_id")
    if motor not in MOTORES:
        raise ErrorEntrada("entrada", f"motor_id: {', '.join(MOTORES)}")
    pl = datos.get("plantilla")
    if not isinstance(pl, dict) or set(pl) != {"id", "version"} or not ID_PLANTILLA.fullmatch(str(pl.get("id"))) \
            or isinstance(pl.get("version"), bool) or not isinstance(pl.get("version"), int):
        raise ErrorEntrada("entrada", "plantilla: {id, version}")
    plantilla = plantilla_guardada(pl["id"], pl["version"])
    if not plantilla:
        raise ErrorEntrada("plantilla", "esa plantilla o versión no existe en el servicio local")
    if plantilla["motor"] != motor or plantilla["tipo"] != tipo or plantilla["modo"] != modo:
        raise ErrorEntrada("plantilla", "la plantilla no es de ese motor, tipo o modo")
    fijo = plantilla.get("modelo_fijo")
    if fijo is not None:
        # plantilla con modelo fijado por el motor: su id y revisión deben estar en la lista
        # cerrada de pesos del registro, o la receta prometería pesos que el motor no carga.
        if not isinstance(fijo, dict) or not REPO_HF.fullmatch(str(fijo.get("id") or "")) \
                or not REVISION.fullmatch(str(fijo.get("revision") or "")) or not str(fijo.get("licencia") or ""):
            raise ErrorEntrada("entrada", "modelo_fijo de la plantilla: {id, revision, licencia} con commit de 40 hex")
        if not any(p.get("repo") == fijo.get("id") and p.get("commit") == fijo.get("revision")
                   for p in (motores.registro().get(motor) or {}).get("pesos") or []):
            raise ErrorEntrada("plantilla", "el modelo_fijo de la plantilla no está en la lista cerrada de pesos del motor")
    aceleracion = datos.get("aceleracion")
    if aceleracion not in ACELERACIONES_MFLUX:
        raise ErrorEntrada("entrada", "aceleracion: mflux-estandar o qlip-mlx")
    if aceleracion is not None and motor != "mflux":
        raise ErrorEntrada("entrada", "aceleracion: solo MFLUX")
    adultos = datos.get("contenido_adultos", True)
    if not isinstance(adultos, bool):
        raise ErrorEntrada("entrada", "contenido_adultos debe ser true o false")
    efimero = datos.get("efimero", False)
    if not isinstance(efimero, bool):
        raise ErrorEntrada("entrada", "efimero debe ser true o false")
    origen = datos.get("origen")
    if origen not in (None, "operador"):
        raise ErrorEntrada("entrada", "origen: solo «operador» (generaciones de prueba del operador)")
    if plantilla.get("ejecutor") == "piezas":
        return _receta_de_piezas(datos, plantilla, adultos=adultos, efimero=efimero, origen=origen), plantilla, None
    if datos.get("partida") is not None:
        raise ErrorEntrada("entrada", "esta plantilla no parte de una construcción anterior")
    pide_texto = plantilla.get("requiere_prompt", True)
    prompt = _texto(datos, "prompt", pide_texto)
    negativo = _texto(datos, "negativo", False)
    if not pide_texto and (prompt.strip() or negativo.strip()):
        raise ErrorEntrada("entrada", "esta plantilla no usa prompt ni negativo")
    if negativo.strip() and not plantilla.get("admite_negativo"):
        raise ErrorEntrada("entrada", "esta plantilla no usa negativo (Flux no tiene rama negativa)")
    entradas = _entradas(datos, plantilla)
    if plantilla.get("modo") == flf2v.MODO:
        # Fotogramas, fps y parámetros antes de tocar el modelo (ni enlace ni sha256).
        try:
            flf2v.validar_entradas(datos, plantilla, entradas)
        except flf2v.ErrorFLF2V as e:
            raise ErrorEntrada(e.codigo, e.mensaje) from None
    inventario = recursos()
    modelo = datos.get("modelo")
    recurso = None
    carpeta_modelo = plantilla.get("carpeta_modelo")
    if plantilla.get("requiere_modelo", True):
        if not isinstance(modelo, dict) or not isinstance(modelo.get("id"), str) \
                or set(modelo) - {"id", "sha256", "revision"}:
            raise ErrorEntrada("entrada", "modelo: {id, sha256} (o {id, revision} para MFLUX)")
        recurso = next((r for r in inventario if r["id"] == modelo["id"]), None)
        if not recurso or recurso["motor"] != motor:
            raise ErrorEntrada("recurso", "ese modelo no está instalado para ese motor")
        if plantilla.get("modo") == flf2v.MODO:
            # La variante se comprueba antes de enlazar el peso y calcular su sha256.
            try:
                flf2v.validar_modelo(plantilla, recurso)
            except flf2v.ErrorFLF2V as e:
                raise ErrorEntrada(e.codigo, e.mensaje) from None
        if motor == "comfyui":
            if recurso["carpeta"] != carpeta_modelo:
                # Una variante de MiniMax H3 (u otro DiT) puede haberse guardado en checkpoints. Si su cabecera
                # demuestra que es un peso de difusión sin VAE ni codificador, se enlaza en la carpeta que carga
                # la plantilla; nunca se copia ni se mueve el archivo.
                if not (carpeta_modelo == "diffusion_models"
                        and _es_peso_de_difusion(recurso.get("ruta_real") or bibliotecas.imagen(recurso["id"]))):
                    raise ErrorEntrada("recurso", f"el modelo de esta plantilla va en {carpeta_modelo}")
                from . import imagen
                enlace = imagen.enlazar_para_comfyui(bibliotecas.imagen(recurso["id"]), carpeta_modelo)
                recurso["id"] = os.path.relpath(enlace, rutas.IMAGEN)
            recurso = _enlazar_cache(recurso)   # Un peso solo de la caché se enlaza antes de generar
            sha = str(modelo.get("sha256") or "").lower()
            if not SHA256.fullmatch(sha):
                raise ErrorEntrada("entrada", "modelo.sha256: 64 hexadecimales")
            real = recurso.get("sha256") or _sha_cacheado(bibliotecas.imagen(recurso["id"]))
            if real != sha:
                raise ErrorEntrada("hash", "la huella del modelo no coincide con la del archivo instalado")
            recurso["sha256"] = real
        elif str(modelo.get("revision") or "") != recurso["revision"]:
            raise ErrorEntrada("hash", "la revisión del modelo no coincide con la instalada")
        if recurso.get("familia") not in plantilla["familias"]:
            raise ErrorEntrada("plantilla", f"la plantilla es para {', '.join(plantilla['familias'])}, no para "
                                            f"{recurso.get('familia') or 'una familia desconocida'}")
    elif modelo not in (None, {}):
        raise ErrorEntrada("entrada", "esta plantilla no usa modelo")
    loras = _loras(datos, plantilla, (recurso or {}).get("familia"), inventario)
    if motor == "mflux":
        from . import motor_mflux
        if loras:   # La pila tiene que aplicar LoRA de verdad y la LoRA tiene que ser de las que MFLUX aplica
            orden = plantilla.get("binario") or "mflux-generate"
            if motor_mflux.honra(orden, motor_mflux.ORDEN_LORA) is False:
                raise ErrorEntrada("plantilla", f"la orden {orden} de MFLUX no aplica LoRA")
            for r, _ in loras:
                bien, motivo = motor_mflux.lora_compatible(bibliotecas.imagen(r["id"]))
                if not bien:
                    raise ErrorEntrada("plantilla", f"la LoRA «{r['nombre'][:80]}»: {motivo}")
        if aceleracion is None and motor_mflux.qlip_activo():
            aceleracion = "qlip-mlx"
        if aceleracion == "qlip-mlx":
            estado_qlip = motor_mflux.qlip_estado()
            if not estado_qlip["disponible"]:
                raise ErrorEntrada("no_disponible", f"qlip-mlx no está disponible: {estado_qlip['motivo']}")
    componentes = _componentes(datos, plantilla, inventario, recurso)
    usados = ([recurso] if recurso else []) + [r for r, _ in loras]
    sin_ficha = next((r for r in usados + [x for x in inventario if x["id"] in {c["id"] for c in componentes.values()}]
                      if r.get("verificado") is False), None)
    if sin_ficha:
        raise ErrorEntrada("contenido", f"«{sin_ficha['nombre'][:80]}» viene de Civitai sin su ficha: sin sus marcas no "
                                        "se pueden aplicar las exclusiones fijas. Vuelve a darlo de alta.")
    # Voz: la transcripción de la referencia (clonación) y las instrucciones de estilo (CustomVoice).
    texto_ref = _texto(datos, "texto_referencia", plantilla.get("requiere_texto_referencia", False))
    instrucciones = _texto(datos, "instrucciones", False)
    if texto_ref.strip() and not plantilla.get("requiere_texto_referencia"):
        raise ErrorEntrada("entrada", "esta plantilla no usa texto_referencia")
    if instrucciones.strip() and not plantilla.get("admite_instrucciones"):
        raise ErrorEntrada("entrada", "esta plantilla no usa instrucciones")
    if len(instrucciones) > MAX_INSTRUCCIONES:
        raise ErrorEntrada("entrada", f"instrucciones: hasta {MAX_INSTRUCCIONES} caracteres")
    # Música: la letra, con sus secciones ([verse], [chorus]…) o «[instrumental]».
    letra = _texto(datos, "letra", plantilla.get("requiere_letra", False))
    if letra.strip() and not (plantilla.get("admite_letra") or plantilla.get("requiere_letra")):
        raise ErrorEntrada("entrada", "esta plantilla no usa letra")
    textos = [prompt, texto_ref, instrucciones, letra]
    consentimiento = datos.get("consentimiento")
    if plantilla.get("requiere_consentimiento"):
        if consentimiento not in CONSENTIMIENTOS:
            raise ErrorEntrada("consentimiento", "clonar o convertir una voz exige consentimiento: «propia» (es tu voz) o "
                                                 "«autorizada» (tienes permiso de su dueño)")
    elif consentimiento is not None:
        raise ErrorEntrada("entrada", "esta plantilla no usa consentimiento")
    motivo = comprobar_contenido(textos, usados)
    if motivo:
        raise ErrorEntrada("contenido", motivo)
    if modo == "clonacion" and any(es_sexual(_normal(t)) for t in textos):
        # Exclusión fija: la clonación reproduce la voz de una persona real; con texto sexual, nunca (aunque
        # contenido_adultos sea true).
        raise ErrorEntrada("contenido", "la clonación reproduce la voz de una persona real: sin contenido sexual")
    if not adultos and (any(es_sexual(_normal(t)) for t in textos) or any(r["marcas"].get("nsfw") for r in usados)):
        raise ErrorEntrada("contenido", "contenido para adultos desactivado en esta petición")
    params = _parametros(plantilla["parametros"], datos.get("parametros"))
    for x, op, y in plantilla.get("restricciones") or []:   # Entre parámetros (Wan A14B: pasos_alto < pasos)
        if op == "<" and not params[x] < params[y]:
            raise ErrorEntrada("entrada", f"{x} tiene que ser menor que {y}")
    for nombre, regla in plantilla["parametros"].items():
        if regla.get("tipo") == "de_entrada":
            params[nombre] = _megapixeles_de_entrada(regla, entradas)
        if regla.get("tipo") == "del_modelo":   # voz e idioma: los que declara el modelo instalado
            lista = list((recurso or {}).get(regla["lista"]) or [])
            if params[nombre] is None:
                params[nombre] = next((d for d in regla.get("preferidos") or [] if d in lista), lista[0] if lista else None)
            if params[nombre] not in lista:
                raise ErrorEntrada("entrada", f"{nombre}: uno de {', '.join(lista[:30]) or '(el modelo no declara ninguno)'}")
    modelo_receta = None
    if recurso:
        modelo_receta = {"id": recurso["id"], "sha256": recurso.get("sha256"), "revision": recurso.get("revision"),
                         "familia": recurso.get("familia"), "base": recurso.get("base"), "bytes": recurso["bytes"]}
    elif plantilla.get("modelo_fijo"):
        # la plantilla fija su modelo (TRELLIS.2-4B); id, revisión y licencia quedan en la receta
        # como procedencia de la generación (va a receta.json 0600, nunca al registro de trabajos).
        modelo_receta = {"id": fijo["id"], "revision": fijo["revision"], "licencia": fijo["licencia"]}
    receta = {"version_contrato": VERSION_CONTRATO, "tipo": tipo, "modo": modo, "motor_id": motor,
              "plantilla": {"id": plantilla["id"], "version": plantilla["version"], "sha256": plantilla["sha256"]},
              "modelo": modelo_receta,
              "prompt": prompt, "negativo": negativo, "parametros": params,
              "loras": [{"id": r["id"], "sha256": r["sha256"], "nombre": r["nombre"], "bytes": r["bytes"], **p}
                        for r, p in loras],
              "entradas": entradas, "contenido_adultos": adultos, "componentes": componentes,
              "texto_referencia": texto_ref, "instrucciones": instrucciones, "letra": letra,
              "consentimiento": consentimiento, "efimero": efimero,
              # Aditivo (clave de operador): «operador» marca una generación de prueba lanzada por el operador; solo
              # esas puede guardar o descartar la clave de operador. Brida nunca lo envía.
              "origen": origen}
    if aceleracion:
        receta["aceleracion"] = aceleracion
    return receta, plantilla, recurso
