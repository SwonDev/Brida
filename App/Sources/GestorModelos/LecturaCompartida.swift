/// La lectura inicial de un almacén que comparten varias pantallas. No es de la que la pide: si se cierra a medias acaba
/// igual, y la que llega mientras tanto la espera en vez de quedarse sin datos.
@MainActor
final class LecturaCompartida {
    private var enMarcha: Task<Void, Never>?

    func lanzar(_ leer: @escaping @MainActor () async -> Void) async {
        let lectura = Task { await leer() }
        enMarcha = lectura
        await lectura.value
    }

    /// Cuántas pantallas esperan ahora mismo a la lectura en marcha. Lo miran las pruebas.
    private(set) var esperando = 0

    /// Espera a la que haya en marcha.
    func esperar() async {
        guard let enMarcha else { return }
        esperando += 1
        defer { esperando -= 1 }
        await enMarcha.value
    }
}
