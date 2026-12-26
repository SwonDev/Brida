import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Capturas de los detalles nuevos. Solo se escriben con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de los detalles", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasDetallesGustoTests {
    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    nonisolated private static func mensajePausaEspacio(_ codigo: String) -> String {
        switch codigo {
        case "en": "paused: the disk is short on space; it will resume on its own when there is room"
        case "zh-Hans": "已暂停：磁盘空间不足；空间足够后会自动恢复"
        default: "pausada: falta espacio en el disco; se reanudará sola cuando haya sitio"
        }
    }

    private func preparar() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
    }

    private func salida() throws -> URL {
        let url = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func conIdioma(codigo: String, _ cuerpo: () async throws -> Void) async throws {
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            try await cuerpo()
        }
    }

    @Test("Deslizador con valor exacto", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarDeslizador(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let vista = VStack(alignment: .leading, spacing: 18) {
                    Text(TextosZona02d.t("controles.menu-edicion")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    HStack(spacing: 10) {
                        Text(TextosZona02d.t("control.valor-exacto")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        DeslizadorBrida(TextosZona02d.t("control.valor-exacto"), valor: .constant(0.35))
                            .frame(maxWidth: 320)
                    }
                }
                .padding(24)
                .background(Estilo.fondo)
                try await CapturasInterfazTests.fotografiar(
                    vista, ancho: 520, alto: 180, oscuro: oscuro,
                    en: salida.appending(path: "deslizador-exacto-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Descarga pausada por falta de espacio", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarDescargaPausada(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        let mensaje = Self.mensajePausaEspacio(codigo)
        let fila = #"{"id":"detalle-espacio","entrada":"org/modelo","resumen":{"que":"Qwen3.5 9B"},"estado":"pausada","mensaje":"\#(mensaje)","bytes_total":42949672960,"bytes_hechos":12884901888,"creado":1700000000,"actualizado":1700000100,"pausable":true,"motivo_no_pausable":null}"#
        let descargas = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .descargas ? .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                                           datos: Data("[\(fila)]".utf8))) : nil
        }), firmador: FirmadorFalsoBrida())
        await descargas.cargarCola()
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                try await CapturasInterfazTests.fotografiar(
                    VistaDescargas()
                        .environment(descargas)
                        .environment(SuperposicionesBrida())
                        .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())),
                    ancho: 960, alto: 420, oscuro: oscuro,
                    en: salida.appending(path: "descarga-pausada-espacio-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Ficha de perfil: de dónde sale el muestreo", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarFuenteMuestreo(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let vista = VStack(alignment: .leading, spacing: 12) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.perfiles.autor-fuente"))
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfiles.autor-fuente"),
                                   PresentacionPerfiles.fuenteAutor("gguf") ?? "", anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfiles.autor-fuente"),
                                   PresentacionPerfiles.fuenteAutor("generation_config") ?? "", anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfiles.autor-fuente"),
                                   PresentacionPerfiles.fuenteAutor("ficha") ?? "", anchoClave: 176)
                }
                .padding(24)
                .background(Estilo.fondo)
                try await CapturasInterfazTests.fotografiar(
                    vista, ancho: 640, alto: 220, oscuro: oscuro,
                    en: salida.appending(path: "perfil-fuente-muestreo-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Cola del Estudio con Hacer esta ahora", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarColaEstudio(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("cola-detalle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
        let almacen = AlmacenEstudio.propio(en: raiz, cliente: BackendCliente(ejecutor: ejecutor))
        let fecha = Date(timeIntervalSince1970: 1_000)
        let grupo = GrupoColaEstudio(id: UUID(), modalidad: .imagen, lote: 3, creadoEn: fecha)
        let elementos = (0..<3).map { indice in
            ElementoColaEstudio(id: UUID(), grupo: grupo.id, indiceEnGrupo: indice,
                                contenido: .imagen(.nuevo()), estado: .pendiente,
                                jobId: nil, motivo: nil, creadoEn: fecha, actualizadoEn: fecha)
        }
        almacen.colaEstudio = ColaEstudio(grupos: [grupo], elementos: elementos, colaSuspendida: true)
        almacen.colaEstudioCargada = true
        almacen.avisoCargaColaEstudio = nil
        almacen.errorColaEstudio = nil
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                try await CapturasInterfazTests.fotografiar(
                    conCapasDePrueba(VistaColaEstudio(almacen: almacen, cerrar: {})),
                    ancho: 680, alto: 420, oscuro: oscuro,
                    en: salida.appending(path: "cola-hacer-ahora-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Visor de imágenes del chat", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarVisor(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("visor-detalle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let referencias: [ReferenciaImagenConversacionVLM] = try [("atardecer.png", NSColor.systemOrange),
                                                                 ("bosque.png", NSColor.systemTeal)].map { nombre, color in
            let img = NSImage(size: NSSize(width: 640, height: 360), flipped: false) { marco in
                color.setFill()
                marco.fill()
                NSColor.white.withAlphaComponent(0.75).setFill()
                NSBezierPath(ovalIn: NSRect(x: 220, y: 80, width: 200, height: 200)).fill()
                return true
            }
            let ruta = tmp.appendingPathComponent(nombre)
            let tiff = try #require(img.tiffRepresentation)
            try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: ruta)
            return ReferenciaImagenConversacionVLM(ruta: ruta.path, nombre: nombre, mime: "image/png")
        }
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let visor = VisorImagenesChatVLM(imagenes: referencias, indice: 0)
                try await CapturasInterfazTests.fotografiar(
                    VisorImagenesChatVLMVista(visor: visor).background(Estilo.fondo),
                    ancho: 760, alto: 620, oscuro: oscuro,
                    en: salida.appending(path: "visor-imagenes-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Escape en un diálogo de confirmación", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarDialogoEscape(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let vista = DialogoBrida(
                    titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.013"),
                    mensaje: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.014",
                                                 [String(describing: ("Qwen3.5 9B"))]),
                    confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.016"),
                                                  destructiva: true) {})
                try await CapturasInterfazTests.fotografiar(
                    vista.padding(24).background(Estilo.fondo),
                    ancho: 560, alto: 240, oscuro: oscuro,
                    en: salida.appending(path: "escape-dialogo-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Menciones @ con archivos reales", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarMenciones(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("menciones-detalle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for nombre in ["informe-anual.md", "informe-tecnico.md", "notas-reunion.md", "acta.md"] {
            try Data("# \(nombre)\n\nContenido de muestra.\n".utf8).write(to: tmp.appendingPathComponent(nombre))
        }
        let rutasJSON = ["\(tmp.path)/informe-anual.md", "\(tmp.path)/informe-tecnico.md",
                         "\(tmp.path)/notas-reunion.md", "\(tmp.path)/acta.md"]
        let datos = Data(#"{"version_contrato":1,"estado":"ok","error":null,"colecciones":[{"id":"col-detalle","nombre":"Informes","estado":"listo","rutas":\#(rutasJSON),"urls":[],"archivos":{"total":4,"indexados":4,"con_error":0,"fragmentos":8}}]}"#.utf8)
        let docs = AlmacenDocumentos(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .documentosListar ? .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)) : nil
        }))
        await docs.cargar()
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasDetallesGusto())
                almacen.prepararCapturaT33("codigo")
                almacen.texto = "@inf"
                try await CapturasInterfazTests.fotografiar(
                    VistaChatVLM(almacen: almacen, documentos: docs)
                        .environment(SuperposicionesBrida()),
                    ancho: 1000, alto: 760, oscuro: oscuro,
                    en: salida.appending(path: "menciones-arroba-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Cita y lectura en voz alta en el chat", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarCitaYVozAlta(codigo: String) async throws {
        try await preparar()
        let salida = try salida()
        let cita = ["es": "La gravedad no es una fuerza: curva el espacio.",
                    "en": "Gravity is not a force: it bends space.",
                    "zh-Hans": "引力不是一种力：它使空间弯曲。"][codigo] ?? "La gravedad no es una fuerza."
        let pregunta = ["es": "¿Y por qué caen las cosas?", "en": "Then why do things fall?",
                        "zh-Hans": "那物体为什么会下落？"][codigo] ?? "¿Y por qué caen las cosas?"
        try await conIdioma(codigo: codigo) {
            for oscuro in [false, true] {
                let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasDetallesGusto())
                almacen.prepararCapturaT33("codigo")
                almacen.texto = CitaChatVLM.insertar(CitaChatVLM.cita(cita), en: "")
                    + "\n\n" + pregunta
                try await CapturasInterfazTests.fotografiar(
                    VistaChatVLM(almacen: almacen)
                        .environment(SuperposicionesBrida()),
                    ancho: 1000, alto: 760, oscuro: oscuro,
                    en: salida.appending(path: "chat-cita-voz-alta-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }
}

private struct RepositorioCapturasDetallesGusto: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}
