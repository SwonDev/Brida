//
//  CentroSaludPresentacion.swift — modelo de presentación del Centro de salud
//
//  Deriva los siete estados de la vista de la instantánea de `centro_salud` que
//  emiten `salud estado` y `salud comprobar` (DTO de `BackendCliente`) sin
//  recalcular la puntuación ni las causas: la app presenta, no puntúa.
//  Lo que el documento no trae se dice («sin puntuación», «sin verificación»),
//  nunca se sustituye por un cero ni por un número inventado. La frescura se mide
//  con el mismo umbral de 15 min.
//

import Foundation

/// Estado de la tarjeta del Centro. `obsoleto` y `parcial` conservan los datos:
/// no son un error, son una lectura con matices que la interfaz debe explicar.
public enum EstadoCentroSalud: Sendable, Equatable {
    case vacio
    case cargando
    case error(String)
    case correcto
    case problemas
    case parcial
    case obsoleto(antiguedad: String)
}

/// Una comprobación tal como se pinta: causa en texto legible y su tono.
public struct FilaCentroSalud: Identifiable, Sendable, Equatable {
    public enum Tono: Sendable, Equatable { case activo, trabajando, error, desconocido }

    public let id: String
    public let categoria: String
    public let causa: String
    public let detalle: String
    /// El código del servicio; `detalle` es su palabra en el idioma de la app.
    public let estado: String
    public let tono: Tono
    public let reparable: Bool
    /// El diagnóstico del Asistente que lo arregla; `nil` si no hay un arreglo de un clic.
    public let averia: String?
    /// Queda poco sitio en el disco: se arregla borrando algo desde Almacenamiento.
    public let faltaSitio: Bool
}

/// Todo lo que dibuja la tarjeta. Los campos opcionales son «no informado».
public struct PresentacionCentroSalud: Sendable, Equatable {
    public let estado: EstadoCentroSalud
    public let puntuacion: Int?
    public let cobertura: Double?
    public let capturado: String?
    public let proximaComprobacion: String?
    public let filas: [FilaCentroSalud]
    public let correctas: Int
    public let avisos: Int
    public let criticas: Int
    private let locale: Locale

    /// Cobertura por debajo de la cual la lectura es parcial aunque no haya fallos.
    public static let coberturaMinima: Double = 0.8

    /// Comprobaciones que no se pudieron hacer.
    public var pendientes: Int { filas.count { $0.tono == .desconocido } }

    /// La nota, solo con todo comprobado: con algo por comprobar un «100/100» diría lo que no se sabe.
    public var textoPuntuacion: String {
        if pendientes > 0 { return Self.texto("salud.falta-comprobar", locale, "\(pendientes)", "\(filas.count)") }
        return puntuacion.map { "\($0)/100" } ?? Self.texto("salud.puntuacion.sin-dato", locale)
    }

    /// Resumen counts, siempre con las tres palabras para no depender del color.
    public var textoConteo: String {
        [(correctas, "correcta"), (avisos, "aviso"), (criticas, "critica")].map { cuantas, clave in
            FormatoNumeros.plural(cuantas, Self.texto("salud.cuenta.\(clave)-uno", locale),
                                  Self.texto("salud.cuenta.\(clave)-otros", locale), locale: locale)
        }.joined(separator: " · ")
    }

    /// Fecha de captura ya legible; nunca se pinta el ISO crudo.
    public var capturadoLegible: String { FormatoNumeros.fecha(texto: capturado, locale: locale) }

    public var esVerde: Bool { estado == .correcto }

    /// Construye la presentación desde la instantánea de `centro_salud`. `ahora`
    /// es inyectable para pruebas deterministas. Al recargar se conserva la
    /// última lectura (marcada como anterior), no se vacía la tarjeta.
    public static func desde(
        _ instantanea: InstantaneaSalud?,
        cargando: Bool = false,
        error: String? = nil,
        ahora: Date = Date(),
        locale: Locale = IdiomaApp.localeActiva
    ) -> PresentacionCentroSalud {
        if let error { return vacia(estado: .error(error), locale: locale) }
        guard let doc = instantanea else { return vacia(estado: cargando ? .cargando : .vacio, locale: locale) }
        // Sin revisión previa `salud` responde `parcial`, sin puntuación y sin
        // comprobaciones: no hay salud que pintar, y tampoco se inventa.
        if doc.puntuacion == nil, doc.comprobaciones.isEmpty { return vacia(estado: .vacio, locale: locale) }
        let filas = juntarAlmacenamiento(doc.comprobaciones.map { c in
            FilaCentroSalud(
                id: c.id, categoria: textoCategoria(c.categoria, locale: locale),
                causa: c.causa.map { conNombre(textoCausa($0, locale: locale), c, locale: locale) }
                    ?? texto(c.estado == "correcto" ? "salud.causa.ninguna" : "salud.causa.sin-clasificar", locale),
                detalle: texto("salud.estado.\(estados.contains(c.estado) ? c.estado : "desconocido")", locale), estado: c.estado,
                tono: tonos[c.estado] ?? .desconocido, reparable: c.reparable == true,
                averia: c.reparable == true ? c.evidencias?.first { $0.tipo == "diagnostico" }?.valor : nil,
                faltaSitio: ["espacio_bajo", "espacio_critico"].contains(c.causa?.codigo))
        }, de: doc.comprobaciones)
        let criticas = filas.count { $0.estado == "critico" }
        let avisos = filas.count { $0.estado == "aviso" }
        let correctas = filas.count { $0.estado == "correcto" }
        let cobertura = doc.cobertura
        // Prioridad: los datos vencidos se anuncian siempre; por debajo, la cobertura
        // parcial y luego el resultado. Nunca se pinta verde con datos vencidos, y las
        // filas (incluidas las críticas) siguen visibles en todos los casos.
        let estado: EstadoCentroSalud
        if esObsoleto(doc.capturado, ahora: ahora) {
            estado = .obsoleto(antiguedad: antiguedadTexto(doc.capturado, ahora: ahora, locale: locale))
        } else if doc.estado == "parcial" || cobertura < coberturaMinima {
            estado = .parcial
        } else if doc.estado == "ok", criticas == 0, avisos == 0 {
            estado = .correcto
        } else {
            estado = .problemas
        }
        return PresentacionCentroSalud(
            estado: estado, puntuacion: doc.puntuacion, cobertura: cobertura,
            capturado: doc.capturado, proximaComprobacion: doc.proximaComprobacion,
            filas: filas, correctas: correctas, avisos: avisos, criticas: criticas, locale: locale)
    }

    /// Si el disco está conectado y si le queda sitio son dos comprobaciones para el servicio y una sola cosa para la persona:
    /// una fila con el peor de los dos estados y lo que les pase a ambos. Llegan ordenadas, la peor primero.
    private static func juntarAlmacenamiento(_ filas: [FilaCentroSalud], de comprobaciones: [ComprobacionSalud]) -> [FilaCentroSalud] {
        let suyas = zip(filas, comprobaciones).filter { ["almacenamiento", "espacio"].contains($1.categoria) }.map(\.0)
        guard suyas.count > 1 else { return filas }
        let gravedad: (FilaCentroSalud) -> Int = { [.error: 0, .trabajando: 1, .desconocido: 2, .activo: 3][$0.tono] ?? 3 }
        let peor = suyas.min { gravedad($0) < gravedad($1) } ?? suyas[0]
        // Con algo que contar, el «todo bien» de la otra sobra.
        let conCausa = suyas.filter { $0.tono != .activo }
        let causas = (conCausa.isEmpty ? [peor] : conCausa).map(\.causa)
        let averia = suyas.lazy.compactMap(\.averia).first
        let junta = FilaCentroSalud(
            id: peor.id, categoria: peor.categoria, causa: causas.joined(separator: " "), detalle: peor.detalle, estado: peor.estado, tono: peor.tono,
            reparable: suyas.contains(where: \.reparable), averia: averia, faltaSitio: suyas.contains(where: \.faltaSitio))
        return filas.compactMap { fila in fila.id == peor.id ? junta : suyas.contains { $0.id == fila.id } ? nil : fila }
    }

    private static func vacia(estado: EstadoCentroSalud, locale: Locale) -> PresentacionCentroSalud {
        PresentacionCentroSalud(estado: estado, puntuacion: nil, cobertura: nil,
                                capturado: nil, proximaComprobacion: nil,
                                filas: [], correctas: 0, avisos: 0, criticas: 0, locale: locale)
    }

    static let tonos: [String: FilaCentroSalud.Tono] = [
        "correcto": .activo, "no_aplica": .activo, "aviso": .trabajando, "critico": .error,
    ]
    private static let estados: Set = ["correcto", "aviso", "critico", "no_aplica"]
    // Las cinco categorías de `centro_salud` (`PESOS` de `centro_salud.py`), con el sitio libre dentro de Almacenamiento;
    // otra cosa se lee «Otros».
    private static let categorias = ["motores": "motores", "almacenamiento": "almacenamiento", "espacio": "almacenamiento",
                                     "backend": "backend", "modelos": "modelos"]

    public static func textoCategoria(_ categoria: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        texto("salud.categoria.\(categorias[categoria] ?? "otros")", locale)
    }

    /// El vigilante redacta la causa en español; en los demás idiomas la dice el catálogo por su código.
    private static func textoCausa(_ causa: CausaSalud, locale: Locale) -> String {
        guard IdiomaApp.codigoCatalogo(for: locale) != "es" else { return causa.resumen }
        return FormatoNumeros.textoCatalogo("salud.causa.\(causa.codigo)", respaldo: causa.resumen, locale: locale)
    }

    /// Dice de qué modelo o motor se habla: sin su nombre no hay nada que hacer con el aviso.
    private static func conNombre(_ causa: String, _ comprobacion: ComprobacionSalud, locale: Locale) -> String {
        guard let nombre = comprobacion.evidencias?.first(where: { ["modelo", "motor"].contains($0.tipo) })?.valor else { return causa }
        let limpia = causa.hasSuffix(".") || causa.hasSuffix("。") ? String(causa.dropLast()) : causa
        let visible = NombreModelo.visible(nombre).nombre
        let usos = comprobacion.evidencias?.first { $0.tipo == "usos" }?.valor.split(separator: ",")
            .filter { usosConocidos.contains(String($0)) }.map { texto("salud.uso.\($0)", locale) } ?? []
        return usos.isEmpty ? texto("salud.causa-con-nombre", locale, limpia, visible)
            : texto("salud.causa-con-usos", locale, limpia, visible, usos.joined(separator: ", "))
    }

    private static let usosConocidos: Set = ["imagen", "video", "musica", "audio_voz", "3d", "embeddings", "texto", "codigo", "multimodal"]

    private static func texto(_ clave: String, _ locale: Locale, _ argumentos: String...) -> String {
        let cadena = FormatoNumeros.textoCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return cadena }
        return String(format: cadena, locale: locale, arguments: argumentos.map { $0 as NSString })
    }

    private static func fecha(_ texto: String?) -> Date? {
        guard let texto else { return nil }
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime]
        return formato.date(from: texto)
    }

    public static func esObsoleto(_ capturado: String?, ahora: Date) -> Bool {
        guard let fecha = fecha(capturado) else { return true }
        return ahora.timeIntervalSince(fecha) > MarcaFrescura.umbralObsolecia
    }

    private static func antiguedadTexto(_ capturado: String?, ahora: Date, locale: Locale) -> String {
        guard let fecha = fecha(capturado) else { return texto("frescura.desconocida", locale) }
        return MarcaFrescura.antiguedad(fecha, ahora: ahora, locale: locale)
    }
}
