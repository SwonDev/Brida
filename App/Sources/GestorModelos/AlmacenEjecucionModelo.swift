//
//  AlmacenEjecucionModelo.swift — ejecutar un modelo sin motor propio: entradas, permiso y resultado
//
//  Lo que se puede ejecutar, lo que pide y lo que devuelve lo dice el backend. Aquí solo se recogen las
//  entradas, se firma el permiso cuando el repositorio trae código y se sigue la ejecución hasta su final.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenEjecucionModelo {
    let repo: String

    private(set) var modelo: ModeloEjecutable?
    private(set) var trabajo: TrabajoModelo?
    /// Lo último que falló, ya redactado para la persona.
    private(set) var error: String?
    /// Hay una petición en vuelo: los botones esperan a que responda.
    private(set) var ocupado = false
    var textos: [String: String] = [:]
    var archivos: [String: URL] = [:]
    /// La imagen con la que se pidió la ejecución que se muestra: la elegida puede ser ya otra.
    private(set) var imagenEjecutada: URL?

    private let cliente: any ClienteEjecucionModelo
    private let firmador: any FirmadorConfirmacionesBrida
    private let intervalo: Duration
    @ObservationIgnored private var seguimiento: Task<Void, Never>?

    init(repo: String, cliente: any ClienteEjecucionModelo, firmador: any FirmadorConfirmacionesBrida,
         intervalo: Duration = .seconds(1)) {
        self.repo = repo
        self.cliente = cliente
        self.firmador = firmador
        self.intervalo = intervalo
    }

    var enMarcha: Bool { trabajo.map { !$0.terminado } ?? false }

    var puedeEjecutar: Bool {
        guard let modelo, modelo.estado == .lista, !ocupado, !enMarcha else { return false }
        return (modelo.entradas ?? []).allSatisfy { !$0.obligatoria || valor(de: $0) != nil }
    }

    /// Los nombres escritos en una entrada de lista, uno por línea o separados por comas.
    static func lista(_ texto: String) -> [String] {
        texto.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func valor(de entrada: EntradaModelo) -> ValorEntradaModelo? {
        switch entrada.tipo {
        case .texto:
            let texto = textos[entrada.nombre] ?? ""
            return texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .texto(texto)
        case .listaTextos:
            let valores = Self.lista(textos[entrada.nombre] ?? "")
            return valores.isEmpty ? nil : .lista(valores)
        case .imagen, .audio:
            return archivos[entrada.nombre].map { .texto($0.path) }
        }
    }

    func cargar() async {
        await pedir { [self] in
            let respuesta = try await cliente.verModelo(repo)
            modelo = respuesta.modelo ?? modelo
            if let reciente = respuesta.trabajo {
                if reciente.id != trabajo?.id { imagenEjecutada = nil }   // la pidió otro: no se sabe con qué imagen
                trabajo = reciente
            }
            return respuesta.error
        }
        if let trabajo, !trabajo.terminado { seguir(trabajo.id) }
    }

    func ejecutar() async {
        guard puedeEjecutar, let entradas = modelo?.entradas else { return }
        let valores = Dictionary(uniqueKeysWithValues: entradas.compactMap { entrada in
            valor(de: entrada).map { (entrada.nombre, $0) }
        })
        trabajo = nil
        imagenEjecutada = archivos["imagen"]
        await pedir { [self] in
            let respuesta = try await cliente.iniciarEjecucion(PeticionEjecucionModelo(repo: repo, entradas: valores))
            trabajo = respuesta.trabajo
            return respuesta.error
        }
        if let trabajo, !trabajo.terminado { seguir(trabajo.id) }
    }

    func cancelar() async {
        guard let trabajo, !trabajo.terminado else { return }
        await pedir { [self] in
            let respuesta = try await cliente.cancelarEjecucion(trabajo.id)
            self.trabajo = respuesta.trabajo ?? trabajo
            return respuesta.error
        }
    }

    /// Permite el código que se está mostrando: se firma su huella, así que un archivo distinto pide otro permiso.
    func autorizar(_ humana: ConfirmacionHumana) async {
        guard let huella = modelo?.codigo?.huella else { return }
        await pedir { [self] in
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.modeloAutorizarCodigo.rawValue, huella: huella, confirmacion: humana)
            let respuesta = try await cliente.autorizarCodigo(
                PeticionAutorizarCodigo(repo: repo, huella: huella, firma: firma))
            modelo = respuesta.modelo ?? modelo
            return respuesta.error
        }
    }

    func revocar() async {
        await pedir { [self] in
            let respuesta = try await cliente.revocarCodigo(repo)
            modelo = respuesta.modelo ?? modelo
            return respuesta.error
        }
    }

    /// Al cerrar la hoja se deja de preguntar; la ejecución sigue y al volver a abrirla se retoma.
    func dejarDeSeguir() {
        seguimiento?.cancel()
        seguimiento = nil
    }

    private func pedir(_ peticion: () async throws -> ErrorModeloEjecucion?) async {
        guard !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        do {
            error = try await peticion()?.mensaje
        } catch {
            self.error = ErrorLegible.causa(error)
        }
    }

    private func seguir(_ id: String) {
        dejarDeSeguir()
        seguimiento = Task { [weak self, intervalo] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: intervalo) } catch { return }
                guard let self else { return }
                let nuevo: TrabajoModelo?
                do {
                    nuevo = try await self.cliente.estadoEjecucion(id).trabajo
                } catch {
                    // Un fallo de transporte no corta el seguimiento: la siguiente lectura lo resuelve.
                    continue
                }
                guard !Task.isCancelled else { return }
                guard let nuevo else { continue }
                self.trabajo = nuevo
                if nuevo.terminado {
                    // La primera ejecución buena, o una cuarentena, cambian lo que dice la ficha.
                    do {
                        if let modelo = try await self.cliente.verModelo(self.repo).modelo { self.modelo = modelo }
                    } catch {
                        // El trabajo ya dice cómo acabó; la ficha se queda con lo último leído.
                    }
                    return
                }
            }
        }
    }
}
