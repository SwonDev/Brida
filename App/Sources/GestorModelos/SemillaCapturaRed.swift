#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaRed.swift — latencia y fallo de red simulados SOLO en capturas
//
//  Permite fotografiar los estados de carga y de error de los exploradores y de
//  la cola de descargas sin tocar la red, el backend ni los datos del sistema:
//
//    --latencia-red=<ms>   el store se queda en «cargando» ese tiempo antes de
//                          leer de verdad (mismo camino, solo más lento).
//    --fallo-red=<hf|civitai|descargas>
//                          la lectura termina con el MISMO error tipado que un
//                          fallo de red real; la vista pinta su estado de error
//                          y su acción de reintento.
//
//  Sin `--seccion` no hace nada: la app normal nunca espera ni falla por esto.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaRed: Sendable {
    /// Secciones que admite `--fallo-red`.
    enum Destino: String, Sendable {
        case hf, civitai, descargas
    }

    static func activa(en argumentos: [String] = CommandLine.arguments) -> Bool {
        ArgumentosCaptura.valor("seccion", en: argumentos) != nil
    }

    /// Milisegundos de latencia pedidos (`--latencia-red`), acotados a 15 s.
    /// Un valor vacío, cero o negativo no espera nada.
    static func latenciaMs(en argumentos: [String] = CommandLine.arguments) -> Int? {
        guard activa(en: argumentos), let texto = ArgumentosCaptura.valor("latencia-red", en: argumentos),
              let ms = Int(texto), ms > 0 else { return nil }
        return min(ms, 15_000)
    }

    static func fallo(en argumentos: [String] = CommandLine.arguments) -> Destino? {
        guard activa(en: argumentos),
              let texto = ArgumentosCaptura.valor("fallo-red", en: argumentos)?.lowercased() else { return nil }
        return Destino(rawValue: texto)
    }

    static func falla(_ destino: Destino) -> Bool { fallo() == destino }

    /// Espera la latencia pedida, si la hay. No consulta la red.
    static func esperarLatencia() async {
        guard let ms = latenciaMs() else { return }
        try? await Task.sleep(for: .milliseconds(ms))
    }

    /// Error del catálogo con la forma que devuelve un fallo de red real del
    /// backend: el explorador lo pinta con `FaseExplorador.error(mensaje)`.
    static func errorCatalogo(_ destino: Destino) -> ErrorCatalogo {
        switch destino {
        case .hf: return .fallo(codigo: "red", mensaje: "No se pudo conectar con huggingface.co.")
        case .civitai, .descargas:
            return .fallo(codigo: "red", mensaje: "No se pudo conectar con civitai.com.")
        }
    }

    /// Error del runner con la forma que devuelve un fallo de red del servicio
    /// de descargas: la vista pinta «No se pudo leer la cola» con el motivo.
    static var errorDescargas: ErrorBackend {
        .fallo(codigo: "red", mensaje: "No se pudo conectar con el servicio de descargas.")
    }
}
#endif
