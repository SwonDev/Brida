//
//  Medicion.swift — arnés de evidencia de consumo
//
//  Solo se activa con argumentos de línea. No cambia la interfaz normal ni las
//  preferencias: abre una ventana propia con una pieza en marcha y escribe en
//  disco el resumen que devuelve `MedidorCPUEfectos` (top sobre un único PID,
//  con la primera muestra histórica descartada).
//

import Foundation
import GestorModelosCore

enum ModoMedicion: String, Sendable {
    case ninguno
    case reposo
    case imagen
    case imagenQuieta = "imagen-quieta"
    case orbes
    case descargas, inicio, grafica, hover, voz
    case vozReal = "voz-real"
    case catalogo

    static var actual: ModoMedicion {
        ModoMedicion(rawValue: ArgumentosCaptura.valor("p3-medicion")?.lowercased() ?? "") ?? .ninguno
    }

    static var activo: Bool { actual != .ninguno }

    static var rutaImagen: String? { ArgumentosCaptura.valor("p3-imagen") }

    static var muestras: Int {
        guard let texto = ArgumentosCaptura.valor("p3-muestras"),
              let numero = Int(texto), numero > 1 else { return 20 }
        return min(numero, 120)
    }

    /// La ruta de evidencia nunca se toma tal cual del argumento de línea. Solo
    /// se acepta si, tras resolver enlaces, queda dentro del directorio
    /// permitido (`Application Support/Brida/evidencia` o el volumen de datos).
    nonisolated static func evidenciaValida(_ ruta: String) -> URL? {
        guard !ruta.contains(".."), ruta.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: ruta).standardizedFileURL.resolvingSymlinksInPath()
        let permitidas = directoriosEvidencia
        return permitidas.contains { base in
            let canonica = base.standardizedFileURL.resolvingSymlinksInPath().path
            let prefijo = canonica.hasSuffix("/") ? canonica : canonica + "/"
            return url.path.hasPrefix(prefijo)
        } ? url : nil
    }

    /// Bases permitidas para escribir evidencia del arnés.
    nonisolated static var directoriosEvidencia: [URL] {
        var resultado: [URL] = []
        resultado.append(AlmacenBrida.base().appendingPathComponent("evidencia", isDirectory: true))
        if let evidencia = AlmacenamientoConfig.rutaModelosTroncal(componentes: ["evidencia-p3"]) {
            resultado.append(evidencia)
        }
        return resultado
    }

    static var evidencia: String? {
        guard let ruta = ArgumentosCaptura.valor("p3-evidencia") else { return nil }
        return Self.evidenciaValida(ruta)?.path
    }

    /// Resumen de otra ejecución, para calcular el incremento del componente.
    static var base: EvidenciaCPU? {
        guard let ruta = ArgumentosCaptura.valor("p3-base"),
              let datos = try? Data(contentsOf: URL(fileURLWithPath: ruta)),
              let evidencia = try? JSONDecoder().decode(EvidenciaCPU.self, from: datos) else { return nil }
        return evidencia
    }
}

struct EvidenciaCPU: Codable, Sendable {
    let unidad: String
    let modo: String
    let pid: Int
    let fecha: String
    let muestras: Int
    let resumen: ResumenCPU?
    let incrementalReposo: Double?
    let cumpleReposo: Bool?
    let cumpleActivo: Bool?
    let nota: String

    static func escribir(
        modo: ModoMedicion,
        resumen: ResumenCPU?,
        base: ResumenCPU? = nil,
        ruta: String
    ) {
        let incremental: Double?
        if let resumen, let base {
            incremental = MedidorCPUEfectos.incremental(conEfecto: resumen, base: base)
        } else {
            incremental = nil
        }
        let evidencia = EvidenciaCPU(
            unidad: "P3",
            modo: modo.rawValue,
            pid: Int(ProcessInfo.processInfo.processIdentifier),
            fecha: ISO8601DateFormatter().string(from: Date()),
            muestras: ModoMedicion.muestras,
            resumen: resumen,
            incrementalReposo: incremental,
            cumpleReposo: modo == .reposo ? incremental.map(MedidorCPUEfectos.cumpleReposo) : nil,
            cumpleActivo: (modo == .reposo || modo == .imagenQuieta)
                ? nil : resumen.map(MedidorCPUEfectos.cumpleActivo),
            nota: TextosZona02d.t("p3medicion.top-pid-pid-l-s-1", "\(ModoMedicion.muestras + 1)")
        )
        guard let url = ModoMedicion.evidenciaValida(ruta),
              let datos = try? JSONEncoder().encode(evidencia) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        try? datos.write(to: url, options: .atomic)
    }
}
