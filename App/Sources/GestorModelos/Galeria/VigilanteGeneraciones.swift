import CoreServices
import Foundation

/// Avisa cuando una generación aparece, termina, se borra o vuelve, la haya pedido quien la haya pedido: el
/// Estudio, el Asistente u otro programa. Mira la carpeta de generaciones con FSEvents, sin sondear.
nonisolated enum VigilanteGeneraciones {
    /// Segundos que se agrupan los cambios: el estado del trabajo se anota justo después que su receta.
    static let espera: CFTimeInterval = 2

    /// Un aviso por cada tanda de cambios en `raiz`, hasta que se cancela la tarea que los lee.
    /// Espera a que el flujo esté dado de alta en macOS antes de devolverlo: lo que cambie después
    /// de llamar ya avisa. Si el alta falla o se cancela la tarea, el flujo termina.
    static func cambios(en raiz: URL) async -> AsyncStream<Void> {
        let (avisos, continuacion) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let vigilancia = Vigilancia()
        continuacion.onTermination = { _ in vigilancia.terminar() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { espera in
                // Dar de alta el flujo es una conversación con macOS que tarda decenas de milisegundos: nunca en quien llama.
                vigilancia.empezar(crear: { crear(en: raiz, continuacion) },
                                   siFalla: { continuacion.finish() },
                                   lista: { espera.resume() })
            }
        } onCancel: {
            continuacion.finish()
            vigilancia.terminar()
        }
        return avisos
    }

    private static func crear(en raiz: URL, _ continuacion: AsyncStream<Void>.Continuation) -> FSEventStreamRef? {
        let receptor = Unmanaged.passRetained(Receptor(continuacion))
        var contexto = FSEventStreamContext(version: 0, info: receptor.toOpaque(), retain: nil,
                                            release: { info in
                                                info.map { Unmanaged<Receptor>.fromOpaque($0).release() }
                                            },
                                            copyDescription: nil)
        let alCambiar: FSEventStreamCallback = { _, info, cuantos, rutas, _, _ in
            guard let info else { return }
            let lista = unsafeBitCast(rutas, to: NSArray.self)
            let importa = (0..<cuantos).contains { (lista[$0] as? String).map(VigilanteGeneraciones.esDeUnaGeneracion) ?? false }
            if importa { Unmanaged<Receptor>.fromOpaque(info).takeUnretainedValue().continuacion.yield() }
        }
        let opciones = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        guard let flujo = FSEventStreamCreate(nil, alCambiar, &contexto, [raiz.path] as CFArray,
                                              FSEventStreamEventId(kFSEventStreamEventIdSinceNow), espera,
                                              FSEventStreamCreateFlags(opciones)) else {
            receptor.release()
            continuacion.finish()
            return nil
        }
        return flujo
    }

    /// La receta de una generación o su carpeta entera, que se mueve al borrarla y al restaurarla. Las vistas previas
    /// de una generación en curso no cambian la lista.
    static func esDeUnaGeneracion(_ ruta: String) -> Bool {
        let partes = ruta.split(separator: "/")
        guard let ultima = partes.last else { return false }
        if ultima == "receta.json" { return true }
        guard partes.count > 2 else { return false }
        let fecha = partes[partes.count - 2]
        return fecha.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
            && ultima.wholeMatch(of: /[0-9a-f]{6,32}/) != nil
    }

    private nonisolated final class Receptor: Sendable {
        let continuacion: AsyncStream<Void>.Continuation
        init(_ continuacion: AsyncStream<Void>.Continuation) { self.continuacion = continuacion }
    }

    /// Un flujo de FSEvents: se empieza y se termina en su propia cola, así que nunca se usa desde dos hilos.
    private nonisolated final class Vigilancia: @unchecked Sendable {
        private var flujo: FSEventStreamRef?
        private var terminada = false
        private let cola = DispatchQueue(label: "brida.galeria.vigilante", qos: .utility)

        func empezar(
            crear: @escaping @Sendable () -> FSEventStreamRef?,
            siFalla: @escaping @Sendable () -> Void,
            lista: @escaping @Sendable () -> Void
        ) {
            cola.async { [self] in
                defer { lista() }
                guard !terminada, let nuevo = crear() else { return }
                FSEventStreamSetDispatchQueue(nuevo, cola)
                guard FSEventStreamStart(nuevo) else {
                    FSEventStreamInvalidate(nuevo)
                    FSEventStreamRelease(nuevo)
                    siFalla()
                    return
                }
                flujo = nuevo
            }
        }

        func terminar() {
            cola.async { [self] in
                terminada = true
                guard let flujo else { return }
                self.flujo = nil
                FSEventStreamStop(flujo)
                FSEventStreamInvalidate(flujo)
                FSEventStreamRelease(flujo)
            }
        }
    }
}
