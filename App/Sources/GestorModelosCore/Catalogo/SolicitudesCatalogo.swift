//
//  SolicitudesCatalogo.swift — construcción cerrada de entradas de `explorar` y
//  `planificar`
//
//  La UI nunca escribe proveedores, hosts, rutas ni cursores: solo elige entre
//  opciones enumeradas. El cursor es opaco y está firmado por el backend, así
//  que la página siguiente se pide con EXACTAMENTE los mismos filtros.
//

import Foundation

public enum ProveedorCatalogo: String, Sendable, CaseIterable, Identifiable {
    case hf, civitai

    public var id: String { rawValue }
    public var titulo: String {
        switch self {
        case .hf: return "Hugging Face"
        case .civitai: return "Civitai"
        }
    }
}

public enum SolicitudesCatalogo {
    /// Operación de listado con filtros locales del proveedor seleccionado.
    /// `modalidades` solo viaja en Civitai: el backend filtra por su tabla y
    /// firma el cursor con esa lista, así que la página siguiente la conserva.
    /// `soloVigentes` (Civitai) pide lo popular del último mes entre los modelos de hoy que Brida sabe usar.
    public static func buscar(
        proveedor: ProveedorCatalogo,
        consulta: String,
        cursor: String?,
        filtros: FiltrosExplorador,
        modalidades: [String] = [],
        soloVigentes: Bool = false,
        limite: Int = 30
    ) -> SolicitudExplorar {
        solicitud(proveedor: proveedor, operacion: .buscar, consulta: consulta,
                  cursor: cursor, filtros: filtros, referencia: ReferenciaExplorar(
                    repo: nil, revision: nil, ruta: nil, modeloId: nil,
                    versionId: nil, fileId: nil, sha256: nil
                  ), modalidades: modalidades, soloVigentes: soloVigentes, limite: limite)
    }

    /// Quien abre la sección ve lo de hoy; quien busca, o elige una época o un modelo base, ya sabe lo que quiere. Lo de hoy
    /// son modelos de imagen y de vídeo y lo que se les añade: con otro uso u otro tipo, la lista saldría vacía.
    public static func convieneLoVigente(consulta: String, filtros: FiltrosExplorador, modalidades: [String]) -> Bool {
        consulta.isEmpty && filtros.periodoCivitai == nil && filtros.baseModel == nil
            && modalidades.allSatisfy(["imagen", "video"].contains)
            && filtros.tipoCivitai.map(["Checkpoint", "LORA", "LoCon", "DoRA"].contains) ?? true
    }

    public static func ficha(
        proveedor: ProveedorCatalogo, item: ItemCatalogo, filtros: FiltrosExplorador,
        versionId: String? = nil
    ) -> SolicitudExplorar {
        ficha(proveedor: proveedor, id: item.id, filtros: filtros,
              revision: item.revision, versionId: versionId)
    }

    /// Solicitud de ficha directa por identificador de modelo (repo HF o id Civitai),
    /// independiente de si el elemento sigue presente en la última búsqueda.
    public static func ficha(
        proveedor: ProveedorCatalogo, id: String, filtros: FiltrosExplorador = FiltrosExplorador(),
        revision: String? = nil, versionId: String? = nil
    ) -> SolicitudExplorar {
        let referencia = ReferenciaExplorar(
            repo: proveedor == .hf ? id : nil,
            revision: proveedor == .hf ? revision : nil,
            ruta: nil,
            modeloId: proveedor == .civitai ? id : nil,
            versionId: proveedor == .civitai ? (versionId ?? revision) : nil,
            fileId: nil, sha256: nil
        )
        return solicitud(proveedor: proveedor, operacion: .ficha, consulta: nil,
                         cursor: nil, filtros: filtros, referencia: referencia)
    }

    /// Busca una versión Civitai publicada desde una receta sin pedir un modelo
    /// por texto ni construir una URL. El identificador se limita a UInt64.
    public static func fichaVersionCivitai(
        versionId: String, filtros: FiltrosExplorador = FiltrosExplorador()
    ) -> SolicitudExplorar? {
        guard let id = versionCivitaiValida(versionId) else { return nil }
        return solicitud(proveedor: .civitai, operacion: .ficha, consulta: nil,
                         cursor: nil, filtros: filtros, referencia: ReferenciaExplorar(
                            repo: nil, revision: nil, ruta: nil, modeloId: nil,
                            versionId: id, fileId: nil, sha256: nil
                         ))
    }

    /// Normaliza únicamente identificadores decimales positivos publicados por
    /// Civitai; texto libre y números fuera de rango no llegan al backend.
    public static func versionCivitaiValida(_ texto: String?) -> String? {
        guard let texto, !texto.isEmpty,
              texto.utf8.allSatisfy({ (48...57).contains($0) }),
              let valor = UInt64(texto), valor > 0 else { return nil }
        return String(valor)
    }

    public static func enums() -> SolicitudExplorar {
        solicitud(proveedor: .civitai, operacion: .enums, consulta: nil, cursor: nil,
                  filtros: FiltrosExplorador(), referencia: ReferenciaExplorar(
                    repo: nil, revision: nil, ruta: nil, modeloId: nil,
                    versionId: nil, fileId: nil, sha256: nil
                  ))
    }

    /// Repositorios por petición de `encaje`: los que el gestor mira a la vez, sin que uno espere a otro.
    public static let encajesPorPeticion = 8

    /// Si caben estos repositorios de Hugging Face y cuánto ocupa la versión que se descargaría. Con `sinVersiones` contesta
    /// antes: de los que no caben, `buscaVersion` dice que falta mirar si otra versión sí.
    public static func encaje(_ items: [ItemCatalogo], sinVersiones: Bool) -> SolicitudExplorar {
        var referencia = ReferenciaExplorar(repo: nil, revision: nil, ruta: nil, modeloId: nil,
                                            versionId: nil, fileId: nil, sha256: nil)
        referencia.repos = items.map { RepoEncaje(repo: $0.id, actualizado: $0.actualizado) }
        referencia.sinVersiones = sinVersiones ? true : nil
        return solicitud(proveedor: .hf, operacion: .encaje, consulta: nil, cursor: nil,
                         filtros: FiltrosExplorador(), referencia: referencia)
    }

    /// Misma petición con otro cursor. No se toca ningún filtro: la firma del
    /// cursor del backend queda ligada a proveedor + filtros + consulta.
    public static func conCursor(_ solicitud: SolicitudExplorar, cursor: String) -> SolicitudExplorar {
        SolicitudExplorar(
            versionContrato: solicitud.versionContrato, proveedor: solicitud.proveedor,
            operacion: solicitud.operacion, consulta: solicitud.consulta, cursor: cursor,
            limite: solicitud.limite, referencia: solicitud.referencia,
            filtrosHf: solicitud.filtrosHf, filtrosCivitai: solicitud.filtrosCivitai
        )
    }

    /// Formatos que admite `explorar` para Civitai (contrato: SafeTensor |
    /// GGUF).
    public static let formatosCivitai = ["SafeTensor", "GGUF"]

    /// Taxonomía común de `explorar` que el backend sabe filtrar en Civitai.
    public static let modalidadesCivitai = ["texto", "codigo", "imagen", "video", "audio_voz",
                                            "audio", "musica", "vector", "embeddings", "multimodal", "3d", "otro"]

    /// Solo claves de la taxonomía, sin repetir; una clave desconocida se
    /// descarta aquí y nunca llega a la consulta.
    public static func modalidadesValidas(_ valores: [String]) -> [String]? {
        var unicas: [String] = []
        for valor in valores where modalidadesCivitai.contains(valor) && !unicas.contains(valor) {
            unicas.append(valor)
        }
        return unicas.isEmpty ? nil : unicas
    }

    private static func solicitud(
        proveedor: ProveedorCatalogo, operacion: OperacionExplorar, consulta: String?,
        cursor: String?, filtros: FiltrosExplorador, referencia: ReferenciaExplorar,
        modalidades: [String] = [], soloVigentes: Bool = false, limite: Int = 30
    ) -> SolicitudExplorar {
        let HF = FiltrosHF(
            filter: nil, pipelineTag: proveedor == .hf ? filtros.tarea : nil, author: nil, gated: nil,
            // El listado HF no da bytes: el filtro de tamaño viaja como parámetros.
            numParameters: proveedor == .hf ? filtros.tamano?.parametrosHF : nil,
            sort: proveedor == .hf ? (filtros.ordenHF?.rawValue ?? OrdenHF.trendingScore.rawValue) : nil,
            direction: proveedor == .hf ? DireccionHF() : nil,
            formatos: proveedor == .hf ? dato(filtros.formato) : nil,
            cuantizacion: proveedor == .hf ? filtros.cuantizacion : nil,
            bytesMinimos: nil, bytesMaximos: nil,
            licencia: proveedor == .hf ? filtros.licencia : nil,
            cabeAhora: proveedor == .hf ? filtros.cabeAhora : nil,
            libreria: proveedor == .hf ? Self.libreriaValida(filtros.libreria) : nil,
            apps: proveedor == .hf ? Self.appsValidos(filtros.apps) : nil,
            contenidoAdultos: proveedor == .hf ? filtros.contenidoAdultosHF : nil,
            idiomas: proveedor == .hf ? Self.idiomasValidos(filtros.idiomasHF) : nil
        )
        var cv = FiltrosCivitai(
            types: proveedor == .civitai ? dato(filtros.tipoCivitai) : nil,
            baseModels: proveedor == .civitai ? dato(filtros.baseModel) : nil,
            checkpointType: proveedor == .civitai ? filtros.checkpoint : nil,
            tag: nil, username: nil,
            sort: proveedor == .civitai ? (filtros.ordenCivitai?.rawValue ?? OrdenCivitai.mostDownloaded.rawValue) : nil,
            period: proveedor == .civitai ? (filtros.periodoCivitai ?? (soloVigentes ? .month : .allTime)).rawValue : nil,
            supportsGeneration: nil,
            formatos: proveedor == .civitai ? dato(formatosCivitai.contains(filtros.formato ?? "") ? filtros.formato : nil) : nil,
            bytesMinimos: proveedor == .civitai ? filtros.tamano?.minimo : nil,
            bytesMaximos: proveedor == .civitai ? filtros.tamano?.maximo : nil,
            allowNoCredit: nil,
            allowCommercialUse: proveedor == .civitai ? filtros.permisosComerciales : [],
            allowDerivatives: nil, allowDifferentLicense: nil,
            cabeAhora: proveedor == .civitai ? filtros.cabeAhora : nil
        )
        // Al buscar se dice siempre: callarlo lo deja a la preferencia guardada. Una ficha o un hash los pide alguien que
        // ya sabe qué abre, y ahí solo se ocultan las muestras.
        if proveedor == .civitai, operacion == .buscar { cv.contenidoAdultos = filtros.contenidoAdultos }
        if proveedor == .civitai, soloVigentes { cv.vigentes = true }
        if proveedor == .civitai { cv.modalidades = modalidadesValidas(modalidades) }
        return SolicitudExplorar(
            versionContrato: VersionContrato(),
            proveedor: proveedor == .hf ? .hf : .civitai,
            operacion: operacion, consulta: consulta, cursor: cursor,
            limite: max(1, min(100, limite)), referencia: referencia,
            filtrosHf: HF, filtrosCivitai: cv
        )
    }

    /// Ejemplos iniciales de etiquetas; cualquier token seguro que acepte HF se puede añadir.
    public static let appsHFSugeridas = ["llama.cpp", "mlx-lm", "ollama"]

    /// Etiqueta de app HF como token seguro, sin limitarla a una lista de motores conocidos.
    public static func appHFValida(_ texto: String?) -> String? {
        tokenValido(texto)
    }

    /// Valida códigos ISO 639 sin depender de la locale y limita el filtro a cinco.
    public static func idiomasValidos(_ valores: [String]) -> [String]? {
        var unicos: [String] = []
        for bruto in valores {
            let valor = bruto.trimmingCharacters(in: .whitespacesAndNewlines)
            guard valor == "multilingual" || ((2...3).contains(valor.utf8.count)
                && valor.utf8.allSatisfy { (97...122).contains($0) }) else { continue }
            if valor == "multilingual" { return [valor] }
            if !unicos.contains(valor) { unicos.append(valor) }
            if unicos.count == 5 { break }
        }
        return unicos.isEmpty ? nil : unicos
    }

    private static func dato(_ valor: String?) -> [String]? {
        guard let valor, !valor.isEmpty else { return nil }
        return [valor]
    }

    /// `[A-Za-z0-9][A-Za-z0-9._-]{0,39}`; evita enviar controles o parámetros libres al Hub.
    private static func tokenValido(_ texto: String?) -> String? {
        guard let texto, texto.utf8.count <= 40, let primero = texto.unicodeScalars.first,
              (primero.value >= 48 && primero.value <= 57)
                || (primero.value >= 65 && primero.value <= 90)
                || (primero.value >= 97 && primero.value <= 122)
        else { return nil }
        let permitidos = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return texto.unicodeScalars.allSatisfy { permitidos.contains($0) } ? texto : nil
    }

    private static func libreriaValida(_ texto: String?) -> String? {
        tokenValido(texto)
    }

    private static func appsValidos(_ valor: [String]?) -> [String]? {
        guard let valor else { return nil }
        let validos = Array(Set(valor.compactMap(appHFValida))).sorted()
        return validos.isEmpty ? nil : validos
    }
}
