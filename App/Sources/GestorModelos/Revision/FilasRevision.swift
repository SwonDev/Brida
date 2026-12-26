//
//  FilasRevision.swift — los cambios de un archivo, convertidos en las filas que se ven
//
//  Una fila es una línea (o dos, lado a lado), el salto entre dos trozos, un comentario o un aviso de que hay más.
//  Todo son valores: se calculan fuera del hilo principal y la tabla solo los dibuja.
//

import Foundation
import GestorModelosCore

nonisolated enum ModoRevision: String, Sendable, CaseIterable, Hashable {
    /// Lo de antes y lo de ahora, uno debajo de otro.
    case seguido
    case ladoALado
}

/// En qué versión del archivo está una línea.
nonisolated enum LadoRevision: String, Codable, Sendable, Hashable {
    case antes, ahora
}

/// La posición de una línea en un archivo: con ella se comenta, se salta y se sigue.
nonisolated struct SitioLinea: Hashable, Sendable {
    let lado: LadoRevision
    let numero: Int
}

nonisolated struct LineaRevision: Sendable, Equatable {
    let tipo: LineaCambio.Tipo
    let antes: Int?
    let ahora: Int?
    let visible: LineaVisible
    /// Lo que cambia respecto a su pareja, en caracteres de `visible`.
    let cambio: Range<Int>?
    /// Una línea larguísima se enseña por partes. La primera es la 0.
    var parte = 0
    /// Las que siguen a la primera no repiten su número.
    var sigue: Bool { parte > 0 }

    var sitio: SitioLinea? {
        if let ahora { return SitioLinea(lado: .ahora, numero: ahora) }
        return antes.map { SitioLinea(lado: .antes, numero: $0) }
    }
}

nonisolated enum FilaRevision: Sendable, Equatable {
    case linea(LineaRevision)
    /// Lado a lado: falta un lado si la línea solo está en el otro.
    case pareja(LineaRevision?, LineaRevision?)
    /// Líneas iguales que no se enseñan, y el apartado en el que empieza lo que sigue. `hueco` las distingue de otras.
    case salto(lineas: Int?, dentroDe: String, hueco: Int)
    /// En todo el archivo solo cambia cómo acaban las líneas.
    case soloFinales
    /// Una línea tan larga que falta parte: cuántos caracteres.
    case restoDeLinea(SitioLinea, faltan: Int)
    /// El archivo no está entero.
    case restoDeArchivo(vistas: Int)
    case comentario(UUID)
    case redactando
    /// Con todos los archivos seguidos: aquí empieza otro.
    case archivo(String)
    /// Con todos los archivos seguidos: uno que no se enseña línea a línea, o que aún no se ha leído.
    case aparte(String)

    /// La línea de la que habla la fila: la de ahora si la hay.
    var sitio: SitioLinea? {
        switch self {
        case .linea(let linea): linea.sigue ? nil : linea.sitio
        case .pareja(let antes, let ahora): (ahora?.sigue == true || antes?.sigue == true) ? nil : ahora?.sitio ?? antes?.sitio
        default: nil
        }
    }

    /// Todas las líneas que enseña.
    var sitios: [SitioLinea] {
        switch self {
        case .linea(let linea):
            linea.sigue ? [] : [linea.antes.map { SitioLinea(lado: .antes, numero: $0) },
                                linea.ahora.map { SitioLinea(lado: .ahora, numero: $0) }].compactMap(\.self)
        case .pareja(let antes, let ahora):
            [antes, ahora].compactMap { $0 }.filter { !$0.sigue }.compactMap(\.sitio)
        default: []
        }
    }

    /// Como `sitios.contains`, sin hacer la lista: se pregunta a miles de filas seguidas.
    func ensena(_ sitio: SitioLinea) -> Bool {
        switch self {
        case .linea(let linea): !linea.sigue && (sitio.lado == .antes ? linea.antes : linea.ahora) == sitio.numero
        case .pareja(let antes, let ahora): (antes?.sigue == false && antes?.sitio == sitio) || (ahora?.sigue == false && ahora?.sitio == sitio)
        default: false
        }
    }

    /// La identidad de lo que se dibuja con SwiftUI entre las líneas; las líneas la tienen por su sitio.
    var clave: String {
        switch self {
        case .comentario(let id): id.uuidString
        case .redactando: "redactando"
        case .restoDeLinea(let sitio, _): "resto-\(sitio.lado.rawValue)-\(sitio.numero)"
        case .restoDeArchivo: "resto"
        case .soloFinales: "finales"
        case .salto(_, _, let hueco): "salto-\(hueco)"
        case .archivo: "archivo"
        case .aparte: "aparte"
        default: sitio.map { "\($0.lado.rawValue)-\($0.numero)" } ?? "salto"
        }
    }

    func dice(_ texto: String) -> Bool {
        switch self {
        case .linea(let linea): linea.visible.texto.hasPrefix(texto)
        case .pareja(let antes, let ahora): (ahora ?? antes)?.visible.texto.hasPrefix(texto) ?? false
        default: false
        }
    }
}

/// Las filas de un archivo dentro de la tabla. Con todos seguidos hay una por archivo, en su orden.
nonisolated struct SeccionFilas: Sendable, Equatable {
    let ruta: String
    let filas: Range<Int>
}

nonisolated extension [SeccionFilas] {
    /// La que contiene una fila: van seguidas, así que se busca por mitades.
    func de(fila: Int) -> SeccionFilas? {
        var (bajo, alto) = (startIndex, endIndex)
        while bajo < alto {
            let medio = (bajo + alto) / 2
            if self[medio].filas.upperBound <= fila { bajo = medio + 1 } else { alto = medio }
        }
        return indices.contains(bajo) && self[bajo].filas.contains(fila) ? self[bajo] : nil
    }

    func de(ruta: String) -> SeccionFilas? { first { $0.ruta == ruta } }
}

nonisolated enum FilasRevision {
    /// El hueco que va detrás del último cambio, hasta el final del archivo.
    static let huecoFinal = 0

    /// `trozos` con las líneas iguales de los huecos que se han abierto. Salen de `entero`, el archivo de principio a fin.
    static func desplegar(_ trozos: [TrozoCambio], con entero: [LineaCambio], huecos: Set<Int>) -> [TrozoCambio] {
        guard !huecos.isEmpty else { return trozos }
        func iguales(_ tramo: Range<Int>) -> [LineaCambio] {
            entero.filter { linea in linea.tipo == .igual && linea.despues.map(tramo.contains) ?? false }
        }
        var hechos: [TrozoCambio] = []
        var siguiente = 1
        for trozo in trozos {
            if let hueco = hueco(antesDe: trozo), huecos.contains(hueco), hueco > siguiente {
                let anterior = siguiente > 1 ? hechos.popLast() : nil
                hechos.append(TrozoCambio(dentroDe: anterior?.dentroDe ?? "",
                                          lineas: (anterior?.lineas ?? []) + iguales(siguiente..<hueco) + trozo.lineas))
            } else {
                hechos.append(trozo)
            }
            siguiente = (trozo.lineas.last { $0.despues != nil }?.despues).map { $0 + 1 } ?? siguiente
        }
        if huecos.contains(huecoFinal), let ultimo = hechos.popLast() {
            hechos.append(TrozoCambio(dentroDe: ultimo.dentroDe, lineas: ultimo.lineas + iguales(siguiente..<Int.max)))
        }
        return hechos
    }

    /// Un hueco se llama como la primera línea que sigue a lo que falta.
    static func hueco(antesDe trozo: TrozoCambio) -> Int? { trozo.lineas.lazy.compactMap(\.despues).first }

    /// El hueco en el que cae una línea que no se está viendo.
    static func hueco(de linea: Int, en trozos: [TrozoCambio]) -> Int? {
        var siguiente = 1
        for trozo in trozos {
            guard let hueco = hueco(antesDe: trozo) else { continue }
            if (siguiente..<max(siguiente, hueco)).contains(linea) { return hueco }
            siguiente = (trozo.lineas.last { $0.despues != nil }?.despues ?? siguiente) + 1
        }
        return linea >= siguiente ? huecoFinal : nil
    }

    /// Si detrás de lo último puede quedar algo: git enseña tres líneas iguales, y si hay menos es que se acaba ahí.
    private static func puedeSeguir(_ trozos: [TrozoCambio]) -> Bool {
        guard let lineas = trozos.last?.lineas, let ultima = lineas.last, !ultima.sinSalto else { return false }
        return lineas.count > 3 && lineas.suffix(3).allSatisfy { $0.tipo == .igual }
    }

    /// Si lo único que cambia en todo el archivo es cómo acaban las líneas.
    private static func soloCambianLosFinales(_ trozos: [TrozoCambio]) -> Bool {
        var hay = false
        for trozo in trozos {
            var menos: [LineaCambio] = [], mas: [LineaCambio] = []
            for linea in trozo.lineas + [LineaCambio(tipo: .igual, antes: nil, despues: nil, texto: "")] {
                switch linea.tipo {
                case .menos: menos.append(linea)
                case .mas: mas.append(linea)
                case .igual:
                    guard menos.count == mas.count, zip(menos, mas).allSatisfy({ antes, ahora in
                        let (a, finA) = FinDeLinea.separar(antes), (b, finB) = FinDeLinea.separar(ahora)
                        return finA != finB && a.utf8.elementsEqual(b.utf8)
                    }) else { return false }
                    hay = hay || !menos.isEmpty
                    (menos, mas) = ([], [])
                }
            }
        }
        return hay
    }

    /// Las filas de `trozos`. `entero` dice que ya se ve hasta el final. `enteras` son las líneas larguísimas que se ha pedido ver enteras.
    static func hacer(_ trozos: [TrozoCambio], modo: ModoRevision, recortado: Bool = false,
                      hastaElFinal: Bool = true, enteras: Set<SitioLinea> = []) -> [FilaRevision] {
        var filas: [FilaRevision] = []
        filas.reserveCapacity(trozos.reduce(0) { $0 + $1.lineas.count + 1 })
        if !recortado, soloCambianLosFinales(trozos) { filas.append(.soloFinales) }
        var ultima: Int?
        let corriente = FinDeLinea.corriente(trozos)
        for trozo in trozos {
            let primera = trozo.lineas.lazy.compactMap(\.despues).first ?? trozo.lineas.lazy.compactMap(\.antes).first
            let faltan = primera.map { $0 - (ultima ?? 0) - 1 }
            // Al principio del archivo no se ha saltado nada.
            if let faltan, faltan > 0 || ultima != nil {
                // Si el apartado se acaba de leer justo encima, no hace falta repetirlo.
                let leido = trozo.dentroDe.isEmpty || (faltan < 20 && filas.suffix(8).contains { $0.dice(trozo.dentroDe) })
                filas.append(.salto(lineas: faltan > 0 ? faltan : nil, dentroDe: leido ? "" : trozo.dentroDe,
                                    hueco: hueco(antesDe: trozo) ?? -filas.count))
            }
            ultima = trozo.lineas.last(where: { $0.despues != nil })?.despues ?? ultima ?? 0
            poner(trozo.lineas, modo: modo, corriente: corriente, enteras: enteras, en: &filas)
        }
        if recortado {
            filas.append(.restoDeArchivo(vistas: trozos.reduce(0) { $0 + $1.lineas.count }))
        } else if !hastaElFinal, puedeSeguir(trozos) {
            filas.append(.salto(lineas: nil, dentroDe: "", hueco: huecoFinal))
        }
        return filas
    }

    private static func poner(_ lineas: [LineaCambio], modo: ModoRevision, corriente: FinDeLinea?, enteras: Set<SitioLinea>,
                              en filas: inout [FilaRevision]) {
        var i = 0
        while i < lineas.count {
            if lineas[i].tipo == .igual {
                let partes = partir(lineas[i], cambio: nil, enteras: enteras)
                filas += modo == .seguido ? partes : partes.map { fila in
                    guard case .linea(let linea) = fila else { return fila }
                    return .pareja(linea, linea)
                }
                i += 1
                continue
            }
            // Un bloque que cambia: primero lo que se quita y después lo que se pone.
            var menos: [LineaCambio] = [], mas: [LineaCambio] = []
            while i < lineas.count, lineas[i].tipo == .menos { menos.append(lineas[i]); i += 1 }
            while i < lineas.count, lineas[i].tipo == .mas { mas.append(lineas[i]); i += 1 }
            let cambios = zip(menos, mas).map { par in
                DiferenciaLinea.tramos(antes: corta(par.0).texto, ahora: corta(par.1).texto)
            }
            let notas = zip(menos, mas).map(FinDeLinea.notas)
            let quitadas = menos.enumerated().map { n, linea in
                partir(linea, cambio: n < cambios.count ? cambios[n]?.antes : nil, nota: n < notas.count ? notas[n].antes : FinDeLinea.nota(linea, corriente: corriente),
                       enteras: enteras)
            }
            let puestas = mas.enumerated().map { n, linea in
                partir(linea, cambio: n < cambios.count ? cambios[n]?.ahora : nil, nota: n < notas.count ? notas[n].ahora : FinDeLinea.nota(linea, corriente: corriente),
                       enteras: enteras)
            }
            switch modo {
            case .seguido:
                filas += quitadas.joined()
                filas += puestas.joined()
            case .ladoALado:
                for n in 0..<max(quitadas.count, puestas.count) {
                    juntar(n < quitadas.count ? quitadas[n] : [], n < puestas.count ? puestas[n] : [], en: &filas)
                }
            }
        }
    }

    /// Dos líneas, lado a lado. Si una va en más partes que la otra, el hueco queda vacío.
    private static func juntar(_ antes: [FilaRevision], _ ahora: [FilaRevision], en filas: inout [FilaRevision]) {
        func linea(_ fila: FilaRevision) -> LineaRevision? {
            if case .linea(let linea) = fila { linea } else { nil }
        }
        let a = antes.compactMap(linea), b = ahora.compactMap(linea)
        for n in 0..<max(a.count, b.count) {
            filas.append(.pareja(n < a.count ? a[n] : nil, n < b.count ? b[n] : nil))
        }
        filas += (antes + ahora).filter { if case .restoDeLinea = $0 { true } else { false } }
    }

    private static func corta(_ linea: LineaCambio) -> LineaVisible {
        LineaVisible(FinDeLinea.separar(linea).cuerpo.prefix(LineaVisible.tope))
    }

    /// La línea en una fila. Si es larguísima, solo su principio y lo que falta, o por partes si se ha pedido entera.
    private static func partir(_ linea: LineaCambio, cambio: Range<Int>?, nota: String? = nil,
                               enteras: Set<SitioLinea>) -> [FilaRevision] {
        let cuerpo = FinDeLinea.separar(linea).cuerpo
        func hecha(_ visible: LineaVisible, parte: Int = 0) -> FilaRevision {
            .linea(LineaRevision(tipo: linea.tipo, antes: linea.antes, ahora: linea.despues, visible: visible,
                                 cambio: parte > 0 ? nil : cambio, parte: parte))
        }
        // En bytes se sabe al momento; en letras habría que recorrerla.
        guard cuerpo.utf8.count > LineaVisible.tope, cuerpo.count > LineaVisible.tope else {
            return [hecha(LineaVisible(cuerpo, nota: nota))]
        }
        let sitio = LineaRevision(tipo: linea.tipo, antes: linea.antes, ahora: linea.despues,
                                  visible: LineaVisible(""), cambio: nil).sitio
        guard let sitio, enteras.contains(sitio) else {
            let resto = cuerpo.count - LineaVisible.tope
            return [hecha(LineaVisible(cuerpo.prefix(LineaVisible.tope), nota: nota))] + (sitio.map { [.restoDeLinea($0, faltan: resto)] } ?? [])
        }
        var partes: [FilaRevision] = [], queda = cuerpo
        while !queda.isEmpty {
            let parte = queda.prefix(LineaVisible.tope)
            partes.append(hecha(LineaVisible(parte), parte: partes.count))
            queda = queda[parte.endIndex...]
        }
        return partes
    }
}
