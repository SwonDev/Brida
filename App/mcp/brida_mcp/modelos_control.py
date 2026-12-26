"""Envoltorio fino de modelos-control: la orden la dicta el catálogo de operaciones (fuente
única), sin shell, con entorno de lista blanca y límites.

Cada operación declara su orden, sus argumentos, su plazo y la forma de su respuesta: `ejecutar` las
sirve a todas. Solo tienen función propia en `RESULTADOS` las que calculan algo a partir de lo que
devuelve el backend. Ninguna salida cruda llega al modelo: los textos externos se sanean (sin
caracteres de control ni de formato, con longitud máxima y redactados).
"""

import json
import os
import subprocess
import tempfile
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import IO, Any, Callable, Mapping

from . import contrato
from .nucleo import ErrorHerramienta
from .redaccion import redactar
from .saneado import sanear_texto, valor_saneado

# GESTOR_LIB la fija la app: el paquete que viaja con el modelos-control que ella misma indica.
VARIABLES_PERMITIDAS = ("GESTOR_LIB", "HOME", "LANG", "LC_ALL", "TMPDIR", "USER")
PREFIJO_BRIDA = "BRIDA_"
# PATH fijo, nunca el del padre: un directorio escribible en el PATH podría reemplazar lsof u otro comando.
RUTA_SEGURA = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
TIEMPO_MAX_S = 30.0
LIMITE_SALIDA = 1_000_000
MAX_RECETAS = 4
MAX_TRABAJOS = 8
MAX_ADAPTADORES = 8
LIMITE_CAMPO = 16
LIMITE_RESUMEN = 200


class ErrorModelosControl(ErrorHerramienta):
    """Fallo al ejecutar modelos-control; el mensaje no incluye salida sin redactar."""


@dataclass(frozen=True)
class Preparado:
    """Lo que una orden enseñó antes de ejecutarse: sus datos, su huella y la acción que firma la app.

    `datos` es la página que lee el modelo; `completo`, lo mismo sin recortar para la persona que lo aprueba."""

    datos: dict
    completo: dict = field(repr=False)
    crudo: dict = field(repr=False)
    huella: str | None
    accion: str | None


def entorno_limpio(origen: Mapping[str, str]) -> dict[str, str]:
    """Lista blanca, variables BRIDA_* y un PATH fijo: ni tokens ni claves del usuario."""
    entorno = {clave: origen[clave] for clave in VARIABLES_PERMITIDAS if clave in origen}
    entorno.update({clave: valor for clave, valor in origen.items() if clave.startswith(PREFIJO_BRIDA)})
    entorno["PATH"] = RUTA_SEGURA
    return entorno


def _causa(texto: str) -> str:
    """Última línea no vacía de una salida: en una traza es la excepción que falló."""
    lineas = [linea.strip() for linea in texto.splitlines() if linea.strip()]
    return lineas[-1][:200] if lineas else "sin detalle"


class ModelosControl:
    """Una orden del backend. `tiempo_max` acorta el plazo que declare cada operación."""

    def __init__(self, binario: str, *, tiempo_max: float | None = None,
                 limite_salida: int = LIMITE_SALIDA, entorno_padre: Mapping[str, str] | None = None,
                 al_leer: Callable[[Any], None] = lambda _crudo: None):
        self._binario = binario
        self._tope = tiempo_max
        self._limite = limite_salida
        self._entorno_padre = os.environ if entorno_padre is None else entorno_padre
        # Recibe entera cada respuesta del backend: la vista la recorta, y ya no se reconocería lo que trae.
        self._al_leer = al_leer

    def catalogo_operaciones(self) -> dict:
        """El catálogo de operaciones del backend por la orden de solo lectura `operaciones --json`.

        Es la única fuente de verdad (VISION §6.1); este envoltorio no mantiene copia alguna."""
        return self._json(["operaciones", "--json"])

    def preparar(self, operacion: Mapping[str, Any], argumentos: Mapping[str, Any]) -> Preparado:
        """Lanza la primera fase de una orden que solo ejecuta lo que antes enseñó."""
        fase = operacion["execution"]["prepare"]
        valores = contrato.con_predeterminados(operacion["inputSchema"], argumentos)
        crudo = self._lanzar(operacion, fase, valores, con_error=True)
        error = contrato.error_declarado(crudo)
        if error and not contrato.falta_confirmar(crudo):
            raise ErrorModelosControl(error)
        if fase.get("item"):
            crudo = contrato.buscar_elemento(fase["item"], crudo, valores)
        datos = contrato.aplicar_vista(fase["view"], crudo, {})
        if motivo := contrato.rechazo(datos):
            raise ErrorModelosControl(str(motivo))
        ruta = contrato.elegir(fase["fingerprint"], valores)
        huella = None if ruta is None else contrato.leer_ruta(crudo, ruta)
        if ruta is not None and (not isinstance(huella, str) or not huella):
            detalle = crudo.get("detalle")
            raise ErrorModelosControl(sanear_texto(detalle, LIMITE_RESUMEN) if isinstance(detalle, str) and detalle
                                      else "Brida no preparó la operación: no hay nada que confirmar")
        return Preparado(contrato.con_nombres(operacion, datos), contrato.vista_completa(fase["view"], crudo), crudo, huella,
                         contrato.elegir(fase["action"], valores))

    def ejecutar(self, operacion: Mapping[str, Any], argumentos: Mapping[str, Any],
                 preparado: Preparado | None = None, firma: Mapping[str, Any] | None = None) -> dict:
        """Lanza la orden que declara la operación y devuelve lo que promete su esquema de salida."""
        ejecucion = operacion["execution"]
        valores = contrato.con_predeterminados(operacion["inputSchema"], argumentos)
        contexto = dict(valores)
        if preparado is not None:
            contexto["preparado"] = preparado.crudo
            # A quién corta, tal como lo dijo la preparación: la persona lo ha leído en la tarjeta antes de que se firme.
            permiso = contrato.leer_ruta(preparado.crudo, "confirmacion.interrumpir")
            contexto["confirmacion"] = {"confirmado": True, "huella": preparado.huella,
                                        **({"interrumpir": permiso} if permiso else {}),
                                        **({"firma": dict(firma)} if firma else {})}
        if ejecucion["result"] == "resumen":
            argv = contrato.construir_argv(operacion, ejecucion, valores)
            return self._programa(operacion["orden_cli"][0])._resumen(
                argv, tiempo_max=contrato.elegir(ejecucion["timeout_s"], valores))
        if ejecucion.get("detached"):
            crudo = self._lanzar_suelta(operacion, ejecucion, contexto)
            if crudo is None:
                return {"en_marcha": True}
        else:
            crudo = self._lanzar(operacion, ejecucion, contexto)
        return contrato.con_nombres(operacion, self._resultado(operacion, crudo, valores))

    def filas(self, catalogo: Mapping[str, Any], id_: str) -> list[dict]:
        """Todos los elementos de una consulta con lista, sin páginas: con ellos se resuelve cómo se llama algo."""
        operacion = next(una for una in catalogo["operaciones"] if una["id"] == id_)
        ejecucion, valores = operacion["execution"], contrato.con_predeterminados(operacion["inputSchema"], {})
        crudo = self._lanzar(operacion, ejecucion, valores)
        if error := contrato.error_declarado(crudo):
            raise ErrorModelosControl(error)
        return contrato.con_nombres(operacion, contrato.vista_completa(contrato.elegir(ejecucion["view"], valores), crudo))["elementos"]

    @staticmethod
    def _resultado(operacion: Mapping[str, Any], crudo: dict, valores: Mapping[str, Any]) -> dict:
        """Lo que se enseña de la respuesta: su vista, lo que declara su esquema o un cálculo propio."""
        ejecucion = operacion["execution"]
        propio = RESULTADOS.get(operacion["id"])
        if propio is not None:
            return propio(crudo, valores)
        if ejecucion["result"] in ("vista", "texto"):
            if error := contrato.error_declarado(crudo):
                raise ErrorModelosControl(error)
            vista = contrato.aplicar_vista(contrato.elegir(ejecucion["view"], valores), crudo, valores)
            if "desde" not in operacion["inputSchema"]["properties"]:
                vista.pop("siguiente", None)   # una acción no se repite para leer otra página
            return vista
        esquema = operacion["outputSchema"]["properties"]["datos"]
        error = crudo.get("error")
        if error and "properties" in esquema:
            mensaje = error.get("mensaje") if isinstance(error, dict) else None
            if "error" not in esquema["properties"]:
                raise ErrorModelosControl(sanear_texto(mensaje or "la operación falló", LIMITE_RESUMEN))
            crudo = {**crudo, "error": mensaje}
        return contrato.proyectar(esquema, crudo)

    def _lanzar(self, operacion: Mapping[str, Any], fase: Mapping[str, Any], valores: Mapping[str, Any], *,
                con_error: bool = False) -> dict:
        """Una fase de la orden. Una lista se sirve en `lista`, y una orden de texto, en `lineas`.

        Con `con_error`, un error que el backend declara en su JSON se devuelve en vez de lanzarse."""
        programa = self._programa(operacion["orden_cli"][0])
        argv = contrato.construir_argv(operacion, fase, valores)
        plazo, datos = contrato.elegir(fase["timeout_s"], valores), contrato.rellenar(fase["stdin"], valores)
        if fase.get("result") == "texto":
            return {"lineas": programa._texto(argv, tiempo_max=plazo, datos=datos).splitlines()}
        return programa._json(argv, tiempo_max=plazo, datos=datos, con_lista=fase.get("result") != "json",
                              con_error=con_error)

    def _lanzar_suelta(self, operacion: Mapping[str, Any], fase: Mapping[str, Any],
                       valores: Mapping[str, Any]) -> dict | None:
        """Una orden que puede durar más que la conversación: pasado el plazo sigue sola y no hay respuesta."""
        programa = self._programa(operacion["orden_cli"][0])
        plazo = contrato.elegir(fase["timeout_s"], valores)
        # Con un archivo, y no una tubería, la orden sigue escribiendo aunque este servidor se cierre.
        with tempfile.TemporaryFile() as salida:
            proceso = programa._abrir(contrato.construir_argv(operacion, fase, valores),
                                      contrato.rellenar(fase["stdin"], valores), salida, start_new_session=True)
            try:
                codigo = proceso.wait(plazo if self._tope is None else min(plazo, self._tope))
            except subprocess.TimeoutExpired:
                threading.Thread(target=proceso.wait, daemon=True).start()
                return None
            salida.seek(0)
            texto = salida.read(self._limite + 1)
        if len(texto) > self._limite:
            raise ErrorModelosControl(f"la respuesta de {programa._nombre} supera el límite")
        return programa._leer_json(programa._comprobado(codigo, texto.decode("utf-8", errors="replace")))

    def _programa(self, nombre: str) -> "ModelosControl":
        """El backend trae otras órdenes junto a modelos-control; el catálogo las nombra sin ruta."""
        if nombre == "modelos-control":
            return self
        return ModelosControl(str(Path(self._binario).parent / nombre), tiempo_max=self._tope,
                              limite_salida=self._limite, entorno_padre=self._entorno_padre, al_leer=self._al_leer)

    def _resumen(self, argumentos: list[str], *, tiempo_max: float) -> dict:
        """La última línea útil de una orden que responde con texto."""
        lineas = [linea for linea in self._texto(argumentos, tiempo_max=tiempo_max).splitlines()
                  if linea.strip()]
        return {"resumen": sanear_texto(lineas[-1] if lineas else "sin respuesta", LIMITE_RESUMEN)}

    def _json(self, argumentos: list[str], *, tiempo_max: float = TIEMPO_MAX_S,
              datos: Mapping[str, Any] | None = None, con_lista: bool = False, con_error: bool = False) -> dict:
        codigo, texto = self._leer_acotado(self._abrir(argumentos, datos, subprocess.PIPE), tiempo_max=tiempo_max)
        if not con_error or _error_en_json(texto) is None:
            texto = self._comprobado(codigo, texto)
        return self._leer_json(texto, con_lista=con_lista)

    def _leer_json(self, texto: str, *, con_lista: bool = False) -> dict:
        try:
            crudo = json.loads(texto)
        except ValueError as fallo:
            raise ErrorModelosControl("modelos-control no devolvió JSON válido") from fallo
        self._al_leer(crudo)
        if con_lista and isinstance(crudo, list):
            return {"lista": crudo}
        if not isinstance(crudo, dict):
            raise ErrorModelosControl("modelos-control devolvió una estructura inesperada")
        return crudo

    def _texto(self, argumentos: list[str], *, tiempo_max: float = TIEMPO_MAX_S,
               datos: Mapping[str, Any] | None = None) -> str:
        proceso = self._abrir(argumentos, datos, subprocess.PIPE)
        texto = self._comprobado(*self._leer_acotado(proceso, tiempo_max=tiempo_max))
        self._al_leer(texto)
        return texto

    @property
    def _nombre(self) -> str:
        return os.path.basename(self._binario)

    def _abrir(self, argumentos: list[str], datos: Mapping[str, Any] | None, salida: Any,
               *, start_new_session: bool = False) -> subprocess.Popen:
        """Lanza la orden sin shell y le entrega `datos` por la entrada estándar."""
        try:
            proceso = subprocess.Popen(
                [self._binario, *argumentos],
                stdin=subprocess.PIPE if datos is not None else subprocess.DEVNULL,
                stdout=salida, stderr=subprocess.STDOUT, start_new_session=start_new_session,
                env=entorno_limpio(self._entorno_padre), close_fds=True)
        except OSError as fallo:
            raise ErrorModelosControl("no se pudo ejecutar modelos-control") from fallo
        if datos is not None:
            try:
                proceso.stdin.write(json.dumps(dict(datos)).encode("utf-8"))
                proceso.stdin.close()
            except (OSError, ValueError):
                pass
        return proceso

    def _leer_acotado(self, proceso: subprocess.Popen, *, tiempo_max: float) -> tuple[int, str]:
        salida = bytearray()

        def leer(flujo: IO[bytes]) -> None:
            while len(salida) <= self._limite:
                trozo = flujo.read(4096)
                if not trozo:
                    return
                salida.extend(trozo)

        lector = threading.Thread(target=leer, args=(proceso.stdout,), daemon=True)
        lector.start()
        lector.join(tiempo_max if self._tope is None else min(tiempo_max, self._tope))
        expirada = lector.is_alive()
        excedida = len(salida) > self._limite
        if expirada or excedida:
            proceso.kill()
            lector.join(1)
        codigo = proceso.wait()
        if not lector.is_alive():
            proceso.stdout.close()
        if excedida:
            raise ErrorModelosControl(f"la respuesta de {self._nombre} supera el límite")
        if expirada:
            raise ErrorModelosControl(f"{self._nombre} tardó demasiado")
        return codigo, bytes(salida).decode("utf-8", errors="replace")

    def _comprobado(self, codigo: int, texto: str) -> str:
        if codigo != 0:
            if error := _error_en_json(texto):
                raise ErrorModelosControl(error)
            raise ErrorModelosControl(f"{self._nombre} terminó con código {codigo}: "
                                      + str(redactar(_causa(texto))))
        return texto


def _error_en_json(texto: str) -> str | None:
    """El motivo que da el backend cuando termina con error pero responde con su JSON de siempre."""
    try:
        crudo = json.loads(texto)
    except ValueError:
        return None
    return contrato.error_declarado(crudo) if isinstance(crudo, dict) else None


def _modelo_mantener(crudo: dict, valores: Mapping[str, Any]) -> dict:
    """Solo se da por hecho si el backend confirma el valor pedido."""
    error = crudo.get("error") or {}
    if error:
        raise ErrorModelosControl(sanear_texto(error.get("mensaje") or "no se pudo cambiar la retención", 200))
    retencion = crudo.get("retencion")
    if not isinstance(retencion, dict) or retencion.get("mantener") is not valores["mantener"]:
        raise ErrorModelosControl("retencion no confirmó el valor solicitado")
    return {"modelo": sanear_texto(crudo.get("modelo") or valores["modelo"], 64),
            "mantener": valores["mantener"]}


def _licencia_preparar(crudo: dict, valores: Mapping[str, Any]) -> dict:
    """El destino es el que resuelve el backend, sin parámetros que pudieran llevar un token."""
    error = crudo.get("error") or {}
    if error:
        raise ErrorModelosControl(sanear_texto(error.get("mensaje") or "destino no admitido", 160))
    url = crudo.get("url")
    if not isinstance(url, str) or "?" in url or "#" in url:
        raise ErrorModelosControl("el backend no devolvió un destino canónico")
    return {"proveedor": valores["proveedor"], "recurso": sanear_texto(crudo.get("recurso"), 200), "url": url}


def _reparar_rutas(crudo: dict, _valores: Mapping[str, Any]) -> dict:
    error = crudo.get("error") or {}
    return {
        "estado": sanear_texto(crudo.get("estado"), LIMITE_CAMPO),
        "modo": sanear_texto(crudo.get("modo"), LIMITE_CAMPO),
        "muertas": len(crudo.get("muertas") or []),
        "reparadas": len(crudo.get("reparado") or []),
        "pendientes": len(crudo.get("pendientes") or []),
        "error": sanear_texto(error.get("mensaje") or "", LIMITE_RESUMEN),
    }


def _entrenamiento_lora(crudo: dict, _valores: Mapping[str, Any]) -> dict:
    """Aplana la base de cada receta y resume la medición, que el backend anida."""
    def seccion(origen: Mapping[str, Any], nombre: str) -> dict:
        return origen[nombre] if isinstance(origen.get(nombre), dict) else {}

    def filas(nombre: str, maximo: int) -> list[dict]:
        return [fila for fila in (crudo.get(nombre) or [])[:maximo] if isinstance(fila, dict)]

    recetas = []
    for receta in filas("recetas", MAX_RECETAS):
        base = seccion(receta, "base")
        recetas.append({
            "id": sanear_texto(receta.get("id"), LIMITE_CAMPO),
            "nombre": sanear_texto(receta.get("nombre"), LIMITE_RESUMEN),
            "base_repo": sanear_texto(base.get("repo"), LIMITE_RESUMEN),
            "base_gated": bool(base.get("gated")),
            "base_licencia": sanear_texto(base.get("licencia") or "", LIMITE_CAMPO),
            "base_bytes_aprox": valor_saneado(base.get("bytes_aprox"), LIMITE_CAMPO),
        })
    runtime, espacio, memoria = (seccion(crudo, nombre) for nombre in ("runtime", "espacio", "memoria"))
    return {
        "recetas": recetas,
        "runtime": {"instalado": bool(runtime.get("instalado")),
                    "entrenador": bool(runtime.get("entrenador")),
                    "motivo": sanear_texto(runtime.get("motivo") or "", LIMITE_RESUMEN)},
        "espacio": {"suficiente": bool(espacio.get("suficiente")),
                    "necesario_bytes": valor_saneado(espacio.get("necesario_bytes"), LIMITE_CAMPO)},
        "memoria": {"estado": sanear_texto(memoria.get("estado") or "sin_dato", LIMITE_CAMPO),
                    "medido": bool(seccion(memoria, "medicion"))},
        "trabajos": [{"id": sanear_texto(trabajo.get("id"), LIMITE_CAMPO),
                      "estado": sanear_texto(trabajo.get("estado"), LIMITE_CAMPO),
                      "motivo": sanear_texto(trabajo.get("motivo") or "", LIMITE_RESUMEN)}
                     for trabajo in filas("trabajos", MAX_TRABAJOS)],
        "adaptadores": [{"id": sanear_texto(adaptador.get("id"), LIMITE_RESUMEN),
                         "nombre": sanear_texto(adaptador.get("nombre"), LIMITE_RESUMEN),
                         "licencia": sanear_texto(adaptador.get("licencia") or "", LIMITE_CAMPO)}
                        for adaptador in filas("adaptadores", MAX_ADAPTADORES)],
        "error": sanear_texto(seccion(crudo, "error").get("mensaje") or "", LIMITE_RESUMEN),
    }


# Las respuestas que no son un recorte de lo que devuelve el backend, sino un cálculo sobre ello.
RESULTADOS: Mapping[str, Callable[[dict, Mapping[str, Any]], dict]] = {
    "entrenamiento_lora": _entrenamiento_lora,
    "modelo_mantener": _modelo_mantener,
    "licencia_preparar": _licencia_preparar,
    "reparar_rutas": _reparar_rutas,
}
