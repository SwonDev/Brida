//
//  CatalogoHarnessChat.swift — harnesses que el chat puede usar como transporte.
//
//  Solo aparecen los harnesses cuyo modo máquina está documentado en `CatalogoHarnesses` (fuente única
//  del modo máquina) y que responden en este Mac. Hoy el único es omp (`--mode rpc`). Primero va el que mantiene
//  Tern y luego el de su instalador, el de Bun o el de Homebrew, y se usa el programa de verdad: un guion de shell que lo
//  envuelva puede actualizarlo, cargarle extensiones o abrir otra sesión, y se salta.
//
//  La llamada a herramientas se prueba con el omp real y un modelo simulado en `mcp/pruebas/test_sesion_omp.py`:
//  abre un área, recibe sus herramientas en el mismo turno y ejecuta lo que la persona aprueba.
//

import Foundation
import Darwin
import GestorModelosCore

nonisolated enum HarnessChat: String, CaseIterable, Sendable {
    case omp

    /// Lo que hace por la persona; el programa que hay detrás no se nombra.
    var titulo: String { TextosZona02a.t("chat.modo.herramientas") }

    /// Lo que se elige en cada conversación, con lo de serie delante.
    static let modos: [HarnessChat?] = [.omp, nil]

    static func titulo(_ harness: HarnessChat?) -> String { harness?.titulo ?? TextosZona02a.t("chat.modo.conversar") }

    /// Con lo que empieza una conversación nueva: las herramientas, salvo que la persona diga otra cosa en Ajustes.
    static let clavePreferencia = "chat.conHerramientas"
    static func deSerie(en defaults: UserDefaults) -> HarnessChat? {
        defaults.object(forKey: clavePreferencia) as? Bool ?? true ? .omp : nil
    }

    /// Identificador del harness en `CatalogoHarnesses`.
    var idCatalogo: String {
        switch self {
        case .omp: "omp"
        }
    }
}

nonisolated enum CatalogoHarnessChat {
    /// El omp que se puede lanzar en este Mac, con la carpeta de Bun si es de los que lo necesitan.
    struct ProgramaOmp: Equatable, Sendable {
        let ruta: String
        let dirBun: String?
    }

    static func programaOmp(path: String? = nil, casa: String? = nil,
                            entorno: [String: String] = ProcessInfo.processInfo.environment) -> ProgramaOmp? {
        let hogar = casa ?? entorno["HOME"] ?? NSHomeDirectory()
        let habituales = ["Library/Application Support/Tern/omp/bin", ".local/bin", ".bun/bin"].map { "\(hogar)/\($0)" }
        var vistas = Set<String>()
        let carpetas = (habituales + ResolvedorEjecutables.directorios(path: path ?? entorno["PATH"], casa: hogar))
            .filter { vistas.insert($0).inserted }
        for ruta in carpetas.map({ $0 + "/omp" }) where FileManager.default.isExecutableFile(atPath: ruta) {
            switch ClaseEjecutable.de(ruta) {
            case .compilado: return ProgramaOmp(ruta: ruta, dirBun: nil)
            case .guionDeBun:
                if let bun = dirBun(path: path, casa: hogar) { return ProgramaOmp(ruta: ruta, dirBun: bun) }
            case .otro: continue
            }
        }
        return nil
    }

    /// Qué es un ejecutable, por su principio.
    enum ClaseEjecutable: Equatable {
        case compilado, guionDeBun, otro

        static func de(_ ruta: String) -> ClaseEjecutable {
            guard let archivo = FileHandle(forReadingAtPath: ruta) else { return .otro }
            defer { try? archivo.close() }
            guard let principio = try? archivo.read(upToCount: 128) else { return .otro }
            // Mach-O de 64 bits y binario universal.
            if principio.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) || principio.starts(with: [0xCA, 0xFE, 0xBA, 0xBE]) { return .compilado }
            let primera = String(decoding: principio.prefix { $0 != 0x0A }, as: UTF8.self)
            guard primera.hasPrefix("#!") else { return .otro }
            return primera.split(whereSeparator: { " /".contains($0) }).last == "bun" ? .guionDeBun : .otro
        }
    }

    /// Harnesses aptos, en el orden del enum: modo máquina documentado en el catálogo y disponible en este Mac.
    static func aptos(disponible: (HarnessChat) -> Bool) -> [HarnessChat] {
        HarnessChat.allCases.filter { modoMaquinaDocumentado($0) && disponible($0) }
    }

    /// Lo que el catálogo dice del modo máquina. No mide la tool call: ver el encabezado de este archivo.
    static func modoMaquinaDocumentado(_ chat: HarnessChat) -> Bool {
        CatalogoHarnesses.todos.first { $0.id == chat.idCatalogo }?.invocacionMaquina.estado == .documentada
    }

    /// Carpeta que contiene el paquete `brida_mcp`. En la app empaquetada es `Contents/Resources`, con
    /// el paquete firmado dentro. Nunca Application Support: cualquier proceso del usuario puede escribirlo.
    static func carpetaPaqueteMCP(recursos: URL? = Bundle.main.resourceURL) -> String? {
        guard let recursos else { return nil }
        return FileManager.default.fileExists(atPath: recursos.appendingPathComponent("brida_mcp/__main__.py").path)
            ? recursos.path : nil
    }

    /// Servidor MCP de Brida para la sesión, o nil si el paquete no está en la carpeta indicada.
    static func servidorMCPBrida(carpeta: String?, python: String? = pythonServidor()) -> ServidorMCPBrida? {
        guard let carpeta, FileManager.default.fileExists(atPath: carpeta + "/brida_mcp/__main__.py") else { return nil }
        guard let python else { return nil }
        var entorno = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                       "HOME": ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                       "PYTHONDONTWRITEBYTECODE": "1",
                       // Sin los módulos de la carpeta personal: ahí puede escribir cualquier programa, y se cargarían dentro del servidor.
                       "PYTHONNOUSERSITE": "1",
                       // La acción que se aprueba se lee en el idioma de la app, no en el del sistema.
                       EntornoProceso.claveIdiomaOrden: IdiomaApp.codigoActivoEnProceso]
        // El servidor no amplía el PATH: se le da la ruta absoluta de modelos-control, si está instalado.
        if let mc = ResolvedorEjecutables.rutaModelosControl() {
            entorno["BRIDA_MODELOS_CONTROL"] = mc
            entorno["GESTOR_LIB"] = EntornoProceso.bibliotecaPropia(de: URL(fileURLWithPath: mc))
        }
        return ServidorMCPBrida(python: python, carpetaPaquete: carpeta, entorno: entorno)
    }

    /// Solo loopback: el endpoint de omp nunca sale de este Mac.
    static func esLoopback(_ endpoint: String) -> Bool {
        guard let host = URL(string: endpoint)?.host else { return false }
        return ["127.0.0.1", "localhost", "::1"].contains(host)
    }

    /// Intérprete de Brida, el que viaja en la app. En desarrollo, `BRIDA_PYTHON_DESARROLLO`, como `python-control`.
    static func pythonServidor(recursosBundle: URL? = Bundle.main.resourceURL,
                               entorno: [String: String] = ProcessInfo.processInfo.environment,
                               esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        [recursosBundle?.appendingPathComponent("python/bin/python3").path, entorno["BRIDA_PYTHON_DESARROLLO"]]
            .compactMap(\.self).first(where: esEjecutable)
    }

    /// omp apto en este Mac: hay uno que se puede lanzar y el servidor está empaquetado.
    static func disponibleEnEsteMac(_ harness: HarnessChat, servidor: ServidorMCPBrida?) -> Bool {
        switch harness {
        case .omp: programaOmp() != nil && servidor != nil
        }
    }

    /// Solo lo necesita el omp instalado con Bun; el que descarga Brida va compilado.
    static func dirBun(path: String? = nil, casa: String? = nil,
                        esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        buscarEjecutable("bun", path: path, casa: casa, esEjecutable: esEjecutable)
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
    }

    private static func buscarEjecutable(_ nombre: String, path: String? = nil, casa: String? = nil,
                                         esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let entorno = ProcessInfo.processInfo.environment
        return ResolvedorEjecutables.buscar(nombre, path: path ?? entorno["PATH"],
                                             casa: casa ?? entorno["HOME"] ?? NSHomeDirectory(),
                                             esEjecutable: esEjecutable)
    }
}
