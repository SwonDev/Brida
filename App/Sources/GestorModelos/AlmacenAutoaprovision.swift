//
//  AlmacenAutoaprovision.swift — emisor de eventos de la revisión automática
//
//  La app solo avisa: abrir el Estudio, elegir pestaña y quedar en reposo. El backend decide si hay
//  pasada, la coalesce entre ventanas y la ejecuta en su propio proceso. Mientras hay una en curso se
//  espera su siguiente publicación; sin pasada no hay sondeo.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenAutoaprovision {
    enum Fase: Equatable {
        case sinDato
        case revisando
        case aplazada
        case terminada(RespuestaAutoaprovision.Pasada)
        case error
    }

    /// En un proceso de pruebas no hay emisor: ninguna vista montada puede pedir una revisión real.
    static let compartido: AlmacenAutoaprovision = {
        let captura = faseDeCaptura()
        return AlmacenAutoaprovision(
            activo: captura == nil && !AlmacenBrida.esProcesoDePruebas(), fase: captura ?? .sinDato)
    }()

    private(set) var fase: Fase
    @ObservationIgnored private let cliente: BackendCliente
    @ObservationIgnored private let activo: Bool
    @ObservationIgnored private(set) var observador: Task<Void, Never>?

    init(cliente: BackendCliente = BackendCliente(), activo: Bool = true, fase: Fase = .sinDato) {
        self.cliente = cliente
        self.activo = activo
        self.fase = fase
    }

    /// Vuelve al instante: las dos órdenes se esperan fuera del hilo principal.
    /// En reposo significa sin trabajo propio y sin ningún modelo trabajando (criterio del vigilante).
    @discardableResult
    func emitir(_ motivo: MotivoAutoaprovision, ventana: String, trabajoPropio: Bool) -> Task<Void, Never>? {
        guard activo else { return nil }
        return Task {
            do {
                let modelos = try await cliente.estadoApp().modelos
                let ocioso = !trabajoPropio && !modelos.contains(where: \.trabajando)
                recibir(try await cliente.dispararAutoaprovision(motivo, ventana: ventana, ocioso: ocioso))
            } catch {
                fallar(error)
            }
        }
    }

    /// Generaciones en marcha en el Estudio.
    static var estudioTrabajando: Bool {
        AlmacenEstudio.compartido.trabajoEnCurso
            || AlmacenEstudioVoz.compartido.enviando
            || AlmacenEstudioVoz.compartido.trabajo?.terminado == false
            || AlmacenEstudio3D.compartido.enviando
            || AlmacenEstudio3D.compartido.trabajo?.terminado == false
    }

    private func recibir(_ respuesta: RespuestaAutoaprovision) {
        if respuesta.enCurso == true || respuesta.estado == "lanzado" {
            fase = .revisando
            observar(desde: respuesta.cursor ?? 0)
        } else if respuesta.estado == "aplazado" {
            fase = .aplazada
        } else {
            publicar(respuesta.ultima)
        }
    }

    private func observar(desde: Int) {
        guard observador == nil else { return }
        observador = Task {
            defer { observador = nil }
            var cursor = desde
            do {
                while !Task.isCancelled {
                    let respuesta = try await cliente.observarAutoaprovision(desde: cursor)
                    guard respuesta.enCurso == true else {
                        publicar(respuesta.ultima)
                        return
                    }
                    cursor = respuesta.cursor ?? cursor
                }
            } catch {
                fallar(error)
            }
        }
    }

    private func publicar(_ pasada: RespuestaAutoaprovision.Pasada?) {
        fase = pasada.map(Fase.terminada) ?? .sinDato
        // Lo aplicado cambia motores o runtimes: la instantánea guardada deja de valer.
        if pasada?.aplicado == true {
            NotificationCenter.default.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        }
    }

    private func fallar(_ error: any Error) {
        // El modo seguro rechaza la orden a propósito; ya lo explica su propia banda.
        fase = error as? RunnerError == .modoSeguro ? .sinDato : .error
    }

    var iconoLectura: IconoBrida? {
        guard case let .terminada(pasada) = fase, pasada.actualizacionesManuales > 0 else { return nil }
        return .actualizacionManual
    }

    /// La cabecera estrecha conserva únicamente el estado manual que debe destacar.
    var lecturaCompacta: String? {
        guard case let .terminada(pasada) = fase, pasada.actualizacionesManuales > 0 else { return nil }
        return Self.cantidad(pasada.actualizacionesManuales, singular: TextosZona02a.t("zona02a.almacenautoaprovisionswift.001"),
                             plural: TextosZona02a.t("zona02a.almacenautoaprovisionswift.008"))
    }

    /// Texto breve para la cabecera del Estudio; `nil` si aún no hay nada que contar.
    var lectura: String? {
        switch fase {
        case .sinDato: return nil
        case .revisando: return TextosZona02a.t("zona02a.almacenautoaprovisionswift.009")
        case .aplazada: return TextosZona02a.t("zona02a.almacenautoaprovisionswift.002")
        case .error: return nil   // no impide crear, y la siguiente revisión lo repite sola
        case let .terminada(pasada):
            func cuenta(_ clave: String) -> Int { pasada.resumen[clave] ?? 0 }
            var estados: [String] = []
            let sinMotor = pasada.motoresDeCrearQueFaltan
            if sinMotor > 0 {
                estados.append(sinMotor == 1 ? TextosZona02a.t("zona02a.almacenautoaprovisionswift.004")
                    : TextosZona02a.t("zona02a.almacenautoaprovisionswift.013", String(sinMotor)))
            } else if pasada.aplicado {
                estados.append(Self.cantidad(cuenta("aplicados"), singular: TextosZona02a.t("zona02a.almacenautoaprovisionswift.005"),
                                             plural: TextosZona02a.t("zona02a.almacenautoaprovisionswift.010")))
            } else {
                let omitidos = pasada.omitidosContables
                let preparadas = cuenta("pendientes") + cuenta("aplazados") + omitidos
                if preparadas > 0 {
                    estados.append(Self.cantidad(preparadas, singular: TextosZona02a.t("zona02a.almacenautoaprovisionswift.006"),
                                                 plural: TextosZona02a.t("zona02a.almacenautoaprovisionswift.011")))
                }
            }
            if let manual = lecturaCompacta {
                estados.append(manual)
            }
            // Lo que falló y no impide crear se cuenta en Motores, en su fila; aquí ni se alarma ni se dice «al día».
            if estados.isEmpty {
                return pasada.error != nil || cuenta("fallidos") > 0 ? nil : TextosZona02a.t("zona02a.almacenautoaprovisionswift.007")
            }
            return estados.joined(separator: " · ")
        }
    }

    private static func cantidad(_ n: Int, singular: String, plural: String) -> String {
        n == 1 ? TextosZona02a.t("zona02a.almacenautoaprovisionswift.012", String(describing: (singular))) : "\(n) \(plural)"
    }

    /// `--autoaprovision=<estado>` siembra el indicador en las capturas; no emite ninguna orden.
    private static func faseDeCaptura() -> Fase? {
        #if DEBUG
        switch ArgumentosCaptura.valor("autoaprovision") {
        case "vacio": return .sinDato
        case "revisando": return .revisando
        case "aplazada": return .aplazada
        case "preparada": return .terminada(.init(resumen: ["pendientes": 2]))
        case "manual": return .terminada(.init(resumen: ["version_resumen": 2, "actualizacion_manual": 1]))
        case "aplicada": return .terminada(.init(aplicado: true, resumen: ["aplicados": 1]))
        case "al-dia": return .terminada(.init())
        case "incompleta": return .terminada(.init(resumen: ["fallidos": 1]))
        case "sin-motor": return .terminada(.init(resumen: ["fallidos": 1, "sin_motor_de_crear": 1]))
        case "error": return .error
        default: return nil
        }
        #else
        return nil
        #endif
    }
}
