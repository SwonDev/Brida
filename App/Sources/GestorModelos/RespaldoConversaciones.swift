//
//  RespaldoConversaciones.swift — las conversaciones de ida y vuelta a la copia de seguridad
//
//  `paraCopia` lleva todo lo que la persona tiene en una conversación. Fuera quedan solo la ruta y el permiso de acceso de
//  cada imagen, que no valen en otro Mac: viaja su nombre, y las pegadas en el chat van enteras aparte. `sanearConversacion` es lo que se comparte al exportar un chat o
//  un proyecto, sin instrucciones, persona ni documentos.
//

import Foundation
import GestorModelosCore

extension RepositorioRespaldoBrida {
    static func paraCopia(_ conv: ConversacionVLM) -> ConversacionRespaldoBrida {
        var copia = sanearConversacion(conv)
        copia.mensajes = conv.mensajes.map(paraCopia)
        copia.extras = extras(de: conv)
        return copia
    }

    private static func paraCopia(_ mensaje: MensajeConversacionVLM) -> MensajeConversacionRespaldo {
        var copia = sanearMensaje(mensaje)
        copia.metricas = nil   // van enteras en los extras
        copia.extras = ExtrasMensajeRespaldo(
            documentos: mensaje.documentos.map {
                DocumentoMensajeRespaldo(id: $0.id, nombre: $0.nombre, tipo: $0.tipo.rawValue, contenido: $0.contenido, esMensaje: $0.esMensaje)
            },
            interno: mensaje.interno, consultaInternet: mensaje.consultaInternet, metricas: mensaje.metricas,
            idsImagenes: mensaje.imagenes.map(\.id), pasos: mensaje.pasos, dicho: mensaje.dicho, modelo: mensaje.modelo,
            versiones: mensaje.versiones.map { VersionesMensajeRespaldo(otras: $0.otras.map { $0.map(paraCopia) }, actual: $0.actual) })
        return copia
    }

    private static func extras(de conv: ConversacionVLM) -> ExtrasConversacionRespaldo {
        ExtrasConversacionRespaldo(
            etiquetas: conv.etiquetas,
            comparacion: conv.comparacion.map { comparacion in
                ComparacionRespaldo(prompt: comparacion.prompt, columnas: comparacion.columnas.map {
                    ColumnaComparacionRespaldo(
                        id: $0.id, modeloId: $0.modeloId, perfilClave: $0.perfilClave, perfilTitulo: $0.perfilTitulo,
                        texto: $0.texto, razonamiento: $0.razonamiento, detenida: $0.detenida, truncada: $0.truncada,
                        // El fallo de un motor puede nombrar carpetas de este Mac.
                        error: $0.error.map { DiagnosticoBrida.redactar($0) },
                        metricas: $0.metricas, voto: $0.voto.rawValue, nota: $0.nota)
                })
            },
            ajustes: conv.ajustesChat.map {
                AjustesChatRespaldo(instrucciones: $0.systemPrompt, temperatura: $0.temperature, topP: $0.topP, maxTokens: $0.maxTokens)
            },
            ramaDe: conv.ramaDe, personaID: conv.personaID, memoriaActiva: conv.memoriaActiva)
    }

    /// Lo que se comparte de una conversación: su historial, sin rutas ni permisos de acceso.
    static func sanearConversacion(_ conv: ConversacionVLM) -> ConversacionRespaldoBrida {
        ConversacionRespaldoBrida(
            id: conv.id, titulo: conv.titulo, tituloManual: conv.tituloManual, creada: conv.creada,
            actualizada: conv.actualizada, modelo: conv.modelo, razonamiento: conv.razonamiento.rawValue,
            mensajes: conv.mensajes.map(sanearMensaje), fijada: conv.fijada, carpetaID: conv.carpetaID, harness: conv.harness)
    }

    private static func sanearMensaje(_ mensaje: MensajeConversacionVLM) -> MensajeConversacionRespaldo {
        var copia = MensajeConversacionRespaldo(
            id: mensaje.id, rol: mensaje.rol.rawValue, texto: mensaje.texto, creado: mensaje.creado,
            imagenes: mensaje.imagenes.map { ImagenConversacionRespaldo(nombre: $0.nombre, mime: $0.mime) },
            razonamiento: mensaje.razonamiento, truncado: mensaje.truncado,
            metricas: mensaje.metricas.map {
                MetricasMensajeRespaldo(ttftMs: $0.primerTokenS.map { $0 * 1000 }, tokPorSegundo: $0.decodeTokS,
                                        tokensSalida: $0.tokensSalida, memoriaGib: $0.memoriaModeloGib)
            },
            detenido: mensaje.detenido, busqueda: mensaje.busqueda)
        // Lo que no cabía en el mensaje también lo escribió la persona. Los documentos, no.
        let dicho = mensaje.rol == .usuario ? mensaje.documentos.filter { $0.esMensaje == true } : []
        if !dicho.isEmpty {
            copia.extras = ExtrasMensajeRespaldo(
                documentos: dicho.map {
                    DocumentoMensajeRespaldo(id: $0.id, nombre: $0.nombre, tipo: $0.tipo.rawValue, contenido: $0.contenido, esMensaje: true)
                },
                interno: nil, consultaInternet: nil, metricas: nil, idsImagenes: [])
        }
        return copia
    }

    /// La conversación de la copia lista para guardarse aquí. De la que ya hubiera con la misma identidad (`previa`) se
    /// conservan las imágenes, los textos cuyas claves tapó la copia y, si la copia es anterior a la v4, lo que no llevaba.
    /// `personas` dice qué persona de aquí es la de la copia cuando se llaman igual.
    static func hidratarConversacion(_ conv: ConversacionRespaldoBrida, previa: ConversacionVLM? = nil,
                                     carpetasPermitidas: Set<UUID> = [], personas: [UUID: UUID] = [:]) throws -> ConversacionVLM {
        let mensajesPrevios = Dictionary((previa?.mensajes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        let imagenesPrevias = previa?.mensajesConVersiones.flatMap(\.imagenes) ?? []
        var final = ConversacionVLM(
            id: conv.id, titulo: conv.titulo, tituloManual: conv.tituloManual, creada: conv.creada,
            actualizada: conv.actualizada, modelo: conv.modelo, razonamiento: RazonamientoVLM(rawValue: conv.razonamiento) ?? .off,
            mensajes: try conv.mensajes.map { try hidratar($0, previo: mensajesPrevios[$0.id], imagenes: imagenesPrevias) },
            fijada: conv.fijada, carpetaID: conv.carpetaID.flatMap { carpetasPermitidas.contains($0) ? $0 : nil },
            harness: conv.harness)
        if let previa, try ClavesEnRespaldo.esLoMismo(conv.titulo, que: previa.titulo) { final.titulo = previa.titulo }

        let conservar = try conv.extras.map { copia in
            try previa.map { try ClavesEnRespaldo.esLoMismo(copia, que: extras(de: $0)) } ?? false
        } ?? true
        if conservar, let previa {
            final.etiquetas = previa.etiquetas
            final.comparacion = previa.comparacion
            final.ajustesChat = previa.ajustesChat
            final.ramaDe = previa.ramaDe
            final.personaID = previa.personaID
            final.memoriaActiva = previa.memoriaActiva
        } else if let extras = conv.extras {
            final.etiquetas = extras.etiquetas
            final.comparacion = extras.comparacion.map(comparacion)
            final.ajustesChat = extras.ajustes.map {
                AjustesConversacionChatVLM(systemPrompt: $0.instrucciones, temperature: $0.temperatura, topP: $0.topP, maxTokens: $0.maxTokens)
            }
            if let copia = extras.ajustes?.instrucciones, let deAqui = previa?.ajustesChat?.systemPrompt,
               try ClavesEnRespaldo.esLoMismo(copia, que: deAqui) { final.ajustesChat?.systemPrompt = deAqui }
            final.ramaDe = extras.ramaDe
            final.personaID = extras.personaID.map { personas[$0] ?? $0 }
            final.memoriaActiva = extras.memoriaActiva
        }
        // Lo que no estaba en este Mac viene de un archivo, que pudo escribir cualquiera.
        final.leyoDeFuera = previa.map {
            $0.leyoDeFuera || $0.mensajes != final.mensajes || $0.ajustesChat != final.ajustesChat || $0.personaID != final.personaID
                || $0.memoriaActiva != final.memoriaActiva
        } ?? true
        final.vioLoPrivado = previa?.vioLoPrivado ?? false
        return final
    }

    private static func hidratar(_ copia: MensajeConversacionRespaldo, previo: MensajeConversacionVLM?,
                                 imagenes previas: [ReferenciaImagenConversacionVLM]) throws -> MensajeConversacionVLM {
        if let previo, try ClavesEnRespaldo.esLoMismo(copia, que: paraCopia(previo)) { return previo }
        let ids = copia.extras?.idsImagenes ?? []
        let imagenes = copia.imagenes.enumerated().map { indice, imagen in
            func esEsta(_ local: ReferenciaImagenConversacionVLM) -> Bool { local.nombre == imagen.nombre && local.mime == imagen.mime }
            return previo?.imagenes.first(where: esEsta) ?? previas.first(where: esEsta)
                ?? ReferenciaImagenConversacionVLM(id: ids.indices.contains(indice) ? ids[indice] : UUID(), ruta: "",
                                                   nombre: imagen.nombre, mime: imagen.mime)
        }
        let rol = RolConversacionVLM(rawValue: copia.rol) ?? .usuario
        let puedeSerInterno = esDelChat(copia) || previo.map { $0.interno == true && esIgual(copia, que: paraCopia($0)) } ?? false
        guard let extras = copia.extras else {
            return MensajeConversacionVLM(
                id: copia.id, rol: rol, texto: copia.texto, creado: copia.creado, imagenes: imagenes,
                documentos: previo?.documentos ?? [], razonamiento: copia.razonamiento, truncado: copia.truncado,
                metricas: copia.metricas.map {
                    MetricasRespuestaVLM(primerTokenS: $0.ttftMs.map { $0 / 1000 }, tokensSalida: $0.tokensSalida,
                                         decodeTokS: $0.tokPorSegundo, memoriaModeloGib: $0.memoriaGib)
                },
                detenido: copia.detenido, interno: puedeSerInterno ? true : nil,
                consultaInternet: previo?.consultaInternet, busqueda: copia.busqueda, pasos: previo?.pasos, dicho: previo?.dicho,
                modelo: previo?.modelo, versiones: previo?.versiones)
        }
        return MensajeConversacionVLM(
            id: copia.id, rol: rol, texto: copia.texto, creado: copia.creado, imagenes: imagenes,
            documentos: extras.documentos.map {
                AdjuntoDocumentoConversacionVLM(id: $0.id, nombre: $0.nombre, tipo: TipoAdjuntoDocumentoChatVLM(rawValue: $0.tipo) ?? .texto,
                                                contenido: $0.contenido, esMensaje: $0.esMensaje)
            },
            razonamiento: copia.razonamiento, truncado: copia.truncado, metricas: extras.metricas, detenido: copia.detenido,
            interno: extras.interno == true && !puedeSerInterno ? nil : extras.interno, consultaInternet: extras.consultaInternet, busqueda: copia.busqueda,
            pasos: extras.pasos, dicho: extras.dicho ?? previo?.dicho, modelo: extras.modelo ?? previo?.modelo,
            versiones: try versiones(extras.versiones, previo: previo, imagenes: previas) ?? previo?.versiones)
    }

    /// Lo que no se ve se comprueba igual que lo que se ve: se puede volver a ello con un clic.
    private static func versiones(_ copia: VersionesMensajeRespaldo?, previo: MensajeConversacionVLM?,
                                  imagenes: [ReferenciaImagenConversacionVLM]) throws -> VersionesMensajeVLM? {
        guard let copia else { return nil }
        let previas = previo?.versiones?.otras ?? []
        let otras = try copia.otras.enumerated().map { indice, cola in
            let suya = previas.indices.contains(indice) ? previas[indice] : []
            return try cola.map { mensaje in
                try hidratar(mensaje, previo: suya.first { $0.id == mensaje.id }, imagenes: imagenes)
            }
        }
        let versiones = VersionesMensajeVLM(otras: otras, actual: copia.actual)
        return versiones.seEntienden ? versiones : nil
    }

    /// Un mensaje interno no se ve y el modelo sí lo lee, así que no basta con que lo diga el archivo, que cualquiera puede
    /// haber escrito: tiene que ser entero uno de los que manda el chat, sin nada adjunto, o serlo ya aquí. Si no, se enseña.
    private static func esDelChat(_ copia: MensajeConversacionRespaldo) -> Bool {
        copia.rol == RolConversacionVLM.usuario.rawValue && SeguimientoChatVLM.esAutomatico(copia.texto) && copia.imagenes.isEmpty
            && copia.razonamiento == nil && copia.busqueda == nil && (copia.extras?.documentos ?? []).isEmpty
            && copia.extras?.consultaInternet == nil
    }

    private static func esIgual(_ copia: MensajeConversacionRespaldo, que local: MensajeConversacionRespaldo) -> Bool {
        copia.rol == local.rol && copia.texto == local.texto && copia.imagenes == local.imagenes
            && copia.razonamiento == local.razonamiento && copia.busqueda == local.busqueda
            && (copia.extras == nil || copia.extras?.documentos == local.extras?.documentos
                && copia.extras?.consultaInternet == local.extras?.consultaInternet)
    }

    private static func comparacion(_ copia: ComparacionRespaldo) -> RegistroComparacionVLM {
        RegistroComparacionVLM(prompt: copia.prompt, columnas: copia.columnas.map {
            RegistroColumnaComparacionVLM(
                id: $0.id, modeloId: $0.modeloId, perfilClave: $0.perfilClave, perfilTitulo: $0.perfilTitulo, texto: $0.texto,
                razonamiento: $0.razonamiento, detenida: $0.detenida, truncada: $0.truncada, error: $0.error, metricas: $0.metricas,
                voto: VotoColumnaComparacion(rawValue: $0.voto) ?? .ninguno, nota: $0.nota)
        })
    }
}

/// Los mensajes que el chat manda por su cuenta. Las copias anteriores a la v4 no decían cuáles eran, pero su texto es fijo.
enum SeguimientoChatVLM {
    static let claves = [
        "zona02a.chatvlmalmacenchatvlmswift.038",
        "zona02a.chatvlmrazonamientochatvlmswift.001",
        "zona02a.chatvlmrazonamientochatvlmswift.002",
    ]
    private static let textos = Set(["es", "en", "zh-Hans"].map(Locale.init(identifier:)).flatMap { idioma in
        claves.map { TextosZona02a.t($0, locale: idioma) }
    })

    static func esAutomatico(_ texto: String) -> Bool { textos.contains(texto) }
}
