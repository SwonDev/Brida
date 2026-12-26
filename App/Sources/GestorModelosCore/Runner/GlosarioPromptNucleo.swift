//
//  GlosarioPromptNucleo.swift — núcleo puro y seguro del glosario de términos fijados
//  para traducción al inglés y mejora de prompt de Imagen y Vídeo
//
//  Capa pura y `Sendable` compartida entre `BackendCliente`, el almacén observable y
//  las vistas del Estudio:
//  - validación estricta de términos y paquetes JSON (sin claves desconocidas, sin
//    marcadores «⟦»/«⟧», sin caracteres de control ni traversal);
//  - detección de términos fijados respetando límites de palabra y prioridad de
//    coincidencia más larga.
//

import Foundation

// MARK: - Categoría y ámbito

/// Categoría semántica de cada término fijado en el glosario del Estudio.
public enum CategoriaTerminoGlosario: String, Codable, CaseIterable, Identifiable, Sendable {
    case nombrePropio = "nombre_propio"
    case estilo = "estilo"
    case lora = "lora"
    case disparador = "disparador"

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .nombrePropio: TextosZona02e.t("core.glosario-prompt-nucleo.nombre-propio")
        case .estilo: TextosZona02e.t("estudio.musica.estilo")
        case .lora: TextosZona02e.t("core.glosario-prompt-nucleo.palabra-clave-lora")
        case .disparador: TextosZona02e.t("core.glosario-prompt-nucleo.disparador")
        }
    }

    public var etiquetaCorta: String {
        switch self {
        case .nombrePropio: TextosZona02e.t("core.glosario-prompt-nucleo.nombre")
        case .estilo: TextosZona02e.t("estudio.musica.estilo")
        case .lora: "LoRA"
        case .disparador: TextosZona02e.t("core.glosario-prompt-nucleo.disparador")
        }
    }
}

/// Modalidades cubiertas: Imagen, Vídeo o ambas.
public enum AmbitoGlosarioPrompt: String, Codable, CaseIterable, Identifiable, Sendable {
    case ambas = "ambas"
    case imagen = "imagen"
    case video = "video"

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .ambas: TextosZona02e.t("core.glosario-prompt-nucleo.imagen-video")
        case .imagen: TextosZona02e.t("core.glosario-prompt-nucleo.solo-imagen")
        case .video: TextosZona02e.t("core.glosario-prompt-nucleo.solo-video")
        }
    }

    public func aplica(a modalidad: ModalidadMejoraPrompt) -> Bool {
        switch modalidad {
        case .imagen: self == .ambas || self == .imagen
        case .video: self == .ambas || self == .video
        case .musica: false
        }
    }
}

// MARK: - Validación estricta de claves JSON

private struct ClaveLibreGlosario: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func validarClavesPermitidasGlosario(en decoder: any Decoder,
                                             permitidas: Set<String>,
                                             contexto: String) throws {
    let contenedor = try decoder.container(keyedBy: ClaveLibreGlosario.self)
    let desconocidas = contenedor.allKeys.map(\.stringValue).filter { !permitidas.contains($0) }
    if !desconocidas.isEmpty {
        throw DecodingError.dataCorrupted(
            .init(codingPath: decoder.codingPath,
                  debugDescription: "Claves no permitidas en \(contexto): \(desconocidas.joined(separator: ", "))")
        )
    }
}

// MARK: - Modelo de término y documento

/// Término fijado que la traducción al inglés y la mejora de prompt respetan literalmente.
public struct TerminoGlosarioPrompt: Codable, Sendable, Equatable, Identifiable {
    public static let longitudMinima = 2
    public static let longitudMaxima = 120
    public static let maxNota = 160
    public static let limiteTotal = 200

    public var id: UUID
    public var termino: String
    public var categoria: CategoriaTerminoGlosario
    public var ambito: AmbitoGlosarioPrompt
    public var activo: Bool
    public var nota: String

    enum CodingKeys: String, CodingKey {
        case id, termino, categoria, ambito, activo, nota
    }

    public init(id: UUID = UUID(),
                termino: String,
                categoria: CategoriaTerminoGlosario = .nombrePropio,
                ambito: AmbitoGlosarioPrompt = .ambas,
                activo: Bool = true,
                nota: String = "") {
        self.id = id
        self.termino = termino.trimmingCharacters(in: .whitespacesAndNewlines)
        self.categoria = categoria
        self.ambito = ambito
        self.activo = activo
        self.nota = nota.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(from decoder: any Decoder) throws {
        try validarClavesPermitidasGlosario(
            en: decoder,
            permitidas: ["id", "termino", "categoria", "ambito", "activo", "nota"],
            contexto: "TerminoGlosarioPrompt"
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let idDec = try c.decode(UUID.self, forKey: .id)
        let terminoCrudo = try c.decode(String.self, forKey: .termino)
        let categoriaDec = try c.decode(CategoriaTerminoGlosario.self, forKey: .categoria)
        let ambitoDec = try c.decodeIfPresent(AmbitoGlosarioPrompt.self, forKey: .ambito) ?? .ambas
        let activoDec = try c.decodeIfPresent(Bool.self, forKey: .activo) ?? true
        let notaCruda = try c.decodeIfPresent(String.self, forKey: .nota) ?? ""

        // Validar en crudo antes de normalizar para rechazar entradas maliciosas o fuera de rango.
        guard Self.validarCamposCrudos(termino: terminoCrudo, nota: notaCruda) == nil else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Campos inválidos en TerminoGlosarioPrompt")
            )
        }
        self.init(id: idDec, termino: terminoCrudo, categoria: categoriaDec,
                  ambito: ambitoDec, activo: activoDec, nota: notaCruda)
    }

    /// Clave normalizada para evitar duplicados insensibles a mayúsculas (misma semántica que `re.IGNORECASE`).
    public var claveUnica: String {
        termino.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var esValido: Bool {
        Self.validarCamposCrudos(termino: termino, nota: nota) == nil
    }

    /// Devuelve el error concreto de validación o `nil` si el término y la nota son válidos.
    public static func validarCamposCrudos(termino: String, nota: String) -> ErrorGlosarioPrompt? {
        if contieneCaracterProhibido(termino) || contieneCaracterProhibido(nota) {
            return .caracteresProhibidos
        }
        let limpio = termino.trimmingCharacters(in: .whitespacesAndNewlines)
        if limpio.isEmpty { return .terminoVacio }
        if limpio.count < longitudMinima { return .terminoCorto }
        if limpio.count > longitudMaxima { return .terminoLargo }
        let notaLimpia = nota.trimmingCharacters(in: .whitespacesAndNewlines)
        if notaLimpia.count > maxNota { return .datosInvalidos }
        return nil
    }

    public static func contieneCaracterProhibido(_ texto: String) -> Bool {
        if texto.contains("⟦") || texto.contains("⟧") { return true }
        // Marcadores de separador de la traducción y la mejora: un término igual que ellos confunde la vuelta.
        if ["[[", "]]", "<<", ">>", "__"].contains(where: texto.contains) { return true }
        if texto.contains("../") || texto.contains("..\\") { return true }
        return texto.unicodeScalars.contains { escalar in
            CharacterSet.controlCharacters.contains(escalar)
        }
    }
}

/// Documento versionado que se persiste en disco y se exporta/importa como JSON estricto.
public struct DocumentoGlosarioPrompt: Codable, Sendable, Equatable {
    public static let versionActual = 1

    public var versionContrato: Int
    public var exportadoEn: Date?
    public var terminos: [TerminoGlosarioPrompt]

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case exportadoEn = "exportado_en"
        case terminos
    }

    public init(versionContrato: Int = Self.versionActual,
                exportadoEn: Date? = nil,
                terminos: [TerminoGlosarioPrompt]) {
        self.versionContrato = versionContrato
        self.exportadoEn = exportadoEn
        self.terminos = terminos
    }

    public init(from decoder: any Decoder) throws {
        try validarClavesPermitidasGlosario(
            en: decoder,
            permitidas: ["version_contrato", "exportado_en", "terminos"],
            contexto: "DocumentoGlosarioPrompt"
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(Int.self, forKey: .versionContrato)
        exportadoEn = try c.decodeIfPresent(Date.self, forKey: .exportadoEn)
        terminos = try c.decode([TerminoGlosarioPrompt].self, forKey: .terminos)
    }

    public var esValido: Bool {
        versionContrato == Self.versionActual
            && terminos.count <= TerminoGlosarioPrompt.limiteTotal
            && terminos.allSatisfy(\.esValido)
            && Set(terminos.map(\.id)).count == terminos.count
            && Set(terminos.map(\.claveUnica)).count == terminos.count
    }
}

// MARK: - Errores tipados

public enum ErrorGlosarioPrompt: LocalizedError, Equatable, Sendable {
    case terminoVacio
    case terminoCorto
    case terminoLargo
    case caracteresProhibidos
    case terminoDuplicado
    case limiteAlcanzado
    case datosInvalidos
    case archivoInvalido
    case noEncontrado
    case escrituraFallida(String)
    /// El Asistente ha cambiado estos campos mientras la persona los editaba.
    case cambiadoPorFuera([String])

    public var errorDescription: String? {
        switch self {
        case .terminoVacio:
            TextosZona02e.t("core.glosario-prompt-nucleo.escribe-termino-quieres-fijar")
        case .terminoCorto:
            TextosZona02e.t("core.glosario-prompt-nucleo.cada-termino-fijado-debe-tener-menos", TerminoGlosarioPrompt.longitudMinima)
        case .terminoLargo:
            TextosZona02e.t("core.glosario-prompt-nucleo.cada-termino-fijado-puede-tener-como", TerminoGlosarioPrompt.longitudMaxima)
        case .caracteresProhibidos:
            TextosZona02e.t("core.glosario-prompt-nucleo.termino-o-nota-contienen-caracteres-no")
        case .terminoDuplicado:
            TextosZona02e.t("core.glosario-prompt-nucleo.ese-termino-ya-existe-glosario")
        case .limiteAlcanzado:
            TextosZona02e.t("core.glosario-prompt-nucleo.alcanzo-limite-terminos-glosario", TerminoGlosarioPrompt.limiteTotal)
        case .datosInvalidos:
            TextosZona02e.t("core.glosario-prompt-nucleo.datos-glosario-no-son-validos-revisa")
        case .archivoInvalido:
            TextosZona02e.t("core.glosario-prompt-nucleo.archivo-no-es-paquete-valido-glosario")
        case .noEncontrado:
            TextosZona02e.t("core.glosario-prompt-nucleo.no-encontro-termino-seleccionado")
        case .cambiadoPorFuera(let campos): EdicionCompartida.aviso(campos)
        case .escrituraFallida(let causa):
            TextosZona02e.t("core.glosario-prompt-nucleo.no-pudo-guardar-glosario-prompt", causa)
        }
    }
}

// MARK: - Protección de términos fijados

/// Una aparición concreta de un término fijado dentro de un prompt.
public struct CoincidenciaGlosarioPrompt: Equatable, Sendable {
    public let termino: TerminoGlosarioPrompt
    public let rango: Range<String.Index>
}

/// Apariciones de términos fijados en un prompt, en orden de aparición.
public struct PlanProteccionGlosario: Equatable, Sendable {
    public let textoOriginal: String
    public let coincidencias: [CoincidenciaGlosarioPrompt]
    /// Términos únicos del glosario detectados en el prompt, en orden de aparición.
    public let terminosAplicados: [TerminoGlosarioPrompt]

    public static func vacio(para texto: String) -> PlanProteccionGlosario {
        PlanProteccionGlosario(textoOriginal: texto, coincidencias: [], terminosAplicados: [])
    }
}

/// Localiza los términos fijados activos de una modalidad en un prompt, respetando límites de palabra.
public enum ProtectorGlosarioPrompt {
    public static func preparar(_ texto: String,
                                terminos: [TerminoGlosarioPrompt],
                                modalidad: ModalidadMejoraPrompt) -> PlanProteccionGlosario {
        let elegibles = terminos
            .filter { $0.activo && $0.esValido && $0.ambito.aplica(a: modalidad) }
            .sorted {
                if $0.termino.count != $1.termino.count { return $0.termino.count > $1.termino.count }
                return $0.termino < $1.termino
            }
        guard !texto.isEmpty, !elegibles.isEmpty else { return .vacio(para: texto) }

        // Prioridad al término más largo y luego al más a la izquierda; sin solapamientos.
        var candidatos: [(rango: Range<String.Index>, longitud: Int, termino: TerminoGlosarioPrompt)] = []
        for item in elegibles {
            for rango in buscarRangos(de: item.termino, en: texto) {
                candidatos.append((rango, item.termino.count, item))
            }
        }
        candidatos.sort { a, b in
            if a.longitud != b.longitud { return a.longitud > b.longitud }
            return a.rango.lowerBound < b.rango.lowerBound
        }
        var elegidos: [CoincidenciaGlosarioPrompt] = []
        for candidato in candidatos {
            let solapa = elegidos.contains { existente in
                candidato.rango.lowerBound < existente.rango.upperBound
                    && existente.rango.lowerBound < candidato.rango.upperBound
            }
            if !solapa {
                elegidos.append(CoincidenciaGlosarioPrompt(termino: candidato.termino, rango: candidato.rango))
            }
        }
        elegidos.sort { $0.rango.lowerBound < $1.rango.lowerBound }

        var terminosUnicos: [TerminoGlosarioPrompt] = []
        var clavesVistas: Set<String> = []
        for coincidencia in elegidos where clavesVistas.insert(coincidencia.termino.claveUnica).inserted {
            terminosUnicos.append(coincidencia.termino)
        }
        return PlanProteccionGlosario(textoOriginal: texto, coincidencias: elegidos, terminosAplicados: terminosUnicos)
    }

    private static func esCaracterPalabra(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    private static func respetaLimites(termino: String, rango: Range<String.Index>, en texto: String) -> Bool {
        if let primero = termino.first, esCaracterPalabra(primero), rango.lowerBound > texto.startIndex {
            let anterior = texto[texto.index(before: rango.lowerBound)]
            if esCaracterPalabra(anterior) { return false }
        }
        if let ultimo = termino.last, esCaracterPalabra(ultimo), rango.upperBound < texto.endIndex {
            let siguiente = texto[rango.upperBound]
            if esCaracterPalabra(siguiente) { return false }
        }
        return true
    }

    private static func buscarRangos(de termino: String, en texto: String) -> [Range<String.Index>] {
        guard !termino.isEmpty else { return [] }
        var salida: [Range<String.Index>] = []
        var inicio = texto.startIndex
        while inicio < texto.endIndex,
              let rango = texto.range(of: termino, options: [.caseInsensitive], range: inicio..<texto.endIndex) {
            if respetaLimites(termino: termino, rango: rango, en: texto) {
                salida.append(rango)
            }
            inicio = rango.upperBound
        }
        return salida
    }
}
