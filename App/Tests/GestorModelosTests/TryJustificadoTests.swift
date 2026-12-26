//
//  TryJustificadoTests.swift — cada `try?` justificado
//
//  La lista blanca (`try-whitelist.json`, junto a este archivo) se revisa a
//  mano al añadir un `try?`. Una línea es una entrada; se excluyen las líneas
//  cuyo `try?` aparece solo en un comentario y la «forma» son los primeros 48
//  caracteres tras `try?` con los espacios colapsados (sin `await`).
//
//  `max_adopcion` es una constante revisada: la lista blanca solo puede
//  decrecer.
//

import Foundation
import Testing

@Suite("`try?` justificado", .estadoDePruebaPropio)
nonisolated struct TryJustificadoTests {
    /// Valor de adopción. Solo se ajusta en un cambio revisado, junto con
    /// `max_adopcion` del JSON. Se ajustó de 1515 a 1521 al unir la voz del
    /// Asistente, con sus sitios `try?` justificados.
    static let maxAdopcion = 1521

    struct Entrada: Decodable {
        let ruta: String
        let forma: String
        let categoria: String
        let estado: String
        let justificacion: String
    }

    struct ListaBlanca: Decodable {
        let maxAdopcion: Int
        let entradas: [Entrada]

        private enum CodingKeys: String, CodingKey {
            case maxAdopcion = "max_adopcion"
            case entradas
        }
    }

    struct Clave: Hashable {
        let ruta: String
        let forma: String
    }

    /// `App/`, tres niveles por encima de este archivo.
    static var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static var raizRepo: URL { raizApp.deletingLastPathComponent() }

    static var listaBlanca: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("try-whitelist.json")
    }

    static func cargarLista() throws -> ListaBlanca {
        let datos = try Data(contentsOf: listaBlanca)
        return try JSONDecoder().decode(ListaBlanca.self, from: datos)
    }

    // MARK: Forma de cada `try?`

    /// Forma normalizada de la llamada tras el primer `try?`; `nil` si la línea
    /// no lleva ninguno.
    static func forma(tras linea: Substring) -> String? {
        guard let rango = linea.range(of: "try?") else { return nil }
        var resto = linea[rango.upperBound...]
        while let primero = resto.first, primero.isWhitespace {
            resto = resto.dropFirst()
        }
        if resto.hasPrefix("await") {
            let trasAwait = resto.dropFirst("await".count)
            if let primero = trasAwait.first, primero.isWhitespace {
                resto = trasAwait.drop(while: { $0.isWhitespace })
            }
        }
        // Primero se recorta a 60 caracteres, después se colapsa y se recorta a
        // 48.
        let primeros = resto.prefix(60)
        let colapsado = primeros.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(colapsado.prefix(48))
    }

    static func ocurrencias() throws -> [Clave] {
        let fuentes = raizApp.appendingPathComponent("Sources", isDirectory: true)
        guard let enumerador = FileManager.default.enumerator(
            at: fuentes,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            Issue.record("No se pudo recorrer \(fuentes.path)")
            return []
        }
        var lista: [Clave] = []
        for case let archivo as URL in enumerador where archivo.pathExtension == "swift" {
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            let ruta = archivo.path.replacingOccurrences(of: raizRepo.path + "/", with: "")
            for linea in texto.split(separator: "\n", omittingEmptySubsequences: false) {
                guard let forma = forma(tras: linea) else { continue }
                // Solo se excluye la línea cuyo `try?` está íntegramente en un
                // comentario; uno al final de una línea de código sí cuenta.
                if linea.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                lista.append(Clave(ruta: ruta, forma: forma))
            }
        }
        return lista
    }

    static func recuentos(_ claves: [Clave]) -> [Clave: Int] {
        claves.reduce(into: [:]) { acumulado, clave in
            acumulado[clave, default: 0] += 1
        }
    }

    // MARK: Pruebas

    @Test("1 · Todo `try?` real está cubierto por la lista blanca")
    func todoTryCubierto() throws {
        let lista = try Self.cargarLista()
        let reales = Self.recuentos(try Self.ocurrencias())
        let permitidas = Self.recuentos(lista.entradas.map { Clave(ruta: $0.ruta, forma: $0.forma) })

        var extras: [String] = []
        for (clave, cantidad) in reales where cantidad > (permitidas[clave] ?? 0) {
            extras.append("\(clave.ruta): \(cantidad) × «\(clave.forma)»; en la lista: \(permitidas[clave] ?? 0)")
        }
        extras.sort()
        #expect(extras.isEmpty,
                "Hay `try?` nuevos o sin justificar. Añádelos al inventario con su motivo o elimínalos:\n\(extras.joined(separator: "\n"))")
    }

    @Test("2 · La lista blanca solo decrece: no admite más entradas que la adopción")
    func listaBlancaSoloDecrece() throws {
        let lista = try Self.cargarLista()
        #expect(lista.maxAdopcion == Self.maxAdopcion,
                "`max_adopcion` cambió sin revisión: la adopción es \(Self.maxAdopcion)")
        #expect(lista.entradas.count <= Self.maxAdopcion,
                "La lista blanca no puede crecer por encima de la adopción (\(Self.maxAdopcion))")
    }

    @Test("3 · Ninguna entrada vaga: cada una tiene al menos una ocurrencia real")
    func sinEntradasVagas() throws {
        let lista = try Self.cargarLista()
        let reales = Self.recuentos(try Self.ocurrencias())
        var vagas: [String] = []
        for entrada in lista.entradas where reales[Clave(ruta: entrada.ruta, forma: entrada.forma)] == nil {
            vagas.append("\(entrada.ruta): «\(entrada.forma)»")
        }
        vagas.sort()
        #expect(vagas.isEmpty,
                "Estas entradas ya no existen en el fuente; quítalas para que la lista refleje la realidad:\n\(vagas.joined(separator: "\n"))")
    }

    @Test("4 · Lista cerrada: ningún `try?` queda pendiente",
          .disabled("Se activa cuando se hayan corregido sus sitios."))
    func sinPendientesAlCerrarS106() throws {
        let lista = try Self.cargarLista()
        var pendientes: [String] = []
        for entrada in lista.entradas where entrada.estado != "justificado" {
            pendientes.append("\(entrada.ruta): «\(entrada.forma)» (\(entrada.categoria))")
        }
        #expect(pendientes.isEmpty,
                "Quedan `try?` pendientes de justificar o eliminar:\n\(pendientes.joined(separator: "\n"))")
    }
}
