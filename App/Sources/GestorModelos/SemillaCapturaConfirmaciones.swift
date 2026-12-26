#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaConfirmaciones.swift — datos de ejemplo SOLO para capturas
//
//  Abre la confirmación de apertura de OMP con un perfil activo de id crudo
//  (`--apertura-harness=omp`), el diálogo de retención de un id crudo
//  (`--retencion-dialogo=si`) y dos endpoints duplicados en Servidores
//  (`--motores=servidores`). Todo va detrás de `--seccion`: la app normal nunca
//  usa estas semillas.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaConfirmaciones {
    /// Destino OMP con perfil activo del modelo `inkling-2-mini`, para ver la línea «Perfil activo de…».
    @MainActor
    static func destinoHarness(en argumentos: [String] = CommandLine.arguments) -> DestinoAperturaSeleccion? {
        guard ArgumentosCaptura.valor("seccion", en: argumentos) != nil,
              ArgumentosCaptura.valor("apertura-harness", en: argumentos)?.lowercased() == "omp" else { return nil }
        let perfil = ParametrosChatPerfil(modelo: "inkling-2-mini", motor: "omlx",
                                          temperatura: 0.1, topP: 0.8, maxTokens: 2_048,
                                          origen: "usuario", activo: true)
        return DestinoAperturaSeleccion(id: "omp-captura", destino: .omp, modelo: "inkling-2-mini",
                                        instancia: "omp", perfil: perfil)
    }

    /// Cambio de retención de un id crudo, para ver el diálogo con su nombre visible.
    @MainActor
    static func cambioRetencion(en argumentos: [String] = CommandLine.arguments) -> CambioSeleccion? {
        guard ArgumentosCaptura.valor("seccion", en: argumentos) != nil,
              ArgumentosCaptura.valor("retencion-dialogo", en: argumentos)?.lowercased() == "si" else { return nil }
        return CambioSeleccion(modelo: "mlx-community/kokoro-82m-bf16", retencion: nil)
    }

    /// Dos endpoints con el mismo modelo y motor, en puertos distintos: la lista debe desambiguarlos.
    static func servidoresDuplicados(en argumentos: [String] = CommandLine.arguments) -> [EndpointServidor]? {
        guard ArgumentosCaptura.valor("seccion", en: argumentos) != nil,
              ArgumentosCaptura.motores(en: argumentos) == "servidores" else { return nil }
        return [
            EndpointServidor(idModelo: "inkling-2-mini", puerto: 8080,
                             baseUrl: "http://127.0.0.1:8080/v1", motor: "llamacpp",
                             origen: "propio", instancia: nil),
            EndpointServidor(idModelo: "inkling-2-mini", puerto: 8081,
                             baseUrl: "http://127.0.0.1:8081/v1", motor: "llamacpp",
                             origen: "propio", instancia: nil),
        ]
    }
}
#endif
