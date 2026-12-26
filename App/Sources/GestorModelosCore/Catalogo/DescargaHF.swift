//
//  DescargaHF.swift — qué se descarga desde una fila de la ficha HF
//
//  La ficha del Explorador HF publica cuantizaciones y archivos, pero hasta ahora
//  no había forma de descargar una cuantización concreta desde ahí. Este modelo
//  puro traduce una fila a una única petición `planificar`: cuál es el archivo
//  que fija la elección, cuántos archivos componen el trabajo (partes de un GGUF
//  partido o una carpeta MLX completa), cuánto ocupa, si cabe y si ya está en el
//  inventario. No descarga ni decide el destino: eso sigue siendo del backend.
//

import Foundation

/// Una selección concreta de la ficha: una cuantización GGUF o la carpeta de un
/// repositorio (MLX, safetensors) que solo se puede bajar entera.
public struct OpcionDescargaHF: Sendable, Equatable, Identifiable {
    public enum Alcance: String, Sendable, Equatable {
        case cuantizacion
        case repositorio
    }

    public let alcance: Alcance
    /// Clave estable de la fila (`q4_k_m`, `repositorio`, `recomendada`).
    public let clave: String
    /// Nombre visible de la selección: «Q4_K_M», «Carpeta completa»…
    public let titulo: String
    /// Primer archivo de la selección. El backend exige una parte exacta del
    /// GGUF para respetar la cuantización; `nil` deja que elija la recomendada.
    public let archivo: String?
    /// Archivos que componen el trabajo, para saber si ya está descargado.
    public let archivos: [String]
    public let bytes: Int?
    public let cabe: Bool?
    public let motivo: String?
    /// Partes de un GGUF partido; 0 o 1 cuando no lo es.
    public let partes: Int

    public var id: String { "\(alcance.rawValue):\(clave)" }

    public var esPartido: Bool { partes > 1 }
}

/// Veredicto de la fila: descargar, completar o ir al inventario.
public enum EstadoDescargaHF: Sendable, Equatable {
    case descargar
    case parcial(presentes: Int, total: Int)
    case instalado
}

/// Traducción pura de las filas de la ficha a opciones de descarga. No conoce
/// SwiftUI ni lanza peticiones: todo sale de lo que ya publicó `explorar`.
public enum PresentacionDescargaHF {
    // MARK: - Repositorio

    /// Un GGUF de chat se planifica por cuantización; el resto de repositorios
    /// (MLX, safetensors) se planifican como una sola carpeta.
    public static func esGGUF(_ item: ItemCatalogo) -> Bool {
        item.formatos.contains { $0.caseInsensitiveCompare("gguf") == .orderedSame }
            || item.ggufArchitecture != nil || item.ggufContextLength != nil
    }

    public static func esMLX(_ item: ItemCatalogo) -> Bool {
        item.formatos.contains { $0.caseInsensitiveCompare("mlx") == .orderedSame }
            || item.libraryName?.caseInsensitiveCompare("mlx") == .orderedSame
            || item.libreriaHF?.caseInsensitiveCompare("mlx") == .orderedSame
    }

    /// La raíz configurada que el backend publica para la caché de Hugging Face.
    /// Sin dato no se inventa una ruta: la vista escribe «Caché de Hugging Face».
    public static func destino(_ item: ItemCatalogo) -> String? {
        guard let ruta = item.destinoHF?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ruta.isEmpty else { return nil }
        return ruta
    }

    /// Ruta corta para la fila: «/Volumes/<disco>/…» gana demasiado ancho.
    public static func destinoCorto(_ ruta: String?) -> String? {
        guard let ruta else { return nil }
        var texto = ruta
        if texto.hasPrefix("/Volumes/") { texto.removeFirst("/Volumes/".count) }
        return texto
    }

    // MARK: - Cuantizaciones

    /// Opción de una cuantización publicada. `nil` si el repo no publica ningún
    /// archivo que la componga: la fila lo dice y no ofrece un botón falso.
    public static func opcion(cuantizacion nombre: String, item: ItemCatalogo) -> OpcionDescargaHF? {
        guard !nombre.isEmpty else { return nil }
        let archivos = archivos(de: nombre, item: item)
        guard !archivos.isEmpty else { return nil }
        let fila = item.cabePorCuantizacion?.first {
            $0.cuantizacion.caseInsensitiveCompare(nombre) == .orderedSame
        }
        let bytes = fila?.bytes ?? sumaBytes(archivos, item: item)
        let partes = archivos.filter(esParteDeGGUF).count
        return OpcionDescargaHF(
            alcance: .cuantizacion,
            clave: nombre.lowercased(),
            titulo: nombre,
            archivo: archivos.first,
            archivos: archivos,
            bytes: bytes,
            cabe: fila?.cabe,
            motivo: fila?.motivo,
            partes: partes
        )
    }

    /// Archivos que componen una cuantización: los que ya publicó
    /// `cabe_por_cuantizacion` o, si falta esa tabla, los GGUF cuyo nombre
    /// termina en esa cuantización. Se excluyen mmproj, imatrix y drafts: el
    /// backend añade el mmproj al planificar la cuantización.
    public static func archivos(de cuantizacion: String, item: ItemCatalogo) -> [String] {
        if let fila = item.cabePorCuantizacion?.first(where: {
            $0.cuantizacion.caseInsensitiveCompare(cuantizacion) == .orderedSame
        }), !fila.archivos.isEmpty {
            return fila.archivos.filter { !esAuxiliar($0) }.sorted()
        }
        return Set(item.archivos.map(\.nombre).filter { ruta in
            let base = ruta.lowercased()
            guard base.hasSuffix(".gguf"), !esAuxiliar(ruta) else { return false }
            return PresentacionDescargaHF.cuantizacion(de: ruta, item: item)?
                .caseInsensitiveCompare(cuantizacion) == .orderedSame
        }).sorted()
    }

    // MARK: - Archivos y carpetas

    /// Opción de una entrada del árbol. Solo un peso GGUF principal que cierra
    /// con una cuantización descarga exactamente esa cuantización. Los
    /// auxiliares y drafts (mmproj, imatrix, MTP, DFlash, Eagle…), las carpetas
    /// de un GGUF y los archivos sueltos de un repo MLX no se pueden bajar
    /// solos: devolver `nil` evita una fila que enseñe su tamaño y planifique
    /// otra cosa.
    public static func opcion(entrada: EntradaArbolHF, item: ItemCatalogo) -> OpcionDescargaHF? {
        guard !entrada.ruta.isEmpty, esGGUF(item), entrada.tipo != "directory",
              !esAuxiliar(entrada.ruta) else { return nil }
        guard let coincidencia = PresentacionDescargaHF.cuantizacion(de: entrada.ruta, item: item) else {
            return nil
        }
        // La misma cuantización puede ser de varios modelos: la tabla solo trae uno, y se descarga el de esta fila.
        if let fila = item.cabePorCuantizacion?.first(where: { $0.cuantizacion.caseInsensitiveCompare(coincidencia) == .orderedSame }),
           !fila.archivos.contains(entrada.ruta) {
            return opcion(archivo: entrada.ruta, item: item)
        }
        return opcion(cuantizacion: coincidencia, item: item)
    }

    /// Un archivo concreto con todas sus partes. Si cabe lo dice su plan.
    private static func opcion(archivo ruta: String, item: ItemCatalogo) -> OpcionDescargaHF {
        let base = baseSinParte(ruta)
        let archivos = item.archivos.map(\.nombre).filter { baseSinParte($0) == base }.sorted()
        return OpcionDescargaHF(
            alcance: .cuantizacion, clave: base.lowercased(), titulo: (base as NSString).lastPathComponent,
            archivo: archivos.first ?? ruta, archivos: archivos.isEmpty ? [ruta] : archivos,
            bytes: sumaBytes(archivos, item: item), cabe: nil, motivo: nil,
            partes: archivos.filter(esParteDeGGUF).count)
    }

    private static func baseSinParte(_ ruta: String) -> String {
        ruta.replacingOccurrences(of: #"(-\d{5}-of-\d{5})?\.gguf$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Texto de la fila de un archivo. Muestra siempre el tamaño de ESA fila;
    /// si no se puede descargar sola, lo explica en lugar de enseñar el total
    /// del repositorio como si fuera suyo.
    public static func resumen(
        entrada: EntradaArbolHF, opcion: OpcionDescargaHF?, item: ItemCatalogo
    ) -> String {
        if let opcion {
            if opcion.alcance == .repositorio {
                var partes: [String] = []
                if let propio = tamano(entrada.bytes) { partes.append(propio) }
                let total = tamano(opcion.bytes).map { TextosZona02e.t("core.descarga-hf.va-con-carpeta-completa-2", $0) }
                    ?? TextosZona02e.t("core.descarga-hf.va-con-carpeta-completa")
                partes.append(total)
                partes.append(destinoTexto(item))
                return partes.joined(separator: " · ")
            }
            return resumen(opcion, item: item)
        }
        var partes: [String] = []
        partes.append(tamano(entrada.bytes) ?? (entrada.tipo == "directory" ? TextosZona02e.t("core.descarga-hf.carpeta") : TextosZona02e.t("core.descarga-hf.sin-tamano")))
        partes.append(notaFila(entrada, item: item))
        return partes.joined(separator: " · ")
    }

    /// Qué hace el repositorio con una fila que no tiene descarga propia.
    public static func notaFila(_ entrada: EntradaArbolHF, item: ItemCatalogo) -> String {
        if esGGUF(item) {
            return entrada.tipo == "directory"
                ? TextosZona02e.t("core.descarga-hf.elige-cuantizacion-esta-carpeta")
                : TextosZona02e.t("core.descarga-hf.incluido-con-cuantizacion")
        }
        return TextosZona02e.t("core.descarga-hf.va-con-carpeta-completa-repositorio")
    }

    /// Repositorio completo como un único trabajo (MLX o safetensors).
    public static func opcionRepositorio(item: ItemCatalogo, titulo: String? = nil) -> OpcionDescargaHF {
        OpcionDescargaHF(
            alcance: .repositorio,
            clave: "repositorio",
            titulo: titulo ?? (esMLX(item) ? TextosZona02e.t("core.descarga-hf.carpeta-mlx-completa") : TextosZona02e.t("core.descarga-hf.carpeta-completa")),
            archivo: nil,
            archivos: [],
            bytes: item.bytesTotal,
            cabe: item.cabeAhora,
            motivo: item.compatibilidadMotivo,
            partes: 0
        )
    }

    /// Cuantización a la que pertenece un archivo del árbol, si la publica.
    /// Primero la tabla del backend (pertenencia exacta); después, emparejando
    /// el nombre del peso por el final, sin auxiliares ni drafts. Si varias cuantizaciones encajan (una `UD-` y su equivalente),
    /// gana la más específica.
    public static func cuantizacion(de ruta: String, item: ItemCatalogo) -> String? {
        guard !esAuxiliar(ruta) else { return nil }
        if let fila = item.cabePorCuantizacion?.first(where: { $0.archivos.contains(ruta) }) {
            return fila.cuantizacion
        }
        let coincidencias = item.cuantizaciones.filter { coincide(ruta, cuantizacion: $0) }
        return coincidencias.max { tokens($0).count < tokens($1).count }
    }

    // MARK: - Estado

    public static func estado(_ opcion: OpcionDescargaHF, item: ItemCatalogo) -> EstadoDescargaHF {
        switch opcion.alcance {
        case .repositorio:
            return item.instaladoItem == true || item.localHF != nil ? .instalado : .descargar
        case .cuantizacion:
            let locales = Set((item.localHF?.archivos ?? []).map { $0.nombre.lowercased() })
            let nombres = opcion.archivos.map { $0.lowercased() }
            guard !nombres.isEmpty else {
                return item.instaladoItem == true ? .instalado : .descargar
            }
            let presentes = nombres.filter { ruta in
                locales.contains(ruta) || locales.contains((ruta as NSString).lastPathComponent.lowercased())
            }.count
            if presentes == nombres.count { return .instalado }
            if presentes > 0 { return .parcial(presentes: presentes, total: nombres.count) }
            return .descargar
        }
    }

    /// Consulta para abrir el Inventario en la fila del modelo.
    public static func consultaInventario(_ item: ItemCatalogo) -> String { item.id }

    // MARK: - Textos

    public static func tamano(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return FormatoNumeros.bytes(bytes)
    }

    public static func encaje(_ cabe: Bool?) -> String {
        switch cabe {
        case .some(true): return TextosZona02e.t("core.descarga-hf.cabe-este-mac")
        case .some(false): return TextosZona02e.t("core.descarga-hf.no-cabe-este-mac")
        case .none: return TextosZona02e.t("core.descarga-hf.sin-calcular")
        }
    }

    /// «100,6 MB · Cabe en este Mac · va a <biblioteca>/huggingface/hub»
    public static func resumen(_ opcion: OpcionDescargaHF, item: ItemCatalogo) -> String {
        var partes: [String] = []
        if let tamano = tamano(opcion.bytes) { partes.append(tamano) }
        partes.append(encaje(opcion.cabe))
        partes.append(destinoTexto(item))
        return partes.joined(separator: " · ")
    }

    /// «va a <biblioteca>/huggingface/hub»; sin dato no se inventa una ruta.
    private static func destinoTexto(_ item: ItemCatalogo) -> String {
        if let destino = destinoCorto(destino(item)) { return TextosZona02e.t("core.descarga-hf.va", destino) }
        return TextosZona02e.t("core.descarga-hf.va-cache-hugging-face")
    }

    // MARK: - Detalles privados

    /// ¿El nombre del peso termina en esa cuantización? Se ignoran la extensión
    /// y las marcas de un GGUF partido (`-00001-of-00002`). Que el token
    /// aparezca en medio (`mtp-…-Q4_0.gguf`, `mmproj-…`) no basta: esos son
    /// auxiliares y `esAuxiliar` los descarta antes.
    static func coincide(_ ruta: String, cuantizacion: String) -> Bool {
        let nombre = (ruta as NSString).lastPathComponent
        var sinExtension = nombre
        if let punto = nombre.lastIndex(of: ".") { sinExtension = String(nombre[..<punto]) }
        var partes = tokens(sinExtension)
        if partes.count >= 3,
           partes[partes.count - 3].range(of: #"^\d{5}$"#, options: .regularExpression) != nil,
           partes[partes.count - 2] == "OF",
           partes[partes.count - 1].range(of: #"^\d{5}$"#, options: .regularExpression) != nil {
            partes.removeLast(3)
        }
        let clave = tokens(cuantizacion)
        guard !clave.isEmpty, partes.count >= clave.count else { return false }
        return Array(partes.suffix(clave.count)) == clave
    }

    private static func tokens(_ texto: String) -> [String] {
        texto.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func esParteDeGGUF(_ ruta: String) -> Bool {
        ruta.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Marcadores de componente que no es un peso principal, con los mismos
    /// nombres que `artefactos.py` del backend (mmproj, imatrix y drafts:
    /// dspark, dflash, draft, eagle, medusa y MTP). Se exige que sea un token
    /// completo para no descartar un modelo llamado, por ejemplo, «Drafting».
    /// Se mira cada componente de la ruta, no solo el nombre del archivo: un
    /// draft con nombre genérico dentro de `MTP/` sigue siendo un draft. El
    /// backend, además, clasifica por la cabecera GGUF, que el árbol no trae.
    static func esAuxiliar(_ ruta: String) -> Bool {
        ruta.split(separator: "/").contains { componente in
            let texto = String(componente)
            let rango = NSRange(texto.startIndex..<texto.endIndex, in: texto)
            return patronAuxiliar.firstMatch(in: texto, range: rango) != nil
        }
    }

    private static let patronAuxiliar = try! NSRegularExpression(
        pattern: #"(?:^|[-_./])(?:mmproj|imatrix|dspark|dflash\d*|draft|eagle\d*|medusa|mtp)(?:[-_.]|$)"#,
        options: [.caseInsensitive]
    )

    private static func sumaBytes(_ archivos: [String], item: ItemCatalogo) -> Int? {
        let tamanos = Dictionary(item.archivos.map { ($0.nombre, $0.bytes) },
                                 uniquingKeysWith: { primero, _ in primero })
        let suma = archivos.compactMap { tamanos[$0] ?? nil }.reduce(0, +)
        return suma > 0 ? suma : nil
    }
}
