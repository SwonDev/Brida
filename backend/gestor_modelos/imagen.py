"""Modelos de imagen: catálogo propio, alta, servicio bajo demanda y reposo.

El catálogo de imagen (`~/.gestor-modelos-app/modelos-imagen.json`) está separado del de chat a propósito: si un modelo de
imagen entrase en `modelos-locales.json`, los sincronizadores lo publicarían como modelo de chat en todos los
harnesses. Cada modelo tiene un servicio `<ETIQUETA>.imagen.<id>` (puerto estable desde 8830) que ejecuta
`mcode-servidor --servir-imagen`, con la misma guardia de memoria que los de chat. No arranca solo: lo
enciende el menú (o un cliente) y lo apaga el reposo.
"""
from __future__ import annotations

import os
import re
import time

from . import bibliotecas, procesos, rutas, util

# El menú (cada 15 s) solo lee el catálogo y pregunta a los puertos: `motores` (que trae urllib, 10 ms) y
# `plistlib` se importan en las funciones que los usan.

H = rutas.H
PRIMER_PUERTO = 8830
PREFIJO = rutas.ETIQUETA + ".imagen."
SERVIDOR = rutas.orden_propia("mcode-servidor")


def catalogo() -> dict:
    modelos = util.leer_json(rutas.CATALOGO_IMAGEN, {}).get("modelos")
    return {k: v for k, v in modelos.items() if isinstance(v, dict)} if isinstance(modelos, dict) else {}


def _guardar(modelos: dict) -> None:
    util.guardar_json(rutas.CATALOGO_IMAGEN, {"_nota": "Catálogo de imagen del gestor v2 (nunca entra en el de chat).",
                                              "modelos": modelos})


def ident_de(nombre: str) -> str:
    base = re.sub(r"\.(safetensors|gguf)$", "", nombre, flags=re.I)
    ident = re.sub(r"[^a-z0-9.]+", "-", base.lower()).strip("-.")[:60]
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,63}", ident) or ".." in ident:
        raise ValueError(f"«{nombre}» no da un nombre de modelo válido")
    return ident


def _puerto_libre(modelos: dict, ident: str) -> int:
    if (modelos.get(ident) or {}).get("puerto"):
        return int(modelos[ident]["puerto"])
    usados = {int(m["puerto"]) for m in modelos.values() if m.get("puerto")}
    p = PRIMER_PUERTO
    while p in usados or procesos.escucha(p):
        p += 1
    return p


def spec_de(archivo: str, binario: str, ident: str) -> dict:
    gib = os.path.getsize(archivo) / 1024**3
    raiz_imagen = next((b.imagen for b in bibliotecas.todas() if archivo.startswith(os.path.join(b.imagen, ""))),
                       rutas.IMAGEN)
    return {"motor": "sd-cpp", "binario": binario, "ruta": archivo, "raiz_imagen": raiz_imagen,
            # Estimación prudente: pesos + búferes de cómputo de difusión; se afinará con la medida.
            "pesos_gib": round(gib * 1.25 + 1, 1), "espera_s": 300, "nombre": ident}


def _plist(ident: str, puerto: int) -> bytes:
    import plistlib
    entorno = {"HOME": H, "PATH": rutas.PATH_COMPLETO}
    if rutas.aislado():
        entorno["MODELOS_CATALOGO_IMAGEN"] = rutas.CATALOGO_IMAGEN
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    datos = {"Label": PREFIJO + ident,
             "ProgramArguments": [*lanzador, SERVIDOR, "--servir-imagen", ident, "--puerto", str(puerto)],
             "EnvironmentVariables": entorno, "RunAtLoad": False, "ProcessType": "Interactive",
             "StandardOutPath": f"{rutas.LOGS_SERVICIOS}/imagen-{ident}.log",
             "StandardErrorPath": f"{rutas.LOGS_SERVICIOS}/imagen-{ident}.log"}
    return plistlib.dumps(datos, fmt=plistlib.FMT_XML)


def escribir_servicio(ident: str, puerto: int) -> str | None:
    """Escribe el LaunchAgent y devuelve su ruta, o None si su puerto está en uso y hay que repetirlo después.

    Solo lo carga en launchd fuera del modo aislado."""
    import plistlib
    os.makedirs(rutas.AGENTES, exist_ok=True)
    os.makedirs(rutas.LOGS_SERVICIOS, exist_ok=True)
    ruta = f"{rutas.AGENTES}/{PREFIJO}{ident}.plist"
    nuevo = _plist(ident, puerto)
    if rutas.aislado():
        with open(ruta, "wb") as f:
            f.write(nuevo)
        return ruta
    from . import agentes_brida
    hecho = agentes_brida.publicar(plistlib.loads(nuevo), puerto=puerto)
    if hecho["resultado"] == "error":
        raise RuntimeError(hecho["detalle"])
    return None if hecho["resultado"] == "aplazada" else ruta


def _probador(spec: dict, ident: str):
    import motores_prueba
    return lambda binario: motores_prueba.probar_imagen_spec({**spec, "binario": binario}, ident)[:2]


def dar_de_alta(archivo: str, origen: dict, ident: str | None = None, al_progreso=None,
                trabajo: str | None = None, instalar_motor: bool = True) -> dict:
    """Da de alta un checkpoint de imagen: busca un motor que lo sirva; si no hay ninguno instalado, instala el
    del registro, prueba con una imagen real y lo apunta en el catálogo de imagen con su servicio. Si la
    prueba no se puede hacer ahora, queda pendiente (lo reintenta el vigilante) sin descargar ni tirar nada.

    Sin `instalar_motor`, un modelo al que le falta el motor sigue pendiente y dice cuál instalar."""
    import motores_prueba
    from . import acceso_almacenamiento, alta, motores
    rutas.exigir_nvme()
    ident = ident or ident_de(os.path.basename(archivo))

    def pendiente(detalle: str, cuando: str = "se probará cuando la memoria esté libre") -> dict:
        alta.guardar_pendiente(ident, {"tipo": "imagen", "archivo": archivo, "origen": origen, "trabajo": trabajo})
        return {"estado": "pendiente", "ident": ident,
                "detalle": f"descargado y pendiente de prueba ({detalle}): {cuando}"}

    cands = motores.candidatos("imagen-archivo", "imagen")
    if not cands:
        alta.quitar_pendiente(ident)
        raise motores.SinMotor("ningún motor del registro sirve este modelo de imagen")
    motor_id, _, instalado = cands[0]
    if not instalado and (not instalar_motor or cands[0][1].get("desinstalado")):
        return pendiente(f"falta el motor {cands[0][1]['nombre']}", f"se probará cuando se instale «{motor_id}»")
    binario = motores.binario(motor_id)
    spec = spec_de(archivo, binario or "", ident)
    modelos = catalogo()
    puerto = _puerto_libre(modelos, ident)

    def espera_al_puerto() -> dict:
        return pendiente(f"el puerto {puerto} está en uso", "se terminará cuando quede libre")

    # Antes de la prueba: cada reintento cargaría el modelo y generaría otra imagen para nada.
    if not rutas.aislado() and acceso_almacenamiento.puerto_en_uso(puerto):
        return espera_al_puerto()
    if instalado:
        estado, detalle, segundos = motores_prueba.probar_imagen_spec(spec, ident)
        if estado == "aplazada":
            return pendiente(detalle)
        if estado != "ok":
            alta.quitar_pendiente(ident)
            return {"estado": estado, "detalle": detalle, "ident": ident}
    else:
        libre, motivo = motores_prueba.nadie_trabajando()
        if not libre:   # no se descarga el motor para tirarlo después: primero que haya memoria
            return pendiente(motivo)
        if al_progreso:
            al_progreso(f"no hay ningún motor instalado para este modelo: instalo {cands[0][1]['nombre']}")
        try:
            res = motores.instalar(motor_id, _probador(spec, ident), al_progreso=al_progreso)
        except motores.Aplazada as e:
            return pendiente(str(e))
        except motores.SinMotor:
            alta.quitar_pendiente(ident)
            raise
        binario, detalle = res["ruta"], res["detalle"]
        segundos = None
        m = re.search(r"en (\d+) s \(", detalle or "")
        if m:
            segundos = float(m.group(1))
    entrada = {**spec, "binario": motores.binario(motor_id) or binario,
               "puerto": puerto, "servicio": PREFIJO + ident, "s_por_imagen": segundos, "prueba": detalle,
               "origen": origen, "fecha": time.strftime("%F %T")}
    # Primero el servicio: apuntado en el catálogo sin él, el modelo aparecería listo y no podría arrancar.
    if escribir_servicio(ident, puerto) is None:
        return espera_al_puerto()
    modelos = catalogo()
    modelos[ident] = entrada
    _guardar(modelos)
    alta.quitar_pendiente(ident)
    return {"estado": "ok", "detalle": detalle, "ident": ident, "puerto": puerto}


def enlazar_para_comfyui(archivo: str, carpeta: str = "checkpoints") -> str:
    """Un modelo de imagen descargado de Hugging Face vive en su caché (sin `--local-dir`): se enlaza en
    `<imagen>/<carpeta>/huggingface/` para que ComfyUI (Pixel Spirit Studio) lo vea sin duplicar el archivo."""
    destino_dir = os.path.join(rutas.IMAGEN, carpeta, "huggingface")
    os.makedirs(destino_dir, exist_ok=True)
    enlace = os.path.join(destino_dir, os.path.basename(archivo))
    if os.path.lexists(enlace) and os.path.realpath(enlace) != os.path.realpath(archivo):
        base, ext = os.path.splitext(enlace)
        enlace = f"{base}-{os.path.basename(os.path.dirname(archivo))[:8]}{ext}"
    if not os.path.lexists(enlace):
        bibliotecas.enlazar(archivo, enlace)
    return enlace


def activo(m: dict) -> bool:
    p = int(m.get("puerto") or 0)
    return bool(p) and procesos.escucha(p) and bool((procesos.http_json(p, "/v1/models", 2) or {}).get("data"))


def estado_menu() -> list[dict]:
    res = []
    for ident, m in sorted(catalogo().items()):
        res.append({"id": ident, "puerto": m.get("puerto"), "activo": activo(m),
                    "s_por_imagen": m.get("s_por_imagen"), "base": (m.get("origen") or {}).get("base")})
    return res


def puertos() -> set[int]:
    return {int(m["puerto"]) for m in catalogo().values() if m.get("puerto")}


def cargar(ident: str) -> tuple[bool, str]:
    """Si queda encendido, y lo que se le dice a la persona."""
    import subprocess
    m = catalogo().get(ident)
    if not m:
        return False, f"«{ident}» no está en el catálogo de imagen"
    subprocess.run(["launchctl", "kickstart", f"gui/{os.getuid()}/{m['servicio']}"], capture_output=True)
    for _ in range(int(m.get("espera_s") or 300)):
        if activo(m):
            return True, f"{ident} encendido en :{m['puerto']}"
        time.sleep(1)
    return False, f"{ident} no respondió a tiempo"


def descargar(ident: str) -> tuple[bool, str]:
    """Si había algo que apagar, y lo que se le dice a la persona."""
    import subprocess
    m = catalogo().get(ident)
    if not m:
        return False, f"«{ident}» no está en el catálogo de imagen"
    subprocess.run(["launchctl", "kill", "TERM", f"gui/{os.getuid()}/{m['servicio']}"], capture_output=True)
    return True, f"{ident} descargado"


def reposo(minutos: float) -> None:
    """Apaga los servicios de imagen encendidos cuyo registro lleva `minutos` sin escribirse."""
    for ident, m in catalogo().items():
        if not activo(m):
            continue
        log = f"{rutas.LOGS_SERVICIOS}/imagen-{ident}.log"
        try:
            quieto = time.time() - os.path.getmtime(log)
        except OSError:
            continue
        # reloj: sin saber cuánto lleva sin usarse no se apaga
        if quieto >= minutos * 60:
            descargar(ident)
