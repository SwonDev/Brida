//
//  AccesibilidadTransversalTests.swift — regresiones de accesibilidad
//
//  Ninguna hoja de confirmación puede nombrar su contenedor: SwiftUI propaga esa
//  etiqueta a cada hijo y VoiceOver anuncia lo mismo en Cancelar y en Confirmar.
//  El compositor del Asistente publica el valor que llega por accesibilidad y con
//  él se habilita el envío. El desenlace de una acción se anuncia al terminar. El
//  botón de búsqueda conserva su nombre.
//

import AppKit
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Accesibilidad transversal", .estadoDePruebaPropio)
struct AccesibilidadTransversalTests {
    static let raiz = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/GestorModelos")

    static func codigo(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Las seis hojas que llevaban la etiqueta del contenedor. La etiqueta se
    /// propaga a los hijos: los dos botones acaban con el mismo nombre y la
    /// acción destructiva deja de distinguirse de la segura.
    @Test("Ninguna confirmación nombra su contenedor con una etiqueta propagable",
          arguments: [
            "ConfirmacionAccionVista.swift",
            "FichaModelo.swift",
            "GeneracionEfimeraVista.swift",
            "VistaHistorial.swift",
            "VistaAlmacenamiento+Limpieza.swift",
            "Voz/VistaEstudioVoz.swift",
          ])
    func sinEtiquetaDeContenedor(archivo: String) throws {
        let codigo = try Self.codigo(archivo)
        #expect(!codigo.contains(".accessibilityLabel(\"Confirmación de"))
        #expect(!codigo.contains(".accessibilityLabel(\"Confirmación de actualización\")"))
        #expect(!codigo.contains(".accessibilityLabel(\"Confirmación de reversión\")"))
        #expect(!codigo.contains(".accessibilityLabel(\"Confirmación de limpieza\")"))
        #expect(!codigo.contains(".accessibilityLabel(\"Confirmación de archivo de audio\")"))
    }

    @Test("El buscador nombra su campo y deja al botón con su propio nombre")
    func botonDeBusqueda() throws {
        let componente = try Self.codigo("Visual/ComponentesBrida.swift")
        #expect(componente.contains(".accessibilityLabel(etiquetaAccesibleCampo ?? indicacion)"))
        #expect(componente.contains(".accessibilityLabel(etiqueta)"))
        let explorador = try Self.codigo("VistaExplorador.swift")
        // La etiqueta del campo viaja en el campo, nunca en el contenedor.
        #expect(explorador.contains("etiquetaAccesibleCampo: TextosZona02d.t("))
        #expect(explorador.contains("\"explorador.busqueda-en-campo\", \"\\(proveedor.titulo)\","))
        #expect(TextosZona02d.t("explorador.busqueda-en-campo", "%@", "%@", locale: Locale(identifier: "es"))
                == "Búsqueda en %@: %@")
        #expect(!explorador.contains(".accessibilityLabel(\"Búsqueda en"))
    }
}

/// El campo del compositor es de AppKit para que el valor escrito por
/// accesibilidad llegue al modelo; con `TextField` el texto se veía y el botón
/// seguía desactivado.
@Suite("Compositor del Asistente — valor por accesibilidad", .serialized, .estadoDePruebaPropio)
@MainActor
struct CompositorAccesibilidadTests {
    @Test("El valor que AppKit aplica por accesibilidad llega al modelo")
    func publicaValorDeAccesibilidad() {
        let campo = CampoNativoMultilineaBrida()
        campo.aplicarEstilo(indicacion: "Enlace o nombre del modelo", tamano: 13)
        var publicado: [String] = []
        campo.alCambiarValor = { publicado.append($0) }

        // Es la entrada real de AppKit para `AXValue` (comprobada en la app:
        // `AXUIElementSetAttributeValue` llega aquí y no toca `stringValue`).
        campo.setAccessibilityValue("Qwen3.5 0.8B")

        #expect(campo.stringValue == "Qwen3.5 0.8B")
        #expect(publicado == ["Qwen3.5 0.8B"])
    }

    @Test("Con ese texto el compositor deja enviar: el botón sale habilitado")
    func habilitaEnvioConTextoDeAccesibilidad() {
        let campo = CampoNativoMultilineaBrida()
        campo.aplicarEstilo(indicacion: "Enlace o nombre del modelo", tamano: 13)
        var texto = ""
        campo.alCambiarValor = { texto = $0 }
        campo.setAccessibilityValue("Qwen3.5 0.8B")

        let bloqueo = bloqueoEnvioAsistente(
            texto: texto, tarea: .muestreoFicha, ocupado: false,
            modelosConversacion: ["qwen3.5-0.8b"], modelo: "qwen3.5-0.8b",
            herramientasUsadas: 0)
        #expect(bloqueo == nil)
    }

    @Test("Retorno envía y otra tecla de edición no dispara el envío")
    func retornoEnvia() {
        let coordinador = CampoTextoNativoBrida.Coordinador(texto: .constant(""))
        var envios = 0
        coordinador.permiteSaltoDeLinea = true
        coordinador.alEnviar = { envios += 1 }
        let campo = NSTextField()
        let editor = NSTextView()

        #expect(coordinador.control(campo, textView: editor,
                                    doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(!coordinador.control(campo, textView: editor,
                                     doCommandBy: #selector(NSResponder.moveUp(_:))))
        #expect(envios == 1)
    }

    @Test("El campo crece hasta cuatro líneas y no pierde el valor")
    func creceHastaCuatroLineas() {
        let campo = CampoNativoMultilineaBrida()
        campo.aplicarEstilo(indicacion: "Enlace o nombre del modelo", tamano: 13)
        campo.frame.size = NSSize(width: 240, height: 20)

        campo.stringValue = "una línea"
        let altoUna = campo.intrinsicContentSize.height
        campo.stringValue = String(repeating: "palabra ", count: 60)
        let altoLleno = campo.intrinsicContentSize.height

        #expect(altoLleno > altoUna)
        #expect(altoLleno <= altoUna * CGFloat(campo.maximoLineas) + 6)
        #expect(campo.stringValue.hasPrefix("palabra palabra"))
    }
}

/// El desenlace se anuncia aunque su bloque quede fuera del viewport.
@Suite("Desenlace de acciones de modelo", .estadoDePruebaPropio)
struct DesenlaceAccionModeloTests {
    @Test("Los estados terminales se anuncian con su detalle; en curso no")
    func anuncioDelDesenlace() {
        let fallo = ResultadoAccionModelo(
            operacion: .cargar, modeloId: "qwen2.5-0.5b-instruct-4bit",
            estado: .fallo, detalle: "El backend devolvió firma: la firma no corresponde")
        #expect(ResultadoAccionModeloVista.anuncio(fallo)
            == "Error: El backend devolvió firma: la firma no corresponde")

        let sinEfecto = ResultadoAccionModelo(
            operacion: .cargar, modeloId: "m", estado: .sinEfecto, detalle: "El modelo sigue ocioso")
        #expect(ResultadoAccionModeloVista.anuncio(sinEfecto) == "No se ha notado el cambio: El modelo sigue ocioso")

        let aplicado = ResultadoAccionModelo(
            operacion: .cargar, modeloId: "m", estado: .aplicado, detalle: "Cargado")
        #expect(ResultadoAccionModeloVista.anuncio(aplicado) == "Aplicado: Cargado")

        let enCurso = ResultadoAccionModelo(
            operacion: .cargar, modeloId: "m", estado: .enCurso, detalle: "Cargando")
        #expect(ResultadoAccionModeloVista.anuncio(enCurso) == nil)
    }
}
