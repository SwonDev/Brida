//
//  VistaAvisosMac.swift — las cuatro comprobaciones y su estado
//

import GestorModelosCore
import SwiftUI

struct VistaAvisosMac: View {
    let utilidad: UtilidadAvisosMac
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { almacen?.alCambiar() }) {
            if let medida = utilidad.medida {
                cabecera
                bloqueDisco(medida.disco)
                bloqueMemoria(medida.memoria)
                bloqueCalor(medida.termico)
                bloqueBateria(medida.bateria)
            } else {
                CargandoBarra(texto: TextosAvisosMac.t("avisos.midiendo"))
            }
            NotasBarra(textos: [TextosAvisosMac.t("avisos.pie")])
        }
    }

    private var cabecera: some View {
        HStack(spacing: 8) {
            PuntoEstadoBarra(tono: utilidad.tono)
            Text(utilidad.estado)
                .font(DisenoBarra.lectura(14))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    // MARK: Cada comprobación

    private func bloqueDisco(_ disco: DiscoAvisos?) -> some View {
        guard let disco, disco.totalBytes > 0 else {
            return bloque(titulo: TextosAvisosMac.t("avisos.disco.titulo"), valor: "—",
                          estado: TextosAvisosMac.t("avisos.estado.sin-lectura"), gravedad: nil, barra: nil, ayuda: nil)
        }
        let activo = utilidad.aviso(.disco)
        return bloque(titulo: TextosAvisosMac.t("avisos.disco.titulo"),
                      valor: TextosAvisosMac.t("avisos.disco.valor", FormatoNumeros.bytes(disco.libreBytes), FormatoNumeros.bytes(disco.totalBytes)),
                      estado: activo.map(UtilidadAvisosMac.textoCorto) ?? TextosAvisosMac.t("avisos.disco.estado.libre"),
                      gravedad: activo?.gravedad, barra: disco.fraccionUsada,
                      ayuda: activo == nil ? TextosAvisosMac.t("avisos.disco.ayuda", FormatoNumeros.bytes(UmbralesAvisos.disco(.aviso, total: disco.totalBytes)))
                          : TextosAvisosMac.t("avisos.disco.que-hacer"))
    }

    private func bloqueMemoria(_ memoria: MemoriaAvisos?) -> some View {
        guard let memoria else {
            return bloque(titulo: TextosAvisosMac.t("avisos.memoria.titulo"), valor: "—",
                          estado: TextosAvisosMac.t("avisos.estado.sin-lectura"), gravedad: nil, barra: nil, ayuda: nil)
        }
        let activo = utilidad.aviso(.memoria)
        let duracion = FormatoNumeros.duracion(UmbralesAvisos.memoriaSostenida)
        let valor = TextosAvisosMac.t("avisos.memoria.valor", FormatoNumeros.decimal(memoria.usadaGib, fraccion: 0...0),
                                     FormatoNumeros.memoria(Int64(memoria.totalGib * 1_073_741_824)))
        let estado = activo.map(UtilidadAvisosMac.textoCorto) ?? (memoria.presion >= 2
            ? TextosAvisosMac.t("avisos.memoria.estado.elevada")
            : TextosAvisosMac.t("avisos.memoria.estado.normal"))
        let ayuda = activo == nil ? TextosAvisosMac.t("avisos.memoria.ayuda", duracion)
            : TextosAvisosMac.t("avisos.memoria.que-hacer", FormatoNumeros.duracion(max(1, ((utilidad.memoriaApurada ?? 0) / 60).rounded(.down)) * 60))
        let fraccion = memoria.totalGib > 0 ? min(1, max(0, memoria.usadaGib / memoria.totalGib)) : nil
        return bloque(titulo: TextosAvisosMac.t("avisos.memoria.titulo"), valor: valor, estado: estado,
                      gravedad: activo?.gravedad, barra: fraccion, ayuda: ayuda)
    }

    private func bloqueCalor(_ termico: ProcessInfo.ThermalState) -> some View {
        let activo = utilidad.aviso(.calor)
        let (valor, ayuda): (String, String?)
        switch termico {
        case .nominal:
            valor = TextosAvisosMac.t("avisos.calor.estado.normal"); ayuda = TextosAvisosMac.t("avisos.calor.ayuda")
        case .fair:
            valor = TextosAvisosMac.t("avisos.calor.estado.templado"); ayuda = TextosAvisosMac.t("avisos.calor.ayuda")
        case .serious:
            valor = TextosAvisosMac.t("avisos.calor.estado.alto"); ayuda = TextosAvisosMac.t("avisos.calor.ayuda.aviso")
        case .critical:
            valor = TextosAvisosMac.t("avisos.calor.estado.critico"); ayuda = TextosAvisosMac.t("avisos.calor.ayuda.critico")
        @unknown default:
            valor = TextosAvisosMac.t("avisos.estado.sin-lectura"); ayuda = nil
        }
        return bloque(titulo: TextosAvisosMac.t("avisos.calor.titulo"), valor: valor,
                      estado: activo.map(UtilidadAvisosMac.textoCorto), gravedad: activo?.gravedad, barra: nil, ayuda: ayuda)
    }

    private func bloqueBateria(_ bateria: BateriaMonitor?) -> some View {
        guard let bateria else {
            return bloque(titulo: TextosAvisosMac.t("avisos.bateria.titulo"), valor: "—",
                          estado: TextosAvisosMac.t("avisos.bateria.estado.sin"), gravedad: nil, barra: nil,
                          ayuda: TextosAvisosMac.t("avisos.bateria.ayuda.sin"))
        }
        let activo = utilidad.aviso(.bateria)
        let estado = bateria.enchufada
            ? TextosAvisosMac.t("avisos.bateria.estado.enchufada")
            : activo.map(UtilidadAvisosMac.textoCorto) ?? TextosAvisosMac.t("avisos.bateria.estado.descargando")
        return bloque(titulo: TextosAvisosMac.t("avisos.bateria.titulo"),
                      valor: FormatoNumeros.porcentaje(bateria.nivel, decimales: 0...0),
                      estado: estado, gravedad: activo?.gravedad, barra: min(1, max(0, bateria.nivel)),
                      ayuda: activo == nil ? TextosAvisosMac.t("avisos.bateria.ayuda", FormatoNumeros.porcentaje(UmbralesAvisos.bateriaAviso, decimales: 0...0))
                          : TextosAvisosMac.t("avisos.bateria.que-hacer"))
    }

    private func bloque(titulo: String, valor: String, estado: String?, gravedad: GravedadAviso?, barra: Double?, ayuda: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(titulo).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto)
                Spacer(minLength: 8)
                Text(valor).font(DisenoBarra.mono(12)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
            }
            if let estado {
                HStack(spacing: 6) {
                    if let gravedad { PuntoEstadoBarra(tono: gravedad.tono) }
                    Text(estado)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(gravedad.map { DisenoBarra.estadoColor($0.tono) } ?? DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
            }
            if let barra {
                BarraCapacidad(fraccion: barra, tinte: gravedad.map { DisenoBarra.estadoColor($0.tono) } ?? DisenoBarra.acento,
                               etiqueta: titulo)
            }
            if let ayuda {
                Text(ayuda).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        .accessibilityElement(children: .combine)
    }
}
