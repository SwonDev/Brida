//
//  DrenajeBuzonX.swift — recoge lo enviado desde el menú Compartir y lo guarda con lo demás de X
//
//  Se recoge al arrancar y cada vez que la app se activa, esté abierta o no la sección X. Es el
//  único punto que vacía el buzón: la sección observa el resultado y recarga su lista.
//

import AppKit
import GestorModelosCore
import Observation
import OSLog

@MainActor
@Observable
final class DrenajeBuzonX {
    static let compartido = DrenajeBuzonX()

    /// Aumenta con cada pasada que guarda algo.
    private(set) var pasadasConGuardados = 0
    /// Por qué no se guardó lo de la última pasada; se retira cuando una pasada va bien.
    private var fallo: String?
    /// Envíos ilegibles apartados desde que el usuario cerró el aviso.
    private var apartados = 0
    /// La última pasada no pudo mirar todo el buzón, así que no se sabe qué queda dentro.
    private var ilegible = false

    /// Se avisa después de cada pasada que guarda algo.
    @ObservationIgnored var alGuardar: (() -> Void)?
    @ObservationIgnored private let almacen: AlmacenColeccionesX
    @ObservationIgnored private let buzon: () -> URL?
    @ObservationIgnored private var enCurso: Task<Void, Never>?
    private nonisolated static let registro = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "brida", category: "compartir")

    init(almacen: AlmacenColeccionesX = AlmacenColeccionesX(archivo: ModeloX.archivoPorOmision),
         buzon: @escaping () -> URL? = DrenajeBuzonX.buzonPorOmision) {
        self.almacen = almacen
        self.buzon = buzon
    }

    var aviso: String? {
        var frases: [String] = []
        if apartados > 0 {
            frases.append(TextosBrida.texto("x.buzon.apartados", respaldo: "No se pudieron leer: %@.",
                                            causa: FormatoNumeros.entero(apartados)))
        }
        if ilegible {
            frases.append(TextosBrida.texto("x.buzon.ilegible", respaldo: "Brida no puede abrir la carpeta de lo compartido."))
        }
        if let fallo { frases.append(fallo) }
        return frases.isEmpty ? nil : frases.joined(separator: " ")
    }

    var tituloAviso: String {
        ilegible
            ? TextosBrida.texto("x.buzon.titulo-ilegible", respaldo: "No se puede leer lo compartido")
            : TextosBrida.texto("x.buzon.titulo", respaldo: "Hay publicaciones compartidas sin guardar")
    }

    func descartarAviso() {
        fallo = nil
        ilegible = false
        apartados = 0
    }

    /// El buzón de esta app, o `nil` en pruebas, ranuras y renders, que no miran el contenedor
    /// real. Tampoco se abre un contenedor que la extensión aún no ha creado: sin equipo de firma,
    /// macOS pediría permiso para mirar una carpeta en la que no hay nada.
    nonisolated static func buzonPorOmision() -> URL? {
        buzon(aislada: AlmacenBrida.esAislada(), contenedor: BuzonCompartirX.contenedorFirmado)
    }

    nonisolated static func buzon(aislada: Bool, contenedor: () -> URL?) -> URL? {
        guard !aislada, let contenedor = contenedor(), !BuzonCompartirX.falta(contenedor) else { return nil }
        return BuzonCompartirX.directorio(en: contenedor)
    }

    func engancharAlCicloDeVida(centro: NotificationCenter = .default) {
        centro.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.solicitar() }
        }
        solicitar()
    }

    private func solicitar() {
        Task { await drenar() }
    }

    /// Una pasada. Si ya hay otra en marcha, espera a que termine: el arranque y la primera
    /// activación llegan casi a la vez.
    func drenar() async {
        if let enCurso { return await enCurso.value }
        guard let buzon = buzon() else { return }
        let tarea = Task {
            let pasada = await Self.recoger(de: buzon, en: almacen)
            apartados += pasada.apartados
            fallo = pasada.fallo
            ilegible = pasada.ilegible
            if pasada.guardados > 0 {
                pasadasConGuardados += 1
                alGuardar?()
            }
        }
        enCurso = tarea
        await tarea.value
        enCurso = nil
    }

    private struct Pasada: Sendable {
        var guardados = 0
        var apartados = 0
        var fallo: String?
        var ilegible = false
    }

    /// Cada envío se borra solo después de guardarlo. Uno ilegible se aparta y no frena al resto.
    @concurrent
    private nonisolated static func recoger(de buzon: URL, en almacen: AlmacenColeccionesX) async -> Pasada {
        var pasada = Pasada()
        var archivos: [URL] = []
        var pendientes = 0
        do {
            pendientes += try BuzonCompartirX.recuperarInterrumpidos(en: buzon)
        } catch {
            registro.error("No se pudo recuperar lo reclamado: \(error.localizedDescription, privacy: .private)")
            pasada.ilegible = true
        }
        do {
            archivos = try BuzonCompartirX.elementos(en: buzon)
        } catch {
            registro.error("El buzón de compartir no se pudo recorrer: \(error.localizedDescription, privacy: .private)")
            pasada.ilegible = true
        }
        var reclamados: [(archivo: URL, captura: CapturaX)] = []
        for archivo in archivos {
            let reclamado: URL
            do {
                guard let propio = try BuzonCompartirX.reclamar(archivo, en: buzon) else { continue }
                reclamado = propio
            } catch {
                registro.error("No se pudo reclamar un envío: \(error.localizedDescription, privacy: .private)")
                pendientes += 1
                continue
            }
            do {
                guard let captura = CapturaX(compartida: try BuzonCompartirX.leer(reclamado)) else {
                    throw BuzonCompartirX.Fallo.elementoCorrupto
                }
                reclamados.append((reclamado, captura))
            } catch {
                do {
                    try BuzonCompartirX.apartar(reclamado, en: buzon)
                    pasada.apartados += 1
                } catch {
                    registro.error("No se pudo apartar un envío ilegible: \(error.localizedDescription, privacy: .private)")
                    pendientes += 1
                }
            }
        }
        do {
            try await almacen.fusionarCapturas(reclamados.map(\.captura), origen: .hojaCompartir)
            pasada.guardados = reclamados.count
            for (archivo, _) in reclamados { borrarGuardado(archivo) }
        } catch {
            pasada.fallo = await ModeloX.causa(de: error)
            pendientes += reclamados.count
        }
        if pendientes > 0 {
            let aviso = TextosBrida.texto("x.buzon.pendientes", respaldo: "Siguen pendientes: %@.",
                                          causa: FormatoNumeros.entero(pendientes))
            pasada.fallo = [pasada.fallo, aviso].compactMap(\.self).joined(separator: " ")
        }
        return pasada
    }

    /// Si no se puede borrar, la próxima pasada lo recupera y el almacén reconoce que ya lo tiene.
    private nonisolated static func borrarGuardado(_ archivo: URL) {
        do {
            try BuzonCompartirX.borrar(archivo)
        } catch {
            registro.error("No se pudo borrar un envío ya guardado: \(error.localizedDescription, privacy: .private)")
        }
    }
}
