//
//  AlmacenamientoBarraVista.swift — el bloque «Almacenamiento» de la barra
//
//  Una fila por almacenamiento conectado: nombre y tipo, papel a la derecha, barra de
//  ocupación y espacio libre. Sin `almacenamientos.json` (o sin ninguno conectado) la
//  sección enseña el estado de montaje y un «Comprobar de nuevo».
//

import GestorModelosCore
import SwiftUI

enum AlmacenamientoBarraVista {

    /// Filas visibles. Función pura: las pruebas comprueban que sin archivo no hay bloque
    /// y que un volumen cuya ruta ya no existe no enseña inventario.
    nonisolated static func filas(_ instantanea: InstantaneaBarra) -> [AlmacenamientoConectado] {
        (instantanea.almacenamientos?.almacenamientos ?? []).filter {
            FileManager.default.fileExists(atPath: $0.ruta)
        }
    }

    /// «870 GB libres de 2 TB».
    nonisolated static func espacio(_ almacenamiento: AlmacenamientoConectado) -> String {
        TextosZona02e.t("barra.almacenamiento.espacio", FormatoNumeros.bytes(almacenamiento.libreBytes), FormatoNumeros.bytes(almacenamiento.totalBytes))
    }

    /// La fila de un almacenamiento conectado. Función estática: la usa la sección
    /// «Almacenamiento» del panel y las pruebas comprueban sus cifras.
    nonisolated static func fila(vm: BarraVM, almacenamiento: AlmacenamientoConectado) -> some View {
        FilaAlmacenamientoBarra(vm: vm, almacenamiento: almacenamiento)
    }
}

struct FilaAlmacenamientoBarra: View {
    let vm: BarraVM
    let almacenamiento: AlmacenamientoConectado

    var body: some View {
        let nombre = almacenamiento.nombreVisible(troncal: vm.nombreAlmacenamiento)
        let espacio = AlmacenamientoBarraVista.espacio(almacenamiento)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(TextosZona02e.t("barra.almacenamiento.fila", nombre, almacenamiento.tipoLegible))
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                Spacer(minLength: 8)
                if let papeles = almacenamiento.papelesTexto {
                    Text(papeles)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
            }
            BarraCapacidad(fraccion: almacenamiento.fraccionOcupada,
                           etiqueta: TextosZona02e.t("barra.almacenamiento.ocupacion", nombre))
            Text(espacio)
                .font(DisenoBarra.mono(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .monospacedDigit()
                .enteroBarra()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02e.t("barra.almacenamiento.accesible", nombre, almacenamiento.tipoLegible, almacenamiento.papelesTexto.map { ", \($0)" } ?? "", espacio))
    }
}