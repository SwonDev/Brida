//
//  VistaDiagnosticoSistema.swift — «Comprobar todo» en el Asistente
//
//  Recorre el catálogo cerrado de diagnósticos (solo lectura) y enseña solo los
//  hallazgos. Cada uno abre la hoja de reparación con su instancia; la acción y
//  la vuelta atrás siguen siendo del backend. Sin hallazgos, una línea.
//

import GestorModelosCore
import SwiftUI

struct VistaDiagnosticoSistema: View {
    let reparacion: AlmacenReparacionAsistente

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("comun.sistema"))
                Spacer(minLength: 0)
                Button(TextosZona02c.t("diagnostico.comprobar-todo")) {
                    Task { await reparacion.comprobarSistema() }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(reparacion.comprobandoSistema)
                .accessibilityLabel(TextosZona02c.t("diagnostico.comprobar-todo-accesible"))
            }
            // Con la hoja abierta, el resultado se ve en ella; aquí solo cuando la hoja
            // ya no está, para no mostrar el mismo dato dos veces. La vuelta atrás
            // acompaña al resultado: se puede deshacer sin reabrir la hoja.
            if !reparacion.abierta {
                if reparacion.deshaciendo {
                    HStack(spacing: Estilo.espacioControl) {
                        OrbesPensamiento(activo: true)
                        Text(TextosZona02c.t("diagnostico.deshaciendo"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    .accessibilityElement(children: .combine)
                } else if let resumen = reparacion.resumenReparacionReciente {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        IconoPixel(reparacion.ultimaReparacion?.esExito == true ? .aplicado : .error)
                            .foregroundStyle(reparacion.ultimaReparacion?.esExito == true
                                             ? Estilo.estadoActivo : Estilo.estadoError)
                            .accessibilityHidden(true)
                        Text(resumen)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(reparacion.ultimaReparacion?.verificacion?.detalle
                                          ?? reparacion.ultimaReparacion?.mensajeError ?? "")
                        if reparacion.puedeDeshacer {
                            Button(TextosZona02c.t("diagnostico.deshacer")) { Task { await reparacion.deshacer() } }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(TextosZona02c.t("diagnostico.deshacer-accesible"))
                                .tooltipBrida(TextosZona02c.t("diagnostico.deshacer-tooltip"))
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            contenido
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var contenido: some View {
        if reparacion.comprobandoSistema {
            HStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02c.t("diagnostico.comprobando")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .accessibilityElement(children: .combine)
        } else if let error = reparacion.errorSistema {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(error).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let diagnostico = reparacion.diagnosticoSistema {
            if !diagnostico.errores.isEmpty {
                Text(diagnostico.errores.count == 1
                     ? TextosZona02c.t("diagnostico.comprobacion-ilegible")
                     : TextosZona02c.t("diagnostico.comprobaciones-ilegibles", "\(diagnostico.errores.count)"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if diagnostico.diagnosticos.isEmpty {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                        .accessibilityHidden(true)
                    Text(TextosZona02c.t("diagnostico.todo-en-orden")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                }
                .accessibilityElement(children: .combine)
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(diagnostico.diagnosticos) { instancia in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            IconoPixel(instancia.esError ? .error : .aviso)
                                .foregroundStyle(instancia.esError ? Estilo.estadoError : Estilo.estadoTrabajando)
                                .accessibilityHidden(true)
                            Text(instancia.titulo)
                                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            Text(instancia.causaProbable)
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                .lineLimit(1).tooltipBrida(instancia.causaProbable)
                            Spacer(minLength: Estilo.espacioControl)
                            Button(TextosZona02c.t("diagnostico.arreglar")) {
                                reparacion.abrir(instancia: instancia.id)
                            }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02c.t("diagnostico.arreglar-con-asistente", instancia.titulo))
                        }
                        .accessibilityElement(children: .contain)
                    }
                }
            }
        } else {
            Text(TextosZona02c.t("diagnostico.descripcion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
