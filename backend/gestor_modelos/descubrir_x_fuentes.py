"""Dónde busca `descubrir_x` y cómo separa lo que interesa de lo que solo se llama igual.

Fuentes públicas, sin clave ni cuota de pago: GitHub, Hugging Face, Hacker News y arXiv; y X, por medio de Brida (`lectura_x`), con
las novedades que `novedades` ya ha recogido. A cada una va el término del interés (`Interes.termino`) o el dueño de un repositorio, nada más.

**Homónimos.** «Blood» es un lenguaje de Anomaly, una palabra de medicina y media docena de juegos. Para darse por bueno, un resultado:
  1. nombra el interés como palabra entera;
  2. no es otro repositorio con el nombre de uno guardado (`rune-rs/rune` no es `anomalyco/rune`);
  3. es de un dueño que ya sale en lo guardado, o lleva en el título un nombre inconfundible («Qwen4-35B»), o comparte
     palabras con lo guardado, o dice estar hecho con ello, y además se le parece más que a los temas de cualquier conversación (EmbeddingGemma, en este
     Mac, con el nombre tapado para que no cuente). Sin ese servicio se piden más palabras en común.
Se prefiere no enseñar algo bueno a enseñar algo que no tiene que ver.
"""
from __future__ import annotations

import datetime as _dt
import json
import logging
import math
import re
import time
import urllib.parse
import urllib.request
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field

from . import busqueda_web, categorias_x, cliente_github, guardados_x, guardados_x_indice, hf, lectura_x, novedades, texto_ajeno, util
from .descubrir_x_intereses import Interes, clave, palabras, repositorio

_log = logging.getLogger(__name__)

PLAZO_FUENTE_S, PLAZO_PETICION_S, PLAZO_PARECIDO_S = 100.0, 12.0, 60.0
# GitHub admite 10 búsquedas por minuto sin cuenta; arXiv pide 3 s entre peticiones.
MAX_BUSQUEDAS, MAX_DUENOS, MAX_ARXIV, ESPERA_ARXIV_S = 8, 6, 4, 3.0
# Brida lee en X con la cuenta de la persona y hasta 60 veces por hora, contando las suyas: aquí, solo los intereses principales.
MAX_X, LIMITE_X, MIN_ME_GUSTA_X = 4, 20, 20
DIAS_REPOSITORIO, DIAS_NOTICIA, DIAS_ARTICULO, DIAS_MODELO, DIAS_PUBLICACION = 180, 60, 180, 120, 30
MIN_ESTRELLAS, MIN_ESTRELLAS_DUENO, MIN_PUNTOS, MIN_DESCARGAS = 10, 3, 5, 100
SIN_CONTEXTO_POPULAR = 100
# Medido con lo que GitHub y Hacker News devuelven para «Blood» y «Rune»: lo bueno pasa de 0,064 sobre los temas de fuera y
# lo malo no llega a 0,05.
PARECIDO_MINIMO, VENTAJA_MINIMA = 0.70, 0.06
TEMAS_DE_FUERA = ("health, medicine, diseases, blood tests and patients", "video game, player, quest and items", "music, songs and playlists",
                  "biology and brain research", "sports, teams and matches", "food and cooking recipes", "politics, war and government",
                  "money, prices and companies", "films, series and celebrities")
# «written from scratch in Blood», «hecho con Rune»: se habla de una herramienta.
_HECHO_CON = r"\b(?:written|built|build|made|powered|rewritten|ported|escrit[oa]|hech[oa]|programad[oa])\b[^.\n]{0,40}?\b(?:in|with|on|by|using|to|en|con|sobre)\s+"
_ARXIV = "https://export.arxiv.org/api/query?"
_HACKERNEWS = "https://hn.algolia.com/api/v1/search?"


@dataclass
class Hallado:
    """Un resultado de una fuente, todavía sin decidir."""

    id: str
    clase: str
    titulo: str
    enlace: str
    fuente: str
    interes: Interes
    descripcion: str | None = None
    fecha: str | None = None
    datos: dict = field(default_factory=dict)
    nombre: str = ""       # «dueño/repositorio» de lo que es o enlaza
    temas: str = ""
    popular: int = 0
    del_dueno: bool = False
    parecido: float = 1.0

    @property
    def texto(self) -> str:
        return "\n".join(t for t in (self.titulo, self.descripcion, self.temas) if t)


def _limpio(texto: object, maximo: int) -> str | None:
    limpio = guardados_x._limpio(texto[:8 * maximo], maximo) if isinstance(texto, str) else None
    return texto_ajeno.sin_marcas_de_turno(limpio) if limpio else None


def _entero(valor: object) -> int:
    return valor if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0 else 0


def _hace(dias: int, ahora: float) -> str:
    return _dt.datetime.fromtimestamp(ahora - dias * 86400, _dt.timezone.utc).date().isoformat()


def _reciente(fecha: str | None, dias: int, ahora: float) -> bool:
    return fecha is not None and fecha[:10] >= _hace(dias, ahora)


def _bajar(url: str) -> bytes:
    """Una respuesta acotada, sin seguir redirecciones, sin cookies y con la conexión que la persona tenga puesta."""
    peticion = urllib.request.Request(url, headers={"User-Agent": busqueda_web.AGENTE, "Accept": "application/json, application/atom+xml"})
    abridor = urllib.request.build_opener(busqueda_web._SinRedirecciones, *hf.manejadores_conexion())
    with abridor.open(peticion, timeout=PLAZO_PETICION_S) as respuesta:
        cuerpo = respuesta.read(busqueda_web.MAX_BYTES + 1)
    if len(cuerpo) > busqueda_web.MAX_BYTES:
        raise busqueda_web.FalloBusqueda("respuesta")
    return cuerpo


def _entre_comillas(termino: str) -> str:
    return f'"{termino}"' if re.search(r"[^\w]", termino) else termino


# ── Las fuentes: cada una da (lo hallado, si ha fallado algo) ──────────────────────────────────────────────
def _una_a_una(trabajos: Iterable[Callable[[], list[Hallado]]], fuente: str, espera_s: float = 0.0) -> tuple[list[Hallado], bool]:
    """Lo de cada consulta. Un fallo no borra lo demás, pero un límite o dos fallos paran esa fuente: no se insiste."""
    limite, hallados, fallos = time.monotonic() + PLAZO_FUENTE_S, [], 0
    for numero, trabajo in enumerate(trabajos):
        if numero and espera_s:
            time.sleep(espera_s)
        if time.monotonic() > limite:
            return hallados, True
        try:
            hallados += trabajo()
        except Exception as error:  # noqa: BLE001 — una fuente caída no tumba a las demás
            fallos += 1
            _log.warning("descubrir: %s: %s", fuente, type(error).__name__)
            if fallos > 1 or type(error).__name__ == "LimiteAgotado" or getattr(error, "code", None) in (403, 429):
                return hallados, True
    return hallados, fallos > 0


def _de_github(r: dict, interes: Interes, *, del_dueno: bool) -> Hallado | None:
    nombre = r.get("full_name")
    if not isinstance(nombre, str) or not novedades.RE_REPO.fullmatch(nombre) or r.get("archived") or r.get("fork"):
        return None
    estrellas, lenguaje = _entero(r.get("stargazers_count")), _limpio(r.get("language"), 40)
    return Hallado(
        f"github:{nombre.lower()}", "repositorio", nombre, f"https://github.com/{nombre}", "GitHub", interes,
        _limpio(r.get("description"), 280), novedades._fecha(r.get("created_at")),
        {"estrellas": estrellas, "lenguaje": lenguaje, "actualizado": novedades._fecha(r.get("pushed_at"))}, nombre,
        _limpio(" ".join(t for t in r.get("topics") or [] if isinstance(t, str)), 300) or "", estrellas, del_dueno)


def github(intereses: list[Interes], ahora: float) -> tuple[list[Hallado], bool]:
    # Desde el día 1: con la misma dirección todo el mes, lo que no ha cambiado no gasta cupo ni ocupa más sitio.
    desde = _hace(DIAS_REPOSITORIO, ahora)[:8] + "01"

    def buscar(interes: Interes) -> list[Hallado]:
        datos = novedades._get_github(f"{cliente_github.API_GITHUB}search/repositories?" + urllib.parse.urlencode({
            "q": f"{_entre_comillas(interes.termino)} in:name,description,topics created:>={desde} "
                 f"stars:>={MIN_ESTRELLAS}", "sort": "stars", "order": "desc", "per_page": 30}))
        hallados = [h for h in (_de_github(r, interes, del_dueno=False) for r in datos["items"] if isinstance(r, dict)) if h]
        return [h for h in hallados if _reciente(h.fecha, DIAS_REPOSITORIO, ahora)]

    def del_dueno(dueno: str, interes: Interes) -> list[Hallado]:
        filas = novedades._get_github(f"{cliente_github.API_GITHUB}users/{dueno}/repos?sort=created&direction=desc&per_page=50")
        if not isinstance(filas, list):
            raise ValueError("respuesta")
        hallados = [h for h in (_de_github(r, interes, del_dueno=True) for r in filas if isinstance(r, dict)) if h]
        return [h for h in hallados if h.popular >= MIN_ESTRELLAS_DUENO and _reciente(h.fecha, DIAS_REPOSITORIO, ahora)]

    # Cada dueño se mira una vez. Lo suyo es del interés por él, si lo hay, o del que lo trajo.
    duenos = {i.termino.lower(): i for i in intereses if i.dueno}
    for interes in intereses:
        for dueno, _ in interes.cuentas.most_common(2):
            duenos.setdefault(dueno, interes)
    duenos = {d: i for d, i in duenos.items() if re.fullmatch(r"[a-z0-9][a-z0-9-]{0,38}", d)}
    buscados = [i for i in intereses if not i.dueno][:MAX_BUSQUEDAS]
    return _una_a_una([*(lambda d=d, i=i: del_dueno(d, i) for d, i in list(duenos.items())[:MAX_DUENOS]),
                       *(lambda i=i: buscar(i) for i in buscados)], "GitHub")


def huggingface(intereses: list[Interes], ahora: float) -> tuple[list[Hallado], bool]:
    def buscar(interes: Interes) -> list[Hallado]:
        salida = []
        for m in hf.listar("", None, "trendingScore", 30, busqueda=interes.termino):
            fecha, descargas = novedades._fecha(m.get("modificado")), _entero(m.get("descargas"))
            if not isinstance(m.get("repo"), str) or not novedades.RE_REPO.fullmatch(m["repo"]) or descargas < MIN_DESCARGAS \
                    or not _reciente(fecha, DIAS_MODELO, ahora):
                continue
            salida.append(Hallado(
                f"huggingface:{m['repo'].lower()}", "modelo", m["repo"], f"https://huggingface.co/{m['repo']}", "Hugging Face", interes,
                None, fecha, {"descargas": descargas, "me_gusta": _entero(m.get("likes")), "tarea": _limpio(m.get("pipeline_tag"), 60)},
                m["repo"], _limpio(" ".join(t for t in m.get("tags") or [] if isinstance(t, str) and ":" not in t), 300) or "", descargas))
        return salida

    # Solo lo que es un modelo, o lo que la persona fijó sin que se sepa qué es.
    return _una_a_una([lambda i=i: buscar(i) for i in intereses
                       if i.clases & {"modelo", "lora"} or i.fijado and not i.clases and not i.pistas][:MAX_BUSQUEDAS], "Hugging Face")


def hackernews(intereses: list[Interes], ahora: float) -> tuple[list[Hallado], bool]:
    def buscar(interes: Interes) -> list[Hallado]:
        datos = json.loads(_bajar(_HACKERNEWS + urllib.parse.urlencode({
            "query": _entre_comillas(interes.termino), "tags": "story", "typoTolerance": "false", "advancedSyntax": "true",
            "restrictSearchableAttributes": "title", "hitsPerPage": 40,
            "numericFilters": f"points>={MIN_PUNTOS},created_at_i>{int(ahora - DIAS_NOTICIA * 86400)}"})))
        salida = []
        for h in datos["hits"]:
            titulo, numero = _limpio(h.get("title"), 200), str(h.get("objectID") or "")
            if not titulo or not numero.isdigit():
                continue
            discusion = f"https://news.ycombinator.com/item?id={numero}"
            fuera = busqueda_web._enlace(h["url"]) if isinstance(h.get("url"), str) and len(h["url"]) <= 1000 else None
            enlace = fuera if fuera and fuera.startswith("https://") else discusion
            repo = repositorio(categorias_x.direccion(enlace))
            salida.append(Hallado(
                f"hackernews:{numero}", "noticia", titulo, enlace, "Hacker News", interes, None,
                novedades._fecha(h.get("created_at")), {"puntos": _entero(h.get("points")), "comentarios": _entero(h.get("num_comments")),
                                                        "discusion": discusion}, "/".join(repo[1:]) if repo else "", "", _entero(h.get("points"))))
        return salida

    return _una_a_una([lambda i=i: buscar(i) for i in intereses if not i.dueno][:MAX_BUSQUEDAS], "Hacker News")


def arxiv(intereses: list[Interes], ahora: float) -> tuple[list[Hallado], bool]:
    def buscar(interes: Interes) -> list[Hallado]:
        filas = busqueda_web._leer_arxiv(_bajar(_ARXIV + urllib.parse.urlencode({
            "search_query": f'all:"{interes.termino}"', "sortBy": "submittedDate", "sortOrder": "descending", "max_results": 10})))
        salida = []
        for f in filas:
            numero = re.fullmatch(r"https?://arxiv\.org/abs/([A-Za-z0-9./-]{4,40}?)(?:v\d+)?", str(f["url"]))
            if numero and _reciente(f["fecha"], DIAS_ARTICULO, ahora):
                salida.append(Hallado(f"arxiv:{numero[1]}", "articulo", str(f["titulo"]), f"https://arxiv.org/abs/{numero[1]}", "arXiv", interes,
                                      _limpio(f["fragmento"], 280), f["fecha"]))
        return salida

    # Una palabra corriente («rune») solo trae ruido en una biblioteca de artículos.
    return _una_a_una([lambda i=i: buscar(i) for i in intereses if not i.dueno and (i.distintivo or "tecnica" in i.clases)
                       and not i.clases & {"lora"}][:MAX_ARXIV], "arXiv", ESPERA_ARXIV_S)


def x(intereses: list[Interes], ahora: float) -> tuple[list[Hallado], bool]:
    """Lo más destacado de X sobre los intereses principales, más las novedades de X que ya están en este Mac."""
    recogidas = _x_ya_recogidas(intereses, ahora)
    if not lectura_x.hay_buzon():   # nunca se ha abierto una Brida que sepa leer en X
        return recogidas, False
    hallados, limite = [], time.monotonic() + PLAZO_FUENTE_S
    # De una palabra corriente, X devuelve de todo: se acompaña del dueño del repositorio, y sin dueño no se busca.
    principales = [i for i in intereses if not i.dueno and (i.distintivo or i.cuentas)][:MAX_X]
    for numero, interes in enumerate(principales):
        queda = limite - time.monotonic()
        if queda <= lectura_x.RECOGIDA_S:
            return hallados + recogidas, True
        leido = lectura_x.leer("buscar", _consulta_x(interes, ahora), recientes=False, limite=LIMITE_X, espera_s=queda)
        if leido["estado"] not in ("ok", "vacia"):
            _log.warning("descubrir: X: %s", leido["estado"])
            return hallados + recogidas, True
        hallados += [h for h in (_de_x(p, interes) for p in leido["publicaciones"]) if h and _reciente(h.fecha, DIAS_PUBLICACION, ahora)]
        if numero + 1 < len(principales):
            time.sleep(novedades.PAUSA_LECTURA_S)
    return hallados + recogidas, False


def _consulta_x(interes: Interes, ahora: float) -> str:
    dueno = "" if interes.distintivo else next((f" {d}" for d, _ in interes.cuentas.most_common(1)), "")
    return f'"{interes.termino}"{dueno} since:{_hace(DIAS_PUBLICACION, ahora)} min_faves:{MIN_ME_GUSTA_X} -filter:replies'


def _de_x(p: dict, interes: Interes) -> Hallado | None:
    """Una publicación. Vale también lo que dice la que cita y el repositorio al que lleva."""
    if not p["texto"] or not p["fecha"]:
        return None
    repo = next((r for r in map(repositorio, map(categorias_x.direccion, p["enlaces"])) if r), None)
    return Hallado(f"x:{p['id']}", "publicacion", f"@{p['autor']}" if p["autor"] else "X", p["enlace"], "X", interes, _limpio(p["texto"], 280),
                   p["fecha"], {c: p[c] for c in ("me_gusta", "reposts", "respuestas")}, "/".join(repo[1:]) if repo else "",
                   (p["cita"] or {}).get("texto") or "", p["me_gusta"] or 0)


def _x_ya_recogidas(intereses: list[Interes], ahora: float) -> list[Hallado]:
    salida = []
    for item in guardados_x._lista((util.leer_json(novedades.CACHE_X, {}) or {}).get("items")):
        enlace, texto = item.get("enlace"), _limpio(item.get("resumen"), 280)
        numero = re.search(r"/status/(\d+)", enlace) if isinstance(enlace, str) and novedades.RE_ENLACE_X.fullmatch(enlace) else None
        fecha = novedades._fecha(item.get("fecha"))
        if not numero or not texto or not _reciente(fecha, DIAS_PUBLICACION, ahora):
            continue
        autor = item.get("autor") if isinstance(item.get("autor"), str) else ""
        autor = autor.lstrip("@") if novedades.RE_AUTOR.fullmatch(autor.lstrip("@")) else ""
        salida += [Hallado(f"x:{numero[1]}", "publicacion", f"@{autor}" if autor else "X", str(enlace), "X", i, texto, fecha)
                   for i in intereses if not i.dueno and _nombra(i, texto)][:1]
    return salida


FUENTES: tuple[tuple[str, Callable[[list[Interes], float], tuple[list[Hallado], bool]]], ...] = (
    ("GitHub", github), ("Hugging Face", huggingface), ("Hacker News", hackernews), ("arXiv", arxiv), ("X", x))


# ── El filtro ──────────────────────────────────────────────────────────────────────────────────────────────
def _nombra(interes: Interes, texto: str) -> bool:
    return categorias_x._contiene(categorias_x._comparable(texto), categorias_x._comparable(interes.termino))


def _por_palabras(h: Hallado) -> tuple[bool, int]:
    """(si se da por bueno ya, cuántas señales de que habla de lo mismo). Con cero señales no se acepta."""
    interes = h.interes
    dueno = h.nombre.split("/", 1)[0].lower()
    if h.del_dueno or dueno and dueno in interes.duenos and _nombra(interes, h.texto):
        return True, 9
    if not _nombra(interes, h.texto):
        return False, 0
    if h.nombre and interes.repositorios and clave(h.nombre) == interes.clave:
        return False, 0
    if interes.distintivo and _nombra(interes, h.titulo):
        return True, 9
    # Una palabra corriente puesta solo como etiqueta no dice de qué va.
    if not interes.distintivo and not _nombra(interes, f"{h.titulo}\n{h.descripcion or ''}"):
        return False, 0
    plano = categorias_x._comparable(h.texto)
    pistas = sum(categorias_x._contiene(plano, categorias_x._comparable(p)) for p in interes.pistas)
    hecho_con = re.search(_HECHO_CON + re.escape(categorias_x._comparable(interes.termino)) + r"(?!\w)", plano)
    comunes = len((palabras(h.texto) & interes.contexto) - palabras(" ".join(interes.pistas)))
    if not interes.publicaciones and not interes.pistas:
        # Fijado a ciegas: solo lo que se llama exactamente así, o lo escribe igual, y ya conoce mucha gente.
        exacto = clave(h.nombre) == interes.clave if h.clase in ("repositorio", "modelo") else bool(
            re.search(rf"(?<!\w){re.escape(interes.termino)}(?!\w)", h.titulo)) and not interes.termino.islower()
        return exacto and h.popular >= SIN_CONTEXTO_POPULAR, 0
    return False, 3 * pistas + 3 * bool(hecho_con) + comunes


def _tapado(texto: str, interes: Interes) -> str:
    """Sin su nombre: si no, todo lo que se llama igual se parecería."""
    return re.sub(re.escape(interes.termino), "X", texto, flags=re.IGNORECASE)[:1500]


def _parecidos(dudosos: list[Hallado]) -> dict[int, tuple[float, float]] | None:
    """(parecido con lo guardado, parecido con los temas de fuera) de cada uno, por su posición."""
    ejemplos = {h.interes.clave: [_tapado(t, h.interes) for t in h.interes.textos] + (
        [f"X, {', '.join(sorted(h.interes.pistas))}"] if h.interes.pistas else []) for h in dudosos}
    textos = [*TEMAS_DE_FUERA, *(t for lista in ejemplos.values() for t in lista), *(_tapado(h.texto, h.interes) for h in dudosos)]
    vectores = guardados_x_indice.vectores(textos, PLAZO_PARECIDO_S)
    if vectores is None:
        return None
    listas = [v.tolist() if v is not None else None for v in vectores]

    def maximo(uno: list[float] | None, otros: list[list[float] | None]) -> float:
        return max((math.sumprod(uno, otro) for otro in otros if otro is not None and len(otro) == len(uno)), default=0.0) if uno else 0.0

    fuera, puesto, de_cada = listas[:len(TEMAS_DE_FUERA)], len(TEMAS_DE_FUERA), {}
    for clave_, lista in ejemplos.items():
        de_cada[clave_] = listas[puesto:puesto + len(lista)]
        puesto += len(lista)
    return {n: (maximo(listas[puesto + n], de_cada[h.interes.clave]), maximo(listas[puesto + n], fuera)) for n, h in enumerate(dudosos)}


def elegir(hallados: list[Hallado]) -> list[Hallado]:
    """Los que hablan de lo que interesa."""
    buenos, dudosos = [], []
    for h in hallados:
        seguro, senales = _por_palabras(h)
        if seguro:
            buenos.append(h)
        elif senales:
            dudosos.append((h, senales))
    if not dudosos:
        return buenos
    parecidos = _parecidos([h for h, _ in dudosos])
    for n, (h, senales) in enumerate(dudosos):
        if parecidos is None:
            if senales >= 3:
                h.parecido = 0.7
                buenos.append(h)
        elif parecidos[n][0] >= PARECIDO_MINIMO and parecidos[n][0] - parecidos[n][1] >= VENTAJA_MINIMA:
            h.parecido = parecidos[n][0]
            buenos.append(h)
    return buenos
