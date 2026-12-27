#!/usr/bin/env python3
"""Suite completa del backend, aislada por archivo.

Cada archivo de pruebas se ejecuta en su propio subproceso con su propia raíz temporal: un BRIDA_TMP
fresco bajo pruebas-gestor, y dentro su HOME y su GESTOR_PRUEBA. Ningún archivo comparte estado con otro
(catálogo, trabajos, medidas y llavero) ni ve los temporales de otro. Nunca escribe en el estado real: si rutas.py rechaza el aislamiento, el
subproceso devuelve código != 0 y el runner lo reporta como fallo.

Se trata «todo omitido» como fallo: si un archivo reporta tests pero ninguno se ejecuta
(todos omitidos), el runner lo cuenta como fallo. Al terminar un archivo se borra su raíz temporal
con todo lo que dejaron él y sus subprocesos; nunca se tocan las de otras suites que trabajan en
pruebas-gestor a la vez. Si el archivo falla, su raíz se conserva para depurar.

Guardia de aislamiento: ver guarda_pruebas.py. Antes de la suite, una autocomprobación
sobre raíces señuelo del temporal verifica que la guardia detecta una escritura de la suite y no atribuye
una ajena; si fallan, no se ejecuta nada. Las raíces reales solo se observan (lectura de metadatos): la
guarda no escribe ni borra en ellas. Un cambio atribuido a la suite falla su archivo; uno no atribuible
se informa y no falla.

Uso:
  python3.12 gestor_modelos/suite_pruebas.py [--repetir N] [--orden {normal|aleatorio}]
                                              [--seed N] [--archivos a,b,c]
"""
from __future__ import annotations

import argparse
import errno
import atexit
import os
import random
import re
import shutil
import signal
import sys
import tempfile
import time
from pathlib import Path

LIB = Path(__file__).resolve().parents[1]
PRUEBAS = LIB / "gestor_modelos" / "pruebas"
# Higiene de bytecode: la pasada falla si deja .pyc bajo el árbol bajo prueba (las guardas del runner y la
# variable de los subprocesos son lo que los evita). Se fotografía antes de importar nada: lo que ya estaba
# no lo deja esta pasada, y así un árbol con .pyc de escritores ajenos no falla una corrida limpia.
_PYC_ANTES = frozenset(str(p) for p in LIB.rglob("*.pyc"))


def ruta_brida_tmp(entorno: dict[str, str], raiz_checkout: str | os.PathLike) -> str:
    """El runner nunca deduce su sandbox del troncal de datos del usuario."""
    configurada = entorno.get("BRIDA_TMP")
    return os.path.abspath(configurada) if configurada else str(Path(raiz_checkout).resolve() / "tmp")


def validar_raiz_temporal(ruta: str | os.PathLike, tabla_montajes=None) -> str:
    """Rechaza raíces en SMB/NFS antes de crear directorios o lanzar pruebas."""
    from gestor_modelos import almacenamiento_config

    candidata = os.path.abspath(os.fspath(ruta))
    tabla = almacenamiento_config.montajes() if tabla_montajes is None else tabla_montajes
    tabla = tabla or []
    candidatos = []
    for montaje in tabla:
        punto = montaje.get("punto") or montaje.get("mntonname")
        if not punto:
            continue
        try:
            if os.path.commonpath((candidata, os.path.abspath(punto))) == os.path.abspath(punto):
                candidatos.append((len(os.path.abspath(punto)), montaje))
        except ValueError:
            continue
    if candidatos:
        montaje = max(candidatos, key=lambda par: par[0])[1]
        tipo = (montaje.get("tipo") or montaje.get("f_fstypename") or "").lower()
        if tipo in {"smbfs", "nfs"}:
            raise RuntimeError(f"BRIDA_TMP no puede estar en un volumen {tipo}: {candidata}")
    elif tabla_montajes is None:
        from pathlib import Path
        statfs = almacenamiento_config._leer_statfs(Path(candidata))
        tipo = almacenamiento_config._texto_statfs(statfs.f_fstypename).lower() if statfs is not None else ""
        if tipo in {"smbfs", "nfs"}:
            raise RuntimeError(f"BRIDA_TMP no puede estar en un volumen {tipo}: {candidata}")
        if statfs is None:
            raise RuntimeError(f"No se pudo verificar con statfs el sistema de archivos de BRIDA_TMP: {candidata}")
    return candidata


# La GPU fija: ninguna prueba llama a `system_profiler`, que pregunta a WindowServer (una ráfaga lo tumbó).
os.environ.setdefault("BRIDA_HARDWARE_GPU", "40,metal4")
# Los programas que haya abiertos en este Mac no cuentan: cada prueba dice cuáles mira.
os.environ.setdefault("BRIDA_PROGRAMAS_PRUEBA", "")
# La memoria del Mac de las pruebas: la leen el gancho y el `sysctl` de `equipo_fijo`.
os.environ.setdefault("GESTOR_PRUEBA_RAM", str(128 * 1024**3))
_BRIDA_TMP_EXPLICITA = bool(os.environ.get("BRIDA_TMP"))
if not _BRIDA_TMP_EXPLICITA:
    os.environ["BRIDA_TMP"] = ruta_brida_tmp(os.environ, LIB.parent)
# Sin BRIDA_TMP, la raíz local del checkout se valida antes de crear sandboxes.
# GESTOR_PRUEBA_RAIZ heredada aborta el import de rutas sin GESTOR_PRUEBA (RuntimeError), así
# que también se quita al arrancar: cada subproceso recibe la que fija la propia suite
# (ejecutar_archivo), nunca una heredada del entorno que lanzó la suite.
for _var in ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS", "GESTOR_PRUEBA_RAIZ", "GESTOR_NVME_PRUEBA",
             "BRIDA_PRESION_PRUEBA"):
    os.environ.pop(_var, None)
# La suite no deja .pyc en el árbol bajo prueba, se lance con o sin PYTHONDONTWRITEBYTECODE:
# esto cubre las importaciones del propio runner; los subprocesos ya llevan -P y la variable.
sys.dont_write_bytecode = True
sys.path.insert(0, str(LIB))
from gestor_modelos import borrado_temporales  # noqa: E402
from gestor_modelos import identidad  # noqa: E402
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import puertos_prueba  # noqa: E402
from gestor_modelos import guarda_pruebas as guarda  # noqa: E402


def descubrir() -> list[str]:
    return sorted(p.stem for p in PRUEBAS.glob("test_*.py"))


def crear_temporal_en(base: str, prefijo: str) -> str:
    """Reintenta si otra suite retiró el padre vacío entre `makedirs` y `mkdtemp`."""
    ultimo_error: FileNotFoundError | None = None
    for _ in range(3):
        try:
            os.makedirs(base, exist_ok=True)
            return tempfile.mkdtemp(prefix=prefijo, dir=base)
        except FileNotFoundError as error:
            if os.path.lexists(base) and not os.path.isdir(base):
                raise
            ultimo_error = error
    assert ultimo_error is not None
    raise ultimo_error


def sandbox_fresco(tag: str) -> str:
    """Raíz temporal de un archivo: su BRIDA_TMP."""
    return crear_temporal_en(rutas.NVME_PRUEBAS, f"suite-{tag}-")


def _limpiar_casa_aislada(casa: str, base: str, brida_tmp: str) -> None:
    """Borra la casa temporal creada por este runner y su raíz propia si quedó vacía."""
    shutil.rmtree(casa, ignore_errors=True)
    borrado_temporales.borrar_carpeta_vacia(base, brida_tmp)


def _limpiar_carpeta_guarda(carpeta_guarda: str, base_guarda: str, brida_tmp: str) -> None:
    """Borra la carpeta de trabajo de la guardia y su raíz propia si quedó vacía."""
    guarda.borrar_carpeta_guarda(carpeta_guarda)
    borrado_temporales.borrar_carpeta_vacia(base_guarda, brida_tmp)


def preparar_casa_aislada() -> str:
    """Casa temporal de esta corrida: HOME de todos los subprocesos. Nace vacía, como en un Mac recién instalado: las
    órdenes de Brida se resuelven junto al paquete bajo prueba y la casa real no se ve ni se escribe."""
    brida_tmp = os.path.abspath(rutas.BRIDA_TMP)
    os.makedirs(brida_tmp, exist_ok=True)
    base = tempfile.mkdtemp(prefix=f"casas-prueba-{os.getpid()}-", dir=brida_tmp)
    casa = None
    try:
        casa = tempfile.mkdtemp(prefix="casa-", dir=base)
        atexit.register(_limpiar_casa_aislada, casa, base, brida_tmp)
        return casa
    except BaseException:
        if casa is not None:
            shutil.rmtree(casa, ignore_errors=True)
        borrado_temporales.borrar_carpeta_vacia(base, brida_tmp)
        raise


def preparar_carpeta_guarda() -> tuple[str, str]:
    """Crea una raíz propia por runner/PID para la guardia y su carpeta de trabajo hija."""
    brida_tmp = os.path.abspath(rutas.BRIDA_TMP)
    os.makedirs(brida_tmp, exist_ok=True)
    base_guarda = tempfile.mkdtemp(prefix=f"guarda-prueba-{os.getpid()}-", dir=brida_tmp)
    carpeta_guarda = os.path.join(base_guarda, str(os.getpid()))
    try:
        os.mkdir(carpeta_guarda)
        atexit.register(_limpiar_carpeta_guarda, carpeta_guarda, base_guarda, brida_tmp)
        return base_guarda, carpeta_guarda
    except BaseException:
        _limpiar_carpeta_guarda(carpeta_guarda, base_guarda, brida_tmp)
        raise


def retirar_directorio_vacio(ruta: str) -> None:
    """Retira solo el directorio indicado si quedó vacío; nunca recorre sandboxes de otra ejecución."""
    try:
        os.rmdir(ruta)
    except FileNotFoundError:
        # Otro runner pudo retirar el directorio vacío entre la comprobación y rmdir.
        return
    except OSError as error:
        motivo = ("sigue teniendo contenido" if error.errno in (errno.ENOTEMPTY, errno.EEXIST)
                  else str(error))
        print(f"AVISO: se conserva el directorio temporal {ruta}: {motivo}", file=sys.stderr)


# Variables que un subproceso de pruebas nunca hereda: GESTOR_PRUEBA, GESTOR_PRUEBA_RAIZ y
# BRIDA_PRESION_PRUEBA las fija `ejecutar_archivo` para cada archivo (la presión de prueba, en 1), y
# UNIFICADA_KEYCHAIN_SERVICIO haría que `unificada_control._token()` lanzara `/usr/bin/security
# find-generic-password` contra la lista de llaveros real del usuario.
VARIABLES_SIN_HEREDAR = ("GESTOR_PRUEBA", "GESTOR_PRUEBA_RAIZ", "GESTOR_NVME_PRUEBA", "GESTOR_TEST_INTERNO",
                         "UNIFICADA_KEYCHAIN_SERVICIO", "BRIDA_PRESION_PRUEBA")


def entorno_base(variables: dict[str, str]) -> dict[str, str]:
    """Entorno que recibe cada subproceso de pruebas, sin las variables que la suite fija o prohíbe."""
    return {k: v for k, v in variables.items() if k not in VARIABLES_SIN_HEREDAR}


# Módulos cuyas pruebas necesitan que la biblioteca de modelos exista al operar: la suite les da una
# biblioteca temporal dentro del sandbox del propio archivo, de modo que corren igual con o sin el volumen
# del usuario montado. El resto trabaja bajo el aislamiento de GESTOR_PRUEBA o parchea sus raíces en el
# setUp de la prueba; los envoltorios de subproceso (b19, b20, b27, magenta) pasan su propia biblioteca
# temporal al subproceso interno.
MODULOS_CON_BIBLIOTECA = frozenset({
    "test_motor_autointeg",
    "test_descripcion_modelo",
    "test_almacenamiento_cache",
    "test_app_ejecutar",
    "test_avisos_cero_01",
    "test_seedvc",
    "test_descarga_aislada",
    "test_e2e_correcciones",
    "test_motores_al_dia_01",
})


# Lo que el Mac de las pruebas tiene libre como mínimo: si solo se fijara la memoria total, en un Mac con poca libre los
# planes que caben de sobra en uno de 128 GB dirían que no caben.
LIBRE_MINIMA = 64 * 1024**3
ORDENES_DEL_EQUIPO = {
    "sysctl": '#!/bin/sh\n[ "$*" != "-n hw.memsize" ] || { echo "$GESTOR_PRUEBA_RAM"; exit; }\nexec /usr/sbin/sysctl "$@"\n',
    "vm_stat": f"""#!/bin/sh
[ $# -eq 0 ] || exec /usr/bin/vm_stat "$@"
/usr/bin/vm_stat | /usr/bin/awk '
    /page size of/ {{ for (i = 1; i < NF; i++) if ($i == "of") minimo = int({LIBRE_MINIMA} / $(i + 1)) }}
    /^Pages free:/ && $3 + 0 < minimo {{ printf "Pages free: %d.\\n", minimo; next }}
    {{ print }}'
""",
}


def equipo_fijo(hook_dir: str) -> str:
    """Carpeta con el `sysctl` y el `vm_stat` del Mac de las pruebas, para lo que los busca por el PATH: la memoria fijada
    y sitio libre en ella. Lo demás lo contestan los de macOS."""
    carpeta = os.path.join(hook_dir, "bin")
    os.makedirs(carpeta, exist_ok=True)
    for nombre, guion in ORDENES_DEL_EQUIPO.items():
        orden = os.path.join(carpeta, nombre)
        if not os.path.exists(orden):
            with open(orden, "w", encoding="utf-8") as f:
                f.write(guion)
            os.chmod(orden, 0o755)
    return carpeta


def ejecutar_archivo(modulo: str, sandbox: str, base_env: dict, hook_dir: str, registro: str, carpeta: str):
    env = entorno_base(base_env)
    env["BRIDA_TMP"] = sandbox
    env["HOME"] = os.path.join(sandbox, "casa")
    gestor_prueba = os.path.join(sandbox, "pruebas-gestor", "s")   # corto: hay rutas de socket con límite
    env["GESTOR_PRUEBA"] = gestor_prueba
    env["BRIDA_PRESION_PRUEBA"] = "1"
    # Las pruebas comparan los textos en español, esté como esté este Mac; la que mira otro idioma lo pide ella.
    for variable in ("LC_ALL", "LC_MESSAGES", "BRIDA_IDIOMA_ORDEN", "BRIDA_IDIOMA_PERSONA"):
        env.pop(variable, None)
    env["LANG"] = "es_ES.UTF-8"
    env["PATH"] = equipo_fijo(hook_dir) + os.pathsep + env.get("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
    env["PYTHONPATH"] = str(LIB)
    # TODA la suite usa una raíz dentro del sandbox: ninguna prueba abre el volumen real, ni siquiera para
    # leerlo. La guardia del hook falla el archivo si se abre algo bajo /Volumes.
    nvme_prueba = os.path.join(gestor_prueba, "nvme")
    if os.path.isdir(sandbox):
        os.makedirs(nvme_prueba, exist_ok=True)
        os.makedirs(env["HOME"], exist_ok=True)
    env["GESTOR_PRUEBA_RAIZ"] = nvme_prueba
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env[identidad.VARIABLE_ANTERIORES] = str(PRUEBAS / "fixtures" / "nombres_anteriores.json")
    env = guarda.entorno_vigilado(env, hook_dir, registro)
    t0 = time.time()
    proc, pgid, muestreados = guarda.ejecutar_vigilado(
        [sys.executable, "-P", "-m", "unittest", f"gestor_modelos.pruebas.{modulo}", "-v"],
        env, str(LIB), carpeta, modulo)
    return proc, pgid, muestreados, time.time() - t0


def resumen_salida(proc) -> str:
    texto = (proc.stderr or proc.stdout or "").strip()
    lineas = [linea for linea in texto.splitlines() if linea.strip()]
    inicio = next((i for i, linea in enumerate(lineas) if linea.startswith("Ran ")), None)
    if inicio is None:
        return "sin salida reconocible"
    tail = lineas[inicio:inicio + 4]
    resultado = tail[-1] if tail else lineas[-1]
    return resultado.strip()


def analizar(proc) -> dict:
    """Recuento de tests del subproceso (Ran N tests) y de los omitidos (skipped=N).

    Una envoltura `TestEnSubproceso` imprime una línea `INTERNO: Ran N tests (omitidos=M)` con el
    recuento REAL de los tests internos del subproceso aislado (el proceso externo solo cuenta la
    envoltura). Esta línea manda; si no existe (archivos sin envoltura), se usa la salida externa.
    """
    traza_omision = next((line.strip() for line in (proc.stdout or "").splitlines()
                          if line.startswith("INTERNO: LLAVERO TEMPORAL OMITIDO:")), None)
    m_int = re.search(r"^INTERNO: Ran (\d+) tests?\s*\(omitidos=(\d+)\)", proc.stdout or "", re.MULTILINE)
    if m_int:
        total = int(m_int.group(1))
        omitidos = int(m_int.group(2))
        return {"total": total, "omitidos": omitidos, "ejecutados": max(total - omitidos, 0),
                "traza_omision_lavero": traza_omision}
    texto = (proc.stderr or proc.stdout or "")
    total = 0
    m = re.search(r"^Ran (\d+) tests?", texto, re.MULTILINE)
    if m:
        total = int(m.group(1))
    omitidos = 0
    m2 = re.search(r"skipped=(\d+)", texto)
    if m2:
        omitidos = int(m2.group(1))
    return {"total": total, "omitidos": omitidos, "ejecutados": max(total - omitidos, 0),
            "traza_omision_lavero": traza_omision}


def limpiar_sandbox(sandbox: str) -> int:
    """Borra la raíz temporal que este runner creó para el archivo actual, también lo inmutable. Devuelve cuántas eliminó."""
    if not os.path.isdir(sandbox):
        return 0
    borrado_temporales.borrar_arbol(sandbox)
    return 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Suite completa del backend aislada por archivo")
    ap.add_argument("--repetir", type=int, default=1, metavar="N",
                    help="número de ejecuciones completas (defecto: 1)")
    ap.add_argument("--orden", choices=("normal", "aleatorio"), default="normal",
                    help="orden de los archivos (defecto: normal)")
    ap.add_argument("--seed", type=int, default=20261128, metavar="N",
                    help="semilla para el orden aleatorio (defecto: 20261128)")
    ap.add_argument("--archivos", default=None, metavar="a,b,c",
                    help="solo estos archivos (separados por comas, sin prefijo test_)")
    args = ap.parse_args()
    try:
        validar_raiz_temporal(rutas.BRIDA_TMP)
    except (OSError, RuntimeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    # SIGTERM/SIGHUP no ejecutan el `finally` por defecto: se convierten en SystemExit para limpiar siempre.
    for senal in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(senal, lambda signo, _marco: sys.exit(128 + signo))

    archivos = descubrir()
    if args.archivos:
        pedidos = {a.strip().removeprefix("test_") for a in args.archivos.split(",") if a.strip()}
        archivos = [a for a in archivos if a.removeprefix("test_") in pedidos or a in pedidos]
        desconocidos = pedidos - {a.removeprefix("test_") for a in archivos}
        if desconocidos or not archivos:   # un nombre mal escrito no puede pasar por una prueba en verde
            print(f"no existen estos archivos de prueba: {', '.join(sorted(desconocidos)) or args.archivos}", file=sys.stderr)
            return 2

    # La preexistencia protege la raíz deducida por defecto; una raíz explícita se conserva siempre.
    tmp_predeterminado_preexistente = (
        not _BRIDA_TMP_EXPLICITA and os.path.lexists(rutas.BRIDA_TMP)
    )
    pruebas_preexistente = os.path.lexists(rutas.NVME_PRUEBAS)

    # Bloque de puertos propio: sin él, dos suites a la vez chocan en los mismos puertos. Los subprocesos heredan la
    # base reservada en GESTOR_PUERTOS_PRUEBA_BASE, así que todas sus pruebas usan ese bloque.
    try:
        bloque_base, candado_puertos = puertos_prueba.reservar()
    except (RuntimeError, TimeoutError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    os.environ["GESTOR_PUERTOS_PRUEBA_BASE"] = str(bloque_base)
    print(f"Bloque de puertos de prueba: {bloque_base}-{bloque_base + puertos_prueba.TAMANO - 1}")
    brida_tmp = os.path.abspath(rutas.BRIDA_TMP)
    casa = preparar_casa_aislada()
    base_casa = os.path.dirname(casa)
    os.environ["HOME"] = casa
    if guarda.MODO_AISLADO:
        casa_real = os.path.realpath(casa)
        if guarda.CASA == casa_real:
            _limpiar_casa_aislada(casa, base_casa, brida_tmp)
            puertos_prueba.liberar(candado_puertos)
            print(
                f"error: {guarda.VARIABLE_CASA_AISLADA} no puede coincidir con HOME aislado ({casa_real})",
                file=sys.stderr,
            )
            return 2
    base_guarda, carpeta_guarda = preparar_carpeta_guarda()
    try:
        return _correr(args, archivos, carpeta_guarda)
    finally:
        _limpiar_carpeta_guarda(carpeta_guarda, base_guarda, brida_tmp)
        _limpiar_casa_aislada(casa, base_casa, brida_tmp)
        puertos_prueba.liberar(candado_puertos)
        if not pruebas_preexistente:
            retirar_directorio_vacio(rutas.NVME_PRUEBAS)
        if not _BRIDA_TMP_EXPLICITA and not tmp_predeterminado_preexistente:
            retirar_directorio_vacio(rutas.BRIDA_TMP)


def _correr(args, archivos: list[str], carpeta_guarda: str) -> int:
    hook_dir = guarda.instalar_hook(carpeta_guarda)
    print("Guardia: autocomprobación sobre raíces señuelo del temporal...")
    errores, avisos = guarda.verificar_canarios(carpeta_guarda, hook_dir)
    for aviso in avisos:
        print(f"AVISO  {aviso}")
    if errores:
        for error in errores:
            print(f"FALLO  {error}")
        print("Guardia NO verificada: la suite no se ejecuta.", file=sys.stderr)
        return 2
    if guarda.MODO_AISLADO:
        print(f"Guardia aislada ({guarda.VARIABLE_CASA_AISLADA}): observando {guarda.CASA} "
              f"({len(guarda.RAICES)} raíces señuelo verificadas, sin HOME real).")
    else:
        print(f"Guardia verificada: {len(guarda.RAICES)} raíces señuelo, sin fallos.")
    base_env = entorno_base(os.environ)

    fallos = 0
    violaciones = 0
    no_atribuibles = 0
    total_tests = 0
    total_ejecutados = 0
    total_omitidos = 0
    total_limpiados = 0
    for intento in range(args.repetir):
        rng = random.Random(f"{args.seed}-{intento}")
        orden = list(archivos)
        if args.orden == "aleatorio":
            rng.shuffle(orden)
        print(f"\n=== Ejecución {intento + 1}/{args.repetir} "
              f"({args.orden}, {len(orden)} archivos) ===")
        guarda_antes = guarda.fotografiar()
        for modulo in orden:
            sandbox = sandbox_fresco(modulo.removeprefix("test_"))
            registro = os.path.join(carpeta_guarda, f"registro-{intento}-{modulo}.log")
            try:
                proc, pgid, muestreados, dt = ejecutar_archivo(modulo, sandbox, base_env, hook_dir,
                                                               registro, carpeta_guarda)
            except Exception as e:
                print(f"FAIL  {modulo:40} {e}")
                fallos += 1
                print(f"       carpeta conservada: {sandbox}")
                continue
            # Cada fotografía sirve de «antes» del archivo siguiente: un recorrido por archivo.
            guarda_despues = guarda.fotografiar()
            cambios = guarda.cambios_entre(guarda_antes, guarda_despues)
            clasificacion = guarda.clasificar(cambios, guarda.leer_registro(registro), muestreados, pgid)
            volumenes = guarda.aberturas_volumen(registro)
            quienes = guarda.quien_abrio_volumen(registro)
            guarda_antes = guarda_despues
            guarda.borrar_registro(registro)
            if volumenes:
                violaciones += 1
                print(f"FAIL  {modulo:40} abrió algo bajo /Volumes (el volumen real no se toca): "
                      f"{sorted(volumenes)}")
                for quien in quienes[:3]:
                    print(f"       lo abrió: {quien}")
            if clasificacion["no_atribuibles"]:
                no_atribuibles += len(clasificacion["no_atribuibles"])
                print(f"AVISO {modulo:40} {len(clasificacion['no_atribuibles'])} cambio(s) no atribuible(s) "
                      f"(escritor ajeno o no observado: no falla)")
                for ruta in clasificacion["no_atribuibles"][:5]:
                    print(f"       - {ruta}")
            if clasificacion["degradado"]:
                print(f"AVISO {modulo:40} lsof no respondió: la atribución por tenedores se degradó; "
                      "los cambios pendientes se informan como no atribuibles")
            if clasificacion["suite"]:
                fallos += 1
                violaciones += 1
                escritos = clasificacion["suite"]
                print(f"FAIL  {modulo:40} GUARDIA: escribió fuera de su sandbox "
                      f"({len(escritos)} ruta(s), subproceso código {proc.returncode})  ({dt:.1f}s)")
                for ruta in escritos[:25]:
                    print(f"       - {ruta}")
                if len(escritos) > 25:
                    print(f"       ... y {len(escritos) - 25} más")
                print(f"       carpeta conservada: {sandbox}")
                continue
            analisis = analizar(proc)
            total_tests += analisis["total"]
            total_ejecutados += analisis["ejecutados"]
            total_omitidos += analisis["omitidos"]
            if proc.returncode != 0:
                fallos += 1
                print(f"FAIL  {modulo:40} subproceso terminó con código {proc.returncode}  ({dt:.1f}s)")
                print("       ---- salida del subproceso (últimas líneas) ----")
                for linea in ((proc.stderr or proc.stdout).splitlines()[-30:]):
                    print(f"       {linea}")
                print(f"       carpeta conservada: {sandbox}")
                continue
            if analisis["total"] > 0 and analisis["omitidos"] >= analisis["total"]:
                fallos += 1
                print(f"FAIL  {modulo:40} todos los tests omitidos "
                      f"({analisis['omitidos']}/{analisis['total']})  ({dt:.1f}s)")
                print(f"       carpeta conservada: {sandbox}")
                for linea in ((proc.stderr or proc.stdout).splitlines()[-30:]):
                    print(f"       {linea}")
                continue
            if analisis["ejecutados"] == 0:
                fallos += 1
                print(f"FAIL  {modulo:40} 0 tests ejecutados "
                      f"(recuento no reconocido o salida vacía)  ({dt:.1f}s)")
                print(f"       carpeta conservada: {sandbox}")
                for linea in ((proc.stderr or proc.stdout).splitlines()[-30:]):
                    print(f"       {linea}")
                continue
            try:
                total_limpiados += limpiar_sandbox(sandbox)
            except RuntimeError as error:   # un proceso que el archivo dejó vivo sigue escribiendo
                fallos += 1
                print(f"FAIL  {modulo:40} dejó algo que no se puede borrar: {error}  ({dt:.1f}s)")
                continue
            print(f"OK    {modulo:40} {resumen_salida(proc)}  "
                  f"({analisis['ejecutados']} ejec/{analisis['omitidos']} omit)  "
                  f"({dt:.1f}s)")
            if analisis["traza_omision_lavero"]:
                print(f"       {analisis['traza_omision_lavero']}")
        print("---")

    pycs = sorted(ruta for ruta in map(str, LIB.rglob("*.pyc")) if ruta not in _PYC_ANTES)
    if pycs:
        fallos += 1
        print(f"FAIL  la pasada dejó .pyc bajo el árbol bajo prueba: {len(pycs)}")
        for ruta in pycs[:5]:
            print(f"       - {ruta}")
        if len(pycs) > 5:
            print(f"       ... y {len(pycs) - 5} más")
        print("       pueden venir de otro proceso que importe el árbol bajo prueba, no de esta pasada")

    print(f"\nSuite completa: {args.repetir} ejecución(es), "
          f"{len(orden)} archivo(s) por ejecución: {len(archivos)} en total. "
          f"Tests: {total_tests} ({total_ejecutados} ejecutados, {total_omitidos} omitidos). "
          f"Sandboxes propios limpiados: {total_limpiados}. "
          f"Guardia de aislamiento: {violaciones} violación(es); "
          f"no atribuibles informadas: {no_atribuibles}. "
          f"Fallos: {fallos}")
    return 1 if fallos else 0


if __name__ == "__main__":
    sys.exit(main())
