//
//  ArchivosAbiertos.swift — qué tiene abierto cada programa
//
//  Una sola lectura de `lsof` para toda la lista, como en `limpieza.py`: archivos, carpetas de trabajo y programas en marcha. Una
//  herramienta de terminal abre y cierra su caché sin parar, así que además se mira cuáles están en marcha.
//  Solo ve lo de esta cuenta. Si no se puede leer, todo cuenta como en uso.
//

import Foundation
import GestorModelosCore

struct RutasAbiertas: Sendable, Equatable {
    private let rutas: [String]

    init(_ rutas: some Sequence<String>) { self.rutas = Set(rutas.lazy.map(Self.igualada)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) } }

    /// Una «ñ» puede estar escrita en el disco con una letra o con dos. Se compara por bytes, así que antes se igualan.
    private static func igualada(_ ruta: String) -> String { ruta.utf8.allSatisfy { $0 < 128 } ? ruta : ruta.precomposedStringWithCanonicalMapping }

    /// Si hay abierto ese archivo o algo de esa carpeta.
    func hay(en ruta: String) -> Bool {
        let ruta = Self.igualada(ruta)
        return primera(desde: ruta) == ruta || (primera(desde: ruta + "/")?.hasPrefix(ruta + "/") ?? false)
    }

    private func primera(desde ruta: String) -> String? {
        var bajo = 0, alto = rutas.count
        while bajo < alto {
            let medio = (bajo + alto) / 2
            if rutas[medio].utf8.lexicographicallyPrecedes(ruta.utf8) { bajo = medio + 1 } else { alto = medio }
        }
        return bajo < rutas.count ? rutas[bajo] : nil
    }
}

struct UsoDelMac: Sendable, Equatable {
    var rutas = RutasAbiertas([])
    /// Los programas en marcha, por su nombre: `pnpm`, `cargo`.
    var programas: Set<String> = []

    func usa(_ pieza: PiezaEspacio) -> Bool {
        rutas.hay(en: pieza.ruta) || pieza.carpeta.map(rutas.hay) == true || !pieza.programas.isDisjoint(with: programas)
    }
}

protocol LectorAbiertos: Sendable {
    /// `nil` si no se sabe.
    func leer() async -> UsoDelMac?
}

struct LectorLsof: LectorAbiertos {
    @concurrent
    func leer() async -> UsoDelMac? {
        guard let abiertos = Self.lanzar("/usr/sbin/lsof", ["-n", "-P", "-w", "-u", String(getuid()), "-F", "n"]),
              let ordenes = Self.lanzar("/bin/ps", ["-axww", "-o", "command="]) else { return nil }
        return UsoDelMac(rutas: Self.rutas(abiertos), programas: Self.programas(String(decoding: ordenes, as: UTF8.self)))
    }

    /// Los nombres de lo que corre. Muchas herramientas son un guion (`node …/pnpm.cjs`, `python3 -m pip`): valen también las
    /// primeras palabras de cada orden.
    static func programas(_ ordenes: String) -> Set<String> {
        var salida: Set<String> = []
        for orden in ordenes.split(separator: "\n") {
            for palabra in orden.split(separator: " ").prefix(4) where !palabra.hasPrefix("-") {
                var nombre = (String(palabra) as NSString).lastPathComponent.lowercased()
                for cola in [".js", ".cjs", ".mjs", ".rb", ".sh", ".py"] where nombre.hasSuffix(cola) { nombre.removeLast(cola.count) }
                // Un proceso que escribe su propio título deja dos puntos detrás.
                if nombre.hasSuffix(":") { nombre.removeLast() }
                salida.insert(nombre)
            }
        }
        return salida
    }

    /// Lo que escribe un programa del sistema, o `nil` si no acabó en 30 segundos o no dijo nada.
    private static func lanzar(_ ruta: String, _ argumentos: [String]) -> Data? {
        let proceso = Process(), salida = Pipe()
        proceso.executableURL = URL(fileURLWithPath: ruta)
        proceso.arguments = argumentos
        proceso.environment = ["LC_ALL": "C"]
        proceso.standardOutput = salida
        proceso.standardError = FileHandle.nullDevice
        proceso.standardInput = FileHandle.nullDevice
        do { try proceso.run() } catch { return nil }
        let pid = proceso.processIdentifier
        let plazo = DispatchWorkItem { if proceso.isRunning { kill(pid, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: plazo)
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        plazo.cancel()
        // `lsof` acaba con 1 si algo no se dejó leer; cortado por el plazo o sin nada, no vale.
        guard proceso.terminationReason == .exit, !datos.isEmpty else { return nil }
        return datos
    }

    static func rutas(_ datos: Data) -> RutasAbiertas {
        RutasAbiertas(datos.split(separator: UInt8(ascii: "\n")).compactMap { linea in
            linea.starts(with: [UInt8(ascii: "n"), UInt8(ascii: "/")]) ? sinEscapes(linea.dropFirst()) : nil
        })
    }

    /// `lsof` escribe las letras que no son ASCII como `\xc3`.
    private static func sinEscapes(_ linea: Data.SubSequence) -> String {
        guard linea.contains(UInt8(ascii: "\\")) else { return String(decoding: linea, as: UTF8.self) }
        var bytes: [UInt8] = [], resto = linea[...]
        while let primero = resto.popFirst() {
            if primero == UInt8(ascii: "\\"), resto.first == UInt8(ascii: "x"),
               let valor = UInt8(String(decoding: resto.dropFirst().prefix(2), as: UTF8.self), radix: 16) {
                bytes.append(valor)
                resto = resto.dropFirst(3)
            } else {
                bytes.append(primero)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
