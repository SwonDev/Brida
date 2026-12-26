//
//  FilaPropiaRevision.swift — lo que va entre las líneas de código: comentarios y lo que falta por ver
//

import AppKit
import GestorModelosCore
import SwiftUI

struct FilaPropiaRevision: View {
    let fila: FilaRevision
    /// El archivo en el que está.
    let ruta: String
    let almacen: AlmacenRevision
    /// Donde empieza el código: los comentarios se alinean con él.
    let sangria: CGFloat

    var body: some View {
        contenido
            .padding(.leading, sangria)
            .padding(.trailing, MedidasCodigo.margen)
            .padding(.vertical, Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Estilo.superficie)
    }

    @ViewBuilder private var contenido: some View {
        switch fila {
        case .comentario(let id):
            if let comentario = almacen.registro.comentarios.first(where: { $0.id == id }) {
                TarjetaComentario(comentario: comentario, almacen: almacen)
            }
        case .redactando:
            EditorComentario(almacen: almacen)
        case .soloFinales:
            Text(TextosRevision.t("diff.solo-finales"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        case .restoDeLinea(let sitio, let faltan):
            Button(TextosRevision.t("diff.resto-linea", FormatoNumeros.entero(faltan))) { almacen.verLineaEntera(sitio, en: ruta) }
                .buttonStyle(.bridaSecundario)
        case .restoDeArchivo(let vistas):
            HStack(spacing: Estilo.espacioGrupo) {
                Text(TextosRevision.t("diff.resto-archivo", FormatoNumeros.entero(vistas)))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                Button(TextosRevision.t("diff.ver-entero")) { almacen.verEntero(ruta) }.buttonStyle(.bridaSecundario)
            }
        case .aparte:
            DetalleSinLineas(almacen: almacen, ruta: ruta, entreLosDemas: true)
        default:
            EmptyView()
        }
    }
}

struct TarjetaComentario: View {
    let comentario: ComentarioRevision
    let almacen: AlmacenRevision

    private var situacion: SituacionComentario? { almacen.situaciones[comentario.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(almacen.lugar(de: comentario))
                .font(Estilo.descripcion)
                .foregroundStyle(PresentacionComentario.hayQueCitar(situacion) ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if PresentacionComentario.hayQueCitar(situacion), let citado = comentario.ancla?.citado {
                CitaCodigo(lineas: citado)
            }
            Text(comentario.texto)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.texto)
                .seleccionBrida()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.trailing, 32)
        .padding(Estilo.espacioGrupo)
        .frame(maxWidth: 720, alignment: .leading)
        .background(Estilo.superficie)
        .marcoBrida(Estilo.lineaFuerte)
        // Encima, para que el alto del botón no separe el texto.
        .overlay(alignment: .topTrailing) {
            MenuAccionesBrida(TextosRevision.t("comentario.acciones"), acciones: [
                AccionMenuBrida(titulo: TextosRevision.t("corregir")) { almacen.corregir(comentario.id) },
                AccionMenuBrida(titulo: TextosRevision.t("borrar"), destructiva: true) { almacen.registro.borrar(comentario.id) },
            ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true, icono: .masAcciones)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosRevision.t("comentario.leido", almacen.lugar(de: comentario)))
    }
}

/// Lo que decía el código al comentarlo.
struct CitaCodigo: View {
    let lineas: [String]
    private static let tope = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lineas.prefix(Self.tope).enumerated()), id: \.offset) { _, linea in
                Text(LineaVisible(linea.prefix(200)).texto.trimmingCharacters(in: .whitespaces))
                    .font(Estilo.mono(12)).lineLimit(1).truncationMode(.tail)
            }
            if lineas.count > Self.tope {
                Text(TextosRevision.t("lateral.y-mas", FormatoNumeros.entero(lineas.count - Self.tope))).font(Estilo.ayuda)
            }
        }
        .foregroundStyle(Estilo.textoSecundario)
    }
}

struct EditorComentario: View {
    let almacen: AlmacenRevision

    private var borrador: BorradorComentario? { almacen.borrador }
    private var vacio: Bool { borrador?.comentario.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
    private var texto: Binding<String> {
        Binding { almacen.borrador?.comentario.texto ?? "" } set: { almacen.escribir($0) }
    }

    /// Escape cierra un comentario sin cambios. Con algo escrito, solo devuelve el teclado al código: para tirarlo está «Cancelar».
    private func soltar() {
        let guardado = almacen.registro.comentarios.first { $0.id == borrador?.comentario.id }?.texto ?? ""
        if vacio || borrador?.comentario.texto == guardado { almacen.dejarDeEscribir() } else { almacen.volverAlCodigo() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let borrador {
                Text(PresentacionComentario.lugar(borrador.comentario,
                                                  borrador.nuevo ? nil : almacen.situaciones[borrador.comentario.id]))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
            CampoTextoBrida(TextosRevision.t("comentario.indicacion"), texto: texto, lineas: 2...10)
                .background(TecladoAlCampo(almacen: almacen, vez: almacen.vecesAlBorrador))
                .onSubmit { almacen.guardarBorrador() }
                .onExitCommand(perform: soltar)
            if let fallo = almacen.registro.fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosRevision.t("guardar")) { almacen.guardarBorrador() }
                    .buttonStyle(.bridaPrimario).disabled(vacio)
                Button(TextosRevision.t("cancelar")) { almacen.dejarDeEscribir() }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.espacioGrupo)
        .frame(maxWidth: 720, alignment: .leading)
        .background(Estilo.superficie)
        .marcoBrida(Estilo.lineaFuerte)
    }
}

/// Le da el teclado al campo que tiene encima, con el cursor al final. SwiftUI no lo pone en un campo mientras la ventana
/// no es la activa, y al recibirlo lo selecciona todo: al corregir, la primera letra borraría lo escrito.
private struct TecladoAlCampo: NSViewRepresentable {
    let almacen: AlmacenRevision
    let vez: Int

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ vista: NSView, context: Context) {
        // Una vez por cada vez que se pide: la fila se vuelve a hacer sin que nadie quiera escribir.
        guard vez != almacen.vezAtendida else { return }
        almacen.vezAtendida = vez
        Task { [weak vista] in
            // Tarda un momento en estar puesto, sobre todo si hay que llegar hasta él.
            for _ in 0..<30 {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let vista else { return }
                guard let ventana = vista.window, let raiz = ventana.contentView, let campo = Self.campo(en: raiz, sobre: vista) else { continue }
                if campo.currentEditor() == nil { ventana.makeFirstResponder(campo) }
                guard let editor = campo.currentEditor() else { continue }
                editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
                return
            }
        }
    }

    /// En la ventana hay más campos: el suyo es el que está en su sitio.
    private static func campo(en raiz: NSView, sobre vista: NSView) -> NSTextField? {
        if let campo = raiz as? NSTextField, campo.isEditable,
           campo.convert(campo.bounds, to: nil).intersects(vista.convert(vista.bounds, to: nil)) { return campo }
        return raiz.subviews.lazy.compactMap { Self.campo(en: $0, sobre: vista) }.first
    }
}
