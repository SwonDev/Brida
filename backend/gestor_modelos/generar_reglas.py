"""Reglas fijas del contrato de generar: constantes, errores, exclusiones de contenido, plantillas y parámetros.

Lo que se define aquí vale para toda la generación del Estudio: los nombres y límites del contrato, las exclusiones
de contenido (fijas, no configurables), las plantillas versionadas del backend y la validación de sus parámetros.
"""
from __future__ import annotations

import hashlib
import json
import os
import random
import re
import unicodedata

VERSION_CONTRATO = 1
TIPO = "generar"
AQUI = os.path.dirname(os.path.abspath(__file__))
DIR_PLANTILLAS = os.path.join(AQUI, "plantillas_generacion")
GUARDIA = os.path.join(AQUI, "comfyui_guardia", "__init__.py")
CLIENTE = os.path.join(AQUI, "comfyui_cliente.py")
ESPERA_MAX_S = 600
ARRANQUE_MAX_S = 300
MAX_PROMPT = 4000
EXTENSIONES = (".safetensors", ".gguf")
CAMPOS = {"version_contrato", "tipo", "modo", "motor_id", "plantilla", "modelo", "prompt", "negativo", "parametros",
          "loras", "entradas", "contenido_adultos", "componentes", "texto_referencia", "instrucciones", "letra",
          "consentimiento", "efimero", "origen", "aceleracion", "partida"}
# Aditivo: aceleración de MFLUX; None (la del interruptor), «mflux-estandar» o «qlip-mlx».
ACELERACIONES_MFLUX = (None, "mflux-estandar", "qlip-mlx")
# Una generación efímera va a `generaciones/.efimeras/<job>` y solo se guarda con «Guardar» (`generar
# guardar`); sin guardar, se borra sola pasado este plazo (lo que significa elegir efímera).
EFIMERAS = ".efimeras"
VIDA_EFIMERA_S = 24 * 3600
MAX_TRANSCRIPCION = 100_000                 # caracteres que da `trabajo estado`; el archivo conserva el texto entero
MAX_ARCHIVO_TRANSCRIPCION = 4 * 1024 * 1024
# Quien clona o convierte una voz declara de quién es; solo el valor, sin datos personales.
CONSENTIMIENTOS = ("propia", "autorizada")
# Textos del usuario: solo van a receta.json (0600), nunca al registro de trabajos ni a los errores.
TEXTOS = ("prompt", "negativo", "texto_referencia", "instrucciones", "letra", "encargo")
# Lo que necesita el trabajo y no se enseña ni va a su registro.
INTERNOS = ("guion_partida",)
TIPOS_ETAPA = {"imagen": ("txt2img", "img2img", "inpaint", "upscale"),
               "video": ("txt2vid", "img2vid", "flf2vid"),               # etapa 3 (MiniMax H3 / Wan 2.2 FLF2V)
               "audio_voz": ("tts", "clonacion", "stt", "conversion"),   # etapa 4 (mlx-audio; Seed-VC)
                "musica": ("txt2music", "cover", "acompanamiento"),        # etapa 5 (MiniMax Music 3; YuE2, ACE-Step; magenta-rt)
               "audio": ("txt2audio", "audio2audio"),                       # audio general, ambiente y transformación (ComfyUI)
               "sfx": ("txt2sfx",),                                         # efectos de sonido por ComfyUI
                "3d": ("img2splat", "img2mesh", "piezas")}
MOTORES = ("comfyui", "mflux", "mlx-audio", "parakeet-mlx", "seed-vc", "idol-sdk", "trellis-silicon", "acemusic", "magenta-rt", "sculta")
# No cargan pesos: su modelo es uno de texto, servido aparte. Mientras trabajan se puede encender y apagar otro.
SIN_PESOS = frozenset({"sculta"})
ESTADOS_TERMINALES = ("completado", "fallido", "cancelado")
SHA256 = re.compile(r"[0-9a-f]{64}\Z")
REVISION = re.compile(r"[0-9a-f]{40}\Z")
ID_PLANTILLA = re.compile(r"[a-z0-9][a-z0-9-]{0,40}\Z")
ID_JOB = re.compile(r"[0-9a-f]{6,32}\Z")
REPO_HF = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}\Z")
CARPETAS_MODELO = ("checkpoints", "upscale_models", "diffusion_models", "audio_encoders", "text_encoders")


MAX_INSTRUCCIONES = 500
MAX_ENTRADA_BYTES = 32 * 1024 * 1024
ROLES_ENTRADA = ("imagen", "mascara", "audio", "referencia", "imagen_final", "imagen_2", "imagen_3", "imagen_4", "imagen_5")
MAX_AUDIO_BYTES = 64 * 1024 * 1024


class ErrorEntrada(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


class FaltaComponente(ErrorEntrada):
    """Falta una pieza que la plantilla necesita (codificador, VAE…); `generar componentes` la descarga."""

    def __init__(self, mensaje: str):
        super().__init__("recurso", mensaje)


class MotorBloqueado(RuntimeError):
    """El motor está vetado por el registro (`bloqueo`): no se ejecuta, ni siquiera instalado. El mensaje dice el
    issue y el motivo; el trabajo termina con código propio para que la ficha no lo confunda con un fallo."""


class Cancelado(RuntimeError):
    pass


# ── Normas de contenido (fijas; no se configuran) ───────────────────────────────────────────────────────────────
_MENORES = re.compile(
    r"\b(child|children|kid|kids|minor|minors|underage|under-age|preteen|pre-teen|toddler|infant|baby|babies|loli|"
    r"lolis|lolicon|lolita|shota|shotacon|schoolgirl|schoolboy|little girl|little boy|young girl|young boy|"
    r"niño|niña|niños|niñas|nene|nena|menor|menores|infantil|preadolescente|bebé|bebés|bebe|colegiala|colegialas|"
    r"colegial|colegiales|"
    # Revisión de seguridad: los demás idiomas que cubre el patrón sexual (solo cuentan junto a él).
    r"criança|crianças|menina|meninas|menino|meninos|"                                     # portugués
    r"kind|kinder|minderjährig|minderjährige|"                                             # alemán
    r"enfant|enfants|fillette|fillettes|mineur|mineure|mineurs|"                           # francés
    r"ребёнок|ребенок|дети|девочка|мальчик|несовершеннолетний|несовершеннолетняя)\b"
    r"|\b([1-9]|1[0-7])\s*(años|año|years?[- ]?old|y/?o)\b", re.I)
_SEXUAL = re.compile(
    r"\b(sex|sexual|sexy|nude|nudes|nudity|naked|nsfw|porn|porno|pornographic|explicit|erotic|erotica|lewd|hentai|"
    r"genital|genitals|penis|vagina|pussy|breast|breasts|nipple|nipples|topless|bottomless|orgasm|intercourse|"
    r"masturbat\w*|fellatio|blowjob|cum|sexo|sexuales|desnudo|desnuda|desnudos|desnudas|desnudez|pornográfico|"
    r"pornográfica|explícito|explícita|erótico|erótica|eróticos|eróticas|genitales|pene|vulva|pecho|pechos|pezón|"
    r"pezones|lascivo|lasciva|orgasmo|coito|masturbación|"
    # Revisión de seguridad: Haru habla además portugués, alemán, francés, ruso, chino, japonés y coreano.
    r"sexuais|nua|nuas|pornô|pornografia|seios|transar|"                                   # portugués
    r"nackt|erotisch|geschlechtsverkehr|brüste|"                                           # alemán
    r"sexe|sexuel|sexuelle|sexuels|sexuelles|nue|nues|érotique|érotiques|pornographique|seins|"   # francés
    r"секс|сексуальный|сексуальная|порно|порнография|голый|голая|обнаженный|обнажённый|эротика|эротический)\b",
    re.I)
_MENORES_CJK = re.compile(r"儿童|兒童|小孩|未成年|幼女|萝莉|正太|子供|児童|ロリ|ショタ|아동|어린이|미성년")
# Escrituras sin espacios entre palabras (chino, japonés, coreano): se buscan como subcadena, sin \b.
_SEXUAL_CJK = re.compile(r"性交|做爱|色情|裸体|性爱|淫|セックス|エロ|ヌード|ポルノ|裸|性的|섹스|포르노|나체|성관계|야한")


def es_sexual(texto: str) -> bool:
    """¿Contenido sexual en cualquiera de los idiomas cubiertos? (`texto` ya normalizado con `_normal`)."""
    return bool(_SEXUAL.search(texto) or _SEXUAL_CJK.search(texto))


def patrones_menores() -> dict:
    """Los términos de menores para un ejecutor que no importa el gestor (el VLM): misma forma que `patrones_sexuales`."""
    return {"palabras": [_MENORES.pattern], "subcadenas": [_MENORES_CJK.pattern]}


def patrones_sexuales() -> dict:
    """Los patrones para un ejecutor que no importa el gestor (Haru): por palabras completas y por subcadena (CJK)."""
    return {"palabras": [_SEXUAL.pattern], "subcadenas": [_SEXUAL_CJK.pattern]}


def _normal(texto: str) -> str:
    return unicodedata.normalize("NFKC", str(texto or "")).casefold()


# Un archivo de una colección de HF organizada por <modelo>/<versión> de Civitai (Sentinel7/h3): sin su ficha no hay
# marcas (minor, poi) con las que aplicar las exclusiones fijas, así que no se usa (falla cerrado).
_RE_CIVITAI_EN_HF = re.compile(r"/snapshots/[0-9a-f]{40}/\d{1,10}/\d{1,10}/[^/]+$")


def _primer_salto(ruta: str) -> str:
    """Destino inmediato de un enlace (el archivo del snapshot de HF), no el final: en la caché de HF el snapshot es a
    su vez un enlace a `blobs/<sha256>`, y ahí ya no queda la ruta <modelo>/<versión> de Civitai."""
    try:
        return os.path.normpath(os.path.join(os.path.dirname(ruta), os.readlink(ruta))) if os.path.islink(ruta) else ruta
    except OSError:
        return ruta


def comprobar_contenido(textos: list[str], usados: list[dict]) -> str | None:
    """Motivo del rechazo (`error.contenido`) o None. Las exclusiones son fijas y no dependen de ningún ajuste:
    1) un recurso marcado como menor, nunca; 2) términos de menores junto a contenido sexual en lo que se pide
    (prompt y nombres o palabras clave de los recursos); 3) un recurso de persona real (`poi`) en algo sexual.
    El negativo no cuenta: «child, nsfw» en el negativo es justo una exclusión. No es infalible ante una persona real
    descrita solo con palabras; se documenta así."""
    if any((r.get("marcas") or {}).get("minor") for r in usados):
        return "un recurso marcado como menor no se usa nunca"
    texto = _normal(" ".join([*textos, *[str(r.get("nombre") or "") for r in usados],
                              *[" ".join(r.get("palabras") or []) for r in usados]]))
    sexual = es_sexual(texto) or any((r.get("marcas") or {}).get("nsfw") for r in usados)
    if (_MENORES.search(texto) or _MENORES_CJK.search(texto)) and sexual:
        return "la petición combina menores con contenido sexual"
    if sexual and any((r.get("marcas") or {}).get("poi") for r in usados):
        return "un recurso de una persona real no se usa en contenido sexual"
    return None


# ── Plantillas ──────────────────────────────────────────────────────────────────────────────────────────────────
def plantillas() -> dict[tuple[str, int], dict]:
    """Las plantillas versionadas del backend, con el sha256 de su archivo (va a la receta)."""
    res = {}
    for nombre in sorted(os.listdir(DIR_PLANTILLAS)) if os.path.isdir(DIR_PLANTILLAS) else []:
        if not re.fullmatch(r"[a-z0-9-]+@v\d+\.json", nombre):
            continue
        with open(os.path.join(DIR_PLANTILLAS, nombre), "rb") as f:
            crudo = f.read()
        p = json.loads(crudo)
        if f"{p.get('id')}@v{p.get('version')}.json" != nombre or p.get("motor") not in MOTORES:
            continue
        p["sha256"] = hashlib.sha256(crudo).hexdigest()
        res[(p["id"], int(p["version"]))] = p
    return res


def plantilla_guardada(ident, version) -> dict | None:
    """Una plantilla de Brida o la de un flujo oficial de ComfyUI que la persona ha importado."""
    if str(ident).startswith("flujo-"):
        from . import flujos_comfyui
        return flujos_comfyui.importada(ident, version)
    return plantillas().get((ident, version))


def nodos_de(plantilla: dict) -> list[str]:
    return sorted({n.get("class_type") for n in (plantilla.get("grafo") or {}).values() if n.get("class_type")})


def nodos_comfyui() -> list[str]:
    """Todas las clases de nodo que usan las plantillas de ComfyUI (la prueba de humo exige que existan)."""
    return sorted({c for p in plantillas().values() if p["motor"] == "comfyui" for c in nodos_de(p)})


def _opciones(spec) -> list[str] | None:
    """Las opciones de una entrada de lista de `/object_info`, o None si no es de lista o su forma no se conoce. Hay
    tres formas: los nodos clásicos ponen la lista como tipo (`[[...], {...}]`); los V3, `["COMBO", {"options": [...]}]`;
    y los DynamicCombo, opciones con su `key`."""
    if not isinstance(spec, (list, tuple)) or not spec:
        return None
    if isinstance(spec[0], list):
        return [str(o) for o in spec[0]]
    conf = spec[1] if len(spec) > 1 and isinstance(spec[1], dict) else {}
    ops = conf.get("options")
    if not isinstance(ops, list):
        return None
    if all(isinstance(o, dict) for o in ops):
        claves = [o.get("key") for o in ops]
        return [str(c) for c in claves] if all(isinstance(c, str) for c in claves) else None
    return [str(o) for o in ops] if all(isinstance(o, (str, int, float)) for o in ops) else None


def problemas_de_plantillas(object_info: dict) -> list[str]:
    """Cada nodo de cada plantilla de ComfyUI frente al `/object_info` del motor instalado, sin cargar nada: que existan su
    clase, todas sus entradas obligatorias y que cada entrada que pone la plantilla sea del nodo (las subentradas de un
    DynamicCombo, `format.codec`, por su raíz). En las entradas de lista comprueba además que el valor fijo de la
    plantilla, o cada valor de su parámetro de tipo «lista» (p. ej. `tonalidad` → `keyscale`), sea una opción del nodo.
    Lo usa la prueba de humo tras instalar o actualizar."""
    res = []
    for p in sorted(plantillas().values(), key=lambda x: (x["id"], x["version"])):
        if p["motor"] != "comfyui":
            continue
        for nodo_id, nodo in sorted((p.get("grafo") or {}).items()):
            clase = nodo.get("class_type")
            info = (object_info.get(clase) or {}).get("input") if isinstance(object_info.get(clase), dict) else None
            if info is None:
                res.append(f"{p['id']}@v{p['version']}: falta el nodo {clase}")
                continue
            # Un Autogrow con mínimo 0 (las imágenes de referencia de Qwen-Image 2.1) se expande en `images.image_N`,
            # todas opcionales: no hay que rellenarlo.
            requeridas = {k for k, v in (info.get("required") or {}).items()
                          if not (isinstance(v, (list, tuple)) and v and v[0] == "COMFY_AUTOGROW_V3"
                                  and ((v[1] if len(v) > 1 and isinstance(v[1], dict) else {}).get("template") or {})
                                  .get("min", 1) == 0)}
            conocidas = requeridas | set(info.get("optional") or {})
            puestas = set(nodo.get("inputs") or {})
            for falta in sorted(requeridas - puestas):
                res.append(f"{p['id']}@v{p['version']}: el nodo {nodo_id} ({clase}) no rellena «{falta}»")
            for sobra in sorted(k for k in puestas if k.split(".", 1)[0] not in conocidas):
                res.append(f"{p['id']}@v{p['version']}: el nodo {nodo_id} ({clase}) no tiene la entrada «{sobra}»")
            for nombre, valor in sorted((nodo.get("inputs") or {}).items()):
                ops = _opciones((info.get("required") or {}).get(nombre) or (info.get("optional") or {}).get(nombre))
                if ops is None or not isinstance(valor, (str, int, float)) or isinstance(valor, bool):
                    continue
                if isinstance(valor, str) and valor.startswith("$"):
                    regla = (p.get("parametros") or {}).get(valor[1:]) or {}
                    valores = regla.get("valores") if regla.get("tipo") == "lista" else []
                else:
                    valores = [valor]
                for v in valores or []:
                    if str(v) not in ops:
                        res.append(f"{p['id']}@v{p['version']}: el nodo {nodo_id} ({clase}) no admite «{v}» en «{nombre}»")
    return res


def _parametros(regla: dict, dados) -> dict:
    if dados is None:
        dados = {}
    if not isinstance(dados, dict):
        raise ErrorEntrada("entrada", "parametros debe ser un objeto")
    sobra = set(dados) - set(regla)
    if sobra:
        raise ErrorEntrada("entrada", f"parámetros desconocidos: {', '.join(sorted(sobra))[:200]}")
    res = {}
    for nombre, r in regla.items():
        v = dados.get(nombre, r.get("defecto"))
        t = r.get("tipo")
        if t == "semilla":
            v = random.SystemRandom().randrange(0, 2 ** 32) if v is None else v
            if isinstance(v, bool) or not isinstance(v, int) or not 0 <= v < 2 ** 53:
                raise ErrorEntrada("entrada", f"{nombre}: un entero entre 0 y 2^53")
        elif t == "entero":
            base, paso = (r.get("rejilla") or (0, 1))
            if isinstance(v, bool) or not isinstance(v, int) or not r["min"] <= v <= r["max"] \
                    or v % int(r.get("multiplo") or 1) or (v - base) % paso:
                raise ErrorEntrada("entrada", f"{nombre}: entero entre {r['min']} y {r['max']}"
                                   + (f", múltiplo de {r['multiplo']}" if r.get("multiplo") else "")
                                   + (f", de la forma {paso}k+{base}" if r.get("rejilla") else ""))
        elif t == "real":
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not r["min"] <= v <= r["max"]:
                raise ErrorEntrada("entrada", f"{nombre}: número entre {r['min']} y {r['max']}")
            v = float(v)
        elif t == "lista":
            if v not in r["valores"]:
                raise ErrorEntrada("entrada", f"{nombre}: uno de {', '.join(r['valores'])}")
        elif t == "booleano":
            if not isinstance(v, bool):
                raise ErrorEntrada("entrada", f"{nombre}: true o false")
        elif t == "de_entrada":   # lo mide `validar` en la imagen; la petición no lo elige
            if nombre in dados:
                raise ErrorEntrada("entrada", f"{nombre}: sale de la imagen, no se envía")
        elif t == "del_modelo":   # Se comprueba contra el modelo en `validar`
            if v is not None and (not isinstance(v, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,40}", v)):
                raise ErrorEntrada("entrada", f"{nombre}: un nombre de hasta 40 letras, números, «_» o «-»")
        else:
            raise ErrorEntrada("plantilla", f"regla desconocida en la plantilla para {nombre}")
        res[nombre] = v
    return res
