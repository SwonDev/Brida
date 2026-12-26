//
//  PanelEleccionVoz.swift — con qué voz habla Brida, con qué dictado escucha y por qué
//
//  Las cifras son las del último banco de esta máquina. Sin medir no hay
//  cifras, y si un idioma no se pudo medir se dice el motivo.
//

import GestorModelosCore
import SwiftUI

struct PanelEleccionVoz: View {
    @Bindable var almacen: AlmacenEleccionVoz

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("voz.eleccion.titulo"), detalle: TextosZona02d.t("voz.eleccion.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let opciones = almacen.opciones {
                    eleccion(.tts, opciones)
                    eleccion(.dictado, opciones)
                    ReglaBrida()
                    medidas(opciones)
                } else if almacen.aviso == nil {
                    ayuda(TextosZona02d.t("voz.eleccion.leyendo"))
                }
                if let aviso = almacen.aviso {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                        if almacen.opciones == nil {
                            Button(TextosZona02d.t("comun.reintentar")) { Task { await almacen.cargar() } }
                                .buttonStyle(.bridaSecundario)
                        }
                    }
                }
            }
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if ArgumentosCaptura.esCaptura {
                almacen.sembrar(opciones: SemillaCapturaVoz.opciones(), banco: SemillaCapturaVoz.banco())
                return
            }
#endif
            await almacen.cargar()
        }
    }

    // MARK: - Elección

    private func titulo(_ uso: UsoVoz) -> String {
        switch uso {
        case .tts: TextosZona02d.t("voz.eleccion.voz")
        case .dictado: TextosZona02d.t("voz.eleccion.dictado")
        }
    }

    private func eleccion(_ uso: UsoVoz, _ opciones: OpcionesVoz) -> some View {
        let actual = opciones[uso]
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo(uso))
            if let elegido = actual.elegido {
                HStack(spacing: Estilo.espacioControl) {
                    MenuBrida(titulo(uso), opciones: menu(uso, actual),
                              seleccion: Binding(get: { almacen.seleccion(uso) },
                                                 set: { cambiar(uso, a: $0) }),
                              mostrarEtiqueta: false)
                    if uso == .tts, elegido.ficha.voces.count > 1 {
                        MenuBrida(TextosZona02d.t("voz.eleccion.timbre"),
                                  opciones: elegido.ficha.voces.map { ($0, Self.nombre(voz: $0)) },
                                  seleccion: Binding(get: { elegido.ficha.voz ?? "" },
                                                     set: { cambiar(voz: $0) }))
                    }
                    Spacer(minLength: 0)
                }
                .disabled(almacen.ocupado || almacen.midiendo)
                ayuda(elegido.motivo)
            } else {
                ayuda(TextosZona02d.t(uso == .tts ? "voz.eleccion.sin-voces" : "voz.eleccion.sin-dictado"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titulo(uso))
    }

    private func cambiar(_ uso: UsoVoz, a nueva: AlmacenEleccionVoz.Seleccion) {
        Task { await almacen.elegir(uso, nueva) }
    }

    private func cambiar(voz nueva: String) {
        Task { await almacen.elegir(voz: nueva) }
    }

    private func menu(_ uso: UsoVoz, _ actual: OpcionesUsoVoz) -> [(valor: AlmacenEleccionVoz.Seleccion, titulo: String)] {
        // Con la automática puesta, el menú dice también a quién ha elegido.
        let automatica = actual.automatico && actual.elegido != nil
            ? TextosZona02d.t("voz.eleccion.automatica-con", actual.elegido?.ficha.nombre ?? "")
            : TextosZona02d.t("voz.eleccion.automatica")
        return [(.automatica, automatica)] + actual.instalados.map { (.modelo($0.id), $0.ficha.nombre) }
    }

    /// «ef_dora» y «serena» son claves del modelo; en el menú se leen como nombres.
    static func nombre(voz: String) -> String {
        let partes = voz.split(separator: "_")
        return (partes.count > 1 && partes[0].count == 2 ? partes.dropFirst() : partes[...])
            .map(\.capitalized).joined(separator: " ")
    }

    private func ayuda(_ texto: String) -> some View {
        Text(texto)
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Medidas

    private func medidas(_ opciones: OpcionesVoz) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.eleccion.medidas"))
            if opciones.medido != nil {
                tabla(opciones)
                ayuda(opciones.medidasVigentes
                      ? TextosZona02d.t("voz.eleccion.medido-el", FormatoNumeros.fecha(texto: opciones.medido))
                      : TextosZona02d.t("voz.eleccion.medida-caducada", FormatoNumeros.fecha(texto: opciones.medido)))
            } else {
                ayuda(TextosZona02d.t("voz.eleccion.sin-medir"))
            }
            banco(opciones)
        }
    }

    private func tabla(_ opciones: OpcionesVoz) -> some View {
        Grid(alignment: .leading, horizontalSpacing: Estilo.espacioTarjeta, verticalSpacing: Estilo.espacioMicro) {
            GridRow {
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.modelo"))
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.fallos-es")).gridColumnAlignment(.trailing)
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.fallos-en")).gridColumnAlignment(.trailing)
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.fallos-zh")).gridColumnAlignment(.trailing)
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.primero")).gridColumnAlignment(.trailing)
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.completo")).gridColumnAlignment(.trailing)
                EtiquetaBrida(TextosZona02d.t("voz.eleccion.corte")).gridColumnAlignment(.trailing)
            }
            ForEach(UsoVoz.allCases, id: \.self) { uso in
                ForEach(opciones[uso].instalados.filter { !$0.medidas.isEmpty }) { modelo in
                    ReglaBrida()
                    fila(modelo, idioma: opciones.idioma)
                }
            }
        }
        .tooltipBrida(TextosZona02d.t("voz.eleccion.como-leer"))
    }

    static let idiomas = ["es", "en", "zh"]

    private func fila(_ modelo: ModeloVozInstalado, idioma: String) -> some View {
        let propia = modelo.medidas[idioma]
        return GridRow {
            Text(modelo.ficha.nombre)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Self.idiomas, id: \.self) { idioma in
                cifra(modelo.medidas[idioma]?.error.map { FormatoNumeros.porcentaje($0) })
                    .tooltipBrida(modelo.medidas[idioma]?.noMedido)
            }
            cifra((propia?.primerTrozoS ?? propia?.primerTextoS).map { FormatoNumeros.segundos($0) })
            cifra(propia?.esperaS.map { FormatoNumeros.segundos($0) })
            cifra(propia?.interrupcionS.map { FormatoNumeros.segundos($0) })
        }
    }

    private func cifra(_ texto: String?) -> some View {
        Text(texto ?? "—")
            .font(Estilo.mono(12)).monospacedDigit()
            .foregroundStyle(texto == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
            .accessibilityLabel(texto ?? TextosZona02d.t("comun.sin-dato"))
    }

    // MARK: - Banco

    @ViewBuilder
    private func banco(_ opciones: OpcionesVoz) -> some View {
        if almacen.midiendo, let banco = almacen.banco {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(banco.aplazadoMotivo ?? banco.modelo.map {
                    TextosZona02d.t("voz.eleccion.midiendo", "\($0.numero)", "\($0.total)", $0.nombre)
                } ?? TextosZona02d.t("voz.eleccion.preparando"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                BarraCapacidad(fraccion: banco.fraccion, tinte: Estilo.estadoTrabajando,
                               etiquetaAccesible: TextosZona02d.t("voz.eleccion.progreso"))
                Button(TextosZona02d.t("comun.cancelar")) { Task { await almacen.cancelarMedida() } }
                    .buttonStyle(.bridaSecundario)
                    .disabled(!banco.cancelable)
            }
        } else {
            ForEach(almacen.banco?.saltados ?? [], id: \.nombre) { saltado in
                ayuda(TextosZona02d.t("voz.eleccion.saltado", saltado.nombre, saltado.motivo))
            }
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t(opciones.medido == nil ? "voz.eleccion.medir" : "voz.eleccion.medir-otra-vez")) {
                    Task { await almacen.medir() }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(!opciones.medible || almacen.ocupado)
                ayuda(TextosZona02d.t(opciones.medible ? "voz.eleccion.que-hace-medir" : "voz.eleccion.falta-dictado"))
            }
        }
    }
}
