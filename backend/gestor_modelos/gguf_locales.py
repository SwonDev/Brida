"""Los archivos GGUF que ya hay en este Mac: cuáles son un modelo entero y cuáles una pieza, algo a medias o algo dañado."""
from __future__ import annotations

import os
import stat

from . import almacenamiento_config, bibliotecas, candidatos_auto, gguf_cabecera, hf, lmstudio, pesos_estado, rutas

VERSION_CONTRATO = 1
MAX_RAICES = 12
MAX_PROFUNDIDAD = 8
MAX_ENTRADAS = 50_000
MAX_RESULTADOS = 5_000
_POR_QUE_NO = {pesos_estado.A_MEDIAS: "faltan trozos: no adoptable hasta tenerlos todos", pesos_estado.DANADO: "está dañado",
               pesos_estado.NO_SE_SABE: "no se ha podido comprobar si está entero"}
CLAVES_RUTAS = {"HF_HUB_CACHE", "LLAMA_CACHE", "MODELS_DIRECTORY"}


def _cuantizacion(ruta: str, nombre: str) -> str | None:
    """La etiqueta GGUF sale de `general.file_type` si el archivo la declara; si no, del nombre."""
    try:
        with open(ruta, "rb") as f:
            datos = f.read(64 * 1024)
            while True:
                try:
                    cabecera = gguf_cabecera.analizar(datos)
                    break
                except gguf_cabecera._Incompleta:
                    mas = f.read(len(datos) * 3) if len(datos) < gguf_cabecera.MAX_CABECERA else b""
                    if not mas:
                        cabecera = None
                        break
                    datos += mas
    except (OSError, ValueError):
        cabecera = None
    if cabecera is not None and isinstance(cabecera.get("tipo_archivo"), int):
        return cabecera.get("formato_aproximado")
    # Un trozo suelto de un GGUF repartido no lleva los metadatos de su modelo: queda su nombre.
    return hf._cuantizacion(nombre)


def _rutas_configuradas() -> tuple[list[tuple[str, str]], list[str]]:
    """(raíces, avisos) del escaneo: raíces conocidas, la carpeta de LM Studio resuelta
    y la raíz legada de las instalaciones antiguas.

    La ruta de LM Studio sale de `lmstudio.py` (con su carpeta personalizada), la misma
    que usa el inventario externo; si el formato interno de su configuración cambió, el
    aviso viaja con las raíces sin romper el escaneo. La raíz legada se sigue
    escaneando para autodetectar instalaciones antiguas; si no existe, el filtrado de
    raíces la ignora.
    """
    avisos: list[str] = []
    if rutas.aislado():
        # En modo de pruebas, el escáner nunca mira los modelos reales del usuario.
        return [("pruebas", rutas.HF_HUB)], avisos
    # Una sola fuente de verdad: las rutas derivan de la configuración de almacenamiento de Brida
    # (`almacenamiento_config`), nunca leyendo `~/.config/modelos-locales/rutas.env`.
    derivadas = almacenamiento_config.rutas_entorno()
    definidas: dict[str, str] = {clave: derivadas[clave] for clave in ("LLAMA_CACHE", "MODELOS_LOCALES") if derivadas.get(clave)}
    for clave in CLAVES_RUTAS:
        if clave not in definidas:
            valor = os.environ.get(clave)
            if valor:
                definidas[clave] = os.path.expandvars(os.path.expanduser(valor))
    resueltas = lmstudio.resuelve_modelos()
    if resueltas["aviso"]:
        avisos.append(resueltas["aviso"])
    # La caché de Hugging Face es la que usa Brida: puede no colgar del almacén, si la persona eligió otra carpeta para ella.
    raices = [*(("caché de Hugging Face", hub) for hub in bibliotecas.hubs()),
              *([("caché de Hugging Face", definidas["HF_HUB_CACHE"])] if "HF_HUB_CACHE" in definidas else []),
              ("llama.cpp", definidas.get("LLAMA_CACHE") or rutas.carpeta_models()),
              ("LM Studio", resueltas["ruta"]),
              ("LM Studio", lmstudio.raiz_legada())]
    if definidas.get("MODELOS_LOCALES"):
        raices.append(("modelos locales", definidas["MODELOS_LOCALES"]))
    for biblioteca in bibliotecas.anteriores():
        raices.append(("modelos locales", biblioteca.models))
    if definidas.get("MODELS_DIRECTORY"):
        raices.append(("carpeta configurada", definidas["MODELS_DIRECTORY"]))
    unicas, sal = set(), []
    for nombre, raiz in raices:
        real = rutas.realpath_acotado(os.path.abspath(raiz))
        if real is not None and real not in unicas and rutas.es_directorio_acotado(real) == rutas.SI:
            unicas.add(real)
            sal.append((nombre, real))
    return sal[:MAX_RAICES], avisos


def explorar(raices: list[tuple[str, str]] | None = None, *, limite: int = 1000) -> dict:
    """Lista los GGUF sin seguir enlaces a carpetas ni modificar nada. De cada uno se lee solo la cabecera, que dice si es un
    modelo (`es_modelo`) y si está entero (`estado`, el de `pesos_estado`).

    Cada resultado lleva además la forma común de candidato AUTO-* (`candidatos_auto`):
    origen, formato, ruta_real, identidad, componentes, verificado, adoptable y explicación.
    """
    if not isinstance(limite, int) or isinstance(limite, bool) or not 1 <= limite <= MAX_RESULTADOS:
        raise ValueError(f"límite: entre 1 y {MAX_RESULTADOS}")
    if raices is not None:
        candidatas, avisos = raices, []
    else:
        candidatas, avisos = _rutas_configuradas()
    if not isinstance(candidatas, list) or len(candidatas) > MAX_RAICES:
        raise ValueError("lista de carpetas no válida")
    vistos, resultados = set(), []
    visitadas, truncado = 0, False
    for fuente, origen in candidatas:
        if not isinstance(fuente, str) or not isinstance(origen, str) or len(origen) > 4096:
            continue
        raiz = rutas.realpath_acotado(os.path.abspath(os.path.expanduser(origen)))
        if raiz is None or rutas.es_directorio_acotado(raiz) != rutas.SI:
            continue
        pendientes = [(raiz, 0)]
        corte_global = False
        while pendientes and not corte_global:
            actual, profundidad = pendientes.pop()
            entradas, estado = rutas.scandir_entradas_acotado(actual, avisos=avisos)
            if estado == rutas.NO:
                rutas._anotar_sin_permiso(avisos, actual)   # sin permiso: se salta solo esta carpeta
                continue
            if estado == rutas.LENTO:
                truncado = True
            dirs = sorted(nombre for nombre, clase in entradas
                          if clase == "d" and nombre not in {".git", "__pycache__", ".cache"})
            if profundidad < MAX_PROFUNDIDAD:
                pendientes.extend((os.path.join(actual, d), profundidad + 1) for d in reversed(dirs))
            for nombre, clase in entradas:
                if clase == "d" or (clase == "l" and not nombre.lower().endswith(".gguf")):
                    continue   # los enlaces a carpetas no se recorren (como os.walk sin seguir enlaces)
                visitadas += 1
                if visitadas > MAX_ENTRADAS:
                    truncado = corte_global = True
                    break
                if clase not in ("f", "l") or not nombre.lower().endswith(".gguf"):
                    continue
                ruta = os.path.join(actual, nombre)
                real = rutas.realpath_acotado(ruta)
                if real is None:
                    truncado = True
                    continue
                if clase == "l":
                    try:
                        if os.path.commonpath((real, raiz)) != raiz:
                            continue
                    except ValueError:
                        continue
                estado_stat, st = rutas.stat_acotado(ruta)
                if estado_stat == rutas.LENTO:
                    truncado = True
                    continue
                if estado_stat != rutas.SI or st is None or not stat.S_ISREG(st.st_mode) or st.st_size <= 0:
                    continue
                inode = (st.st_dev, st.st_ino)
                if inode in vistos:
                    continue
                vistos.add(inode)
                cuant = _cuantizacion(ruta, nombre)
                estado_pesos, es_modelo = pesos_estado.modelo(ruta), pesos_estado.es_modelo(ruta)
                lectura = rutas.sonda_lectura_archivo(ruta)
                if lectura == rutas.LENTO:
                    truncado = True
                    rutas._anotar_lento(avisos, ruta)
                adoptable = lectura == rutas.SI and es_modelo and estado_pesos == pesos_estado.INSTALADO
                explicacion = f"GGUF {cuant or 'sin cuantización'} de {st.st_size} bytes en «{fuente}»; " + (
                    "se puede usar donde está, sin copiarlo; su huella aún no se ha comprobado" if adoptable else
                    "sin permiso de lectura: no adoptable hasta restaurar el acceso" if lectura != rutas.SI else
                    _POR_QUE_NO.get(estado_pesos, "acompaña a otro modelo: no se usa solo"))
                resultados.append({
                    "ruta": ruta, "nombre": nombre, "fuente": fuente, "bytes": st.st_size,
                    "cuantizacion": cuant, "estado": estado_pesos, "es_modelo": es_modelo,
                    **candidatos_auto.campos(origen=fuente, formato="gguf", ruta_real=real,
                                             identidad=candidatos_auto.identidad(st),
                                             componentes=[ruta], adoptable=adoptable,
                                             explicación=explicacion),
                })
                if len(resultados) >= limite:
                    truncado = corte_global = True
                    break
            if corte_global:
                break
        if corte_global:
            break
    resultados.sort(key=lambda x: (x["fuente"].casefold(), x["nombre"].casefold(), x["ruta"].casefold()))
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "solo_lectura": True,
            "modelos": resultados, "raices": len(candidatas), "entradas_revisadas": min(visitadas, MAX_ENTRADAS),
            "truncado": truncado, "avisos": avisos}
