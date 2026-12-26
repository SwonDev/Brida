//
//  ResumenEnMarchaVista.swift — «2 cargados · 58 de 104 GB», arriba del Inventario
//
//  Contesta de un vistazo qué está encendido y cuánto ocupa. No depende de la búsqueda ni de los filtros: los
//  nombra todos aunque la lista enseñe otra cosa, y pulsar uno lleva a su fila.
//

import GestorModelosCore
import SwiftUI

struct ResumenEnMarchaVista: View {
    let enMarcha: ModelosEnMarcha
    /// Lo que caben los modelos de este Mac entre todos, la misma cifra en toda la app.
    let paraModelosGib: Double?
    /// Esa cifra se está leyendo: la barra guarda su sitio, vacía, y la lista de debajo no baja al llegar.
    var leyendoCapacidad = false
    let nombre: (ModeloEnMarcha) -> String
    let abrir: (String) -> Void

    private var resumen: ResumenEnMarcha { ResumenEnMarcha(enMarcha) }

    var body: some View {
        let resumen = resumen
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioTarjeta) {
                Text(Self.titulo(resumen)).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let memoria = resumen.memoria(paraModelosGib: paraModelosGib) {
                    Text(memoria).font(Estilo.encabezado).foregroundStyle(Estilo.texto).monospacedDigit()
                }
            }
            if let fraccion = resumen.fraccion(paraModelosGib: paraModelosGib)
                ?? (leyendoCapacidad && resumen.memoriaGib > 0 ? 0 : nil) {
                BarraCapacidad(fraccion: fraccion, tinte: fraccion >= 0.9 ? Estilo.estadoTrabajando : Estilo.acento, altura: 4)
                    .accessibilityHidden(true)
            }
            if !resumen.encendidos.isEmpty {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(resumen.encendidos) { modelo in
                        Button { abrir(modelo.id) } label: {
                            HStack(spacing: Estilo.espacioMicro) {
                                Circle().fill(Estilo.estadoActivo).frame(width: 6, height: 6).accessibilityHidden(true)
                                Text(nombre(modelo)).foregroundStyle(Estilo.texto).lineLimit(1)
                                Text(Self.memoria(modelo))
                                    .foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                            }
                        }
                        .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                        .fixedSize()
                    }
                }
            }
            if let nota = Self.nota(resumen, nombre: nombre) {
                Text(nota).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("en-marcha.accesible"))
    }

    static func titulo(_ resumen: ResumenEnMarcha) -> String {
        resumen.encendidos.isEmpty
            ? TextosZona02d.t("en-marcha.ninguno")
            : TextosZona02d.cantidad(resumen.encendidos.count, uno: "en-marcha.uno", varios: "en-marcha.varios")
    }

    /// «2 cargados · 58 de 104 GB»: lo mismo en una línea, para Inicio. Si no cabe, se parte por el punto y nunca una cifra.
    static func linea(_ resumen: ResumenEnMarcha, paraModelosGib: Double?) -> String {
        [titulo(resumen), resumen.memoria(paraModelosGib: paraModelosGib)].compactMap { $0?.replacing(" ", with: "\u{00A0}") }
            .joined(separator: "\u{00A0}· ")
    }

    private static func memoria(_ modelo: ModeloEnMarcha) -> String {
        modelo.memoriaGib.map { FormatoNumeros.gib($0) } ?? TextosZona02d.t("en-marcha.sin-medir")
    }

    /// Lo que también está en marcha sin ser un modelo con el que se habla.
    static func nota(_ resumen: ResumenEnMarcha, nombre: (ModeloEnMarcha) -> String) -> String? {
        var frases: [String] = []
        if !resumen.servicios.isEmpty {
            let servicios = resumen.servicios.map { "\(nombre($0)) · \(memoria($0))" }
            frases.append(TextosZona02d.t("en-marcha.servicios", TextosZona02d.lista(servicios)))
        }
        if !resumen.ajenos.isEmpty {
            let programas = resumen.ajenos.map { "\(HuecoMemoria.nombre($0)) · \(FormatoNumeros.gib($0.memoriaGib))" }
            frases.append(TextosZona02d.t("en-marcha.fuera", TextosZona02d.lista(programas)))
        }
        return frases.isEmpty ? nil : FormatoNumeros.unirFrases(frases)
    }
}
