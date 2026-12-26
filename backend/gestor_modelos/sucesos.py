"""Qué pasó, a qué y cómo acabó, en una frase que cualquiera entiende: lo que Actividad enseña de cada suceso.

Los programas anotan lo suyo para el registro («prism-b12178 lista, pendiente de prueba», «Firma de operador: aplicado»); eso
queda como detalle. Van ya en el idioma de la orden: llevan dentro nombres de modelos y de archivos, y al responder no se
distinguirían de una frase de Brida. Los sucesos de motores y de pruebas tienen su gemelo en Rust, `brida-ordenes/src/app/sistema/sucesos.rs`.
"""
from __future__ import annotations

import re

from . import cantidades, idioma, idioma_frases, nombres_modelo

# Lo que lleva detrás el archivo de un modelo: qué parte es y de qué revisión.
_COLA = re.compile(r"-\d{5}-of-\d{5}(?=\.|$)|@[0-9a-f]{7,40}$")
_FLECHA = re.compile(r"^(\S+) → (\S+)")
# Lo que cuenta de una versión nueva que no se ha quedado puesta: sigue la que había.
_SIGUE_LA_DE_ANTES = ("no pasa el humo", "la prueba no pasó", "no se activa", "sin activar", "no hay versión corregida", "falló",
                     "descartada", "vetada tras su prueba", "no pude compilar", "no se instala", "no se instaló")
_AUSENTE = ("nada activo", "no instalado", "sin instalar")
_CON_PROBLEMA = ("instalado, sin salud", "bloqueado por síntomas")

# La acción autorizada, dicha como el suceso al que da paso, y de qué habla.
_AUTORIZADAS = {"motor.instalar": ("instalacion_motor", "motor"), "plan.ejecutar": ("descarga", "modelo"),
                "generar.componentes": ("descarga", "archivo"), "benchmark.ejecutar": ("benchmark", "modelo"),
                "benchmark_multimedia.ejecutar": ("benchmark", "modelo"), "memoria.calibrar": ("calibrar_memoria", "modelo")}
_DE_MOTOR = ("instalacion_motor", "revertir_motor", "desinstalacion_motor")
_SIEMPRE_BIEN = ("aplicado", "completado")


# «安装 {que}» deja aire delante de un nombre en letras latinas; entre dos palabras chinas sobra.
_AIRE_CHINO = re.compile(r"(?<=[\u4e00-\u9fff]) (?=[\u4e00-\u9fff])")


def _dicho(clave: str, **valores: str) -> str:
    return _AIRE_CHINO.sub("", idioma.texto(clave, codigo=idioma.de_la_orden(), **valores))


def _nombre(modelo: str) -> str:
    """«Explora 2 30B sin censura» también se dice en cada idioma."""
    return idioma_frases.traducir(modelo, idioma.de_la_orden())


def motor(nombre: str, resultado) -> str:
    """Lo último que anotó el actualizador de un motor."""
    texto = resultado.strip() if isinstance(resultado, str) else ""
    r = texto.lower()

    def frase(clave: str, **valores: str) -> str:
        return _dicho(f"suceso_motor_{clave}", motor=nombre, **valores)
    if r == "su almacenamiento no responde":
        return frase("disco")
    if r.startswith("no pude instalar"):
        return frase("no_instalado")
    if r.startswith(_AUSENTE):
        return frase("ausente")
    if r.startswith(_CON_PROBLEMA) or "falla y no se pudo volver a" in r:
        return frase("problema")
    if "bloquead" in r:   # la versión siguiente, no la instalada
        return frase("en_espera")
    if any(p in r for p in _SIGUE_LA_DE_ANTES):
        return frase("sigue")
    if r.startswith("actualizado de "):
        antes, separador, ahora = texto[len("actualizado de "):].partition(" a ")
        if separador:
            return frase("actualizado", antes=antes, ahora=ahora)
    if cambio := _FLECHA.match(texto):
        return frase("actualizado", antes=cambio[1], ahora=cambio[2])
    if "pendiente de prueba" in r:
        return frase("por_probar")
    if r.startswith("al día"):
        return frase("al_dia")
    if r.startswith(("probado con un modelo real", "reprobada y desvetada ")):
        return frase("probado")
    if r.startswith("reinstalado"):
        return frase("reinstalado")
    return frase("revisado")


def aviso(clave: str, texto: str | None) -> str | None:
    """La de un aviso que ya ocurrió, si su texto no es una frase para la persona. Los demás ya lo son."""
    if clave.startswith("comparativa:programada:"):
        from . import avisos, estado
        nombres = ", ".join(_nombre(estado.nombre_dicho(ident)) for ident in avisos.grupo_programado({"texto": texto}))
        return _dicho("suceso_comparativa_programada", que=nombres) if nombres else None
    if not clave.startswith("pruebas_pesadas:sesion:"):
        return None
    return _dicho("suceso_pruebas_luego" if (texto or "").startswith("ventana cerrada") else "suceso_pruebas_hechas")


def de_que(tipo: str, objeto: str | None) -> str | None:
    """Cómo se nombra en una frase aquello de lo que habla una operación."""
    if not objeto:
        return None
    if tipo in _DE_MOTOR:
        from . import motores
        ident, _, version = objeto.partition(" ")
        nombre = (motores.registro().get(ident) or {}).get("nombre") or ident
        return f"{nombre} {version}".strip() if tipo == "instalacion_motor" else nombre
    objeto = _COLA.sub("", objeto)
    if tipo == "descarga":
        return _nombre(nombres_modelo.visible(objeto))
    from . import estado
    return _nombre(nombres_modelo.visible(objeto) if "/" in objeto else estado.nombre_dicho(objeto))


def operacion(tipo: str, resultado: str | None, *, que: str | None = None, **valores: str) -> str:
    """La de una operación: `tipo` es su clave en `idioma_sucesos` y `resultado`, uno de `operaciones.RESULTADOS`."""
    clave = f"suceso_{tipo}"
    if clave not in idioma.TEXTOS_SUCESOS:
        clave = "suceso_otro"
    falta = "suceso_un_motor" if tipo in _DE_MOTOR else "suceso_un_archivo" if tipo == "descarga" else "suceso_un_modelo"
    valores["que"] = que or _dicho(falta)
    nombre = f"{clave}_nombre"
    if resultado in _SIEMPRE_BIEN or nombre not in idioma.TEXTOS_SUCESOS:
        return _mayuscula(_dicho(clave, **valores))
    hacer = _dicho(nombre, **valores)
    final = f"suceso_{resultado}"
    return _mayuscula(_dicho(final if final in idioma.TEXTOS_SUCESOS else "suceso_en_curso", hacer=hacer))


def autorizacion(accion: str | None) -> str:
    """El permiso que da la clave de mantenimiento antes de una tarea automática."""
    if accion not in _AUTORIZADAS:
        return _dicho("suceso_autorizado_otro")
    tipo, que = _AUTORIZADAS[accion]
    return _dicho("suceso_autorizado", hacer=_dicho(f"suceso_{tipo}_nombre", que=_dicho(f"suceso_un_{que}")))


def version_app(desenlace: str, version: str, anterior: str) -> str:
    """La de un cambio de versión de la propia Brida."""
    clave = "suceso_version_app" if desenlace == "instalada" else "suceso_version_app_revertida"
    return _dicho(clave, version=version, anterior=anterior)


def limpieza(a_la_papelera: bool, bytes_: int | None, *, algo: bool = True) -> str:
    """`bytes_`: lo que de verdad se quitó, no lo que se eligió. Sin `algo`, no se quitó nada: todo estaba en uso o cambió."""
    if not algo:
        return operacion("limpieza", "fallido")
    if not isinstance(bytes_, int) or bytes_ <= 0:
        return operacion("limpieza", "completado")
    return _dicho("suceso_a_la_papelera" if a_la_papelera else "suceso_borrado",
                  tamano=cantidades.disco(bytes_, idioma.de_la_orden()))


def creaciones_a_la_papelera(n: int) -> str:
    return _dicho("suceso_creacion_a_la_papelera" if n == 1 else "suceso_creaciones_a_la_papelera", n=str(n))


def _mayuscula(frase: str) -> str:
    """Solo si empieza por un artículo («un modelo…»): un nombre se escribe como lo escribe su autor."""
    return frase[:1].upper() + frase[1:] if frase.startswith(("un ", "a ", "an ")) else frase


def clave_de_mantenimiento(evento: str) -> str:
    return _dicho("suceso_clave_registrada" if evento == "registrada" else "suceso_clave_revocada")
