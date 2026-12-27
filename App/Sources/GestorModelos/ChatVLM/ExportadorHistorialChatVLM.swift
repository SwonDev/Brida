//
//  ExportadorHistorialChatVLM.swift — formato portátil para el historial del chat.
//

import Foundation
import GestorModelosCore

enum ErrorExportacionHistorialVLM: Error, Equatable {
    case documentoDemasiadoGrande
    case tipoNoCompatible
    case versionNoCompatible
    case camposPrivadosNoPermitidos
    case documentoInvalido
}

struct EntradaExportacionHistorialVLM: Codable, Sendable {
    let conversacion: ConversacionRespaldoBrida
    let harness: String?
}

struct DocumentoExportacionHistorialVLM: Codable, Sendable {
    let tipo: String
    let version: Int
    let carpetaNombre: String?
    let conversaciones: [EntradaExportacionHistorialVLM]
}

enum ExportadorHistorialChatVLM {
    static let tipo = "brida.historial-chat"
    static let version = 1
    static let limiteDocumento = 32 * 1024 * 1024
    static let limiteConversaciones = 2_000
    static let limiteMensajes = 20_000
    private static let limiteTextoMensaje = 100_000
    private static let camposPrivados = Set(["ruta", "rutalocal", "rutacompleta", "bookmark", "bookmarkdata", "bookmarks"])

    static func json(conversaciones: [ConversacionVLM], carpetaNombre: String? = nil) throws -> Data {
        guard conversaciones.count <= limiteConversaciones,
              Set(conversaciones.map(\.id)).count == conversaciones.count,
              carpetaNombre == nil || CarpetaConversacionesVLM.nombreNormalizado(carpetaNombre!) == carpetaNombre else {
            throw ErrorExportacionHistorialVLM.documentoInvalido
        }
        let entradas = conversaciones.map { original -> EntradaExportacionHistorialVLM in
            var visible = original
            visible.mensajes = original.mensajes.filter(\.visibleEnChat)
            return EntradaExportacionHistorialVLM(
                conversacion: RepositorioRespaldoBrida.sanearConversacion(visible),
                harness: original.harness
            )
        }
        let totalMensajes = entradas.reduce(0) { $0 + $1.conversacion.mensajes.count }
        guard totalMensajes <= limiteMensajes,
              entradas.allSatisfy({ entrada in
                  conversacionValida(entrada.conversacion, harness: entrada.harness)
              }) else {
            throw ErrorExportacionHistorialVLM.documentoInvalido
        }
        let documento = DocumentoExportacionHistorialVLM(
            tipo: tipo,
            version: version,
            carpetaNombre: carpetaNombre,
            conversaciones: entradas
        )
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        codificador.dateEncodingStrategy = .iso8601
        let datos = try codificador.encode(documento)
        guard datos.count <= limiteDocumento else { throw ErrorExportacionHistorialVLM.documentoDemasiadoGrande }
        return datos
    }

    static func markdown(conversaciones: [ConversacionVLM], carpetaNombre: String? = nil) -> String {
        let fecha = ISO8601DateFormatter()
        var lineas = [TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.001"), ""]
        if let carpetaNombre {
            lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.002", String(describing: (carpetaNombre))))
            lineas.append("")
        }
        for (indice, conversacion) in conversaciones.enumerated() {
            if indice > 0 { lineas.append("") }
            lineas.append("## \(conversacion.titulo)")
            lineas.append("")
            lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.003", String(describing: (fecha.string(from: conversacion.actualizada)))))
            lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.004", String(describing: (NombreModelo.presentable(conversacion.modelo)))))
            lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.005", String(describing: (HarnessChat.titulo(conversacion.harness.flatMap(HarnessChat.init(rawValue:)))))))
            if !conversacion.etiquetas.isEmpty {
                lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.009", String(describing: (conversacion.etiquetas.joined(separator: ", ")))))
            }
            lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.010", String(describing: (conversacion.mensajes.filter(\.visibleEnChat).count))))
            for mensaje in conversacion.mensajes where mensaje.visibleEnChat {
                lineas.append("")
                lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.006", String(describing: (mensaje.rol == .usuario ? TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.013") : TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.014")))))
                lineas.append("")
                if !mensaje.texto.isEmpty { lineas.append(mensaje.texto) }
                for imagen in mensaje.imagenes {
                    lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.007", String(describing: (mensaje.texto.isEmpty ? "" : "\n")), String(describing: (imagen.nombre))))
                }
                for documento in mensaje.documentos {
                    lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.008", String(describing: (documento.etiquetaTipo)), String(describing: (documento.nombre))))
                    lineas.append(documento.contenido)
                }
                if let busqueda = mensaje.busqueda, !busqueda.fuentes.isEmpty {
                    lineas.append("")
                    lineas.append(TextosZona02a.t("chat.internet.fuentes", busqueda.consulta))
                    for (numero, fuente) in busqueda.fuentes.enumerated() {
                        lineas.append("\(numero + 1). \(fuente.titulo) <\(fuente.url)>")
                    }
                }
                if let razonamiento = mensaje.razonamiento, !razonamiento.isEmpty {
                    lineas.append("")
                    lineas.append(TextosZona02a.t("zona02a.chatvlmexportadorhistorialchatvl.011", String(describing: (razonamiento))))
                }
            }
        }
        return lineas.joined(separator: "\n") + "\n"
    }

    static func conversacionesDeCarpeta(
        _ carpeta: CarpetaConversacionesVLM,
        en conversaciones: [ConversacionVLM]
    ) -> [ConversacionVLM] {
        conversaciones.filter { $0.carpetaID == carpeta.id }
    }

    static func decodificar(_ datos: Data) throws -> DocumentoExportacionHistorialVLM {
        guard datos.count <= limiteDocumento else { throw ErrorExportacionHistorialVLM.documentoDemasiadoGrande }
        let objeto: Any
        do {
            objeto = try JSONSerialization.jsonObject(with: datos)
        } catch {
            throw ErrorExportacionHistorialVLM.documentoInvalido
        }
        try comprobarCamposPrivados(objeto)
        guard let raiz = objeto as? [String: Any], raiz["tipo"] as? String == tipo else {
            throw ErrorExportacionHistorialVLM.tipoNoCompatible
        }
        guard raiz["version"] as? Int == version else {
            throw ErrorExportacionHistorialVLM.versionNoCompatible
        }
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .iso8601
        let documento: DocumentoExportacionHistorialVLM
        do {
            documento = try decodificador.decode(DocumentoExportacionHistorialVLM.self, from: datos)
        } catch {
            throw ErrorExportacionHistorialVLM.documentoInvalido
        }
        guard documento.conversaciones.count <= limiteConversaciones,
              documento.carpetaNombre == nil
                || CarpetaConversacionesVLM.nombreNormalizado(documento.carpetaNombre!) == documento.carpetaNombre,
              Set(documento.conversaciones.map(\.conversacion.id)).count == documento.conversaciones.count else {
            throw ErrorExportacionHistorialVLM.documentoInvalido
        }
        var totalMensajes = 0
        for entrada in documento.conversaciones {
            let conv = entrada.conversacion
            totalMensajes += conv.mensajes.count
            guard conversacionValida(conv, harness: entrada.harness),
                  totalMensajes <= limiteMensajes else {
                throw ErrorExportacionHistorialVLM.documentoInvalido
            }
        }
        return documento
    }

    static func conversacionesImportadas(desde documento: DocumentoExportacionHistorialVLM, carpetaID: UUID?) -> [ConversacionVLM] {
        documento.conversaciones.map { entrada in
            let respaldo = entrada.conversacion
            var importada = ConversacionVLM(
                id: UUID(),
                titulo: respaldo.titulo,
                tituloManual: respaldo.tituloManual,
                creada: respaldo.creada,
                actualizada: respaldo.actualizada,
                modelo: respaldo.modelo,
                razonamiento: RazonamientoVLM(rawValue: respaldo.razonamiento) ?? .off,
                mensajes: respaldo.mensajes.map { mensaje in
                    MensajeConversacionVLM(
                        id: UUID(),
                        rol: RolConversacionVLM(rawValue: mensaje.rol) ?? .usuario,
                        texto: mensaje.texto,
                        creado: mensaje.creado,
                        imagenes: mensaje.imagenes.map {
                            ReferenciaImagenConversacionVLM(ruta: "", nombre: $0.nombre, mime: $0.mime)
                        },
                        // De un archivo solo entra como dicho por la persona lo que va marcado así.
                        documentos: dichoAparte(mensaje).map {
                            AdjuntoDocumentoConversacionVLM(nombre: TextosZona02a.t("chat.texto-largo.nombre"), tipo: .texto,
                                                            contenido: $0.contenido, esMensaje: true)
                        },
                        razonamiento: mensaje.razonamiento,
                        truncado: mensaje.truncado,
                        metricas: mensaje.metricas.map {
                            MetricasRespuestaVLM(
                                primerTokenS: $0.ttftMs.map { $0 / 1_000 },
                                tokensSalida: $0.tokensSalida,
                                decodeTokS: $0.tokPorSegundo,
                                memoriaModeloGib: $0.memoriaGib
                            )
                        },
                        detenido: mensaje.detenido,
                        busqueda: mensaje.busqueda
                    )
                },
                fijada: respaldo.fijada,
                carpetaID: carpetaID,
                harness: entrada.harness
            )
            // El archivo pudo escribirlo cualquiera.
            importada.leyoDeFuera = true
            return importada
        }
    }

    private static func comprobarCamposPrivados(_ valor: Any) throws {
        var pendientes: [(valor: Any, profundidad: Int)] = [(valor, 0)]
        while let actual = pendientes.popLast() {
            guard actual.profundidad <= 64 else { throw ErrorExportacionHistorialVLM.documentoInvalido }
            if let diccionario = actual.valor as? [String: Any] {
                for (clave, valorAnidado) in diccionario {
                    let normalizada = clave.lowercased().filter { $0.isLetter || $0.isNumber }
                    guard !camposPrivados.contains(normalizada) else {
                        throw ErrorExportacionHistorialVLM.camposPrivadosNoPermitidos
                    }
                    pendientes.append((valorAnidado, actual.profundidad + 1))
                }
            } else if let elementos = actual.valor as? [Any] {
                pendientes.append(contentsOf: elementos.map { ($0, actual.profundidad + 1) })
            }
        }
    }

    private static func tituloValido(_ valor: String) -> Bool {
        !valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && valor.count <= ConversacionVLM.limiteTitulo
    }

    private static func conversacionValida(_ conversacion: ConversacionRespaldoBrida, harness: String?) -> Bool {
        tituloValido(conversacion.titulo)
            && cadenaValida(conversacion.modelo, maximo: 200)
            && RazonamientoVLM(rawValue: conversacion.razonamiento) != nil
            && (harness.map { cadenaValida($0, maximo: 80) } ?? true)
            && conversacion.mensajes.allSatisfy(mensajeValido)
    }

    private static func cadenaValida(_ valor: String, maximo: Int) -> Bool {
        !valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && valor.count <= maximo
            && !valor.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func dichoAparte(_ mensaje: MensajeConversacionRespaldo) -> [DocumentoMensajeRespaldo] {
        guard mensaje.rol == RolConversacionVLM.usuario.rawValue else { return [] }
        return (mensaje.extras?.documentos ?? []).filter { $0.esMensaje == true }
    }

    private static func mensajeValido(_ mensaje: MensajeConversacionRespaldo) -> Bool {
        guard ["usuario", "modelo"].contains(mensaje.rol), mensaje.texto.count <= limiteTextoMensaje,
              (mensaje.razonamiento?.count ?? 0) <= limiteTextoMensaje,
              mensaje.imagenes.count <= 4,
              dichoAparte(mensaje).count <= 1,
              dichoAparte(mensaje).allSatisfy({ $0.contenido.count <= LimitesTextoChatVLM.maximo }),
              mensaje.imagenes.allSatisfy({ imagen in
                  !imagen.nombre.isEmpty && imagen.nombre.count <= 255
                      && !imagen.nombre.contains("/") && !imagen.nombre.contains("\\")
                      && ["image/png", "image/jpeg", "image/webp", "image/heic", "image/heif"].contains(imagen.mime.lowercased())
              }) else { return false }
        if let busqueda = mensaje.busqueda {
            guard busqueda.consulta.count <= 1_000, busqueda.fuentes.count <= 20, (busqueda.fallo?.count ?? 0) <= 1_000,
                  busqueda.fuentes.allSatisfy({
                      $0.enlace != nil && $0.titulo.count <= 500 && ($0.fecha?.count ?? 0) <= 40 && $0.fragmento == nil
                  }) else { return false }
        }
        if let metricas = mensaje.metricas {
            for valor in [metricas.ttftMs, metricas.tokPorSegundo, metricas.memoriaGib].compactMap({ $0 }) {
                guard valor.isFinite, valor >= 0, valor <= 1_000_000 else { return false }
            }
            if let tokens = metricas.tokensSalida, !(0...10_000_000).contains(tokens) { return false }
        }
        return true
    }
}
