//
//  PermisoPortapapelesTerminal.swift — un programa del terminal quiere cambiar el portapapeles, y la persona no se lo ha pedido
//

import GestorModelosCore
import SwiftUI

/// Enseña entero lo que se copiaría y solo copia eso. Va dentro de una hoja de Brida.
struct PermisoPortapapelesTerminal: View {
    /// Lo que se ve y, si se permite, se copia.
    let texto: String
    /// Recibe el texto que copiar, o nada si no se permite.
    let decidir: (String?) -> Void

    init(_ pedido: String, decidir: @escaping (String?) -> Void) {
        texto = Self.sinTrucos(pedido)
        self.decidir = decidir
    }

    var body: some View {
        let lineas = texto.split(separator: "\n", omittingEmptySubsequences: false).count
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02c.t("motor-terminal.portapapeles"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(TextosZona02c.t("motor-terminal.portapapeles-detalle", FormatoNumeros.entero(texto.count), FormatoNumeros.entero(lineas)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            ScrollView {
                Text(texto)
                    .font(Estilo.codigo(13)).foregroundStyle(Estilo.textoCuerpo)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Estilo.espacioGrupo)
            }
            .barrasBrida()
            .frame(height: 140)
            .background(Estilo.superficieSecundaria)
            .marcoBrida(pieza: .control)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                // Intro no permite nada: un programa puede pedirlo justo cuando la persona está escribiendo.
                Button(TextosZona02c.t("motor-terminal.permitir")) { decidir(texto) }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02c.t("motor-terminal.no-permitir")) { decidir(nil) }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 360, idealWidth: 460, alignment: .leading)
    }

    /// Sin caracteres de control ni los que esconden texto o le dan la vuelta.
    nonisolated static func sinTrucos(_ texto: String) -> String {
        String(String.UnicodeScalarView(texto.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ![.control, .format, .privateUse].contains($0.properties.generalCategory)
        }))
    }
}
