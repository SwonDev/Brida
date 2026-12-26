//
//  RecomendadoParaEsteMac.swift — el modelo que Brida elegiría aquí, y por qué
//
//  Uno solo, arriba de Recomendados y del explorador de Hugging Face, sacado de los mismos candidatos. Quien
//  no sabe de modelos tiene una respuesta; quien sabe, la lista debajo.
//

import GestorModelosCore
import SwiftUI

struct RecomendadoParaEsteMac: View {
    let candidato: CandidatoRecomendacion
    let contexto: ContextoRecomendados
    /// Con cuántos se ha comparado.
    let evaluados: Int
    /// Las otras precisiones del mismo modelo, y cómo se descargan.
    var otras: [CandidatoRecomendacion] = []
    var descargarOtra: (CandidatoRecomendacion) -> Void = { _ in }
    /// Abre su ficha donde la haya.
    var verFicha: (() -> Void)?
    /// Lleva a los demás recomendados, si esta no es ya su pantalla.
    var verMas: (() -> Void)?
    let descargar: () -> Void

    @State private var ancho: CGFloat = 900
    /// Tres botones al lado de la explicación la dejan en una columna de cuatro palabras: con letra grande se apila antes.
    private var apilado: Bool { ancho / Estilo.escalaLetra < 760 }
    private var nombre: String { NombreModelo.visible(candidato.repo).nombre }

    var body: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02d.t("recomendado.titulo"))
                if apilado {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        identidad
                        HStack(spacing: Estilo.espacioControl) { encaje(enLinea: true); Spacer(minLength: 0) }
                        acciones
                    }
                } else {
                    HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
                        identidad
                        VStack(alignment: .trailing, spacing: Estilo.espacioGrupo) {
                            encaje(enLinea: false)
                            acciones
                        }
                        .fixedSize()
                    }
                }
                if !otras.isEmpty {
                    DesplegableBrida(TextosZona02d.t("recomendados.otras-versiones")) {
                        OtrasVersionesRecomendado(versiones: otras, descargar: descargarOtra)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("recomendado.titulo"))
    }

    private var identidad: some View {
        HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
            IconoModelo(id: candidato.repo, tamano: 40, nombre: nombre)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .tooltipBrida(candidato.repo)
                    .accessibilityAddTraits(.isHeader)
                Text(ParaQueSirve.frase(candidato)).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                Text(RazonYOrdenRecomendados.porQueElegirlo(candidato, contexto: contexto, evaluados: evaluados))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .frame(maxWidth: 560, alignment: .leading)
                if let aviso = IdiomasModelo.aviso(candidato.idiomas) {
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                if let aviso = VistaRecomendados.avisoLicenciaLegible(candidato.avisoLicencia) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                        Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func encaje(enLinea: Bool) -> some View {
        EncajeVista(encaje: candidato.encaje, enLinea: enLinea)
    }

    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            if let verMas {
                Button(TextosZona02d.t("recomendado.ver-mas"), action: verMas).buttonStyle(.bridaSecundario)
            }
            if let verFicha {
                Button(TextosZona02d.t("recomendado.ver-ficha"), action: verFicha)
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel("\(TextosZona02d.t("recomendado.ver-ficha")): \(nombre)")
            }
            Button(TextosZona02a.t("ejecucion.descargar"), action: descargar)
                .buttonStyle(.bridaPrimario)
                .deshabilitadaPorCondicion(.descargar, ayuda: candidato.repo)
                .accessibilityLabel("\(TextosZona02a.t("ejecucion.descargar")): \(nombre)")
        }
        .fixedSize()
    }
}

extension CandidatoRecomendacion {
    /// Todos los candidatos caben: los que no, están en los descartes con su motivo.
    var encaje: EncajeCatalogo {
        EncajeCatalogo(cabe: true, bytes: bytes, memoriaGib: a32K?.memoriaGib ?? memoriaGib, topeGib: nil, razon: "cabe")
    }
}
