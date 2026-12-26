"""Specs de motor, puertos, entorno de arranque y órdenes que sirven o prueban un modelo."""

from __future__ import annotations

import importlib
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from gestor_modelos import rutas, util

from .contexto import LIB, _entero_entorno, _raiz_datos, log
from .memoria import (
    CATALOGO_IMAGEN,
    MOTIVO_SIN_MEDIDA,
    TECHO_WIRED_RESULTANTE_GIB,
    WIRED_TECHO_GIB,
    _REPARTOS,
    anotar_rechazo,
    memoria_estimada_gib,
    motivo_de_espera,
    motivo_no_cabe,
    techos_de,
    volver_a_repartir,
    wired_gib,
)
from .liberacion import _hay_exclusivo, _liberar_para

gestor = None

def spec_de_motor(spec: dict, motor: str) -> dict:
    """La spec completa del motor `motor` (binario, pesos y campos propios). Se descartan los campos de los demás
    motores del modelo: si quedaran, el comando mezclaría el binario de uno con los flags de otro."""
    motores = spec.get("motores")
    if not isinstance(motores, dict) or motor not in motores:
        raise ValueError(f"el motor «{motor}» no está en el catálogo de «{spec.get('id', '?')}»")
    propios = set().union(*(set(campos) for campos in motores.values()))
    nuevo = motores[motor]
    res = {k: v for k, v in spec.items() if k not in propios or k in nuevo}
    res.update(nuevo)
    res.update(motor=motor, motor_elegido=motor)
    return res


_KV_FACTOR = {"f16": 1.0, "q8_0": 0.5, "q4_0": 0.25}   # lo que ocupa cada caché KV frente a f16


def aplicar_plan_rendimiento(spec: dict, plan: dict, manuales: dict) -> dict:
    """La spec con el plan del perfil. Lo fijado a mano en overrides.json (`manuales`) gana siempre.

    Marca `perfil_aplicado`, que hace que llama.cpp escale `-c` por slots y mlx-serve reciba la concurrencia."""
    if plan.get("sin_dato"):
        return spec
    resultado = dict(spec, perfil_aplicado=True)
    resultado["contexto"] = manuales.get("contexto", plan["contexto"])
    resultado["parallel_slots"] = manuales.get("parallel_slots", plan["slots"])
    motor = manuales.get("motor_elegido", plan.get("motor"))
    if motor and motor != (spec.get("motor_elegido") or spec.get("motor")):
        resultado = spec_de_motor(resultado, motor)
    # El tope propio del motor que cabe en el presupuesto del perfil, si el del catálogo se pasa.
    campo = {"splash": "max_memoria", "omlx": "guardia_gb"}.get(resultado.get("motor"))
    if campo in manuales:
        resultado[campo] = manuales[campo]
    elif campo and plan.get("tope_gib") and plan["tope_gib"] != plan.get("tope_catalogo_gib"):
        resultado[campo] = f"{int(plan['tope_gib'])}G" if campo == "max_memoria" else int(plan["tope_gib"])
    # Tipo de caché KV. Lo fijado a mano en overrides.json (`manuales`) gana al plan. f16 (el
    # defecto) no se fija: llama.cpp y mlx-serve lo usan de serie.
    kv = manuales.get("cache_type_k", plan.get("kv_tipo", "f16"))
    if plan.get("kv_soportado") and resultado.get("kv_kib_por_token") and kv in _KV_FACTOR:
        # Lo que ocupa cada token está medido con la caché que declara el catálogo.
        resultado["kv_kib_por_token"] *= _KV_FACTOR[kv] / _KV_FACTOR.get(resultado.get("cache_type_k"), 1.0)
    if kv == "f16":
        # La spec puede traer flags cuantizados de un perfil anterior; f16 debe quitarlos del argv.
        resultado.pop("cache_type_k", None)
        resultado.pop("cache_type_v", None)
    elif isinstance(kv, str) and kv in ("q8_0", "q4_0"):
        resultado["cache_type_k"] = kv
        resultado["cache_type_v"] = kv
    return resultado


def spec_con_perfil_rendimiento(ident: str, spec: dict, catalogo_spec: dict, rendimiento, overrides: dict,
                                ram_gib: float) -> dict:
    """El perfil de rendimiento activo fija contexto, concurrencia y motor del arranque.

    Equilibrado no cambia nada. Lo fijado a mano en overrides.json gana al plan. El plan se calcula sobre el catálogo
    con esos valores, para que lo mostrado en la app y lo aplicado sean el mismo."""
    perfil = rendimiento.activo()
    if perfil == rendimiento.PREDETERMINADO:
        return spec
    manuales = rendimiento.valores_fijados(overrides.get(ident))
    plan = rendimiento.plan_modelo(ident, {**catalogo_spec, **manuales}, perfil, ram_gib=ram_gib,
                                   fijados=set(manuales), kv_declarado=catalogo_spec.get("cache_type_k"))
    return aplicar_plan_rendimiento(spec, plan, manuales)


_PIEZAS_DEL_ARRANQUE = (("binario", "el motor"), ("ruta", "los pesos del modelo"), ("pesos", "los pesos del modelo"),
                        ("modelo_dir", "los pesos del modelo"), ("draft", "el modelo borrador"),
                        ("mmproj", "el proyector de visión"), ("datos", "los datos del motor"),
                        ("draft_gguf", "el modelo borrador"), ("vae", "el VAE"), ("raiz_imagen", "los modelos de imagen"),
                        ("python", "el intérprete del motor"), ("wrapper", "el lanzador del motor"))


def rechazar_si_no_responde(spec: dict) -> None:
    """Fallo cerrado antes de que ningún lanzador toque disco: si el motor o los pesos están en un almacenamiento que
    no responde, no se resuelve ni se arranca nada (el lanzador se quedaría colgado en su primer `stat`)."""
    try:
        from gestor_modelos.almacenamiento_config import inaccesible
    except ImportError:
        return
    for clave, que in _PIEZAS_DEL_ARRANQUE:
        valor = spec.get(clave)
        if isinstance(valor, str) and valor and inaccesible(os.path.expanduser(valor)):
            raise RuntimeError(f"no se puede arrancar: {que} están en un almacenamiento que no responde"
                               if que.startswith("los ") else
                               f"no se puede arrancar: {que} está en un almacenamiento que no responde")


def perfil_rendimiento_en_arranque(ident: str, spec: dict, catalogo_spec: dict, *, perfiles=None,
                                   overrides: dict | None = None, ram_gib: float | None = None) -> dict:
    """Aplica el perfil de rendimiento activo al arranque. Si el módulo falta o falla, el modelo arranca sin
    perfil y el registro lo anota: el servidor sirve todos los modelos y no depende de este perfil."""
    try:
        if perfiles is None:
            perfiles = importlib.import_module("gestor_modelos.perfil_rendimiento")
        if overrides is None:
            from gestor_modelos import rutas, util
            overrides = util.leer_json(rutas.OVERRIDES, {}) or {}
        if ram_gib is None:
            from gestor_modelos import hardware
            ram_gib = float(hardware.perfil().get("ram_gib") or 0.0)
        return spec_con_perfil_rendimiento(ident, spec, catalogo_spec, perfiles, overrides, ram_gib)
    except Exception as error:  # el perfil es opcional: un fallo no puede tumbar el arranque de ningún modelo
        log(f"perfil de rendimiento no aplicado a {ident}; arranca sin perfil ({type(error).__name__}: {error})")
        return spec


def _contacto(puerto: int, ruta: str, timeout: int = 2) -> bool | None:
    """¿El puerto responde a la ruta de salud? `None` si alguien escucha y no contesta a tiempo. Solo lectura; no toca
    estado del gestor."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{puerto}{ruta}", timeout=timeout) as r:
            return r.status == 200
    except Exception as error:
        return None if util.tarda(error) else False


def _salud_puerto(puerto: int, ruta: str, timeout: int = 2) -> bool:
    return _contacto(puerto, ruta, timeout) is True


def _puerto_servidor(spec: dict) -> int:
    """El puerto del servidor dedicado, compartido o externo, o cero si el catálogo no lo dice."""
    return int((spec.get("compartido") or {}).get("puerto") or spec.get("puerto") or 0)


def puerto_dedicado(spec: dict) -> int:
    """El puerto del servidor compartido del modelo, o cero si no está declarado."""
    srv = spec.get("compartido") or {}
    if not isinstance(srv, dict):
        return 0
    try:
        return int(srv.get("puerto") or 0)
    except (TypeError, ValueError, OverflowError):
        return 0


def puerto_de_modelo(ident: str) -> int:
    """A dónde va una petición: al servidor compartido de SU modelo si lo tiene.

    Con servidores compartidos, un mismo harness puede usar dos modelos a la vez (el
    agente principal y un subagente); `puerto_activo` es del último que se aseguró, así
    que enrutar por él mandaría una petición al modelo equivocado.

    Un modelo de LM Studio (motor externo) declara `puerto_proxy` y va siempre a ese
    puerto, sin depender de cuál se aseguró al final.
    """
    spec = gestor.catalogo.get(ident) or {}
    if spec.get("puerto_proxy"):
        try:
            return int(spec["puerto_proxy"])
        except (TypeError, ValueError):
            pass
    srv = spec.get("compartido") or {}
    return int(srv.get("puerto") or gestor.puerto_activo)


def ident_de_modelo(bruto, catalogo: dict) -> str:
    """El id del catálogo tal cual, o sin el prefijo del proveedor si no está.

    mcode puede mandar el id con prefijo (`proveedor/modelo`). Antes se recortaba
    siempre; con LM Studio los ids reales llevan `/` (`publisher/modelo`), así que
    solo se recorta cuando el id completo NO está en el catálogo.
    """
    ident = bruto if isinstance(bruto, str) else ""
    if ident and ident in catalogo:
        return ident
    return ident.split("/")[-1]



def muestreo_qwegn(spec: dict) -> list[str]:
    """Muestreo por defecto del servidor Qwegn (`sampling` del catálogo); cada petición puede
    cambiarlo. SenseNova: temperatura y top_p de su generation_config, más top_k 20 de su base
    Qwen3.5, que sin él colaba tokens de otros alfabetos."""
    m = spec.get("sampling") or {}
    banderas = {"temperature": "--temperature", "top_p": "--top-p", "top_k": "--top-k",
                "repetition_penalty": "--repetition-penalty"}
    return [x for clave, flag in banderas.items() if clave in m for x in (flag, str(m[clave]))]


def spec_con_motor(spec: dict, motor: str) -> dict:
    """La spec de `ident` con otro de sus motores (sin tocar los overrides): se quitan los
    campos propios del motor elegido y se ponen los del pedido."""
    motores = spec.get("motores") or {}
    if motor not in motores:
        raise SystemExit(f"no tiene el motor «{motor}» (tiene: {', '.join(sorted(motores)) or 'uno solo'})")
    elegido = motores.get(spec.get("motor_elegido")) or {}
    res = {k: v for k, v in spec.items() if k not in elegido or k in motores[motor]}
    res.update(motores[motor])
    return res


# Privacidad de los registros (gestor v2). Lo que escriben los motores acaba en el registro del servicio o del
# gestor; dos guardaban texto de la conversación (detalle en gestor_modelos/privacidad.py):
# - MTPLX: `text_preview` de cada respuesta en su salida, y la respuesta completa de las cortadas en
#   ~/.mtplx/metrics/gen. Se redacta DENTRO del proceso (privacidad_mtplx/sitecustomize.py, por PYTHONPATH) y se
#   apaga la copia de las generaciones (MTPLX_FLIGHT_TEXT=off). La línea se sigue escribiendo: la descarga por
#   inactividad usa la fecha del registro como señal de uso.
# - mlx-serve: el inicio de cada prompt. Es un binario, así que su salida pasa por un filtro (`privacidad.py
#   --filtro`, en su propia sesión: no recibe las señales del grupo del motor y termina al cerrarse su entrada).
PRIVACIDAD_MTPLX = f"{LIB}/gestor_modelos/privacidad_mtplx"
FILTRO_PRIVACIDAD = [rutas.PYTHON_CONTROL, "-I", "-B", f"{LIB}/gestor_modelos/privacidad.py", "--filtro"]
MOTORES_CON_FILTRO = {"mlx-serve"}


def entorno_backend(spec: dict, ident: str | None = None) -> dict:
    """El entorno con que arranca un backend: el del gestor, el `entorno` del catálogo y, por encima, lo de privacidad.

    Con `ident`, MTPLX crea también su carpeta de sesiones en su almacenamiento; `comando_backend`
    no escribe nada al preparar la orden.
    """
    if spec.get("motor") == "rapid-mlx":
        # MOTOR-RAPID: lista blanca propia, sin os.environ ni el `entorno` del catálogo (no hereda tokens ni claves).
        # HOME, temporales, cachés y telemetría del servidor quedan dentro del almacenamiento configurado, nunca bajo ~.
        if LIB not in sys.path:
            sys.path.insert(0, LIB)
        from gestor_modelos import lanzador_rapid_mlx as lz_rm
        return lz_rm.entorno_servidor()
    if spec.get("motor") == "vllm-mlx":
        from gestor_modelos import lanzador_vllm_mlx as lz_vllm
        return lz_vllm.entorno_servidor()
    if spec.get("motor") == "atomic":
        from gestor_modelos import lanzador_atomic as lz_at
        if lz_at.es_estable(lz_at.binario_de(spec)):
            return lz_at.entorno_servidor()
    env = {**os.environ, **(spec.get("entorno") or {})}
    if spec.get("motor") == "mtplx":
        env["MTPLX_FLIGHT_TEXT"] = "off"
        env["MTPLX_REQUEST_LOG_CONTENT"] = "0"
        env["PYTHONPATH"] = os.pathsep.join(p for p in (PRIVACIDAD_MTPLX, env.get("PYTHONPATH")) if p)
        if LIB not in sys.path:
            sys.path.insert(0, LIB)
        from gestor_modelos import lanzador_mtplx
        sesiones = _raiz_datos("mtplx", "sesiones", ident) if ident else None
        env = lanzador_mtplx.entorno_servidor(env, sesiones=sesiones)
    if spec.get("motor") == "sushi":
        # MOTOR-SUSHI: `serve` lee y escribe `$HOME/.sushi`; con este HOME queda en el almacenamiento configurado y no bajo `~`.
        from gestor_modelos import lanzador_sushi as lz_sushi
        env.update(lz_sushi.entorno_servidor())
    return env


def consultar_health_mtplx(puerto: int) -> dict:
    """Consulta el /health MTPLX activo sin exponer su respuesta completa al cliente."""
    if LIB not in sys.path:
        sys.path.insert(0, LIB)
    from gestor_modelos import lanzador_mtplx
    return lanzador_mtplx.consultar_health(puerto)


def popen_backend(args: list[str], spec: dict, logf, ident: str | None = None) -> subprocess.Popen:
    """Arranca el backend de un gestor (en su propia sesión) escribiendo en `logf`, con el filtro si lo necesita.
    Quien lo llama lo ata a sí mismo (`atado.atar`) en cuanto apunta su PID."""
    from gestor_modelos import claves_motor, rutas
    env = entorno_backend(spec) if ident is None else entorno_backend(spec, ident)
    args = claves_motor.proteger(args, spec.get("motor"), env)
    cwd = rutas.cwd_seguro()   # el backend no hereda el cwd del servidor: carpeta privada 0700 de Brida
    if spec.get("motor") not in MOTORES_CON_FILTRO:
        return subprocess.Popen(args, stdout=logf, stderr=subprocess.STDOUT, start_new_session=True, env=env, cwd=cwd)
    filtro = subprocess.Popen(FILTRO_PRIVACIDAD, stdin=subprocess.PIPE, stdout=logf, stderr=subprocess.STDOUT,
                              start_new_session=True, cwd=cwd)
    try:
        return subprocess.Popen(args, stdout=filtro.stdin, stderr=subprocess.STDOUT, start_new_session=True, env=env, cwd=cwd)
    finally:
        filtro.stdin.close()   # el filtro termina cuando el motor cierre su salida (o si este Popen falla)


def preparar_orden_backend(ident: str, spec: dict, puerto: int) -> list[str] | None:
    """Construye la orden y deja un motivo legible si la configuración del motor no sirve."""
    try:
        from gestor_modelos import conversaciones_disco
        return conversaciones_disco.aplicar_cuota(ident, gestor.comando_backend(ident, spec, puerto))
    except (RuntimeError, KeyError, ValueError) as error:
        print(f"No se pudo preparar el motor {spec.get('motor', 'elegido')}: {error}", file=sys.stderr)
        return None


def exec_backend(args: list[str], spec: dict, ident: str | None = None) -> None:
    """Sustituye este proceso por el backend (servicios y pruebas: el registro es la salida que abrió launchd)."""
    from gestor_modelos import claves_motor, rutas
    os.chdir(rutas.cwd_seguro())   # el servicio no hereda el cwd del lanzador: carpeta privada 0700 de Brida
    try:
        env = entorno_backend(spec) if ident is None else entorno_backend(spec, ident)
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(2)
    args = claves_motor.proteger(args, spec.get("motor"), env)
    if spec.get("motor") in MOTORES_CON_FILTRO:
        sys.stdout.flush()
        sys.stderr.flush()
        r, w = os.pipe()
        subprocess.Popen(FILTRO_PRIVACIDAD, stdin=r, start_new_session=True)   # hereda el registro como salida
        os.close(r)
        os.dup2(w, 1)
        os.dup2(w, 2)
        os.close(w)
    os.execvpe(args[0], args, env)


def servir_modelo(ident: str, puerto: int, motor: str | None = None, binario: str | None = None) -> int:
    """Modo servidor compartido: arranca `ident` con su motor en `puerto`, en primer plano.

    Lo usan los LaunchAgents `<ETIQUETA>.modelo.<id>` que genera modelos-servicios. La
    orden es la MISMA que usaría un gestor (comando_backend), así que motor, flags y
    muestreo salen del catálogo. Antes de cargar se aplica la guardia de memoria: si no
    cabe, sale con 75 (EX_TEMPFAIL) y lo dice, en vez de arriesgar un kernel panic.
    """
    gestor.refrescar_catalogo()
    spec = dict(gestor.catalogo.get(ident) or {})
    if not spec:
        print(f"«{ident}» no está en el catálogo", file=sys.stderr)
        return 2
    spec.pop("compartido", None)
    # Pruebas de humo de los actualizadores: otro motor del modelo o un binario nuevo, en un
    # puerto aparte. Sin estas opciones el arranque es el de siempre.
    if motor and motor != spec.get("motor"):
        spec = spec_con_motor(spec, motor)
    if binario:
        spec["binario"] = binario
        spec["binario_forzado"] = binario   # oMLX no lee `binario`: ver comando_backend
    # nanoattention: se comprueba ANTES de liberar nada, para que un arranque imposible no apague el modelo cargado.
    # El import es local para que esta función siga siendo autocontenida: las pruebas la extraen con AST y la ejecutan
    # con un espacio de nombres mínimo.
    if spec.get("motor") == "nanoattention":
        from gestor_modelos import lanzador_nanoattention as lz_na
        if motivo := lz_na.motivo_no_arranca(spec, ident, puerto):
            print(motivo, file=sys.stderr)
            return 75
    if motor or binario:
        spec["en_prueba"] = True
        # Una prueba nunca apaga otros modelos para hacerse sitio: si no cabe tal cual, o hay un
        # exclusivo encendido, se aplaza (75).
        base = wired_gib()
        pedira, origen = memoria_estimada_gib(ident, spec)
        motivo = MOTIVO_SIN_MEDIDA if base is None else motivo_no_cabe(ident, base, pedira, origen, "en la prueba", spec)
        if motivo or _hay_exclusivo(ident, spec):
            print(motivo or "hay un modelo exclusivo encendido", file=sys.stderr)
            return 75
        args = preparar_orden_backend(ident, spec, puerto)
        if args is None:
            return 2
        if motivo := (globals().get("motivo_de_espera") or (lambda _ident: None))(ident):
            print(motivo, file=sys.stderr)
            return 75
        print(f"[{time.strftime('%F %T')}] prueba de {ident} con {spec.get('motor')} en :{puerto}", flush=True)
        exec_backend(args, spec, ident)
        return 0
    args = preparar_orden_backend(ident, spec, puerto)
    if args is None:
        return 2
    repartos = globals().get("_REPARTOS") or {}
    reparto = repartos.get(ident)
    ok, motivo = _liberar_para(ident, spec)
    if not ok:
        anotar_rechazo(ident, spec, motivo)
        print(motivo, file=sys.stderr)
        return 75
    if reparto and (actual := volver_a_repartir(ident)) and (
            actual["estado"] == "espera" or actual["spec"] != reparto["spec"]):
        # Al hacer sitio cambió lo que le toca: la orden se prepara con ello.
        args = preparar_orden_backend(ident, spec, puerto)
        if args is None:
            return 2
        if motivo := motivo_de_espera(ident):   # otro modelo ocupó el sitio entretanto
            anotar_rechazo(ident, spec, motivo)
            print(motivo, file=sys.stderr)
            return 75
    print(f"[{time.strftime('%F %T')}] sirviendo {ident} con {spec.get('motor')} en :{puerto}", flush=True)
    exec_backend(args, spec, ident)
    return 0


def _puertos_prueba() -> range:
    """Bloque de puertos de la suite en curso (puertos_prueba.rango()): 8890-8899 fuera de una suite.

    Se importa al usarlo: el arranque del CLI pone lib en sys.path antes de cualquier llamada.
    """
    try:
        from gestor_modelos import puertos_prueba as _pp
    except ImportError:
        return range(8890, 8900)
    return _pp.rango()


def servir_imagen(ident: str, puerto: int) -> int:
    """Servicio compartido de un modelo de IMAGEN (gestor v2): lo usan los LaunchAgents `<ETIQUETA>.imagen.<id>`.
    Sale del catálogo de imagen, que está separado del de chat a propósito (un modelo de imagen no debe
    aparecer en los harnesses de chat). Antes de cargar se aplica la misma guardia que a un modelo de chat:
    libera lo ocioso sin cortar respuestas y, si aun así no cabe, sale con 75."""
    try:
        with open(CATALOGO_IMAGEN, encoding="utf-8") as fh:
            spec = dict((json.load(fh).get("modelos") or {}).get(ident) or {})
    except (OSError, ValueError):
        spec = {}
    if not spec:
        print(f"«{ident}» no está en el catálogo de imagen", file=sys.stderr)
        return 2
    spec.setdefault("contexto", 0)
    spec.setdefault("kv_kib_por_token", 0)
    args = preparar_orden_backend(ident, spec, puerto)
    if args is None:
        return 2
    gestor.refrescar_catalogo()
    reparto = _REPARTOS.get(ident)
    ok, motivo = _liberar_para(ident, spec)
    if ok and reparto and (actual := volver_a_repartir(ident)) and (
            actual["estado"] == "espera" or actual["spec"] != reparto["spec"]):
        args = preparar_orden_backend(ident, spec, puerto)
        if args is None:
            return 2
        motivo = motivo_de_espera(ident) or ""
        ok = not motivo
    if not ok:
        anotar_rechazo(ident, spec, motivo)
        print(motivo, file=sys.stderr)
        return 75
    print(f"[{time.strftime('%F %T')}] sirviendo la imagen {ident} con {spec.get('motor')} en :{puerto}", flush=True)
    exec_backend(args, spec, ident)
    return 0


def motor_simulado(puerto: int) -> int:
    """Servidor HTTP de prueba sin cargar un modelo; solo se permite en pruebas aisladas."""
    if not os.environ.get("GESTOR_PRUEBA"):
        print("mcode-servidor: motor simulado solo permitido en pruebas aisladas", file=sys.stderr)
        return 2
    if puerto not in _puertos_prueba():
        bloque = _puertos_prueba()
        print(f"las pruebas usan los puertos {bloque.start}-{bloque.stop - 1}", file=sys.stderr)
        return 2
    try:
        en_vuelo = max(0, int(os.environ.get("GESTOR_SIMULADO_EN_VUELO", "0") or 0))
    except ValueError:
        en_vuelo = 0
    # La configuración con la que se arrancó se publica en `/health`, para que la ficha
    # pueda comprobar que los ajustes guardados llegaron de verdad al proceso.
    cuerpo_datos = {"estado": "ok", "motor": "simulado", "modelo": "simulado",
                    "en_vuelo": en_vuelo,
                    "version": os.environ.get("GESTOR_SIMULADO_VERSION") or "1.0.0",
                    "paralelismo": _entero_entorno("GESTOR_SIMULADO_PARALELISMO", 1),
                    "ttl_s": _entero_entorno("GESTOR_SIMULADO_TTL", 300)}
    if _entero_entorno("GESTOR_SIMULADO_CONTEXTO", 0) > 0:
        cuerpo_datos["contexto"] = _entero_entorno("GESTOR_SIMULADO_CONTEXTO", 0)
    aviso_contexto = os.environ.get("GESTOR_SIMULADO_CONTEXTO_AVISO")
    if aviso_contexto:
        cuerpo_datos["contexto_aviso"] = aviso_contexto
    cuerpo = json.dumps(cuerpo_datos).encode("utf-8")

    class Simulado(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            self.wfile.write(cuerpo)

        def log_message(self, *args):
            return

    srv = ThreadingHTTPServer(("127.0.0.1", puerto), Simulado)
    srv.daemon_threads = True
    signal.signal(signal.SIGTERM, lambda _s, _m: threading.Thread(target=srv.shutdown, daemon=True).start())
    srv.serve_forever()
    srv.server_close()
    return 0


def probar_spec(ruta: str, puerto: int) -> int:
    """Prueba sin publicar: arranca un modelo que AÚN no está en el catálogo con la spec del JSON `ruta` (un «id»
    y los campos de una entrada del catálogo), con la misma orden de arranque (`comando_backend`) y las mismas
    reglas que una prueba de motor: nunca libera memoria ni apaga a nadie; si no cabe tal cual o hay un
    exclusivo encendido, sale con 75. Así un modelo recién descargado se prueba antes de aparecer en ningún
    harness. Solo en el bloque de puertos de la suite (puertos_prueba.rango())."""
    try:
        with open(ruta, encoding="utf-8") as fh:
            spec = json.load(fh)
    except (OSError, ValueError) as e:
        print(f"spec de prueba ilegible: {e}", file=sys.stderr)
        return 2
    ident = str(spec.pop("id", "") or "")
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident) or ".." in ident:
        print("la spec de prueba necesita un «id» válido", file=sys.stderr)
        return 2
    if puerto not in _puertos_prueba():
        bloque = _puertos_prueba()
        print(f"las pruebas usan los puertos {bloque.start}-{bloque.stop - 1}", file=sys.stderr)
        return 2
    spec.pop("compartido", None)
    spec["en_prueba"] = True
    if spec.get("motor") == "omlx" and spec.get("binario"):
        spec["binario_forzado"] = spec["binario"]   # la spec de prueba nombra el binario que prueba (ver comando_backend)
    gestor.refrescar_catalogo()   # para ver los exclusivos encendidos
    base = wired_gib()
    pedira, origen = memoria_estimada_gib(ident, spec)
    motivo = MOTIVO_SIN_MEDIDA if base is None else motivo_no_cabe(ident, base, pedira, origen, "en la prueba", spec)
    if motivo or _hay_exclusivo(ident, spec):
        print(motivo or "hay un modelo exclusivo encendido", file=sys.stderr)
        return 75
    if spec.get("motor") == "nanoattention":
        from gestor_modelos import lanzador_nanoattention as lz_na
        if motivo := lz_na.motivo_no_arranca(spec, ident, puerto):
            print(motivo, file=sys.stderr)
            return 75
    args = preparar_orden_backend(ident, spec, puerto)
    if args is None:
        return 2
    if motivo := motivo_de_espera(ident):
        print(motivo, file=sys.stderr)
        return 75
    print(f"[{time.strftime('%F %T')}] prueba sin publicar de {ident} con {spec.get('motor')} en :{puerto}", flush=True)
    exec_backend(args, spec, ident)
    return 0


CONTEXTOS_PREVISION = (4096, 32768, 131072)


def prever(ident: str, motor: str | None, contextos: list[int] | None) -> dict:
    """«Antes de cargar»: la guardia de memoria evaluada para varios contextos, SIN cargar ni tocar nada. Son las mismas
    funciones que usa una carga de verdad (spec_con_motor, memoria_estimada_gib, motivo_no_cabe y _hay_exclusivo), así
    que la app nunca hace una estimación paralela. Lo medido tras una carga vale solo para el contexto configurado:
    para los demás contextos manda la estimación (pesos + KV + andamiaje)."""
    gestor.refrescar_catalogo()
    spec = dict(gestor.catalogo.get(ident) or {})
    if not spec:
        return {"error": {"codigo": "modelo", "mensaje": f"«{ident}» no está en el catálogo"}}
    spec.pop("compartido", None)
    motor = motor or spec.get("motor")
    if motor != spec.get("motor"):
        if motor not in (spec.get("motores") or {}):
            return {"error": {"codigo": "motor", "mensaje": f"«{ident}» no tiene el motor «{motor}»"}}
        spec = spec_con_motor(spec, motor)
    configurado = int(spec.get("contexto") or 0)
    maximo = int(spec.get("contexto_max") or configurado)
    try:   # el techo del propio motor (megakernel: 32K) manda sobre el del modelo
        tope_motor = (json.load(open(f"{LIB}/gestor_modelos/motores.json", encoding="utf-8")).get(motor)
                      or {}).get("contexto_max")
    except (OSError, ValueError):
        tope_motor = None
    maximo_modelo = maximo
    if tope_motor:
        maximo = min(maximo, int(tope_motor))
    pedidos = sorted({c for c in (contextos or [*CONTEXTOS_PREVISION, configurado, maximo]) if 0 < c <= maximo})
    # Un contexto PEDIDO por encima del máximo no se calla; la lista por omisión sigue sin esas filas.
    excesivos = sorted({c for c in (contextos or []) if c > maximo})
    limite = (f"el motor {motor} admite como máximo {maximo} tokens" if tope_motor and int(tope_motor) < maximo_modelo
              else f"el modelo admite como máximo {maximo} tokens")
    base = wired_gib()
    exclusivo = None if base is None else _hay_exclusivo(ident, spec)
    techo_wired, techo_resultante = techos_de(spec) or (WIRED_TECHO_GIB, TECHO_WIRED_RESULTANTE_GIB)
    evaluaciones = []
    for ctx in pedidos:
        s2 = {**spec, "contexto": ctx}
        pedira, origen = memoria_estimada_gib(ident, s2 if ctx == configurado else {**s2, "medir": False})
        motivo = MOTIVO_SIN_MEDIDA if base is None else motivo_no_cabe(ident, base, pedira, origen, "ahora", spec)
        resultante = None if base is None else round(base + pedira, 1)
        if motivo:
            veredicto = "no_cabe"
        elif origen == "desconocido":
            veredicto = "sin_estimacion"
        elif resultante > 0.9 * techo_resultante:
            veredicto = "justo"
        else:
            veredicto = "cabe"
        evaluaciones.append({"contexto": ctx, "configurado": ctx == configurado, "pedira_gib": round(pedira, 1),
                             "origen": origen, "resultante_gib": resultante, "veredicto": veredicto,
                             "cabe_ahora": motivo is None, "motivo": motivo, "supera_maximo": False})
    for ctx in excesivos:   # sin estimación: pasa del contexto que el modelo o el motor sirven
        evaluaciones.append({"contexto": ctx, "configurado": False, "pedira_gib": None, "origen": None,
                             "resultante_gib": None, "veredicto": "no_cabe", "cabe_ahora": False,
                             "motivo": f"supera el contexto máximo: {limite}", "supera_maximo": True})
    return {"error": None, "modelo": ident, "motor": motor, "contexto_configurado": configurado,
            "contexto_maximo": maximo, "wired_gib": None if base is None else round(base, 1),
            "techo_wired_gib": techo_wired, "techo_resultante_gib": techo_resultante,
            "umbral_justo_gib": round(0.9 * techo_resultante, 1),
            "requiere_liberar": exclusivo, "evaluaciones": evaluaciones}
