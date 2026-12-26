//
//  CabeceraConversacion.swift — al conversar, la cabecera del Asistente se recoge en una línea
//
//  El título, la explicación y las pestañas sirven para llegar; conversando le quitan sitio a lo que se lee. Se recogen al
//  empezar y vuelven al subir hasta el principio o al empezar otra. En la línea que queda está lo mismo: qué conversación
//  es, las demás vistas en un menú, empezar otra y el historial, todo al alcance del teclado.
//

import GestorModelosCore
import SwiftUI

/// Cuándo se recoge y cuándo vuelve.
nonisolated enum PlegadoCabecera {
    struct Medida: Equatable {
        /// Cuánto se ha bajado, cuánto mide todo y cuánto se ve.
        var bajado: CGFloat, contenido: CGFloat, visible: CGFloat
    }

    static let alBajar: CGFloat = 80
    /// Lo que gana el hilo al recogerla, con margen: por debajo de esto, recogerla deja el hilo sin nada que desplazar, vuelve
    /// arriba solo y la cabecera entraría y saldría sin parar.
    static let holgura: CGFloat = 200

    /// `aMano`: lo mueve la persona, no la app al llegar texto.
    static func siguiente(_ recogida: Bool, de antes: Medida, a ahora: Medida, aMano: Bool) -> Bool {
        if recogida {
            let subeDelTodo = ahora.bajado <= 1 && antes.bajado > 1
            return !(aMano && subeDelTodo && ahora.contenido > ahora.visible + 1)
        }
        return ahora.bajado > alBajar && ahora.contenido - ahora.visible > alBajar + holgura
    }
}

/// La línea que queda arriba mientras se conversa.
struct CabeceraConversacion: View {
    let titulo: String
    let pestana: Binding<PestanaAsistente>
    let ocupado: Bool
    let nueva: () -> Void
    let historial: () -> Void

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(verbatim: titulo).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.tail)
                .tooltipBrida(titulo)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("asistente.cabecera-recogida")
            Spacer(minLength: Estilo.espacioControl)
            MenuBrida(TextosZona02c.t("vista-asistente.vista-accesible"), opciones: PestanaAsistente.allCases.map { ($0, $0.titulo) },
                      seleccion: pestana, mostrarEtiqueta: false)
                .fixedSize()
            Button(TextosZona02a.t("chat.nueva-conversacion"), action: nueva)
                .buttonStyle(.bridaSecundario)
                .disabled(ocupado)
                .fixedSize()
                .accessibilityLabel(TextosZona02a.t("chat.nueva-conversacion.accesible"))
            Button(TextosZona02a.t("chat.historial.titulo"), action: historial)
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .accessibilityLabel(TextosZona02a.t("chat.historial.accesible"))
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }
}

/// Encoge su contenido hasta nada, sin desmontarlo, y lo saca del teclado y de VoiceOver.
struct Recogible: ViewModifier {
    let recogida: Bool
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: recogida ? 0 : nil, alignment: .bottom)
            .clipped()
            .opacity(recogida ? 0 : 1)
            .disabled(recogida)
            .accessibilityHidden(recogida)
            .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: recogida)
    }
}
