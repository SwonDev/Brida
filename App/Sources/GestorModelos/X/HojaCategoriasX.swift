//
//  HojaCategoriasX.swift — crear, cambiar y quitar las categorías que se llenan solas
//

import GestorModelosCore
import SwiftUI

struct HojaCategoriasX: View {
    let modelo: ModeloX
    /// Con la que se abre ya en edición, si se llega desde su título.
    var enEdicion: UUID?

    @State private var borrador: CategoriaX?
    @State private var pistas = ""
    @State private var entrarian: Int?
    @State private var fallo: String?
    @State private var guardando = false
    @State private var porQuitar: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02e.t("x.categorias.explicacion"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if borrador == nil {
                lista
                sugeridas
                Button(TextosZona02e.t("x.categoria.nueva")) { editar(CategoriaX(nombre: "", pistas: [])) }
                    .buttonStyle(.bridaPrimario)
            } else {
                editor
            }
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if let categoria = modelo.categorias.first(where: { $0.id == enEdicion }) { editar(categoria) }
        }
    }

    private var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(modelo.categorias) { categoria in
                HStack(spacing: Estilo.espacioControl) {
                    Text(verbatim: categoria.titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.texto).lineLimit(1)
                    Text(FormatoNumeros.entero(modelo.cuenta(categoria.id)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                    Spacer(minLength: Estilo.espacioControl)
                    if porQuitar == categoria.id {
                        Text(TextosZona02e.t("x.categoria.quitar-aviso")).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        Button(TextosZona02d.t("comun.quitar")) { quitar(categoria.id) }
                            .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                        Button(TextosZona02d.t("comun.cancelar")) { porQuitar = nil }.buttonStyle(.bridaSecundario)
                    } else {
                        Button(TextosZona02e.t("x.categoria.editar")) { editar(categoria) }.buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02e.t("x.categoria.editar-accesible", categoria.titulo))
                        Button(TextosZona02d.t("comun.quitar")) { porQuitar = categoria.id }.buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02e.t("x.categoria.quitar-accesible", categoria.titulo))
                    }
                }
                .padding(.vertical, Estilo.espacioControl)
                ReglaBrida()
            }
        }
    }

    @ViewBuilder
    private var sugeridas: some View {
        let sugeridas = modelo.categoriasSugeridas
        if !sugeridas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02e.t("x.categorias.sugeridas"))
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(sugeridas, id: \.categoria.nombre) { sugerida in
                        Button("\(sugerida.categoria.nombre) · \(FormatoNumeros.entero(sugerida.recuento))") { guardar(sugerida.categoria) }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02e.t("x.categoria.crear-accesible", sugerida.categoria.nombre))
                    }
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02e.t("x.categoria.nombre"))
            CampoTextoBrida(TextosZona02e.t("x.categoria.nombre-ejemplo"), texto: Binding(
                get: { borrador?.nombre ?? "" }, set: { borrador?.nombre = $0 }))
            EtiquetaBrida(TextosZona02e.t("x.categoria.pistas")).padding(.top, Estilo.espacioControl)
            CampoTextoBrida(TextosZona02e.t("x.categoria.pistas-ejemplo"), texto: $pistas, lineas: 5...12)
            Text(TextosZona02e.t("x.categoria.pistas-ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            Text(entrarian.map { TextosZona02e.t("x.categoria.entrarian", FormatoNumeros.entero($0), FormatoNumeros.entero(modelo.elementos.count)) } ?? " ")
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).monospacedDigit()
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comun.guardar")) { if let editada { guardar(editada) } }
                    .buttonStyle(.bridaPrimario)
                    .disabled(editada?.limpia == nil || guardando)
                Button(TextosZona02d.t("comun.cancelar")) { borrador = nil; fallo = nil }.buttonStyle(.bridaSecundario)
            }
        }
        .task(id: editada) {
            // Mientras se escribe no se cuenta en cada letra.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let editada else { return }
            let cuantas = await modelo.entrarian(en: editada)
            if !Task.isCancelled { entrarian = cuantas }
        }
    }

    private var editada: CategoriaX? {
        guard var borrador else { return nil }
        borrador.pistas = pistas.components(separatedBy: .newlines)
        return borrador
    }

    private func editar(_ categoria: CategoriaX) {
        (borrador, pistas, entrarian, fallo) = (categoria, categoria.pistas.joined(separator: "\n"), nil, nil)
    }

    private func guardar(_ categoria: CategoriaX) {
        guardando = true
        Task {
            fallo = await modelo.guardar(categoria)
            guardando = false
            if fallo == nil { borrador = nil }
        }
    }

    private func quitar(_ id: UUID) {
        porQuitar = nil
        Task { fallo = await modelo.quitar(categoria: id) }
    }
}
