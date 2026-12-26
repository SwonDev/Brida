//
//  PieGuardarEstudio.swift — «Guardar» y «Descartar», siempre a la vista al terminar una creación
//
//  Va sobre la franja de crear y se mide con ella: el lienzo termina justo encima, y ningún resultado, por alto que sea,
//  se lleva los botones fuera de la ventana.
//

import SwiftUI

/// Lo que se acaba de crear en la pestaña que se ve: si está guardado y, si no, qué hacer con ello.
struct SalidaPorGuardar: Equatable {
    let jobId: String
    /// Falso si se guarda todo solo: entonces solo se dice que está guardada.
    let efimero: Bool
    let guardada: Bool
    let salidaDisponible: Bool
    let huella: String?
    /// Cuándo se borra sola si no se guarda.
    var caduca: Date? = nil

    /// `nil` si no se acaba de crear nada, si ya se descartó o si se está viendo otra creación.
    @MainActor
    init?(_ modalidad: ModalidadEstudio, estudio: AlmacenEstudio, voz: AlmacenEstudioVoz, tresD: AlmacenEstudio3D) {
        switch modalidad {
        case .texto: return nil
        case .voz:
            guard let t = voz.trabajo, t.estado == "completado", t.aplazado == nil, !t.descartada,
                  voz.seleccionGaleria == nil || voz.seleccionGaleria == t.jobId else { return nil }
            (jobId, efimero, guardada, salidaDisponible, huella, caduca) = (t.jobId, t.efimero, t.guardada, !t.salidas.isEmpty, t.efimeraHuella,
                CaducidadEfimera.fecha(archivo: t.salidas.first))
        case .tresD:
            guard let t = tresD.trabajo, t.estado == "completado", t.aplazado == nil, !t.descartada,
                  tresD.seleccionGaleria == nil || tresD.seleccionGaleria == t.jobId else { return nil }
            (jobId, efimero, guardada, salidaDisponible, huella, caduca) = (t.jobId, t.efimero, t.guardada, !t.salidas.isEmpty, t.efimeraHuella,
                CaducidadEfimera.fecha(archivo: t.salidas.first))
        case .imagen, .video, .musica, .sfx, .audio:
            let elegida = switch modalidad {
            case .imagen: estudio.seleccionGaleria
            case .video: estudio.videoSeleccionado
            default: String?.none
            }
            guard let t = estudio.trabajo, t.modalidad == modalidad, t.estado == .completado, t.aplazado == nil, !t.descartada,
                  elegida == nil || elegida == t.jobId else { return nil }
            (jobId, efimero, guardada, salidaDisponible, huella, caduca) = (t.jobId, t.efimero, t.guardada, !t.salidas.isEmpty, t.efimeraHuella,
                CaducidadEfimera.fecha(archivo: t.salidas.first))
        }
    }
}

struct PieGuardarEstudio: View {
    let salida: SalidaPorGuardar
    let ocupado: Bool
    let error: String?
    let gestionar: (AccionGeneracionEfimera, ConfirmacionHumana) async -> Void

    var body: some View {
        VStack(spacing: 0) {
            ReglaBrida(color: Estilo.lineaFuerte)
            AccionesGeneracionEfimeraVista(
                jobId: salida.jobId, efimero: salida.efimero, guardada: salida.guardada, terminada: true,
                salidaDisponible: salida.salidaDisponible, huella: salida.huella, ocupado: ocupado, error: error,
                caduca: salida.caduca, confirmar: gestionar)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.vertical, Estilo.espacioControl)
        }
        .sinDibujoDetras(hastaElBorde: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("estudio.pie-guardar")
    }
}
