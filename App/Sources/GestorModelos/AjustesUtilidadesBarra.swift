//
//  AjustesUtilidadesBarra.swift — panel «Utilidades de la barra de menús» de Ajustes
//
//  Las utilidades se eligen y se usan en la barra de menús. Aquí se cuenta que existen y se llega a ellas: buscar en Ajustes
//  «portapapeles» o «captura» tiene que llevar a alguna parte.
//

import BarraBrida
import GestorModelosCore
import SwiftUI

struct AjustesUtilidadesBarraVista: View {
    /// Una copia de pruebas o a medio desinstalar no la tiene.
    var hayBarra = ArranqueBarraBrida.hayBarra

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("utilidades-barra.titulo"), detalle: TextosZona02c.t("utilidades-barra.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02c.t(hayBarra ? "utilidades-barra.pie" : "utilidades-barra.sin-barra"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02c.t("utilidades-barra.boton")) { ArranqueBarraBrida.mostrarUtilidad(nil) }
                    .buttonStyle(.bridaSecundario)
                    .disabled(!hayBarra)
            }
        }
        .anclaAjuste("utilidades-barra.panel")
    }
}

/// Una utilidad en el buscador de Brida: su mismo icono de la barra, sobre la placa de las acciones.
struct PlacaUtilidadBrida: View {
    let id: IdUtilidadBarra
    var sobreMarca = false

    var body: some View {
        let tinta = TemaActivo.compartido.colores.tintas[.accion]
        let aparte = sobreMarca && [.bloque, .invertida].contains(Estilo.ficha.seleccion)
        IconoUtilidadBarra(id: id, juego: Estilo.ficha.iconos, color: aparte ? Estilo.texto : tinta?.icono ?? Estilo.texto)
            .frame(width: PlacaIconoBrida.lado, height: PlacaIconoBrida.lado)
            .background(aparte ? Estilo.superficieOpaca : tinta?.placa ?? Estilo.relleno, in: Estilo.formaMenuda)
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var utilidadesBarra: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "utilidades-barra", titulo: TextosZona02c.t("utilidades-barra.titulo"),
            entradas: [
                EntradaIndiceAjustes(id: "utilidades-barra.panel", control: TextosZona02c.t("utilidades-barra.boton"),
                                     terminos: ["utilidades", "barra de menús", "utilities", "菜单栏", "工具"]),
            ] + IdUtilidadBarra.allCases.map {
                EntradaIndiceAjustes(id: "utilidades-barra.\($0.rawValue)", control: $0.nombre, terminos: $0.palabras, ancla: "utilidades-barra.panel")
            })
    }
}
