//
//  RestauracionBridaEstado.swift — guardado de la sesión
//
//  Único dueño de la instantánea persistida: la lee al arrancar y la escribe
//  cuando cambia la sección o los filtros. El sitio de la ventana lo guarda
//  macOS (`LimpiezaPreferencias`). Usa su propia clave de UserDefaults (equivalente a AppStorage con un tipo Codable)
//  sin tocar las preferencias de los dominios.
//

import AppKit
import CryptoKit
import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class RestauracionBrida {
    /// La sesión de la app: la única instancia que escucha su cierre.
    static let compartida: RestauracionBrida = {
        let restauracion = RestauracionBrida(defaults: defaultsDeSesion())
        restauracion.observarCierreApp()
        return restauracion
    }()

    /// La app de prueba usa un almacén temporal por ejecución; su sesión de
    /// ventanas debe vivir en el mismo ámbito para no heredar ventanas de otra
    /// prueba ni escribir el estado de la app real.
    private static func defaultsDeSesion() -> UserDefaults {
        if CapturaAisladaIdiomas.activa { return DefaultsDePrueba.nuevo() }

        let prefijoBundlePruebas = IdentidadBrida.pruebas
        guard let bundleID = Bundle.main.bundleIdentifier,
              bundleID == prefijoBundlePruebas || bundleID.hasPrefix(prefijoBundlePruebas + "."),
              let almacen = ProcessInfo.processInfo.environment["BRIDA_ALMACEN_RUTA"],
              !almacen.isEmpty else { return .standard }

        let huella = SHA256.hash(data: Data(almacen.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        let suite = "\(bundleID).sesion-r6-09-\(huella)"
        return DefaultsDePrueba.fijo(suite)
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// «Restablecer todo» lo enciende antes de reiniciar: el cierre no debe
    /// volver a escribir la sesión que la persona acaba de borrar.
    @ObservationIgnored private var guardadoSuspendido = false
    private(set) var estado: EstadoRestauracion

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        estado = EstadoRestauracion.decodificar(defaults.data(forKey: EstadoRestauracion.clave))
    }

    /// Al salir, SwiftUI cierra las ventanas: ese cierre no debe borrarlas de la sesión.
    private func observarCierreApp() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspenderGuardado() }
        }
    }

    /// Deja de persistir la sesión a partir de este momento (una sola dirección).
    func suspenderGuardado() {
        guardadoSuspendido = true
    }

    private func guardar() {
        guard !guardadoSuspendido else { return }
        defaults.set(estado.codificada(), forKey: EstadoRestauracion.clave)
    }

    func seleccionar(_ seccion: Seccion) {
        guard estado.seccion != seccion.id else { return }
        estado.seccion = seccion.id
        guardar()
    }

    func filtros(para proveedor: ProveedorCatalogo) -> FiltrosExplorador {
        switch proveedor {
        case .hf: return estado.filtrosHF.aplicados
        case .civitai: return estado.filtrosCivitai.aplicados
        }
    }

    func ordenHFGuardado() -> OrdenHF? {
        estado.filtrosHF.ordenHF.flatMap(OrdenHF.init(rawValue:))
    }

    /// Fichas abiertas en ventanas separadas, restauradas con la sesión.
    var fichasAbiertas: [IdFichaModelo] { estado.fichas }

    func registrarFicha(_ id: IdFichaModelo) {
        guard id.valido, !estado.fichas.contains(id), estado.fichas.count < 8 else { return }
        estado.fichas.append(id)
        guardar()
    }

    func cerrarFicha(_ id: IdFichaModelo) {
        guard estado.fichas.contains(id) else { return }
        estado.fichas.removeAll { $0 == id }
        guardar()
    }

    /// Ventanas de Chat, Galería, Comparador y Estudio abiertas.
    var trabajoAbierto: [IdVentanaTrabajo] { estado.trabajo ?? [] }

    var hayHuecoTrabajo: Bool { trabajoAbierto.count < IdVentanaTrabajo.maximo }

    func registrarTrabajo(_ id: IdVentanaTrabajo) {
        guard id.valido, !trabajoAbierto.contains(id), hayHuecoTrabajo else { return }
        estado.trabajo = trabajoAbierto + [id]
        guardar()
    }

    func cerrarTrabajo(_ id: IdVentanaTrabajo) {
        guard trabajoAbierto.contains(id) else { return }
        estado.trabajo = trabajoAbierto.filter { $0 != id }
        fijarConversacion(nil, instancia: id.instancia)
        guardar()
    }

    /// Conversación que muestra una ventana de Chat; se recupera al restaurar la sesión.
    func conversacionChat(de id: IdVentanaTrabajo) -> UUID? {
        estado.conversacionesChat?[id.instancia]
    }

    /// Anota qué conversación muestra una ventana de Chat (`nil`: ninguna).
    func vincularConversacion(_ conversacion: UUID?, de id: IdVentanaTrabajo) {
        guard id.superficie == .chat, conversacionChat(de: id) != conversacion else { return }
        fijarConversacion(conversacion, instancia: id.instancia)
        guardar()
    }

    private func fijarConversacion(_ conversacion: UUID?, instancia: String) {
        var mapa = estado.conversacionesChat ?? [:]
        mapa[instancia] = conversacion
        estado.conversacionesChat = mapa.isEmpty ? nil : mapa
    }

    /// Estado de la Galería de la ventana de trabajo; `nil` si nunca se guardó.
    var galeriaGuardada: EstadoGaleriaGuardado? { estado.galeria }

    func guardarGaleria(_ galeria: EstadoGaleriaGuardado) {
        let saneado = galeria.saneados()
        guard estado.galeria != saneado else { return }
        estado.galeria = saneado
        guardar()
    }

    /// Aviso de la ventana cuando ya hay ocho ventanas de trabajo.
    static var textoTopeTrabajo: String { TextosZona02c.t("trabajo.tope-ventanas") }
    var avisoTopeTrabajo: String? { hayHuecoTrabajo ? nil : Self.textoTopeTrabajo }

    func guardar(filtros: FiltrosExplorador, para proveedor: ProveedorCatalogo) {
        let guardados = FiltrosGuardados(filtros: filtros).saneados()
        switch proveedor {
        case .hf:
            guard estado.filtrosHF != guardados else { return }
            estado.filtrosHF = guardados
        case .civitai:
            guard estado.filtrosCivitai != guardados else { return }
            estado.filtrosCivitai = guardados
        }
        guardar()
    }

    func guardarInventario(consulta: String, orden: String, ascendente: Bool) {
        let limpia = String(consulta.unicodeScalars.filter { $0.value >= 0x20 }.prefix(160))
        if estado.consultaInventario == limpia, estado.ordenInventario == orden,
           estado.ascendenteInventario == ascendente { return }
        estado.consultaInventario = limpia
        estado.ordenInventario = orden
        estado.ascendenteInventario = ascendente
        guardar()
    }
}
