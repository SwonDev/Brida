//
//  AlmacenArtefactosBusqueda.swift — búsqueda de artefactos en Galería
//
//  Orquesta las siete órdenes cerradas del verbo `artefactos`. Las respuestas
//  con `estado == "error"` se tratan como datos: el código `servicio` habilita
//  el estado «EmbeddingGemma no disponible» y el botón de búsqueda por texto.
//  Ninguna ruta del JSON se abre sin comprobar que cae dentro de una raíz
//  declarada por el propio backend y que la ruta lógica coincide.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation
import UniformTypeIdentifiers

enum FaseBusquedaArtefactos: Sendable, Equatable {
    case inactivo, buscando, listo, error(String), sinEmbedding(String)
}

enum ConsultaVisualArtefactos: Sendable, Equatable {
    case archivo(ruta: String, etiqueta: String)
    case fotograma(ruta: String, segundo: Double, etiqueta: String)

    var descripcion: String {
        switch self {
        case let .archivo(_, etiqueta):
            return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.001", [String(describing: (etiqueta))])
        case let .fotograma(_, segundo, etiqueta):
            let textoSeg = String(format: "%.1f", locale: IdiomaApp.localeActiva, segundo)
            return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.002", [String(describing: (textoSeg)), String(describing: (etiqueta))])
        }
    }
}

enum PeriodoFechaArtefactos: String, CaseIterable, Identifiable, Sendable {
    case hoy
    case ultimos7Dias
    case ultimos30Dias
    case todo
    case personalizado

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .hoy: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.003")
        case .ultimos7Dias: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.004")
        case .ultimos30Dias: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.005")
        case .todo: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.006")
        case .personalizado: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.007")
        }
    }
}

struct RangoFechaArtefactos: Sendable, Equatable {
    let desde: String?
    let hasta: String?

    static func para(periodo: PeriodoFechaArtefactos, ahora: Date,
                     calendario: Calendar) -> Self {
        let hoy = calendario.startOfDay(for: ahora)
        switch periodo {
        case .hoy:
            return Self(desde: fechaISO(hoy, calendario: calendario),
                        hasta: fechaISO(hoy, calendario: calendario))
        case .ultimos7Dias:
            let inicio = calendario.date(byAdding: .day, value: -6, to: hoy) ?? hoy
            return Self(desde: fechaISO(inicio, calendario: calendario),
                        hasta: fechaISO(hoy, calendario: calendario))
        case .ultimos30Dias:
            let inicio = calendario.date(byAdding: .day, value: -29, to: hoy) ?? hoy
            return Self(desde: fechaISO(inicio, calendario: calendario),
                        hasta: fechaISO(hoy, calendario: calendario))
        case .todo, .personalizado:
            return Self(desde: nil, hasta: nil)
        }
    }

    static func personalizado(desde: Date, hasta: Date, calendario: Calendar) -> Self {
        let inicio = calendario.startOfDay(for: min(desde, hasta))
        let fin = calendario.startOfDay(for: max(desde, hasta))
        return Self(desde: fechaISO(inicio, calendario: calendario),
                    hasta: fechaISO(fin, calendario: calendario))
    }

    static func fecha(_ valor: String?, calendario: Calendar) -> Date? {
        guard let valor else { return nil }
        let componentes = valor.split(separator: "-")
        guard componentes.count == 3,
              let año = Int(componentes[0]), let mes = Int(componentes[1]), let día = Int(componentes[2])
        else { return nil }
        var fecha = DateComponents()
        fecha.year = año
        fecha.month = mes
        fecha.day = día
        return calendario.date(from: fecha)
    }

    static func fecha(texto: String, calendario: Calendar) -> Date? {
        let componentes = texto.split(separator: "/", omittingEmptySubsequences: false)
        guard componentes.count == 3,
              let día = Int(componentes[0]), let mes = Int(componentes[1]), let año = Int(componentes[2]),
              (1...31).contains(día), (1...12).contains(mes), (1...9999).contains(año)
        else { return nil }

        var fecha = DateComponents()
        fecha.year = año
        fecha.month = mes
        fecha.day = día
        guard let resultado = calendario.date(from: fecha) else { return nil }
        let confirmacion = calendario.dateComponents([.year, .month, .day], from: resultado)
        guard confirmacion.year == año, confirmacion.month == mes, confirmacion.day == día else { return nil }
        return calendario.startOfDay(for: resultado)
    }

    static func textoVisible(_ valor: String?, calendario: Calendar) -> String? {
        guard let fecha = fecha(valor, calendario: calendario) else { return nil }
        let componentes = calendario.dateComponents([.year, .month, .day], from: fecha)
        guard let año = componentes.year, let mes = componentes.month, let día = componentes.day else {
            return nil
        }
        return String(format: "%02d/%02d/%04d", día, mes, año)
    }

    private static func fechaISO(_ fecha: Date, calendario: Calendar) -> String? {
        let componentes = calendario.dateComponents([.year, .month, .day], from: fecha)
        guard let año = componentes.year, let mes = componentes.month, let día = componentes.day else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", locale: Locale(identifier: "en_US_POSIX"), año, mes, día)
    }
}

// MARK: - Validador de rutas (límite de confianza antes de abrir)

nonisolated enum ValidadorRutasArtefactos {
    /// Resuelve `..` y enlaces sin aceptar esquemas que no sean `file`.
    static func resolver(_ ruta: String) -> String? {
        let valor = ruta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !valor.isEmpty else { return nil }
        var camino = valor
        if valor.contains("://") {
            guard let url = URL(string: valor), url.isFileURL,
                  url.scheme?.lowercased() == "file" else { return nil }
            camino = url.path
        }
        guard camino.hasPrefix("/") else { return nil }
        let componentes = camino.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !componentes.contains("..") else { return nil }
        return URL(fileURLWithPath: camino).resolvingSymlinksInPath().path
    }

    static func estaDentro(_ ruta: String, de raiz: String) -> Bool {
        let partes = ruta.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let base = raiz.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !base.isEmpty, partes.count >= base.count else { return false }
        return Array(partes.prefix(base.count)) == base
    }

    /// Comprueba a la vez la ruta real publicada y la ruta lógica compuesta desde una raíz.
    static func urlAutorizada(_ resultado: ResultadoArtefacto, raices: [String]) -> URL? {
        guard let real = resolver(resultado.ruta), esArchivoRegular(real) else { return nil }
        let raicesResueltas = raices.compactMap { resolver($0) }
        guard raicesResueltas.contains(where: { estaDentro(real, de: $0) }) else { return nil }
        let logica = resultado.rutaLogica
        guard !logica.isEmpty, !logica.hasPrefix("/"),
              !logica.split(separator: "/", omittingEmptySubsequences: true).contains(where: { $0 == ".." })
        else { return nil }
        let coincide = raices.contains { raiz in
            let candidato = URL(fileURLWithPath: raiz).appendingPathComponent(logica)
            guard let resuelto = resolver(candidato.path) else { return false }
            return resuelto == real
        }
        guard coincide else { return nil }
        return URL(fileURLWithPath: real)
    }

    private static func esArchivoRegular(_ ruta: String) -> Bool {
        var directorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: ruta, isDirectory: &directorio) else { return false }
        return !directorio.boolValue
    }
}

// MARK: - Presentación honesta de cada resultado

nonisolated enum PresentacionResultadoArtefacto {
    /// El minuto y la duración solo corresponden a vídeo y audio; las imágenes,
    /// documentos y modelos 3D no tienen duración temporal.
    static func ubicacion(_ resultado: ResultadoArtefacto) -> String {
        guard resultado.modalidad == "video" || resultado.modalidad == "audio" else {
            return ""
        }
        var partes: [String] = []
        if let minuto = resultado.minuto {
            partes.append(TextosZona02b.texto("zona02b.galeria.busqueda.minuto", ["\(minuto)"]))
        } else if resultado.modalidad == "video" {
            partes.append(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.008"))
        }
        if let duracion = resultado.duracionS {
            partes.append("\(textoDuracion(duracion)) s")
        }
        return partes.joined(separator: " · ")
    }

    /// Nombre visible para el usuario sin rutas ni identificadores internos.
    /// Prioriza el prompt si existe; si no, el nombre base del archivo.
    static func nombreVisible(_ resultado: ResultadoArtefacto) -> String {
        if let prompt = resultado.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            return prompt
        }
        let base = URL(fileURLWithPath: resultado.rutaLogica).lastPathComponent
        return base.isEmpty ? resultado.rutaLogica : base
    }

    /// Etiqueta de tipo en español correcto.
    static func etiquetaTipo(_ modalidad: String) -> String {
        switch modalidad.lowercased() {
        case "imagen": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.041")
        case "video": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.042")
        case "audio": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.043")
        case "documento": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.044")
        case "prompt": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.045")
        case "3d": return "3D"
        default: return modalidad.uppercased()
        }
    }

    /// Nombre legible del modelo sin carpetas internas ni extensión de archivo.
    static func nombreModelo(_ resultado: ResultadoArtefacto) -> String? {
        guard let raw = resultado.modelo?.etiqueta?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let ultimo = URL(fileURLWithPath: raw).lastPathComponent
        let sinExt: String
        for ext in [".safetensors", ".gguf", ".ckpt", ".pt", ".pth", ".bin"] {
            if ultimo.lowercased().hasSuffix(ext) {
                sinExt = String(ultimo.dropLast(ext.count))
                return sinExt.isEmpty ? ultimo : sinExt
            }
        }
        return ultimo.isEmpty ? raw : ultimo
    }

    static func receta(_ resultado: ResultadoArtefacto) -> String {
        [resultado.receta?.modo, resultado.receta?.motorId, resultado.receta?.motorVersion]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func modoRanking(_ modo: String?) -> String {
        switch modo {
        case "semantico": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.009")
        case "literal": return "literal"
        case "metadato": return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.010")
        default: return modo ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.011")
        }
    }

    static func textoDuracion(_ valor: Double) -> String {
        Int(exactly: valor).map(String.init)
            ?? String(format: "%.1f", locale: IdiomaApp.localeActiva, valor)
    }
}

// MARK: - Almacén observable

@Observable
@MainActor
final class AlmacenArtefactosBusqueda {
    private let cliente: BackendCliente
    private var consultaEnVuelo: EntradaConsultarArtefactos?
    private var generacionConsulta = 0
    private let abridor: @MainActor (URL) -> Bool
    private let selectorRaiz: @MainActor () -> String?
    private let selectorArchivo: @MainActor ([UTType]) -> String?
    private let intervaloSondeo: Duration

    private(set) var fase: FaseBusquedaArtefactos = .inactivo
    var consulta = ""
    /// Consulta visual activa (por imagen o por fotograma de vídeo).
    private(set) var consultaVisual: ConsultaVisualArtefactos?
    /// Cadena vacía significa «todas». No hay proyecto activo.
    var modalidad = ""
    var periodoFecha: PeriodoFechaArtefactos = .todo
    var desde: String?
    var hasta: String?
    var modelo: String?
    /// Modelo de embeddings activo para el índice único (`embeddinggemma-2` o `mistral-multimodal-embed-1b`).
    var modeloEmbed = "embeddinggemma-2"
    /// Estado de «Parecidos a este» para la ficha de Galería (reutiliza el mismo índice único).
    private(set) var parecidosFicha: [ResultadoArtefacto] = []
    private(set) var parecidosFichaRuta: String?
    private(set) var cargandoParecidos = false
    private(set) var errorParecidos: String?

    var fechaPersonalizadaDesde: Date {
        RangoFechaArtefactos.fecha(desde, calendario: .current)
            ?? Calendar.current.startOfDay(for: .now)
    }

    var fechaPersonalizadaHasta: Date {
        RangoFechaArtefactos.fecha(hasta, calendario: .current)
            ?? Calendar.current.startOfDay(for: .now)
    }

    private(set) var resultados: [ResultadoArtefacto] = []
    private(set) var cubierto: ConteoArtefactos?
    private(set) var estadoIndice: RespuestaEstadoArtefactos?
    private(set) var raices: [RaizArtefacto] = []
    private(set) var cargando = false
    private(set) var indexando = false
    private(set) var aviso: String?
    private(set) var avisoEsError = false

    private var cargado = false

    func seleccionarPeriodoFecha(_ periodo: PeriodoFechaArtefactos, ahora: Date = .now,
                                 calendario: Calendar = .current) {
        periodoFecha = periodo
        if periodo == .personalizado {
            let actual = RangoFechaArtefactos.personalizado(
                desde: fechaPersonalizadaDesde, hasta: fechaPersonalizadaHasta, calendario: calendario)
            desde = actual.desde
            hasta = actual.hasta
            return
        }
        let rango = RangoFechaArtefactos.para(periodo: periodo, ahora: ahora, calendario: calendario)
        desde = rango.desde
        hasta = rango.hasta
    }

    func seleccionarRangoPersonalizado(desde inicio: Date, hasta fin: Date,
                                       calendario: Calendar = .current) {
        let rango = RangoFechaArtefactos.personalizado(desde: inicio, hasta: fin, calendario: calendario)
        periodoFecha = .personalizado
        desde = rango.desde
        hasta = rango.hasta
    }

    init(cliente: BackendCliente = BackendCliente(),
         abridor: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
         selectorRaiz: @escaping @MainActor () -> String? = { AlmacenArtefactosBusqueda.elegirRaizConPanel() },
         selectorArchivo: @escaping @MainActor ([UTType]) -> String? = { AlmacenArtefactosBusqueda.elegirArchivoConPanel(tipos: $0) },
         intervaloSondeo: Duration = .milliseconds(500)) {
        self.cliente = cliente
        self.abridor = abridor
        self.selectorRaiz = selectorRaiz
        self.selectorArchivo = selectorArchivo
        self.intervaloSondeo = intervaloSondeo
    }

    var modelosDisponibles: [ModeloEmbedDisponible] {
        estadoIndice?.modelosDisponibles ?? []
    }

    /// No duplica el catálogo del backend; si no publica modelos, el selector se oculta.
    var opcionesSelectorModeloEmbed: [(valor: String, titulo: String)] {
        modelosDisponibles.map { (valor: $0.id, titulo: $0.nombre) }
    }

    var nombreModeloEmbedActivo: String {
        let activo = estadoIndice?.modeloEmbed ?? modeloEmbed
        return modelosDisponibles.first(where: { $0.id == activo })?.nombre
            ?? (activo == "mistral-multimodal-embed-1b" ? "Mistral Multimodal Embed" : "EmbeddingGemma 2")
    }

    // MARK: - Carga y consulta

    func cargar(forzar: Bool = false) async {
        if cargado && !forzar { return }
        cargado = true
        cargando = true
        defer { cargando = false }
        await refrescarEstado()
        await refrescarRaices()
    }

    func refrescarEstado() async {
        do {
            let respuesta = try await cliente.estadoArtefactos()
            estadoIndice = respuesta
            if let activo = respuesta.modeloEmbed, !activo.isEmpty {
                modeloEmbed = activo
            }
            if respuesta.estado == "error", case let .fallo(_, mensaje) = respuesta.error {
                establecerAviso(mensaje, esError: true)
            }
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    func refrescarRaices() async {
        do {
            let respuesta = try await cliente.listarRaicesArtefactos()
            if respuesta.estado == "error" {
                if case let .fallo(_, mensaje) = respuesta.error {
                    establecerAviso(mensaje, esError: true)
                }
                return
            }
            raices = respuesta.raices
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    func buscar() async {
        let texto = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return }
        consultaVisual = nil
        let entrada = EntradaConsultarArtefactos(
            consulta: String(texto.prefix(500)),
            modalidad: Self.filtroModalidad(modalidad),
            desde: desde,
            hasta: hasta,
            modelo: modelo?.trimmingCharacters(in: .whitespacesAndNewlines),
            modeloEmbed: modeloEmbed)
        await ejecutarConsulta(entrada)
    }

    func buscarPorImagen(ruta: String? = nil, etiqueta: String? = nil) async {
        let elegida = ruta ?? selectorArchivo([.png, .jpeg, .webP, .gif, .image])
        guard let elegida, !elegida.isEmpty else { return }
        guard let resuelta = ValidadorRutasArtefactos.resolver(elegida) else {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.012"), esError: true)
            return
        }
        let nombre = etiqueta ?? URL(fileURLWithPath: resuelta).lastPathComponent
        consultaVisual = .archivo(ruta: resuelta, etiqueta: nombre)
        let entrada = EntradaConsultarArtefactos(
            consulta: "",
            archivo: resuelta,
            modalidad: Self.filtroModalidad(modalidad),
            desde: desde,
            hasta: hasta,
            modelo: modelo?.trimmingCharacters(in: .whitespacesAndNewlines),
            modeloEmbed: modeloEmbed)
        await ejecutarConsulta(entrada)
    }

    func buscarPorFotograma(ruta: String? = nil, segundo: Double = 0, etiqueta: String? = nil) async {
        let elegida = ruta ?? selectorArchivo([.mpeg4Movie, .quickTimeMovie, .movie])
        guard let elegida, !elegida.isEmpty else { return }
        guard let resuelta = ValidadorRutasArtefactos.resolver(elegida) else {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.013"), esError: true)
            return
        }
        guard segundo.isFinite, segundo >= 0 else {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.014"), esError: true)
            return
        }
        let nombre = etiqueta ?? URL(fileURLWithPath: resuelta).lastPathComponent
        consultaVisual = .fotograma(ruta: resuelta, segundo: segundo, etiqueta: nombre)
        let entrada = EntradaConsultarArtefactos(
            fotograma: FotogramaConsultaArtefacto(ruta: resuelta, segundo: segundo),
            modalidad: Self.filtroModalidad(modalidad),
            desde: desde,
            hasta: hasta,
            modelo: modelo?.trimmingCharacters(in: .whitespacesAndNewlines),
            modeloEmbed: modeloEmbed)
        await ejecutarConsulta(entrada)
    }

    func limpiarConsultaVisual() {
        consultaVisual = nil
        let sinTexto = consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard sinTexto || consultaEnVuelo != nil else { return }
        generacionConsulta += 1
        consultaEnVuelo = nil
        if sinTexto { resultados = [] }
        fase = resultados.isEmpty ? .inactivo : .listo
    }

    /// «Parecidos a este» en la ficha de Galería: consulta el mismo índice único sin duplicarlo.
    func cargarParecidosParaFicha(ruta: String, limite: Int = 6) async {
        guard let resuelta = ValidadorRutasArtefactos.resolver(ruta) else {
            parecidosFicha = []
            errorParecidos = TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.015")
            return
        }
        parecidosFichaRuta = resuelta
        cargandoParecidos = true
        errorParecidos = nil
        defer { cargandoParecidos = false }
        if raices.isEmpty {
            await refrescarRaices()
        }
        let entrada = EntradaConsultarArtefactos(
            consulta: "",
            archivo: resuelta,
            limite: limite,
            modeloEmbed: modeloEmbed)
        do {
            let respuesta = try await cliente.consultarArtefactos(entrada)
            cubierto = respuesta.cubierto
            if respuesta.estado == "error" {
                parecidosFicha = []
                errorParecidos = Self.mensaje(respuesta.error)
                    ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.016")
                return
            }
            parecidosFicha = respuesta.resultados
        } catch {
            parecidosFicha = []
            errorParecidos = Self.texto(error)
        }
    }

    func limpiarParecidosFicha() {
        parecidosFicha = []
        parecidosFichaRuta = nil
        errorParecidos = nil
    }

    /// La misma consulta en vuelo no se repite; otra distinta la sustituye y su respuesta es la que vale.
    private func ejecutarConsulta(_ entrada: EntradaConsultarArtefactos) async {
        guard entrada != consultaEnVuelo else { return }
        generacionConsulta += 1
        let pedida = generacionConsulta
        consultaEnVuelo = entrada
        defer { if pedida == generacionConsulta { consultaEnVuelo = nil } }
        fase = .buscando
        aviso = nil
        avisoEsError = false
        do {
            let respuesta = try await cliente.consultarArtefactos(entrada)
            guard pedida == generacionConsulta else { return }
            cubierto = respuesta.cubierto
            if respuesta.estado == "error" {
                resultados = []
                if case let .fallo(codigo, mensaje) = respuesta.error, codigo == "servicio" {
                    fase = .sinEmbedding(mensaje)
                } else {
                    fase = .error(Self.mensaje(respuesta.error)
                                  ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.017"))
                }
                return
            }
            resultados = respuesta.resultados
            fase = .listo
        } catch {
            guard pedida == generacionConsulta else { return }
            resultados = []
            fase = .error(Self.texto(error))
        }
    }

    // MARK: - Panel del índice

    func cambiarModeloEmbed(_ nuevo: String) async {
        guard !nuevo.isEmpty, nuevo != modeloEmbed else { return }
        modeloEmbed = nuevo
        await reindexar(modeloEmbed: nuevo)
    }

    func reindexar(rutas: [String]? = nil, modeloEmbed overrideModelo: String? = nil) async {
        guard !indexando else { return }
        indexando = true
        defer { indexando = false }
        aviso = nil
        let modeloElegido = overrideModelo ?? modeloEmbed
        do {
            let respuesta = try await cliente.indexarArtefactos(
                EntradaIndexarArtefactos(raices: rutas, modeloEmbed: modeloElegido))
            if respuesta.estado == "error" {
                establecerAviso(Self.mensaje(respuesta.error)
                                ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.018"), esError: true)
                await refrescarEstado()
                return
            }
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.019", [String(describing: (respuesta.indexados)), String(describing: (respuesta.total))]),
                            esError: respuesta.conError > 0)
            for _ in 0..<60 {
                await refrescarEstado()
                guard estadoIndice?.trabajando == true else { break }
                try? await Task.sleep(for: intervaloSondeo)
            }
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    func anadirRaiz(_ ruta: String? = nil) async {
        let elegida = ruta ?? selectorRaiz()
        guard let elegida, !elegida.isEmpty else { return }
        guard elegida.hasPrefix("/"), !elegida.contains(".."),
              let resuelta = ValidadorRutasArtefactos.resolver(elegida),
              Self.esDirectorio(resuelta) else {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.020"), esError: true)
            return
        }
        if raices.contains(where: { $0.ruta == resuelta }) {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.021"), esError: true)
            return
        }
        do {
            let respuesta = try await cliente.anadirRaizArtefactos(resuelta)
            if respuesta.estado == "error" {
                establecerAviso(Self.mensaje(respuesta.error) ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.022"), esError: true)
                return
            }
            raices = respuesta.raices
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.023"), esError: false)
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    func quitarRaiz(_ ruta: String) async {
        guard !ruta.isEmpty else { return }
        do {
            let respuesta = try await cliente.quitarRaizArtefactos(ruta)
            if respuesta.estado == "error" {
                if case let .fallo(codigo, mensaje) = respuesta.error, codigo == "permisos" {
                    establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.024", [String(describing: (mensaje))]), esError: true)
                } else {
                    establecerAviso(Self.mensaje(respuesta.error) ?? TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.025"), esError: true)
                }
                return
            }
            raices = respuesta.raices
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.026"),
                            esError: false)
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    /// Vacía el índice; los archivos y las carpetas añadidas se quedan. Se llama tras la confirmación de la persona.
    func borrarIndice() async {
        guard !indexando, estadoIndice?.trabajando != true else { return }
        do {
            let respuesta = try await cliente.borrarIndiceArtefactos()
            if respuesta.estado == "error" {
                establecerAviso(Self.mensaje(respuesta.error)
                                ?? TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.095"), esError: true)
                return
            }
            resultados = []
            cubierto = nil
            fase = .inactivo
            limpiarParecidosFicha()
            await refrescarEstado()
            establecerAviso(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.094"), esError: false)
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    // MARK: - Apertura del original

    /// Misma comprobación que para abrir: una miniatura nunca lee un archivo
    /// fuera de las raíces declaradas por el backend.
    func urlAutorizadaParaMiniatura(_ resultado: ResultadoArtefacto) -> URL? {
        ValidadorRutasArtefactos.urlAutorizada(resultado, raices: raices.map(\.ruta))
    }

    /// Abre el archivo original con la aplicación del sistema. No se copia ni se duplica nada.
    func abrir(_ resultado: ResultadoArtefacto) -> Bool {
        guard let url = ValidadorRutasArtefactos.urlAutorizada(resultado, raices: raices.map(\.ruta)) else {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.027"),
                            esError: true)
            return false
        }
        let abierto = abridor(url)
        if !abierto {
            establecerAviso(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.028", [String(describing: (resultado.rutaLogica))]),
                            esError: true)
        }
        return abierto
    }

    // MARK: - NSOpenPanel (elección explícita)

    @MainActor
    private static func elegirArchivoConPanel(tipos: [UTType]) -> String? {
        let panel = NSOpenPanel()
        panel.title = TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.029")
        panel.prompt = TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.030")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = tipos
        guard panel.runModal() == .OK, let url = panel.urls.first else { return nil }
        return ValidadorRutasArtefactos.resolver(url.path)
    }

    @MainActor
    private static func elegirRaizConPanel() -> String? {
        let panel = NSOpenPanel()
        panel.title = TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.031")
        panel.prompt = TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.032")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.urls.first else { return nil }
        return ValidadorRutasArtefactos.resolver(url.path)
    }

    private static func esDirectorio(_ ruta: String) -> Bool {
        var directorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: ruta, isDirectory: &directorio) else { return false }
        return directorio.boolValue
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Semilla de capturas (artefactos sintéticos, sin backend real)

    func aplicarSemillaCaptura(_ escenario: String, raizFixture: String? = nil) {
        cargado = true
        aviso  = nil
        avisoEsError = false
        resultados = []
        cubierto = ConteoArtefactos(total: 12, indexados: 11, conError: 1)
        let base = raizFixture ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("brida-r3p1b-fixture")
        raices = [
            RaizArtefacto(ruta: base, origen: "defecto", indexados: 11),
            RaizArtefacto(ruta: base + "/extra", origen: "usuario", indexados: 3),
        ]
        let estadoBase = RespuestaEstadoArtefactos(
            versionContrato: 1, estado: "ok", error: .ninguno, estadoIndice: "listo",
            trabajando: false, trabajo: TrabajoArtefactos(estado: "completado", fase: "listo",
                                                           progreso: ProgresoArtefactos(hechos: 11, total: 12)),
            archivos: ConteoArtefactos(total: 12, indexados: 11, conError: 1),
            errores: [ErrorArtefacto(codigo: "tamaño", mensaje: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.033"),
                                     ruta: "imagen/grande.png")],
            actualizado: 1_764_380_400)

        switch escenario {
        case "vacio":
            fase = .listo
            estadoIndice = estadoBase
        case "indexando":
            fase = .inactivo
            estadoIndice = RespuestaEstadoArtefactos(
                versionContrato: 1, estado: "ok", error: .ninguno, estadoIndice: "indexando",
                trabajando: true,
                trabajo: TrabajoArtefactos(estado: TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.034"), fase: "embebiendo",
                                          progreso: ProgresoArtefactos(hechos: 7, total: 12)),
                archivos: ConteoArtefactos(total: 12, indexados: 7, conError: 1),
                errores: estadoBase.errores, actualizado: 1_764_380_400)
        case "error":
            fase = .error(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.035"))
            estadoIndice = nil
        case "contrato_invalido":
            fase = .error(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.036"))
            estadoIndice = nil
        case "sin_embedding":
            fase = .sinEmbedding(TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.037"))
            estadoIndice = estadoBase
        case "resultados":
            fase = .listo
            estadoIndice = estadoBase
            resultados = Self.artefactosSinteticos(base: base)
        case "mistral_resultados":
            modeloEmbed = "mistral-multimodal-embed-1b"
            consulta = "faro en acantilado al amanecer"
            fase = .listo
            estadoIndice = RespuestaEstadoArtefactos(
                versionContrato: 1, estado: "ok", error: .ninguno, estadoIndice: "listo",
                modeloEmbed: "mistral-multimodal-embed-1b", dimension: 1024,
                cuantizacionEmbed: "bf16", ramLibreGib: 52.4, aplazadoRam: nil,
                modelosDisponibles: [
                    ModeloEmbedDisponible(id: "embeddinggemma-2", nombre: "EmbeddingGemma 2",
                                          dimension: 256, cuantizacion: "bf16", licencia: "Apache-2.0"),
                    ModeloEmbedDisponible(id: "mistral-multimodal-embed-1b", nombre: "Mistral Multimodal Embed",
                                          dimension: 1024, cuantizacion: "bf16", licencia: "apache-2.0"),
                ],
                trabajando: false, trabajo: TrabajoArtefactos(estado: "completado", fase: "listo",
                                                               progreso: ProgresoArtefactos(hechos: 14, total: 14)),
                archivos: ConteoArtefactos(total: 14, indexados: 14, conError: 0),
                errores: [], actualizado: 1_764_686_400)
            cubierto = ConteoArtefactos(total: 14, indexados: 14, conError: 0)
            resultados = Self.artefactosSinteticos(base: base) + [
                ResultadoArtefacto(
                    id: "semilla-doc", ruta: base + "/documentos/manual-faros.md",
                    rutaLogica: "documentos/col1/manual-faros.md", modalidad: "documento",
                    jobId: nil, fecha: nil, modelo: nil,
                    receta: RecetaArtefacto(modo: "documento", motorId: TextosZona02b.texto("zona02b.galeria.demo.manuales"), motorVersion: nil),
                    prompt: TextosZona02b.texto("zona02b.galeria.demo.faros"),
                    proyecto: TextosZona02b.texto("zona02b.galeria.demo.manuales"), score: 0.79, modo: "semantico", tipo: "markdown"),
            ]
        default:
            fase = .inactivo
            estadoIndice = estadoBase
        }
    }

    private static func artefactosSinteticos(base: String) -> [ResultadoArtefacto] {
        let modelo = ModeloArtefacto(id: "black-forest-labs/FLUX.2-klein-4B", familia: "flux2", base: "flux2",
                                     revision: "a1b2c3", nombre: "FLUX.2 Klein 4B")
        let receta = RecetaArtefacto(modo: "txt2img", motorId: "mflux", motorVersion: "2.1.0")
        return [
            ResultadoArtefacto(
                id: "semilla-img", ruta: base + "/imagen/2026-11-28/a1b2/zorro.png",
                rutaLogica: "imagen/2026-11-28/a1b2/zorro.png", modalidad: "imagen",
                jobId: "a1b2", fecha: "2026-11-28", modelo: modelo, receta: receta,
                prompt: TextosZona02b.texto("zona02b.galeria.demo.zorro"), score: 0.83,
                modo: "semantico", tipo: "imagen"),
            ResultadoArtefacto(
                id: "semilla-aud", ruta: base + "/audio_voz/2026-11-27/c3d4/receta.wav",
                rutaLogica: "audio_voz/2026-11-27/c3d4/receta.wav", modalidad: "audio",
                jobId: "c3d4", fecha: "2026-11-27", duracionS: 42.5, minuto: 2,
                modelo: ModeloArtefacto(id: "kokoro-82m", familia: nil, base: nil,
                                        revision: nil, nombre: "Kokoro"),
                receta: RecetaArtefacto(modo: "tts", motorId: "kokoro", motorVersion: "1.0"),
                prompt: TextosZona02b.texto("zona02b.galeria.demo.receta"), score: 0.77,
                modo: "semantico", tipo: "audio"),
            ResultadoArtefacto(
                id: "semilla-vid", ruta: base + "/video/2026-11-26/d4e5/paseo.mp4",
                rutaLogica: "video/2026-11-26/d4e5/paseo.mp4", modalidad: "video",
                jobId: "d4e5", fecha: "2026-11-26", duracionS: 18,
                modelo: nil, receta: RecetaArtefacto(modo: "txt2video", motorId: "ltx",
                                                     motorVersion: "0.9"),
                prompt: TextosZona02b.texto("zona02b.galeria.demo.paseo"), score: 0.69, modo: "semantico", tipo: "video"),
            ResultadoArtefacto(
                id: "semilla-3d", ruta: base + "/3d/2026-11-25/e5f6/silla.glb",
                rutaLogica: "3d/2026-11-25/e5f6/silla.glb", modalidad: "3d",
                jobId: "e5f6", fecha: "2026-11-25",
                modelo: ModeloArtefacto(id: "hunyuan3d", familia: nil, base: nil,
                                        revision: nil, nombre: "Hunyuan3D"),
                receta: RecetaArtefacto(modo: "txt2mesh", motorId: "hunyuan3d",
                                        motorVersion: "2.0"),
                prompt: TextosZona02b.texto("zona02b.galeria.demo.silla"), score: 0.61,
                modo: "metadato", tipo: "3d"),
        ]
    }
#endif

    // MARK: - Helpers

    private static func filtroModalidad(_ valor: String) -> [String]? {
        let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty || limpio == "todas" ? nil : [limpio]
    }

    private func establecerAviso(_ texto: String, esError: Bool) {
        aviso = texto
        avisoEsError = esError
    }

    private static func mensaje(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, texto) = error { return texto }
        return nil
    }

    private static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje): return mensaje
            case .datosNoValidos: return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.036")
            case .confirmacionInvalida: return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.038")
            }
        }
        if let runner = error as? RunnerError, case .tiempoAgotado = runner {
            return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.039")
        }
        return TextosZona02b.texto("zona02b.galeriaalmacenartefactosbusqueda.040")
    }
}
