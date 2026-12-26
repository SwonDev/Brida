//
//  VistaMotores+DosUsuarios.swift — barrido `paralelo-2` (dos usuarios)
//
//  Cifras publicadas por el barrido existente. No se lanza una nueva medida
//  desde la app: solo se muestran los resultados con su fecha y versión.
//

import GestorModelosCore
import SwiftUI

/// Columnas del barrido de dos usuarios: el motor ocupa el ancho sobrante; las cifras, a la derecha.
private nonisolated enum ColumnaDosUsuarios: Hashable, Sendable { case motor, porUsuario, total, tiempo }

/// Un motor del barrido con su hoja publicada.
private struct FilaDosUsuarios: Identifiable {
    let motor: String
    let hoja: HojaCurva
    var id: String { motor }
}

struct GrupoDosUsuarios: View {
    let curvas: RespuestaCurvas?
    let modelo: String
    let motores: [String]

    private func hoja(_ motor: String) -> HojaCurva? {
        curvas?.hoja(modelo: modelo, motor: motor, tipo: "paralelo-2")
    }

    private func numero(_ valor: Double?) -> String {
        valor.map { FormatoNumeros.decimal($0, fraccion: 2...2) } ?? TextosZona02d.t("comun.sin-dato")
    }

    private var hojas: [FilaDosUsuarios] {
        motores.filter { !$0.isEmpty }.compactMap { motor in
            hoja(motor).map { FilaDosUsuarios(motor: motor, hoja: $0) }
        }
    }

    private var columnas: [ColumnaTabla<ColumnaDosUsuarios>] {
        [
            ColumnaTabla(.motor, TextosZona02d.t("comun.motor"), ancho: .flexible(minimo: 120)),
            ColumnaTabla(.porUsuario, TextosZona02d.t("motores.dosusuarios.por-usuario"), ancho: .fijo(84), alineacion: .fin),
            ColumnaTabla(.total, TextosZona02d.t("motores.dosusuarios.total"), ancho: .fijo(64), alineacion: .fin),
            ColumnaTabla(.tiempo, TextosZona02d.t("motores.dosusuarios.tiempo"), ancho: .fijo(64), alineacion: .fin),
        ]
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.dosusuarios.titulo"),
                   detalle: TextosZona02d.t("motores.dosusuarios.detalle")) {
            if hojas.isEmpty {
                Text(TextosZona02d.t("motores.dosusuarios.vacio"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            } else {
                TablaBrida(tabla: "dos-usuarios", columnas: columnas, datos: hojas) { fila in
                    VStack(alignment: .leading, spacing: 2) {
                        FilaTablaBrida(tabla: "dos-usuarios", columnas: columnas) { columna in
                            celda(fila, columna.clave).medirContenidoTabla()
                        }
                        Text(detalle(fila.hoja))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text(TextosZona02d.t("motores.dosusuarios.nota"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func celda(_ fila: FilaDosUsuarios, _ clave: ColumnaDosUsuarios) -> some View {
        switch clave {
        case .motor:
            Text(PresentacionEvento.motorPresentado(fila.motor) ?? fila.motor)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.tail)
                .tooltipBrida(PresentacionEvento.motorPresentado(fila.motor) ?? fila.motor)
        case .porUsuario:
            cifra(numero(fila.hoja.tokSMediana))
        case .total:
            cifra(numero(fila.hoja.tokSAgregado))
        case .tiempo:
            cifra(fila.hoja.paredS.map { FormatoNumeros.segundos($0) })
        }
    }

    private func cifra(_ valor: String?) -> some View {
        let texto = valor ?? TextosZona02d.t("comun.sin-dato")
        return Text(texto).font(Estilo.mono(12)).monospacedDigit()
            .foregroundStyle(valor == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
            .lineLimit(1).tooltipBrida(texto)
    }

    private func detalle(_ hoja: HojaCurva) -> String {
        let pasadas = hoja.pasadas.map {
            TextosZona02d.cantidad($0, uno: "motores.dosusuarios.pasada-uno", varios: "motores.dosusuarios.pasadas-otros")
        } ?? TextosZona02d.t("motores.dosusuarios.pasadas-sin-dato")
        let version = hoja.versionMotor.map { TextoLegible.limpiar($0) } ?? TextosZona02d.t("motores.dosusuarios.version-sin-dato")
        return "\(pasadas) · \(FormatoNumeros.fecha(texto: hoja.fecha)) · \(version)"
    }
}
