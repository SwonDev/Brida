//
//  GeneracionEfimeraVista.swift — acciones de guardado y descarte. Reutiliza
//  los controles y la hoja firmada de Brida existentes.
//

import Foundation
import GestorModelosCore
import SwiftUI

enum AccionGeneracionEfimera: String, Identifiable, Sendable, Equatable {
    case guardar, descartar
    var id: String { rawValue }
    var verboFirmable: String { "generar.\(rawValue)" }
    var titulo: String { self == .guardar ? TextosZona02b.texto("zona02b.generacionefimeravistaswift.001") : TextosZona02b.texto("zona02b.generacionefimeravistaswift.002") }
}

nonisolated enum GeneracionEfimeraEdicion {
    static func permiteGestion(efimero: Bool, guardada: Bool, descartada: Bool,
                               terminada: Bool, salidaDisponible: Bool,
                               huella: String?) -> Bool {
        efimero && !guardada && !descartada && terminada && salidaDisponible
            && huella.map { !$0.isEmpty } == true
    }
}

/// Lo creado sin guardar vive un día desde que se terminó. El plazo es el del servicio (`VIDA_EFIMERA_S`).
nonisolated enum CaducidadEfimera {
    static let vida: TimeInterval = 24 * 3600

    /// La hora a la que se terminó es la del archivo que se creó.
    static func fecha(archivo: String?) -> Date? {
        guard let archivo, let atributos = try? FileManager.default.attributesOfItem(atPath: archivo),
              let terminado = atributos[.modificationDate] as? Date else { return nil }
        return terminado.addingTimeInterval(vida)
    }

    /// «Sin guardar · se borra en 23 h 40 min». Sin saber la hora no se inventa cuánto queda.
    @MainActor
    static func texto(_ caduca: Date?, ahora: Date) -> String {
        guard let caduca else { return TextosZona02b.texto("zona02b.generacionefimeravistaswift.007") }
        let minutos = Int(caduca.timeIntervalSince(ahora) / 60)
        guard minutos > 0 else { return TextosZona02b.texto("zona02b.generacionefimera.pronto") }
        let queda = Duration.seconds(minutos * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated).locale(IdiomaApp.localeActiva))
        return TextosZona02b.texto("zona02b.generacionefimera.queda", [queda])
    }
}

/// Descarte que espera confirmación: borra lo creado y no se puede deshacer.
struct SolicitudGeneracionEfimera: Identifiable {
    let jobId: String
    let huella: String
    var id: String { jobId }
}

struct AccionesGeneracionEfimeraVista: View {
    let jobId: String
    let efimero: Bool
    let guardada: Bool
    let terminada: Bool
    let salidaDisponible: Bool
    let huella: String?
    let ocupado: Bool
    let error: String?
    /// Cuándo la borra el servicio si nadie la guarda.
    var caduca: Date? = nil
    let confirmar: (AccionGeneracionEfimera, ConfirmacionHumana) async -> Void

    @State private var solicitud: SolicitudGeneracionEfimera?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioTarjeta) { estado; botones }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) { estado; botones }
            }
            if let error, !error.isEmpty {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .hojaBrida(item: $solicitud, titulo: AccionGeneracionEfimera.descartar.titulo) { seleccion in
            ConfirmacionGeneracionEfimeraVista(solicitud: seleccion) { confirmacion in
                await confirmar(.descartar, confirmacion)
                solicitud = nil
            }
        }
    }

    private var estado: some View {
        HStack(spacing: Estilo.espacioControl) {
            if !salidaDisponible {
                InsigniaBrida(TextosZona02b.texto("zona02b.generacionefimeravistaswift.004"), tono: .neutro)
            } else if guardada || !efimero {
                InsigniaBrida(TextosZona02b.texto(efimero ? "zona02b.generacionefimeravistaswift.005" : "zona02b.generacionefimeravistaswift.006"), tono: .activo)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { reloj in
                    InsigniaBrida(CaducidadEfimera.texto(caduca, ahora: reloj.date), tono: .aviso)
                }
            }
            if ocupado {
                Text(TextosZona02b.texto("zona02b.generacionefimeravistaswift.008"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    @ViewBuilder
    private var botones: some View {
        if GeneracionEfimeraEdicion.permiteGestion(
            efimero: efimero, guardada: guardada, descartada: false,
            terminada: terminada, salidaDisponible: salidaDisponible, huella: huella
        ), let huella {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.generacionefimeravistaswift.009")) {
                    // Guardar no pierde nada: no pregunta.
                    Task {
                        await confirmar(.guardar, .trasClicExplicito(
                            accion: AccionGeneracionEfimera.guardar.verboFirmable, huella: huella))
                    }
                }
                .accessibilityIdentifier("estudio.guardar")
                Button(TextosZona02b.texto("zona02b.generacionefimeravistaswift.010")) {
                    solicitud = SolicitudGeneracionEfimera(jobId: jobId, huella: huella)
                }
                .accessibilityIdentifier("estudio.descartar")
            }
            .buttonStyle(.bridaSecundario)
            .disabled(ocupado)
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02b.texto("zona02b.generacionefimeravistaswift.011"))
        }
    }
}

struct ConfirmacionGeneracionEfimeraVista: View {
    @Environment(\.cerrarBrida) private var dismiss
    let solicitud: SolicitudGeneracionEfimera
    let confirmar: (ConfirmacionHumana) async -> Void
    @State private var enCurso = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(AccionGeneracionEfimera.descartar.titulo).font(Estilo.encabezado)
                .accessibilityAddTraits(.isHeader)
            Text(TextosZona02b.texto("zona02b.generacionefimeravistaswift.015"))
                .font(Estilo.cuerpo).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02b.texto("zona02b.generacionefimeravistaswift.017")) { dismiss() }.buttonStyle(.bridaSecundario)
                    .disabled(enCurso)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.generacionefimeravistaswift.017"))
                if enCurso {
                    Text(TextosZona02b.texto("zona02b.generacionefimeravistaswift.008"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer()
                Button(TextosZona02b.texto("zona02b.generacionefimeravistaswift.010")) {
                    guard !enCurso else { return }
                    enCurso = true
                    Task {
                        await confirmar(.trasClicExplicito(
                            accion: AccionGeneracionEfimera.descartar.verboFirmable, huella: solicitud.huella))
                        enCurso = false
                        dismiss()
                    }
                }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                .disabled(enCurso)
                .accessibilityLabel(TextosZona02b.texto("zona02b.generacionefimeravistaswift.019"))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 360, idealWidth: 420)
        // Sin etiqueta en el contenedor: se propagaba a los dos botones y VoiceOver
        // no distinguía la acción destructiva. El grupo lo nombra `MarcoCapa`.
    }
}
