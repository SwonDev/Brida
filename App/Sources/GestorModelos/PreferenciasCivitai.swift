//
//  PreferenciasCivitai.swift — preferencias persistentes de la galería de Civitai
//
//  «Contenido para adultos» viene apagado de fábrica. Hasta que se eligió así venía encendido: quien ya usaba Brida
//  conserva lo que veía, y se le guarda como si lo hubiera elegido (`conservarLoQueSeVeia`).
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class PreferenciasCivitai {
    static var compartidas: PreferenciasCivitai { EstadoPorTarea.dePrueba?.preferenciasCivitai ?? base }
    private static let base = PreferenciasCivitai(defaults: DefaultsDePrueba.paraProceso())

    static let claveAdultos = "civitai.contenidoAdultos"
    /// Ya se ha mirado si esta instalación es anterior. Se conserva al restablecer: si no, «Restablecer todo» parecería
    /// una actualización y volvería a encenderlo.
    nonisolated static let claveFabricaRevisada = "civitai.contenidoAdultos.fabricaRevisada"

    @ObservationIgnored private let defaults: UserDefaults

    var contenidoAdultos: Bool {
        didSet { defaults.set(contenidoAdultos, forKey: Self.claveAdultos) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        contenidoAdultos = Self.guardado(en: defaults)
    }

    private static func guardado(en defaults: UserDefaults) -> Bool {
        defaults.object(forKey: claveAdultos) as? Bool ?? false
    }

    /// Una sola vez por instalación, antes de que nadie lea ni escriba preferencias: si Brida ya se había usado y nunca se
    /// tocó el ajuste, se guarda encendido, que es como estaba.
    static func conservarLoQueSeVeia(en defaults: UserDefaults) {
        guard !defaults.bool(forKey: claveFabricaRevisada) else { return }
        if defaults.object(forKey: claveAdultos) == nil, seHabiaUsado(defaults) {
            defaults.set(true, forKey: claveAdultos)
        }
        defaults.set(true, forKey: claveFabricaRevisada)
    }

    /// Lo que la app escribe en cuanto se abre y se cambia de sección.
    private static func seHabiaUsado(_ defaults: UserDefaults) -> Bool {
        [EstadoPrimeraEjecucion.claveCompletada, Navegacion.clavePersistida, EstadoRestauracion.clave]
            .contains { defaults.object(forKey: $0) != nil }
    }

    func releer() {
        let guardado = Self.guardado(en: defaults)
        if contenidoAdultos != guardado { contenidoAdultos = guardado }
    }

    /// Filtros de la búsqueda con la preferencia aplicada (solo Civitai).
    func aplicar(_ filtros: FiltrosExplorador, proveedor: ProveedorCatalogo) -> FiltrosExplorador {
        var resultado = filtros
        resultado.contenidoAdultos = proveedor == .civitai && contenidoAdultos
        return resultado
    }
}
