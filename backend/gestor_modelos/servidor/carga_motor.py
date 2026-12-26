"""Carga y descarga del backend de un modelo, con turnos y esperas de memoria."""

from __future__ import annotations

import contextlib
import json
import os
import re
import signal
import time
from collections.abc import Iterable

from gestor_modelos import atado, cantidades, idioma, modalidades, procedencia, procesos, registro_puertos, servicio_launchd
from gestor_modelos.motores_vetos import SIN_FRENOS

from . import contexto as _contexto
from .contexto import (
    H,
    LOG_BACKEND,
    MAX_ESPERA_CARGA,
    _AJUSTES_INSTANCIA,
    cerrojo_global,
    con_plazo_duro,
    contexto_y_slots_que_caben,
    log,
)
from .memoria import (
    NoEntra,
    Ocupado,
    _RAM_GIB,
    _anotar_huella_puerto,
    anotar_corte,
    avisar_cambio_de_modelo,
    con_lo_aprendido,
    memoria_estimada_gib,
    motivo_de_espera,
    motivo_encendiendose,
    motivo_no_cabe,
    publicar_espera,
    repartir_memoria,
    soltar_reparto,
    traspasar_reparto,
    wired_gib,
)
from .peticiones import Turno
from .procesos_motor import esperar_apps_que_liberan, otros_llama_servers, proceso_vivo
from .liberacion import _cancelar_prueba_de_motor, _liberar_para
from .lanzamiento import _puerto_servidor, _salud_puerto, puerto_dedicado, perfil_rendimiento_en_arranque, popen_backend

# Cómo está el servidor dedicado de un modelo cuando se le mira.
ATIENDE, TARDA, AJENO, SIN_SABER, APAGADO = "atiende", "tarda", "ajeno", "sin_saber", "apagado"
# No saberlo no basta para encenderlo: puede estar encendido.
HAY_QUE_ENCENDER = (AJENO, APAGADO)


def _servicio_de(spec: dict) -> str | None:
    return (spec.get("compartido") or {}).get("servicio") or spec.get("servicio")


class CargaMotorMixin:
    def _usar_proxy_externo(self, ident: str, spec: dict) -> tuple[bool, str]:
        """Reenvía a un servidor externo que NO gestionamos (LM Studio).

        Primero comprueba que el externo responde; solo entonces suelta el modelo propio.
        Si el externo está apagado, el backend propio no se toca. Si algo falla a mitad,
        se restauran los campos anteriores y, si había un modelo propio cargado, se
        vuelve a arrancar. No arranca LM Studio, no lo para y no toca launchd.
        """
        try:
            puerto = int(spec.get("puerto_proxy") or 0)
        except (TypeError, ValueError):
            puerto = 0
        if not 1024 <= puerto <= 65535:
            return False, f"«{ident}» es externo y no declara un puerto válido"
        ruta = modalidades.ruta_salud("lmstudio")
        # 1. El externo, primero: si está apagado no se toca el backend propio.
        if not self.salud_backend(timeout=2, ruta=ruta, puerto=puerto):
            return False, (
                f"LM Studio está apagado o no responde en 127.0.0.1:{puerto}. "
                "Ábrelo tú desde Brida (botón «Abrir LM Studio») o desde su aplicación; "
                "Brida no lo arranca ni lo para."
            )
        modelo_previo = self.backend_modelo
        propio_previo = bool(self.backend_pid) and not self.backend_externo
        spec_previo = dict(self.catalogo.get(modelo_previo) or {}) if modelo_previo else {}
        previo = (self.backend_modelo, self.puerto_activo, self.backend_etiqueta,
                  self.backend_externo)
        parado = False

        def fijar_externo() -> None:
            self.backend_externo, self.backend_modelo = True, ident
            self.puerto_activo = puerto
            self.backend_etiqueta = f"externo :{puerto}"

        try:
            # 2. LM Studio ya está confirmado (paso 1): se suelta el backend propio.
            # parar_backend() no mata nada mientras backend_externo sea True, así que
            # la bandera se baja antes; después se fija el destino externo.
            if self.backend_pid:
                parado = True
                self.backend_externo = False
                self.parar_backend()
            fijar_externo()
            # 3. Última comprobación: si LM Studio cayó mientras se paraba el propio,
            # se restaura y se vuelve a arrancar el backend propio.
            if not self.salud_backend(timeout=2, ruta=ruta, puerto=puerto):
                raise RuntimeError("el servidor externo dejó de responder")
        except Exception as error:  # noqa: BLE001 — cualquier fallo debe restaurar
            log(f"{ident}: fallo al reenviar ({error}); restauro el backend propio")
            (self.backend_modelo, self.puerto_activo, self.backend_etiqueta,
             self.backend_externo) = previo
            if parado and propio_previo and modelo_previo and spec_previo:
                try:
                    self._arrancar(modelo_previo, spec_previo)
                except Exception as otro:  # noqa: BLE001
                    log(f"no pude restaurar «{modelo_previo}»: {otro}")
            return False, (
                f"no se pudo reenviar a LM Studio en 127.0.0.1:{puerto}: {error}. "
                "Brida ha vuelto al motor que usaba."
            )
        log(f"{ident}: reenvío al servidor externo en 127.0.0.1:{puerto}")
        return True, f"servidor externo en :{puerto}"

    def _olvidar_backend(self) -> None:
        from gestor_modelos import atado
        self.backend_pid = self.backend_modelo = None
        atado.soltar_acabados()
        avisar_cambio_de_modelo("modelo-descargado")

    def parar_backend(self, espera: int = 8) -> bool:
        """Para el backend: SIGTERM, un SEGUNDO SIGTERM y, en último caso, SIGKILL.

        El segundo SIGTERM no es redundante. llama-server trata la primera señal
        como «apágate ordenadamente» y se queda en `cleaning up before exit...`
        hasta que termina el lote que tenga entre manos — con un prefill de 60k
        tokens en marcha eso son minutos. La segunda señal la atiende su propio
        manejador con `Received second interrupt, terminating immediately` y sale
        en el acto. Medido: el primer SIGTERM no bastó NUNCA con el fork PrismML
        y todas las paradas acababan en SIGKILL tras 15 s de espera.
        """
        if self.backend_externo:
            # El servidor compartido no es nuestro: solo se deja de reenviar a él.
            self.backend_externo, self.backend_modelo = False, None
            self.puerto_activo = _contexto.PUERTO_BACKEND
            return True
        pid = self.backend_pid
        if not pid:
            return True
        log(f"parando el backend (pid {pid})")

        def vivo() -> bool:
            return proceso_vivo(pid)

        def esperar(segundos: float) -> bool:
            for _ in range(int(segundos * 4)):
                if not vivo():
                    return True
                time.sleep(0.25)
            return not vivo()

        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            self._olvidar_backend()
            return True
        if esperar(3):
            self._olvidar_backend()
            return True
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
        if esperar(espera):
            log("salió con el segundo SIGTERM")
            self._olvidar_backend()
            return True
        log("no murió con dos SIGTERM; SIGKILL")
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        for _ in range(20):
            if not proceso_vivo(pid):
                break
            time.sleep(0.25)
        self._olvidar_backend()
        return True

    def esperar_a_que_baje_el_wired(self, base: float, limite: int = 45) -> bool:
        """El wired NO se libera de forma síncrona con la muerte del proceso.

        Arrancar otro modelo antes de que baje significa un pico de ~24 GiB, y ahí
        es donde han ocurrido los kernel panics. Se espera de verdad.

        ⚠ **Por qué no se compara contra `base`.** `base` se mide ANTES de matar al
        backend, así que INCLUYE al modelo que se está yendo. La versión anterior
        hacía `if wired_gib() <= base + 1.0: return True`, condición que se cumple en
        la primera vuelta (el wired todavía es ≈ base porque el kernel no ha devuelto
        las páginas) y por tanto **devolvía True sin esperar nada**: la salvaguarda se
        comparaba consigo misma y estaba anulada. Aquí se espera a que la medida se
        ESTABILICE —seis muestras seguidas sin bajar—, que es lo único que demuestra
        que el kernel ya terminó de devolver la memoria. Con `wired_gib()` a None no
        se puede afirmar nada, así que se sigue esperando.
        """
        anterior, estables = None, 0
        for _ in range(limite * 2):
            ahora = wired_gib()
            if ahora is None:
                estables = 0
            elif anterior is not None and ahora >= anterior - 0.05:
                estables += 1
                if estables >= 6:
                    log(f"el wired se asentó en {cantidades.memoria(ahora)} (venía de {cantidades.cifra(base)})")
                    return True
            else:
                estables = 0
            anterior = ahora
            time.sleep(0.5)
        return False

    def candidatos(self, spec: dict) -> list[tuple[str, dict]]:
        """Por orden, las formas de servir un modelo: la principal y sus respaldos.

        1. El runtime principal en su versión `actual`.
        2. El mismo runtime en su versión `anterior` — si `runtimes-locales` acaba de
           instalar una versión nueva y resulta que no arranca en este Mac.
        3. El `respaldo` del catálogo (el Bonsai en GGUF sobre el fork de PrismML
           cuando falla mlx-serve), también con su `anterior`.

        Un respaldo solo entra si el anterior falló al ARRANCAR; la guardia de
        memoria que niega un arranque niega también los respaldos (no se reintenta
        lo que no cabe).
        """
        salida: list[tuple[str, dict]] = []

        def con_anterior(etiqueta: str, s: dict) -> None:
            salida.append((etiqueta, s))
            b = s.get("binario") or ""
            if "/actual/" in b:
                alt = b.replace("/actual/", "/anterior/")
                try:
                    from gestor_modelos.almacenamiento_config import inaccesible
                except ImportError:
                    inaccesible = None
                if inaccesible and (inaccesible(alt) or inaccesible(b)):
                    return   # sin respuesta de su almacenamiento no se busca la versión anterior (comando_backend
                    #          rechazará la principal con un motivo claro)
                if os.path.isfile(alt) and os.path.realpath(alt) != os.path.realpath(b):
                    salida.append((f"{etiqueta} (versión anterior)", {**s, "binario": alt}))

        con_anterior(spec.get("motor", "llamacpp"), spec)
        if spec.get("respaldo"):
            r = spec["respaldo"]
            con_anterior(f"respaldo {r.get('motor', 'llamacpp')}", r)
        return salida

    def motor_activo(self) -> tuple[str | None, str | None]:
        """(motor, causa) de lo que se sirve ahora. La causa solo va si es otro motor que el elegido, porque quien
        arrancó fue el respaldo; es uno de los códigos de `fallback_hardware.MOTIVOS`."""
        spec = (self.catalogo.get(self.backend_modelo) or {}) if self.backend_modelo else {}
        elegido = spec.get("motor_elegido") or spec.get("motor")
        etiqueta = self.backend_etiqueta or ""
        if not self.backend_modelo or not etiqueta.startswith("respaldo "):
            return elegido, None
        motor = etiqueta.removeprefix("respaldo ").removesuffix(" (versión anterior)")
        return motor, self.causa_respaldo if motor != (elegido or "llamacpp") else None

    def vetar_version(self, binario: str) -> None:
        """La versión `actual` de un runtime no arranca y la `anterior` sí: se vuelve
        a la anterior y se veta la nueva para que el actualizador no la reponga. La de un
        motor sin frenos no se veta: se dice en su ficha y se intenta otra vez en la
        pasada siguiente."""
        base = binario.partition("/actual/")[0]          # el binario puede estar más adentro
        actual_dir = f"{base}/actual"
        if procedencia.es_suya(base):
            log(f"AVISO: la versión de {os.path.basename(base)} que puso la persona no arranca; uso la anterior sin cambiarla")
            return
        try:
            mala = os.path.basename(os.readlink(actual_dir))
            buena = os.readlink(f"{base}/anterior")   # tal cual: puede ser de la persona y estar en cualquier carpeta
            tmp = f"{base}/.actual.tmp"
            if os.path.lexists(tmp):
                os.unlink(tmp)
            os.symlink(buena, tmp)
            os.replace(tmp, actual_dir)
            if os.path.basename(base) in SIN_FRENOS:
                from gestor_modelos import splash_automatico
                splash_automatico.anotar_vuelta(mala, buena, "no arrancó al encender un modelo")
                log(f"AVISO: {os.path.basename(base)}/{mala} no arranca; vuelvo a {buena} y se reintentará")
                return
            vetos_f = f"{H}/.minimax/runtimes-vetados.json"
            try:
                vetos = json.load(open(vetos_f))
            except Exception:
                vetos = {}
            vetos.setdefault(os.path.basename(base), [])
            if mala not in vetos[os.path.basename(base)]:
                vetos[os.path.basename(base)].append(mala)
            with open(vetos_f, "w") as fh:
                json.dump(vetos, fh, indent=2)
            log(f"AVISO: {os.path.basename(base)}/{mala} no arranca; vuelvo a {buena} y la veto")
        except Exception as e:
            log(f"no pude revertir el runtime de {binario}: {e}")

    def _arrancar(self, ident: str, spec: dict) -> tuple[bool, str]:
        """Arranca UNA forma de servir `ident` y verifica que responde. (ok, motivo)."""
        def preparar() -> list[str]:
            from gestor_modelos import conversaciones_disco
            args = conversaciones_disco.aplicar_cuota(ident, self.comando_backend(ident, spec))
            if not os.path.isfile(args[0]) and "/" in args[0]:
                raise RuntimeError(f"no existe el binario {args[0]}")
            return args

        try:
            args = con_plazo_duro(preparar)
        except (RuntimeError, KeyError) as e:
            soltar_reparto(ident)
            return False, str(e)
        if motivo := motivo_de_espera(ident):
            publicar_espera(ident, motivo)
            return False, motivo

        self.ruta_salud = modalidades.ruta_salud(spec.get("motor"))
        log(f"arrancando {ident} con {spec.get('motor', 'llamacpp')}: {' '.join(args[:3])} …")
        try:
            with open(LOG_BACKEND, "a", encoding="utf-8") as logf:
                logf.write(f"\n=== {time.strftime('%F %T')} · {ident} · {spec.get('motor', 'llamacpp')} ===\n")
                logf.flush()   # antes que lo primero que diga el motor
                motor = popen_backend(args, spec, logf, ident)
            self.backend_pid = motor.pid   # antes de esperar al vigía: una señal de parada tiene que saber a quién parar
            atado.atar(motor)
        except Exception as e:
            soltar_reparto(ident)
            return False, f"no se pudo arrancar el motor: {e}"
        traspasar_reparto(ident, self.backend_pid)

        for _ in range(MAX_ESPERA_CARGA * 2):
            if not self.backend_vivo():
                log(f"{ident}: el backend murió al arrancar; mira {LOG_BACKEND}")
                return False, idioma.texto("modelo_se_cierra", modelo=ident)
            if self.salud_backend():
                break
            time.sleep(0.5)
        else:
            self.parar_backend()
            return False, f"«{ident}» no respondió en {MAX_ESPERA_CARGA}s"

        # Verificación por alias: si algo arrancó otro modelo en el mismo puerto,
        # responderíamos con el equivocado sin enterarnos. Vale para llama.cpp (que
        # recibe `--alias`) y para mlx-serve (que sirve el nombre de la carpeta).
        #
        # ⛔ Con `mlx_lm` NO se puede: su /v1/models escanea el caché de HuggingFace
        # y devuelve repo_ids de cualquier cosa (se ha visto anunciar un FLUX y un
        # Sana, que ni son MLX ni son de chat), más el modelo cargado con su RUTA
        # ABSOLUTA. `data[0].id` sería el primero de esa lista, no el nuestro.
        if spec.get("motor") != "mlx":
            real = self.alias_backend()
            esperados = set(spec.get("aliases") or [ident])
            if real and real not in esperados:
                self.parar_backend()
                return False, f"se esperaba «{ident}» en el motor y responde «{real}»"

        # Y que además SIRVA. Un backend con el modelo en estado de error sigue
        # respondiendo en /health y anunciando su alias: sin esta prueba se da por
        # bueno y se anota una medida falsa que descuadra la guardia.
        if not self.modelo_responde(ident):
            self.parar_backend()
            log(f"{ident}: arrancó pero no responde a una generación de prueba; mira {LOG_BACKEND}")
            return False, idioma.texto("modelo_no_genera", modelo=ident)
        return True, "arrancado"

    def asegurar_backend(self, ident: str, solo_respaldo: bool = False, turno: Turno | None = None) -> tuple[bool, str]:
        """Deja `ident` servido en el puerto del backend. (ok, motivo). Si queda, `turno` empieza a contar como una
        respuesta suya antes de que nadie pueda apagarlo.

        Con `solo_respaldo` se sustituye el runtime principal por su respaldo: es lo
        que hace el relay cuando mlx-serve rechaza una petición por falta de memoria.

        Si ya está servido, se contesta sin tocar el cerrojo global (no se bloquea a
        nadie). Si hay que cargar, el cerrojo del Mac entero se toma ANTES que el de la
        instancia: así una instancia que espera turno nunca retiene su propio cerrojo, y
        la que carga puede pedirle que suelte su modelo sin interbloquearse.
        """
        if turno is None:   # quien solo lo enciende no está esperando una respuesta
            turno = Turno(self.kv, 0, 0, modelo=ident)
            try:
                return self.asegurar_backend(ident, solo_respaldo, turno)
            finally:
                turno.deja_de_responder()
        self.refrescar_catalogo()
        dedicado, spec = None, self.catalogo.get(ident)
        if spec and not spec.get("proxy_externo") and not spec.get("ambiguo") and (
                spec.get("motor") == "externo" or spec.get("compartido")):
            puerto = _puerto_servidor(spec)
            if not puerto:
                return False, f"«{ident}» es externo pero el catálogo no dice su puerto"
            dedicado = (dict(spec), puerto)
        with self.lock if dedicado is None else contextlib.nullcontext():
            if dedicado is None and self.ya_estaba(ident):
                if not solo_respaldo or (self.backend_etiqueta or "").startswith("respaldo"):
                    turno.responde(self)
                    return True, "ya estaba"
        if dedicado is not None:
            ok, motivo = self._asegurar_dedicado(ident, *dedicado, turno)
        else:
            ok, motivo = self._cargar_en_turno(ident, solo_respaldo, turno)
        if not ok:
            log(f"{ident}: no se enciende: {motivo}")
        if motivo != "ya estaba":   # también si falló: para intentarlo se pudo parar el anterior
            avisar_cambio_de_modelo("modelo-cargado" if ok else "modelo-no-cargado")
        return ok, motivo

    @contextlib.contextmanager
    def _turno_de_cargar(self, ident: str, turno: Turno):
        """El cerrojo de cargas del Mac entero, diciendo a los demás qué se enciende. Lanza `NoEntra` si no hay que esperarlo
        más o si no hace falta.

        Detrás de otra carga del mismo modelo se espera a que acabe, y su rechazo vale también para quien ya lo esperaba:
        repetir el plazo por cada petición las ponía en fila. Detrás de otro modelo que convive se espera también, porque
        después entra seguro. Detrás de uno que no, lo que le quede a `turno`, y se dice cuál es."""
        from gestor_modelos import convivencia
        inicio = time.monotonic()
        esperar_apps_que_liberan(turno.queda)
        turno.gastar(inicio)
        fin = time.monotonic() + MAX_ESPERA_CARGA + 120
        while True:
            inicio = time.monotonic()
            cerrojo = cerrojo_global(0.25)
            try:
                cerrojo.__enter__()
            except TimeoutError:
                pass   # lo tiene otra carga
            else:
                try:
                    if motivo := convivencia.espera_desde(ident, turno.llegada):
                        raise NoEntra(Ocupado(motivo))
                    with convivencia.cargando(ident, turno.queda):
                        yield
                    return
                finally:
                    cerrojo.__exit__(None, None, None)
            if motivo := convivencia.espera_desde(ident, turno.llegada):
                raise NoEntra(Ocupado(motivo))
            otro = convivencia.que_se_carga()
            if otro == ident or otro and self.conviven(ident, otro):
                if time.monotonic() < fin:
                    continue
            else:
                turno.gastar(inicio)
                if turno.queda > 0:
                    continue
            raise NoEntra(motivo_encendiendose(ident, otro))

    def _cargar_en_turno(self, ident: str, solo_respaldo: bool, turno: Turno) -> tuple[bool, str]:
        """Carga `ident` en el backend propio con el cerrojo del Mac entero."""
        try:
            with self._turno_de_cargar(ident, turno):
                motivo = None if solo_respaldo else self._hacer_sitio(ident, turno)
                ok, motivo = (False, motivo) if motivo else self._asegurar_backend(ident, solo_respaldo, turno)
                if ok:
                    turno.responde(self)
                elif isinstance(motivo, Ocupado):   # quien ya esperaba este modelo no repite el plazo
                    publicar_espera(ident, motivo)
                return ok, motivo
        except NoEntra as e:
            return False, e.motivo
        except TimeoutError as e:
            return False, str(e)

    def _fijar_dedicado(self, ident: str, puerto: int) -> None:
        """Anota el dedicado usado más recientemente y suelta el backend propio si existe."""
        with self.lock:
            if self.backend_pid:
                self.parar_backend()
            self.backend_externo, self.backend_modelo = True, ident
            self.puerto_activo, self.backend_etiqueta = puerto, f"externo :{puerto}"

    def _mirar_dedicado(self, ident: str, spec: dict, puerto: int, ruta: str) -> str:
        """Cómo está ahora su servidor: `ATIENDE`; `TARDA`, si está en marcha y escucha en su puerto pero aún no contesta;
        `AJENO`, si contesta otro programa; `SIN_SABER`, y `APAGADO`. Que no conteste a tiempo no dice que esté apagado: lo
        dicen launchd y el núcleo."""
        if _salud_puerto(puerto, ruta):
            return {True: ATIENDE, False: AJENO}.get(self.es_su_servidor(ident, spec, puerto), SIN_SABER)
        pid = self.comprobado(ident, puerto)
        if pid is None:
            servicio = _servicio_de(spec)
            pid = registro_puertos._pid_del_servicio(servicio) if servicio else None
            if pid == registro_puertos._SIN_RESPUESTA:   # si nadie escucha en su puerto, da igual lo que dijera launchd
                return APAGADO if procesos.oyentes(puerto) == [] else SIN_SABER
        return {True: TARDA, None: SIN_SABER}.get(procesos.escucha_el_proceso(puerto, pid), APAGADO) if pid else APAGADO

    def en_marcha(self, ident: str) -> bool:
        """Si el servidor dedicado de `ident` está en marcha, conteste o no. Uno ya comprobado se mira sin preguntarle nada."""
        spec = self.catalogo.get(ident) or {}
        puerto = puerto_dedicado(spec)
        if not puerto:
            return False
        pid = self.comprobado(ident, puerto)
        return bool(pid and procesos.escucha_el_proceso(puerto, pid)) or self._mirar_dedicado(
            ident, spec, puerto, modalidades.ruta_salud(spec.get("motor"))) in (ATIENDE, TARDA)

    def _asegurar_dedicado(self, ident: str, spec: dict, puerto: int, turno: Turno) -> tuple[bool, str]:
        """Asegura un dedicado sin retener el cerrojo de esta instancia durante el arranque. A uno en marcha que tarda, o del
        que no se sabe, se le espera sin el cerrojo de cargas: no se enciende nada y los demás modelos no lo esperan."""
        ruta, servicio = modalidades.ruta_salud(spec.get("motor")), _servicio_de(spec)
        turno.responde(self)   # antes de mirar: entre verlo encendido y contarlo, otro gestor lo daría por libre
        como = self._mirar_dedicado(ident, spec, puerto, ruta)
        # El que ya responde a otra petición puede no decir su salud: hay motores que hasta acabar no contestan a nada más.
        if como == ATIENDE or como == TARDA and self.comprobado(ident, puerto) and self.respondiendo().get(ident, 0) > 1:
            self._fijar_dedicado(ident, puerto)
            return True, "ya estaba"
        turno.espera_a_que_cargue(True)
        fin = time.monotonic() + 2 * int(spec.get("espera_s") or 120)   # uno que se apaga sin parar no se persigue siempre
        while True:
            if como in HAY_QUE_ENCENDER:   # uno en marcha que tarda sigue contando: otro gestor lo apagaría por libre
                turno.deja_de_responder()
                from gestor_modelos import codigo_modelo
                if motivo := codigo_modelo.motivo(ident, spec):
                    return False, motivo
            if como in HAY_QUE_ENCENDER and servicio:
                try:
                    with self._turno_de_cargar(ident, turno):
                        puerto = self.puerto_vigente(ident, puerto)   # pudo cambiar mientras se esperaba el turno
                        if self._mirar_dedicado(ident, spec, puerto, ruta) in HAY_QUE_ENCENDER:
                            _cancelar_prueba_de_motor()
                            ok, motivo = self._usar_externo(ident, spec, puerto)
                            if ok:
                                turno.responde(self)
                                turno.espera_a_que_cargue(False)
                            return ok, motivo
                        turno.responde(self)   # con el cerrojo aún tomado: después, otro que cargue lo daría por libre
                except NoEntra as e:
                    return False, e.motivo
                except TimeoutError as e:
                    return False, str(e)
            ok, motivo = self._usar_externo(ident, spec, puerto, llegada=turno.llegada)
            if ok:
                turno.responde(self)
                turno.espera_a_que_cargue(False)
            if ok is not None:
                return ok, motivo
            if time.monotonic() >= fin:
                return False, idioma.texto("dedicado_no_responde", modelo=ident, segundos=str(spec.get("espera_s") or 120))
            como, puerto = APAGADO, self.puerto_vigente(ident, puerto)

    def _usar_externo(self, ident: str, spec: dict, puerto: int, llegada: float | None = None) -> tuple[bool | None, str]:
        """Enciende el servidor dedicado de `ident` y espera a que responda; quien llama tiene el cerrojo de cargas. Con
        `llegada`, solo espera al que ya está en marcha, y devuelve `None` si se apaga."""
        self._fijar_dedicado(ident, puerto)
        ruta = modalidades.ruta_salud(spec.get("motor"))
        desde = time.time()
        ok, motivo = (self._encender_dedicado(ident, spec, puerto, ruta) if llegada is None
                      else self._esperar_dedicado(ident, spec, puerto, ruta, llegada, en_marcha=True))
        if (llegada is None and ok is False and spec.get("motor") in SIN_FRENOS
                and self._mirar_dedicado(ident, spec, puerto, ruta) not in (SIN_SABER, ATIENDE, AJENO)
                and self._con_el_motor_anterior(ident, spec, puerto, ruta, desde)):
            ok, motivo = True, f"servidor dedicado en :{puerto}"
        if not ok:
            with self.lock:
                if self.backend_externo and self.backend_modelo == ident:
                    self.backend_externo, self.backend_modelo = False, None
                    self.puerto_activo = _contexto.PUERTO_BACKEND
        return ok, motivo

    def _con_el_motor_anterior(self, ident: str, spec: dict, puerto: int, ruta: str, desde: float) -> bool:
        """Si su motor siempre va con la última versión y no arranca, lo intenta con la anterior. No si lo que falta es
        sitio."""
        from gestor_modelos import convivencia, splash_automatico
        servicio = _servicio_de(spec)
        if spec.get("motor") not in SIN_FRENOS or not servicio or convivencia.espera_desde(ident, desde):
            return False
        return splash_automatico.recuperar(
            spec.get("motor"), lambda: self._encender_dedicado(ident, spec, puerto, ruta, reiniciar=True)[0])

    def _esperar_dedicado(self, ident: str, spec: dict, puerto: int, ruta: str, desde: float, *,
                          en_marcha: bool = False) -> tuple[bool | None, str]:
        """Hasta `espera_s` segundos a que responda. Se deja antes si, desde `desde`, el servicio dice que no va a cargar o se
        cierra; `None` si se esperaba a uno en marcha y ya no lo está."""
        from gestor_modelos import convivencia, rutas
        servicio, espera_s = _servicio_de(spec), int(spec.get("espera_s") or 120)
        arranque, como = registro_puertos.Arranque(servicio), APAGADO
        fin = time.monotonic() + espera_s
        while time.monotonic() < fin:
            vigente = self.puerto_vigente(ident, puerto)
            if vigente != puerto:
                puerto = vigente
                self._fijar_dedicado(ident, puerto)
            como = self._mirar_dedicado(ident, spec, puerto, ruta)
            if como == ATIENDE:
                return self._dedicado_listo(ident, spec, puerto)
            if not servicio and como == AJENO:   # nadie va a encender el suyo
                return False, idioma.texto("dedicado_puerto_ajeno", modelo=ident, puerto=str(puerto))
            arranque.visto = arranque.visto or como == TARDA
            # Primero si se cerró y después su motivo: el servicio lo publica antes de salir.
            cerrado = como in HAY_QUE_ENCENDER and arranque.cerrado()
            if servicio and (motivo := convivencia.espera_desde(ident, desde)):
                return False, motivo
            if cerrado:
                log(f"{ident}: su servicio se cerró al arrancar; mira {rutas.LOGS_SERVICIOS}/{ident}.log")
                return False, idioma.texto("modelo_se_cierra", modelo=ident)
            if en_marcha and servicio and como in HAY_QUE_ENCENDER:
                return None, ""
            time.sleep(1)
        if como == SIN_SABER:
            log(f"{ident}: no se ha podido comprobar quién contesta en el puerto {puerto}; no le mando nada")
            return False, idioma.texto("dedicado_sin_comprobar", modelo=ident, puerto=str(puerto))
        log(f"{ident}: su servidor dedicado (:{puerto}) no respondió en {espera_s} s; mira {rutas.LOGS_SERVICIOS}/{ident}.log")
        return False, idioma.texto("dedicado_no_responde", modelo=ident, segundos=str(espera_s))

    def _encender_dedicado(self, ident: str, spec: dict, puerto: int, ruta: str,
                           reiniciar: bool = False) -> tuple[bool | None, str]:
        """Pide a launchd que encienda su servicio, que está apagado, y espera a que responda."""
        from gestor_modelos import convivencia, rutas
        servicio, desde = _servicio_de(spec), time.time()
        if ocupante := registro_puertos.quien_impide(ident):
            return False, idioma.texto(
                "dedicado_puerto_fijado", modelo=ident, puerto=str(ocupante["puerto"]),
                programa=ocupante["nombre"] or idioma.texto("averia_otro_programa"))
        log(f"{ident}: enciendo su servidor dedicado ({servicio})")
        try:
            with rutas.cerrojo_servicio(servicio, plazo=rutas.CERROJO_ARRANQUE_S):
                registro_puertos.esperar_a_que_salga(servicio, convivencia.quien_no_cargo(ident))
                desde = time.time()
                codigo, motivo = servicio_launchd.encender(servicio, **({"reiniciar": True} if reiniciar else {}))
                if codigo:
                    log(f"{ident}: no se pudo encender {servicio}: {motivo}")
                    return False, idioma.texto("dedicado_no_enciende", modelo=ident, motivo=motivo.rstrip("."))
                rutas.olvidar_parada_deliberada(servicio)
                return self._esperar_dedicado(ident, spec, puerto, ruta, desde)
        except rutas.ServicioEnCurso:
            log(f"{ident}: otro arranque o recarga de {servicio} está en curso; espero su respuesta")
        return self._esperar_dedicado(ident, spec, puerto, ruta, desde)

    @staticmethod
    def _dedicado_listo(ident: str, spec: dict, puerto: int) -> tuple[bool, str]:
        try:
            _anotar_huella_puerto(ident, puerto, spec.get("contexto"),
                               spec.get("motor_elegido") or spec.get("motor"), carga=True)
        except Exception as e:
            log(f"memoria: no pude anotar la memoria de {ident} ({type(e).__name__})")
        return True, f"servidor dedicado en :{puerto}"

    def _spec_pedida(self, ident: str, base: dict) -> dict:
        """La spec con la que `comando_backend` pide sitio para `ident`: `base`, la del catálogo, con el perfil de
        rendimiento y los ajustes de la instancia."""
        definitiva = perfil_rendimiento_en_arranque(ident, base, self.catalogo.get(ident) or base)
        if _AJUSTES_INSTANCIA:
            contexto, slots, por_peticion, _ = contexto_y_slots_que_caben(
                definitiva, int(_AJUSTES_INSTANCIA.get("contexto") or 0), int(_AJUSTES_INSTANCIA.get("paralelismo") or 1))
            definitiva = {**definitiva, "contexto": contexto, "parallel_slots": slots,
                          **({"contexto_por_peticion": True} if por_peticion else {})}
        return definitiva

    def _spec_definitiva(self, ident: str, spec: dict) -> dict:
        """La spec con la que se arrancaría `ident` si cupiera entera: la que se pide y lo aprendido del uso."""
        return con_lo_aprendido(ident, self._spec_pedida(ident, self._spec_con_perfil(ident, spec)))

    def _espera_junto_a_otros(self, ident: str, spec: dict, sin: Iterable[str] = (), libera: float = 0.0) -> str | None:
        """El motivo si `ident` no cabría junto a los modelos que seguirán cargados. Se mira antes de parar el actual,
        que no cuenta, para no dejar al harness sin ninguno, ni los de `sin`, que dejarían `libera` GiB. Reparte igual que
        el arranque, para decidir lo mismo."""
        try:
            base = self._spec_con_perfil(ident, spec)
            # Un servidor dedicado no se va porque la instancia deje de usarlo.
            saliente = "" if self.backend_externo else self.backend_modelo or ""
            reparto = repartir_memoria(ident, self._spec_pedida(ident, base), base=base, apuntar=False,
                                       salientes=({saliente, *sin}, self._gib_que_se_van(ident) + libera))
        except Exception as error:
            log(f"no se pudo repartir la memoria para {ident} ({type(error).__name__}: {error}); decide la guardia")
            return None
        return reparto["motivo"] if reparto["estado"] == "espera" else None

    def _gib_que_se_van(self, ident: str) -> float:
        """Lo que ocupa el modelo cargado si cargar `ident` lo va a parar: lo que midió al cargar o su estimación.

        Sumar su memoria a la del nuevo negaba cualquier cambio entre modelos grandes (11,1 + 10,8 = 21,9 GiB, visto).
        Descontarla no es un riesgo: la comprobación que decide se repite después de pararlo."""
        if self.backend_externo or not (self.backend_vivo() and self.backend_modelo and self.backend_modelo != ident):
            return 0.0
        medido = getattr(self, "consumo_backend", None)
        if medido is not None:
            return medido
        return memoria_estimada_gib(self.backend_modelo, self.catalogo.get(self.backend_modelo) or {})[0]

    def _sin_sitio(self, ident: str, spec: dict, base: float) -> str | None:
        """El motivo si `ident` no cabe con lo que seguirá cargado cuando se pare el modelo de ahora."""
        pedira, origen = memoria_estimada_gib(ident, spec)
        return (motivo_no_cabe(ident, max(0.0, base - self._gib_que_se_van(ident)), pedira, origen, "ahora", spec)
                or self._estorba_un_servicio(ident) or self._espera_junto_a_otros(ident, spec))

    def _modelo_en(self, cmd: str, puertos: dict[int, str]) -> str | None:
        """El modelo de `puertos` que sirve el proceso de esa orden."""
        return next((i for puerto, i in puertos.items() if re.search(rf"--port {puerto}(\s|$)", cmd)), None)

    def _puertos_de_servicios(self, apagables: bool = False) -> dict[int, str]:
        """El modelo de cada puerto con servicio; `apagables`, sin los que la persona protegió."""
        servicios = [(i, None, _puerto_servidor(s)) for i, s in self.catalogo.items()
                     if (s.get("compartido") or {}).get("servicio") or s.get("servicio")]
        return {puerto: i for i, _, puerto in (modalidades.sin_protegidos(servicios) if apagables else servicios) if puerto}

    def _estorba_un_servicio(self, ident: str, sin: Iterable[str] = ()) -> str | None:
        """El motivo si hay encendido un servicio de Brida que se puede apagar, salvo los de `sin`, y el Mac solo admite un
        modelo a la vez."""
        if _RAM_GIB >= 64:
            return None
        puertos = self._puertos_de_servicios(apagables=True)
        otro = next((otro for _, cmd in otros_llama_servers() if (otro := self._modelo_en(cmd, puertos)) and otro not in sin), None)
        return idioma.texto("modelo_encendido", modelo=ident, otro=otro) if otro else None

    def _hacer_sitio(self, ident: str, turno: Turno) -> str | None:
        """Si `ident` no cabe junto a los servicios encendidos, apaga los ociosos hasta que quepa. El motivo si ni así.

        No retiene el cerrojo de la instancia mientras espera: las respuestas en marcha lo necesitan para terminar. Un
        modelo que no cabría ni con el Mac vacío no apaga nada; su rechazo lo da `_asegurar_backend`."""
        with self.lock:
            self.refrescar_catalogo()
            spec = self.catalogo.get(ident)
            if (not spec or spec.get("ambiguo") or spec.get("proxy_externo") or spec.get("modalidad")
                    or spec.get("motor") == "externo" or spec.get("compartido")
                    or (self.backend_vivo() and self.backend_modelo == ident)):
                return None
            base = wired_gib()
            pedira, origen = memoria_estimada_gib(ident, spec)
            if (base is None or motivo_no_cabe(ident, 0.0, pedira, origen, "ahora", spec)
                    or not self._sin_sitio(ident, spec, base)):
                return None
            saliente = self._gib_que_se_van(ident)
        cabe, motivo = _liberar_para(ident, spec, espera=lambda _ident, sin=(), libera=0.0: (
                                         self._estorba_un_servicio(ident, sin)
                                         or self._espera_junto_a_otros(ident, spec, sin, libera)),
                                     saliente=saliente, turno=turno)
        if cabe:
            return None
        if not isinstance(motivo, Ocupado):
            anotar_corte(ident, "carga_rechazada", self._spec_definitiva(ident, spec))
        return motivo
