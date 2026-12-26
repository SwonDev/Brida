//
//  AlmacenPrueba.swift — prueba y benchmark con fixtures
//
//  Nada se lanza al abrir la ficha: la persona pulsa «Probar» o «Benchmark». El
//  trabajo se consulta solo mientras sigue activo y el observador se cancela al
//  terminalizar, al fallar o al salir de la vista.
//

import Foundation
import GestorModelosCore
import Observation

enum FasePrueba: Sendable, Equatable {
    case inicial
    case lanzando
    case enCurso
    case listo
    case cancelado
    case error
    /// El backend terminó sin publicar resultado ni motivo: no se inventa uno.
    case vacio
}

@Observable
@MainActor
final class AlmacenPrueba {
    let acciones = AccionesEnVuelo()
    private let cliente: BackendCliente

    var fase: FasePrueba = .inicial
    var resultado: ResultadoPruebaModelo?
    var errorTexto: String?
    var jobId: String?
    var progreso: ProgresoTrabajo?
    var cancelable = false
    var intervaloObservador: TimeInterval = 2

    private var observador: Task<Void, Never>?
    private var lanzando = false
    private var generacion = 0

    var observadorActivo: Bool { observador != nil }

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    /// Lista cerrada de tipos y fixtures: nunca texto libre ni rutas.
    static func tiposValidos(_ tipo: String, accion: String, pruebaId: String) -> Bool {
        ["embeddings", "decision"].contains(tipo)
            && ["probar", "benchmark"].contains(accion)
            && ["embedding-pares-v1", "decision-ruta-v1"].contains(pruebaId)
    }

    func probar(tipo: String, accion: String, motorId: String, pruebaId: String,
                modelo: String? = nil, repeticiones: Int? = nil) async {
        guard !lanzando, Self.tiposValidos(tipo, accion: accion, pruebaId: pruebaId) else { return }
        lanzando = true
        defer { lanzando = false }
        generacion += 1
        let generacion = self.generacion
        fase = .lanzando
        resultado = nil
        errorTexto = nil
        jobId = nil
        progreso = nil
        detenerObservador()
        let opciones = OpcionesPrueba(repeticiones: repeticiones.map { min(30, max(1, $0)) })
        let entrada = EntradaPruebaModelo(tipo: tipo, accion: accion, motorId: motorId,
                                          pruebaId: pruebaId, modelo: modelo, opciones: opciones)
        do {
            let respuesta = try await cliente.modeloProbar(entrada)
            guard generacion == self.generacion else { return }
            guard let id = respuesta.jobId, !id.isEmpty else {
                errorTexto = TextosZona02a.t("zona02a.almacenpruebab21swift.001")
                fase = .error
                return
            }
            jobId = id
            progreso = respuesta.progreso
            cancelable = respuesta.cancelable ?? false
            aplicar(respuesta)
            if fase == .enCurso { iniciarObservador() }
        } catch {
            guard generacion == self.generacion else { return }
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Consulta puntual: la llama el observador o la persona, nunca un temporizador libre.
    func consultar() async {
        guard let jobId else { return }
        do {
            let respuesta = try await cliente.estadoTrabajo(jobId: jobId)
            aplicar(respuesta)
            if fase != .enCurso { detenerObservador() }
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
            detenerObservador()
        }
    }

    func cancelar() async {
        guard cancelable, let jobId else { return }
        await acciones.unaVez(jobId) {
            detenerObservador()
            errorTexto = nil
            do {
                aplicar(try await cliente.cancelarMantenimiento(jobId: jobId))
            } catch {
                errorTexto = TextosZona02a.t("zona02a.almacenappautopilotoswift.015", ErrorLegible.causaEnFrase(error))
            }
            // Si sigue en marcha, o se está parando, hay que seguir mirando cómo acaba.
            reeniciarObservadorSiActivo()
        }
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    func reeniciarObservadorSiActivo() {
        guard fase == .enCurso, jobId != nil, observador == nil else { return }
        iniciarObservador()
    }

    private func aplicar(_ respuesta: RespuestaPruebaModelo) {
        progreso = respuesta.progreso
        cancelable = respuesta.cancelable ?? false
        if let resultado = respuesta.resultado {
            self.resultado = resultado
            fase = .listo
            detenerObservador()
            return
        }
        aplicar(estado: respuesta.estado, error: respuesta.error)
    }

    /// `trabajo estado|cancelar` devuelve el DTO `trabajo` genérico, sin
    /// resultado.
    private func aplicar(_ respuesta: RespuestaTrabajo) {
        progreso = respuesta.progreso
        cancelable = respuesta.cancelable ?? false
        aplicar(estado: respuesta.estado.rawValue, error: respuesta.error)
    }

    private func aplicar(estado: String, error: ErrorContrato) {
        switch estado {
        case "completado", "finalizado":
            fase = .vacio
            detenerObservador()
        case "cancelado":
            fase = .cancelado
            detenerObservador()
        case "fallido", "error":
            if case let .fallo(_, mensaje) = error { errorTexto = mensaje }
            else { errorTexto = TextosZona02a.t("zona02a.almacenpruebab21swift.002") }
            fase = .error
            detenerObservador()
        default:
            fase = .enCurso
        }
    }

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            while let self, !Task.isCancelled, self.fase == .enCurso {
                do {
                    try await Task.sleep(for: .seconds(self.intervaloObservador))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self.consultar()
            }
        }
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacenpruebab21swift.003")
            }
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenpruebab21swift.004")
            case .cancelado: return TextosZona02a.t("zona02a.almacenpruebab21swift.005")
            case .contratoInvalido: return TextosZona02a.t("zona02a.almacenpruebab21swift.006")
            case .codigoSalida(let codigo): return TextosZona02a.t("zona02a.almacenpruebab21swift.007", String(describing: (codigo)))
            default: return TextosZona02a.t("zona02a.almacenpruebab21swift.008")
            }
        }
        return TextosZona02a.t("zona02a.almacenpruebab21swift.009")
    }
}
