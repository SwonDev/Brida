"""Estado del gestor: catálogo, backend activo, sesiones y parada."""

from __future__ import annotations

import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request

from gestor_modelos import cantidades, idioma, modalidades, procesos, registro_puertos, rutas, util

from . import contexto as _contexto
from .contexto import CATALOGO, GRACIA, GRACIA_SIN_ENVOLTORIO, LIB, cargar_catalogo, instancia_de, log
from .memoria import (
    MARGEN_TURNO_MLX_GIB,
    MOTIVO_SIN_MEDIDA,
    WIRED_SISTEMA_GIB,
    _RAM_GIB,
    _anotar_huella,
    _pide_mas_que_el_catalogo,
    anotar_corte,
    anotar_fallo_de_arranque,
    anotar_medida,
    memoria_disponible_mlx_gib,
    memoria_estimada_gib,
    motivo_no_cabe,
    reserva_macos_gib,
    wired_gib,
)
from .peticiones import PresupuestoKV, Turno
from .procesos_motor import otros_llama_servers, proceso_vivo, soltar_hermano
from .liberacion import _cancelar_prueba_de_motor, motivo_de_no_soltar
from .lanzamiento import _contacto, _puerto_servidor, puerto_dedicado
from .ordenes_motor import OrdenMotorMixin
from .carga_motor import CargaMotorMixin

INSISTIR_S = 30   # al modelo propio que no contesta, antes de darlo por colgado y volver a cargarlo


class Gestor(CargaMotorMixin, OrdenMotorMixin):
    def __init__(self) -> None:
        self.catalogo = cargar_catalogo()
        self._mtime_catalogo = self._mtime()
        self.backend_pid: int | None = None
        self.backend_modelo: str | None = None
        # Motor «externo»: un servidor dedicado y compartido (p. ej. Inkling 2 Mini en su
        # LaunchAgent) al que este gestor solo reenvía. No lo arranca ni lo para.
        self.puerto_activo: int = _contexto.PUERTO_BACKEND
        self.backend_externo: bool = False
        # Con qué se está sirviendo (p. ej. «mlx-serve» o «respaldo llamacpp»): el
        # relay lo mira para saber si ante un rechazo por memoria cabe el respaldo.
        self.backend_etiqueta: str | None = None
        self.causa_respaldo: str | None = None   # por qué el último modelo quedó servido con su respaldo
        # Lo efectivo del último arranque, para que /health y la ficha de un motor real
        # puedan decir el contexto y su aviso, no solo el simulador.
        self.contexto_efectivo: int | None = None
        self.paralelismo_efectivo: int | None = None
        self.contexto_aviso: str | None = None
        self.sesiones = 0
        # Peticiones que se están sirviendo AHORA. La descarga por inactividad no puede
        # disparar con una en marcha: un plazo programado al acabar una petición venció
        # durante la siguiente (un prefill de 120k tokens) y el gestor descargó el
        # modelo a mitad de respuesta.
        self.en_vuelo = 0
        # De ellas, las que ya tienen a su modelo atendiendo, por modelo. Una que espera a que se encienda no es una
        # respuesta de nadie: contarla como del modelo que la instancia tenía antes hacía esperar a otros gestores.
        self.respuestas: dict[str, int] = {}
        self._cerrojo_respuestas = threading.Lock()
        self._por_programar = False   # si un hilo ya espera a que acabe una carga para programar la descarga
        self.kv = PresupuestoKV(self.conviven, self.es_dedicado)
        self.lock = threading.RLock()
        # (modelo, puerto) → el proceso que ya se comprobó que es su servidor y cuándo empezó (un PID se reutiliza):
        # mientras viva no se vuelve a mirar.
        self.comprobados: dict[tuple[str, int], tuple[int, int]] = {}
        self.ajenos: set[tuple[str, int]] = set()
        self.temporizador: threading.Timer | None = None
        self._vence = 0.0   # cuándo vence el temporizador de descarga en marcha
        self.parando = False
        self._py_mlx: str | None | bool = False   # False = aún sin calcular

    def contar_en_vuelo(self, cuanto: int) -> None:
        """Sin `lock`, que retiene quien carga un modelo: la petición puede ser para otro, ya encendido."""
        with self._cerrojo_respuestas:
            self.en_vuelo = max(0, self.en_vuelo + cuanto)

    def contar_respuesta(self, ident: str | None, cuanto: int) -> None:
        with self._cerrojo_respuestas:
            if quedan := self.respuestas.pop(ident or "", 0) + cuanto:
                self.respuestas[ident or ""] = quedan

    def respondiendo(self) -> dict[str, int]:
        with self._cerrojo_respuestas:
            return dict(self.respuestas)

    # --- catálogo ----------------------------------------------------------

    def es_dedicado(self, ident: str) -> bool:
        return bool(puerto_dedicado(self.catalogo.get(ident) or {}))

    def conviven(self, uno: str | None, otro: str | None) -> bool:
        """Solo deja solaparse a dos servidores dedicados que caben en ambos sentidos."""
        if not uno or not otro or uno == otro:
            return False
        specs = [self.catalogo.get(m) or {} for m in (uno, otro)]
        if not all(puerto_dedicado(spec) for spec in specs):
            return False
        try:
            estimaciones = [memoria_estimada_gib(m, spec) for m, spec in zip((uno, otro), specs)]
            pide = [estimacion[0] for estimacion in estimaciones]
            if not all(pide):
                return False
            return all(
                motivo_no_cabe(
                    modelo, WIRED_SISTEMA_GIB + pide[1 - i], pide[i],
                    estimaciones[i][1], "conviviendo", specs[i]
                ) is None
                for i, modelo in enumerate((uno, otro))
            )
        except (KeyError, TypeError, ValueError, OverflowError):
            return False

    @staticmethod
    def _mtime() -> float:
        # Recarga si cambia el catálogo generado, el de modalidades o el registro de puertos: son tres ficheros.
        mtimes = []
        for ruta in (CATALOGO, modalidades.CATALOGO_MODALIDADES, rutas.SERVICIOS):
            try:
                mtimes.append(os.path.getmtime(ruta))
            except OSError:
                pass
        return max(mtimes, default=0.0)

    def refrescar_catalogo(self) -> None:
        """Recarga el catálogo si `mcode-catalogo` lo ha reescrito.

        El gestor vive como LaunchAgent (no muere entre sesiones), así que sin esto
        un modelo recién descargado no aparecería hasta reiniciarlo. Mirar el mtime
        cuesta un `stat` por petición: nada.
        """
        m = self._mtime()
        if m and m != self._mtime_catalogo:
            nuevo = cargar_catalogo()
            if nuevo:
                self.catalogo = nuevo
                log(f"catálogo recargado: {len(nuevo)} modelos")
            self._mtime_catalogo = m

    def puerto_vigente(self, ident: str, puerto: int) -> int:
        """Dónde hay que buscar ahora a `ident`: al arrancar puede cambiar del `puerto` en el que se le esperaba."""
        self.refrescar_catalogo()
        vigente = puerto_dedicado(self.catalogo.get(ident) or {}) or puerto
        if vigente != puerto:
            log(f"{ident}: su puerto ha cambiado de {puerto} a {vigente}; lo sigo")
        return vigente

    def comprobado(self, ident: str, puerto: int) -> int | None:
        """El proceso que ya se comprobó que es su servidor en ese puerto, si sigue vivo."""
        pid, inicio = self.comprobados.get((ident, puerto), (0, 0))
        return pid if pid and procesos.inicio(pid) == inicio else None

    def es_su_servidor(self, ident: str, spec: dict, puerto: int, *, sin_servicio: bool | None = None) -> bool | None:
        """¿Quien contesta en `puerto` es el servidor de `ident`? A otro programa no se le manda lo que escribe la
        persona, y sin saberlo (`None`) tampoco. Se recuerda por proceso, para no comprobarlo en cada petición."""
        clave = (ident, puerto)
        if self.comprobado(*clave):
            return True
        self.comprobados.pop(clave, None)
        suyo, pid = registro_puertos.es_su_servidor(ident, spec, puerto, sin_servicio=sin_servicio)
        if pid and (inicio := procesos.inicio(pid)):
            self.comprobados[clave] = pid, inicio
        if suyo:
            self.ajenos.discard(clave)
        elif suyo is False and clave not in self.ajenos:   # quien espera pregunta cada segundo: se anota una vez
            self.ajenos.add(clave)
            log(f"{ident}: en el puerto {puerto} contesta otro programa; no le mando nada")
        return suyo

    def capacidad_kv(self, ident: str) -> int | None:
        """Tokens de la caché KV que comparten las ranuras del modelo, o None si no la comparten.

        Solo aplica a llama-server con varias ranuras y `--kv-unified`: con una ranura
        el propio servidor pone en cola, y mlx-serve tiene su propia admisión.
        """
        spec = self.catalogo.get(ident) or {}
        extra = spec.get("extra_args") or []
        if (spec.get("motor") == "mlx" or int(spec.get("parallel_slots") or 1) <= 1
                or not ({"--kv-unified", "-kvu"} & set(extra))):
            return None
        return int(spec.get("contexto") or 0) or None

    # --- backend -----------------------------------------------------------

    def backend_vivo(self) -> bool:
        if self.backend_externo:
            if _contacto(self.puerto_activo, self.ruta_salud) is not False:   # el que tarda sigue ahí
                return True
            self.backend_externo, self.backend_modelo = False, None
            self.puerto_activo = _contexto.PUERTO_BACKEND
            return False
        if not self.backend_pid:
            return False
        if proceso_vivo(self.backend_pid):
            return True
        self._olvidar_backend()
        return False

    ruta_salud = "/health"  # la del motor que sirve ahora; uzu no tiene /health

    def salud_backend(self, timeout: int = 3, ruta: str | None = None, puerto: int | None = None) -> bool:
        try:
            with urllib.request.urlopen(
                f"http://127.0.0.1:{puerto or self.puerto_activo}{ruta or self.ruta_salud}", timeout=timeout
            ) as r:
                return r.status == 200
        except Exception:
            return False

    def ya_estaba(self, ident: str) -> bool:
        """El modelo ya está servido. Quien llama lo pararía si no: al que está respondiendo a otra petición no se le para
        por tardar en decir su salud, y a uno que calla se le insiste `INSISTIR_S`."""
        if not self.backend_vivo() or self.backend_modelo != ident:
            return False
        if self.salud_backend():
            return True
        fin = time.monotonic() + INSISTIR_S
        while (contesta := _contacto(self.puerto_activo, self.ruta_salud, 3)) is None:
            if self.respondiendo().get(ident):
                return True
            if time.monotonic() >= fin or not self.backend_vivo():
                return False
            time.sleep(0.5)
        return contesta

    def alias_backend(self) -> str | None:
        """El id que el backend dice servir. Sirve para no responder con el modelo
        equivocado si algo arrancó otra cosa en el mismo puerto."""
        try:
            with urllib.request.urlopen(
                f"http://127.0.0.1:{self.puerto_activo}/v1/models", timeout=3
            ) as r:
                d = json.load(r)
            # llama.cpp devuelve las dos formas; `data` es la de OpenAI.
            if isinstance(d.get("data"), list) and d["data"]:
                return d["data"][0].get("id")
            if isinstance(d.get("models"), list) and d["models"]:
                return d["models"][0].get("name")
        except Exception:
            pass
        return None

    def modelo_responde(self, ident: str, timeout: int = 60) -> bool:
        """Que el backend sirva el modelo DE VERDAD, no sólo que esté en pie.

        `salud_backend()` mira /health, y eso no basta:, con el Bonsai arrancado con la caché KV en f16, el pool de
        Metal se quedó sin memoria (`kIOGPUCommandBufferCallbackErrorOutOfMemory`), el backend entró en estado de error
        y **aun así /health siguió devolviendo 200**. El gestor lo dio por «listo» y apuntó una medida de 0,15 GiB, que
        habría dejado la guardia ciega para siempre. Una generación de un token es barata y no se puede falsear. Se le
        pide hasta tres veces: que tarde no dice que no pueda.
        """
        # mlx_lm.server solo registra el alias `default_model`; usar el id del
        # catálogo aquí lo interpreta como un repo remoto y da 404 en el preflight.
        modelo_prueba = (
            "default_model"
            if (self.catalogo.get(ident) or {}).get("motor") == "mlx"
            else ident
        )
        cuerpo = json.dumps({
            "model": modelo_prueba,
            "messages": [{"role": "user", "content": "."}],
            "max_tokens": 1,
            "temperature": 0,
        }).encode()
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.puerto_activo}/v1/chat/completions",
            data=cuerpo, headers={"Content-Type": "application/json"}, method="POST",
        )
        for _ in range(3):
            try:
                with urllib.request.urlopen(req, timeout=timeout) as r:
                    return r.status == 200
            except Exception as error:
                if not util.tarda(error) or not self.backend_vivo():
                    return False
        return False

    def _asegurar_backend(self, ident: str, solo_respaldo: bool, turno: Turno) -> tuple[bool, str]:
        with self.lock:
            self.refrescar_catalogo()
            if self.ya_estaba(ident):
                if not solo_respaldo or (self.backend_etiqueta or "").startswith("respaldo"):
                    return True, "ya estaba"

            spec = self.catalogo.get(ident)
            if not spec:
                return False, f"«{ident}» no está en el catálogo"
            if spec.get("ambiguo"):
                return False, f"«{ident}» tiene varias cuantizaciones sin elegir"
            from gestor_modelos import motores_desinstalados
            if motivo := motores_desinstalados.motivo_de_modelo(spec):
                return False, motivo
            _cancelar_prueba_de_motor()

            if spec.get("proxy_externo"):
                # LM Studio: solo se reenvía a su servidor. No se arranca, no se para
                # y no se usa launchd; si está apagado, se dice.
                return self._usar_proxy_externo(ident, spec)

            if spec.get("motor") == "externo" or spec.get("compartido"):
                puerto = _puerto_servidor(spec)
                if not puerto:
                    return False, f"«{ident}» es externo pero el catálogo no dice su puerto"
                return self._usar_externo(ident, spec, puerto)

            ajenos = otros_llama_servers()
            # «Un modelo a la vez» nació en el Mac de 24 GB. Con RAM de sobra (uno
            # de 128 GB sirve al segundo equipo mientras los harnesses locales usan el
            # suyo) se deja convivir si el wired RESULTANTE cabe bajo el techo; si no
            # cabe, se aplica la regla de siempre: soltar al hermano o negarse.
            if ajenos and _RAM_GIB >= 64:
                base_conv = wired_gib()
                if base_conv is not None:
                    base_conv = max(0.0, base_conv - self._gib_que_se_van(ident))
                    pedira_conv, origen_conv = memoria_estimada_gib(ident, spec)
                    if motivo_no_cabe(ident, base_conv, pedira_conv, origen_conv, "conviviendo", spec) is None:
                        log(f"{ident} cabe junto a {len(ajenos)} modelo(s) de otros "
                            f"(wired {cantidades.cifra(base_conv)} + {cantidades.memoria(pedira_conv)}): conviven")
                        ajenos = []
            extranos = [(pid, cmd) for pid, cmd in ajenos if instancia_de(cmd) is None]
            if extranos:
                pid, cmd = extranos[0]
                log(f"hay otro modelo cargado (pid {pid}) y no caben los dos en memoria: {cmd[:110]}")
                if otro := self._modelo_en(cmd, self._puertos_de_servicios()):
                    return False, idioma.texto("modelo_encendido", modelo=ident, otro=otro)
                return False, idioma.texto("modelo_de_fuera")
            # El modelo de otro harness: se le pide que lo suelte (el último que pide manda), si sirve de algo y nadie lo
            # retiene.
            hermanos = [(instancia_de(cmd) or "?", pid) for pid, cmd in ajenos]
            if hermanos and not solo_respaldo:
                pedira, origen = memoria_estimada_gib(ident, spec)
                if motivo := motivo_no_cabe(ident, 0.0, pedira, origen, "ahora", spec):
                    anotar_corte(ident, "carga_rechazada", self._spec_definitiva(ident, spec))
                    return False, motivo
            if hermanos and (motivo := motivo_de_no_soltar(ident, {nombre for nombre, _ in hermanos})):
                return False, motivo
            for nombre, pid in hermanos:
                ok, motivo = soltar_hermano(nombre, pid, ident, turno)
                if not ok:
                    return False, motivo

            base = wired_gib()
            if base is None:
                return False, MOTIVO_SIN_MEDIDA

            candidatos = self.candidatos(spec)
            if solo_respaldo:
                candidatos = [c for c in candidatos if c[0].startswith("respaldo")]
                if not candidatos:
                    return False, f"«{ident}» no tiene respaldo"
            else:
                # La guardia que decide: no "¿cabe ahora?" sino "¿en cuánto quedará?".
                # Va ANTES de parar el modelo anterior, para no dejarte sin nada si el
                # nuevo no cabe. Al pasar a respaldo no aplica: se sustituye el MISMO
                # modelo y la comprobación se repite, por candidato, tras pararlo.
                if motivo := self._sin_sitio(ident, spec, base):
                    anotar_corte(ident, "carga_rechazada", self._spec_definitiva(ident, spec))
                    return False, motivo

            if self.backend_externo:   # el dedicado sigue encendido por su cuenta: no hay nada que parar ni que esperar
                self.parar_backend()
            if self.backend_vivo():
                log(f"cambio de modelo: {self.backend_modelo} → {ident} (wired antes {base:.1f})")
                self.parar_backend()
                if not self.esperar_a_que_baje_el_wired(base):
                    return False, "el modelo anterior no liberó su memoria a tiempo. Vuelve a intentarlo en un momento"

            fallos = []
            causa_respaldo = "motor_no_cabe" if solo_respaldo else "motor_no_arranca"
            # mlx-serve solo se intenta si, con SU cuenta de memoria, cabe un turno
            # normal después de cargar los pesos. Si no, directo al respaldo.
            if (len(candidatos) > 1 and candidatos[0][1].get("motor") == "mlx-serve"
                    and any(e.startswith("respaldo") for e, _ in candidatos)):
                libre = memoria_disponible_mlx_gib()
                necesita = (candidatos[0][1].get("pesos_gib") or 8.5) + reserva_macos_gib() + MARGEN_TURNO_MLX_GIB
                if libre is not None and libre < necesita:
                    log(f"{ident}: mlx-serve vería {cantidades.memoria(libre)} disponibles y necesita ~{cantidades.cifra(necesita)} "
                        "(pesos + reserva de macOS + un turno); uso el respaldo directamente")
                    fallos.append(f"mlx-serve: memoria disponible {cantidades.cifra(libre)} < {cantidades.memoria(necesita)}")
                    causa_respaldo = "motor_no_cabe"
                    candidatos = [c for c in candidatos if c[0].startswith("respaldo")]
            for i, (etiqueta, cand) in enumerate(candidatos):
                # La decisión se toma sobre la memoria que hay AHORA — tras parar el
                # modelo anterior o el intento fallido —, y con lo que pide ESTE
                # candidato (el GGUF de respaldo no pide lo mismo que el MLX). Sin
                # esto, un modelo que no cabe pasa por bueno y se arranca encima del
                # que se acaba de matar: el pico del último kernel panic.
                base = wired_gib()
                if base is None:
                    return False, MOTIVO_SIN_MEDIDA
                pedira, origen = memoria_estimada_gib(ident, cand)
                motivo = motivo_no_cabe(ident, base, pedira, origen,
                                        "ahora" if i == 0 else "tras el intento anterior", cand)
                if motivo:
                    anotar_corte(ident, "carga_rechazada", self._spec_definitiva(ident, cand))
                    fallos.append(f"{etiqueta}: {motivo}")
                    break

                base_arranque = base
                ok, motivo = self._arrancar(ident, cand)
                if not ok:
                    anotar_fallo_de_arranque(ident)
                    fallos.append(f"{etiqueta}: {motivo}")
                    log(f"{ident}: falló con {etiqueta} ({motivo})")
                    self.parar_backend()
                    self.esperar_a_que_baje_el_wired(base_arranque, limite=20)
                    continue

                self.backend_modelo = ident
                self.backend_etiqueta = etiqueta
                self.causa_respaldo = causa_respaldo if etiqueta.startswith("respaldo") else None
                ahora = wired_gib()
                # Lo que ocupa el backend recién cargado, para descontarlo si luego se
                # pide CAMBIAR a otro modelo (ver la guardia previa en asegurar_backend).
                self.consumo_backend = (max(0.0, ahora - base_arranque)
                                        if ahora is not None and base_arranque is not None else None)
                log(f"{ident} listo con {etiqueta}"
                    + (f" (wired {cantidades.memoria(ahora)})" if ahora is not None else " (wired: sin medida)"))
                if "(versión anterior)" in etiqueta and i > 0:
                    previo = candidatos[i - 1][1]
                    if previo.get("motor") == cand.get("motor"):
                        self.vetar_version(previo["binario"])
                # Lo que ha crecido el wired es lo que pide ESTE modelo, medido. Es el
                # dato que la próxima vez usa la guardia en lugar de la estimación. Si
                # falta alguna de las dos medidas no se anota nada: un número mal
                # apuntado deja la guardia mal calibrada para siempre. Y con
                # `medir: false` tampoco (la KV de mlx-serve crece después).
                if (cand.get("medir", True) and origen != "medido" and ahora is not None
                        and base_arranque is not None and ahora > base_arranque
                        and not _pide_mas_que_el_catalogo(ident)):
                    anotar_medida(ident, ahora - base_arranque)
                _anotar_huella(ident, self.backend_pid, cand.get("contexto"),
                            (self.catalogo.get(ident) or {}).get("motor_elegido") or cand.get("motor"), carga=True)
                return True, "arrancado"

            return False, " · ".join(fallos) or f"no se pudo arrancar «{ident}»"

    # --- sesiones ----------------------------------------------------------

    def sesion_abierta(self) -> None:
        with self.lock:
            self.sesiones += 1
            if self.temporizador:
                self.temporizador.cancel()
                self.temporizador = None
            log(f"sesión abierta ({self.sesiones} activas)")

    def _plazo(self, defecto: float) -> float | None:
        """Plazo de descarga por inactividad del modelo cargado: el de siempre salvo que el usuario haya puesto un
        TTL o «mantener cargado» para él (gestor_modelos.retencion). None = no programar."""
        try:
            sys.path.insert(0, LIB) if LIB not in sys.path else None
            from gestor_modelos import retencion
            r = retencion.de(self.backend_modelo or "")
        except Exception:
            return defecto
        if r.get("mantener"):
            return None
        return float(r.get("ttl_s") or defecto)

    def sesion_cerrada(self) -> None:
        with self.lock:
            self.sesiones = max(0, self.sesiones - 1)
            log(f"sesión cerrada ({self.sesiones} activas)")
            if self.sesiones == 0:
                # Cancelar el anterior antes de crear otro: sin esto, dos cierres
                # seguidos dejarían un temporizador huérfano corriendo por ahí.
                if self.temporizador:
                    self.temporizador.cancel()
                    self.temporizador = None
                plazo = self._plazo(GRACIA)
                if plazo is None:
                    log(f"{self.backend_modelo}: «mantener cargado» activo; no programo la descarga")
                    return
                self._vence = time.time() + plazo
                self.temporizador = threading.Timer(plazo, self.descargar_si_ocioso)
                self.temporizador.daemon = True
                self.temporizador.start()

    def descargar_si_ocioso(self) -> None:
        with self.lock:
            if self.sesiones > 0 or self.parando or self.en_vuelo > 0:
                # Con una petición en marcha no se descarga: al terminar, su `finally`
                # vuelve a programar el plazo.
                return
            if self._plazo(GRACIA) is None:
                return   # el usuario activó «mantener cargado» después de programarse el plazo
            if self.backend_vivo():
                log("sin sesiones ni actividad: descargo")
                self.parar_backend()

    def programar_descarga_si_sin_envoltorio(self, esperar: bool = False) -> None:
        """Programa la descarga por inactividad para clientes SIN envoltorio.

        El caso de mcode ya lo cubría `sesion_cerrada()`: mientras el envoltorio
        tiene el socket abierto hay una sesión contada, y al morir el proceso el
        kernel cierra la conexión y arranca el temporizador. Pero un cliente que no
        abre ese socket —omp, curl, cualquier harness que no sea mcode— no disparaba
        nada, así que su modelo se quedaba cargado **para siempre**. Pasó: se cerró
        omp y el Bonsai siguió ocupando 13 GiB sin que nadie fuera a descargarlo.
        Aquí se le da el mismo trato, colgado del fin de cada petición HTTP.
        """
        if not self.lock.acquire(blocking=esperar):
            # Alguien está cargando un modelo: se programa cuando acabe. Esta petición ya está servida, y un solo hilo vale
            # por todas las que acaben mientras tanto.
            with self._cerrojo_respuestas:
                if self._por_programar:
                    return
                self._por_programar = True
            try:
                threading.Thread(target=self.programar_descarga_si_sin_envoltorio, args=(True,), daemon=True).start()
            except RuntimeError:   # sin hilo no se programa ahora: lo hará la siguiente petición
                self._por_programar = False
            return
        if esperar:   # con el cerrojo ya tomado: la que acabe desde ahora necesita su propio aviso
            self._por_programar = False
        try:
            if self.sesiones > 0 or self.parando:
                return
            # Nunca se ALARGA un plazo ya en marcha. Al cerrar la terminal con una
            # respuesta a medias, el socket se cierra (plazo de 30 s) y un instante
            # después termina la petición en vuelo; antes esa petición sustituía los
            # 30 s por 300 y el modelo se quedaba cargado 5 minutos de más (visto).
            # Solo se reprograma si no hay plazo o el nuevo vence antes.
            plazo = self._plazo(GRACIA_SIN_ENVOLTORIO)
            if plazo is None:
                return
            vence = time.time() + plazo
            if self.temporizador and self.temporizador.is_alive() and self._vence <= vence:
                return
            if self.temporizador:
                self.temporizador.cancel()
            self._vence = vence
            self.temporizador = threading.Timer(plazo, self.descargar_si_ocioso)
            self.temporizador.daemon = True
            self.temporizador.start()
        finally:
            self.lock.release()

    # --- parada ------------------------------------------------------------

    def parar_todo(self) -> None:
        self.parando = True
        with self.lock:
            if self.temporizador:
                self.temporizador.cancel()
            self.parar_backend()
