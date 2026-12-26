//
//  TurnoActualizacion.swift — el backend se queda quieto mientras Brida cambia de versión
//
//  `brida-turno` mira si algún modelo, descarga, instalación o medida está en marcha y, si no, aparta
//  al vigilante y a los actualizadores de motores hasta que se le cierra la entrada. Así la app y ellos
//  no se cambian nada a la vez. Si no contesta, no se instala.
//

import Foundation
import GestorModelosCore

nonisolated final class TurnoActualizacion: Sendable {
    private struct Respuesta: Decodable { let libre: Bool; let motivo: String? }

    enum Resultado: Sendable {
        case libre(TurnoActualizacion)
        case ocupado(MotivoEsperaActualizacion)
    }

    private let entrada: FileHandle

    private init(entrada: FileHandle) { self.entrada = entrada }

    deinit { soltar() }

    func soltar() { bitacora.intentar("soltar el turno") { try entrada.close() } }

    static func orden(en app: URL) -> URL {
        ResolvedorEjecutables.ordenPropia("brida-turno", recursosBundle: app.appendingPathComponent("Contents/Resources"))
    }

    @concurrent
    static func pedir(orden: URL, plazo: TimeInterval = 90) async -> Resultado {
        let proceso = Process(), entrada = Pipe(), salida = Pipe()
        proceso.executableURL = orden
        proceso.arguments = ["pedir"]
        proceso.environment = EntornoProceso.construir(desde: ProcessInfo.processInfo.environment, reenviaPrueba: false)
        proceso.standardInput = entrada
        proceso.standardOutput = salida
        proceso.standardError = FileHandle.nullDevice
        do { try proceso.run() } catch { return .ocupado(.trabajo) }
        let corte = DispatchWorkItem { proceso.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + plazo, execute: corte)
        let respuesta = primeraLinea(salida.fileHandleForReading)
        corte.cancel()
        let turno = TurnoActualizacion(entrada: entrada.fileHandleForWriting)
        guard let respuesta, let leida = bitacora.intentar("leer el turno", {
            try JSONDecoder().decode(Respuesta.self, from: respuesta)
        }) else { return .ocupado(.trabajo) }
        return leida.libre ? .libre(turno) : .ocupado(leida.motivo.flatMap(MotivoEsperaActualizacion.init) ?? .trabajo)
    }

    private static func primeraLinea(_ lector: FileHandle) -> Data? {
        var linea = Data()
        return bitacora.intentar("esperar el turno") {
            while linea.count < 4096, let byte = try lector.read(upToCount: 1), !byte.isEmpty {
                if byte[byte.startIndex] == 0x0A { return linea }
                linea += byte
            }
            return nil
        } ?? nil
    }

    /// Deja constancia en Actividad. Un fallo no cambia nada de la actualización: se repite al abrir Brida otra vez.
    @concurrent
    static func anotar(_ ultima: RegistroActualizacionBrida.Ultima, orden: URL) async -> Bool {
        bitacora.intentar("anotar en Actividad") {
            try EjecutorProcesoBrida.ejecutar(
                orden.path, argumentos: ["anotar", ultima.desenlace.rawValue, ultima.version, ultima.desde],
                entorno: EntornoProceso.construir(desde: ProcessInfo.processInfo.environment, reenviaPrueba: false))
        }?.codigo == 0
    }
}
