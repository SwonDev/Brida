//
//  EstilosEstudioModelo.swift — estilos por modalidad, negativos preestablecidos,
//  relaciones de aspecto e historial de prompts del Estudio
//
//  Capa pura y `Sendable`: ninguna vista decide aquí cómo se calculan
//  dimensiones, cómo se compone el prompt con un estilo ni cómo se valida un
//  paquete exportado. Fuera de alcance los prompts guardados y la biblioteca con
//  «/».
//

import Foundation
import GestorModelosCore

// MARK: - Relación de aspecto preestablecida

/// Relaciones de aspecto preestablecidas para Imagen y Vídeo.
nonisolated enum RelacionAspectoEstudio: String, Codable, CaseIterable, Identifiable, Sendable {
    case unoAUno = "1:1"
    case tresADos = "3:2"
    case dosATres = "2:3"
    case cuatroATres = "4:3"
    case cuatroACinco = "4:5"
    case dieciseisANueve = "16:9"
    case nueveADieciseis = "9:16"
    case veintiunoANueve = "21:9"

    var id: String { rawValue }

    var etiqueta: String { rawValue }

    var descripcion: String {
        switch self {
        case .unoAUno: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.062")
        case .tresADos: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.047")
        case .dosATres: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.048")
        case .cuatroATres: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.002")
        case .cuatroACinco: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.063")
        case .dieciseisANueve: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.003")
        case .nueveADieciseis: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.064")
        case .veintiunoANueve: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.065")
        }
    }

    var proporcion: Double {
        switch self {
        case .unoAUno: 1.0
        case .tresADos: 3.0 / 2.0
        case .dosATres: 2.0 / 3.0
        case .cuatroATres: 4.0 / 3.0
        case .cuatroACinco: 4.0 / 5.0
        case .dieciseisANueve: 16.0 / 9.0
        case .nueveADieciseis: 9.0 / 16.0
        case .veintiunoANueve: 21.0 / 9.0
        }
    }

    /// Calcula `(ancho, alto)` reales respetando área base, límites y múltiplo
    /// de la plantilla activa del motor.
    func dimensiones(para plantilla: PlantillaRecursoGenerar?,
                     esVideo: Bool = false) -> (ancho: Int, alto: Int) {
        let reglaAncho = plantilla?.parametros["ancho"]
        let reglaAlto = plantilla?.parametros["alto"]
        let defectoAncho = reglaAncho?.defecto?.numero ?? (esVideo ? 832 : 1024)
        let defectoAlto = reglaAlto?.defecto?.numero ?? (esVideo ? 480 : 1024)
        let areaObjetivo = max(256 * 256, defectoAncho * defectoAlto)

        let anchoIdeal = (areaObjetivo * proporcion).squareRoot()
        let altoIdeal = (areaObjetivo / proporcion).squareRoot()

        let reglaAnchoEfectiva = reglaAncho ?? ReglaParametroGenerar(
            tipo: .entero,
            min: esVideo ? 256 : 512,
            max: esVideo ? 1344 : 2048,
            multiplo: esVideo ? 32 : 64
        )
        let reglaAltoEfectiva = reglaAlto ?? ReglaParametroGenerar(
            tipo: .entero,
            min: esVideo ? 256 : 512,
            max: esVideo ? 1344 : 2048,
            multiplo: esVideo ? 32 : 64
        )

        let ancho = PlanEstudio.ajustarEntero(Int(anchoIdeal.rounded()), reglaAnchoEfectiva)
        let alto = PlanEstudio.ajustarEntero(Int(altoIdeal.rounded()), reglaAltoEfectiva)
        return (ancho, alto)
    }

    /// Detecta qué relación preestablecida coincide con `(ancho, alto)` dentro
    /// de la tolerancia de redondeo al múltiplo del motor.
    static func detectar(ancho: Int, alto: Int) -> RelacionAspectoEstudio? {
        guard ancho > 0, alto > 0 else { return nil }
        let actual = Double(ancho) / Double(alto)
        var mejor: (aspecto: RelacionAspectoEstudio, delta: Double)?
        for candidato in allCases {
            let delta = abs(actual - candidato.proporcion) / candidato.proporcion
            if delta <= 0.045 {
                if mejor == nil || delta < mejor!.delta {
                    mejor = (candidato, delta)
                }
            }
        }
        return mejor?.aspecto
    }
}

// MARK: - Prompts negativos preestablecidos

/// Bloques preestablecidos de prompt negativo combinables sin duplicados.
nonisolated struct NegativoPreestablecidoEstudio: Identifiable, Equatable, Sendable {
    let id: String
    let titulo: String
    let descripcion: String
    let terminos: [String]

    var texto: String { terminos.joined(separator: ", ") }

    static var catalogo: [NegativoPreestablecidoEstudio] {
        [
            NegativoPreestablecidoEstudio(
                id: "calidad",
                titulo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.004"),
                descripcion: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.005"),
                terminos: [TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.borroso"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.006"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.pixelado"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.007"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.desenfocado")]
            ),
            NegativoPreestablecidoEstudio(
                id: "sin-texto",
                titulo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.008"),
                descripcion: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.009"),
                terminos: [TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.texto"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.010"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.firma"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.logotipo"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.011")]
            ),
            NegativoPreestablecidoEstudio(
                id: "anatomia",
                titulo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.012"),
                descripcion: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.013"),
                terminos: [TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.049"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.050"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.051"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.052")]
            ),
            NegativoPreestablecidoEstudio(
                id: "natural",
                titulo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.066"),
                descripcion: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.014"),
                terminos: [TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.sobresaturado"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.015"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.053"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.016"), TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.negativo.dibujo")]
            ),
        ]
    }

    /// `true` si todos los términos de este preestablecido ya están presentes.
    func estaAplicado(en negativo: String) -> Bool {
        let existentes = Set(Self.partir(negativo).map(Self.clave))
        return !terminos.isEmpty && terminos.allSatisfy { existentes.contains(Self.clave($0)) }
    }

    /// Si ya estaba aplicado, retira sus términos; si no, añade los que falten.
    func alternar(en negativo: String) -> String {
        if estaAplicado(en: negativo) {
            let quitar = Set(terminos.map(Self.clave))
            let restantes = Self.partir(negativo).filter { !quitar.contains(Self.clave($0)) }
            return PlanEstudio.sanear(restantes.joined(separator: ", "))
        }
        return Self.combinar(negativo, con: texto)
    }

    /// Fusiona dos textos negativos sin duplicar términos (insensible a mayúsculas y tildes).
    static func combinar(_ base: String, con extra: String) -> String {
        var resultado: [String] = []
        var vistos = Set<String>()
        for segmento in partir(base) + partir(extra) {
            let k = clave(segmento)
            guard !k.isEmpty, vistos.insert(k).inserted else { continue }
            resultado.append(segmento)
        }
        return PlanEstudio.sanear(resultado.joined(separator: ", "))
    }

    private static func partir(_ texto: String) -> [String] {
        texto.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func clave(_ texto: String) -> String {
        texto.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

// MARK: - Validación estricta de claves JSON

private nonisolated struct ClaveLibreEstudio: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private nonisolated func validarClavesPermitidas(en decoder: Decoder,
                                                 permitidas: Set<String>,
                                                 contexto: String) throws {
    let contenedor = try decoder.container(keyedBy: ClaveLibreEstudio.self)
    let desconocidas = contenedor.allKeys.map(\.stringValue).filter { !permitidas.contains($0) }
    if !desconocidas.isEmpty {
        throw DecodingError.dataCorrupted(
            .init(codingPath: decoder.codingPath,
                  debugDescription: "Claves no permitidas en \(contexto): \(desconocidas.joined(separator: ", "))")
        )
    }
}

// MARK: - Estilo por modalidad

nonisolated enum ModoSemillaEstilo: String, Codable, CaseIterable, Sendable {
    case conservar
    case aleatoria
    case fija

    var titulo: String {
        switch self {
        case .conservar: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.017")
        case .aleatoria: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.067")
        case .fija: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.054")
        }
    }
}

/// Estilo reutilizable por modalidad del Estudio (Imagen, Vídeo, Voz, Música o 3D).
nonisolated struct EstiloEstudio: Codable, Sendable, Equatable, Identifiable {
    static let maxNombre = 64
    static let maxTexto = 2000
    static let limiteTotal = 200

    var id: UUID
    var nombre: String
    var modalidad: ModalidadEstudio
    /// Modificador de prompt (si incluye `{prompt}` envuelve el texto del usuario).
    var modificadorPrompt: String
    /// Prompt negativo (Imagen y Vídeo; se ignora con aviso en plantillas sin negativo).
    var negativo: String
    /// Relación de aspecto preestablecida (Imagen y Vídeo).
    var relacionAspecto: RelacionAspectoEstudio?
    /// Política opcional sobre la semilla al aplicar el estilo.
    var modoSemilla: ModoSemillaEstilo
    /// Semilla exacta cuando `modoSemilla == .fija`.
    var semilla: Int?

    enum CodingKeys: String, CodingKey {
        case id, nombre, modalidad, negativo, semilla
        case modificadorPrompt = "modificador_prompt"
        case relacionAspecto = "relacion_aspecto"
        case modoSemilla = "modo_semilla"
    }

    init(id: UUID = UUID(),
         nombre: String,
         modalidad: ModalidadEstudio,
         modificadorPrompt: String = "",
         negativo: String = "",
         relacionAspecto: RelacionAspectoEstudio? = nil,
         modoSemilla: ModoSemillaEstilo = .conservar,
         semilla: Int? = nil) {
        self.id = id
        self.nombre = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modalidad = modalidad
        self.modificadorPrompt = PlanEstudio.sanear(modificadorPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        self.negativo = (modalidad == .imagen || modalidad == .video)
            ? PlanEstudio.sanear(negativo).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        self.relacionAspecto = (modalidad == .imagen || modalidad == .video) ? relacionAspecto : nil
        self.modoSemilla = modoSemilla
        if modoSemilla == .fija, let s = semilla, s >= 0, s <= Int(UInt32.max) {
            self.semilla = s
        } else {
            self.semilla = nil
        }
    }

    init(from decoder: Decoder) throws {
        try validarClavesPermitidas(
            en: decoder,
            permitidas: ["id", "nombre", "modalidad", "modificador_prompt", "negativo",
                         "relacion_aspecto", "modo_semilla", "semilla"],
            contexto: "EstiloEstudio"
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let idDecodificado = try c.decode(UUID.self, forKey: .id)
        let nombreCrudo = try c.decode(String.self, forKey: .nombre)
        let mod = try c.decode(ModalidadEstudio.self, forKey: .modalidad)
        let promptCrudo = try c.decodeIfPresent(String.self, forKey: .modificadorPrompt) ?? ""
        let negativoCrudo = try c.decodeIfPresent(String.self, forKey: .negativo) ?? ""
        let aspecto = try c.decodeIfPresent(RelacionAspectoEstudio.self, forKey: .relacionAspecto)
        let politica = try c.decodeIfPresent(ModoSemillaEstilo.self, forKey: .modoSemilla) ?? .conservar
        let semillaCruda = try c.decodeIfPresent(Int.self, forKey: .semilla)

        // Validar en crudo antes de normalizar para rechazar entradas maliciosas o fuera de límite.
        let nombreRecortado = nombreCrudo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...Self.maxNombre).contains(nombreRecortado.count),
              !Self.contieneControlProhibido(nombreCrudo),
              !Self.contieneTraversalRuta(nombreCrudo),
              promptCrudo.count <= Self.maxTexto,
              !Self.contieneControlProhibido(promptCrudo),
              negativoCrudo.count <= Self.maxTexto,
              !Self.contieneControlProhibido(negativoCrudo) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Campos de texto inválidos en EstiloEstudio")
            )
        }
        if let s = semillaCruda, !(0...Int(UInt32.max)).contains(s) {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Semilla fuera de rango")
            )
        }
        if politica == .fija, semillaCruda == nil {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Falta semilla en estilo con semilla fija")
            )
        }

        self.init(id: idDecodificado, nombre: nombreCrudo, modalidad: mod, modificadorPrompt: promptCrudo,
                  negativo: negativoCrudo, relacionAspecto: aspecto, modoSemilla: politica,
                  semilla: semillaCruda)
    }

    var esValido: Bool {
        (1...Self.maxNombre).contains(nombre.count)
            && !Self.contieneControlProhibido(nombre)
            && !Self.contieneTraversalRuta(nombre)
            && modificadorPrompt.count <= Self.maxTexto
            && !Self.contieneControlProhibido(modificadorPrompt)
            && negativo.count <= Self.maxTexto
            && !Self.contieneControlProhibido(negativo)
            && (modoSemilla != .fija || semilla != nil)
    }

    static func contieneTraversalRuta(_ texto: String) -> Bool {
        texto.contains("../") || texto.contains("..\\")
    }

    /// Clave normalizada para evitar nombres duplicados dentro de la misma modalidad.
    var claveUnica: String {
        "\(modalidad.rawValue)|\(nombre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))"
    }

    /// Combina el prompt del usuario con el estilo sin duplicarlo y respetando
    /// el marcador opcional `{prompt}`.
    func aplicarAlPrompt(_ promptUsuario: String) -> String {
        let base = PlanEstudio.sanear(promptUsuario).trimmingCharacters(in: .whitespacesAndNewlines)
        let mod = modificadorPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mod.isEmpty else { return base }
        if mod.contains("{prompt}") {
            if base.isEmpty {
                return PlanEstudio.sanear(
                    mod.replacingOccurrences(of: "{prompt}", with: "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;\n\t"))
                )
            }
            return PlanEstudio.sanear(mod.replacingOccurrences(of: "{prompt}", with: base))
        }
        if base.isEmpty { return PlanEstudio.sanear(mod) }
        if base.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .contains(mod.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)) {
            return PlanEstudio.sanear(base)
        }
        return PlanEstudio.sanear("\(base), \(mod)")
    }

    /// Resumen breve para mostrar bajo el selector de estilo sin repetir el nombre.
    var resumenBreve: String {
        var partes: [String] = []
        if !modificadorPrompt.isEmpty {
            let recorte = modificadorPrompt.count > 64
                ? String(modificadorPrompt.prefix(64)) + "…"
                : modificadorPrompt
            partes.append(recorte)
        }
        if !negativo.isEmpty { partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.resumen.negativo")) }
        if let aspecto = relacionAspecto { partes.append(aspecto.etiqueta) }
        switch modoSemilla {
        case .fija:
            if let semilla { partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.060", String(describing: (semilla)))) }
        case .aleatoria:
            partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.061"))
        case .conservar:
            break
        }
        return partes.isEmpty ? TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.018") : partes.joined(separator: " · ")
    }

    static func contieneControlProhibido(_ texto: String) -> Bool {
        texto.unicodeScalars.contains { escalar in
            if escalar == "\n" || escalar == "\t" { return false }
            return CharacterSet.controlCharacters.contains(escalar)
        }
    }
}

/// Estilos iniciales por modalidad. El usuario puede editarlos, borrarlos o
/// añadir nuevos; al guardar en disco prevalece siempre su propia lista.
nonisolated enum CatalogoEstilosInicialesEstudio {
    static var predeterminados: [EstiloEstudio] {
        [
            EstiloEstudio(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.019"),
                modalidad: .imagen,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.020"),
                negativo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.021"),
                relacionAspecto: .tresADos
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.022"),
                modalidad: .imagen,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.023"),
                negativo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.024"),
                relacionAspecto: .cuatroACinco
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.025"),
                modalidad: .imagen,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.026"),
                negativo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.027"),
                relacionAspecto: .dieciseisANueve
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000002-0000-4000-8000-000000000001")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.028"),
                modalidad: .video,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.029"),
                negativo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.030"),
                relacionAspecto: .dieciseisANueve
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000002-0000-4000-8000-000000000002")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.055"),
                modalidad: .video,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.031"),
                negativo: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.032"),
                relacionAspecto: .nueveADieciseis
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000003-0000-4000-8000-000000000001")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.033"),
                modalidad: .musica,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.034")
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000003-0000-4000-8000-000000000002")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.056"),
                modalidad: .musica,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.035")
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000004-0000-4000-8000-000000000001")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.036"),
                modalidad: .voz,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.037")
            ),
            EstiloEstudio(
                id: UUID(uuidString: "A1000005-0000-4000-8000-000000000001")!,
                nombre: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.038"),
                modalidad: .tresD,
                modificadorPrompt: TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.001"),
                modoSemilla: .fija,
                semilla: 424_242
            ),
        ]
    }
}

// MARK: - Historial de prompts (últimos 50)

/// Entrada persistida del historial de prompts del Estudio.
/// Conserva todo lo necesario para recuperar estilo, negativo, aspecto y semilla.
nonisolated struct EntradaHistorialEstudio: Codable, Sendable, Equatable, Identifiable {
    static let limite = 50

    var id: UUID
    var fecha: Date
    var modalidad: ModalidadEstudio
    var prompt: String
    var negativo: String
    var estiloId: UUID?
    var estiloNombre: String?
    var relacionAspecto: RelacionAspectoEstudio?
    var ancho: Int?
    var alto: Int?
    var semilla: Int?
    var semillaBloqueada: Bool
    var modeloId: String?
    var jobId: String?

    enum CodingKeys: String, CodingKey {
        case id, fecha, modalidad, prompt, negativo, ancho, alto, semilla
        case estiloId = "estilo_id"
        case estiloNombre = "estilo_nombre"
        case relacionAspecto = "relacion_aspecto"
        case semillaBloqueada = "semilla_bloqueada"
        case modeloId = "modelo_id"
        case jobId = "job_id"
    }

    init(id: UUID = UUID(),
         fecha: Date = .now,
         modalidad: ModalidadEstudio,
         prompt: String,
         negativo: String = "",
         estiloId: UUID? = nil,
         estiloNombre: String? = nil,
         relacionAspecto: RelacionAspectoEstudio? = nil,
         ancho: Int? = nil,
         alto: Int? = nil,
         semilla: Int? = nil,
         semillaBloqueada: Bool = false,
         modeloId: String? = nil,
         jobId: String? = nil) {
        self.id = id
        self.fecha = fecha
        self.modalidad = modalidad
        self.prompt = PlanEstudio.sanear(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        self.negativo = PlanEstudio.sanear(negativo).trimmingCharacters(in: .whitespacesAndNewlines)
        self.estiloId = estiloId
        self.estiloNombre = estiloNombre.map { String($0.prefix(EstiloEstudio.maxNombre)) }
        self.relacionAspecto = relacionAspecto
        self.ancho = ancho
        self.alto = alto
        if let s = semilla, s >= 0, s <= Int(UInt32.max) {
            self.semilla = s
        } else {
            self.semilla = nil
        }
        self.semillaBloqueada = semillaBloqueada
        self.modeloId = modeloId.map { String($0.prefix(200)) }
        self.jobId = jobId.map { String($0.prefix(120)) }
    }

    init(from decoder: Decoder) throws {
        try validarClavesPermitidas(
            en: decoder,
            permitidas: ["id", "fecha", "modalidad", "prompt", "negativo", "ancho", "alto",
                         "semilla", "estilo_id", "estilo_nombre", "relacion_aspecto",
                         "semilla_bloqueada", "modelo_id", "job_id"],
            contexto: "EntradaHistorialEstudio"
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let idDec = try c.decode(UUID.self, forKey: .id)
        let fechaDec = try c.decode(Date.self, forKey: .fecha)
        let modDec = try c.decode(ModalidadEstudio.self, forKey: .modalidad)
        let promptCrudo = try c.decode(String.self, forKey: .prompt)
        let negativoCrudo = try c.decodeIfPresent(String.self, forKey: .negativo) ?? ""
        let estiloIdDec = try c.decodeIfPresent(UUID.self, forKey: .estiloId)
        let estiloNombreCrudo = try c.decodeIfPresent(String.self, forKey: .estiloNombre)
        let aspectoDec = try c.decodeIfPresent(RelacionAspectoEstudio.self, forKey: .relacionAspecto)
        let anchoDec = try c.decodeIfPresent(Int.self, forKey: .ancho)
        let altoDec = try c.decodeIfPresent(Int.self, forKey: .alto)
        let semillaDec = try c.decodeIfPresent(Int.self, forKey: .semilla)
        let bloqueadaDec = try c.decode(Bool.self, forKey: .semillaBloqueada)
        let modeloIdCrudo = try c.decodeIfPresent(String.self, forKey: .modeloId)
        let jobIdCrudo = try c.decodeIfPresent(String.self, forKey: .jobId)

        guard promptCrudo.count <= PlanEstudio.maxPrompt,
              !EstiloEstudio.contieneControlProhibido(promptCrudo),
              negativoCrudo.count <= PlanEstudio.maxPrompt,
              !EstiloEstudio.contieneControlProhibido(negativoCrudo) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Prompt o negativo inválidos en historial")
            )
        }
        if let nombre = estiloNombreCrudo,
           nombre.count > EstiloEstudio.maxNombre || EstiloEstudio.contieneControlProhibido(nombre) {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Nombre de estilo inválido en historial")
            )
        }
        if let modId = modeloIdCrudo,
           modId.count > 200 || EstiloEstudio.contieneControlProhibido(modId)
           || modId.hasPrefix("/") || modId.contains("..") {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Identificador de modelo inválido en historial")
            )
        }
        if let jid = jobIdCrudo,
           jid.count > 120 || EstiloEstudio.contieneControlProhibido(jid) {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Identificador de trabajo inválido en el historial")
            )
        }
        if let a = anchoDec, !(1...16_384).contains(a) {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Ancho fuera de rango"))
        }
        if let h = altoDec, !(1...16_384).contains(h) {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Alto fuera de rango"))
        }
        if let s = semillaDec, !(0...Int(UInt32.max)).contains(s) {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Semilla fuera de rango"))
        }

        self.init(
            id: idDec, fecha: fechaDec, modalidad: modDec, prompt: promptCrudo,
            negativo: negativoCrudo, estiloId: estiloIdDec, estiloNombre: estiloNombreCrudo,
            relacionAspecto: aspectoDec, ancho: anchoDec, alto: altoDec,
            semilla: semillaDec, semillaBloqueada: bloqueadaDec,
            modeloId: modeloIdCrudo, jobId: jobIdCrudo
        )
    }

    var esValida: Bool {
        prompt.count <= PlanEstudio.maxPrompt
            && !EstiloEstudio.contieneControlProhibido(prompt)
            && negativo.count <= PlanEstudio.maxPrompt
            && !EstiloEstudio.contieneControlProhibido(negativo)
            && (!prompt.isEmpty || estiloId != nil || modalidad == .tresD)
    }

    /// Igualdad funcional (ignorando `id` y `fecha`) para evitar duplicados consecutivos.
    func coincideConContenido(_ otra: EntradaHistorialEstudio) -> Bool {
        modalidad == otra.modalidad
            && prompt == otra.prompt
            && negativo == otra.negativo
            && estiloId == otra.estiloId
            && relacionAspecto == otra.relacionAspecto
            && ancho == otra.ancho
            && alto == otra.alto
            && semilla == otra.semilla
            && semillaBloqueada == otra.semillaBloqueada
    }

    var fechaTexto: String {
        FormatoNumeros.fecha(fecha)
    }

    /// Resumen legible de estilo, negativo, aspecto y semilla recuperables.
    var resumenRecuperable: String {
        var partes: [String] = []
        if let estiloNombre, !estiloNombre.isEmpty {
            partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.057", String(describing: (estiloNombre))))
        }
        if !negativo.isEmpty {
            partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.039"))
        }
        if let aspecto = relacionAspecto {
            if let ancho, let alto {
                partes.append("\(aspecto.etiqueta) (\(ancho)×\(alto))")
            } else {
                partes.append(aspecto.etiqueta)
            }
        } else if let ancho, let alto {
            partes.append("\(ancho)×\(alto)")
        }
        if semillaBloqueada, let semilla {
            partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.058", String(describing: (semilla))))
        } else {
            partes.append(TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.059"))
        }
        return partes.joined(separator: " · ")
    }
}

// MARK: - Documento persistido y exportable

nonisolated struct DocumentoEstilosEstudio: Codable, Sendable, Equatable {
    static let versionActual = 1

    var versionContrato: Int
    var exportadoEn: Date?
    var estilos: [EstiloEstudio]
    var historial: [EntradaHistorialEstudio]
    /// Estilo activo recordado por modalidad (`ModalidadEstudio.rawValue` → `UUID`).
    var estilosActivos: [String: UUID]?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case exportadoEn = "exportado_en"
        case estilos
        case historial
        case estilosActivos = "estilos_activos"
    }

    init(versionContrato: Int = Self.versionActual,
         exportadoEn: Date? = nil,
         estilos: [EstiloEstudio],
         historial: [EntradaHistorialEstudio],
         estilosActivos: [String: UUID]? = nil) {
        self.versionContrato = versionContrato
        self.exportadoEn = exportadoEn
        self.estilos = estilos
        self.historial = Array(historial.prefix(EntradaHistorialEstudio.limite))
        self.estilosActivos = estilosActivos
    }

    init(from decoder: Decoder) throws {
        try validarClavesPermitidas(
            en: decoder,
            permitidas: ["version_contrato", "exportado_en", "estilos", "historial", "estilos_activos"],
            contexto: "DocumentoEstilosEstudio"
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(Int.self, forKey: .versionContrato)
        exportadoEn = try c.decodeIfPresent(Date.self, forKey: .exportadoEn)
        estilos = try c.decode([EstiloEstudio].self, forKey: .estilos)
        historial = try c.decode([EntradaHistorialEstudio].self, forKey: .historial)
        estilosActivos = try c.decodeIfPresent([String: UUID].self, forKey: .estilosActivos)
    }

    var esValido: Bool {
        guard versionContrato == Self.versionActual,
              estilos.count <= EstiloEstudio.limiteTotal,
              estilos.allSatisfy(\.esValido),
              Set(estilos.map(\.id)).count == estilos.count,
              Set(estilos.map(\.claveUnica)).count == estilos.count,
              historial.count <= EntradaHistorialEstudio.limite,
              historial.allSatisfy(\.esValida),
              Set(historial.map(\.id)).count == historial.count else {
            return false
        }
        if let activos = estilosActivos {
            for (clave, id) in activos {
                guard let mod = ModalidadEstudio(rawValue: clave),
                      estilos.contains(where: { $0.id == id && $0.modalidad == mod }) else {
                    return false
                }
            }
        }
        return true
    }
}

nonisolated enum ErrorEstiloEstudio: LocalizedError, Equatable, Sendable {
    case nombreVacio
    case nombreDuplicado
    case limiteAlcanzado
    case datosInvalidos
    case archivoInvalido
    case noEncontrado
    case escrituraFallida(String)
    /// El Asistente ha cambiado estos campos mientras la persona los editaba.
    case cambiadoPorFuera([String])

    var errorDescription: String? {
        switch self {
        case .nombreVacio:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.040")
        case .nombreDuplicado:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.041")
        case .limiteAlcanzado:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.042", String(describing: (EstiloEstudio.limiteTotal)))
        case .datosInvalidos:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.043")
        case .archivoInvalido:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.044")
        case .noEncontrado:
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.045")
        case .cambiadoPorFuera(let campos): EdicionCompartida.aviso(campos)
        case .escrituraFallida(let causa):
            TextosZona02a.t("zona02a.estudioestilosestudiomodeloswift.046", String(describing: (causa)))
        }
    }
}
