//
//  ConfirmacionPlanVista.swift — confirmación explícita de `plan ejecutar`
//
//  La persona ve la instantánea completa y su huella antes de autorizar. El
//  backend revalida y consume el plan; la app no ejecuta automatizaciones,
//  `modelos-sincronizar`, SSH ni SCP. Propagación: `desconocido` sin señal.
//

import GestorModelosCore
import SwiftUI

struct ConfirmacionPlanVista: View {
    let plan: PlanEnCola
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(AlmacenApp.self) private var app
    @Environment(\.cerrarBrida) private var dismiss
    @State private var acciones = AccionesEnVuelo()
    /// El techo de `capacidad` para el veredicto de voz y embeddings.
    @State private var memoria: MemoriaCapacidad?

    /// La hoja recibe una copia: la huella del servicio puede llegar después.
    private var vivo: PlanEnCola { descargas.planes.first { $0.id == plan.id } ?? plan }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            cabecera
            ScrollView { detalle }.barrasEnMargenBrida()
                .scrollEdgeEffectHidden(true, for: .all)
            if !vivo.puedeConfirmar {
                Text(PresentacionDescargas.motivoSinConfirmar(vivo))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar"), role: .cancel) { dismiss() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(TextosZona02a.t("plan.confirmar-ejecutar")) {
                    Task {
                        await acciones.unaVez("confirmar") {
                            await descargas.confirmarYEjecutar(
                                vivo.plan.planId ?? vivo.id, confirmacion: .trasClicExplicito(
                                    accion: AccionFirmableBrida.planEjecutar.rawValue,
                                    huella: vivo.huellaBackend ?? ""
                                )
                            )
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!vivo.puedeConfirmar || acciones.enVuelo("confirmar"))
                .deshabilitadaPorCondicion(.descargar)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 320, idealHeight: 520)
        // La etiqueta del contenedor se propagaba a los dos botones: VoiceOver
        // anunciaba «Confirmación explícita del plan de descarga» tanto en
        // Cancelar como en Confirmar. Cada control conserva su nombre.
        .task {
            // El veredicto de voz y embeddings necesita el techo de `capacidad`.
            if memoria == nil { memoria = await app.leerMemoriaParaEncaje() }
        }
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02a.t("plan.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(vivo.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02a.t("plan.ejecutara"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    @ViewBuilder
    private var detalle: some View {
        let encaje = vivo.plan.clasificacion?.encaje
        let estadoMotor = MotorPorModalidad.estado(
            motor: vivo.plan.motor, modalidadClave: vivo.plan.motor.modalidad, catalogo: [], encaje: encaje)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: vivo.plan.motor.modalidad, juicio: vivo.plan.encaje, encaje: encaje,
            compatibilidad: vivo.plan.compatibilidad, memoria: memoria)
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            if estadoMotor.motorDeclarado != nil {
                BloqueMotorPlan(estado: estadoMotor, memoria: veredicto, rotuloElegido: TextosZona02a.t("zona02a.confirmacionplanvistaswift.013"))
            } else {
                // Sin motor, la fila conserva el rótulo de la modalidad: en voz y
                // embeddings es «Cabe en memoria», nunca la KV de chat.
                FilaClaveValor(
                    veredicto.rotulo, MotorPorModalidad.textoMemoria(estadoMotor, veredicto),
                    anchoClave: 120, ausente: veredicto.causa.map { DatoAusente(causa: $0) })
            }
            FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.004"), PresentacionCatalogo.tamano(vivo.plan.destino.bytesNecesarios), anchoClave: 120)
            ReglaBrida()
            DesplegableBrida(TextosZona02a.t("zona02a.confirmacionplanvistaswift.012", "\(vivo.plan.archivos.count)")) {
                archivos.padding(.top, Estilo.espacioControl)
            }
            DesplegableBrida(TextosZona02a.t("zona02a.confirmacionplanvistaswift.001")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.005"), PresentacionCatalogo.red(vivo.plan.red), anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.006"), FormatoNumeros.fecha(texto: vivo.plan.expiraEn), anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.007"), vivo.plan.planId ?? TextosZona02a.t("zona02a.confirmacionplanvistaswift.002"), anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.003"), vivo.huella, anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.008"), vivo.plan.destino.ruta ?? TextosZona02a.t("zona02a.confirmacionplanvistaswift.014"), anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.009"), vivo.plan.leeLlavero ? TextosZona02a.t("zona02a.confirmacionplanvistaswift.010") : TextosZona02a.t("zona02a.confirmacionplanvistaswift.015"), anchoClave: 120)
                    FilaClaveValor(TextosZona02a.t("zona02a.confirmacionplanvistaswift.011"), pasos, anchoClave: 120)
                    Text(TextosZona02a.t("plan.propagacion"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var archivos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(vivo.plan.archivos, id: \.nombre) { archivo in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    Text(archivo.nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Estilo.espacioGrupo)
                    Text(PresentacionCatalogo.tamano(archivo.bytes))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var pasos: String {
        let ids = vivo.plan.pasos.map { PalabrasServicio.texto($0.id.rawValue) }
        return ids.isEmpty ? TextosZona02a.t("zona02a.confirmacionplanvistaswift.014") : ids.joined(separator: " → ")
    }
}
