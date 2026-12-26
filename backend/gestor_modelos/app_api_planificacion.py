"""Entrada acotada y planificación de descargas de la app.

Reúne los topes y la lectura limitada de JSON por stdin, el error tipado de entrada, la clasificación de errores de
preparación, las utilidades de espacio, archivos, encaje y pasos del plan, y `planificar`.
"""

from __future__ import annotations

import io
import json
import os
import re
import shutil
import sys

from . import cantidades, licencias_modelos


VERSION = 1


MAX_ENTRADA_B7 = 32 * 1024


# Las seis órdenes de perfiles viajan con hasta 64 KiB, el mismo tope que fija Swift
# (`OrdenBackend.limiteStdin`). Un sistema y una plantilla válidos pueden escapar a 48 KiB.
MAX_ENTRADA_PERFILES = 64 * 1024


# `asistir` lleva además el texto de los adjuntos, que la app ya recorta a unos 24.000 caracteres.
MAX_ADJUNTOS, MAX_TEXTO_ADJUNTOS, MAX_ENTRADA_ASISTIR = 8, 48_000, 192 * 1024


TIPOS_ADJUNTO = frozenset({"texto", "log", "configuracion", "captura", "informe_cierre"})


def _datos_opcionales(stdin):
    """JSON opcional por stdin, con el mismo tope: None si no llega nada (o es una terminal, para no bloquearse)."""
    s = stdin or sys.stdin
    try:
        if s.isatty():
            return None
        import select   # un llamador que deja el stdin abierto sin escribir no debe colgar la orden
        if not select.select([s], [], [], 2)[0]:
            return None
    except (AttributeError, ValueError, OSError, io.UnsupportedOperation):
        pass   # StringIO y similares: se leen sin más
    texto = s.read(MAX_ENTRADA_B7 + 1)
    if len(texto) > MAX_ENTRADA_B7:
        raise EntradaDemasiadoGrande("entrada demasiado grande")
    return json.loads(texto) if texto.strip() else None


class EntradaDemasiadoGrande(ValueError):
    """Entrada por stdin por encima del tope; el despacho la convierte en un código fijo. Lleva el mensaje y, si no es el de
    siempre, el tope."""

    def __str__(self) -> str:
        return str(self.args[0])   # sin el tope: el mensaje llega tal cual a la persona


def _leer_json_limitado(stdin, exigir_objeto: bool = True, limite: int = MAX_ENTRADA_B7):
    """Lee como máximo `limite`+1 bytes y rechaza el exceso antes de parsear (también en
    `motor-instalar confirmar`, `ajuste --json-stdin` y `asistir`)."""
    texto = (stdin or sys.stdin).read(limite + 1)
    if len(texto) > limite:
        raise EntradaDemasiadoGrande("entrada demasiado grande", limite)
    datos = json.loads(texto)
    if exigir_objeto and not isinstance(datos, dict):
        raise ValueError("la entrada debe ser un objeto JSON")
    return datos


class _EntradaMedida:
    """Envuelve stdin para saber cuántos caracteres se leyeron, aunque el JSON no llegue a parsearse.

    Lee por tramos: en cuanto el prefijo deja ver una operación que no es la de la ficha completa, deja de leer
    (lo que falta no hace falta para rechazarla). Dentro de un texto JSON las comillas van escapadas, así que
    una operación citada en la ficha (`\\"operacion\\": "mejorar"`) no se confunde con la clave del sobre.
    """

    _RE_OPERACION = re.compile(r'(?<!\\)"operacion"\s*:\s*"([A-Za-z_]+)"')

    def __init__(self, origen, tope: int, operacion_grande: str):
        self.origen, self.leidos = origen, 0
        self.tope = tope
        self.operacion_grande = operacion_grande

    def read(self, n=-1):
        if n is None or n < 0:
            texto = self.origen.read()
            self.leidos = len(texto)
            return texto
        partes, total = [], 0
        while total < n:
            trozo = self.origen.read(min(n - total, self.tope + 1))
            if not trozo:
                break
            partes.append(trozo)
            total += len(trozo)
            if total > self.tope and self._operacion_rechazada("".join(partes)):
                break
        texto = "".join(partes)
        self.leidos = len(texto)
        return texto

    def _operacion_rechazada(self, texto: str) -> bool:
        encontrada = self._RE_OPERACION.search(texto)
        return encontrada is not None and encontrada.group(1) != self.operacion_grande


def _leer_entrada_mejora_prompt(stdin, mejora):
    """`mejora-prompt --json-stdin`: 64 KiB para todas las operaciones salvo `describir_modelo`, que lleva la ficha
    completa del modelo y admite hasta `MAX_ENTRADA_DESCRIBIR`. Lee con `_leer_json_limitado`."""
    medida = _EntradaMedida(stdin or sys.stdin, mejora.MAX_ENTRADA, "describir_modelo")
    try:
        datos = _leer_json_limitado(medida, limite=mejora.MAX_ENTRADA_DESCRIBIR)
    except EntradaDemasiadoGrande:
        raise EntradaDemasiadoGrande("entrada demasiado grande", mejora.MAX_ENTRADA_DESCRIBIR) from None
    except ValueError:
        if medida.leidos > mejora.MAX_ENTRADA:
            raise EntradaDemasiadoGrande("entrada demasiado grande", mejora.MAX_ENTRADA) from None
        raise
    if medida.leidos > mejora.MAX_ENTRADA and datos.get("operacion") != "describir_modelo":
        raise EntradaDemasiadoGrande("entrada demasiado grande", mejora.MAX_ENTRADA)
    return datos


def _leer_json_opcional_stdin(stdin, limite: int = MAX_ENTRADA_B7):
    """Como `_leer_json_limitado`, pero stdin vacío o en blanco equivale a `{}` (cero entrada
    válida); el exceso vuelve a lanzar EntradaDemasiadoGrande."""
    texto = (stdin or sys.stdin).read(limite + 1)
    if len(texto) > limite:
        raise EntradaDemasiadoGrande("entrada demasiado grande")
    if not texto.strip():
        return {}
    datos = json.loads(texto)
    if not isinstance(datos, dict):
        raise ValueError("la entrada debe ser un objeto JSON")
    return datos


def _valor_entrada(entrada) -> str | None:
    if not isinstance(entrada, dict):
        return None
    return str(entrada.get("repo") or entrada.get("modelo") or "") or None


def _clasificar_error(e: Exception) -> tuple[str, str]:
    """Errores tipados sin secretos: nunca se devuelve el texto del proveedor ni credenciales.

    Se distinguen red, licencia/cuenta y error del Hub: la ficha tiene estados propios para
    «sin conexión», «licencia que hay que aceptar» y «error de HF», y no puede deducirlos
    de un mensaje genérico.
    """
    try:
        from . import hf as _hf
    except Exception:  # noqa: BLE001 — un import roto no debe tumbar el despacho
        _hf = None
    if _hf is not None:
        if isinstance(e, _hf.ErrorRed):
            return ("red", "no se pudo conectar con Hugging Face; comprueba la conexión o el espejo")
        if isinstance(e, _hf.AccesoDenegado):
            return ("cuenta", "Hugging Face exige aceptar la licencia o vincular la cuenta")
        if isinstance(e, _hf.NoEncontrado):
            return "entrada", "el modelo o la revisión no están disponibles"
        if isinstance(e, _hf.ErrorRemoto):
            return "hf", "Hugging Face devolvió un error; inténtalo de nuevo"
    texto = str(e).lower()
    if any(
        k in texto
        for k in ("cuenta", "credencial", "llavero", "gated", "401", "autoriz")
    ):
        return (
            "cuenta",
            "el proveedor exige cuenta o credenciales; vincúlala desde la app",
        )
    if _hf is not None and isinstance(e, _hf.NoCabe):
        return "no_cabe", str(e)
    if isinstance(e, ValueError):
        return "entrada", "el modelo o la revisión indicados no están disponibles"
    return "proveedor", "no se pudo preparar el modelo; inténtalo de nuevo"


def _volumen_montado() -> bool:
    """La raíz troncal existe y responde (un recurso de red caído cuenta como no montado)."""
    from . import rutas
    from .almacenamiento_config import inaccesible
    return not inaccesible(rutas.NVME) and os.path.isdir(rutas.NVME)


def _bytes_disponibles(ruta) -> int | None:
    """Espacio libre del volumen de destino sin recorrer nada: la ficha avisa antes
    de confirmar. Si la ruta todavía no existe, se sube hasta el primer directorio
    existente; sin ruta, sin permiso o sin volumen propio, None (nunca la cifra de
    otro volumen)."""
    if not ruta or not isinstance(ruta, str):
        return None
    from . import rutas
    from .almacenamiento_config import inaccesible

    objetivo = os.path.abspath(os.path.expanduser(ruta))
    if inaccesible(objetivo):
        return None   # un almacenamiento que no responde no da cifra (y no se queda colgado esperándolo)
    actual = objetivo
    while actual and not os.path.isdir(actual):
        padre = os.path.dirname(actual)
        if padre == actual:
            return None
        actual = padre
    # Subir hasta «/» o «/Volumes» mediría el disco interno como si fuera el
    # destino: mejor ninguna cifra que una cifra de otro volumen (un /Volumes/<X>
    # que no existe es un volumen externo desmontado, no el disco del Mac).
    if actual in (os.sep, os.path.join(os.sep, "Volumes")):
        return None
    nvme = os.path.abspath(os.path.expanduser(rutas.NVME))
    if (objetivo == nvme or objetivo.startswith(nvme + os.sep)) and not os.path.isdir(nvme):
        # La raíz troncal está configurada pero su volumen no está montado.
        return None
    try:
        return int(shutil.disk_usage(actual).free)
    except OSError:
        return None


def _archivos(preparado: dict) -> list[dict]:
    salida = []
    datos = preparado.get("archivos_info") or []
    if not datos and preparado.get("archivo"):
        a = preparado["archivo"]
        datos = [
            {
                **a,
                "nombre": a.get("name"),
                "bytes": int(float(a.get("sizeKB") or 0) * 1024),
            }
        ]
    for a in datos:
        salida.append(
            {
                "id": a.get("id"),
                "nombre": a.get("nombre") or os.path.basename(a.get("ruta") or ""),
                "ruta": a.get("ruta"),
                "formato": a.get("formato"),
                "cuantizacion": a.get("cuantizacion"),
                # Las entradas de HF lo traen como `tam`; sin esto `planificar` y `plan ejecutar`
                # daban «bytes: null».
                "bytes": a.get("bytes") if a.get("bytes") is not None else a.get("tam"),
                "sha256": a.get("sha256"),
                "pickle_scan": a.get("pickle_scan"),
                "virus_scan": a.get("virus_scan"),
                "principal": a.get("principal", a.get("primary")),
            }
        )
    return salida


def _encaje_del_plan(preparado: dict, *, api=None) -> tuple[dict, dict]:
    """(encaje, cuenta de chat o {}) de lo que se va a bajar: el mismo juicio que la lista y la ficha (`encaje.py`)."""
    from . import ajuste, encaje, memoria
    evaluar = getattr(api, "evaluar", None) or ajuste.evaluar
    perfil = memoria.perfil_para_modelos()
    return encaje.del_plan(preparado, perfil, encaje.evaluador(perfil, ajuste.calibracion(), evaluar))


def _compatibilidad(juicio: dict, cuenta: dict) -> dict:
    """El encaje del plan con lo que solo dice la cuenta de un chat: contexto, velocidad y de dónde sale su KV."""
    from . import ajuste
    return {
        "cabe_ahora": juicio["cabe"],
        "motivo": cuenta.get("motivo"),
        "memoria_gib": juicio["memoria_gib"],
        "contexto": cuenta.get("contexto"),
        "tok_s": cuenta.get("tok_s"),
        # Aditivo: velocidad a la profundidad de referencia (32K o el máximo del modelo) y su nivel.
        "tok_s_ref": cuenta.get("tok_s_ref"),
        "profundidad_ref": cuenta.get("profundidad_ref"),
        "nivel": ajuste.nivel(cuenta.get("tok_s_ref")) if "tok_s_ref" in cuenta else None,
        "kv_kib": cuenta.get("kv_kib"),
        "kv_fuente": cuenta.get("kv_fuente"),
    }


def _pasos(motor: dict) -> tuple[list[dict], list[dict]]:
    """Pasos ejecutables y omisiones documentadas: `probar` siempre, `instalar_motor` solo si aplica."""
    pasos = [
        {
            "id": "descargar",
            "requiere_confirmacion": True,
            "motivo": "archivos declarados del proveedor",
        },
        {
            "id": "verificar",
            "requiere_confirmacion": True,
            "motivo": "sha256 por archivo",
        },
        {
            "id": "probar",
            "requiere_confirmacion": True,
            "motivo": "prueba real antes del alta",
        },
        {
            "id": "alta",
            "requiere_confirmacion": True,
            "motivo": "registro local del modelo",
        },
    ]
    omitidos = []
    if motor.get("id") and motor.get("instalado") is False:
        pasos.insert(
            3,
            {
                "id": "instalar_motor",
                "requiere_confirmacion": True,
                "motivo": "el motor requerido no está instalado",
            },
        )
    else:
        omitidos.append(
            {
                "id": "instalar_motor",
                "motivo": "el estado del motor aún no se conoce; se comprobará al descargar",
            }
        )
    return pasos, omitidos


MODALIDADES_GENERACION = ("imagen", "video", "musica", "audio_voz", "3d")


def _sidecar_plan(preparado: dict, clas: dict) -> dict | None:
    """Ruta y contenido del sidecar que escribirá `planificar` (`.civitai.json` o `.hf.json`), sin la clave."""
    import os as _os
    from . import rutas
    if preparado.get("origen") == "civitai" and preparado.get("destino"):
        archivo = preparado.get("archivo") or {}
        sha = str((archivo.get("hashes") or {}).get("SHA256") or "").lower() or None
        return {"ruta": preparado["destino"] + ".civitai.json", "fuente": "civitai",
                "modelo_id": str(preparado["modelo_id"]) if preparado.get("modelo_id") is not None else None,
                "version_id": str(preparado["version"]) if preparado.get("version") else None,
                "palabras_entrenadas": list(preparado.get("palabras") or []), "sha256": sha,
                "base": preparado.get("base"), "archivo": archivo.get("name"), "repo": None, "revision": None}
    if clas.get("formato") == "componente-comfyui":
        archivo = ((preparado.get("plan") or {}).get("archivos") or [None])[0]
        if not archivo:
            return None
        ids = preparado.get("civitai")
        enlace = _os.path.join(rutas.IMAGEN, clas.get("carpeta_comfyui") or "checkpoints", "huggingface",
                               _os.path.basename(archivo))
        fila = next((a for a in preparado.get("archivos_info") or [] if a.get("ruta") == archivo), {})
        return {"ruta": enlace + (".civitai.json" if ids else ".hf.json"),
                "fuente": "civitai" if ids else "huggingface",
                "modelo_id": str(ids["modelo_id"]) if ids else None, "version_id": str(ids["version_id"]) if ids else None,
                "palabras_entrenadas": [], "sha256": fila.get("sha256"), "base": None, "archivo": archivo,
                "repo": preparado.get("repo"), "revision": preparado.get("sha")}
    return None


def _archivo_fijado(preparado: dict) -> str | None:
    """El archivo que fija la referencia de HF del plan: el componente suelto o el GGUF de chat elegido; si no, None."""
    clas = preparado.get("clasificacion") or {}
    plan = preparado.get("plan") or {}
    if clas.get("formato") == "componente-comfyui":
        return (plan.get("archivos") or [None])[0]
    if clas.get("formato") == "gguf" and clas.get("tipo") == "chat":
        return plan.get("gguf")
    return None


def planificar(entrada: dict, *, api=None, ahora=None) -> dict:
    """Envuelve `descargas.preparar()`; declara red y Llavero y emite un plan de un solo uso."""
    from . import descargas, encaje, idioma, planes, rutas

    origen = entrada.get("origen") if isinstance(entrada, dict) else None
    proveedor = origen if origen in ("hf", "civitai") else "desconocido"
    sal = {
        "version_contrato": VERSION,
        "plan_id": None,
        "expira_en": None,
        "red": {
            "usa": False,
            "proveedores": [],
            "peticiones_estimadas": None,
            "coste_conocido": None,
        },
        "lee_llavero": False,
        "estado": "error",
        "entrada": {"origen": proveedor, "valor": _valor_entrada(entrada)},
        "referencia": {
            "hf": {"repo": None, "revision": None},
            "civitai": {"modelo_id": None, "version_id": None, "air": None},
        },
        "clasificacion": None,
        "archivos": [],
        "licencia_hf": {"id": None, "fuente": None},
        "permisos_civitai": {
            "allow_no_credit": None,
            "allow_commercial_use": [],
            "allow_derivatives": None,
            "allow_different_license": None,
        },
        "acceso": {
            "gated": None,
            "availability": None,
            "require_auth": None,
            "early_access_ends_at": None,
        },
        "destino": {
            "ruta": None,
            "volumen_montado": None,
            "bytes_necesarios": None,
            "bytes_disponibles": None,
        },
        # Aditivo: modalidad del recurso, si el motor elegido se puede instalar desde el gestor y por qué no.
        "motor": {"id": None, "version": None, "instalado": None, "modalidad": None, "instalable": None,
                  "motivo": None},
        # Aditivo: el sidecar de procedencia que escribirá la instalación (null si no escribe ninguno).
        "sidecar": None,
        "encaje": None,
        "compatibilidad": {
            "cabe_ahora": None,
            "motivo": None,
            "memoria_gib": None,
            "contexto": None,
            "tok_s": None,
            "kv_kib": None,
            "kv_fuente": None,
        },
        "pasos": [],
        "requiere_confirmacion": True,
        "error": None,
    }
    if proveedor == "desconocido":
        sal["error"] = {
            "codigo": "entrada",
            "mensaje": "origen no permitido; use hf o civitai",
        }
        return sal
    try:
        preparado = (api.preparar if api is not None else descargas.preparar)(entrada)
    except descargas.SinMotorModalidad as e:
        # Modalidad o formato sin motor instalable: no_disponible con su motivo; nunca se descarga.
        from . import motores
        eleccion = ({"id": None, "instalado": None, "instalable": False, "motivo": None}
                    if getattr(e, "sin_eleccion", False) else motores.para_modalidad(e.modalidad, e.base))
        sal.update({"estado": "no_disponible", "lee_llavero": True,
                    "error": {"codigo": "sin_motor", "mensaje": str(e)}})
        sal["red"].update({"usa": True, "proveedores": [proveedor]})
        sal["motor"].update({"id": eleccion["id"], "instalado": eleccion["instalado"], "modalidad": e.modalidad,
                             "instalable": eleccion["instalable"], "motivo": eleccion["motivo"] or str(e)})
        return sal
    except descargas.AceptacionLicenciaPendiente as e:
        # ACE Music: la licencia de los pesos exige aceptación explícita guardada. La app muestra la ficha
        # (resumen en el idioma de la persona y el texto original enlazado) y la acepta con «licencia-modelo
        # aceptar»; sin ella, este plan no llega a confirmarse ni a ejecutarse.
        sal.update({"estado": "requiere_aceptacion",
                    "error": {"codigo": "aceptacion_licencia", "mensaje": str(e)},
                    "licencia_pesos": e.ficha})
        return sal
    except Exception as e:
        codigo, mensaje = _clasificar_error(e)
        sal["estado"] = "requiere_cuenta" if codigo == "cuenta" else "error"
        sal["error"] = {"codigo": codigo, "mensaje": mensaje}
        return sal

    # Solo ahora sabemos qué efectos tuvo la preparación: los declaramos con honestidad.
    sal["red"]["usa"] = True
    sal["red"]["proveedores"] = [proveedor]
    sal["lee_llavero"] = True

    sal["clasificacion"] = preparado.get("clasificacion")
    sal["archivos"] = _archivos(preparado)
    ruta = preparado.get("destino")
    necesarios = preparado.get("bytes")
    disponibles = _bytes_disponibles(ruta)
    sal["destino"] = {
        "ruta": ruta,
        "volumen_montado": _volumen_montado()
        if ruta and str(ruta).startswith(rutas.NVME)
        else None,
        "bytes_necesarios": necesarios,
        # La ficha avisa del espacio antes de confirmar. Es una lectura de disco,
        # no una reserva; la guardia de `plan ejecutar` vuelve a comprobarlo.
        "bytes_disponibles": disponibles,
    }
    # «Sin espacio» es un estado propio y bloqueante, no un
    # aviso con «Enviar a Descargas» activo. Solo decide con las dos cifras.
    sin_espacio = (
        disponibles is not None
        and isinstance(necesarios, int)
        and disponibles < necesarios
    )
    sal["acceso"]["gated"] = preparado.get("gated")
    licencia = preparado.get("licencia")
    sal["licencia_hf"] = {
        "id": licencia,
        "fuente": preparado.get("licencia_fuente") or ("cardData.license" if licencia else None),
    }
    repo_licencia = preparado.get("repo") or _valor_entrada(entrada)
    ficha_licencia = licencias_modelos.ficha(licencia, repo=repo_licencia if isinstance(repo_licencia, str) else None)
    if ficha_licencia["aviso"]:
        sal["licencia_hf"].update({
            "aviso": ficha_licencia["aviso"],
            "territorios_excluidos": ficha_licencia["territorios_excluidos"] or None,
            "permitido_en_region": ficha_licencia["permitido_en_region"],
            "region": ficha_licencia["region"],
        })
    if proveedor == "hf":
        sal["referencia"]["hf"] = {
            "repo": preparado.get("repo") or _valor_entrada(entrada),
            "revision": preparado.get("sha"),
            # Aditivo: el archivo suelto elegido (componente de ComfyUI o LoRA de una colección). En un GGUF de chat,
            # el primer fragmento de la cuantización elegida. Sin él, `plan ejecutar` volvía a elegir al ejecutar y
            # podía bajar otra distinta de la confirmada (se pidió Q2_0 y bajó IQ3_S, 84,5 GB).
            "archivo": _archivo_fijado(preparado),
            # Aditivo: pesos de un motor de su lista cerrada (Seed-VC); null si no.
            "para_motor": preparado.get("para_motor"),
        }
        if isinstance(entrada, dict) and entrada.get("componente_comfyui"):
            # Aditivo: la carpeta oficial del blueprint, para que `plan ejecutar` la respete al ejecutar
            # el plan.
            sal["referencia"]["hf"]["componente_comfyui"] = (preparado.get("clasificacion") or {}).get("carpeta_comfyui")
    else:
        sal["referencia"]["civitai"] = {
            "modelo_id": _valor_entrada(entrada),
            "version_id": str(preparado.get("version"))
            if preparado.get("version")
            else None,
            "file_id": str(preparado["file_id"]) if preparado.get("file_id") is not None else None,
            "air": None,
        }
    if isinstance(preparado.get("permisos"), dict):   # E2E: los permisos del modelo de Civitai, como en la ficha
        sal["permisos_civitai"] = preparado["permisos"]
    clas = preparado.get("clasificacion") or {}
    sal["sidecar"] = _sidecar_plan(preparado, clas)
    modalidad = preparado.get("modalidad")
    sal["motor"] = {"id": clas.get("motor"), "version": None, "instalado": None, "modalidad": modalidad,
                    "instalable": None, "motivo": None}
    sin_motor = None
    if clas.get("formato") == "pesos-motor":   # Pesos de un motor concreto, no se elige por modalidad
        from . import motores
        ident = clas.get("motor")
        sal["motor"] = {"id": ident, "version": motores.version_instalada(ident) if motores.instalado(ident) else None,
                        "instalado": motores.instalado(ident), "modalidad": modalidad,
                        "instalable": motores.instalable(ident), "motivo": None}
        if sal["motor"]["instalado"] is False and motores.sin_respuesta(ident):
            # Sin respuesta de su almacenamiento no se sabe si está instalado: nunca se propone reinstalarlo.
            sal["motor"].update(instalado=None, motivo="el almacenamiento del motor no responde")
    elif modalidad in MODALIDADES_GENERACION:
        # El motor sale de la modalidad (ComfyUI para imagen y vídeo; los checkpoints y LoRA de un solo archivo van
        # siempre a ComfyUI). Sin motor instalado ni instalable desde el gestor: no_disponible, nunca se descarga.
        from . import motores
        eleccion = motores.para_modalidad(modalidad, preparado.get("base_motor"))
        sal["motor"] = {"id": eleccion["id"],
                        "version": motores.version_instalada(eleccion["id"]) if eleccion["instalado"] else None,
                        "instalado": eleccion["instalado"], "modalidad": modalidad,
                        "instalable": eleccion["instalable"], "motivo": eleccion["motivo"]}
        if not eleccion["id"] or not (eleccion["instalado"] or eleccion["instalable"]):
            sin_motor = eleccion["motivo"] or f"no hay motor para {modalidad}"
    elif clas.get("tipo") == "chat" and clas.get("formato") in ("gguf", "mlx") and not clas.get("motor"):
        # E2E: antes `motor.id` salía null en los planes de chat. Es el motor con el que se probará primero; la
        # prueba del alta mide cada candidato instalado y se queda con el más rápido.
        from . import motores
        cands = [i for i, _, instalado in motores.candidatos(clas["formato"], "chat") if instalado]
        cands.sort(key=lambda i: i != {"gguf": "llamacpp"}.get(clas["formato"]))
        if cands:
            sal["motor"] = {"id": cands[0], "version": motores.version_instalada(cands[0]), "instalado": True,
                            "modalidad": modalidad, "instalable": None,
                            "motivo": "se prueba con cada motor instalado que lo sirve y se queda el más rápido"
                                      + (f" ({', '.join(cands)})" if len(cands) > 1 else ""),
                            "candidatos": cands}
    elif modalidad == "otro":
        sin_motor = "recurso sin modalidad que sirva un motor (flujo de trabajo, comodines u otro)"
    sal["encaje"], cuenta = _encaje_del_plan(preparado, api=api)
    sal["compatibilidad"] = _compatibilidad(sal["encaje"], cuenta)
    sal["pasos"], sal["pasos_omitidos"] = _pasos(sal["motor"])
    if sin_motor:
        sal["estado"] = "no_disponible"
        sal["error"] = {"codigo": "sin_motor", "mensaje": sin_motor}
    elif sal["encaje"]["razon"] in encaje.SIN_DESCARGA_ENTERA:
        sal["estado"] = "no_disponible"
        sal["error"] = {"codigo": sal["encaje"]["razon"], "mensaje": idioma.texto(f"plan_{sal['encaje']['razon']}")}
    elif sin_espacio:
        sal["estado"] = "error"
        sal["error"] = {
            "codigo": "espacio",
            "mensaje": (
                f"El destino necesita {cantidades.disco(necesarios)} y solo quedan {cantidades.disco(disponibles)}"
                " libres; libera espacio o elige otro destino."
            ),
        }
    else:
        sal["estado"] = "listo" if ruta else "no_disponible"
    if sal["estado"] == "listo":
        contenido = {k: v for k, v in sal.items() if k not in ("plan_id", "expira_en")}
        rec = planes.guardar(contenido, ahora=ahora)
        sal["plan_id"], sal["expira_en"] = rec["plan_id"], rec["expira_en"]
        # Aditivo: la huella que `plan ejecutar` exige en su confirmación. Se añade después de guardar: no
        # forma parte del contenido que la calcula.
        sal["huella"] = rec["huella"]
    return sal
