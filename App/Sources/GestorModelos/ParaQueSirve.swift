//
//  ParaQueSirve.swift — qué hace un modelo, en una frase
//
//  Sale de la tarea o de la modalidad que publica el gestor, nunca del nombre. Las filas de los
//  exploradores y los recomendados dicen lo mismo con las mismas palabras.
//

import GestorModelosCore

enum ParaQueSirve {
    static func frase(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> String {
        if item.rolHF == "draft" { return texto("para-que.acelerador") }
        if proveedor == .civitai, let clave = porTipo[item.tipo ?? ""] { return texto(clave) }
        if item.subtipoB21 == "ocr" { return texto("para-que.leer-imagen") }
        if let clave = item.tarea.flatMap({ porTarea[$0] }) {
            // Un modelo de texto que su autor dedica a programar se presenta por lo que mejor hace.
            return texto(clave == "para-que.texto" && item.modalidad == "codigo" ? "para-que.codigo" : clave)
        }
        return frase(modalidad: item.modalidad)
    }

    /// Lo que se puede decir de un modelo del que quizá aún no se ha leído nada: que su autor no lo cuente no se afirma sin haberlo mirado.
    static func siSeSabe(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> String? {
        let sinLeer = item.tarea == nil && item.tipo == nil && item.descargas == nil
        return sinLeer && porModalidad[item.modalidad ?? ""] == nil ? nil : frase(item, proveedor: proveedor)
    }

    /// Los recomendados son de lenguaje: lo que añaden es entender imágenes.
    static func frase(_ candidato: CandidatoRecomendacion) -> String {
        let clave = ModalidadesDeclaradas.primera(ModalidadesDeclaradas.claves(candidato: candidato))
        if candidato.vision, clave == nil || clave == "texto" || clave == "multimodal" { return texto("para-que.vision") }
        return frase(modalidad: clave ?? "texto")
    }

    /// Un modelo de este Mac. Los del catálogo del chat conversan aunque ningún motor haya dicho aún su modalidad.
    static func frase(_ fila: FilaModelo, modalidad: String? = nil) -> String {
        if let clave = porFuncion[fila.ejecucion?.funcion ?? ""] { return texto(clave) }
        let declarada = (modalidad ?? ModalidadesDeclaradas.primera(fila.modalidades)).flatMap { porModalidad[$0] == nil ? nil : $0 }
        return frase(modalidad: declarada ?? (fila.cargaManual ? (fila.modelo.vision ? "multimodal" : "texto") : nil))
    }

    static func frase(modalidad: String?) -> String { texto(porModalidad[modalidad ?? ""] ?? "para-que.otro") }

    private static func texto(_ clave: String) -> String { TextosZona02d.t(clave) }

    /// Lo que hace con él la función de Brida que lo usa.
    private static let porFuncion = ["asistente": "para-que.hablar", "dictado": "para-que.transcribir"]

    private static let porModalidad = [
        "texto": "para-que.texto", "codigo": "para-que.codigo", "multimodal": "para-que.vision",
        "imagen": "para-que.imagen", "video": "para-que.video",
        "audio_voz": "para-que.voz", "audio": "para-que.audio", "musica": "para-que.musica",
        "embeddings": "para-que.embeddings",
        "sfx": "para-que.audio", "decision": "para-que.clasificar", "vector": "para-que.vector", "3d": "para-que.3d",
    ]

    private static let porTarea = [
        "text-generation": "para-que.texto", "text2text-generation": "para-que.texto",
        "summarization": "para-que.texto",
        "question-answering": "para-que.texto", "translation": "para-que.traducir", "any-to-any": "para-que.vision",
        "image-text-to-text": "para-que.vision", "video-text-to-text": "para-que.vision",
        "visual-question-answering": "para-que.vision",
        "document-question-answering": "para-que.vision", "image-to-text": "para-que.leer-imagen",
        "text-to-image": "para-que.imagen", "unconditional-image-generation": "para-que.imagen",
        "image-to-image": "para-que.editar-imagen", "image-text-to-image": "para-que.editar-imagen",
        "depth-estimation": "para-que.analizar-imagen", "image-classification": "para-que.analizar-imagen",
        "image-feature-extraction": "para-que.analizar-imagen", "image-segmentation": "para-que.analizar-imagen",
        "keypoint-detection": "para-que.analizar-imagen", "mask-generation": "para-que.analizar-imagen",
        "object-detection": "para-que.analizar-imagen", "zero-shot-image-classification": "para-que.analizar-imagen",
        "zero-shot-object-detection": "para-que.analizar-imagen",
        "text-to-video": "para-que.video", "image-to-video": "para-que.video",
        "image-text-to-video": "para-que.video",
        "video-to-video": "para-que.video", "video-classification": "para-que.analizar-video",
        "text-to-speech": "para-que.voz", "automatic-speech-recognition": "para-que.transcribir",
        "text-ranking": "para-que.reordenar", "feature-extraction": "para-que.embeddings",
        "sentence-similarity": "para-que.embeddings",
        "text-classification": "para-que.clasificar", "zero-shot-classification": "para-que.clasificar",
        "text-to-3d": "para-que.3d", "image-to-3d": "para-que.3d",
    ]

    /// Civitai publica también lo que se suma a un modelo, que solo no hace nada.
    private static let porTipo = [
        "LORA": "para-que.adaptador", "LoCon": "para-que.adaptador", "DoRA": "para-que.adaptador",
        "TextualInversion": "para-que.adaptador",
        "Hypernetwork": "para-que.adaptador", "Controlnet": "para-que.control", "VAE": "para-que.vae",
        "Upscaler": "para-que.ampliar",
        "MotionModule": "para-que.movimiento", "Workflows": "para-que.receta", "ComfyWorkflows": "para-que.receta",
    ]
}
