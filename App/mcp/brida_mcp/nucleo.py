"""Núcleo del servidor: catálogo, niveles de permiso, política y flujo de invocación.

Toda llamada pasa por el mismo camino: existencia, esquema, destinos prohibidos y nivel de
permiso. Lo que destruye, sale del Mac, cuesta dinero o actúa en otra app exige una confirmación del
usuario guardada fuera del alcance del modelo; el resto se ejecuta sin interrumpirle, hasta que en la
conversación entra texto escrito por otros: desde ahí, cada cambio lo decide la persona.
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
import time
import unicodedata
from dataclasses import dataclass, replace
from enum import Enum
from typing import Any, Callable, Iterable, Mapping

from .auditoria import Auditoria
from .confirmaciones import Confirmaciones, EstadoConfirmacion, LimiteSeguridad
from .marcas import DE_FUERA, PRIVADO, Marcas
from .procedencia import Procedencia
from .redaccion import redactar

log = logging.getLogger("brida_mcp")

LIMITE_DATOS_BYTES = 1_800  # el envoltorio JSON hasta 2 KB añade menos de 200 bytes
# Lo que tarda la app en firmar una acción que no necesita a la persona.
ESPERA_AUTOMATICA_S = 15.0
PASO_ESPERA_S = 0.1


def _bytes(datos: Any) -> int:
    return len(json.dumps(datos, ensure_ascii=False).encode("utf-8"))


class Causa(str, Enum):
    """Por qué no se hizo algo. La app lo cuenta con ella: no es lo mismo equivocarse, fallar, no poder o que nadie contestara."""

    MODELO = "modelo"        # el Asistente pidió algo mal
    BRIDA = "brida"          # se intentó y no salió
    VETO = "veto"            # Brida no lo permite
    CADUCADA = "caducada"    # el permiso caducó sin respuesta


class ErrorHerramienta(Exception):
    """Fallo esperado de una herramienta; su mensaje puede mostrarse al usuario."""

    causa = Causa.BRIDA


class ErrorDelModelo(ErrorHerramienta):
    """Lo pedido no vale: con otros argumentos podría salir."""

    causa = Causa.MODELO


class Vetado(ErrorHerramienta):
    """Brida no lo permite, se pida como se pida."""

    causa = Causa.VETO


class NoSeResuelve(ErrorDelModelo):
    """El mensaje, que cita lo pedido, es solo para el modelo. `argumento` es lo que puede quedar en la auditoría, y `varios`, los
    que encajan cuando le toca elegir a la persona."""

    def __init__(self, mensaje: str, argumento: str, varios: tuple[str, ...] = ()):
        super().__init__(mensaje)
        self.argumento, self.varios = argumento, varios


class Nivel(str, Enum):
    LECTURA = "lectura"
    NAVEGACION = "navegacion"
    ACCION = "accion"
    DESTRUCTIVA = "destructiva"


@dataclass(frozen=True)
class Herramienta:
    nombre: str
    nivel: Nivel
    descripcion: str
    esquema: Mapping[str, Any]
    ejecutar: Callable[[dict], Any]
    # Lo que confirma el usuario, con los argumentos y lo preparado; sin él, no se le pregunta.
    impacto: Callable[[dict, Any], str] | None = None
    objetivo: Callable[[dict], str] | None = None
    # Si esta llamada se confirma, con los argumentos y lo preparado; sin él, todas.
    exige: Callable[[dict, Any], bool] | None = None
    esquema_publicado: Mapping[str, Any] | None = None  # lo que ve el modelo; si falta, `esquema`
    resumen_auditoria: Callable[[dict], dict] | None = None
    operacion: Mapping[str, Any] | None = None  # contrato del catálogo del backend
    titulo: str = ""
    preparar: Callable[[dict], Any] | None = None  # primera fase: `Preparado`, con lo que va a pasar
    # Pasa los nombres de los argumentos a sus ids antes de comprobar la llamada.
    normalizar: Callable[[dict], dict] | None = None
    tras_privado: bool = False   # solo se confirma si en esta sesión ya se leyó algo de la persona
    lee_lo_preparado: bool = False   # lo escrito se confirma leyendo lo preparado, que conserva sus líneas

    def __post_init__(self) -> None:
        if self.nivel is Nivel.DESTRUCTIVA and self.impacto is None:
            raise ValueError(f"{self.nombre}: una acción destructiva declara el impacto que confirma el usuario")
        if self.nivel in (Nivel.LECTURA, Nivel.NAVEGACION) and self.impacto is not None and not self.tras_privado:
            raise ValueError(f"{self.nombre}: leer o navegar no se confirma")
        if self.impacto is not None and self.objetivo is None:
            raise ValueError(f"{self.nombre}: una confirmación declara su objetivo")

    @property
    def confirmable(self) -> bool:
        return self.impacto is not None

    @property
    def en_dos_llamadas(self) -> bool:
        """Si puede responder `pendiente_confirmacion` y esperar una segunda llamada con su id."""
        return self.confirmable or self.preparar is not None

    def se_confirma(self, argumentos: dict, preparado: Any = None) -> bool:
        return self.confirmable and (self.exige is None or self.exige(argumentos, preparado))


@dataclass(frozen=True)
class Resultado:
    estado: str  # ejecutada | pendiente_confirmacion | denegada | error
    datos: Any = None
    motivo: str | None = None
    confirmacion: dict | None = None
    # Los que encajan con un nombre: la persona dice cuál.
    varios: tuple[str, ...] = ()

    @property
    def es_error(self) -> bool:
        return self.estado in ("denegada", "error")

    def a_dict(self) -> dict:
        salida: dict[str, Any] = {"estado": self.estado}
        if self.datos is not None:
            salida["datos"] = self.datos
        if self.motivo:
            salida["motivo"] = self.motivo
        if self.confirmacion:
            salida["confirmacion"] = self.confirmacion
        if self.varios:
            salida["varios"] = list(self.varios)
        return salida


TEXTO_OMITIDO = "(texto)"    # lo que deja en la auditoría un argumento escrito con libertad
PRIVADAS = ("ui_", "mac_", "modelo_ejec", "personal_")


def herramienta_privada(nombre: str | None) -> bool:
    """Las herramientas de `PRIVADAS` no dejan sus argumentos ni su texto en la auditoría.

    Los filtros, los identificadores, lo que se escribe en otra app, lo que se da a un modelo y lo que la
    persona guarda para sí son datos privados. La regla vale para todos los estados, también para la decisión firmada que
    registra la CLI al aprobar.
    """
    return bool(nombre) and nombre.startswith(PRIVADAS)


def _cerrado(spec: Mapping[str, Any]) -> bool:
    """Si el esquema solo admite números, opciones o identificadores: nada escrito con libertad."""
    if spec["type"] == "object":
        return all(_cerrado(propia) for propia in spec["properties"].values())
    if spec["type"] == "array":
        return _cerrado(spec["items"])
    return spec["type"] != "string" or "enum" in spec or "pattern" in spec


# Dicen de cuál se habla: no guardan nada, y con el nombre de un modelo coincidiría cualquier consulta.
REFERENCIAS = frozenset({"modelo", "cual", "recurso", "proyecto", "plantilla"})


def _libres(spec: Mapping[str, Any], valor: Any) -> Iterable[str]:
    """Lo escrito con libertad en unos argumentos ya validados: es lo que puede quedar guardado."""
    if spec["type"] == "object":
        return [texto for nombre, parte in valor.items() if nombre not in REFERENCIAS
                for texto in _libres(spec["properties"][nombre], parte)]
    if spec["type"] == "array":
        return [texto for parte in valor for texto in _libres(spec["items"], parte)]
    return [] if _cerrado(spec) else [valor]


def auditables(nombre: str | None, herramienta: "Herramienta | None", argumentos: Any) -> tuple[dict, bool]:
    """Los argumentos que pueden quedar en la auditoría y si la llamada es privada.

    Lo que se escribe con libertad (qué generar, qué decir, qué buscar) es de la persona: se anota que
    llegó, no lo que dice, y tampoco el detalle, que puede citarlo. El motivo de una denegada sí queda: lo
    escribe este servidor y solo nombra el argumento.
    """
    if herramienta_privada(herramienta.nombre if herramienta else nombre):
        return {}, True
    if not isinstance(argumentos, dict):
        return {}, False
    propiedades = herramienta.esquema.get("properties", {}) if herramienta else {}
    vistos = {clave: valor if clave in propiedades and _cerrado(propiedades[clave])
              and _validar_valor(propiedades[clave], valor, clave) is None else TEXTO_OMITIDO
              for clave, valor in argumentos.items()}
    return vistos, TEXTO_OMITIDO in vistos.values()


def validar_argumentos(esquema: Mapping[str, Any], argumentos: Any) -> str | None:
    """Valida el subconjunto de JSON Schema que usan las herramientas: estricto, sin claves extra."""
    if not isinstance(argumentos, dict):
        return "los argumentos deben ser un objeto"
    propiedades = esquema.get("properties", {})
    extra = sorted(set(argumentos) - set(propiedades))
    if extra:
        return "argumentos no admitidos: " + ", ".join(extra)
    for requerido in esquema.get("required", []):
        if requerido not in argumentos:
            return f"falta «{requerido}»{_lo_que_admite(propiedades.get(requerido, {}))}"
    for nombre, valor in argumentos.items():
        error = _validar_valor(propiedades[nombre], valor, nombre)
        if error:
            return error
    return None


# Se ven en blanco aunque su categoría sea la de una letra o una marca; y un hueco largo esconde lo que le sigue.
_NO_SE_VE = re.compile(r"[\u034f\u115f\u1160\u17b4\u17b5\u180b-\u180f\u2800\u3164\ufe00-\ufe0f\uffa0\U000e0100-\U000e01ef]|\s{4,}")


def texto_no_fiable(valor: Any, nombre: str = "") -> str | None:
    """Rechaza en una llamada que se confirma lo que podría falsear el texto que lee el usuario.

    Son los caracteres de control, de formato y los que no se ven, los separadores de línea y de párrafo, los
    huecos largos y las comillas angulares, que delimitan cada argumento en la confirmación.
    """
    if isinstance(valor, dict):
        for clave, elemento in valor.items():
            if error := texto_no_fiable(clave, clave) or texto_no_fiable(elemento, nombre or clave):
                return error
    elif isinstance(valor, list):
        for elemento in valor:
            if error := texto_no_fiable(elemento, nombre):
                return error
    elif isinstance(valor, str) and (_NO_SE_VE.search(valor) or any(
            c in "«»" or unicodedata.category(c)[0] == "C" or unicodedata.category(c) in ("Zl", "Zp") for c in valor)):
        return f"{nombre} contiene caracteres no permitidos"
    return None


def _en_una_linea(argumentos: Mapping[str, Any]) -> dict:
    """Los argumentos sin saltos de línea, tabuladores ni comillas angulares, para comprobar lo demás.

    Valen en un texto que la persona no lee entre comillas, sino ya preparado: ahí se ve entero y saneado.
    """
    return {clave: re.sub(r"[\n\t «»]+", " ", valor) if isinstance(valor, str) else valor
            for clave, valor in argumentos.items()}


def _lo_que_admite(spec: Mapping[str, Any]) -> str:
    """Qué hay que mandar en un argumento, para que quien se equivoca acierte a la siguiente."""
    if "enum" in spec:
        return ": " + ", ".join(map(str, spec["enum"]))
    return f": {spec['description']}" if spec.get("description") else ""


def valor_valido(spec: Mapping[str, Any], valor: Any) -> bool:
    return _validar_valor(spec, valor, "") is None


def _validar_valor(spec: Mapping[str, Any], valor: Any, nombre: str) -> str | None:
    tipo = spec.get("type")
    if tipo == "object":
        error = validar_argumentos(spec, valor)
        return f"{nombre}: {error}" if error else None
    if tipo == "array":
        if not isinstance(valor, list):
            return f"{nombre} debe ser una lista"
        if not spec.get("minItems", 0) <= len(valor) <= spec.get("maxItems", 50):
            return f"{nombre} no tiene un número de elementos permitido"
        return next((error for elemento in valor
                     if (error := _validar_valor(spec["items"], elemento, nombre))), None)
    if tipo == "number" and (not isinstance(valor, (int, float)) or isinstance(valor, bool)):
        return f"{nombre} debe ser un número"
    if tipo == "string" and not isinstance(valor, str):
        return f"{nombre} debe ser texto"
    if tipo == "boolean" and not isinstance(valor, bool):
        return f"{nombre} debe ser verdadero o falso"
    if tipo == "integer" and (not isinstance(valor, int) or isinstance(valor, bool)):
        return f"{nombre} debe ser un entero"
    if isinstance(valor, str) and len(valor) < spec.get("minLength", 0):
        return f"{nombre} es más corto que el mínimo permitido"
    if isinstance(valor, str) and len(valor) > spec.get("maxLength", 200):
        return f"{nombre} supera la longitud permitida"
    if "enum" in spec and valor not in spec["enum"] or (
            isinstance(valor, str) and "pattern" in spec and not re.fullmatch(spec["pattern"], valor)):
        return f"«{nombre}» no admite ese valor{_lo_que_admite(spec)}"
    minimo = spec.get("minimum")
    maximo = spec.get("maximum")
    if isinstance(valor, (int, float)) and not isinstance(valor, bool):
        if minimo is not None and valor < minimo:
            return f"{nombre} debe ser al menos {minimo}"
        if maximo is not None and valor > maximo:
            return f"{nombre} no puede superar {maximo}"
    return None


def huella(argumentos: Mapping[str, Any]) -> str:
    """Huella estable de los argumentos: una confirmación solo vale para la llamada que confirmó."""
    canonico = json.dumps(argumentos, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(canonico.encode("utf-8")).hexdigest()


MOTIVO_POR_ESTADO = {
    EstadoConfirmacion.DESCONOCIDA: "confirmación desconocida o ya usada",
    EstadoConfirmacion.CADUCADA: "la confirmación caducó",
    EstadoConfirmacion.NO_COINCIDE: "la confirmación no corresponde a esta llamada",
    EstadoConfirmacion.INVALIDA: "la confirmación no tiene una firma válida",
}
CAUSA_POR_ESTADO = {
    EstadoConfirmacion.DESCONOCIDA: Causa.MODELO, EstadoConfirmacion.CADUCADA: Causa.CADUCADA,
    EstadoConfirmacion.NO_COINCIDE: Causa.MODELO, EstadoConfirmacion.INVALIDA: Causa.VETO,
}


class Invocador:
    """`areas` decide qué se enseña y qué permite la persona (`areas.Areas`); sin ella, el catálogo entero. `referencias` pasa
    los nombres a identificadores (`referencias.Referencias`); sin ella, valen tal cual."""

    def __init__(self, herramientas: Iterable[Herramienta], confirmaciones: Confirmaciones,
                 auditoria: Auditoria, areas: Any = None, espera_automatica_s: float = ESPERA_AUTOMATICA_S,
                 marcas: Marcas | None = None, procedencia: Procedencia | None = None, referencias: Any = None):
        self._herramientas = {h.nombre: h for h in herramientas}
        self._confirmaciones = confirmaciones
        self._auditoria = auditoria
        self._areas = areas
        self._espera_s = espera_automatica_s
        # Lo preparado vive en memoria: si el servidor se reinicia, se vuelve a preparar y a decidir.
        self._preparados: dict[str, Any] = {}
        self._marcas = marcas or Marcas()
        # Lo que ya ha salido a un catálogo de Internet, con permiso o antes de leer nada, y los modelos que ha dicho él.
        self._ya_fuera: set[str] = set()
        self._procedencia = procedencia
        self._referencias = referencias
        if areas is not None:
            self.cambio_el_catalogo()

    def catalogo(self) -> list[Herramienta]:
        self._retener_lo_que_espera()
        return [h for h in self._herramientas.values() if self._areas is None or self._areas.visible(h.nombre)]

    def cambio_el_catalogo(self) -> bool:
        self._retener_lo_que_espera()
        return self._areas is not None and self._areas.consumir_cambio()

    def _retener_lo_que_espera(self) -> None:
        """La persona decide o deja caducar la petición sin que el modelo llame a nada: se mira cada vez."""
        if self._areas is not None:
            self._areas.retener(self._confirmaciones.herramienta_en_espera())

    def invocar(self, nombre: str, argumentos: Any, confirmacion_id: Any = None) -> Resultado:
        herramienta = self._herramientas.get(nombre)
        if herramienta is None:
            return self._denegar(nombre, None, argumentos, "herramienta no registrada", Causa.MODELO)
        if self._areas is not None and not self._areas.permitida(nombre):
            return self._denegar(nombre, herramienta, argumentos,
                                 "la sesión del asistente no incluye esta herramienta", Causa.VETO)
        if herramienta.normalizar is not None and isinstance(argumentos, dict):
            argumentos = herramienta.normalizar(argumentos)
        pista = ""
        if self._referencias is not None:
            try:
                argumentos, pista = self._referencias.resolver(herramienta.esquema, argumentos)
            except NoSeResuelve as fallo:
                self._denegar(nombre, herramienta, argumentos, f"argumentos no válidos: {fallo.argumento} no se pudo resolver",
                              fallo.causa)
                return Resultado("denegada", motivo=f"argumentos no válidos: {fallo}", varios=fallo.varios)
        resultado = self._invocar(herramienta, argumentos, confirmacion_id)
        # Lo que falló hablaba de algo que no está en su lista: decir qué hay ahorra ir a buscarlo.
        return replace(resultado, motivo=f"{resultado.motivo} {pista}") if pista and resultado.estado == "error" else resultado

    def _invocar(self, herramienta: Herramienta, argumentos: Any, confirmacion_id: Any) -> Resultado:
        nombre = herramienta.nombre
        error = validar_argumentos(herramienta.esquema, argumentos)
        if error:
            return self._denegar(nombre, herramienta, argumentos, f"argumentos no válidos: {error}", Causa.MODELO)
        de_mas = self._pregunta_de_mas(herramienta, argumentos)
        if (herramienta.confirmable or de_mas) and (error := texto_no_fiable(
                _en_una_linea(argumentos) if herramienta.lee_lo_preparado or de_mas else argumentos)):
            # Lo que podría engañar a quien lo aprueba no se enseña.
            return self._denegar(nombre, herramienta, argumentos, f"argumentos no válidos: {error}", Causa.VETO)
        if herramienta.preparar is not None:
            if confirmacion_id is None:
                return self._preparar(herramienta, argumentos)
            return self._resolver_confirmacion(herramienta, argumentos, confirmacion_id)
        if herramienta.nivel is Nivel.LECTURA and not (herramienta.tras_privado and self._marcas.puesta(PRIVADO)):
            return self._ejecutar(herramienta, argumentos)
        if de_mas and confirmacion_id is None:
            # Su esquema no lleva `confirmacion_id`: el modelo repite la llamada tal cual.
            confirmacion_id = self._confirmaciones.id_en_espera(nombre, huella(argumentos))
        # Lo que navega como `ui_filtrar` se hace solo hasta que en la sesión se lee algo de la persona.
        sin_nada_suyo = herramienta.tras_privado and not self._marcas.puesta(PRIVADO)
        if (sin_nada_suyo or not herramienta.se_confirma(argumentos)) and not de_mas:
            try:
                self._confirmaciones.registrar_accion()
            except LimiteSeguridad as fallo:
                return Resultado("error", motivo=str(fallo))
            if herramienta.nivel is Nivel.DESTRUCTIVA:
                # Esta llamada no destruye nada: queda registrada como la acción corriente que es.
                herramienta = replace(herramienta, nivel=Nivel.ACCION)
            return self._ejecutar(herramienta, argumentos)
        if confirmacion_id is None:
            try:
                return self._pedir_confirmacion(herramienta, argumentos)
            except LimiteSeguridad as fallo:
                return Resultado("error", motivo=str(fallo))
            except ErrorHerramienta as fallo:
                # Sin saber el efecto no se pide permiso: la consulta previa falló.
                motivo = redactar(str(fallo))
                self._auditar(nombre, herramienta, argumentos, "error", detalle=motivo, causa=fallo.causa)
                return Resultado("error", motivo=motivo)
        return self._resolver_confirmacion(herramienta, argumentos, confirmacion_id)

    def _pregunta_de_mas(self, herramienta: Herramienta, argumentos: dict, preparado: Any = None) -> str | None:
        """Por qué pregunta un cambio que se haría solo: con texto de otros en la conversación, pudo pedirlo ese texto; y si se ha
        pedido hablando y no tiene vuelta fácil, pudo oírse mal."""
        operacion = herramienta.operacion or {}
        if herramienta.nivel not in (Nivel.ACCION, Nivel.DESTRUCTIVA) or herramienta.se_confirma(argumentos, preparado):
            return None
        if not operacion.get("within_approval") and self._marcas.puesta(DE_FUERA):
            return "por_lo_leido"
        return "por_lo_oido" if operacion.get("asks_if_spoken") and self._marcas.hablando() else None

    def _preparar(self, herramienta: Herramienta, argumentos: dict) -> Resultado:
        """Primera llamada de una orden en dos fases: enseña lo que va a pasar y pide la decisión."""
        # Antes de preparar: lo que falla también llega al modelo, con el motivo.
        self._anotar_lectura(herramienta)
        try:
            self._exigir_permiso_para_preparar(herramienta, argumentos)
            preparado = herramienta.preparar(argumentos)
            if (preparado.accion is None and not herramienta.se_confirma(argumentos, preparado)
                    and not self._pregunta_de_mas(herramienta, argumentos, preparado)):
                self._confirmaciones.registrar_accion()
                return self._con_lo_de_antes(self._ejecutar(herramienta, argumentos, preparado=preparado), preparado)
            return self._pedir_confirmacion(herramienta, argumentos, preparado)
        except (ErrorHerramienta, LimiteSeguridad) as fallo:
            motivo = redactar(str(fallo))
            self._auditar(herramienta.nombre, herramienta, argumentos, "error", detalle=motivo,
                          causa=Causa.VETO if isinstance(fallo, LimiteSeguridad) else fallo.causa)
            return Resultado("error", motivo=motivo)

    def _exigir_permiso_para_preparar(self, herramienta: Herramienta, argumentos: dict) -> None:
        """Preparar una descarga ya manda fuera el nombre que escribe el modelo, y su tarjeta llegaría tarde."""
        fase = ((herramienta.operacion or {}).get("execution") or {}).get("prepare") or {}
        if (sale := fase.get("after_private")) and self._marcas.puesta(PRIVADO) and argumentos.get(sale["arg"]) not in self._ya_fuera:
            raise ErrorDelModelo(f"Usa antes {sale['ask']} con el mismo {sale['arg']}: la persona decide si ese nombre sale de su Mac.")

    def _anotar_lo_que_sale(self, herramienta: Herramienta, argumentos: dict, datos: Any) -> None:
        operacion = herramienta.operacion or {}
        # Lo que se queda en el Mac, como filtrar el Inventario, no cuenta: no ha salido.
        if herramienta.tras_privado and herramienta.se_confirma(argumentos):
            self._ya_fuera.update(valor for valor in argumentos.values() if isinstance(valor, str))
        if operacion.get("foreign") and not operacion.get("private") and isinstance(datos, dict):
            self._ya_fuera.update(fila["recurso"] for lista in datos.values() if isinstance(lista, list)
                                  for fila in lista if isinstance(fila, dict) and isinstance(fila.get("recurso"), str))

    @staticmethod
    def _con_lo_de_antes(resultado: Resultado, preparado: Any) -> Resultado:
        """Añade cómo estaba lo que se cambió, si cabe: es lo que permite deshacerlo. Lo que sigue igual no se repite."""
        if resultado.estado != "ejecutada" or not isinstance(resultado.datos, dict):
            return resultado
        antes = {campo: valor for campo, valor in preparado.datos.items()
                 if campo not in resultado.datos or resultado.datos[campo] != valor}
        if not antes:
            return resultado
        datos = {**resultado.datos, "antes": redactar(antes)}
        return replace(resultado, datos=datos) if _bytes(datos) <= LIMITE_DATOS_BYTES else resultado

    def _pedir_confirmacion(self, herramienta: Herramienta, argumentos: dict,
                            preparado: Any = None) -> Resultado:
        de_mas = self._pregunta_de_mas(herramienta, argumentos, preparado)
        automatica = not herramienta.se_confirma(argumentos, preparado) and not de_mas
        # Sin efecto que redactar va el título, y con él los datos de esta llamada: la app los enseña si pregunta.
        solo_titulo = automatica or de_mas
        if not solo_titulo:   # antes de redactar el efecto: si falla la consulta que cita, su motivo también llega al modelo
            self._anotar_lectura(herramienta)
        impacto = herramienta.titulo if solo_titulo else herramienta.impacto(argumentos, preparado)
        if (herramienta.operacion or {}).get("foreign"):
            self._marcas.poner(DE_FUERA)
        objetivo = None if solo_titulo else herramienta.objetivo(argumentos)
        firma = ({"accion": preparado.accion, "huella": preparado.huella}
                 if preparado is not None and preparado.accion else None)
        huella_argumentos = huella(argumentos)
        visibles, privada = auditables(None, herramienta, argumentos)
        # `pedir` devuelve el id y la solicitud leídos bajo el mismo bloqueo: no hay ventana en la
        # que el pendiente exista y la solicitud ya no se pueda leer.
        cid, solicitud = self._confirmaciones.pedir(
            herramienta.nombre, huella_argumentos, impacto, objetivo, herramienta.nivel.value,
            argumentos=visibles, firma=firma, automatica=automatica, privada=privada)
        if preparado is not None:
            self._preparados = {cid: preparado}
        # La app firma `herramienta`, `huella` y `expira_ms`: lo que el usuario ve en la tarjeta
        # (herramienta e impacto, ambos de esta misma carga) y lo que se le va a ejecutar son el
        # mismo dato, y la aprobación no se puede alargar reescribiendo el pendiente.
        confirmacion = {"id": cid, "herramienta": solicitud["herramienta"],
                        "huella": solicitud["huella"], "expira_ms": solicitud["expira_ms"],
                        "impacto": impacto, "nivel": herramienta.nivel.value,
                        **({"objetivo": objetivo} if objetivo else {}), **({"firma": firma} if firma else {}),
                        **({"argumentos": argumentos} if solo_titulo else {}),
                        **({de_mas: True} if de_mas else {})}
        self._auditar(herramienta.nombre, herramienta, argumentos, "pendiente", detalle=impacto, confirmacion_id=cid)
        motivo = ("Preparado, aún sin hacer. Brida lo autoriza sola: si los datos encajan con lo pedido, repite la "
                  "llamada con confirmacion_id." if automatica else
                  "Aún sin hacer: pide a la persona que lo confirme en Brida y acaba tu respuesta. Cuando lo haga te lo dirá, y "
                  "entonces repite la misma llamada"
                  + ("." if de_mas and not herramienta.en_dos_llamadas else " con confirmacion_id."))
        return Resultado("pendiente_confirmacion", motivo=motivo, confirmacion=confirmacion,
                         datos=redactar(preparado.datos) if preparado is not None else None)

    def _resolver_confirmacion(self, herramienta: Herramienta, argumentos: dict,
                               cid: Any) -> Resultado:
        preparado = self._preparados.get(cid) if isinstance(cid, str) else None
        if herramienta.preparar is not None and preparado is None:
            return self._denegar(herramienta.nombre, herramienta, argumentos,
                                 "lo preparado ya no está: repite la llamada sin confirmacion_id",
                                 Causa.CADUCADA, confirmacion_id=cid)
        try:
            consumo = self._consumir(herramienta, argumentos, cid, preparado)
        except LimiteSeguridad as fallo:
            # Registro de aprobaciones usadas ilegible: se rechaza la decisión y queda auditado.
            return self._denegar(herramienta.nombre, herramienta, argumentos, str(fallo), Causa.VETO,
                                 confirmacion_id=cid)
        if consumo.estado is EstadoConfirmacion.PENDIENTE:
            return Resultado("pendiente_confirmacion", motivo="La persona aún no lo ha confirmado: acaba tu respuesta, te lo dirá cuando lo haga.",
                             confirmacion={"id": cid})
        if consumo.estado is not EstadoConfirmacion.NO_COINCIDE:
            self._preparados.pop(cid, None)
        if consumo.estado is EstadoConfirmacion.APROBADA:
            return self._ejecutar(herramienta, argumentos, confirmado_por=consumo.por,
                                  confirmacion_id=cid, preparado=preparado, firma=consumo.firma_accion)
        return self._denegar(herramienta.nombre, herramienta, argumentos, MOTIVO_POR_ESTADO[consumo.estado],
                             CAUSA_POR_ESTADO[consumo.estado], confirmacion_id=cid)

    def _consumir(self, herramienta: Herramienta, argumentos: dict, cid: Any, preparado: Any) -> Any:
        """Reclama la decisión. La automática se espera: la app la está firmando mientras el modelo repite."""
        limite = time.monotonic() + (0 if herramienta.se_confirma(argumentos, preparado) else self._espera_s)
        while True:
            consumo = self._confirmaciones.consumir(cid, herramienta.nombre, huella(argumentos))
            if consumo.estado is not EstadoConfirmacion.PENDIENTE or time.monotonic() >= limite:
                return consumo
            time.sleep(PASO_ESPERA_S)

    def _ejecutar(self, herramienta: Herramienta, argumentos: dict, *,
                  confirmado_por: str | None = None, confirmacion_id: str | None = None,
                  preparado: Any = None, firma: dict | None = None) -> Resultado:
        # Antes de ejecutar: lo que falla también llega al modelo, con el motivo.
        self._anotar_lectura(herramienta)
        if (herramienta.operacion or {}).get("foreign"):
            self._marcas.poner(DE_FUERA)
        try:
            self._anotar_lo_que_guarda(herramienta, argumentos)
            datos = (herramienta.ejecutar(argumentos) if preparado is None
                     else herramienta.ejecutar(argumentos, preparado, firma))
        except ErrorHerramienta as fallo:
            motivo = redactar(str(fallo))
            self._auditar(herramienta.nombre, herramienta, argumentos, "error", detalle=motivo, causa=fallo.causa,
                          confirmado_por=confirmado_por, confirmacion_id=confirmacion_id)
            return Resultado("error", motivo=motivo)
        except Exception:
            log.exception("fallo inesperado en la herramienta %s", herramienta.nombre)
            motivo = "fallo interno de la herramienta"
            self._auditar(herramienta.nombre, herramienta, argumentos, "error", detalle=motivo, causa=Causa.BRIDA,
                          confirmado_por=confirmado_por, confirmacion_id=confirmacion_id)
            return Resultado("error", motivo=motivo)
        datos = redactar(datos, LIMITE_DATOS_BYTES)
        if _bytes(datos) > LIMITE_DATOS_BYTES:
            motivo = "el resultado supera 2 KB y no se entrega al modelo"
            self._auditar(herramienta.nombre, herramienta, argumentos, "error", detalle=motivo, causa=Causa.BRIDA,
                          confirmado_por=confirmado_por, confirmacion_id=confirmacion_id)
            return Resultado("error", motivo=motivo)
        self._anotar_lo_que_sale(herramienta, argumentos, datos)
        self._auditar(herramienta.nombre, herramienta, argumentos, "ejecutada",
                      confirmado_por=confirmado_por, confirmacion_id=confirmacion_id)
        return Resultado("ejecutada", datos=datos)

    def _anotar_lectura(self, herramienta: Herramienta) -> None:
        """Lo preparado y el efecto de la tarjeta también se enseñan al modelo: cuentan como leídos aunque la persona no lo apruebe."""
        if (herramienta.operacion or {}).get("private"):
            self._marcas.poner(PRIVADO)

    def _anotar_lo_que_guarda(self, herramienta: Herramienta, argumentos: dict) -> None:
        """Lo que se guarda desde una conversación marcada la marca donde se vuelva a leer. Sin poder anotarlo, no se guarda."""
        if (self._procedencia is None or herramienta.nivel not in (Nivel.ACCION, Nivel.DESTRUCTIVA)
                or not self._marcas.puesta(DE_FUERA)):
            return
        try:
            self._procedencia.anotar(_libres(herramienta.esquema, argumentos))
        except OSError as fallo:
            raise ErrorHerramienta("no se pudo anotar de dónde sale ese texto; Brida no lo guardó") from fallo

    def _denegar(self, nombre: str, herramienta: Herramienta | None, argumentos: Any,
                 motivo: str, causa: Causa, confirmacion_id: Any = None) -> Resultado:
        self._auditar(nombre, herramienta, argumentos, "denegada", detalle=motivo, causa=causa,
                      confirmacion_id=confirmacion_id)
        return Resultado("denegada", motivo=motivo)

    def _auditar(self, nombre: str, herramienta: Herramienta | None, argumentos: Any, estado: str,
                 *, detalle: str | None = None, causa: Causa | None = None, confirmado_por: str | None = None,
                 confirmacion_id: Any = None) -> None:
        visibles, privada = auditables(nombre, herramienta, argumentos)
        resumen = None
        if herramienta and herramienta.resumen_auditoria and isinstance(argumentos, dict):
            try:
                resumen = herramienta.resumen_auditoria(argumentos)
            except (KeyError, TypeError, ValueError):
                resumen = None
        self._auditoria.registrar(
            herramienta=nombre,
            nivel=herramienta.nivel.value if herramienta else None,
            argumentos=visibles,
            estado=estado,
            detalle=None if privada and (estado != "denegada" or not visibles) else detalle,
            causa=causa.value if causa else None,
            resumen=resumen,
            confirmado_por=confirmado_por,
            confirmacion_id=confirmacion_id if isinstance(confirmacion_id, str) else None,
        )
