//
//  HojaReparacionAsistente.swift — «Arreglar con el Asistente»
//
//  Una sola hoja para cualquier fallo: causa breve, plan (qué hará y qué se
//  deshace), confirmación firmada, progreso honesto (el backend no publica
//  pasos intermedios), resultado comprobado y Deshacer. Sin texto de relleno:
//  el detalle vive en el plan y en las divulgaciones.
//

import GestorModelosCore
import SwiftUI

struct HojaReparacionAsistente: View {
    @Bindable var reparacion: AlmacenReparacionAsistente
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.001"))
            contenido
        }
        .padding(Estilo.espacioMargen)
        .frame(minWidth: 560, idealWidth: 640, maxWidth: 720, alignment: .topLeading)
        .frame(maxHeight: 660, alignment: .topLeading)
    }

    @ViewBuilder
    private var contenido: some View {
        switch reparacion.fase {
        case .inactiva:
            EmptyView()
        case .diagnosticando:
            HStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.002")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .accessibilityElement(children: .combine)
        case .preparando:
            HStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.003")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .accessibilityElement(children: .combine)
        case .eligiendo:
            elegir
        case .plan:
            planVista
        case .aplicando:
            progreso(titulo: TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.004"))
        case .deshaciendo:
            progreso(titulo: TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.005"))
        case .aplicado:
            resultadoVista
        case .deshecho:
            deshechoVista
        case .sinHallazgos:
            sinHallazgos
        case let .error(mensaje):
            errorVista(mensaje)
        }
    }

    // MARK: - Elegir instancia

    private var elegir: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.006")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.007"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(reparacion.instancias) { instancia in
                        HStack(alignment: .center, spacing: Estilo.espacioControl) {
                            IconoPixel(instancia.esError ? .error : .aviso)
                                .foregroundStyle(instancia.esError ? Estilo.estadoError : Estilo.estadoTrabajando)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(instancia.titulo).font(Estilo.mono(12))
                                    .foregroundStyle(Estilo.textoEnfasis)
                                Text(instancia.causaProbable)
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    .tooltipBrida(instancia.causaProbable)
                            }
                            Spacer(minLength: Estilo.espacioControl)
                            Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.008")) { reparacion.preparar(instancia) }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.009", [String(describing: (instancia.titulo))]))
                        }
                        .accessibilityElement(children: .contain)
                        if instancia.id != reparacion.instancias.last?.id { ReglaBrida() }
                    }
                }
            }
            .barrasEnMargenBrida()
            .frame(maxHeight: 340)
        }
    }

    // MARK: - Plan

    private var planVista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let instancia = reparacion.seleccionada ?? reparacion.plan?.diagnostico {
                hallazgo(instancia)
            }
            ReglaBrida()
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.010"))
                ForEach(reparacion.plan?.pasos ?? []) { paso in
                    pasoFila(paso, hecho: nil)
                }
            }
            if let deshace = reparacion.plan?.deshace, !deshace.isEmpty {
                DesplegableBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.011")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        ForEach(deshace) { paso in
                            pasoFila(paso, hecho: nil)
                        }
                    }
                    .padding(.top, Estilo.espacioControl)
                }
            }
            if let verificacion = reparacion.plan?.verificacion, !verificacion.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                        .accessibilityHidden(true)
                    Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.012", [String(describing: (verificacion))]))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.013")) { Task { await reparacion.aplicar() } }
                        .buttonStyle(.bridaPrimario)
                        .disabled(reparacion.confirmando)
                        .tooltipBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.014"))
                    Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.015")) { cerrar() }
                        .buttonStyle(.bridaSecundario)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.013")) { Task { await reparacion.aplicar() } }
                        .buttonStyle(.bridaPrimario)
                        .disabled(reparacion.confirmando)
                    Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.015")) { cerrar() }
                        .buttonStyle(.bridaSecundario)
                }
            }
            .padding(.top, Estilo.espacioMicro)
        }
    }

    private func hallazgo(_ instancia: InstanciaDiagnosticoAsistente) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(instancia.titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                InsigniaBrida(instancia.esError ? TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.016") : TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.017"),
                              tono: instancia.esError ? .error : .aviso)
            }
            Text(instancia.causaProbable)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(instancia.causaProbable)
        }
        .accessibilityElement(children: .combine)
    }

    private func pasoFila(_ paso: PasoReparacionAsistente, hecho: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Group {
                if let hecho {
                    IconoPixel(hecho ? .aplicado : .error)
                        .foregroundStyle(hecho ? Estilo.estadoActivo : Estilo.estadoError)
                } else {
                    Text("\(paso.orden)")
                        .font(Estilo.mono(12)).monospacedDigit()
                        .foregroundStyle(Estilo.textoSecundario)
                        .frame(width: Estilo.escalado(16), alignment: .trailing)
                }
            }
            .accessibilityHidden(true)
            Text(paso.texto)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(paso.texto)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Progreso

    private func progreso(titulo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .accessibilityElement(children: .combine)
            if let pasos = reparacion.plan?.pasos, !pasos.isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(pasos) { paso in
                        Text(paso.texto)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1).tooltipBrida(paso.texto)
                    }
                }
            }
            // El backend no publica pasos intermedios y aplica con un plazo de 10 minutos:
            // se dice para que nadie cierre Brida creyendo que se colgó.
            Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.018"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Resultado

    private var resultadoVista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                    .accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.019")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
            }
            if let detalle = reparacion.resultado?.verificacion?.detalle, !detalle.isEmpty {
                Text(detalle).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.020"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            if let aviso = reparacion.resultado?.aviso, !aviso.isEmpty {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let pasos = reparacion.resultado?.pasos, !pasos.isEmpty {
                DesplegableBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.021")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        ForEach(pasos) { paso in
                            pasoFila(paso, hecho: paso.ok ?? true)
                        }
                    }
                    .padding(.top, Estilo.espacioControl)
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                if reparacion.resultado?.deshacer?.sePuedeDeshacer == true {
                    Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.022")) { Task { await reparacion.deshacer() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(reparacion.deshaciendo)
                        .tooltipBrida(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.023"))
                }
                Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.024")) { cerrar() }
                    .buttonStyle(.bridaPrimario)
            }
            .padding(.top, Estilo.espacioMicro)
        }
    }

    private var deshechoVista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                    .accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.025")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
            }
            if let detalle = reparacion.resultado?.verificacion?.detalle, !detalle.isEmpty {
                Text(detalle).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.024")) { cerrar() }
                .buttonStyle(.bridaPrimario)
        }
    }

    private var sinHallazgos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                    .accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.026")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.027"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let pista = reparacion.pistaSinHallazgos {
                Text(pista)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.028")) { reparacion.volverAComprobar() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.024")) { cerrar() }
                    .buttonStyle(.bridaPrimario)
            }
        }
    }

    private func errorVista(_ mensaje: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    .accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.029")).font(Estilo.encabezado).foregroundStyle(Estilo.estadoError)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(mensaje).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let detalle = reparacion.detalle, !detalle.isEmpty {
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.028")) { reparacion.volverAComprobar() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02b.texto("zona02b.reparacionhojareparacionasistent.024")) { cerrar() }
                    .buttonStyle(.bridaPrimario)
            }
        }
    }
}
