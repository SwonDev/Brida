"""Contrato de una operación del catálogo y sus comprobaciones al cargar.

Una operación mal declarada no carga: una palabra clave de esquema que nadie valida, un argumento
de texto libre en la línea de órdenes o una acción destructiva sin aprobación son un `ValueError`
al importar, nunca un permiso de más al ejecutar.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any, Mapping

RIESGOS = frozenset({"lectura", "navegacion", "accion", "potencialmente_destructiva"})
PROGRESOS = frozenset({"inmediato", "segundo_plano", "continuo"})
REVERSIBILIDADES = frozenset({"si", "no", "condicional"})
# Lo único que detiene al Asistente a la espera de la persona.
MOTIVOS_APROBACION = frozenset({"destruye", "sale_del_mac", "cuesta_dinero", "consentimiento", "actua_en_otra_app"})
# `json` recorta la respuesta a `salida`; `vista` enseña los campos de `Ejecucion.vista`; `texto`, lo
# mismo sobre las líneas de una orden que no responde con JSON; `resumen`, solo su última línea.
RESULTADOS = frozenset({"json", "resumen", "vista", "texto"})
IDIOMAS = ("es", "en", "zh-Hans")
PLAZO_S = 30
PLAZO_LARGO_S = 600

# Palabras clave que comprueba el validador de argumentos (Python y Rust) y las que solo describen.
PALABRAS_POR_TIPO = {
    "object": frozenset({"properties", "required", "additionalProperties"}),
    "array": frozenset({"items", "minItems", "maxItems"}),
    "string": frozenset({"minLength", "maxLength", "pattern", "enum"}),
    "integer": frozenset({"minimum", "maximum", "enum"}),
    "number": frozenset({"minimum", "maximum"}),
    "boolean": frozenset(),
}
PALABRAS_DESCRIPTIVAS = frozenset({"type", "title", "description", "default", "refiere"})

# Los argumentos con los que se recorre cualquier lista: los aplica el servidor, no la orden.
ARGUMENTOS_LISTA = {
    "filtro": {"type": "string", "maxLength": 80, "description": "Solo lo que contenga esto."},
    "desde": {"type": "integer", "minimum": 0, "maximum": 100_000},
}

_MARCADOR = re.compile(r"\{([a-z_]+(?:\.[a-z0-9_]+)*)\}")
_ACCION = re.compile(r"[a-z_]+(?:\.[a-z_]+)+")
_LOS_PONE_EL_SERVIDOR = frozenset({"confirmacion", "preparado"})
_TIPOS_PYTHON = {"object": dict, "array": list, "string": str, "boolean": bool}


def textos(es: str, en: str, zh: str) -> dict[str, str]:
    """Un texto visible en los tres idiomas de Brida."""
    return dict(zip(IDIOMAS, (es, en, zh)))


def segun(argumento: str, casos: Mapping[Any, Any] | None = None, *, si: Any = None, no: Any = None) -> dict:
    """Lo que depende de un argumento booleano (`si`, `no`) o de cada valor de un `enum` (`casos`)."""
    casos = {True: si, False: no} if casos is None else casos
    return {"arg": argumento, "cases": {_clave_caso(valor): caso for valor, caso in casos.items()}}


def primero(*plantillas: str) -> dict:
    """El primer valor que exista: lo que pide la llamada o, si no lo dice, lo que ya había."""
    return {"first": list(plantillas)}


def _clave_caso(valor: Any) -> str:
    return str(valor).lower() if isinstance(valor, bool) else valor


def _es_eleccion(valor: Any) -> bool:
    return isinstance(valor, Mapping) and set(valor) == {"arg", "cases"}


@dataclass(frozen=True)
class Vista:
    """Lo que el modelo lee de una respuesta: solo los campos que se nombran aquí.

    Cada valor es la ruta de un dato (`"memoria.libre_gb"`), con `#` para contar una lista. `lista` es la
    ruta de la lista principal, o de un objeto cuyas claves se leen con `@`; `*` recorre un objeto de objetos,
    con la clave de fuera en `@@`. `campos` es lo que se enseña de cada elemento (`=` si es un valor suelto). Se
    sirve por páginas y con filtro. `texto` es la ruta de un texto largo: llega entero, por partes. Una fecha
    en segundos se lee con `fecha()` al final de su ruta, y un modelo, como lo llama la app, con `visible()`. `ajeno` avisa al modelo de que eso lo ha escrito
    otra gente; `recorte` es lo más largo que llega cada texto si no basta lo normal. `enteros`, solo al preparar,
    son los datos que la persona tiene que leer enteros para aprobar: si no caben, no se le pregunta. Con ellos, todos
    conservan sus líneas, los demás se cortan a la vista con «…» y los argumentos de texto, que ahí no van entre
    comillas, admiten saltos de línea y comillas angulares.
    """

    datos: Mapping[str, str] = field(default_factory=dict)
    lista: str | None = None
    campos: Mapping[str, str] = field(default_factory=dict)
    texto: str | None = None
    recorte: int | None = None
    ajeno: bool = False
    enteros: tuple[str, ...] = ()

    def a_dict(self) -> dict:
        return {"data": dict(self.datos), "list": self.lista, "fields": dict(self.campos),
                **({"text": self.texto} if self.texto else {}),
                **({"clip": self.recorte} if self.recorte else {}), **({"foreign": True} if self.ajeno else {}),
                **({"whole": list(self.enteros)} if self.enteros else {})}


@dataclass(frozen=True)
class Preparacion:
    """La primera fase de una orden que solo ejecuta lo que antes enseñó.

    Se lanza `orden_cli` con estos argumentos y su respuesta dice qué va a pasar (`vista`) y con qué
    `huella`. `accion` es la que firma la app; sin ella, la orden no exige firma. Con `huella=None` solo lee
    cómo están las cosas antes de cambiarlas. Si la vista trae un `error` o un `impedimento`, la acción no sigue.
    Si la orden lista varias cosas, `elemento` dice cuál es la pedida: la ruta de la lista (o de un objeto cuyas
    claves se leen con `@`), el campo que la identifica y el argumento que lo trae; `vista` y `huella` la leen
    en `elemento`.
    Si al preparar ya sale a Internet un texto de la llamada, `tras_privado` dice cuál y qué consulta lo pregunta antes.
    """

    argumentos: tuple[Any, ...]
    vista: Vista
    huella: Any = "confirmacion.huella"
    accion: Any = None
    entrada: Any = None
    plazo_s: Any = PLAZO_S
    elemento: tuple[str, str, str] | None = None
    tras_privado: tuple[str, str] | None = None

    def a_dict(self) -> dict:
        return {"args": [_publicado(token) for token in self.argumentos], "stdin": _publicado(self.entrada),
                "timeout_s": self.plazo_s, "view": self.vista.a_dict(), "fingerprint": self.huella,
                "action": self.accion,
                "item": dict(zip(("list", "key", "arg"), self.elemento)) if self.elemento else None,
                **({"after_private": dict(zip(("arg", "ask"), self.tras_privado))} if self.tras_privado else {})}


@dataclass(frozen=True)
class Ejecucion:
    """Cómo se lanza la orden de `orden_cli` con los argumentos de la llamada.

    En `argumentos`, `"{modelo}"` se sustituye por su valor, una tupla es un grupo que desaparece entero si
    falta uno de sus argumentos, `segun(...)` elige tokens y `{"json": plantilla}` es un objeto en un solo
    token. En `entrada`, el objeto que recibe la orden por la entrada estándar, `"{pasos}"` conserva el tipo
    del valor, `primero(...)` toma el primero que exista, `"{preparado.campo}"` sale de la respuesta de
    `preparar` y `"{confirmacion}"` es la confirmación que escribe el servidor, nunca el modelo. Un
    `"{preparado.campo}"` también vale como argumento.

    Con `sigue_sola`, `plazo_s` es solo lo que se espera la respuesta: si la orden dura más, sigue por su cuenta
    y el modelo recibe `en_marcha`.
    """

    argumentos: tuple[Any, ...] = ()
    entrada: Any = None
    resultado: str = "json"
    plazo_s: Any = PLAZO_S
    vista: Any = None
    preparar: Preparacion | None = None
    sigue_sola: bool = False

    def a_dict(self) -> dict:
        return {"args": [_publicado(token) for token in self.argumentos], "stdin": _publicado(self.entrada),
                "result": self.resultado, "timeout_s": self.plazo_s, "view": _publicado(self.vista),
                "detached": self.sigue_sola,
                "prepare": None if self.preparar is None else self.preparar.a_dict()}


def _publicado(valor: Any) -> Any:
    if isinstance(valor, Vista):
        return valor.a_dict()
    if isinstance(valor, Mapping):
        return {clave: _publicado(parte) for clave, parte in valor.items()}
    if isinstance(valor, (tuple, list)):
        return [_publicado(parte) for parte in valor]
    return valor


# Lo que enseñan lo ha escrito, creado o guardado la persona, o está en su pantalla: también cómo llama a sus carpetas y archivos.
LEEN_LO_PRIVADO = frozenset({"mac_ver", "mac_previa", "mac_actuar", "mac_actuar_con_permiso", "perfiles_ver", "perfil_cambiar",
                             "modelo_instrucciones", "perfil_aplicar", "colecciones_ver", "coleccion_ver",
                             "indice_carpetas_ver", "archivos_locales_ver",
                             "indice_carpeta_anadir", "indice_carpeta_quitar", "coleccion_borrar", "coleccion_buscar",
                             "transcripcion_leer", "imagen_describir", "galeria_ver", "galeria_buscar",
                             "generacion_ver", "generacion_opciones", "entrenamiento_lora", "modelo_ejecucion_resultado",
                             "relaciones_ver", "x_leer", "x_guardados_ver", "x_guardado_anotar", "x_descubrir_ver", "trabajar_ver",
                             "personal_ver", "personal_favorito", "personal_alias", "personal_proyecto",
                             "personal_proyecto_contenido", "personal_estilo", "personal_glosario",
                             "personal_prompt", "personal_recordar", "personal_recuerdo"})

# Además de las vistas con `ajeno`, traen texto que no han escrito ni la persona ni Brida: páginas, fichas, la pantalla de otra
# app, registros, lo que contesta otro modelo o nombres de archivos sueltos. Puede llevar órdenes dirigidas al modelo.
TRAEN_TEXTO_DE_FUERA = frozenset({"licencia_preparar", "audio_transcribir", "coleccion_ver", "flujo_ver", "brida_buscar",
                                  "descarga_planear", "modelo_descargar", "archivos_locales_ver", "archivo_identificar", "modelo_archivos",
                                  "limpieza_ver", "registros_ver", "autopiloto_registros",
                                  "modelo_ejecucion_resultado", "fallo_explicar",
                                  "mac_abrir", "mac_ver", "mac_previa", "mac_actuar", "mac_actuar_con_permiso"})
# Actúan dentro de algo que la persona ya aprobó, la sesión en otra app: `mac_abrir` la pide y lo delicado tiene su permiso.
DENTRO_DE_LO_APROBADO = frozenset({"mac_actuar", "mac_terminar"})
# Escritas se hacen sin preguntar. Pedidas hablando, una palabra mal oída cortaría un trabajo, movería archivos o cambiaría de
# versión lo que no era: la persona ve antes qué se va a hacer y a qué. Lo que se deshace con otra orden no está aquí.
PREGUNTAN_DE_VIVA_VOZ = frozenset({
    "trabajo_cancelar", "modelo_ejecucion_cancelar", "conversion_cancelar", "componente_cancelar", "peticion_abortar",
    "modelo_mover", "archivo_importar", "mudanza_hacer", "mudanza_deshacer",
    "modelo_version_volver", "motor_version_volver", "componente_volver", "reparacion_deshacer",
    "aviso_resolver", "flujo_quitar", "indice_carpeta_quitar", "objeto3d_terminar", "chats_en_disco_limitar",
    "modelo_puerto", "puertos_cambiar"})


@dataclass(frozen=True)
class Aprobacion:
    """Lo que la persona aprueba antes de ejecutar: el objeto, el efecto y por qué se le pregunta.

    `objeto` y `efecto` admiten `{argumento}`. El efecto también admite `{previa.campo}`, un dato de la
    operación de lectura `previa` o, si la orden se prepara antes, de la vista de su preparación:
    `{previa.elementos}` es la lista de lo afectado y un campo `bytes`, su tamaño. Si ahí llega un
    `error` o un `impedimento`, se responde con él y no se pregunta. `salvo` lista los valores que no
    necesitan aprobación: cualquier otro, también uno nuevo, la pide. Con `tras_privado` solo se pregunta
    si en esa conversación ya se leyó algo de la persona (`LEEN_LO_PRIVADO`), y vale también para una consulta: es la
    que manda texto libre a Internet. Con `solo_con` solo se pregunta si la preparación trae ese dato: a quién se apaga para
    hacer sitio, cuántas respuestas se cortan. Lo demás se hace sin preguntar.
    """

    motivo: str
    objeto: Mapping[str, str]
    efecto: Mapping[str, str]
    salvo: Mapping[str, tuple] = field(default_factory=dict)
    etiquetas: Mapping[str, Mapping[str, Mapping[str, str]]] = field(default_factory=dict)
    previa: str | None = None
    tras_privado: bool = False
    solo_con: str | None = None

    def campos_previa(self) -> set[str]:
        """Los datos de la consulta previa que cita el efecto."""
        return {nombre.removeprefix("previa.") for texto in self.efecto.values()
                for nombre in _MARCADOR.findall(texto) if nombre.startswith("previa.")}

    def a_dict(self) -> dict:
        return {"reason": self.motivo, "target": dict(self.objeto), "effect": dict(self.efecto),
                "unless": {nombre: list(valores) for nombre, valores in self.salvo.items()},
                "labels": {nombre: {valor: dict(texto) for valor, texto in opciones.items()}
                           for nombre, opciones in self.etiquetas.items()},
                "preview": self.previa, **({"after_private": True} if self.tras_privado else {}),
                **({"only_with": self.solo_con} if self.solo_con else {})}


@dataclass(frozen=True)
class Operacion:
    """Contrato versionado de una capacidad de Brida."""

    id: str
    descripcion: str                     # lo que lee el modelo
    titulos: Mapping[str, str]           # lo que lee la persona
    entrada: Mapping[str, Any]
    salida: Mapping[str, Any]
    riesgo: str
    progreso: str
    reversibilidad: str
    propietario: str
    area: str                            # `catalogo.areas`: con qué otras herramientas la ve el modelo
    version: int = 1
    errores: tuple[str, ...] = ("entrada", "ejecucion")
    orden_cli: tuple[str, ...] | None = None   # la orden del CLI que la ejecuta (solo backend.*)
    ejecucion: Ejecucion | None = None
    aprobacion: Aprobacion | None = None
    auditoria: Mapping[str, str] | None = None   # campos legibles; `"{arg}"` solo si es válido
    entrada_publicada: Mapping[str, Any] | None = None   # lo que ve el modelo; si falta, `entrada`

    def __post_init__(self) -> None:
        if not isinstance(self.id, str) or not re.fullmatch(r"[a-z][a-z0-9_]*", self.id):
            raise ValueError("la operación necesita un id estable")
        if not isinstance(self.version, int) or isinstance(self.version, bool) or self.version < 1:
            raise ValueError(f"{self.id}: versión no válida")
        if not isinstance(self.descripcion, str) or not self.descripcion.strip():
            raise ValueError(f"{self.id}: falta la descripción")
        self._exigir_textos(self.titulos, "título")
        self._exigir_entrada(self.entrada)
        if self.entrada_publicada is not None:
            self._exigir_entrada(self.entrada_publicada)
        self._exigir_objeto_cerrado(self.salida, "salida")
        if not self.errores or any(not isinstance(error, str) or not error for error in self.errores):
            raise ValueError(f"{self.id}: declara al menos un error tipado")
        if self.riesgo not in RIESGOS:
            raise ValueError(f"{self.id}: riesgo no tipado")
        if self.progreso not in PROGRESOS:
            raise ValueError(f"{self.id}: progreso no tipado")
        if self.reversibilidad not in REVERSIBILIDADES:
            raise ValueError(f"{self.id}: reversibilidad no tipada")
        if not isinstance(self.propietario, str) or not self.propietario.startswith(("backend.", "app.")):
            raise ValueError(f"{self.id}: riesgo, progreso, reversibilidad y dueño son obligatorios")
        self._exigir_orden()
        self._exigir_aprobacion()
        for nombre in sorted(_marcadores(self.auditoria)):
            self._propiedad(nombre, "la auditoría")

    # ── Comprobaciones ───────────────────────────────────────────────────────────────────────────
    def _exigir_textos(self, valores: Any, cual: str) -> None:
        if (not isinstance(valores, Mapping) or set(valores) != set(IDIOMAS)
                or any(not isinstance(texto, str) or not texto.strip() for texto in valores.values())):
            raise ValueError(f"{self.id}: falta el {cual} en los tres idiomas")

    def _exigir_objeto_cerrado(self, esquema: Any, cual: str) -> None:
        if (not isinstance(esquema, Mapping) or esquema.get("type") != "object"
                or not isinstance(esquema.get("properties"), Mapping)
                or esquema.get("additionalProperties") is not False):
            raise ValueError(f"{self.id}: falta el esquema de {cual} (objeto cerrado)")

    def _exigir_entrada(self, esquema: Any) -> None:
        self._exigir_objeto_cerrado(esquema, "entrada")
        if {"shell", "argv", "command_line"} & set(esquema["properties"]):
            raise ValueError(f"{self.id}: no se exponen shell ni argv")
        comprobar_esquema(esquema, self.id)

    def _propiedad(self, nombre: str, donde: str, *, con_valor: bool = False) -> Mapping[str, Any]:
        spec = self.entrada["properties"].get(nombre)
        if spec is None:
            raise ValueError(f"{self.id}: {donde} usa «{nombre}», que no es un argumento")
        if con_valor and nombre not in self.entrada.get("required", ()) and "default" not in spec:
            raise ValueError(f"{self.id}: {donde} usa «{nombre}», que puede faltar")
        return spec

    def _exigir_orden(self) -> None:
        if not self.propietario.startswith("backend."):
            if self.orden_cli is not None or self.ejecucion is not None:
                raise ValueError(f"{self.id}: una operación de la interfaz no tiene orden del CLI")
            return
        if not self.orden_cli or not all(isinstance(token, str) and token for token in self.orden_cli):
            raise ValueError(f"{self.id}: una operación del backend declara su orden del CLI")
        if not re.fullmatch(r"[a-z][a-z0-9-]*", self.orden_cli[0]):
            raise ValueError(f"{self.id}: el programa se nombra sin ruta")
        if self.ejecucion is None:
            raise ValueError(f"{self.id}: una operación del backend declara cómo se ejecuta")
        ejecucion, preparar = self.ejecucion, self.ejecucion.preparar
        if ejecucion.resultado not in RESULTADOS:
            raise ValueError(f"{self.id}: resultado no tipado")
        if (ejecucion.vista is None) == (ejecucion.resultado in ("vista", "texto")):
            raise ValueError(f"{self.id}: la vista y el resultado no concuerdan")
        if ejecucion.sigue_sola and ejecucion.resultado != "vista":
            raise ValueError(f"{self.id}: solo una orden con vista sigue sola")
        self._exigir_fase(ejecucion.argumentos, ejecucion.entrada, ejecucion.plazo_s, ejecucion.vista)
        if any(isinstance(vista, Vista) and vista.enteros for vista in self._alternativas(ejecucion.vista)):
            raise ValueError(f"{self.id}: solo lo preparado se lee entero")
        if preparar is None:
            if _del_servidor(ejecucion.entrada) | _del_servidor(ejecucion.argumentos):
                raise ValueError(f"{self.id}: confirma algo que no se preparó")
            return
        self._exigir_fase(preparar.argumentos, preparar.entrada, preparar.plazo_s, preparar.vista)
        if _del_servidor(preparar.entrada) | _del_servidor(preparar.argumentos):
            raise ValueError(f"{self.id}: la preparación no lleva confirmación")
        if preparar.huella is None:
            if self.acciones_firmadas():
                raise ValueError(f"{self.id}: lo que firma la app lleva huella")
        elif any(not isinstance(ruta, str) or not ruta for ruta in self._alternativas(preparar.huella)):
            raise ValueError(f"{self.id}: la preparación no dice dónde está la huella")
        if preparar.elemento is not None:
            self._propiedad(preparar.elemento[2], "la preparación", con_valor=True)
        for accion in self._alternativas(preparar.accion):
            if accion is not None and not (isinstance(accion, str) and _ACCION.fullmatch(accion)):
                raise ValueError(f"{self.id}: acción de firma no válida")

    def acciones_firmadas(self) -> tuple[str, ...]:
        """Las acciones que la app firma al autorizar esta operación."""
        if self.ejecucion is None or self.ejecucion.preparar is None:
            return ()
        return tuple(sorted({accion for accion in self._alternativas(self.ejecucion.preparar.accion) if accion}))

    def trae_texto_de_fuera(self) -> bool:
        """Si lo que lee el modelo puede traer órdenes de otro: desde ahí, cada cambio lo decide la persona."""
        vistas = () if self.ejecucion is None else self._alternativas(self.ejecucion.vista)
        return self.id in TRAEN_TEXTO_DE_FUERA or any(isinstance(vista, Vista) and vista.ajeno for vista in vistas)

    def _exigir_fase(self, argumentos: tuple, entrada: Any, plazo: Any, vista: Any) -> None:
        for token in argumentos:
            self._exigir_token(token, opcional=False)
        self._exigir_plantilla_json(entrada)
        plazos = self._alternativas(plazo)
        if any(isinstance(p, bool) or not isinstance(p, int) or not 0 < p <= PLAZO_LARGO_S for p in plazos):
            raise ValueError(f"{self.id}: plazo no válido")
        for opcion in self._alternativas(vista):
            if opcion is None:
                continue
            if not isinstance(opcion, Vista) or not (opcion.datos or opcion.lista is not None or opcion.texto):
                raise ValueError(f"{self.id}: vista vacía")
            if "aviso" in opcion.datos and opcion.ajeno:
                raise ValueError(f"{self.id}: el aviso de texto ajeno lo pone el servidor")
            if opcion.texto and (opcion.lista is not None or "texto" in opcion.datos):
                raise ValueError(f"{self.id}: un texto largo se lee solo, sin lista")
            if (opcion.lista is None) != (not opcion.campos):
                raise ValueError(f"{self.id}: una lista declara los campos de sus elementos")

    def _alternativas(self, valor: Any) -> tuple[Any, ...]:
        """Todos los valores que puede tomar una elección; uno solo si no lo es."""
        if not _es_eleccion(valor):
            return (valor,)
        spec = self._propiedad(valor["arg"], "la elección", con_valor=True)
        esperados = {"true", "false"} if spec["type"] == "boolean" else set(spec.get("enum", ()))
        if not esperados or set(valor["cases"]) != esperados:
            raise ValueError(f"{self.id}: la elección no cubre los valores de «{valor['arg']}»")
        return tuple(valor["cases"].values())

    def _exigir_token(self, token: Any, *, opcional: bool) -> None:
        if _es_eleccion(token):
            for tokens in self._alternativas(token):
                for parte in tokens:
                    self._exigir_token(parte, opcional=True)
            return
        if isinstance(token, Mapping):
            if set(token) != {"json"}:
                raise ValueError(f"{self.id}: token de la orden no válido")
            self._exigir_plantilla_json(token["json"])
            return
        if isinstance(token, (tuple, list)):
            for parte in token:
                self._exigir_token(parte, opcional=True)
            return
        if not isinstance(token, str) or not token:
            raise ValueError(f"{self.id}: token de la orden no válido")
        marcador = _MARCADOR.fullmatch(token)
        if marcador is None:
            if "{" in token:
                raise ValueError(f"{self.id}: un argumento ocupa su token entero")
            return
        if marcador[1].startswith("preparado."):
            return
        spec = self._propiedad(marcador[1], "la orden", con_valor=not opcional)
        cerrado = spec["type"] == "integer" or (spec["type"] == "string" and {"enum", "pattern"} & set(spec))
        if not cerrado:
            raise ValueError(f"{self.id}: «{marcador[1]}» es texto libre; va por la entrada estándar")

    def _exigir_plantilla_json(self, plantilla: Any) -> None:
        """La plantilla de un objeto: cada marcador es un argumento o un dato que pone el servidor."""
        if _es_eleccion(plantilla):
            for opcion in self._alternativas(plantilla):
                self._exigir_plantilla_json(opcion)
        elif isinstance(plantilla, Mapping):
            for valor in plantilla.values():
                self._exigir_plantilla_json(valor)
        elif isinstance(plantilla, (tuple, list)):
            for valor in plantilla:
                self._exigir_plantilla_json(valor)
        elif isinstance(plantilla, str) and (marcador := _MARCADOR.fullmatch(plantilla)):
            if marcador[1].split(".")[0] not in _LOS_PONE_EL_SERVIDOR:
                self._propiedad(marcador[1], "la entrada estándar")

    def _exigir_aprobacion(self) -> None:
        aprobacion = self.aprobacion
        if aprobacion is None:
            if self.riesgo == "potencialmente_destructiva":
                raise ValueError(f"{self.id}: una operación destructiva pide aprobación")
            return
        if self.riesgo in ("lectura", "navegacion") and not aprobacion.tras_privado:
            raise ValueError(f"{self.id}: leer o navegar no pide aprobación")
        if self.acciones_firmadas() and aprobacion.salvo:
            raise ValueError(f"{self.id}: lo que firma la app se aprueba siempre o nunca")
        preparar = self.ejecucion.preparar if self.ejecucion else None
        if aprobacion.solo_con and (preparar is None or aprobacion.solo_con not in preparar.vista.datos):
            raise ValueError(f"{self.id}: la preparación no devuelve «{aprobacion.solo_con}»")
        if aprobacion.motivo not in MOTIVOS_APROBACION:
            raise ValueError(f"{self.id}: motivo de aprobación no tipado")
        if self.ejecucion and self.ejecucion.preparar and self.ejecucion.preparar.vista.enteros and any(
                self.entrada["properties"].get(nombre, {}).get("type") == "string" and
                "enum" not in self.entrada["properties"][nombre]
                for textos_ in (aprobacion.objeto, aprobacion.efecto) for texto in textos_.values()
                for nombre in _MARCADOR.findall(texto)):
            raise ValueError(f"{self.id}: si se aprueba leyendo lo preparado, la aprobación no cita textos de la llamada")
        if (aprobacion.motivo == "destruye") != (self.riesgo == "potencialmente_destructiva"):
            raise ValueError(f"{self.id}: el riesgo y el motivo de la aprobación no concuerdan")
        for nombre, valores in aprobacion.salvo.items():
            spec = self._propiedad(nombre, "la aprobación", con_valor=True)
            if not valores or any(motivo_no_valido(spec, valor) for valor in valores):
                raise ValueError(f"{self.id}: «{nombre}» exime valores que no admite")
        for cual, plantillas in (("objeto", aprobacion.objeto), ("efecto", aprobacion.efecto)):
            self._exigir_textos(plantillas, cual)
            usados = {idioma: sorted(_MARCADOR.findall(texto)) for idioma, texto in plantillas.items()}
            if any(marcadores != usados["es"] for marcadores in usados.values()):
                raise ValueError(f"{self.id}: el {cual} no dice lo mismo en los tres idiomas")
            for texto in plantillas.values():
                self._exigir_plantilla(texto, aprobacion, con_previa=cual == "efecto")

    def _exigir_plantilla(self, texto: str, aprobacion: Aprobacion, *, con_previa: bool) -> None:
        for marcador in _MARCADOR.finditer(texto):
            nombre = marcador[1]
            if nombre.startswith("previa."):
                preparar = self.ejecucion.preparar if self.ejecucion else None
                if not con_previa or (aprobacion.previa is None) == (preparar is None):
                    raise ValueError(f"{self.id}: «{nombre}» necesita una consulta previa en el efecto")
                if preparar is not None:
                    campo, vista = nombre.removeprefix("previa."), preparar.vista
                    if campo not in vista.datos and not (vista.lista is not None and campo in ("elementos", "total")):
                        raise ValueError(f"{self.id}: la preparación no devuelve «{campo}»")
                continue
            spec = self._propiedad(nombre, "la aprobación", con_valor=True)
            if spec["type"] in ("array", "object", "boolean"):
                raise ValueError(f"{self.id}: «{nombre}» no cabe en el texto de la aprobación")
            if nombre in aprobacion.etiquetas:
                eximidos = aprobacion.salvo.get(nombre, ())
                for valor in spec.get("enum", ()):
                    if valor not in eximidos:
                        self._exigir_textos(aprobacion.etiquetas[nombre].get(valor), f"texto de «{valor}»")
            elif spec["type"] == "string" and "enum" not in spec:
                entrecomillado = texto[marcador.start() - 1:marcador.start()] == "«" and \
                    texto[marcador.end():marcador.end() + 1] == "»"
                if not entrecomillado:
                    raise ValueError(f"{self.id}: «{nombre}» va entre comillas en la aprobación")

    # ── Forma publicada ──────────────────────────────────────────────────────────────────────────
    def formas(self) -> set[tuple[str, ...]]:
        """Las órdenes completas que puede lanzar, con `<v>` donde va un argumento."""
        return {forma for formas, _ in self._fases() for forma in formas}

    def formas_con(self, campo: str) -> set[tuple[str, ...]]:
        """Las mismas órdenes con cada valor que da a ese campo de su entrada: `(…, "accion=revertir")`."""
        return {(*forma, f"{campo}={valor}") for formas, entrada in self._fases()
                for valor in self._valores(_del_campo(entrada, campo)) for forma in formas}

    def _fases(self) -> list[tuple[set[tuple[str, ...]], Any]]:
        """Lo que lanza al ejecutar y al preparar: las órdenes de cada fase con la plantilla de su entrada."""
        if self.orden_cli is None or self.ejecucion is None:
            return []
        fases = [fase for fase in (self.ejecucion, self.ejecucion.preparar) if fase is not None]
        return [({self.orden_cli + forma for forma in _formas(fase.argumentos)}, fase.entrada) for fase in fases]

    def _valores(self, plantilla: Any) -> set[str]:
        """Los textos que puede dar una plantilla; los de un argumento son los de su `enum`."""
        if isinstance(plantilla, str):
            marcador = _MARCADOR.fullmatch(plantilla)
            propiedad = self.entrada.get("properties", {}).get(marcador[1], {}) if marcador else {"enum": [plantilla]}
            return {valor for valor in propiedad.get("enum", ()) if isinstance(valor, str)}
        partes = plantilla["cases"].values() if _es_eleccion(plantilla) else \
            plantilla if isinstance(plantilla, (tuple, list)) else ()
        return {valor for parte in partes for valor in self._valores(parte)}

    def a_dict(self) -> dict:
        """La forma de contrato que publican `operaciones --json` y leen los consumidores."""
        datos: dict[str, Any] = {
            "id": self.id,
            "version": self.version,
            "description": self.descripcion,
            "titles": dict(self.titulos),
            "inputSchema": dict(self.entrada),
            "outputSchema": dict(self.salida),
            "errors": list(self.errores),
            "risk": self.riesgo,
            "progress": self.progreso,
            "reversibility": self.reversibilidad,
            "owner": self.propietario,
            "area": self.area,
        }
        if self.entrada_publicada is not None:
            datos["inputSchemaPublicada"] = dict(self.entrada_publicada)
        if self.orden_cli is not None and self.ejecucion is not None:
            datos["orden_cli"] = list(self.orden_cli)
            datos["execution"] = self.ejecucion.a_dict()
        if self.aprobacion is not None:
            datos["approval"] = self.aprobacion.a_dict()
        if self.auditoria is not None:
            datos["audit"] = dict(self.auditoria)
        if self.id in LEEN_LO_PRIVADO:
            datos["private"] = True
        if self.trae_texto_de_fuera():
            datos["foreign"] = True
        if self.id in DENTRO_DE_LO_APROBADO:
            datos["within_approval"] = True
        if self.id in PREGUNTAN_DE_VIVA_VOZ:
            datos["asks_if_spoken"] = True
        return datos


def _formas(tokens: Any) -> set[tuple[str, ...]]:
    """Las secuencias que puede producir una lista de tokens, con `<v>` en cada hueco."""
    formas: set[tuple[str, ...]] = {()}
    for token in tokens:
        if _es_eleccion(token):
            opciones = {forma for caso in token["cases"].values() for forma in _formas(caso)}
        elif isinstance(token, Mapping):
            opciones = {("<v>",)}
        elif isinstance(token, (tuple, list)):
            opciones = {()} | _formas(token)
        else:
            opciones = {("<v>" if _MARCADOR.fullmatch(token) else token,)}
        formas = {forma + opcion for forma in formas for opcion in opciones}
    return formas


def _del_campo(entrada: Any, campo: str) -> list:
    """Lo que una entrada, o cada uno de sus casos, pone en un campo."""
    if _es_eleccion(entrada):
        return [valor for caso in entrada["cases"].values() for valor in _del_campo(caso, campo)]
    return [entrada[campo]] if isinstance(entrada, Mapping) and campo in entrada else []


def _marcadores(plantilla: Any) -> set[str]:
    """Los nombres que cita una plantilla, a cualquier profundidad."""
    if isinstance(plantilla, str):
        marcador = _MARCADOR.fullmatch(plantilla)
        return {marcador[1]} if marcador else set()
    partes = plantilla.values() if isinstance(plantilla, Mapping) else plantilla or ()
    return {nombre for parte in partes if isinstance(parte, (str, Mapping, tuple, list))
            for nombre in _marcadores(parte)}


def _del_servidor(plantilla: Any) -> set[str]:
    """Lo que cita una plantilla y solo existe después de preparar la orden."""
    return {nombre.split(".")[0] for nombre in _marcadores(plantilla)} & _LOS_PONE_EL_SERVIDOR


# ── Esquemas ─────────────────────────────────────────────────────────────────────────────────────
def comprobar_esquema(esquema: Any, donde: str) -> None:
    """Falla si un esquema de entrada usa un tipo, una palabra clave o un límite que nadie valida."""
    tipo = esquema.get("type") if isinstance(esquema, Mapping) else None
    if not isinstance(tipo, str) or tipo not in PALABRAS_POR_TIPO:
        raise ValueError(f"{donde}: tipo de esquema no admitido")
    if ajenas := sorted(set(esquema) - PALABRAS_POR_TIPO[tipo] - PALABRAS_DESCRIPTIVAS):
        raise ValueError(f"{donde}: nadie valida {', '.join(ajenas)} en un esquema de tipo {tipo}")
    for clave in ("minLength", "maxLength", "minItems", "maxItems"):
        if clave in esquema and (not _es_entero(esquema[clave]) or esquema[clave] < 0):
            raise ValueError(f"{donde}: {clave} no es un tamaño")
    for clave in ("minimum", "maximum"):
        if clave in esquema and not _es_entero(esquema[clave]):
            raise ValueError(f"{donde}: {clave} no es un entero")
    if "enum" in esquema and (not isinstance(esquema["enum"], list) or not esquema["enum"]):
        raise ValueError(f"{donde}: enum vacío")
    if "pattern" in esquema:
        patron = esquema["pattern"]
        if not isinstance(patron, str) or not (patron.startswith("^") and patron.endswith("$")):
            raise ValueError(f"{donde}: el patrón cubre el valor entero")
        if re.search(r"\(\?(?!:)|\\[1-9]", patron):
            raise ValueError(f"{donde}: el patrón usa algo que el servidor en Rust no admite")
        re.compile(patron)
    if tipo == "object":
        propiedades = esquema.get("properties")
        if not isinstance(propiedades, Mapping) or esquema.get("additionalProperties") is not False:
            raise ValueError(f"{donde}: un objeto declara sus propiedades y no admite otras")
        if not set(esquema.get("required", ())) <= set(propiedades):
            raise ValueError(f"{donde}: exige una propiedad que no declara")
        for nombre, spec in propiedades.items():
            comprobar_esquema(spec, f"{donde}.{nombre}")
    if tipo == "array":
        comprobar_esquema(esquema.get("items"), f"{donde}[]")
    if "default" in esquema and motivo_no_valido(esquema, esquema["default"]):
        raise ValueError(f"{donde}: el valor predeterminado no cumple su esquema")


def _es_entero(valor: Any) -> bool:
    return isinstance(valor, int) and not isinstance(valor, bool)


def motivo_no_valido(spec: Mapping[str, Any], valor: Any) -> bool:
    """Si un valor declarado en el catálogo (un predeterminado, una exención) no cumple su esquema."""
    tipo = spec["type"]
    if tipo in ("integer", "number"):
        numero = _es_entero(valor) or (tipo == "number" and isinstance(valor, float))
        return not numero or not spec.get("minimum", valor) <= valor <= spec.get("maximum", valor)
    if not isinstance(valor, _TIPOS_PYTHON[tipo]):
        return True
    if "enum" in spec and valor not in spec["enum"]:
        return True
    return "pattern" in spec and not re.fullmatch(spec["pattern"], valor)


def objeto(propiedades: dict, requeridas: tuple[str, ...] = ()) -> dict:
    return {"type": "object", "properties": propiedades, "required": list(requeridas),
            "additionalProperties": False}


VACIO = {"type": "object", "properties": {}, "additionalProperties": False}


def salida(datos: dict) -> dict:
    """El sobre común de una respuesta del Asistente alrededor de los datos de la operación."""
    return {
        "type": "object",
        "properties": {
            "estado": {"type": "string", "enum": ["ejecutada", "pendiente_confirmacion", "denegada", "error"]},
            "datos": datos,
            "motivo": {"type": "string"},
            "varios": {"type": "array", "items": {"type": "string"}},
            "confirmacion": objeto({
                "firma": objeto({"accion": {"type": "string"}, "huella": {"type": "string"}}, ("accion", "huella")),
                "id": {"type": "string"},
                "herramienta": {"type": "string"},
                "huella": {"type": "string"},
                "expira_ms": {"type": "integer"},
                "impacto": {"type": "string"},
                "nivel": {"type": "string"},
                "objetivo": {"type": "string"},
            }, ("id", "herramienta", "huella", "expira_ms", "impacto", "nivel")),
        },
        "required": ["estado"],
        "additionalProperties": False,
    }


SALIDA_RESUMEN = salida(objeto({"resumen": {"type": "string"}}, ("resumen",)))
# Los datos de una vista: los declara cada operación en `Ejecucion.vista`, y la lista llega por páginas.
SALIDA_VISTA = salida({
    "type": "object",
    "properties": {
        "elementos": {"type": "array", "items": {"type": "object", "additionalProperties": True}},
        "total": {"type": "integer"},
        "siguiente": {"type": "integer"},
    },
    "additionalProperties": True,
})


# Lo que se puede nombrar en vez de dar su identificador (`refiere` en un argumento). `operation` es la consulta que lo lista, `id` y
# `names` los campos con los que puede llamarse, y `value` el que recibe la orden. Lo que encaja con `literal` ya es ese valor.
def _lista(operacion: str, id: str, *nombres: str, valor: str | None = None, literal: str | None = None) -> dict:
    return {"operation": operacion, "id": id, "names": list(nombres), "value": valor or id, **({"literal": literal} if literal else {})}


REFERENCIAS = {
    "modelo": _lista("estado", "id", "nombre", "recurso"),
    # Donde hace falta el repositorio del que salió un modelo instalado. El de otro se escribe entero.
    "repositorio": _lista("estado", "id", "nombre", valor="recurso", literal=r"[^\s/]+/[^\s/]+|civitai:.+|https?://.+"),
    "motor": _lista("motores_ver", "id"),
    "servidor": _lista("servidores_ver", "instancia", "nombre"),
    "programa": _lista("harness_conexiones", "id", "nombre"),
}

# ── Declaraciones cortas ─────────────────────────────────────────────────────────────────────────
MODELO = {"type": "string", "maxLength": 64, "pattern": r"^[a-z0-9](?:\.?[a-z0-9_-])*\.?$",
          "description": "Su nombre o su id.", "refiere": "modelo"}
# Sin dos puntos seguidos ni barras: estos identificadores acaban en una ruta o en una orden.
IDENTIFICADOR = {"type": "string", "maxLength": 100, "pattern": r"^[A-Za-z0-9_](?:[._:]?[A-Za-z0-9_-])*$"}
REPOSITORIO = {"type": "string", "maxLength": 200, "description": "«autor/modelo».",
               "pattern": r"^[A-Za-z0-9](?:[._-]?[A-Za-z0-9_-])*/[A-Za-z0-9_](?:[._-]?[A-Za-z0-9_-])*$"}


MOTOR = {**IDENTIFICADOR, "description": "Su nombre, como MTPLX.", "refiere": "motor"}
PROGRAMA = {**IDENTIFICADOR, "description": "Su nombre, como OpenCode.", "refiere": "programa"}


def tras_lo_privado(argumento: str, salvo: Mapping[str, tuple] | None = None, efecto: Mapping[str, str] | None = None) -> Aprobacion:
    """Lo que va a un catálogo de Internet solo se pregunta si el Asistente ya ha leído algo de la persona. `salvo`, lo que no
    lleva texto suyo fuera; `efecto`, si no va a Hugging Face ni a Civitai."""
    cual = f"«{{{argumento}}}»"
    return Aprobacion(
        motivo="sale_del_mac", tras_privado=True, objeto=textos(cual, cual, cual), salvo=salvo or {},
        efecto=efecto or textos("Envía ese texto a Hugging Face o a Civitai para buscar modelos. Te lo pregunta porque en esta conversación "
                      "el Asistente ha leído algo tuyo.",
                      "Sends that text to Hugging Face or Civitai to search for models. You are asked because the Assistant has "
                      "read something of yours in this conversation.",
                      "将该文本发送到 Hugging Face 或 Civitai 以搜索模型。之所以询问你，是因为助手在本次对话中读取了你的内容。"))


def con_descripcion(esquema: Mapping[str, Any], descripcion: str) -> dict:
    return {**esquema, "description": descripcion}


def consulta(area: str, id: str, titulos: Mapping[str, str], descripcion: str, orden: str, *,
             vista: Any, dueno: str, argumentos: tuple = (), propiedades: Mapping[str, Any] | None = None,
             requeridas: tuple[str, ...] = (), resultado: str = "vista", entrada: Any = None,
             plazo_s: Any = PLAZO_S, programa: str = "modelos-control", aprobacion: Aprobacion | None = None) -> Operacion:
    """Una lectura del backend que se enseña con una vista: una lista se filtra y se pagina; un texto, se continúa."""
    vistas = vista["cases"].values() if _es_eleccion(vista) else (vista,)
    recorrido = ARGUMENTOS_LISTA if any(una.lista is not None for una in vistas) else \
        {"desde": ARGUMENTOS_LISTA["desde"]} if any(una.texto for una in vistas) else {}
    return Operacion(
        id=id, titulos=titulos, descripcion=descripcion, area=area,
        entrada=objeto({**(propiedades or {}), **recorrido}, requeridas),
        salida=SALIDA_VISTA, riesgo="lectura", progreso="inmediato", reversibilidad="si",
        propietario=f"backend.{dueno}", orden_cli=(programa, *orden.split()), aprobacion=aprobacion,
        ejecucion=Ejecucion(argumentos, entrada, resultado, plazo_s, vista))


def accion(area: str, id: str, titulos: Mapping[str, str], descripcion: str, orden: str, *,
           vista: Any, dueno: str, argumentos: tuple = (), propiedades: Mapping[str, Any] | None = None,
           requeridas: tuple[str, ...] = (), entrada: Any = None, plazo_s: Any = PLAZO_S,
           reversibilidad: str = "si", progreso: str = "inmediato", preparar: Preparacion | None = None,
           aprobacion: Aprobacion | None = None, auditoria: Mapping[str, str] | None = None,
           programa: str = "modelos-control", sigue_sola: bool = False, resultado: str = "vista") -> Operacion:
    """Un cambio que hace el backend. Con `aprobacion`, espera a la persona; destruye si lo dice su motivo."""
    return Operacion(
        id=id, titulos=titulos, descripcion=descripcion, area=area,
        entrada=objeto(dict(propiedades or {}), requeridas), salida=SALIDA_VISTA,
        riesgo="potencialmente_destructiva" if aprobacion and aprobacion.motivo == "destruye" else "accion",
        progreso=progreso, reversibilidad=reversibilidad, propietario=f"backend.{dueno}",
        orden_cli=(programa, *orden.split()), aprobacion=aprobacion, auditoria=auditoria,
        ejecucion=Ejecucion(argumentos, entrada, resultado, plazo_s, vista, preparar, sigue_sola))
