import Foundation
import GestorModelosCore

struct RutasHerramientasEnsamblado: Sendable, Equatable {
    let ffmpeg: URL?
    let ffprobe: URL?
}

@MainActor
enum ResolutorHerramientasEnsamblado {
    static func resolver(
        con resolver: @escaping @Sendable () -> RutasHerramientasEnsamblado = {
            RutasHerramientasEnsamblado(
                ffmpeg: VideoEdicionNucleo.resolucionFFmpeg()?.ruta,
                ffprobe: EnsambladoVideoNucleo.detectarFFprobe())
        }
    ) async -> RutasHerramientasEnsamblado {
        await withCheckedContinuation { continuacion in
            // La consulta espera procesos externos; una cola GCD evita ocupar el
            // pool cooperativo de Swift mientras la interfaz espera el resultado.
            DispatchQueue.global(qos: .utility).async {
                continuacion.resume(returning: resolver())
            }
        }
    }
}
