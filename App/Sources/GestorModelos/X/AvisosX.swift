//
//  AvisosX.swift — avisa fuera de la sección de X: novedades encontradas y marcadores que no se pueden poner al día
//
//  Solo lee lo que el servicio ya encontró; buscar es cosa suya. Cada novedad se avisa una vez, y nada mientras se está
//  viendo Descubrir.
//

import Foundation
import GestorModelosCore

@MainActor
final class AvisosX {
    static let compartidos = AvisosX()

    static let claveAvisadas = "x.descubrir.avisadas"
    static let maximoAvisadas = 400

    private let defaults: UserDefaults
    private let novedades: () async -> [String]
    private let avisarNovedades: ([String]) async -> Void
    private let avisarAtencion: (Bool) async -> Void
    private var ronda: Task<Void, Never>?
    private var atencion: Bool?
    /// Descubrir está a la vista: lo que sale ahí ya se está leyendo.
    var viendoDescubrir = false

    init(defaults: UserDefaults = .standard,
         novedades: @escaping () async -> [String] = {
             let descubridor = DescubridorX.compartido
             await descubridor.cargar()
             return descubridor.novedades.map { $0.activo ? $0.hallazgos.filter(\.nuevo).map(\.id) : [] } ?? []
         },
         avisarNovedades: @escaping ([String]) async -> Void = {
             if AvisosSistemaBrida.disponible { await NotificacionesBrida.compartidas.novedadesX($0) }
         },
         avisarAtencion: @escaping (Bool) async -> Void = {
             if AvisosSistemaBrida.disponible { await NotificacionesBrida.compartidas.atencionX($0) }
         }) {
        (self.defaults, self.novedades) = (defaults, novedades)
        (self.avisarNovedades, self.avisarAtencion) = (avisarNovedades, avisarAtencion)
    }

    func arrancar() {
        guard ronda == nil else { return }
        ronda = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(1_800)) } catch { return }
                await self?.mirarNovedades()
            }
        }
    }

    /// Avisa de las que no se habían avisado, todas en uno.
    func mirarNovedades() async {
        let todas = await novedades()
        let avisadas = defaults.stringArray(forKey: Self.claveAvisadas) ?? []
        let nuevas = Set(todas).subtracting(avisadas).sorted()
        guard !nuevas.isEmpty else { return }
        defaults.set(Array((avisadas + nuevas).suffix(Self.maximoAvisadas)), forKey: Self.claveAvisadas)
        if !viendoDescubrir { await avisarNovedades(nuevas) }
    }

    /// Al terminar una puesta al día que nadie pidió. Si la pidió la persona, ya lo está viendo.
    func marcadores(pidenAtencion hace: Bool, automatica: Bool) {
        let avisa = hace && automatica
        guard hace == avisa, atencion != avisa else { return }
        atencion = avisa
        Task { await avisarAtencion(avisa) }
    }
}
