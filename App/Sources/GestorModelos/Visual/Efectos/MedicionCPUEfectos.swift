//
//  MedicionCPUEfectos.swift — puerta de CPU reproducible
//
//  Se mide con `top` sobre un único PID (el del proceso Brida), 60 muestras a
//  1 Hz y se descarta la primera: `top` la da como media desde el arranque.
//  Reposo: fondo congelado, 60 s sin pieza y 60 s con la pieza inactiva; la
//  diferencia debe redondear a 0,00 %. Activo: media y p95 del proceso
//  completo por debajo del 2 %; el máximo se registra, no decide.
//

import Foundation
import GestorModelosCore

struct MuestraCPU: Codable, Sendable, Equatable {
    let pid: Int
    let porcentaje: Double
}

struct ResumenCPU: Codable, Sendable, Equatable {
    let media: Double
    let p95: Double
    let maximo: Double
    let muestras: Int

    /// Texto con dos decimales, como se registra en la evidencia.
    var linea: String {
        TextosZona02d.t("mediacion.media-p95-max", "\(media.formateadaCPU)", "\(p95.formateadaCPU)", "\(maximo.formateadaCPU)")
    }
}

private extension Double {
    var formateadaCPU: String { String(format: "%.2f", self) }
}

enum MedidorCPUEfectos {
    nonisolated static let muestrasPorDefecto = 60
    /// 0,00 % al redondear a dos decimales.
    nonisolated static let umbralReposo = 0.005
    nonisolated static let umbralActivo = 2.0

    /// Una muestra más de las que se conservan: la primera de `top` es la
    /// media histórica desde el arranque y no sirve para medir el efecto.
    nonisolated static func argumentosTop(pid: Int, muestras: Int) -> [String] {
        // `Process` ya usa `executableURL` como argv[0]: incluirlo aquí hace
        // que `top` lo lea como una opción inválida y no devuelva muestras.
        ["-pid", String(pid), "-l", String(muestras + 1),
         "-s", "1", "-stats", "pid,cpu,command"]
    }

    /// Parsea una línea de `top -stats pid,cpu,command`. Devuelve nil en
    /// cabeceras y líneas de estado, que no son muestras del proceso.
    nonisolated static func parsear(linea: String) -> MuestraCPU? {
        let campos = linea.split(whereSeparator: \.isWhitespace).map(String.init)
        guard campos.count >= 2,
              let pid = Int(campos[0]),
              let porcentaje = Double(campos[1].replacingOccurrences(of: "%", with: "")) else {
            return nil
        }
        return MuestraCPU(pid: pid, porcentaje: porcentaje)
    }

    /// Descarta la primera muestra histórica y conserva las del intervalo.
    nonisolated static func muestras(_ lineas: [String], pid: Int) -> [Double] {
        let validas = lineas.compactMap { parsear(linea: $0) }.filter { $0.pid == pid }
        guard validas.count > 1 else { return [] }
        return Array(validas.dropFirst()).map(\.porcentaje)
    }

    nonisolated static func resumen(_ valores: [Double]) -> ResumenCPU? {
        guard !valores.isEmpty, let maximo = valores.max() else { return nil }
        let ordenados = valores.sorted()
        let indice = min(ordenados.count - 1, max(0, Int(ceil(0.95 * Double(ordenados.count))) - 1))
        return ResumenCPU(
            media: valores.reduce(0, +) / Double(valores.count),
            p95: ordenados[indice],
            maximo: maximo,
            muestras: valores.count
        )
    }

    /// Coste incremental del componente: con pieza menos sin pieza.
    nonisolated static func incremental(conEfecto: ResumenCPU, base: ResumenCPU) -> Double {
        conEfecto.media - base.media
    }

    nonisolated static func cumpleReposo(_ incremental: Double) -> Bool {
        incremental <= umbralReposo
    }

    /// Media y percentil 95 del proceso completo, no del efecto aislado.
    nonisolated static func cumpleActivo(_ resumen: ResumenCPU) -> Bool {
        resumen.media < umbralActivo && resumen.p95 < umbralActivo
    }

    /// Comprueba la cancelación entre muestras y termina `top` si se cierra la
    /// ventana de evidencia; sin esto el proceso seguía ~60 s en reposo.
    nonisolated static func medir(
        pid: Int, muestras: Int = muestrasPorDefecto, cancelacion: Bandera? = nil
    ) async -> ResumenCPU? {
        await Task.detached(priority: .utility) {
            guard cancelacion?.valor != true else { return nil }
            let proceso = Process()
            proceso.executableURL = URL(fileURLWithPath: "/usr/bin/top")
            proceso.arguments = argumentosTop(pid: pid, muestras: muestras)
            let tuberia = Pipe()
            proceso.standardOutput = tuberia
            proceso.standardError = Pipe()
            guard (try? proceso.run()) != nil else { return nil }
            var datos = Data()
            let manejador = tuberia.fileHandleForReading
            let plazo = Date().addingTimeInterval(TimeInterval(muestras + 5))
            while Date() < plazo {
                if cancelacion?.valor == true {
                    proceso.terminate()
                    break
                }
                let leido = manejador.availableData
                if leido.isEmpty { break }
                datos.append(leido)
            }
            if proceso.isRunning { proceso.terminate() }
            proceso.waitUntilExit()
            let texto = String(decoding: datos, as: UTF8.self)
            let lineas = texto.split(separator: "\n").map(String.init)
            return resumen(MedidorCPUEfectos.muestras(lineas, pid: pid))
        }.value
    }
}
