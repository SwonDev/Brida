//
//  VigilanteArchivos.swift — enterarse de lo que escribe el gestor, sin sondear
//
//  Escucha carpetas y archivos y agrupa sus cambios en un solo aviso. Lo usan la barra y la app. El
//  gestor reemplaza sus archivos en vez de reescribirlos, así que quien vigila es la carpeta: un
//  descriptor abierto sobre el archivo se quedaría mirando el anterior.
//

import Foundation

public final class VigilanteArchivos: @unchecked Sendable {
    private let carpetasYArchivos: [URL]
    private let soloSiCambian: [URL]
    private let espera: Duration
    private let alCambiar: @Sendable () -> Void
    private var fuentes: [DispatchSourceFileSystemObject] = []
    private var tarea: Task<Void, Never>?
    private var firmas: [Date?] = []

    /// Con `soloSiCambian`, un cambio en las carpetas solo avisa si se ha escrito alguno de esos archivos:
    /// en la carpeta del estado escriben muchos, también quien lee el estado de los modelos.
    public init(_ carpetasYArchivos: [URL], soloSiCambian: [URL] = [], espera: Duration = .milliseconds(600),
                alCambiar: @escaping @Sendable () -> Void) {
        self.carpetasYArchivos = carpetasYArchivos
        self.soloSiCambian = soloSiCambian
        self.espera = espera
        self.alCambiar = alCambiar
    }

    public func arrancar() {
        firmas = leerFirmas()
        carpetasYArchivos.forEach(observar)
    }

    public func apagar() {
        tarea?.cancel()
        tarea = nil
        for fuente in fuentes { fuente.cancel() }
        fuentes.removeAll()
    }

    private func observar(_ url: URL) {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let fuente = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        // El evento llega en una cola global. El estado del vigilante (la
        // tarea de rebote, las firmas y las fuentes) se toca siempre en el hilo principal.
        fuente.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.atender() }
        }
        fuente.setCancelHandler { close(descriptor) }
        fuente.resume()
        fuentes.append(fuente)
    }

    private func atender() {
        if !soloSiCambian.isEmpty {
            let ahora = leerFirmas()
            guard ahora != firmas else { return }
            firmas = ahora
        }
        tarea?.cancel()
        let (espera, alCambiar) = (espera, alCambiar)
        tarea = Task {
            do { try await Task.sleep(for: espera) } catch { return }
            alCambiar()
        }
    }

    private func leerFirmas() -> [Date?] {
        soloSiCambian.map { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
    }
}
