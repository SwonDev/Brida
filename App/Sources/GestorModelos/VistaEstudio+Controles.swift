//
//  VistaEstudio+Controles.swift — piezas propias del Estudio
//
//  Variante multilínea de `CampoTextoBrida`, campo numérico con − y + (sin
//  Stepper ni Slider), pestañas de modalidad con icono pixel y la imagen de
//  una generación cargada con ImageIO. Mismo lenguaje que ControlesBrida:
//  esquinas rectas, borde de 1 pt, foco de 2 pt en el acento.
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Campo multilínea

/// Campo de varias líneas con el aspecto de `CampoTextoBrida`.
struct CampoPromptBrida: View {
    let indicacion: String
    @Binding var texto: String
    var lineas: ClosedRange<Int> = 3...8
    /// Ocupa el alto que le den, aunque el texto pida menos.
    var llenaAlto = false
    /// `false` si el marco y el foco los dibuja el cuadro que lo contiene.
    var marco = true
    var alEnfocar: (Bool) -> Void = { _ in }
    @FocusState private var enfocado: Bool

    var body: some View {
        TextField(indicacion, text: $texto,
                  prompt: Text(indicacion).font(Estilo.ejemplo(13)).foregroundStyle(Estilo.textoSecundario), axis: .vertical)
            .lineLimit(lineas)
            .textFieldStyle(.plain)
            .font(Estilo.mono(13))
            .foregroundStyle(Estilo.texto)
            .tint(Estilo.acento)
            .focused($enfocado)
            .menuEdicionBrida { enfocado = true }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: llenaAlto ? .infinity : nil, alignment: .topLeading)
            .background(marco ? Estilo.relleno : .clear, in: Estilo.forma(.control))
            .overlay {
                if marco { Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : Estilo.linea, lineWidth: enfocado ? 2 : 1) }
            }
            .onChange(of: enfocado) { _, ahora in alEnfocar(ahora) }
            .accessibilityLabel(indicacion)
    }
}

// MARK: - Campo numérico

/// Número con − y +; el texto admite coma decimal y se ajusta al salir.
struct CampoNumeroBrida: View {
    static let anchoBoton: CGFloat = 28
    static let anchoTextoMinimo: CGFloat = 56
    static var anchoMinimo: CGFloat { anchoBoton * 2 + anchoTextoMinimo }

    let titulo: String
    let valor: Double
    let paso: Double
    let rango: ClosedRange<Double>
    var decimales = 0
    let alCambiar: (Double) -> Void
    /// Texto que se está escribiendo. Mientras no se edita es nil y se muestra siempre `valor`,
    /// para que una copia guardada no quede desfasada del valor real.
    @State private var edicion: String?
    @FocusState private var enfocado: Bool

    private func formato(_ v: Double) -> String {
        decimales == 0 ? String(Int(v.rounded())) : PlanEstudio.formatear(v, decimales: decimales)
    }

    private var textoMostrado: String { edicion ?? formato(valor) }

    private func fijar(_ v: Double) {
        let ajustado = min(rango.upperBound, max(rango.lowerBound, v))
        edicion = nil
        alCambiar(ajustado)
    }

    var body: some View {
        HStack(spacing: 0) {
            boton("−", TextosZona02c.t("estudio.reducir", titulo.lowercased()), activo: valor > rango.lowerBound) { fijar(valor - paso) }
            TextField(titulo, text: Binding(get: { textoMostrado }, set: { edicion = $0 }))
                .textFieldStyle(.plain)
                .font(Estilo.mono(13))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .foregroundStyle(Estilo.texto)
                .tint(Estilo.acento)
                .focused($enfocado)
                .menuEdicionBrida { enfocado = true }
                .onSubmit { fijar(PlanEstudio.numero(textoMostrado) ?? valor) }
                .onChange(of: enfocado) { _, ahora in
                    if !ahora { fijar(PlanEstudio.numero(textoMostrado) ?? valor) }
                }
                .frame(minWidth: Self.anchoTextoMinimo, maxWidth: .infinity)
                .frame(height: Estilo.altoControl)
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .overlay {
                    Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : Estilo.linea, lineWidth: enfocado ? 2 : 1)
                }
                .accessibilityLabel(titulo)
            boton("+", TextosZona02c.t("estudio.aumentar", titulo.lowercased()), activo: valor < rango.upperBound) { fijar(valor + paso) }
        }
    }

    private func boton(_ signo: String, _ etiqueta: String, activo: Bool, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Text(signo).font(Estilo.mono(13)).frame(width: Self.anchoBoton, height: Estilo.altoControl)
        }
        .buttonStyle(EstiloBotonBrida(tipo: .secundario))
        .disabled(!activo)
        .accessibilityLabel(etiqueta)
        .tooltipBrida(etiqueta)
    }
}

// MARK: - Pestañas de modalidad

struct PestanasModalidadEstudio: View {
    @Binding var seleccion: ModalidadEstudio
    /// Lo que publica `generar-recursos`; `nil` mientras no se ha leído.
    var recursos: RespuestaRecursosGenerar?
    /// Cuando el usuario está en el inspector estático de ComfyUI, ninguna modalidad aparece activa.
    var desactivarSeleccionVisual = false
    /// Sin iconos caben los ocho nombres donde con ellos se cortaría el último.
    var conIconos = true
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(\.bordesSuaves) private var bordesSuaves
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        // Una vez para todas las pestañas: recorre el inventario entero.
        let hayTexto = app?.hayModelosDeTexto
        HStack(spacing: 0) {
            ForEach(Array(ModalidadEstudio.allCases.enumerated()), id: \.element) { indice, modalidad in
                let elegida = !desactivarSeleccionVisual && modalidad == seleccion
                let disponibilidad = ModalidadEstudio.disponibilidad(modalidad, en: recursos, hayTexto: hayTexto)
                Button {
                    MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducir)) { seleccion = modalidad }
                } label: {
                    HStack(spacing: Estilo.espacioControl) {
                        if conIconos { IconoPixel(modalidad.icono) }
                        Text(modalidad.titulo).font(Estilo.fuente(.boton)).lineLimit(1)
                    }
                    .tooltipBrida("\(modalidad.descripcion) ⌘⌥\(modalidad.atajo)")
                    .foregroundStyle(elegida ? Estilo.textoElegido() : (disponibilidad.activa ? Estilo.textoEnfasis : Estilo.textoSecundario))
                    .padding(.horizontal, Estilo.espacioGrupo)
                    .frame(minHeight: Estilo.altoControl)
                    .fondoElegido(elegida)
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .keyboardShortcut(KeyEquivalent(modalidad.atajo), modifiers: [.command, .option])
                .accessibilityLabel(modalidad.titulo)
                .accessibilityValue(disponibilidad.textoAccesible)
                .accessibilityAddTraits(elegida ? [.isSelected] : [])
                if indice < ModalidadEstudio.allCases.count - 1, !CaraControl.sinBorde(Estilo.ficha.panel) {
                    ReglaBrida(vertical: true, color: Estilo.lineaFuerte).frame(height: Estilo.altoControl)
                }
            }
        }
        .background { CaraControl() }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("estudio.modalidad-accesible"))
    }
}

// MARK: - Imagen de una generación

/// Imagen local de la biblioteca reducida con ImageIO; reserva su hueco mientras carga.
struct ImagenGeneracion: View {
    let ruta: String
    var lado = 1024
    /// Llena su hueco recortando lo que sobre: para miniaturas cuadradas.
    var llena = false
    var descripcion: String
    /// Avisa cuando hay algo que ver: la imagen, o el aviso de que no se pudo leer.
    var alLeerse: (() -> Void)?
    /// La última leída y de qué ruta es: mientras llega la siguiente se sigue viendo, sin hueco en medio.
    @State private var leida: (clave: String, imagen: NSImage)?
    @State private var fallo = false

    private var clave: String { "\(ruta)#\(lado)" }

    var body: some View {
        let actual = leida.flatMap { $0.clave == clave ? $0.imagen : nil } ?? CacheMiniaturasGeneracion.imagen(clave)
        ZStack {
            Estilo.relleno
            if let visible = actual ?? (fallo ? nil : leida?.imagen) {
                Image(nsImage: visible)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: llena ? .fill : .fit)
                    .accessibilityLabel(descripcion)
            } else if fallo {
                VStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                    // En una miniatura la frase no cabe: queda el icono y se anuncia igual.
                    if lado > 320 {
                        Text(TextosZona02c.t("estudio.imagen-error")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(descripcion). \(TextosZona02c.t("estudio.imagen-error"))")
            }
        }
        .task(id: actual == nil ? clave : "") {
            guard actual == nil else { return }
            fallo = false
            await cargar(clave)
        }
        .onChange(of: actual != nil || fallo ? clave : nil, initial: true) { _, lista in
            if lista != nil { alLeerse?() }
        }
    }

    private func cargar(_ clave: String) async {
        if let guardada = CacheMiniaturasGeneracion.imagen(clave) {
            leida = (clave, guardada)
            return
        }
        let rutaLocal = self.ruta
        let lado = self.lado
        let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let url = GaleriaGeneraciones.dentro(rutaLocal) {
                return GaleriaGeneraciones.miniatura(url, lado: lado)
            }
            #if !BRIDA_SIN_CAPTURAS
            // Una captura puede leer además su propia carpeta, pasada por argumento.
            if SemillaCapturaVideo.esRutaDeCaptura(rutaLocal) {
                return GaleriaGeneraciones.miniatura(URL(fileURLWithPath: rutaLocal), lado: lado)
            }
            #endif
            return nil
        }.value
        guard !Task.isCancelled else { return }
        if let cg {
            let nueva = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            CacheMiniaturasGeneracion.guardar(nueva, coste: cg.bytesPerRow * cg.height, clave)
            leida = (clave, nueva)
            fallo = false
        } else {
            fallo = true
        }
    }
}

// MARK: - Aviso de receta

/// Lo que se cargó de una receta y lo que no se pudo aplicar, en Imagen y Vídeo.
struct AvisoRecetaEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    let texto: String

    var body: some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(texto)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if almacen.vueltaFormulario != nil {
                    Button(TextosZona02a.t("aviso.deshacer")) { almacen.deshacerVuelta() }
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02c.t("estudio.vuelta-ayuda"))
                        .accessibilityIdentifier("estudio.receta.deshacer")
                }
            }
            Spacer(minLength: 0)
            Button {
                almacen.avisoReceta = nil
            } label: { IconoPixel(.cerrar) }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                .accessibilityLabel(TextosZona02c.t("estudio.cerrar-aviso"))
                .tooltipBrida(TextosZona02c.t("estudio.cerrar-aviso"))
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.relleno)
    }
}
