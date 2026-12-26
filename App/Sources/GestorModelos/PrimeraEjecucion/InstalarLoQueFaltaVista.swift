//
//  InstalarLoQueFaltaVista.swift — «Instalar lo que falta» desde cualquier pantalla
//

import GestorModelosCore
import SwiftUI

/// Hoja con lo que hace falta para lo que la persona acaba de pedir: qué baja, su sí, el avance y el resultado.
struct InstalarLoQueFaltaVista: View {
    @Environment(\.cerrarBrida) private var cerrar
    @Environment(AlmacenApp.self) private var app
    @State private var propuesta: PropuestaPuestaEnMarcha
    @State private var viendoAvance = false

    init(peticion: PeticionInstalacion, cliente: BackendCliente) {
        _propuesta = State(initialValue: PropuestaPuestaEnMarcha(
            peticion.capacidades, ligeras: peticion.ligeras, conservando: peticion.aceptadas, cliente: cliente))
    }

    private var instalacion: AlmacenPuestaEnMarcha { app.puestaEnMarcha }
    private var usos: String { propuesta.capacidades.map(\.uso.titulo).joined(separator: ", ") }
    private var yaFunciona: Bool { propuesta.plan.map { !$0.pendiente && $0.capacidades.allSatisfy { $0.estado == .lista } } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(usos).font(Estilo.encabezado).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
                Text(viendoAvance ? TextosZona02b.texto("zona02b.puestaenmarcha.hoja-avance")
                     : yaFunciona ? TextosZona02b.texto("zona02b.puestaenmarcha.hoja-ya-funciona")
                     : TextosZona02b.texto("zona02b.puestaenmarcha.hoja-detalle"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Estilo.espacioSeccion)
            ReglaBrida()
            DesplazableBrida {
                Group {
                    if viendoAvance {
                        AvancePuestaEnMarchaVista(instalacion: instalacion, solo: propuesta.capacidades,
                                                  revisar: { _ in volverAlPlan() }, alSalir: { cerrar() })
                    } else {
                        PlanPuestaEnMarchaVista(propuesta: propuesta, ademas: .nada)
                    }
                }
                .padding(Estilo.espacioSeccion)
            }
            ReglaBrida()
            pie
        }
        .frame(minWidth: 560, idealWidth: 720, maxWidth: 720, minHeight: 420, maxHeight: .infinity)
        .background(Estilo.superficie)
        .task {
            viendoAvance = instalacion.instala(propuesta.capacidades)
            if !viendoAvance { await propuesta.calcular() }
        }
        .onChange(of: yaFunciona) { _, ya in
            // La pantalla que lo pidió aún no sabía que ya estaba: se vuelve a leer.
            if ya { app.refrescarTrasInstalar(propuesta.capacidades) }
        }
    }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            if !viendoAvance, let error = instalacion.error {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            } else if viendoAvance, instalacion.enMarcha {
                Text(TextosZona02b.texto("zona02b.puestaenmarcha.sigue-sola")).font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !viendoAvance {
                MotivoSinAceptar(propuesta: propuesta)
            }
            Spacer(minLength: Estilo.espacioControl)
            if viendoAvance || yaFunciona {
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.082")) { cerrar() }.buttonStyle(.bridaPrimario)
            } else {
                Button(TextosZona02b.texto("zona02b.puestaenmarcha.ahora-no")) { cerrar() }.buttonStyle(.bridaSecundario)
                BotonAceptarPlan(propuesta: propuesta, instalacion: instalacion) { viendoAvance = true }
            }
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioGrupo)
    }

    private func volverAlPlan() {
        viendoAvance = false
        Task { await propuesta.calcular() }
    }
}

/// Lo que ocupa una pantalla que no puede usarse sin un modelo: qué falta y el botón que lo instala.
struct FaltaParaUsarVista: View {
    let titulo: String
    let capacidades: [CapacidadBrida]
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    init(titulo: String, _ capacidades: CapacidadBrida...) {
        self.titulo = titulo
        self.capacidades = capacidades
    }

    var body: some View {
        let instalando = app?.puestaEnMarcha.instala(capacidades) ?? false
        EstadoSinDatos(titulo: titulo,
                       causa: instalando ? TextosZona02b.texto("zona02b.puestaenmarcha.instalandose")
                                         : TextosZona02b.texto("zona02b.puestaenmarcha.falta-causa"),
                       esError: false, accion: BotonInstalarLoQueFalta.titulo(instalando: instalando)) {
            app?.pedirInstalacion(capacidades)
        }
        .centrado()
    }
}

/// El mismo botón, dentro de un formulario que se sigue viendo.
struct BotonInstalarLoQueFalta: View {
    let capacidades: [CapacidadBrida]
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    var body: some View {
        Button(Self.titulo(instalando: app?.puestaEnMarcha.instala(capacidades) ?? false)) {
            app?.pedirInstalacion(capacidades)
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityIdentifier("instalar-lo-que-falta")
    }

    static func titulo(instalando: Bool) -> String {
        instalando ? TextosZona02b.texto("zona02b.puestaenmarcha.ver-avance")
                   : TextosZona02b.texto("zona02b.puestaenmarcha.instalar-lo-que-falta")
    }
}
