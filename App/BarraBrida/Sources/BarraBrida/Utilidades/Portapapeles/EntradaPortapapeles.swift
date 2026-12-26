//
//  EntradaPortapapeles.swift — una cosa copiada
//

import Foundation

struct EntradaPortapapeles: Codable, Identifiable, Equatable, Sendable {
    enum Clase: String, Codable, Sendable { case texto, enlace, color, imagen, archivos }

    /// Un trozo del contenido en su propio archivo cifrado: el texto largo, el formato o la imagen.
    struct Pieza: Codable, Equatable, Sendable {
        let tipo: String
        let archivo: String
    }

    let id: UUID
    var fecha: Date
    let clase: Clase
    /// Lo que se ve y en lo que se busca. De un texto largo, solo el principio.
    let texto: String
    /// `true` si `texto` es todo lo copiado.
    let entero: Bool
    /// La app de la que se copió.
    let app: String?
    let nombreApp: String?
    var fijada = false
    let bytes: Int
    /// Para reconocer que se ha copiado otra vez lo mismo. Va dentro del índice cifrado.
    let huella: String
    var ancho: Int?
    var alto: Int?
    var miniatura: Data?
    var rutas: [String] = []
    var piezas: [Pieza] = []

    /// Cuánto texto se guarda en el índice; lo que pasa de aquí va en su pieza.
    static let textoEnIndice = 4_096
}

/// Lo leído del portapapeles, antes de guardarlo.
struct CopiaPortapapeles: Equatable, Sendable {
    let clase: EntradaPortapapeles.Clase
    let texto: String
    var rutas: [String] = []
    /// Tipo → contenido. Con texto lleva además su formato, si lo tenía.
    var datos: [String: Data] = [:]
    var app: String?
    var nombreApp: String?

    var bytes: Int { texto.utf8.count + datos.values.reduce(0) { $0 + $1.count } }
}

enum FiltroPortapapeles: String, CaseIterable, Sendable {
    case todo, texto, enlaces, imagenes, archivos, fijadas

    func admite(_ entrada: EntradaPortapapeles) -> Bool {
        switch self {
        case .todo: true
        case .texto: entrada.clase == .texto || entrada.clase == .color
        case .enlaces: entrada.clase == .enlace
        case .imagenes: entrada.clase == .imagen
        case .archivos: entrada.clase == .archivos
        case .fijadas: entrada.fijada
        }
    }
}

struct AjustesPortapapeles: Codable, Equatable, Sendable {
    var maximo = 200
    var dias = 30
    var pegarDirecto = false
    var pausado = false
    /// Apps de las que no se guarda nada, además de los gestores de contraseñas.
    var excluidas: [String] = []

    init() {}

    /// Campo a campo: uno nuevo en otra versión no puede hacer olvidar las apps excluidas ni la pausa.
    init(from decoder: any Decoder) throws {
        let caja = try decoder.container(keyedBy: CodingKeys.self)
        maximo = try caja.decodeIfPresent(Int.self, forKey: .maximo) ?? maximo
        dias = try caja.decodeIfPresent(Int.self, forKey: .dias) ?? dias
        pegarDirecto = try caja.decodeIfPresent(Bool.self, forKey: .pegarDirecto) ?? pegarDirecto
        pausado = try caja.decodeIfPresent(Bool.self, forKey: .pausado) ?? pausado
        excluidas = try caja.decodeIfPresent([String].self, forKey: .excluidas) ?? excluidas
    }

    static let maximos = [50, 200, 500]
    static let plazos = [1, 7, 30, 90]
    /// Todo lo guardado, imágenes incluidas.
    static let bytesMaximos = 200_000_000
    /// Una sola copia.
    static let bytesPorCopia = 20_000_000
}
