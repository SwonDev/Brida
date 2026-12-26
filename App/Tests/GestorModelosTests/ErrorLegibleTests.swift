//
//  ErrorLegibleTests.swift — ningún error técnico en pantalla
//
//  Se provoca un `DecodingError` auténtico (campo `clasificacion` numérico
//  donde se espera texto) y se sigue por el mismo camino que el cliente real
//  hasta lo que pinta la vista y lo que copia «Copiar diagnóstico».
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Errores legibles", .estadoDePruebaPropio)
@MainActor
struct ErrorLegibleTests {
    private struct ConClasificacion: Decodable { let clasificacion: String }

    private func errorDecodificacion() throws -> Error {
        do {
            _ = try JSONDecoder().decode(ConClasificacion.self, from: Data(#"{"clasificacion":1}"#.utf8))
        } catch {
            return error
        }
        Issue.record("La respuesta debía fallar al decodificar")
        throw CancellationError()
    }

    private let marcasTecnicas = ["DecodingError", "codingPath", "Swift.", "clasificacion", "typeMismatch"]

    @Test("Un DecodingError se muestra como causa clara y el detalle técnico se conserva")
    func decodificacionDirecta() throws {
        let presentacion = ErrorLegible.presentar(try errorDecodificacion())
        #expect(presentacion.causa == ErrorLegible.causaFormato)
        for marca in marcasTecnicas { #expect(!presentacion.causa.contains(marca)) }
        #expect(presentacion.detalle?.contains("clasificacion") == true)
    }

    @Test("El error del catálogo ya convertido en texto llega a la vista sin volcado")
    func decodificacionEnvueltaPorElCatalogo() throws {
        let envuelto = ErrorCatalogo.datosInvalidos(String(describing: try errorDecodificacion()))
        guard case let .error(mensaje) = AlmacenExplorador.fase(para: envuelto) else {
            Issue.record("Se esperaba la fase de error")
            return
        }
        let presentacion = ErrorLegible.presentar(texto: mensaje)
        #expect(presentacion.causa == ErrorLegible.causaFormato)
        for marca in marcasTecnicas { #expect(!presentacion.causa.contains(marca)) }
        #expect(presentacion.detalle == mensaje)
    }

    @Test("«Copiar diagnóstico» sí lleva el detalle técnico")
    func diagnosticoConDetalle() throws {
        let presentacion = ErrorLegible.presentar(try errorDecodificacion())
        let texto = DiagnosticoBrida.texto(
            titulo: "No se pudo leer el catálogo", causa: presentacion.causa,
            detalle: presentacion.detalle, seccion: "Explorador HF", condicion: nil,
            usuario: "ana", carpetaPersonal: "/Users/ana")
        #expect(texto.contains("Causa: \(ErrorLegible.causaFormato)"))
        #expect(texto.contains("Detalle técnico:"))
        #expect(texto.contains("clasificacion"))
    }

    @Test("El estado común copia el detalle por los dos caminos reales")
    func diagnosticoDelEstadoComun() throws {
        let volcado = String(describing: try errorDecodificacion())
        // Explorador: la fase trae el volcado como causa y no hay `detalle`.
        let explorador = EstadoSinDatos.detalleDiagnostico(causa: volcado, detalle: nil)
        #expect(explorador?.contains("clasificacion") == true)
        // Capacidad: la causa ya es humana y el volcado viaja en `detalle`.
        let envuelto = ErrorBackend.datosNoValidos(volcado)
        let capacidad = EstadoSinDatos.detalleDiagnostico(
            causa: AlmacenApp.texto(envuelto), detalle: ErrorLegible.detalleTecnico(envuelto))
        #expect(capacidad?.contains("clasificacion") == true)
        #expect(!AlmacenApp.texto(envuelto).contains("clasificacion"))
        for detalle in [explorador, capacidad] {
            let texto = DiagnosticoBrida.texto(
                titulo: "Capacidad no disponible", causa: ErrorLegible.legible(volcado), detalle: detalle,
                seccion: "Inicio", condicion: nil, usuario: "ana", carpetaPersonal: "/Users/ana")
            #expect(texto.contains("Detalle técnico:"))
            #expect(texto.contains("clasificacion"))
        }
        // Un mensaje humano sin detalle no inventa diagnóstico técnico.
        #expect(EstadoSinDatos.detalleDiagnostico(causa: "Está tardando demasiado en responder.", detalle: nil) == nil)
    }

    @Test("Los mensajes humanos del gestor de modelos pasan tal cual")
    func mensajesHumanos() {
        let humano = "Hugging Face pide iniciar sesión para este repositorio."
        #expect(ErrorLegible.presentar(texto: humano) == .init(causa: humano, detalle: nil))
        #expect(ErrorLegible.causa(ErrorBackend.fallo(codigo: "sin_espacio", mensaje: "No queda sitio en DiscoTrabajo."))
            == "No queda sitio en DiscoTrabajo.")
        #expect(ErrorLegible.causa(ErrorCatalogo.cuenta(mensaje: humano)) == humano)
    }

    @Test("Código de salida, tiempo agotado y volcados de NSError tienen causa propia")
    func otrasCausas() {
        #expect(ErrorLegible.causa(ErrorBackend.datosNoValidos("código de salida 1")) == ErrorLegible.causaSalida)
        #expect(ErrorLegible.causa(RunnerError.tiempoAgotado) == "Está tardando demasiado en responder.")
        #expect(ErrorLegible.causa(RunnerError.codigoSalida(2)) == ErrorLegible.causaSalida)
        #expect(ErrorLegible.causa(URLError(.notConnectedToInternet)) == "No hay conexión a internet.")
        #expect(ErrorLegible.causa(CocoaError(.fileWriteOutOfSpace)) == "No queda espacio en el disco.")
        let volcado = "Error Domain=NSCocoaErrorDomain Code=260 \"(null)\""
        #expect(ErrorLegible.esTecnico(volcado))
        #expect(ErrorLegible.legible(volcado, respaldo: "No se pudo leer.") == "No se pudo leer.")
        #expect(!ErrorLegible.esTecnico("La lectura terminó con código 1."))
    }

    @Test("Las funciones de cada almacén ya no devuelven el volcado")
    func almacenesSinVolcado() throws {
        let envuelto = ErrorBackend.datosNoValidos(String(describing: try errorDecodificacion()))
        for texto in [AlmacenBenchmarks.texto(envuelto), AlmacenNovedadesMotores.texto(envuelto),
                      AlmacenBenchmarksMultimedia.texto(envuelto), AlmacenServicios.texto(envuelto),
                      AlmacenPrueba.texto(envuelto), AlmacenIdentificar.texto(envuelto),
                      AlmacenApp.texto(envuelto), AlmacenEstudio.mensajeErrorComponentes(envuelto)] {
            for marca in marcasTecnicas { #expect(!texto.contains(marca), "\(texto)") }
        }
    }
}

@Suite("Composición de Inicio y del Explorador", .estadoDePruebaPropio)
@MainActor
struct ComposicionInicioTests {
    @Test("Modalidades con la etiqueta de DESIGN.md y «Sin clasificar» si falta")
    func modalidades() {
        #expect(PresentacionModalidad.titulo("audio_voz") == "Audio/voz")
        #expect(PresentacionModalidad.titulo("multimodal") == "Multimodal")
        #expect(PresentacionModalidad.titulo("video") == "Vídeo")
        #expect(PresentacionModalidad.titulo(nil) == "Sin clasificar")
        #expect(PresentacionModalidad.titulo("  ") == "Sin clasificar")
        #expect(GrupoTareasHF(modalidad: "imagen", tareas: []).titulo == "Imagen")
    }

    @Test("Idiomas: hasta cinco, o «multilingual» en exclusiva")
    func idiomas() {
        var idiomas: [String] = []
        for codigo in ["en", "es", "fr", "de", "it", "pt"] {
            idiomas = FiltroIdiomasHF.alternar(codigo, activo: true, en: idiomas)
        }
        #expect(idiomas == ["en", "es", "fr", "de", "it"])
        #expect(FiltroIdiomasHF.lleno(idiomas))
        idiomas = FiltroIdiomasHF.alternar("multilingual", activo: true, en: idiomas)
        #expect(idiomas == ["multilingual"])
        idiomas = FiltroIdiomasHF.alternar("ja", activo: true, en: idiomas)
        #expect(idiomas == ["ja"])
        idiomas = FiltroIdiomasHF.alternar("ja", activo: false, en: idiomas)
        #expect(idiomas.isEmpty)
    }

    @Test("La pestaña abierta está siempre a la vista, aunque su sitio esté en «Más»")
    func pestanas() {
        #expect(PestanasBrida<Int>.aLaVista(5, de: 5, elegida: 4) == [0, 1, 2, 3, 4])
        #expect(PestanasBrida<Int>.aLaVista(3, de: 5, elegida: 1) == [0, 1, 2])
        #expect(PestanasBrida<Int>.aLaVista(3, de: 5, elegida: 4) == [0, 1, 4])
        #expect(PestanasBrida<Int>.aLaVista(1, de: 5, elegida: 3) == [3])
    }

    @Test("Las pestañas de una ficha caben en una línea en el panel, en los tres idiomas y con la letra más grande",
          arguments: ["es", "en", "zh-Hans"], [CGFloat(300), 360, 700])
    func pestanasEnUnaLinea(idioma: String, ancho: CGFloat) throws {
        let previo = Estilo.tamanoActual
        defer { Estilo.tamanoActual = previo }
        let claves = ["zona02a.fichahfswift.pestana.ficha", "zona02a.fichahfswift.008", "zona02a.fichahfswift.pestana.cuantizaciones",
                      "zona02a.fichahfswift.pestana.derivados", "zona02a.fichahfswift.001"]
        for tamano in [Estilo.TamanoTexto.estandar, .grande] {
            Estilo.tamanoActual = tamano
            for elegida in claves.indices {
                let opciones = claves.enumerated().map { ($0.offset, TextosZona02a.t($0.element, locale: Locale(identifier: idioma))) }
                let medida = try MedidorBrida.medir(
                    PestanasBrida(opciones: opciones, seleccion: .constant(elegida), etiquetaAccesible: "Pestañas"),
                    ancho: ancho, interior: true)
                #expect(medida.height <= Estilo.altoControl + 8, "\(idioma) \(ancho) \(tamano): \(medida)")
                #expect(medida.width <= ancho + 0.5, "\(idioma) \(ancho) \(tamano): \(medida)")
            }
        }
    }

    @Test("El Explorador HF usa la barra compacta compartida, sin columna fija de filtros")
    func barraHFCompacta() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/VistaExplorador.swift")
        let codigo = try String(contentsOf: url, encoding: .utf8)
        #expect(codigo.contains("barraHF(ancho: ancho)"))
        #expect(codigo.contains("BarraFiltrosBrida("))
    }

    @Test("Civitai: sin resultados de la modalidad se dice con salida a «Todas»")
    func civitaiFiltroVacio() throws {
        // El vacío ya no se deduce de lo cargado: lo declara la consulta. La vista
        // tiene que explicarlo y ofrecer volver a «Todas», no dejar una rejilla muda.
        let codigo = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/VistaExplorador.swift"), encoding: .utf8)
        #expect(codigo.contains("case .vacio where proveedor == .civitai && modalidadCivitai.wrappedValue != nil"))
        #expect(codigo.contains("\"explorador.sin-resultados-de\","))
        #expect(codigo.contains("modalidadCivitai.wrappedValue?.titulo ?? TextosZona02d.t(\"explorador.esta-modalidad\")"))
        #expect(codigo.contains("TextosZona02d.t(\"explorador.mostrar-todas\")"))
        #expect(TextosZona02d.t("explorador.sin-resultados-de", locale: Locale(identifier: "es"))
                == "Sin resultados de %@")
        #expect(TextosZona02d.t("explorador.mostrar-todas", locale: Locale(identifier: "es")) == "Mostrar todas")
        #expect(!codigo.contains("filtroSinCoincidencias"))
    }

    @Test("Inicio pasa a dos columnas desde 860 pt de contenido")
    func inicioDosColumnas() {
        #expect(InicioGaleria.dosColumnas(ancho: 1143))
        #expect(!InicioGaleria.dosColumnas(ancho: 787))
    }
}
