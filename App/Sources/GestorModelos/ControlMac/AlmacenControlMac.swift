//
//  AlmacenControlMac.swift — la sesión en la que el Asistente maneja otra app: enseñarla y pararla
//
//  La sesión la abre el Asistente por su catálogo, en otro proceso. La app se entera por el archivo que deja el
//  supervisor, vigilado sin temporizador, y por el final de ese proceso. Todo lo demás se lo pregunta al backend.
//

import Darwin
import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenControlMac {
    static let compartido = AlmacenControlMac()
    /// Los que macOS exige para mirar una ventana ajena y actuar en ella.
    static let permisosNecesarios: [PermisoBrida] = [.accesibilidad, .grabacion]

    enum Operacion: Equatable { case consultando, instalando, parando }

    private(set) var sesion: SesionControlMac?
    private(set) var situacion: EstadoControlMac.Situacion?
    private(set) var permisos: [PermisoBrida: EstadoPermisoBrida] = [:]
    private(set) var operacion: Operacion?
    private(set) var error: String?

    private let cliente: any ClienteControlMac
    private let servicioPermisos: any ServicioPermisosBrida
    @ObservationIgnored @RutaDeBrida private var carpeta: URL
    private let reintento: Duration
    /// La carpeta que se está mirando: tras un cambio de disco, la de antes sigue ahí pero ya no se escribe en ella.
    @ObservationIgnored private var vigilada: RutaDeBrida?
    @ObservationIgnored private var cambiosDeDisco: (any NSObjectProtocol)?
    @ObservationIgnored private var vigilante: (any DispatchSourceFileSystemObject)?
    @ObservationIgnored private var final: (supervisor: ArchivoSesionControlMac.Supervisor, fuente: any DispatchSourceProcess)?

    init(cliente: any ClienteControlMac = BackendCliente(),
         permisos: any ServicioPermisosBrida = ServicioPermisosSistema(),
         carpeta: URL = RaizEstadoBrida.delProceso, reintento: Duration = .seconds(5)) {
        self.cliente = cliente
        self.servicioPermisos = permisos
        _carpeta = RutaDeBrida(carpeta)
        self.reintento = reintento
        // El Asistente está manejando otra app para la persona.
        OcupacionBrida.compartida.registrar(self) { $0.sesion == nil ? nil : .respuesta }
    }

    // MARK: - Vigilar la sesión

    /// Empieza a mirar la carpeta de estado. Repetirlo no hace nada. Si aún no se puede abrir, o deja de estar
    /// (se desmonta su disco, se mueve), lo intenta de nuevo hasta que esté.
    func vigilar() {
        seguirCambiosDeDisco()
        guard vigilante == nil else { return }
        let carpeta = carpeta
        do {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        } catch {
            return vigilarMasTarde()
        }
        let descriptor = open(carpeta.path, O_EVTONLY)
        guard descriptor >= 0 else { return vigilarMasTarde() }
        let fuente = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        fuente.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.atenderCambio() } }
        fuente.setCancelHandler { close(descriptor) }
        fuente.activate()
        vigilante = fuente
        vigilada = RutaDeBrida(carpeta)
        atenderSesion()
    }

    private func seguirCambiosDeDisco() {
        guard cambiosDeDisco == nil else { return }
        cambiosDeDisco = NotificationCenter.default.addObserver(
            forName: .almacenamientoConfigActualizada, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.vigilada?.seHaMudado == true else { return }
                self.vigilante?.cancel()
                self.vigilante = nil
                self.vigilar()
            }
        }
    }

    private func vigilarMasTarde() {
        Task { [weak self, reintento] in
            do { try await Task.sleep(for: reintento) } catch { return }
            self?.vigilar()
        }
    }

    private func atenderCambio() {
        if let vigilante, !vigilante.data.isDisjoint(with: [.delete, .rename, .revoke]) {
            vigilante.cancel()
            self.vigilante = nil
            vigilar()
        } else {
            atenderSesion()
        }
    }

    /// Si el supervisor murió sin poder limpiar, el backend retira lo que quede.
    private func atenderSesion() {
        if !leerSesion() { Task { await revisar() } }
    }

    /// El archivo del supervisor es la única verdad sobre si hay sesión. `false` si quedó sin dueño.
    @discardableResult
    private func leerSesion() -> Bool {
        let archivo = ArchivoSesionControlMac.leer(de: carpeta)
        let atendida = archivo.map { seguir($0.supervisor) } ?? true
        sesion = atendida ? archivo?.sesion : nil
        return atendida
    }

    /// Avisa cuando termine el supervisor. Devuelve `false` si ya no existe.
    private func seguir(_ supervisor: ArchivoSesionControlMac.Supervisor) -> Bool {
        guard supervisor.sigueVivo else { return false }
        guard final?.supervisor != supervisor else { return true }
        final?.fuente.cancel()
        let fuente = DispatchSource.makeProcessSource(identifier: supervisor.pid, eventMask: .exit, queue: .main)
        fuente.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.final?.supervisor == supervisor else { return }
                self.final?.fuente.cancel()
                self.final = nil
                self.atenderSesion()
            }
        }
        fuente.activate()
        final = (supervisor, fuente)
        return true
    }

    // MARK: - Órdenes de la persona

    /// Termina la sesión. Si el backend no responde, se lo pide directamente a su supervisor, que limpia igual.
    func parar() async {
        leerSesion()
        guard sesion != nil, operacion != .parando else { return }
        operacion = .parando
        defer { operacion = nil }
        error = nil
        do {
            try await cliente.cerrarControlMac()
        } catch {
            if let supervisor = final?.supervisor, supervisor.sigueVivo { kill(supervisor.pid, SIGTERM) }
            self.error = ErrorLegible.causa(error)
        }
        leerSesion()
    }

    /// Lo que falta para que el Asistente pueda manejar otras apps.
    func revisar() async {
        await pedir(.consultando) { try await self.cliente.estadoControlMac() }
    }

    func instalar() async {
        await pedir(.instalando) { try await self.cliente.instalarControlMac() }
    }

    private func pedir(_ nueva: Operacion, _ orden: () async throws -> EstadoControlMac) async {
        guard operacion == nil else { return }
        operacion = nueva
        defer { operacion = nil }
        error = nil
        await leerPermisos()
        do {
            let respuesta = try await orden()
            situacion = respuesta.estado ?? situacion
            error = respuesta.error?.mensaje
            leerSesion()
        } catch {
            self.error = ErrorLegible.causa(error)
        }
    }

    private func leerPermisos() async {
        for permiso in Self.permisosNecesarios { permisos[permiso] = await servicioPermisos.estado(permiso) }
    }

    /// Solo desde el botón de la persona: macOS abre su propio aviso.
    func pedirPermiso(_ permiso: PermisoBrida) async {
        permisos[permiso] = await servicioPermisos.pedir(permiso)
    }
}
