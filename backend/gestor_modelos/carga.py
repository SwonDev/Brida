"""carga.py — encender, parar y reiniciar UN modelo, con confirmación ligada y trabajo observable.

Antes, `modelo cargar|liberar` solo preparaba la orden (el backend no tenía ejecución confirmada) y `liberar`
ignoraba el modelo: preparaba una liberación global. Aquí:

- `preparar` no ejecuta nada. Decide el contexto (el configurado del modelo, que es el elegido) y publica el veredicto de `capacidad`, el contexto máximo que cabe ahora, los
  modelos que habría que liberar y los bloqueos.
  Devuelve la huella ligada a (acción, modelo y contexto decidido).
- La confirmación exige `{confirmado: true, huella}` y, como el resto de acciones con efecto, la firma de Brida
  (`firmas.verificar`, que exige la firma de Brida).
- Con la confirmación válida se registra un trabajo `carga_modelo` y se lanza un hijo controlado: el efecto (el servicio de `mcode-servidor --servir-modelo` responde, o deja de
  responder y baja la memoria cableada) se comprueba antes de darlo por aplicado. `trabajo estado` informa fase, paso y progreso.

Guardias: no se enciende lo que no cabe y no se para un modelo que alguien usa sin que la persona lo acepte: la preparación dice a quién se le corta
(`confirmacion.interrumpir`), la confirmación lo devuelve y la huella lo ata. Si al ejecutar lo usa alguien más, o el que solo lo tenía abierto ha empezado a recibir una
respuesta, no se para. No escribe overrides ni cambia el contexto del modelo: cargar nunca muta la configuración — la degradación de motor descrita abajo es la excepción.

Fallback de hardware: si cargar o reiniciar falla por memoria, arranque o falta de respuesta y el modelo tiene otro motor instalado, se prueba ese motor y se reanuda la carga
(`fallback_hardware.degradar`, códigos: «motor_no_cabe», «motor_no_arranca», «motor_no_responde»). El veredicto de por qué se cambió viaja en «veredicto» del resultado del
trabajo y el detalle tipado en «fallback»; «resumen» expone «veredicto» solo en cargas o reinicios que cambiaron de motor. El cambio no pisa un pin de usuario (lo avisa); con
pin «auto» o de catálogo escribe el override y «motor-revertir» o «fijar-motor» lo devuelve. Solo se degrada si el pin no cambió entre el diagnóstico y la degradación.
«diagnostico» expone «alternativas» solo cuando el modelo no cabe: propuestas («Podría usar…»), nunca afirmaciones de un uso pasado — ese «Usé…» es el de
`fallback_hardware.veredicto`, que solo se escribe cuando el cambio se ha hecho.

Un modelo sin servicio propio lo carga la instancia que recibe la petición. Si su motor no arranca, esa instancia usa
el respaldo del catálogo y lo dice en «/health» («motor» y «motor_causa»); de ahí sale el mismo «veredicto».
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import os
import subprocess
import sys
import time

from . import cantidades, codigo_modelo, idioma, modalidades, motivos_encendido, registro_puertos, rutas, util

VERSION_CONTRATO = 1
TIPO = "carga_modelo"
ACCIONES = ("cargar", "liberar", "reiniciar")
ESTADOS_TERMINALES = ("completado", "fallido", "cancelado")
# Tope del hijo: `modelos-control` espera hasta `espera_s` del modelo (240 s por omisión) y luego prueba que
# responde; se le deja margen para que su propio mensaje llegue antes que este tope.
MARGEN_HIJO_S = 120
ESPERA_RESPUESTA_S = 120
# Se conserva el último trabajo de un modelo para que la app pueda enseñar el error hasta que se reintente.
VIDA_FALLO_S = 3600
VIDA_EXITO_S = 600
# Reserva atómica de carga: espera máxima TOTAL (en segundos) en tomar los cerrojos de todos los motores antes de
# fallar con `ocupado`. La carga mantiene la reserva desde antes de `_liberar` hasta después de `_cargar`.
RESERVA_ESPERA_S = 3.0
# Lo que se espera a que acabe de contestar un modelo que la persona ha aceptado apagar.
ESPERA_A_QUE_ACABE_S = 480
ESPERA_A_QUE_SUELTE_S = 40


# ─────────────────────────── Lecturas compartidas ───────────────────────────


def _catalogo() -> dict:
    from . import estado

    return estado.catalogo()


def _instancias() -> dict:
    from . import estado

    return estado.instancias()


def _get(puerto, ruta, espera=3.0):
    """JSON de una ruta local, o None si no responde. Sin proxy ni red externa."""
    import urllib.request

    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{int(puerto)}{ruta}", timeout=espera) as r:
            return json.loads(r.read() or b"null")
    except Exception:  # noqa: BLE001 — sin salud no está sirviendo
        return None


def _wired() -> float | None:
    from . import procesos

    return procesos.wired_gib()


def _fila(ident: str) -> dict:
    """La fila de `capacidad` para este modelo (capacidad publica una por modelo del
    catálogo)."""
    from . import memoria

    try:
        cap = memoria.capacidad()
    except Exception:  # noqa: BLE001 — sin capacidad no hay veredicto, pero el motivo se dice
        return {"error": "no se pudo calcular la capacidad"}
    for fila in cap.get("modelos") or []:
        if fila.get("id") == ident:
            return {**fila, "memoria": cap.get("memoria") or {}}
    return {}


# perfil de hardware con caché corta (60 s) cuando su lectura fue lenta (>50 ms).
_PERFIL_CACHE: tuple = (0.0, None)


def _perfil_ahora():
    """Perfil de hardware; si la última lectura fue lenta (>50 ms), se reutiliza hasta un minuto."""
    from . import hardware
    global _PERFIL_CACHE
    ts, perfil = _PERFIL_CACHE
    ahora = time.time()
    if perfil is not None and util.reciente(ts, 60.0, ahora):
        return perfil
    t0 = time.monotonic()
    perfil = hardware.perfil()
    if (time.monotonic() - t0) * 1000.0 > 50.0:
        _PERFIL_CACHE = (ahora, perfil)
    return perfil


def _alternativas(ident: str, spec: dict, fila: dict) -> list[dict]:
    """Motores que podrían servir este modelo AHORA, para el sobre de confirmación.

    Solo se llama cuando el modelo no cabe con el motor elegido: si cabe, no se propone nada y el sobre
    no cambia. El motivo se calcula del diagnóstico (nunca un texto fijo) y el veredicto propone
    («Podría usar…»), porque aquí todavía no se ha cambiado nada: el «Usé…» de `fallback_hardware.veredicto`
    es del cambio ya hecho, no de la propuesta.
    """
    from . import fallback_hardware

    try:
        vigente = fallback_hardware._spec_vigente(ident)
        # No se propone un motor que ya falló para este modelo en la ventana; no se vuelve a él. El
        # diagnóstico es de solo lectura; un estado dañado no se cuarentena ni falla.
        estado = fallback_hardware._leer_estado(suave=True)
        fallidos = estado.get("fallidos") if isinstance(estado, dict) else {}
        excluir = fallback_hardware._fallidos_de(
            ident, fallidos if isinstance(fallidos, dict) else {}, time.time())
        # `wired_actual` es la medición real: sin ella `candidatos` no elige ninguno (arrancar a ciegas
        # es lo que provoca los cuelgues), y la propuesta sería siempre vacia.
        # se mide el coste; si pasa de 50 ms se reutiliza un perfil corto (60 s) en vez de
        # volver a leerlo en cada diagnóstico.
        perfil = _perfil_ahora()
        filas = fallback_hardware.candidatos(
            ident, vigente, perfil=perfil, wired_actual=_wired(),
            contexto=fila.get("contexto_configurado") or fila.get("contexto_max_ahora") or 0,
            excluir=excluir)
    except Exception as error:  # noqa: BLE001 — sin alternativas no se bloquea la carga; el bloqueo ya se explica
        # La causa se registra; antes se tragaba en silencio y un fallo quedaba sin rastro.
        from . import comparativa_motores
        comparativa_motores.log(f"{ident}: no pude calcular las alternativas ({type(error).__name__}: {error})")
        return []
    motivo = fila.get("motivo") or "no cabe con la memoria disponible"
    propuestas = []
    for cand in filas:
        if not cand.get("cabe"):
            continue
        nombre = fallback_hardware.nombre_motor(str(cand.get("motor")))
        contexto = max(1, int(cand.get("contexto") or 0) // 1024)
        memoria = round(float(cand.get("memoria_gib") or 0.0), 1)
        techo = float(cand.get("techo_gib") or 0.0)
        # el motivo forma parte de una frase correcta en cualquier caso («Motivo: …»); nunca
        # «porque <sintagma>», que queda roto si el motivo no es una cláusula.
        frase = f"Podría usar {nombre} a {contexto}K. Motivo: {motivo}"
        if cand.get("contexto_menor"):
            frase += " (a un contexto menor que el pedido)"
        if memoria and techo:
            frase += f"; este motor necesita unos {cantidades.memoria(memoria)} y el límite de memoria es {cantidades.memoria(techo)}"
        elif memoria:
            frase += f"; este motor necesita unos {cantidades.memoria(memoria)}"
        propuestas.append({"motor": str(cand.get("motor")), "nombre": nombre,
                           "contexto": int(cand.get("contexto") or 0), "memoria_gib": memoria,
                           "veredicto": frase + "."})
    return propuestas


def salud_instancias() -> dict[str, tuple[int, dict | None]]:
    """El puerto y el `/health` de cada instancia. Se lee una vez para preguntar por varios modelos."""
    return {nombre: (datos[0], _get(datos[0], "/health")) for nombre, datos in (_instancias() or {}).items()}


def _uso(ident: str, instancias: dict | None = None) -> dict:
    """Quién sirve el modelo AHORA, con peticiones en vuelo. Solo /health local, sin texto. `instancia` es la salud de
    la que lo tiene cargado, con su puerto: la única que sabe con qué motor arrancó. `programas`: de esos, los que están
    recibiendo una respuesta o tienen una sesión abierta."""
    usuarios, programas, en_vuelo, sesiones, instancia = [], [], 0, 0, None
    for nombre, (puerto, h) in (salud_instancias() if instancias is None else instancias).items():
        if h and h.get("modelo") != ident and (dedicado := util.respuestas_de(h, ident)):
            # Chats a su servidor dedicado: la instancia lo usa sin que sea su modelo activo.
            usuarios.append(nombre)
            programas.append({"programa": nombre, "contesta": True})
            en_vuelo += dedicado
            continue
        if not h or h.get("modelo") != ident:
            continue
        usuarios.append(nombre)
        suyas, abiertas = util.respuestas_de(h, ident), int(h.get("sesiones") or 0)
        if suyas or abiertas:
            programas.append({"programa": nombre, "contesta": suyas > 0})
        en_vuelo += suyas
        sesiones += abiertas
        instancia = instancia or {**h, "puerto": puerto}
    return {"usuarios": usuarios, "programas": programas, "en_vuelo": en_vuelo, "sesiones": sesiones, "instancia": instancia}


def _su_salud(ident: str, spec: dict, *, seguro: bool = True) -> dict | None:
    """Lo que contesta el servidor propio de `ident` en la ruta de salud de su motor (uzu no tiene `/health`); None si no
    contesta o si quien contesta es otro programa. Si no se sabe de quién es, también, salvo con `seguro=False`."""
    salud = _get(spec["puerto"], modalidades.ruta_salud(spec.get("motor")))
    if salud is None:
        return None
    suyo = registro_puertos.es_su_servidor(ident, spec, spec["puerto"])[0]
    return salud if suyo or suyo is None and not seguro else None


def servido(ident: str, spec: dict, instancias: dict | None = None) -> dict:
    """Dónde se habla AHORA con un modelo: `cargado`, su `puerto` y las peticiones `en_vuelo`.

    `/health` solo dice que el servidor contesta, porque cada motor pone en él lo que quiere: mlx-serve, Splash y
    llama.cpp, `{"status": "ok"}` y nada más. Qué modelo sirve lo dicen su servicio de launchd o `/v1/models` (`registro_puertos.es_su_servidor`). Sin servidor propio en
    marcha, vale la instancia que lo tenga cargado, en el puerto de la instancia."""
    uso, puerto = _uso(ident, instancias), spec.get("puerto")
    if spec.get("servicio") and puerto:
        if _su_salud(ident, spec) is not None:
            ranuras = _get(puerto, "/slots")   # solo las publica llama.cpp
            ocupadas = sum(1 for r in ranuras if isinstance(r, dict) and r.get("is_processing")) if isinstance(ranuras, list) else 0
            return {"cargado": True, "puerto": puerto, "en_vuelo": max(uso["en_vuelo"], ocupadas)}
    if uso["instancia"]:
        return {"cargado": True, "puerto": uso["instancia"]["puerto"], "en_vuelo": uso["en_vuelo"]}
    return {"cargado": False, "puerto": None, "en_vuelo": 0}


def _voz_ociosa() -> dict | None:
    """La voz residente: la memoria que liberaría detener el servicio (sus pesos, en GiB).

    La comprobación de memoria ya cuenta la memoria residente del servicio a través de la memoria
    cableada; aquí se añade un aviso accionable para cuando no cabe: «Para la voz para liberar X GiB».
    Devuelve None si el servicio no está activo o se desconoce su peso: no se inventa una cifra."""
    try:
        from . import voz_servicio
        est = voz_servicio.estado()
        if not isinstance(est, dict) or est.get("estado") != "activo":
            return None
        gib = round(voz_servicio.bytes_residentes() / 1024**3, 1)
        return {"gib": gib} if gib else None
    except Exception:   # noqa: BLE001 — estado ilegible: no se inventa una cifra ni un hueso
        return None


def _referencia(m: dict) -> int | float | None:
    """Hora de referencia del orden de descarga: lo más reciente entre el último uso y la hora de
    carga. None si no se conoce ninguna de las dos: ese modelo va el último, nunca el primero."""
    marcas = [v for v in (m.get("ultimo_uso"), m.get("hora_carga"))
              if isinstance(v, (int, float)) and not isinstance(v, bool)]
    return max(marcas) if marcas else None


def _clave_orden(m: dict):
    ref = _referencia(m)
    return (ref is None, ref or 0, m["id"])


def _carga_recientes() -> dict[str, int]:
    """Hora en que se cargó cada modelo según los trabajos completados: el último cargar o reiniciar
    manda, y una liberación posterior deja la hora de carga desconocida. Es el registro que ya
    existe (trabajos); sin trabajo que lo acredite, no se inventa hora."""
    from . import trabajos

    eventos = []
    for t in trabajos.listar():
        meta = t.get("meta") or {}
        if t.get("tipo") != TIPO or t.get("estado") != "completado":
            continue
        accion, ident, cuando = meta.get("accion"), meta.get("modelo"), t.get("actualizado")
        if accion not in ("cargar", "reiniciar", "liberar") or not isinstance(ident, str):
            continue
        if isinstance(cuando, (int, float)) and not isinstance(cuando, bool):
            eventos.append((float(cuando), ident, accion))
    fechas: dict[str, int] = {}
    for cuando, ident, accion in sorted(eventos):
        if accion == "liberar":
            fechas.pop(ident, None)
        else:
            fechas[ident] = int(cuando)
    return fechas


def _cargados() -> list[dict]:
    """Modelos encendidos con su huella y su uso, en orden de descarga justo (ver _referencia)."""
    from . import estado

    try:
        menu = estado.estado_menu()
    except Exception:  # noqa: BLE001
        return []
    from . import retencion

    cargas = _carga_recientes()
    salida = []
    for m in menu.get("modelos") or []:
        if not m.get("activo"):
            continue
        uso = _uso(m["id"])
        ajuste = retencion.de(m["id"])
        salida.append({"id": m["id"], "nombre": m.get("nombre") or m["id"], "gib": m.get("ram_gib"),
                       "al_usar_gib": m.get("al_usar_gib"), "en_reposo": bool(m.get("en_reposo")),
                       "usuarios": uso["usuarios"], "sesiones": uso["sesiones"],
                       "en_vuelo": uso["en_vuelo"], "fijado": ajuste.get("mantener", False),
                       "ultimo_uso": retencion.ultimo_uso(m["id"]), "hora_carga": cargas.get(m["id"])})
    salida.sort(key=_clave_orden)
    return salida


def candidatos_liberacion(cargados: list[dict], objetivo: str) -> list[dict]:
    """Orden de descarga por menor actividad reciente: la referencia es lo más reciente entre el
    último uso y la hora de carga; sin ninguna referencia, el modelo va el último, nunca el
    primero. Nunca devuelve sesiones, uso en curso ni pines."""
    candidatos = [m for m in cargados if m.get("id") != objetivo and not m.get("usuarios")
                  and not m.get("sesiones") and not m.get("en_vuelo") and not m.get("fijado")]
    return sorted(candidatos, key=_clave_orden)


def _activo(ident: str) -> dict:
    """¿Está encendido? Lo dice el servicio del modelo (`propio`) y las instancias que lo sirven."""
    spec = _catalogo().get(ident) or {}
    puerto = spec.get("puerto")
    propio = bool(spec.get("servicio") and puerto)
    # Sin saber de quién es, no se dice que esté apagado: encenderlo otra vez no serviría.
    salud = _su_salud(ident, spec, seguro=False) if propio else None
    uso = _uso(ident)
    return {"activo": bool(salud or uso["usuarios"]), "propio": propio, "puerto": puerto,
            "servicio": spec.get("servicio"), "salud": salud, **uso}


def _se_puede_parar(ident: str, carga: dict | None = None) -> dict:
    """Lo mismo que `_activo`, y además da por encendido el motor colgado: su servicio sigue en su puerto, no dice su salud y
    ocupa la misma memoria. La persona tiene que poder pararlo."""
    carga = carga or _activo(ident)
    if carga["activo"] or not (carga.get("propio") and carga.get("puerto")):
        return carga
    from . import procesos
    vivo = procesos.escucha(carga["puerto"]) and registro_puertos.es_su_servidor(
        ident, _catalogo().get(ident) or {}, carga["puerto"])[0] is not False
    return {**carga, "activo": vivo}


def _muralla_carga(ignorar=frozenset(), trabajo_actual=None) -> dict | None:
    """Muralla de carga: bloquea la carga solo si hay una generación o una carga EN CURSO.

    Un servicio de voz o de Haru vivo pero ocioso NO bloquea la carga de otro modelo; la muralla lo único que
    delata es trabajo en curso: una generación (el cerrojo del motor), una migración en marcha y otra carga
    de un modelo en curso (otro trabajo `carga_modelo` vivo). `ignorar`: los motores de generación que el
    propio llamador tiene tomados (la reserva los tiene; la migración los toma) — no se miran, porque los mira
    ya el cerrojo. `trabajo_actual`: el id del trabajo de carga que llama la muralla, para no delatarse a sí
    mismo.

    Devuelve `None` si se puede cargar; si no, el error que hace falta para el fallo. Si no se puede saber si hay
    generación o migración en marcha (`en_uso`), no se carga (fallo cerrado): el motivo va visible en el mensaje.
    Si no se pueden listar las cargas en curso, no bloquea aquí: la reserva toma los cerrojos y es la que decide.
    """
    from . import generar, trabajos
    try:
        ocupado = generar.en_uso(ignorar=ignorar, solo_trabajo=True) or []
    except Exception as e:   # noqa: BLE001 — si no se sabe, no se carga
        return {"codigo": "ocupado",
                "mensaje": f"no se pudo conocer el trabajo de modelos en curso ({type(e).__name__}); "
                           "no se carga por seguridad"}
    try:
        for t in trabajos.listar():
            if t.get("tipo") != "carga_modelo" or t.get("id") == trabajo_actual:
                continue
            if t.get("estado") in trabajos.ESTADOS_TERMINALES:
                continue
            if trabajos.vivo(t):
                ocupado.append("carga de un modelo en curso")
                break
    except Exception:   # noqa: BLE001 — si no se puede saber qué cargas hay en marcha, no bloquea aquí:
        # la reserva tomará los cerrojos del motor y será la verdad
        pass
    if not ocupado:
        return None
    detalle = ", ".join(str(x) for x in ocupado)
    return {"codigo": "ocupado",
            "mensaje": f"hay trabajo de modelos en curso ({detalle}); no se carga ahora"}


@contextlib.contextmanager
def _reserva_generacion(espera_s=None):
    """Reserva atómica de carga: cerrojo de generación de TODOS los motores, en orden fijo.

    Toma un `flock(LOCK_EX | LOCK_NB)` por motor de `generar.MOTORES` —el mismo cerrojo que toma
    `generar._turno`, y el mismo que toma el servicio de voz (`mlx-audio`)— más el de `haru-mlx`, el motor del
    servicio de Haru, que no cae en `MOTORES`. Desde antes de `_liberar` hasta después de `_cargar`. Si alguno
    está ocupado, espera como mucho `espera_s` segundos (en total); si no llega a tiempo, libera los cerrojos ya tomados y cede el nombre del
    motor ocupado; el llamador convierte eso en un fallo `ocupado` accionable. La liberación es garantizada en
    `finally`, incluida la carrera entre la muralla y esta reserva (la muralla es solo un aviso temprano).
    """
    from . import generar, util
    if espera_s is None:
        espera_s = RESERVA_ESPERA_S
    cerrojos = []
    limite = time.monotonic() + espera_s
    try:
        # Orden fijo y único: los motores de generación y, al final, haru-mlx (su servicio toma el mismo cerrojo).
        for motor in (*(m for m in generar.MOTORES if m not in generar.SIN_PESOS), "haru-mlx"):
            ruta = generar._cerrojo_motor(motor)
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            while True:
                cerrojo = util.cerrojo(ruta, no_bloqueante=True,
                                        plazo_s=min(0.05, max(0.0, limite - time.monotonic())))
                cerrojo.__enter__()
                if cerrojo.adquirido:
                    cerrojos.append(cerrojo)
                    break
                cerrojo.__exit__(None, None, None)
                if time.monotonic() >= limite:
                    yield motor
                    return
                time.sleep(0.05)
        yield None
    finally:
        for cerrojo in reversed(cerrojos):
            cerrojo.__exit__(None, None, None)


# ─────────────────────────── Diagnóstico y decisión ───────────────────────────


def _aviso_en_uso(ident: str, carga: dict, contesta: bool) -> dict | None:
    """Por qué no se puede parar ahora, con los nombres que conoce la persona. None si nadie lo está usando."""
    if not carga["activo"] or not contesta and carga["sesiones"] <= 0:
        return None
    from .estado import nombre_dicho, nombre_harness
    quien = ", ".join(map(nombre_harness, carga["usuarios"])) or idioma.texto("carga_un_programa")
    clave = "carga_contesta_a" if contesta else "carga_abierto_en"
    return {"codigo": "en-uso", "mensaje": idioma.texto(clave, nombre=nombre_dicho(ident), quien=quien)}


def _a_quien_corta(carga: dict, contesta: bool) -> list[dict]:
    """Los programas que pierden algo si se para ahora: los que reciben una respuesta y los que lo tienen abierto, con la frase
    que lo dice. `programa` es None si alguien habla con su motor sin pasar por Brida."""
    if not carga["activo"]:
        return []
    programas = carga.get("programas") or []
    if contesta and not any(p["contesta"] for p in programas):
        programas = [{"programa": None, "contesta": True}, *programas]   # ninguno de los suyos: habla con el motor directamente
    from .estado import nombre_harness
    un_programa = idioma.texto("carga_un_programa")
    return [{**p, "mensaje": idioma.texto(
        "carga_recibe_respuesta" if p["contesta"] else "carga_lo_tiene_abierto",
        quien=nombre_harness(p["programa"]) if p["programa"] else un_programa[:1].upper() + un_programa[1:])} for p in programas]


def _permiso(confirmacion: dict) -> list[dict]:
    """A quién acepta cortar la persona, tal como lo devuelve la confirmación. Con otra forma no vale ninguno."""
    pedido = confirmacion.get("interrumpir")
    if not isinstance(pedido, list) or not all(
            isinstance(p, dict) and isinstance(p.get("contesta"), bool) and isinstance(p.get("programa"), str | None) for p in pedido):
        return []
    return [{"programa": p.get("programa"), "contesta": p["contesta"]} for p in pedido]


def _permitido(ahora: list[dict], permiso) -> bool:
    """Si lo que se cortaría ahora es lo aceptado o menos. Aceptar que se cierre uno que no pide nada no es aceptar que se le
    corte una respuesta."""
    return all(any(p["programa"] == a["programa"] and a["contesta"] >= p["contesta"] for a in permiso) for p in ahora)


def diagnostico(ident: str, contexto: int | None = None, *, medir_memoria: bool = True) -> dict:
    """Todo lo que la app necesita antes de confirmar: veredicto de `capacidad`, contexto decidido, qué liberar y
    bloqueos."""
    ident = str(ident or "").strip()
    cat = _catalogo()
    if ident not in cat:
        return {"modelo": ident, "en_catalogo": False, "bloqueos": [
            {"codigo": "catalogo", "mensaje": f"«{ident}» no está en el catálogo de modelos"}]}
    spec = cat[ident]
    from . import motores_desinstalados
    if medir_memoria and (motivo := motores_desinstalados.motivo_de_modelo(spec)):
        return {"modelo": ident, "en_catalogo": True, "nombre": spec.get("nombre") or ident, "motor": spec.get("motor"),
                "bloqueos": [{"codigo": "motor_desinstalado", "mensaje": motivo, "motor": spec.get("motor")}]}
    if not medir_memoria:
        carga = _se_puede_parar(ident)
        liberables = candidatos_liberacion(_cargados(), ident)
        contesta = contestando(ident, carga)
        return {
            "modelo": ident, "en_catalogo": True, "nombre": spec.get("nombre") or ident,
            "motor": spec.get("motor"), "servicio": spec.get("servicio"), "puerto": spec.get("puerto"),
            "cargado": carga["activo"], "usuarios": carga["usuarios"],
            "en_vuelo": carga["en_vuelo"], "sesiones": carga["sesiones"], "contestando": contesta,
            "interrumpir": _a_quien_corta(carga, contesta), "contexto_configurado": None, "contexto_maximo_modelo": None,
            "contexto_max_ahora": None, "contexto_max_absoluto": None, "contexto": None,
            "contexto_origen": None, "necesita_gib": None, "cabe_ahora": None,
            "puede_cargar": None, "motivo": None, "prevision": None, "memoria": {},
            "liberables": liberables, "bloqueos": [], "avisos": [], "error": None,
        }
    if motivo := codigo_modelo.motivo(ident, spec):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [{"codigo": "motor", "mensaje": motivo}]}
    fila = _fila(ident)
    if fila.get("error"):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "memoria", "mensaje": "No se pudo calcular la capacidad de memoria; no se carga sin veredicto."}]}
    configurado = fila.get("contexto_configurado")
    maximo_modelo = fila.get("contexto_maximo_modelo")
    max_ahora = fila.get("contexto_max_ahora")
    if contexto is not None and (not isinstance(contexto, int) or isinstance(contexto, bool)
                                 or not 1 <= contexto <= 1 << 21):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "contexto", "mensaje": "el contexto debe ser un entero entre 1 y 2097152 tokens"}]}
    # El contexto configurado es la opción del usuario; un contexto explícito solo sustituye esta previsión.
    objetivo = contexto if contexto is not None else configurado
    origen = "pedido" if contexto is not None else "elegido"
    if not isinstance(objetivo, int) or isinstance(objetivo, bool) or not 1 <= objetivo <= 1 << 21:
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "contexto", "mensaje": "el modelo no tiene un contexto configurado válido"}]}
    if contexto is not None and maximo_modelo and objetivo > int(maximo_modelo):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "contexto", "mensaje": f"«{ident}» admite como máximo {maximo_modelo} tokens de contexto"}]}
    from . import sondas
    prevision = sondas.prevision_para_carga(ident, spec.get("motor"), objetivo)
    if prevision.get("error"):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "memoria", "mensaje": prevision["error"].get("mensaje") or
             "La guardia no pudo medir la memoria; no se carga sin veredicto."}]}
    evaluacion = next((e for e in prevision.get("evaluaciones") or [] if e.get("contexto") == objetivo), None)
    if (not evaluacion or not isinstance(evaluacion.get("cabe_ahora"), bool)
            or not isinstance(evaluacion.get("puede_cargar"), bool)):
        return {"modelo": ident, "en_catalogo": True, "bloqueos": [
            {"codigo": "memoria", "mensaje": "La guardia no devolvió una medida para el contexto elegido."}]}
    bloqueos, cargados = [], _cargados()
    if evaluacion["cabe_ahora"] and (lleno := _sin_sitio_al_volver(ident, fila, prevision, evaluacion,
                                                                   otros=any(c["id"] != ident for c in cargados))):
        evaluacion = {**evaluacion, "cabe_ahora": False, "puede_cargar": False, "veredicto": "no_cabe", "motivo": lleno}
        cabe, motivo = False, lleno
    else:
        cabe, motivo = evaluacion["cabe_ahora"], evaluacion.get("motivo")
    bloqueo_motor = prevision.get("arranque_bloqueado") or {}
    if cabe and not evaluacion["puede_cargar"]:
        bloqueos.append({"codigo": "motor", "mensaje":
                         bloqueo_motor.get("motivo") or "el arranque del motor está bloqueado"})
    fila.update(cabe_ahora=cabe, motivo=motivo, prevision=evaluacion)
    carga = _activo(ident)
    avisos = []
    contesta, para_parar = contestando(ident, carga), _se_puede_parar(ident, carga)
    apagar = _que_apagar(ident, fila, prevision, evaluacion, cargados) if fila.get("cabe_ahora") is False else []
    if apagar and (vetado := _motor_vetado(spec.get("motor"))):   # se apagaría otro para nada
        bloqueos.append({"codigo": "motor", "mensaje": vetado})
    elif apagar:
        avisos.append({"codigo": "liberar", "mensaje": idioma.texto("carga_hace_sitio")})
    elif fila.get("cabe_ahora") is False:
        libre_despues = fila.get("contexto_max_absoluto")
        motivo = fila.get("motivo") or "no cabe con la memoria disponible"
        descargables = candidatos_liberacion(cargados, ident)
        if libre_despues is not None and libre_despues >= objetivo and descargables:
            avisos.append({"codigo": "liberar", "mensaje": (
                f"No cabe ahora: {motivo}. La guardia prevé que cabe a {objetivo} tokens tras liberar "
                "modelos ociosos; se descargarán por orden de uso reciente y se volverá a medir cada paso.")})
        else:
            # el «no cabe» con medición válida conserva el código de HEAD («memoria») para no
            # romper el contrato de los modelos de un motor. La discriminación (degrada o no) es interna:
            # la causa del fallo viaja en `_Fallo.causa` (ver `_degradar_trabajo`), no en el `codigo`.
            bloqueos.append({"codigo": "memoria", "mensaje": (
                f"No cabe: {motivo}. Ni apagando el resto de modelos cabría en este Mac.")})
        voz = _voz_ociosa()
        if voz:
            avisos.append({"codigo": "servicio-voz", "mensaje": (
                f"Para la voz para liberar {cantidades.memoria(voz['gib'])}: detén el servicio de voz "
                "(voz-servicio parar) y reintenta la carga.")})
        # las propuestas de otros motores solo se calculan y se publican cuando el modelo
        # no cabe; el sobre de un modelo que cabe no cambia (aquí no se pregunta nada).
        fila["alternativas"] = _alternativas(ident, spec, fila)
    liberables = [m for m in candidatos_liberacion(cargados, ident) if m not in apagar]
    salida = {
        "modelo": ident,
        "en_catalogo": True,
        "nombre": cat[ident].get("nombre") or ident,
        "motor": spec.get("motor"),
        "servicio": spec.get("servicio"),
        "puerto": spec.get("puerto"),
        "cargado": carga["activo"],
        "usuarios": carga["usuarios"],
        "en_vuelo": carga["en_vuelo"],
        "sesiones": carga["sesiones"],
        "contestando": contesta,
        "interrumpir": _a_quien_corta(para_parar, contestando(ident, para_parar)),
        "contexto_configurado": configurado,
        "contexto_maximo_modelo": maximo_modelo,
        "contexto_max_ahora": max_ahora,
        "contexto_max_absoluto": fila.get("contexto_max_absoluto"),
        "contexto": objetivo,
        "contexto_origen": origen,
        "necesita_gib": fila.get("necesita_gib"),
        "cabe_ahora": fila.get("cabe_ahora"),
        "puede_cargar": evaluacion["puede_cargar"],
        "motivo": fila.get("motivo"),
        "prevision": fila.get("prevision"),
        "memoria": {k: v for k, v in (fila.get("memoria") or {}).items()
                    if k in ("total_gib", "wired_gib", "libre_gib", "techo_gib", "wired_reposo_gib")},
        "liberables": liberables,
        # Los que se apagan si la persona lo acepta; `liberables`, los ociosos que se podrían apagar además.
        "apagar": apagar,
        "bloqueos": bloqueos,
        "avisos": avisos,
        "error": None,
    }
    if fila.get("alternativas"):
        salida["alternativas"] = fila["alternativas"]
    return salida


def _motor_vetado(motor: str | None) -> str | None:
    """Por qué ese motor no arranca aunque haya sitio."""
    from .estado import _motores_bloqueados
    return _motores_bloqueados().get(motor or "")


def _sin_sitio_al_volver(ident: str, fila: dict, prevision: dict, evaluacion: dict, *, otros: bool = False) -> str | None:
    """Por qué no cabe aunque la guardia vea sitio: un modelo parado suelta los pesos que lee del disco, y los volverá a pedir;
    y los encendidos tienen reservado lo que pueden llegar a ocupar, así que habría que apagar alguno."""
    configurado = evaluacion.get("contexto") == fila.get("contexto_configurado")
    if fila.get("apagar") and configurado:
        return fila.get("motivo")
    ocupada, fijada = (fila.get("memoria") or {}).get("wired_gib"), prevision.get("wired_gib")
    previo, resultante, pide = (prevision.get("techo_wired_gib"), prevision.get("techo_resultante_gib"), evaluacion.get("pedira_gib"))
    if fila.get("cargado"):
        return None
    quedan = (fila.get("memoria") or {}).get("quedan_para_modelos_gib")
    if otros and not configurado and pide and quedan is not None and pide > quedan:   # los demás tienen reservado lo que ocuparán al contestar
        return f"necesita {cantidades.memoria(pide)} y quedan {cantidades.cifra(max(0.0, quedan))} bajo el techo"
    if None in (ocupada, fijada, previo, resultante) or ocupada <= fijada + 1:
        return None
    if ocupada <= previo and ocupada + (pide or 0) <= resultante:
        return None
    return (f"ya hay {cantidades.memoria(ocupada)} de memoria ocupados (ahora) y el límite seguro es "
            f"{cantidades.cifra(min(previo, resultante - (pide or 0)))}: con «{ident}» este Mac podría bloquearse")


def _que_apagar(ident: str, fila: dict, prevision: dict, evaluacion: dict, cargados: list[dict]) -> list[dict]:
    """Los modelos encendidos que habría que apagar para que quepa a ese contexto, con sus datos."""
    from . import memoria
    if evaluacion.get("contexto") == fila.get("contexto_configurado") and fila.get("apagar"):
        return [c for c in cargados if c["id"] in fila["apagar"]]   # los mismos que nombra el inventario
    necesita = evaluacion.get("pedira_gib") or fila.get("necesita_gib")
    m = fila.get("memoria") or {}
    techo, wired = m.get("techo_gib"), m.get("wired_gib")
    if not necesita or not techo or wired is None:
        return []
    queda = techo - ((m.get("reservas") or {}).get("sistema_gib") or 0) - wired
    falta = necesita - queda
    # Los dos límites con los que se decide si cabe: lo ya ocupado puede pasar del suyo aunque el modelo sea pequeño.
    previo, resultante = prevision.get("techo_wired_gib"), prevision.get("techo_resultante_gib")
    if None not in (previo, resultante):
        falta = max(falta, wired - previo, wired + (evaluacion.get("pedira_gib") or 0) - resultante)
    if (quedan := m.get("quedan_para_modelos_gib")) is not None and not fila.get("cargado"):
        falta = max(falta, necesita - quedan)
    # Apagar uno en reposo deja libre lo que iba a volver a ocupar.
    ocupan = {c["id"]: c.get("al_usar_gib") or c.get("gib") for c in cargados}
    elegidos = memoria.que_apagar(ident, ocupan, memoria.liberan(ocupan, falta))
    return [c for c in cargados if c["id"] in elegidos]


def _huella(accion: str, ident: str, contexto, apagar: list[dict] = (), interrumpir: list[dict] = ()) -> str:
    """Ata lo que se confirma: también qué modelos se apagan y a qué programas se corta, porque pierden algo."""
    cortes = sorted((str(p["programa"] or ""), p["contesta"]) for p in interrumpir)
    return hashlib.sha256(json.dumps({"accion": accion, "modelo": ident, "contexto": contexto,
                                      **({"apagar": sorted(m["id"] for m in apagar)} if apagar else {}),
                                      **({"interrumpir": cortes} if cortes else {})},
                                     sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def _frase_se_apaga(m: dict) -> str:
    codigo, al_usar = idioma.resolver(), m.get("al_usar_gib")
    if m.get("en_reposo") and al_usar:   # lo que ocupa ahora no explica por qué hay que apagarlo
        return idioma.texto("carga_se_apaga_en_reposo", nombre=m["nombre"], memoria=cantidades.memoria(m["gib"], codigo),
                            al_usar=cantidades.memoria(al_usar, codigo))
    return idioma.texto("carga_se_apaga", nombre=m["nombre"], memoria=cantidades.memoria(m["gib"], codigo))


def _efectos(accion: str, d: dict) -> list[str]:
    nombre = d.get("nombre") or d["modelo"]
    ctx = d.get("contexto")
    if accion == "cargar":
        efectos = [f"Cargar «{nombre}» a {ctx} tokens de contexto (local; no escribe overrides)"]
    elif accion == "liberar":
        efectos = [f"Liberar la memoria de «{nombre}» (local; no escribe overrides)"]
    else:
        efectos = [f"Reiniciar «{nombre}»: liberar y volver a cargar a {ctx} tokens (local)"]
    for m in d.get("apagar") or []:
        efectos.append(_frase_se_apaga(m))
        if m.get("en_vuelo"):
            efectos.append(idioma.texto("carga_espera_a", nombre=m["nombre"]))
    for m in d.get("liberables") or []:
        if m.get("gib"):
            efectos.append(f"Si hace falta sitio, se podrá apagar «{m['nombre']}» ({cantidades.memoria(m['gib'])})")
    return efectos


def _salida(accion: str, ident: str, *, estado: str, efectos=None, d=None, error=None) -> dict:
    d = d or {}
    apagar, interrumpir = d.get("apagar") or [], (d.get("interrumpir") or []) if accion != "cargar" else []
    if any(p["contesta"] for p in interrumpir):
        consecuencia = idioma.texto("carga_corta_respuesta")
    else:
        consecuencia = idioma.texto("carga_corta_abierto") if interrumpir and accion == "liberar" else None
    return {
        "version_contrato": VERSION_CONTRATO,
        "accion": accion,
        "modelo": ident,
        "estado": estado,
        "cambios": [],
        "efectos": list(efectos or []),
        "propagacion_remota": False,   # local: ni overrides ni trabajos remotos
        "requiere_confirmacion": True,
        # `interrumpir` se devuelve tal cual al confirmar: es a quién acepta cortar la persona.
        "confirmacion": {"requerida": True, "huella": _huella(accion, ident, d.get("contexto"), apagar, interrumpir),
                         "confirmado": False, "interrumpir": interrumpir},
        "consecuencia": consecuencia,
        "contexto": d.get("contexto"),
        "contexto_origen": d.get("contexto_origen"),
        "contexto_max_ahora": d.get("contexto_max_ahora"),
        "liberables": d.get("liberables") or [],
        "apagar": apagar,
        "pierden": [p["mensaje"] for p in interrumpir] + ([consecuencia] if consecuencia else []) + [_frase_se_apaga(m) for m in apagar],
        "diagnostico": d,
        "error": error,
    }


def preparar(accion, ident, contexto=None, *, confirmacion=None, firmada=True, ejecutar=None, lanzar=None) -> dict:
    """Sin confirmación no muta nada. Con huella y firma válidas lanza el trabajo y devuelve su envolvente. `firmada=False` es
    solo para `parar_desde_la_barra`."""
    accion = str(accion or "")
    ident = str(ident or "").strip()
    if accion not in ACCIONES:
        return {**_salida(accion, ident, estado="fallo"),
                "error": {"codigo": "parametros", "mensaje": f"acción desconocida: {accion!r}"}}
    try:
        if contexto not in (None, ""):
            if isinstance(contexto, bool) or not isinstance(contexto, (int, str)):
                raise ValueError
            contexto = int(contexto)
            if not 1 <= contexto <= 1 << 21:
                raise ValueError
        else:
            contexto = None
    except (TypeError, ValueError):
        return {**_salida(accion, ident, estado="fallo"),
                "error": {"codigo": "parametros",
                          "mensaje": "el contexto debe ser un entero entre 1 y 2097152 tokens"}}
    d = (diagnostico(ident, contexto, medir_memoria=False) if accion == "liberar"
         else diagnostico(ident, contexto))
    bloqueo = (d.get("bloqueos") or [None])[0]
    if bloqueo:
        return {**_salida(accion, ident, estado="fallo", d=d),
                "error": {"codigo": bloqueo["codigo"], "mensaje": bloqueo["mensaje"]}}
    if accion == "liberar" and not d.get("cargado"):
        return {**_salida(accion, ident, estado="fallo", d=d),
                "error": {"codigo": "no-cargado",
                          "mensaje": f"«{d.get('nombre') or ident}» no está cargado: no hay memoria que liberar"}}
    if accion in ("cargar", "reiniciar"):
        muralla = _muralla_carga()
        if muralla:
            return {**_salida(accion, ident, estado="fallo", d=d), "error": muralla}
    sal = _salida(accion, ident, estado="preparado", d=d, efectos=_efectos(accion, d))
    conf = confirmacion if isinstance(confirmacion, dict) else None
    if conf is None:
        return sal
    permiso, huella = _permiso(conf), sal["confirmacion"]["huella"]
    if ahora := sal["confirmacion"]["interrumpir"]:
        if not _permitido(ahora, permiso):   # lo usa alguien más que cuando se preguntó: se vuelve a preguntar
            return {**sal, "estado": "fallo", "error": _aviso_en_uso(ident, {**d, "activo": True}, any(p["contesta"] for p in ahora))}
    if permiso and accion != "cargar":   # el permiso firmado vale aunque ya haya acabado de contestar
        huella = _huella(accion, ident, d.get("contexto"), d.get("apagar") or (), permiso)
    if conf.get("confirmado") is not True or conf.get("huella") != huella:
        sal["estado"] = "fallo"
        sal["error"] = {"codigo": "confirmacion",
                        "mensaje": "la confirmación no está ligada a esta acción, a este modelo y a este contexto"}
        return sal
    from . import firmas

    error_firma = firmas.verificar(conf, accion=f"modelo.{accion}", huella=huella) if firmada else None
    if error_firma:
        sal["estado"] = "fallo"
        sal["error"] = error_firma
        return sal
    return iniciar(accion, ident, d, acordados=[m["id"] for m in d.get("apagar") or []], interrumpir=permiso,
                   ejecutar=ejecutar, lanzar=lanzar)


def parar_desde_la_barra(ident: str, confirmacion) -> dict:
    """«Quitar de la memoria» en la barra: lo mismo que `modelo liberar`, con el mismo permiso, y vuelve cuando ha acabado. Va sin
    firma porque la clave es de la app, como el resto de órdenes de la barra."""
    t = preparar("liberar", ident, confirmacion=confirmacion if isinstance(confirmacion, dict) else {}, firmada=False)
    while t.get("job_id") and t.get("estado") in ("aceptado", "ejecutando"):
        time.sleep(0.3)
        t = estado(t["job_id"]) or {**t, "estado": "fallido", "error": {
            "codigo": "trabajador", "mensaje": "el proceso del trabajo terminó sin registrar su resultado"}}
    return t


# ─────────────────────────── Trabajo observable ───────────────────────────


def _lanzar_trabajador(jid: str):
    """Hijo controlado: argv explícito, sin shell, grupo propio y registro con PID/marca de inicio."""
    entorno = {**os.environ, "PATH": rutas.PATH_COMPLETO,
               "PYTHONPATH": os.pathsep.join(p for p in (
                   os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                   os.environ.get("PYTHONPATH")) if p)}
    return subprocess.Popen(
        [*rutas.orden_python("gestor_modelos.carga", jid)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        cwd=rutas.cwd_seguro(), env=entorno, start_new_session=True)


def iniciar(accion: str, ident: str, d: dict, *, acordados=(), interrumpir=(), ejecutar=None, lanzar=None) -> dict:
    """`acordados`: los modelos en uso que la persona ha aceptado apagar para que quepa. `interrumpir`: los programas a los que ha
    aceptado cortar al parar este. Sin ella delante no se apaga ninguno que use alguien."""
    from . import trabajos

    meta = {"accion": accion, "modelo": ident, "contexto": d.get("contexto"),
            "contexto_origen": d.get("contexto_origen"),
            "contexto_configurado": d.get("contexto_configurado"), "fase": "aceptado", "paso": "en cola",
            "apagar": list(acordados), "interrumpir": list(interrumpir),
            "progreso": {"hechos": 0, "total": 3, "unidad": "pasos"},
            "red": {"usa": False, "proveedores": []}, "lee_llavero": False,
            "propagacion": {"automatizacion": None, "estado": "no_aplica", "destinos": [],
                            "iniciada_por_app": True}}
    t = trabajos.registrar(TIPO, meta)
    jid = t["id"]
    try:
        if ejecutar is not None:      # costura de pruebas: mismo contrato, sin hijo
            trabajos.iniciar(jid, pid=os.getpid())
            try:
                resultado = ejecutar(accion, d, lambda **c: _progreso(jid, **c))
            except _Fallo as e:
                resultado = {"estado": "fallo", "accion": accion, "modelo": ident, "error": e.error}
            except Exception as e:  # noqa: BLE001
                resultado = {"estado": "fallo", "accion": accion, "modelo": ident,
                             "error": {"codigo": "ejecucion",
                                       "mensaje": f"la acción no se pudo completar ({type(e).__name__})"}}
            meta["resultado"] = resultado
            _cerrar(jid, meta, resultado)
        else:
            proc = (lanzar or _lanzar_trabajador)(jid)
            trabajos.iniciar(jid, pid=proc.pid)
    except Exception as e:  # noqa: BLE001
        meta["error"] = {"codigo": "trabajador", "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"}
        _guardar(jid, estado="fallido", meta=meta, mensaje=meta["error"]["mensaje"])
        return {**_salida(accion, ident, estado="fallo", d=d), "error": meta["error"], "job_id": jid}
    return {
        "version_contrato": VERSION_CONTRATO, "tipo": TIPO, "job_id": jid, "estado": "aceptado",
        "paso": "en cola", "progreso": {"hechos": 0, "total": 3, "unidad": "pasos"},
        "cancelable": False, "error": None, "resultado": None,
        "accion": accion, "modelo": ident, "contexto": d.get("contexto"),
    }


def _guardar(jid: str, **campos):
    from . import trabajos

    return trabajos.actualizar(jid, **campos)


def _progreso(jid: str, *, fase=None, paso=None, hechos=None, total=3):
    from . import trabajos

    t = trabajos.leer(jid) or {}
    meta = dict(t.get("meta") or {})
    if fase:
        meta["fase"] = fase
    if paso:
        meta["paso"] = paso
    if hechos is not None:
        meta["progreso"] = {"hechos": hechos, "total": total, "unidad": "pasos"}
    return trabajos.actualizar(jid, meta=meta)


def _cerrar(jid: str, meta: dict, resultado: dict) -> None:
    error = resultado.get("error")
    estado = "fallido" if error else "completado"
    meta = dict(meta or {})
    meta["fase"] = "completado" if not error else "fallido"
    meta["paso"] = "completado" if not error else (error.get("mensaje") or "fallido")
    meta["progreso"] = {"hechos": 3, "total": 3, "unidad": "pasos"}
    meta["resultado"] = resultado
    meta["error"] = error
    _guardar(jid, estado=estado, meta=meta, mensaje=meta["paso"])


# ─────────────────────────── Ejecución real ───────────────────────────


def _bin() -> str:
    ruta = rutas.orden_propia("modelos-control")
    if not os.path.isfile(ruta):
        raise FileNotFoundError(f"ejecutable modelos-control no encontrado: {ruta}")
    return ruta


def _entorno() -> dict:
    """El runtime del modelo nunca hereda el modo de pruebas: el estado aislado es solo del backend."""
    entorno = {k: v for k, v in os.environ.items()
               if k not in ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS")}
    entorno["PATH"] = rutas.PATH_COMPLETO
    return entorno


def _orden(argv: list[str], timeout: int):
    return subprocess.run([_bin(), *argv], capture_output=True, text=True, timeout=timeout, env=_entorno())


def _texto(r) -> list[str]:
    return [x.strip() for x in ((r.stdout or "") + "\n" + (r.stderr or "")).splitlines() if x.strip()]


def _espera_s(ident: str) -> int:
    spec = _catalogo().get(ident) or {}
    return int(spec.get("espera_s") or 240)


def _error_de_salida(lineas: list[str], codigo: str) -> dict:
    detalle = " ".join(lineas[-3:])[:400] or "sin detalle del servicio"
    return {"codigo": codigo, "mensaje": detalle}


def texto_generado(datos) -> str:
    """Lo que ha escrito el modelo, aunque con tan pocas fichas solo le haya dado tiempo a pensar: también es contestar."""
    mensaje = (((datos or {}).get("choices") or [{}])[0].get("message") or {})
    return next((t for c in ("content", "reasoning_content", "reasoning") if (t := str(mensaje.get(c) or "").strip())), "")


def _responder(ident: str, puerto, timeout: int = ESPERA_RESPUESTA_S) -> dict:
    """Una generación mínima contra el servicio del modelo: la única prueba de que está de verdad en memoria."""
    if not puerto:
        return {"responde": False, "motivo": "el modelo no tiene puerto propio"}
    import urllib.error
    import urllib.request

    cuerpo = json.dumps({"model": ident, "messages": [{"role": "user", "content": "Di solo: OK"}],
                         "max_tokens": 4, "temperature": 0}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{int(puerto)}/v1/chat/completions", data=cuerpo,
                                 headers={"Content-Type": "application/json"}, method="POST")
    inicio = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            datos = json.loads(r.read() or b"null")
        return {"responde": bool(texto_generado(datos)), "segundos": round(time.monotonic() - inicio, 2)}
    except urllib.error.HTTPError as e:   # el servidor explica por qué no lo pudo cargar
        try:
            motivo = str(json.loads(e.read())["error"]["message"])[:400]
        except Exception:  # noqa: BLE001 — sin explicación legible queda el código
            motivo = f"HTTP {e.code}"
            return {"responde": False, "motivo": motivo}
        return {"responde": False, "motivo": motivo, "explicado": True}
    except Exception as e:  # noqa: BLE001
        return {"responde": False, "motivo": type(e).__name__}


def _veredicto_servidor(ident: str, instancia: dict) -> dict:
    """«Usé X porque Y» cuando la instancia sirvió el modelo con su respaldo, que es de otro motor que el elegido."""
    causa = instancia.get("motor_causa")
    if not causa:
        return {}
    from . import fallback_hardware
    spec = _catalogo().get(ident) or {}
    contexto = instancia.get("contexto") or (spec.get("respaldo") or {}).get("contexto") or spec.get("contexto")
    return {"veredicto": fallback_hardware.veredicto(ident, {"motor": instancia.get("motor"), "contexto": contexto}, causa)}


def programa_libre(antes=()) -> int | None:
    """El puerto de un programa sin nada cargado, para no quitarle el suyo a nadie. Cualquiera de ellos enciende el modelo
    que se le pide y respeta los turnos. `antes`: los que se prefieren."""
    programas = sorted((_instancias() or {}).items(), key=lambda p: p[0] not in antes)
    return next((datos[0] for cual, datos in programas   # «studio» atiende a otro Mac
                 if cual != "studio" and (h := _get(datos[0], "/health")) and not h.get("modelo")
                 and not h.get("sesiones") and not h.get("en_vuelo")), None)


def encender_al_usar(ident: str, nombre: str) -> dict:
    """Enciende el modelo como cuando lo pide un harness: el programa que recibe la petición hace sitio, espera su turno y
    dice por qué no puede. Sin programas en marcha lo enciende su propio servicio."""
    r = _cargar_en_instancia(ident, {"nombre": nombre}, lambda **_: None)
    if (r.get("error") or {}).get("codigo") != "sin-instancia" or not _activo(ident)["propio"]:
        return r
    r = _cargar(ident, {"nombre": nombre}, lambda **_: None)
    if error := r.get("error"):
        # Solo la guardia de memoria y el modelo que ocupa el sitio explican por qué no; lo demás es el estado del proceso.
        motivo = error["mensaje"] if error["codigo"] in ("memoria", "ocupado") else None
        r["error"] = {**error, "mensaje": _por_que_no_enciende(ident, nombre, motivo)}
    return r


def _por_que_no_enciende(ident: str, nombre: str, motivo: str | None) -> str:
    """El porqué en el idioma de la persona. Los servidores arrancan sin su idioma y lo dan en español: se traduce si se
    reconoce y, si no, en otro idioma se dice sin él."""
    codigo = idioma.de_la_persona()
    if motivo and (traducido := motivos_encendido.traducir(motivo, ident, nombre, codigo)):
        return traducido
    return idioma.texto("texto_no_encendio", codigo=codigo, nombre=nombre)


def _cargar_en_instancia(ident: str, d: dict, paso) -> dict:
    """Carga un modelo sin servicio propio: lo arranca la instancia que recibe la petición. Si ya lo tiene una, se
    comprueba en ella; si no, se le pide a una que no tenga nada cargado, para no quitarle el suyo a nadie."""
    nombre = d.get("nombre") or ident
    estado = _uso(ident)
    ya_estaba = bool(estado["instancia"])
    puerto = (estado["instancia"] or {}).get("puerto")
    if not ya_estaba:
        puerto = programa_libre(d.get("usuarios") or ())
        if puerto is None:
            return {"error": {"codigo": "sin-instancia", "mensaje": idioma.texto("carga_sin_instancia", nombre=nombre)}}
        paso(fase="encendiendo", paso="encendiendo el servicio", hechos=1)
    resp = _responder(ident, puerto, timeout=_espera_s(ident) + MARGEN_HIJO_S)
    if not resp.get("responde"):
        return {"error": {"codigo": "instancia", "mensaje": _por_que_no_enciende(
            ident, nombre, resp.get("motivo") if resp.get("explicado") else None)}}
    return {"estado": "aplicado", "accion": "cargar", "modelo": ident, "contexto": d.get("contexto"), "cargado": True,
            **({"ya_estaba": True} if ya_estaba else {"respuesta_s": resp.get("segundos"), "wired_gib": _wired(),
                                                      "puerto": puerto}),
            **_veredicto_servidor(ident, _uso(ident)["instancia"] or {}),
            "efectos": [f"«{nombre}» ya estaba cargado y responde" if ya_estaba else
                        f"«{nombre}» cargado y respondiendo en el puerto {puerto}"]}


def _cargar(ident: str, d: dict, paso) -> dict:
    carga = _activo(ident)
    if not carga["propio"]:
        return _cargar_en_instancia(ident, d, paso)
    if carga["activo"]:
        resp = _responder(ident, carga["puerto"])
        if resp.get("responde"):
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "contexto": d.get("contexto"), "cargado": True, "ya_estaba": True,
                    "efectos": [f"«{d.get('nombre') or ident}» ya estaba cargado y responde"]}
    paso(fase="encendiendo", paso="encendiendo el servicio", hechos=1)
    desde = time.time()
    try:
        r = _orden(["cargar", ident], timeout=_espera_s(ident) + MARGEN_HIJO_S)
    except subprocess.TimeoutExpired:
        return {"error": {"codigo": "timeout",
                          "mensaje": f"el servicio de «{ident}» no terminó de arrancar a tiempo"}}
    lineas = _texto(r)
    estado = _activo(ident)
    if not estado["activo"]:
        # El servicio sale con 75 cuando la guardia de memoria no lo deja arrancar: su línea lo explica.
        # código de HEAD («memoria»); la guardia midió y el modelo no cabe (encaje real). Que otro modelo esté
        # respondiendo es pasajero: «ocupado» no lleva a probar otro motor.
        from . import convivencia
        return {"error": _error_de_salida(lineas, "ocupado" if convivencia.ocupado_desde(ident, desde) else "memoria")}
    paso(fase="comprobando", paso="comprobando que responde", hechos=2)
    resp = _responder(ident, estado["puerto"])
    if not resp.get("responde"):
        return {"error": {"codigo": "sin-respuesta",
                          "mensaje": f"«{ident}» arrancó pero no respondió ({resp.get('motivo') or 'sin texto'})"}}
    wired = _wired()
    return {"estado": "aplicado", "accion": "cargar", "modelo": ident, "cargado": True,
            "contexto": d.get("contexto"), "respuesta_s": resp.get("segundos"),
            "wired_gib": wired, "puerto": estado["puerto"],
            "efectos": [f"«{d.get('nombre') or ident}» cargado y respondiendo en el puerto {estado['puerto']}"]}


def contestando(ident: str, carga: dict | None = None) -> bool:
    """Si alguien espera una respuesta de `ident`, por un programa o hablando con su motor. El motor que no publica sus ranuras
    está ocupado mientras alguien siga conectado a él, como para el gestor (`servidor/liberacion.py`). `carga`: lo que acaba de
    decir `_activo`, si ya se tiene."""
    carga = carga or _activo(ident)
    if carga["en_vuelo"] > 0:
        return True
    if not (carga.get("propio") and carga.get("puerto") and carga["activo"]):
        return False
    ranuras = _get(carga["puerto"], "/slots")
    if isinstance(ranuras, list):
        return any(isinstance(r, dict) and r.get("is_processing") for r in ranuras)
    from . import procesos
    return procesos.con_clientes(carga["puerto"])


def _lo_sueltan(ident: str, salvo=()) -> bool:
    """Pide que lo suelten a los programas que lo tienen cargado, menos a los de `salvo`. Falso si alguno está contestando otra vez: lo miran con su
    cerrojo, así que no se cuela una respuesta entre mirarlo y apagarlo."""
    import urllib.error
    import urllib.request
    for programa, (puerto, salud) in salud_instancias().items():
        if programa in salvo or not salud or salud.get("modelo") != ident:
            continue
        peticion = urllib.request.Request(f"http://127.0.0.1:{int(puerto)}/descargar?si_ocioso=1", data=b"", method="POST")
        try:
            with urllib.request.urlopen(peticion, timeout=ESPERA_A_QUE_SUELTE_S):
                pass
        except urllib.error.HTTPError as e:
            if e.code == 409:
                return False
        except OSError as e:
            if isinstance(e, TimeoutError) or isinstance(getattr(e, "reason", None), TimeoutError):
                return False   # escucha y no contesta: puede estar respondiendo
    return True


def apagar_acordado(ident: str, *, espera_s: float = 0) -> dict:
    """Apaga un modelo que la persona ha aceptado apagar para hacer sitio, si deja de contestar en `espera_s`."""
    return _liberar(ident, {**(_catalogo().get(ident) or {}), "nombre": _nombre(ident)}, lambda **_: None, acordado=True,
                    limite=time.monotonic() + espera_s)


def _nombre(ident: str) -> str:
    return (_catalogo().get(ident) or {}).get("nombre") or ident


def _sin_acordar(d: dict, acordados) -> dict | None:
    """El error si haría falta apagar un modelo que usa alguien y que la persona no ha aceptado apagar."""
    otro = next((m for m in d.get("apagar") or [] if m["id"] not in acordados and (m.get("usuarios") or m.get("sesiones") or m.get("en_vuelo"))),
                None)
    return otro and {"codigo": "en-uso", "mensaje": idioma.texto("carga_otros_encendidos", nombre=otro["nombre"])}


def apagar_para_encender(ident: str, acordados) -> tuple[str | None, list[dict]]:
    """Apaga, de los `acordados`, los que hacen falta para encender `ident`; a los que contestan, les espera. Con cualquier otro que
    hiciera falta no apaga ninguno. Lo que lo impide, dicho, o None si ya hay sitio; y los apagados, para `volver_a_encender`."""
    d, apagados = diagnostico(ident), []
    if bloqueo := (d.get("bloqueos") or [None])[0]:
        return bloqueo["mensaje"], apagados
    apagar = d.get("apagar") or []
    if sin_acordar := [m["nombre"] for m in apagar if m["id"] not in acordados]:
        return idioma.texto("carga_otros_encendidos", nombre=sin_acordar[0]), apagados
    limite, paso = time.monotonic() + ESPERA_A_QUE_ACABE_S, lambda **_: None
    if error := _esperar_a_que_acaben(apagar, paso, limite):
        return error["mensaje"], apagados
    for m in apagar:
        if error := _liberar(m["id"], m, paso, acordado=True, limite=limite).get("error"):
            return error["mensaje"], apagados
        apagados.append(m)
    return None, apagados


def volver_a_encender(ident: str | None, apagados: list[dict], paso=lambda **_: None) -> list[str]:
    """Deja encendido lo que había cuando aquello para lo que se hizo sitio no ha podido ser: nadie se queda sin modelo por
    intentarlo. Cómo ha ido con cada uno, dicho. `ident` es el que se intentó encender: se para antes, porque aunque todavía no
    conteste puede seguir cargando y ocupar la memoria."""
    if not apagados:
        return []
    if ident:
        with contextlib.suppress(subprocess.TimeoutExpired, OSError):
            _orden(["descargar", ident], timeout=180)
    frases = []
    for m in apagados:
        paso(fase="encendiendo", paso=idioma.texto("carga_volviendo", nombre=m["nombre"]), hechos=2)
        try:
            error = _cargar(m["id"], m, lambda **_: None).get("error")
        except Exception as e:  # noqa: BLE001 — lo que falle aquí no tapa por qué se está volviendo atrás
            error = {"codigo": "ejecucion", "mensaje": type(e).__name__}
        frases.append(idioma.texto("carga_no_vuelve" if error else "carga_vuelve", nombre=m["nombre"]))
    return frases


def _con_lo_que_vuelve(error: dict, frases: list[str]) -> dict:
    return {**error, "mensaje": " ".join([str(error.get("mensaje") or "").rstrip(". ") + ".", *frases])} if frases else error


def _esperar_a_que_acaben(modelos: list[dict], paso, limite: float) -> dict | None:
    """Espera a que ninguno de esos modelos esté contestando, sin cortarles. El error, si alguno no acaba antes de `limite`."""
    while ocupado := next((m for m in modelos if contestando(m["id"])), None):
        if time.monotonic() >= limite:
            return {"codigo": "en-uso", "mensaje": idioma.texto("carga_no_acaba", nombre=ocupado["nombre"])}
        paso(fase="esperando", paso=idioma.texto("carga_esperando", nombre=ocupado["nombre"]), hechos=0)
        time.sleep(1)
    return None


def _liberar(ident: str, d: dict, paso, *, automatico: bool = False, acordado: bool = False, limite: float = 0,
             interrumpir=()) -> dict:
    """`acordado`: la persona ha confirmado que se apague este. Basta con que no esté contestando, y se le espera hasta `limite`,
    aunque lo tenga abierto algún programa: es lo mismo que pasa cuando un programa pide otro modelo. `interrumpir`: a quién ha
    aceptado cortar la persona al pedir que se pare este; no vale para lo que Brida hace sola."""
    if automatico or acordado:
        from . import retencion
        if retencion.de(ident).get("mantener"):
            return {"error": {"codigo": "fijado", "mensaje": f"«{ident}» está fijado y no se descarga automáticamente"}}
    if acordado:
        este = [{"id": ident, "nombre": d.get("nombre") or ident}]
        while True:
            if error := _esperar_a_que_acaben(este, paso, limite):
                return {"error": error}
            if _lo_sueltan(ident):
                break
            if time.monotonic() >= limite:
                return {"error": {"codigo": "en-uso", "mensaje": idioma.texto("carga_no_acaba", nombre=este[0]["nombre"])}}
            time.sleep(1)
    mirar = _activo if automatico or acordado else _se_puede_parar
    carga = mirar(ident)
    contesta = carga["en_vuelo"] > 0 or not acordado and contestando(ident, carga)
    if automatico or acordado:
        if aviso := _aviso_en_uso(ident, {**carga, "sesiones": 0} if acordado else carga, contesta):
            return {"error": aviso}
    elif not _permitido(_a_quien_corta(carga, contesta), interrumpir):
        return {"error": _aviso_en_uso(ident, carga, contesta)}
    elif carga["activo"] and not _lo_sueltan(ident, salvo=[p["programa"] for p in interrumpir if p["contesta"]]):
        # Alguien al que no se podía cortar ha empezado a recibir una respuesta justo ahora.
        return {"error": _aviso_en_uso(ident, carga, True)}
    if not carga["activo"]:
        return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                "ya_estaba": True, "efectos": [f"«{d.get('nombre') or ident}» no estaba cargado"]}
    antes = _wired()
    paso(fase="liberando", paso="liberando la memoria", hechos=1)
    try:
        r = _orden(["descargar", ident], timeout=180)
    except subprocess.TimeoutExpired:
        # código de HEAD («timeout»). Es un fallo al PARAR (causa «no-paro»), no al arrancar: el
        # motor anterior sigue en memoria y probar otro no corresponde, así que no degrada.
        return {"error": {"codigo": "timeout", "mensaje": f"«{ident}» no se paró a tiempo"}}
    estado = mirar(ident)
    if estado["activo"]:
        return {"error": _error_de_salida(_texto(r), "sigue-cargado")}
    despues = _wired()
    liberado = round(antes - despues, 1) if antes is not None and despues is not None else None
    return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
            "wired_gib": despues, "liberado_gib": liberado,
            "efectos": [f"«{d.get('nombre') or ident}» parado"
                        + (f"; la memoria cableada bajó {cantidades.memoria(liberado)}" if liberado else "")]}


def _liberar_para_caber(ident: str, d: dict, paso, efectos: list | None = None, acordados=(), apagados: list | None = None) -> list[str]:
    """Reevalúa la capacidad real después de cada descarga; si no se mide, se detiene. Primero los `acordados`, los que la persona
    confirmó; si faltara sitio, los que nadie usa.

    `efectos` es la lista del trabajo: se rellena en sitio, así sus efectos sobreviven
    a una excepción no controlada (p. ej. un plazo vencido de la guardia). Igual `apagados`, para `volver_a_encender`.
    """
    efectos = [] if efectos is None else efectos
    apagados = [] if apagados is None else apagados
    contexto = d.get("contexto") if d.get("contexto_origen") == "pedido" else None
    actual = diagnostico(ident, contexto)
    if actual.get("cabe_ahora") is True:
        return efectos
    if actual.get("cabe_ahora") is not False:
        raise _Fallo({"codigo": "memoria", "mensaje": "no se puede medir la memoria; no se descarga ningún modelo"},
                      efectos, causa="medicion")
    cargados = _cargados()

    def ya_cabe() -> bool:
        nonlocal actual
        actual = diagnostico(ident, contexto)
        if actual.get("cabe_ahora") not in (True, False):
            raise _Fallo({"codigo": "memoria", "mensaje": "la guardia dejó de medir la memoria; se detuvo la descarga automática"},
                          efectos, causa="medicion")
        return actual["cabe_ahora"]
    limite = time.monotonic() + ESPERA_A_QUE_ACABE_S
    aceptados = [m for m in cargados if m["id"] in acordados]
    if error := _esperar_a_que_acaben(aceptados, paso, limite):
        raise _Fallo(error, efectos)
    for candidato in aceptados:
        parado = _liberar(candidato["id"], candidato, paso, acordado=True, limite=limite)
        if parado.get("error"):
            raise _Fallo(parado["error"], efectos)
        efectos.extend(parado.get("efectos") or [])
        apagados.append(candidato)
        if ya_cabe():
            return efectos
    for candidato in candidatos_liberacion(cargados, ident):
        if candidato["id"] in acordados:
            continue
        reciente = next((m for m in cargados if m["id"] == candidato["id"]), None)
        if not reciente or reciente.get("fijado") or reciente.get("usuarios") or reciente.get("sesiones") \
                or reciente.get("en_vuelo"):
            continue
        parado = _liberar(candidato["id"], candidato, paso, automatico=True)
        if parado.get("error"):
            if parado["error"].get("codigo") in ("en-uso", "fijado"):
                continue
            raise _Fallo(parado["error"], efectos)
        efectos.extend(parado.get("efectos") or [])
        apagados.append(candidato)
        if ya_cabe():
            return efectos
    # agotadas las descargas y el modelo sigue sin caber con una medición válida: encaje real.
    # Código de HEAD («memoria»); la causa «no-cabe» indica al fallback que pruebe otro motor.
    raise _Fallo({"codigo": "memoria", "mensaje": actual.get("motivo") or
                  "no cabe con los modelos ociosos que se pueden descargar"}, efectos, causa="no-cabe")


# Causas internas del fallo de la carga que justifican probar otro motor. El
# contrato de `fallback_hardware` exige estos códigos y un texto libre devuelve «motivo_desconocido»
# (estado «error»), así que el mapeo es causa → código, no a frases. El `codigo` público conserva los
# códigos de HEAD («memoria», «timeout»); la causa interna discrimina el motivo real (ver `_Fallo.causa`).
#
# Solo degradan los fallos de ENCAJE y de ARRANQUE reales: «no-cabe» (medición válida, el modelo no cabe),
# «no-arranca» (el servicio no terminó de arrancar) y «no-respuesta» (arrancó pero no contesta). Las causas
# «medicion» (no se pudo medir la memoria) y «no-paro» (no se pudo parar el modelo anterior) NO degradan:
# sin medición no se degrada a ciegas, y un modelo que no se pudo parar no justifica probar otro motor.
CAUSA_MOTIVO_POR_CAUSA = {
    "no-cabe": "motor_no_cabe",
    "no-arranca": "motor_no_arranca",
    "no-respuesta": "motor_no_responde",
}


def _causa_bloqueo(bloqueo: dict, d: dict) -> str | None:
    """Causa interna de un bloqueo del diagnóstico: solo el «no cabe» con medición válida
    (codigo «memoria» y `cabe_ahora` False) justifica probar otro motor; el resto de bloqueos no."""
    if bloqueo.get("codigo") == "memoria" and d.get("cabe_ahora") is False:
        return "no-cabe"
    return None


def _causa_carga(error: dict) -> str | None:
    """Causa interna de un fallo de `_cargar`: el código público es el de HEAD y la causa
    discrimina. «memoria» (salida 75 de la guardia) es encaje real; «timeout» es que no terminó de
    arrancar; «sin-respuesta» es que arrancó pero no contesta."""
    return {"memoria": "no-cabe", "timeout": "no-arranca", "sin-respuesta": "no-respuesta"}.get(
        str(error.get("codigo") or ""))


def _pin_cambiado(ident: str, anterior: str) -> bool:
    """True si el motor en vigor ahora difiere del que usó la carga: el usuario fijó otro motor
    entre el diagnóstico y la degradación, y el fallback no lo pisa."""
    from . import fallback_hardware

    vigente = fallback_hardware._spec_vigente(ident)
    motor = str(vigente.get("motor_elegido") or vigente.get("motor") or "").strip()
    return bool(motor) and motor != anterior


def _degradar_trabajo(ident: str, d: dict, fallo: dict, causa: str | None = None) -> dict | None:
    """Prueba otro motor cuando la carga falla por hardware.

    `causa` es la causa interna del fallo: solo las causas de encaje/arranque reales («no-cabe»,
    «no-arranca», «no-respuesta») degradan; «medicion» y «no-paro» no. Devuelve el contrato de
    `fallback_hardware.degradar` más «verificado» e «intentado», o None si el fallo no es de motor o el
    modelo no tiene motor conocido. Un «degradado» idempotente no cambió nada en esta ejecución, así que
    solo se da por aplicado si el motor nuevo está sirviendo de verdad (`_activo` + `_responder`); si no
    responde, se conserva el error original. El pin se revalida justo antes de degradar y, si cambió, se
    aborta — el fallback no pisa un pin manual; el pin que la degradación escribe se devuelve con
    «motor-revertir» o «fijar-motor». La ventana entre esta revalidación y `degradar` es mínima pero
    existe: un pin fijado en ese instante sería pisado.
    """
    from . import fallback_hardware

    codigo = CAUSA_MOTIVO_POR_CAUSA.get(str(causa or ""))
    anterior = str(d.get("motor") or "").strip()
    if not codigo or not anterior:
        return None
    contexto = int(d.get("contexto") or 0)
    # agotado el tope de errores por hora, no se intenta otra degradación; se avisa con
    # «fallback:<id>» (el mensaje viaja en el resultado y lo muestra el efecto del trabajo).
    errores = (fallback_hardware._leer_estado(suave=True) or {}).get("errores")
    ventana = fallback_hardware._errores_ventana(
        errores if isinstance(errores, dict) else {}, ident, time.time())
    if len(ventana) >= fallback_hardware.TOPE_ERRORES_POR_HORA:
        mensaje = "el tope de errores por hora se agotó; no se prueba otro motor"
        clave_aviso = f"fallback:{ident}"
        guardado = False
        try:
            from . import avisos
            avisos.registrar_aviso_vigilante(clave_aviso, mensaje)
            guardado = True
        except Exception as error:  # noqa: BLE001 — el fallo queda visible en el resultado del trabajo
            from . import comparativa_motores
            comparativa_motores.log(f"{ident}: no se pudo guardar el aviso del fallback ({type(error).__name__})")
        return {"intentado": False, "estado": "tope-errores", "codigo_motivo": codigo,
                "codigo_error": None, "veredicto": None, "motor": None, "contexto": None,
                "idempotente": False, "verificado": False, "aviso": clave_aviso,
                "aviso_guardado": guardado, "mensaje": mensaje}
    if _pin_cambiado(ident, anterior):
        return {"intentado": False, "estado": "pin-cambiado", "codigo_motivo": codigo,
                "codigo_error": None, "veredicto": None, "motor": None, "contexto": None,
                "idempotente": False, "verificado": False,
                "mensaje": "el motor del modelo cambió mientras se cargaba; no se pisa el cambio"}
    res = fallback_hardware.degradar(ident, codigo, anterior={"motor": anterior, "contexto": contexto},
                                     contexto=contexto or None)
    fb = {"intentado": True, "estado": res.get("estado"), "codigo_motivo": res.get("codigo_motivo"),
          "codigo_error": res.get("codigo_error"), "veredicto": res.get("veredicto"),
          "motor": res.get("motor"), "contexto": res.get("contexto"),
          "idempotente": bool(res.get("idempotente")), "verificado": False,
          "mensaje": res.get("mensaje")}
    if res.get("estado") == "degradado":
        if fb["idempotente"]:
            # La degradación ya se hizo en esta hora; solo vale si el motor nuevo sirve de verdad.
            activo = _activo(ident)
            responde = bool(activo.get("puerto")) and _responder(ident, activo["puerto"]).get("responde")
            fb["verificado"] = bool(activo.get("activo")) and bool(responde)
        else:
            # `comparativa_motores.aplicar` ya comprobó el motor nuevo con su prueba de humo antes de
            # devolver «aplicado»; aquí no se repite la comprobación.
            fb["verificado"] = True
        if fb["verificado"]:
            try:
                fallback_hardware.registrar_par_vigilante(
                    ident, str(fb.get("motor") or ""), "auto",
                    cupo=fallback_hardware.CUPO_DEGRADADO, reinicios=[])
            except Exception as error:  # noqa: BLE001 — se informa para que no se oculte una transición incompleta
                fb["verificado"] = False
                fb["estado"] = "registro-fallido"
                fb["mensaje"] = f"el motor cambió, pero no se pudo registrar el par del vigilante ({type(error).__name__})"
        if not fb["verificado"]:
            # Degradación no verificada se revierte; el trabajo termina en fallo con el veredicto y
            # la alternativa.
            from . import comparativa_motores
            rev = comparativa_motores.revertir(
                ident, {"motor": anterior, "contexto": contexto},
                motivo="la degradación no quedó verificada")
            fb["override_cambio"] = not rev.get("ok", False)
            fb["revertido"] = bool(rev.get("ok"))
            fb["mensaje"] = "la degradación no quedó verificada; se revirtió"
    return fb


def ejecutar_trabajo(jid: str) -> dict:
    """Cuerpo del hijo: actualiza el registro y deja el resultado comprobado."""
    from . import generar, procesos, trabajos

    t = trabajos.leer(jid) or {}
    if t.get("tipo") != TIPO:
        return {"job_id": jid, "estado": "ignorado"}
    meta = dict(t.get("meta") or {})
    ident, accion = meta.get("modelo"), meta.get("accion")
    pid = os.getpid()
    trabajos.iniciar(jid, pid=pid, inicio=procesos.inicio(pid))

    def paso(**c):
        _progreso(jid, **c)
    efectos, apagados, intentado = [], [], None

    try:
        # Revalida al empezar: la memoria de hace un minuto ya no vale.
        contexto_pedido = meta.get("contexto") if meta.get("contexto_origen") == "pedido" else None
        d = (diagnostico(ident, contexto_pedido, medir_memoria=False) if accion == "liberar"
             else diagnostico(ident, contexto_pedido))
        if not d.get("en_catalogo"):
            raise RuntimeError("el modelo ya no está en el catálogo")
        if bloqueo := (d.get("bloqueos") or [None])[0]:
            raise _Fallo(bloqueo, causa=_causa_bloqueo(bloqueo, d))
        meta.update(contexto=d.get("contexto"), contexto_configurado=d.get("contexto_configurado"))
        _guardar(jid, meta=meta)
        paso(fase="verificando", paso="revalidando la memoria", hechos=0)
        if accion in ("cargar", "reiniciar"):
            # Aviso temprano (solo lectura): generación o carga en curso. Las generaciones las toma el
            # cerrojo de la reserva, que es la verdad: la muralla no puede hacerla atómica.
            muralla = _muralla_carga(trabajo_actual=jid)
            if muralla:
                raise _Fallo(muralla)
            acordados = meta.get("apagar") or ()
            if (acordados or accion == "reiniciar") and (error := _sin_acordar(d, acordados)):
                raise _Fallo(error)
            # Antes de reservar: puede tardar minutos.
            if error := _esperar_a_que_acaben([m for m in d.get("apagar") or [] if m["id"] in acordados], paso,
                                              time.monotonic() + ESPERA_A_QUE_ACABE_S):
                raise _Fallo(error)
            with _reserva_generacion() as motor_ocupado:
                if motor_ocupado:
                    raise _Fallo({"codigo": "ocupado",
                                  "mensaje": f"hay trabajo de modelos en marcha con «{motor_ocupado}»; "
                                             "no se carga hasta que termine — espere a que termine y reintente"})
                if accion == "reiniciar":
                    r = _liberar(ident, d, paso, interrumpir=meta.get("interrumpir") or ())
                    if r.get("error"):
                        # un «timeout» al liberar es que no se pudo PARAR (causa «no-paro»);
                        # no degrada. El resto de errores de `_liberar` tampoco son fallo de motor.
                        raise _Fallo(r["error"],
                                     causa="no-paro" if r["error"].get("codigo") == "timeout" else None)
                    efectos = list(r.get("efectos") or [])
                else:
                    r, efectos = {}, []
                if accion == "cargar":
                    _liberar_para_caber(ident, d, paso, efectos, acordados, apagados)
                    d = diagnostico(ident, contexto_pedido)
                    if bloqueo := (d.get("bloqueos") or [None])[0]:
                        raise _Fallo(bloqueo, efectos, causa=_causa_bloqueo(bloqueo, d))
                # Segunda comprobación, justo antes de cargar: una migración que nueva puede haber
                # empezado durante _liberar (que puede tardar hasta 180 s). Las generaciones son
                # impensables aquí: la reserva tiene sus cerrojos tomados.
                muralla = _muralla_carga(ignorar=frozenset((*generar.MOTORES, "haru-mlx")), trabajo_actual=jid)
                if muralla:
                    raise _Fallo(muralla, efectos)
                paso(fase="encendiendo", paso="encendiendo el servicio", hechos=2 if accion == "reiniciar" else 1)
                intentado = ident
                c = _cargar(ident, d, paso)
                if c.get("error"):
                    raise _Fallo(c["error"], efectos, causa=_causa_carga(c["error"]))
                efectos += list(c.get("efectos") or [])
                r = {**c, **{k: v for k, v in r.items() if k != "estado"}}
        elif accion == "liberar":
            r = _liberar(ident, d, paso, interrumpir=meta.get("interrumpir") or ())
            if r.get("error"):
                raise _Fallo(r["error"])
            efectos = list(r.get("efectos") or [])
        else:
            r, efectos = {}, []
        resultado = {"estado": "aplicado", "accion": accion, "modelo": ident,
                     "contexto": d.get("contexto"), "contexto_max_ahora": d.get("contexto_max_ahora"),
                     "cargado": _activo(ident)["activo"], "efectos": efectos,
                     "liberado_gib": r.get("liberado_gib"), "wired_gib": r.get("wired_gib"),
                     **({"veredicto": r["veredicto"]} if r.get("veredicto") else {})}
        meta["resultado"] = resultado
        _cerrar(jid, meta, resultado)
        return {"job_id": jid, "estado": "completado"}
    except _Fallo as e:
        resultado = {"estado": "fallo", "accion": accion, "modelo": ident, "error": e.error,
                     "efectos": list(e.efectos or [])}
        if accion in ("cargar", "reiniciar"):
            # el fallo es de hardware y puede haber otro motor que probarse. El resultado cuenta la
            # degradación («fallback») y, si el motor nuevo sirve de verdad, el trabajo sale aplicado con su
            # veredicto; si no, se conserva el error original con el detalle de por qué no se degradó. Una
            # degradación que revienta no tapa el fallo del trabajo; se conserva el error original.
            try:
                fb = _degradar_trabajo(ident, d, e.error, causa=e.causa)
            except Exception:  # noqa: BLE001
                fb = None
            if fb:
                resultado["fallback"] = fb
                if fb.get("estado") in ("pin-usuario", "pin-cambiado", "tope-errores"):
                    # el pin lo fijó el usuario o cambió durante la carga; no se pisa.
                    # Se avisa igual que «pin-usuario» y el usuario decide.
                    aviso = fb.get("veredicto") or fb.get("mensaje")
                    if aviso:
                        resultado["efectos"] = list(resultado.get("efectos") or []) + [aviso]
                if fb.get("estado") == "degradado" and fb.get("verificado"):
                    resultado = {"estado": "aplicado", "accion": accion, "modelo": ident,
                                 "contexto": fb.get("contexto") or d.get("contexto"),
                                 "contexto_max_ahora": d.get("contexto_max_ahora"),
                                 "cargado": _activo(ident)["activo"],
                                 "efectos": list(e.efectos or []),
                                 "liberado_gib": None, "wired_gib": _wired(),
                                 "fallback": fb,
                                 "veredicto": fb.get("veredicto")}
            if resultado.get("error"):
                frases = volver_a_encender(intentado, apagados, paso)
                resultado["error"] = _con_lo_que_vuelve(resultado["error"], frases)
        meta["resultado"] = resultado
        _cerrar(jid, meta, resultado)
        return {"job_id": jid, "estado": "completado"} if not resultado.get("error") else {"job_id": jid, "estado": "fallido"}
    except Exception as e:  # noqa: BLE001
        frases = volver_a_encender(intentado, apagados, paso)
        meta["resultado"] = {"estado": "fallo", "accion": accion, "modelo": ident,
                             "error": _con_lo_que_vuelve({"codigo": "ejecucion",
                                                          "mensaje": f"la acción no se pudo completar ({type(e).__name__})"}, frases),
                             "efectos": list(efectos)}
        _cerrar(jid, meta, meta["resultado"])
        return {"job_id": jid, "estado": "fallido"}


class _Fallo(Exception):
    """Un fallo del trabajo. `causa` discrimina el motivo REAL del fallo: el `codigo` público
    conserva los códigos de HEAD («memoria», «timeout»), y la causa interna («no-cabe», «no-arranca»,
    «no-respuesta», «medicion», «no-paro») decide si el fallback degrada y con qué código."""

    def __init__(self, error: dict, efectos=None, causa: str | None = None):
        super().__init__(error.get("mensaje") or "fallo")
        self.error = error
        self.efectos = list(efectos or [])
        self.causa = causa


# ─────────────────────────── Lecturas para la app ───────────────────────────


def _vivo(t: dict) -> bool:
    from . import trabajos

    if t.get("estado") in ESTADOS_TERMINALES:
        return False
    return trabajos.vivo(t)


def _veredicto(meta: dict) -> dict:
    """«Usé X porque Y», solo en cargas o reinicios que acabaron con otro motor; el resto no lleva la clave."""
    texto = (meta.get("resultado") or {}).get("veredicto") if meta.get("accion") in ("cargar", "reiniciar") else None
    return {"veredicto": texto} if texto else {}


def estado(jid: str) -> dict | None:
    """Contrato de `trabajo estado` para los trabajos de carga; None si el id no es de esta familia."""
    from . import trabajos

    t = trabajos.leer(str(jid))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = dict(t.get("meta") or {})
    bruto = t.get("estado")
    if bruto in ("aceptado", "preparado"):
        actual = "aceptado"
    elif bruto == "en_curso":
        actual = "ejecutando"
    elif bruto in ("fallido", "cancelado", "completado"):
        actual = bruto
    else:
        actual = "ejecutando"
    if actual == "ejecutando" and not _vivo(t):
        actual = "fallido"
        meta.setdefault("error", {"codigo": "trabajador",
                                  "mensaje": "el proceso del trabajo terminó sin registrar su resultado"})
    return {
        "version_contrato": VERSION_CONTRATO,
        "job_id": str(jid),
        "tipo": TIPO,
        "estado": actual,
        "paso": meta.get("paso"),
        "progreso": meta.get("progreso") or {"hechos": None, "total": None, "unidad": None},
        "red": meta.get("red") or {"usa": False, "proveedores": []},
        "lee_llavero": False,
        "propagacion": meta.get("propagacion"),
        "cancelable": False,   # parar el hijo no apaga el servicio: se cancela desde la app tras terminar
        "accion": meta.get("accion"),
        "modelo": meta.get("modelo"),
        "contexto": meta.get("contexto"),
        "resultado": meta.get("resultado"),
        "efectos": (meta.get("resultado") or {}).get("efectos") or [],
        **_veredicto(meta),
        "error": meta.get("error"),
    }


def cancelar(jid: str) -> dict | None:
    from . import trabajos

    t = trabajos.leer(str(jid))
    if not t or t.get("tipo") != TIPO:
        return None
    if t.get("estado") in ESTADOS_TERMINALES:
        return None
    sal = estado(jid) or {}
    return {**sal, "error": {"codigo": "no-cancelable",
                             "mensaje": "una carga o una parada no se cancela a medias; espera a que termine"}}


def resumen() -> dict:
    """Último trabajo por modelo, para el estado vivo de las tarjetas (lectura barata: solo el registro)."""
    from . import trabajos

    ahora = time.time()
    ultimo: dict[str, dict] = {}
    for t in trabajos.listar():
        if t.get("tipo") != TIPO:
            continue
        meta = t.get("meta") or {}
        ident = meta.get("modelo")
        if not ident:
            continue
        vivo = _vivo(t) or t.get("estado") in ("aceptado", "preparado")
        if not vivo:
            edad = ahora - float(t.get("actualizado") or t.get("creado") or 0)
            limite = VIDA_FALLO_S if t.get("estado") == "fallido" else VIDA_EXITO_S
            # reloj: lo terminado se sigue enseñando
            if edad > limite:
                continue
        anterior = ultimo.get(ident)
        if anterior and float(anterior.get("actualizado") or 0) > float(t.get("actualizado") or 0):
            continue
        ultimo[ident] = {
            "id": ident,
            "job_id": t.get("id"),
            "accion": meta.get("accion"),
            "estado": ("ejecutando" if vivo else t.get("estado")),
            "paso": meta.get("paso"),
            "progreso": meta.get("progreso"),
            "contexto": meta.get("contexto"),
            "mensaje": (meta.get("error") or {}).get("mensaje") if t.get("estado") == "fallido" else meta.get("paso"),
            "codigo_error": (meta.get("error") or {}).get("codigo") if t.get("estado") == "fallido" else None,
            "actualizado": t.get("actualizado"),
            # Cuándo empezó el trabajo: la franja de Trabajar cuenta con él lo que lleva la carga.
            "inicio": t.get("creado"),
        }
        ultimo[ident].update(_veredicto(meta))
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "modelos": sorted(ultimo.values(), key=lambda x: x["id"]), "red": {"usa": False},
            "lee_llavero": False, "error": None}


def main(argv: list[str] | None = None) -> int:
    a = list(argv if argv is not None else sys.argv[1:])
    if len(a) != 1:
        print(json.dumps({"version_contrato": VERSION_CONTRATO, "estado": "error",
                          "error": {"codigo": "orden", "mensaje": "uso: python -m gestor_modelos.carga <job_id>"}},
                         ensure_ascii=False))
        return 2
    salida = ejecutar_trabajo(a[0])
    print(json.dumps(salida, ensure_ascii=False))
    return 0 if salida.get("estado") in ("completado", "ignorado") else 1


if __name__ == "__main__":
    raise SystemExit(main())
