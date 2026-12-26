//
//  VistaUso+Exportacion.swift — selección explícita de destino
//
//  Solo se serializan los agregados visibles. Se informa formato y rango; la
//  cancelación no produce archivo y un error de escritura se muestra sin
//  dejar un partial.
//

import GestorModelosCore
import SwiftUI

struct ExportacionUsoVista: View {
    @Environment(AlmacenApp.self) private var almacen
    /// Agregados ya filtrados por rango/modelo/motor/modalidad que ve la persona.
    let usoFiltrado: RespuestaUso?
    let preferencias: PreferenciasApp
    /// Tabla de tarifas que alimenta la estimación y la exportación JSON.
    let tarifas: TarifasUso?
    @State private var aviso: String?
    @State private var avisoCorrecto = false

    private var uso: RespuestaUso? { usoFiltrado }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("uso.exportar.titulo"),
                   detalle: TextosZona02d.t("uso.exportar.detalle")) {
            HStack(spacing: Estilo.espacioGrupo) {
                ForEach(FormatoExportacionUso.allCases, id: \.self) { formato in
                    Button(TextosZona02d.t("uso.exportar.boton", "\(formato.rawValue.uppercased())")) {
                        exportar(formato)
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(uso == nil)
                    .accessibilityLabel(TextosZona02d.t("uso.exportar.accesible", "\(formato.rawValue)"))
                    .accessibilityIdentifier("b4.uso.exportar.\(formato.rawValue)")
                }
                Spacer(minLength: 0)
                Text(TextosZona02d.t("uso.exportar.rango",
                                     almacen.rangoUso == 1
                                         ? TextosZona02d.t("uso.rango.hoy")
                                         : TextosZona02d.t("uso.rango.dias", "\(almacen.rangoUso)")))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if let aviso {
                Text(aviso).font(Estilo.ayuda)
                    .foregroundStyle(avisoCorrecto ? Estilo.estadoActivo : Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func exportar(_ formato: FormatoExportacionUso) {
        guard let uso else { return }
        avisoCorrecto = false
        do {
            let totales = UsoDatos.totales(uso)
            let coste = tarifas.map { CosteEvitado.estimar(totales: totales, tarifas: $0) }
            let texto = formato == .csv ? ExportadorUso.csv(uso)
                : try ExportadorUso.json(uso, rangoDias: almacen.rangoUso, coste: coste)
            guard let resultado = ExportadorUso.guardar(texto, formato: formato) else {
                aviso = AvisoExportacionUso.cancelado()
                return
            }
            switch resultado {
            case let .success(url):
                aviso = AvisoExportacionUso.guardado(url)
                avisoCorrecto = true
            case let .failure(error): aviso = AvisoExportacionUso.noEscrito(error)
            }
        } catch {
            aviso = AvisoExportacionUso.preparacion(error)
        }
    }
}
