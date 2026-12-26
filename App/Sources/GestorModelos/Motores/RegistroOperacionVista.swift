//
//  RegistroOperacionVista.swift — detalle estático de la operación `motor
//  instalar`
//
//  Sin consola, sin sondeo propio y sin animación: solo se vuelve a dibujar
//  cuando el almacén entrega un job nuevo o una consulta puntual del usuario.
//

import GestorModelosCore
import SwiftUI

struct RegistroOperacionVista: View {
    let resumen: ResumenOperacionMotor

    var body: some View {
        PanelBrida(titulo: TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.001"), detalle: TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.002")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.003"), PresentacionEvento.motorPresentado(resumen.motor) ?? TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.004"), anchoClave: 132)
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.005"), resumen.version ?? TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.004"), anchoClave: 132)
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.006"), resumen.origen, anchoClave: 132)
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.007"), resumen.integridad, anchoClave: 132)
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.008"), resumen.estado, anchoClave: 132)
                if let job = resumen.jobId {
                    FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.009"), job, anchoClave: 132)
                }
                ReglaBrida()
                if resumen.cronologiaDisponible {
                    ForEach(resumen.eventos) { evento in
                        filaEvento(evento)
                    }
                } else {
                    Text(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.010"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(resumen.eventos) { evento in
                        filaEvento(evento)
                    }
                }
                ReglaBrida()
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.011"), resumen.resultado, anchoClave: 132)
                FilaClaveValor(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.012"), resumen.rollback, anchoClave: 132)
                if let causa = resumen.causa {
                    Text(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.013", [String(describing: (causa))]))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(resumen.reparacionSoportada
                     ? TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.014")
                     : TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.015"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .destinoDesplazamiento("registro-motor")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.etiquetaAccesible(motor: resumen.motor))
    }

    /// Etiqueta de accesibilidad del registro: el motor con su nombre de presentación.
    static func etiquetaAccesible(motor: String?) -> String {
        TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.016", [String(describing: (PresentacionEvento.motorPresentado(motor) ?? TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.019")))])
    }

    private func filaEvento(_ evento: EventoOperacionMotor) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Estilo.espacioControl) {
                Text(evento.titulo)
                    .font(Estilo.mono(12))
                    .foregroundStyle(evento.actual ? Estilo.acento : Estilo.textoEnfasis)
                Text(evento.hora)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                if evento.actual {
                    InsigniaBrida(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.017"), tono: .trabajando)
                }
            }
            Text(evento.detalle)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.motoresregistrooperacionvistaswi.018", [String(describing: (evento.titulo)), String(describing: (evento.hora)), String(describing: (evento.detalle))]))
    }
}
