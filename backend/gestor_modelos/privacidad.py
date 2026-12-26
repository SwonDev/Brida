"""Privacidad de los registros de los motores (gestor v2).

Qué guardaba contenido de conversación (auditoría, en los registros y en el código de cada motor):
- MTPLX: `text_preview` (los primeros 120 caracteres de cada respuesta) en cada línea `mtplx_openai_generation`
  de su salida, que acaba en el registro del servicio o del gestor; y la generación COMPLETA de las respuestas
  cortadas en `~/.mtplx/metrics/gen/<id>.txt` (MTPLX_FLIGHT_TEXT=abnormal por omisión).
- mlx-serve: el inicio de cada prompt en líneas `  > "…"` (a veces de dos líneas), en su `--log-file` y en su
  salida.
oMLX, llama.cpp, Atomic, Ollama y megakernel no registran ni prompts ni respuestas con los flags del gestor.

Lo que hace cada pieza:
- MTPLX lo redacta en origen `privacidad_mtplx/sitecustomize.py`; mcode-servidor le pone además
  MTPLX_FLIGHT_TEXT=off (ver `entorno_backend`). La línea se sigue escribiendo: la descarga por inactividad
  usa la fecha del registro como señal de uso.
- mlx-serve corre con `--log-file off` y su salida pasa por este módulo (`--filtro`), que no termina con
  SIGTERM sino al cerrarse su entrada. mlx-serve es un binario: no hay forma de redactar dentro del proceso, y
  `--log-level warn` dejaría el registro quieto y el modelo se descargaría por inactividad en plena respuesta.
- `--limpiar` y `--comprobar`: los registros existentes, en el sitio (mismo inodo, como el recorte del
  vigilante: launchd los tiene abiertos en modo «append») y sin copias.
- Detectores compartidos de los exportadores: `sanear_texto` y `detectar_datos_privados`."""
from __future__ import annotations

import base64
import glob
import html
import json
import os
import re
import signal
import sys
import unicodedata
from urllib.parse import unquote

MARCA = "[redactado]"
_MARCA_B = MARCA.encode()

# Claves JSON con texto de la conversación. La cadena respeta los escapes; la variante «abierta» cubre una línea
# cortada a mitad de la cadena.
_CLAVES = rb'"(?:text_preview|prompt_preview)"\s*:\s*'
_JSON = re.compile(rb"(" + _CLAVES + rb')"(?:[^"\\\n]|\\.)*"')
_JSON_ABIERTO = re.compile(rb"(" + _CLAVES + rb')"(?:[^"\\\n]|\\.)*\\?$')
_SUSTITUTO = rb'\1"' + _MARCA_B + rb'"'

# mlx-serve: un prompt empieza con `  > "` y puede seguir en las líneas siguientes hasta su comilla de cierre. Las
# líneas propias de mlx-serve que lo siguen (métricas y peticiones) cierran el bloque aunque falte la comilla.
_PROMPT = re.compile(rb'^(\s*> )"')
_ESTRUCTURA = re.compile(rb'^(?:\[[a-z][a-z0-9 _.-]{0,30}\] |  [a-z][a-z0-9_-]{0,30}(?:=|: )\S|\s*(?:POST|GET|DEL|PUT|HEAD) /'
                         rb'|\s*<- |\s*> ")')
MAX_BLOQUE = 50


# --- Detectores de datos privados para textos exportables ----------------- Único juego de patrones para la segunda
# barrera: secretos y codificaciones evasivas por un lado; rutas, IP, hosts y correo por otro. Se aplican sobre el
# texto normalizado (NFKC, sin controles de formato, entidades HTML resueltas y todo espacio en blanco unificado) y
# sobre la misma cadena sin espacios, que es como se recupera un token partido por un salto de línea, un tabulador o
# un carácter invisible. Ningún cuantificador se anida; los únicos sin tope son colas que no pueden fallar una vez
# alcanzado el mínimo (el resto del token) o que van tras un tramo posesivo acotado, así que no hay retroceso: el
# coste es lineal (30 KB muy por debajo de 0,3 s). Límites de palabra. `\b` cuenta `_` como letra, y un dato pegado
# (`_hf_…`, `xpassword:`, `a_equipo.local_b`) salía en claro. Criterio: se quita el límite donde el patrón basta para
# identificar el dato y se conserva donde quitarlo censuraría palabras e identificadores corrientes («task-manager»,
# `convert_hf_to_gguf`, «peras/etc»); en tokens y claves de AWS, `_PATRONES_PEGADOS` lo salta cuando el cuerpo tiene
# forma de clave.
_INICIO = r"(?<![^\W_])"   # ni letra ni cifra delante
_ESPACIOS = re.compile(r"\s+")
# Pasada de detección sin espacios (recompone un dato partido). El que va tras un punto o cierre y antes de una
# mayúscula separa dos frases: unirlas inventaba un nombre de equipo («la sonda. Revisa el registro. Fin.»).
_RE_UNIBLE = re.compile(r" (?!(?<=[.!?] )[A-ZÁÉÍÓÚÜÑ¿¡])")
# Las marcas que deja la propia redacción no son datos: `Bearer ***` se queda como está.
_MARCA_PROPIA = r"(?:\*\*\*|<(?:credencial|url|ruta|host|correo)>)(?!\S)"
_RE_BEARER_REDACTADO = re.compile("Bearer " + _MARCA_PROPIA)
# Identificadores (`hf_transfer`, `hf_hub_download`): un token de Hugging Face es `hf_` y un tramo largo sin `_`. Una
# palabra en minúsculas es un nombre, salvo que la siga un tramo con forma de clave (token partido por un salto): ocho o
# más alfanuméricos que no sean una palabra, una sigla ni un número.
_PALABRA = r"(?:[A-Z]?[a-z]+(?:[A-Z][a-z]+){0,2}|[A-Z]+|[0-9]+)(?![A-Za-z0-9])"
_NOMBRE_HF = rf"(?:[a-z]{{2,15}}[_-]|[a-z]{{3,15}}(?![A-Za-z0-9])(?! (?!{_PALABRA})[A-Za-z0-9]{{8}}))"
_RE_NOMBRE_HF = re.compile(r"\bhf_(?=" + _NOMBRE_HF + ")")
# Banderas y recuentos (`usa_credencial: true`, `credenciales_configuradas: 2`): el nombre menciona una credencial pero
# no la guarda. Solo son triviales los valores booleanos, `null` y enteros sin comillas; cualquier cadena puede ser un secreto.
_TERMINO = r"(?:credential|credencial|contrase|passw|passphrase|secret|token|clave)"
_RE_BANDERA = re.compile(
    r"(?<![A-Za-z])(?:usa|usar|tiene|requiere|necesita|pide|hay|num|total|has|uses?|requires?|needs?)[_-]?" + _TERMINO
    + r"|(?:credentials?|credencial(?:es)?|contraseñas?|passwords?|secrets?|secretos?|tokens?)[_-]?"
    r"(?:configurad|guardad|disponible|requerid|configured|stored|required|available|enabled|count|total)", re.I)
_RE_VALOR_TRIVIAL = re.compile(r"(?:true|false|null|\d{1,9})(?![^\s,;}\]])", re.I)
# URL normal (no es un dato privado): http(s) a un dominio público, sin credenciales, sin parámetros sensibles, sin una
# credencial en la ruta (webhooks, bots, identificadores opacos) y sin rutas de usuario, correo ni IP dentro.
# Cualquier otra URL se borra entera. Dentro de una normal siguen actuando los
# patrones de secretos; los de datos personales y hosts no, que la dejarían inservible.
_RE_URL = re.compile(r"[a-z][a-z0-9+.-]{0,31}://\S+", re.I)
_RE_URL_NORMAL = re.compile(r"https?://((?:[a-z0-9-]{1,63}\.){1,8}[a-z]{2,24})(?::[0-9]{1,5})?"
                            r"([/?#][\w.~%/?#&=+!$*@:()\[\]-]*)?", re.I)
# Los endpoints locales son normales solo con estos hosts literales. Al no aceptar `@` antes del host, la autoridad
# nunca puede incluir usuario o contraseña; el resto de parámetros y rutas sigue pasando por las mismas guardas.
_RE_URL_LOOPBACK = re.compile(r"https?://(127\.0\.0\.1|localhost|\[::1\])(?::[0-9]{1,5})?"
                              r"([/?#][\w.~%/?#&=+!$*@:()\[\]-]*)?", re.I)
_SUFIJOS_PRIVADOS = frozenset(("local", "lan", "internal", "home", "corp", "arpa", "test", "localhost", "localdomain"))
_IPV4 = r"(?<!\d)(?<!v(?=\d\.))(?:\d{1,3}\.){3}\d{1,3}(?!\d)"   # ni otra cifra pegada ni la `v` de una versión
_RE_URL_SENSIBLE = re.compile(
    r"[?&#;/](?:[\w.\[\]-]{0,64}?(?:token|key|clave|secret|signature|pass|auth|cred|session|contrase|ticket)"
    r"[\w.\[\]-]{0,64}|sig|code|jwt|pwd|otp)=|/webhooks?/|/services/T[A-Z0-9]|/bot[0-9]{5,}:"
    r"|://|(?-i:/(?:Users|Volumes|private|home)/)|/~|=[/~]|" + _IPV4, re.I)   # `…/docs/users/…` es corriente
# Identificador opaco (enlace compartido, clave en la ruta): tramo largo que mezcla minúsculas, mayúsculas y cifras.
_RE_TRAMO_LARGO = re.compile(r"[A-Za-z0-9]{20,}")
_FIN_DE_FRASE = ".,;:!?)]}>\"'»”’"
# Una marca puede dejar a la vista otra clave (`Cookie<credencial>`) y `&amp;lt;` esconde `<`: se repite hasta que no
# cambia, con tope. Así redactar dos veces da lo mismo que una.
_MAX_PASADAS = 4
_RE_AMPERSAND = re.compile(r"&(?:(?:amp|AMP|#0{0,6}38|#[xX]0{0,6}26);)+")
# PEM privado: la cabecera sola ya es un dato privado, haya cierre o no y pese lo que pese el cuerpo. Con un tope de
# longitud en el tramo central, una clave de más de 4096 caracteres dejaba de reconocerse y salía en claro.
_RE_PEM_CABECERA = re.compile(r"-----BEGIN [A-Z0-9 ]{0,64}PRIVATE KEY[A-Z0-9 ]{0,32}-----")
# Cada entrada es (patrón, marca, con_valor). Con con_valor=True el patrón reconoce solo la clave, su separador y que
# detrás hay un valor (`(?=\S)`); el valor se mide aparte con `_fin_valor`. Así una asignación nunca se traga la
# clave de la siguiente (`a: x&b: y`), y la clave admite comillas de JSON y YAML (`"password": "x"`). La clave admite
# un sufijo `key`, un número o los dos (`secret_key2`: con uno solo, `"secret_key2": "x"` salía). Las URL van aparte
# (`_urls`): solo se borran las que no son normales. La redacción no aplica los patrones uno tras otro: reúne los
# tramos de todos sobre el mismo texto y los une (`_tramos_secretos`), de modo que ningún patrón destruye el ancla de
# otro y el orden de esta tupla no importa. Los tokens no tienen tope de longitud por detrás: el tope solo limita
# cuántos espacios internos se aceptan; la cola sin espacios se borra entera (una clave `sk-proj-` real pasa de 150
# caracteres).
_PATRONES_SECRETOS = (
    (re.compile(r"\b(?:AKIA|ASIA)(?:[ \t]?[A-Z0-9]){16}"), "***", False),
    (_RE_PEM_CABECERA, "***", False),
    (re.compile(r"AIza[A-Za-z0-9_-]{20,}"), "***", False),
    # JWT: se toma desde el principio del tramo, así que lo pegado delante de `eyJ` no deja la cabecera en claro.
    (re.compile(r"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{0,64}?eyJ[A-Za-z0-9_-]{8,4096}+\.[A-Za-z0-9_-]{8}[A-Za-z0-9_.-]*"),
     "***", False),
    (re.compile(r"bearer(?![ :]{0,4}" + _MARCA_PROPIA + r")[\W_]+(?=\S)", re.I), "Bearer ***", True),
    # Cabeceras: la palabra suelta, como siempre, o pegada a lo anterior si le sigue su separador.
    (re.compile(r"(?:\b(?:proxy-)?authorization\b|authorization(?=[\"']?\s*[=:]))[^\r\n]*", re.I),
     "<credencial>", False),
    (re.compile(r"(?:\b(?:set-)?cookie\b|(?:set-)?cookie(?=[\"']?\s*[=:]))[^\r\n]*", re.I),
     "<credencial>", False),
    # Sin límite por delante: `xpassword:` o `miToken=` son la misma asignación («OAuth: x» también se censura).
    (re.compile(r"(?:[A-Za-z0-9]{1,24}[_-]){0,3}(?:token|secret|passwd|password|api[_-]?key"
                r"|credentials?|credencial(?:es)?|contrase(?:ñ|\\{1,8}u00[fd]1|n)as?"
                r"|secretos?|claves?[_-]?(?:api|secretas?)|passphrase|pwd"
                r"|access[_-]?key|private[_-]?key|auth|session)(?:[_-]?key)?(?:[_-]?[0-9]{1,4})?"
                r"_{0,4}[\"']?\s*[=:]\s*(?=\S)", re.I), "<credencial>", True),
    (re.compile(r"\b[A-Z][A-Z0-9_]{2,}\s*=\s*(?=\S)"), "<credencial>", True),
    (re.compile(_INICIO + r"Basic\s+[A-Za-z0-9+/=]{6,}", re.I), "<credencial>", False),
    # Tokens sueltos (con la unión de tramos el orden no decide nada). Admiten un espacio entre caracteres para
    # recuperar un token partido por un salto de línea: si así absorben la clave siguiente («hf_… password: …»),
    # el tramo de esa clave sigue saliendo de su propio patrón y se une a este. `sk` y `hf` exigen su separador:
    # sin él, «skill» o «skywork» se llevaban el resto de la frase.
    (re.compile(r"\b(?:sk[ \t]?[-_]|hf[ \t]?_(?![ \t]?" + _NOMBRE_HF + r")|(?:gh[a-z]_|github_pat_|xox[baprs])[-_]?)[ \t]?"
                r"(?:[A-Za-z0-9_-][ \t]?){6,64}[A-Za-z0-9_-]*"), "***", False),
)
# Pegados a una letra, una cifra o `_`: solo con forma de clave (16 caracteres alfanuméricos seguidos), para no
# censurar «task-manager» ni `peticiones_hf_estimadas`. No entran en la pasada de detección sin espacios, donde toda
# la frase es una sola palabra.
_PATRONES_PEGADOS = (
    (re.compile(r"(?:sk[-_]|hf[-_]|gh[a-z]_|github_pat_|xox[baprs]-)(?=[A-Za-z0-9_-]{0,128}?[A-Za-z0-9]{16})"
                r"[A-Za-z0-9_-]+"), "***", False),
    (re.compile(r"(?:AKIA|ASIA)[A-Z0-9]{16}"), "***", False),
    # Clave con algo pegado detrás: `password_confirmation=`, `credentialId:`, `secret_access:`. No vale para
    # `token` (`max_tokens`, `bos_token_id`).
    (re.compile(r"(?:(?:passwd|password|passphrase|contrase(?:ñ|\\{1,8}u00[fd]1|n)a)[A-Za-z0-9_-]{1,24}"
                r"|(?:secreto?|api[_-]?key|credential|credencial)(?:es|s)?"
                r"(?:(?-i:[A-Z])[A-Za-z0-9]{0,23}|(?:[_-][A-Za-z0-9]{1,24}){1,3}))"
                r"[\"']?\s*[=:]\s*(?=\S)", re.I), "<credencial>", True),
    # Variable de entorno con `_` inicial, solo con el `=` pegado: `_CONSTANTE = 5` es código de una traza.
    (re.compile(r"\b_{1,4}[A-Z][A-Z0-9_]{2,}=(?=\S)"), "<credencial>", True),
)
# Tope de búsqueda de la comilla que cierra un valor entrecomillado (lineal: un `str.find` acotado por valor).
_MAX_COMILLAS = 4096


def _clase_marcas() -> str:
    """Marcas combinantes (categoría M) en rangos para una clase de caracteres. `\\w` de Python no las incluye, así
    que un nombre en devanagari, tailandés o árabe con signos se partía en la vocal y dejaba fragmentos en claro.
    Se genera al importar (unos 7 ms) en vez de copiar una tabla que envejecería con cada versión de Unicode."""
    rangos, inicio = [], None
    for c in (*range(0x300, 0x20000), *range(0xE0100, 0xE01F0), 0x10FFFF):   # el último cierra el rango abierto
        if unicodedata.category(chr(c))[0] == "M":
            inicio = c if inicio is None else inicio
        elif inicio is not None:
            rangos.append(chr(inicio) if inicio == c - 1 else f"{chr(inicio)}-{chr(c - 1)}")
            inicio = None
    return "".join(rangos)


# Criterio Unicode: donde un fragmento puede identificar a alguien (correo, host, usuario, ruta) la clase de
# «carácter de palabra» es `\w` completo más las marcas combinantes, nunca `[A-Za-z0-9]`. `_W` va dentro de `[…]`.
_MARCAS = _clase_marcas()
_W = r"\w" + _MARCAS
# Un carácter escapado de JSON (`\u00e9`, también doble escapado `\\u00e9`): con `ensure_ascii`, la opción por
# omisión de `json.dumps`, un correo en chino o cirílico llega entero en esta forma. Se trata como un carácter más
# del token, en vez de decodificar en `_normalizar`: un `\u0022` convertido en comilla cortaría el valor de una
# credencial en `_fin_valor`. Los separadores de dominio escapados (`.` y `。`) no cuentan como carácter de etiqueta.
_ESC_PUNTO = r"\\{1,8}u(?:002[eE]|3002)"
_ESC = r"\\{1,8}u(?!002[eE]|3002)[0-9A-Fa-f]{4}"
# Correo: se busca en todo el texto y se redacta entero o no se toca.
# - Parte local: `\w`, marcas, `.`, `+`, `-` y apóstrofos internos (O'Brien). Empieza donde no la precede otro
#   carácter suyo, así que no se cuela un prefijo, ni a media secuencia `\u00e9`: si no, cada `u` y cada segunda
#   barra de una ristra de escapes abría otra búsqueda hasta el final (coste cuadrático).
# - Dominio: etiquetas Unicode (IDN) o punycode separadas por `.` o `。`, o un literal IP entre corchetes. Termina en
#   un carácter de etiqueta, así que el punto final de la frase queda fuera.
# - Coste lineal: cada repetición sin tope solo puede detenerse en un carácter que no consume (`@`, separador o fin
#   del tramo) y, como no hay más arranques dentro del mismo tramo, cada carácter se recorre un número acotado
#   de veces.
_LOCAL = rf"(?:[{_W}.+-]|{_ESC})"
_ETIQUETA = rf"(?:[{_W}-]|{_ESC})"
_PUNTO = rf"(?:[.。]|{_ESC_PUNTO})"
_RE_CORREO = re.compile(
    rf"(?<![{_W}.+-])(?!(?<=\\)(?:\\|u[0-9A-Fa-f]{{4}})){_LOCAL}+(?:['’]{_LOCAL}+){{0,4}}(?:@|\\{{1,8}}u0040)"
    rf"(?:\[[0-9A-Fa-f:.]{{2,45}}\]|{_ETIQUETA}+{_PUNTO}(?:{_ETIQUETA}|{_PUNTO})*{_ETIQUETA})")
_PATRONES_PERSONALES = (
    # Credencial en una URL sin esquema (`usuario:clave@host`): antes que el correo, que si no se quedaría con
    # `clave@host` y dejaría `usuario:` en claro.
    (re.compile(rf"(?<![{_W}/])[{_W}.+-]{{1,64}}:[^\s@/]{{1,64}}@\S*"), "<credencial>"),
    # Correo: antes que IP y hosts, que de `ana@[192.168.1.1]` o `ana@mac.casa.local` dejarían `ana@`.
    (_RE_CORREO, "<correo>"),
    # Rutas de Windows y UNC, después del correo: `\\[^…]+` se comía desde el `\\u00e9` de un JSON doblemente
    # escapado y dejaba en claro la parte local anterior (`ana.p`).
    (re.compile(_INICIO + r"[A-Za-z]:[\\/][^,;\r\n\"']*|\\\\[^,;\r\n\"']+"), "<ruta>"),
    # IPv6 y MAC. Pegada a letras solo se reconoce la de enlace local (`fe80::`): `std::vector` no es una dirección.
    (re.compile(r"\[[0-9A-Fa-f:.]{2,45}\](?::[0-9]{1,5})?|(?<![0-9A-Za-z:.])(?=[0-9A-Fa-f:.]{0,44}::)"
                r"[0-9A-Fa-f:.]{2,45}(?:%[A-Za-z0-9]{1,32})?(?![0-9A-Za-z:.])"
                r"|fe80::[0-9a-f:.]{1,40}(?:%[A-Za-z0-9]{1,32})?"
                r"|(?<![0-9A-Za-z])(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}(?:%[A-Za-z0-9]{1,32})?"
                r"(?![0-9A-Za-z:]|\.[0-9A-Za-z])"
                r"|(?<![0-9a-f])[0-9a-f]{2}(?::[0-9a-f]{2}){5}(?![0-9a-f])", re.I), "<host>"),
    # IPv4: pegada a letras también (`srv192.…`).
    (re.compile(_IPV4 + r"|(?<![0-9A-Za-z])0x[0-9A-F]{8}(?![0-9A-Za-z])|(?<![\w.])\d{9,10}(?![\w.])"
                r"|(?<![0-9a-f])[0-9a-f]{2}(?:-[0-9a-f]{2}){5}(?![0-9a-f])", re.I), "<host>"),
    # Las raíces personales se reconocen aunque vayan pegadas; el resto, no («entrada/salida», «peras/etc»).
    (re.compile(rf"(?:/(?:Users|Volumes|private/(?:var|tmp|etc)|var/folders)(?=/)|(?<![{_W}])/(?:Users|Volumes|"
                rf"private|tmp|var|Applications|Library|home|etc|opt|usr|System|cores|Developer))"
                rf"(?:/[^,;\r\n\"']*)?"), "<ruta>"),
    (re.compile(rf"{_INICIO}(?<![{_MARCAS}/])(?:Users|Volumes|private)/[^,;\r\n\"']*"), "<ruta>"),
    # `~/…` y `~usuario/…`: la cola ya llega hasta el separador, así que no hace falta repetir el grupo (el `+` que
    # envolvía dos colas sin tope era un cuantificador anidado). La ruta genérica, igual: `/` no entra en la primera
    # clase, así que una sola cola con `/` equivale al grupo repetido de antes.
    (re.compile(rf"(?:~/|{_INICIO}~[{_W}.-]{{1,64}}[/\\])[^,;\r\n\"']*"), "<ruta>"),
    (re.compile(rf"(?<![{_W}])/(?!(?:health|slots)\b)[{_W}.@%+-]+[{_W}.@%+/-]*"), "<ruta>"),
)
# Candidatos a nombre de equipo: palabras con puntos, en Unicode (`mac-de-josé.local` dejaba `mac-de-jos`) y con
# caracteres escapados de JSON. Como antes, `_` no abre un token, y `。` no entra: es el punto final del chino y
# convertiría la prosa en hosts. El correo ya no pasa por aquí: lo busca `_RE_CORREO`.
_RE_TOKEN = re.compile(rf"(?:[^\W_]|{_ESC})(?:[^\W_]|[{_MARCAS}._%+@-]|{_ESC}|\\{{1,8}}u002[eE]){{0,253}}")
_ETIQUETA_HOST = rf"[{_W}](?:[{_W}-]{{0,61}}[{_W}])?\."
# `_` detrás no protege un nombre de equipo. `.local`, `.lan`, `.corp` y `.arpa` valen aunque siga `_`, `-`, `+` o `%`;
# `.internal` y `.home`, solo con guiones bajos finales; `test`, ninguno (`pruebas.test_…` son módulos). No se admite
# una letra detrás: `error.localizedDescription` o `user.locale` no son equipos.
_RE_FQDN = re.compile(rf"(?:{_ETIQUETA_HOST}){{2,}}(?!test_)(?:(?:[^\W\d_]|[{_MARCAS}]){{2,24}}|xn--[a-z0-9-]{{1,59}})"
                      rf"_*\Z", re.I)
_RE_SUFIJO = re.compile(rf"(?:{_ETIQUETA_HOST})+(?:(?:local|lan|corp|arpa)(?=[_%+-]|\Z)|(?:internal|home)_*\Z|test\Z)", re.I)
_RE_ESCAPE = re.compile(r"\\{1,8}u([0-9A-Fa-f]{4})")
_RE_BASE64 = re.compile(r"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{8,}={0,2}(?![A-Za-z0-9+/=])")
_RE_PIEZA = re.compile(r"(\s+)")
_B64_SENSIBLE = (b"/", b"\\", b"://", b"user:", b"pass", b"Users", b"Volumes", b"private", b"token",
                 b"secret", b"api", b"@")


def sin_entidades(texto: str) -> str:
    """`html.unescape` para texto ajeno: con más de 4300 cifras Python no convierte el número y lanza un error."""
    texto = re.sub(r"&#0+(?=[0-9])", "&#", texto)
    return html.unescape(re.sub(r"&#[0-9]{8,}+;?", "\ufffd", texto))   # por encima del último carácter que existe


def _normalizar(texto) -> str:
    """NFKC, sin controles de formato, entidades HTML resueltas y todo espacio en blanco unificado."""
    crudo = str(texto)
    for _ in range(_MAX_PASADAS):
        previo, crudo = crudo, unicodedata.normalize("NFKC", sin_entidades(_RE_AMPERSAND.sub("&", crudo)))
        crudo = "".join(c for c in crudo if unicodedata.category(c) != "Cf")
        if crudo == previo:
            break
    return _ESPACIOS.sub(" ", crudo).strip()


def _base64_sensible(texto: str) -> bool:
    """True si el token decodifica a texto imprimible con rastro sensible (ruta, credencial, secreto)."""
    try:
        crudo = base64.b64decode(texto + "=" * (-len(texto) % 4), validate=True)
        claro = crudo.decode("utf-8")
    except (ValueError, UnicodeDecodeError):
        return False
    if not claro.isprintable():
        return False
    if any(marca in crudo for marca in _B64_SENSIBLE):
        return True
    clases = sum(bool(re.search(clase, texto)) for clase in (r"[a-z]", r"[A-Z]", r"[0-9]", r"[+/=]"))
    return len(texto) >= 20 and clases >= 2


def _host(token: str) -> str | None:
    """`<host>` si el token es un nombre de equipo, o None si es una palabra corriente. El punto o guion final es de la
    frase («…con mac.casa.local.»): se quita antes de comprobar (con `\\Z` el host entero salía en claro) y se
    devuelve fuera de la marca. Los caracteres escapados de JSON se comprueban ya decodificados."""
    nucleo = token.rstrip(".-")
    if "@" in nucleo:
        return None
    claro = _RE_ESCAPE.sub(lambda m: chr(int(m.group(1), 16)), nucleo)
    return "<host>" + token[len(nucleo):] if _RE_FQDN.match(claro) or _RE_SUFIJO.match(claro) else None


def _coincidencias(patron, con_valor: bool, texto: str):
    """Las coincidencias de un patrón de secretos, sin las banderas ni los recuentos."""
    for m in patron.finditer(texto):
        if not (con_valor and _RE_VALOR_TRIVIAL.match(texto, m.end())
                and _RE_BANDERA.search(texto, max(0, m.start() - 16), m.end())):
            yield m


def _url_normal(url: str) -> bool:
    m = _RE_URL_NORMAL.fullmatch(url)
    if m:
        if m[1].rsplit(".", 1)[1].lower() in _SUFIJOS_PRIVADOS:
            return False
    else:
        m = _RE_URL_LOOPBACK.fullmatch(url)
        if not m:
            return False
    resto = unquote(unquote(m[2] or ""))
    if _RE_URL_SENSIBLE.search(resto) or _RE_CORREO.search(resto):
        return False
    return not any(all(any(map(clase, tramo)) for clase in (str.islower, str.isupper, str.isdigit))
                   for tramo in _RE_TRAMO_LARGO.findall(resto))


def _urls(texto: str):
    """(inicio, fin, normal) de cada URL. De una normal, el tramo la ciñe: sin la palabra pegada delante
    (`verhttps://…`) ni la puntuación que la cierra en una frase."""
    if "://" not in texto:   # lo habitual: ahorra recorrer el texto en cada pasada
        return
    for m in _RE_URL.finditer(texto):
        separador = texto.find("://", m.start())
        esquema = texto[m.start():separador].lower()
        inicio = separador - (5 if esquema.endswith("https") else 4)
        url = texto[inicio:m.end()].rstrip(_FIN_DE_FRASE) if inicio >= m.start() else ""
        if _url_normal(url):
            yield inicio, inicio + len(url), True
        else:
            yield m.start(), m.end(), False


def _separar_urls(texto: str) -> list[str]:
    """Trozos alternos: en las posiciones pares, el texto; en las impares, cada URL normal."""
    trozos, pos = [], 0
    for inicio, fin, normal in _urls(texto):
        if normal:
            trozos += (texto[pos:inicio], texto[inicio:fin])
            pos = fin
    trozos.append(texto[pos:])
    return trozos


def _sin_espacios(base: str) -> str:
    """La cadena de la pasada que recompone un dato partido. Lo que ya se sabe que no es un dato (una URL normal, un
    nombre `hf_…`, una bandera) se aparta antes, o al pegarle la palabra siguiente dejaría de reconocerse. La URL se conserva si lo
    que sigue puede ser su continuación partida (`…?to ken=x`)."""
    trozos = _separar_urls(base)
    for i in range(1, len(trozos), 2):
        if not re.match(r"[^ ]{0,8} [^ ]*[=@&]", trozos[i + 1]):
            trozos[i] = "|"
    texto = _RE_NOMBRE_HF.sub("hf|", "".join(trozos))
    if _RE_BANDERA.search(texto):   # raro: sin esta guarda, seis recorridos de más en cada texto
        for patron, _, con_valor in _PATRONES_SECRETOS:
            if con_valor:
                reales = {m.start() for m in _coincidencias(patron, con_valor, texto)}
                texto = patron.sub(lambda m: m.group() if m.start() in reales else "|", texto)
    return _RE_UNIBLE.sub("", texto)


def _detecta(texto: str, patrones=_PATRONES_SECRETOS + _PATRONES_PEGADOS) -> bool:
    if any(next(_coincidencias(patron, con_valor, texto), None) for patron, _, con_valor in patrones):
        return True
    if any(not normal for _, _, normal in _urls(texto)):
        return True
    trozos = _separar_urls(texto)
    fuera = "|".join(trozos[::2])
    if any(patron.search(fuera) for patron, _ in _PATRONES_PERSONALES):
        return True
    if any(_host(token) for token in _RE_TOKEN.findall(fuera)):
        return True
    codificable = " ".join((fuera, *(parte for url in trozos[1::2] for parte in re.split(r"[/?#&=]", url))))
    return any(_base64_sensible(m.group()) for m in _RE_BASE64.finditer(codificable))


def detectar_datos_privados(texto) -> bool:
    """True si el texto contiene un patrón que no debe salir de Brida, también con espacios quitados o en %XX."""
    base = _RE_BEARER_REDACTADO.sub("***", _normalizar(texto))
    if _detecta(base) or _detecta(_sin_espacios(base), _PATRONES_SECRETOS):
        return True
    if "%" in base:
        doble = unquote(unquote(base))
        return doble != base and _detecta(_normalizar(doble))
    return False


def _ocultar_porcentaje(texto: str) -> str:
    """Un token con `%XX` que al decodificarlo revela un dato privado se borra entero, no su prefijo."""
    piezas = []
    for pieza in _RE_PIEZA.split(texto):
        doble = _normalizar(unquote(unquote(pieza)))
        if doble != _normalizar(pieza) and _detecta(doble):
            piezas.append("<url>" if "://" in doble else "<ruta>")
        else:
            piezas.append(pieza)
    return "".join(piezas)


def _borrar_pem(texto: str) -> str:
    """Borra cada bloque PEM privado: de su cabecera al `END` de la misma etiqueta y, si no hay cierre, hasta el
    final del texto (falla cerrado). El cierre se busca con `str.find`: sin cuantificadores anidados ni retroceso."""
    piezas, pos = [], 0
    while m := _RE_PEM_CABECERA.search(texto, pos):
        cierre = f"-----END {m.group()[11:-5]}-----"   # la etiqueta va entre `-----BEGIN ` y el `-----` final
        piezas += (texto[pos:m.start()], "***")
        fin = texto.find(cierre, m.end())
        if fin < 0:
            return "".join(piezas)
        pos = fin + len(cierre)
    piezas.append(texto[pos:])
    return "".join(piezas)


def _fin_valor(texto: str, i: int) -> int:
    """Fin del valor que empieza en `i`: hasta el siguiente espacio (el texto ya está normalizado y no queda otro
    blanco) y, si empieza con comilla, al menos hasta su comilla de cierre no escapada, buscada con tope."""
    fin = texto.find(" ", i)
    fin = len(texto) if fin < 0 else fin
    comilla = texto[i]
    if comilla in "\"'":
        cierre, tope = texto.find(comilla, i + 1, i + 1 + _MAX_COMILLAS), i + 1 + _MAX_COMILLAS
        while cierre > 0 and texto[cierre - 1] == "\\":
            cierre = texto.find(comilla, cierre + 1, tope)
        fin = max(fin, cierre + 1)
    return fin


def _tramos_secretos(texto: str) -> list[tuple[int, int, str]]:
    """Tramos (inicio, fin, marca) de todos los patrones de secretos, buscados todos sobre el mismo texto."""
    tramos = [(inicio, fin, "<url>") for inicio, fin, normal in _urls(texto) if not normal]
    for patron, marca, con_valor in _PATRONES_SECRETOS + _PATRONES_PEGADOS:
        for m in _coincidencias(patron, con_valor, texto):
            tramos.append((m.start(), _fin_valor(texto, m.end()) if con_valor else m.end(), marca))
    return tramos


def _sustituir_tramos(texto: str, tramos) -> str:
    """Une los tramos que se solapan y sustituye cada unión una sola vez por la marca del que empieza antes."""
    piezas, pos, actual = [], 0, None
    for inicio, fin, marca in sorted(tramos, key=lambda t: (t[0], -t[1])):
        if actual and inicio < actual[1]:
            actual[1] = max(actual[1], fin)
            continue
        if actual:
            piezas += (texto[pos:actual[0]], actual[2])
            pos = actual[1]
        actual = [inicio, fin, marca]
    if actual:
        piezas += (texto[pos:actual[0]], actual[2])
        pos = actual[1]
    piezas.append(texto[pos:])
    return "".join(piezas)


def _hasta_estable(pasada, texto: str) -> str:
    """Repite `pasada` sobre el texto normalizado mientras cambie algo."""
    limpio = _normalizar(texto)
    for _ in range(_MAX_PASADAS):
        nuevo = pasada(limpio)
        if nuevo == limpio:
            break
        limpio = _normalizar(nuevo)
    return limpio


def _pasada_secretos(texto: str) -> str:
    limpio = _borrar_pem(texto)
    trozos = _separar_urls(_sustituir_tramos(limpio, _tramos_secretos(limpio)))
    for i, trozo in enumerate(trozos):   # base64: en una URL normal, segmento a segmento y no la ruta entera
        partes = re.split(r"([/?#&=])", trozo) if i % 2 else [trozo]
        trozos[i] = "".join(_RE_BASE64.sub(lambda m: "***" if _base64_sensible(m.group()) else m.group(), parte)
                            for parte in partes)
    return "".join(trozos)


def _pasada_personal(texto: str) -> str:
    trozos = _separar_urls(_ocultar_porcentaje(texto) if "%" in texto else texto)
    for i in range(0, len(trozos), 2):
        for patron, marca in _PATRONES_PERSONALES:
            trozos[i] = patron.sub(marca, trozos[i])
        trozos[i] = _RE_TOKEN.sub(lambda m: _host(m.group()) or m.group(), trozos[i])
    return "".join(trozos)


def redactar_secretos(texto: str) -> str:
    """Oculta tokens, claves, cabeceras, variables, URL con datos y codificaciones evasivas."""
    return _hasta_estable(_pasada_secretos, texto)


def redactar_personal(texto: str) -> str:
    """Oculta rutas personales, IP, hosts y correo, también con anchura completa o percent-encoding."""
    return _hasta_estable(_pasada_personal, texto)


def redactar_datos_privados(texto: str) -> str:
    """Cadena de la segunda barrera: primero secretos, después datos personales."""
    return _hasta_estable(lambda t: _pasada_personal(_normalizar(_pasada_secretos(t))), texto)


sanear_texto = redactar_datos_privados  # alias para el saneador del Asistente y el exportador de
                                        # salud


class Redactor:
    """Redacta línea a línea (bytes). Lleva estado porque un prompt de mlx-serve puede ocupar varias líneas."""

    def __init__(self) -> None:
        self.quedan = 0   # líneas de continuación que aún se omiten

    def linea(self, l: bytes) -> bytes | None:
        """La línea redactada, o None si es la continuación de un prompt y se omite entera."""
        if self.quedan:
            if _ESTRUCTURA.match(l):
                self.quedan = 0
            else:
                self.quedan = 0 if l.rstrip().endswith(b'"') else self.quedan - 1
                return None
        if m := _PROMPT.match(l):
            resto = l[m.end():].rstrip()
            if resto != _MARCA_B + b'"':
                self.quedan = 0 if (resto.endswith(b'"') and resto) else MAX_BLOQUE
            return m.group(1) + b'"' + _MARCA_B + b'"' + (b"\n" if l.endswith(b"\n") else b"")
        if b"_preview" in l:
            nueva = _JSON_ABIERTO.sub(_SUSTITUTO, _JSON.sub(_SUSTITUTO, l.rstrip(b"\n")))
            nueva += b"\n" if l.endswith(b"\n") else b""
            if nueva != l and l.lstrip().startswith(b"{"):
                nueva = _json_valido(l, nueva)
            return nueva
        return l


def _json_valido(original: bytes, redactada: bytes) -> bytes:
    """Si la línea era JSON y la sustitución lo rompiera, se rehace con json (mismo orden de claves)."""
    try:
        datos = json.loads(original)
    except ValueError:
        return redactada
    if not isinstance(datos, dict):  # `["a"]`, `"hola"`, `42`: sin claves que rehacer, queda la redactada
        return redactada
    try:
        json.loads(redactada)
        return redactada
    except ValueError:
        d = json.loads(original)
        for k in ("text_preview", "prompt_preview"):
            if k in d:
                d[k] = MARCA
        return json.dumps(d, ensure_ascii=False).encode() + (b"\n" if original.endswith(b"\n") else b"")


def redactar(datos: bytes, r: Redactor | None = None) -> tuple[bytes, int]:
    """Todo un bloque de bytes: (redactado, líneas cambiadas u omitidas)."""
    r = r or Redactor()
    salida, cambios = [], 0
    for l in datos.splitlines(keepends=True):
        n = r.linea(l)
        if n != l:
            cambios += 1
        if n is not None:
            salida.append(n)
    return b"".join(salida), cambios


# --- Registros existentes -----------------------------------------------------------------------------------------

H = os.path.expanduser("~")
REGISTROS = (
    f"{H}/.config/modelos-locales/servicios/*.log",
    f"{H}/.minimax/mcode-backend.log",
    f"{H}/.minimax/mlx-serve.log",
    f"{H}/.config/modelos-locales/*/*-backend.log",
    f"{H}/.omp/*-backend.log",
    f"{H}/.gentle-shell/*-backend.log",
    f"{H}/.lmstudio/prism-backend.log",
    f"{H}/.mtplx/logs/*.jsonl*",
    f"{H}/.mtplx/metrics/*.jsonl*",
)
GENERACIONES = f"{H}/.mtplx/metrics/gen/*.txt"   # textos completos de MTPLX: se dejan en «[redactado]»


def _carpeta_estado() -> str:
    """Carpeta del estado que resuelve `rutas`. El filtro se ejecuta como script suelto (`-I`), donde el paquete
    no se importa solo: se añade su carpeta padre al importar bajo demanda, nunca al arrancar."""
    try:
        from gestor_modelos import rutas
    except ImportError:
        sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        from gestor_modelos import rutas
    return rutas.ESTADO


def patrones_registros() -> tuple:
    """Los registros de siempre y los `*.log` del estado resuelto (no una ruta literal del HOME)."""
    return REGISTROS + (f"{_carpeta_estado()}/*.log",)


def _rutas(patrones=None) -> list[str]:
    patrones = patrones_registros() if patrones is None else patrones
    vistas = []
    for p in patrones:
        for ruta in sorted(glob.glob(p)):
            if os.path.isfile(ruta) and not os.path.islink(ruta) and ruta not in vistas:
                vistas.append(ruta)
    return vistas


def reescribir(ruta: str, aplicar: bool = True) -> int:
    """Redacta un registro en el sitio (mismo inodo, sin copias). Lo que se añada mientras se lee también se redacta
    antes de truncar. Devuelve las líneas cambiadas u omitidas (con aplicar=False solo las cuenta)."""
    with open(ruta, "r+b" if aplicar else "rb") as f:
        r = Redactor()
        nuevo, cambios = redactar(f.read(), r)
        if not aplicar or not cambios:
            return cambios
        while extra := f.read():               # lo escrito por el motor desde la primera lectura
            mas, c = redactar(extra, r)
            nuevo += mas
            cambios += c
        f.seek(0)
        f.write(nuevo)
        f.truncate()
        f.flush()
        os.fsync(f.fileno())
    return cambios


def vaciar_generacion(ruta: str, aplicar: bool = True) -> int:
    with open(ruta, "r+b" if aplicar else "rb") as f:
        if f.read() == _MARCA_B + b"\n":
            return 0
        if aplicar:
            f.seek(0)
            f.write(_MARCA_B + b"\n")
            f.truncate()
    return 1


def recorrer(aplicar: bool) -> dict:
    """Lo que queda (aplicar=False) o lo que se ha redactado (aplicar=True), por fichero."""
    res = {}
    for ruta in _rutas():
        try:
            if n := reescribir(ruta, aplicar):
                res[ruta.replace(H, "~")] = n
        except OSError as e:
            res[ruta.replace(H, "~")] = f"error: {e.strerror}"
    gen = 0
    for ruta in sorted(glob.glob(GENERACIONES)):
        try:
            gen += vaciar_generacion(ruta, aplicar)
        except OSError:
            continue
    if gen:
        res[GENERACIONES.replace(H, "~")] = gen
    return res


# --- Filtro de la salida de mlx-serve -----------------------------------------------------------------------------

def filtro() -> int:
    """stdin → stdout, línea a línea y al momento. No muere con SIGTERM, SIGINT ni SIGHUP: termina cuando el motor
    cierra su salida (si muriera antes, mlx-serve recibiría SIGPIPE al escribir)."""
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, signal.SIG_IGN)
    r, entrada, salida = Redactor(), sys.stdin.buffer, sys.stdout.buffer
    for l in iter(entrada.readline, b""):
        try:
            n = r.linea(l)
        except Exception:
            n = "[línea redactada]\n".encode()
        if n is None:
            continue
        try:
            salida.write(n)
            salida.flush()
        except OSError:
            pass   # registro inaccesible: se sigue leyendo para no bloquear al motor
    return 0


def main(argv: list[str]) -> int:
    if argv[:1] == ["--filtro"]:
        return filtro()
    if argv[:1] in (["--limpiar"], ["--comprobar"]):
        res = recorrer(aplicar=argv[0] == "--limpiar")
        print(json.dumps(res, ensure_ascii=False, indent=1))
        return 0 if argv[0] == "--limpiar" or not res else 1
    print("uso: privacidad.py --filtro | --limpiar | --comprobar", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
