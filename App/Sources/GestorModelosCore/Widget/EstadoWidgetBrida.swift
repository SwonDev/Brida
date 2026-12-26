//
//  EstadoWidgetBrida.swift — instantánea compartida entre Brida y WidgetKit
//

import Foundation

/// Los valores del estilo que el widget pinta. Van resueltos: la extensión no lleva los temas de Brida.
public struct AspectoWidgetBrida: Codable, Sendable, Equatable {
    public struct Colores: Codable, Sendable, Equatable {
        public let fondo, superficie, linea, texto, secundario, trabajando: UInt32
        /// El color de la marca del estilo y el del fondo al que tiende. Lo que guardó una Brida anterior no los trae.
        public let acento, tono: UInt32?

        public init(fondo: UInt32, superficie: UInt32, linea: UInt32, texto: UInt32, secundario: UInt32, trabajando: UInt32,
                    acento: UInt32? = nil, tono: UInt32? = nil) {
            self.acento = acento
            self.tono = tono
            self.fondo = fondo
            self.superficie = superficie
            self.linea = linea
            self.texto = texto
            self.secundario = secundario
            self.trabajando = trabajando
        }
    }

    /// El widget usa las letras de la marca o la familia de macOS más cercana al estilo.
    public enum Letra: String, Codable, Sendable { case brida, sistema, remate, redonda, fija }

    /// Los nombres de las letras del estilo, que viajan con el widget: la de los rótulos y las cifras, y la de lo que se lee.
    public struct Letras: Codable, Sendable, Equatable {
        public let rotulo, lectura: String

        public init(rotulo: String, lectura: String) {
            self.rotulo = rotulo
            self.lectura = lectura
        }
    }

    public let claro, oscuro: Colores
    /// La familia de macOS más cercana, si falta la del estilo.
    public let letra: Letra
    public let letras: Letras?
    /// Cuánto redondea el estilo sus botones y sus barras.
    public let radio: Double?
    /// Grosor del trazo de los iconos en un lienzo de 24; sin él, los de píxel. Lo que guardó una Brida anterior no lo trae.
    public let trazoIconos: Double?
    /// Cuánto crece la letra sobre la estándar, según el tamaño elegido en Brida. Sin él, nada.
    public let escalaLetra: Double?

    public init(claro: Colores, oscuro: Colores, letra: Letra, trazoIconos: Double? = nil, letras: Letras? = nil, radio: Double? = nil,
                escalaLetra: Double? = nil) {
        self.escalaLetra = escalaLetra
        self.letras = letras
        self.radio = radio
        self.claro = claro
        self.oscuro = oscuro
        self.letra = letra
        self.trazoIconos = trazoIconos
    }
}

/// Un modelo cargado, con el nombre que lleva en la app.
public struct ModeloWidgetBrida: Codable, Sendable, Equatable {
    /// Su logotipo ya dibujado, con el fondo que necesita para verse en cada apariencia: la extensión no lleva los de la app.
    public struct Logo: Codable, Sendable, Equatable {
        public let claro, oscuro: Data
        /// El dibujo va suelto, sin un fondo propio: en un widget teñido basta su silueta.
        public let suelto: Bool

        public init(claro: Data, oscuro: Data, suelto: Bool) {
            self.claro = claro
            self.oscuro = oscuro
            self.suelto = suelto
        }
    }

    public let id: String
    public let nombre: String
    public let motor: String?
    public let memoriaGib: Double?
    /// En reposo, lo que ocupará al contestar; nil si no lo está.
    public let alUsarGib: Double?
    public var logo: Logo?

    /// «37,9 GB» o, en reposo, «0,9 → 36 GB».
    public func memoria(locale: Locale = .current) -> String? {
        memoriaGib.map { ahora in
            // El widget se compila solo con este archivo: `MemoriaEnReposo.corta` dice lo mismo en la app.
            guard let alUsarGib, alUsarGib > ahora else { return MemoriaWidgetBrida.gib(ahora, locale: locale) }
            return "\(MemoriaWidgetBrida.numero(ahora, locale: locale)) → \(MemoriaWidgetBrida.gib(alUsarGib, locale: locale))"
        }
    }

    public init(id: String, nombre: String, motor: String? = nil, memoriaGib: Double? = nil, alUsarGib: Double? = nil, logo: Logo? = nil) {
        self.id = id
        self.nombre = nombre
        self.motor = motor
        self.memoriaGib = memoriaGib
        self.alUsarGib = alUsarGib
        self.logo = logo
    }
}

/// Lo que se está descargando.
public struct DescargaWidgetBrida: Codable, Sendable, Equatable {
    public let nombre: String
    /// Nil si aún no se sabe cuánto falta.
    public let fraccion: Double?
    public let enPausa: Bool

    public init(nombre: String, fraccion: Double? = nil, enPausa: Bool = false) {
        self.nombre = nombre
        self.fraccion = fraccion
        self.enPausa = enPausa
    }

    public var porcentaje: Int? { fraccion.map { Int((min(1, max(0, $0)) * 100).rounded()) } }
}

public struct EstadoWidgetBrida: Codable, Sendable, Equatable {
    public let version: Int
    public let actualizado: Date
    public let modelo: String
    public let motor: String?
    public let memoria: String
    public let memoriaFraccion: Double?
    public let descarga: String
    public let descargaActiva: Bool
    /// Id de la generación más reciente. Opcional: las instantáneas anteriores no lo llevan.
    public let ultimaGeneracion: String?
    /// Cuándo acabó.
    public let ultimaFecha: Date?
    /// Estilo de Brida. Sin él, el widget lleva los grises de siempre.
    public let aspecto: AspectoWidgetBrida?
    /// Los que están cargados. Nil en lo que guardó una Brida anterior, que solo decía el primero.
    public var modelos: [ModeloWidgetBrida]?
    public let descargando: DescargaWidgetBrida?
    /// Estados estables para que el widget no compare el texto ya traducido. Nil en instantáneas anteriores.
    public let modeloSinDato: Bool?
    public let modeloSinCargar: Bool?
    public let descargaSinDato: Bool?
    public let descargaEnCurso: Bool?

    public init(
        version: Int = 1,
        actualizado: Date = Date(),
        modelo: String,
        motor: String? = nil,
        memoria: String,
        memoriaFraccion: Double? = nil,
        descarga: String,
        descargaActiva: Bool,
        ultimaGeneracion: String? = nil,
        ultimaFecha: Date? = nil,
        aspecto: AspectoWidgetBrida? = nil,
        modelos: [ModeloWidgetBrida]? = nil,
        descargando: DescargaWidgetBrida? = nil,
        modeloSinDato: Bool? = nil,
        modeloSinCargar: Bool? = nil,
        descargaSinDato: Bool? = nil,
        descargaEnCurso: Bool? = nil
    ) {
        self.ultimaFecha = ultimaFecha
        self.modelos = modelos
        self.descargando = descargando
        self.modeloSinDato = modeloSinDato
        self.modeloSinCargar = modeloSinCargar
        self.descargaSinDato = descargaSinDato
        self.descargaEnCurso = descargaEnCurso
        self.version = version
        self.actualizado = actualizado
        self.modelo = modelo
        self.motor = motor
        self.memoria = memoria
        self.memoriaFraccion = memoriaFraccion
        self.descarga = descarga
        self.descargaActiva = descargaActiva
        self.ultimaGeneracion = ultimaGeneracion
        self.aspecto = aspecto
    }

    /// Este archivo también se compila en el widget, que no lleva los catálogos de Brida.
    public static let sinDato = EstadoWidgetBrida(modelo: "Sin dato", memoria: "Sin dato", descarga: "Sin dato",
                                                  descargaActiva: false)

    /// Brida lo reescribe cada vez que cambia una cifra, y la memoria cambia a cada momento: pasado este rato sin hacerlo,
    /// Brida está cerrada y lo que hay es de entonces.
    public static let vigencia: TimeInterval = 15 * 60

    /// Reconoce también las instantáneas anteriores, que guardaban el texto ya traducido en los tres idiomas.
    public var esModeloSinDato: Bool { modeloSinDato ?? ["Sin dato", "No data", "无数据"].contains(modelo) }
    public var esModeloSinCargar: Bool {
        modeloSinCargar ?? ["Ningún modelo cargado", "No model loaded", "未加载任何模型"].contains(modelo)
    }
    public var esDescargaSinDato: Bool { descargaSinDato ?? ["Sin dato", "No data", "无数据"].contains(descarga) }
    public var esDescargaEnCurso: Bool {
        descargaEnCurso ?? ["Descarga en curso", "Download in progress", "正在下载"].contains(descarga)
    }

    public func esAntiguo(en momento: Date) -> Bool {
        self != .sinDato && momento.timeIntervalSince(actualizado) >= Self.vigencia
    }

    /// Cuándo hay que pintarlo: ahora y, si aún vale, cuando deje de valer.
    public func momentos(desde ahora: Date) -> [Date] {
        esAntiguo(en: ahora) ? [ahora] : [ahora, max(ahora, actualizado.addingTimeInterval(Self.vigencia))]
    }

    /// De cuándo es, corto: la hora si es de hoy y el día si no.
    public func cuando(en momento: Date, locale: Locale = .current, calendario: Calendar = .current) -> String {
        Self.corto(actualizado, en: momento, locale: locale, calendario: calendario)
    }

    /// Cuándo acabó lo último que se creó, igual de corto.
    public func cuandoLoUltimo(en momento: Date, locale: Locale = .current, calendario: Calendar = .current) -> String? {
        ultimaFecha.map { Self.corto($0, en: momento, locale: locale, calendario: calendario) }
    }

    private static func corto(_ fecha: Date, en momento: Date, locale: Locale, calendario: Calendar) -> String {
        let estilo = Date.FormatStyle(calendar: calendario, timeZone: calendario.timeZone)
        let corto = calendario.isDate(fecha, inSameDayAs: momento)
            ? estilo.hour().minute() : estilo.day().month(.defaultDigits)
        return fecha.formatted(corto.locale(locale))
    }
}

/// La memoria se publica como «65,8 de 128 GB»; el widget la pinta en el idioma de macOS.
public enum MemoriaWidgetBrida {
    /// Las dos cifras, con el separador decimal de quien lo lee. `nil` si no hay lectura.
    public static func cifras(_ memoria: String, locale: Locale = .current) -> (usada: String, total: String)? {
        let partes = memoria.components(separatedBy: " de ")
        guard partes.count == 2, let total = partes[1].split(separator: " ").first else { return nil }
        return (cifra(partes[0], locale), cifra(String(total), locale))
    }

    /// «37,9 GB»: lo que ocupa un modelo.
    public static func gib(_ valor: Double, locale: Locale = .current) -> String {
        conUnidad(numero(valor, locale: locale))
    }

    /// «0,9», sin la unidad.
    static func numero(_ valor: Double, locale: Locale) -> String {
        valor.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
    }

    private static func conUnidad(_ cifra: String) -> String { cifra + " GB" }

    /// «96,4 GB»: lo que se usa, sin el total.
    public static func usada(_ memoria: String, locale: Locale = .current) -> String? {
        cifras(memoria, locale: locale).map { conUnidad($0.usada) }
    }

    /// Lo ocupado, de 0 a 1. `nil` si no hay lectura.
    public static func fraccion(_ memoria: String) -> Double? {
        let partes = memoria.components(separatedBy: " de ")
        guard partes.count == 2, let usada = numero(partes[0]), let total = partes[1].split(separator: " ").first.flatMap({ numero(String($0)) }),
              total > 0 else { return nil }
        return min(1, max(0, usada / total))
    }

    private static func numero(_ texto: String) -> Double? {
        Double(texto.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."))
    }

    private static func cifra(_ texto: String, _ locale: Locale) -> String {
        numero(texto).map { numero($0, locale: locale) } ?? texto
    }
}

/// Solo agrupa lo que se ve: la hora de publicación no provoca recargas.
public struct ClaveEstadoWidgetBrida: Sendable, Equatable {
    public let modelo: String
    public let motor: String?
    public let memoria: String
    public let descarga: String
    public let descargaActiva: Bool
    public let ultimaGeneracion: String?
    public let aspecto: AspectoWidgetBrida?
    public let modelos: [ModeloWidgetBrida]?
    public let descargando: DescargaWidgetBrida?
    public let modeloSinDato: Bool?
    public let modeloSinCargar: Bool?
    public let descargaSinDato: Bool?
    public let descargaEnCurso: Bool?

    public init(estado: EstadoWidgetBrida) {
        // Los logotipos se dibujan al publicar: dependen del modelo y del estilo, que ya están.
        modelos = estado.modelos?.map { modelo in
            var copia = modelo
            copia.logo = nil
            return copia
        }
        descargando = estado.descargando
        modelo = estado.modelo
        motor = estado.motor
        memoria = estado.memoria
        descarga = estado.descarga
        descargaActiva = estado.descargaActiva
        ultimaGeneracion = estado.ultimaGeneracion
        aspecto = estado.aspecto
        modeloSinDato = estado.modeloSinDato
        modeloSinCargar = estado.modeloSinCargar
        descargaSinDato = estado.descargaSinDato
        descargaEnCurso = estado.descargaEnCurso
    }
}

public enum AlmacenEstadoWidgetBrida {
    public static let nombreArchivo = "estado-widget.json"
    public static let version = 1
    public static let nombreWidget = "BridaWidget"
    public static let sufijoWidget = "BridaWidget"
    /// Los valores se guardan siempre en español: el widget sigue el idioma de macOS, que puede
    /// no ser el de Brida, y los traduce al pintarlos.
    public static let idioma = Locale(identifier: "es")

    /// La extensión lee su contenedor; Brida publica allí una instantánea pequeña.
    public static func urlContenedor(
        bundleIdWidget: String,
        hogar: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        hogar.appendingPathComponent(
            "Library/Containers/\(bundleIdWidget)/Data/Library/Application Support/Brida",
            isDirectory: true
        )
    }

    public static func urlEstado(
        bundleIdWidget: String,
        hogar: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        urlContenedor(bundleIdWidget: bundleIdWidget, hogar: hogar)
            .appendingPathComponent(nombreArchivo)
    }

    /// El sandbox resuelve su hogar al contenedor de la extensión.
    public static func urlEstadoEnContenedorActual(
        hogar: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        hogar.appendingPathComponent("Library/Application Support/Brida", isDirectory: true)
            .appendingPathComponent(nombreArchivo)
    }

    public static func leer(_ url: URL) -> EstadoWidgetBrida? {
        guard let datos = try? Data(contentsOf: url),
              let estado = try? JSONDecoder().decode(EstadoWidgetBrida.self, from: datos),
              estado.version == version else { return nil }
        return estado
    }

    /// La sustitución atómica evita que WidgetKit lea un JSON incompleto.
    public static func escribir(_ estado: EstadoWidgetBrida, en url: URL) throws {
        guard estado.version == version else { return }
        let datos = try JSONEncoder().encode(estado)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try datos.write(to: url, options: .atomic)
    }
}

/// Enlace profundo a una generación concreta: `brida://seccion/galeria?generacion=<id>`.
/// Es la única fuente del formato: el analizador de enlaces y los llamadores lo usan igual.
public enum EnlaceGeneracionBrida {
    public static let longitudMaxima = 120

    /// Ids de trabajo: letras, cifras, guion y guion bajo. Sin espacios ni caracteres de control.
    public static func idValido(_ id: String) -> Bool {
        guard (1...longitudMaxima).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { escalar in
            switch escalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x5F: return true
            default: return false
            }
        }
    }

    static let galeria = "brida://seccion/galeria"
    static let asistente = "brida://seccion/asistente"
    static let conectarHarnesses = "brida://seccion/harnesses?pestana=conectar"
    static let diagnosticoAsistente = "brida://seccion/asistente?pestana=diagnostico"

    /// Enlace fijo a la sección del Asistente: la única entrada del Asistente desde la barra.
    public static let enlaceAsistente = URL(string: asistente)

    /// Enlace fijo a la pestaña donde se conectan los harnesses, para los avisos de la barra.
    public static let enlaceConectarHarnesses = URL(string: conectarHarnesses)

    /// Enlace fijo a la pestaña donde el Asistente enseña y aplica los arreglos del Autopiloto.
    public static let enlaceDiagnostico = URL(string: diagnosticoAsistente)

    public static func url(jobId: String) -> URL? {
        guard idValido(jobId) else { return nil }
        return URL(string: "\(galeria)?generacion=\(jobId)")
    }

    static let motores = "brida://seccion/motores?motor="

    /// Ficha de un motor en su sección, donde se explica por qué está bloqueado y se decide.
    public static func url(motor: String) -> URL? {
        guard idValido(motor) else { return nil }
        return URL(string: motores + motor)
    }
}
