"""Banco reproducible de paridad para nanoattention v0.3.75 y Qwen3.5 local."""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import pathlib
import re
import struct
import subprocess
import tempfile

ETIQUETA = "v0.3.75"
COMMIT = "3177694056381261e505c0d22058c545f5eae271"
VERSION = f"{ETIQUETA}-{COMMIT[:8]}"
TRANSFORMERS_VERSION = "5.27.0"
BANCO = "qwen35-numpy-float64-v0.3.75"
TOLERANCIA_LOGITS = 1e-3
PROMPTS = (
    ("aritmética", "Responde con una palabra: ¿cuánto es dos más dos?"),
    ("secuencia", "Completa la secuencia: lunes, martes, miércoles,"),
    ("geografía", "¿Cuál es la capital de Japón? Responde solo con el nombre."),
)


def _rutas_modulo():
    """El módulo de rutas del backend, cargado aunque el banco corra con «python -I» y sin paquete en sys.path."""
    import importlib
    import sys

    backend = str(pathlib.Path(__file__).resolve().parent.parent)
    if backend not in sys.path:
        sys.path.insert(0, backend)
    return importlib.import_module("gestor_modelos.rutas")


class FalloParidad(RuntimeError):
    """El runtime o alguna salida no cumple el banco fijado."""


def _sha256(ruta: pathlib.Path) -> str:
    resumen = hashlib.sha256()
    with ruta.open("rb") as archivo:
        for bloque in iter(lambda: archivo.read(1 << 20), b""):
            resumen.update(bloque)
    return resumen.hexdigest()


def _referencia(ruta: pathlib.Path):
    spec = importlib.util.spec_from_file_location("nanoattention_qwen35_verify", ruta)
    if spec is None or spec.loader is None:
        raise FalloParidad(f"no se puede cargar la referencia fijada: {ruta}")
    modulo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(modulo)
    return modulo


def _adaptar_referencia_checkpoint(referencia, ligada: bool) -> None:
    """Adapta la referencia fijada a los dtypes y pesos empatados del checkpoint.

    La herramienta upstream de referencia presupone que los vectores son BF16 y
    una matriz lm_head separada. Este checkpoint guarda A_log en F32 y declara
    tie_word_embeddings=true, por lo que omite lm_head y usa embed_tokens para
    calcular logits. La adaptación conserva esos valores almacenados sin redondeo.
    """
    cargar_original = referencia.load_decoded_weights

    def cargar_con_cabeza_empatada(directorio):
        cabecera, bf16, mat = cargar_original(directorio)
        ruta = pathlib.Path(directorio) / "model.safetensors"
        with ruta.open("rb") as archivo:
            longitud_cabecera = struct.unpack("<Q", archivo.read(8))[0]
        base_datos = 8 + longitud_cabecera

        def leer_vector(nombre):
            info = cabecera.get(nombre)
            if info is None or info.get("dtype") != "F32":
                return bf16(nombre)
            inicio, fin = info["data_offsets"]
            with ruta.open("rb") as archivo:
                archivo.seek(base_datos + inicio)
                datos = archivo.read(fin - inicio)
            import numpy as np

            return np.frombuffer(datos, dtype="<f4").reshape(info["shape"]).astype(np.float64)

        def mat_con_cabeza_empatada(prefijo):
            if ligada and prefijo == "language_model.lm_head" and prefijo + ".weight" not in cabecera:
                if "language_model.model.embed_tokens.weight" not in cabecera:
                    raise FalloParidad("falta la tabla de embeddings requerida por la cabeza empatada")
                return mat("language_model.model.embed_tokens")
            return mat(prefijo)

        return cabecera, leer_vector, mat_con_cabeza_empatada

    referencia.load_decoded_weights = cargar_con_cabeza_empatada


def _max_abs(a, b) -> float:
    import numpy as np

    diferencia = np.asarray(a, dtype=np.float64) - np.asarray(b, dtype=np.float64)
    if not np.isfinite(diferencia).all():
        raise FalloParidad("la diferencia contiene logits o activaciones no finitos")
    return float(np.max(np.abs(diferencia)))


def _greedy_referencia(modelo, tokens: list[int], eos: set[int]) -> tuple[object, list[int]]:
    import numpy as np

    estado = modelo.new_state()
    ocultos, logits = modelo.forward(tokens, estado)
    actual = int(np.argmax(logits[-1]))
    continuacion = []
    for _ in range(16):
        continuacion.append(actual)
        if actual in eos:
            break
        _, siguientes = modelo.forward([actual], estado)
        actual = int(np.argmax(siguientes[0]))
    return (ocultos, logits), continuacion


def _comprobar_instalacion(raiz: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path, str]:
    raiz = raiz.resolve(strict=True)
    enlace = raiz / "actual"
    if not enlace.is_symlink() or os.readlink(enlace) != f"versiones/{VERSION}":
        raise FalloParidad("la versión activa no es la revisión fijada v0.3.75")
    version = raiz / f"versiones/{VERSION}"
    origen = version / "ORIGEN.txt"
    try:
        texto = origen.read_text(encoding="utf-8")
    except OSError as exc:
        raise FalloParidad(f"falta el origen de la revisión activa: {exc}") from exc
    if f"commit: {COMMIT}" not in texto or f"transformers: {TRANSFORMERS_VERSION} (requirements sha256 " not in texto:
        raise FalloParidad("ORIGEN.txt no acredita el commit y Transformers fijados")
    if (version / ".venv" / ".brida-transformers-version").read_text(encoding="utf-8").strip() != TRANSFORMERS_VERSION:
        raise FalloParidad("el entorno aislado no fija Transformers 5.27.0")
    python = version / ".venv" / "bin" / "python"
    binario = version / "zig-out" / "bin" / "nano"
    rutas = _rutas_modulo()
    if (not python.is_file() or rutas.permiso_ruta(python, os.X_OK, archivo=True) != rutas.SI
            or not binario.is_file() or rutas.permiso_ruta(binario, os.X_OK, archivo=True) != rutas.SI):
        raise FalloParidad("falta el Python aislado o el binario nano de la versión activa")
    match = re.search(r"^commit: ([0-9a-f]{40})$", texto, re.MULTILINE)
    if not match or match.group(1) != COMMIT:
        raise FalloParidad("el commit activo no coincide con la referencia")
    return version, binario, _sha256(binario)


def _guardar_marca(raiz: pathlib.Path, datos: dict) -> None:
    temporal = None
    try:
        descriptor, nombre = tempfile.mkstemp(prefix=".validado-", dir=raiz)
        temporal = pathlib.Path(nombre)
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as archivo:
            json.dump(datos, archivo, ensure_ascii=False, sort_keys=True, indent=2)
            archivo.write("\n")
            archivo.flush()
            os.fsync(archivo.fileno())
        os.replace(temporal, raiz / ".validado.json")
    finally:
        if temporal is not None:
            temporal.unlink(missing_ok=True)


def validar(raiz: str, checkpoint: str) -> dict:
    raiz_path = pathlib.Path(raiz)
    version, binario, binario_sha = _comprobar_instalacion(raiz_path)
    modelo_path = pathlib.Path(checkpoint).resolve(strict=True)
    configuracion = json.loads((modelo_path / "config.json").read_text(encoding="utf-8"))
    texto = configuracion.get("text_config", {})
    eos_config = texto.get("eos_token_id", configuracion.get("eos_token_id", []))
    eos_tokens = {int(token) for token in eos_config} if isinstance(eos_config, list) else {int(eos_config)}
    if configuracion.get("model_type") != "qwen3_5" or configuracion.get("quantization", {}).get("bits") != 4:
        raise FalloParidad("el banco requiere un checkpoint local Qwen3.5 de 4 bits")
    if int(texto.get("hidden_size", 0)) > 4096 or int(texto.get("num_hidden_layers", 0)) > 32:
        raise FalloParidad("el checkpoint supera el tamaño pequeño admitido por este banco")
    if not (modelo_path / "model.safetensors").is_file():
        raise FalloParidad("falta model.safetensors en el checkpoint local")

    with tempfile.TemporaryDirectory(prefix=".nanoattention-paridad-", dir=raiz_path) as carpeta:
        trabajo = pathlib.Path(carpeta)
        os.environ.update({
            "HOME": carpeta,
            "TMPDIR": carpeta,
            "HF_HOME": carpeta,
            "HF_HUB_OFFLINE": "1",
            "HF_HUB_DISABLE_TELEMETRY": "1",
            "TRANSFORMERS_OFFLINE": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        import numpy as np
        from transformers import AutoTokenizer

        referencia_path = version / "tools" / "qwen35_verify.py"
        referencia = _referencia(referencia_path)
        ligada = texto.get("tie_word_embeddings", configuracion.get("tie_word_embeddings")) is True
        _adaptar_referencia_checkpoint(referencia, ligada)
        tokenizer = AutoTokenizer.from_pretrained(
            str(modelo_path), local_files_only=True, trust_remote_code=False
        )
        modelo = referencia.NumpyQwen35(modelo_path)
        resultados = []
        for etiqueta, prompt in PROMPTS:
            tokens = tokenizer.apply_chat_template(
                [{"role": "user", "content": prompt}], tokenize=True,
                add_generation_prompt=True, return_dict=False,
            )
            if isinstance(tokens, dict):
                tokens = tokens["input_ids"]
            if hasattr(tokens, "tolist"):
                tokens = tokens.tolist()
            if tokens and isinstance(tokens[0], list) and len(tokens) == 1:
                tokens = tokens[0]
            tokens = [int(token) for token in tokens]
            if not tokens:
                raise FalloParidad(f"el tokenizador devolvió una entrada vacía para {etiqueta}")
            (ref_hidden, ref_logits), ref_greedy = _greedy_referencia(modelo, tokens, eos_tokens)
            posiciones = list(range(len(tokens)))
            try:
                sum1, logits1, ocultos1 = referencia.run_eval(
                    binario, modelo_path, trabajo, tokens, posiciones, feed=1
                )
                sum4, logits4, ocultos4 = referencia.run_eval(
                    binario, modelo_path, trabajo, tokens, posiciones, feed=4
                )
            except subprocess.CalledProcessError as exc:
                salida = (exc.stderr or exc.stdout or "").strip().splitlines()
                detalle = " | ".join(salida[-8:]) if salida else str(exc)
                raise FalloParidad(f"nano eval falló en {etiqueta}: {detalle}") from exc
            logits_error = max(_max_abs(logits1, ref_logits), _max_abs(logits4, ref_logits))
            ocultos_error = max(_max_abs(ocultos1, ref_hidden), _max_abs(ocultos4, ref_hidden))
            feed_logits_error = _max_abs(logits1, logits4)
            feed_ocultos_error = _max_abs(ocultos1, ocultos4)
            top1 = np.asarray(ref_logits).argmax(axis=1).tolist()
            top1_ok = sum1.get("top1") == top1 and sum4.get("top1") == top1
            greedy_ok = sum1.get("greedy") == ref_greedy and sum4.get("greedy") == ref_greedy
            feed_bitwise = (
                np.array_equal(logits1.view(np.uint32), logits4.view(np.uint32))
                and np.array_equal(ocultos1.view(np.uint32), ocultos4.view(np.uint32))
                and sum1.get("greedy") == sum4.get("greedy")
            )
            feed_tokens_iguales = sum1.get("greedy") == sum4.get("greedy")
            if (logits_error >= TOLERANCIA_LOGITS or ocultos_error >= TOLERANCIA_LOGITS
                    or feed_logits_error >= TOLERANCIA_LOGITS or feed_ocultos_error >= TOLERANCIA_LOGITS
                    or not top1_ok or not greedy_ok or not feed_tokens_iguales):
                if os.environ.get("NANOATTENTION_PARIDAD_DEBUG") == "1":
                    print(f"greedy referencia: {ref_greedy}")
                    print(f"greedy native feed=1: {sum1.get('greedy')}")
                    print(f"greedy native feed=4: {sum4.get('greedy')}")
                raise FalloParidad(
                    f"{etiqueta}: logits={logits_error:.3e}, ocultos={ocultos_error:.3e}, "
                    f"feed_1_4_logits={feed_logits_error:.3e}, feed_1_4_ocultos={feed_ocultos_error:.3e}, "
                    f"top1={top1_ok}, tokens={greedy_ok}, feed_1_4_tokens={feed_tokens_iguales}"
                )
            resultados.append({
                "nombre": etiqueta,
                "tokens_entrada": len(tokens),
                "tokens_generados": len(ref_greedy),
                "logits_max_abs": logits_error,
                "ocultos_max_abs": ocultos_error,
                "top1_identicos": True,
                "tokens_identicos": True,
                "feed_1_4_bitwise": feed_bitwise,
                "feed_1_4_logits_max_abs": feed_logits_error,
                "feed_1_4_ocultos_max_abs": feed_ocultos_error,
            })
            print(
                f"{etiqueta}: logits={logits_error:.3e}, ocultos={ocultos_error:.3e}, "
                f"top1={len(tokens)}/{len(tokens)}, greedy={len(ref_greedy)}/{len(ref_greedy)}, "
                f"feed_1_4={feed_logits_error:.3e}/{feed_ocultos_error:.3e}"
            )

    max_logits = max(r["logits_max_abs"] for r in resultados)
    max_ocultos = max(r["ocultos_max_abs"] for r in resultados)
    datos = {
        "banco": BANCO,
        "commit": COMMIT,
        "binario_sha256": binario_sha,
        "transformers": TRANSFORMERS_VERSION,
        "checkpoint": "mlx-community/Qwen3.5-2B-MLX-4bit",
        "checkpoint_snapshot": modelo_path.name,
        "referencia_commit": COMMIT,
        "referencia_sha256": _sha256(referencia_path),
        "cantidad_prompts": len(resultados),
        "temperatura": 0,
        "logits_max_abs": max_logits,
        "ocultos_max_abs": max_ocultos,
        "tokens_identicos": True,
        "top1_identicos": True,
        "feed_1_4_bitwise": all(r["feed_1_4_bitwise"] for r in resultados),
        "feed_1_4_logits_max_abs": max(r["feed_1_4_logits_max_abs"] for r in resultados),
        "feed_1_4_ocultos_max_abs": max(r["feed_1_4_ocultos_max_abs"] for r in resultados),
        "resultados": resultados,
    }
    _guardar_marca(raiz_path, datos)
    return datos


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compara nanoattention con la referencia NumPy float64 upstream.")
    parser.add_argument("--root", required=True, help="raíz aislada de nanoattention dentro de runtimes dedicados")
    parser.add_argument("--checkpoint", required=True, help="checkpoint Qwen3.5 local; solo se lee")
    args = parser.parse_args(argv)
    try:
        datos = validar(args.root, args.checkpoint)
    except (FalloParidad, OSError, ValueError, ImportError, RuntimeError) as exc:
        if os.environ.get("NANOATTENTION_PARIDAD_DEBUG") == "1":
            import traceback

            traceback.print_exc()
        print(f"paridad fallida: {exc}", file=__import__("sys").stderr)
        return 1
    print(
        "APTO: "
        f"prompts={datos['cantidad_prompts']}, logits_max_abs={datos['logits_max_abs']:.3e}, "
        f"ocultos_max_abs={datos['ocultos_max_abs']:.3e}, tokens_identicos=sí"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
