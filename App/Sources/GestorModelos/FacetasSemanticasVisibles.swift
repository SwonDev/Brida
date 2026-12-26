//
//  FacetasSemanticasVisibles.swift — modelo puro de las facetas de
//  `busqueda_semantica`
//
//  Los recuentos y las facetas interpretadas llegan en la respuesta del backend.
//  Aquí solo se convierten en opciones y chips para la interfaz: nada interpreta
//  la consulta por su cuenta ni inventa un valor que el contrato no publica.
//

import GestorModelosCore

/// Una opción de una faceta con su recuento real, tal como la publica
/// `busqueda_semantica`.
struct OpcionFacetaSemantica: Identifiable, Equatable, Sendable {
    let clave: String
    let valor: String
    let cuenta: Int
    let seleccionada: Bool

    var id: String { "\(clave)|\(valor)" }
}

/// Un filtro activo, fijado a mano o interpretado de la consulta en lenguaje natural.
struct ChipFacetaSemantica: Identifiable, Equatable, Sendable {
    let clave: String
    let titulo: String
    let interpretada: Bool

    var id: String { clave }
}

enum FacetasSemanticasVisibles {
    /// Las cuatro facetas que pide la petición, en el orden en que se muestran.
    static let claves = ["fabricante", "formato", "moe", "modalidad"]

    /// Valor de una faceta en su forma de recuento («true»/«false» en las booleanas).
    /// El filtro explícito manda sobre el interpretado de la consulta.
    static func valor(_ filtros: FiltrosFacetas, _ clave: String) -> String? {
        switch clave {
        case "fabricante": return filtros.fabricante
        case "formato": return filtros.formato
        case "moe": return filtros.moe.map { $0 ? "true" : "false" }
        case "modalidad": return filtros.modalidad
        default: return nil
        }
    }

    static func valorElegido(filtros: FiltrosFacetas, interpretadas: FiltrosFacetas,
                             clave: String) -> String? {
        valor(filtros, clave) ?? valor(interpretadas, clave)
    }

    /// Opciones ordenadas por recuento (y por valor en los empates). Los valores
    /// "otros" del formato —coreml, onnx…— entran por su propio nombre: no se
    /// inventa un filtro «otro» que el backend no acepta.
    static func opciones(
        recuentos: [String: [String: Int]],
        filtros: FiltrosFacetas,
        interpretadas: FiltrosFacetas,
        clave: String,
        maximo: Int = 6
    ) -> [OpcionFacetaSemantica] {
        let elegido = valorElegido(filtros: filtros, interpretadas: interpretadas, clave: clave)
        return (recuentos[clave] ?? [:])
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(maximo)
            .map { valor, cuenta in
                OpcionFacetaSemantica(clave: clave, valor: valor, cuenta: cuenta,
                                      seleccionada: valor == elegido)
            }
    }

    /// Texto de una opción. La modalidad usa el nombre canónico de Brida; el
    /// formato y la arquitectura conservan el vocabulario del contrato.
    static func etiqueta(_ clave: String, _ valor: String) -> String {
        switch (clave, valor) {
        case ("moe", "true"): return "MoE"
        case ("moe", "false"): return TextosZona02a.t("zona02a.facetassemanticasvisiblesswift.001")
        case ("modalidad", _): return PresentacionModalidad.titulo(valor)
        default: return PresentacionFaceta.valor(clave, valor)
        }
    }

    /// Identificador con el que `IconoModelo` resuelve el logo oficial del fabricante.
    static func idLogo(_ fabricante: String) -> String {
        fabricante.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Chipsquitables, primero los fijados y después los interpretados. `FiltrosFacetas.claves`
    /// fija un orden estable, independiente del orden de las claves en el JSON.
    static func chips(filtros: FiltrosFacetas, interpretadas: FiltrosFacetas) -> [ChipFacetaSemantica] {
        FiltrosFacetas.claves.compactMap { clave in
            let interpretada = !filtros.activa(clave)
            let fuente = interpretada ? interpretadas : filtros
            guard let texto = PresentacionFaceta.texto(clave, fuente) else { return nil }
            return ChipFacetaSemantica(clave: clave, titulo: texto, interpretada: interpretada)
        }
    }
}
