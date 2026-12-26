//
//  VistaComparadorModelos.swift — comparador de 2 a 4 modelos
//
//  Columnas lado a lado con los datos que ya publican las fichas y el
//  inventario. Las diferencias se resaltan con peso de texto y regla, nunca
//  con el color de acento decorativo. Lo que falta dice «sin dato».
//

import GestorModelosCore
import SwiftUI

struct VistaComparadorModelos: View {
    @Environment(EstadoSecciones.self) private var estado
    @Environment(ComparadorModelosAlmacen.self) private var almacen
    @State private var ancho: CGFloat = 1440

    private var compacta: Bool { ancho / Estilo.escalaLetra < 1100 }
    private var diferencias: Set<CampoComparador> { ComparadorDatos.diferencias(almacen.modelos) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            cabecera
            switch almacen.fase {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("comparador.cargando"), forma: .lineas)
            case .error:
                EstadoSinDatos(
                    titulo: TextosZona02c.t("comparador.error-bandeja"),
                    causa: almacen.errorTexto ?? TextosZona02c.t("comparador.sin-causa"), esError: true) {
                        Task { almacen.cargar() }
                    }
            case .vacio:
                EstadoSinDatos(
                    titulo: TextosZona02c.t("comparador.vacio-titulo"),
                    causa: TextosZona02c.t("comparador.vacio-causa"),
                    esError: false)
            case .listo:
                if almacen.modelos.count < 2 {
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("comparador.falta-titulo"),
                        causa: TextosZona02c.t("comparador.falta-causa", "\(almacen.modelos.count)"),
                        esError: false,
                        accion: TextosZona02c.t("comparador.ir-inventario")) { estado.seleccionar(Seccion.inventario) }
                } else {
                    columnas
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
    }

    private var cabecera: some View {
        HStack(spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosZona02c.t("comparador.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(TextosZona02c.t("comparador.subtitulo", FormatoNumeros.entero(almacen.modelos.count), FormatoNumeros.entero(diferencias.count)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            Spacer(minLength: 0)
            Button(TextosZona02c.t("comparador.vaciar")) { almacen.vaciar() }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    private var columnas: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(almacen.modelos) { modelo in
                    columna(modelo)
                        .frame(width: compacta ? 260 : 320, alignment: .topLeading)
                    ReglaBrida(vertical: true, color: Estilo.lineaFuerte)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .barrasBrida()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(TextosZona02c.t("comparador.comparacion-accesible", FormatoNumeros.plural(almacen.modelos.count, TextosZona02c.t("comparador.modelo-uno"), TextosZona02c.t("comparador.modelo-otros"))))
    }

    private func columna(_ modelo: ComparadorModelo) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(modelo.nombre)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                Text(modelo.origen.titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            ReglaBrida()
            ForEach(ComparadorDatos.campos, id: \.rawValue) { campo in
                fila(modelo, campo: campo)
            }
            Button(TextosZona02c.t("comun.quitar")) { almacen.quitar(modelo.id) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("comparador.quitar-accesible", modelo.nombre))
        }
        .padding(.horizontal, Estilo.espacioControl)
        .padding(.bottom, Estilo.espacioControl)
    }

    @ViewBuilder
    private func fila(_ modelo: ComparadorModelo, campo: CampoComparador) -> some View {
        let texto = modelo.texto(campo)
        let tieneDato = modelo.tieneDato(campo)
        let distinto = ComparadorDatos.esDistinto(modelo, campo, entre: diferencias)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(campo.titulo)
                    .font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
                if distinto {
                    IconoPixel(.distinto)
                        .foregroundStyle(Estilo.textoEnfasis)
                        .accessibilityLabel(TextosZona02c.t("comparador.valor-distinto"))
                }
            }
            Text(texto)
                .font(distinto ? Estilo.mono(12).weight(.semibold) : Estilo.mono(12))
                .foregroundStyle(tieneDato ? Estilo.textoEnfasis : Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if campo == .memoria, let fraccion = modelo.fraccionMemoria {
                BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4,
                               etiquetaAccesible: TextosZona02c.t("comparador.memoria-accesible"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
