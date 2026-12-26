//
//  VistasEspacio.swift — lo que comparten Limpieza, Desinstalar y Discos en el panel
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que ocupa algo: «al menos» si no se pudo leer entero.
struct TamanoBarra: View {
    let bytes: Int64?
    var completa = true
    var atenuado = false

    var body: some View {
        Text(Self.texto(bytes, completa: completa))
            .font(DisenoBarra.mono(12))
            .foregroundStyle(atenuado || bytes == nil ? DisenoBarra.textoSecundario : DisenoBarra.texto)
            .monospacedDigit()
            .fixedSize()
            .accessibilityLabel(Self.dicho(bytes, completa: completa))
    }

    nonisolated static func texto(_ bytes: Int64?, completa: Bool) -> String {
        guard let bytes else { return "…" }
        return completa ? FormatoNumeros.bytes(bytes) : "≥ " + FormatoNumeros.bytes(bytes)
    }

    nonisolated static func dicho(_ bytes: Int64?, completa: Bool) -> String {
        guard let bytes else { return TextosEspacio.t("espacio.midiendo") }
        return completa ? FormatoNumeros.bytes(bytes) : TextosEspacio.t("espacio.al-menos", FormatoNumeros.bytes(bytes))
    }
}

/// El Acceso total al disco es optativo: se dice qué falta sin él y cómo darlo.
struct AccesoTotalBarra: View {
    let texto: String
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(TextosUtilidades.t("utilidades.permiso.ajustes")) { almacen?.permisos.pedir(.discoEntero) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

/// Qué se movió, qué se quedó y por qué, y cómo se libera el espacio.
struct ResultadoEspacioBarra: View {
    let titulo: String
    let quedadas: [ResultadoMudanza.Quedado]
    var aviso: String? = nil
    var hayPapelera = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(titulo).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
            ForEach(quedadas.prefix(6), id: \.ruta) { quedado in
                Text(TextosEspacio.t("espacio.quedo", (quedado.ruta as NSString).lastPathComponent, quedado.veto.texto))
                    .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.trabajando).enteroBarra()
            }
            if quedadas.count > 6 {
                Text(TextosEspacio.t("espacio.quedaron-mas", quedadas.count - 6)).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
            if let aviso { Text(aviso).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra().textSelection(.enabled) }
            if hayPapelera {
                HStack(alignment: .center, spacing: 8) {
                    Text(TextosEspacio.t("espacio.papelera")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(TextosEspacio.t("espacio.papelera.abrir")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true))
                    }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DisenoBarra.rellenoHover)
        .accessibilityElement(children: .contain)
    }
}

/// Lo elegido y el botón que lo mueve, siempre a la vista bajo la lista.
struct PieEleccionBarra: View {
    let texto: String
    let boton: String
    let activo: Bool
    let accion: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(texto).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
            Spacer(minLength: 8)
            Button(boton, action: accion).buttonStyle(EstiloBotonBarra(tipo: .primario)).aroFocoBarra().disabled(!activo).fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

/// La ruta desde la carpeta personal, como la escribe el Terminal.
/// Una carpeta como la nombra macOS: «Películas › Brida». Dentro de la carpeta personal, desde ella.
func carpetaLegible(_ ruta: String, casa: String) -> String {
    let suya = estaDentro(ruta, de: casa) && ruta != casa
    var actual = suya ? casa : "", nombres: [String] = []
    for parte in (suya ? String(ruta.dropFirst(casa.count)) : ruta).split(separator: "/") {
        actual += "/" + parte
        nombres.append(FileManager.default.displayName(atPath: actual))
    }
    return nombres.joined(separator: " › ")
}

func rutaCorta(_ ruta: String, casa: String) -> String { estaDentro(ruta, de: casa) ? "~" + ruta.dropFirst(casa.count) : ruta }
