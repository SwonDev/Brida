"""En qué situación está un motor, en una de cinco palabras que cualquiera entiende, y por qué en una frase.

`resultado` es lo último que anotó su actualizador, escrito para el registro: habla de vetos, pruebas y versiones. Un tropiezo
con la versión siguiente no dice nada malo de la instalada, que sigue funcionando. Su gemelo en Rust es
`brida-ordenes/src/app/sistema/situacion.rs`.
"""
from __future__ import annotations

import re

from . import idioma, idioma_frases

EN_USO, INSTALADO, ACTUALIZACION = "en_uso", "instalado", "actualizacion"
NO_INSTALADO, PROBLEMA = "no_instalado", "problema"

# Lo que cuenta de una versión nueva que no se ha quedado puesta: porque falló al probarla, o sin llegar a probarla.
_NO_PASO = ("no pasa el humo", "la prueba no pasó", "sin activar", "descartada", "vetada tras su prueba")
_NO_PUESTA = ("no se activa", "no pude instalar", "no pude compilar", "no se instala", "no se instaló")
_SIN_VUELTA = "falla y no se pudo volver a"
_VUELTA = re.compile(r"vuelta de (\S+) a (\S+): ")   # la nueva falló y Brida sigue con la que funcionaba
_POR_PROBAR = re.compile(r"(\S+) lista, pendiente de prueba \((.+)\)$")   # descargada; lo que falta es poder probarla
_NO_SE_PUSO = re.compile(r"(\S*\d\S*): (.+)$")   # «versión: por qué no», lo que apunta `motores_prueba.anotar_fallo`
_SIN_PROGRAMA = {"a_medias": "situacion_falta_programa", "danado": "situacion_no_arranca"}
_BAJO_DEMANDA = ("instalado, parado", "instalado (se arranca bajo demanda)")


def de_externo(estado: str) -> tuple[str, str | None]:
    """La de un programa que Brida ve pero no instala: LM Studio."""
    if estado == "error de conexión":
        return PROBLEMA, idioma.texto("situacion_no_responde")
    return (EN_USO if estado == "en marcha" else INSTALADO), None


def _ya_no_vale(texto: str, instalada: str) -> bool:
    """Lo que se apuntó de otra versión: un cambio a una que ya no es la instalada, o el tropiezo con la que al final se puso."""
    if texto.startswith("actualizado de "):
        return texto.rpartition(" a ")[2].removeprefix("v") != instalada.removeprefix("v")
    return texto.partition(": ")[0].removeprefix("v") == instalada.removeprefix("v")


def de(instalada: str | None, en_disco: str | None, pendiente: bool | None, resultado: str | None,
       programa: str = "instalado") -> tuple[str, str | None]:
    """(situación, por qué). El porqué falta cuando la palabra ya lo dice todo. `programa` es `motores.estado_programa`."""
    texto = resultado.strip() if isinstance(resultado, str) else ""
    if instalada and _ya_no_vale(texto, instalada):
        texto = ""
    r = texto.lower()
    if r == "su almacenamiento no responde":
        return PROBLEMA, idioma.texto("situacion_disco_mudo")
    if not instalada:
        if r.startswith("no pude instalar"):
            return PROBLEMA, idioma.texto("situacion_no_se_instalo")
        return NO_INSTALADO, idioma.texto("situacion_quedan_archivos", version=en_disco) if en_disco else None
    if programa in _SIN_PROGRAMA:
        return PROBLEMA, idioma.texto(_SIN_PROGRAMA[programa])
    if r == "instalado, sin salud":
        return PROBLEMA, idioma.texto("situacion_no_responde")
    if r.startswith("bloqueado por síntomas"):
        return PROBLEMA, idioma.texto("situacion_dio_fallos")
    if _SIN_VUELTA in r:
        return PROBLEMA, idioma.texto("situacion_sin_vuelta")
    if r == "activo":
        return EN_USO, None
    situacion = ACTUALIZACION if pendiente else INSTALADO
    if vuelta := _VUELTA.match(texto):
        return situacion, idioma.texto("situacion_vuelta", nueva=vuelta[1], actual=vuelta[2])
    if "bloquead" in r:   # la versión siguiente, no la instalada: si no la hay, no se espera a ninguna
        return INSTALADO, idioma.texto("situacion_nueva_en_espera") if pendiente else None
    if r.startswith("se conserva ") and "por decisión de la persona" in r:
        return INSTALADO, idioma.texto("situacion_elegida")
    if any(p in r for p in _NO_PASO):
        return situacion, idioma.texto("situacion_nueva_no_paso")
    if any(p in r for p in _NO_PUESTA):
        return situacion, idioma.texto("situacion_nueva_no_puesta")
    if pendiente:   # nunca «hay otra versión» a secas: por qué no está puesta y qué puede hacer la persona
        for patron, clave in ((_POR_PROBAR, "situacion_por_probar"), (_NO_SE_PUSO, "situacion_no_se_puso")):
            if dicho := patron.match(texto):
                return situacion, idioma.texto(clave, version=dicho[1], motivo=idioma_frases.dicho(dicho[2]).rstrip(". "))
        return situacion, None
    if r.startswith("reprobada y desvetada "):
        return situacion, idioma.texto("situacion_probada_otra_vez", version=texto.split(" ")[-1])
    if r.startswith("actualizado de "):
        antes, separador, ahora = texto[len("actualizado de "):].partition(" a ")
        if separador:
            return situacion, idioma.texto("situacion_actualizado", antes=antes, ahora=ahora)
    if r.startswith("al día"):
        return situacion, idioma.texto("situacion_al_dia")
    if r.startswith("probado con un modelo real"):
        return situacion, idioma.texto("situacion_probado")
    if r in _BAJO_DEMANDA:
        return situacion, idioma.texto("situacion_bajo_demanda")
    return situacion, None
