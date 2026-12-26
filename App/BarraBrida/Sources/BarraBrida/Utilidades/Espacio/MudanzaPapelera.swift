//
//  MudanzaPapelera.swift — llevar a la Papelera justo lo que se enseñó
//
//  Antes de mover cada cosa se vuelve a mirar todo: que siga siendo el mismo archivo, que se pueda tocar y que nadie lo tenga
//  abierto. Lo que no pasa se queda donde está y se dice por qué. Nada se borra del todo, tampoco si la Papelera falla.
//

import Foundation

/// Un archivo o una carpeta que se va entera.
struct PiezaEspacio: Hashable, Sendable {
    let ruta: String
    let identidad: IdentidadArchivo
    var bytes: Int64
    /// Con uno de estos programas en marcha, está en uso.
    var programas: Set<String> = []
    /// Con algo abierto en esta carpeta, también: el proyecto de un `node_modules`.
    var carpeta: String?

    init?(_ ruta: String, bytes: Int64 = 0) {
        guard let identidad = IdentidadArchivo(ruta) else { return nil }
        self.ruta = ruta
        self.identidad = identidad
        self.bytes = bytes
    }
}

protocol PapeleraMac: Sendable {
    /// Lo lleva a la Papelera de su disco. Lanza un error si ese disco no tiene.
    func mover(_ ruta: String) throws
}

struct PapeleraDelSistema: PapeleraMac {
    /// Con `trashItem`, el Finder sabe volver a ponerlo en su sitio.
    func mover(_ ruta: String) throws { try FileManager.default.trashItem(at: URL(fileURLWithPath: ruta), resultingItemURL: nil) }
}

struct ResultadoMudanza: Equatable, Sendable {
    struct Quedado: Equatable, Sendable {
        let ruta: String
        let veto: VetoEspacio
    }
    var movidas: [String] = []
    var bytes: Int64 = 0
    var quedadas: [Quedado] = []

    static func + (una: Self, otra: Self) -> Self {
        Self(movidas: una.movidas + otra.movidas, bytes: una.bytes + otra.bytes, quedadas: una.quedadas + otra.quedadas)
    }
}

struct MudanzaPapelera: Sendable {
    let guardas: GuardasEspacio
    let abiertos: any LectorAbiertos
    let papelera: any PapeleraMac

    /// Una sola lectura de lo abierto, hecha ahora, vale para todas: mover no tarda.
    func mover(_ piezas: [PiezaEspacio], ambito: [String]) async -> ResultadoMudanza {
        guard let uso = await abiertos.leer() else {
            return ResultadoMudanza(quedadas: piezas.map { .init(ruta: $0.ruta, veto: .sinSaber) })
        }
        let guardas = guardas, papelera = papelera
        return await enSegundoPlano {
            var resultado = ResultadoMudanza()
            for pieza in piezas {
                // Si se apaga la utilidad a medias, lo que falta se queda en su sitio.
                if Task.isCancelled { break }
                if let veto = Self.veto(pieza, guardas: guardas, uso: uso, ambito: ambito) {
                    resultado.quedadas.append(.init(ruta: pieza.ruta, veto: veto))
                    continue
                }
                do {
                    try papelera.mover(pieza.ruta)
                    resultado.movidas.append(pieza.ruta)
                    resultado.bytes += pieza.bytes
                } catch {
                    resultado.quedadas.append(.init(ruta: pieza.ruta, veto: .noSePudo))
                }
            }
            return resultado
        }
    }

    static func veto(_ pieza: PiezaEspacio, guardas: GuardasEspacio, uso: UsoDelMac, ambito: [String]) -> VetoEspacio? {
        guard IdentidadArchivo(pieza.ruta) == pieza.identidad else { return .cambiado }
        return guardas.veto(pieza.ruta, ambito: ambito) ?? (uso.usa(pieza) ? .abierto : nil)
    }
}
