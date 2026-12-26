"""Ejecutor 3D del gestor: una imagen → Gaussian Splat (.ply) con IDOL. Corre con el Python del entorno de idol-sdk
(`python -I`) y no importa nada del gestor.

Lee UNA receta por stdin y emite eventos JSON por stdout (listo, cargado, hecho, error), como los demás ejecutores.
Sin red: los pesos y los codificadores se dan por sus carpetas locales (instantáneas de la lista cerrada, ya
verificadas por `plan ejecutar`), y así IdolPipeline no consulta Hugging Face.

Receta: {"codigo": "<carpeta de idol-sdk>", "pesos": {"idol": carpeta, "dinov3": carpeta, "flux2_vae": carpeta},
"imagen": ruta, "salida": carpeta, "modo": "synthetic"|"real", "pasos": 50, "gaussianos": 262144, "cfg": 3.0,
"seed": 42}
"""
import json
import os
import sys
import time


def main() -> int:
    os.environ["HF_HUB_OFFLINE"] = "1"
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    try:
        r = json.loads(sys.stdin.read())
        for clave in ("idol", "dinov3", "flux2_vae"):
            if not os.path.isdir(r["pesos"].get(clave) or ""):
                emitir(evento="error", codigo="entrada", mensaje=f"faltan los pesos «{clave}» de IDOL")
                return 2
        sys.path.insert(0, r["codigo"])
        inicio = time.monotonic()
        import torch
        from idol import IdolPipeline
        emitir(evento="listo")
        mps = torch.backends.mps.is_available()
        pipeline = IdolPipeline.from_pretrained(r["pesos"]["idol"], device="mps" if mps else "cpu", optimize=False,
                                                image_encoders={"dinov3": r["pesos"]["dinov3"],
                                                                "flux2_vae": r["pesos"]["flux2_vae"]})
        emitir(evento="cargado", segundos=round(time.monotonic() - inicio, 2))
        t0 = time.monotonic()
        out = pipeline(r["imagen"], mode=r.get("modo") or "synthetic", seed=int(r.get("seed") or 42),
                       steps=int(r.get("pasos") or 50), cfg_strength=float(r.get("cfg") or 3.0),
                       num_gaussians=int(r.get("gaussianos") or 262144))
        generacion = time.monotonic() - t0
        ply = os.path.join(r["salida"], "salida.ply")
        entrada = os.path.join(r["salida"], "entrada-preparada.png")
        camara = os.path.join(r["salida"], "camara.json")
        out.gaussian.save_ply(ply)
        out.preprocessed_image.save(entrada)
        with open(camara, "w", encoding="utf-8") as f:
            json.dump(out.camera if isinstance(out.camera, (dict, list)) else
                      getattr(out.camera, "tolist", lambda: str(out.camera))(), f, default=str)
        emitir(evento="hecho", archivos=[{"ruta": ply, "mime": "application/x-ply"},
                                         {"ruta": entrada, "mime": "image/png"},
                                         {"ruta": camara, "mime": "application/json"}],
               metricas={"carga_s": round(t0 - inicio, 2), "generacion_s": round(generacion, 2),
                         "gaussianos": int(r.get("gaussianos") or 262144), "pasos": int(r.get("pasos") or 50),
                         "dispositivo": "mps" if mps else "cpu",
                         "memoria_pico_gib": round(torch.mps.driver_allocated_memory() / 1024 ** 3, 2) if mps else None})
        return 0
    except Exception as e:   # noqa: BLE001
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el ejecutor 3D")
        return 1


if __name__ == "__main__":
    sys.exit(main())
