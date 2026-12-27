//
//  HojaEtiquetasX.swift — las etiquetas de una o de varias publicaciones: marcar, desmarcar o escribir otra
//

import GestorModelosCore
import SwiftUI

struct HojaEtiquetasX: View {
    let modelo: ModeloX
    let ids: Set<UUID>
    let alCerrar: () -> Void
    @State private var texto = ""
    @State private var fallo: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02e.t("x.etiquetas.campo"), texto: $texto).onSubmit(anadir)
                Button(TextosZona02e.t("x.etiquetas.anadir"), action: anadir)
                    .buttonStyle(.bridaPrimario)
                    .disabled(escritas.isEmpty)
            }
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
            if opciones.isEmpty {
                Text(TextosZona02e.t(texto.isEmpty ? "x.etiquetas.ninguna" : "x.etiquetas.nueva"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            } else {
                DesplazableBrida {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(opciones, id: \.nombre) { opcion in
                            FiltroOpcionBrida(titulo: "#\(opcion.nombre)", recuento: ids.count > 1 ? opcion.recuento : nil,
                                              elegida: opcion.recuento == ids.count) {
                                cambiar(poner: opcion.recuento == ids.count ? [] : [opcion.nombre],
                                        quitar: opcion.recuento == ids.count ? [opcion.nombre] : [])
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            HStack {
                Spacer()
                Button(TextosZona02e.t("x.seleccion.hecho"), action: alCerrar).buttonStyle(.bridaSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Las suyas delante; después, las más usadas. Lo que se escribe las filtra.
    private var opciones: [(nombre: String, recuento: Int)] {
        var suyas: [String: Int] = [:]
        for elemento in modelo.elementos where ids.contains(elemento.id) {
            for etiqueta in elemento.marcador?.etiquetas ?? [] { suyas[etiqueta, default: 0] += 1 }
        }
        let buscado = TextoAjenoX.clave(texto.replacing("#", with: ""))
        return modelo.recuentos.etiquetas.map { (nombre: $0.nombre, recuento: suyas[$0.nombre] ?? 0) }
            .filter { buscado.isEmpty || TextoAjenoX.clave($0.nombre).contains(buscado) }
            .enumerated().sorted { (($0.element.recuento > 0 ? 0 : 1), $0.offset) < (($1.element.recuento > 0 ? 0 : 1), $1.offset) }
            .prefix(60).map(\.element)
    }

    /// Una o varias, separadas por comas o por almohadillas.
    private var escritas: [String] { MarcadorBridaX.etiquetasLimpias(texto.split(whereSeparator: { ",#，、".contains($0) }).map(String.init)) }

    private func anadir() {
        guard !escritas.isEmpty else { return }
        // La que ya existe se usa como está escrita: «Rune» y «rune» son la misma.
        let hechas = Dictionary(modelo.recuentos.etiquetas.map { (TextoAjenoX.clave($0.nombre), $0.nombre) }, uniquingKeysWith: { una, _ in una })
        cambiar(poner: escritas.map { hechas[TextoAjenoX.clave($0)] ?? $0 }, quitar: [])
        texto = ""
    }

    private func cambiar(poner: [String], quitar: Set<String>) {
        Task { fallo = await modelo.etiquetar(ids, poner: poner, quitar: quitar) }
    }
}
