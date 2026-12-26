"""Contrato tipado de primer y último fotograma (FLF2V).

Este módulo es deliberadamente autónomo: no descarga nada, no lanza motores y no toca el
catálogo. Valida la petición de vídeo FLF2V y la plantilla antes de que `generar` congele la
receta:

- dos entradas de imagen obligatorias, con roles `imagen` (primer fotograma) e
  `imagen_final` (último fotograma), y las mismas dimensiones;
- `fps` tomado de la plantilla (nunca del usuario) y coherente con el nodo `CreateVideo`;
- el grafo usa el nodo oficial de cada flujo: `MiniMaxH3ImageToVideo` con `first_frame` y
  `last_frame` (variante `.fl2va`), o `WanFirstLastFrameToVideo` con `start_image` y
  `end_image`;
- parámetros compatibles con la plantilla (resolución, fotogramas y `pasos_alto < pasos`);
- el modelo es de una familia que soporta FLF2V y, de la variante `fl2va`.

Fuentes primarias consultadas:
- Comfy Hub, «Wan 2.2 14B First-Last Frame to Video» (flujo oficial con
  `WanFirstLastFrameToVideo`, `start_image`/`end_image`, 16 fps).
- ComfyUI, `comfy_extras/nodes_minimax_h3.py`, donde `MiniMaxH3ImageToVideo` declara
  `first_frame` y `last_frame` opcionales.
"""

from __future__ import annotations

from .util import dimensiones_imagen


MODO = "flf2vid"
ROL_INICIAL = "imagen"
ROL_FINAL = "imagen_final"
ROLES = (ROL_INICIAL, ROL_FINAL)
FPS_MIN = 1.0
FPS_MAX = 120.0
FAMILIAS = frozenset({"h3", "wan22_i2v_alto"})


class ErrorFLF2V(ValueError):
    """Error tipado del contrato FLF2V; `codigo` coincide con los códigos de `generar`."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje


class Fotograma:
    """Fotograma ya medido: rol, ruta y píxeles de ancho × alto."""

    __slots__ = ("rol", "ruta", "ancho", "alto")

    def __init__(self, rol: str, ruta: str, ancho: int, alto: int):
        self.rol = rol
        self.ruta = ruta
        self.ancho = int(ancho)
        self.alto = int(alto)

    def __eq__(self, otro):
        return isinstance(otro, Fotograma) and (self.rol, self.ruta, self.ancho, self.alto) == (
            otro.rol,
            otro.ruta,
            otro.ancho,
            otro.alto,
        )

    def __repr__(self):
        return f"Fotograma({self.rol!r}, {self.ancho}x{self.alto})"


class ContratoFLF2V:
    """Contrato congelado de una petición FLF2V válida."""

    __slots__ = ("plantilla", "version", "fps", "ancho", "alto", "fotogramas", "inicial", "final")

    def __init__(
        self,
        plantilla: str,
        version: int,
        fps: float,
        ancho: int,
        alto: int,
        fotogramas: int,
        inicial: Fotograma,
        final: Fotograma,
    ):
        self.plantilla = plantilla
        self.version = int(version)
        self.fps = float(fps)
        self.ancho = int(ancho)
        self.alto = int(alto)
        self.fotogramas = int(fotogramas)
        self.inicial = inicial
        self.final = final

    def __repr__(self):
        return (
            f"ContratoFLF2V({self.plantilla}@v{self.version}, {self.fps:g} fps, "
            f"{self.ancho}x{self.alto}, {self.inicial} -> {self.final})"
        )


def _entero_positivo(valor) -> bool:
    return isinstance(valor, int) and not isinstance(valor, bool) and valor > 0


def _numero_positivo(valor) -> bool:
    return isinstance(valor, (int, float)) and not isinstance(valor, bool) and float(valor) > 0


def dimensiones(ruta: str) -> tuple[int, int] | None:
    """Alias del lector único de `util`; conserva PNG, GIF, WebP y JPEG con APP grandes."""
    return dimensiones_imagen(ruta)


def _fotograma(entrada, rol: str) -> Fotograma:
    if not isinstance(entrada, dict):
        raise ErrorFLF2V("entrada", f"{rol}: falta la entrada de imagen")
    if entrada.get("rol") != rol:
        raise ErrorFLF2V("entrada", f"se esperaba el rol {rol}")
    ruta = entrada.get("ruta")
    if not isinstance(ruta, str) or not ruta.strip():
        raise ErrorFLF2V("entrada", f"{rol}: falta la ruta de la imagen")
    mime = entrada.get("mime")
    if mime is not None and not str(mime).startswith("image/"):
        raise ErrorFLF2V("entrada", f"{rol}: se esperaba una imagen y llegó {mime}")
    ancho, alto = entrada.get("ancho"), entrada.get("alto")
    if not (_entero_positivo(ancho) and _entero_positivo(alto)):
        medidas = dimensiones(ruta)
        if not medidas:
            raise ErrorFLF2V("entrada", f"{rol}: no se pudieron leer las dimensiones de la imagen")
        ancho, alto = medidas
    return Fotograma(rol, ruta, ancho, alto)


def _fps(plantilla: dict) -> float:
    valor = plantilla.get("fps")
    if not _numero_positivo(valor):
        raise ErrorFLF2V("plantilla", "la plantilla FLF2V debe declarar fps mayor que 0")
    fps = float(valor)
    if not FPS_MIN <= fps <= FPS_MAX:
        raise ErrorFLF2V("plantilla", f"fps fuera de rango: {fps:g} (entre {FPS_MIN:g} y {FPS_MAX:g})")
    videos = [
        n
        for n in (plantilla.get("grafo") or {}).values()
        if isinstance(n, dict) and n.get("class_type") == "CreateVideo"
    ]
    if not videos:
        raise ErrorFLF2V("plantilla", "el grafo FLF2V no declara el nodo CreateVideo")
    for nodo in videos:
        suyo = (nodo.get("inputs") or {}).get("fps")
        if not _numero_positivo(suyo) or abs(float(suyo) - fps) > 1e-9:
            raise ErrorFLF2V("plantilla", f"fps de CreateVideo ({suyo!r}) distinto del de la plantilla ({fps:g})")
    return fps


def _regla_entero(nombre: str, valor, regla, defecto=None):
    if regla is None:
        raise ErrorFLF2V("plantilla", f"la plantilla FLF2V no declara el parámetro {nombre}")
    if valor is None:
        valor = defecto
    if not isinstance(valor, int) or isinstance(valor, bool):
        raise ErrorFLF2V("entrada", f"{nombre}: un entero")
    if not regla["min"] <= valor <= regla["max"]:
        raise ErrorFLF2V("entrada", f"{nombre}: entre {regla['min']} y {regla['max']}")
    multiplo = int(regla.get("multiplo") or 1)
    if valor % multiplo:
        raise ErrorFLF2V("entrada", f"{nombre}: múltiplo de {multiplo}")
    base, paso = regla.get("rejilla") or (0, 1)
    if (valor - base) % paso:
        raise ErrorFLF2V("entrada", f"{nombre}: de la forma {paso}k+{base}")
    return valor


def _parametros(datos: dict, plantilla: dict) -> dict:
    dados = datos.get("parametros") or {}
    if not isinstance(dados, dict):
        raise ErrorFLF2V("entrada", "parametros debe ser un objeto")
    if "fps" in dados:
        raise ErrorFLF2V("entrada", "fps lo fija la plantilla; no se admite en parametros")
    reglas = plantilla.get("parametros") or {}
    ancho = _regla_entero("ancho", dados.get("ancho"), reglas.get("ancho"), (reglas.get("ancho") or {}).get("defecto"))
    alto = _regla_entero("alto", dados.get("alto"), reglas.get("alto"), (reglas.get("alto") or {}).get("defecto"))
    fotogramas = _regla_entero(
        "fotogramas", dados.get("fotogramas"), reglas.get("fotogramas"), (reglas.get("fotogramas") or {}).get("defecto")
    )
    pasos = dados.get("pasos", (reglas.get("pasos") or {}).get("defecto"))
    pasos_alto = dados.get("pasos_alto", (reglas.get("pasos_alto") or {}).get("defecto"))
    if pasos is not None and pasos_alto is not None:
        if (
            not isinstance(pasos, int)
            or isinstance(pasos, bool)
            or not isinstance(pasos_alto, int)
            or isinstance(pasos_alto, bool)
        ):
            raise ErrorFLF2V("entrada", "pasos y pasos_alto deben ser enteros")
        if pasos_alto >= pasos:
            raise ErrorFLF2V("entrada", "pasos_alto tiene que ser menor que pasos")
    return {"ancho": ancho, "alto": alto, "fotogramas": fotogramas}


def _nodo_de(plantilla: dict, clase: str):
    return next(
        (n for n in (plantilla.get("grafo") or {}).values() if isinstance(n, dict) and n.get("class_type") == clase),
        None,
    )


def _imagen_de(plantilla: dict, referencia) -> str | None:
    if not isinstance(referencia, (list, tuple)) or len(referencia) != 2:
        return None
    nodo = (plantilla.get("grafo") or {}).get(str(referencia[0]))
    if not isinstance(nodo, dict) or nodo.get("class_type") != "LoadImage":
        return None
    return (nodo.get("inputs") or {}).get("image")


def _validar_grafo(plantilla: dict) -> None:
    h3 = _nodo_de(plantilla, "MiniMaxH3ImageToVideo")
    wan = _nodo_de(plantilla, "WanFirstLastFrameToVideo")
    if h3 is None and wan is None:
        raise ErrorFLF2V("plantilla", "el grafo FLF2V no usa un nodo de primer y último fotograma")
    if h3 is not None and wan is not None:
        raise ErrorFLF2V("plantilla", "el grafo FLF2V mezcla dos nodos de primer y último fotograma")
    nodo = h3 or wan
    inicial, final = ("first_frame", "last_frame") if h3 is not None else ("start_image", "end_image")
    entradas = nodo.get("inputs") or {}
    if _imagen_de(plantilla, entradas.get(inicial)) != "$imagen":
        raise ErrorFLF2V("plantilla", f"el nodo FLF2V no conecta {inicial} con $imagen")
    if _imagen_de(plantilla, entradas.get(final)) != "$imagen_final":
        raise ErrorFLF2V("plantilla", f"el nodo FLF2V no conecta {final} con $imagen_final")


def _modelo(plantilla: dict, recurso) -> None:
    if not isinstance(recurso, dict):
        raise ErrorFLF2V("modelo", "FLF2V necesita un modelo instalado")
    familia = recurso.get("familia")
    familias = list(plantilla.get("familias") or [])
    if familia not in familias:
        raise ErrorFLF2V("modelo", f"el modelo es de {familia or 'una familia desconocida'}; "
                                   f"la plantilla FLF2V es para {', '.join(familias)}")
    if familia not in FAMILIAS:
        raise ErrorFLF2V("modelo", f"la familia {familia} no soporta FLF2V")
    if familia == "h3":
        texto = f"{recurso.get('id') or ''} {recurso.get('base') or ''}".lower()
        if "fl2va" not in texto:
            raise ErrorFLF2V("modelo", "H3 FLF2V exige la variante fl2va (primer y último fotograma)")


def validar_entradas(datos: dict, plantilla: dict, entradas) -> ContratoFLF2V | None:
    """Valida fotogramas, `fps`, grafo y parámetros; `None` si la plantilla no es FLF2V.

    `entradas` ya vienen de `generar._entradas` (rutas confinadas, tipo real y enlaces
    comprobados). No toca el modelo ni el disco del modelo: se llama antes de enlazarlo.
    """
    if not isinstance(plantilla, dict) or plantilla.get("modo") != MODO:
        return None
    fps = _fps(plantilla)
    if list(plantilla.get("entradas_requeridas") or []) != list(ROLES):
        raise ErrorFLF2V("plantilla", f"FLF2V exige entradas_requeridas {list(ROLES)}")
    _validar_grafo(plantilla)
    if not isinstance(entradas, (list, tuple)):
        raise ErrorFLF2V("entrada", "entradas debe ser una lista")
    por_rol = {}
    for entrada in entradas:
        rol = entrada.get("rol") if isinstance(entrada, dict) else None
        if rol not in ROLES:
            raise ErrorFLF2V("entrada", f"rol no válido para FLF2V: {rol!r} (solo {ROL_INICIAL} y {ROL_FINAL})")
        if rol in por_rol:
            raise ErrorFLF2V("entrada", f"el fotograma {rol} está repetido")
        por_rol[rol] = _fotograma(entrada, rol)
    faltan = [rol for rol in ROLES if rol not in por_rol]
    if faltan:
        raise ErrorFLF2V("entrada", "FLF2V necesita dos fotogramas; falta " + ", ".join(faltan))
    inicial, final = por_rol[ROL_INICIAL], por_rol[ROL_FINAL]
    if (inicial.ancho, inicial.alto) != (final.ancho, final.alto):
        raise ErrorFLF2V(
            "entrada",
            f"los dos fotogramas deben medir lo mismo: inicial {inicial.ancho}×{inicial.alto}, "
            f"final {final.ancho}×{final.alto}",
        )
    parametros = _parametros(datos, plantilla)
    return ContratoFLF2V(
        plantilla.get("id"),
        plantilla.get("version"),
        fps,
        parametros["ancho"],
        parametros["alto"],
        parametros["fotogramas"],
        inicial,
        final,
    )


def validar_modelo(plantilla: dict, recurso) -> None:
    """Comprueba que el modelo es de una familia con FLF2V y, de la variante fl2va."""
    if not isinstance(plantilla, dict) or plantilla.get("modo") != MODO:
        return
    _modelo(plantilla, recurso)


def validar(datos: dict, plantilla: dict, entradas, recurso=None) -> ContratoFLF2V | None:
    """Comprobación completa para consumidores externos: entradas primero y modelo después.

    En `generar.validar` se llama por separado para rechazar antes de enlazar el peso y
    calcular su sha256. `None` si la plantilla no es FLF2V.
    """
    contrato = validar_entradas(datos, plantilla, entradas)
    if contrato is not None:
        validar_modelo(plantilla, recurso)
    return contrato
