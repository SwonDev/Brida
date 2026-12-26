import AppKit
import GestorModelosCore
import SwiftUI

/// Hoja de la tarjeta. Su vista previa es el mismo PNG que se exporta, así que lo que se ve es lo que se comparte.
/// No hay `ScrollView`: la altura intrínseca cabe en la hoja mínima (1100×800) y las acciones están siempre visibles.
struct CompositorTarjetaBenchmark: View {
    /// Ancho máximo de la hoja: cabe en ventanas de 1100 pt y deja margen a ambos lados.
    static let anchoHoja: CGFloat = 880
    /// Alto de la vista previa: con el resto de la hoja cabe en 688 pt (la hoja de 800 pt de alto).
    static let alturaVistaPrevia: CGFloat = 320
    private static let columnasCampos = 4

    let datos: DatosTarjetaCompartible
    let cerrar: () -> Void
    @Environment(EstadoSecciones.self) private var secciones
    @State private var seleccionados: Set<String>
    @State private var incluirPrompt = false
    @State private var previa: NSImage?
    @State private var mensaje: String?

    init(datos: DatosTarjetaCompartible, cerrar: @escaping () -> Void) {
        self.datos = datos
        self.cerrar = cerrar
        let iniciales = Self.seleccionInicial(datos)
        _seleccionados = State(initialValue: iniciales)
        // La vista previa se calcula al abrir: aparece sin parpadeo y también fuera de pantalla.
        let visibles = datos.campos.filter { iniciales.contains($0.id) }
        _previa = State(initialValue: Self.renderizarPrevia(
            datos: datos, campos: visibles, incluirImagen: iniciales.contains("miniatura"), prompt: nil))
    }

    /// Campos que nacen marcados: los que tienen dato y la miniatura si hay resultado.
    /// Un valor vacío cuenta como ausente (no se marca).
    static func seleccionInicial(_ datos: DatosTarjetaCompartible) -> Set<String> {
        var iniciales = Set(datos.campos.filter(\.tieneDato).map(\.id))
        if datos.imagen != nil { iniciales.insert("miniatura") }
        return iniciales
    }

    private var camposVisibles: [CampoTarjetaBenchmark] {
        datos.campos.filter { seleccionados.contains($0.id) }
    }

    private var incluirImagen: Bool { seleccionados.contains("miniatura") }

    private var promptElegido: String? { incluirPrompt ? datos.prompt : nil }

    /// Clave de la vista previa: cambia solo cuando cambia algo que aparece en la tarjeta.
    private var claveVista: String {
        "\(camposVisibles.map(\.id).joined(separator: ","))|\(incluirImagen)|\(incluirPrompt)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VistaPrevia(imagen: previa)
                .frame(height: Self.alturaVistaPrevia)
                .accessibilityLabel(TextosZona02a.t("benchmark.tarjeta.previa.accesible"))
            opciones
            if let mensaje {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            acciones
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: claveVista) {
            previa = Self.renderizarPrevia(datos: datos, campos: camposVisibles,
                                           incluirImagen: incluirImagen, prompt: promptElegido)
        }
    }

    /// Mismo PNG que se exporta, a escala 1 para la hoja: lo que se ve es lo que se comparte.
    private static func renderizarPrevia(datos: DatosTarjetaCompartible, campos: [CampoTarjetaBenchmark],
                                         incluirImagen: Bool, prompt: String?) -> NSImage? {
        guard let png = try? ExportadorTarjetaBenchmark.png(datos: datos, campos: campos,
                                                            incluirImagen: incluirImagen, prompt: prompt)
        else { return nil }
        return NSImage(data: png)
    }

    /// Casillas en filas fijas (sin cuadrícula perezosa): su altura se conoce y no se desplaza nada.
    private var opciones: some View {
        let casillas = opcionesCasillas
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("benchmark.tarjeta.campos"))
            ForEach(Array(stride(from: 0, to: casillas.count, by: Self.columnasCampos)), id: \.self) { inicio in
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    ForEach(casillas[inicio..<min(inicio + Self.columnasCampos, casillas.count)]) { casilla in
                        casilla.vista.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if casillas.count - inicio < Self.columnasCampos {
                        ForEach(0..<(Self.columnasCampos - (casillas.count - inicio)), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
            Text(TextosZona02a.t("benchmark.tarjeta.privacidad"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private var opcionesCasillas: [CasillaOpcion] {
        var casillas = datos.campos.map { campo in
            CasillaOpcion(id: campo.id, vista: AnyView(CasillaTarjetaBenchmark(campo.titulo, seleccionada: alternar(campo.id))))
        }
        if datos.imagen != nil {
            casillas.append(CasillaOpcion(id: "miniatura", vista: AnyView(
                CasillaTarjetaBenchmark(TextosZona02a.t("benchmark.tarjeta.miniatura"), seleccionada: alternar("miniatura")))))
        }
        if datos.prompt != nil {
            casillas.append(CasillaOpcion(id: "prompt", vista: AnyView(
                CasillaTarjetaBenchmark(TextosZona02a.t("benchmark.tarjeta.incluir-prompt"), seleccionada: $incluirPrompt))))
        }
        return casillas
    }

    /// Acciones secundarias en una fila y «Compartir en X» como acción principal debajo.
    private var acciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("benchmark.tarjeta.exportar-png")) { exportar(.png) }.buttonStyle(.bridaSecundario).frame(maxWidth: .infinity)
                Button(TextosZona02a.t("benchmark.tarjeta.exportar-svg")) { exportar(.svg) }.buttonStyle(.bridaSecundario).frame(maxWidth: .infinity)
                Button(TextosZona02a.t("benchmark.tarjeta.copiar-imagen")) { copiarImagen() }.buttonStyle(.bridaSecundario).frame(maxWidth: .infinity)
                Button(TextosZona02a.t("comun.cerrar")) { cerrar() }.buttonStyle(.bridaSecundario).frame(maxWidth: .infinity)
            }
            Button(TextosZona02a.t("benchmark.tarjeta.compartir-x")) { compartirEnX() }
                .buttonStyle(.bridaPrimario)
                .frame(maxWidth: .infinity)
        }
    }

    private func alternar(_ id: String) -> Binding<Bool> {
        Binding(
            get: { seleccionados.contains(id) },
            set: { valor in
                if valor { seleccionados.insert(id) } else { seleccionados.remove(id) }
            })
    }

    private func copiarImagen() {
        guard let png = try? ExportadorTarjetaBenchmark.png(datos: datos, campos: camposVisibles,
                                                            incluirImagen: incluirImagen, prompt: promptElegido),
              let imagen = NSImage(data: png) else {
            mensaje = TextosZona02a.t("benchmark.tarjeta.error.copiar")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([imagen])
        mensaje = TextosZona02a.t("benchmark.tarjeta.copiada")
    }

    private func exportar(_ formato: FormatoTarjetaBenchmark) {
        do {
            let datosArchivo = try formato == .png
                ? ExportadorTarjetaBenchmark.png(datos: datos, campos: camposVisibles,
                                                 incluirImagen: incluirImagen, prompt: promptElegido)
                : Data(ExportadorTarjetaBenchmark.svg(datos: datos, campos: camposVisibles,
                                                      incluirImagen: incluirImagen, prompt: promptElegido).utf8)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "brida-benchmark.\(formato.rawValue)"
            panel.allowedContentTypes = [formato == .png ? .png : .svg]
            panel.message = TextosZona02a.t("benchmark.tarjeta.panel.mensaje")
            guard panel.runModal() == .OK, let url = panel.url else {
                mensaje = TextosZona02a.t("benchmark.tarjeta.exportacion.cancelada")
                return
            }
            try datosArchivo.write(to: url, options: .atomic)
            mensaje = TextosZona02a.t("benchmark.tarjeta.guardada", url.lastPathComponent)
        } catch {
            mensaje = TextosZona02a.t("benchmark.tarjeta.error.exportar")
        }
    }

    private func compartirEnX() {
        do {
            let png = try ExportadorTarjetaBenchmark.png(datos: datos, campos: camposVisibles,
                                                         incluirImagen: incluirImagen, prompt: promptElegido)
            guard let imagen = NSImage(data: png) else { throw ErrorTarjetaBenchmark.renderizado }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([imagen])
            let resumen = camposVisibles.prefix(3).map { "\($0.titulo): \($0.valor)" }.joined(separator: " · ")
            guard let url = URLCompartirBenchmarkX.intent(texto: TextosZona02a.t("benchmark.tarjeta.texto-x", resumen)) else {
                throw ErrorTarjetaBenchmark.renderizado
            }
            guard Seccion.todasPorId["x"] != nil else {
                mensaje = TextosZona02a.t("benchmark.tarjeta.sin-seccion-x")
                return
            }
            secciones.abrirCompositorX(url)
            cerrar()
        } catch {
            mensaje = TextosZona02a.t("benchmark.tarjeta.error.borrador-x")
        }
    }
}

private struct CasillaOpcion: Identifiable {
    let id: String
    let vista: AnyView
}

private enum FormatoTarjetaBenchmark: String { case png, svg }

/// Vista previa a la proporción de la tarjeta, con el mismo marco del resto de Brida.
private struct VistaPrevia: View {
    let imagen: NSImage?

    var body: some View {
        ZStack {
            Estilo.relleno
            if let imagen {
                Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit)
            } else {
                Text(TextosZona02a.t("benchmark.tarjeta.preparando")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .frame(maxWidth: .infinity)
        .marcoBrida()
    }
}

private struct CasillaTarjetaBenchmark: View {
    let titulo: String
    @Binding var seleccionada: Bool

    init(_ titulo: String, seleccionada: Binding<Bool>) {
        self.titulo = titulo
        _seleccionada = seleccionada
    }

    var body: some View {
        Button { seleccionada.toggle() } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(seleccionada ? .casillaMarcada : .casillaVacia)
                    .frame(width: 16, height: 16)
                Text(titulo).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityLabel(titulo)
        .accessibilityValue(seleccionada ? TextosZona02a.t("benchmark.tarjeta.incluido") : TextosZona02a.t("benchmark.tarjeta.excluido"))
    }
}
