//
//  EditorRapidoImagenVista.swift — hoja del editor rápido de la Galería
//

import CoreImage
import SwiftUI
import GestorModelosCore

/// Imagen de la Galería abierta en el editor rápido.
struct ImagenEditableGaleria: Identifiable, Equatable {
    let jobId: String
    let ruta: String
    var id: String { jobId }
}

struct EditorRapidoImagenVista: View {
    let imagen: ImagenEditableGaleria
    let alGuardar: (VersionEditadaGaleria) -> Void
    /// Abre el modo de ampliación existente del Estudio con esta imagen.
    let alAmpliar: (() -> Bool)?

    init(imagen: ImagenEditableGaleria,
         alGuardar: @escaping (VersionEditadaGaleria) -> Void,
         alAmpliar: (() -> Bool)? = nil,
         recetaInicial: RecetaEdicionImagen = RecetaEdicionImagen()) {
        self.imagen = imagen
        self.alGuardar = alGuardar
        self.alAmpliar = alAmpliar
        _receta = State(initialValue: recetaInicial)
    }

    @State private var receta: RecetaEdicionImagen
    @State private var historial = HistorialEdicionImagen()
    @State private var omitirCambioDeHistorial = false
    @State private var mostrarOriginal = false
    @State private var previaOriginal: CGImage?
    @State private var previaEditada: CGImage?
    @State private var guardando = false
    @State private var fallo: String?
    @State private var base: CIImage?
    @State private var baseSinFondo: CIImage?
    @State private var tamanoBase = CGSize.zero
    @State private var anchoTexto = ""
    @State private var altoTexto = ""
    @State private var bloquearProporcion = true
    private let contexto = CIContext()

    private static let ladoPrevia: CGFloat = 960

    var body: some View {
        GeometryReader { area in
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                vistaPrevia
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                VStack(spacing: Estilo.espacioControl) {
                    ScrollView(.vertical) {
                        controles
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .barrasEnMargenBrida()
                    barraAcciones
                }
                .frame(width: min(260, max(220, area.size.width * 0.34)), alignment: .topLeading)
            }
            .padding(Estilo.espacioTarjeta)
            .frame(width: area.size.width, height: area.size.height)
        }
        .frame(minHeight: 600, maxHeight: .infinity)
        .task(id: imagen.ruta) { cargar() }
        .onChange(of: receta) { anterior, nueva in
            if omitirCambioDeHistorial {
                omitirCambioDeHistorial = false
            } else {
                historial.registrar(anterior, comoAnteriorDe: nueva)
            }
            actualizarTamano()
            actualizarPrevia()
        }
        .onChange(of: receta.proporcion) { receta.dimension = nil }
        .onChange(of: receta.giros) { receta.dimension = nil }
        .task(id: receta.quitarFondo) {
            guard receta.quitarFondo else {
                baseSinFondo = nil
                return
            }
            await actualizarFondo()
        }
        .onChange(of: anchoTexto) { aplicarTexto(anchoTexto, lado: .ancho) }
        .onChange(of: altoTexto) { aplicarTexto(altoTexto, lado: .alto) }
    }

    private var vistaPrevia: some View {
        VStack(spacing: Estilo.espacioControl) {
            SelectorBrida(opciones: [(valor: false, titulo: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.001")), (valor: true, titulo: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.002"))],
                          seleccion: $mostrarOriginal,
                          etiquetaAccesible: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.003"))
            ZStack {
                Rectangle().fill(Estilo.relleno)
                if let imagen = mostrarOriginal ? previaOriginal : previaEditada {
                    Image(decorative: imagen, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .padding(Estilo.espacioControl)
                }
            }
            .marcoBrida()
        }
    }

    private var controles: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.004"))
            MenuBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.005"),
                      opciones: ProporcionRecorte.allCases.map { (valor: $0, titulo: texto(de: $0)) },
                      seleccion: $receta.proporcion)
            HStack(spacing: Estilo.espacioControl) {
                botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.006"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.007")) { receta.giros = (receta.giros + 3) % 4 }
                botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.008"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.009")) { receta.giros = (receta.giros + 1) % 4 }
            }
            HStack(spacing: Estilo.espacioControl) {
                botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.010"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.011")) { receta.volteoHorizontal.toggle() }
                botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.012"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.013")) { receta.volteoVertical.toggle() }
            }
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.014"))
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.015"), texto: $anchoTexto)
                CampoTextoBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.016"), texto: $altoTexto)
            }
            InterruptorBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.017"), activo: $bloquearProporcion)
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.018"))
            InterruptorBrida(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.019"), activo: $receta.quitarFondo)
                .accessibilityIdentifier(IdentificadoresGaleria.quitarFondo)
            ajuste(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.020"), valor: $receta.exposicion, rango: RecetaEdicionImagen.rangoExposicion, paso: 0.25)
            ajuste(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.021"), valor: $receta.contraste, rango: RecetaEdicionImagen.rangoContraste, paso: 0.1)
            ajuste(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.022"), valor: $receta.saturacion, rango: RecetaEdicionImagen.rangoSaturacion, paso: 0.1)
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Esta barra queda fuera del área desplazable para que siempre se pueda guardar.
    private var barraAcciones: some View {
        VStack(spacing: Estilo.espacioControl) {
            if let alAmpliar {
                Button(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.023")) {
                    if !alAmpliar() { fallo = TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.024") }
                }
                .buttonStyle(.bridaSecundario)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(IdentificadoresGaleria.ampliarEnEstudio)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.025")) { deshacer() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(historial.estaVacio)
                Button(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.026")) { receta = RecetaEdicionImagen() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(receta.esNeutra)
            }
            Button(guardando ? TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.027") : TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.028")) { guardar() }
                .buttonStyle(.bridaPrimario)
                .frame(maxWidth: .infinity)
                .disabled(receta.esNeutra || guardando)
                .accessibilityLabel(guardando ? TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.029") : TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.028"))
                .accessibilityIdentifier(IdentificadoresGaleria.guardarVersion)
        }
        .padding(.top, Estilo.espacioControl)
        .background(Estilo.superficie)
    }

    private func ajuste(_ titulo: String, valor: Binding<Double>, rango: ClosedRange<Double>,
                        paso: Double) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
            Spacer(minLength: 0)
            botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.030"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.031", [String(describing: (titulo.lowercased()))])) {
                valor.wrappedValue = max(rango.lowerBound, valor.wrappedValue - paso)
            }
            Text(FormatoNumeros.decimal(valor.wrappedValue, fraccion: 2...2))
                .font(Estilo.mono(12))
                .foregroundStyle(Estilo.textoSecundario)
                .frame(width: Estilo.escalado(48))
            botonPaso(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.032"), ayuda: TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.033", [String(describing: (titulo.lowercased()))])) {
                valor.wrappedValue = min(rango.upperBound, valor.wrappedValue + paso)
            }
        }
    }

    private func botonPaso(_ texto: String, ayuda: String, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Text(texto)
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.texto)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .frame(minHeight: 28)
                .background { CaraControl() }
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .tooltipBrida(ayuda)
        .accessibilityLabel(ayuda)
    }

    private func texto(de proporcion: ProporcionRecorte) -> String {
        switch proporcion {
        case .ninguna: return TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.034")
        case .cuadrado: return "1:1"
        case .cuatroTres: return "4:3"
        case .dieciseisNueve: return "16:9"
        case .tresDos: return "3:2"
        }
    }

    private func cargar() {
        guard let cargada = CIImage(contentsOf: URL(fileURLWithPath: imagen.ruta),
                                    options: [.applyOrientationProperty: true]) else {
            fallo = TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.035")
            return
        }
        base = cargada
        tamanoBase = cargada.extent.size
        let original = EditorRapidoImagen.previa(de: cargada, RecetaEdicionImagen(), lado: Self.ladoPrevia)
        previaOriginal = contexto.createCGImage(original, from: original.extent)
        actualizarTamano()
        actualizarPrevia()
    }

    /// Quitar fondo se calcula una vez al activarlo; la previa y el guardado usan el mismo resultado.
    private func actualizarFondo() async {
        guard let base else { return }
        do {
            let sinFondo = try await Task.detached(priority: .userInitiated) {
                try EditorRapidoImagen.quitarFondo(base)
            }.value
            guard !Task.isCancelled, receta.quitarFondo else { return }
            baseSinFondo = sinFondo
            fallo = nil
            actualizarPrevia()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            receta.quitarFondo = false
            fallo = TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.036")
        }
    }

    private func actualizarPrevia() {
        guard let fuente = (receta.quitarFondo ? baseSinFondo : base) else { return }
        let editada = EditorRapidoImagen.previa(de: fuente, receta, lado: Self.ladoPrevia)
        previaEditada = contexto.createCGImage(editada, from: editada.extent)
    }

    private func actualizarTamano() {
        let tamano = EditorRapidoImagen.tamanoSalida(de: tamanoBase, receta)
        let ancho = "\(Int(tamano.width.rounded()))"
        let alto = "\(Int(tamano.height.rounded()))"
        if anchoTexto != ancho { anchoTexto = ancho }
        if altoTexto != alto { altoTexto = alto }
    }

    /// El texto del campo solo cambia el tamaño si es un número válido y distinto del
    /// que ya produce la receta; mostrar el tamaño natural no fija la receta.
    private func aplicarTexto(_ texto: String, lado: EditorRapidoImagen.Lado) {
        guard let dimension = EditorRapidoImagen.dimensionAlEscribir(
            texto, lado: lado, receta: receta, bloquearProporcion: bloquearProporcion,
            tamanoBase: tamanoBase) else { return }
        if receta.dimension != dimension { receta.dimension = dimension }
    }

    private func deshacer() {
        guard let anterior = historial.deshacer() else { return }
        omitirCambioDeHistorial = true
        receta = anterior
    }

    private func guardar() {
        guard !guardando, !receta.esNeutra else { return }
        guardando = true
        fallo = nil
        let origen = URL(fileURLWithPath: imagen.ruta)
        let receta = receta
        let jobId = imagen.jobId
        Task {
            do {
                let version = try await Task.detached {
                    try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta, jobIdOriginal: jobId)
                }.value
                guardando = false
                alGuardar(version)
            } catch {
                guardando = false
                fallo = TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenvistasw.037")
            }
        }
    }
}
