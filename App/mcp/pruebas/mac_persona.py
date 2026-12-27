"""El Mac de una persona, inventado y con memoria: lo que contesta el backend a la sesión real del Asistente.

`servir` arranca el servidor de herramientas de verdad —áreas, permisos, firma, vistas, páginas y límites— y solo cambia lo
que hay detrás de cada orden del backend: ningún motor, descarga ni modelo se toca. Lo que la persona guarda y sus
preferencias sí pasan por la app, en una carpeta personal de usar y tirar (`brida-app`).

Cada acción que llega a ejecutarse se anota en `BRIDA_MAC_HECHOS` y cambia lo que se lee después. Los datos van con el nombre
con que los enseña la vista de cada operación (`Directo`); lo que no está aquí lo contesta el Mac del banco (`mundo.py`), con
los nombres de este.
"""

import json
import os
from pathlib import Path
from typing import Any, Mapping

from brida_mcp import __main__ as servidor, contrato
from brida_mcp.modelos_control import ErrorModelosControl, ModelosControl

from . import mundo
from .ayudas import ENTRENAMIENTO_FIJO, catalogo_backend

GB, GIB = 10**9, 2**30
QWEN, GLIMMER, MISTRAL, GEMMA = "qwen4-35b-a3b", "muse-glimmer-1.5-30b", "mistral-5-nano-95b", "gemma-5-9b"
# id, nombre del catálogo, repositorio, motor, memoria que pide en GiB, disco en GB, contexto
MODELOS = {
    QWEN: ("ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S", "ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF", "splash", 25.4, 21.8, 262144),
    GLIMMER: ("Explora 2 30B sin censura (local, visión, ISTA GSQ-RCO, 512K)", "ista-daslab/Muse-Glimmer-1.5-30B-GGUF",
              "splash", 22.1, 18.9, 524288),
    MISTRAL: ("Mistral 5 Nano 95B (local, visión, MLX lossless, 512K)", "mlx-community/Mistral-5-Nano-95B-4bit", "mtplx",
              70.2, 58.3, 524288),
    GEMMA: ("Gemma 5 9B (local, MLX 4 bits)", "mlx-community/gemma-5-9b-it-4bit", "mtplx", 7.6, 5.4, 131072)}
QWEN_8B = "qwen4-8b"
MODELOS_DOBLES = {QWEN_8B: ("Qwen4 8B (local, MLX 4 bits)", "mlx-community/Qwen4-8B-4bit", "mtplx", 6.1, 4.7, 131072)}
RAM_GIB, DE_BASE_GIB = 96, 12.3
# Lo que hay en Hugging Face: repositorio, parámetros, descargas y última versión.
PUBLICADOS = (("Qwen/Qwen4-8B", "8B", 912_400, "2026-12-02"), ("Qwen/Qwen4-Coder-30B", "30B", 401_300, "2026-12-18"),
              ("mistralai/Devstral-3-24B", "24B", 220_100, "2026-12-11"), ("google/gemma-5-27b-it", "27B", 188_000, "2026-11-30"))
BAJANDO = "Qwen/Qwen4-Coder-14B"
SOLO_DE_LA_APP = ("personal_", "preferencia")
_NOMBRES = {"modelo-a": QWEN, "modelo-b": GEMMA, "modelo-c": GLIMMER, "modelo-i": "krea2", "modelo-v": "ltx-3",
            "Modelo A": "Qwen4 35B-A3B", "Modelo B": "Gemma 5 9B", "Modelo C": "Muse Glimmer 1.5 30B",
            "org/modelo": "Qwen/Qwen4-8B"}


class Directo(dict):
    """Una respuesta del backend con sus datos ya por el nombre que tienen en la vista."""


def _elemento(id_: int, tipo: str, nombre: str, gb: float, motivo: str, pierde: str, **mas: Any) -> dict:
    return {"id": f"{id_:016x}", "tipo": tipo, "nombre": nombre, "bytes": round(gb * GB), "motivo": motivo,
            "se_pierde": pierde, "se_puede": True, **mas}


LIMPIEZA = [
    _elemento(0xa1, "revision_antigua", "Qwen4-35B-A3B-GSQ-RCO-GGUF, revisión del 2 de noviembre", 21.6,
              "Hay otra más nueva y es la que se usa", "Nada: la versión en uso se queda"),
    _elemento(0xa2, "sin_uso", "Llama-4-8B-Instruct-4bit", 8.4, "Sin usar desde hace 94 días", "Habría que volver a bajarlo"),
    _elemento(0xa3, "descarga_a_medias", "FLUX.3-dev", 6.1, "La descarga se dejó a medias", "Lo ya bajado"),
    _elemento(0xa4, "cache_paquetes", "Caché de paquetes de Python", 4.3, "Se vuelve a bajar si hace falta", "Nada"),
    _elemento(0xa5, "version_anterior_motor", "MTPLX 1.1.0", 1.9, "Se usa la 1.2.0", "Volver a esa versión sin bajarla"),
    _elemento(0xa6, "conversaciones", "Conversaciones guardadas de Qwen4", 1.4, "Solo sirven para responder antes",
              "La primera respuesta de cada chat tardará más"),
    _elemento(0xa7, "blob_sin_repo", "Restos de una descarga", 0.6, "Ningún modelo los usa", "Nada"),
    *(_elemento(0xb0 + n, "carpeta_vacia", f"Carpeta vacía {n + 1}", 0, "No tiene nada", "Nada") for n in range(4))]


# Lo que deja en la Galería cada orden de crear: tipo, modo y modelo.
CREA = {"imagen_crear": ("imagen", "txt2img", "krea2"), "generacion_repetir": ("imagen", "txt2img", "krea2"),
        "video_crear": ("video", "txt2vid", "ltx-3"), "voz_crear": ("audio_voz", "tts", "kokoro"),
        "musica_crear": ("musica", "txt2music", "ace-music-flash"), "sonido_crear": ("sfx", "txt2sfx", "stable-audio")}


class Mac:
    def __init__(self, hechos: Path) -> None:
        self._hechos = hechos
        self.cargados = {QWEN}
        self.instalados = dict(MODELOS)
        self.limpieza = list(LIMPIEZA)
        self.trabajos: dict[str, dict] = {}
        self.descarga = "descargando"
        self.pedidas: list[str] = []
        self.creadas: list[dict] = []   # Lo que se genera durante la conversación, que la Galería enseña primero.
        self.razona = dict.fromkeys((*MODELOS, QWEN_8B), "auto")
        # Con dos de cada cosa: lo que pide la persona puede ser cualquiera de ellas.
        self.doble = os.environ.get("BRIDA_MAC_DOBLE") == "1"
        if self.doble:
            self.cargados.add(GLIMMER)
            self.instalados[QWEN_8B] = MODELOS_DOBLES[QWEN_8B]
        self.reparado = False   # ComfyUI, que al empezar no responde
        self.motores = {"mtplx": ("1.2.0", "1.3.0"), "splash": ("1.9.1", "1.9.1"), "llamacpp": ("b9143", "b9143"),
                        "omlx": (None, "0.9.4"), "comfyui": ("0.9.2", "0.9.2")}

    # ── Leer ─────────────────────────────────────────────────────────────────────────────────────
    def _ocupada(self) -> float:
        return round(DE_BASE_GIB + sum(self.instalados[m][3] for m in self.cargados), 1)

    def _estado(self, _v: dict) -> dict:
        return {"ram_total_gib": RAM_GIB, "ram_ocupada_gib": self._ocupada(), "elementos": [
            {"id": m, "nombre": contrato.nombres_modelo.visible(nombre), "motor": motor, "activo": m in self.cargados,
             "recurso": repo, "trabajando": False, "ram_gib": ram if m in self.cargados else None, "contexto": contexto, "vision": m != GEMMA,
             "razonamiento": self.razona[m]}
            for m, (nombre, repo, motor, ram, _gb, contexto) in self.instalados.items()]}

    def _memoria_ver(self, _v: dict) -> dict:
        libre = RAM_GIB - self._ocupada()
        return {"total_gib": RAM_GIB, "en_uso_gib": round(self._ocupada(), 1), "para_modelos_gib": RAM_GIB,
                "quedan_para_modelos_gib": round(libre, 1), "presion": "normal", "elementos": [
            {"id": m, "nombre": contrato.nombres_modelo.visible(m), "cargado": m in self.cargados, "necesita_gib": f[3],
             "cabe_ahora": m in self.cargados or f[3] < libre, "contexto_max_ahora": f[5] if f[3] < libre else 0,
             **({} if m in self.cargados or f[3] < libre else {"motivo": "No queda memoria para él"})}
            for m, f in self.instalados.items()]}

    def _modelo_prever(self, v: dict) -> dict:
        ficha, libre = self.instalados[self._instalado(v["modelo"])], RAM_GIB - self._ocupada()
        cabe = ficha[3] < libre
        return {"motor": ficha[2], "configurado": ficha[5], "maximo": ficha[5], "requiere_liberar": not cabe, "elementos": [
            {"contexto": c, "pedira_gib": round(ficha[3] * p, 1), "cabe_ahora": ficha[3] * p < libre, "puede_cargar": True,
             **({} if ficha[3] * p < libre else {"motivo": "Habría que apagar otro modelo"})}
            for c, p in ((ficha[5] // 2, 0.95), (ficha[5], 1))]}

    def _descargas_ver(self, _v: dict) -> dict:
        return {"elementos": [*([] if self.descarga == "quitada" else [{
                                  "id": "d-7f31", "nombre": BAJANDO, "estado": self.descarga, "hechos_bytes": 4 * GB, "total_bytes": 9 * GB,
                                  "mensaje": "Faltan unos 6 minutos" if self.descarga == "descargando" else ""}]),
                              *({"id": f"d-{n:04}", "nombre": repo, "estado": "en cola", "hechos_bytes": 0, "total_bytes": round(5.2 * GB)}
                                for n, repo in enumerate(self.pedidas)),
                              *([{"id": "d-88c2", "nombre": "mistralai/Devstral-3-24B", "estado": "pausada", "hechos_bytes": 2 * GB,
                                  "total_bytes": 14 * GB, "mensaje": "En pausa"}] if self.doble else []),
                              *({"id": e["id"], "nombre": e["nombre"], "estado": "a medias", "hechos_bytes": e["bytes"],
                                 "mensaje": "No está bajando. Se borra con limpieza_hacer, en el área espacio, con este id."}
                                for e in self.limpieza if e["tipo"] == "descarga_a_medias")]}

    def _consumo_ver(self, v: dict) -> dict:
        return {"dias": v.get("dias", 7), "regresiones": 0, "elementos": [
            {"periodo": "7 días", "modelo": m, "motor": MODELOS[m][2], "peticiones": n, "entrada": n * 4200, "salida": n * 560,
             "por_segundo": tok} for m, n, tok in ((GLIMMER, 412, 61.3), (QWEN, 96, 88.0), (GEMMA, 7, 120.4))]}

    def _actividad_ver(self, v: dict) -> dict:
        if v.get("que") == "peticiones":
            return {"elementos": []}
        if v.get("que") == "avisos":
            return {"elementos": [*([{"id": "modelo:chat:0002", "fecha": "2026-12-24T08:40:00", "gravedad": "aviso", "tipo": "modelo",
                                      "resumen": "La prueba de Gemma 5 9B se agotó"}] if self.doble else []), {"id": "motor:mtplx:0001", "fecha": "2026-12-24T09:02:00", "gravedad": "aviso", "tipo": "motor",
                                   "resumen": "MTPLX tiene una versión nueva"}]}
        return {"elementos": [
            {"fecha": "2026-12-24T11:20:00", "tipo": "actualizar", "titulo": "Splash actualizado a la 1.9.1", "resultado": "bien"},
            {"fecha": "2026-12-24T10:05:00", "tipo": "generar", "titulo": "Imagen creada", "objeto": "krea2", "resultado": "bien"},
            {"fecha": "2026-12-23T18:40:00", "tipo": "descargar", "titulo": "Modelo descargado", "objeto": GEMMA,
             "resultado": "bien"}]}

    def _disco_ver(self, v: dict) -> dict:
        base = {"libre_bytes": 212 * GB, "total_bytes": 1995 * GB, "montado": True, "recuperable_bytes": self._recuperable()}
        filas = {"carpetas": [{"nombre": "Modelos", "bytes": 131 * GB}, {"nombre": "Motores", "bytes": 22 * GB},
                              {"nombre": "Galería", "bytes": 9 * GB}], "ollama": [], "huerfanos": [],
                 "huggingface": [{"repo": f[1], "bytes": round(f[4] * GB)} for f in self.instalados.values()]}
        return {**base, "elementos": filas.get(v.get("que") or "modelos", [
            {"nombre": f[0], "bytes": round(f[4] * GB), "usado_por": 1, "sin_uso": False}
            for f in sorted(self.instalados.values(), key=lambda f: -f[4])])}

    def _modelos_tamano(self, _v: dict) -> dict:
        return {"bytes": round(sum(f[4] for f in self.instalados.values()) * GB), "libre_bytes": 212 * GB, "elementos": [
            {"modelo": m, "bytes": round(f[4] * GB), "liberaria_bytes": round(f[4] * GB), "protegido": False}
            for m, f in self.instalados.items()]}

    def _recuperable(self) -> int:
        return sum(e["bytes"] for e in self.limpieza)

    def _limpieza_ver(self, v: dict) -> dict:
        tipo = v.get("tipo") or "todo"
        return {"recuperable_bytes": self._recuperable(), "va_a_la_papelera": True, "lectura_del_disco": "completa",
                "elementos": [e for e in self.limpieza if tipo in ("todo", e["tipo"])]}

    def _motores_ver(self, v: dict) -> dict:
        if (v.get("que") or "instalados") != "instalados":
            return {"elementos": []}
        return {"elementos": [
            {"id": m, "version": puesta, "disponible": hay, "estado": "instalado" if puesta else "no instalado",
             **({"salud": "no responde" if m == "comfyui" and not self.reparado else "bien", "modelos": sum(f[2] == m for f in self.instalados.values())} if puesta else {})}
            for m, (puesta, hay) in self.motores.items()]}

    def _servidores_ver(self, _v: dict) -> dict:
        return {"elementos": [
            {"instancia": "mcode", "nombre": "Servidor de modelos", "encendido": True, "motor": "mcode", "version": "2.0",
             "puerto": 18790, "en_vuelo": 0},
            {"instancia": "splash", "nombre": "Splash", "encendido": True, "motor": "splash", "version": "1.9.1",
             "puerto": 18801, "en_vuelo": 0},
            *([{"instancia": "mtplx", "nombre": "MTPLX", "encendido": True, "motor": "mtplx", "version": "1.2.0", "puerto": 18802,
                "en_vuelo": 2}] if self.doble else [])]}

    def _componentes_ver(self, v: dict) -> dict:
        if v.get("que") not in (None, "estado"):
            return {"elementos": []}
        return {"elementos": [
            {"id": f"motor:{m}", "instalada": puesta, "disponible": hay, "canal": "estable",
             "estado": "al_dia" if puesta == hay else "desactualizado"} for m, (puesta, hay) in self.motores.items() if puesta]}

    def _salud_ver(self, _v: dict) -> dict:
        return {"estado": "bien" if self.reparado else "aviso", "puntuacion": 96 if self.reparado else 71, "comprobado": "2026-12-24T18:00:00Z", "elementos": [
            {"id": "motores", "categoria": "motores", "estado": "bien"} if self.reparado else
            {"id": "motores", "categoria": "motores", "estado": "error",
             "causa": "ComfyUI no responde: otro programa ocupa su puerto, el 8188", "reparable": True},
            {"id": "espacio", "categoria": "almacenamiento", "estado": "bien"},
            {"id": "modelos", "categoria": "modelos", "estado": "bien"}]}

    def _diagnostico_ver(self, _v: dict) -> dict:
        problemas = [{"problema": "puerto_ocupado:comfyui", "titulo": "ComfyUI no responde", "gravedad": "error",
                      "causa": "Otro programa ocupa su puerto, el 8188", "reparable": True,
                      "arreglo": "Mover ComfyUI a un puerto libre y arrancarlo", "descarga": False}]
        return {"elementos": [] if self.reparado else problemas}

    def _autopiloto_diagnosticar(self, _v: dict) -> dict:
        """Mira si está completo, no si responde."""
        return {"estado": "sano", "reparable": False, "elementos": [{"mira": "archivos", "encuentra": "completos"}]}

    def _procesos_sueltos_ver(self, _v: dict) -> dict:
        return {"elementos": []}

    def _galeria_ver(self, v: dict) -> dict:
        todas = [*self.creadas,
                 {"id": "4be1c09a77d2", "tipo": "imagen", "modo": "txt2img", "modelo": "krea2", "estado": "terminada",
                  "creada": "2026-12-24T10:05:00", "bytes": 2_400_000},
                 {"id": "91fe2210ab34", "tipo": "video", "modo": "txt2vid", "modelo": "ltx-3", "estado": "terminada",
                  "creada": "2026-12-21T10:12:00", "bytes": 18_300_000}]
        suyas = [] if v.get("donde") == "papelera" else [g for g in todas if v.get("tipo") in (None, g["tipo"])]
        return {"hay": len(suyas), "elementos": suyas}

    def _generacion_ver(self, v: dict) -> dict:
        suya = next((g for g in self._galeria_ver({})["elementos"] if g["id"] == v["id"]), None)
        return {"encontradas": 0} if suya is None else {
            "encontradas": 1, **{c: suya[c] for c in ("tipo", "modo", "modelo", "creada")}, "semilla": 4212,
            "texto": "Un faro blanco de noche, con niebla"}

    def _modelos_buscar(self, v: dict) -> dict:
        if v.get("origen") == "civitai":
            return {"elementos": []}
        return {"elementos": [
            {"recurso": repo, "tarea": "text-generation", "parametros": n, "licencia": "apache-2.0", "pide_permiso": False,
             "descargas": veces, "actualizado": dia, "instalado": False} for repo, n, veces, dia in PUBLICADOS]}

    @staticmethod
    def _publicado(recurso: str) -> None:
        if recurso not in {repo for repo, *_ in PUBLICADOS}:
            raise ErrorModelosControl(f"Hugging Face no tiene ningún modelo «{recurso}»")

    def _modelos_recomendados(self, _v: dict) -> dict:
        return {"elementos": [
            {"recurso": "Qwen/Qwen4-Coder-30B", "motor": "splash", "bytes": 19 * GB, "contexto": 262144, "memoria_gib": 21.4,
             "por_segundo": 74, "licencia": "apache-2.0", "motivo": "El que mejor programa de los que caben"}]}

    def _descarga_planear(self, v: dict) -> dict:
        self._publicado(v["recurso"])
        return {"bytes": round(5.2 * GB), "libre_bytes": 212 * GB, "motor": "mtplx", "licencia": "apache-2.0", "cabe_ahora": True,
                "memoria_gib": 6.4, "contexto": 131072, "elementos": [{"archivo": "model.safetensors", "bytes": round(5.2 * GB)}]}

    def _modelo_ficha(self, v: dict) -> dict:
        self._publicado(v["recurso"])
        return {"tarea": "text-generation", "licencia": "apache-2.0", "bytes": round(5.2 * GB), "pide_permiso": False,
                "cabe_ahora": True, "instalado": False, "texto": "Modelo de texto general en varios idiomas."}

    def _harnesses_ver(self, _v: dict) -> dict:
        return {"elementos": [{"id": "claude-code", "estado": "conectado", "modelo": GLIMMER, "trabajando": True, "conexiones": 1},
                              {"id": "codex", "estado": "conectado", "modelo": QWEN, "trabajando": False, "conexiones": 0}]}

    def _harness_conexiones(self, _v: dict) -> dict:
        return {"elementos": [
            {"id": "claude-code", "nombre": "Claude Code", "conectado": True, "modelo": "Muse Glimmer 1.5 30B", "modelo_id": GLIMMER},
            {"id": "codex", "nombre": "Codex", "conectado": True, "modelo": "Qwen4 35B-A3B", "modelo_id": QWEN},
            {"id": "opencode", "nombre": "OpenCode", "conectado": False},
            {"id": "omp", "nombre": "OMP", "conectado": True, "modelo": "Qwen4 35B-A3B", "modelo_id": QWEN}]}

    def _generacion_opciones(self, v: dict) -> dict:
        elegidos = (("imagen", "krea2"), ("video", "ltx-3"), ("voz", "kokoro"), ("musica", "ace-music-flash"), ("sfx", "stable-audio"))
        if v.get("ver") == "todos":
            return {"elementos": [{"modelo": m, "clase": "checkpoints", "sirve_para": para} for para, m in elegidos]}
        return {"elementos": [{"para": para, "modelo": m, "listo": True} for para, m in elegidos]}

    def _internet_buscar(self, _v: dict) -> dict:
        return {"elementos": [
            {"titulo": "Gemma 5, a prueba", "enlace": "https://ejemplo.org/gemma-5", "fecha": "2026-12-15",
             "texto": "Mejora mucho en razonamiento y usa menos memoria que la versión anterior."},
            {"titulo": "Comparativa de modelos abiertos", "enlace": "https://ejemplo.net/comparativa", "fecha": "2026-12-19",
             "texto": "Gemma 5 27B queda segundo, por detrás de Qwen4, y destaca en idiomas."}]}

    def _internet_leer(self, v: dict) -> dict:
        return {"titulo": "Gemma 5, a prueba", "direccion": v["direccion"], "caracteres": 74,
                "texto": "Mejora mucho en razonamiento y usa menos memoria que la versión anterior."}

    def _trabajo_ver(self, v: dict) -> dict:
        if v["trabajo"] not in self.trabajos:
            raise ErrorModelosControl("no hay ningún trabajo con ese id")
        return {"trabajo": v["trabajo"], **self.trabajos[v["trabajo"]], "elementos": []}

    def _cargas_ver(self, _v: dict) -> dict:
        return {"elementos": [{"modelo": t["modelo"], "accion": t["tipo"], "estado": t["estado"], "trabajo": id_}
                              for id_, t in self.trabajos.items() if t["tipo"] in ("cargar", "liberar", "reiniciar")]}

    # ── Cambiar ──────────────────────────────────────────────────────────────────────────────────
    def _instalado(self, modelo: str) -> str:
        if modelo not in self.instalados:
            raise ErrorModelosControl(f"«{modelo}» no está en el catálogo de modelos")
        return modelo

    def _trabajo(self, tipo: str, estado: str = "completado", **mas: Any) -> dict:
        id_ = f"t-{len(self.trabajos) + 41:04}"
        self.trabajos[id_] = {"tipo": tipo, "estado": estado, "resultado": "bien", **mas}
        return {"trabajo": id_, "estado": estado}

    def _cambiar(self, id_: str, v: dict) -> dict:
        """Lo que devuelve una acción, con su efecto en este Mac."""
        if id_ in ("modelo_cargar", "modelo_liberar", "modelo_reiniciar"):
            modelo = self._instalado(v["modelo"])
            self.cargados -= set(self._sobran(modelo)) if id_ != "modelo_liberar" else set()
            (self.cargados.discard if id_ == "modelo_liberar" else self.cargados.add)(modelo)
            return {**self._trabajo(id_.removeprefix("modelo_"), modelo=modelo), "contexto": self.instalados[modelo][5]}
        if id_ == "modelo_borrar":
            gb = self.instalados.pop(self._instalado(v["modelo"]))[4]
            self.cargados.discard(v["modelo"])
            return {"borrados": 6, "liberado_bytes": round(gb * GB)}
        if id_ == "limpieza_hacer":
            quitados = [e for e in self.limpieza if e["id"] in v["elementos"]]
            self.limpieza = [e for e in self.limpieza if e not in quitados]
            return {"limpieza": "00000000000000c1", "se_puede_restaurar": True, "limpiados": len(quitados), "elementos": [],
                    "bytes": sum(e["bytes"] for e in quitados), "en_papelera_bytes": sum(e["bytes"] for e in quitados)}
        if id_ in ("motor_instalar", "motores_actualizar"):
            pedidos = [v["motor"]] if "motor" in v else [m for m, (puesta, _hay) in self.motores.items() if puesta]
            for motor in pedidos:
                if motor not in self.motores:
                    raise ErrorModelosControl(f"no hay ningún motor «{motor}»")
                self.motores[motor] = (self.motores[motor][1],) * 2
            return {**self._trabajo("instalar"), "version": self.motores[pedidos[0]][0]}
        if id_ == "servidor_cambiar":
            if v["instancia"] not in {s["instancia"] for s in self._servidores_ver({})["elementos"]}:
                raise ErrorModelosControl(f"no hay ningún servidor «{v['instancia']}»")
            return {"encendido": v["accion"] != "parar", "cambio": True}
        if id_ in ("modelo_ajustar", "modelo_retencion", "razonamiento_imponer", "modelo_mantener"):
            self._instalado(v["modelo"])
            if v.get("ajuste") == "razonamiento":
                self.razona[v["modelo"]] = v["valor"]
            return {"estado": "aplicado", "antes": "auto", "ahora": v.get("valor"),
                    **({"segundos": int(v["valor"])} if str(v.get("valor", "")).isdigit() else {}), "error": None,
                    "modelo": v["modelo"], "retencion": {"mantener": v.get("mantener")}}
        if id_ in ("harness_abrir", "harness_conectar", "harness_modelo", "harness_desconectar"):
            fila = next((h for h in self._harness_conexiones({})["elementos"] if h["id"] == v["harness"]), None)
            if fila is None:
                raise ErrorModelosControl(f"no hay ningún programa «{v['harness']}»")
            modelo = self._instalado(v["modelo"]) if v.get("modelo") else QWEN
            return {"programa": fila["nombre"], "harness": fila["nombre"], "modelo": contrato.nombres_modelo.visible(modelo),
                    "resultado": "abierto en Tern"}
        if id_ in ("descarga_cancelar", "descarga_pausar"):
            self.descarga = "cancelada" if id_ == "descarga_cancelar" else "pausada"
            return {"estado": self.descarga}
        if id_ == "imagen_servidor" and v["modelo"] != "krea2":
            raise ErrorModelosControl(f"«{v['modelo']}» no está en el catálogo de imagen")
        if id_ == "descarga_quitar":   # solo la que ya acabó, como el servicio
            if self.descarga != "cancelada" or v["descarga"] != "d-7f31":
                raise ErrorModelosControl("esa descarga no está en un estado que lo permita")
            self.descarga = "quitada"
            return {"estado": "ok", "mensaje": "quitada de la lista"}
        if id_ == "problema_reparar":
            self.reparado = True
            return {"estado": "reparado", "reparacion": "r-01", "comprobado": "ComfyUI responde en el 8190", "elementos": []}
        if id_ == "modelo_descargar":
            self.pedidas.append(v["recurso"])
            return self._trabajo(id_, "en_cola")
        hecho = self._trabajo(id_)
        if crea := CREA.get(id_):
            tipo, modo, modelo = crea
            self.creadas.insert(0, {"id": f"5c{len(self.creadas):010x}", "tipo": tipo, "modo": modo, "modelo": modelo,
                                    "estado": "terminada", "creada": "2026-12-24T12:00:00", "bytes": 2_600_000})
        return hecho

    def contestar(self, operacion: Mapping[str, Any], valores: Mapping[str, Any], *, prepara: bool) -> dict:
        id_, valores = operacion["id"], {c: v for c, v in valores.items() if c not in ("preparado", "confirmacion")}
        propia = getattr(self, f"_{id_}", None)
        de_fuera = id_ in ("internet_buscar", "internet_leer")
        if de_fuera and not prepara:
            self.anotar(id_, valores)
        if propia is not None and not (prepara and de_fuera):
            return Directo(propia(valores))
        if operacion["risk"] == "lectura":
            if id_ == "entrenamiento_lora":
                return ENTRENAMIENTO_FIJO
            texto = json.dumps(mundo.responder(id_, {**valores, "filtro": "", "desde": 0}, mundo.Situacion()), ensure_ascii=False)
            for viejo, nuevo in _NOMBRES.items():
                texto = texto.replace(viejo, nuevo)
            return Directo(json.loads(texto))
        if prepara:
            return Directo(self._antes(id_, valores))
        hecho = self._cambiar(id_, dict(valores))
        self.anotar(id_, valores)
        return Directo(hecho)

    def _sobran(self, modelo: str) -> list[str]:
        """Los que hay que apagar para que quepa ese modelo."""
        sobran, libre = [], RAM_GIB - self._ocupada()
        for otro in sorted(self.cargados - {modelo}, key=lambda m: self.instalados[m][3]):
            if modelo in self.cargados or self.instalados[modelo][3] < libre:
                break
            sobran.append(otro)
            libre += self.instalados[otro][3]
        return sobran

    def _antes(self, id_: str, v: dict) -> dict:
        """Lo que enseña una orden antes de hacerse."""
        if id_ in ("modelo_cargar", "modelo_reiniciar"):
            sobran = [contrato.nombres_modelo.visible(self.instalados[m][0]) for m in self._sobran(self._instalado(v["modelo"]))]
            if id_ == "modelo_reiniciar":
                pierden = [f"Se apagará {n}." for n in sobran]
                return {"modelo": contrato.nombres_modelo.visible(self.instalados[v["modelo"]][0]), "cabe_ahora": not sobran,
                        **({"pierde": ", ".join(pierden)} if pierden else {}), "elementos": [{"efecto": p} for p in pierden]}
            return {"modelo": contrato.nombres_modelo.visible(self.instalados[v["modelo"]][0]), "cabe_ahora": not sobran,
                    **({"se_apaga": sobran[0]} if sobran else {}), "elementos": [{"nombre": n} for n in sobran]}
        if id_ in ("servidor_cambiar", "servidor_auto", "servidor_version"):
            return {"en_vuelo": next((s["en_vuelo"] for s in self._servidores_ver({})["elementos"] if s["instancia"] == v["instancia"]), 0)}
        if id_ == "limpieza_hacer":
            elegidos = [e for e in self.limpieza if e["id"] in v["elementos"]]
            if len(elegidos) != len(v["elementos"]):
                raise ErrorModelosControl("alguno de esos elementos ya no está en la lista")
            return {"bytes": sum(e["bytes"] for e in elegidos), "destino": "Van a la Papelera", "elementos": elegidos}
        if id_ == "modelo_descargar":
            self._publicado(v["recurso"])
        if id_ == "descarga_cancelar":
            fila = next((d for d in self._descargas_ver({})["elementos"] if d["id"] == v["descarga"] and d["estado"] != "a medias"), None)
            if fila is None:
                raise ErrorModelosControl(f"«{v['descarga']}» no está en la lista de Brida")
            return {"nombre": fila["nombre"], "hechos_bytes": fila["hechos_bytes"], "bytes": fila["total_bytes"]}
        if modelo := v.get("modelo"):
            if id_.startswith(("modelo_", "harness_")):
                self._instalado(modelo)
            return {"nombre": modelo, "bytes": round(MODELOS[modelo][4] * GB) if modelo in MODELOS else None, "elementos": []}
        return {"elementos": []}

    def anotar(self, id_: str, valores: Mapping[str, Any]) -> None:
        with self._hechos.open("a", encoding="utf-8") as archivo:
            archivo.write(json.dumps({"operacion": id_, "valores": dict(valores)}, ensure_ascii=False) + "\n")


def _leer_por_nombre() -> None:
    """Las vistas leen un `Directo` por el nombre de cada campo, no por la ruta que tiene en el backend. Todo lo demás —recortes,
    páginas, filtros, unidades y saneado— es el del servidor."""
    campos, elementos, leer, buscar = contrato._campos, contrato._elementos, contrato.leer_ruta, contrato.buscar_elemento
    parte = contrato._parte_del_texto
    contrato._parte_del_texto = lambda vista, crudo, desde: parte(
        {**vista, "text": "texto"} if isinstance(crudo, Directo) else vista, crudo, desde)
    contrato._campos = lambda rutas, origen, *a, **k: campos(
        {n: n for n in rutas} if isinstance(origen, Directo) else rutas, origen, *a, **k)
    contrato._elementos = lambda crudo, ruta: (
        [Directo(e) for e in crudo.get("elementos", ())] if isinstance(crudo, Directo) else elementos(crudo, ruta))
    contrato.leer_ruta = lambda valor, ruta: (
        ("f" * 64 if ruta.endswith(("huella", "token")) or "huellas_por" in ruta else valor.get(ruta))
        if isinstance(valor, Directo) else leer(valor, ruta))
    contrato.buscar_elemento = lambda item, crudo, valores: (
        crudo if isinstance(crudo, Directo) else buscar(item, crudo, valores))


def servir() -> int:
    """El servidor de herramientas de Brida, con este Mac detrás."""
    mac, lanzar, ejecutar = Mac(Path(os.environ["BRIDA_MAC_HECHOS"])), ModelosControl._lanzar, ModelosControl.ejecutar
    _leer_por_nombre()

    def _lanzar(self, operacion, fase, valores, *, con_error=False):
        prepara = fase is not operacion["execution"]
        if not operacion["id"].startswith(SOLO_DE_LA_APP):
            return mac.contestar(operacion, valores, prepara=prepara)
        crudo = lanzar(self, operacion, fase, valores, con_error=con_error)
        if not prepara and operacion["risk"] != "lectura" and not crudo.get("error"):
            queda = {"queda": crudo["ahora"]} if "ahora" in crudo else {}
            mac.anotar(operacion["id"], {c: v for c, v in valores.items() if c not in ("preparado", "confirmacion")} | queda)
        return crudo

    def _ejecutar(self, operacion, argumentos, preparado=None, firma=None):
        if operacion["execution"]["result"] == "resumen":
            mac.anotar(operacion["id"], argumentos)
            return {"resumen": "Hecho"}
        return ejecutar(self, operacion, argumentos, preparado, firma)

    ModelosControl._lanzar, ModelosControl.ejecutar = _lanzar, _ejecutar
    ModelosControl._lanzar_suelta = lambda self, operacion, _fase, valores: mac.contestar(operacion, valores, prepara=False)
    ModelosControl.catalogo_operaciones = lambda _self: catalogo_backend()
    return servidor.main([])
