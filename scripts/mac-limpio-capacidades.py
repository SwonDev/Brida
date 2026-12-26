"""De un Mac vacío a un resultado de cada capacidad: la puesta en marcha entera, sin salir a Internet.

Lo ejecuta `mac-limpio.sh` con el Python de la app, sobre una copia que puede modificar: `mac-limpio-capacidades.py <backend>`.
- Un proxy local hace de Hugging Face, con un certificado creado aquí. Brida lo usa como usaría el de una empresa: por
  las variables de siempre, sin nada en su código que lo permita.
- El catálogo conserva los modelos, los motores y las recetas; solo cambian los pesos, que pasan a ser unos pocos bytes
  con su tamaño y su huella, y el perfil, que es el de un Mac grande para que entren todas las capacidades.
- El llavero queda como el de un Mac sin ninguna clave guardada, y de los programas abiertos solo se ven los de esta copia.
- Los motores son `mac-limpio-motor-falso.py`, puesto donde Brida deja cada uno. Instalar uno de verdad se comprueba aparte.
Lo demás es lo que corre en el Mac de cualquiera: el plan, el sí firmado, la cola de descargas, el alta y el Estudio.
"""
import base64
import datetime
import glob
import hashlib
import http.server
import json
import os
import re
import secrets
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

import mac_limpio_copia

BACKEND = os.path.realpath(sys.argv[1])
AQUI = os.path.dirname(os.path.realpath(__file__))
CASA = os.environ["HOME"]
CATALOGO = os.path.join(BACKEND, "gestor_modelos", "autoaprovision_catalogo.json")
REGISTRO = os.path.join(BACKEND, "gestor_modelos", "motores.json")
CONTROL = os.path.join(BACKEND, "bin", "modelos-control")
CAPACIDADES = ["chat", "vlm", "imagen", "video", "tts", "clonacion", "stt", "musica", "3d", "embeddings"]
ESPERA_S = 240


# Lo que Brida mira de cada modelo para saber qué es: tipo de tarea, biblioteca y su `config.json`. Es lo publicado.
FICHAS = {
    "gemma-4": ("image-text-to-text", "mlx", {
        "model_type": "gemma4_unified", "architectures": ["Gemma4UnifiedForConditionalGeneration"], "vision_config": {},
        "text_config": {"model_type": "gemma4_unified_text", "max_position_embeddings": 262144, "num_hidden_layers": 48,
                        "num_attention_heads": 16, "num_key_value_heads": 8}}),
    "Qwen4-": ("text-generation", "mlx", {
        "model_type": "qwen4_moe", "architectures": ["Qwen4MoeForConditionalGeneration"],
        "text_config": {"model_type": "qwen4_moe_text", "max_position_embeddings": 1048576, "num_hidden_layers": 40,
                        "num_attention_heads": 16, "num_key_value_heads": 2, "num_experts": 256}}),
    "-CustomVoice-": ("text-to-speech", "mlx-audio", {"model_type": "qwen3_tts", "tts_model_type": "custom_voice",
                                                      "talker_config": {"spk_id": {"serena": 3066, "ryan": 3061},
                                                                        "codec_language_id": {"spanish": 2054}},
                                                      "architectures": ["Qwen3TTSForConditionalGeneration"]}),
    "-Base-4bit": ("text-to-speech", "mlx-audio", {"model_type": "qwen3_tts", "tts_model_type": "base",
                                                   "architectures": ["Qwen3TTSForConditionalGeneration"]}),
    "cohere-transcribe": (None, "mlx-audio", {"model_type": "cohere_asr_v2", "architectures": ["CohereAsrV2ForConditionalGeneration"]}),
    "Multimodal-Embed": ("feature-extraction", "mlx-vlm", {"model_type": "mistral_contrastive"}),
    "ACE-Music": ("text-to-audio", "ace-music", {"model": "ace-music-v1-flash"}),
    "FLUX.2": ("text-to-image", "mflux", {"model_type": "flux2-klein-4b"}),
}


def publicado(repo: str) -> tuple:
    return next((v for k, v in FICHAS.items() if k in repo), ("text-to-image", "diffusion-single-file", {}))


# ── Modelos ─────────────────────────────────────────────────────────────────────────────────────────────────────
def contenido(repo: str, ruta: str) -> bytes:
    nombre = os.path.basename(ruta)
    if nombre == "config.json" and "/" not in ruta:
        return json.dumps({**publicado(repo)[2], "quantization": {"bits": 4, "group_size": 64}}).encode()
    if nombre.endswith(".safetensors"):
        cabecera = json.dumps({"peso": {"dtype": "U8", "shape": [1], "data_offsets": [0, 1]},
                               "__metadata__": {"de": f"{repo}/{ruta}"}}).encode()
        return len(cabecera).to_bytes(8, "little") + cabecera + b"\0"
    return b"{}" if nombre.endswith(".json") else f"{repo}/{ruta}\n".encode()


def oid(cuerpo: bytes) -> str:
    return hashlib.sha1(b"blob %d\0" % len(cuerpo) + cuerpo).hexdigest()


def reducir(archivo: dict, cuerpo: bytes) -> None:
    """Pone el tamaño y las huellas de `cuerpo` en los campos que tenga la fila."""
    propios = {"bytes": len(cuerpo), "tam": len(cuerpo), "sha256": hashlib.sha256(cuerpo).hexdigest(),
               "sha1": oid(cuerpo), "git_oid": oid(cuerpo)}
    archivo.update({k: v for k, v in propios.items() if archivo.get(k)})


def reducir_catalogo() -> dict[str, tuple[str, dict]]:
    """Cambia los pesos del catálogo por los de aquí. Devuelve `{repo: (revisión, {ruta: bytes})}`, lo que se sirve."""
    with open(CATALOGO, encoding="utf-8") as archivo:
        datos = json.load(archivo)
    servido: dict[str, tuple[str, dict]] = {}
    for candidato in datos["candidatos"]:
        candidato["tamano_bytes"], candidato["memoria_minima_gib"] = 0, 1
        for pieza in (candidato, *candidato.get("dependencias", [])):
            fuente = pieza["fuente"]
            for a in pieza["archivos"]:
                cuerpo = contenido(fuente["repo"], a["ruta"])
                reducir(a, cuerpo)
                candidato["tamano_bytes"] += len(cuerpo)
                servido.setdefault(fuente["repo"], (fuente["revision"], {}))[1][a["ruta"]] = cuerpo
    datos["perfiles"] = dict.fromkeys(datos["perfiles"], datos["perfiles"]["amplio"])
    with open(CATALOGO, "w", encoding="utf-8") as archivo:
        json.dump(datos, archivo, ensure_ascii=False)
    # Algunos motores fijan además en el registro los archivos exactos de su modelo.
    with open(REGISTRO, encoding="utf-8") as archivo:
        registro = json.load(archivo)
    for motor in registro.values():
        for bloque in motor.get("pesos") or [] if isinstance(motor, dict) else []:
            for a in bloque["archivos"] if bloque["repo"] in servido else []:
                reducir(a, servido[bloque["repo"]][1].setdefault(a["ruta"], contenido(bloque["repo"], a["ruta"])))
    with open(REGISTRO, "w", encoding="utf-8") as archivo:
        json.dump(registro, archivo, ensure_ascii=False)
    return servido


def estrenar_mac() -> None:
    """Lo que el aislamiento no puede tapar: el llavero de la cuenta y los programas abiertos en el Mac de verdad.

    Vale también para los procesos que lanza Brida, sean de Python o compilados."""
    with open(os.path.join(BACKEND, "gestor_modelos", "credenciales.py"), "a", encoding="utf-8") as archivo:
        archivo.write('''

def _security(args, *, entrada=None):
    return subprocess.CompletedProcess(args, 44, "", "")
''')
    mac_limpio_copia.sin_auxiliar(BACKEND)
    programas = os.path.join(CASA, ".local", "bin")   # la primera carpeta que mira Brida
    os.makedirs(programas, exist_ok=True)
    with open(os.path.join(programas, "ps"), "w", encoding="utf-8") as archivo:
        archivo.write(f'''#!/bin/sh
case "$1" in -ax*) ;; *) exec /bin/ps "$@" ;; esac
{{ /bin/ps -axo pid=,command=; echo --; /bin/ps "$@"; }} | LC_ALL=C aqui="{os.path.dirname(CASA)}" /usr/bin/awk \'
    $0 == "--" {{ tabla = 1; next }}
    index($0, ENVIRON["aqui"]) {{ propios[$1] = 1 }}
    tabla && $1 in propios\'
''')
    os.chmod(os.path.join(programas, "ps"), 0o755)
    mac_limpio_copia.memoria_de_un_mac_en_reposo(programas)
    os.environ["PATH"] = f"{programas}:{os.environ['PATH']}"


# ── Hugging Face ────────────────────────────────────────────────────────────────────────────────────────────────
def certificado() -> str:
    """Una autoridad y un certificado para huggingface.co; devuelve el PEM con la clave y las dos partes."""
    def openssl(*orden):
        subprocess.run(["/usr/bin/openssl", *orden], cwd=CASA, check=True, capture_output=True)
    nueva = ("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2")
    openssl(*nueva, "-keyout", "servidor.key", "-out", "servidor.crt", "-subj", "/CN=huggingface.co",
            "-addext", "subjectAltName=DNS:huggingface.co", "-addext", "basicConstraints=critical,CA:TRUE")
    return os.path.join(CASA, "servidor.crt")


def servir(modelos: dict, crt: str) -> tuple[str, list[str]]:
    """El proxy: acepta `CONNECT huggingface.co`, contesta él mismo y rechaza cualquier otro sitio, que queda anotado."""
    contexto = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    contexto.load_cert_chain(crt, crt.replace(".crt", ".key"))
    ajenos: list[str] = []

    def grande(ruta: str) -> bool:
        return ruta.endswith((".safetensors", "tokenizer.json"))

    def ficha(repo: str, revision: str, archivos: dict) -> dict:
        return {"id": repo, "modelId": repo, "sha": revision, "gated": False, "private": False, "disabled": False,
                "pipeline_tag": publicado(repo)[0], "library_name": publicado(repo)[1], "config": publicado(repo)[2],
                "tags": [publicado(repo)[1]], "cardData": {}, "siblings": [
                    {"rfilename": r, "size": len(c), "blobId": oid(c),
                     **({"lfs": {"sha256": hashlib.sha256(c).hexdigest(), "size": len(c), "pointerSize": 130}}
                        if grande(r) else {})} for r, c in archivos.items()]}

    def lista(archivos: dict) -> list:
        return [{"type": "file", "path": r, "size": len(c), "oid": oid(c),
                 **({"lfs": {"oid": hashlib.sha256(c).hexdigest(), "size": len(c), "pointerSize": 130}} if grande(r) else {})}
                for r, c in archivos.items()]

    class Hub(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_CONNECT(self):
            if self.path != "huggingface.co:443":
                ajenos.append(self.path)
                return self.send_error(403)
            self.send_response(200)
            self.end_headers()
            self.connection = contexto.wrap_socket(self.connection, server_side=True)
            self.rfile, self.wfile = self.connection.makefile("rb"), self.connection.makefile("wb", 0)
            self.close_connection = False

        def do_GET(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            partes = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path).strip("/").split("/")
            api = partes[:2] == ["api", "models"]
            repo = "/".join(partes[2:4] if api else partes[:2])
            revision, archivos = modelos.get(repo, (None, None))
            if archivos is None:
                return self.contestar(404, b"{}")
            if api:
                pide_lista = partes[4:5] in (["tree"], ["paths-info"])
                return self.contestar(200, json.dumps(lista(archivos) if pide_lista else ficha(repo, revision, archivos)).encode())
            cuerpo = archivos.get("/".join(partes[4:]))
            if cuerpo is None:
                return self.contestar(404, b"")
            etiqueta = hashlib.sha256(cuerpo).hexdigest() if grande(partes[-1]) else oid(cuerpo)
            cabeceras = {"ETag": f'"{etiqueta}"', "X-Repo-Commit": revision, "Accept-Ranges": "bytes"}
            if rango := re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or ""):
                inicio, fin = int(rango[1]), min(int(rango[2] or len(cuerpo)), len(cuerpo) - 1)
                cabeceras["Content-Range"] = f"bytes {inicio}-{fin}/{len(cuerpo)}"
                return self.contestar(206, cuerpo[inicio:fin + 1], cabeceras)
            self.contestar(200, cuerpo, cabeceras)

        do_HEAD = do_POST = do_GET

        def contestar(self, codigo: int, cuerpo: bytes, cabeceras: dict | None = None):
            self.send_response(codigo)
            for clave, valor in {"Content-Type": "application/json", "Content-Length": str(len(cuerpo)), **(cabeceras or {})}.items():
                self.send_header(clave, valor)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(cuerpo)

        def log_message(self, *_):
            pass

    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Hub)
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{servidor.server_port}", ajenos


# ── La persona ──────────────────────────────────────────────────────────────────────────────────────────────────
def pedir(*orden: str, datos: dict | None = None) -> dict:
    """Una orden de Brida, como la llama la app."""
    r = subprocess.run([CONTROL, *orden], input=json.dumps(datos) if datos else None, capture_output=True, text=True)
    try:
        return json.loads(r.stdout)
    except ValueError:
        raise SystemExit(f"{' '.join(orden)}: rc={r.returncode} {r.stdout[-300:]} {r.stderr[-600:]}") from None


class Firma:
    """La clave de esta Brida y las confirmaciones que firma su interfaz con cada clic.

    Sin llavero no hay ancla que consultar; el alta, la firma y su verificación son las de siempre."""

    def __init__(self):
        from gestor_modelos import firmas, firmas_registro
        self.firmas, self.pem = firmas, os.path.join(CASA, "clave.pem")
        firmas_registro._PROVEEDOR_ANCLA = firmas_registro.SIN_ANCLA
        self._openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", self.pem)
        publica = self._openssl("ec", "-in", self.pem, "-pubout", "-outform", "DER")
        alta = firmas.registrar({"version_contrato": 1, "clave_publica": base64.b64encode(publica).decode(),
                                 "alta": self.firmar(firmas.ACCION_ALTA, firmas._huella_clave(publica))})
        assert not alta["error"], alta

    def _openssl(self, *orden: str, entrada: bytes = b"") -> bytes:
        return subprocess.run([self.firmas.OPENSSL, *orden], input=entrada, capture_output=True, check=True).stdout

    def firmar(self, accion: str, huella: str) -> dict:
        fecha, nonce = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), secrets.token_hex(16)
        mensaje = self.firmas.mensaje_dominio("real", accion, huella, fecha, nonce)
        valor = self._openssl("dgst", "-sha256", "-sign", self.pem, entrada=mensaje)
        return {"algoritmo": self.firmas.ALGORITMO, "fecha": fecha, "nonce": nonce, "dominio": "real",
                "valor": base64.b64encode(valor).decode()}


# ── Recorrido ───────────────────────────────────────────────────────────────────────────────────────────────────
def poner_motor(ident: str) -> None:
    from gestor_modelos import motores
    entrada, base = motores.registro()[ident], motores.carpeta(ident)
    version = os.path.join(base, "1.0.0")
    programas = {entrada["binario"], ".venv/bin/python"}
    if ident == "mflux":
        programas.add(".venv/bin/mflux-generate-flux2")
    for programa in programas:
        ruta = os.path.join(version, programa)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as archivo:
            archivo.write(f'#!/bin/sh\nexec "{sys.executable}" -I -B "{AQUI}/mac-limpio-motor-falso.py" "{os.path.basename(programa)}" "$@"\n')
        os.chmod(ruta, 0o755)
    if ident == "comfyui":
        os.makedirs(os.path.join(version, "ComfyUI"))
        open(os.path.join(version, "ComfyUI", "main.py"), "w").close()
    os.symlink("1.0.0", os.path.join(base, "actual"))


def clonar(voz: str) -> dict:
    """Lo que Brida no hace por nadie: la persona pone su voz y confirma que es suya."""
    from gestor_modelos import aprovision_prueba, autoaprovision_catalogo as catalogo
    return aprovision_prueba._generar(catalogo.candidato("clonacion-qwen3-4bit"), lambda: None, prompt="Hola",
                                      entradas=[{"rol": "referencia", "ruta": voz}], texto_referencia="Hola",
                                      consentimiento="propia")


def conversar(modelo: str) -> dict:
    """Lo que hace el chat de la app después: con el modelo recién instalado, y sin nombrar ningún otro."""
    ofrecidos = [m["id"] for m in pedir("vlm-servicio", "estado", "--json")["modelos"]]
    assert modelo in ofrecidos, (modelo, ofrecidos)
    r = pedir("vlm-servicio", "chat", "--json-stdin", datos={
        "version_contrato": 1, "modelo": modelo, "mensajes": [{"rol": "usuario", "texto": "¿Quién eres?"}]})
    pedir("vlm-servicio", "parar", "--json")
    assert r["estado"] == "ok" and r["respuesta"], r
    return {"tipo": "texto", "texto": r["respuesta"]}


def buscar_en_documentos() -> dict:
    ruta = os.path.join(CASA, "Documents", "receta.txt")
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as archivo:
        archivo.write("La tortilla lleva seis huevos y tres patatas.\n")
    creada = pedir("documentos", "crear", "--json-stdin", datos={"rutas": [ruta], "nombre": "Recetas"})
    ident = creada["coleccion"]["id"]
    limite = time.monotonic() + ESPERA_S
    while time.monotonic() < limite:
        r = pedir("documentos", "consultar", ident, "--json-stdin", datos={"consulta": "¿cuántos huevos?", "k": 1})
        if (r.get("error") or {}).get("codigo") != "indexando":
            break
        time.sleep(1)
    assert r.get("resultados"), (creada, r)
    return {"tipo": "texto", "texto": r["resultados"][0]["fragmento"]}


def instalar() -> None:
    from gestor_modelos import aprovision_ejecutor as ejecutor
    ejecutor._instalar_motor = poner_motor
    ejecutor.ejecutar(dormir=lambda s: time.sleep(min(s, 0.5)))


def main() -> None:
    estrenar_mac()
    crt = certificado()
    proxy, ajenos = servir(reducir_catalogo(), crt)
    os.environ.update(HTTPS_PROXY=proxy, https_proxy=proxy, NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost",
                      SSL_CERT_FILE=crt)
    from gestor_modelos import aprovision_ejecutor as ejecutor, puesta_en_marcha

    plan = pedir("autoaprovision", "plan", "--json", "--capacidades", ",".join(CAPACIDADES))
    assert not plan.get("error") and plan["cabe"], plan
    assert {c["estado"] for c in plan["capacidades"]} == {"por_instalar"}, plan["capacidades"]
    sin_firmar = {"version_contrato": 1, "capacidades": CAPACIDADES, "rechazadas": [], "licencias": [],
                  "confirmacion": {"confirmado": True, "huella": plan["huella"]}}
    firma = Firma()
    licencias = [x["id"] for x in plan["licencias"]]
    firmado = {**sin_firmar["confirmacion"], "firma": firma.firmar("aprovision.confirmar", plan["huella"])}
    for falta, datos in (("licencia", {**sin_firmar, "confirmacion": firmado}), ("firma", {**sin_firmar, "licencias": licencias})):
        rechazo = puesta_en_marcha.confirmar(datos)
        assert (rechazo.get("error") or {}).get("codigo") == falta, (falta, rechazo)
    assert pedir("autoaprovision", "estado", "--json")["estado"] == "sin_plan"

    # Aún no se ha elegido dónde guardar los modelos: se propone este Mac y nada se crea antes del sí.
    biblioteca = os.path.join(CASA, "Brida", "AI")
    assert plan["biblioteca_por_crear"] == biblioteca and not os.path.exists(biblioteca), plan["biblioteca_por_crear"]
    # La instalación corre en su propio proceso, como siempre, pero con los motores de mentira.
    ejecutor.lanzar = lambda **_: subprocess.Popen([sys.executable, "-B", __file__, BACKEND, "instalar"], start_new_session=True)
    en_marcha = puesta_en_marcha.confirmar({**sin_firmar, "licencias": licencias, "confirmacion": firmado})
    assert not en_marcha.get("error"), en_marcha
    limite, visto = time.monotonic() + ESPERA_S, None
    while (estado := pedir("autoaprovision", "estado", "--json"))["estado"] == "en_marcha" and time.monotonic() < limite:
        ahora = [(c["id"], c["estado"]) for c in estado["capacidades"] if c["estado"] not in ("lista", "planificada")]
        if ahora != visto:
            print("  ", *(f"{i}: {e}" for i, e in ahora), file=sys.stderr)
            visto = ahora
        time.sleep(1)
    if estado["estado"] != "terminado":
        for registro in sorted(glob.glob(os.path.join(CASA, ".local", "state", "**", "*.log"), recursive=True)):
            with open(registro, encoding="utf-8", errors="replace") as archivo:
                print(f"── {os.path.basename(registro)}", archivo.read()[-1500:], sep="\n", file=sys.stderr)
    assert estado["estado"] == "terminado", "\n".join(f"{c['id']}: {c['estado']} {c['motivo']} {c['detalle']}" for c in estado["capacidades"])

    resultados = {c["id"]: c["resultado"] for c in estado["capacidades"]}
    resultados["clonacion"] = clonar(resultados["tts"]["ruta"])
    resultados["embeddings"] = buscar_en_documentos()
    from gestor_modelos import cuadre_deteccion
    contraste = cuadre_deteccion.comprobar()
    assert contraste["estado"] == "cuadra", contraste["diferencias"]   # con uno de cada tipo, Brida no avisa de nada falso
    resultados["chat"] = conversar(resultados["chat"]["modelo"])
    for capacidad in CAPACIDADES:
        r = resultados[capacidad]
        assert r and (r.get("texto") or os.path.getsize(r["ruta"])), (capacidad, r)
        print(f"  {capacidad}: {r.get('texto') or os.path.basename(r['ruta'])}")
    despues = pedir("autoaprovision", "plan", "--json", "--capacidades", ",".join(CAPACIDADES))
    assert (despues["estado"], despues["descarga_bytes"], despues["biblioteca_por_crear"]) == ("listo", 0, None), despues
    assert not ajenos, f"se ha intentado salir a {sorted(set(ajenos))}"
    print("cada capacidad da un resultado")


sys.path[:0] = [BACKEND, os.path.join(BACKEND, "bin")]
if __name__ == "__main__":
    instalar() if sys.argv[2:] == ["instalar"] else main()
