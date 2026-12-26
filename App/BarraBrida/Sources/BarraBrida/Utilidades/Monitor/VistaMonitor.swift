//
//  VistaMonitor.swift — cuatro cifras en la fila y todo lo demás en su pantalla
//

import AppKit
import GestorModelosCore
import SwiftUI

/// La única fila más alta que las demás: lo suyo son cuatro cifras, no un estado.
struct FilaMonitor: View {
    let monitor: UtilidadMonitor

    var body: some View {
        let muestra = monitor.muestra
        HStack(alignment: .top, spacing: 12) {
            cifra(TextosMonitor.t("monitor.procesador"), muestra?.procesador.map(TextoMonitor.porcentaje), .procesador)
            if muestra == nil || muestra?.grafica != nil {
                cifra(TextosMonitor.t("monitor.grafica"), muestra?.grafica.map(TextoMonitor.porcentaje), .grafica)
            }
            cifra(TextosMonitor.t("monitor.memoria"), muestra?.memoria.map { FormatoNumeros.memoria(Int64($0.usada)) }, .memoria)
            cifra(TextosMonitor.t("monitor.red"), muestra?.red.map { TextoMonitor.velocidad($0.total) }, .red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(DisenoBarra.relleno)
        .accessibilityElement(children: .combine)
    }

    private func cifra(_ nombre: String, _ valor: String?, _ serie: UtilidadMonitor.Serie) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(nombre).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).fixedSize()
            Text(valor ?? " ")
                .font(DisenoBarra.mono(13)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
            LineaBarra(valores: monitor.linea(serie), alto: 20).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum TextoMonitor {
    static func porcentaje(_ fraccion: Double) -> String { FormatoNumeros.porcentaje(fraccion, decimales: 0...0) }
    /// Por debajo de 1 KB/s es ruido: se queda en cero.
    static func velocidad(_ bytes: Double) -> String { TextosMonitor.t("monitor.por-segundo", FormatoNumeros.bytes(Int64(bytes < 1_000 ? 0 : bytes))) }
}

struct VistaMonitor: View {
    @Bindable var monitor: UtilidadMonitor
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { almacen?.alCambiar() }) {
            if let muestra = monitor.muestra {
                if let procesador = muestra.procesador {
                    bloque(TextosMonitor.t("monitor.procesador"), TextoMonitor.porcentaje(procesador), .procesador,
                           detalle: TextosMonitor.t("monitor.procesador.detalle", TextoMonitor.porcentaje(muestra.programas ?? 0),
                                                    TextoMonitor.porcentaje(muestra.sistema ?? 0)))
                }
                if let grafica = muestra.grafica {
                    bloque(TextosMonitor.t("monitor.grafica"), TextoMonitor.porcentaje(grafica), .grafica)
                }
                if let memoria = muestra.memoria {
                    bloque(TextosMonitor.t("monitor.memoria"),
                           TextosMonitor.t("monitor.memoria.de", FormatoNumeros.decimal(Double(memoria.usada) / 1_073_741_824, fraccion: 0...0),
                                           FormatoNumeros.memoria(Int64(memoria.total))),
                           .memoria, detalle: Self.detalle(memoria), presion: memoria.presion.flatMap(PresionMacBarra.init))
                }
                trafico(muestra)
            } else {
                CargandoBarra(texto: TextosMonitor.t("monitor.midiendo"))
            }
            programas
            estadoDelMac
        }
    }

    static func detalle(_ memoria: MemoriaMonitor) -> String {
        var partes = [("monitor.memoria.apps", memoria.apps), ("monitor.memoria.fija", memoria.fija),
                      ("monitor.memoria.comprimida", memoria.comprimida), ("monitor.memoria.cache", memoria.cache)]
        if let swap = memoria.swap, swap > 0 { partes.append(("monitor.memoria.swap", swap)) }
        return partes.map { TextosMonitor.t($0.0, FormatoNumeros.memoria(Int64($0.1))) }.joined(separator: " · ")
    }

    private func bloque(_ titulo: String, _ valor: String, _ serie: UtilidadMonitor.Serie, detalle: String? = nil,
                        presion: PresionMacBarra? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(titulo).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto)
                if let presion {
                    PuntoEstadoBarra(tono: presion.tono)
                    Text(presion.texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario)
                }
                Spacer(minLength: 8)
                Text(valor).font(DisenoBarra.mono(13)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
            }
            LineaBarra(valores: monitor.linea(serie)).padding(.top, 4)
            if let detalle {
                Text(detalle).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).monospacedDigit().enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func trafico(_ muestra: MuestraMonitor) -> some View {
        if muestra.red != nil || muestra.disco != nil {
            HStack(alignment: .top, spacing: 16) {
                if let red = muestra.red {
                    columna(TextosMonitor.t("monitor.red"), .red, TextosMonitor.t("monitor.red.baja", TextoMonitor.velocidad(red.entra)),
                            TextosMonitor.t("monitor.red.sube", TextoMonitor.velocidad(red.sale)))
                }
                if let disco = muestra.disco {
                    columna(TextosMonitor.t("monitor.disco"), .disco, TextosMonitor.t("monitor.disco.lee", TextoMonitor.velocidad(disco.entra)),
                            TextosMonitor.t("monitor.disco.escribe", TextoMonitor.velocidad(disco.sale)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    private func columna(_ titulo: String, _ serie: UtilidadMonitor.Serie, _ una: String, _ otra: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(titulo).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto)
            LineaBarra(valores: monitor.linea(serie), alto: 20).padding(.top, 4)
            ForEach([una, otra], id: \.self) {
                Text($0).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoCuerpo).monospacedDigit().enteroBarra()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private static let altoFila: CGFloat = 24

    private var programas: some View {
        VStack(alignment: .leading, spacing: 6) {
            EtiquetaBarra(texto: TextosMonitor.t("monitor.programas")).accessibilityAddTraits(.isHeader)
            SelectorBarra(etiqueta: TextosMonitor.t("monitor.programas"),
                          opciones: GastoMonitor.allCases.map { ($0, TextosMonitor.t("monitor.gasto.\($0.rawValue)")) },
                          elegido: monitor.gasto, mini: true) { monitor.gasto = $0 }
            VStack(spacing: 0) {
                ForEach(monitor.consumos ?? []) { consumo in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: consumo.ruta))
                            .resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                        Text(consumo.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 8)
                        Text(Self.texto(consumo.valor, monitor.gasto))
                            .font(DisenoBarra.mono(12)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
                    }
                    .frame(minHeight: Self.altoFila)
                    .accessibilityElement(children: .combine)
                }
            }
            // Guarda su sitio para que el panel no salte al llegar la primera medida.
            .frame(minHeight: Self.altoFila * CGFloat(RepartoGasto.cuantos), alignment: .top)
            Text(Self.nota(monitor.gasto))
                .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    /// Qué mide la cifra y qué falta en la lista: el programa que más gasta puede ser de macOS.
    static func nota(_ gasto: GastoMonitor) -> String {
        let propia: String? = switch gasto {
        case .procesador: TextosMonitor.t("monitor.nota.procesador")
        case .memoria: nil
        case .energia: TextosMonitor.t("monitor.nota.energia")
        }
        return FormatoNumeros.unirFrases([propia, TextosMonitor.t("monitor.nota.cuenta")].compactMap { $0 })
    }

    static func texto(_ valor: Double, _ gasto: GastoMonitor) -> String {
        switch gasto {
        case .procesador: FormatoNumeros.porcentaje(valor)
        case .memoria: FormatoNumeros.memoria(Int64(valor))
        case .energia: TextosMonitor.t("monitor.vatios", FormatoNumeros.decimal(valor, fraccion: 1...1))
        }
    }

    private var estadoDelMac: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                PuntoEstadoBarra(tono: Self.termico(monitor.termico).tono)
                Text(TextosMonitor.t(Self.termico(monitor.termico).clave)).foregroundStyle(DisenoBarra.texto)
                Spacer(minLength: 8)
                if let bateria = monitor.bateria {
                    Text(TextosMonitor.t(bateria.enchufada ? "monitor.bateria.enchufada" : "monitor.bateria", TextoMonitor.porcentaje(bateria.nivel)))
                        .foregroundStyle(DisenoBarra.texto).monospacedDigit()
                }
            }
            if let desde = monitor.encendidoDesde {
                Text(TextosMonitor.t("monitor.encendido", FormatoNumeros.fecha(desde))).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
        }
        .font(DisenoBarra.lectura(11))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    static func termico(_ estado: ProcessInfo.ThermalState) -> (clave: String, tono: TonoEstadoBarra) {
        switch estado {
        case .nominal: ("monitor.termico.normal", .activo)
        case .fair: ("monitor.termico.templado", .activo)
        case .serious: ("monitor.termico.alto", .trabajando)
        case .critical: ("monitor.termico.critico", .error)
        @unknown default: ("monitor.termico.sin-dato", .desconocido)
        }
    }
}
