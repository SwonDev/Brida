//
//  VistaMarkdownChatVLM.swift — un texto escrito por un modelo: el Asistente, Documentos, Comparar y el Estudio
//
//  Las esquinas y el borde son solo del código y de las tablas. Un enlace se ve como tal y, antes de abrirse, dice adónde
//  lleva. Mientras se escribe, un bloque que ya está no se vuelve a componer.
//

import GestorModelosCore
import SwiftUI

struct VistaMarkdownChatVLM: View {
    let texto: String
    /// Prefijo estable del mensaje: identifica el bloque copiado sin repetir la respuesta entera.
    let clave: String
    /// El texto aún está llegando.
    var enCurso = false
    let copiado: String?
    let copiar: (_ clave: String, _ contenido: String) -> Void
    @State private var porAbrir: URL?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(\.openWindow) private var openWindow

    static let anchoParrafo: CGFloat = 680

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            // Los bloques solo se añaden al final mientras llega el texto: el índice es identidad estable.
            ForEach(Array(AnalizadorMarkdownChatVLM.bloques(texto, enCurso: enCurso).enumerated()), id: \.offset) { indice, bloque in
                BloqueMarkdownVista(bloque: bloque, clave: "\(clave)-\(indice)", copiado: copiado, primero: indice == 0, copiar: copiar)
                    .equatable()
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            abrir(url)
            return .handled
        })
        .dialogoBrida(TextosZona02a.t("markdown.enlace.titulo"), isPresented: Binding(get: { porAbrir != nil }, set: { if !$0 { porAbrir = nil } }),
                      mensaje: porAbrir.map(EnlaceDeRespuesta.visible) ?? "",
                      confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("markdown.enlace.abrir"), destructiva: false) {
                          if let porAbrir { NSWorkspace.shared.open(porAbrir) }
                      })
    }

    /// Desde un chat en su propia ventana, la ficha sale en la principal.
    private func traerPrincipal() {
        let principales = NSApp?.windows.filter { $0.identifier?.rawValue.hasPrefix(LimpiezaPreferencias.ventanaPrincipal) == true } ?? []
        guard !principales.contains(where: \.isKeyWindow) else { return }
        if let principal = principales.first {
            if principal.isMiniaturized { principal.deminiaturize(nil) }
            principal.makeKeyAndOrderFront(nil)
        } else { openWindow(id: LimpiezaPreferencias.ventanaPrincipal) }
    }

    /// Lo que ya está guardado de X se enseña en Brida; lo demás pregunta antes de salir al navegador.
    private func abrir(_ url: URL) {
        guard let secciones, let publicacion = URLCanonicaX.tweet(de: url.absoluteString) else {
            return porAbrir = EnlaceDeRespuesta.abrible(url)
        }
        Task {
            if let guardado = await secciones.guardadoDeX(publicacion) {
                secciones.abrirGuardadoDeX(guardado)
                traerPrincipal()
            } else { porAbrir = EnlaceDeRespuesta.abrible(url) }
        }
    }
}

/// Un bloque. Se compara por lo que dice: los de arriba no se rehacen con cada palabra que llega.
struct BloqueMarkdownVista: View, Equatable {
    let bloque: BloqueMarkdownChatVLM
    let clave: String
    let copiado: String?
    var primero = false
    var nivel = 0
    /// Lo citado baja un tono.
    var citado = false
    let copiar: (_ clave: String, _ contenido: String) -> Void

    nonisolated static func == (uno: Self, otro: Self) -> Bool {
        uno.bloque == otro.bloque && uno.clave == otro.clave && uno.primero == otro.primero && uno.nivel == otro.nivel
            && uno.citado == otro.citado && uno.suCopia == otro.suCopia
    }

    /// Lo copiado, solo si es suyo o de algo que lleva dentro.
    private nonisolated var suCopia: String? { copiado.flatMap { $0.hasPrefix(clave) ? $0 : nil } }

    var body: some View { AnyView(vista) }

    @ViewBuilder
    private var vista: some View {
        switch bloque {
        case .parrafo(let contenido):
            frase(contenido)
        case .encabezado(let nivel, let contenido):
            Text(TextoInlineChatVLM.atribuido(contenido, fuerte: true, escala: nivel == 1 ? 1.36 : nivel == 2 ? 1.2 : nivel == 3 ? 1.07 : 1))
                .font(Estilo.encabezadoConversacion(nivel))
                .foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .seleccionBrida()
                .frame(maxWidth: VistaMarkdownChatVLM.anchoParrafo, alignment: .leading)
                // Más aire por encima que por debajo: el título va con lo que sigue.
                .padding(.top, primero ? 0 : nivel <= 2 ? Estilo.espacioGrupo : Estilo.espacioControl)
                .accessibilityAddTraits(.isHeader)
        case .lista(let suya):
            lista(suya)
        case .tabla(let encabezados, let alineaciones, let filas):
            VistaTablaChatVLM(encabezados: encabezados, alineaciones: alineaciones, filas: filas)
        case .cita(let dentro):
            hijos(dentro, "c", citado: true)
                .padding(.leading, Estilo.espacioTarjeta)
                .overlay(alignment: .leading) { Capsule().fill(Estilo.lineaFuerte).frame(width: 3) }
                .frame(maxWidth: VistaMarkdownChatVLM.anchoParrafo, alignment: .leading)
        case .codigo(let lenguaje, let contenido):
            VistaBloqueCodigoChatVLM(lenguaje: lenguaje, contenido: contenido, copiado: copiado == clave) { copiar(clave, contenido) }
        case .formula(let latex):
            VistaFormulaChatVLM(latex: latex)
        case .regla:
            ReglaBrida(color: Estilo.lineaFuerte).padding(.vertical, Estilo.espacioControl)
        }
    }

    private func frase(_ contenido: String) -> some View {
        Text(TextoInlineChatVLM.atribuido(contenido))
            .font(Estilo.conversacion).foregroundStyle(citado ? Estilo.textoCuerpo : Estilo.textoEnfasis)
            .tint(Estilo.acento)
            .fixedSize(horizontal: false, vertical: true)
            .seleccionBrida()
            .frame(maxWidth: VistaMarkdownChatVLM.anchoParrafo, alignment: .leading)
    }

    private func hijos(_ bloques: [BloqueMarkdownChatVLM], _ sufijo: String, espacio: CGFloat = Estilo.espacioControl, nivel: Int? = nil,
                       citado: Bool? = nil) -> some View {
        VStack(alignment: .leading, spacing: espacio) {
            ForEach(Array(bloques.enumerated()), id: \.offset) { indice, suyo in
                BloqueMarkdownVista(bloque: suyo, clave: "\(clave)-\(sufijo)\(indice)", copiado: copiado, primero: indice == 0,
                                    nivel: nivel ?? self.nivel, citado: citado ?? self.citado, copiar: copiar)
            }
        }
    }

    private func lista(_ lista: ListaMarkdownChatVLM) -> some View {
        let ultimo = (lista.inicio ?? 0) + lista.elementos.count - 1
        let ancho = Estilo.escalado(lista.inicio == nil ? 14 : 12 + CGFloat(String(ultimo).count) * 9)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(Array(lista.elementos.enumerated()), id: \.offset) { indice, elemento in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    marca(elemento, numero: lista.inicio.map { $0 + indice }).frame(width: ancho, alignment: .trailing)
                    hijos(elemento.bloques, "\(indice).", nivel: nivel + 1)
                }
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: elAnchoDe(lista), alignment: .leading)
    }

    /// Una lista de frases mide lo que un párrafo; con código o tablas dentro, la columna entera.
    private func elAnchoDe(_ lista: ListaMarkdownChatVLM) -> CGFloat {
        let soloTexto = lista.elementos.allSatisfy { $0.bloques.allSatisfy { if case .codigo = $0 { false } else if case .tabla = $0 { false } else { true } } }
        return soloTexto ? VistaMarkdownChatVLM.anchoParrafo : .infinity
    }

    @ViewBuilder
    private func marca(_ elemento: ListaMarkdownChatVLM.Elemento, numero: Int?) -> some View {
        if let marcada = elemento.marcada {
            IconoPixel(marcada ? .casillaMarcada : .casillaVacia)
                .foregroundStyle(marcada ? Estilo.acento : Estilo.textoSecundario)
                .accessibilityLabel(TextosZona02a.t(marcada ? "markdown.casilla.hecha" : "markdown.casilla.pendiente"))
        } else {
            Text(verbatim: numero.map { "\($0)." } ?? (nivel.isMultiple(of: 2) ? "•" : "◦"))
                .font(Font(Estilo.nsConversacion())).foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit()
                .fixedSize()
                .accessibilityHidden(numero == nil)
        }
    }
}
