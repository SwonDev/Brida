"""Ejecuta un modelo con Transformers. Corre con el Python del motor `transformers` (`python -I`), dentro del recinto de
`aislamiento`, y no importa nada del gestor.

La primera línea de stdin es la petición: {"modelo", "tarea", "entradas", "salida", "codigo", "max_tokens"}. Emite eventos
JSON por stdout: listo, cargado, hecho y error. Si stdin se cierra, quien lo lanzó ha muerto y el proceso termina.
"""
import json
import os
import sys
import threading
import time


def _redondo(x):
    return round(float(x), 6)


def _etiquetas(filas, maximo=20):
    return [{"etiqueta": str(f.get("label") or f.get("token_str") or ""), "puntuacion": _redondo(f["score"])}
            for f in filas[:maximo]]


def _vector(tensor):
    import torch
    t = torch.as_tensor(tensor, dtype=torch.float32)
    while t.dim() > 1:
        t = t.mean(dim=0)
    return {"tipo": "vector", "dimension": int(t.numel()), "valores": [_redondo(x) for x in t.tolist()]}


def _regiones(filas, ancho, alto):
    def caja(b):
        return [_redondo(b["xmin"] / ancho), _redondo(b["ymin"] / alto), _redondo(b["xmax"] / ancho), _redondo(b["ymax"] / alto)]
    return {"tipo": "regiones", "elementos": [{"etiqueta": str(f["label"]), "puntuacion": _redondo(f["score"]),
                                               "caja": caja(f["box"])} for f in filas[:100]]}


def _audio(ruta, frecuencia):
    import numpy
    import soundfile
    from scipy.signal import resample_poly
    onda, origen = soundfile.read(ruta, dtype="float32", always_2d=True)
    onda = onda.mean(axis=1)
    if origen != frecuencia:
        onda = resample_poly(onda, frecuencia, origen).astype(numpy.float32)
    return {"raw": onda, "sampling_rate": frecuencia}


class Tareas:
    """Una función por familia de tareas. `opciones` son las comunes de carga."""

    def __init__(self, peticion, dispositivo):
        self.p, self.e = peticion, peticion["entradas"]
        self.dispositivo = dispositivo
        # Sin `local_files_only`: varias tuberías lo rechazan. Lo cubren HF_HUB_OFFLINE, la ruta local y el recinto sin red.
        self.opciones = {"trust_remote_code": bool(peticion["codigo"])}
        self.tuberia = None

    def cargar(self):
        import transformers as tf
        tarea, modelo = self.p["tarea"], self.p["modelo"]
        if tarea in ("summarization", "translation", "text2text-generation"):
            self._cargar_par(tf.AutoModelForSeq2SeqLM, tf.AutoTokenizer)
        elif tarea == "question-answering":
            self._cargar_par(tf.AutoModelForQuestionAnswering, tf.AutoTokenizer)
        elif tarea == "image-to-text":
            self._cargar_par(tf.AutoModelForImageTextToText, tf.AutoProcessor)
        else:
            nombre = {"sentence-similarity": "feature-extraction", "text-to-speech": "text-to-audio"}.get(tarea, tarea)
            self.tuberia = tf.pipeline(nombre, model=modelo, device=self.dispositivo,
                                       model_kwargs={"use_safetensors": True}, **self.opciones)

    def _cargar_par(self, clase, procesador):
        self.procesador = procesador.from_pretrained(self.p["modelo"], **self.opciones)
        self.modelo = clase.from_pretrained(self.p["modelo"], use_safetensors=True, **self.opciones)
        self.modelo = self.modelo.to(self.dispositivo).eval()

    def _imagen(self):
        from PIL import Image, ImageOps
        Image.MAX_IMAGE_PIXELS = 100_000_000
        return ImageOps.exif_transpose(Image.open(self.e["imagen"])).convert("RGB")

    def _guardar_imagen(self, imagen, nombre):
        imagen.save(os.path.join(self.p["salida"], nombre), "PNG")
        return {"tipo": "imagen", "archivo": nombre}

    def ejecutar(self):
        import torch
        torch.manual_seed(42)
        with torch.inference_mode():
            return getattr(self, "_" + self.p["tarea"].replace("-", "_"))()

    def _text_classification(self):
        filas = self.tuberia(self.e["texto"], top_k=20, truncation=True)
        return {"tipo": "etiquetas", "elementos": _etiquetas(filas)}

    def _fill_mask(self):
        mascara = self.tuberia.tokenizer.mask_token
        texto = self.e["texto"].replace("[MASK]", mascara).replace("<mask>", mascara)
        if texto.count(mascara) != 1:
            raise EntradaNoValida("hueco")
        return {"tipo": "etiquetas", "elementos": _etiquetas(self.tuberia(texto, top_k=10))}

    def _token_classification(self):
        filas = self.tuberia(self.e["texto"], aggregation_strategy="simple")
        return {"tipo": "entidades", "elementos": [
            {"texto": self.e["texto"][f["start"]:f["end"]], "etiqueta": str(f["entity_group"]),
             "puntuacion": _redondo(f["score"]), "inicio": int(f["start"]), "fin": int(f["end"])} for f in filas[:200]]}

    def _zero_shot_classification(self):
        r = self.tuberia(self.e["texto"], candidate_labels=self.e["etiquetas"])
        return {"tipo": "etiquetas", "elementos": [{"etiqueta": str(a), "puntuacion": _redondo(b)}
                                                   for a, b in zip(r["labels"], r["scores"])]}

    def _question_answering(self):
        import torch
        entrada = self.procesador(self.e["texto"], self.e["contexto"], return_tensors="pt", truncation="only_second",
                                  return_offsets_mapping=True)
        posiciones = entrada.pop("offset_mapping")[0].tolist()
        del_contexto = [i for i, s in enumerate(entrada.sequence_ids(0)) if s == 1]
        r = self.modelo(**entrada.to(self.dispositivo))
        inicios = r.start_logits[0].float().cpu().softmax(-1)
        finales = r.end_logits[0].float().cpu().softmax(-1)
        pares = torch.triu(torch.outer(inicios[del_contexto], finales[del_contexto])).tril(30)
        mejor = int(pares.argmax())
        a, b = del_contexto[mejor // len(del_contexto)], del_contexto[mejor % len(del_contexto)]
        return {"tipo": "texto", "texto": self.e["contexto"][posiciones[a][0]:posiciones[b][1]],
                "puntuacion": _redondo(pares.max())}

    def _generar(self, entrada):
        ids = self.modelo.generate(**entrada.to(self.dispositivo), max_new_tokens=self.p["max_tokens"], do_sample=False)
        return {"tipo": "texto", "texto": self.procesador.batch_decode(ids, skip_special_tokens=True)[0].strip()}

    def _summarization(self):
        entrada = self.procesador(self.e["texto"], return_tensors="pt", truncation=True)
        entrada.pop("token_type_ids", None)
        return self._generar(entrada)

    _translation = _text2text_generation = _summarization

    def _image_to_text(self):
        return self._generar(self.procesador(images=self._imagen(), return_tensors="pt"))

    def _text_generation(self):
        r = self.tuberia(self.e["texto"], max_new_tokens=self.p["max_tokens"], return_full_text=False)
        return {"tipo": "texto", "texto": str(r[0]["generated_text"])}

    def _feature_extraction(self):
        return _vector(self.tuberia(self.e["texto"], truncation=True))

    _sentence_similarity = _feature_extraction

    def _image_feature_extraction(self):
        return _vector(self.tuberia(self._imagen()))

    def _image_classification(self):
        return {"tipo": "etiquetas", "elementos": _etiquetas(self.tuberia(self._imagen(), top_k=20))}

    def _zero_shot_image_classification(self):
        return {"tipo": "etiquetas",
                "elementos": _etiquetas(self.tuberia(self._imagen(), candidate_labels=self.e["etiquetas"]), 40)}

    def _object_detection(self):
        imagen = self._imagen()
        return _regiones(self.tuberia(imagen), *imagen.size)

    def _zero_shot_object_detection(self):
        imagen = self._imagen()
        return _regiones(self.tuberia(imagen, candidate_labels=self.e["etiquetas"]), *imagen.size)

    def _depth_estimation(self):
        return self._guardar_imagen(self.tuberia(self._imagen())["depth"].convert("L"), "profundidad.png")

    def _image_segmentation(self):
        import colorsys
        from PIL import Image
        base = self._imagen()
        partes = self.tuberia(base)[:40]
        zonas = []
        for i, parte in enumerate(partes):
            color = tuple(int(c * 255) for c in colorsys.hsv_to_rgb((i * 0.618) % 1, 0.65, 0.95))
            mascara = parte["mask"].convert("L").resize(base.size)
            base = Image.composite(Image.blend(base, Image.new("RGB", base.size, color), 0.55), base, mascara)
            zonas.append({"etiqueta": str(parte["label"]), "color": "#%02x%02x%02x" % color,
                          "puntuacion": None if parte.get("score") is None else _redondo(parte["score"])})
        return {**self._guardar_imagen(base, "zonas.png"), "zonas": zonas}

    def _audio_classification(self):
        audio = _audio(self.e["audio"], self.tuberia.feature_extractor.sampling_rate)
        return {"tipo": "etiquetas", "elementos": _etiquetas(self.tuberia(audio, top_k=20))}

    def _automatic_speech_recognition(self):
        audio = _audio(self.e["audio"], self.tuberia.feature_extractor.sampling_rate)
        return {"tipo": "texto", "texto": str(self.tuberia(audio)["text"]).strip()}

    def _text_to_speech(self):
        import numpy
        import soundfile
        r = self.tuberia(self.e["texto"])
        onda = numpy.squeeze(numpy.asarray(r["audio"], dtype=numpy.float32))
        soundfile.write(os.path.join(self.p["salida"], "audio.wav"), onda.T if onda.ndim > 1 else onda,
                        int(r["sampling_rate"]))
        return {"tipo": "audio", "archivo": "audio.wav"}

    _text_to_audio = _text_to_speech


class EntradaNoValida(ValueError):
    pass


def main() -> int:
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**evento):
        salida.write(json.dumps(evento, ensure_ascii=False) + "\n")
        salida.flush()

    peticion = json.loads(sys.stdin.readline())

    def vigilar_padre():
        sys.stdin.read()
        os._exit(4)

    threading.Thread(target=vigilar_padre, daemon=True).start()
    fase = "motor"
    try:
        inicio = time.monotonic()
        import torch
        emitir(evento="listo")
        fase = "carga"
        gpu = torch.backends.mps.is_available()
        for dispositivo in (["mps", "cpu"] if gpu else ["cpu"]):
            try:
                tareas = Tareas(peticion, dispositivo)
                tareas.cargar()
                emitir(evento="cargado", dispositivo=dispositivo, segundos=round(time.monotonic() - inicio, 2))
                fase, previo = "ejecucion", time.monotonic()
                resultado = tareas.ejecutar()
                break
            except (NotImplementedError, RuntimeError, TypeError) as error:
                # Una operación que la GPU no tiene se repite en la CPU; lo demás es un fallo del modelo.
                if dispositivo == "cpu" or not any(x in str(error) for x in ("MPS", "mps")):
                    raise
                emitir(evento="sin_gpu", motivo=str(error).splitlines()[0][:200])
                fase = "carga"
        emitir(evento="hecho", resultado=resultado, dispositivo=dispositivo,
               segundos=round(time.monotonic() - previo, 2),
               memoria_gib=round(torch.mps.driver_allocated_memory() / 1024 ** 3, 2) if dispositivo == "mps" else None)
        return 0
    except EntradaNoValida as error:
        emitir(evento="error", codigo=f"entrada_{error}", mensaje="")
        return 2
    except Exception as error:   # noqa: BLE001
        emitir(evento="error", codigo=fase, mensaje=f"{type(error).__name__}: {error}"[:400])
        return 1


if __name__ == "__main__":
    os._exit(main())
