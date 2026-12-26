//
//  TextoSobreElDibujoTests.swift — nada que se lea va directamente sobre el dibujo del fondo
//
//  Se cambia el dibujo por un color liso que no usa ningún estilo y se mira qué hay detrás de cada texto.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Texto y dibujo del fondo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TextoSobreElDibujoTests {
    /// Los que tienen un dibujo de filo duro: cuadros, puntos, bandas.
    nonisolated static let conTrama: [TemaBrida] = [.tinta, .cartucho, .fosforo]
    /// Bajo la cabecera el dibujo se retira solo: el título y su frase van sobre liso.
    static let cabecera: CGFloat = 176

    /// Los textos con el marcador detrás, con el sitio donde están.
    static func sueltos(_ escena: EscenaArmazon, desde cabecera: CGFloat = TextoSobreElDibujoTests.cabecera) throws -> [String] {
        let mapa = try #require(escena.host.bitmapImageRepForCachingDisplay(in: escena.host.bounds))
        escena.host.cacheDisplay(in: escena.host.bounds, to: mapa)
        let escala = CGFloat(mapa.pixelsWide) / escena.ancho
        return escena.nodos().filter { ["AXStaticText", "AXHeading", "AXLink", "AXButton", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox"].contains($0.rol) && !$0.texto.isEmpty }.compactMap { nodo in
            // El árbol mide desde abajo; la imagen, desde arriba.
            let zona = NSRect(x: nodo.visible.minX, y: escena.alto - nodo.visible.maxY, width: nodo.visible.width, height: nodo.visible.height)
            // En el filo de abajo la página entera se funde, el texto con su caja: ahí no se lee nada.
            guard zona.minY < escena.alto - FundidoBordesBrida.largo else { return nil }
            guard zona.width > 4, zona.height > 4, zona.minX > Estilo.anchoNavegador, zona.minY > cabecera else { return nil }
            var marcados = 0, vistos = 0
            for fila in stride(from: zona.minY + 1, to: zona.maxY - 1, by: 2) {
                for columna in stride(from: zona.minX + 1, to: zona.maxX - 1, by: 3) {
                    guard let color = mapa.colorAt(x: Int(columna * escala), y: Int(fila * escala))?.usingColorSpace(.sRGB) else { continue }
                    vistos += 1
                    if color.redComponent > 0.8, color.greenComponent < 0.35, color.blueComponent > 0.8 { marcados += 1 }
                }
            }
            return vistos > 0 && Double(marcados) / Double(vistos) > 0.3 ? "«\(nodo.texto.prefix(60))» en \(zona.integral)" : nil
        }
    }

    @Test("En los estilos con trama, ningún texto de ninguna sección se lee sobre ella", arguments: Seccion.todas.map(\.id))
    func secciones(seccion: String) async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        var fallos: [String] = []
        for base in Self.conTrama {
            let escena = EscenaArmazon(seccion: seccion, ancho: 1280, alto: 800, marcador: Color(red: 1, green: 0, blue: 1))
            defer { escena.cerrar() }
            TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(base))
            await escena.asentar(350)
            #expect(escena.nodos().count > 20)
            fallos += try Self.sueltos(escena).map { "\(base.rawValue): \($0)" }
        }
        #expect(fallos.isEmpty, "\(seccion)\n\(fallos.joined(separator: "\n"))")
    }

    @Test("Ni «Filtros» ni «Orden» en la Galería, que solo salen con algo que filtrar")
    func filtrosDeLaGaleria() async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        for base in Self.conTrama {
            let escena = EscenaArmazon(seccion: "galeria", ancho: 1280, alto: 800, marcador: Color(red: 1, green: 0, blue: 1))
            defer { escena.cerrar() }
            escena.estado.memoria.galeria.filtroTexto = "faro"
            TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(base))
            await escena.asentar(350)
            #expect(escena.nodos().contains { $0.texto.hasPrefix(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.030")) || $0.valor == "faro" }, "sale la barra")
            let sueltos = try Self.sueltos(escena)
            #expect(sueltos.isEmpty, "\(base.rawValue): \(sueltos.joined(separator: "\n"))")
        }
    }

    @Test("Tampoco en el Estudio, creando, sin que salga o sin modelo, en cada modalidad", arguments: ModalidadEstudio.allCases)
    func estudio(modalidad: ModalidadEstudio) async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        for situacion in EscenasLienzo.Situacion.allCases {
            let escena = try await EscenasLienzo.ventana(modalidad, situacion, marcador: Color(red: 1, green: 0, blue: 1))
            defer { escena.cerrar() }
            TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(.tinta))
            await escena.asentar(300)
            let fallos = try Self.sueltos(escena)
            #expect(fallos.isEmpty, "\(modalidad) \(situacion)\n\(fallos.joined(separator: "\n"))")
        }
    }
}

/// El Asistente mientras espera, mientras escribe y con la respuesta acabada.
extension TextoSobreElDibujoTests {
    @Test("Ni en una conversación: lo que va bajo cada mensaje y bajo el cuadro tampoco", arguments: ["", "Sube un **3", nil])
    func conversacion(enCurso: String?) async throws {
        let previo = TemaActivo.compartido.aspecto, chat = InstanciaCompartidaChatVLM.valor
        defer {
            TemaActivo.compartido.aspecto = previo
            InstanciaCompartidaChatVLM.valor = chat
        }
        for base in Self.conTrama {
            let almacen = AlmacenChatVLM(repositorio: SinConversaciones())
            let pregunta = MensajeConversacionVLM(rol: .usuario, texto: "¿Qué es la inflación?")
            almacen.prepararCapturaConversacion(
                ConversacionVLM(titulo: "La inflación", modelo: "modelo-demo",
                                mensajes: enCurso == nil ? [pregunta, MensajeConversacionVLM(rol: .modelo, texto: "Que los precios suben.")] : [pregunta]),
                enCurso: enCurso)
            InstanciaCompartidaChatVLM.valor = almacen
            let escena = EscenaArmazon(seccion: "asistente", ancho: 1280, alto: 800, marcador: Color(red: 1, green: 0, blue: 1))
            defer { escena.cerrar() }
            TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(base))
            await escena.asentar(400)
            #expect(escena.nodos().contains { $0.texto.contains("inflación") })
            let fallos = try Self.sueltos(escena, desde: 100)
            #expect(fallos.isEmpty, "\(base.rawValue)\n\(fallos.joined(separator: "\n"))")
        }
    }
}

/// El Estudio en cada una de sus situaciones, en la ventana entera.
@MainActor
enum EscenasLienzo {
    enum Situacion: String, CaseIterable { case inicio, sinModelo, creando, fallo }

    static func ventana(_ modalidad: ModalidadEstudio, _ situacion: Situacion, ancho: CGFloat = 1280, alto: CGFloat = 800,
                        tamano: Estilo.TamanoTexto = .estandar, idioma: String = "es", marcador: Color? = nil) async throws -> EscenaArmazon {
        var error: (any Error)?
        let escena = EscenaArmazon(seccion: "estudio", ancho: ancho, alto: alto, tamano: tamano, codigoIdioma: idioma, marcador: marcador) { a in
            do {
                try EscenaAcabado.preparar(a, modalidad, terminada: false, creaciones: 0)
                try poner(situacion, modalidad, a)
            } catch let otro { error = otro }
        }
        if let error { escena.cerrar(); throw error }
        await escena.asentar(400)
        return escena
    }

    private static func poner(_ situacion: Situacion, _ modalidad: ModalidadEstudio, _ a: AlmacenesEstudio) throws {
        let causa = "No queda memoria libre para este modelo. Cierra otro o elige uno más pequeño."
        if modalidad == .texto {
            a.texto.carga = .listo
            a.texto.leidos = SemillaCapturaTexto.modelos()
            a.texto.modeloId = "qwen3-8b-4bit"
        }
        switch situacion {
        case .inicio:
            a.estudio.prompt = ""
        case .sinModelo:
            a.estudio.prompt = ""
            let vacios = Data(#"{"version_contrato":1,"motores":{},"recursos":[],"plantillas":[]}"#.utf8)
            a.estudio.recursos = try? JSONDecoder().decode(RespuestaRecursosGenerar.self, from: vacios)
            a.texto.leidos = []
            a.voz.recursos = nil
            a.tresD.recursos = nil
            a.tresD.modo = .imagen
        case .creando:
            switch modalidad {
            case .texto:
                a.texto.prompt = "Un cartel para una panadería"
                a.texto.generando = true
            case .voz: a.voz.trabajo = TrabajoVozState(jobId: "v", estado: "en_curso", hechos: 3, total: 8, salidas: [], cancelable: true)
            case .tresD:
                a.tresD.modo = .imagen
                a.tresD.trabajo = Trabajo3DState(jobId: "t", estado: "en_curso", paso: "generando malla", salidas: [], cancelable: true)
            default: a.estudio.trabajo = trabajo(.ejecutando, modalidad, hechos: 12, total: 20)
            }
        case .fallo:
            switch modalidad {
            case .texto:
                a.texto.prompt = "Un cartel para una panadería"
                a.texto.errorEnvio = causa
            case .voz: a.voz.errorEnvio = causa
            case .tresD:
                a.tresD.modo = .imagen
                a.tresD.errorEnvio = causa
            default: a.estudio.fallos[modalidad] = FalloCreacion(causa: causa)
            }
        }
    }

    private static func trabajo(_ estado: EstadoTrabajo, _ modalidad: ModalidadEstudio, hechos: Int, total: Int) -> TrabajoEstudio {
        TrabajoEstudio(jobId: "c", estado: estado, paso: "muestreando", hechos: hechos, total: total, vistaPrevia: nil, salidas: [], semilla: nil,
                       metricas: nil, error: nil, cancelable: true, modalidad: modalidad)
    }
}

@Suite("El mismo cuadro de crear en las ocho modalidades", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CuadroUnicoEstudioTests {
    @Test("Misma pregunta en grande, un solo botón que crea o instala, «Parar» y «Volver a intentarlo» donde toca", arguments: ModalidadEstudio.allCases)
    func igualEnTodas(modalidad: ModalidadEstudio) async throws {
        for situacion in EscenasLienzo.Situacion.allCases {
            for (ancho, tamano, idioma) in [(CGFloat(1280), Estilo.TamanoTexto.estandar, "es"), (900, .grande, "es"), (900, .estandar, "en")] {
                let escena = try await EscenasLienzo.ventana(modalidad, situacion, ancho: ancho, alto: ancho == 900 ? 632 : 800, tamano: tamano, idioma: idioma)
                defer { escena.cerrar() }
                let nodos = escena.nodos(), textos = nodos.map(\.texto)
                let donde = "\(modalidad) \(situacion) \(Int(ancho)) \(tamano) \(idioma)"
                #expect(!textos.contains { $0.range(of: #"\bprompt\b"#, options: [.regularExpression, .caseInsensitive]) != nil }, "\(donde): \(textos)")
                #expect(escena.problemasDeEncaje().filter { $0.hasPrefix("SALE") }.isEmpty, "\(donde): \(escena.problemasDeEncaje())")
                let parar = nodos.filter { $0.rol == "AXButton" && $0.texto == TextosZona02c.t("estudio.parar") }
                let otraVez = nodos.filter { $0.rol == "AXButton" && $0.texto == TextosZona02c.t("estudio.fallo.reintentar") }
                let instalar = nodos.filter { $0.rol == "AXButton" && $0.texto == BotonInstalarLoQueFalta.titulo(instalando: false) }
                #expect(parar.count == (situacion == .creando ? 1 : 0), "\(donde): \(parar.count) botones para parar")
                #expect(otraVez.count == (situacion == .fallo ? 1 : 0), "\(donde): \(otraVez.count) para repetir")
                if situacion == .sinModelo { #expect(instalar.count == 1, "\(donde): \(instalar.count) para instalar. \(textos)") }
                if situacion == .fallo {
                    #expect(textos.contains(FalloEnLienzo.titulo(modalidad)), "\(donde)")
                    #expect(textos.filter { $0.contains("No queda memoria libre") }.count == 1, "\(donde): la causa se dice una vez")
                }
                for boton in parar + otraVez + instalar {
                    #expect(boton.visible.height >= boton.marco.height - 1 && boton.visible.width >= boton.marco.width - 1, "\(donde): cortado en \(boton.marco)")
                }
            }
        }
    }
}
