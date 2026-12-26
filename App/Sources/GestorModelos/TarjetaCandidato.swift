//
//  TarjetaCandidato.swift — candidato de Recomendados como tarjeta
//
//  La tarjeta muestra lo que decide: qué es, qué hace, cuánto ocupa, que cabe y lo deprisa que contesta. El
//  motor, el formato, la memoria, el contexto, la licencia y el motivo viven en el popover de datos.
//

import GestorModelosCore
import SwiftUI

struct TarjetaCandidato: View {
    let candidato: CandidatoRecomendacion
    /// Razón estructurada de este candidato.
    let razon: RazonRecomendacion
    /// Velocidad estimada sin pasar de lo medido con su motor en este Mac.
    let tokS: Double
    var densidad: DensidadVistaBrida = .comoda
    /// Las otras precisiones del mismo modelo, y cómo se descargan.
    var otras: [CandidatoRecomendacion] = []
    var descargarOtra: (CandidatoRecomendacion) -> Void = { _ in }
    /// Pulsado de «No me interesa»; sin ella, no hay acción de ocultar.
    var onOcultar: (() -> Void)? = nil
    let planificar: () -> Void

    @State private var datosAbiertos = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            identidad
            Text(ParaQueSirve.frase(candidato))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if razon.codigo != "cabe" { razonLine }
            idiomas
            avisoLicencia
            Spacer(minLength: 0)
            ReglaBrida()
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EncajeVista(encaje: candidato.encaje, alineacion: .leading)
                Spacer(minLength: 0)
                Text(RitmoRespuesta(tokS: tokS).titulo)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .tooltipBrida(RazonYOrdenRecomendados.velocidad(tokS) ?? TextosZona02c.t("comun.sin-dato"))
            }
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                botonDatos
                Spacer(minLength: 0)
                botonPlanificar
            }
        }
        .margenCaja(densidad.aire)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
    }

    // MARK: - Identidad

    private var identidad: some View {
        // El logo, centrado con la primera línea del nombre.
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            IconoModelo(id: candidato.repo, tamano: 28, nombre: candidato.repo)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Estilo.mediaMayuscula }
            Text(nombre.recortado(maximo: 40))
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .lineLimit(2, reservesSpace: true)
                .truncationMode(.tail)
                .tooltipBrida(nombre.completo)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Razón

    /// Razón visible: por qué se recomienda. El código
    /// estructurado es interno: ni se muestra ni se lee en voz alta.
    private var razonLine: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(razon.texto)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02c.t("candidato.razon-accesible", razon.texto))
    }

    @ViewBuilder
    private var idiomas: some View {
        if let aviso = IdiomasModelo.aviso(candidato.idiomas) {
            Text(aviso)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var avisoLicencia: some View {
        if let aviso = VistaRecomendados.avisoLicenciaLegible(candidato.avisoLicencia) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Datos plegados

    private var botonDatos: some View {
        Button {
            datosAbiertos.toggle()
        } label: {
            IconoPixel(.informacion)
                .foregroundStyle(Estilo.textoSecundario)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .tooltipBrida(TextosZona02c.t("candidato.datos-tooltip"))
        .accessibilityLabel(TextosZona02c.t("candidato.datos-tooltip"))
        .popoverBrida(isPresented: $datosAbiertos) {
            datosCandidato
        }
        // El dibujo empieza donde el texto de encima; el aire del botón queda por fuera.
        .padding(.leading, -4)
    }

    private var datosCandidato: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(nombre.completo)
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            FilaClaveValor(TextosZona02c.t("comun.motor"), NombreModelo.motorPresentable(candidato.motor) ?? candidato.motor,
                           anchoClave: 90)
            FilaClaveValor(TextosZona02c.t("comun.formato"),
                           VistaRecomendados.detalle(candidato, tokS: tokS, verMotor: true, verRendimiento: true),
                           anchoClave: 90)
            FilaClaveValor(TextosZona02c.t("comun.memoria"), FormatoNumeros.gib(candidato.memoriaGib), anchoClave: 90)
            FilaClaveValor(TextosZona02c.t("comun.contexto"), FormatoNumeros.contexto(candidato.contexto), anchoClave: 90)
            FilaClaveValor(TextosZona02c.t("comun.licencia"), candidato.licencia ?? TextosZona02c.t("comun.no-verificada"), anchoClave: 90)
            Text(VistaRecomendados.motivoLegible(candidato.motivo))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            OtrasVersionesRecomendado(versiones: otras, descargar: descargarOtra)
            ocultarSeccion
        }
        .frame(width: Estilo.escalado(320), alignment: .leading)
        .padding(Estilo.espacioGrupo)
    }

    /// «No me interesa» abre el formulario de motivo en la vista; aquí solo
    /// se pregunta y se lamenta.
    @ViewBuilder
    private var ocultarSeccion: some View {
        if let onOcultar {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ReglaBrida()
                Button(TextosZona02c.t("candidato.no-me-interesa")) {
                    onOcultar()
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("candidato.no-me-interesa-accesible", NombreModelo.presentable(candidato.repo)))
            }
        }
    }

    // MARK: - Acción

    private var botonPlanificar: some View {
        Button(TextosZona02a.t("ejecucion.descargar"), action: planificar)
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02c.t("candidato.planificar-accesible", NombreModelo.presentable(candidato.repo)))
            .deshabilitadaPorCondicion(.descargar, ayuda: TextosZona02c.t("candidato.planificar-ayuda", candidato.repo))
    }

    /// Nombre visible sin sufijos de repositorio; el identificador completo queda en el tooltip.
    private var nombre: NombreVisible { NombreModelo.visible(candidato.repo) }
}
