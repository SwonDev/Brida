//
//  AlmacenActualizacionBrida+Sola.swift — Brida se actualiza sin que nadie se lo pida
//
//  Cada paso repite las mismas órdenes que los botones del panel y añade cuándo se pueden dar: se
//  descarga si no gasta una conexión, una batería o un disco justos, y se instala si no corta nada. Lo
//  que impide seguir se enseña en Ajustes (`espera`) y se vuelve a mirar un minuto después.
//

import AppKit
import Foundation
import GestorModelosCore
import IOKit.ps

/// Instalar ha dejado de ser posible mientras se comprobaba la copia: no se ha cambiado nada.
nonisolated struct ActualizacionEnEspera: Error {
    let motivo: MotivoEsperaActualizacion
}

/// Lo que la actualización necesita saber y hacer fuera de sus archivos. Las pruebas ponen el suyo.
@MainActor
struct ColaboradoresActualizacion {
    /// Segundos sin usar Brida que hacen falta para que se reinicie sola.
    var reposo: TimeInterval = OcupacionBrida.reposo
    /// Lo que la versión nueva lleva abierta cuando se da por buena.
    var estreno: Duration = OcupacionBrida.estreno
    /// Por dónde avisa macOS de que Brida se cierra.
    var avisos: NotificationCenter = .default
    /// Por qué no se puede cerrar la app ahora. Recibe los segundos de reposo que se exigen, o `nil`.
    var ocupacion: @MainActor @Sendable (TimeInterval?) -> MotivoEsperaActualizacion?
    var otraAbierta: @MainActor @Sendable () -> Bool
    var pedirTurno: @MainActor () async -> TurnoActualizacion.Resultado
    /// Por qué no se descarga ahora un paquete de esos bytes.
    var descarga: @MainActor (Int?) -> MotivoEsperaActualizacion?
    /// Cierra esta versión y abre la nueva; recibe dónde está la que se cierra.
    var relevar: @MainActor (URL) throws -> Void
    var permisos: @MainActor () async -> [PermisoBrida]
    var anotar: @MainActor (RegistroActualizacionBrida.Ultima) async -> Bool

    static func reales(destino: URL) -> ColaboradoresActualizacion {
        let orden = TurnoActualizacion.orden(en: destino)
        return ColaboradoresActualizacion(
            reposo: PruebaActualizacionBrida.actual?.reposo ?? OcupacionBrida.reposo,
            estreno: PruebaActualizacionBrida.actual?.estreno ?? OcupacionBrida.estreno,
            ocupacion: { OcupacionBrida.compartida.motivo(reposo: $0) },
            otraAbierta: { InstanciasBrida.hayOtra(en: destino) },
            pedirTurno: {
                if await SesionesTerminal.algunaAMedias() { return .ocupado(.trabajo) }
                return await TurnoActualizacion.pedir(orden: orden)
            },
            descarga: { CondicionesDescarga.motivo(bytes: $0, volumenes: [destino, RegistroActualizacionBrida.raizDelMac()]) },
            relevar: { anterior in
                try RelevoBrida.lanzar(.abrir(cerrandose: getpid(), activa: NSApp.isActive), con: anterior, destino: destino)
                NSApp.terminate(nil)
            },
            permisos: {
                var concedidos: [PermisoBrida] = []
                for permiso in PermisoBrida.allCases where await ServicioPermisosSistema().estado(permiso) == .concedido {
                    concedidos.append(permiso)
                }
                return concedidos
            },
            anotar: { await TurnoActualizacion.anotar($0, orden: orden) })
    }
}

extension AlmacenActualizacionBrida {
    /// Da el paso siguiente, si toca y nada lo impide.
    func avanzarSola() async {
        guard automatica, !enCaptura, !cambioEnCurso, !ModoSeguro.activoGlobal,
              !PreparacionDesinstalacion.vigente(app: destino) else { return }
        if case .disponible(let release) = fase, Date() >= siguienteIntento {
            // Donde no se puede instalar, `preparar` lo explica: el sitio del disco da igual.
            espera = Self.sePuedeSustituir(destino) ? colaboradores.descarga(release.recursoInstalable?.tamano) : nil
            if espera == nil { await preparar(enSegundoPlano: true) }
        }
        if case .preparada(let preparacion) = fase, sigueAutomatica {
            await calcularPermisosPorPerder(preparacion)
            if !permisosPorPerder.isEmpty, !registro.avisoCumplido(de: preparacion.release.etiqueta) {
                espera = .permisos
            } else {
                await promover(sola: true)
            }
        }
    }

    // MARK: Permisos

    private func calcularPermisosPorPerder(_ preparacion: PreparacionBrida) async {
        let destino = self.destino, ruta = preparacion.ruta
        let firmaDelProyecto = preparacion.verificaciones.contains(.firmaPropia)
        let continuidad = await Task.detached {
            PromotorVersionBrida.continuidad(de: destino, en: ruta, firmaDelProyecto: firmaDelProyecto)
        }.value
        permisosPorPerder = continuidad == .cambia
            ? registro.permisos.compactMap(PermisoBrida.init).filter { $0 != .avisos } : []
    }

    /// La persona ha visto en la ventana qué permisos se perderán.
    func avisoDePermisosALaVista() {
        guard case .preparada(let preparacion) = fase else { return }
        bitacora.intentar("anotar el aviso de permisos") { try registro.avisar(de: preparacion.release.etiqueta) }
    }

    func aceptarPerderPermisos() async {
        guard case .preparada(let preparacion) = fase else { return }
        bitacora.intentar("aceptar el aviso de permisos") { try registro.aceptarAviso(de: preparacion.release.etiqueta) }
        await avanzarSola()
    }

    /// Borra lo que macOS guarda de la versión anterior, que ya no vale, y vuelve a pedir cada permiso.
    func renovarPermisos(servicio: any ServicioPermisosBrida = ServicioPermisosSistema()) async {
        for permiso in permisosPerdidos {
            if let nombre = permiso.servicioTCC, let identificador = Bundle.main.bundleIdentifier {
                await Task.detached {
                    _ = bitacora.intentar("olvidar un permiso de la versión anterior") {
                        try EjecutorProcesoBrida.ejecutar("/usr/bin/tccutil", argumentos: ["reset", nombre, identificador])
                    }
                }.value
            }
            _ = await servicio.pedir(permiso)
        }
        await releerPermisos()
    }

    /// Al volver a la ventana: la persona puede haberlos dado en Ajustes del Sistema.
    func releerPermisos() async {
        guard !permisosPerdidos.isEmpty else { return }
        let concedidos = await colaboradores.permisos()
        permisosPerdidos.removeAll { concedidos.contains($0) }
        if permisosPerdidos.isEmpty { recordar(concedidos) }
    }

    // MARK: Contarlo

    /// La versión nueva funciona. Quien la instaló ya lo dejó escrito, salvo que un corte se lo impidiera.
    func estrenada(desde: String) throws {
        if registro.ultima?.version != versionInstalada || registro.ultima?.desenlace != .instalada {
            try registro.anotarInstalada(versionInstalada, desde: desde)
        }
    }

    /// Lo que pasó con la última versión, para la línea de la ventana y para Actividad. A Actividad no va hasta que acaba el
    /// estreno: todavía puede volver la anterior.
    func contarLoUltimo(estrenandose: Bool = false) async {
        let concedidos = await colaboradores.permisos()
        if let ultima = registro.ultima, !ultima.vista {
            self.ultima = ultima
            if ultima.desenlace == .instalada {
                permisosPerdidos = registro.permisos.compactMap(PermisoBrida.init).filter { !concedidos.contains($0) }
            }
        }
        if permisosPerdidos.isEmpty { recordar(concedidos) }
        if !estrenandose, let ultima = registro.ultima, !ultima.anotada, await colaboradores.anotar(ultima) {
            bitacora.intentar("marcar lo anotado en Actividad") { try registro.marcarAnotada() }
        }
    }

    func cerrarLoUltimo() {
        ultima = nil
        permisosPerdidos = []
        bitacora.intentar("cerrar la línea") { try registro.marcarVista() }
    }

    private func recordar(_ concedidos: [PermisoBrida]) {
        bitacora.intentar("recordar los permisos") { try registro.recordar(permisos: concedidos.map(\.rawValue)) }
    }

    /// Cerrar Brida antes de que acabe el estreno también demuestra que se abrió.
    func confirmarAlCerrar() {
        let promotor = self.promotor, destino = self.destino, version = versionInstalada
        colaboradores.avisos.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            bitacora.intentar("dar por buena la versión al cerrar") { try promotor.darPorBuena(destino: destino, version: version) }
        }
    }
}

extension PermisoBrida {
    /// Cómo lo llama `tccutil`; `nil` si macOS no lo ata a la firma de la app.
    var servicioTCC: String? {
        switch self {
        case .microfono: "Microphone"
        case .accesibilidad: "Accessibility"
        case .grabacion: "ScreenCapture"
        case .avisos: nil
        }
    }
}

/// Cuándo descargar sin que nadie lo pida. La conexión con datos reducidos la evita la propia petición.
nonisolated enum CondicionesDescarga {
    static let bateriaMinima = 40
    /// Lo que ocupan a la vez el paquete, lo extraído y la copia junto a la app, por cada byte del paquete.
    static let vecesPaquete = 6
    static let margen = 1 << 30

    static func motivo(bytes: Int?, volumenes: [URL], bajoConsumo: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
                       bateria: Int? = nivelSinCorriente()) -> MotivoEsperaActualizacion? {
        if bajoConsumo || (bateria ?? 100) < bateriaMinima { return .bateria }
        let falta = (bytes ?? 0) * vecesPaquete + margen
        return volumenes.contains { (libre(en: $0) ?? .max) < falta } ? .disco : nil
    }

    /// Porcentaje de batería cuando el Mac no está enchufado; `nil` si lo está o si no tiene.
    static func nivelSinCorriente() -> Int? {
        guard let datos = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let fuentes = IOPSCopyPowerSourcesList(datos)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for fuente in fuentes {
            guard let ficha = IOPSGetPowerSourceDescription(datos, fuente)?.takeUnretainedValue() as? [String: Any],
                  ficha[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  ficha[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue else { continue }
            return ficha[kIOPSCurrentCapacityKey] as? Int
        }
        return nil
    }

    static func libre(en ruta: URL) -> Int? {
        var existente = ruta
        while !FileManager.default.fileExists(atPath: existente.path), existente.path != "/" { existente.deleteLastPathComponent() }
        let claves: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let valores = bitacora.intentar("medir el disco", { try existente.resourceValues(forKeys: claves) }) else {
            return nil
        }
        // Fuera del disco de arranque, lo que macOS podría liberar vale cero.
        return max(Int(valores.volumeAvailableCapacityForImportantUsage ?? 0), valores.volumeAvailableCapacity ?? 0)
    }
}

/// Otros procesos con el mismo ejecutable: la ventana de otra cuenta o una orden que aún no ha terminado.
nonisolated enum InstanciasBrida {
    static func hayOtra(en app: URL) -> Bool {
        // El kernel da la ruta sin enlaces, y `resolvingSymlinksInPath` deja fuera los del sistema.
        let archivo = app.appendingPathComponent("Contents/MacOS/Brida")
        let real = bitacora.intentar("resolver la ruta de la app") { try archivo.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath }
        guard let ejecutable = real ?? nil else { return true }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let cuantos = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard cuantos > 0 else { return true }
        var ruta = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return pids.prefix(Int(cuantos)).contains { pid in
            guard pid != getpid(), pid > 0, proc_pidpath(pid, &ruta, UInt32(ruta.count)) > 0 else { return false }
            return String(decoding: ruta.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) == ejecutable
        }
    }
}
