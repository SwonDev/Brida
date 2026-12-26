//
//  EditorMascaraEstudio.swift — pincel, goma, inversión e historial sobre la imagen que se repinta
//

import GestorModelosCore
import SwiftUI

struct MascaraVista: View {
    @Bindable var almacen: AlmacenEstudio
    @State private var verMascara = false
    @State private var previa = VistaPreviaMascara()
    @State private var proporcion: CGFloat = 1
    @State private var puntero: CGPoint?
    @State private var idDeshacer = UUID()
    /// Máscara de partida ya leída: hasta entonces el lienzo no la pide, para no parar la ventana.
    @State private var baseLeida: String?
    /// Al pintar, el lienzo toma el foco: ⌘Z pasa a ser de la máscara y no del texto que se escribía.
    @FocusState private var enfocado: Bool

    private static let altoMaximo: CGFloat = 280
    private static let ladoPrevia: CGFloat = 512

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("estudio.mascara"))
                Spacer(minLength: 0)
                Button(verMascara ? TextosZona02c.t("estudio.ver-imagen") : TextosZona02c.t("estudio.ver-mascara")) {
                    verMascara.toggle()
                }
                .buttonStyle(.bridaSecundario)
            }
            SelectorBrida(opciones: [(valor: false, titulo: TextosZona02c.t("estudio.pincel")),
                                     (valor: true, titulo: TextosZona02c.t("estudio.goma"))],
                          seleccion: $almacen.mascara.borrando,
                          etiquetaAccesible: TextosZona02c.t("estudio.mascara-herramienta"))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Estilo.espacioControl) { ajustes }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) { ajustes }
            }
            if let entrada = almacen.entradaImagen { lienzo(entrada) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) { historial; acciones }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) { historial }
                    HStack(spacing: Estilo.espacioControl) { acciones }
                }
            }
            .buttonStyle(.bridaSecundario)
            Text(resumen)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { publicarDeshacer() }
        .onChange(of: almacen.mascara.puedeDeshacer) { publicarDeshacer() }
        .onChange(of: almacen.mascara.puedeRehacer) { publicarDeshacer() }
        .onDisappear { PilaDeshacer.compartida.retirarLocal(idDeshacer) }
    }

    private var resumen: String { Self.resumen(almacen.mascara) }

    static func resumen(_ mascara: MascaraEstudio) -> String {
        if mascara.estaVacia { return TextosZona02c.t("estudio.pinta-zona") }
        if mascara.trazos == 0, mascara.seVeLaBase { return TextosZona02c.t("estudio.mascara-recuperada") }
        // Blanco sin trazos: una máscara vacía invertida.
        if mascara.trazos == 0 { return TextosZona02c.t("estudio.mascara-entera") }
        return TextosZona02c.t("estudio.trazo-resumen", FormatoNumeros.plural(
            mascara.trazos, TextosZona02c.t("estudio.trazo-uno"), TextosZona02c.t("estudio.trazo-otros")))
    }

    // MARK: Controles

    @ViewBuilder private var ajustes: some View {
        ajuste("estudio.mascara-radio", ayuda: "estudio.mascara-radio-ayuda", valor: almacen.mascara.radioPincel,
               rango: MascaraEstudio.rangoRadio, decimales: 1, paso: 1) { almacen.mascara.radioPincel = $0 }
        ajuste("estudio.mascara-difuminado", ayuda: "estudio.mascara-difuminado-ayuda",
               valor: almacen.mascara.difuminado,
               rango: MascaraEstudio.rangoDifuminado, decimales: 0, paso: 10) { almacen.mascara.difuminado = $0 }
    }

    /// El valor se guarda como fracción y se edita en porcentaje.
    private func ajuste(_ clave: String, ayuda: String, valor: Double, rango: ClosedRange<Double>, decimales: Int, paso: Double,
                        alCambiar: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02c.t(clave)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            CampoNumeroBrida(titulo: TextosZona02c.t(clave), valor: valor * 100, paso: paso,
                             rango: (rango.lowerBound * 100)...(rango.upperBound * 100),
                             decimales: decimales) { alCambiar($0 / 100) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tooltipBrida(TextosZona02c.t(ayuda))
    }

    @ViewBuilder private var historial: some View {
        Button(TextosZona02c.t("diagnostico.deshacer")) { almacen.mascara.deshacer() }
            .disabled(!almacen.mascara.puedeDeshacer)
            .tooltipBrida(TextosZona02c.t("estudio.mascara-deshacer-ayuda"))
            .accessibilityLabel(TextosZona02c.t("estudio.mascara-deshacer-ayuda"))
        Button(TextosZona02c.t("estudio.mascara-rehacer")) { almacen.mascara.rehacer() }
            .disabled(!almacen.mascara.puedeRehacer)
            .tooltipBrida(TextosZona02c.t("estudio.mascara-rehacer-ayuda"))
            .accessibilityLabel(TextosZona02c.t("estudio.mascara-rehacer-ayuda"))
    }

    @ViewBuilder private var acciones: some View {
        Button(TextosZona02c.t("estudio.mascara-invertir")) { almacen.mascara.invertir() }
            .tooltipBrida(TextosZona02c.t("estudio.mascara-invertir-ayuda"))
        Button(TextosZona02c.t("estudio.limpiar")) { almacen.mascara.limpiar() }
            .disabled(almacen.mascara.estaVacia)
    }

    /// ⌘Z y ⇧⌘Z llegan por el deshacer común de Brida, que pregunta antes a la vista que edita.
    private func publicarDeshacer() {
        let almacen = almacen
        PilaDeshacer.compartida.publicarLocal(DeshacerLocal(
            id: idDeshacer,
            puedeDeshacer: almacen.mascara.puedeDeshacer, puedeRehacer: almacen.mascara.puedeRehacer,
            deshacer: { almacen.mascara.deshacer() }, rehacer: { almacen.mascara.rehacer() }))
    }

    // MARK: Lienzo

    private func lienzo(_ entrada: EntradaImagenEstudio) -> some View {
        GeometryReader { geo in
            let escala = Self.ladoPrevia / max(geo.size.width, geo.size.height, 1)
            let dibujo = almacen.mascara.base == baseLeida || !almacen.mascara.seVeLaBase
                ? previa.imagen(de: almacen.mascara, ancho: max(1, Int(geo.size.width * escala)),
                                alto: max(1, Int(geo.size.height * escala)))
                : nil
            ZStack {
                if verMascara {
                    Rectangle().fill(.black)
                    if let dibujo { Image(decorative: dibujo, scale: 1).resizable() }
                } else {
                    ImagenGeneracion(ruta: entrada.ruta, lado: 640, descripcion: TextosZona02c.t("estudio.imagen-repintar"))
                    if let dibujo {
                        Estilo.acento.opacity(0.55)
                            .mask { Image(decorative: dibujo, scale: 1).resizable() }
                    }
                }
                if let puntero { marcaPincel(en: puntero, medida: geo.size) }
            }
            .clipped()
            .contentShape(Rectangle())
            .onContinuousHover { fase in
                if case let .active(punto) = fase { puntero = punto } else { puntero = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesto in
                    enfocado = true
                    puntero = gesto.location
                    almacen.mascara.pintar(x: gesto.location.x / max(1, geo.size.width),
                                           y: gesto.location.y / max(1, geo.size.height))
                }
                .onEnded { _ in almacen.mascara.terminarTrazo() })
        }
        // El lienzo tiene la forma de la imagen: un punto del lienzo es el mismo punto de la imagen.
        .aspectRatio(proporcion, contentMode: .fit)
        .overlay { Estilo.forma(.control).strokeBorder(Estilo.linea, lineWidth: 1) }
        .receptorFocoBrida($enfocado)
        .anilloFocoBrida(enfocado)
        // El alto se acota por el ancho: dentro de un desplazamiento, un tope de alto no encoge la vista.
        .frame(maxWidth: Self.altoMaximo * proporcion)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02c.t("estudio.mascara-accesible"))
        .accessibilityValue(resumen)
        .task(id: entrada.ruta) {
            guard let medida = MascaraEstudio.medidaVisible(entrada.ruta) else { return }
            proporcion = medida.width / medida.height
        }
        .task(id: almacen.mascara.base) {
            let partida = almacen.mascara.partida
            await Task.detached(priority: .userInitiated) { _ = partida?.muestra }.value
            if !Task.isCancelled { baseLeida = partida?.ruta }
        }
    }

    /// Alcance del pincel bajo el puntero: el círculo exterior y, si hay difuminado, el centro pleno.
    private func marcaPincel(en punto: CGPoint, medida: CGSize) -> some View {
        let mascara = almacen.mascara
        let lado = CGFloat(mascara.radioPincel) * 2 * min(medida.width, medida.height)
        return ZStack {
            Circle().strokeBorder(Estilo.fondo, lineWidth: 2)
            Circle().strokeBorder(Estilo.texto, lineWidth: 1)
            if mascara.difuminado > 0 {
                Circle().strokeBorder(Estilo.texto.opacity(0.6), lineWidth: 1)
                    .padding(lado / 2 * mascara.difuminado)
            }
        }
        .frame(width: lado, height: lado)
        .position(punto)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
