//
//  ConfirmacionAccionVista.swift — hoja común para acciones y firmas locales.
//
//  La hoja solo devuelve el clic explícito. La acción y la firma se ejecutan
//  después, contra la huella que el backend acaba de preparar.
//

import GestorModelosCore
import SwiftUI

private struct DatosHojaConfirmacion {
    let operacion: OperacionModelo?
    let titulo: String
    let modeloId: String
    let resumen: String
    let efectos: [String]
    let persistente: Bool
    let accionFirmable: String?
    let huella: String?
    var interrumpir: [CorteModelo] = []
    var consecuencia: String?
    var ademas: [String] = []
}

struct ConfirmacionAccionVista: View {
    @Environment(\.cerrarBrida) private var dismiss
    @State private var acciones = AccionesEnVuelo()
    private let datos: DatosHojaConfirmacion
    let confirmar: (ConfirmacionHumana) async -> Void

    init(solicitud: SolicitudConfirmacion, confirmar: @escaping (ConfirmacionHumana) async -> Void) {
        datos = DatosHojaConfirmacion(
            operacion: solicitud.operacion,
            titulo: solicitud.operacion.titulo,
            modeloId: solicitud.modeloId,
            resumen: solicitud.resumen,
            efectos: solicitud.efectos,
            persistente: solicitud.persistente,
            accionFirmable: AccionFirmableBrida.ajuste(solicitud.operacion),
            huella: solicitud.huella,
            interrumpir: solicitud.interrumpir,
            consecuencia: solicitud.consecuencia,
            ademas: solicitud.ademas
        )
        self.confirmar = confirmar
    }

    init(calibracion: RespuestaCalibracionMemoria,
         confirmar: @escaping (ConfirmacionHumana) async -> Void) {
        datos = DatosHojaConfirmacion(
            operacion: nil,
            titulo: TextosZona02a.t("zona02a.confirmacionaccionvistaswift.001"),
            modeloId: calibracion.modelo ?? TextosZona02a.t("calibracion.modelo-sin-identificar"),
            resumen: TextosZona02a.t("calibracion.resumen", calibracion.contextos.map(FormatoNumeros.contexto).joined(separator: ", ")),
            efectos: calibracion.efectos,
            persistente: false,
            accionFirmable: AccionFirmableBrida.memoriaCalibrar.rawValue,
            huella: calibracion.confirmacion?.huella
        )
        self.confirmar = confirmar
    }

    var body: some View {
        if datos.interrumpir.isEmpty { habitual } else { corte }
    }

    /// Parar o reiniciar un modelo que alguien usa: a quién se le corta y qué pierde, sin nada más que leer.
    private var corte: some View {
        let reinicia = datos.operacion == .reiniciar
        return VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02a.t(reinicia ? "confirmar.corte.reiniciar-titulo" : "confirmar.corte.parar-titulo",
                                 NombreModelo.visible(datos.modeloId).nombre))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(datos.interrumpir, id: \.mensaje) { Text($0.mensaje) }
            }
            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            .fixedSize(horizontal: false, vertical: true)
            ForEach([datos.consecuencia].compactMap(\.self) + datos.ademas, id: \.self) { pierde in
                Text(pierde)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) { dismiss() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                    .disabled(acciones.enVuelo("confirmar"))
                Button(TextosZona02a.t(reinicia ? "confirmar.corte.reiniciar" : "confirmar.corte.parar")) { aceptar() }
                    .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                    .disabled(sinPoderConfirmar)
            }
            .padding(.top, Estilo.espacioMicro)
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 360, idealWidth: 420, alignment: .leading)
    }

    private var sinPoderConfirmar: Bool {
        acciones.enVuelo("confirmar") || (datos.accionFirmable != nil && (datos.huella?.isEmpty != false))
    }

    private func aceptar() {
        Task {
            let humana = ConfirmacionHumana.trasClicExplicito(accion: datos.accionFirmable ?? "", huella: datos.huella ?? "")
            await acciones.unaVez("confirmar") {
                await confirmar(humana)
                // Una acción de modelo la cierra su flujo, que puede tener que volver a preguntar en esta misma hoja.
                if datos.operacion == nil { dismiss() }
            }
        }
    }

    private var habitual: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02a.t("confirmar.accion.titulo", datos.titulo.lowercased()))
                .font(Estilo.encabezado)
                .accessibilityAddTraits(.isHeader)
            Text(NombreModelo.visible(datos.modeloId).nombre)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .tooltipBrida(datos.modeloId)
            Text(datos.resumen).font(Estilo.cuerpo)

            if datos.persistente {
                Text(TextosZona02a.t("confirmar.accion.persistente"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else if datos.accionFirmable == AccionFirmableBrida.memoriaCalibrar.rawValue {
                Text(TextosZona02a.t("confirmar.accion.calibrar"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else if datos.accionFirmable?.hasPrefix("modelo.") == true {
                Text(TextosZona02a.t("confirmar.accion.local-firmada"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                Text(TextosZona02a.t("confirmar.accion.local"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }

            if !datos.efectos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(TextosZona02a.t("zona02a.confirmacionaccionvistaswift.002")).font(Estilo.mono(13))
                    ForEach(datos.efectos, id: \.self) { efecto in
                        Text(efecto).font(Estilo.ayuda)
                    }
                }
            }

            HStack {
                Button(TextosZona02a.t("comun.cancelar")) { dismiss() }
                    .disabled(acciones.enVuelo("confirmar"))
                    .accessibilityLabel(TextosZona02a.t("comun.cancelar"))
                Spacer()
                Button(TextosZona02a.t("comun.confirmar")) { aceptar() }
                .buttonStyle(.bridaPrimario)
                .disabled(sinPoderConfirmar)
                .accessibilityLabel(TextosZona02a.t("confirmar.accion.etiqueta-confirmar", datos.titulo.lowercased()))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 360, idealWidth: 420)
        // Sin etiqueta en el contenedor: SwiftUI la propagaba a cada hijo y
        // VoiceOver anunciaba «Confirmación de Cargar» en Cancelar y en
        // Confirmar. El grupo lo nombra `MarcoCapa` con `.contain`; cada botón
        // conserva el suyo.
    }
}
