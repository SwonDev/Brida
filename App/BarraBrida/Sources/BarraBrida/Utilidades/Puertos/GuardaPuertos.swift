//
//  GuardaPuertos.swift — qué puertos y procesos no se tocan nunca
//
//  Se decide por programa, no por puerto: si uno de sus puertos es de Brida, lo son todos, y también los de los programas
//  que haya arrancado él. Lo del sistema, lo de otro usuario y lo que no se puede identificar tampoco se toca.
//

import Foundation

enum ClaseEscucha: Equatable, Sendable {
    case privado
    case deBrida
    case delSistema
    /// macOS no dice qué programa es.
    case sinIdentificar
    /// No se ha podido leer qué carpetas son de Brida: podría ser suyo.
    case sinComprobar
}

struct ProtegidosBrida: Equatable, Sendable {
    var fijos: Set<Int>
    var rango: ClosedRange<Int>
    var servicios: Set<Int>

    static let fijosDeBrida: Set<Int> = {
        // Embeddings y el motor de Magnitude.
        var puertos: Set<Int> = [8737, 10_100]
        puertos.formUnion(8740...8759)
        puertos.formUnion(8790...8801)
        puertos.formUnion(8920...8949)
        return puertos
    }()
    static let rangoDeBrida = 8810...8889
    /// Varios motores escuchan además tantos puertos más arriba que el de su modelo.
    static let saltoDelMotor = 20_000

    init(fijos: Set<Int> = ProtegidosBrida.fijosDeBrida, rango: ClosedRange<Int> = ProtegidosBrida.rangoDeBrida,
         servicios: Set<Int> = []) {
        self.fijos = fijos
        self.rango = rango
        self.servicios = servicios
    }

    func contiene(_ puerto: Int) -> Bool {
        [puerto, puerto - Self.saltoDelMotor].contains { servicios.contains($0) || rango.contains($0) } || fijos.contains(puerto)
    }

    /// La carpeta de configuración de Brida: `~/.config/modelos-locales`.
    static func carpetaPorDefecto() -> URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".config/modelos-locales", isDirectory: true)
    }

    static func leer(carpeta: URL = ProtegidosBrida.carpetaPorDefecto()) -> ProtegidosBrida {
        var rango = rangoDeBrida
        if let datos = try? Data(contentsOf: carpeta.appendingPathComponent("gestor.json")),
           let leido = Self.rango(deGestor: datos) { rango = leido }
        var servicios = Set<Int>()
        if let datos = try? Data(contentsOf: carpeta.appendingPathComponent("servicios.json")) {
            servicios.formUnion(Self.servicios(deServicios: datos))
        }
        if let datos = try? Data(contentsOf: carpeta.appendingPathComponent("instancias.json")) {
            servicios.formUnion(Self.instancias(deInstancias: datos))
        }
        return ProtegidosBrida(rango: rango, servicios: servicios)
    }

    static func rango(deGestor datos: Data) -> ClosedRange<Int>? {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let valores = raiz["puertos_rango"] as? [Any], valores.count == 2,
              let inicio = entero(valores[0]), let fin = entero(valores[1]),
              (1024...65_535).contains(inicio), (1024...65_535).contains(fin), inicio <= fin else { return nil }
        return inicio...fin
    }

    static func servicios(deServicios datos: Data) -> Set<Int> {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else { return [] }
        var puertos = Set<Int>()
        for valor in raiz.values {
            guard let fila = valor as? [String: Any], let puerto = entero(fila["puerto"]),
                  (1024...65_535).contains(puerto) else { continue }
            puertos.insert(puerto)
        }
        return puertos
    }

    static func instancias(deInstancias datos: Data) -> Set<Int> {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else { return [] }
        var puertos = Set<Int>()
        for valor in raiz.values {
            guard let fila = valor as? [String: Any] else { continue }
            for clave in ["puerto", "backend"] {
                if let puerto = entero(fila[clave]), (1024...65_535).contains(puerto) { puertos.insert(puerto) }
            }
        }
        return puertos
    }

    private static func entero(_ valor: Any?) -> Int? {
        if let numero = valor as? NSNumber, !(numero is NSDecimalNumber) {
            let doble = numero.doubleValue
            guard doble.isFinite, doble == doble.rounded() else { return nil }
            return numero.intValue
        }
        if let texto = valor as? String { return Int(texto) }
        return nil
    }
}

struct GuardaPuertos: Equatable, Sendable {
    let uid: UInt32
    let protegidos: ProtegidosBrida
    /// Las carpetas de Brida: sus motores escuchan a veces en un puerto libre cualquiera. `nil` si no se han podido leer.
    let carpetas: [String]?
    let pidPropio: Int32

    init(uid: UInt32 = getuid(), protegidos: ProtegidosBrida, carpetas: [String]?, pidPropio: Int32 = getpid()) {
        self.uid = uid
        self.protegidos = protegidos
        self.carpetas = carpetas
        self.pidPropio = pidPropio
    }

    /// Lo que Brida tiene apuntado ahora mismo.
    static func actual() -> GuardaPuertos {
        GuardaPuertos(protegidos: .leer(), carpetas: LugaresMac(rutas: RutasBarra())?.deBrida)
    }

    /// De quién es cada programa que escucha, por su PID.
    func clases(_ escuchas: [EscuchaPuerto]) -> [Int32: ClaseEscucha] {
        let deBrida = Set(escuchas.filter(esDeBrida).map(\.pid))
        return Dictionary(grouping: escuchas, by: \.pid).mapValues { suyas in
            if suyas.contains(where: { deBrida.contains($0.pid) || !deBrida.isDisjoint(with: $0.ascendientes) }) { return .deBrida }
            if suyas.contains(where: esDelSistema) { return .delSistema }
            if suyas.contains(where: { $0.ruta.isEmpty || $0.inicio == nil }) { return .sinIdentificar }
            return carpetas == nil ? .sinComprobar : .privado
        }
    }

    private func esDeBrida(_ escucha: EscuchaPuerto) -> Bool {
        escucha.pid == pidPropio || protegidos.contiene(escucha.puerto)
            || escucha.ruta.split(separator: "/").contains { $0 == "Brida.app" || $0 == "BridaBarra.app" }
            || (carpetas ?? []).contains { estaDentro(escucha.ruta, de: $0) }
    }

    private func esDelSistema(_ escucha: EscuchaPuerto) -> Bool {
        escucha.pid <= 1 || escucha.uid != uid
            || ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/bin/", "/Library/Apple/"].contains { escucha.ruta.hasPrefix($0) }
    }
}
