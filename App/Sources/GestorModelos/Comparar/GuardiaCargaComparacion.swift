//
//  GuardiaCargaComparacion.swift — reglas de carga y comprobación de RAM
//
//  Solo los modelos ya cargados o servidos por el gateway pueden consultarse sin
//  confirmación. Cargar cualquier otro exige confirmación explícita con memoria
//  estimada y aviso de servicios compartidos. Nunca se cargan varios modelos
//  pesados a la vez sin comprobar la RAM disponible.
//

import Foundation
import GestorModelosCore

/// Información de un modelo que habría que cargar antes de comparar.
struct ModeloPendienteCargaComparacion: Equatable, Sendable, Identifiable {
    let id: String
    let nombre: String
    let memoriaEstimadaGib: Double?
    let motor: String?

    var esPesado: Bool {
        guard let memoriaEstimadaGib else { return true }
        return memoriaEstimadaGib >= GuardiaCargaComparacion.umbralModeloPesadoGib
    }
}

/// Solicitud de confirmación explícita para cargar modelos no cargados/servidos.
struct ConfirmacionCargaComparacion: Equatable, Sendable {
    let modelos: [ModeloPendienteCargaComparacion]
    let memoriaTotalEstimadaGib: Double?
    let ramDisponibleGib: Double?
    let serviciosCompartidos: [String]

    var avisoServiciosCompartidos: String {
        if serviciosCompartidos.isEmpty {
            return TextosZona02a.t("zona02a.compararguardiacargacomparacions.001")
        }
        let lista = serviciosCompartidos.joined(separator: ", ")
        return TextosZona02a.t("zona02a.compararguardiacargacomparacions.002", String(describing: (lista)))
    }
}

/// Bloqueo cuando no es seguro cargar varios modelos pesados a la vez o falta RAM.
struct BloqueoRAMComparacion: Equatable, Sendable {
    let motivo: String
    let memoriaNecesariaGib: Double?
    let ramDisponibleGib: Double?
}

/// Resultado de evaluar las columnas elegidas antes de enviar un prompt.
enum EvaluacionCargaComparacion: Equatable, Sendable {
    case listo
    case requiereConfirmacion(ConfirmacionCargaComparacion)
    case bloqueadoPorRAM(BloqueoRAMComparacion)
}

enum GuardiaCargaComparacion {
    /// A partir de 8 GiB se considera un modelo pesado para carga simultánea.
    static let umbralModeloPesadoGib: Double = 8.0
    /// Margen de seguridad mínimo para el sistema operativo al cargar modelos.
    static let margenSeguridadGib: Double = 4.0

    struct EntradaModelo: Equatable, Sendable {
        let id: String
        let nombre: String
        let activo: Bool
        let memoriaPrevistaGib: Double?
        let motor: String?
    }

    static func evaluar(
        modelosSeleccionados: [String],
        modelosGateway: Set<String>,
        inventario: [EntradaModelo],
        ramDisponibleGib: Double?,
        serviciosCompartidos: [String]
    ) -> EvaluacionCargaComparacion {
        let porID = Dictionary(inventario.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        let modelosCargados = Set(inventario.filter(\.activo).map(\.id))

        // Deduplica modelos repetidos en varias columnas (p. ej. mismo modelo con dos perfiles).
        var vistos = Set<String>()
        var pendientes: [ModeloPendienteCargaComparacion] = []

        for modeloId in modelosSeleccionados {
            let limpio = modeloId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !limpio.isEmpty, vistos.insert(limpio).inserted else { continue }
            if modelosCargados.contains(limpio) || modelosGateway.contains(limpio) {
                continue
            }
            let entrada = porID[limpio]
            pendientes.append(ModeloPendienteCargaComparacion(
                id: limpio,
                nombre: entrada?.nombre ?? NombreModelo.presentable(limpio),
                memoriaEstimadaGib: entrada?.memoriaPrevistaGib,
                motor: entrada?.motor
            ))
        }

        if pendientes.isEmpty {
            return .listo
        }

        let todasTienenEstimacion = pendientes.allSatisfy { $0.memoriaEstimadaGib != nil }
        let memoriaTotal: Double? = todasTienenEstimacion
            ? pendientes.reduce(0.0) { $0 + ($1.memoriaEstimadaGib ?? 0) }
            : nil

        let pesados = pendientes.filter(\.esPesado)

        // Regla: nunca se cargan varios modelos pesados a la vez sin comprobar la RAM.
        if pesados.count >= 2 {
            guard let ramLibre = ramDisponibleGib, let total = memoriaTotal else {
                return .bloqueadoPorRAM(BloqueoRAMComparacion(
                    motivo: TextosZona02a.t("zona02a.compararguardiacargacomparacions.003"),
                    memoriaNecesariaGib: memoriaTotal,
                    ramDisponibleGib: ramDisponibleGib
                ))
            }
            if total + margenSeguridadGib > ramLibre {
                return .bloqueadoPorRAM(BloqueoRAMComparacion(
                    motivo: TextosZona02a.t("zona02a.compararguardiacargacomparacions.004", String(describing: (pesados.count)), String(describing: (FormatoNumeros.gib(total))), String(describing: (FormatoNumeros.gib(margenSeguridadGib))), String(describing: (FormatoNumeros.gib(ramLibre)))),
                    memoriaNecesariaGib: total,
                    ramDisponibleGib: ramLibre
                ))
            }
        }

        // Incluso con un único modelo o combinación mixta, si conocemos ambas cifras y no cabe, bloquea.
        if let ramLibre = ramDisponibleGib, let total = memoriaTotal, total + margenSeguridadGib > ramLibre {
            return .bloqueadoPorRAM(BloqueoRAMComparacion(
                motivo: TextosZona02a.t("zona02a.compararguardiacargacomparacions.005", String(describing: (FormatoNumeros.gib(total))), String(describing: (FormatoNumeros.gib(ramLibre)))),
                memoriaNecesariaGib: total,
                ramDisponibleGib: ramLibre
            ))
        }

        return .requiereConfirmacion(ConfirmacionCargaComparacion(
            modelos: pendientes,
            memoriaTotalEstimadaGib: memoriaTotal,
            ramDisponibleGib: ramDisponibleGib,
            serviciosCompartidos: serviciosCompartidos
        ))
    }
}
