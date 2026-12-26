//
//  IconosColeccion.swift — la colección de iconos de Brida, leída de su manifiesto
//
//  El manifiesto vive en `marca/iconos/coleccion.json` (y viaja al paquete en
//  `Resources/IconosColeccion/`): una lista ordenada de iconos con su id, su
//  familia, su nombre y descripción en español, inglés y chino, y las rutas de
//  su arte. Aquí no hay nombres escritos a mano: lo que llega, se usa.
//

import Foundation
import GestorModelosCore

/// Texto de un icono en los tres idiomas del manifiesto.
nonisolated struct TextoIcono: Hashable, Sendable {
    let es: String
    let en: String
    let zhHans: String

    init?(_ valor: Any?) {
        guard let diccionario = valor as? [String: Any],
              let es = Self.limpio(diccionario["es"]),
              let en = Self.limpio(diccionario["en"]),
              let zhHans = Self.limpio(diccionario["zh-Hans"]) else { return nil }
        self.es = es
        self.en = en
        self.zhHans = zhHans
    }

    init(es: String, en: String, zhHans: String) {
        self.es = es
        self.en = en
        self.zhHans = zhHans
    }

    private static func limpio(_ valor: Any?) -> String? {
        guard let texto = valor as? String else { return nil }
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        return recortado.isEmpty ? nil : recortado
    }

    /// El texto en el idioma de la app; si no es ninguno de los tres, en español.
    nonisolated func texto(locale: Locale) -> String {
        switch IdiomaApp.codigoCatalogo(for: locale) {
        case "en": return en
        case "zh-Hans": return zhHans
        default: return es
        }
    }
}

/// Un icono de la colección con su arte y sus textos.
nonisolated struct IconoColeccion: Identifiable, Hashable, Sendable {
    let id: String
    let familia: String
    let nombre: TextoIcono
    let descripcion: TextoIcono
    let arte: String
    /// Versiones para 32 y 16 px, con la forma de macOS y más contraste que el arte reducido.
    let miniatura32: String?
    let miniatura16: String?
    /// Carpeta donde está el manifiesto; sus rutas relativas se resuelven desde aquí.
    let carpeta: URL?

    /// El PNG de 512 px con el que se pinta en el Dock: primero el que copia el
    /// paquete junto al manifiesto (`<id>.png`) y, sin empaquetar, `arte`.
    nonisolated func urlImagen() -> URL? {
        guard let carpeta else { return nil }
        let empaquetado = carpeta.appendingPathComponent("\(id).png")
        if FileManager.default.fileExists(atPath: empaquetado.path) { return empaquetado }
        return url(arte)
    }

    /// Las miniaturas que haya, de mayor a menor.
    nonisolated func urlsMiniaturas() -> [URL] {
        [(32, miniatura32), (16, miniatura16)].compactMap { lado, ruta in
            guard let ruta, let carpeta else { return nil }
            let empaquetada = carpeta.appendingPathComponent("\(id)-\(lado).png")
            return FileManager.default.fileExists(atPath: empaquetada.path) ? empaquetada : url(ruta)
        }
    }

    /// Resuelve una ruta del manifiesto sin salir del árbol de la marca. Se
    /// acepta relativa al propio manifiesto, a `marca/` o a la raíz del repositorio.
    nonisolated func url(_ ruta: String?) -> URL? {
        guard let ruta, let carpeta else { return nil }
        let limpia = ruta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty, !limpia.hasPrefix("/") else { return nil }
        let partes = limpia.split(separator: "/", omittingEmptySubsequences: false)
        guard !partes.contains("..") else { return nil }
        let raices = [carpeta, carpeta.deletingLastPathComponent(),
                      carpeta.deletingLastPathComponent().deletingLastPathComponent()]
        for raiz in raices {
            let candidato = raiz.appendingPathComponent(limpia)
            if FileManager.default.fileExists(atPath: candidato.path) { return candidato }
        }
        return nil
    }
}

/// Por qué el manifiesto no se pudo usar entero.
nonisolated enum FalloIconosColeccion: Equatable, Sendable {
    case lectura
    case jsonInvalido
    case raizNoLista
    case entradaInvalida(Int)
    case campoInvalido(Int, String)
    case idDuplicado(String)
    case iconoAusente(String)
}

/// La colección ya validada. Si el manifiesto se rompe, se queda vacía y la app
/// sigue con «Como el estilo»; un icono sin arte se omite.
nonisolated struct ColeccionIconos: Equatable, Sendable {
    let iconos: [IconoColeccion]
    let carpeta: URL?
    let fallo: FalloIconosColeccion?

    /// El icono con el que sale Brida: elegirlo devuelve el del paquete.
    static let deFabrica = "brida"

    static let vacia = ColeccionIconos(iconos: [], carpeta: nil, fallo: nil)

    nonisolated func icono(_ id: String) -> IconoColeccion? {
        iconos.first { $0.id == id }
    }

    nonisolated static func cargar(manifiesto url: URL) -> ColeccionIconos {
        let carpeta = url.deletingLastPathComponent()
        guard let datos = try? Data(contentsOf: url) else {
            return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: .lectura)
        }
        guard let crudo = try? JSONSerialization.jsonObject(with: datos) else {
            return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: .jsonInvalido)
        }
        guard let lista = crudo as? [Any] else {
            return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: .raizNoLista)
        }
        var iconos: [IconoColeccion] = []
        var vistos = Set<String>()
        var aviso: FalloIconosColeccion?
        for (indice, elemento) in lista.enumerated() {
            guard let objeto = elemento as? [String: Any],
                  let id = cadena(objeto["id"]), idValido(id),
                  let familia = cadena(objeto["familia"]),
                  let nombre = TextoIcono(objeto["nombre"]),
                  let descripcion = TextoIcono(objeto["descripcion"]),
                  let arte = cadena(objeto["arte"]) else {
                return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: .entradaInvalida(indice))
            }
            guard !vistos.contains(id) else {
                return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: .idDuplicado(id))
            }
            guard let miniatura32 = opcional(objeto, "miniatura-32", indice: indice, fallo: &aviso),
                  let miniatura16 = opcional(objeto, "miniatura-16", indice: indice, fallo: &aviso) else {
                return ColeccionIconos(iconos: [], carpeta: carpeta, fallo: aviso)
            }
            vistos.insert(id)
            let icono = IconoColeccion(id: id, familia: familia, nombre: nombre, descripcion: descripcion,
                                       arte: arte, miniatura32: miniatura32, miniatura16: miniatura16,
                                       carpeta: carpeta)
            guard icono.urlImagen() != nil else {
                aviso = aviso ?? .iconoAusente(id)
                continue
            }
            iconos.append(icono)
        }
        return ColeccionIconos(iconos: iconos, carpeta: carpeta, fallo: aviso)
    }

    private nonisolated static func cadena(_ valor: Any?) -> String? {
        guard let texto = valor as? String else { return nil }
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        return recortado.isEmpty ? nil : recortado
    }

    private nonisolated static func opcional(_ objeto: [String: Any], _ clave: String, indice: Int,
                                             fallo: inout FalloIconosColeccion?) -> String?? {
        guard let valor = objeto[clave], !(valor is NSNull) else { return .some(nil) }
        guard let texto = cadena(valor) else {
            fallo = .campoInvalido(indice, clave)
            return nil
        }
        return .some(texto)
    }

    private nonisolated static func idValido(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".."
            && !id.contains("/") && !id.contains("\\")
            && !id.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// La colección del paquete (`Resources/IconosColeccion`) o, sin empaquetar, la del repositorio.
    nonisolated static let compartida: ColeccionIconos = {
        if let url = Bundle.main.url(forResource: "coleccion", withExtension: "json", subdirectory: "IconosColeccion")
            ?? RecursosBrida.url("IconosColeccion/coleccion.json") {
            return cargar(manifiesto: url)
        }
#if DEBUG
        // Sin empaquetar (swift run, pruebas): la del repositorio, nunca la ruta de otro Mac.
        let raiz = #filePath.split(separator: "/", omittingEmptySubsequences: false).dropLast(4).joined(separator: "/")
        let url = URL(fileURLWithPath: raiz + "/marca/iconos/coleccion.json")
        if FileManager.default.fileExists(atPath: url.path) { return cargar(manifiesto: url) }
#endif
        return .vacia
    }()
}
