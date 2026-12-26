//
//  AlmacenServicios.swift — servicios y motores de decisión/embeddings
//
//  Solo lectura. Los servicios salen de la lectura común de lo que está en marcha
//  (`AlmacenApp.estadoVigente`), así que cambian con ella; aquí solo se piden los motores. Ningún servicio se arranca, se
//  instala ni se reinicia desde la app.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseServicios: Sendable, Equatable {
    case inicial, cargando, listo, vacio, error
}

private enum ResultadoCargaServicios: Sendable {
    case estado
    case motores(RespuestaMotores)
    case falloEstado(Error)
    case falloMotores(Error)
}

@Observable
@MainActor
final class AlmacenServicios {
    private weak var app: AlmacenApp?

    var fase: FaseServicios = .inicial
    var servicios: [ModeloServicio] { app?.estadoVigente?.serviciosB21 ?? [] }
    var motores: [MotorCatalogo] = []
    var errorTexto: String?
    var completandoLecturas = false
    /// Falta parte de la primera lectura. En las siguientes no se anuncia nada: lo de antes sigue a la vista.
    private(set) var estrenando = true

    func cargar(con app: AlmacenApp, seccion: String? = nil) async {
        self.app = app
        guard !completandoLecturas else { return }
        // Lo ya leído sigue a la vista mientras llega lo nuevo.
        if motores.isEmpty { fase = .cargando }
        errorTexto = nil
        completandoLecturas = true
        var correctas = 0
        var errores: [String] = []
        var marcoParcial = false

        // Son lecturas independientes: procesamos cada respuesta al llegar para
        // que el panel muestre servicios o motores antes de completar la otra.
        await withTaskGroup(of: ResultadoCargaServicios.self) { grupo in
            grupo.addTask {
                do { _ = try await app.estadoDeAhora(); return .estado }
                catch { return .falloEstado(error) }
            }
            grupo.addTask {
                do { return .motores(try await app.motoresDeAhora()) }
                catch { return .falloMotores(error) }
            }

            for await resultado in grupo {
                switch resultado {
                case .estado:
                    correctas += 1
                case .motores(let respuesta):
                    if case let .fallo(_, mensaje) = respuesta.error {
                        errores.append(mensaje)
                    } else {
                        motores = respuesta.motores
                        correctas += 1
                    }
                case .falloEstado(let error), .falloMotores(let error):
                    errores.append(Self.texto(error))
                }

                let hayDatosVisibles = !servicios.isEmpty || !motoresRelevantes.isEmpty
                if hayDatosVisibles, let seccion, !marcoParcial {
                    MedicionArranque.registrar("datos-parciales", seccion: seccion, origen: "backend-paralelo")
                    marcoParcial = true
                }
                if hayDatosVisibles { fase = .listo }
            }
        }

        completandoLecturas = false
        if errores.isEmpty { estrenando = false }
        errorTexto = errores.first
        if correctas == 0 { fase = .error }
        else if !servicios.isEmpty || !motores.isEmpty { fase = .listo }
        else if errores.isEmpty { fase = .vacio }
        else { fase = .error }
    }

    /// Motores declarados como servicio o experimental por `modelos-servicios`.
    var motoresRelevantes: [MotorCatalogo] {
        motores.filter { $0.esServicioB21 || $0.esExperimentalB21 }
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacenserviciosb21swift.004")
            }
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenserviciosb21swift.001")
            case .contratoInvalido: return TextosZona02a.t("zona02a.almacenserviciosb21swift.002")
            default: return TextosZona02a.t("zona02a.almacenserviciosb21swift.003")
            }
        }
        return TextosZona02a.t("zona02a.almacenserviciosb21swift.005")
    }
}
