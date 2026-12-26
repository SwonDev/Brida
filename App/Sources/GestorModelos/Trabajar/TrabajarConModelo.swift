//
//  TrabajarConModelo.swift — «Trabajar con él» desde el Inventario, la ficha y la paleta
//

import GestorModelosCore

@MainActor
enum TrabajarConModelo {
    /// Sin el terminal de Brida, estas entradas no salen.
    static var disponible: Bool { AlmacenTrabajar.compartido != nil }

    /// En el terminal que eligió la persona: la sección «Trabajar» o, fuera de Brida, OMP con ese modelo. Fuera tarda unos segundos, así
    /// que dónde se ha abierto, o por qué no, sale en el aviso de la ventana.
    static func abrir(_ modelo: String, terminal: TerminalElegido, estado: EstadoSecciones, cliente: BackendCliente) {
        if terminal == .brida, estado.abrirTrabajar(PeticionTrabajar(modelo: modelo), origen: .brida) { return }
        Task {
            do {
                let sitio = try await AperturaPrograma(terminal: terminal).abrirPrincipal(modelo: modelo, cliente: cliente)
                RegistroEnviosA.compartido.registrar(sitio.texto("OMP"))
            } catch {
                RegistroEnviosA.compartido.registrar(error.localizedDescription, error: true)
            }
        }
    }
}
