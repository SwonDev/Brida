"""Las conversaciones que los motores guardan en disco para no recalcular el contexto, y cuánto pueden ocupar.

Cada motor las guarda a su manera, y todos recortan solos lo más antiguo al bajarles la cuota. Brida reparte un límite
total entre los modelos y se lo pasa a cada motor al arrancar:

- `limite`: por omisión, el 5 % del disco sin dejar menos de 100 GB libres; la persona puede poner otro.
- `repartir`: lo calcula y lo deja en `conversaciones-reparto.json`. Es el único sitio que hace la cuenta; los
  lanzadores (`mcode-servidor` y su gemelo en Rust) solo leen ese archivo, así que arrancan los dos igual.
- `vaciar`: solo con el modelo apagado. Borrar un archivo que un proceso tiene abierto no libera nada; si está en marcha,
  queda apuntado y se vacía cuando se apague.

La cuota de un modelo que la persona haya fijado en sus ajustes se respeta tal cual y se descuenta del total.

A quien le toca 0 arranca sin guardar nada, así que tampoco recorta lo que ya tenía: eso lo vacía `pasada`.

Hay carpetas que nadie recorta porque su motor ya no las mira (`huerfana`). mlx-serve abre una por huella del modelo y de
su formato: al cambiar de versión estrena otra y la anterior se queda entera, fuera de su cuota. Y la de un modelo que se
quitó o que ahora usa otro motor. Splash, oMLX y MTPLX cuentan y retiran solos lo de sus versiones anteriores.

La carpeta de mlx-serve es la de fábrica, así que también puede escribir en ella un mlx-serve ajeno a Brida. De quién es
cada una lo dice el registro con el que Brida arranca el motor. La que no sale en él (`ajena`) no cuenta en el límite ni se
borra sola: se enseña y la quita la persona."""

from __future__ import annotations

import contextlib
import glob
import math
import os
import re
import subprocess
import time

from . import bibliotecas, borrado_temporales, idioma, rutas, tamano_real, util

VERSION_CONTRATO = 1
AJUSTES = rutas.estado("conversaciones-disco.json")
REPARTO = rutas.estado("conversaciones-reparto.json")
GB = 1000 ** 3
GIB = 1024 ** 3
PARTE_DEL_DISCO = 0.05
LIBRE_MINIMO = 100 * GB
# Lo que pide cada motor si hay sitio (GiB): los valores con los que Brida los ha arrancado siempre.
DESEADO_GIB = {"splash": 16, "qwegn": 16, "omlx": 20, "mtplx": 24, "mlx-serve": 8, "llamacpp": 16}
MINIMO_GIB = 2
# Splash guarda aquí también el contexto de la petición en curso: unos 5,4 GiB por cada 512K. Con menos, no la acaba.
GIB_POR_512K = 5.4
# llama.cpp guarda conversaciones solo si la ficha del modelo dice en qué carpeta, y mide su límite en MiB. Lo que no se llame
# como ellas no es suyo: la carpeta la pudo elegir la persona.
CARPETA_LLAMACPP, LIMITE_LLAMACPP = "--cache-disk", "--cache-disk-max-size"
RE_DE_LLAMACPP = re.compile(r"[0-9a-f]{16}-[0-9a-f]{32}\.cache(\.tmp)?")
RE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
RE_TAMANO = re.compile(r"(\d+(?:\.\d+)?)\s*(K|M|G|T)?i?B?", re.IGNORECASE)
_UNIDAD = {"k": 1 / 1024 ** 2, "m": 1 / 1024, "g": 1, "t": 1024}
# Todos los modelos de mlx-serve comparten una sola carpeta, que no se puede cambiar.
COMUNES = {"mlx-serve": "~/.mlx-serve/kv-cache"}
# Dentro, una por huella; con `-m…` si el modelo guarda además sus módulos. Nada con otro nombre se toca.
RE_HUELLA = re.compile(r"[0-9a-f]{16}(-m[0-9a-f]+)?")
# `{motor: {carpeta: ruta del modelo}}` de las que un motor arrancado por Brida ha dicho que abría.
HUELLAS = rutas.estado("conversaciones-huellas.json")
# Lo que escribe mlx-serve al cargar: el modelo de su orden, el que carga y la carpeta que abre si ya guardaba algo.
# Los registros llegan a decenas de MB y esto corre cada minuto: basta el final.
COLA_REGISTRO = 4 * 1024 ** 2
RE_REGISTRO = re.compile(r"\[args\] model: (?P<ruta>.+)|Context size of (?P<nombre>.+?): \d"
                         r"|\[disk-cache\] scanned \d+ persisted entries \(.*?\) at (?P<carpeta>.+)")
# Cuánto espera una huérfana sin usarse antes de irse sola, si no hace falta su sitio. La que sustituyó otra de su modelo,
# un día, por si la versión nueva del motor se deshace; las demás, lo mismo que espera Splash.
ESPERA_SUSTITUIDA_S, ESPERA_S = 86400, 14 * 86400


# ── Dónde están ───────────────────────────────────────────────────────────────────────────────────────────────
def _catalogo() -> dict:
    datos = util.leer_json(rutas.CATALOGO, None)
    datos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return {k: v for k, v in datos.items() if isinstance(v, dict)}


def _bases(motor: str, subs: list[dict]) -> list[str]:
    """Las carpetas en las que ese motor abre una por modelo."""
    datos = [b.raiz for b in bibliotecas.todas()]
    if motor == "splash":
        propias = [os.path.expanduser(str(s["datos"])) for s in subs if s.get("datos")]
        return [os.path.join(d, "cache") for d in (*propias, *(os.path.join(r, "splash") for r in datos))]
    if motor == "omlx":
        return [rutas.OMLX_SSD_CACHE, *(os.path.join(r, "omlx", "ssd-cache") for r in datos)]
    return [os.path.join(r, *{"qwegn": ("qwegn", "cache"), "mtplx": ("mtplx", "sesiones"),
                              "llamacpp": ("llamacpp", "cache")}[motor]) for r in datos]


def _carpeta_de_llamacpp(spec: dict) -> str | None:
    """Dónde guarda sus conversaciones un modelo de llama.cpp, según su ficha."""
    argumentos = [str(x) for x in spec.get("extra_args") or []]
    if _motor_de(spec) != "llamacpp" or CARPETA_LLAMACPP not in argumentos[:-1]:
        return None
    return os.path.expanduser(argumentos[argumentos.index(CARPETA_LLAMACPP) + 1])


def _guarda(spec: dict, motor: str) -> bool:
    """Si ese modelo guarda conversaciones con ese motor."""
    return _motor_de(spec) == motor and (motor != "llamacpp" or _carpeta_de_llamacpp(spec) is not None)


def _variantes(catalogo: dict) -> dict[str, list[dict]]:
    por_motor: dict[str, list[dict]] = {}
    for spec in catalogo.values():
        por_motor.setdefault(str(spec.get("motor") or ""), []).append(spec)
        suyos = spec.get("motores")
        for motor, sub in (suyos.items() if isinstance(suyos, dict) else ()):
            if isinstance(sub, dict):
                por_motor.setdefault(motor, []).append(sub)
    return por_motor


def _uso(ruta: str) -> float:
    """Cuándo se usó por última vez: los motores tocan sus archivos al leerlos y al escribirlos."""
    ultimo = 0.0
    with contextlib.suppress(OSError):
        ultimo = os.stat(ruta).st_mtime
        for entrada in os.scandir(ruta):
            ultimo = max(ultimo, entrada.stat(follow_symlinks=False).st_mtime)
            if entrada.is_dir(follow_symlinks=False):
                with contextlib.suppress(OSError):
                    ultimo = max([ultimo, *(e.stat(follow_symlinks=False).st_mtime for e in os.scandir(entrada.path))])
    return ultimo


def _sirviendo(motor: str, procesos: str) -> list[str | None]:
    """La ruta del modelo de cada proceso de ese motor, sea o no de Brida; `None` si su orden no la dice. Abierto desde una
    terminal puede salir sin la ruta del programa."""
    ordenes = [o for o in procesos.splitlines() if re.search(rf"(^|[/\s(]){re.escape(motor)}([\s)]|$)", o)]
    return [m[1] if (m := re.search(r"--model (.+?)(?= --|$)", o)) else None for o in ordenes]


def _rutas_de(motor: str, catalogo: dict) -> dict[str, str]:
    """`{ruta: modelo}` de los del catálogo que ese motor puede servir."""
    return {os.path.expanduser(str(ruta)): modelo for modelo, spec in catalogo.items()
            for ruta in (spec.get("ruta"), ((spec.get("motores") or {}).get(motor) or {}).get("ruta")) if ruta}


def _duenas(motor: str) -> dict[str, str]:
    datos = util.leer_json(HUELLAS, {})
    datos = datos.get(motor) if isinstance(datos, dict) else None
    return dict(datos) if isinstance(datos, dict) else {}


def _raices(motor: str) -> dict[str, float]:
    """`{carpeta: último uso}` de las que ese motor abre dentro de la común."""
    base = os.path.expanduser(COMUNES[motor])
    try:
        return {e.name: _uso(e.path) for e in os.scandir(base) if RE_HUELLA.fullmatch(e.name) and e.is_dir(follow_symlinks=False)}
    except OSError:
        return {}


def _del_registro(archivo: str, base: str) -> dict[str, str]:
    """`{carpeta: ruta del modelo}` según un registro. Si el proceso cargó después otro modelo, lo que sigue no se apunta."""
    with open(archivo, "rb") as f:
        f.seek(max(0, os.fstat(f.fileno()).st_size - COLA_REGISTRO))
        cola = f.read()
    if b"[disk-cache] scanned" not in cola:
        return {}
    vistas, modelo = {}, None
    for dice in RE_REGISTRO.finditer(cola.decode("utf-8", "replace")):
        if dice["ruta"]:
            modelo = dice["ruta"]
        elif dice["nombre"]:
            modelo = modelo if modelo and os.path.basename(modelo) == dice["nombre"] else None
        elif modelo and os.path.realpath(os.path.dirname(dice["carpeta"])) == base:
            vistas[os.path.basename(dice["carpeta"])] = modelo
    return vistas


def reconocer() -> None:
    """Apunta de qué modelo es cada carpeta común según los registros de los motores que arranca Brida."""
    from . import privacidad

    todo = util.leer_json(HUELLAS, {})
    todo = todo if isinstance(todo, dict) else {}
    nuevo = dict(todo)
    archivos = sorted({ruta for patron in privacidad.patrones_registros() for ruta in glob.glob(patron)})
    for motor, comun in COMUNES.items():
        raices, duenas = _raices(motor), _duenas(motor)
        for archivo in archivos if raices else ():
            with contextlib.suppress(OSError):
                duenas.update(_del_registro(archivo, os.path.realpath(os.path.expanduser(comun))))
        nuevo[motor] = {n: ruta for n, ruta in duenas.items() if n in raices}
    if nuevo != todo:
        util.guardar_json(HUELLAS, nuevo)


def _comun(motor: str, catalogo: dict) -> list[dict]:
    """La carpeta que comparten los modelos de un motor, con las que usan ahora en `propias`, y aparte cada una de las que ya
    no usa ninguno y de las que no se sabe de quién son."""
    base, raices, duenas = os.path.expanduser(COMUNES[motor]), _raices(motor), _duenas(motor)
    por_ruta = {ruta: m for ruta, m in _rutas_de(motor, catalogo).items() if _motor_de(catalogo[m]) == motor}
    # Al cambiar de versión un modelo estrena otra: la suya es la última que se usó.
    ultima = {duenas[n]: n for n in sorted(duenas.keys() & raices.keys(), key=raices.__getitem__)}
    propias, sueltas = [], []
    for nombre, uso in sorted(raices.items()):
        ruta, duena = os.path.join(base, nombre), duenas.get(nombre)
        if duena is None:
            sueltas.append({"motor": motor, "modelo": None, "ruta": ruta, "ajena": True})
        elif not catalogo or duena in por_ruta and ultima[duena] == nombre:
            propias.append(ruta)
        else:
            sueltas.append({"motor": motor, "modelo": por_ruta.get(duena) or os.path.basename(duena), "ruta": ruta, "de": duena,
                            "huerfana": True, "uso": uso,
                            "espera": ESPERA_S if ultima[duena] == nombre else ESPERA_SUSTITUIDA_S})
    return [{"motor": motor, "modelo": None, "ruta": base, "propias": propias}, *sueltas]


def carpetas(catalogo: dict | None = None) -> list[dict]:
    """`{motor, modelo, ruta}` de cada carpeta que existe; `modelo` es `None` en la que comparten todos los del motor. Las
    que nadie usa ya llevan además `huerfana`, `uso` y `espera`; las que no se sabe de quién son, `ajena`."""
    catalogo = _catalogo() if catalogo is None else catalogo
    variantes = _variantes(catalogo)
    filas = [fila for motor in COMUNES for fila in _comun(motor, catalogo)]
    for motor in DESEADO_GIB:
        if motor in COMUNES:
            continue
        for base in dict.fromkeys(_bases(motor, variantes.get(motor) or [])):
            if rutas.inaccesible(base) or not os.path.isdir(base):
                continue
            for nombre in sorted(os.listdir(base)):
                if RE_ID.fullmatch(nombre):
                    filas.append({"motor": motor, "modelo": nombre, "ruta": os.path.join(base, nombre)})
                    if catalogo and not _guarda(catalogo.get(nombre) or {}, motor):
                        filas[-1].update(huerfana=True, uso=_uso(filas[-1]["ruta"]), espera=ESPERA_S)
    vistas = {os.path.realpath(f["ruta"]) for f in filas}
    filas += [{"motor": "llamacpp", "modelo": modelo, "ruta": ruta} for modelo, spec in catalogo.items()
              if (ruta := _carpeta_de_llamacpp(spec)) and os.path.realpath(ruta) not in vistas]
    return [f for f in filas if not rutas.inaccesible(f["ruta"]) and os.path.isdir(f["ruta"])]


def _motor_de(spec: dict) -> str:
    return str(spec.get("motor_elegido") or spec.get("motor") or "")


def de_motor(motor: str) -> list[dict]:
    """Las que se van con el motor: todas menos las que quizá sean de otro programa."""
    return [c for c in carpetas() if c["motor"] == motor and not c.get("ajena")]


def contenido(fila: dict) -> list[str]:
    """Lo que guarda esa fila. La carpeta misma puede ser un enlace de la persona a otro disco, y se queda."""
    if "propias" in fila:
        return fila["propias"]
    try:
        return [os.path.join(fila["ruta"], n) for n in os.listdir(fila["ruta"])
                if fila["motor"] != "llamacpp" or RE_DE_LLAMACPP.fullmatch(n)]
    except OSError:
        return []


def borrables(fila: dict) -> list[str]:
    """Lo que hay que borrar para quitar del todo una carpeta: ella misma o, si la comparten, es un enlace o la eligió la
    persona, su contenido."""
    en_su_sitio = os.path.dirname(fila["ruta"]) in _bases(fila["motor"], []) if fila["motor"] == "llamacpp" else True
    return [fila["ruta"]] if en_su_sitio and "propias" not in fila and not os.path.islink(fila["ruta"]) else contenido(fila)


# ── Límite y reparto ──────────────────────────────────────────────────────────────────────────────────────────
def en_gib(valor) -> float | None:
    """«12G», «24GB» o 12 → 12; «512M» → 0,5; `None` si no es un tamaño."""
    if isinstance(valor, (int, float)) and not isinstance(valor, bool):
        return max(0.0, float(valor))
    encontrado = RE_TAMANO.fullmatch(str(valor or "").strip())
    if not encontrado:
        return None
    return float(encontrado[1]) * _UNIDAD[(encontrado[2] or "G").lower()]


def _de_los_argumentos(argumentos, opcion: str) -> float | None:
    lista = [str(x) for x in argumentos or []]
    return en_gib(lista[lista.index(opcion) + 1]) if opcion in lista[:-1] else None


def fijada(modelo: str, motor: str, ajustes: dict | None = None) -> float | None:
    """La cuota que la persona puso a mano a ese modelo con ese motor, en GiB."""
    ajustes = (util.leer_json(rutas.OVERRIDES, {}) or {}) if ajustes is None else ajustes
    suyo = ajustes.get(modelo) if isinstance(ajustes.get(modelo), dict) else {}
    for campos in ((suyo.get("motores") or {}).get(motor) or {}, suyo):
        valor = campos.get("cache_disco") if motor == "splash" else None
        if motor == "mlx-serve":
            valor = _de_los_argumentos(campos.get("extra_args"), "--prefix-cache-disk")
        if motor == "qwegn":
            valor = _de_los_argumentos(campos.get("extra_args"), "--ssd-cache-limit")
        if motor == "llamacpp":
            en_mib = _de_los_argumentos(campos.get("extra_args"), LIMITE_LLAMACPP)
            valor = None if en_mib is None else en_mib / 1024
        if valor is not None:
            return en_gib(valor)
    return None


def _deseado(spec: dict, motor: str) -> tuple[int, int]:
    """`(lo que pide si hay sitio, lo mínimo que le sirve)` en GiB."""
    minimo = MINIMO_GIB
    if motor == "splash":
        contexto = int(spec.get("contexto") or 262144)
        una = math.ceil(GIB_POR_512K * contexto / 524288)
        return max(DESEADO_GIB[motor], una * int(spec.get("parallel_slots") or 1)), max(minimo, una)
    return DESEADO_GIB[motor], minimo


def _disco(ruta: str) -> tuple[int, int] | None:
    """`(tamaño, libre)` en bytes del disco donde está o estaría `ruta`."""
    actual = ruta
    while not os.path.exists(actual) and actual != os.path.dirname(actual):
        actual = os.path.dirname(actual)
    try:
        info = os.statvfs(actual)
    except OSError:
        return None
    return info.f_blocks * info.f_frsize, info.f_bavail * info.f_frsize


def ajustes() -> dict:
    datos = util.leer_json(AJUSTES, {})
    return datos if isinstance(datos, dict) else {}


def limite(ocupado: int, disco: tuple[int, int] | None) -> int | None:
    """El total en GiB. Lo que ya ocupan cuenta como libre: si no, el límite bajaría al usarlo y subiría al vaciarlo."""
    elegido = ajustes().get("limite_gib")
    if isinstance(elegido, int) and not isinstance(elegido, bool) and elegido >= 0:
        return elegido
    if disco is None:
        return None
    total, libre = disco
    return max(0, int(min(total * PARTE_DEL_DISCO, libre + ocupado - LIBRE_MINIMO) // GIB))


def _piden(catalogo: dict) -> list[dict]:
    """Los modelos cuyo motor de ahora guarda conversaciones. Los de una carpeta común comparten una sola cuota."""
    from . import retencion

    fijados = util.leer_json(rutas.OVERRIDES, {}) or {}
    filas: dict[tuple[str, str | None], dict] = {}
    for modelo, spec in catalogo.items():
        motor = _motor_de(spec)
        if motor not in DESEADO_GIB or not _guarda(spec, motor):
            continue
        deseado, minimo = _deseado(spec, motor)
        fila = {"motor": motor, "modelo": None if motor in COMUNES else modelo, "deseado": deseado, "minimo": minimo,
                "fijada": fijada(modelo, motor, fijados), "uso": retencion.ultimo_uso(modelo) or 0}
        previa = filas.get((motor, fila["modelo"]))
        if previa:
            fila = {**fila, "uso": max(previa["uso"], fila["uso"]),
                    "fijada": max((x for x in (previa["fijada"], fila["fijada"]) if x is not None), default=None)}
        filas[(motor, fila["modelo"])] = fila
    return sorted(filas.values(), key=lambda f: (-f["uso"], f["motor"], f["modelo"] or ""))


def clave(motor: str, modelo: str | None) -> str:
    return motor if modelo is None else f"{motor}/{modelo}"


def calcular_reparto(piden: list[dict], total: int | None) -> dict[str, int]:
    """La cuota de cada uno en GiB; 0 es no guardar. Lo fijado va primero. El resto se reparte en proporción a lo que
    pide cada uno y, si no llega ni a los mínimos, se quedan sin guardar los que hace más que no se usan.

    Una cuota fijada que no es un número entero de GiB cuenta en el total y no sale: sin ella, el lanzador deja la orden
    con lo que escribió la persona («512M»). En una carpeta común sale redondeada hacia arriba, porque sin ella los demás
    modelos no tendrían límite."""
    fijadas = {clave(f["motor"], f["modelo"]): f["fijada"] for f in piden if f["fijada"] is not None}
    cuotas = {k: math.ceil(v) for k, v in fijadas.items() if v == int(v) or k in COMUNES}
    libres = [f for f in piden if f["fijada"] is None]
    if total is None:
        return {**cuotas, **{clave(f["motor"], f["modelo"]): f["deseado"] for f in libres}}
    resto = max(0, total - sum(fijadas.values()))
    while libres and sum(f["minimo"] for f in libres) > resto:
        fuera = libres.pop()
        cuotas[clave(fuera["motor"], fuera["modelo"])] = 0
    piden_mas = sum(f["deseado"] - f["minimo"] for f in libres)
    sobra = resto - sum(f["minimo"] for f in libres)
    parte = min(1.0, sobra / piden_mas) if piden_mas > 0 else 0.0
    for f in libres:
        cuotas[clave(f["motor"], f["modelo"])] = f["minimo"] + int((f["deseado"] - f["minimo"]) * parte)
    return cuotas


def _ocupado(filas: list[dict]) -> int:
    return tamano_real.liberable(*(p for f in filas if not f.get("ajena") for p in contenido(f)))


def _disco_de_las_conversaciones(filas: list[dict]) -> tuple[int, int] | None:
    return _disco(filas[0]["ruta"] if filas else rutas.NVME)


def repartir(catalogo: dict | None = None) -> dict:
    """Calcula el reparto y lo guarda si cambia; lo usan los motores en su próximo arranque."""
    catalogo = _catalogo() if catalogo is None else catalogo
    if not catalogo:   # sin catálogo no se sabe quién pide: vale el último reparto
        return util.leer_json(REPARTO, {}) or {}
    filas = carpetas(catalogo)
    total = limite(_ocupado(filas), _disco_de_las_conversaciones(filas))
    reparto = {"version": 1, "limite_gib": total, "cuotas": calcular_reparto(_piden(catalogo), total)}
    if util.leer_json(REPARTO, None) != reparto:
        util.guardar_json(REPARTO, reparto)
    return reparto


def _omlx_a_mano() -> bool:
    """La cuota de oMLX puesta por la persona en el entorno, para todos sus modelos: manda sobre el reparto."""
    return bool(os.environ.get("BRIDA_OMLX_CACHE_MAX"))


def cuota(motor: str, modelo: str) -> int | None:
    """Lo que puede guardar en su próximo arranque, en GiB; `None` si no hay reparto y vale lo de siempre."""
    datos = util.leer_json(REPARTO, None)
    cuotas = datos.get("cuotas") if isinstance(datos, dict) else None
    valor = cuotas.get(clave(motor, None if motor in COMUNES else modelo)) if isinstance(cuotas, dict) else None
    return valor if isinstance(valor, int) and not isinstance(valor, bool) and valor >= 0 else None


def aplicar_cuota(modelo: str, orden: list[str]) -> list[str]:
    """La orden de arranque de un motor con la cuota que le toca. El motor se reconoce por sus opciones; con otro, o sin
    reparto, la orden queda igual. Con cuota 0 el motor arranca sin guardar nada."""
    orden = [*orden]

    def tras(opcion: str) -> int | None:
        return orden.index(opcion) + 1 if opcion in orden[:-1] else None

    def quitar(opcion: str, con_valor: bool = True) -> None:
        if opcion in orden:
            i = orden.index(opcion)
            del orden[i:i + 1 + con_valor]

    if i := tras("--max-cache-disk"):
        gib = cuota("splash", modelo)
        if gib is not None:
            orden[i] = f"{gib}G" if gib else "0"
        if gib == 0:
            quitar("--persistent-cache", False)
            quitar("--cache-dir")
    elif i := tras("--ssd-session-cache-max-size"):
        gib = cuota("mtplx", modelo)
        if gib:
            orden[i] = f"{gib}GB"
        elif gib == 0:
            orden[tras("--ssd-session-cache")] = "off"
    elif i := tras("--paged-ssd-cache-max-size"):
        gib = None if _omlx_a_mano() else cuota("omlx", modelo)
        if gib:
            orden[i] = f"{gib}GB"
        elif gib == 0:
            quitar("--paged-ssd-cache-dir")
            quitar("--paged-ssd-cache-max-size")
            orden.append("--no-cache")
    elif i := tras("--prefix-cache-disk"):
        gib = cuota("mlx-serve", modelo)
        if gib is not None:
            orden[i] = f"{gib}GB" if gib else "0"
    elif i := tras(CARPETA_LLAMACPP):
        gib = cuota("llamacpp", modelo)
        if gib is not None:
            quitar(LIMITE_LLAMACPP)
            orden[(en := tras(CARPETA_LLAMACPP) + 1):en] = [LIMITE_LLAMACPP, str(gib * 1024)]
        if gib == 0:
            quitar(LIMITE_LLAMACPP)
            quitar(CARPETA_LLAMACPP)
    elif "--max-concurrent-sessions" in orden and tras("--cache-dir"):
        gib = cuota("qwegn", modelo)
        if gib is not None and (i := tras("--ssd-cache-limit")):
            orden[i] = str(gib)
        elif gib is not None:
            en = tras("--cache-dir") + 1
            orden[en:en] = ["--ssd-cache-limit", str(gib)]
    return orden


# ── Vaciar ────────────────────────────────────────────────────────────────────────────────────────────────────
def en_marcha(fila: dict, procesos: str | None = None) -> bool:
    """¿Hay un motor en marcha con esa carpeta? Sin poder mirarlo, se da por hecho que sí."""
    from . import motores

    if procesos is None:
        try:
            procesos = motores._listar_procesos()
        except (OSError, subprocess.SubprocessError):
            return True
    if fila["motor"] in COMUNES:   # la carpeta no sale en su orden: solo se descarta otro modelo de Brida
        otros = _rutas_de(fila["motor"], _catalogo()).keys() - {fila["de"]} if fila.get("huerfana") else set()
        return any(ruta not in otros for ruta in _sirviendo(fila["motor"], procesos))
    return any(re.search(re.escape(ruta) + r"(/|\s|$)", procesos, re.M)
               for ruta in {fila["ruta"], os.path.realpath(fila["ruta"])})


def _pendientes() -> list[str]:
    valor = ajustes().get("por_vaciar")
    return [r for r in valor if isinstance(r, str)] if isinstance(valor, list) else []


def _apuntar(cambio) -> None:
    with util.cerrojo(AJUSTES + ".lock"):
        datos = ajustes()
        cambio(datos)
        util.guardar_json(AJUSTES, datos)


def _vaciar_ya(fila: dict) -> int:
    dentro = borrables(fila) if fila.get("huerfana") or fila.get("ajena") else contenido(fila)
    ocupaba = tamano_real.liberable(*dentro)
    for p in dentro:
        borrado_temporales.borrar_arbol(p)
    return ocupaba


def vaciar(ruta: str) -> int | None:
    """Vacía una carpeta de conversaciones y devuelve lo que ocupaba; `None` si su modelo está en marcha y se hará
    cuando se apague."""
    fila = next((c for c in carpetas() if c["ruta"] == ruta), None)
    if fila is None:
        raise ValueError(idioma.texto("conversaciones_no_estan"))
    if en_marcha(fila):
        _apuntar(lambda d: d.update(por_vaciar=sorted({*_pendientes(), ruta})))
        return None
    _apuntar(lambda d: d.update(por_vaciar=[r for r in _pendientes() if r != ruta]))
    return _vaciar_ya(fila)


def quitar_modelo(modelo: str) -> int:
    """Lo que guardó un modelo que se elimina. Devuelve lo que ocupaba."""
    total = 0
    for fila in carpetas():
        if fila["modelo"] == modelo and not en_marcha(fila):
            total += tamano_real.liberable(*borrables(fila))
            for ruta in borrables(fila):
                borrado_temporales.borrar_arbol(ruta)
    return total


def retirar_huerfanas(reparto: dict) -> int:
    """Quita las que ya han esperado y, si el total o el de su motor pasa del límite, también las demás, empezando por la que
    hace más que no se usa. Devuelve lo que ocupaban."""
    filas = carpetas()
    sobran = sorted((f for f in filas if f.get("huerfana") and not en_marcha(f)
                     and not (f["motor"] == "omlx" and _omlx_a_mano())), key=lambda f: f["uso"])
    if not sobran:
        return 0
    cuotas, total = reparto.get("cuotas") or {}, reparto.get("limite_gib")
    ocupan = {m: _ocupado([f for f in filas if f["motor"] == m]) for m in COMUNES}
    topes = {m: cuotas[m] * GIB for m in COMUNES if m in cuotas}
    ocupado, quitado = _ocupado(filas), 0
    for fila in sobran:
        motor = fila["motor"]
        no_cabe = total is not None and ocupado > total * GIB or motor in topes and ocupan[motor] > topes[motor]
        # reloj: sin saber su edad no se borra
        if no_cabe or time.time() - fila["uso"] > fila["espera"]:
            bytes_ = _vaciar_ya(fila)
            ocupado, quitado = ocupado - bytes_, quitado + bytes_
            if motor in ocupan:
                ocupan[motor] -= bytes_
    return quitado


def pasada() -> None:
    """Lo periódico: apunta qué carpeta usa cada modelo, vacía lo que esperaba a que se apagara el suyo, rehace el reparto,
    vacía a quien le toca 0 y retira las huérfanas."""
    reconocer()
    esperan = _pendientes()
    if esperan:
        existen = {c["ruta"]: c for c in carpetas()}
        for ruta in esperan:
            if ruta not in existen:
                _apuntar(lambda d, r=ruta: d.update(por_vaciar=[x for x in _pendientes() if x != r]))
            elif not en_marcha(existen[ruta]):
                vaciar(ruta)
    reparto = repartir()
    retirar_huerfanas(reparto)
    cuotas = reparto.get("cuotas") or {}
    for fila in carpetas():
        if fila["motor"] == "omlx" and _omlx_a_mano():
            continue
        if fila.get("ajena"):
            continue
        if cuotas.get(clave(fila["motor"], fila["modelo"])) == 0 and contenido(fila) and not en_marcha(fila):
            _vaciar_ya(fila)


# ── Contrato ──────────────────────────────────────────────────────────────────────────────────────────────────
def estado() -> dict:
    """`conversaciones --json`."""
    from . import motores

    catalogo, registro = _catalogo(), motores.registro()
    filas = carpetas(catalogo)
    disco = _disco_de_las_conversaciones(filas)
    reparto = repartir(catalogo)
    cuotas, esperan = reparto.get("cuotas") or {}, set(_pendientes())
    try:
        procesos = motores._listar_procesos()
    except (OSError, subprocess.SubprocessError):
        procesos = None
    salida = []
    for f in filas:
        spec = catalogo.get(f["modelo"]) or {}
        suya = fijada(f["modelo"], f["motor"]) if f["modelo"] is not None else None
        salida.append({
            "ruta": f["ruta"], "motor": f["motor"], "nombre_motor": (registro.get(f["motor"]) or {}).get("nombre") or f["motor"],
            "modelo": f["modelo"], "nombre": spec.get("nombre") or f["modelo"],
            "bytes": tamano_real.liberable(*contenido(f)),
            "limite_gib": None if f.get("huerfana") or f.get("ajena") else cuotas.get(clave(f["motor"], f["modelo"]), suya),
            "fijado": suya is not None and not f.get("huerfana"), "huerfana": bool(f.get("huerfana")),
            "ajena": bool(f.get("ajena")),
            "sin_modelo": f["modelo"] is not None and bool(catalogo) and f["modelo"] not in catalogo,
            "en_marcha": en_marcha(f, procesos), "por_vaciar": f["ruta"] in esperan})
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "limite_gib": limite(_ocupado(filas), disco) if reparto.get("limite_gib") is None else reparto["limite_gib"],
            "automatico": ajustes().get("limite_gib") is None,
            "bytes": sum(x["bytes"] for x in salida if not x["ajena"]), "disco": {"bytes": disco[0], "libre": disco[1]} if disco else None,
            "conversaciones": sorted(salida, key=lambda x: (-x["bytes"], x["motor"], x["modelo"] or ""))}


def fijar_limite(valor: str) -> dict:
    """`conversaciones limite <auto|GiB> --json`. Vale desde el próximo arranque de cada modelo."""
    if valor != "auto" and not re.fullmatch(r"\d{1,5}", valor):
        return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": idioma.texto("conversaciones_limite_entrada")}}

    def cambio(datos: dict) -> None:
        datos.pop("limite_gib", None)
        if valor != "auto":
            datos["limite_gib"] = int(valor)

    _apuntar(cambio)
    return estado()


def despachar(argv: list[str]) -> dict | None:
    if argv == ["--json"]:
        return estado()
    if len(argv) == 3 and argv[0] == "limite" and argv[2] == "--json":
        return fijar_limite(argv[1])
    return None
