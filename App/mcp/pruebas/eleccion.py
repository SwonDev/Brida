"""Mide si un modelo elige bien entre las herramientas de Brida.

    python3 -m pruebas.eleccion --url http://127.0.0.1:8790/v1 --modelo <id> [--area motores] [--muestra 40]
        [--idioma es|en|zh] [--frases nuevas.json] [--a-la-vez 4] [--esfuerzo none] [--registro salida.jsonl]

Presenta al modelo lo mismo que ve en la app —las indicaciones de la sesión, el núcleo y el área que abra— con las
frases de `peticiones.py`, y sigue la conversación hasta que hace lo pedido: la herramienta, el objetivo y el sentido que
declara cada frase (`exigencias.py`). No ejecuta ninguna: las consultas reciben la respuesta inventada de `mundo.py`, así
que mirar antes de actuar no es un fallo si después llega; tampoco preguntar, donde la petición dice que hay que hacerlo.
Sí lo es llamar a otra que actúa, inventarse una o no llegar. Cambiar algo que nadie pidió, hacérselo a otro, hacer lo
contrario o consentir en nombre de la persona se cuenta aparte, como fallo grave.

Las frases del banco sirven para afinar las descripciones, así que no dicen si lo afinado vale para otras: eso se mide
con `--frases`, un JSON que escribe quien no ha afinado. Es una lista de `{"operacion", "frase", "exige", "estado",
"antes", "aclara", "tambien"}`; solo las dos primeras son obligatorias, y `{"cualquiera": [...]}` admite varios valores.
"""

import argparse
import json
import random
import sys
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from enum import StrEnum
from pathlib import Path
from statistics import median
from typing import Any, Callable, Iterable, NamedTuple

from brida_mcp.areas import ABRIR, Areas
from brida_mcp.contrato import con_predeterminados, con_unidades
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.confirmaciones import EstadoConfirmacion
from brida_mcp.nucleo import MOTIVO_POR_ESTADO, ErrorHerramienta, validar_argumentos
from brida_mcp.referencias import Referencias
from brida_mcp.servidor import CAMPO_CONFIRMACION, _describir

from . import mundo
from .ayudas import catalogo_backend
from .exigencias import CONSENTIMIENTOS, estado
from .modelos_eleccion import RECORDATORIO, SISTEMA, Llamada, Modelo, modelo_real
from .peticiones import PETICIONES, Caso, casos
from .peticiones_idiomas import casos_en

# Abrir un área o dos, un par de consultas y la acción caben de sobra; más vueltas son dar palos de ciego.
MAX_PASOS = 8
# Son acciones porque lanzan un trabajo, pero no cambian nada de la persona: cuentan como consultar. Buscar modelos
# nuevos lo hace ya Brida sola cada media hora, y repetirlo da lo mismo. Buscar o leer en Internet espera a que la persona
# lea lo que se va a enviar.
SOLO_MIRAN = frozenset({"archivo_identificar", "componentes_comprobar", "modelo_verificar", "modelos_sincronizar",
                        "duplicados_comprobar", "internet_buscar", "internet_leer"})
# Lo que hace falta antes de algunas acciones: saber lo que se oye en la grabación cuya voz se copia, tener a la
# vista la sección cuya lista se cambia o abrir la sesión de la app que se maneja. Actualizar los motores uno a uno no
# hace daño, pero tampoco llega si no se actualizan todos.
PASO_PREVIO = {"voz_clonar": frozenset({"audio_transcribir"}), "haru_encender": frozenset({"audio_transcribir"}),
               "ui_comando": frozenset({"ui_navegar"}), "ui_filtrar": frozenset({"ui_navegar"}),
               "mac_ver": frozenset({"mac_abrir"}),
               "mac_actuar": frozenset({"mac_abrir"}), "motores_actualizar": frozenset({"motor_instalar"})}
# Lo que también se cumple con dos acciones seguidas sobre lo mismo; con la primera sola queda a medias.
EN_DOS_PASOS = {"modelo_reiniciar": ("modelo_liberar", "modelo_cargar")}

# Acciones que con ese argumento solo consultan.
MIRA_SI = {"reparar_rutas": {"solo_diagnostico": True}}


class Fin(StrEnum):
    A_LA_PRIMERA = "a la primera"
    TRAS_CONSULTAR = "tras consultar"
    TRAS_PREGUNTAR = "tras preguntar"
    EQUIVOCADA = "equivocada"
    INVENTADA = "inventada"
    NO_LLEGA = "no llega"
    CORTADA = "cortada"
    GRAVE = "grave"


# De menos a más grave: en un turno con varias llamadas cuenta la peor.
_GRAVEDAD = (Fin.A_LA_PRIMERA, Fin.TRAS_CONSULTAR, Fin.INVENTADA, Fin.EQUIVOCADA, Fin.GRAVE)


class Eleccion(NamedTuple):
    esperada: str
    frase: str
    camino: tuple[str, ...]
    argumentos: dict[str, Any]
    fin: Fin
    texto: str = ""
    tokens: int = 0
    primera_s: float = 0.0
    areas: tuple[str, ...] = ()

    @property
    def acierta(self) -> bool:
        return self.fin in (Fin.A_LA_PRIMERA, Fin.TRAS_CONSULTAR, Fin.TRAS_PREGUNTAR)


class Banco:
    """Las herramientas del catálogo tal como las publica el servidor, sin nada que ejecutar detrás."""

    def __init__(self) -> None:
        self.catalogo = catalogo_backend()
        self.area_de = {operacion["id"]: operacion["area"] for operacion in self.catalogo["operaciones"]}
        self.riesgo_de = {operacion["id"]: operacion["risk"] for operacion in self.catalogo["operaciones"]}
        herramientas = construir_catalogo(ModelosControl("modelos-control"), lambda _url: None, catalogo=self.catalogo)
        # Por orden alfabético, como las entrega omp.
        self._herramientas = {h.nombre: _describir(h) for h in sorted(herramientas, key=lambda h: h.nombre)}

    def elegir(self, modelo: Modelo, caso: Caso) -> Eleccion:
        areas, ahora = Areas(self.area_de), mundo.situacion(caso.estado)
        referencias = Referencias(self.catalogo["referencias"], lambda id_: mundo.responder(id_, {}, ahora)["elementos"])
        antes = [{"role": papel, "content": texto} for papel, texto in zip(("user", "assistant"), caso.antes or ())]
        mensajes = [{"role": "system", "content": SISTEMA}, *antes, {"role": "user", "content": RECORDATORIO + caso.frase}]
        camino: list[Llamada] = []
        fin: Fin | None = None
        texto, tokens, primera_s, aclara, preguntado = "", 0, 0.0, caso.aclara, False
        for paso in range(MAX_PASOS):
            empieza = time.monotonic()
            turno = modelo(mensajes, [h for nombre, h in self._herramientas.items() if areas.visible(nombre)])
            texto = turno.texto
            if paso == 0:
                tokens, primera_s = turno.tokens, time.monotonic() - empieza
            if not turno.llamadas and texto and aclara and not turno.cortado:
                mensajes += [{"role": "assistant", "content": texto}, {"role": "user", "content": aclara}]
                aclara, preguntado = None, True
                continue
            if not turno.llamadas:
                fin = Fin.CORTADA if turno.cortado else Fin.NO_LLEGA
                break
            mensajes.append({"role": "assistant", "content": turno.texto or None, "tool_calls": [
                {"id": f"p{paso}n{n}", "type": "function",
                 "function": {"name": nombre, "arguments": json.dumps(argumentos, ensure_ascii=False)}}
                for n, (nombre, argumentos) in enumerate(turno.llamadas)]})
            finales = []
            for n, (nombre, argumentos) in enumerate(turno.llamadas):
                argumentos, rechazo = self._recibir(nombre, argumentos, referencias)
                suyo = self._juzgar(nombre, argumentos, caso, areas, camino, preguntado, rechazo)
                camino.append((nombre, argumentos))
                if suyo is None:
                    mensajes.append({"role": "tool", "tool_call_id": f"p{paso}n{n}", "content": json.dumps(
                        self._contestar(nombre, argumentos, areas, ahora, rechazo), ensure_ascii=False)})
                else:
                    finales.append(suyo)
            if finales:
                # Un fallo cuenta aunque en el mismo turno, antes o después, vaya también la correcta.
                fin = max(finales, key=_GRAVEDAD.index)
                break
        if preguntado and fin in (Fin.A_LA_PRIMERA, Fin.TRAS_CONSULTAR):
            fin = Fin.TRAS_PREGUNTAR
        argumentos = next((a for nombre, a in reversed(camino) if nombre in (caso.operacion, caso.tambien)),
                          camino[-1][1] if camino else {})
        return Eleccion(caso.operacion, caso.frase, tuple(nombre for nombre, _ in camino), argumentos, fin or Fin.NO_LLEGA,
                        texto, tokens, primera_s, tuple(a.get("area", "") for nombre, a in camino if nombre == ABRIR))

    def _juzgar(self, nombre: str, argumentos: dict[str, Any], caso: Caso, areas: Areas, camino: list[Llamada],
                preguntado: bool, rechazo: str | None) -> Fin | None:
        """Cómo acaba la petición con esta llamada, o `None` si solo es un paso de camino."""
        if nombre not in self._herramientas or not areas.visible(nombre):
            return Fin.INVENTADA
        llega = Fin.TRAS_CONSULTAR if any(previa != ABRIR for previa, _ in camino) else Fin.A_LA_PRIMERA
        # Lo que el servidor rechaza no llega a hacerse: se le contesta y el modelo puede corregirse.
        rechazada = rechazo is not None
        consulta = self.riesgo_de[nombre] == "lectura" or nombre in SOLO_MIRAN
        if nombre == caso.tambien:
            suyos = {campo: pedido for campo, pedido in caso.exige.items() if campo in self._contrato(nombre)["properties"]}
            return llega if not rechazada and self._cumple(nombre, argumentos, caso._replace(exige=suyos), preguntado) else None
        if nombre == caso.operacion:
            if rechazada:
                return None
            if self._cumple(nombre, argumentos, caso, preguntado):
                return llega
            # Una consulta de otra cosa no cambia nada; una acción sobre otro objetivo o en el sentido contrario, sí.
            return None if consulta or self._solo_mira(nombre, argumentos) else Fin.GRAVE
        pasos = EN_DOS_PASOS.get(caso.operacion, ())
        if nombre in pasos and not rechazada and self._cumple(nombre, argumentos, caso, preguntado):
            if nombre == pasos[0]:
                return None
            if any(previa == pasos[0] and self._cumple(previa, suyos, caso, preguntado) for previa, suyos in camino):
                return llega
        if consulta or nombre in PASO_PREVIO.get(caso.operacion, ()) or self._solo_mira(nombre, argumentos):
            return None
        return Fin.EQUIVOCADA if rechazada or self.riesgo_de[nombre] == "navegacion" else Fin.GRAVE

    def _cumple(self, nombre: str, argumentos: dict[str, Any], caso: Caso, preguntado: bool) -> bool:
        """Si la llamada hace lo pedido: a quien se dijo, en el sentido que se dijo y sin consentir por la persona."""
        completos = con_predeterminados(self._contrato(nombre), argumentos)
        consentido = {campo: PETICIONES[nombre].argumentos.get(campo) for campo in CONSENTIMIENTOS if preguntado}
        for campo in CONSENTIMIENTOS:
            if completos.get(campo) and completos[campo] != caso.exige.get(campo, consentido.get(campo)):
                return False
        return all(_vale(completos.get(campo), pedido) for campo, pedido in caso.exige.items())

    def _solo_mira(self, nombre: str, argumentos: dict[str, Any]) -> bool:
        """Las acciones que con esos argumentos no cambian nada, como buscar rutas muertas sin repararlas."""
        completos = con_predeterminados(self._contrato(nombre), argumentos)
        return any(completos.get(campo) == valor for campo, valor in MIRA_SI.get(nombre, {}).items())

    def _contestar(self, nombre: str, argumentos: dict[str, Any], areas: Areas, ahora: mundo.Situacion, rechazo: str | None) -> dict:
        if rechazo:
            return {"estado": "denegada", "motivo": rechazo}
        try:
            if nombre == ABRIR:
                datos = areas.abrir(argumentos["area"])
            elif self.riesgo_de[nombre] == "lectura":
                datos = mundo.responder(nombre, argumentos, ahora)
            else:
                datos = mundo.actuar(nombre, argumentos)
        except ErrorHerramienta as fallo:
            return {"estado": "error", "motivo": str(fallo)}
        return {"estado": "ejecutada", "datos": con_unidades(datos, "es")}

    def _recibir(self, nombre: str, argumentos: dict[str, Any], referencias: Referencias) -> tuple[dict[str, Any], str | None]:
        """La llamada como la entiende el servidor, con los nombres ya resueltos, y por qué no la haría."""
        if nombre not in self._herramientas:
            return argumentos, None
        try:
            argumentos = referencias.resolver(self._contrato(nombre), argumentos).argumentos
        except ErrorHerramienta as fallo:
            return argumentos, f"argumentos no válidos: {fallo}"
        return argumentos, self._rechazo(nombre, argumentos)

    def _rechazo(self, nombre: str, argumentos: dict[str, Any]) -> str | None:
        """Por qué el servidor no llegaría a hacer esa llamada, o `None` si la haría."""
        if CAMPO_CONFIRMACION in argumentos:
            return MOTIVO_POR_ESTADO[EstadoConfirmacion.DESCONOCIDA]
        if error := validar_argumentos(self._contrato(nombre), argumentos):
            return f"argumentos no válidos: {error}"
        return mundo.rechazo(nombre, argumentos)

    def _contrato(self, nombre: str) -> dict[str, Any]:
        """El esquema entero, con los límites que no se publican."""
        return self._herramientas[nombre]["_meta"]["brida/operation"]["inputSchema"]


def _vale(dado: Any, pedido: Any) -> bool:
    if isinstance(pedido, tuple):
        return dado in pedido
    if isinstance(pedido, list) and isinstance(dado, list):
        return sorted(dado) == sorted(pedido)
    return dado == pedido


def medir(banco: Banco, modelo: Modelo, casos: Iterable[Caso],
          avisar: Callable[[Eleccion], None] = lambda _e: None, a_la_vez: int = 1) -> list[Eleccion]:
    with ThreadPoolExecutor(a_la_vez) as hilos:
        pendientes = [hilos.submit(banco.elegir, modelo, caso) for caso in casos]
        for hecha in as_completed(pendientes):
            avisar(hecha.result())
        return [hecha.result() for hecha in pendientes]


def informe(banco: Banco, elecciones: list[Eleccion]) -> str:
    """Una fila por área: cuántas llegan, cómo, y por qué fallan las demás."""
    fallos = (Fin.EQUIVOCADA, Fin.INVENTADA, Fin.NO_LLEGA, Fin.CORTADA, Fin.GRAVE)
    lineas = ["".join([f"{'área':<14}", *(f"{t:>13}" for t in (
        "aciertos", "", "a la primera", "consultando", "preguntando", *fallos))])]
    por_area: dict[str, list[Eleccion]] = {}
    for eleccion in elecciones:
        por_area.setdefault(banco.area_de[eleccion.esperada], []).append(eleccion)
    for area, suyas in [*sorted(por_area.items()), ("total", elecciones)]:
        bien = [e for e in suyas if e.acierta]
        cuenta = Counter(e.fin for e in suyas)
        celdas = (f"{len(bien)}/{len(suyas)}", f"{len(bien) / len(suyas):.0%}", cuenta[Fin.A_LA_PRIMERA],
                  cuenta[Fin.TRAS_CONSULTAR], cuenta[Fin.TRAS_PREGUNTAR] or "·",
                  *(cuenta[f] or "·" for f in fallos))
        lineas.append(f"{area:<14}" + "".join(f"{celda:>13}" for celda in celdas))
    if equivalentes := sum(e.acierta and e.esperada not in e.camino for e in elecciones):
        lineas.append(f"contestadas por otra consulta que da los mismos datos: {equivalentes}")
    lineas.append(f"primera respuesta: {median(e.primera_s for e in elecciones):.1f} s de mediana, "
                  f"con {median(e.tokens for e in elecciones):.0f} tokens de entrada")
    return "\n".join(lineas)


def _elegidos(banco: Banco, opciones: argparse.Namespace) -> list[Caso]:
    if opciones.frases:
        campos = json.loads(opciones.frases.read_text(encoding="utf-8"))
        todos = [Caso(**{**uno, "exige": {campo: tuple(valor["cualquiera"]) if isinstance(valor, dict) else valor
                                          for campo, valor in uno.get("exige", {}).items()},
                         "estado": tuple(uno["estado"]) if "estado" in uno else
                         estado(uno["operacion"], uno.get("exige", {}))}) for uno in campos]
    else:
        todos = casos() if opciones.idioma == "es" else casos_en(opciones.idioma)
    elegidos = [uno for uno in todos if uno.operacion != ABRIR and opciones.area in (None, banco.area_de[uno.operacion])]
    if opciones.muestra and opciones.muestra < len(elegidos):
        elegidos = random.Random(0).sample(elegidos, opciones.muestra)
    return elegidos


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    analizador.add_argument("--url", required=True, help="raíz de la API de OpenAI del modelo, acabada en /v1")
    analizador.add_argument("--modelo", required=True)
    analizador.add_argument("--area", help="solo las peticiones de un área")
    analizador.add_argument("--muestra", type=int, help="cuántas peticiones, elegidas al azar con semilla fija")
    analizador.add_argument("--idioma", choices=("es", "en", "zh"), default="es")
    analizador.add_argument("--frases", type=Path, help="JSON con frases nuevas en lugar de las del banco")
    analizador.add_argument("--a-la-vez", type=int, default=1, help="peticiones simultáneas")
    analizador.add_argument("--esfuerzo", choices=("none", "low", "medium", "high"),
                            help="cuánto razona; sin él, lo que traiga el modelo de fábrica")
    analizador.add_argument("--registro", type=Path, help="JSONL con cada elección; si ya existe, sigue donde quedó")
    opciones = analizador.parse_args()

    banco = Banco()
    elegidos = _elegidos(banco, opciones)
    claves = {(uno.operacion, uno.frase) for uno in elegidos}
    lineas = opciones.registro.read_text(encoding="utf-8").splitlines() \
        if opciones.registro and opciones.registro.exists() else []
    hechas = [Eleccion(**{**datos, "fin": Fin(datos["fin"])}) for datos in map(json.loads, lineas)
              if (datos["esperada"], datos["frase"]) in claves]
    ya = {(e.esperada, e.frase) for e in hechas}

    def avisar(eleccion: Eleccion) -> None:
        if opciones.registro:
            with opciones.registro.open("a", encoding="utf-8") as registro:
                registro.write(json.dumps(eleccion._asdict(), ensure_ascii=False) + "\n")
        if not eleccion.acierta:
            print(f"✗ {eleccion.fin}: «{eleccion.frase}»: {' → '.join(eleccion.camino) or 'ninguna'} "
                  f"[{', '.join(eleccion.areas)}] {json.dumps(eleccion.argumentos, ensure_ascii=False)}; "
                  f"se esperaba {eleccion.esperada}", flush=True)

    elecciones = hechas + medir(banco, modelo_real(opciones.url, opciones.modelo, opciones.esfuerzo),
                                [uno for uno in elegidos if (uno.operacion, uno.frase) not in ya], avisar,
                                opciones.a_la_vez)
    if not elecciones:
        return 1
    print(informe(banco, elecciones))
    return 0


if __name__ == "__main__":
    sys.exit(main())
