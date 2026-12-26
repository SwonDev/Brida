//
//  AspectoWidget+Tema.swift — lo que el widget necesita saber del estilo
//

extension AspectoWidgetBrida {
    public init(_ aspecto: AspectoBrida, tamano: TamanoTextoBrida = .estandar) {
        let ficha = aspecto.ficha
        func colores(_ p: PaletaTema) -> Colores {
            Colores(fondo: p.fondo.hex, superficie: p.superficie.hex, linea: p.bordePanel.hex, texto: p.texto.hex,
                    secundario: p.secundario.hex, trabajando: p.trabajando.hex, acento: p.acento.hex, tono: p.tono.hex)
        }
        let letra: Letra = switch ficha.letra {
        case .brida: .brida
        case .consola: .fija
        case .prensa, .literata: .remate
        case .rubik, .cuaderno: .redonda
        case .hanken, .archivo, .schibsted, .atkinson, .figtree, .host: .sistema
        }
        let trazo: Double? = switch ficha.iconos {
        case .pixel: nil
        case .linea: 1.5
        case .duotono, .mano: 1.7
        case .solido: 2.3
        }
        self.init(claro: colores(ficha.paletas.claro), oscuro: colores(ficha.paletas.oscuro), letra: letra, trazoIconos: trazo,
                  letras: .init(rotulo: ficha.letra.rotulo(.media), lectura: ficha.letra.lectura), radio: ficha.forma.radioControl,
                  escalaLetra: tamano == .estandar ? nil : tamano.escala)
    }
}
