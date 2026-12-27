//
//  AtencionLecturasX.swift — contesta a lo que el Asistente y las novedades piden leer en X
//

import Foundation
import GestorModelosCore
import OSLog

@MainActor
final class AtencionLecturasX {
    static let compartida = AtencionLecturasX(
        buzon: BuzonLecturasX(carpeta: carpetaDeEstaApp),
        lector: .compartido)

    /// Una app de pruebas usa la de sus propios datos: el servicio solo mira la de la instalada.
    private static var carpetaDeEstaApp: URL {
        Bundle.main.bundleIdentifier == SeleccionAlmacenFirmaBrida.bundleIDInstalado
            ? BuzonLecturasX.carpetaDeLaCuenta
            : ModeloX.archivoPorOmision.deletingLastPathComponent().appendingPathComponent("lecturas", isDirectory: true)
    }

    /// Cuántas lecturas esperan su turno a la vez; las demás aguardan en la carpeta.
    private static let maximoEnCola = 32

    private let buzon: BuzonLecturasX
    private let lector: LectorX
    private var vigilante: VigilanteArchivos?
    private var cola: [BuzonLecturasX.Recogido] = []
    private(set) var tarea: Task<Void, Never>?
    private static let registro = Logger(subsystem: Bundle.main.bundleIdentifier ?? "brida", category: "lecturas-x")

    init(buzon: BuzonLecturasX, lector: LectorX) {
        (self.buzon, self.lector) = (buzon, lector)
    }

    func arrancar() {
        guard vigilante == nil else { return }
        do { try buzon.preparar() } catch {
            Self.registro.error("No se pudo preparar el buzón de lecturas: \(error.localizedDescription, privacy: .private)")
            return
        }
        let nuevo = VigilanteArchivos([buzon.carpeta], espera: .milliseconds(150)) { [weak self] in
            Task { @MainActor in self?.atender() }
        }
        nuevo.arrancar()
        vigilante = nuevo
        atender()
    }

    /// Recoge lo que haya y lo contesta en orden. Lo que llega mientras tanto se pone a la cola.
    func atender() {
        do { cola += try buzon.recoger(maximo: Self.maximoEnCola - cola.count) } catch {
            Self.registro.error("No se pudo leer el buzón de lecturas: \(error.localizedDescription, privacy: .private)")
        }
        guard tarea == nil, !cola.isEmpty else { return }
        tarea = Task {
            while !cola.isEmpty { await contestar(cola.removeFirst()) }
            tarea = nil
        }
    }

    private func contestar(_ recogido: BuzonLecturasX.Recogido) async {
        do {
            switch recogido {
            case let .noValido(id): try buzon.contestar(id, estado: "no_valida", mensaje: TextosZona02e.t("x.lector.no-valida"))
            case let .pedido(pedido):
                switch await lector.leer(pedido.peticion, limite: pedido.limite) {
                case let .success(lectura): try buzon.contestar(pedido.id, lectura: lectura)
                case let .failure(fallo): try buzon.contestar(pedido.id, estado: fallo.codigo, mensaje: fallo.mensaje)
                }
            }
        } catch {
            Self.registro.error("No se pudo contestar una lectura: \(error.localizedDescription, privacy: .private)")
        }
    }
}
