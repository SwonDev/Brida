"""Ejecución del worker de entrenamiento LoRA y validación/publicación de adaptadores."""
from __future__ import annotations

from . import entrenamiento_lora_registro as core
from . import atado, bibliotecas, rutas

def _leer_safetensors(ruta: str) -> tuple[dict, bytes]:
    """(cabecera, sección de datos). Cabecera = JSON con dtype/shape/data_offsets por clave."""
    with open(ruta, "rb") as f:
        largo = core.struct.unpack("<Q", f.read(8))[0]
        if not 0 < largo <= 64 * 1024 * 1024:
            raise core.ErrorEntrenamiento("adaptador", "la cabecera del .safetensors no es válida")
        cabecera = core.json.loads(f.read(largo))
        datos = f.read()
    if not isinstance(cabecera, dict):
        raise core.ErrorEntrenamiento("adaptador", "la cabecera del .safetensors no es un objeto")
    return cabecera, datos


def _escribir_safetensors(ruta: str, cabecera: dict, datos: bytes) -> None:
    """Escritura atómica: temporal en la misma carpeta y `os.replace`. Sólo renombra claves; los bytes no cambian."""
    carpeta = core.os.path.dirname(ruta) or "."
    core.os.makedirs(carpeta, exist_ok=True)
    temporal = f"{ruta}.{core.os.getpid()}.tmp"
    encabezado = core.json.dumps(cabecera, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    try:
        with open(temporal, "wb") as f:
            f.write(core.struct.pack("<Q", len(encabezado)))
            f.write(encabezado)
            f.write(datos)
        core.os.chmod(temporal, 0o600)
        core.os.replace(temporal, ruta)
    except BaseException:
        try:
            core.os.unlink(temporal)
        except OSError:
            pass
        raise


def convertir_claves(cabecera: dict) -> dict:
    """`transformer.<ruta>.lora_A/B.weight` → `diffusion_model.<ruta>.lora_A/B.weight` (formato ComfyUI).

    Sólo renombra el prefijo; dtype, forma y bytes se conservan (mflux guarda los factores ya transpuestos, que es
    la convención diffusers/PEFT que lee ComfyUI). Las claves ajenas al adaptador y `__metadata__` se conservan.
    """
    nuevo = {}
    for clave, info in cabecera.items():
        if clave == "__metadata__" or not clave.startswith("transformer."):
            nuevo[clave] = info
        else:
            nuevo["diffusion_model." + clave[len("transformer."):]] = info
    return nuevo


def _modulos_de(cabecera: dict) -> set[str]:
    """Rutas de módulo que declara el adaptador (sin el sufijo `.lora_A/B.weight`)."""
    modulos = set()
    for clave in cabecera:
        if clave == "__metadata__":
            continue
        m = core._RE_CLAVE_LORA.match(clave)
        if m:
            modulos.add(m.group(1))
    return modulos


def _resuelve_comfyui(cabecera: dict) -> None:
    """Exige que todo el adaptador resuelva en el ComfyUI del Estudio para Krea 2; si no, error tipado."""
    claves = [k for k in cabecera if k != "__metadata__"]
    if not claves:
        raise core.ErrorEntrenamiento("adaptador", "el adaptador no tiene claves de LoRA")
    falen = [k for k in claves if not core._RE_CLAVE_LORA.match(k)]
    if falen:
        raise core.ErrorEntrenamiento("adaptador",
                                 f"{len(falen)} claves del adaptador no son LoRA de Krea 2 reconocidas por ComfyUI")
    desconocidos = core._modulos_de(cabecera) - core._MODULOS_COMFYUI
    if desconocidos:
        raise core.ErrorEntrenamiento("adaptador",
                                 "el adaptador declara módulos que el ComfyUI del Estudio no resuelve para Krea 2")


def _binario_entrenador() -> str | None:
    """Ruta del `mflux-train` del runtime MFLUX instalado, o None. Mismo venv que `mflux-generate`."""
    base = core.motores.binario("mflux")
    if not base:
        return None
    ruta = core.os.path.join(core.os.path.dirname(base), "mflux-train")
    return ruta if core.os.path.isfile(ruta) and rutas.permiso_ruta(ruta, core.os.X_OK, archivo=True) == rutas.SI else None


def _version_mflux() -> str | None:
    """La versión realmente instalada, leída con el intérprete del runtime (no un dist-info a ciegas
    ni la versión declarada por la receta)."""
    base = core.motores.binario("mflux")
    if not base:
        return None
    interprete = core.os.path.join(core.os.path.dirname(base), "python")
    if not core.os.path.isfile(interprete):
        return None
    try:
        r = core.subprocess.run([interprete, "-c", "import importlib.metadata as m; print(m.version('mflux'))"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, core.subprocess.SubprocessError):
        return None
    version = r.stdout.strip() if r.returncode == 0 else ""
    return version or None


def runtime_estado() -> dict:
    bin_train = core._binario_entrenador()
    instalado = bool(core.motores.binario("mflux"))
    return {
        "instalado": instalado,
        "version": core._version_mflux(),
        "entrenador": bool(bin_train),
        "motivo": None if instalado else "el runtime MFLUX no está instalado",
    }


def _firma_operador(accion: str, huella: str) -> dict:
    """Firma de la tarea automática con la clave de operador (helper compartido `firmas_auto`). Nunca se
    pide instalar nada a mano: si el firmador no está disponible, el fallo se informa con su motivo."""
    from . import firmas_auto
    try:
        return firmas_auto.firmar(accion, huella)
    except firmas_auto.ErrorFirmaAuto as e:
        raise core.ErrorEntrenamiento("runtime", str(e)) from e


def _version_al_menos(instalada: str | None, minima: str, maxima_exclusiva: str) -> bool:
    """Admite un rango semiabierto y rechaza sufijos cuyo orden no sea inequívoco."""
    def partes(valor: str | None) -> tuple[int, ...] | None:
        if not isinstance(valor, str) or not core.re.fullmatch(r"\d+(?:\.\d+)*", valor):
            return None
        return tuple(int(parte) for parte in valor.split("."))

    actual, requerida, techo = partes(instalada), partes(minima), partes(maxima_exclusiva)
    if actual is None or requerida is None or techo is None:
        return False
    ancho = max(len(actual), len(requerida), len(techo))
    actual += (0,) * (ancho - len(actual))
    requerida += (0,) * (ancho - len(requerida))
    techo += (0,) * (ancho - len(techo))
    return requerida <= actual < techo


def _motivo_version_mflux(instalada: str | None, minima: str, maxima_exclusiva: str) -> str:
    requisito = f"mflux requiere una versión >= {minima} y < {maxima_exclusiva}"
    if instalada:
        return f"{requisito}; la versión {instalada} no es compatible."
    return f"{requisito}; no se pudo comprobar la versión instalada."


def _aprovisionar_runtime(receta: dict) -> None:
    """Aprovisiona y repara el runtime MFLUX de la receta antes de lanzar, con el mecanismo de motores
    (propuesta + instalación confirmada) y la confirmación de operador de las tareas automáticas.
    Nunca se pide instalar nada a mano: si la instalación no puede hacerse, el fallo se informa con motivo."""
    entrenador = receta["entrenador"]
    minima = entrenador["version"]
    maxima_exclusiva = entrenador["version_maxima_exclusiva"]
    version = core._version_mflux()
    if core._binario_entrenador():
        if _version_al_menos(version, minima, maxima_exclusiva):
            return
        if version:
            raise core.ErrorEntrenamiento("runtime", _motivo_version_mflux(version, minima, maxima_exclusiva))
    from . import instalar_motor
    # PyPI no admite la versión fijada por el mecanismo de propuestas; se instala la versión
    # que devuelve el catálogo y después se comprueba que alcanza el mínimo de la receta.
    prop = instalar_motor.propuesta("mflux")
    if prop.get("estado") != "preparado":
        err = prop.get("error") or {}
        raise core.ErrorEntrenamiento("runtime", str(err.get("mensaje") or "no se puede aprovisionar el runtime MFLUX"))
    if not _version_al_menos(prop.get("version"), minima, maxima_exclusiva):
        raise core.ErrorEntrenamiento("runtime", _motivo_version_mflux(prop.get("version"), minima, maxima_exclusiva))
    huella = instalar_motor.huella(prop)
    conf = {"confirmado": True, "huella": huella, "motor": "mflux",
            "firma": core._firma_operador("motor.instalar", huella)}
    res = instalar_motor.iniciar({**prop, "confirmacion": conf})
    if not isinstance(res, dict) or res.get("estado") in ("error", "fallido") or not core._binario_entrenador():
        err = (res or {}).get("error") or {}
        raise core.ErrorEntrenamiento("runtime", str(err.get("mensaje") or "la instalación del runtime MFLUX falló"))
    version = core._version_mflux()
    if not _version_al_menos(version, minima, maxima_exclusiva):
        raise core.ErrorEntrenamiento("runtime", _motivo_version_mflux(version, minima, maxima_exclusiva))


def _datos_mac() -> dict:
    soc = None
    try:
        r = core.subprocess.run(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"],
                           capture_output=True, text=True, timeout=5)
        soc = r.stdout.strip() or None
    except (OSError, core.subprocess.SubprocessError):
        pass
    return {"soc": soc, "ram_gib": core.procesos.ram_total_gib(), "macos": core.platform.mac_ver()[0] or None}


def _entorno_entrenador(tid: str, receta: dict) -> dict:
    """Entorno del entrenador: MFLUX_* y cachés en el volumen de datos (convención de `generar`), HF gestionado y token
    de la cuenta HF del llavero sólo en el entorno del proceso (nunca en disco ni logs)."""
    from . import generar
    base = core.os.path.join(core.rutas.GENERACIONES, ".mflux")
    bin_train = core._binario_entrenador()
    env = generar.entorno_generacion(base, binario=bin_train)
    trabajo = core.trabajos.leer(tid) or {}
    manifiesto = core._manifiesto_base(receta, trabajo)
    local = core._instantánea_local(receta, manifiesto)
    # El entrenador busca la base por su repositorio: se le da la caché de la biblioteca que la tiene.
    env["HF_HUB_CACHE"] = bibliotecas.hub_que_contiene(local) if local else core.rutas.HF_HUB
    env["HF_HOME"] = core.os.path.dirname(env["HF_HUB_CACHE"])
    if local:
        env["HF_HUB_OFFLINE"] = "1"
    else:
        env["HF_HUB_OFFLINE"] = "0"
        token = core.credenciales.leer("hf")
        if token:
            env["HF_TOKEN"] = token
            env["HUGGINGFACEHUB_API_TOKEN"] = token
    return env


def _checkpoint_valido(ruta: str) -> bool:
    """Un punto de reprise vale solo si el zip trae el estado reanudable del entrenador oficial:
    `checkpoint.json` con «files» (config, optimizer, lora_adapter, iterator y loss, todos presentes en
    el zip) y `run.json` con su raíz de datos resoluble. Un zip a medias o sin estado reanudable no lo es."""
    import zipfile
    try:
        with zipfile.ZipFile(ruta) as z:
            nombres = {core.os.path.basename(n) for n in z.namelist()}
            if "checkpoint.json" not in nombres or "run.json" not in nombres:
                return False
            checkpoint = core.json.loads(z.read("checkpoint.json"))
            run = core.json.loads(z.read("run.json"))
    except (zipfile.BadZipFile, OSError, ValueError):
        return False   # checkpoint a medias por la interrupción
    if not isinstance(checkpoint, dict) or not isinstance(run, dict):
        return False
    files = checkpoint.get("files")
    if not isinstance(files, dict):
        return False
    if not all(isinstance(files.get(clave), str) and core.os.path.basename(files[clave]) in nombres
               for clave in core._CLAVES_CHECKPOINT):
        return False
    data_root = run.get("data_root")
    if isinstance(data_root, str) and data_root and core.os.path.exists(data_root):
        return True
    relativo = run.get("data_root_relative")
    return bool(isinstance(relativo, str) and relativo
                and core.os.path.exists(core.os.path.join(core.os.path.dirname(ruta), relativo)))


def _checkpoints(carpeta_salida: str) -> list[str]:
    """Checkpoints válidos del trabajo, del más nuevo al más antiguo (zip con estado reanudable completo)."""
    directorio = core.os.path.join(carpeta_salida, "checkpoints")
    if not core.os.path.isdir(directorio):
        return []
    candidatos = []
    for nombre in core.os.listdir(directorio):
        if not nombre.endswith("_checkpoint.zip"):
            continue
        ruta = core.os.path.join(directorio, nombre)
        if not core._checkpoint_valido(ruta):
            continue
        try:
            iteracion = int(nombre.split("_", 1)[0])
        except ValueError:
            continue
        candidatos.append((iteracion, ruta))
    candidatos.sort(reverse=True)
    return [ruta for _, ruta in candidatos]


def _registrar_identidad_worker(tid: str) -> bool:
    """Asocia el worker actual al registro con PID y marca de inicio verificable."""
    trabajo = core.trabajos.leer(tid)
    if trabajo is None:
        raise core.ErrorEntrenamiento("trabajo", "el trabajo no existe")
    if trabajo.get("estado") in core.trabajos.ESTADOS_TERMINALES:
        return False
    pid = core.os.getpid()
    inicio = core.procesos.inicio(pid)
    if inicio is None:
        raise core.ErrorEntrenamiento("worker", "no se pudo verificar el proceso del worker")
    pid_guardado, inicio_guardado = trabajo.get("pid"), trabajo.get("inicio")
    if pid_guardado is not None and (pid_guardado != pid or inicio_guardado != inicio):
        raise core.ErrorEntrenamiento("worker", "el registro del worker no coincide con su proceso")
    core.trabajos.actualizar(tid, pid=pid, inicio=int(inicio))
    return True



def ejecutar_trabajo(tid: str) -> dict:
    """El worker siempre cierra el registro ante fallos no previstos, también tras salir del bucle."""
    core._exigir_tid(tid)
    try:
        if not _registrar_identidad_worker(tid):
            return core.trabajos.leer(tid) or {}
        return _ejecutar_trabajo_validado(tid)
    except BaseException as e:
        trabajo = core.trabajos.leer(tid) or {}
        if trabajo.get("estado") not in core.trabajos.ESTADOS_TERMINALES:
            if isinstance(e, (KeyboardInterrupt, SystemExit)):
                motivo = "El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo."
            else:
                motivo = core._mensaje_fallo("entrenar", e)
            core._finalizar(tid, estado="fallido", motivo=motivo, peticion=None)
        if isinstance(e, (KeyboardInterrupt, SystemExit)):
            raise
        return core.trabajos.leer(tid) or {}



def _ejecutar_trabajo_validado(tid: str) -> dict:
    """Worker del trabajo: aprovisiona el runtime, asegura la base, lanza el entrenador, vigila, mide y
    publica. Corre en el proceso aparte (o en línea en las pruebas). Devuelve el estado final del registro."""
    trabajo = core.trabajos.leer(tid)
    if trabajo is None:
        raise core.ErrorEntrenamiento("trabajo", "el trabajo no existe")
    meta = trabajo.get("meta") or {}
    receta = core.RECETA_POR_ID.get(meta.get("receta"))
    if receta is None:
        core._finalizar(tid, estado="fallido", motivo="la receta del trabajo no está admitida", peticion=None)
        return core.trabajos.leer(tid) or {}
    try:
        core._aprovisionar_runtime(receta)
    except Exception as e:
        core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("runtime", e), peticion=None)
        return core.trabajos.leer(tid) or {}
    try:
        core._asegurar_base(tid, receta)
    except Exception as e:
        if core._peticion(core.trabajos.leer(tid) or {}) == "cancelar":
            core._finalizar(tid, estado="cancelado", peticion=None)
        else:
            core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("descarga", e), peticion=None)
        return core.trabajos.leer(tid) or {}
    # Una cancelación pedida durante la descarga se atiende: no se lanza el entrenador ni se publica.
    if core._peticion(core.trabajos.leer(tid) or {}) == "cancelar":
        core._finalizar(tid, estado="cancelado", peticion=None)
        return core.trabajos.leer(tid) or {}
    trabajo = core.trabajos.leer(tid) or {}
    meta = trabajo.get("meta") or {}
    inicio = core.time.monotonic()
    pico = 0.0
    resume = core._peticion(trabajo) == "reanudar" and bool(trabajo.get("checkpoint_reprise"))
    args = ["--resume", trabajo["checkpoint_reprise"]] if resume else ["--config", core._ruta_config(tid)]
    try:
        env = core._entorno_entrenador(tid, receta)
        bin_train = core._binario_entrenador()
        if core._peticion(core.trabajos.leer(tid) or {}) == "cancelar":
            core._finalizar(tid, estado="cancelado", peticion=None)
            return core.trabajos.leer(tid) or {}
        log = core.util.abrir_privado(core._ruta_log(tid), "w")
    except Exception as e:
        core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("entrenar", e), peticion=None)
        return core.trabajos.leer(tid) or {}
    try:
        proc = core.subprocess.Popen([bin_train, *args], cwd=core._carpeta_trabajo(tid), env=env,
                                stdout=log, stderr=core.subprocess.STDOUT, stdin=core.subprocess.DEVNULL,
                                start_new_session=True)
        atado.atar(proc)
    except Exception as e:
        log.close()
        core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("entrenar", e), peticion=None)
        return core.trabajos.leer(tid) or {}
    # El `inicio` marca de identidad del proceso: cancelar solo señala el proceso que se registró,
    # nunca un PID reciclado por otro proceso ajeno.
    core.trabajos.actualizar(tid, meta={**meta, "pid_entrenador": proc.pid,
                                    "inicio_entrenador": core.procesos.inicio(proc.pid)})

    try:
        while proc.poll() is None:
            core.time.sleep(core.POLL_S)
            huella = 0.0
            try:
                for p in core.procesos.descendientes(proc.pid):
                    g = core.procesos.huella_gib(p)
                    if g:
                        huella = max(huella, g)
            except (OSError, ValueError):
                pass
            pico = max(pico, huella)
            peticion = core._peticion(core.trabajos.leer(tid) or {})
            if peticion in ("cancelar", "pausar"):
                core._interrumpir(proc, core.signal.SIGTERM if peticion == "cancelar" else core.signal.SIGINT)
                break
    except Exception as e:
        core._interrumpir(proc, core.signal.SIGKILL)
        log.close()
        core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("entrenar", e), peticion=None)
        return core.trabajos.leer(tid) or {}

    duracion = core.time.monotonic() - inicio
    log.close()
    checkpoints = core._checkpoints(core._salida_registrada(tid, trabajo))
    ultimo = checkpoints[0] if checkpoints else None
    peticion = core._peticion(core.trabajos.leer(tid) or {})

    # Una cancelación pedida tras el bucle se respeta aunque el entrenador haya terminado a tiempo:
    # nunca se publica un trabajo cancelado como «completado».
    if peticion == "cancelar":
        core._finalizar(tid, estado="cancelado", peticion=None)
        return core.trabajos.leer(tid) or {}

    if peticion == "pausar":
        # La petición gana aunque el entrenador haya devuelto 0 al recibir SIGINT.
        core._finalizar(tid, estado="pausado", peticion=None, checkpoint_reprise=ultimo)
        return core.trabajos.leer(tid) or {}

    if proc.returncode == 0:
        # Entrenamiento completo: extraer, convertir, verificar contra el ComfyUI del Estudio y publicar.
        try:
            publicacion = core.publicar(tid, receta, checkpoint=ultimo)
        except core.ErrorEntrenamiento as e:
            core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("publicar", e), peticion=None)
            return core.trabajos.leer(tid) or {}
        except Exception as e:
            # Un fallo inesperado al publicar (p. ej. OSError al escribir) deja el trabajo en «fallido»
            # con su motivo, no a medias ni en «en_curso».
            core._finalizar(tid, estado="fallido", motivo=core._mensaje_fallo("publicar", e), peticion=None)
            return core.trabajos.leer(tid) or {}
        core._finalizar(tid, estado="completado", peticion=None,
                    checkpoint_publicado=publicacion["id"], checkpoint_reprise=ultimo)
        try:
            core._guardar_medicion(receta, tid, duracion, pico, publicacion["iteraciones"])
        except Exception as e:
            core.trabajos.actualizar(tid, aviso=core._mensaje_fallo("medicion", e))
        return core.trabajos.leer(tid) or {}

    if peticion == "cancelar":
        core._finalizar(tid, estado="cancelado", peticion=None)
    elif peticion == "pausar":
        # La pausa interrumpió el entrenador: el último checkpoint válido es el punto de reprise.
        core._finalizar(tid, estado="pausado", peticion=None, checkpoint_reprise=ultimo)
    else:
        core._finalizar(tid, estado="fallido", motivo=core._motivo_fallo(core._ruta_log(tid)), peticion=None)
    return core.trabajos.leer(tid) or {}


def _interrumpir(proc: core.subprocess.Popen, senal) -> None:
    """Interrumpe el entrenador y espera a que pare; si no lo hace, escala a SIGKILL."""
    core._enviar_senal(proc, senal)
    try:
        proc.wait(timeout=core.PLAZO_SIGTERM_S)
    except core.subprocess.TimeoutExpired:
        core._enviar_senal(proc, core.signal.SIGKILL)
        with core.contextlib.suppress(core.subprocess.TimeoutExpired):
            proc.wait(timeout=core.PLAZO_SIGTERM_S)


def _enviar_senal(proc: core.subprocess.Popen, senal) -> None:
    try:
        core.os.killpg(core.os.getpgid(proc.pid), senal)
    except (OSError, ProcessLookupError):
        try:
            proc.send_signal(senal)
        except (OSError, ProcessLookupError):
            pass


def _motivo_fallo(ruta_log: str) -> str:
    """El registro conserva la traza técnica; el motivo visible se mantiene en español y sin rutas."""
    try:
        hay_registro = core.os.path.isfile(ruta_log)
    except OSError:
        hay_registro = False
    if hay_registro:
        return "El entrenador terminó con un error. Consulta el registro técnico del trabajo."
    return "El entrenador terminó con un error y no dejó un registro técnico."


def _guardar_medicion(receta: dict, tid: str, duracion: float, pico_gib: float,
                      iteraciones: int | None) -> None:
    """Calibra la primera ejecución: consumo y tiempos con su configuración exacta (dato medido, no estimado).
    `pasos` son los pasos de difusión de las previews (los de la config); `iteraciones` las que ejecutó
    el entrenador (lotes por época × épocas), que son magnitudes distintas; la versión es la realmente
    instalada en el runtime, no la declarada por la receta."""
    mac = core._datos_mac()
    config = core.util.leer_json(core._ruta_config(tid), None) or {}
    loop = config.get("training_loop") if isinstance(config.get("training_loop"), dict) else {}
    batch = int(loop.get("batch_size") or receta["qlora"]["batch"])
    epochs = int(loop.get("num_epochs") or 0)
    muestras = core._contar_muestras(config.get("data"))
    pasos = int(config.get("steps") or 0) or None
    if iteraciones is None and muestras and epochs:
        iteraciones = core._iteraciones_de(muestras, batch, epochs)
    med = {
        "receta": receta["id"], "medido_en": core.time.strftime("%Y-%m-%dT%H:%M:%S", core.time.localtime()),
        **mac, "mflux_version": core._version_mflux(),
        "quantize": receta["qlora"]["quantize"], "rank": receta["qlora"]["rank"],
        "batch": batch, "max_resolution": receta["qlora"]["max_resolution"],
        "gradient_checkpointing": receta["qlora"]["gradient_checkpointing"],
        "duracion_s": round(duracion, 1), "pasos": pasos, "iteraciones": iteraciones,
        "segundos_por_paso": round(duracion / pasos, 2) if pasos else None,
        "pico_memoria_gib": round(pico_gib, 1) if pico_gib else None,
    }
    core.util.guardar_json(core.rutas.estado(core.RUTA_MEDICION), med, modo=0o600)


def extraer_adapter(checkpoint_zip: str) -> tuple[dict, bytes]:
    """Extrae el adaptador del checkpoint (safetensors únicamente; nunca pickle ni archivos ejecutables).
    Devuelve la cabecera y la SECCIÓN DE DATOS del .safetensors (sin su cabecera original), que es lo
    que se publica: volver a escribir el archivo entero duplica la cabecera y corrupta el adaptador."""
    import zipfile
    with zipfile.ZipFile(checkpoint_zip) as z:
        adapters = [n for n in z.namelist() if n.endswith("_adapter.safetensors")]
        if len(adapters) != 1:
            raise core.ErrorEntrenamiento("adaptador", "el checkpoint no tiene un adaptador único legible")
        datos = z.read(adapters[0])
    # El adaptador debe ser un .safetensors real (cabecera JSON + datos), no pickle.
    import tempfile
    with tempfile.NamedTemporaryFile(suffix=".safetensors", delete=False) as tf:
        tf.write(datos)
        temporal = tf.name
    try:
        cabecera, seccion = core._leer_safetensors(temporal)
    finally:
        core.os.unlink(temporal)
    return cabecera, seccion


def _verificar_adaptador(cabecera: dict, datos: bytes) -> None:
    """Verifica tamaños y offsets antes de publicar: cada tensor debe caber en la sección de datos con
    el tamaño que su dtype y forma declaran, y el archivo debe terminar exactamente en el último offset.
    Un adaptador con la cabecera duplicada o con la sección a medias se rechaza aquí, nunca se publica."""
    fin = 0
    for clave, info in cabecera.items():
        if clave == "__metadata__" or not isinstance(info, dict):
            continue
        dtype = str(info.get("dtype") or "")
        forma = info.get("shape")
        offsets = info.get("data_offsets")
        if dtype not in core._TAM_DTYPE or not isinstance(forma, list) or not isinstance(offsets, list) or len(offsets) != 2:
            raise core.ErrorEntrenamiento("adaptador", f"el adaptador declara un tensor con formato no reconocido: {clave[:80]}")
        elementos = 1
        for dimension in forma:
            if not isinstance(dimension, int) or dimension < 0:
                raise core.ErrorEntrenamiento("adaptador", f"el adaptador declara una forma no válida: {clave[:80]}")
            elementos *= dimension
        tam = elementos * core._TAM_DTYPE[dtype]
        inicio, ultimo = offsets
        if not isinstance(inicio, int) or not isinstance(ultimo, int) or inicio < 0 or ultimo - inicio != tam:
            raise core.ErrorEntrenamiento("adaptador", f"los tamaños del adaptador no cuadran con sus tensores: {clave[:80]}")
        if ultimo > len(datos):
            raise core.ErrorEntrenamiento("adaptador", "la sección de datos del adaptador está truncada")
        fin = max(fin, ultimo)
    if fin != len(datos):
        raise core.ErrorEntrenamiento("adaptador",
                                 "la sección de datos del adaptador no corresponde a los tensores declarados: "
                                 "el adaptador está corrupto")


def publicar(tid: str, receta: dict, checkpoint: str | None) -> dict:
    """Extrae, convierte, verifica tamaños y contra el ComfyUI del Estudio y publica el LoRA con
    procedencia. El nombre incluye el id del trabajo: nunca se pisa un adaptador previo. Si el sidecar
    falla, se retira solo la publicación nueva."""
    if not checkpoint or not core.os.path.isfile(checkpoint):
        raise core.ErrorEntrenamiento("adaptador", "el entrenamiento no dejó un checkpoint válido")
    cabecera, datos = core.extraer_adapter(checkpoint)
    cabecera_nueva = core.convertir_claves(cabecera)
    core._resuelve_comfyui(cabecera_nueva)
    core._verificar_adaptador(cabecera_nueva, datos)
    trabajo = core.trabajos.leer(tid) or {}
    meta = trabajo.get("meta") or {}
    dataset_id = str(meta.get("dataset_id") or "lora")
    dataset_seguro = core.re.sub(r"[^A-Za-z0-9._-]", "-", dataset_id)[:64]
    nombre = f"krea2-lora-{dataset_seguro}-{tid}.safetensors"
    destino = core.os.path.join(core.rutas.IMAGEN, "loras", nombre)
    if core.os.path.exists(destino):
        raise core.ErrorEntrenamiento("publicacion",
                                 f"ya existe un adaptador publicado con ese nombre ({nombre}); no se pisa")
    core._escribir_safetensors(destino, cabecera_nueva, datos)
    procedencia = {
        "trabajo": tid, "receta": receta["id"], "nombre": nombre,
        "sha256": core.hashlib.sha256(core._leer_datos(destino)).hexdigest(),
        "base": receta["base"], "dataset_id": dataset_id, "dataset_digest": meta.get("dataset_digest"),
        "entrenador": receta["entrenador"], "qlora": receta["qlora"],
        "licencia_base": receta["base"]["licencia"],
        "aplicacion": receta["aplicacion"],
        "publicado": core.time.strftime("%Y-%m-%dT%H:%M:%S", core.time.localtime()),
        "checkpoint": core.os.path.basename(checkpoint),
    }
    try:
        core.util.guardar_json(destino + ".entrenamiento.json", procedencia, modo=0o600)
    except BaseException as e:
        with core.contextlib.suppress(OSError):
            core.os.unlink(destino)   # solo la publicación nueva: las previas no se tocan
        raise core.ErrorEntrenamiento("publicacion",
                                 "no se pudo escribir el sidecar de procedencia; la publicación se retiró") from e
    core.util.guardar_json(core._ruta_procedencia(tid), procedencia, modo=0o600)
    return {"id": core.os.path.relpath(destino, core.rutas.IMAGEN), "sha256": procedencia["sha256"],
            "iteraciones": core._iteraciones_del_checkpoint(checkpoint), "nombre": nombre}


def _leer_datos(ruta: str) -> bytes:
    with open(ruta, "rb") as f:
        return f.read()


def _iteraciones_del_checkpoint(checkpoint: str) -> int | None:
    """Iteraciones de entrenamiento ejecutadas: el último checkpoint se guarda en la iteración final
    (el entrenador oficial guarda al acabar y en cada múltiplo de `save_frequency`)."""
    try:
        return int(core.os.path.basename(checkpoint).split("_", 1)[0])
    except ValueError:
        return None


def _listar_adaptadores() -> list[dict]:
    """LoRAs publicados por Brida con su procedencia (los del inventario de Estudio los ve `generar-recursos`)."""
    rutas_por_id: dict[str, str] = {}
    for biblioteca in bibliotecas.todas():
        carpeta = core.os.path.join(biblioteca.imagen, "loras")
        for nombre in sorted(core.os.listdir(carpeta)) if core.os.path.isdir(carpeta) else []:
            rutas_por_id.setdefault(core.os.path.join("loras", nombre), core.os.path.join(carpeta, nombre))
    salida = []
    for ident, ruta in rutas_por_id.items():
        if not ruta.endswith(".safetensors"):
            continue
        proc = core.util.leer_json(ruta + ".entrenamiento.json", None)
        if not isinstance(proc, dict):
            continue
        salida.append({"id": ident, "nombre": core.os.path.basename(ruta),
                       "sha256": proc.get("sha256"), "receta": proc.get("receta"),
                       "base": (proc.get("base") or {}).get("repo"),
                       "licencia": proc.get("licencia_base"), "familia": core.RECETA_KREA2_RAW["aplicacion"]["familia"],
                       "publicado": proc.get("publicado")})
    return salida
