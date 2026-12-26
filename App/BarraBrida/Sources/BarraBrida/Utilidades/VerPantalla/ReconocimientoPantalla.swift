//
//  ReconocimientoPantalla.swift — leer el texto y los códigos QR de una imagen
//
//  Todo pasa en este Mac y en memoria: la imagen no se escribe en ningún archivo.
//

import CoreGraphics
import ScreenCaptureKit
import Vision

struct ResultadoPantalla: Equatable, Sendable {
    /// Las líneas de texto, de arriba abajo y de izquierda a derecha.
    let lineas: [String]
    /// El contenido de los códigos QR, sin repetir.
    let codigos: [String]

    var vacio: Bool { lineas.isEmpty && codigos.isEmpty }
    var cuenta: CuentaPantalla { CuentaPantalla(caracteres: lineas.joined(separator: "\n").count, codigos: codigos.count) }

    /// Lo que se copia: el texto y, debajo, lo que lleve cada código QR.
    var texto: String {
        var piezas = lineas
        for codigo in codigos where !piezas.contains(codigo) { piezas.append(codigo) }
        return piezas.joined(separator: "\n")
    }
}

struct CuentaPantalla: Equatable, Sendable {
    let caracteres: Int
    let codigos: Int
}

enum ReconocedoresPantalla {
    /// Los tres idiomas de la app van primero; el detector elige el suyo si el texto es de otro.
    static let idiomas = ["es-ES", "en-US", "zh-Hans"]

    static func leer(_ imagen: CGImage) throws -> ResultadoPantalla {
        let texto = VNRecognizeTextRequest()
        texto.recognitionLevel = .accurate
        texto.usesLanguageCorrection = true
        texto.recognitionLanguages = idiomas
        texto.automaticallyDetectsLanguage = true

        let codigos = VNDetectBarcodesRequest()
        codigos.symbologies = [.qr]

        try VNImageRequestHandler(cgImage: imagen, options: [:]).perform([texto, codigos])

        let observaciones: [VNRecognizedTextObservation] = texto.results ?? []
        let lineas = observaciones.compactMap { observacion in
            observacion.topCandidates(1).first.map {
                (texto: $0.string.trimmingCharacters(in: .whitespacesAndNewlines), caja: observacion.boundingBox)
            }
        }.filter { !$0.texto.isEmpty }
        let hallados: [VNBarcodeObservation] = codigos.results ?? []
        let cargados = hallados.compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return ResultadoPantalla(lineas: ordenar(lineas), codigos: unicos(cargados))
    }

    /// Agrupa por línea visual y ordena cada grupo de izquierda a derecha.
    static func ordenar(_ lineas: [(texto: String, caja: CGRect)]) -> [String] {
        let porAltura = lineas.sorted { a, b in
            if a.caja.midY != b.caja.midY { return a.caja.midY > b.caja.midY }
            return a.caja.minX < b.caja.minX
        }
        var grupos: [[(texto: String, caja: CGRect)]] = []
        for linea in porAltura {
            if let grupo = grupos.last, let referencia = grupo.first,
               abs(referencia.caja.midY - linea.caja.midY) <= min(referencia.caja.height, linea.caja.height) * 0.5 {
                grupos[grupos.count - 1].append(linea)
            } else {
                grupos.append([linea])
            }
        }
        return grupos.flatMap { grupo in
            grupo.sorted { $0.caja.minX < $1.caja.minX }.map(\.texto)
        }
    }

    static func unicos(_ valores: [String]) -> [String] {
        var vistos: Set<String> = []
        return valores.filter { vistos.insert($0).inserted }
    }
}

/// De dónde sale la imagen de la zona: ScreenCaptureKit, sin pasar por un archivo.
@MainActor
protocol CapturadorZona {
    func capturar(_ rect: CGRect) async throws -> CGImage
}

@MainActor
struct CapturadorZonaSistema: CapturadorZona {
    func capturar(_ rect: CGRect) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(in: rect)
    }
}
