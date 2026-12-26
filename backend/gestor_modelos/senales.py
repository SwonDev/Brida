"""Señales tipadas con peso y frescura para cada recomendación.

Se calculan al LEER, sin red, con lo que ya está en caché:
- `hf`: la tendencia de Hugging Face que guardó el último refresco de recomendaciones (`tendencia_hf`).
- `release`: una release o actualización reciente del motor del candidato según `motores-descubrir`.
- `x`: menciones del modelo en `novedades-x` (texto ya redactado por el backend).
- `leaderboard`: los resultados autodeclarados del repo en el Hub (`.eval_results`, o los de su modelo base si es una
  cuantización), que captura el refresco. Solo comparan candidatos que comparten benchmark y tarea.
`puntuacion` sigue siendo solo el orden del candidato; el peso de cada señal es independiente y su regla viaja en la
respuesta (`pesos_regla`). `por_que` es la línea que lo resume (memoria a 32K, tok/s y las dos señales de más peso).
"""
from __future__ import annotations

import datetime as _dt
import math
import re

from . import cantidades, motores, rutas, util

DIAS_ANTIGUA = 30
DIAS_RELEASE = 30
DIAS_X = 7
PESOS_REGLA = {
    "hf": "trendingScore del candidato entre el máximo de los candidatos del mismo refresco (0-1); sin "
          "trendingScore, 0,5 × likes/máximo de likes",
    "release": f"última actividad (push) del repo del motor del candidato en motores-descubrir: 1 el mismo día, decae "
               f"linealmente hasta 0 a los {DIAS_RELEASE} días; sin entrada del motor, no se emite",
    "x": f"menciones en novedades-x del modelo (su familia o un prefijo de su nombre de al menos dos segmentos y 8 "
         f"letras): cada una vale 1 − edad/{DIAS_X} días y el peso es 1 − e^(−suma): satura, no es un recuento",
    "leaderboard": "resultados autodeclarados en el Hub (.eval_results del repo o de su modelo base; `verified` dice "
                   "si el Hub los verificó). Por cada benchmark y tarea que comparte con otros candidatos del mismo "
                   "refresco (por repo evaluado distinto: las cuantizaciones de un mismo base cuentan una vez): "
                   "(n − puesto) / (n − 1), con el mayor valor primero; el peso es la media. Sin benchmark "
                   "compartido, peso fijo 0,1 (solo indica que hay resultados). Sin resultados, no se emite",
    "frescura": f"una señal con fecha de hace más de {DIAS_ANTIGUA} días es «antigua»; sin fecha, «sin_dato»",
}


def _fecha(texto) -> _dt.datetime | None:
    if not texto:
        return None
    t = str(texto).strip().replace("Z", "+00:00")
    for formato in (None, "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            d = _dt.datetime.fromisoformat(t) if formato is None else _dt.datetime.strptime(t, formato)
            return d if d.tzinfo else d.astimezone()
        except ValueError:
            continue
    return None


def _edad_dias(texto, ahora: _dt.datetime) -> float | None:
    d = _fecha(texto)
    return None if d is None else max(0.0, (ahora - d).total_seconds() / 86400)


def _estado(edad: float | None) -> str:
    return "sin_dato" if edad is None else ("antigua" if edad > DIAS_ANTIGUA else "fresca")


def _plano(texto: str) -> str:
    return re.sub(r"[^a-z0-9]+", "", str(texto or "").lower())


def _claves(repo: str) -> set[str]:
    """Formas de nombrar el modelo en un texto: el repo sin organización y su familia, sin separadores (≥6 letras
    para no casar palabras sueltas)."""
    from . import recomendaciones
    nombre = repo.split("/")[-1]
    partes = [p for p in re.split(r"[-_.\s]+", nombre) if p]
    prefijos = {_plano("".join(partes[:n])) for n in range(2, len(partes) + 1)}
    return {k for k in (*prefijos, _plano(recomendaciones.familia(repo))) if len(k) >= 8}


def _senal(fuente, peso, modalidad, fecha, procedencia, enlace, resumen, ahora) -> dict:
    edad = _edad_dias(fecha, ahora)
    return {"fuente": fuente, "peso": round(max(0.0, min(1.0, peso)), 3), "modalidad": modalidad, "fecha": fecha,
            "edad_dias": None if edad is None else round(edad, 1), "frescura": _estado(edad),
            "procedencia": procedencia, "enlace": enlace, "resumen": resumen}


def _num(x: float, decimales: int = 1) -> str:
    return f"{x:.{decimales}f}".replace(".", ",")


def _senal_leaderboard(c: dict, cands: list[dict], modalidad: str, ahora) -> dict | None:
    ev = c.get("evaluaciones") if isinstance(c.get("evaluaciones"), dict) else None
    if not ev or not ev.get("resultados"):
        return None
    # Se compara por repo EVALUADO distinto: varias cuantizaciones de un mismo modelo base cuentan una vez.
    tabla: dict = {}
    for otro in cands:
        oe = otro.get("evaluaciones") if isinstance(otro.get("evaluaciones"), dict) else None
        for r in (oe or {}).get("resultados") or []:
            tabla.setdefault((r["dataset"], r.get("tarea")), {}).setdefault(oe["repo"], r["valor"])
    puestos = []
    for r in ev["resultados"]:
        valores = tabla.get((r["dataset"], r.get("tarea"))) or {}
        if len(valores) >= 2 and ev["repo"] in valores:
            orden = sorted(valores.values(), reverse=True)
            puesto = orden.index(valores[ev["repo"]])
            puestos.append(((len(orden) - 1 - puesto) / (len(orden) - 1), r, puesto + 1, len(orden)))
    fechas = sorted((r["fecha"] for r in ev["resultados"] if r.get("fecha")), reverse=True)
    base = "" if ev.get("propio") else f" (de su modelo base {ev['repo']})"
    if puestos:
        puestos.sort(key=lambda p: -p[0])
        peso = sum(p[0] for p in puestos) / len(puestos)
        resumen = "; ".join(f"{p[1]['dataset'].split('/')[-1]}{('/' + p[1]['tarea']) if p[1].get('tarea') else ''} "
                            f"{_num(p[1]['valor'], 2)}: {p[2]}.º de {p[3]}" for p in puestos[:3]) + base
    else:
        peso = 0.1
        r = ev["resultados"][0]
        resumen = (f"{len(ev['resultados'])} resultados sin benchmark compartido con otros candidatos; p. ej. "
                   f"{r['dataset'].split('/')[-1]} {_num(r['valor'], 2)}{base}")
    procedencia = (f"Hugging Face, resultados autodeclarados (.eval_results), {ev.get('verificados') or 0} de "
                   f"{len(ev['resultados'])} verificados")
    return _senal("leaderboard", peso, modalidad, fechas[0] if fechas else None, procedencia,
                  f"https://huggingface.co/{ev['repo']}", resumen, ahora)


def _por_que(c: dict) -> str:
    """La línea de «por qué» de un candidato: memoria a 32K y margen, tok/s y las dos señales de más peso."""
    partes = []
    a = c.get("a_32k") if isinstance(c.get("a_32k"), dict) else None
    if a and a.get("cabe"):
        k = f"{int(a['contexto']) // 1024}K"
        partes.append(f"cabe a {k} con {cantidades.memoria(a['memoria_gib'])} (margen {cantidades.memoria(a['margen_gib'])})")
    elif a:
        partes.append(f"no cabe a {int(a['contexto']) // 1024}K")
    elif c.get("contexto"):
        partes.append(f"cabe con {int(c['contexto']) // 1024}K de contexto")
    if c.get("tok_s_ref") and c.get("profundidad_ref"):   # La velocidad a la profundidad de referencia
        partes.append(f"~{int(c['tok_s_ref'])} tok/s a {int(c['profundidad_ref']) // 1024}K")
        if c.get("nivel") in ("usable", "lento"):
            partes.append("por debajo del objetivo de 10 tok/s")
    elif c.get("tok_s"):
        partes.append(f"~{int(c['tok_s'])} tok/s")
    nombres = {"hf": "tendencia en HF", "release": "motor con release reciente", "x": "mencionado en X",
               "leaderboard": "evaluaciones"}
    for s in sorted(c.get("senales") or [], key=lambda s: -s["peso"])[:2]:
        if s["peso"] >= 0.2:
            partes.append(f"{nombres.get(s['fuente'], s['fuente'])} ({_num(s['peso'], 2)})")
    if str(c.get("motivo") or "").startswith("otra versión"):
        partes.append("otra versión de un modelo que ya tienes")
    return " · ".join(partes)


def adjuntar(datos: dict, *, motores_cache=None, x_cache=None, ahora: _dt.datetime | None = None) -> dict:
    """Devuelve una copia de `recomendaciones` con `candidatos[].senales`, `frescura` por fuente y `pesos_regla`."""
    ahora = ahora or _dt.datetime.now().astimezone()
    mc = motores_cache if motores_cache is not None else (util.leer_json(rutas.estado("novedades-motores.json"), {}) or {})
    xc = x_cache if x_cache is not None else (util.leer_json(rutas.estado("novedades-x.json"), {}) or {})
    res = dict(datos or {})
    cands = [dict(c) for c in res.get("candidatos") or []]
    tendencias = [((c.get("tendencia_hf") or {}).get("trending_score") or 0) for c in cands]
    likes = [((c.get("tendencia_hf") or {}).get("likes") or 0) for c in cands]
    max_t, max_l = max(tendencias or [0]), max(likes or [0])
    reg = motores.registro()
    novedades = [n for n in mc.get("novedades") or [] if isinstance(n, dict) and n.get("repo")]
    items = [i for i in xc.get("items") or [] if isinstance(i, dict)]
    for c in cands:
        modalidad = "multimodal" if c.get("vision") else "texto"
        senales = []
        t = c.get("tendencia_hf") or {}
        if t:
            peso = (t.get("trending_score") or 0) / max_t if max_t else (0.5 * (t.get("likes") or 0) / max_l if max_l else 0)
            # La tendencia es de cuando se capturó (el refresco), no de la última modificación del repo.
            senales.append(_senal("hf", peso, modalidad, res.get("fecha"),
                                  f"Hugging Face, refresco de recomendaciones del {res.get('fecha')}",
                                  f"https://huggingface.co/{c['repo']}",
                                  f"trendingScore {t.get('trending_score')}, {t.get('likes')} likes; repo modificado "
                                  f"{str(t.get('modificado') or 'sin fecha')[:10]}", ahora))
        repo_motor = str(((reg.get(c.get("motor") or "") or {}).get("origen") or {}).get("repo") or "").lower()
        rel = sorted((n for n in novedades if repo_motor and str(n["repo"]).lower() == repo_motor),
                     key=lambda n: str(n.get("actualizado") or n.get("fecha") or ""), reverse=True)
        if rel:
            n = rel[0]
            cuando = n.get("actualizado") or n.get("fecha")     # actividad (push), no la creación del repo
            edad = _edad_dias(cuando, ahora)
            senales.append(_senal("release", 0 if edad is None else 1 - edad / DIAS_RELEASE, modalidad, cuando,
                                  f"motores-descubrir ({n.get('fuente') or 'GitHub'})", n.get("enlace"),
                                  f"actividad del repo del motor {n.get('nombre') or repo_motor}: "
                                  f"{str(n.get('resumen') or '')[:140]}", ahora))
        claves = _claves(c["repo"])
        menciones = []
        for i in items:
            texto = _plano(f"{i.get('nombre') or ''} {i.get('resumen') or ''}")
            if claves and any(k in texto for k in claves):
                edad = _edad_dias(i.get("fecha"), ahora)
                if edad is not None and edad <= DIAS_X:
                    menciones.append((edad, i))
        if menciones:
            menciones.sort(key=lambda e: e[0])
            suma = sum(1 - edad / DIAS_X for edad, _ in menciones)
            ultima = menciones[0][1]
            senal = _senal("x", 1 - math.exp(-suma), modalidad, ultima.get("fecha"),
                           f"novedades-x ({ultima.get('procedencia') or 'agent-reach'})", ultima.get("enlace"),
                           f"{len(menciones)} menciones en {DIAS_X} días; la más reciente: "
                           f"{str(ultima.get('resumen') or '')[:160]}", ahora)
            senales.append({**senal, "menciones": len(menciones)})
        lb = _senal_leaderboard(c, cands, modalidad, ahora)
        if lb:
            senales.append(lb)
        c["senales"] = senales
        c.setdefault("a_32k", None)
        c.setdefault("evaluaciones", None)
        c["por_que"] = _por_que(c)
    res["candidatos"] = cands

    def fuente(capturado):
        d = _fecha(capturado)
        return {"capturado": capturado, "edad_h": None if d is None else round((ahora - d).total_seconds() / 3600, 1)}

    def ts(v):
        return _dt.datetime.fromtimestamp(float(v)).astimezone().isoformat(timespec="seconds") if isinstance(v, (int, float)) and v else None
    res["frescura"] = {"hf": fuente(res.get("fecha")), "release": fuente(ts(mc.get("ts"))), "x": fuente(ts(xc.get("ts")))}
    res["pesos_regla"] = dict(PESOS_REGLA)
    return res
