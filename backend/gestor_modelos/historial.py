"""Historial de uso agregado por hora, modelo, motor, versión e instancia (comparativa con otras apps).

`peticiones.jsonl` (lo escribe el proxy de cada gestor, sin texto) se recorta a 16 MiB. Aquí se resume de forma
incremental en SQLite (`historial.sqlite3`, 0600), con sumas y cuentas por hora, nunca prompts:
- `ingerir()` lee desde la última petición contada. El registro se recorta quedándose con su final: entonces se busca esa
  petición en el archivo nuevo, porque volver a empezar sumaría otra vez lo que ya estaba. Lo llama el vigilante en cada
  pasada y la app al pedir el uso, de uno en uno.
- `_corregir()` arregla una vez lo que se contó de más antes de hacerlo así (hasta): las horas que aún cubre el registro se
  rehacen con él y las filas repetidas se quitan. De lo anterior no queda con qué comparar: `exacto_desde()` dice desde qué
  hora son seguras las cifras. `_sin_la_entrada_doble()` la adelanta, también una vez, hasta después de lo último que pudo
  llevar dos veces los tokens que Splash ya tenía en caché.
- Cada hora se guarda como el instante UTC en que empezó en este Mac, con su «Z»: al viajar no se desplaza, y con minutos
  valen también los husos de media hora. Las de antes, en hora local y sin «Z», las pasa `_migrar()` al abrir la base.
- `consultar()` devuelve filas por hora o por día para `modelos-control uso`.
- `cache()` da la tasa de aciertos de la caché de prompts por modelo, motor y versión, y si el motor informa de
  ella. `regresiones()` avisa si, tras cambiar de versión, el modelo tarda más en contestar porque la caché acierta menos
  (`mas_lento` en la fila de esa versión). Solo avisa; nunca actúa.
- `prometheus()` es el texto en formato de exposición, que el vigilante escribe a un archivo SOLO si el usuario lo
  activa (desactivado por defecto).
"""
from __future__ import annotations

import calendar
import json
import os
import sqlite3
import time

from . import rutas, util

DB = rutas.estado("historial.sqlite3")
PETICIONES = rutas.estado("peticiones.jsonl")
CURSOR = rutas.estado("historial.cursor.json")
PROM = rutas.estado("metricas.prom")
CAIDA_CACHE = 0.20      # 20 puntos menos de tasa de aciertos tras cambiar de versión
MAS_ESPERA = 1.3        # y un 30 % más de espera hasta la primera palabra: es lo que nota la persona
MIN_PETICIONES = 20     # por versión, para poder comparar

_ESQUEMA = """
CREATE TABLE IF NOT EXISTS horas (
  hora TEXT NOT NULL, modelo TEXT NOT NULL, motor TEXT NOT NULL, version TEXT NOT NULL, instancia TEXT NOT NULL,
  peticiones INTEGER NOT NULL DEFAULT 0, stream INTEGER NOT NULL DEFAULT 0,
  prompt_tokens INTEGER NOT NULL DEFAULT 0, completion_tokens INTEGER NOT NULL DEFAULT 0,
  con_cache INTEGER NOT NULL DEFAULT 0, prompt_tokens_con_cache INTEGER NOT NULL DEFAULT 0,
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  ttft_n INTEGER NOT NULL DEFAULT 0, ttft_s REAL NOT NULL DEFAULT 0, ttft_max_s REAL NOT NULL DEFAULT 0,
  prefill_n INTEGER NOT NULL DEFAULT 0, prefill_s REAL NOT NULL DEFAULT 0, prefill_tokens INTEGER NOT NULL DEFAULT 0,
  decode_n INTEGER NOT NULL DEFAULT 0, decode_tokens INTEGER NOT NULL DEFAULT 0, decode_s REAL NOT NULL DEFAULT 0,
  total_s REAL NOT NULL DEFAULT 0,
  PRIMARY KEY (hora, modelo, motor, version, instancia)
);
"""


_UTC = "%Y-%m-%dT%H:%MZ"
_LOCALES = "hora NOT LIKE '%Z'"


def _hora_utc(instante: float) -> str:
    """El instante UTC en que empezó la hora local de este Mac a la que pertenece `instante`."""
    local = time.localtime(instante)
    return time.strftime(_UTC, time.gmtime(int(instante) - local.tm_min * 60 - local.tm_sec))


def _local_a_utc(hora: str) -> str:
    """La misma marca para una hora local sin zona («AAAA-MM-DDTHH») del huso de este Mac."""
    return time.strftime(_UTC, time.gmtime(time.mktime(time.strptime(hora, "%Y-%m-%dT%H"))))


def hora_local(hora: str) -> str:
    """La hora local («AAAA-MM-DDTHH») de una hora guardada, que es como se enseña. Sin «Z» ya lo está."""
    if not hora.endswith("Z"):
        return hora
    return time.strftime("%Y-%m-%dT%H", time.localtime(calendar.timegm(time.strptime(hora, _UTC))))


def _copiar_antes_de_migrar() -> None:
    """Guarda la base tal como está. La primera copia es la buena: una posterior no la pisa."""
    destino = DB + ".antes-de-utc"
    if os.path.exists(destino):
        return
    tmp = destino + ".tmp"
    os.close(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600))
    lectura = sqlite3.connect(DB, timeout=10)   # otra conexión: la que migra ya tiene su transacción abierta
    try:
        lectura.execute("VACUUM INTO ?", (tmp,))
    finally:
        lectura.close()
    os.replace(tmp, destino)


def _migrar(c: sqlite3.Connection) -> None:
    """Pasa a UTC las horas guardadas en hora local, en una sola transacción y con copia previa. La «Z» dice cuáles faltan: si
    una Brida anterior vuelve a apuntar en hora local, se pasan solo esas. Las que caen en la misma hora se suman."""
    if not c.execute(f"SELECT 1 FROM horas WHERE {_LOCALES} LIMIT 1").fetchone():
        return
    c.execute("BEGIN IMMEDIATE")
    try:
        filas = c.execute(f"SELECT hora, modelo, motor, version, instancia, {', '.join(_SUMAS)} FROM horas "
                          f"WHERE {_LOCALES} ORDER BY rowid").fetchall()
        if filas:   # otro proceso pudo pasarlas mientras se esperaba el turno
            _copiar_antes_de_migrar()
        for hora, *resto in filas:
            _acumular(c, (_local_a_utc(hora), *resto[:4]), resto[4:])
        c.execute(f"DELETE FROM horas WHERE {_LOCALES}")
        c.commit()
    except BaseException:
        c.rollback()
        raise


def _acumular(c: sqlite3.Connection, clave: tuple, sumas) -> None:
    """Suma a la fila de `clave`, que se crea si falta; «ttft_max_s» es el máximo."""
    c.execute("INSERT OR IGNORE INTO horas (hora, modelo, motor, version, instancia) VALUES (?,?,?,?,?)", clave)
    c.execute(f"""UPDATE horas SET {", ".join(
        f"{s}=MAX({s}, ?)" if s == "ttft_max_s" else f"{s}={s}+?" for s in _SUMAS)}
                 WHERE hora=? AND modelo=? AND motor=? AND version=? AND instancia=?""", (*sumas, *clave))


def _conexion() -> sqlite3.Connection:
    nuevo = not os.path.exists(DB)
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    if nuevo:
        os.close(os.open(DB, os.O_WRONLY | os.O_CREAT, 0o600))
    c = sqlite3.connect(DB, timeout=10)
    c.executescript(_ESQUEMA)
    _migrar(c)
    return c


def _versiones() -> dict:
    try:
        with open(rutas.estado("versiones.json"), encoding="utf-8") as f:
            return json.load(f) or {}
    except (OSError, ValueError):
        return {}


_SUMAS = ("peticiones", "stream", "prompt_tokens", "completion_tokens", "con_cache", "prompt_tokens_con_cache", "cached_tokens",
          "ttft_n", "ttft_s", "ttft_max_s", "prefill_n", "prefill_s", "prefill_tokens", "decode_n", "decode_tokens", "decode_s",
          "total_s")


def _cifra(e: dict, campo: str) -> float | None:
    """El número de un campo; lo que no lo es cuenta como que falta."""
    valor = e.get(campo)
    return valor if isinstance(valor, (int, float)) and not isinstance(valor, bool) else None


def _hora(e: dict) -> str:
    return _hora_utc(_cifra(e, "ts") or time.time())


def _clave(e: dict) -> tuple[str, str, str, str]:
    return _hora(e), str(e.get("modelo") or "?"), str(e.get("motor") or "?"), str(e.get("instancia") or "?")


def _sumar(a: list, e: dict) -> None:
    pt, ct = int(_cifra(e, "prompt_tokens") or 0), int(_cifra(e, "completion_tokens") or 0)
    en_cache, ttft, prefill, decode = (_cifra(e, c) for c in ("cached_tokens", "ttft_s", "prefill_s", "decode_tok_s"))
    a[0] += 1
    a[1] += 1 if e.get("stream") else 0
    a[2] += pt
    a[3] += ct
    if en_cache is not None:
        a[4] += 1
        a[5] += pt
        a[6] += int(en_cache)
    if ttft is not None:
        a[7] += 1
        a[8] += float(ttft)
        a[9] = max(a[9], float(ttft))
    if prefill:
        a[10] += 1
        a[11] += float(prefill)
        a[12] += max(0, pt - int(en_cache or 0))
    if decode and ct:
        a[13] += 1
        a[14] += ct
        a[15] += ct / float(decode)
    a[16] += float(_cifra(e, "total_s") or 0)


def _lineas(f):
    """(petición, dónde acaba) de cada línea entera desde donde está `f`. Una a medias se lee en la próxima pasada."""
    while (linea := f.readline()).endswith(b"\n"):
        try:
            e = json.loads(linea)
        except ValueError:
            continue
        if isinstance(e, dict):
            yield e, f.tell()


def _leer_cursor() -> dict:
    cur = util.leer_json(CURSOR, {})
    # Un campo de otra forma cuenta como que falta: se vuelve a situar por la última petición contada.
    return {k: v for k, v in cur.items() if isinstance(v, {"pos": int, "inodo": int}.get(k, str))}


def _donde_seguir(cur: dict, f, st: os.stat_result) -> int:
    """Desde dónde queda por contar. Con el archivo recortado, detrás de la última petición contada; si ya no está, todo lo
    que hay es nuevo."""
    if cur.get("inodo") == st.st_ino and cur.get("pos", 0) <= st.st_size:
        return cur.get("pos", 0)
    ultima = cur.get("ultima")
    return next((fin for e, fin in _lineas(f) if e.get("id") == ultima), 0) if ultima else 0


def ingerir(max_lineas: int = 200000) -> int:
    """Resume en SQLite las peticiones nuevas de `peticiones.jsonl`. Devuelve cuántas ha leído."""
    if not os.path.exists(PETICIONES):
        return 0
    with util.cerrojo(CURSOR + ".lock"):   # dos a la vez contarían lo mismo
        cur = _leer_cursor()
        if "exacto_desde" not in cur:
            cur = _corregir(cur)
        if "entrada_revisada" not in cur:
            cur = _sin_la_entrada_doble(cur)
        exacto = cur["exacto_desde"]
        if exacto and not exacto.endswith("Z"):   # el de antes, en hora local
            exacto = _local_a_utc(exacto)
        versiones = _versiones()   # para las que no dicen con cuál se sirvieron
        filas: dict = {}
        n, ultima = 0, cur.get("ultima")
        with open(PETICIONES, "rb") as f:
            st = os.fstat(f.fileno())
            pos = _donde_seguir(cur, f, st)
            f.seek(pos)
            for e, fin in _lineas(f):
                hora, modelo, motor, instancia = _clave(e)
                version = e.get("version") if isinstance(e.get("version"), str) else versiones.get(motor)
                _sumar(filas.setdefault((hora, modelo, motor, str(version or "?"), instancia), [0] * 17), e)
                pos, ultima = fin, e.get("id") or ultima
                n += 1
                if n >= max_lineas:
                    break
        if filas:
            with _conexion() as c:
                for clave, a in filas.items():
                    _acumular(c, clave, a)
        util.guardar_json(CURSOR, {"inodo": st.st_ino, "pos": pos, "ultima": ultima, "exacto_desde": exacto, "entrada_revisada": True}, 0o600)
    return n


def _corregir(cur: dict) -> dict:
    """Rehace con el registro las horas que todavía cubre enteras y quita las filas repetidas de las demás, que son iguales en
    todo menos en la versión del motor. Guarda antes una copia. Devuelve el cursor con `exacto_desde`."""
    if not os.path.exists(DB):
        return {**cur, "exacto_desde": ""}
    contadas: dict = {}
    primera = ultima = None
    # Qué se contó ya de un archivo recortado que el cursor no conoce; el cursor se guarda al acabar de contar.
    contado_a_las = os.path.getmtime(CURSOR if os.path.exists(CURSOR) else DB)
    with open(PETICIONES, "rb") as f:
        mismo = cur.get("inodo") == os.fstat(f.fileno()).st_ino
        for e, fin in _lineas(f):
            primera = primera or _hora(e)
            if fin > cur.get("pos", 0) if mismo else (e.get("ts") or 0) > contado_a_las:
                break
            _sumar(contadas.setdefault(_clave(e), [0] * 17), e)
            ultima = e.get("id") or ultima
    with _conexion() as c:
        copia = sqlite3.connect(DB + ".antes-de-corregir")
        c.backup(copia)
        copia.close()
        os.chmod(DB + ".antes-de-corregir", 0o600)
        c.execute("""DELETE FROM horas WHERE EXISTS (SELECT 1 FROM horas o WHERE o.rowid < horas.rowid AND o.hora = horas.hora
                     AND o.modelo = horas.modelo AND o.motor = horas.motor AND o.instancia = horas.instancia
                     AND o.peticiones = horas.peticiones AND o.prompt_tokens = horas.prompt_tokens
                     AND o.completion_tokens = horas.completion_tokens)""")
        for clave, a in contadas.items():
            filas = c.execute("SELECT rowid, peticiones FROM horas WHERE hora=? AND modelo=? AND motor=? AND instancia=? "
                              "ORDER BY rowid", clave).fetchall()
            if clave[0] <= primera or not filas or sum(p for _, p in filas) == a[0]:
                continue   # la primera hora del registro puede estar cortada
            c.execute(f"UPDATE horas SET {', '.join(f'{s}=?' for s in _SUMAS)} WHERE rowid=?", (*a, filas[0][0]))
            c.executemany("DELETE FROM horas WHERE rowid=?", [(r,) for r, _ in filas[1:]])
    return {**cur, "ultima": ultima, "exacto_desde": _siguiente(primera) if primera else ""}


def _sin_la_entrada_doble(cur: dict) -> dict:
    """Las cifras son seguras después de la última petición cuya entrada pudo contarse mal: sin decir con qué versión se sirvió y con
    al menos el doble de tokens de los que había en caché, no se distingue la que los lleva dos veces de una con mucho texto nuevo."""
    ultima = ""
    with open(PETICIONES, "rb") as f:
        for e, _ in _lineas(f):
            cache = int(e.get("cached_tokens") or 0)
            if e.get("motor") == "splash" and "version" not in e and cache and int(e.get("prompt_tokens") or 0) >= 2 * cache:
                ultima = max(ultima, _siguiente(_hora(e)))
    exacto = cur["exacto_desde"] or ""
    if exacto and not exacto.endswith("Z"):
        exacto = _local_a_utc(exacto)
    return {**cur, "exacto_desde": max(exacto, ultima)}


def _siguiente(hora: str) -> str:
    return time.strftime(_UTC, time.gmtime(calendar.timegm(time.strptime(hora, _UTC)) + 3600))


def exacto_desde() -> str | None:
    """La primera hora local con las cifras seguras; `None` si lo son todas. Antes puede haber peticiones contadas dos veces."""
    exacto = _leer_cursor().get("exacto_desde") or None
    return hora_local(exacto) if exacto else None


def _derivar(f: dict) -> dict:
    """Medias y tasas legibles a partir de las sumas de una fila agregada."""
    d = lambda a, b: round(a / b, 3) if b else None   # noqa: E731
    return {**{k: f[k] for k in ("peticiones", "prompt_tokens", "completion_tokens", "cached_tokens",
                                 "prompt_tokens_con_cache")},
            # Aditivo: las sumas, para que un total sea lo hecho entre lo que se tardó y no una media de medias.
            "tiempos": {**{k: f[k] for k in ("ttft_n", "prefill_tokens", "decode_tokens")},
                        **{k: round(f[k], 3) for k in ("ttft_s", "prefill_s", "decode_s")}},
            "ttft_medio_s": d(f["ttft_s"], f["ttft_n"]), "ttft_max_s": round(f["ttft_max_s"], 3) or None,
            "prefill_medio_s": d(f["prefill_s"], f["prefill_n"]),
            "prefill_tok_s": d(f["prefill_tokens"], f["prefill_s"]),
            "decode_tok_s": d(f["decode_tokens"], f["decode_s"]),
            "tasa_cache": d(f["cached_tokens"], f["prompt_tokens_con_cache"]),
            "informa_cache": d(f["con_cache"], f["peticiones"])}


def _desde_utc(dias: float) -> str:
    """La primera hora UTC de los últimos días. Con días enteros son los del calendario local, que es como se enseñan:
    «hoy» empieza a medianoche y siete días, a la de hace seis."""
    ahora = time.time()
    if dias != int(dias) or dias < 1:
        return _hora_utc(ahora - dias * 86400)
    hoy = time.localtime(ahora)
    inicio = time.mktime((hoy.tm_year, hoy.tm_mon, hoy.tm_mday - int(dias) + 1, 0, 0, 0, 0, 0, -1))
    return time.strftime(_UTC, time.gmtime(inicio))


_CAMPOS = ("peticiones", "prompt_tokens", "completion_tokens", "cached_tokens", "con_cache",
           "prompt_tokens_con_cache", "ttft_n", "ttft_s", "ttft_max_s", "prefill_n", "prefill_s",
           "prefill_tokens", "decode_tokens", "decode_s")


def consultar(dias: float = 7, modelo: str | None = None, motor: str | None = None, por: str = "hora") -> list[dict]:
    if not os.path.exists(DB):
        return []
    desde = _desde_utc(dias)
    q = f"""SELECT hora, modelo, motor, version, SUM(peticiones) peticiones, SUM(prompt_tokens) prompt_tokens,
            SUM(completion_tokens) completion_tokens, SUM(cached_tokens) cached_tokens, SUM(con_cache) con_cache,
            SUM(prompt_tokens_con_cache) prompt_tokens_con_cache, SUM(ttft_n) ttft_n, SUM(ttft_s) ttft_s,
            MAX(ttft_max_s) ttft_max_s, SUM(prefill_n) prefill_n, SUM(prefill_s) prefill_s,
            SUM(prefill_tokens) prefill_tokens, SUM(decode_tokens) decode_tokens, SUM(decode_s) decode_s
            FROM horas WHERE hora >= ? AND NOT ({_LOCALES}) {"AND modelo = ?" if modelo else ""} {"AND motor = ?" if motor else ""}
            GROUP BY hora, modelo, motor, version ORDER BY hora, modelo, motor, version"""
    args = [desde] + ([modelo] if modelo else []) + ([motor] if motor else [])
    c = _conexion()
    c.row_factory = sqlite3.Row
    try:
        agregadas: dict = {}
        for r in c.execute(q, args):
            clave = (hora_local(r["hora"])[:13 if por == "hora" else 10], r["modelo"], r["motor"], r["version"])
            suma = agregadas.get(clave)
            if suma is None:
                agregadas[clave] = {k: r[k] for k in _CAMPOS}
                continue
            for k in _CAMPOS:
                suma[k] = max(suma[k], r[k]) if k == "ttft_max_s" else suma[k] + r[k]
        return [{"periodo": periodo, "modelo": modelo, "motor": motor, "version": version, **_derivar(suma)}
                for (periodo, modelo, motor, version), suma in sorted(agregadas.items())]
    finally:
        c.close()


def cache(dias: float = 30) -> list[dict]:
    """Tasa de aciertos de la caché de prompts por modelo, motor y versión."""
    filas = {}
    for f in consultar(dias, por="dia"):
        filas.setdefault((f["modelo"], f["motor"], f["version"]), []).append(f)
    res = []
    for (modelo, motor, version), fs in filas.items():
        pet = sum(f["peticiones"] for f in fs)
        informadas = sum(round((f["informa_cache"] or 0) * f["peticiones"]) for f in fs)
        cached = sum(f["cached_tokens"] or 0 for f in fs)
        base = sum(f["prompt_tokens_con_cache"] or 0 for f in fs)
        res.append({"modelo": modelo, "motor": motor, "version": version, "peticiones": pet,
                    "informa_cache": informadas > 0, "tasa_cache": round(cached / base, 3) if base else None,
                    "ttft_medio_s": _espera(fs), "mas_lento": False,
                    "desde": min(f["periodo"] for f in fs), "hasta": max(f["periodo"] for f in fs)})
    for _, despues in _caidas(res):
        despues["mas_lento"] = True
    return res


def _espera(fs: list[dict]) -> float | None:
    """Los segundos hasta la primera palabra, de media por petición."""
    con_dato = [f for f in fs if f["ttft_medio_s"] is not None]
    peticiones = sum(f["peticiones"] for f in con_dato)
    return round(sum(f["ttft_medio_s"] * f["peticiones"] for f in con_dato) / peticiones, 3) if peticiones else None


def _caidas(filas: list[dict]) -> list[tuple[dict, dict]]:
    """(versión anterior, versión de ahora) de los modelos que de verdad van más lentos desde que cambió su motor. Un cambio de
    modelos o de tareas mueve la caché de un día para otro: se exige que la espera también suba, que dure más de un día y que
    el modelo siga usando ese motor."""
    ultimo: dict = {}
    por: dict = {}
    for f in filas:
        ultimo[f["modelo"]] = max(ultimo.get(f["modelo"], ""), f["hasta"])
        if f["tasa_cache"] is not None and f["ttft_medio_s"] is not None and f["peticiones"] >= MIN_PETICIONES:
            por.setdefault((f["modelo"], f["motor"]), []).append(f)
    res = []
    for (modelo, _), fs in por.items():
        fs.sort(key=lambda f: f["hasta"])
        if len(fs) < 2:
            continue
        antes, despues = fs[-2:]
        if antes["tasa_cache"] - despues["tasa_cache"] >= CAIDA_CACHE and despues["desde"] < despues["hasta"] \
                and despues["hasta"] == ultimo[modelo] and despues["ttft_medio_s"] >= antes["ttft_medio_s"] * MAS_ESPERA:
            res.append((antes, despues))
    return res


def regresiones(dias: float = 30) -> list[str]:
    """Avisos (sin acciones) de los modelos que tardan más en contestar desde la última versión de su motor."""
    return [f"{d['modelo']} tarda más en empezar a contestar con {d['motor']} {d['version']}: {d['ttft_medio_s']:.1f} s de media, "
            f"antes {a['ttft_medio_s']:.1f} s con la {a['version']}" for a, d in _caidas(cache(dias))]


def prometheus(estado: dict | None = None) -> str:
    """Texto en formato de exposición de Prometheus: totales por modelo y motor y el estado de la memoria."""
    from . import procesos
    lineas = ["# HELP gestor_peticiones_total Peticiones servidas por los gestores", "# TYPE gestor_peticiones_total counter"]
    tot = {}
    for f in consultar(dias=36500, por="dia"):
        a = tot.setdefault((f["modelo"], f["motor"]), [0, 0, 0, 0])
        a[0] += f["peticiones"]
        a[1] += f["prompt_tokens"] or 0
        a[2] += f["completion_tokens"] or 0
        a[3] += f["cached_tokens"] or 0
    esc = lambda s: str(s).replace("\\", "\\\\").replace('"', '\\"')   # noqa: E731
    for nombre, i, ayuda in (("gestor_peticiones_total", 0, None), ("gestor_prompt_tokens_total", 1, "Tokens de prompt"),
                             ("gestor_completion_tokens_total", 2, "Tokens generados"),
                             ("gestor_cached_tokens_total", 3, "Tokens de prompt servidos desde la caché")):
        if ayuda:
            lineas += [f"# HELP {nombre} {ayuda}", f"# TYPE {nombre} counter"]
        lineas += [f'{nombre}{{modelo="{esc(m)}",motor="{esc(mo)}"}} {a[i]}' for (m, mo), a in sorted(tot.items())]
    w, p, s = procesos.wired_gib(), procesos.presion_memoria(), procesos.swap_gib()
    lineas += ["# HELP gestor_wired_gib Memoria wired del sistema", "# TYPE gestor_wired_gib gauge", f"gestor_wired_gib {w or 0}",
               "# HELP gestor_presion_memoria Nivel de presión del kernel (1 normal, 2 aviso, 4 crítica)",
               "# TYPE gestor_presion_memoria gauge", f"gestor_presion_memoria {p or 0}",
               "# HELP gestor_swap_usado_gib Swap en uso", "# TYPE gestor_swap_usado_gib gauge",
               f"gestor_swap_usado_gib {(s or {}).get('usado_gib', 0)}"]
    if estado:
        lineas += ["# HELP gestor_modelo_ram_gib Huella física de cada modelo cargado", "# TYPE gestor_modelo_ram_gib gauge"]
        lineas += [f'gestor_modelo_ram_gib{{modelo="{esc(m["id"])}",motor="{esc(m.get("motor"))}"}} {m.get("ram_gib") or 0}'
                   for m in estado.get("modelos") or [] if m.get("ram_gib")]
    return "\n".join(lineas) + "\n"


def escribir_prometheus(estado: dict | None = None) -> str:
    tmp = PROM + ".tmp"
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        f.write(prometheus(estado))
    os.replace(tmp, PROM)
    return PROM
