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
    let almacen: AlmacenChatVLM
    let pestana: Binding<PestanaAsistente>
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @State private var aviso: String?
    @State private var avisoEsError = false

    private var titulo: String { almacen.conversacionActiva?.titulo ?? TextosZona02c.t("vista-asistente.titulo-chat") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            linea
            AvisoExportacionHistorial(texto: $aviso, esError: $avisoEsError)
        }
    }

    private var linea: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(verbatim: titulo).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.tail)
                .tooltipBrida(titulo)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("asistente.cabecera-recogida")
            MenuConversacionVLM(almacen: almacen, aviso: $aviso, avisoEsError: $avisoEsError)
            Spacer(minLength: Estilo.espacioControl)
            MenuBrida(TextosZona02c.t("vista-asistente.vista-accesible"), opciones: PestanaAsistente.allCases.map { ($0, $0.titulo) },
                      seleccion: pestana, mostrarEtiqueta: false)
                .fixedSize()
            MenuRecientesVLM(almacen: almacen)
            Button(TextosZona02a.t("chat.nueva-conversacion")) { almacen.nuevaConversacion() }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.ocupado)
                .fixedSize()
                .tooltipBrida(preferencias?.atajos.combinacion(de: "asistente.nueva")?.visible)
                .accessibilityLabel(TextosZona02a.t("chat.nueva-conversacion.accesible"))
            Button(TextosZona02a.t("chat.historial.titulo")) { almacen.mostrandoHistorial = true }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .tooltipBrida(preferencias?.atajos.combinacion(de: "asistente.historial")?.visible)
                .accessibilityLabel(TextosZona02a.t("chat.historial.accesible"))
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }
}

/// «⋯»: lo que se hace con la conversación abierta. Va junto a su nombre, esté recogida la cabecera o no.
struct MenuConversacionVLM: View {
    let almacen: AlmacenChatVLM
    @Binding var aviso: String?
    @Binding var avisoEsError: Bool

    var body: some View {
        if let conversacion = almacen.conversacionActiva {
            MenuAccionesBrida(TextosZona02a.t("chat.conversacion.acciones"), acciones: acciones(conversacion),
                              estiloIconoFila: true, iconoSiempreVisible: true)
                .accessibilityIdentifier("asistente.conversacion.acciones")
        }
    }

    private func acciones(_ conversacion: ConversacionVLM) -> [AccionMenuBrida] {
        [
            AccionMenuBrida(titulo: TextosZona02a.t("chat.renombrar")) { almacen.pedirRenombrado(conversacion.id) },
            AccionMenuBrida(titulo: TextosZona02a.t(conversacion.fijada ? "chat.desfijar" : "chat.fijar")) {
                almacen.alternarFijacion(conversacion.id)
            },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.hilo.buscar")) { almacen.vecesBuscarEnHilo += 1 },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-markdown"), abreGrupo: true) { exportar(conversacion, .markdown) },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-archivo")) { exportar(conversacion, .json) },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.borrar.titulo"), destructiva: true, habilitada: !almacen.ocupado, abreGrupo: true) {
                almacen.conversacionParaBorrar = conversacion.id
            },
        ]
    }

    private func exportar(_ conversacion: ConversacionVLM, _ formato: FormatoExportacionHistorial) {
        guard let resultado = ExportacionHistorialChatVLM.guardar([conversacion], carpetaNombre: nil, nombre: conversacion.titulo,
                                                                  formato: formato) else { return }
        (aviso, avisoEsError) = resultado
    }
}

/// Las últimas conversaciones, para cambiar sin abrir el historial.
struct MenuRecientesVLM: View {
    static let maximo = 8
    let almacen: AlmacenChatVLM

    static func recientes(_ conversaciones: [ConversacionVLM]) -> [ConversacionVLM] {
        Array(conversaciones.sorted { $0.actualizada > $1.actualizada }.prefix(maximo))
    }

    var acciones: [AccionMenuBrida] {
        Self.recientes(almacen.conversaciones).map { conversacion in
            let titulo = conversacion.titulo.count > 48 ? "\(conversacion.titulo.prefix(47))…" : conversacion.titulo
            return AccionMenuBrida(titulo: almacen.tieneBorrador(conversacion.id) ? TextosZona02a.t("chat.sin-enviar.titulo", titulo) : titulo,
                                   marcada: conversacion.id == almacen.conversacionActivaID) { almacen.abrir(conversacion.id) }
        }
    }

    var body: some View {
        let acciones = acciones
        MenuAccionesBrida(TextosZona02a.t("chat.recientes"), acciones: acciones, alinearMenuDerecha: true)
            .fixedSize()
            .disabled(acciones.isEmpty)
            .accessibilityLabel(TextosZona02a.t("chat.recientes.accesible"))
    }
}

/// Los atajos de la conversación valen mientras el Asistente está delante, esté o no su botón a la vista.
struct AtajosConversacionVLM: View {
    let almacen: AlmacenChatVLM
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?

    var body: some View {
        ZStack {
            boton("asistente.nueva", TextosZona02a.t("chat.nueva-conversacion")) { if !almacen.ocupado { almacen.nuevaConversacion() } }
            boton("asistente.historial", TextosZona02a.t("chat.historial.titulo")) { almacen.mostrandoHistorial = true }
        }
    }

    private func boton(_ comando: String, _ titulo: String, _ accion: @escaping () -> Void) -> some View {
        BotonSoloAtajo(titulo, accion: accion).keyboardShortcut(preferencias?.atajos.clave(de: comando))
    }
}

/// Un botón que solo existe por su atajo: tiene nombre, pero ni se ve ni ocupa sitio.
struct BotonSoloAtajo: View {
    let titulo: String
    let accion: () -> Void

    init(_ titulo: String, accion: @escaping () -> Void) {
        self.titulo = titulo
        self.accion = accion
    }

    var body: some View {
        Button(action: accion) { Color.clear.frame(width: 0, height: 0) }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(titulo).frame(width: 0, height: 0)
            .opacity(0).accessibilityHidden(true).focusable(false)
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
