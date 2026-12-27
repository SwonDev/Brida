//
//  ChatGuardadosX.swift — el chat del Asistente junto a lo guardado de X
//
//  Es el mismo chat que el de su sección, con sus herramientas y su historial. Lo único suyo es que en cada pregunta
//  acompaña lo que hay en pantalla: la publicación abierta o las que deja ver el filtro.
//

import GestorModelosCore
import SwiftUI

@MainActor
@Observable
final class ChatGuardadosX {
    static let compartido = ChatGuardadosX()

    var abierto = false
    /// Se crea al abrir el panel por primera vez, y la conversación sigue ahí al cerrarlo o al cambiar de sección.
    private(set) var almacen: AlmacenChatVLM?
    @ObservationIgnored private let crear: @MainActor () -> AlmacenChatVLM

    init(crear: @escaping @MainActor () -> AlmacenChatVLM = { AlmacenChatVLM.paraVentana() }) {
        self.crear = crear
    }

    /// En Descubrir, lo que se ve no son guardados: es esto lo que acompaña a la pregunta.
    @ObservationIgnored var descubridor: DescubridorX? { didSet { mira = descubridor != nil } }
    /// Para que el panel diga otra cosa en cuanto se cambia de vista.
    private(set) var mira = false

    func abrir(sobre modelo: ModeloX) {
        let chat = almacen ?? crear()
        chat.contextoDeSeccion = { [weak modelo, weak self] in
            if let descubridor = self?.descubridor { return descubridor.enPantalla?.texto }
            return modelo.flatMap(ContextoGuardadosX.texto)
        }
        almacen = chat
        abierto = true
    }
}

/// Lo que se le cuenta al modelo de lo que hay en pantalla. Lo escribió otra gente: va como dato y marcado.
enum ContextoGuardadosX {
    static let maximoPublicaciones = 25
    static let maximoCaracteres = 6_000
    private static let maximoAbierta = 4_000

    @MainActor
    static func texto(_ modelo: ModeloX) -> String? {
        if let id = modelo.seleccionado, let abierta = modelo.elementos.first(where: { $0.id == id }) {
            return [TextosZona02e.t("x.chat.contexto.abierta"), bloque(1, abierta, modelo, detalle: true)].joined(separator: "\n\n")
        }
        let visibles = delante(modelo)
        guard !visibles.isEmpty else { return nil }
        let bloques = bloquesDeLista(modelo)
        let cabecera = TextosZona02e.t(modelo.seleccion.isEmpty ? "x.chat.contexto.lista" : "x.chat.contexto.marcadas", FormatoNumeros.entero(bloques.count),
                                       FormatoNumeros.entero(visibles.count), FormatoNumeros.entero(modelo.elementos.count))
        return ([cabecera] + bloques).joined(separator: "\n\n")
    }

    /// De lo que se habla: las marcadas o, si no hay ninguna, las que se ven.
    @MainActor
    static func delante(_ modelo: ModeloX) -> [ElementoX] {
        modelo.seleccion.isEmpty ? modelo.filtrados : modelo.filtrados.filter { modelo.seleccion.contains($0.id) }
    }

    /// Las publicaciones de la lista que caben en una pregunta, por orden.
    @MainActor
    static func bloquesDeLista(_ modelo: ModeloX) -> [String] {
        var bloques: [String] = [], caracteres = 0
        for elemento in delante(modelo).prefix(maximoPublicaciones) {
            let siguiente = bloque(bloques.count + 1, elemento, modelo, detalle: false)
            guard caracteres + siguiente.count <= maximoCaracteres else { break }
            caracteres += siguiente.count
            bloques.append(siguiente)
        }
        return bloques
    }

    @MainActor
    private static func bloque(_ numero: Int, _ elemento: ElementoX, _ modelo: ModeloX, detalle: Bool) -> String {
        let suyas = modelo.categoriasDe[elemento.id] ?? []
        let nombres = modelo.categorias.filter { suyas.contains($0.id) }.map(\.titulo)
        let escrito = elemento.publicaciones.map(\.texto).filter { !$0.isEmpty }.joined(separator: "\n")
        let resumen = elemento.marcador?.resumen
        let nombradas = (elemento.marcador?.entidades ?? []).map { entidad in
            ([entidad.nombre] + entidad.urlsFuente.prefix(1)).joined(separator: " ")
        }
        let enlaces = elemento.publicaciones.flatMap(\.enlaces).map(\.url.absoluteString)
        var lineas = [ModeloX.autor(elemento.raiz.usuario) + " · " + ModeloX.tema(elemento).titulo + " · "
                          + (nombres.isEmpty ? ColeccionX.titulo(ModeloX.coleccion(elemento)) : nombres.joined(separator: ", ")),
                      elemento.raiz.urlCanonica]
        if detalle {
            lineas += [resumen, String(escrito.prefix(maximoAbierta))].compactMap(\.self)
            lineas += nombradas.prefix(20) + enlaces.prefix(20)
        } else {
            lineas.append(String((resumen ?? escrito).prefix(220)))
            lineas += [nombradas.prefix(4).joined(separator: " · ")] + enlaces.prefix(2)
        }
        let cuerpo = lineas.filter { !$0.isEmpty }.joined(separator: "\n")
        return TextosZona02e.t("x.chat.contexto.bloque", "\(numero)", MarcasAjenas.quitar(cuerpo))
    }
}

/// El panel: qué está viendo el Asistente, y su chat.
struct PanelChatGuardadosX: View {
    let modelo: ModeloX
    @Bindable var chat: ChatGuardadosX
    @Environment(EstadoSecciones.self) private var secciones

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cabecera
            ReglaBrida()
            if let almacen = chat.almacen {
                VistaChatVLM(almacen: almacen, ejemplos: ejemplos)
                    // Lo que haya cambiado de sitio se ve al acabar la respuesta.
                    .onChange(of: almacen.ocupado) { _, ocupado in
                        if !ocupado { Task { await modelo.cargar() } }
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-guardados-x")
        .accessibilityLabel(TextosZona02e.t("x.chat.titulo"))
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(TextosZona02e.t("x.chat.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let almacen = chat.almacen, !almacen.sinMensajes {
                    Button(TextosZona02e.t("x.chat.nueva")) { almacen.nuevaConversacion() }
                        .buttonStyle(.bridaSecundario)
                    Button(TextosZona02e.t("x.chat.ampliar")) { ampliar(almacen) }
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02e.t("x.chat.ampliar-ayuda"))
                        .disabled(almacen.ocupado)
                }
                Button(TextosZona02d.t("comun.cerrar")) { chat.abierto = false }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02e.t("x.chat.cerrar"))
            }
            Text(chat.mira ? Self.loQueVe(chat.descubridor) : Self.loQueVe(modelo)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioTarjeta)
    }

    static func loQueVe(_ descubridor: DescubridorX?) -> String {
        guard let cuantas = descubridor?.enPantalla?.cuantas else { return TextosZona02e.t("x.chat.ve-nada") }
        return TextosZona02e.t("x.chat.ve-descubrir", FormatoNumeros.entero(cuantas))
    }

    /// Lo que acompaña a la próxima pregunta, dicho a la persona.
    static func loQueVe(_ modelo: ModeloX) -> String {
        if let id = modelo.seleccionado, let abierta = modelo.elementos.first(where: { $0.id == id }) {
            return ModeloX.frase("chat-ve", autor: abierta.raiz.usuario) { TextosZona02e.t("x.chat.ve-abierta", $0) }
        }
        let visibles = ContextoGuardadosX.delante(modelo).count
        if visibles == 0 { return TextosZona02e.t("x.chat.ve-nada") }
        if visibles == 1, modelo.seleccion.isEmpty { return TextosZona02e.t("x.chat.ve-una") }
        let caben = ContextoGuardadosX.bloquesDeLista(modelo).count
        if !modelo.seleccion.isEmpty {
            return caben == visibles ? ModeloX.cuantas("x.chat.ve-marcadas", visibles)
                : TextosZona02e.t("x.chat.ve-marcadas-parte", FormatoNumeros.entero(caben), FormatoNumeros.entero(visibles))
        }
        return caben == visibles ? TextosZona02e.t("x.chat.ve-todas", FormatoNumeros.entero(visibles))
            : TextosZona02e.t("x.chat.ve-lista", FormatoNumeros.entero(caben), FormatoNumeros.entero(visibles))
    }

    private var ejemplos: [String] {
        if chat.mira {
            return ["x.chat.ejemplo.novedades", "x.chat.ejemplo.probar-primero", "x.chat.ejemplo.explica"].map { TextosZona02e.t($0) }
        }
        if modelo.seleccionado == nil, let categoria = modelo.categorias.first(where: { modelo.filtros.categorias.contains($0.id) })
            ?? modelo.categorias.first(where: { modelo.cuenta($0.id) > 0 }) {
            return [TextosZona02e.t("x.chat.ejemplo.aprender", categoria.titulo), TextosZona02e.t("x.chat.ejemplo.proyectos", categoria.titulo),
                    TextosZona02e.t("x.chat.ejemplo.resumen")]
        }
        return (modelo.seleccionado == nil ? ["x.chat.ejemplo.resumen", "x.chat.ejemplo.motores", "x.chat.ejemplo.probar"]
            : ["x.chat.ejemplo.investiga", "x.chat.ejemplo.sirve", "x.chat.ejemplo.desarrolla"]).map { TextosZona02e.t($0) }
    }

    private func ampliar(_ almacen: AlmacenChatVLM) {
        guard let id = almacen.conversacionActivaID else { return }
        chat.abierto = false
        secciones.abrirAsistente(.vision)
        AperturaChatBrida.abrir(id: id)
    }
}
