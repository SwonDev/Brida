"""Qué le interesa a la persona, sacado de lo que ha guardado de X, para `descubrir_x`.

Todo se calcula en este Mac. Un interés es algo con nombre propio: lo que nombran las publicaciones, una categoría, una
etiqueta o el dueño de un repositorio. Pesa más cuanto más se repite, cuanto más reciente es y si la publicación es
favorita. Lo que cabe en cualquier conversación («IA», «modelos», «Rust») no es un interés salvo que la persona lo fije.

**Qué puede salir a la red.** Solo `Interes.termino`, el dueño de un repositorio público o el nombre de ese repositorio. Una
etiqueta o una categoría que solo ha escrito la persona, y que ninguna publicación nombra, no llega a ser un interés.
"""
from __future__ import annotations

import re
import time
from collections import Counter, defaultdict
from collections.abc import Iterable
from dataclasses import dataclass, field

from . import categorias_x, guardados_x

VIDA_MEDIA_S, PESO_FAVORITA = 60 * 86400, 3.0
# Lo que se lee: con más, `ver` dejaría de ser inmediato y lo antiguo ya no pesa.
MAX_PUBLICACIONES, MAX_TEXTO, MAX_INTERESES, MAX_NOMBRE = 2000, 4000, 24, 60
MINIMO_PUBLICACIONES, POCAS_GUARDADAS = 2, 10
PESOS = {"nombra": 1.0, "categoria": 1.0, "etiqueta": 0.6, "dueno": 0.5}
# Demasiado amplio para buscar novedades: devolvería cualquier cosa.
GENERICOS = frozenset("""
    ia ai ml dl llm llms vlm agi agente agentes agent agents modelo modelos model models motor motores engine engines desarrollo
    development dev codigo code coding programacion programming software hardware herramienta herramientas tool tools app apps web
    api apis cli sdk gui ui ux mcp prompt prompts chat chatbot bot open source opensource github gitlab codeberg huggingface hf
    civitai arxiv twitter youtube reddit discord docker linux macos mac windows ios ipados android apple silicon applesilicon
    google microsoft meta openai anthropic nvidia amd intel claude chatgpt gpt gemini copilot rust python swift swiftui javascript
    typescript java kotlin ruby php csharp go golang zig node nodejs react texto imagen imagenes image images video videos audio
    voz voice musica music 3d entrenamiento training otros other guardados saved noticias news tutorial tutoriales curso cursos
    proyecto proyectos project projects repo repos repositorio repositorios libreria librerias library framework frameworks datos
    data dataset datasets benchmark benchmarks local locales gratis free nuevo nueva new demo test tests docs readme main plugin
    plugins skill skills servidor server cliente client gguf mlx lora loras safetensors fp16 bf16 int8 int4 inferencia inference
    cuantizacion quantization productividad productivity seguridad security diseno design juego juegos game games
""".split())
# No dicen de qué va un texto. Solo hacen falta las largas: las de menos de cuatro letras no se miran.
_VACIAS = frozenset("""
    about above after again algo alguna algunas alguno algunos already also although always another antes aquel aqui around aunque
    based because been before being better between both build built cada casi como could cuando cual cuales desde despues does doing
    done donde down durante each either ella ellos entre eran eres esta estaba estado estan estar estas este esto estos even ever
    every first fast faster from fueron good great hace hacer hacia hasta have having here hola http https into just know like
    little long made make makes making many mas menos mejor mientras more most mucho muchos much muy nada need never next nuestro
    nueva nuevo only other otra otras otro otros over para pero poco porque post previous puede pueden really release released
    same según segun should show since sobre solo some someone something still such sino siempre than that their them then there
    these they thing things this those through tiene tienen todas todo todos toda today using used very version want were what
    when where which while will with without work works would written your yours www com org html stars
""".split())


@dataclass
class Interes:
    """Algo que le interesa a la persona y lo que hace falta para reconocerlo entre lo que se llama igual."""

    clave: str
    nombre: str
    peso: float = 0.0
    fijado: bool = False
    publicaciones: int = 0
    favorita: bool = False
    dueno: bool = False   # es una persona u organización con repositorios
    repositorios: set[str] = field(default_factory=set)   # guardados, con este mismo nombre
    duenos: set[str] = field(default_factory=set)
    cuentas: Counter = field(default_factory=Counter)   # los de GitHub, por las veces que salen: se miran sus repositorios
    clases: set[str] = field(default_factory=set)   # los tipos con que lo nombra lo guardado
    textos: list[str] = field(default_factory=list)   # lo que dicen de él; no sale del Mac
    contexto: set[str] = field(default_factory=set)
    pistas: set[str] = field(default_factory=set)   # de las categorías de serie: lo que lo distingue

    @property
    def termino(self) -> str:
        """Lo único que se busca fuera."""
        return self.nombre.rsplit("/", 1)[-1]

    @property
    def distintivo(self) -> bool:
        """Si basta el nombre para saber que es esto: «Qwen4-35B» sí; «Blood», que también es una palabra corriente, no."""
        return bool(re.search(r"\d|[-_.+]|[a-zà-ÿ][A-Z]| ", self.termino)) and len(self.clave) >= 4


@dataclass(frozen=True)
class Guardado:
    """Lo que ya tiene, para no proponerlo otra vez."""

    direcciones: frozenset[str]
    identificadores: frozenset[str]   # de publicaciones de X, también las que quitó


def clave(nombre: str) -> str:
    return "".join(c for c in categorias_x._comparable(nombre.rsplit("/", 1)[-1]) if c.isalnum())


def nombre_valido(texto: object) -> str | None:
    """Un nombre que se puede buscar: una línea corta, sin nada que un buscador lea como una orden."""
    limpio = categorias_x._linea(re.sub(r"[^\w\s./+#-]|_(?=\s|$)", " ", categorias_x._linea(texto))).strip(" ./+#-")
    limpio = re.sub(r"(?<!\S)-+", "", limpio)
    return limpio if len(limpio) <= MAX_NOMBRE and 2 <= len(clave(limpio)) else None


def _generico(clave_: str) -> bool:
    return clave_ in GENERICOS or clave_.isdigit() or len(clave_) < 2


_ANFITRIONES = re.compile(r"^(github\.com|huggingface\.co)/([a-z0-9][a-z0-9_.-]{0,95})/([a-z0-9][a-z0-9_.-]{0,95})")
_NO_SON_DUENOS = frozenset("""about apps blog collections datasets docs enterprise explore features login marketplace models new orgs
    papers posts pricing search security settings site spaces sponsors topics trending""".split())


def repositorio(direccion: str) -> tuple[str, str, str] | None:
    """(sitio, dueño, nombre) de una dirección ya normalizada, si es la de un repositorio."""
    hallado = _ANFITRIONES.match(direccion)
    if hallado is None or hallado[2] in _NO_SON_DUENOS:
        return None
    return hallado[1], hallado[2], hallado[3].removesuffix(".git").rstrip(".")


def palabras(texto: str) -> set[str]:
    """Las que dicen algo, sin tildes y en minúsculas."""
    return {p for p in re.findall(r"[^\W\d_]{4,}", categorias_x._comparable(texto)) if p not in _VACIAS}


def _pistas_de_serie() -> dict[str, set[str]]:
    """«blood + compiler» dice que lo que distingue a Blood es «compiler». Solo las de serie: las que escribe la persona son suyas."""
    salida: dict[str, set[str]] = defaultdict(set)
    for _, nombre, pistas in categorias_x.DE_SERIE:
        for partes in (p.split(" + ") for p in pistas):
            if len(partes) == 2 and clave(partes[0]) == clave(nombre) and partes[1].isascii():
                salida[clave(nombre)].add(partes[1])
    return dict(salida)


def _peso(elemento: dict, ahora: float) -> tuple[float, bool]:
    marcador = guardados_x._dict(elemento.get("marcador"))
    guardado = guardados_x._dict(elemento.get("procedencia")).get("capturadaEn")
    edad = max(0.0, ahora - guardado) if isinstance(guardado, (int, float)) and not isinstance(guardado, bool) else 10 * VIDA_MEDIA_S
    favorita = marcador.get("favorita") is True
    return 0.5 ** (edad / VIDA_MEDIA_S) * (PESO_FAVORITA if favorita else 1.0), favorita


def _recientes(elementos: list[dict], ahora: float) -> list[tuple[dict, float, bool]]:
    pesados = [(e, *_peso(e, ahora)) for e in elementos]
    return sorted(pesados, key=lambda p: p[1], reverse=True)[:MAX_PUBLICACIONES]


def _texto(elemento: dict) -> str:
    """Lo público de una publicación: ni la nota ni las etiquetas."""
    marcador = guardados_x._dict(elemento.get("marcador"))
    publicaciones = [guardados_x._dict(elemento.get("raiz")), *guardados_x._lista(elemento.get("respuestas"))]
    partes = [*(str(p.get("texto") or "")[:MAX_TEXTO] for p in publicaciones), guardados_x._citado(publicaciones)[:MAX_TEXTO],
              str(marcador.get("resumen") or ""), *guardados_x._descripciones(marcador)]
    return "\n".join(p for p in partes if p)[:MAX_TEXTO]


def _nombres(elemento: dict, categorias: list[dict]) -> Iterable[tuple[str, str, str | None]]:
    """(nombre, de dónde sale, clase) de cada cosa que nombra una publicación."""
    marcador, preparada = guardados_x._dict(elemento.get("marcador")), categorias_x.Buscable(elemento)
    for entidad in guardados_x._lista(marcador.get("entidades"))[:40]:
        yield str(entidad.get("nombre") or ""), "nombra", str(entidad.get("tipo") or "")
    for direccion in preparada.direcciones[:60]:
        if hallado := repositorio(direccion):
            sitio, dueno, nombre = hallado
            yield f"{dueno}/{nombre}", "nombra", "modelo" if sitio == "huggingface.co" else "repositorio"
            yield dueno, "dueno", sitio
    # Lo que pone la persona solo cuenta si la publicación lo dice.
    for texto in guardados_x._textos(marcador.get("etiquetas"))[:20]:
        if categorias_x._contiene(preparada.texto, categorias_x._comparable(texto)):
            yield texto, "etiqueta", None
    for categoria in categorias:
        nombre = categorias_x._comparable(categoria["nombre"])
        if not _generico(clave(nombre)) and categorias_x._contiene(preparada.texto, nombre) and preparada.casa(categoria):
            yield categoria["nombre"], "categoria", None


def calcular(elementos: list[dict], categorias: list[dict], *, fijados: Iterable[str] = (), silenciados: Iterable[str] = (),
             ahora: float | None = None, para_buscar: bool = False) -> list[Interes]:
    """Los intereses, los fijados primero, como los puso la persona, y luego por su peso, de 0 a 1. `para_buscar` prepara además lo que hace falta para
    reconocerlos (`textos` y `contexto`): para enseñarlos sobra, y es lo que más tarda."""
    momento = time.time() if ahora is None else ahora
    callados, fijos = {clave(s) for s in silenciados}, {clave(f): f for f in fijados}
    todos: dict[str, Interes] = {}
    como_se_escribe: dict[str, Counter] = defaultdict(Counter)
    apariciones: dict[str, Counter] = defaultdict(Counter)
    for elemento, peso, favorita in _recientes(elementos, momento):
        suma: dict[str, float] = {}
        for crudo, origen, clase in _nombres(elemento, categorias):
            nombre = nombre_valido(crudo)
            clave_ = clave(nombre) if nombre else ""
            if nombre is None or clave_ in callados or (_generico(clave_) and clave_ not in fijos):
                continue
            interes = todos.setdefault(clave_, Interes(clave_, nombre))
            suma[clave_] = max(suma.get(clave_, 0.0), PESOS[origen] * peso)
            como_se_escribe[clave_][nombre.rsplit("/", 1)[-1]] += {"categoria": 1000, "dueno": 0, "etiqueta": 1}.get(origen, 0 if "/" in nombre else 2)
            if origen == "dueno":
                interes.dueno = interes.dueno or clase == "github.com"
            elif clase in ("repositorio", "modelo") and "/" in nombre:
                interes.repositorios.add(nombre.lower())
                dueno = nombre.split("/", 1)[0].lower()
                interes.duenos.add(dueno)
                if clase == "repositorio" and not _generico(clave(dueno)):
                    interes.cuentas[dueno] += 1
            if clase and origen == "nombra":
                interes.clases.add(clase)
        if suma:
            texto = _texto(elemento) if para_buscar else ""
            propias = palabras(texto)
            for clave_, valor in suma.items():
                interes = todos[clave_]
                interes.peso += valor
                interes.publicaciones += 1
                interes.favorita = interes.favorita or favorita
                apariciones[clave_].update(propias)
                if len(interes.textos) < 6 and texto:
                    interes.textos.append(texto)
    minimo = 1 if len(elementos) < POCAS_GUARDADAS else MINIMO_PUBLICACIONES
    elegidos = [i for c, i in todos.items() if c in fijos or i.favorita or i.publicaciones >= minimo]
    maximo = max((i.peso for i in elegidos), default=0.0) or 1.0
    pistas = _pistas_de_serie()
    for interes in elegidos:
        interes.nombre = max(como_se_escribe[interes.clave].items(), key=lambda par: par[1])[0]
        interes.peso = round(interes.peso / maximo, 3)
    # Lo fijado sin nada guardado también se busca, con menos para reconocerlo.
    elegidos += [Interes(c, nombre) for c, nombre in fijos.items() if c not in todos and c not in callados]
    for interes in elegidos:
        if interes.clave in fijos:
            interes.fijado, interes.nombre, interes.peso = True, fijos[interes.clave], 1.0
            if "/" in interes.nombre:
                dueno = interes.nombre.split("/", 1)[0].lower()
                interes.duenos.add(dueno)
                interes.cuentas[dueno] += 1
        interes.pistas = pistas.get(interes.clave, set())
        # Con varias publicaciones, lo que se repite; con una sola no se puede saber qué es lo suyo.
        veces = 2 if interes.publicaciones > 1 else 1
        interes.contexto = {p for p, n in apariciones[interes.clave].most_common(60) if n >= veces and p != interes.clave}
    puesto = {c: n for n, c in enumerate(fijos)}
    orden = sorted(elegidos, key=lambda i: (puesto.get(i.clave, len(puesto)), -i.peso, i.clave))
    return orden[:max(MAX_INTERESES, sum(i.fijado for i in orden))]


def lo_guardado(elementos: list[dict], descartados: Iterable[object] = ()) -> Guardado:
    direcciones: set[str] = set()
    identificadores = {str(d).rsplit("/", 1)[-1] for d in descartados}
    for elemento in elementos:
        marcador = guardados_x._dict(elemento.get("marcador"))
        publicaciones = [guardados_x._dict(elemento.get("raiz")), *guardados_x._lista(elemento.get("respuestas"))]
        identificadores.update(str(p["identificador"]) for p in publicaciones if p.get("identificador"))
        enlaces = [*guardados_x._enlaces(publicaciones),
                   *(u for e in guardados_x._lista(marcador.get("entidades")) for u in guardados_x._textos(e.get("urlsFuente")))]
        for direccion in map(categorias_x.direccion, enlaces):
            direcciones.add(direccion)
            if hallado := repositorio(direccion):
                direcciones.add("/".join(hallado))
    return Guardado(frozenset(direcciones), frozenset(identificadores))
