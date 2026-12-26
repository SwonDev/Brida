import Foundation
import Synchronization
@testable import BarraBrida

/// Una carpeta personal de mentira. Nada de estas pruebas mira ni toca la de verdad.
final class CasaDePrueba {
    private let carpeta = CarpetaDePrueba()
    let casa: String
    let apps: String
    let papelera: PapeleraFalsa

    init() {
        try! FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        let raiz = LugaresMac.real(carpeta.url.path)!
        casa = raiz + "/casa"
        apps = raiz + "/Aplicaciones"
        papelera = PapeleraFalsa(raiz + "/papelera")
        for ruta in [casa + "/Library", apps, raiz + "/papelera"] { try! FileManager.default.createDirectory(atPath: ruta, withIntermediateDirectories: true) }
    }

    var lugares: LugaresMac {
        LugaresMac(casa: URL(fileURLWithPath: casa), apps: [URL(fileURLWithPath: apps)], deBrida: [casa + "/Brida", casa + "/Library/Caches/modelos"])
    }
    var guardas: GuardasEspacio { GuardasEspacio(lugares: lugares) }

    /// Un archivo con ese peso; con `dias`, él y sus carpetas llevan ese tiempo sin tocarse.
    @discardableResult
    func archivo(_ relativa: String, kb: Int = 2048, dias: Double = 0) -> String {
        let ruta = relativa.hasPrefix("/") ? relativa : casa + "/" + relativa
        try! FileManager.default.createDirectory(atPath: (ruta as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(repeating: 7, count: kb * 1024).write(to: URL(fileURLWithPath: ruta))
        if dias > 0 { envejecer(ruta, dias) }
        return ruta
    }

    func envejecer(_ ruta: String, _ dias: Double) {
        var actual = ruta
        while actual.count > casa.count + "/Library".count {
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -dias * 86_400)], ofItemAtPath: actual)
            actual = (actual as NSString).deletingLastPathComponent
        }
    }

    @discardableResult
    func app(_ nombre: String, _ id: String, extensiones: [String] = []) -> String {
        let ruta = "\(apps)/\(nombre).app"
        func ficha(_ donde: String, _ id: String) {
            try! FileManager.default.createDirectory(atPath: donde + "/Contents", withIntermediateDirectories: true)
            let datos = try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleShortVersionString": "2.1"], format: .xml, options: 0)
            try! datos.write(to: URL(fileURLWithPath: donde + "/Contents/Info.plist"))
        }
        ficha(ruta, id)
        for (indice, suya) in extensiones.enumerated() { ficha("\(ruta)/Contents/PlugIns/\(indice).appex", suya) }
        archivo(ruta + "/Contents/MacOS/programa", kb: 3000)
        return ruta
    }

    func plist(_ relativa: String, _ datos: [String: Any]) -> String {
        let ruta = archivo(relativa, kb: 0)
        try! PropertyListSerialization.data(fromPropertyList: datos, format: .xml, options: 0).write(to: URL(fileURLWithPath: ruta))
        return ruta
    }

    func hay(_ relativa: String) -> Bool { FileManager.default.fileExists(atPath: relativa.hasPrefix("/") ? relativa : casa + "/" + relativa) }
}

/// Lo de Brida, contando las veces que se lee. `nil` como cuando no se entiende.
final class LugaresDePrueba: Sendable {
    private let estado: Mutex<(lugares: LugaresMac?, veces: Int)>
    init(_ lugares: LugaresMac) { estado = Mutex((lugares, 0)) }
    var veces: Int { estado.withLock(\.veces) }
    func perder() { estado.withLock { $0.lugares = nil } }
    func leer() -> LugaresMac? { estado.withLock { $0.veces += 1; return $0.lugares } }
}

final class PapeleraFalsa: PapeleraMac {
    let ruta: String
    private let estado = Mutex((movidas: [String](), rechaza: Set<String>()))
    init(_ ruta: String) { self.ruta = ruta }

    var movidas: [String] { estado.withLock(\.movidas) }
    func rechazar(_ ruta: String) { estado.withLock { _ = $0.rechaza.insert(ruta) } }

    func mover(_ origen: String) throws {
        try estado.withLock {
            if $0.rechaza.contains(origen) { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(atPath: origen, toPath: "\(ruta)/\($0.movidas.count)-\((origen as NSString).lastPathComponent)")
            $0.movidas.append(origen)
        }
    }
}

final class AbiertosFalsos: LectorAbiertos {
    private let estado = Mutex<UsoDelMac?>(UsoDelMac())
    func poner(_ rutas: [String]?, programas: Set<String> = []) { estado.withLock { $0 = rutas.map { UsoDelMac(rutas: RutasAbiertas($0), programas: programas) } } }
    func leer() async -> UsoDelMac? { estado.withLock { $0 } }
}

@MainActor
final class AppsDePrueba: AppsDelMac {
    var marcha: [String] = []
    var cerradas: [String] = []
    let copias: @Sendable (String) -> [String]
    /// `conocidas`: las que macOS conoce en otro sitio.
    init(conocidas: Set<String> = []) { copias = { conocidas.contains($0) ? ["/otro/sitio/\($0).app"] : [] } }
    func enMarcha() -> [(id: String, ruta: String?)] { marcha.map { ($0, nil) } }
    func cerrar(_ id: String) { cerradas.append(id) }
}
