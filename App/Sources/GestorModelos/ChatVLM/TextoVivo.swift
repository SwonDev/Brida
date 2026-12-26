//
//  TextoVivo.swift — Un aviso que se guarda por su causa y se dice en el idioma de cada momento
//

/// Un aviso puede seguir en pantalla después de cambiar de idioma: se compone al pintarlo, no al producirse.
struct TextoVivo: Equatable, ExpressibleByStringLiteral, CustomStringConvertible {
    private let componer: () -> String

    init(_ componer: @autoclosure @escaping () -> String) { self.componer = componer }
    init(stringLiteral texto: String) { componer = { texto } }

    var texto: String { componer() }
    var description: String { texto }

    static func == (uno: TextoVivo, otro: TextoVivo) -> Bool { uno.texto == otro.texto }
}
