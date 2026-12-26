"""El trabajo en curso, los cerrojos por motor y el turno de generación: quién usa la memoria y cuánta hace falta."""
from __future__ import annotations

import contextlib
import os
import re
import time

from . import cantidades, idioma, motores, procesos, rutas, util
from .generar_reglas import ESPERA_MAX_S, MOTORES, SIN_PESOS, Cancelado

class _Trabajo:
    def __init__(self, tm, jid):
        self.tm, self.jid = tm, jid
        self.meta = dict((tm.leer(jid) or {}).get("meta") or {})
        self._ultimo = 0.0
        self.marcas: dict[str, float] = {}
        self.apagados: list[dict] = []   # los modelos que la persona ha aceptado apagar para esta creación

    def marca(self, nombre: str, sobrescribir: bool = False):
        """Instante (monotónico) de una fase: listo (motor arrancado), aceptado, primer_paso y fin."""
        if sobrescribir or nombre not in self.marcas:
            self.marcas[nombre] = time.monotonic()

    def publicar(self, forzar: bool = True, **campos):
        self.meta.update(campos)
        if forzar or time.monotonic() - self._ultimo > 0.5:
            actual = (self.tm.leer(self.jid) or {}).get("meta") or {}
            for clave in ("cancelacion_solicitada", "hacer_sitio", "quedarse"):   # lo que otro proceso le ha pedido
                if actual.get(clave):
                    self.meta[clave] = actual[clave]
            self.tm.actualizar(self.jid, meta=dict(self.meta))
            self._ultimo = time.monotonic()

    def cancelado(self) -> bool:
        t = self.tm.leer(self.jid) or {}
        return bool((t.get("meta") or {}).get("cancelacion_solicitada")) or t.get("estado") == "cancelando"

    def comprobar(self):
        if self.cancelado():
            raise Cancelado()


def _cerrojo_motor(motor: str) -> str:
    return rutas.estado(f"generar-{motor}.lock")


# Espera total acotada (en segundos) que un servicio de voz o de Haru espera a tomar su cerrojo de turno antes de
# aplazarse: mismo mecanismo que `_turno` de las generaciones, con el plazo de la reserva de carga.
SERVICIO_TURNO_ESPERA_S = 3.0


def cerrojo_de_servicio(motor, espera_s=None, *, dormir=time.sleep):
    """Toma el cerrojo de turno de un servicio (voz con `mlx-audio`, Haru con `haru-mlx`): mismo
    `util.cerrojo` sobre `generar-<motor>.lock` que toma `_turno` de una generación.

    La espera es total (`espera_s` segundos, `SERVICIO_TURNO_ESPERA_S` por defecto). Cede el objeto de cerrojo
    adquirido; el llamador pasa su `descriptor` al hijo con `pass_fds` (el hijo lo cierra al empezar a servir,
    cuando el turno pasa a tomarse por carga o conversación) o libera el objeto. Cede None si no llegó a tiempo.
    """
    if espera_s is None:
        espera_s = SERVICIO_TURNO_ESPERA_S
    ruta = _cerrojo_motor(motor)
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    limite = time.monotonic() + espera_s
    while True:
        cerrojo = util.cerrojo(ruta, no_bloqueante=True,
                               plazo_s=min(0.05, max(0.0, limite - time.monotonic())))
        cerrojo.__enter__()
        if cerrojo.adquirido:
            return cerrojo
        if time.monotonic() >= limite:
            return None
        dormir(0.05)


def soltar_cerrojo_servicio(cerrojo) -> None:
    """Libera el turno de arranque; un descriptor heredado mantiene el mismo cerrojo hasta que lo cierre el hijo."""
    if cerrojo is None:
        return
    cerrojo.__exit__(None, None, None)


def motor_ocupado(motor: str) -> bool:
    """¿Hay una generación con el turno de ese motor? (el actualizador horario no lo toca mientras tanto)."""
    ruta = _cerrojo_motor(motor)
    if not os.path.exists(ruta):
        return False
    with util.cerrojo(ruta, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        return not cerrojo.adquirido


def en_uso(ignorar=frozenset(), solo_trabajo=False) -> list[str]:
    """Lo que tiene ahora modelos de generación cargados: los motores con una generación en curso (su cerrojo) y los
    servicios de voz y de Haru activos. Se ve al instante, a diferencia de la instantánea de `estado`, que se refresca
    con retraso: `motor instalar` instaló IDOL y probó su humo con un cover de YuE2 en marcha porque `estado` aún no
    mostraba ComfyUI. Lo usan las puertas de la prueba de humo y de las medidas. `ignorar`: los cerrojos que tiene el
    propio llamador (la migración de runtimes prueba sus motores con sus cerrojos tomados; «migracion» es el suyo).

    `solo_trabajo=True`: solo delata trabajo en curso (generación, migración), omite los servicios de voz y Haru:
    un servicio vivo pero ocioso no bloquea la carga de otro modelo. El rótulo «generación con mlx-audio» se lista
    siempre que el cerrojo de mlx-audio esté tomado — aunque el servicio de voz esté activo — porque puede ser un
    generación real; esa generación se lista además del «servicio de voz»."""
    from . import haru_servicio, migracion, voz_servicio
    try:
        voz_activo = voz_servicio.estado().get("estado") == "activo"
    except Exception:   # noqa: BLE001 — si no se puede saber, se da por ocupado (falla cerrado)
        voz_activo = True
        res_voz_ilegible = "servicio de voz (estado ilegible)"
    else:
        res_voz_ilegible = None
    res = [f"generación con {m}" for m in MOTORES if m not in ignorar and m not in SIN_PESOS and motor_ocupado(m)]
    if "migracion" not in ignorar and migracion.en_curso():
        res.append("migración de runtimes en curso")
    if solo_trabajo:
        # La muralla de carga: voz/Haru ociosos no bloquean; solo generación y migración.
        return res
    if voz_activo:
        res.append(res_voz_ilegible or "servicio de voz")
    for nombre, servicio in (("conversación con Haru", haru_servicio),):
        try:
            if servicio.estado().get("estado") == "activo":
                res.append(nombre)
        except Exception:   # noqa: BLE001 — si no se puede saber, se da por ocupado (falla cerrado)
            res.append(f"{nombre} (estado ilegible)")
    return res


# ── Necesidad de memoria de generación: por familia, calibrada con lo medido ──────────────── La guardia y capacidad
# comparan `necesidad_bytes` con la memoria libre, así que la magnitud que importa es la SUBIDA de memoria cableada,
# no la suma de los pesos: en MPS ComfyUI carga por etapas y libera entre ellas. Con MiniMax H3 y su codificador de
# 32B (49,7 GiB de pesos) el sistema subió 24,8 GiB; con FLUX 3 Klein (10,2 GiB) subió 16,1. Una regla única de
# pesos×1,6+4 fallaba en las dos direcciones: sobraba 3-4× en imagen y faltaba un 38 % en Wan 5B.
#
# Criterio, por familia y solo para ComfyUI (MPS):
#     necesidad = factor_pesos × pesos_en_mps + trabajo_por_mpx × megapíxeles(× fotogramas) + LoRA
# `pesos_en_mps` cuenta cada peso una vez y dobla los fp8 (en MPS ComfyUI no puede usarlos y los carga en bf16).
# `factor_pesos` y `trabajo_por_mpx` se resuelven con el punto medido de cada familia (ancla) y están anotados con su
# procedencia. Megapíxel = 10⁶ píxeles; en vídeo, píxeles × fotogramas. Las familias sin medida usan el peor caso
# medido: todos los pesos residentes y el trabajo del mayor medido — nunca se quedan por debajo de lo observado.
FAMILIAS_MEMORIA = (
    {"clave": "sd15", "tipo": "imagen", "familias": ("sd15",),
     "nombres": r"dreamshaper|sd15|sd 1\.5|sd-1\.5", "ancla": (512, 512, None),
     "base_gib": 8.0, "factor": 1.0, "trabajo_mpx": 8.0, "subida_gib": 10.79,
     "fuente": "Medida propia: DreamShaper 8 con add_detail, animeoutlineV4_16 y "
               "monet_style_lora, 512×512, 25 pasos; la memoria libre bajó 10,79 GB (72,355→61,565). "
               "Se reserva base 8 GB (runtime, VAE y buffers), pesos ×1,0 y 8 GB por megapíxel de activaciones; "
               "para el caso medido da 12,2 GB, un 13 % por encima de lo observado."},
    {"clave": "h3-imagen", "tipo": "imagen", "familias": ("h3",), "nombres": r"minimax_h3_",
     "ancla": (1024, 1024, None), "factor": 0.3727, "trabajo_mpx": 6.0, "subida_gib": 24.8,
     "fuente": "Medida propia: 1024×1024, 30 pasos; 24,8 GB de subida con 49,66 GB de "
               "pesos en MPS (la regla anterior pedía 83,5)"},
    {"clave": "flux1-fp8", "tipo": "imagen", "familias": (), "nombres": r"flux1-(?:krea-dev|dev)[-_].*fp8",
     "ancla": (1024, 1024, None), "factor": 0.2956, "trabajo_mpx": 6.0, "subida_gib": 15.7,
     "fuente": "Medida propia: FLUX.1 Krea dev fp8, 1024×1024, 20 pasos; 15,7 GB de "
               "subida con 31,83 GB de pesos en MPS (la regla anterior pedía 54,9)"},
    {"clave": "flux3-int8", "tipo": "imagen", "familias": ("flux3",), "nombres": r"flux3-image-klein",
     "ancla": (1024, 1024, None), "factor": 0.9572, "trabajo_mpx": 6.0, "subida_gib": 16.1,
     "fuente": "Medida propia: FLUX 3 Image Klein int8, 1024×1024, 50 pasos; 16,1 GB de "
               "subida con 10,25 GB de pesos en MPS (la regla anterior pedía 20,4)"},
    {"clave": "wan-5b", "tipo": "video", "familias": ("wan22_5b",), "nombres": r"wan2\.2_ti2v_5b",
     "ancla": (1280, 704, 49), "factor": 1.15, "trabajo_mpx": 0.6534, "subida_gib": 55.5,
     "fuente": "Medida propia: Wan 2.2 TI2V-5B, 49 fotogramas 1280×704; 55,5 GB de subida "
               "con 23,17 GB de pesos en MPS (la regla anterior pedía 40,1: faltaba un 38 %). Confirmación 2026-11-27 "
               "10:02, trabajo 714547ab: 54,8 GB de subida, pico 61,0 GB, 20 pasos y 381,9 s; se conserva 55,5 GB "
               "como máximo medido para esta familia."},
    {"clave": "wan-14b", "tipo": "video", "familias": ("wan22_t2v", "wan22_t2v_alto", "wan22_t2v_bajo",
                                                       "wan22_i2v", "wan22_i2v_alto", "wan22_i2v_bajo"),
     "nombres": r"wan2\.2_.*14b", "ancla": (640, 640, 81), "factor": 1.15, "trabajo_mpx": 0.6771,
     "subida_gib": 98.4,
     "fuente": "Medida propia: Wan 2.2 A14B (dos modelos), 81 fotogramas 640×640; pico de "
               "98,4 GB con 4,0 GB antes ⇒ 94,4 de subida (el caso se canceló en el paso 5/10, sin el VAE); el "
               "ancla toma el pico porque el VAE aún no había corrido; pesos 66,03 GB en MPS (antes 104,9)"},
    {"clave": "h3-video", "tipo": "video", "familias": (), "nombres": r"minimax_h3_",
     "ancla": (832, 480, 124), "factor": 1.15, "trabajo_mpx": 0.53, "subida_gib": 84.0,
     "fuente": "Medida propia (H3 int8 en MPS, h3-t2v/i2v por defecto): la memoria libre bajó 79-84 GB con DiT, "
               "codificador, VAE de vídeo y de audio (50,22 GB de pesos en MPS); se toma el extremo alto"},
)
SIN_MEDIR_COMFYUI = {"imagen": (1.0, 6.0), "video": (1.15, 0.68)}


def _familia_memoria(receta: dict) -> dict | None:
    """Familia de memoria de una receta de imagen o vídeo de ComfyUI; el criterio conservador si no hay medida.
    None para los demás motores y tipos, que conservan su fórmula. Se reconoce por la familia del modelo y, si no
    viene (recetas a mano), por los nombres de archivo de los pesos medidos."""
    tipo = receta.get("tipo")
    if tipo not in ("imagen", "video"):
        return None
    motor = receta.get("motor_id")
    if motor not in (None, "comfyui"):
        return None
    principal = receta.get("modelo") or {}
    familia = principal.get("familia")
    nombres = " ".join(os.path.basename(str(x.get("id") or ""))
                       for x in (principal, *(receta.get("componentes") or {}).values())).lower()
    for f in FAMILIAS_MEMORIA:
        if f["tipo"] != tipo:
            continue
        if motor == "comfyui" and familia and familia in f["familias"]:
            return f
        if re.search(f["nombres"], nombres):
            return f
    if motor == "comfyui":
        factor, trabajo = SIN_MEDIR_COMFYUI[tipo]
        return {"clave": f"sin-medir-{tipo}", "tipo": tipo, "factor": factor, "trabajo_mpx": trabajo,
                "ancla": (1024, 1024, None) if tipo == "imagen" else (640, 640, 81), "subida_gib": None,
                "fuente": "familia sin medida: todos los pesos residentes y el trabajo del mayor medido"}
    return None


def _geometria_de_la_receta(receta: dict, ancla: tuple) -> tuple[int, int, int]:
    """(ancho, alto, fotogramas) pedidos; lo que falte, el ancla medida (así una receta sin parámetros vale lo
    medido, como la de `memoria.reservas_generacion`)."""
    p = receta.get("parametros") or {}

    def num(valor, defecto):
        return int(valor) if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0 else defecto
    fotogramas = num(p.get("fotogramas"), ancla[2] or 1) if ancla[2] else 1
    mpx = p.get("megapixeles")
    if isinstance(mpx, float) and mpx > 0:   # edición: la imagen de referencia ocupa tanto como la que se genera
        return int(mpx * 2 ** 21), 1, fotogramas
    return num(p.get("ancho"), ancla[0]), num(p.get("alto"), ancla[1]), fotogramas


def _bytes_en_mps(item: dict | None, motor_id: str | None = None) -> int:
    """Bytes que ocupa un peso en MPS. En MPS ComfyUI no puede trabajar en fp8 (`supports_cast` da falso) y carga
    esos pesos en fp16/bf16, el doble que el archivo (Wan 2.2 A14B, FLUX.1 Krea dev, umt5). Los motores MLX
    (mflux, mlx-audio) sí usan su cuantización: ahí el archivo es lo que ocupa. Es la misma cifra que publica
    `bytes_mps` en el inventario, para que la app sume la receta sin repetir la regla."""
    b = int((item or {}).get("bytes") or 0)
    dobla = motor_id in (None, "comfyui")
    nombre = str((item or {}).get("id") or (item or {}).get("archivo") or "").lower()
    return b * 2 if dobla and re.search(r"fp8|e4m3|e5m2", os.path.basename(nombre)) else b


def necesidad_bytes(receta: dict) -> int:
    """Memoria que pide una generación, en bytes. Por familia y calibrada con lo medido en `componentes` (ver
    FAMILIAS_MEMORIA) para imagen y vídeo de ComfyUI; el resto de tipos y motores conserva su fórmula (IDOL, voz,
    música, MFLUX)."""
    gib = 1024 ** 3

    motor_receta = receta.get("motor_id")
    modelo = _bytes_en_mps(receta.get("modelo"), motor_receta)
    comp = {k: _bytes_en_mps(v, motor_receta) for k, v in (receta.get("componentes") or {}).items()}
    loras = sum(int(l.get("bytes") or 0) for l in receta.get("loras") or [])
    if motor_receta in SIN_PESOS:   # la memoria es la del modelo que escribe, y la vigila quien lo enciende
        return gib // 2
    if receta.get("tipo") == "3d" and motor_receta == "comfyui":
        # IDOL por ComfyUI: carga por fases (fondo, imagen, muestreo y decodificador), así que sus pesos cuentan ×1,5 y
        # el decodificador crece con los gaussianos. Sin medir aún: su autor lo da por bueno en un Mac de 24 GB con 262 144.
        g = int((receta.get("parametros") or {}).get("gaussianos") or 262144)
        return int((modelo + sum(comp.values())) * 1.5 + 6 * gib + 4 * gib * g / 262144)
    if receta.get("tipo") == "3d" and motor_receta == "trellis-silicon":
        # Pico de proceso que publica su port en un M5 de 32 GB: 18,5 GB con el pipeline 512 y 20,9 con el 1024. Sin medir
        # en Brida: se deja margen.
        return (24 if (receta.get("parametros") or {}).get("pipeline") == "1024" else 20) * gib
    if receta.get("tipo") == "3d":
        # IDOL en MPS (modo eager): medido con 65 536 gaussianos y 10 pasos, 39,2 GiB de memoria del driver de Metal y
        # 30,1 GiB menos de memoria libre (su README da 24 GB con 262 144 en un M4 Air, pero aquí el asignador de MPS
        # retiene más). Hasta medir más puntos: 36 GiB + 16 GiB × gaussianos / 262 144.
        g = int((receta.get("parametros") or {}).get("gaussianos") or 262144)
        return int(36 * gib + 16 * gib * g / 262144)
    if receta.get("tipo") == "audio_voz" and receta.get("motor_id") == "seed-vc":
        # Antes de convertir se transcribe la fuente con el STT instalado (Voxtral), que pesa más que Seed-VC: medido,
        # 14,6 GiB menos de memoria libre en la conversión. Se reserva lo del STT (como un trabajo de STT) o, si es
        # menos, los 6 GiB de Seed-VC (pesos fijos de ~1,9 GiB con torch).
        from .generar_recursos import _stt_disponible
        stt = _stt_disponible()
        return max(6 * gib, int(int((stt or {}).get("bytes") or 0) * 1.5 + 2 * gib))
    if receta.get("tipo") == "audio_voz":   # modelos pequeños (82 M a 4 B): pesos ×1,5 + 2 GiB de trabajo
        return int(modelo * 1.5 + 2 * gib)
    if receta.get("tipo") == "musica" and receta.get("motor_id") == "comfyui":
        # YuE2 y ACE-Step 1.5 por ComfyUI: los int8_convrot se desempaquetan en MPS como MiniMax H3 (pico real ×1,5
        # medido), así que se reserva lo mismo, con SheetSage2 (covers) incluido, hasta medir su pico real.
        return int((modelo + sum(comp.values())) * 1.5 + 4 * gib)
    if receta.get("tipo") == "audio" and receta.get("motor_id") == "comfyui":
        # Stable Audio 3 por ComfyUI: mismo checkpoint y codificador T5Gemma que los SFX; se reserva como la música de
        # ComfyUI, con el pico ×1,5, hasta medir el pico real de esta familia.
        return int((modelo + sum(comp.values())) * 1.5 + 4 * gib)
    if receta.get("tipo") == "musica" and receta.get("motor_id") == "magenta-rt":
        # Magenta RealTime 3 (mrt3_base 2.3B) + MusicCoCa + SpectroStream sobre MLX. Sin medida aún (la medición real
        # queda pendiente): estimación conservadora desde los bytes de la lista cerrada, ×1,5 + 4 GiB.
        pesos = sum(int(a.get("bytes") or 0)
                    for b in (motores.registro().get("magenta-rt", {}).get("pesos") or [])
                    for a in b.get("archivos") or [])
        return int(pesos * 1.5 + 4 * gib)
    if receta.get("tipo") == "musica":      # MiniMax Music 3: pesos ×1,3 + 4 GiB (AR, flujo y vocoder estéreo)
        return int(modelo * 1.3 + 4 * gib)
    familia = _familia_memoria(receta)
    if familia:
        ancho, alto, fotogramas = _geometria_de_la_receta(receta, familia["ancla"])
        mpx = ancho * alto * fotogramas / 1_000_000
        base = int(familia.get("base_gib", 0) * gib)
        return int(base + familia["factor"] * (modelo + sum(comp.values()))
                   + familia["trabajo_mpx"] * mpx * gib + loras)
    if receta.get("tipo") == "video":
        # Sin familia conocida (receta a mano, motor sin medida): se cuenta modelo, codificador y modelo de ruido bajo a
        # la vez, ×1,5, más los VAE, las LoRA y 6 GiB de latentes. Es la regla conservadora que ya había.
        pesados = modelo + comp.get("modelo_bajo", 0) + comp.get("codificador", 0)
        resto = sum(v for k, v in comp.items() if k not in ("codificador", "modelo_bajo"))
        return int(pesados * 1.5 + resto + loras + 6 * gib)
    trabajo = 4.0
    if motor_receta == "mflux":   # lo que no son pesos crece con los píxeles; 4 GiB son los de 1024 × 1024
        ancho, alto, _ = _geometria_de_la_receta(receta, (1024, 1024, None))
        trabajo *= min(1.0, ancho * alto / 1024 ** 2)
    return int((modelo + sum(comp.values()) + loras) * 1.6 + trabajo * gib)


def memoria_suficiente(necesita_bytes: int) -> tuple[bool, str]:
    """Sitio sin apagar a nadie: presión normal y memoria que macOS puede entregar de verdad (vm_stat, no solo el
    techo cableado) para `necesita_bytes` (ver `necesidad_bytes`) más el margen de sistema y lo que aún pueden crecer
    los chats cargados. Nunca libera memoria de otro modelo; sin medida fiable, no genera."""
    necesita = necesita_bytes / 1024 ** 3
    presion = procesos.presion_memoria()
    if presion not in (None, 1):
        return False, f"presión de memoria {presion}"
    try:
        from . import memoria
        estado = memoria.disponible_para_generar()
    except Exception:   # noqa: BLE001 — sin lectura en vivo no se adivina la memoria
        return False, "no se puede medir la memoria disponible; no se genera por seguridad"
    if estado.get("prefill_largo"):
        return False, f"«{estado['prefill_largo']}» está leyendo un prompt largo: se espera a que termine"
    if estado.get("disponible_gib") is None:
        return False, "no se puede medir la memoria disponible; no se genera por seguridad"
    libre = estado.get("libre_gib")
    if libre is None:
        return False, "no se puede medir la memoria del sistema; no se genera por seguridad"
    if libre < necesita:
        return False, memoria.mensaje_falta_memoria(estado, necesita)
    return True, ""


def memoria_para_hablar(necesita_bytes: int) -> tuple[bool, str]:
    """Como `memoria_suficiente`, para una conversación de viva voz: ocupa poco, dura minutos y se apaga sola. De lo que podrían
    crecer los chats se le guarda la mitad; con toda la reserva, dos modelos de contexto largo la impedían con 38 GB libres."""
    cabe, motivo = memoria_suficiente(necesita_bytes)
    if cabe or procesos.presion_memoria() not in (None, 1):
        return cabe, motivo
    from . import memoria
    estado = memoria.disponible_para_generar()
    libre = estado.get("libre_gib")
    if libre is None or estado.get("prefill_largo"):
        return False, motivo
    libre += float(estado.get("reserva_chats_gib") or 0) / 2
    necesita = necesita_bytes / 1024 ** 3
    if libre >= necesita:
        return True, ""
    mayor = max(estado.get("chats") or [], key=lambda c: c.get("ocupa_gib") or 0, default=None)
    clave = "voz_sin_memoria_apaga" if mayor else "voz_sin_memoria"
    return False, idioma.texto(clave, hace_falta=cantidades.memoria(necesita), queda=cantidades.memoria(max(libre, 0)),
                               nombre=(mayor or {}).get("nombre") or (mayor or {}).get("id") or "")


def _que_apagar(estado: dict, bytes_modelo: int) -> list[str]:
    """Los modelos que hay que apagar para que quepa una creación, con el mismo criterio que al encender otro modelo. Al apagar uno
    queda libre lo que ocupa y lo que se le guardaba para crecer."""
    from . import memoria
    if estado.get("libre_gib") is None:
        return []
    libera = {c["id"]: (c.get("ocupa_gib") or 0) + (c.get("crecimiento_gib") or 0) for c in estado.get("chats") or []}
    return memoria.que_apagar("", libera, memoria.liberan(libera, bytes_modelo / 1024 ** 3 - estado["libre_gib"]))


def _espera_cola(bytes_modelo: int, motivo: str, desde: float, causa: str) -> dict:
    """Lo que la app muestra mientras una generación espera: a qué (`memoria` o `motor`), quién ocupa la memoria, cuánto
    y desde cuándo.
    Si no se puede leer la memoria, la espera se muestra igual, sin el detalle."""
    from . import memoria
    try:
        estado = memoria.disponible_para_generar()
    except Exception:  # noqa: BLE001 — sin lectura de memoria no se adivina el detalle
        estado = {}
    return {"desde": desde, "causa": causa, "motivo": motivo, "necesita_gib": round(bytes_modelo / 1024 ** 3, 1),
            "libre_gib": estado.get("libre_gib"),
            "apagar": _que_apagar(estado, bytes_modelo) if causa == "memoria" else [],
            "ocupantes": [{"id": c.get("id"), "nombre": c.get("nombre"), "ocupa_gib": c.get("ocupa_gib"),
                           "crecimiento_gib": c.get("crecimiento_gib")} for c in estado.get("chats") or []]}


def _hacer_sitio(trabajo: _Trabajo, bytes_modelo: int) -> tuple[bool, str | None]:
    """Apaga los modelos que la persona ha aceptado apagar para esta creación, cuando ninguno contesta. Si hiciera falta otro más,
    no apaga ninguno: se le vuelve a preguntar. Devuelve si ha apagado alguno y a qué se espera."""
    from . import carga, memoria
    aceptados = {o["id"]: o["nombre"] for o in ((trabajo.tm.leer(trabajo.jid) or {}).get("meta") or {}).get("hacer_sitio") or []}
    if not aceptados:
        return False, None
    apagar = _que_apagar(memoria.disponible_para_generar(), bytes_modelo)
    if not apagar or not set(apagar) <= set(aceptados):
        return False, None
    if ocupado := next((i for i in apagar if carga.contestando(i)), None):
        return False, idioma.texto("carga_esperando", nombre=aceptados[ocupado])
    for ident in apagar:
        nombre, usuarios = aceptados[ident], carga._activo(ident).get("usuarios")
        trabajo.publicar(paso=idioma.texto("generar_apagando", nombre=nombre))
        if error := carga.apagar_acordado(ident).get("error"):
            return False, str(error.get("mensaje") or "")
        trabajo.apagados.append({"id": ident, "nombre": nombre, "usuarios": usuarios or []})
    return True, None


@contextlib.contextmanager
def _turno(trabajo: _Trabajo, motor: str, bytes_modelo: int, *, espera=ESPERA_MAX_S, memoria=None, dormir=time.sleep):
    """Cola de uno por motor y memoria libre, hasta `espera` segundos. Cede None si no llegó (aplazado). No apaga a nadie, salvo a
    quien la persona haya dicho (`generar sitio`)."""
    # Sin pesos propios no se espera memoria: la ocupa el modelo que escribe, y contaría en contra de sí mismo hasta proponer
    # que se apague. Si está apagado, la mira quien lo enciende.
    hay_sitio = memoria or ((lambda _: (True, "")) if motor in SIN_PESOS else memoria_suficiente)
    ruta = _cerrojo_motor(motor)
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    limite = time.monotonic() + espera
    motivo = "otra generación usa el motor"
    tengo, causa, desde = False, None, 0.0
    try:
        while True:
            trabajo.comprobar()
            if not tengo:
                cerrojo = util.cerrojo(ruta, no_bloqueante=True,
                                       plazo_s=min(0.05, max(0.0, limite - time.monotonic())))
                cerrojo.__enter__()
                tengo = cerrojo.adquirido
                if not tengo:
                    motivo = "otra generación usa el motor"
            if tengo:
                ok, motivo = hay_sitio(bytes_modelo)
                if ok:
                    break
                hecho, a_que = _hacer_sitio(trabajo, bytes_modelo)
                if hecho:   # se mide otra vez antes de darse por vencido
                    dormir(1)
                    ok, motivo = hay_sitio(bytes_modelo)
                    if ok:
                        break
                motivo = a_que or motivo
            if time.monotonic() >= limite:
                yield None
                return
            nueva = "memoria" if tengo else "motor"
            if nueva != causa:   # cada espera se cuenta desde que empezó, no desde la anterior
                causa, desde = nueva, time.time()
            trabajo.publicar(fase="esperando", paso=f"esperando memoria o motor libre ({motivo})",
                             espera=_espera_cola(bytes_modelo, motivo, desde, causa))
            dormir(3)
        if trabajo.meta.get("espera"):
            trabajo.publicar(espera=None)
        yield motivo
    finally:
        if tengo:
            cerrojo.__exit__(None, None, None)
