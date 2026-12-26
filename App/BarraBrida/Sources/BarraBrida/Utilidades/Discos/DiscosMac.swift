//
//  DiscosMac.swift — los discos conectados y lo que hay en cada carpeta
//

import AppKit
import Foundation
import GestorModelosCore

struct DiscoMac: Identifiable, Equatable, Sendable {
    let ruta: String
    let nombre: String
    let total: Int64
    let libre: Int64
    let expulsable: Bool
    let deRed: Bool
    var id: String { ruta }
    var ocupado: Double { total > 0 ? min(1, max(0, 1 - Double(libre) / Double(total))) : 0 }
}

@MainActor
protocol DiscosDelMac: AnyObject {
    func leer() async -> [DiscoMac]
    /// `nil` si se expulsó; si no, por qué no.
    func expulsar(_ disco: DiscoMac) async -> String?
    /// Avisa al conectar o quitar uno. Solo mientras alguien mira.
    func vigilar(_ alCambiar: (() -> Void)?)
}

@MainActor
final class DiscosSistema: DiscosDelMac {
    private var observadores: [any NSObjectProtocol] = []
    private var alCambiar: (() -> Void)?

    /// Los tamaños salen de la tabla de montajes. A un disco de red no se le pregunta nada: si no contesta, dejaría esto esperando.
    func leer() async -> [DiscoMac] {
        await enSegundoPlano {
            AccesoMontajes.compartido.entradas().filter { $0.navegable && $0.totalBytes > 0 && ($0.puntoMontaje == "/" || $0.puntoMontaje.hasPrefix("/Volumes/")) }.map { montaje in
                let url = URL(fileURLWithPath: montaje.puntoMontaje, isDirectory: true)
                let datos = montaje.esDeRed ? nil : try? url.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeIsEjectableKey,
                                                                                    .volumeIsRemovableKey, .volumeIsInternalKey])
                // Los discos que no son APFS responden cero.
                let importante = datos?.volumeAvailableCapacityForImportantUsage ?? 0
                return DiscoMac(ruta: montaje.puntoMontaje, nombre: datos?.volumeLocalizedName ?? url.lastPathComponent, total: montaje.totalBytes,
                                libre: importante > 0 ? importante : montaje.libreBytes,
                                expulsable: montaje.puntoMontaje != "/" && (montaje.esDeRed || datos?.volumeIsEjectable == true || datos?.volumeIsRemovable == true || datos?.volumeIsInternal != true),
                                deRed: montaje.esDeRed)
            }
        }
    }

    func expulsar(_ disco: DiscoMac) async -> String? {
        let url = URL(fileURLWithPath: disco.ruta)
        return await enSegundoPlano {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
                // De un disco ocupado, macOS solo da el número.
                return TextosDiscos.t((error as NSError).code == fBsyErr ? "discos.nota.ocupado" : "discos.nota.no-expulsa", disco.nombre)
            }
            return nil
        }
    }

    func vigilar(_ alCambiar: (() -> Void)?) {
        let centro = NSWorkspace.shared.notificationCenter
        observadores.forEach(centro.removeObserver)
        observadores = []
        self.alCambiar = alCambiar
        guard alCambiar != nil else { return }
        for nombre in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.alCambiar?() } })
        }
    }
}

/// Algo de la carpeta que se está mirando.
struct EntradaDisco: Identifiable, Equatable, Sendable {
    let ruta: String
    let carpeta: Bool
    /// `nil` mientras se mide.
    var medida: MedidaEspacio?
    /// macOS la protege y no hay permiso: solo se abre si se pide.
    var protegida = false
    /// Una carpeta que el Finder enseña como un solo archivo.
    var paquete = false
    var id: String { ruta }
    /// Una carpeta, como la llama el Finder: «Biblioteca», no «Library».
    var nombre: String { carpeta ? FileManager.default.displayName(atPath: ruta) : (ruta as NSString).lastPathComponent }
}

/// Qué se puede mirar y mover en un disco.
struct ExploradorDiscos: Sendable {
    let guardas: GuardasEspacio

    private var casa: String { guardas.lugares.casa.path }

    /// Entrar en ellas haría que macOS preguntara por cada una. Sin Acceso total al disco se saltan y se dice.
    var protegidas: Set<String> {
        Set(["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", ".Trash", "Library/Containers", "Library/Group Containers", "Library/Mobile Documents",
             "Library/CloudStorage", "Library/Mail", "Library/Messages", "Library/Safari", "Library/Calendars", "Library/Reminders", "Library/HomeKit", "Library/Suggestions",
             "Library/Biome", "Library/Cookies", "Library/Metadata/CoreSpotlight", "Library/Photos", "Library/Daemon Containers", "Library/IntelligencePlatform",
             "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB", "Library/Application Support/MobileSync",
             "Library/Application Support/com.apple.TCC", "Library/Application Support/Knowledge", "Library/Application Support/com.apple.sharedfilelist",
             "Library/Caches/com.apple.Safari", "Library/Caches/com.apple.HomeKit", "Library/Caches/CloudKit"].map { casa + "/" + $0 })
    }

    /// Lo que hay en una carpeta, sin medir. `nil` si no se puede leer.
    func contenido(_ carpeta: String, conTodo: Bool) -> [EntradaDisco]? {
        guard let nombres = try? FileManager.default.contentsOfDirectory(atPath: carpeta) else { return nil }
        let protegidas = conTodo ? [] : protegidas, base = carpeta == "/" ? "" : carpeta, disco = IdentidadArchivo(carpeta)?.disco
        return nombres.compactMap { nombre in
            let ruta = base + "/" + nombre
            // Otro disco montado dentro tiene su propia fila.
            guard let identidad = IdentidadArchivo(ruta), !identidad.esEnlace, identidad.disco == disco else { return nil }
            return EntradaDisco(ruta: ruta, carpeta: identidad.esCarpeta, protegida: protegidas.contains(ruta), paquete: identidad.esCarpeta && Self.esPaquete(ruta))
        }
    }

    /// Una app o un paquete se enseñan enteros, como en el Finder.
    static func seAbre(_ entrada: EntradaDisco) -> Bool {
        entrada.carpeta && !entrada.paquete && !conNombreDePaquete((entrada.ruta as NSString).lastPathComponent)
    }

    private static let paquetes = MedidorEspacio.bibliotecas.union(["app", "bundle", "framework", "pkg", "mpkg", "xcarchive", "sparsebundle", "logicx", "band", "rtfd", "pages", "numbers", "key",
                                                                    "vmwarevm", "pvm", "utm", "scriv", "dtbase2"])
    /// Los de siempre, aunque la app que los abre no esté en este Mac.
    private static func conNombreDePaquete(_ nombre: String) -> Bool { paquetes.contains((nombre as NSString).pathExtension.lowercased()) }
    private static func esPaquete(_ ruta: String) -> Bool { (try? URL(fileURLWithPath: ruta).resourceValues(forKeys: [.isPackageKey]).isPackage) == true }

    /// Dentro de dónde se puede mover algo a la Papelera: la carpeta personal y los discos externos. Los de red, no: son carpetas
    /// compartidas, y no se puede saber quién más las usa.
    static func ambito(casa: String, discos: [DiscoMac]) -> [String] { [casa] + discos.filter { !$0.deRed && $0.ruta.hasPrefix("/Volumes/") }.map(\.ruta) }

    /// Lo que se borra a mano es lo que la persona guarda. Lo de las apps va por «Limpieza» y «Desinstalar», que saben de quién es.
    func veto(_ ruta: String, ambito: [String]) -> VetoEspacio? {
        if let veto = guardas.veto(ruta, ambito: ambito) { return veto }
        if ["app", "photoslibrary", "musiclibrary", "tvlibrary"].contains((ruta as NSString).pathExtension.lowercased()) { return .fuera }
        // Una pieza suelta de un documento o de una biblioteca la deja rota.
        if (ruta as NSString).deletingLastPathComponent.split(separator: "/").contains(where: { Self.conNombreDePaquete(String($0)) }) { return .fuera }
        guard estaDentro(ruta, de: casa) else {
            return (ruta as NSString).lastPathComponent.hasPrefix(".") || ruta.contains(".backupdb") ? .fuera : nil
        }
        let partes = ruta.dropFirst(casa.count + 1).split(separator: "/").map(String.init)
        let fijas: Set = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", "Library"]
        guard let primera = partes.first, !primera.hasPrefix("."), primera != "Library" else { return .fuera }
        return partes.count == 1 && fijas.contains(primera) ? .fuera : nil
    }
}
