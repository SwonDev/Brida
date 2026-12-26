"""Alta automática de un modelo de chat descargado.

1. Spec común: contexto que cabe (misma fórmula que la guardia), KV por token, pesos, visión, mapa de
   razonamiento deducido de la plantilla y muestreo de `generation_config.json`.
2. Una spec por cada motor instalado que sirve ese formato (registro `motores.json`).
3. Prueba SIN publicar de cada una (`motores_prueba.probar_spec` → `mcode-servidor --probar-spec`): no aparece
   en ningún harness hasta que funciona, y la prueba nunca desplaza ni corta a otro modelo.
4. Se publica como siempre: el override con los motores que pasaron (`motores{}`) y `motor_elegido` = el más
   rápido medido; `ai.gestor-modelos-app.modelos-autodetectar` → `modelos-sincronizar` lo lleva a todos los harnesses.
   En modo aislado (GESTOR_PRUEBA) solo se regenera el catálogo aislado: nunca se toca el overrides real.
Si la memoria está ocupada, queda «pendiente de prueba» y el vigilante lo reintenta cuando todo está ocioso.
"""
from __future__ import annotations

import glob
import json
import os
import re
import subprocess
import sys
import time

from . import (ajuste, bibliotecas, cantidades, evidencia_motores, hardware, motores, perfil_rendimiento, plantillas,
               prueba_vision, rutas, trabajos, util)

H = rutas.H
PENDIENTES = rutas.estado("pendientes.json")
ENLACES_MLX = os.path.join(rutas.PRUEBA, "modelos-mlx") if rutas.aislado() else f"{H}/.minimax/modelos-mlx"
ENTORNO_HF = {"HF_HUB_OFFLINE": "1", "DO_NOT_TRACK": "1", "HF_HUB_DISABLE_TELEMETRY": "1"}


def _catalogo_script():
    """mcode-catalogo como módulo, para reutilizar su lector de cabeceras GGUF y su KV por token."""
    import importlib.util
    from importlib.machinery import SourceFileLoader
    sys.dont_write_bytecode = True
    _cargador = SourceFileLoader("mcode_catalogo", rutas.orden_propia("mcode-catalogo"))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("mcode_catalogo", _cargador))
    _cargador.exec_module(modulo)
    return modulo


def ident_para(repo: str, existentes: set[str]) -> str:
    """Mismo criterio que «Activar» un detectado (modelos-control), sin pisar ningún id existente."""
    base = re.sub(r"[^a-z0-9.]+", "-", repo.split("/")[-1].lower()).strip("-.")
    base = re.sub(r"-(gguf|mlx)$", "", base)[:60]   # el formato no forma parte del nombre (como mcode-catalogo)
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,63}", base) or ".." in base:
        raise ValueError(f"«{repo}» no da un nombre de modelo válido")
    ident, n = base, 2
    while ident in existentes:
        ident, n = f"{base}-{n}", n + 1
    return ident


class NoCabe(motores.SinMotor):
    """El modelo no entra en la memoria de este Mac ni con el contexto mínimo: repetir el alta no lo cambia."""


def _leer(ruta: str):
    return util.leer_json(ruta, None)


def _plantilla(snapshot: str, gguf: str | None) -> str:
    tc = _leer(os.path.join(snapshot, "tokenizer_config.json")) or {}
    t = tc.get("chat_template")
    if isinstance(t, list):   # varias plantillas con nombre: la «default»
        t = next((x.get("template") for x in t if x.get("name") == "default"), None) or (t[0] or {}).get("template")
    if not t and os.path.isfile(os.path.join(snapshot, "chat_template.jinja")):
        try:
            with open(os.path.join(snapshot, "chat_template.jinja"), encoding="utf-8", errors="replace") as f:
                t = f.read()
        except OSError:
            t = None
    if not t and gguf:
        try:
            t = _catalogo_script()._cabecera_gguf(gguf).get("tokenizer.chat_template")
        except Exception:
            t = None
    return t or ""


def comunes(ident: str, formato: str, snapshot: str, archivos: dict, vision: bool, perfil: dict) -> dict:
    """Lo que comparten todos los motores de un modelo nuevo."""
    gguf = os.path.join(snapshot, archivos["gguf"]) if archivos.get("gguf") else None
    config = _leer(os.path.join(snapshot, "config.json")) or {}
    meta = {}
    if gguf:
        pesos = sum(os.path.getsize(p) for p in glob.glob(re.sub(r"-00001-of-(\d{5})\.gguf$", r"-*-of-\1.gguf", gguf))
                    or [gguf])
        kv, fuente = _catalogo_script().kv_por_token_de(ident, gguf)
        meta = _catalogo_script()._cabecera_gguf(gguf)
        arq = meta.get("general.architecture", "")
        ctx_modelo = int(meta.get(f"{arq}.context_length") or 32768)
    else:
        pesos = sum(os.path.getsize(os.path.join(snapshot, f)) for f in os.listdir(snapshot) if f.endswith(".safetensors"))
        kv, fuente = ajuste.kv_kib_por_token(config)
        ctx_modelo = int(ajuste.contexto_del_config(config))
    pesos_gib = round(pesos / 1024**3, 1)
    ctx = ajuste.contexto_que_cabe(pesos_gib, kv, ctx_modelo, perfil)
    if not ctx:
        raise NoCabe(f"no cabe en este Mac ni con 32K de contexto ({cantidades.memoria(pesos_gib)} de pesos)")
    memoria = ajuste.memoria_gib(pesos_gib, kv, ctx)
    c = {"vision": bool(vision), "contexto": ctx, "contexto_max": min(ctx_modelo, 1048576),
         "ventana_harness": ctx, "compactar_en": ctx * 3 // 4, "parallel_slots": 1, "espera_s": 300,
         "pesos_gib": pesos_gib, "kv_kib_por_token": round(kv, 1),
         "kv_fuente": f"{fuente} (alta automática del gestor v2, {time.strftime('%F')})"}
    if memoria > perfil["ram_gib"] * 0.4:
        # Como Hy4 y Qwen3.8 (puestos a mano): un modelo grande no convive con otro servidor compartido, porque
        # los motores reservan KV y caché al generar y el otro se quedaría sin memoria de Metal.
        c["exclusivo"] = True
    plantilla = _plantilla(snapshot, gguf)
    mapa = plantillas.razonamiento_plantilla(plantilla)
    if not mapa and plantilla and (raros := plantillas.controles_desconocidos(plantilla)):
        # Controles que no reconocemos: aquí sí hace falta razonar. Validado contra la plantilla.
        from . import agente
        mapa = agente.mapa_razonamiento(plantilla, raros)
        if mapa:
            c["razonamiento_fuente"] = "deducido por un modelo local de la plantilla (validado)"
    if mapa:
        c["razonamiento_plantilla"] = mapa
    muestreo = plantillas.muestreo(_leer(os.path.join(snapshot, "generation_config.json")) or {})
    fuente_muestreo = "generation_config" if muestreo else None
    if not muestreo and meta:
        muestreo = plantillas.muestreo_gguf(meta)
        if muestreo:
            fuente_muestreo = "gguf"
    if not muestreo and os.path.isfile(os.path.join(snapshot, "README.md")):
        from . import agente
        try:
            with open(os.path.join(snapshot, "README.md"), encoding="utf-8", errors="replace") as f:
                ficha = f.read()
        except OSError:
            ficha = ""
        if re.search(r"temperature|top_p|top_k", ficha, re.I):
            muestreo = agente.muestreo_de_ficha(ficha) or {}
            if muestreo:
                fuente_muestreo = "ficha"
    if muestreo:
        c["sampling"] = muestreo
        c["sampling_fuente"] = fuente_muestreo
    return c


def specs_por_motor(ident: str, formato: str, snapshot: str, archivos: dict) -> dict[str, dict]:
    """La parte propia de cada motor instalado que sabe servir `formato` (las mismas claves que usa el catálogo)."""
    res = {}
    for motor_id, _, instalado in motores.candidatos(formato, "chat"):
        if not instalado:
            continue
        binario = motores.binario(motor_id)
        if motor_id == "omlx":
            res[motor_id] = {"motor": "omlx", "binario": binario, "ruta": snapshot}
        elif motor_id == "mtplx":
            res[motor_id] = {"motor": "mtplx", "requiere_fork": False, "binario": binario, "ruta": snapshot,
                             "medir": False, "entorno": dict(ENTORNO_HF)}
        elif motor_id == "mlx-serve":
            # mlx-serve toma el id del nombre de la carpeta: enlace con el id del catálogo (como Inkling). Con un
            # GGUF necesita una CARPETA (con un archivo da «NotDir»): una carpeta propia con enlaces a sus partes.
            os.makedirs(ENLACES_MLX, exist_ok=True)
            enlace = os.path.join(ENLACES_MLX, ident)
            if archivos.get("gguf"):
                destino = os.path.join(snapshot, archivos["gguf"])
                if os.path.islink(enlace):
                    os.unlink(enlace)
                os.makedirs(enlace, exist_ok=True)
                partes = glob.glob(re.sub(r"-00001-of-(\d{5})\.gguf$", r"-*-of-\1.gguf", destino)) or [destino]
                for parte in partes + ([os.path.join(snapshot, archivos["mmproj"])] if archivos.get("mmproj") else []):
                    nombre = os.path.join(enlace, os.path.basename(parte))
                    if not os.path.lexists(nombre):
                        os.symlink(parte, nombre)
            else:
                destino = snapshot
                if os.path.lexists(enlace) and os.path.realpath(enlace) != os.path.realpath(destino):
                    os.unlink(enlace)
                if not os.path.lexists(enlace):
                    os.symlink(destino, enlace)
            res[motor_id] = {"motor": "mlx-serve", "requiere_fork": False, "binario": binario, "ruta": enlace,
                             "pesos": destino, "medir": False}
        elif motor_id == "llamacpp" and archivos.get("gguf"):
            spec = {"motor": "llamacpp", "requiere_fork": False, "binario": binario,
                    "pesos": os.path.join(snapshot, archivos["gguf"]), "n_gpu_layers": 999}
            if archivos.get("mmproj"):
                spec["mmproj"] = os.path.join(snapshot, archivos["mmproj"])
            res[motor_id] = spec
        elif motor_id == "rapid-mlx":
            res[motor_id] = {"motor": "rapid-mlx", "requiere_fork": False, "binario": binario, "ruta": snapshot}
        elif motor_id in ("qwegn", "vllm-mlx"):
            res[motor_id] = {"motor": motor_id, "binario": binario, "ruta": snapshot}
        elif motor_id == "uzu":
            from . import lanzador_uzu
            if plantilla := lanzador_uzu.plantilla_de(snapshot):
                res[motor_id] = {"motor": "uzu", "requiere_fork": False, "binario": binario, "ruta": snapshot,
                                 "plantilla": plantilla}
        elif motores.registro()[motor_id].get("descriptor"):   # integrado automáticamente: adaptador genérico
            ruta = os.path.join(snapshot, archivos["gguf"]) if archivos.get("gguf") else snapshot
            res[motor_id] = {"motor": motor_id, "adaptador": "generico", "binario": binario, "ruta": ruta}
    return res


def gemelo_de_mirai(repo: str) -> str | None:
    """El modelo ya dado de alta del que este checkpoint de Mirai es otra cuantización: mismo nombre sin el sufijo de
    tamaño de Mirai. Solo repositorios oficiales y coincidencias exactas; ante la duda es un modelo nuevo (un tercero
    con el mismo nombre no puede colar sus pesos en un modelo que ya se usa)."""
    if not repo.startswith("trymirai/"):
        return None

    def llano(texto: str) -> str:
        return re.sub(r"[^a-z0-9]", "", texto.lower())

    base = llano(re.sub(r"-(?:XS|S|M|L|Dash)$", "", repo.rsplit("/", 1)[-1]))
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    return next((i for i, e in over.items() if llano(i) == base and isinstance(e, dict) and e.get("motores")), None)


def _sumar_uzu(ident: str, entrada: dict, uzu: dict) -> str:
    """uzu entra como un motor más del modelo existente sin cambiar el elegido: decide la comparativa de motores, con
    medidas de este equipo y su política de siempre."""
    reemplazar_override(ident, {**entrada, "motores": {**entrada["motores"], "uzu": uzu}})
    publicar()
    quitar_pendiente(ident)
    from . import comparativa_motores
    comparativa_motores.programar(ident, "checkpoint de Mirai nuevo para uzu")
    return f"uzu añadido a «{ident}»: la comparativa de motores decide si lo sustituye"


# ── Overrides (con cerrojo: el menú también los escribe) ─────────────────────────────────────────────
def escribir_override(ident: str, entrada: dict) -> None:
    os.makedirs(os.path.dirname(rutas.OVERRIDES), exist_ok=True)
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        over = util.leer_json(rutas.OVERRIDES, {}) or {}
        if ident in over:
            raise ValueError(f"ya hay un modelo «{ident}» en los overrides")
        over[ident] = entrada
        tmp = rutas.OVERRIDES + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(over, f, indent=2, ensure_ascii=False)
        os.replace(tmp, rutas.OVERRIDES)


def reemplazar_override(ident: str, entrada: dict) -> None:
    """Sustituye (no añade) la entrada de `ident` en los overrides, con el mismo cerrojo y de forma atómica."""
    os.makedirs(os.path.dirname(rutas.OVERRIDES), exist_ok=True)
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        over = util.leer_json(rutas.OVERRIDES, {}) or {}
        if ident not in over:
            raise ValueError(f"«{ident}» no está en los overrides: no hay entrada que sustituir")
        over[ident] = entrada
        tmp = rutas.OVERRIDES + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(over, f, indent=2, ensure_ascii=False)
        os.replace(tmp, rutas.OVERRIDES)


def _cambiar_rutas(valor, viejo: str, nuevo: str):
    """Copia de `valor` con la carpeta de la instantánea vieja cambiada por la nueva en todas las cadenas."""
    if isinstance(valor, str):
        return nuevo + valor[len(viejo):] if valor == viejo or valor.startswith(viejo + "/") else valor
    if isinstance(valor, dict):
        return {k: _cambiar_rutas(v, viejo, nuevo) for k, v in valor.items()}
    if isinstance(valor, list):
        return [_cambiar_rutas(v, viejo, nuevo) for v in valor]
    return valor


def _repuntar_enlaces_mlx(ident: str, viejo: str, nuevo: str) -> list[tuple[str, str]]:
    """Los enlaces de mlx-serve (`ENLACES_MLX/<id>`: un enlace a la carpeta o una carpeta de enlaces a las partes
    del GGUF) que apuntan a la instantánea vieja pasan a la nueva. Devuelve [(enlace, destino anterior)] para
    poder deshacerlo."""
    hechos = []
    base = os.path.join(ENLACES_MLX, ident)
    enlaces = [base] if os.path.islink(base) else (
        [os.path.join(base, n) for n in sorted(os.listdir(base))] if os.path.isdir(base) else [])
    for e in enlaces:
        if not os.path.islink(e):
            continue
        destino = os.readlink(e)
        if destino == viejo or destino.startswith(viejo + "/"):
            tmp = e + ".nuevo"
            if os.path.lexists(tmp):
                os.unlink(tmp)
            os.symlink(nuevo + destino[len(viejo):], tmp)
            os.replace(tmp, e)
            hechos.append((e, destino))
    return hechos


def _deshacer_enlaces(hechos) -> None:
    for e, destino in hechos:
        tmp = e + ".nuevo"
        if os.path.lexists(tmp):
            os.unlink(tmp)
        os.symlink(destino, tmp)
        os.replace(tmp, e)


def actualizar(ident: str, repo: str, sha: str, snapshot: str, origen: dict, al_progreso=None,
               trabajo: str | None = None) -> dict:
    """La revisión nueva SUSTITUYE la entrada del catálogo con el MISMO id y conserva el contexto, el motor elegido
    y los ajustes. Se prueba con ese motor. Si pasa: override atómico y la anterior sigue en disco (la app ofrece
    borrarla con huella). Si falla: todo vuelve a la anterior (`revertido`). Si se aplaza (memoria ocupada):
    queda pendiente y la reintenta el vigilante."""
    import motores_prueba
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    entrada = over.get(ident)
    if not isinstance(entrada, dict):
        return {"estado": "fallo", "ident": ident, "revertido": True,
                "detalle": f"«{ident}» no lo dio de alta el gestor: no se actualiza en el sitio"}
    od = entrada.get("origen_descarga") or {}
    viejo_sha = od.get("commit")
    viejo = bibliotecas.snapshot(repo, str(viejo_sha))
    if od.get("repo") != repo or not re.fullmatch(r"[0-9a-f]{40}", str(viejo_sha or "")) or viejo_sha == sha:
        return {"estado": "fallo", "ident": ident, "revertido": True,
                "detalle": "la entrada no corresponde a ese repositorio o ya está en esa revisión"}
    motor = entrada.get("motor_elegido") or entrada.get("motor")
    from . import mejoras_modelo
    nueva = _cambiar_rutas(entrada, viejo, snapshot)
    mejoras_modelo.adaptar(ident, nueva, viejo, snapshot)
    spec_motor = (nueva.get("motores") or {}).get(motor)
    if not isinstance(spec_motor, dict):
        return {"estado": "fallo", "ident": ident, "revertido": True, "detalle": f"sin la parte del motor «{motor}»"}
    if al_progreso:
        al_progreso(f"probando la revisión nueva de {ident} con {motor} (el mismo motor y el mismo contexto)")
    hechos = _repuntar_enlaces_mlx(ident, viejo, snapshot) if motor == "mlx-serve" else []
    base = {k: v for k, v in nueva.items() if k not in ("motores", "notas", "origen_descarga", "motor_elegido",
                                                         "tok_s_medido", "origen", "compartido")}
    try:
        estado, detalle, tok = motores_prueba.probar_spec({**base, **spec_motor}, ident)
    except trabajos.Cancelada:
        _deshacer_enlaces(hechos)
        raise
    except Exception as e:   # noqa: BLE001
        estado, detalle, tok = "fallo", type(e).__name__, None
    if estado != "ok":
        _deshacer_enlaces(hechos)   # la anterior sigue intacta: el catálogo no se ha tocado
        if estado == "aplazada":
            guardar_pendiente(ident, {"tipo": "actualizacion", "repo": repo, "sha": sha, "snapshot": snapshot,
                                      "origen": origen, "trabajo": trabajo})
            return {"estado": "pendiente", "ident": ident,
                    "detalle": f"revisión nueva descargada y pendiente de prueba: {detalle}"}
        quitar_pendiente(ident)
        return {"estado": "fallo", "ident": ident, "revertido": True,
                "detalle": f"la revisión nueva no pasó la prueba con {motor} ({detalle}); se mantiene la anterior"}
    if motor != "mlx-serve":
        _repuntar_enlaces_mlx(ident, viejo, snapshot)   # los demás motores de la entrada, a la nueva también
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        # Los de ahora, no los de antes de la prueba: durante esos minutos la persona pudo cambiar algo o borrarlo.
        ajustes = util.leer_json(rutas.OVERRIDES, {}) or {}
        actual = ajustes.get(ident)
        if isinstance(actual, dict):
            nueva = _cambiar_rutas(actual, viejo, snapshot)
            piezas = mejoras_modelo.adaptar(ident, nueva, viejo, snapshot)
            archivos = [a for a in (origen or {}).get("archivos") or (nueva.get("origen_descarga") or {}).get("archivos") or []
                        if a not in _retirados(actual, nueva)]
            nueva["origen_descarga"] = {**od, **{k: v for k, v in (origen or {}).items() if k in ("licencia", "fecha")},
                                        "archivos": archivos, "commit": sha, "anterior": viejo_sha}
            propio = (nueva.get("motores") or {}).get(motor) or spec_motor
            nueva.setdefault("motores", {})[motor] = {**propio, "tok_s_medido": tok}
            if (nueva.get("motor_elegido") or nueva.get("motor")) == motor:
                nueva["tok_s_medido"] = tok
            nueva["notas"] = (str(actual.get("notas") or "") + f" Actualizado a {sha[:12]} el {time.strftime('%F')} "
                              f"({motor} {tok} tok/s); la revisión anterior sigue en disco.").strip()
            ajustes[ident] = nueva
            util.guardar_json(rutas.OVERRIDES, ajustes)
    if not isinstance(actual, dict):
        quitar_pendiente(ident)
        return {"estado": "fallo", "ident": ident, "revertido": True, "detalle": f"«{ident}» se eliminó durante la prueba"}
    mejoras_modelo.anotar_version(ident, piezas, motor, tok)
    publicar()
    quitar_pendiente(ident)
    return {"estado": "ok", "ident": ident, "anterior": {"revision": viejo_sha, "ruta": viejo},
            "detalle": f"{ident} actualizado a {sha[:12]} con {motor} ({tok} tok/s); la anterior sigue en disco"}


def _retirados(antes: dict, despues: dict) -> set[str]:
    """Los archivos que dejan de contar al retirar una pieza que la versión nueva no trae."""
    def suyos(entrada: dict) -> set[str]:
        return set((entrada.get("origen_descarga") or {}).get("archivos") or [])
    return suyos(antes) - suyos(despues)


def publicar() -> None:
    """Fuera del modo aislado no hace falta nada más: escribir el override dispara la sincronización de
    siempre (WatchPaths de ai.gestor-modelos-app.modelos-autodetectar). En modo aislado se regenera solo el catálogo aislado."""
    if not rutas.aislado():
        return
    entorno = {**os.environ, "MODELOS_OVERRIDES": rutas.OVERRIDES, "MODELOS_CATALOGO_SALIDA": rutas.CATALOGO,
               "MODELOS_SERVICIOS": rutas.SERVICIOS}
    subprocess.run([rutas.orden_propia("mcode-catalogo")], env=entorno, capture_output=True, timeout=300)


def existentes() -> set[str]:
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    return set(cat.get("modelos", cat)) | set(over)


def guardar_pendiente(ident: str, datos: dict) -> None:
    with util.cerrojo(PENDIENTES + ".lock"):
        p = util.leer_json(PENDIENTES, {}) or {}
        previo = p.get(ident) or {}
        p[ident] = {**previo, **datos, "intentos": int(previo.get("intentos") or 0) + 1,
                    "desde": previo.get("desde") or time.time()}
        util.guardar_json(PENDIENTES, p)


def quitar_pendiente(ident: str) -> None:
    with util.cerrojo(PENDIENTES + ".lock"):
        p = util.leer_json(PENDIENTES, {}) or {}
        if p.pop(ident, None) is not None:
            util.guardar_json(PENDIENTES, p)


def _mejor_motor(ident: str, base: dict, specs: dict, tok_s: dict) -> tuple[str, str]:
    """El mejor de los que han pasado su prueba de arranque. Si ninguno ha demostrado que ve las imágenes de un modelo
    que las ve, se elige igualmente, porque sin motor no se podría usar, y el texto lo avisa."""
    ficha = {**base, "motores": specs}
    elegido = min(tok_s, key=lambda m: prueba_vision.orden(ident, ficha, m, tok_s[m] or 0))
    if prueba_vision.elegible(ident, ficha, elegido):
        return elegido, ""
    return elegido, ". " + prueba_vision.motivo(elegido, prueba_vision.resultado(ident, ficha, elegido))


def dar_de_alta(repo: str, sha: str, snapshot: str, formato: str, archivos: dict, vision: bool, origen: dict,
                ident: str | None = None, al_progreso=None, trabajo: str | None = None,
                concurrente: bool = False) -> dict:
    """Prueba el modelo con cada motor instalado compatible y lo publica con los que pasan.
    Devuelve {"estado": "ok"|"pendiente"|"fallo", "ident", "detalle", "resultados"}.

    `concurrente`: si otro modelo está respondiendo, se mide igualmente (sin desplazar a nadie). La entrada
    lleva `medida_concurrente` y queda una nueva medida en limpio pendiente (`tipo: remedir`), que el vigilante
    hace cuando nadie responde."""
    import motores_prueba
    rutas.exigir_nvme()
    perfil = hardware.perfil()
    ident = ident or (gemelo_de_mirai(repo) if formato == "mirai" else None) or ident_para(repo, existentes())
    base = comunes(ident, formato, snapshot, archivos, vision, perfil)
    specs = specs_por_motor(ident, formato, snapshot, archivos)
    if not specs:
        quitar_pendiente(ident)
        return {"estado": "fallo", "ident": ident, "resultados": {},
                "detalle": f"ningún motor instalado sabe servir el formato «{formato}»"}
    resultados = {}
    for motor_id, spec in specs.items():
        if al_progreso:
            al_progreso(f"probando {ident} con {motores.registro()[motor_id]['nombre']}")
        antes = evidencia_motores.identidad({**base, **spec}, motor_id)
        estado, detalle, tok = motores_prueba.probar_spec({**base, **spec}, ident, concurrente=concurrente)
        if estado == "fallo" and base["contexto"] > 32768:
            # ¿Por qué falló? Si es memoria, se reintenta una vez con la mitad de contexto.
            from . import agente
            cola = ""
            try:
                cola = open(f"{os.path.dirname(motores_prueba.REGISTRO)}/prueba-{spec['motor']}.log",
                            encoding="utf-8", errors="replace").read()[-4000:]
            except OSError:
                pass
            diag = agente.diagnosticar(motor_id, formato, cola) or (
                {"accion": "menos_contexto"} if re.search(r"Insufficient Memory|out of memory|OOM", cola, re.I) else {})
            if diag.get("accion") == "menos_contexto":
                menor = {**base, "contexto": base["contexto"] // 2, "ventana_harness": base["contexto"] // 2,
                         "compactar_en": base["contexto"] // 2 * 3 // 4}
                estado, detalle, tok = motores_prueba.probar_spec({**menor, **spec}, ident, concurrente=concurrente)
                if estado == "ok":
                    base = menor
        if estado == "ok":
            evidencia_motores.anotar(ident, {**base, **spec}, motor_id, evidencia_motores.TEXTO, True, antes=antes)
        resultados[motor_id] = {"estado": estado, "detalle": detalle, "tok_s": tok}
    buenos = {m: r for m, r in resultados.items() if r["estado"] == "ok"}
    if not buenos:
        if any(r["estado"] == "aplazada" for r in resultados.values()):
            guardar_pendiente(ident, {"tipo": "chat", "repo": repo, "sha": sha, "snapshot": snapshot,
                                      "formato": formato, "archivos": archivos, "vision": vision, "origen": origen,
                                      "trabajo": trabajo, "resultados": resultados})
            return {"estado": "pendiente", "ident": ident, "resultados": resultados,
                    "detalle": "descargado y pendiente de prueba: se probará cuando la memoria esté libre",
                    "memoria_gib": ajuste.memoria_gib(base["pesos_gib"], base["kv_kib_por_token"], base["contexto"])}
        quitar_pendiente(ident)   # un fallo de verdad no se reintenta cada 10 min
        return {"estado": "fallo", "ident": ident, "resultados": resultados,
                "detalle": "; ".join(f"{m}: {r['detalle']}" for m, r in resultados.items())}
    elegido, aviso_vision = _mejor_motor(ident, base, specs, {m: r["tok_s"] for m, r in buenos.items()})
    mots = {m: {**specs[m], "tok_s_medido": buenos[m]["tok_s"]} for m in buenos}
    previa = (util.leer_json(rutas.OVERRIDES, {}) or {}).get(ident) if formato == "mirai" else None
    if previa and previa.get("motores"):
        uzu = {**mots["uzu"], "pesos_gib": base["pesos_gib"]}
        return {"estado": "ok", "ident": ident, "resultados": resultados, "detalle": _sumar_uzu(ident, previa, uzu)}
    entrada = {**base, "motores": mots, "motor_elegido": elegido, "tok_s_medido": buenos[elegido]["tok_s"],
               "origen_descarga": origen, "origen_motor": "auto",
               "notas": (f"{repo} @ {sha[:12]} ({origen.get('licencia') or 'licencia sin indicar'}), dado de alta "
                         f"solo por el gestor el {time.strftime('%F')}: "
                         + ", ".join(f"{m} {buenos[m]['tok_s']} tok/s" for m in buenos) + ".")}
    concurrencia = sorted({r["detalle"].rsplit("medida con carga concurrente: ", 1)[1].rstrip(")").replace(
        " respondiendo", "") for r in buenos.values() if "medida con carga concurrente: " in (r["detalle"] or "")})
    if concurrencia:
        entrada["medida_concurrente"] = {"fecha": time.strftime("%F %T"), "con": ", ".join(concurrencia),
                                         "motor_elegido_por_medida": elegido}
        entrada["notas"] += " Medida con carga concurrente: se repetirá en limpio."
    for campo in ("contexto", "parallel_slots"):
        perfil_rendimiento.anotar_origen(entrada, campo, perfil_rendimiento.BRIDA)
    escribir_override(ident, entrada)
    publicar()
    quitar_pendiente(ident)
    if concurrencia:
        guardar_pendiente(ident, {"tipo": "remedir", "trabajo": None})
    return {"estado": "ok", "ident": ident, "resultados": resultados,
            "detalle": f"{ident} dado de alta con {elegido} ({buenos[elegido]['tok_s']} tok/s"
                       + (", medida con carga concurrente; se repetirá en limpio)" if concurrencia else ")") + aviso_vision}


def remedir(ident: str) -> dict:
    """La nueva medida en limpio de un alta medida con carga concurrente: solo cuando nadie responde. Actualiza los
    tok/s de cada motor y, si el usuario no cambió el motor elegido desde el alta, se queda el más rápido."""
    import motores_prueba
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    entrada = over.get(ident)
    if not isinstance(entrada, dict) or not isinstance(entrada.get("medida_concurrente"), dict):
        quitar_pendiente(ident)
        return {"estado": "ok", "ident": ident, "detalle": "ya no hay nada que medir en limpio"}
    base = {k: v for k, v in entrada.items()
            if k not in ("motores", "motor_elegido", "tok_s_medido", "origen_descarga", "notas", "medida_concurrente")}
    medidos = {}
    for motor_id, spec in (entrada.get("motores") or {}).items():
        spec = {k: v for k, v in spec.items() if k != "tok_s_medido"}
        antes = evidencia_motores.identidad({**base, **spec}, motor_id)
        estado, detalle, tok = motores_prueba.probar_spec({**base, **spec}, ident)
        if estado == "aplazada":
            return {"estado": "pendiente", "ident": ident, "detalle": f"medida en limpio aplazada: {detalle}"}
        evidencia_motores.anotar(ident, {**base, **spec}, motor_id, evidencia_motores.TEXTO, estado == "ok", antes=antes)
        if estado == "ok":
            medidos[motor_id] = tok
    if not medidos:
        return {"estado": "pendiente", "ident": ident, "detalle": "ningún motor pasó la medida en limpio"}
    nuevo = dict(entrada)
    nuevo["motores"] = {m: {**s, "tok_s_medido": medidos.get(m, s.get("tok_s_medido"))}
                        for m, s in (entrada.get("motores") or {}).items()}
    if entrada.get("motor_elegido") == entrada["medida_concurrente"].get("motor_elegido_por_medida"):
        nuevo["motor_elegido"] = _mejor_motor(ident, base, entrada["motores"], medidos)[0]
    nuevo["tok_s_medido"] = nuevo["motores"][nuevo["motor_elegido"]].get("tok_s_medido")
    nuevo.pop("medida_concurrente", None)
    nuevo["notas"] = str(entrada.get("notas") or "").replace(" Medida con carga concurrente: se repetirá en limpio.",
                                                             "") + f" Medida en limpio el {time.strftime('%F')}."
    reemplazar_override(ident, nuevo)
    publicar()
    quitar_pendiente(ident)
    return {"estado": "ok", "ident": ident,
            "detalle": f"{ident}: medida en limpio, {nuevo['motor_elegido']} a {nuevo['tok_s_medido']} tok/s"}


def reintentar(ident: str, p: dict, *, al_progreso=None, concurrente: bool = False, instalar_motor: bool = True) -> dict:
    """Vuelve a probar lo que esperaba y lleva el resultado a su trabajo, para que nada se quede en «pendiente». Si la persona
    cancela, sale `trabajos.Cancelada` y lo que esperaba sigue esperando."""
    from . import descargas, imagen, mejoras_modelo
    trabajo = p.get("trabajo")
    try:
        if p.get("tipo") == "imagen":
            r = imagen.dar_de_alta(p["archivo"], p["origen"], ident=ident, trabajo=trabajo, instalar_motor=instalar_motor)
        elif p.get("tipo") == "remedir":   # la medida en limpio de un alta medida con carga concurrente
            r = remedir(ident)
        elif p.get("tipo") == "actualizacion":   # La prueba de una actualización aplazada
            r = actualizar(ident, p["repo"], p["sha"], p["snapshot"], p.get("origen") or {}, al_progreso=al_progreso,
                           trabajo=trabajo)
        elif p.get("tipo") == "mejora":
            r = mejoras_modelo.aplicar(ident, p["clase"], p["ruta"], al_progreso=al_progreso, trabajo=trabajo,
                                       de_espera=True)
        else:
            r = dar_de_alta(p["repo"], p["sha"], p["snapshot"], p["formato"], p["archivos"], p["vision"], p["origen"],
                            ident=ident, al_progreso=al_progreso, trabajo=trabajo, concurrente=concurrente)
    except trabajos.Cancelada:
        raise
    except Exception as e:   # noqa: BLE001 — una que falla no deja sin probar a las demás
        quitar_pendiente(ident)
        r = {"estado": "fallo", "ident": ident, "detalle": str(e)[:300]}
    if p.get("tipo") == "mejora":
        mejoras_modelo.cerrar(trabajo, r)
    elif trabajo:
        descargas._actualizar(trabajo, estado={"ok": "hecho", "pendiente": "pendiente"}.get(r["estado"], "fallo"),
                              mensaje=r["detalle"], ident=r.get("ident"), revertido=bool(r.get("revertido")),
                              anterior=r.get("anterior"))
    return r


def reintentar_pendientes(al_progreso=None, concurrente: str | None = None) -> list[dict]:
    """Reintenta lo que esperaba memoria. `concurrente`: el id del alta de chat que se puede medir aunque otro modelo esté
    respondiendo."""
    return [reintentar(ident, p, al_progreso=al_progreso, concurrente=ident == concurrente)
            for ident, p in (util.leer_json(PENDIENTES, {}) or {}).items()]
