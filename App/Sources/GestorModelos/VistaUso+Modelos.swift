//
//  VistaUso+Modelos.swift — qué modelos han trabajado y cuánto
//
//  Una fila por modelo, de más a menos peticiones, con su velocidad de verdad. Debajo, si alguno contesta más despacio
//  desde que se actualizó su motor.
//

import GestorModelosCore
import SwiftUI

/// Lo que ha hecho un modelo en el rango, sumadas todas sus horas y sus motores.
struct UsoDeModelo: Identifiable, Equatable, Sendable {
    let id: String
    let peticiones: Int
    let tokS: Double?

    static func ranking(_ uso: RespuestaUso?) -> [UsoDeModelo] {
        guard let uso else { return [] }
        return Dictionary(grouping: uso.filas, by: \.modelo).map { modelo, filas in
            let totales = UsoDatos.totales(uso.con(filas: filas))
            return UsoDeModelo(id: modelo, peticiones: totales.peticiones, tokS: totales.decodeTokS)
        }
        .filter { $0.peticiones > 0 }
        .sorted { ($0.peticiones, $1.id) > ($1.peticiones, $0.id) }
    }
}

struct ModelosUso: View {
    let uso: RespuestaUso?
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @State private var verTodos = false

    private static let primeros = 6

    var body: some View {
        let ranking = UsoDeModelo.ranking(uso)
        let maximo = Double(max(1, ranking.first?.peticiones ?? 1))
        PanelBrida(titulo: TextosZona02d.t("uso.modelos.titulo")) {
            if ranking.isEmpty {
                Text(TextosZona02d.t("uso.sin-actividad")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                ForEach(verTodos ? ranking : Array(ranking.prefix(Self.primeros))) { modelo in
                    fila(modelo, fraccion: Double(modelo.peticiones) / maximo)
                }
            }
            if ranking.count > Self.primeros {
                Button(verTodos ? TextosZona02d.t("espacio.ver-menos")
                                : TextosZona02d.t("espacio.ver-resto", FormatoNumeros.entero(ranking.count - Self.primeros))) {
                    verTodos.toggle()
                }
                .buttonStyle(.bridaSecundario)
            }
            RegresionesUso(uso: uso)
        }
    }

    private func fila(_ modelo: UsoDeModelo, fraccion: Double) -> some View {
        let nombre = almacen?.nombreVisibleModelo(modelo.id) ?? NombreModelo.visible(modelo.id).nombre
        return HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            IconoModelo(id: modelo.id, tamano: 24, nombre: nombre)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
                        .tooltipBrida(modelo.id)
                    Spacer(minLength: 0)
                    Text(FormatoNumeros.entero(modelo.peticiones)).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).monospacedDigit().fixedSize()
                }
                BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4)
                if let tokS = modelo.tokS {
                    Text(FormatoNumeros.tokS(tokS)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Avisa si un modelo va más lento desde la última actualización de su motor. Si no, una línea tranquila.
struct RegresionesUso: View {
    let uso: RespuestaUso?
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    private var avisos: [AvisoCache] {
        MotorDatos.regresiones(uso, instalados: almacen?.idsInstalados, nombres: almacen?.nombresModelos ?? [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            if avisos.isEmpty {
                linea(.aplicado, Estilo.estadoActivo, TextosZona02d.t("uso.resumen.sin-regresiones"))
            } else {
                ForEach(avisos) { linea(.aviso, Estilo.estadoTrabajando, "\($0.titular). \($0.resumen)") }
            }
        }
    }

    private func linea(_ icono: IconoBrida, _ color: Color, _ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(color).accessibilityHidden(true)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
