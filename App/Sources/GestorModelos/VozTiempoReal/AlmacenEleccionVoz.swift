//
//  AlmacenEleccionVoz.swift — qué modelos hablan y escuchan, y el banco que los mide
//
//  Lee y guarda la elección en el backend. El banco es un trabajo en segundo
//  plano: si la persona se va y vuelve, se sigue el que está en marcha.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenEleccionVoz {
    static let compartido = AlmacenEleccionVoz()

    /// Una opción del menú: automática o un modelo concreto.
    enum Seleccion: Hashable, Sendable {
        case automatica
        case modelo(String)
    }

    private(set) var opciones: OpcionesVoz?
    private(set) var banco: EstadoBancoVoz?
    private(set) var aviso: String?
    private(set) var ocupado = false

    private let cliente: BackendCliente
    private let pausa: Duration
    private var seguimiento: Task<Void, Never>?

    init(cliente: BackendCliente = BackendCliente(), pausa: Duration = .seconds(1)) {
        self.cliente = cliente
        self.pausa = pausa
    }

    var midiendo: Bool { banco.map { !$0.terminado } ?? false }

    func cargar() async {
        await actualizar { try await self.cliente.vozOpciones() }
        if let trabajo = opciones?.midiendo, seguimiento == nil { seguir(trabajo) }
    }

    func seleccion(_ uso: UsoVoz) -> Seleccion {
        guard let actual = opciones?[uso], !actual.automatico, let elegido = actual.elegido else { return .automatica }
        return .modelo(elegido.ficha.modelo)
    }

    func elegir(_ uso: UsoVoz, _ seleccion: Seleccion) async {
        let modelo: String? = if case let .modelo(id) = seleccion { id } else { nil }
        await guardar(EntradaElegirVoz(uso: uso, modelo: modelo))
    }

    /// Fijar una voz con nombre fija también su modelo: la automática puede cambiar de modelo y dejarla sin sentido.
    func elegir(voz: String) async {
        guard let modelo = opciones?.tts.elegido?.ficha.modelo else { return }
        await guardar(EntradaElegirVoz(uso: .tts, modelo: modelo, voz: voz))
    }

    /// Si la voz está en uso, el banco espera a que quede libre: nunca la corta.
    func medir() async {
        guard !midiendo, !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        aviso = nil
        banco = nil
        do {
            seguir(try await cliente.vozMedir().jobId)
        } catch {
            aviso = Self.texto(error)
        }
    }

    func cancelarMedida() async {
        guard let banco, banco.cancelable else { return }
        do {
            self.banco = try await cliente.vozBancoCancelar(jobId: banco.jobId)
        } catch {
            aviso = Self.texto(error)
        }
    }

    private func guardar(_ entrada: EntradaElegirVoz) async {
        guard !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        await actualizar { try await self.cliente.vozElegir(entrada) }
    }

    private func actualizar(_ leer: () async throws -> OpcionesVoz) async {
        do {
            opciones = try await leer()
            aviso = nil
        } catch {
            aviso = Self.texto(error)
        }
    }

    private func seguir(_ trabajo: String) {
        seguimiento?.cancel()
        seguimiento = Task { [weak self] in
            await self?.consultar(trabajo)
            self?.seguimiento = nil
        }
    }

    private func consultar(_ trabajo: String) async {
        var fallos = 0
        while !Task.isCancelled {
            do {
                let estado = try await cliente.vozBancoEstado(jobId: trabajo)
                fallos = 0
                banco = estado
                if estado.terminado {
                    await actualizar { try await self.cliente.vozOpciones() }
                    if estado.estado == "fallido" { aviso = estado.errorMensaje }
                    return
                }
            } catch {
                fallos += 1
                // Una lectura suelta puede fallar; tres seguidas ya se cuentan.
                if fallos >= 3 {
                    banco = nil
                    aviso = Self.texto(error)
                    return
                }
            }
            try? await Task.sleep(for: pausa)
        }
    }

    private static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return mensaje }
        return TextosZona02d.t("voz.eleccion.sin-respuesta")
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo para capturas: opciones y banco sintéticos, sin backend.
    func sembrar(opciones: OpcionesVoz?, banco: EstadoBancoVoz?) {
        self.opciones = opciones
        self.banco = banco
    }
#endif
}
