"""Medidas de rendimiento representativas por modelo y motor (benchmarks), separadas de las pruebas de humo.

Por qué: la app enseñaba 29 tok/s para Inkling con MTPLX porque leía la última línea de `pruebas.jsonl`, que es
una prueba de humo fría de 48 tokens (incluye la carga). Las medidas de verdad (MTPLX ~95 tok/s, Atomic ~52)
quedan aquí. Aquí se registran como entradas propias:

- `benchmark`: un prompt fijo (números del 1 al 150 en letra, temperatura 1, seed 42, reasoning_effort high,
  max_tokens 6000), mediana de 3 pasadas tras una de calentamiento, con la calidad visible validada.
- `benchmark-greedy`: las condiciones declaradas por Splash para su cifra de M5 Pro (voraz, un carril, respuestas
  de 512 tokens), con tres prompts nuestros, porque no publican los suyos.
- `contexto-largo`: un prompt de ~148K tokens con una aguja en el centro: velocidad de prefill y si la encuentra.

Las medidas se hacen SOLO con nadie usando los modelos (la regla: cargar al lado de un modelo en uso le costó un
SIGKILL a Inkling) y una carga de verdad cancela la medida (mcode-servidor lee PRUEBA_EN_CURSO).
`representativas()` es lo que debe enseñar la app: la última medida de cada tipo por modelo, motor y versión.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
from collections import deque

from . import evidencia_motores, rutas, util
# random, statistics, subprocess y urllib se importan dentro de las funciones que miden: estado_menu() solo lee el
# registro y el menú no debe pagar su importación (urllib cuesta ~13 ms).

RUTA = rutas.estado("medidas.jsonl")
PROMPT_E1 = "Escribe los números del 1 al 150 en letra, separados por comas, sin nada más."
PROMPTS_GREEDY = [
    "Explica en cinco párrafos cómo funciona una caché LRU y cuándo conviene usarla.",
    "Escribe en Python una función que compruebe si un árbol binario está equilibrado, con pruebas.",
    "Resume las causas de la Revolución Industrial y sus efectos en el trabajo, en unas 400 palabras.",
]


class Aplazada(RuntimeError):
    """Alguien empezó a usar los modelos o no hay sitio: la medida se deja para otro momento."""


# ── Registro ───────────────────────────────────────────────────────────────────────────────────────────────
def registrar(entrada: dict) -> dict:
    fila = {"fecha": time.strftime("%F %T"), **entrada}
    os.makedirs(os.path.dirname(RUTA), exist_ok=True)
    from .util import abrir_privado
    with abrir_privado(RUTA, "a") as f:   # 0600
        f.write(json.dumps(fila, ensure_ascii=False) + "\n")
    return fila


def estado_termico() -> dict:
    """Estado térmico sin root (`pmset -g therm`): `nivel` nominal|aviso y `limite_cpu_pct`; None si no se puede leer.
    macOS solo informa cuando ha registrado algún aviso; sin ninguno, es nominal."""
    import subprocess
    try:
        r = subprocess.run(["pmset", "-g", "therm"], capture_output=True, text=True, timeout=10)
    except Exception:   # noqa: BLE001  (el estado térmico es un dato; nunca tumba una medida)
        return {"nivel": None, "limite_cpu_pct": None}
    texto = r.stdout or ""
    limite = re.search(r"CPU_Speed_Limit\s*=\s*(\d+)", texto)
    aviso = re.search(r"Thermal Warning Level\s*=\s*(\d+)", texto, re.I)
    nivel = ("nominal" if "No thermal warning level has been recorded" in texto else
             ("aviso" if aviso and int(aviso.group(1)) > 0 else ("nominal" if aviso else None)))
    return {"nivel": nivel, "limite_cpu_pct": int(limite.group(1)) if limite else None}


def leer() -> list[dict]:
    return util.leer_jsonl(RUTA)


def representativas() -> dict:
    """{modelo: {motor: {tipo: última medida}}}: lo que la app y el menú deben enseñar (no las pruebas de humo)."""
    res: dict = {}
    for fila in leer():
        if fila.get("estado", "ok") != "ok":
            continue
        res.setdefault(fila.get("modelo"), {}).setdefault(fila.get("motor"), {})[fila.get("tipo")] = fila
    return res


# ── Una petición medida (SSE) ──────────────────────────────────────────────────────────────────────────────
_U = "uno dos tres cuatro cinco seis siete ocho nueve".split()


def _letra(n: int) -> str:
    esp = {10: "diez", 11: "once", 12: "doce", 13: "trece", 14: "catorce", 15: "quince", 16: "dieciséis",
           17: "diecisiete", 18: "dieciocho", 19: "diecinueve", 20: "veinte", 21: "veintiuno", 22: "veintidós",
           23: "veintitrés", 26: "veintiséis", 100: "cien"}
    if n in esp:
        return esp[n]
    if n < 10:
        return _U[n - 1]
    if n < 30:
        return "veinti" + _U[n - 21]
    if n < 100:
        d = {3: "treinta", 4: "cuarenta", 5: "cincuenta", 6: "sesenta", 7: "setenta", 8: "ochenta", 9: "noventa"}[n // 10]
        return d if n % 10 == 0 else f"{d} y {_U[n % 10 - 1]}"
    return "ciento " + _letra(n - 100)


def errores_lista_1_150(texto: str) -> int:
    esperado = [_letra(i) for i in range(1, 151)]
    obtenido = [x.strip().strip(".").lower() for x in texto.split(",") if x.strip()]
    return sum(1 for a, b in zip(esperado, obtenido) if a != b) + abs(len(esperado) - len(obtenido))


def _esfuerzo(cuerpo: dict, modelo: str, effort: str) -> None:
    """El esfuerzo como lo aplica el gestor (`traducir_razonamiento` de mcode-servidor): con `razonamiento_plantilla` en el
    catálogo, va a `chat_template_kwargs` con su mapa (Ternary Bonsai: su plantilla rechaza «high»; antes el benchmark
    mandaba el valor en bruto y el servidor respondía 500). Sin plantilla, `reasoning_effort` como antes."""
    from . import util
    try:
        cat = util.leer_json(rutas.CATALOGO, {}) or {}
        conf = ((cat.get("modelos", cat) or {}).get(modelo) or {}).get("razonamiento_plantilla")
    except Exception:   # noqa: BLE001
        conf = None
    if not isinstance(conf, dict) or not conf.get("clave"):
        cuerpo["reasoning_effort"] = effort
        return
    valor = (conf.get("mapa") or {}).get(str(effort), effort)
    kw = cuerpo.setdefault("chat_template_kwargs", {})
    if isinstance(valor, dict):
        kw.update({str(k): v for k, v in valor.items()})
    else:
        kw[conf["clave"]] = valor


def peticion(puerto: int, modelo: str, prompt: str, max_tokens: int, temperatura: float = 1.0,
             effort: str | None = "high", timeout: float = 3600) -> dict:
    import urllib.request
    cuerpo = {"model": modelo, "messages": [{"role": "user", "content": prompt}], "temperature": temperatura,
              "top_p": 1.0, "top_k": 0, "min_p": 0, "seed": 42, "max_tokens": max_tokens, "stream": True,
              "stream_options": {"include_usage": True}}
    if effort:
        _esfuerzo(cuerpo, modelo, effort)
    req = urllib.request.Request(f"http://127.0.0.1:{puerto}/v1/chat/completions", data=json.dumps(cuerpo).encode(),
                                 headers={"Content-Type": "application/json"})
    t0 = time.perf_counter()
    primero = visible = None
    texto, razon, fin, uso = [], 0, None, {}
    with urllib.request.urlopen(req, timeout=timeout) as r:
        for linea in r:
            linea = linea.decode("utf-8", "replace").strip()
            if not linea.startswith("data:") or linea == "data: [DONE]":
                continue
            d = json.loads(linea[5:])
            uso = d.get("usage") or uso
            for c in d.get("choices") or []:
                delta = c.get("delta") or {}
                t = time.perf_counter() - t0
                txt, rz = delta.get("content") or "", delta.get("reasoning_content") or delta.get("reasoning") or ""
                # Otros campos de texto (p. ej. `thinking`) también marcan el primer token.
                otro = any(isinstance(v, str) and v for k, v in delta.items()
                           if k not in ("role", "content", "reasoning_content", "reasoning"))
                if (txt or rz or otro) and primero is None:
                    primero = t
                if txt and visible is None:
                    visible = t
                texto.append(txt)
                razon += len(rz)
                fin = c.get("finish_reason") or fin
    total = time.perf_counter() - t0
    n = int(uso.get("completion_tokens") or 0)
    return {"ttft_s": round(primero, 3) if primero is not None else None, "ttft_visible_s": visible and round(visible, 3), "total_s": round(total, 3),
            "tok_s": round(n / (total - primero), 2) if primero and n and total > primero else None,
            "prompt_tokens": uso.get("prompt_tokens"), "completion_tokens": n, "finish": fin,
            "texto": "".join(texto), "chars_reasoning": razon}


def _mediana(valores: list) -> float | None:
    import statistics
    v = [x for x in valores if isinstance(x, (int, float))]
    return round(statistics.median(v), 2) if v else None


# ── Sesión de medida: un servidor propio en un puerto de prueba ────────────────────────────────────────────
def _descendientes(pid: int) -> set[int]:
    """`pid` y todos sus descendientes vivos (la función vive en `procesos`)."""
    from . import procesos
    return procesos.descendientes(pid)


def _hay_uso(ignorar_puerto: int | None = None, ignorar_pids: set[int] | frozenset = frozenset(),
             estado: dict | None = None, concurrente: bool = False) -> str:
    """Motivo para no medir ahora, o "" si nadie usa los modelos. Mira lo mismo que `nadie_trabajando`, pero sin
    contar como suelto el propio servidor de medida: ni el que escucha en su puerto ni ningún proceso de su árbol
    (megakernel corre como lanzador, `mkserve serve`, motor y frontal, y solo el frontal tiene puerto)."""
    import subprocess
    try:
        e = estado if estado is not None else json.loads(subprocess.run(
            [rutas.orden_propia("modelos-control"), "estado"], capture_output=True, text=True,
            timeout=30).stdout)
    except Exception as error:   # noqa: BLE001
        return f"no se pudo leer el estado de los modelos ({type(error).__name__})"   # Sin el texto
    ocupados = [m["nombre"] for m in e.get("modelos", []) if m.get("trabajando")]
    sueltos = [s for s in e.get("sueltos") or [] if ignorar_puerto not in (s.get("puertos") or [])
               and s.get("pid") not in ignorar_pids]
    if sueltos or (ocupados and not concurrente):   # `concurrente`: medida con carga concurrente
        return "hay modelos respondiendo: " + ", ".join(ocupados or ["procesos sueltos"])
    try:
        from . import generar
        if en_curso := generar.en_uso():
            return "hay generación en curso: " + ", ".join(en_curso)
    except Exception as error:   # noqa: BLE001
        return f"no se puede saber si hay generaciones en curso ({type(error).__name__})"   # falla cerrado
    return ""


def _respondiendo() -> list[str]:
    """Los modelos que están respondiendo ahora (para marcar una medida con carga concurrente)."""
    import subprocess
    try:
        e = json.loads(subprocess.run([rutas.orden_propia("modelos-control"), "estado"],
                                      capture_output=True, text=True, timeout=30).stdout)
    except Exception:   # noqa: BLE001
        return ["desconocido"]
    return [m["nombre"] for m in e.get("modelos", []) if m.get("trabajando")]


def _pedir(srv, *a, **k) -> dict:
    """`peticion` dentro de una medida. Una respuesta cortada (sin ningún token, o la conexión rota) casi siempre es
    que una carga de verdad canceló la medida: entonces se aplaza en vez de registrar un punto falso con 0 s. Si el
    servidor sigue vivo y sin uso, el punto queda marcado con su error y sin cifras."""
    try:
        p = peticion(srv.puerto, srv.modelo, *a, **k)
    except Exception:
        srv.comprobar()
        raise
    if p.get("ttft_s") is None:
        srv.comprobar()
        p.update(error="respuesta vacía", tok_s=None)
    return p


class _Servidor:
    """`mcode-servidor --servir-modelo <id> --motor <m> [--binario B]` en un puerto de prueba: nunca libera memoria
    ni apaga a nadie (sale con 75 si no cabe) y una carga de verdad lo cancela."""

    def __init__(self, ident: str, motor: str, binario: str | None = None, concurrente: bool = False):
        self.ident, self.motor, self.binario, self.concurrente = ident, motor, binario, concurrente

    def __enter__(self):
        import subprocess
        import motores_prueba as mp
        if motivo := _hay_uso(concurrente=self.concurrente):
            raise Aplazada(motivo)
        self.puerto = mp._puerto_libre()
        if not self.puerto:
            raise Aplazada("no hay puerto libre para medir")
        orden = [mp.SERVIDOR, "--servir-modelo", self.ident, "--puerto", str(self.puerto), "--motor", self.motor]
        if self.binario:
            orden += ["--binario", self.binario]
        if os.path.isfile(mp.ACCESO):
            orden = [mp.ACCESO, *orden]
        self.log = rutas.estado(f"medida-{self.motor}.log")
        from .util import abrir_privado
        with abrir_privado(self.log, "w") as salida:   # 0600
            self.proc = subprocess.Popen(orden, stdout=salida, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                         start_new_session=True, cwd=rutas.cwd_seguro())
        mp.marcar(self.proc, self.motor, self.ident, self.puerto)
        inicio = time.monotonic()
        while time.monotonic() - inicio < 900:
            if self.proc.poll() is not None:
                self._cerrar()
                if self.proc.returncode == 75:
                    raise Aplazada("no cabe sin apagar otro modelo")
                raise RuntimeError(f"el servidor salió con {self.proc.returncode} (registro en {self.log})")
            datos = (mp._get(f"http://127.0.0.1:{self.puerto}/v1/models") or {}).get("data") or []
            if datos:
                ids = [d.get("id") for d in datos]
                self.modelo = self.ident if self.ident in ids else ids[0]
                self.carga_s = round(time.monotonic() - inicio, 1)
                return self
            time.sleep(2)
        self._cerrar()
        raise RuntimeError("el servidor no arrancó en 15 min")

    def comprobar(self) -> None:
        """Entre pasadas: si alguien empezó a usar los modelos o una carga real nos canceló, se para aquí. El propio
        servidor de medida (en su puerto de prueba) no cuenta como «proceso suelto»."""
        if self.proc.poll() is not None:
            raise Aplazada("una carga de verdad canceló la medida")
        if motivo := _hay_uso(ignorar_puerto=self.puerto, ignorar_pids=_descendientes(self.proc.pid),
                              concurrente=self.concurrente):
            raise Aplazada(motivo)

    def _cerrar(self) -> None:
        import motores_prueba as mp
        mp._apagar(self.proc)
        mp.desmarcar(self.proc)

    def __exit__(self, *exc):
        self._cerrar()
        return False


CARACTERES_POR_TOKEN = 2.87   # medido con el tokenizador de Inkling sobre este texto


def _prompt_largo(lineas: int = 5600, nonce: str | None = None, aguja: bool = True) -> str:
    """Texto de relleno determinista. Con `nonce` (al PRINCIPIO, que es donde empareja la caché de prefijos de
    MTPLX, llama-server u oMLX) cada prefill en frío es de verdad en frío."""
    import random
    rnd = random.Random(7)
    suj = "el inventario,la bodega,el almacén norte,la oficina,el taller,la flota,el archivo,la planta".split(",")
    verb = "registró,revisó,trasladó,anotó,clasificó,descartó,reparó,etiquetó".split(",")
    obj = "cajas de tornillos,rollos de cable,piezas de repuesto,carpetas antiguas,lotes de pintura,palés de madera".split(",")
    cuerpo = [f"Entrada {i}: {rnd.choice(suj)} {rnd.choice(verb)} {rnd.randint(2, 999)} {rnd.choice(obj)} el día "
              f"{rnd.randint(1, 28)} del mes {rnd.randint(1, 12)}." for i in range(lineas)]
    if aguja:
        cuerpo.insert(lineas // 2, "Nota importante: la clave de acceso del archivo central es GIRASOL-7319.")
    if nonce:
        cuerpo.insert(0, f"Sesión de medida {nonce}. Lee el registro y contesta a la pregunta del final.")
    if not aguja:
        return "\n".join(cuerpo) + "\n\nPregunta: ¿cuántas entradas menciona el taller? Responde en una frase."
    return "\n".join(cuerpo) + ("\n\nPregunta: ¿cuál es la clave de acceso del archivo central? Responde solo con "
                               "la clave.")


LONGITUDES_PREFILL = (1024, 8192, 32768, 131072)


def _lineas_para(tokens: int) -> int:
    return max(4, int(tokens * CARACTERES_POR_TOKEN / 76))   # ~76 caracteres por línea de relleno


def _cabe(objetivo: int, contexto: int | None, salida: int) -> bool:
    """Primer filtro barato: ¿cabe un relleno de `objetivo` tokens (con Inkling sale ~0,98 de eso) más la salida?
    El definitivo es `_cabe_texto`, con los tokens por byte de este modelo."""
    return not contexto or objetivo * 0.98 + salida + 256 <= contexto


def _tokens_por_byte(srv, contexto: int | None) -> float | None:
    """Tokens por byte del relleno con el tokenizador de ESTE modelo, medidos una vez con ~1K de relleno.
    CARACTERES_POR_TOKEN se midió con Inkling; con Qwen2.5 el relleno de 32K salió de 38 924 tokens y el servidor
    de prueba (32 768) lo rechazó con un 400 que tumbaba el benchmark entero."""
    if not contexto:
        return None
    if getattr(srv, "tokens_por_byte", None) is None:
        import uuid
        srv.comprobar()
        texto = _prompt_largo(_lineas_para(1024), nonce=uuid.uuid4().hex, aguja=False)
        reales = peticion(srv.puerto, srv.modelo, texto, 1, effort="low").get("prompt_tokens") or 0
        srv.tokens_por_byte = reales / len(texto.encode("utf-8")) if reales else 1 / 2.0   # sin dato, prudente
    return srv.tokens_por_byte


def _cabe_texto(texto: str, contexto: int | None, salida: int, tpb: float | None) -> bool:
    """¿Cabe ESTE prompt más la salida en el contexto del servidor de prueba? Margen corto (64): la calibración
    de 1K lleva la pregunta final y ya sobrestima un poco; con Inkling el relleno de 32K cabe justo en 32 768."""
    if not contexto:
        return True
    tokens = len(texto.encode("utf-8")) * tpb if tpb else len(texto) / CARACTERES_POR_TOKEN
    return tokens + salida + 64 <= contexto


def _no_cabe(e: Exception) -> bool:
    """Un 400/413 del servidor porque el prompt supera su contexto: se omite esa longitud y se sigue."""
    import urllib.error
    return isinstance(e, urllib.error.HTTPError) and e.code in (400, 413)


def barrido_prefill(srv, longitudes=LONGITUDES_PREFILL, contexto: int | None = None, pasadas_frio: int = 3) -> dict:
    """Prefill fiable por longitud: en frío (nonce nuevo cada vez; 3 pasadas hasta 32K y 1 en las largas), en
    caliente (el mismo prompt otra vez) e incremental (mismo prefijo más un turno corto, el patrón de un agente).
    La salida es corta (32 tokens, razonamiento bajo) para que el tiempo sea casi todo prefill."""
    import uuid
    filas, omitidas = [], []
    tpb = _tokens_por_byte(srv, contexto)
    medidas_ok = []
    for n in longitudes:
        if not _cabe(n, contexto, 64) or not _cabe_texto(
                _prompt_largo(_lineas_para(n), nonce=uuid.uuid4().hex, aguja=False), contexto, 64, tpb):
            omitidas.append({"objetivo": n, "motivo": f"no cabe en el contexto de la prueba ({contexto})"})
            continue
        texto_base = None
        try:
            for i in range(pasadas_frio if n <= 32768 else 1):
                srv.comprobar()
                texto = _prompt_largo(_lineas_para(n), nonce=uuid.uuid4().hex, aguja=False)
                p = _pedir(srv, texto, 32, effort="low")
                p.pop("texto")
                filas.append({"objetivo": n, "modo": "frio", **p,
                              "prefill_tok_s": round(p["prompt_tokens"] / p["ttft_s"], 1) if p.get("prompt_tokens") and p.get("ttft_s") else None})
                texto_base = texto
            srv.comprobar()
            p = _pedir(srv, texto_base, 32, effort="low")
            p.pop("texto")
            filas.append({"objetivo": n, "modo": "caliente", **p})
            srv.comprobar()
            p = _pedir(srv, texto_base + "\n\nOtra pregunta breve: ¿qué día aparece primero?", 32,
                         effort="low")
            p.pop("texto")
            filas.append({"objetivo": n, "modo": "incremental", **p})
        except Exception as e:   # noqa: BLE001
            if not _no_cabe(e):
                raise
            filas[:] = [f for f in filas if f["objetivo"] != n]
            omitidas.append({"objetivo": n, "motivo": f"el servidor lo rechazó por contexto (HTTP {e.code})"})
            continue
        medidas_ok.append(n)
    longitudes = medidas_ok
    resumen = {}
    for n in longitudes:
        frio = [f for f in filas if f["objetivo"] == n and f["modo"] == "frio"]
        cal = [f for f in filas if f["objetivo"] == n and f["modo"] == "caliente"]
        inc = [f for f in filas if f["objetivo"] == n and f["modo"] == "incremental"]
        resumen[str(n)] = {"prompt_tokens": _mediana([f["prompt_tokens"] for f in frio]),
                           "ttft_frio_s": _mediana([f["ttft_s"] for f in frio]),
                           "prefill_frio_tok_s": _mediana([f["prefill_tok_s"] for f in frio]),
                           "ttft_caliente_s": _mediana([f["ttft_s"] for f in cal]),
                           "ttft_incremental_s": _mediana([f["ttft_s"] for f in inc]),
                           "decode_tok_s": _mediana([f["tok_s"] for f in frio + cal + inc])}
    return {"resumen": resumen, "detalle": filas, "omitidas": omitidas}


PROFUNDIDADES_DECODE = (0, 8192, 32768, 131072, 245760)


def barrido_decode(srv, profundidades=PROFUNDIDADES_DECODE, contexto: int | None = None,
                   effort: str | None = None) -> dict:
    """Decode según la profundidad de contexto (como `llama-bench -d`): un prompt de N tokens con nonce y 256 tokens
    de salida; tok/s = salida / (total − TTFT). Se salta lo que no cabe en el contexto del motor."""
    import uuid
    filas = []
    tpb = _tokens_por_byte(srv, contexto) if any(profundidades) else None
    for n in profundidades:
        if not _cabe(n, contexto, 256):
            continue
        texto = (_prompt_largo(_lineas_para(n), nonce=uuid.uuid4().hex, aguja=False) if n else
                 "Escribe un texto largo y variado sobre la historia de los relojes mecánicos.")
        if n and not _cabe_texto(texto, contexto, 256, tpb):
            continue
        srv.comprobar()
        # Con `none` Inkling piensa un poco igual; Ollama oculta esos tokens y no llega ningún texto, así que ahí
        # se mide con `effort="low"`.
        try:
            p = _pedir(srv, texto, 256, effort=(effort or "none") if n else "low")
        except Exception as e:   # noqa: BLE001
            if _no_cabe(e):
                continue
            raise
        p.pop("texto")
        filas.append({"profundidad": n, **p})
    return {"resumen": {str(f["profundidad"]): {"prompt_tokens": f["prompt_tokens"], "decode_tok_s": f["tok_s"],
                                                "ttft_s": f["ttft_s"]} for f in filas}, "detalle": filas}


PETICIONES = rutas.estado("peticiones.jsonl")


def _cuantil(xs: list, q: float):
    xs = sorted(x for x in xs if isinstance(x, (int, float)))
    return xs[min(len(xs) - 1, int(q * len(xs)))] if xs else None


# Por debajo, la velocidad de escribir no se puede medir: una respuesta de cuatro tokens sale en un suspiro que es casi todo
# de lo que tarda en empezar.
MIN_TOKENS_DECODE = 32


def _velocidades(peticiones: list[dict]) -> list:
    """Los tok/s de las respuestas con bastante texto para medirlos; sin ninguna, no hay velocidad."""
    return [e.get("decode_tok_s") for e in peticiones
            if isinstance(e.get("completion_tokens"), (int, float)) and e["completion_tokens"] >= MIN_TOKENS_DECODE]


def uso_real(dias: float = 7) -> dict:
    """Perfil del uso real por modelo y motor, del registro por petición que escribe mcode-servidor: tamaños de
    prompt y de salida, TTFT, prefill efectivo, decodificación y qué parte del prompt salió de la caché.

    Mira los últimos `dias`; de un modelo que no se usa desde antes, los `dias` anteriores a su última petición.
    `fecha` es la de esa última petición."""
    ventana = dias * 86400
    limite = time.time() - ventana
    grupos: dict = {}
    try:
        with open(PETICIONES, encoding="utf-8") as f:
            for linea in f:
                try:
                    e = json.loads(linea)
                except ValueError:
                    continue
                if e.get("ts", 0) > 0 and e.get("prompt_tokens"):
                    es = grupos.setdefault((e.get("modelo"), e.get("motor")), deque())
                    while es and es[0]["ts"] < e["ts"] - ventana:   # el registro va en orden: esto ya no entra
                        es.popleft()
                    es.append(e)
    except OSError:
        return {}
    res: dict = {}
    for (modelo, motor), todas in grupos.items():
        ultima = max(todas, key=lambda e: e["ts"])
        # reloj: solo elige qué peticiones se miden
        desde = limite if ultima["ts"] >= limite else ultima["ts"] - ventana
        es = [e for e in todas if e["ts"] >= desde]
        cache = [e.get("cached_tokens") for e in es if e.get("cached_tokens") is not None]
        res.setdefault(modelo, {})[motor] = {
            "tipo": "uso-real", "peticiones": len(es), "dias": dias,
            "fecha": ultima["fecha"] if isinstance(ultima.get("fecha"), str) else None,
            "prompt_tokens_p50": _cuantil([e["prompt_tokens"] for e in es], .5),
            "prompt_tokens_p90": _cuantil([e["prompt_tokens"] for e in es], .9),
            "completion_tokens_p50": _cuantil([e.get("completion_tokens") for e in es], .5),
            "ttft_p50_s": _cuantil([e.get("ttft_s") for e in es], .5),
            "ttft_p90_s": _cuantil([e.get("ttft_s") for e in es], .9),
            "prefill_p50_s": _cuantil([e.get("prefill_s") for e in es], .5),
            "prefill_p90_s": _cuantil([e.get("prefill_s") for e in es], .9),
            "decode_tok_s_p50": _cuantil(_velocidades(es), .5),
            "fraccion_cache_p50": _cuantil([c / e["prompt_tokens"] for e in es
                                            if (c := e.get("cached_tokens")) is not None], .5) if cache else None,
            "fuente_prefill": sorted({e.get("fuente_prefill") for e in es if e.get("fuente_prefill")}),
        }
    return res


def medir(ident: str, motor: str, version: str | None = None, binario: str | None = None,
          largo: bool = True, greedy: bool = False, contexto: int | None = None,
          prefill: bool = False, decode: bool = False, paralelo: int = 0,
          saltar: frozenset = frozenset(), effort_decode: str | None = None, memoria: bool = False,
          longitudes: tuple | None = None, profundidades: tuple | None = None, repeticiones: int = 3,
          extra: dict | None = None, concurrente: bool = False) -> list[dict]:
    """Benchmark completo de un modelo con un motor, en su propio servidor; registra y devuelve las entradas.
    Lanza Aplazada si hay alguien usando los modelos (antes o durante). `saltar`: tipos ya medidos (una ventana
    cortada no repite lo que ya registró)."""
    import motores_prueba as mp

    @mp._con_turno(2)
    def _medir():
        hechas = []
        catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
        spec = catalogo.get("modelos", catalogo).get(ident) or {}
        if binario:
            spec = {**spec, "motores": {motor: {**((spec.get("motores") or {}).get(motor) or {}), "binario_forzado": binario}}}
        antes = evidencia_motores.identidad(spec, motor)
        # Memoria = wired con el modelo cargado (y tras las pasadas) menos el de antes de arrancar el servidor.
        from . import procesos
        wired_antes = procesos.wired_gib() if memoria else None
        with _Servidor(ident, motor, binario, concurrente=concurrente) as srv:
            base = {"modelo": ident, "motor": motor, "version_motor": version, "carga_s": srv.carga_s,
                    "contexto": contexto, "estado": "ok", **(extra or {})}
            if concurrente and (otros := _respondiendo()):
                base["concurrente"] = ", ".join(otros)   # las cifras llevan la marca: se repiten en limpio
            wired_cargado = procesos.wired_gib() if memoria else None
            peticion(srv.puerto, srv.modelo, PROMPT_E1, 64, effort="low")   # calentamiento, no cuenta
            pasadas = []
            for _ in range(repeticiones if "benchmark" not in saltar else 0):
                srv.comprobar()
                p = _pedir(srv, PROMPT_E1, 6000)
                p["errores_1_150"] = errores_lista_1_150(p.pop("texto"))
                pasadas.append(p)
            if pasadas:
                hechas.append(registrar({**base, "tipo": "benchmark", "prompt": "numeros-1-150", "max_tokens": 6000,
                                         "temperatura": 1.0, "reasoning_effort": "high", "pasadas": len(pasadas),
                                         "tok_s_mediana": _mediana([p["tok_s"] for p in pasadas]),
                                         "ttft_visible_mediana_s": _mediana([p["ttft_visible_s"] for p in pasadas]),
                                         "total_mediana_s": _mediana([p["total_s"] for p in pasadas]),
                                         "completion_tokens_mediana": _mediana([p["completion_tokens"] for p in pasadas]),
                                         "calidad": f"{sum(1 for p in pasadas if p['errores_1_150'] == 0)}/{len(pasadas)} "
                                                    "listas correctas",
                                         "detalle": pasadas}))
                evidencia_motores.anotar(ident, spec, motor, evidencia_motores.TEXTO, True, antes=antes,
                                         tok_s=None if concurrente else hechas[-1]["tok_s_mediana"])
            if greedy and "benchmark-greedy" not in saltar:
                pasadas = []
                for prompt in PROMPTS_GREEDY:
                    srv.comprobar()
                    p = _pedir(srv, prompt, 512, temperatura=0.0, effort=None)
                    p["visible"] = bool(p.pop("texto").strip())
                    pasadas.append(p)
                hechas.append(registrar({**base, "tipo": "benchmark-greedy", "max_tokens": 512, "temperatura": 0.0,
                                         "prompt": "3 prompts propios (condiciones declaradas por Splash: voraz, un "
                                                   "carril, 512 tokens)", "pasadas": len(pasadas),
                                         "tok_s_mediana": _mediana([p["tok_s"] for p in pasadas]), "detalle": pasadas}))
            if prefill and "prefill" not in saltar:
                b = barrido_prefill(srv, longitudes=tuple(longitudes or LONGITUDES_PREFILL), contexto=contexto,
                                    pasadas_frio=repeticiones)
                hechas.append(registrar({**base, "tipo": "prefill", "pasadas": len(b["detalle"]),
                                         "prompt": "relleno con nonce al principio; salida de 32 tokens",
                                         "resumen": b["resumen"], "detalle": b["detalle"],
                                         "omitidas": b["omitidas"]}))
            if paralelo and paralelo > 1 and f"paralelo-{paralelo}" not in saltar:
                import threading
                srv.comprobar()
                resultados: list = [None] * paralelo
                t0 = time.perf_counter()

                def una(i):
                    try:
                        resultados[i] = peticion(srv.puerto, srv.modelo, PROMPT_E1, 6000)
                    except Exception as e:   # noqa: BLE001
                        resultados[i] = {"error": str(e)}
                hilos = [threading.Thread(target=una, args=(i,)) for i in range(paralelo)]
                for h in hilos:
                    h.start()
                for h in hilos:
                    h.join()
                pared = time.perf_counter() - t0
                for r in resultados:
                    if "texto" in r:
                        r["errores_1_150"] = errores_lista_1_150(r.pop("texto"))
                tokens = sum(r.get("completion_tokens") or 0 for r in resultados)
                hechas.append(registrar({**base, "tipo": f"paralelo-{paralelo}", "pasadas": paralelo,
                                         "prompt": "numeros-1-150 a la vez", "max_tokens": 6000,
                                         "tok_s_mediana": _mediana([r.get("tok_s") for r in resultados]),
                                         "tok_s_agregado": round(tokens / pared, 2) if pared else None,
                                         "pared_s": round(pared, 2), "detalle": resultados}))
            if decode and "decode-profundidad" not in saltar:
                d = barrido_decode(srv, profundidades=tuple(profundidades or PROFUNDIDADES_DECODE), contexto=contexto,
                                   effort=effort_decode)
                hechas.append(registrar({**base, "tipo": "decode-profundidad", "pasadas": len(d["detalle"]),
                                         "prompt": "relleno con nonce; 256 tokens de salida"
                                                   + (f"; razonamiento {effort_decode}" if effort_decode else ""),
                                         "resumen": d["resumen"],
                                         "detalle": d["detalle"]}))
            if largo and "contexto-largo" not in saltar and _cabe(148000, contexto, 3000) and _cabe_texto(
                    _prompt_largo(), contexto, 3000, _tokens_por_byte(srv, contexto)):
                srv.comprobar()
                p = _pedir(srv, _prompt_largo(), 3000, effort="low", timeout=3600)
                texto = p.pop("texto")
                vel_prefill = (p["prompt_tokens"] or 0) / p["ttft_s"] if p.get("ttft_s") else None
                hechas.append(registrar({**base, "tipo": "contexto-largo", "pasadas": 1,
                                         "prompt_tokens": p["prompt_tokens"], "prefill_tok_s": vel_prefill and round(vel_prefill, 1),
                                         "tok_s_mediana": p["tok_s"], "correcto": "GIRASOL-7319" in texto,
                                         "detalle": [p]}))
            if memoria and "memoria" not in saltar:
                wired_final = procesos.wired_gib()
                cargas = [w for w in (wired_cargado, wired_final) if isinstance(w, (int, float))]
                delta = (max(cargas) - wired_antes) if cargas and isinstance(wired_antes, (int, float)) else None
                hechas.append(registrar({**base, "tipo": "memoria", "pasadas": 1,
                                         "wired_antes_gib": wired_antes, "wired_cargado_gib": wired_cargado,
                                         "wired_final_gib": wired_final,
                                         "memoria_gib": round(delta, 2) if delta is not None else None,
                                         "fuente": "wired del sistema: con el modelo cargado menos antes de arrancar"}))
        return hechas

    res = _medir()
    if isinstance(res, tuple):   # el turno devolvió («aplazada», motivo)
        raise Aplazada(res[1])
    return res


# ── Comparación ciega por perfil ────────────────────────────────────────────────────────────────────────────
# Corpus fijo (código, texto, imagen) y catálogo con revisión, cuantización y licencia fijadas. La comparación es
# ciega: la calidad de un candidato no puede caer más de MARGEN_CALIDAD_PP puntos porcentuales bajo la del mejor
# control en ese perfil. MTP solo se da por «probado» si está medido. Este módulo define y valida el mecanismo y
# se prueba con dobles y con las medidas ya registradas, sin descargar ni cargar ningún peso.

DIR_FIXTURES_CIEGA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures_comparacion")
CATALOGO_CIEGA = os.path.join(DIR_FIXTURES_CIEGA, "catalogo.json")
CORPUS_CIEGA = os.path.join(DIR_FIXTURES_CIEGA, "corpus.json")
MARGEN_CALIDAD_PP = 2.0
PERFILES_CIEGA = ("texto", "codigo", "vision")
_RE_COMMIT_CIEGA = re.compile(r"[0-9a-f]{40}")
_RE_LICENCIA_CIEGA = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.+-]{1,63}$")
_ESTADOS_MTP = ("activo", "declarado", "ausente", "omitido")
_LICENCIAS_VACIAS = {"NOASSERTION", "UNKNOWN", "NONE", "SIN-DATO", "N/A"}


def _sin_acentos(valor) -> str:
    """Minúsculas sin acentos, para comparar palabras clave sin depender de la ortografía de la respuesta."""
    import unicodedata
    nf = unicodedata.normalize("NFD", str(valor or ""))
    return "".join(c for c in nf if unicodedata.combining(c) == 0).casefold()


def validar_catalogo_ciega(datos) -> dict:
    """El catálogo exige revisión (commit de 40), cuantización, licencia y perfiles válidos por modelo, y al menos
    un control y un candidato. No consulta la red ni descarga nada."""
    if not isinstance(datos, dict) or datos.get("version") != 1 or not isinstance(datos.get("modelos"), list):
        raise ValueError("catálogo de comparación ciega no válido")
    perfiles = set(datos.get("perfiles") or PERFILES_CIEGA)
    ids = set()
    for m in datos["modelos"]:
        if not isinstance(m, dict) or not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,95}", str(m.get("id") or "")):
            raise ValueError("identificador de modelo no válido en el catálogo de comparación ciega")
        ident = m["id"]
        if ident in ids:
            raise ValueError(f"identificador duplicado en el catálogo de comparación ciega: {ident}")
        ids.add(ident)
        if m.get("rol") not in ("control", "candidato"):
            raise ValueError(f"rol no válido en {ident}")
        if not _RE_COMMIT_CIEGA.fullmatch(str(m.get("revision") or "")):
            raise ValueError(f"falta la revisión (commit de 40) fijada en {ident}")
        if not isinstance(m.get("cuantizacion"), str) or not m["cuantizacion"].strip():
            raise ValueError(f"falta la cuantización fijada en {ident}")
        lic = str(m.get("licencia") or "").strip()
        if not _RE_LICENCIA_CIEGA.fullmatch(lic) or lic.upper() in _LICENCIAS_VACIAS:
            raise ValueError(f"licencia no válida en {ident}")
        if not isinstance(m.get("perfiles"), list) or not m["perfiles"] or not set(m["perfiles"]) <= perfiles:
            raise ValueError(f"perfiles no válidos en {ident}")
        mtp = m.get("mtp")
        if not isinstance(mtp, dict) or mtp.get("estado") not in _ESTADOS_MTP \
                or not isinstance(mtp.get("medido"), bool):
            raise ValueError(f"estado MTP no válido en {ident}")
    if not {"control", "candidato"} <= {m.get("rol") for m in datos["modelos"]}:
        raise ValueError("el catálogo de comparación ciega necesita al menos un control y un candidato")
    return datos


def leer_catalogo_ciega(ruta: str = CATALOGO_CIEGA) -> dict:
    with open(ruta, encoding="utf-8") as f:
        return validar_catalogo_ciega(json.load(f))


def validar_corpus_ciega(datos) -> list[dict]:
    if not isinstance(datos, dict) or datos.get("version") != 1 or not isinstance(datos.get("items"), list):
        raise ValueError("corpus de comparación ciega no válido")
    items = datos["items"]
    if not items:
        raise ValueError("el corpus de comparación ciega no tiene ítems")
    ids = set()
    for it in items:
        if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it["id"].strip():
            raise ValueError("ítem de corpus sin id")
        if it["id"] in ids:
            raise ValueError(f"id de corpus duplicado: {it['id']}")
        ids.add(it["id"])
        if not isinstance(it.get("prompt"), str) or not it["prompt"].strip():
            raise ValueError(f"prompt vacío en {it['id']}")
        if not isinstance(it.get("esperado"), list) or not it["esperado"]:
            raise ValueError(f"faltan palabras clave esperadas en {it['id']}")
        if it.get("perfil") not in PERFILES_CIEGA:
            raise ValueError(f"perfil no válido en {it['id']}")
        if it.get("tipo") not in ("texto", "imagen"):
            raise ValueError(f"tipo no válido en {it['id']}")
        if it["tipo"] == "imagen":
            imagen = os.path.join(DIR_FIXTURES_CIEGA, str(it.get("imagen") or ""))
            if not os.path.isfile(imagen):
                raise ValueError(f"la imagen del corpus no existe: {it.get('imagen')}")
    return items


def leer_corpus_ciega(ruta: str = CORPUS_CIEGA) -> list[dict]:
    with open(ruta, encoding="utf-8") as f:
        return validar_corpus_ciega(json.load(f))


def puntuar_item(texto, item: dict) -> float:
    """Fracción (0-1) de palabras clave esperadas presentes en la respuesta, sin mayúsculas ni acentos."""
    t = _sin_acentos(texto)
    claves = [c for c in (_sin_acentos(e) for e in item.get("esperado") or []) if c]
    if not claves:
        return 0.0
    return round(sum(1 for c in claves if c in t) / len(claves), 4)


def puntuar_corpus(puntuaciones) -> float:
    """Porcentaje (0-100) medio de calidad sobre ítems y repeticiones."""
    vals = [p for p in puntuaciones if isinstance(p, (int, float))]
    if not vals:
        return 0.0
    return round(100.0 * sum(vals) / len(vals), 1)


def _mtp_probado(mtp) -> dict:
    """MTP solo se da por «probado» si está medido; si no, queda declarado sin ganancia medida."""
    mtp = mtp if isinstance(mtp, dict) else {}
    medido = bool(mtp.get("medido"))
    return {"estado": mtp.get("estado"), "medido": medido, "probado": medido}


def predeterminado_perfil(perfil: str) -> str | None:
    """El predeterminado vigente del producto para un perfil, cuando la comparación no tiene línea base.
    Hoy solo el perfil visión lo tiene: el modelo instalado que se usa por omisión para mirar imágenes. Los demás
    perfiles no tienen predeterminado; sin línea base quedan sin dato. No descarga ni carga modelos."""
    if perfil == "vision":
        from . import modelo_omision
        return modelo_omision.instalado(vision=True)
    return None


def comparar_ciega(medidas: dict, catalogo: dict | None = None, *, margen_pp: float = MARGEN_CALIDAD_PP) -> dict:
    """Selección por perfil de la comparación ciega.

    `medidas` es {id: {"calidad_pp": float|None, "calidad_vision_pp": float|None, "tok_s": float|None,
    "pico_ram_gib": float|None}}. Por cada perfil, la línea base es la mejor calidad de los CONTROLES que lo
    cubren y tienen calidad medida; el perfil visión se compara con `calidad_vision_pp` (solo ítems de imagen)
    y el resto con `calidad_pp` (texto y código). Un candidato se descarta solo si hay evidencia de que su
    calidad cae más de `margen_pp` puntos porcentuales bajo esa línea (sin calidad medida no se descarta: queda
    «sin dato»). Entre los aceptables gana el de más calidad y, a igual calidad, más tok/s y menos pico de RAM.
    MTP solo cuenta como mejora si está medido. Un perfil sin línea base medida no elige candidato: conserva el
    predeterminado del producto (si lo tiene) y queda «sin línea base».
    """
    catalogo = catalogo if catalogo is not None else leer_catalogo_ciega()
    grupos: dict[str, dict[str, list[str]]] = {}
    for m in catalogo["modelos"]:
        for perfil in m["perfiles"]:
            g = grupos.setdefault(perfil, {"control": [], "candidato": []})
            g[m["rol"]].append(m["id"])
    por_id = {m["id"]: m for m in catalogo["modelos"]}
    resultado: dict[str, dict] = {}
    for perfil, g in grupos.items():
        # La visión se compara con su propia calidad (ítems de imagen); el resto, con la de texto.
        campo = "calidad_vision_pp" if perfil == "vision" else "calidad_pp"
        controles = [medidas[i] for i in g["control"]
                     if isinstance(medidas.get(i), dict) and medidas[i].get(campo) is not None]
        base = max((c[campo] for c in controles), default=None)
        aceptables, descartes, sin_dato = [], [], []
        for ident in g["candidato"]:
            med = medidas.get(ident)
            # Sin calidad medida para el perfil no se recomienda ni con velocidad:
            # queda «sin dato» (el contrato del docstring).
            if not isinstance(med, dict) or med.get(campo) is None:
                sin_dato.append(ident)
                continue
            if base is not None and med.get(campo) is not None and med[campo] < base - margen_pp:
                descartes.append({"id": ident,
                                  "motivo": f"calidad {med[campo]} pp cae más de {margen_pp} pp bajo el control {base} pp"})
            else:
                aceptables.append((ident, med))
        if base is None:
            # Sin línea base medida el perfil no elige candidato: conserva el predeterminado vigente
            # del producto (si lo tiene) y queda marcado «sin línea base».
            pred = predeterminado_perfil(perfil)
            resultado[perfil] = {"elegido": pred, "calidad_pp": None, "tok_s": None, "pico_ram_gib": None,
                                 "linea_control_pp": None, "linea_base": False, "mtp": None,
                                 "descartes": descartes, "sin_dato": sin_dato,
                                 "motivo": ("sin línea base: el perfil no tiene ningún control con calidad medida"
                                            + (f"; conserva el predeterminado {pred}" if pred
                                               else "; este perfil no tiene predeterminado"))}
            continue
        if aceptables:
            aceptables.sort(key=lambda im: (-(im[1].get(campo) if im[1].get(campo) is not None else -1.0),
                                            -(im[1].get("tok_s") if im[1].get("tok_s") is not None else -1.0),
                                            im[1].get("pico_ram_gib") if im[1].get("pico_ram_gib") is not None else float("inf")))
            ident, med = aceptables[0]
            resultado[perfil] = {"elegido": ident, "calidad_pp": med.get(campo), "tok_s": med.get("tok_s"),
                                 "pico_ram_gib": med.get("pico_ram_gib"), "linea_control_pp": base, "linea_base": True,
                                 "mtp": _mtp_probado(por_id.get(ident, {}).get("mtp")),
                                 "descartes": descartes, "sin_dato": sin_dato}
        else:
            resultado[perfil] = {"elegido": None, "linea_control_pp": base, "linea_base": True, "descartes": descartes,
                                 "sin_dato": sin_dato, "motivo": "ningún candidato medido y aceptable en este perfil"}
    return {"version": 1, "margen_pp": margen_pp, "perfiles": resultado}


def medidas_ciega(leer=None) -> dict:
    """{id: medidas} para los modelos del catálogo, desde las medidas ya registradas (representativas). Lo que no
    está medido queda con calidad null; no inicia consultas ni carga modelos."""
    leer = leer or representativas
    catalogo = leer_catalogo_ciega()
    res: dict[str, dict] = {}
    for m in catalogo["modelos"]:
        ident = m["id"]
        por_motor = (leer() or {}).get(ident) or {}
        mejor = None
        for motor, tipos in por_motor.items():
            ciega = tipos.get("ciega") or {}
            bench = tipos.get("benchmark") or {}
            if ciega.get("calidad_pp") is not None or ciega.get("pico_ram_gib") is not None or bench:
                cand = {"calidad_pp": ciega.get("calidad_pp"), "calidad_vision_pp": ciega.get("calidad_vision_pp"),
                        "tok_s": ciega.get("tok_s_mediana") or bench.get("tok_s_mediana"),
                        "pico_ram_gib": ciega.get("pico_ram_gib"), "motor": motor}
                if mejor is None or (cand["tok_s"] or 0) > (mejor["tok_s"] or 0):
                    mejor = cand
        res[ident] = mejor or {"calidad_pp": None, "tok_s": None, "pico_ram_gib": None, "motor": None}
    return res


def imprimir_ciega(e: dict) -> None:
    """Línea de la orden `--ciega`: tipo, calidad de texto, calidad de visión, tok/s y pico de RAM.
    La calidad de visión sale aquí para poder anotarla."""
    print(e["tipo"], e.get("calidad_pp"), e.get("calidad_vision_pp"),
          e.get("tok_s_mediana"), e.get("pico_ram_gib"))


def medir_ciega(ident: str, motor: str, *, repeticiones: int = 3, version: str | None = None,
                binario: str | None = None, contexto: int | None = None, pedir=None, memoria_fn=None,
                registrar_fn=None, extra: dict | None = None) -> dict:
    """Medición ciega de un modelo contra el corpus fijo: calidad por ítem y repetición, tok/s y pico de RAM.

    `pedir(prompt, imagen)` devuelve {"texto", "tok_s"} y `memoria_fn()` el pico de RAM cableada; se inyectan en
    las pruebas y los aporta la ventana de medición. Con `pedir` se puntúan todos los ítems, incluidos los de
    imagen, y la calidad de visión sale de los ítems de imagen (`calidad_vision_pp`). Si no se inyectan, abre su
    propio servidor de medida (como `medir`) y usa la vía de chat para los ítems de texto; los ítems de imagen
    quedan «requiere la vía de visión» (los mide el servicio VLM) y `calidad_vision_pp` queda sin dato. Registra
    una entrada `ciega` y la devuelve. Lanza Aplazada si hay alguien usando los modelos. No descarga ni carga
    pesos por su cuenta.
    """
    corpus = leer_corpus_ciega()
    catalogo = leer_catalogo_ciega()
    modelo = next((m for m in catalogo["modelos"] if m["id"] == ident), None)
    if modelo is None:
        raise ValueError(f"{ident} no está en el catálogo de comparación ciega")
    registrar_fn = registrar_fn or registrar
    texto_items = [it for it in corpus if it["tipo"] == "texto"]
    imagen_items = [it for it in corpus if it["tipo"] == "imagen"]
    puntuaciones, puntuaciones_imagen, toks, detalle = [], [], [], []
    pico = None
    if pedir is not None:
        for it in corpus:
            for _ in range(repeticiones):
                r = pedir(it["prompt"], it.get("imagen"))
                p = puntuar_item(r.get("texto"), it)
                if it["tipo"] == "imagen":
                    puntuaciones_imagen.append(p)
                else:
                    puntuaciones.append(p)
                if r.get("tok_s") is not None:
                    toks.append(r["tok_s"])
                detalle.append({"item": it["id"], "puntuacion": p, "tok_s": r.get("tok_s")})
        pico = memoria_fn() if memoria_fn is not None else None
    else:
        with _Servidor(ident, motor, binario) as srv:
            peticion(srv.puerto, srv.modelo, PROMPT_E1, 64, effort="low")   # calentamiento, no cuenta
            for it in texto_items:
                for _ in range(repeticiones):
                    srv.comprobar()
                    p = _pedir(srv, it["prompt"], 512, temperatura=0.0, effort="low")
                    punt = puntuar_item(p.pop("texto", None), it)
                    puntuaciones.append(punt)
                    if p.get("tok_s") is not None:
                        toks.append(p["tok_s"])
                    detalle.append({"item": it["id"], "puntuacion": punt, "tok_s": p.get("tok_s")})
            from . import procesos
            pico = procesos.wired_gib()
        for it in imagen_items:
            detalle.append({"item": it["id"], "puntuacion": None, "motivo": "requiere la vía de visión"})
    return registrar_fn({"tipo": "ciega", "modelo": ident, "motor": motor, "version_motor": version,
                         "revision": modelo["revision"], "cuantizacion": modelo["cuantizacion"],
                         "repeticiones": repeticiones, "contexto": contexto, "estado": "ok",
                         "calidad_pp": puntuar_corpus(puntuaciones),
                         "calidad_vision_pp": puntuar_corpus(puntuaciones_imagen) if puntuaciones_imagen else None,
                         "tok_s_mediana": _mediana(toks),
                         "pico_ram_gib": round(pico, 2) if isinstance(pico, (int, float)) else None,
                         "items_texto": len(texto_items), "items_imagen": len(imagen_items),
                         "detalle": detalle, **(extra or {})})

# ── Recomendación multimodal de embeddings por datos medidos ──

# El modelo que Brida sirve hoy por modalidad (vía de producción, no una preferencia editable):
# texto/código lo consulta busqueda_semantica.py en el servicio egemma; imagen, audio y vídeo los
# indexa artefactos_busqueda.py con su MODELO_DEFECTO («embeddinggemma-2»). La recomendación nunca
# borra la elección manual del usuario: solo orienta al autopiloto y es reversible (VISIÓN, principio 1).
BASELINE_EMBEDDINGS = {
    "texto_codigo": ("embeddinggemma-2", "egemma"),
    "imagen": ("embeddinggemma-2", "egemma"),
    "audio": ("embeddinggemma-2", "egemma"),
    "video": ("embeddinggemma-2", "egemma"),
}

# Título visible por modalidad: el motivo que lee el usuario no lleva el identificador interno
# («texto_codigo», «video»), sino el nombre que se muestra en la vista.
TITULOS_MODALIDADES = {
    "texto_codigo": "Texto y código",
    "imagen": "Imagen",
    "audio": "Audio",
    "video": "Vídeo",
}


def _fila_recall(f: dict, mod: str):
    """Las métricas de recall/nDCG de una fila del benchmark para una modalidad, o None si no las trae."""
    cols = f.get("colecciones") if isinstance(f.get("colecciones"), dict) else {}
    col = cols.get(mod)
    if not isinstance(col, dict):
        return None
    r, n = col.get("recall10"), col.get("ndcg10")
    if not isinstance(r, (int, float)) or isinstance(r, bool) or not isinstance(n, (int, float)) or isinstance(n, bool):
        return None
    return {"recall10": r, "ndcg10": n, "latencia_p50_ms": col.get("latencia_p50_ms"),
            "memoria_pico_gib": f.get("memoria_pico_gib"), "revision": f.get("revision"),
            "cuantizacion": f.get("cuantizacion")}


def recomendacion_embeddings(medidas_fn=None) -> dict:
    """Recomendación por modalidad del mejor modelo de embeddings medido.

    Solo compara filas del benchmark de recall (`modalidad_benchmark: recall-ndcg`) de la versión de
    corpus más reciente. Un candidato gana si supera al baseline medido en recall@10 (desempate:
    nDCG@10); si el baseline no tiene medida, se mantiene el modelo existente con su motivo: sin
    comparación no se recomienda un cambio. Nunca lanza ni mide: solo lee medidas ya registradas.
    """
    filas = [f for f in (medidas_fn or leer)() if isinstance(f, dict)]
    recall = [f for f in filas if f.get("modalidad_benchmark") == "recall-ndcg"]
    if not recall:
        return {"version": 1, "fixture_version": None,
                "modalidades": {m: {"recomendado": {"modelo": modelo, "motor": motor,
                                                    "revision": None, "cuantizacion": None},
                                    "cambio": False,
                                    "motivo": "sin medidas de recall ni nDCG todavía; se mantiene el modelo existente",
                                    "metricas": None, "baseline_metricas": None}
                                for m, (modelo, motor) in BASELINE_EMBEDDINGS.items()}}
    fixture_version = max(str(f.get("fixture_version") or "") for f in recall)
    vigentes = sorted((f for f in recall if str(f.get("fixture_version") or "") == fixture_version),
                      key=lambda f: str(f.get("fecha") or ""))
    ultimas = {}
    for f in vigentes:
        ultimas[(str(f.get("modelo")), str(f.get("motor")))] = f

    modalidades = {}
    for mod, (base_modelo, base_motor) in BASELINE_EMBEDDINGS.items():
        fila_base = ultimas.get((base_modelo, base_motor))
        metricas_base = _fila_recall(fila_base, mod) if fila_base else None
        if metricas_base is None:
            modalidades[mod] = {"recomendado": {"modelo": base_modelo, "motor": base_motor,
                                                "revision": None, "cuantizacion": None},
                                "cambio": False,
                                "motivo": "el baseline de esta modalidad no tiene medida; sin comparación no se "
                                          "recomienda un cambio y se mantiene el modelo existente",
                                "metricas": None, "baseline_metricas": None}
            continue
        candidatos = []
        for (modelo, motor), fila in ultimas.items():
            metricas = _fila_recall(fila, mod)
            if metricas:
                candidatos.append(((modelo, motor), metricas, fila))
        candidatos.sort(key=lambda c: (c[1]["recall10"], c[1]["ndcg10"]), reverse=True)
        (modelo, motor), metricas, fila = candidatos[0]
        mismo = (modelo, motor) == (base_modelo, base_motor)
        gana = (metricas["recall10"] > metricas_base["recall10"]
                or (metricas["recall10"] == metricas_base["recall10"] and metricas["ndcg10"] > metricas_base["ndcg10"]))
        if gana and not mismo:
            modalidades[mod] = {
                "recomendado": {"modelo": modelo, "motor": motor,
                                "revision": fila.get("revision"), "cuantizacion": fila.get("cuantizacion")},
                "cambio": True,
                "motivo": f"gana al baseline medido de {TITULOS_MODALIDADES[mod]} (recall@10 {metricas['recall10']} "
                          f"frente a {metricas_base['recall10']})",
                "metricas": metricas, "baseline_metricas": metricas_base}
        elif mismo:
            modalidades[mod] = {
                "recomendado": {"modelo": base_modelo, "motor": base_motor,
                                "revision": fila_base.get("revision"), "cuantizacion": fila_base.get("cuantizacion")},
                "cambio": False,
                "motivo": "el modelo existente es el candidato medido de esta modalidad; sus métricas lo confirman",
                "metricas": metricas_base, "baseline_metricas": metricas_base}
        else:
            modalidades[mod] = {
                "recomendado": {"modelo": base_modelo, "motor": base_motor,
                                "revision": fila_base.get("revision"), "cuantizacion": fila_base.get("cuantizacion")},
                "cambio": False,
                "motivo": f"ningún candidato supera al baseline medido de {TITULOS_MODALIDADES[mod]} (recall@10 {metricas['recall10']} "
                          f"frente a {metricas_base['recall10']}); se mantiene el modelo existente",
                "metricas": metricas_base, "baseline_metricas": metricas_base}
    return {"version": 1, "fixture_version": fixture_version, "modalidades": modalidades}

if __name__ == "__main__":   # python3 -m gestor_modelos.medidas
    argumentos = sys.argv[1:]
    if "--recomendacion-embeddings" in argumentos:
        print(json.dumps(recomendacion_embeddings(), ensure_ascii=False, indent=1))
    else:
        a = [x for x in argumentos if not x.startswith("--")]
        ciega = "--ciega" in argumentos
        if len(a) < 2:
            print(json.dumps(representativas(), ensure_ascii=False, indent=1))
        else:
            try:
                if ciega:
                    e = medir_ciega(a[0], a[1], version=a[2] if len(a) > 2 else None)
                    imprimir_ciega(e)
                else:
                    for e in medir(a[0], a[1], a[2] if len(a) > 2 else None):
                        print(e["tipo"], e.get("tok_s_mediana"), e.get("calidad") or e.get("correcto"))
            except Aplazada as e:
                print(f"Medida aplazada: {e}")
