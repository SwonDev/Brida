//
//  PresentacionHF.swift — modelo de presentación puro de Hugging Face
//
//  Sin vistas y sin SwiftUI: decide el orden de los datos de la tarjeta y
//  agrupa el árbol y los derivados de la ficha. Las cifras salen siempre del
//  único formateador de la app; lo que no viene se omite, nunca se inventa.
//

import Foundation

public struct PresentacionHF: Sendable, Equatable {
    public struct Campo: Sendable, Equatable, Identifiable {
        public let titulo: String
        public let valor: String
        public var id: String { titulo }
    }

    public let autorRepo: String
    public let tarea: String?
    public let parametros: String?
    public let actualizado: String?
    public let descargas: String?
    public let likes: String?
    public let modalidad: String?

    /// Orden fijo de la tarjeta; un campo ausente no deja hueco.
    public var campos: [Campo] {
        let crudos = [
            (TextosZona02e.t("core.presentacion-hf.autor-repo"), autorRepo),
            (TextosZona02e.t("core.presentacion-hf.tarea"), tarea),
            (TextosZona02e.t("core.presentacion-hf.parametros"), parametros),
            (TextosZona02e.t("core.presentacion-hf.actualizado"), actualizado),
            (TextosZona02e.t("core.presentacion-hf.descargas"), descargas),
            (TextosZona02e.t("core.presentacion-hf.me-gusta"), likes),
            (TextosZona02e.t("core.presentacion-hf.modalidad"), modalidad),
        ]
        return crudos.compactMap { titulo, valor in
            guard let valor, !valor.isEmpty else { return nil }
            return Campo(titulo: titulo, valor: valor)
        }
    }

    public init(item: ItemCatalogo) {
        autorRepo = [item.autorHF, item.id].compactMap { $0 }.joined(separator: " · ")
        tarea = item.tarea
        parametros = Self.parametrosTexto(item.parametrosHF)
        actualizado = FormatoNumeros.fecha(texto: item.actualizado)
        descargas = item.descargas.map { FormatoNumeros.entero($0) }
        likes = item.likes.map { FormatoNumeros.entero($0) }
        modalidad = item.modalidad
    }

    /// 7.000.000.000 → «7B»; 1.500.000.000 → «1,5B»; 630.167.424 → «630M».
    /// Los valores grandes llevan un decimal como mucho cuando aporta información.
    public static func parametrosTexto(_ cantidad: Int?) -> String? {
        guard let cantidad, cantidad > 0 else { return nil }
        func texto(_ valor: Double, _ sufijo: String) -> String {
            let fraccion: ClosedRange<Int> = valor >= 100 ? 0...0 : 0...1
            return "\(FormatoNumeros.decimal(valor, fraccion: fraccion))\(sufijo)"
        }
        if cantidad >= 1_000_000_000 { return texto(Double(cantidad) / 1_000_000_000, "B") }
        if cantidad >= 1_000_000 { return texto(Double(cantidad) / 1_000_000, "M") }
        if cantidad >= 1_000 { return texto(Double(cantidad) / 1_000, "K") }
        return FormatoNumeros.entero(cantidad)
    }

    /// Autor, inicial del monograma y avatar admitido por la política cerrada.
    /// El avatar de `explorar` solo se usa si su host está en la lista.
    public static func identidadAutor(_ item: ItemCatalogo) -> IdentidadAutorHF {
        let autor = item.autorHF?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nombre = (autor?.isEmpty == false ? autor : nil) ?? item.id
        let inicial = inicialMonograma(nombre)
        return IdentidadAutorHF(nombre: nombre, inicial: inicial,
                                url: PoliticaImagenes.url(item.autorAvatarHF))
    }

    /// Primera letra o dígito legible del texto, en mayúscula; `?` si no queda
    /// ninguno. Un autor que empieza por emoji no deja el hueco vacío.
    public static func inicialMonograma(_ texto: String) -> String {
        guard let caracter = texto.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(caracter).uppercased()
    }
}

/// Identidad visible del autor en la tarjeta: avatar público si la política de
/// imágenes lo admite y, si no, la inicial del monograma pixel. Nunca inventa
/// una URL: `url` solo existe cuando `PoliticaImagenes` la acepta.
public struct IdentidadAutorHF: Sendable, Equatable {
    /// Nombre visible del autor; el repo cuando el backend no publica autor.
    public let nombre: String
    /// Inicial del monograma; `?` si no hay ningún carácter legible.
    public let inicial: String
    /// Avatar aceptado por la lista cerrada de hosts; `nil` si falta o no vale.
    public let url: URL?
}

/// Cuantización presentada con su veredicto de encaje publicado por `explorar`.
public struct CuantizacionPresentadaHF: Sendable, Equatable, Identifiable {
    public let nombre: String
    public let bytes: Int?
    public let cabe: Bool?
    public let motivo: String?

    public var id: String { nombre }

    public init(nombre: String, bytes: Int? = nil, cabe: Bool? = nil, motivo: String? = nil) {
        self.nombre = nombre
        self.bytes = bytes
        self.cabe = cabe
        self.motivo = motivo
    }
}

/// Grupo de cuantizaciones por formato y bits: «Q4 · 4 bits», «IQ1 · 1 bit».
public struct GrupoCuantizacionHF: Sendable, Equatable, Identifiable {
    public let familia: String
    public let bits: Int?
    public let nombres: [CuantizacionPresentadaHF]

    public var id: String { familia }
    public var titulo: String {
        guard let bits else { return familia }
        return "\(familia) · \(bits) \(bits == 1 ? "bit" : "bits")"
    }
}

/// Familia de una cuantización deducida solo de su nombre publicado; nunca
/// del resultado de ninguna medida. `UD-Q4_K_XL` → `Q4`/4, `fp16` → `FP16`/16.
public enum PresentacionCuantizacionHF {
    public static func familia(_ nombre: String) -> (familia: String, bits: Int?) {
        var texto = nombre.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !texto.isEmpty else { return (TextosZona02e.t("core.presentacion-hf.sin-nombre"), nil) }
        for prefijo in ["UD-", "D-"] where texto.hasPrefix(prefijo) {
            texto.removeFirst(prefijo.count)
        }
        var letras = ""
        var resto = Substring(texto)
        while let caracter = resto.first, caracter.isLetter {
            letras.append(caracter)
            resto = resto.dropFirst()
        }
        var digitos = ""
        while let caracter = resto.first, caracter.isNumber {
            digitos.append(caracter)
            resto = resto.dropFirst()
        }
        if let bits = Int(digitos), !letras.isEmpty { return ("\(letras)\(digitos)", bits) }
        if let bits = Int(digitos) { return (digitos, bits) }
        return (texto, nil)
    }
}

/// Grupo del árbol publicado por carpeta (`ruta` vacía = raíz).
public struct CarpetaArbolHF: Sendable, Equatable, Identifiable {
    public let ruta: String
    public let entradas: [EntradaArbolHF]

    public var id: String { ruta }
    public var titulo: String { ruta.isEmpty ? TextosZona02e.t("core.presentacion-hf.raiz") : ruta }
}

/// Derivados con la misma relación (`nil` se agrupa como «Otros»).
public struct GrupoDerivadosHF: Sendable, Equatable, Identifiable {
    public let relacion: String
    public let repos: [String]

    public var id: String { relacion }
    public var titulo: String { relacion.isEmpty ? TextosZona02e.t("core.presentacion-hf.otros") : relacion }
}

extension ItemCatalogo {
    /// Árbol agrupado por carpeta, con las carpetas en orden y los ficheros
    /// dentro en el orden publicado por el backend.
    public var arbolAgrupadoHF: [CarpetaArbolHF] {
        var grupos: [String: [EntradaArbolHF]] = [:]
        for entrada in arbolPublicado {
            grupos[entrada.carpeta, default: []].append(entrada)
        }
        return grupos.keys.sorted().map { CarpetaArbolHF(ruta: $0, entradas: grupos[$0] ?? []) }
    }

    /// Derivados agrupados por relación, con repos ordenados y sin repetir.
    public var derivadosAgrupadosHF: [GrupoDerivadosHF] {
        var grupos: [String: Set<String>] = [:]
        for derivado in derivadosPublicados where !derivado.repo.isEmpty {
            grupos[derivado.relacion ?? "", default: []].insert(derivado.repo)
        }
        return grupos.keys.sorted().map {
            GrupoDerivadosHF(relacion: $0, repos: grupos[$0]?.sorted() ?? [])
        }
    }

    /// Cuantizaciones agrupadas por formato y bits. El veredicto «¿Cabe?» de
    /// `cabe_por_cuantizacion` se cruza por nombre exacto; una cuantización sin
    /// veredicto se presenta como «Sin calcular», nunca como «no cabe».
    public var cuantizacionesAgrupadasHF: [GrupoCuantizacionHF] {
        let encajes = Dictionary(
            (cabePorCuantizacion ?? []).map { ($0.cuantizacion, $0) },
            uniquingKeysWith: { primero, _ in primero }
        )
        var grupos: [String: (bits: Int?, nombres: [CuantizacionPresentadaHF])] = [:]
        var vistas: Set<String> = []
        for nombre in cuantizaciones where !nombre.isEmpty {
            guard vistas.insert(nombre).inserted else { continue }
            let familia = PresentacionCuantizacionHF.familia(nombre)
            let encaje = encajes[nombre]
            let presentada = CuantizacionPresentadaHF(
                nombre: nombre, bytes: encaje?.bytes, cabe: encaje?.cabe, motivo: encaje?.motivo
            )
            var grupo = grupos[familia.familia] ?? (familia.bits, [])
            grupo.nombres.append(presentada)
            if grupo.bits == nil { grupo.bits = familia.bits }
            grupos[familia.familia] = grupo
        }
        return grupos.keys.sorted().map { clave in
            let grupo = grupos[clave] ?? (nil, [])
            return GrupoCuantizacionHF(
                familia: clave, bits: grupo.bits,
                nombres: grupo.nombres.sorted { $0.nombre < $1.nombre }
            )
        }
    }

    /// Entradas del árbol con su commit ya resuelto; el orden publicado se
    /// conserva y las rutas vacías se descartan (no hay archivo sin nombre).
    public var entradasArbolHF: [EntradaArbolHF] {
        arbolPublicado.filter { !$0.ruta.isEmpty }
    }
}
