"""Un modelo instalado como agente local para lo que los datos no deciden solos.

Solo se le consulta cuando hace falta razonar: el mapa de razonamiento de una plantilla con controles que no
reconocemos, el muestreo recomendado en la ficha del modelo y el diagnóstico de una prueba fallida. Reglas:
- Usa el que ya esté cargado o, si no hay ninguno, el de por omisión (`modelo_omision`) o el siguiente que quepa ahora,
  con su `motor_elegido` (no se cambia nada del modelo).
- Si está apagado, lo arranca en modo prueba (ver `_Modelo`): solo si cabe sin liberar a nadie, sin exclusivo
  encendido ni modelos respondiendo, cancelable por una carga real, y lo descarga siempre al terminar.
- Responde en JSON y TODO se valida contra opciones y rangos; si no valida o no hay modelo, se devuelve None
  y el llamante usa su respaldo determinista. Las medidas reales mandan sobre su opinión.
- Registro `agente.jsonl` con la pregunta resumida (huella), la decisión y el tiempo; nunca secretos.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import time
import urllib.request

from . import modelo_omision, procesos, registro_puertos, rutas, texto_ajeno, util

CTL = rutas.orden_propia("modelos-control")
REGISTRO = rutas.estado("agente.jsonl")
NO_CABE = 75   # con lo que sale `mcode-servidor --servir-modelo` si tendría que apagar otro modelo
SISTEMA = ("Eres un asistente técnico que configura modelos de lenguaje locales. Responde SOLO con un objeto "
           "JSON válido, sin texto antes ni después y sin bloques de código. Si no lo sabes con seguridad, "
           "responde {\"no_se\": true}.")


def _elegir() -> list[tuple[str, dict]]:
    """(id, ficha) de los modelos a los que se puede consultar, el preferido primero: los cargados, si los hay; si no, todos."""
    d = util.leer_json(rutas.CATALOGO, {}) or {}
    vigentes = registro_puertos.con_puertos_vigentes(d.get("modelos", d))
    fichas = {ident: {**spec, "puerto": (spec.get("compartido") or {}).get("puerto")}
              for ident, spec in vigentes.items() if isinstance(spec, dict)}
    encendidos = {ident: spec for ident, spec in fichas.items() if _encendido(spec)}
    return [(ident, fichas[ident]) for ident in modelo_omision.ordenados(encendidos) or modelo_omision.ordenados(fichas)]


def _estado() -> dict:
    r = subprocess.run([CTL, "estado"], capture_output=True, text=True, timeout=60)
    return json.loads(r.stdout)


def _encendido(spec: dict) -> bool:
    p = spec.get("puerto")
    return bool(p) and procesos.escucha(int(p)) and procesos.http_json(int(p), "/health", 3) is not None


class _Modelo:
    """El modelo de una consulta. Si su servicio compartido está encendido, se usa tal cual. Si no, se arranca en
    MODO PRUEBA (`mcode-servidor --servir-modelo <id> --motor <elegido>` en un puerto 8890-8899): esa vía nunca
    libera memoria ni apaga a nadie (sale con 75 si no cabe o hay un exclusivo), una carga real la cancela, va
    dentro del turno de pruebas y se apaga siempre al terminar. Así «solo si cabe sin desplazar a nadie» se
    cumple donde de verdad se carga (revisión)."""

    def __init__(self):
        self.modelo, self.puerto, self.proc, self.turno, self.motivo = None, None, None, None, ""

    def __enter__(self):
        candidatos = _elegir()
        if not candidatos:
            self.motivo = "no hay ningún modelo instalado"
            return self
        self.modelo, spec = candidatos[0]
        if _encendido(spec):
            self.puerto = int(spec["puerto"])
            return self
        import motores_prueba as mp
        self.turno = util.cerrojo(mp.TURNO, no_bloqueante=True, plazo_s=0.05)
        self.turno.__enter__()
        if not self.turno.adquirido:
            self.motivo = "hay una prueba de modelos en curso"
            return self
        # Un exclusivo encendido no llega aquí: contaría entre los encendidos. Antes de cada intento se mira si la persona
        # ha empezado a usar otro modelo.
        for self.modelo, spec in candidatos:
            e = _estado()
            if any(m.get("trabajando") for m in e["modelos"]) or e.get("sueltos"):
                self.motivo = "hay modelos respondiendo: no cargo otro ahora"
                break
            if not self._arrancar(spec):
                break
        return self

    def _arrancar(self, spec: dict) -> bool:
        """Arranca `self.modelo` en modo prueba. `True` si no cabe y merece la pena probar con otro menor."""
        import motores_prueba as mp
        self.motivo = ""
        puerto = mp._puerto_libre()
        motor = spec.get("motor_elegido") or spec.get("motor")
        if not puerto or not motor:
            self.motivo = "no hay puerto de prueba libre"
            return False
        orden = [mp.SERVIDOR, "--servir-modelo", self.modelo, "--puerto", str(puerto), "--motor", motor]
        if os.path.isfile(mp.ACCESO):
            orden = [mp.ACCESO, *orden]
        os.makedirs(rutas.ESTADO, exist_ok=True)
        with open(rutas.estado("agente-modelo.log"), "w", encoding="utf-8") as log:
            self.proc = subprocess.Popen(orden, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                         start_new_session=True, cwd=rutas.cwd_seguro())
        mp.marcar(self.proc, motor, self.modelo, puerto)
        for _ in range(int(spec.get("espera_s") or 240)):
            if self.proc.poll() is not None:
                no_cabe = self.proc.returncode == NO_CABE
                self.motivo = ("no cabe sin desplazar a otro modelo" if no_cabe
                               else f"el servidor de prueba salió con {self.proc.returncode}")
                mp._apagar(self.proc)
                mp.desmarcar(self.proc)
                self.proc = None
                return no_cabe
            if (procesos.http_json(puerto, "/v1/models", 3) or {}).get("data"):
                self.puerto = puerto
                return False
            time.sleep(1)
        self.motivo = f"{self.modelo} no arrancó a tiempo"
        return False

    def __exit__(self, *_):
        if self.proc is not None:
            import motores_prueba as mp
            mp._apagar(self.proc)
            mp.desmarcar(self.proc)
            _anotar(tarea="modelo", resultado="descargado al terminar")
        if self.turno is not None:
            self.turno.__exit__(None, None, None)


def _anotar(**datos) -> None:
    util.anexar_jsonl(REGISTRO, datos)


def _extraer_json(texto: str):
    """El ÚLTIMO objeto JSON válido del texto: si el modelo deja algo de razonamiento antes (o cita llaves de una
    plantilla Jinja), la respuesta es lo que queda al final."""
    texto = re.sub(r"<think>.*?</think>", "", texto or "", flags=re.S)
    decodificador, ultimo, pos = json.JSONDecoder(), None, 0
    while (i := texto.find("{", pos)) >= 0:
        try:
            valor, fin = decodificador.raw_decode(texto, i)
        except ValueError:
            pos = i + 1
            continue
        if isinstance(valor, dict):
            ultimo = valor
        pos = fin   # lo de dentro de un objeto ya leído no cuenta como respuesta aparte
    return ultimo


def _citar(texto: str) -> str:
    """Texto de un modelo (plantilla, ficha, registro) para meterlo en el prompt sin que sus etiquetas
    (<think>, <|im_start|>…) confundan al separador de razonamiento del propio modelo."""
    return texto_ajeno.sin_etiquetas(texto)


def consultar(tarea: str, pregunta: str, validar, max_tokens: int = 1200, esfuerzo: str = "low",
              devolver_no_se: bool = False):
    """Pregunta al modelo y devuelve lo que `validar(json) -> valor | None` acepte, o None (usar el respaldo).
    Con `devolver_no_se`, un «no lo sé» del agente vuelve como {"no_se": True} en vez de None, para no
    presentarlo como si no hubiera agente."""
    huella = hashlib.sha256(pregunta.encode()).hexdigest()[:12]
    t0 = time.monotonic()
    valor = None
    with _Modelo() as agente:
        if not agente.puerto:
            _anotar(tarea=tarea, pregunta=huella, resultado="sin agente", motivo=agente.motivo)
            return None
        try:
            cuerpo = json.dumps({"model": agente.modelo, "temperature": 0, "max_tokens": max_tokens,
                                 "reasoning_effort": esfuerzo,
                                 "messages": [{"role": "system", "content": SISTEMA},
                                              {"role": "user", "content": pregunta}]}).encode()
            with urllib.request.urlopen(urllib.request.Request(
                    f"http://127.0.0.1:{agente.puerto}/v1/chat/completions", cuerpo,
                    {"Content-Type": "application/json"}), timeout=600) as r:
                resp = json.load(r)
            contenido = ((resp.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
            datos = _extraer_json(contenido)
            if isinstance(datos, dict) and not datos.get("no_se"):
                valor = validar(datos)
            elif devolver_no_se and isinstance(datos, dict):
                valor = {"no_se": True}
            _anotar(tarea=tarea, pregunta=huella, resultado="válido" if valor is not None else "rechazado",
                    segundos=round(time.monotonic() - t0, 1),
                    **({} if valor is not None else {"respuesta": " ".join(contenido.split())[-300:]}))
        except Exception as e:
            _anotar(tarea=tarea, pregunta=huella, resultado="error", motivo=str(e)[:200])
    return valor


# ── Tareas concretas ─────────────────────────────────────────────────────────────────────────────────
NIVELES = ("off", "none", "minimal", "low", "medium", "high", "xhigh", "max")
CERCANOS = {"off": ["off", "low"], "none": ["off", "low"], "minimal": ["off", "low"], "low": ["low", "medium", "high"],
            "medium": ["medium", "high", "low"], "high": ["high", "medium"], "xhigh": ["high", "medium"],
            "max": ["high", "medium"]}


def mapa_razonamiento(plantilla: str, controles: list[str]) -> dict | None:
    """Mapa de niveles para una plantilla con controles de razonamiento que no reconocemos. Solo se aceptan
    claves que aparecen en la plantilla y valores que aparecen en ella como literales (o booleanos)."""
    recorte = _citar(plantilla[:12000])
    pregunta = (f"Esta es la plantilla de chat (Jinja) de un modelo; los símbolos ‹ › sustituyen a < >. Variables que "
                f"parecen controlar el razonamiento: {', '.join(controles)}.\n\n{recorte}\n\n"
                "Indica qué variable lo controla y qué valor suyo corresponde a cada nivel: «off» = responder sin "
                "razonar, «low» = razonar poco, «high» = razonar a fondo. Usa solo valores que la plantilla compare "
                "literalmente (el texto entre comillas) o true/false; si un nivel no tiene valor propio, omítelo. "
                'Formato: {"clave": "<variable>", "mapa": {"off": <valor>, "low": <valor>, "high": <valor>}}')

    def validar(d):
        clave, mapa = d.get("clave"), d.get("mapa")
        if clave not in controles or not isinstance(mapa, dict) or not mapa:
            return None
        res = {}
        for nivel, valor in mapa.items():
            if nivel not in NIVELES:
                return None
            if isinstance(valor, bool) or (isinstance(valor, str) and (f"'{valor}'" in plantilla or f'"{valor}"' in plantilla)):
                res[nivel] = valor
            else:
                return None
        for nivel, preferencias in CERCANOS.items():   # los que falten, al nivel más cercano que sí tenga
            if nivel not in res:
                valor = next((res[p] for p in preferencias if p in res), None)
                if valor is None:
                    return None
                res[nivel] = valor
        return {"clave": clave, "mapa": res}

    return consultar("mapa_razonamiento", pregunta, validar)


def muestreo_de_ficha(ficha: str) -> dict | None:
    """Muestreo recomendado en la ficha (README) del modelo, con rangos comprobados."""
    pregunta = ("Del siguiente README de un modelo, extrae los parámetros de muestreo RECOMENDADOS para uso general "
                "o de programación (si hay varios perfiles, el de programación). Devuelve "
                '{"temperature": n, "top_p": n, "top_k": n, "min_p": n} solo con los que aparezcan; si no aparece '
                'ninguno, {"no_se": true}.\n\n' + _citar(ficha[:16000]))
    rangos = {"temperature": (0, 2), "top_p": (0, 1), "top_k": (1, 500), "min_p": (0, 1)}

    def validar(d):
        res = {}
        for k, (lo, hi) in rangos.items():
            v = d.get(k)
            if v is None:
                continue
            if not isinstance(v, (int, float)) or isinstance(v, bool) or not lo <= v <= hi:
                return None
            res[k] = int(v) if k == "top_k" else float(v)
        return res or None

    return consultar("muestreo", pregunta, validar, max_tokens=600)


CAUSAS = ("memoria", "arquitectura_no_soportada", "formato", "plantilla", "otra")
ACCIONES = ("menos_contexto", "otro_motor", "rendirse")


def diagnosticar(motor: str, formato: str, cola_registro: str) -> dict | None:
    """Causa y acción ante una prueba fallida. Solo opciones cerradas."""
    pregunta = (f"Un servidor de modelos «{motor}» falló al probar un modelo en formato «{formato}». Últimas "
                f"líneas de su registro:\n\n{_citar(cola_registro[-4000:])}\n\nDevuelve "
                f'{{"causa": uno de {list(CAUSAS)}, "accion": uno de {list(ACCIONES)}}}.')

    def validar(d):
        return d if d.get("causa") in CAUSAS and d.get("accion") in ACCIONES else None

    return consultar("diagnostico", pregunta, validar, max_tokens=500)
