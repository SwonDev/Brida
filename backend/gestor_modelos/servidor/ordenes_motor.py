"""Órdenes con las que se arranca cada motor según su spec."""

from __future__ import annotations

import json
import os
import shutil
import sys

from gestor_modelos import idioma, modalidades, rutas
from gestor_modelos import motores as registro_motores

from . import contexto as _contexto
from .contexto import GRACIA, H, INSTANCIA, LIB, _AJUSTES_INSTANCIA, _raiz_datos, contexto_y_slots_que_caben, log
from .memoria import _RAM_GIB, _contexto_llamacpp, reparto_en_arranque
from .lanzamiento import muestreo_qwegn, perfil_rendimiento_en_arranque, rechazar_si_no_responde

class OrdenMotorMixin:
    def _python_con_mlx(self) -> str | None:
        """El intérprete que tiene un mlx_lm que no ejecuta el código de un modelo sin permiso: el del entorno de un motor
        instalado que lo trae o, si no hay ninguno, un Python del usuario. Se prueba por orden y se recuerda el que vale."""
        if self._py_mlx is not False:
            return self._py_mlx
        from gestor_modelos import codigo_modelo
        binarios = [b for b in map(registro_motores.binario, ("omlx", "mtplx", "mlx-vlm")) if b]
        candidatos = [os.path.join(os.path.dirname(b), "python") for b in binarios] + [shutil.which("python3.12"), shutil.which("python3"), sys.executable]
        for cand in candidatos:
            # El de /usr/bin solo abre el diálogo de las herramientas de Apple cuando no están.
            if not cand or cand.startswith("/usr/bin/") or not os.path.isfile(cand):
                continue
            if codigo_modelo.mlx_lm_pregunta(cand):
                log(f"MLX usará {cand}")
                self._py_mlx = cand
                return cand
        log("ningún intérprete tiene un mlx_lm que pida permiso antes de ejecutar el código de un modelo")
        return None

    def _spec_con_perfil(self, ident: str, spec: dict) -> dict:
        """El perfil activo del modelo manda en el arranque del motor.

        El perfil se lee del mismo estado que usa la app, acotado por el catálogo.
        Si no hay perfil o el módulo no está disponible, la spec queda intacta.
        """
        try:
            from gestor_modelos import estado as _estado, perfiles as _perfiles

            catalogo = _estado.catalogo()
            parametros = _perfiles.parametros_para(ident, catalogo.get(ident) or spec)
        except Exception:
            return spec
        if not parametros.get("activo"):
            return spec
        resultado = dict(spec)
        contexto = parametros.get("contexto")
        if isinstance(contexto, int) and contexto > 0:
            tope = int(spec.get("contexto_max") or spec.get("contexto") or contexto)
            resultado["contexto"] = min(tope, contexto)
        muestreo = dict(resultado.get("sampling") or {})
        for clave, destino in (
            ("temperatura", "temperature"), ("top_p", "top_p"),
            ("top_k", "top_k"), ("min_p", "min_p"), ("repeticion", "repetition_penalty"),
            ("presencia", "presence_penalty"), ("frecuencia", "frequency_penalty"),
        ):
            if clave in parametros and parametros[clave] is not None:
                muestreo[destino] = parametros[clave]
        resultado["sampling"] = {k: v for k, v in muestreo.items() if v is not None}
        if (parametros.get("origen_plantilla") == "usuario"
                and parametros.get("plantilla")):
            resultado["origen_plantilla"] = "usuario"
            resultado["plantilla"] = parametros["plantilla"]
        max_tokens = parametros.get("max_tokens")
        if isinstance(max_tokens, int) and max_tokens > 0:
            # Nunca por encima del contexto efectivo del modelo.
            resultado["max_tokens"] = min(
                max_tokens, int(resultado.get("contexto") or max_tokens)
            )
        return resultado

    def comando_backend(self, ident: str, spec: dict, puerto: int | None = None) -> list[str]:
        rechazar = globals().get("rechazar_si_no_responde")
        if rechazar:
            rechazar(spec)
        spec = del_catalogo = self._spec_con_perfil(ident, spec)
        spec = perfil_rendimiento_en_arranque(ident, spec, self.catalogo.get(ident) or spec)
        if rechazar:   # el perfil puede cambiar de motor o de rutas: se vuelve a mirar la spec definitiva
            rechazar(spec)
        from gestor_modelos import codigo_modelo
        if motivo := codigo_modelo.motivo(ident, spec):
            raise RuntimeError(motivo)
        # Los topes de la instancia mandan sobre el perfil del modelo. Son un techo, no un mínimo: si el
        # modelo pide menos contexto, se respeta; nunca se sube por encima del guardado. `globals()` deja
        # que las pruebas que extraen este método a un espacio aislado sigan funcionando sin el estado
        # del módulo (ahí simplemente no hay topes).
        ajustes_instancia = globals().get("_AJUSTES_INSTANCIA") or {}
        calcular = globals().get("contexto_y_slots_que_caben")
        if ajustes_instancia and calcular:
            contexto, slots, por_peticion, aviso = calcular(
                spec,
                int(ajustes_instancia.get("contexto") or 0),
                int(ajustes_instancia.get("paralelismo") or 1),
            )
            spec = {**spec, "contexto": contexto, "parallel_slots": slots}
            if por_peticion:
                spec["contexto_por_peticion"] = True
            if aviso:
                spec["contexto_aviso"] = aviso
                log(f"contexto limitado: {aviso}")
            self.contexto_efectivo = int(spec.get("contexto") or 0) or None
            self.paralelismo_efectivo = int(spec.get("parallel_slots") or 1)
            self.contexto_aviso = spec.get("contexto_aviso")
            try:
                from gestor_modelos import rutas as _rutas
                ruta_efectivo = _rutas.estado(f"efectivo-{INSTANCIA}.json")
                os.makedirs(os.path.dirname(ruta_efectivo), exist_ok=True)
                with open(ruta_efectivo, "w", encoding="utf-8") as fh:
                    json.dump({"contexto": self.contexto_efectivo,
                               "paralelismo": self.paralelismo_efectivo,
                               "ttl_s": GRACIA,
                               "contexto_aviso": self.contexto_aviso,
                               "modelo": ident}, fh, ensure_ascii=False)
            except OSError as error:
                log(f"no se pudo guardar el efectivo de {INSTANCIA}: {error}")
        if ajustes_instancia:
            log(f"ajustes de la instancia aplicados: contexto {spec.get('contexto')}, "
                f"paralelismo {spec.get('parallel_slots')}, TTL {GRACIA} s")
        puerto = puerto or _contexto.PUERTO_BACKEND
        repartir = globals().get("reparto_en_arranque")
        if repartir:   # último paso: con la spec ya definitiva, que quepa junto a los demás modelos cargados
            spec = repartir(ident, spec, puerto, del_catalogo)
        motor = spec.get("motor", "llamacpp")

        if motor == "qwegn":
            # Qwegn (compilado desde el código fuente): KV q4, contexto completo, caché de
            # prefijos en el almacenamiento configurado, política de memoria segura con 16 GB para macOS
            # (README de Qwegn v0.28.2, sección Server y benchmark de SenseNova-Loop-9B).
            cache = _raiz_datos("qwegn", "cache", ident)
            os.makedirs(cache, exist_ok=True)
            return [os.path.expanduser(spec.get("binario") or f"{H}/AI/runtimes/qwegn/actual/qwg"),
                    "serve", os.path.expanduser(spec["ruta"]), "--host", "127.0.0.1", "--port", str(puerto),
                    "--kv-mode", "q4", "--context-tokens", str(int(spec.get("contexto") or 262144)),
                    "--no-lazy", "--memory-policy", "safe", "--os-reserve", "16",
                    "--cache-dir", cache,
                    "--max-concurrent-sessions", str(int(spec.get("parallel_slots") or 2)),
                    ] + muestreo_qwegn(spec) + list(spec.get("extra_args") or [])

        if motor == "omlx":
            # oMLX sirve los modelos de una carpeta con el nombre de la subcarpeta: se le
            # da una carpeta propia con un enlace `<id>` → pesos, así responde con NUESTRO
            # id y las peticiones pasan tal cual. Caché de prompts en RAM (16 GB; sin ella
            # escribir al SSD mientras genera bajaba de 50 a 17 tok/s) y en SSD por modelo.
            base = _raiz_datos("omlx", "servir", ident)
            os.makedirs(base, exist_ok=True)
            enlace = f"{base}/{ident}"
            if os.path.realpath(enlace) != os.path.realpath(os.path.expanduser(spec["ruta"])):
                if os.path.islink(enlace):
                    os.unlink(enlace)
                os.symlink(os.path.expanduser(spec["ruta"]), enlace)
            cache = _raiz_datos("omlx", "ssd-cache", ident)
            os.makedirs(cache, exist_ok=True)
            # Tope de memoria de oMLX: pesos + caché caliente + KV de prompts grandes. Con 68 GB
            # rechazaba el prompt de Gentle Shell (pico estimado 76 GB). Proporcional a la RAM: ~92 GB en
            # un Mac de 128 GB; la guardia global del gestor sigue mandando. Guardia de oMLX
            # (investigación sobre su código): tope custom de 80 GiB con umbrales 0,80/0,90 en
            # ~/.omlx/settings.json, prefill troceado. Con 92 y 0,85/0,95 el proceso llegaba a 97 GB con
            # prefills grandes simultáneos. Medido: un prefill de 85K cabe holgado; dos simultáneos piden
            # ~106 GB y fallan incluso con tope de 96. Por eso UNA petición a la vez y tope de 96 GiB
            # (0,80/0,90) a la vez (parallel_slots 1): la segunda espera en la cola de oMLX en vez de
            # fallar.
            guardia = int(max(16, min(_RAM_GIB * 0.75, float(spec.get("pesos_gib") or 16) * 1.5 + 76)))
            # Un modelo exclusivo y grande (Hy4 oQ4h: 87 GB) fija su propio tope, medido: el 75 %
            # de la RAM lo dejaría sin margen con prompts largos.
            if spec.get("guardia_gb"):
                guardia = int(spec["guardia_gb"])
            # El binario sale del registro de motores (versión activa). El árbol legado solo responde sin
            # versión activa, y la spec guardada (que pudo fijar el legado al darse de alta) ya no manda. Un
            # `--binario` explícito (humo de un candidato, comparativa) gana sobre el registro.
            binario = spec.get("binario_forzado") or registro_motores.binario_activo("omlx") or spec.get("binario") or "omlx"
            # El tope de la caché KV paginada sale de la configuración (20 GB por defecto, decisión): es estado
            # del runtime en el disco interno y no debe crecer sin control.
            from gestor_modelos import rutas as _rutas_omlx
            return [os.path.expanduser(binario),
                    "serve", "--base-path", f"{H}/.omlx", "--model-dir", base, "--host", "127.0.0.1", "--port", str(puerto),
                    "--headless", "--paged-ssd-cache-dir", cache,
                    "--paged-ssd-cache-max-size", _rutas_omlx.OMLX_CACHE_MAX,
                    "--hot-cache-max-size", "8GB", "--memory-guard-gb", str(guardia),
                    "--max-concurrent-requests", str(int(spec.get("parallel_slots") or 2)),
                    ] + list(spec.get("extra_args") or [])

        if motor == "strata":
            # Strata (motor Metal de terceros): sirve el run config que generó `strata launch`.
            # `--offline` desactiva fetches remotos (imágenes por URL, subprocesos MCP/tools);
            # las peticiones de los harnesses viajan por loopback y van inline.
            return [os.path.expanduser(spec.get("binario") or f"{H}/.local/bin/strata"),
                    "serve", "--profile", os.path.expanduser(spec["ruta"]),
                    "--host", "127.0.0.1", "--port", str(puerto),
                    "--offline",
                    ] + list(spec.get("extra_args") or [])

        if motor == "mlx-serve":
            # mlx-serve sirve el id del NOMBRE de la carpeta: `ruta` es un enlace con
            # el id del catálogo, así que responde `bonsai2-27b` tal cual y las
            # peticiones pasan byte a byte, sin reescribir el campo `model`.
            binario = os.path.expanduser(spec["binario"])
            args = [
                binario, "--model", os.path.expanduser(spec["ruta"]), "--serve",
                "--host", "127.0.0.1", "--port", str(puerto),
                "--ctx-size", str(spec.get("contexto", 65536)),
                # Privacidad: sin fichero propio, porque mlx-serve escribe ahí el inicio de cada prompt; su
                # salida pasa por el filtro de privacidad.py (ver `exec_backend`).
                "--log-file", "off",
            ]
            if not spec.get("vision"):
                args.append("--no-vision")
            if spec.get("perfil_aplicado") and int(spec.get("parallel_slots") or 1) > 1:
                args += ["--max-concurrent", str(int(spec["parallel_slots"]))]
            # Caché KV cuantizada (mlx-serve admite --kv-quant off|4|8; f16 es el defecto).
            kv = spec.get("cache_type_k")
            if kv in ("q4_0", "q8_0"):
                args += ["--kv-quant", "8" if kv == "q8_0" else "4"]
            # Muestreo por defecto para las peticiones que no lo traigan (en modo
            # servidor estos flags son eso: defaults, no imposiciones).
            for clave, flag in (("temperature", "--temp"), ("top_p", "--top-p"),
                                ("top_k", "--top-k")):
                v = (spec.get("sampling") or {}).get(clave)
                if v is not None:
                    args += [flag, str(v)]
            return args + list(spec.get("extra_args") or [])

        if motor == "ollama":
            # Ollama: motor CLI/daemon sin Ollama.app. Lo sirve el adaptador, que arranca `ollama serve` en el puerto + 20000 con
            # sus pesos en el almacenamiento configurado y da aquí /health, /v1/models con nuestro id y el resto tal cual. Con
            # SIGTERM apaga Ollama en el acto.
            return [rutas.PYTHON_CONTROL, "-I", "-B", f"{LIB}/gestor_modelos/adaptador_ollama.py",
                    "--puerto", str(puerto), "--binario", os.path.expanduser(spec["binario"]),
                    "--modelo-ollama", str(spec.get("modelo_ollama") or ident), "--id", ident,
                    "--contexto", str(int(spec.get("contexto") or 262144)),
                    "--paralelo", str(int(spec.get("parallel_slots") or 1))] + list(spec.get("extra_args") or [])

        if spec.get("adaptador") == "generico":
            # Motor integrado automáticamente; lo sirve su adaptador, en sandbox y sin red saliente.
            return [rutas.PYTHON_CONTROL, "-I", "-B", f"{LIB}/gestor_modelos/adaptador_generico.py",
                    "--puerto", str(puerto), "--motor", motor, "--id", ident,
                    "--binario", os.path.expanduser(spec["binario"]), "--modelo", os.path.expanduser(spec["ruta"])]

        if motor == "magnitude":
            # Magnitude: en segundo plano, como oMLX o Strata. Lo sirve el adaptador: arranca `magnitude-aislado serve` (estado en el
            # almacenamiento configurado, :10100 interno), carga `modelo_magnitude` (pesos de `plan ejecutar` en la caché de HF) y da
            # aquí /health y /v1/*.
            return [rutas.PYTHON_CONTROL, "-I", "-B", f"{LIB}/gestor_modelos/adaptador_magnitude.py",
                    "--puerto", str(puerto), "--modelo-magnitude", str(spec.get("modelo_magnitude") or ident),
                    "--id", ident, "--binario", rutas.orden_propia("magnitude-aislado")]

        if motor == "megakernel":
            # megakernel-zoo (dangxingyu/megakernel-zoo): EXPERIMENTAL y de contexto corto (32K como mucho).
            # Probarlo con cautela. Lo arranca lanzador_megakernel.py, que solo lo deja correr con NADA cargado,
            # vigila los síntomas de watchdog/IOGPU (y lo bloquea si salen), rebaja el tope de memoria cableada, no
            # escribe nada bajo ~ y para el grupo de procesos entero.
            raiz_rt = os.path.realpath(f"{H}/AI/runtimes/megakernel-zoo")
            binario = os.path.expanduser(spec.get("binario") or "")   # <versión>/.venv/bin/python
            carpeta = os.path.realpath(os.path.dirname(os.path.dirname(os.path.dirname(binario))))
            if os.path.exists(f"{raiz_rt}/.sintomas.json"):
                raise RuntimeError("megakernel está bloqueado por síntomas de watchdog/IOGPU (megakernel-actualizar --estado)")
            if os.path.relpath(carpeta, raiz_rt).startswith("..") or not os.path.isfile(f"{carpeta}/ORIGEN.txt"):
                raise RuntimeError("megakernel no está instalado y probado (sin enlace «actual»): megakernel-actualizar")
            return [rutas.PYTHON_CONTROL, "-I", "-B", f"{LIB}/gestor_modelos/lanzador_megakernel.py",
                    "--python", f"{carpeta}/.venv/bin/python", "--raiz", carpeta, "--puerto", str(puerto),
                    "--modelo-dir", os.path.expanduser(spec["ruta"]), "--id", ident,
                    "--contexto", str(min(int(spec.get("contexto") or 32768), 32768))]

        if motor == "nanoattention":
            # nanoattention (justrach/nanoattention v0.3.4, `nano`): EXPERIMENTAL. Sirve un checkpoint de Inkling 2
            # Mini con el adaptador de su revisión fijada y con el id de este catálogo. Solo arranca con la revisión
            # validada por el banco de paridad (.validado.json), con nada más cargado y con memoria libre; todo eso lo
            # comprueba lanzador_nanoattention.comando antes de ejecutar nada.
            if LIB not in sys.path:
                sys.path.insert(0, LIB)
            from gestor_modelos import lanzador_nanoattention as lz_na
            return lz_na.comando(spec, ident, puerto)

        if motor == "rapid-mlx":
            # MOTOR-RAPID (Rapid-MLX 1.1.5, PyPI): API de OpenAI solo en 127.0.0.1, con `python -m rapid_mlx serve` (nunca el script
            # `rapid-mlx`, que reinstala el paquete si falla). Puerto, host y nombre los fija lanzador_rapid_mlx; sin cachés en disco,
            # sin descargas y con HOME dentro del almacenamiento configurado (entorno_backend). Los ajustes de la instancia añaden
            # `--loop 3` (razonamiento profundo, solo Qwen4) y `--ssd-offload` explícito; el lanzador valida su semántica oficial
            # (loop 1–3, looped solo texto, SSD nunca automático).
            if LIB not in sys.path:
                sys.path.insert(0, LIB)
            from gestor_modelos import lanzador_rapid_mlx as lz_rm
            try:
                return lz_rm.comando(spec, ident, puerto,
                                     ajustes=globals().get("_AJUSTES_INSTANCIA") or {})
            except ValueError as e:
                raise RuntimeError(str(e)) from e

        if motor == "vllm-mlx":
            from gestor_modelos import lanzador_vllm_mlx as lz_vllm
            try:
                return lz_vllm.comando(spec, ident, puerto)
            except ValueError as e:
                raise RuntimeError(str(e)) from e

        if motor == "atomic":
            # Las estables de Atomic traen su propio programa y servidor. La compilación anterior es un llama-server
            # y arranca más abajo, con las opciones de llama.cpp: decide el binario del modelo.
            from gestor_modelos import lanzador_atomic as lz_at
            binario = lz_at.binario_de(spec)
            if lz_at.es_estable(binario):
                return lz_at.comando(spec, ident, puerto)
            if not binario:
                raise RuntimeError("Atomic Engine no está instalado")
            spec = {**spec, "binario": binario}

        if motor == "splash":
            # Splash (incoai/splash): lanzador Python empaquetado sobre su motor Metal precompilado. Dos raíces
            # posibles: la carpeta de motores elegida y la del disco interno para los pocos modelos residentes en
            # el Mac. Vale la que contenga el binario del catálogo.
            python = os.path.realpath(os.path.expanduser(spec.get("binario") or ""))
            from gestor_modelos.almacenamiento_config import inaccesible
            # Una raíz en un almacenamiento que no responde no se resuelve: el binario (ya comprobado) no está en ella.
            raices = [os.path.realpath(r) for r in (f"{H}/AI/runtimes/splash",
                                                       os.path.join(rutas.RUNTIMES_DEDICADOS, "splash"))
                      if not inaccesible(r)]
            if not raices:
                raise RuntimeError("no se puede arrancar: el motor está en un almacenamiento que no responde")
            raiz_rt = next((r for r in raices if not os.path.relpath(python, r).startswith("..")), raices[-1])
            rel = os.path.relpath(python, raiz_rt)
            if rel.startswith(".."):
                raise RuntimeError("Splash no está en la carpeta de motores de Brida")
            base = f"{raiz_rt}/{rel.split(os.sep, 1)[0]}/splash"
            # Cachés y temporales junto a sus datos: `datos` del catálogo (disco interno) o el almacenamiento configurado.
            datos = os.path.expanduser(spec.get("datos") or _raiz_datos("splash"))
            if inaccesible(datos):
                raise RuntimeError("no se puede arrancar: los datos de Splash están en un almacenamiento que no responde")
            cache = f"{datos}/cache/{ident}"
            os.makedirs(cache, exist_ok=True)
            os.makedirs(f"{datos}/tmp", exist_ok=True)
            ctx = int(spec.get("contexto") or 262144)
            # Revisión de 40 hex fijada (así no consulta la red para el modelo) y drafter por ruta local; sin
            # --offline, que solo arranca un modelo ya «instalado» en Splash y haría fallar el primer arranque (lo que
            # falte cae en la caché de HF del almacenamiento configurado, por HF_HUB_CACHE). Cachés allí y presupuesto de Metal
            # explícito (--max-memory): con el automático de una versión antigua, un M5 Max de 128 GB se quedó sin memoria.
            return [python, "-u", f"{base}/install/launcher.py", "serve",
                    "--model", spec["modelo_hf"],
                    # GGUF local (`modelo_dir`, con su proyector por `mmproj`): sin Hub ni revisión; si no, Hub con
                    # la revisión fijada.
                    *(["--model-dir", os.path.expanduser(spec["modelo_dir"])]
                      + (["--mmproj", os.path.expanduser(spec["mmproj"])] if spec.get("mmproj") else [])
                      if spec.get("modelo_dir") else ["--revision", spec["revision"]]),
                    "--draft-model", os.path.expanduser(spec["draft"]),
                    "--host", "127.0.0.1", "--port", str(puerto), "--served-model-name", ident,
                    "--max-context", f"{ctx // 1024}K" if ctx % 1024 == 0 else str(ctx),
                    # `max_memoria: "auto"` deja el presupuesto de Metal a Splash (desde 1.7.1 deja sin cablear un
                    # décimo de la RAM); se usa bajo demanda, no se reserva.
                    *([] if str(spec.get("max_memoria") or "").lower() == "auto"
                      else ["--max-memory", str(spec.get("max_memoria") or "40G")]),
                    "--max-concurrent-requests", str(int(spec.get("parallel_slots") or 1)),
                    # Cuota de la caché SSD (`cache_disco` del catálogo): las peticiones largas guardan ahí su KV
                    # activo (unos 5,4 GiB por petición de 512K con Qwen4), así que 4 ranuras de 512K piden ~22 GiB.
                    "--persistent-cache", "--cache-dir", cache, "--max-cache-disk", str(spec.get("cache_disco") or "16G"),
                    ] + list(spec.get("extra_args") or [])

        if motor == "mtplx":
            if LIB not in sys.path:
                sys.path.insert(0, LIB)
            from gestor_modelos import ajustes_motores as _ajustes_motores
            from gestor_modelos import lanzador_mtplx as _lanzador_mtplx
            try:
                ruta_modelo = _lanzador_mtplx.resolver_ruta_modelo(os.path.expanduser(spec["ruta"]))
            except ValueError as error:
                raise RuntimeError(f"No se puede resolver el modelo de MTPLX: {error}") from error
            try:
                s_mode = _lanzador_mtplx.argumentos_s_mode(
                    _ajustes_motores.ajustes_efectivos(INSTANCIA).get("mtplx_s_mode", "off")
                )
            except ValueError as error:
                raise RuntimeError(f"ajuste S-Mode de MTPLX inválido: {error}") from error
            sesiones = _raiz_datos("mtplx", "sesiones", ident)
            # La carpeta de sesiones se crea al arrancar, en `entorno_servidor`, después de saber si
            # el modelo cabe; preparar la orden no escribe nada.
            # MTPLX (youssofal/MTPLX): MLX con decodificación especulativa MTP exacta
            # y kernels compilados. Se sirve con NUESTRO id (`--model-id`), así que las
            # peticiones pasan byte a byte. Trae su propia admisión de memoria (responde
            # 507 si un prompt no cabe, en vez de hacer swap) y caché de sesiones en SSD
            # (el prefijo del prompt de sistema sobrevive a descargar el modelo).
            args = [
                os.path.expanduser(spec["binario"]), "serve",
                "--model", ruta_modelo,
                "--model-id", ident,
                "--host", "127.0.0.1", "--port", str(puerto),
                "--context-window", str(spec.get("contexto", 65536)),
                # Sin S-Mode se desactiva la cuantización de KV; con S-Mode se conserva su KV de 8 bits.
                *([] if s_mode else ["--kv-quant", "off"]),
                "--speculation", "auto",
                *s_mode,
                "--fan-mode", "default",
                "--ssd-session-cache", "on",
                # La caché de sesiones va al almacenamiento configurado, como las de oMLX y Qwegn: nada de
                # gigas de caché en el disco interno del Mac.
                "--ssd-session-cache-dir", sesiones,
                "--ssd-session-cache-max-size", "24GB",
                "--no-stats-footer", "--yes",
            ]
            return args + _lanzador_mtplx.filtrar_argumentos_gestionados(spec.get("extra_args") or [])

        if motor == "sushi":
            # Sushi (MOTOR-SUSHI): Zig/Metal con MLX para packs STQ de muy baja precisión. El
            # lanzador fija host, puerto, id, `--no-update-check` y `--log-file off`, y publica el
            # pack con el id del catálogo; su entorno (HOME=<almacenamiento>/sushi/home) lo pone
            # `entorno_backend`, así que `.sushi` nunca se escribe bajo `~`.
            from gestor_modelos import lanzador_sushi as lz_sushi
            return lz_sushi.comando(spec, ident, puerto)

        if motor == "uzu":
            # El lanzador fija loopback, id y entorno cerrado sin red (la orden ya lo lleva todo).
            from gestor_modelos import lanzador_uzu
            return lanzador_uzu.comando(spec, ident, puerto)

        if motor == "mlx-audio":
            # Voz: mlx-audio sirve /v1/audio/* (STT, TTS y clonación); carga cada modelo al pedirlo.
            return modalidades.comando_mlx_audio(os.path.expanduser(spec["binario"]), puerto) + list(spec.get("extra_args") or [])

        if motor == "mlx-vlm-embed" or (motor == "mlx-vlm" and spec.get("modalidad") == "embeddings"):
            # Mistral Multimodal Embed (1,24B, Apache 2.0) servido vía adaptador loopback con mlx-vlm 0.8.5.
            return modalidades.comando_mistral_embed(
                os.path.expanduser(spec["binario"]),
                os.path.expanduser(spec["ruta"]),
                puerto,
                ident=ident,
                variante=str(spec.get("variante") or "auto"),
                raices=spec.get("raices"),
                sandbox=spec.get("sandbox"),
            ) + list(spec.get("extra_args") or [])

        if motor == "mlx-vlm":
            # OCR, documentos y VLM: mlx-vlm carga su modelo al arrancar y responde /health.
            return modalidades.comando_mlx_vlm(os.path.expanduser(spec["binario"]), os.path.expanduser(spec["ruta"]), puerto) + list(spec.get("extra_args") or [])

        if motor == "acestep":
            # Música: API de ACE-Step; el backend MLX y el LM vienen en el `entorno` del catálogo.
            return modalidades.comando_acestep(os.path.expanduser(spec["binario"]), os.path.expanduser(spec["ruta"]), puerto) + list(spec.get("extra_args") or [])

        if motor == "sd-cpp":
            # stable-diffusion.cpp (gestor v2): servidor de IMÁGENES con API compatible con OpenAI (/v1/images/generations)
            # en su propio puerto. Carga el checkpoint al arrancar; LoRA, embeddings y el resto de componentes se buscan en
            # la carpeta de imagen del almacenamiento configurado. Nunca entra en el catálogo de chat: lo usan
            # `--servir-imagen` y las pruebas del gestor.
            raiz = os.path.expanduser(spec.get("raiz_imagen") or _raiz_datos("imagen"))
            args = [os.path.expanduser(spec["binario"]), "-m", os.path.expanduser(spec["ruta"]),
                    "--listen-ip", "127.0.0.1", "--listen-port", str(puerto)]
            if os.path.isdir(raiz):
                args += ["--model-dir", raiz]
            for sub, flag in (("loras", "--lora-model-dir"), ("embeddings", "--embd-dir")):
                if os.path.isdir(f"{raiz}/{sub}"):
                    args += [flag, f"{raiz}/{sub}"]
            if spec.get("vae"):
                args += ["--vae", os.path.expanduser(spec["vae"])]
            return args + list(spec.get("extra_args") or [])

        if motor == "mlx":
            # Hace falta el intérprete que tenga mlx_lm, no el que corre este script. Y mlx_lm.server no tiene tope de
            # memoria propio: si hay un envoltorio que lo ponga (`mx.set_memory_limit`), se arranca con él.
            envoltorio = os.path.expanduser(
                spec.get("wrapper") or "/opt/homebrew/bin/mlx-server-wrapper.py"
            )
            interprete = os.path.expanduser(spec.get("python") or "") or self._python_con_mlx()
            if spec.get("wrapper") or spec.get("python"):
                if not interprete or not os.path.isfile(interprete) or not os.path.isfile(envoltorio):
                    raise RuntimeError(
                        f"{ident} requiere su Python MLX y wrapper configurados, pero no están disponibles"
                    )
                if not codigo_modelo.mlx_lm_pregunta(interprete):
                    raise RuntimeError(idioma.texto("mlx_sin_motor", modelo=ident))
                arranque = [interprete, envoltorio]
            elif not interprete:
                raise RuntimeError(idioma.texto("mlx_sin_motor", modelo=ident))
            elif os.path.isfile(envoltorio):
                arranque = [interprete, envoltorio]
            else:
                arranque = [interprete, "-P", "-m", "mlx_lm.server"]
                log("AVISO: MLX arranca sin tope de memoria: no encuentro mlx-server-wrapper.py")
            args = arranque + [
                "--model", os.path.expanduser(spec["ruta"]),
                "--host", "127.0.0.1", "--port", str(puerto),
            ]
            # `mlx_lm.server --help` de la versión instalada acepta estas banderas;
            # no acepta penalizaciones ni semilla, así que no se inventan.
            muestreo = spec.get("sampling") or {}
            for clave, flag in (
                ("temperature", "--temp"), ("top_p", "--top-p"),
                ("top_k", "--top-k"), ("min_p", "--min-p"),
            ):
                v = muestreo.get(clave)
                if v is not None:
                    args += [flag, str(v)]
            max_tokens = spec.get("max_tokens")
            if isinstance(max_tokens, int) and max_tokens > 0:
                args += ["--max-tokens", str(
                    min(max_tokens, int(spec.get("contexto") or max_tokens))
                )]
            if spec.get("origen_plantilla") == "usuario" and spec.get("plantilla"):
                args += ["--chat-template", spec["plantilla"]]
            return args + list(spec.get("extra_args") or [])

        binario = os.path.expanduser(spec.get("binario") or "/opt/homebrew/bin/llama-server")
        # requiere_fork: la arquitectura no está en el llama.cpp estable, así que el
        # catálogo debe apuntar a un fork propio (PrismML, una PR compilada…) que exista.
        if spec.get("requiere_fork") and (
            binario == "/opt/homebrew/bin/llama-server" or rutas.permiso_ruta(binario, os.X_OK, archivo=True) != rutas.SI
        ):
            raise RuntimeError(
                f"{ident} necesita un llama.cpp con soporte propio y el catálogo apunta a {binario}"
            )

        args = [
            binario,
            "-m", os.path.expanduser(spec["pesos"]),
            "--alias", ",".join(spec.get("aliases") or [ident]),
            "--host", "127.0.0.1", "--port", str(puerto),
            "-c", str(_contexto_llamacpp(spec)),
            "-ngl", str(spec.get("n_gpu_layers", 999)),
            "--jinja",
        ]
        if spec.get("vision") and spec.get("mmproj"):
            args += ["--mmproj", os.path.expanduser(spec["mmproj"])]
        if spec.get("parallel_slots"):
            args += ["-np", str(spec["parallel_slots"])]
        if spec.get("flash_attn"):
            args += ["-fa", str(spec["flash_attn"])]
        if spec.get("cache_type_k"):
            args += ["--cache-type-k", str(spec["cache_type_k"])]
        if spec.get("cache_type_v"):
            args += ["--cache-type-v", str(spec["cache_type_v"])]
        if spec.get("threads"):
            args += ["-t", str(spec["threads"])]
        if spec.get("reasoning_format"):
            args += ["--reasoning-format", str(spec["reasoning_format"])]

        # El bloque del borrador solo existe si el perfil lo trae: sin él, la línea
        # de arranque es exactamente la de antes (mismo criterio que hermes-llm.sh).
        draft = spec.get("draft_gguf")
        if draft and os.path.isfile(os.path.expanduser(draft)):
            args += ["--model-draft", os.path.expanduser(draft)]
            for clave, flag in (
                ("spec_type", "--spec-type"),
                ("spec_draft_n_max", "--spec-draft-n-max"),
                ("spec_draft_n_min", "--spec-draft-n-min"),
                ("draft_cache_type_k", "--spec-draft-type-k"),
                ("draft_cache_type_v", "--spec-draft-type-v"),
                ("draft_n_gpu_layers", "--spec-draft-ngl"),
            ):
                if spec.get(clave) is not None:
                    args += [flag, str(spec[clave])]

        # El sampling va como flag de arranque, no por petición: el endpoint OpenAI
        # de llama.cpp ignora `extra_body` en silencio (medido).
        for clave, flag in (
            ("temperature", "--temp"), ("top_p", "--top-p"), ("top_k", "--top-k"),
            ("min_p", "--min-p"), ("repetition_penalty", "--repeat-penalty"),
            ("presence_penalty", "--presence-penalty"),
            ("frequency_penalty", "--frequency-penalty"),
        ):
            v = (spec.get("sampling") or {}).get(clave)
            # Penalizaciones en 0 son el neutro: pasarlas cambiaría la conducta del motor.
            if v is not None and (
                clave not in ("presence_penalty", "frequency_penalty") or v != 0
            ):
                args += [flag, str(v)]
        max_tokens = spec.get("max_tokens")
        if isinstance(max_tokens, int) and max_tokens > 0:
            args += ["--n-predict", str(
                min(max_tokens, int(spec.get("contexto") or max_tokens))
            )]

        args += list(spec.get("extra_args") or [])
        return args
