//
//  VistaAlmacenamiento+Conectados.swift — todos los almacenamientos conectados con su espacio
//
//  Lee `almacenamientos.json` (lo escribe el vigilante). Sin el archivo no se dibuja nada y la
//  sección sigue como antes; el desglose de debajo no depende de esta lectura.
//

import GestorModelosCore
import SwiftUI

struct PanelAlmacenamientosConectados: View {
    let lectura: LecturaAlmacenamientos
    let troncal: NombreAlmacenamiento
    let reintentar: () -> Void

    var body: some View {
        switch lectura {
        case .ausente:
            EmptyView()
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("conectados.cargando"), forma: .lineas)
        case .error(let causa):
            EstadoSinDatos(
                titulo: TextosZona02d.t("conectados.error-titulo"),
                causa: causa,
                esError: true
            ) { reintentar() }
        case .lista(let inventario):
            if !inventario.almacenamientos.isEmpty {
                PanelBrida(titulo: TextosZona02d.t("conectados.titulo"), detalle: inventario.conteoTexto) {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        ForEach(Array(inventario.almacenamientos.enumerated()), id: \.element.id) { indice, almacenamiento in
                            if indice > 0 { ReglaBrida() }
                            fila(almacenamiento)
                        }
                    }
                }
            }
        }
    }

    private func fila(_ almacenamiento: AlmacenamientoConectado) -> some View {
        let nombre = almacenamiento.nombreVisible(troncal: troncal)
        let espacio = TextosZona02d.t("conectados.espacio-libre", "\(FormatoNumeros.bytes(almacenamiento.libreBytes))", "\(FormatoNumeros.bytes(almacenamiento.totalBytes))",
                                      FormatoNumeros.porcentaje(almacenamiento.fraccionOcupada, decimales: 0...0))
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(TextosZona02d.t("comun.formato-dos-partes", "\(nombre)", "\(almacenamiento.tipoLegible)"))
                    .font(Estilo.valorTarjeta)
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Estilo.espacioControl)
                if let papeles = almacenamiento.papelesTexto {
                    Text(papeles)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                }
            }
            BarraCapacidad(fraccion: almacenamiento.fraccionOcupada, tinte: Estilo.acento, altura: 4)
            Text(espacio)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02d.t("conectados.accesible", "\(nombre)", "\(almacenamiento.tipoLegible)", "\(almacenamiento.papelesTexto.map { TextosZona02d.t("comun.separador-elemento", $0) } ?? "")", "\(espacio)"))
    }
}
