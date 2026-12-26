//
//  GaleriaGeneraciones+Vista.swift — resultado grande y galería de salidas
//
//  El resultado muestra, por orden de prioridad: el trabajo en curso con su
//  vista previa real, la salida elegida en la galería o un hueco vacío con
//  la geometría de la resolución elegida. La galería es perezosa: solo
//  reduce las miniaturas que llegan a pantalla.
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Resultado

struct ResultadoImagen: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(\.reducirMovimientoBrida) private var reducir
    @State private var tarjetaBenchmark: DatosTarjetaCompartible?
    @State private var versiones: [VersionImagen] = []
    /// Una foto de partida o un retoque a la vista: no están en la galería del Estudio.
    @State private var sueltaVista: String?
    @State private var comparada: String?
    @State private var fraccion = CortinaAB.fraccionInicial
    @State private var altoPie: CGFloat = 28

    private var trabajoVisible: TrabajoEstudio? {
        guard let t = almacen.trabajo(en: .imagen) else { return nil }
        // Una salida elegida en la galería manda sobre un trabajo ya terminado.
        if t.terminado, almacen.seleccionGaleria != nil, almacen.seleccionGaleria != t.jobId { return nil }
        return t
    }

    /// Lo último que se hizo se ve al entrar: el Estudio no empieza en blanco si ya hay imágenes.
    private var entradaVisible: EntradaGaleria? {
        if let t = trabajoVisible {
            return t.estado == .completado ? almacen.galeria.first { $0.id == t.jobId } : nil
        }
        return almacen.entradaGaleriaSeleccionada ?? (CongelarCaptura.activo ? nil : almacen.galeria.first)
    }

    private var versionVisible: VersionImagen? {
        versiones.first { $0.id == sueltaVista } ?? versiones.first { $0.id == entradaVisible?.id }
    }

    private struct ClaveVersiones: Hashable {
        let elegida: String?
        let generando: Bool
        let total: Int
        let ultima: String?
    }

    var body: some View {
        // Entre bloques, el mismo margen que hay sobre el lienzo: lo de debajo de la tira no asoma cortado.
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            LienzoEstudio(ocupado: hayPie ? altoPie + Estilo.espacioTarjeta : 0) { lienzo }
            if hayPie {
                Group {
                    if versiones.count > 1 {
                        // Las versiones y sus acciones, en la misma fila si caben: el alto que se ahorra es de la imagen.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Estilo.espacioTarjeta) {
                                tira.frame(minWidth: TiraVersionesEstudio.anchoMinimo,
                                           idealWidth: TiraVersionesEstudio.anchoMinimo, maxWidth: .infinity)
                                pie
                            }
                            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                pieAjustado
                                tira
                            }
                        }
                    } else {
                        pieAjustado
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { altoPie = $0 }
            }
            if let entrada = entradaVisible, hayPie {
                DetalleRecetaGeneracion(entrada: entrada, almacen: almacen, metricas: trabajoVisible.flatMap(lineaMetricas))
            }
        }
        .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: almacen.seleccionGaleria)
        .task(id: ClaveVersiones(elegida: entradaVisible?.id, generando: trabajoVisible?.terminado == false,
                                 total: almacen.galeria.count, ultima: almacen.galeria.first?.id)) {
            await leerVersiones()
        }
        .onChange(of: almacen.seleccionGaleria) { _, _ in alResultado() }
        // Al empezar otra generación manda ella: ni la foto de la que se parte ni una comparación la tapan.
        .onChange(of: almacen.trabajo?.jobId) { _, nuevo in if nuevo != nil { alResultado() } }
        .hojaBrida(item: $tarjetaBenchmark, titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.006"),
                   anchoMaximo: CompositorTarjetaBenchmark.anchoHoja) { datos in
            CompositorTarjetaBenchmark(datos: datos) { tarjetaBenchmark = nil }
        }
    }

    private var avance: AvanceCreacion? { almacen.avance(en: .imagen) }
    private var fallo: FalloCreacion? { avance == nil ? almacen.fallo(en: .imagen) : nil }
    /// Mientras se crea, o si no ha salido, el lienzo lo cuenta todo.
    private var hayPie: Bool { entradaVisible != nil && avance == nil && fallo == nil }

    private var tira: some View {
        TiraVersionesEstudio(
            versiones: versiones, vista: versionVisible?.id, comparada: comparada,
            puedeRecuperar: almacen.puedeRecuperar, alVer: ver, alComparar: comparar, alRecuperar: recuperar)
            .disabled(trabajoVisible?.terminado == false)
    }

    /// En un lienzo estrecho, «Seguir editando» pasa al menú: la fila no se parte.
    @ViewBuilder
    private var pieAjustado: some View {
        if let entrada = entradaVisible {
            ViewThatFits(in: .horizontal) {
                acciones(entrada, compactas: false)
                acciones(entrada, compactas: true)
            }
        } else {
            pie
        }
    }

    // MARK: Versiones

    private func leerVersiones() async {
        // Mientras se genera otra, la tira sigue en su sitio.
        guard trabajoVisible?.terminado != false else { return }
        guard let entrada = entradaVisible else {
            versiones = []
            return
        }
        let galeria = almacen.galeria
        let organizacion = AlmacenOrganizacionGaleria()
        organizacion.cargar()
        let retoques = organizacion.estado
        let leidas = await Task.detached(priority: .userInitiated) {
            VersionImagen.de(entrada, en: galeria, retoques: { retoques.versionesDe($0) })
        }.value
        guard !Task.isCancelled else { return }
        versiones = leidas
        if !leidas.contains(where: { $0.id == sueltaVista }) { sueltaVista = nil }
        if !leidas.contains(where: { $0.id == comparada }) || comparada == versionVisible?.id { comparada = nil }
    }

    private func alResultado() {
        sueltaVista = nil
        comparada = nil
    }

    /// Mientras se compara, un clic cambia con cuál; si no, enseña esa versión.
    private func ver(_ version: VersionImagen) {
        if comparada != nil {
            if version.id != versionVisible?.id { comparada = version.id }
            return
        }
        if version.clase == .generada {
            sueltaVista = nil
            almacen.seleccionGaleria = version.id
        } else {
            sueltaVista = version.id
        }
    }

    private func comparar(_ version: VersionImagen) {
        guard version.id != versionVisible?.id else { return }
        fraccion = CortinaAB.fraccionInicial
        comparada = version.id
    }

    private func recuperar(_ version: VersionImagen) {
        comparada = nil
        sueltaVista = version.clase == .generada ? nil : version.id
        almacen.recuperar(version)
    }

    // MARK: Lienzo

    @ViewBuilder
    private var lienzo: some View {
        if let avance {
            let parar = { _ = Task { await almacen.cancelar() } }
            if let previa = trabajoVisible?.vistaPrevia {
                AvanceEnLienzo(avance: avance, parar: parar) { vistaPrevia(previa) }
            } else {
                AvanceEnLienzo(avance: avance, parar: parar)
            }
        } else if let fallo {
            FalloEnLienzo(modalidad: .imagen, fallo: fallo) { Task { await almacen.reintentar(en: .imagen) } }
        } else if let b = versionVisible, let a = versiones.first(where: { $0.id == comparada }) {
            LienzoComparadorAB(a: imagen(a), b: imagen(b), fraccion: $fraccion, ajustaProporcion: false)
                .overlay(alignment: .topLeading) { letra("A", a) }
                .overlay(alignment: .topTrailing) { letra("B", b) }
                .onExitCommand { comparada = nil }
        } else if let suelta = versiones.first(where: { $0.id == sueltaVista }) {
            ImagenGeneracion(ruta: suelta.ruta, lado: 1280, descripcion: suelta.titulo)
        } else if let t = trabajoVisible, let ruta = t.salidas.first {
            // Solo el trabajo que acaba de producir una salida se revela, encima de su última vista previa.
            ReveladoImagen(clave: ruta) { alLeerse in
                ImagenGeneracion(ruta: ruta, lado: 1280, descripcion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.013"),
                                 alLeerse: alLeerse)
            }
            .background {
                if let previa = t.vistaPrevia { vistaPrevia(previa).accessibilityHidden(true) }
            }
        } else if let entrada = entradaVisible {
            ImagenGeneracion(ruta: entrada.imagen.path, lado: 1280, descripcion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.013"))
        } else {
            VacioLienzoEstudio(
                icono: .generarImagen,
                texto: almacen.nombrePorDescargar.map {
                    TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.descarga-primero", [$0])
                } ?? TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.007"),
                pregunta: BarraAccionEstudio.pregunta(almacen),
                ejemplos: almacen.plantilla?.requierePrompt == false ? [] : EjemplosEstudio.imagen,
                alElegir: { almacen.prompt = $0 }) { IlustracionResultadoVacio() }
        }
    }

    private func vistaPrevia(_ ruta: String) -> some View {
        ImagenGeneracion(ruta: ruta, lado: 1280, descripcion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.013"))
    }

    private func imagen(_ version: VersionImagen) -> ImagenComparador {
        ImagenComparador(id: version.id, ruta: version.ruta, titulo: version.titulo,
                         detalle: version.entrada?.fechaTexto ?? "", proporcion: version.entrada?.proporcion ?? 1)
    }

    private func letra(_ letra: String, _ version: VersionImagen) -> some View {
        Text(verbatim: "\(letra) · \(version.titulo)").font(Estilo.procedencia).foregroundStyle(Estilo.texto)
            .padding(.horizontal, Estilo.espacioControl).padding(.vertical, Estilo.espacioMicro)
            .cajaBrida()
            .padding(Estilo.espacioControl)
            .allowsHitTesting(false)
    }

    // MARK: Pie del lienzo

    @ViewBuilder
    private var pie: some View {
        if let entrada = entradaVisible {
            acciones(entrada, compactas: false).fixedSize()
        }
    }

    private func acciones(_ entrada: EntradaGaleria, compactas: Bool) -> some View {
        let seguible = sueltaVista == nil && almacen.puedeSeguirEditando(entrada)
        return HStack(spacing: Estilo.espacioControl) {
            if comparada != nil {
                boton(.cerrar, TextosZona02c.t("estudio.comparar-salir")) { comparada = nil }
                    .accessibilityIdentifier("estudio.versiones.salir")
            } else if let actual = versionVisible, let otra = VersionImagen.pareja(de: actual.id, en: versiones) {
                boton(.compararVideo, TextosZona02c.t("estudio.comparar"),
                      ayuda: TextosZona02c.t("estudio.comparar-ayuda", otra.titulo)) { comparar(otra) }
                    .accessibilityIdentifier("estudio.versiones.comparar")
            }
            if let actual = versionVisible {
                let generada = actual.clase == .generada
                boton(.usarReceta, TextosZona02c.t(generada ? "estudio.version-recuperar" : "estudio.version-partir"),
                      ayuda: TextosZona02c.t(generada ? "estudio.version-recuperar-ayuda" : "estudio.seguir-editando-ayuda")) {
                    recuperar(actual)
                }
                .disabled(!almacen.puedeRecuperar(actual))
                .accessibilityIdentifier("estudio.versiones.recuperar")
            }
            if seguible, !compactas {
                boton(.generarImagen, TextosZona02c.t("estudio.seguir-editando"),
                      ayuda: TextosZona02c.t("estudio.seguir-editando-ayuda")) { almacen.seguirEditando(entrada) }
            }
            Spacer(minLength: 0)
            MenuAccionesBrida(TextosZona02c.t("estudio.mas"), acciones: (seguible && compactas ? [
                AccionMenuBrida(titulo: TextosZona02c.t("estudio.seguir-editando")) { almacen.seguirEditando(entrada) },
            ] : []) + [
                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.034")) {
                    almacen.abrirEnFinder(versionVisible?.ruta ?? entrada.imagen.path)
                },
                AccionMenuBrida(titulo: TextosZona02c.t("estudio.tarjeta-compartir")) {
                    tarjetaBenchmark = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(entrada: entrada))
                },
            ], alinearMenuDerecha: true)
        }
    }

    private func boton(_ icono: IconoBrida, _ texto: String, ayuda: String? = nil,
                       accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(icono)
                Text(texto)
            }
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .accessibilityLabel(texto)
        .tooltipBrida(ayuda)
    }

    private func lineaMetricas(_ t: TrabajoEstudio) -> String? {
        guard t.terminado, let m = t.metricas else { return nil }
        var partes: [String] = []
        if let s = m.segundosPorImagen { partes.append(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.030", [String(describing: (PlanEstudio.formatear(s)))])) }
        if let motor = m.motor { partes.append("\(NombreMotorEstudio.visible(motor)) \(m.motorVersion ?? "")".trimmingCharacters(in: .whitespaces)) }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }
}

// MARK: - Ilustración del resultado vacío

/// Ilustración propia y sobria: un paisaje en rejilla de píxeles dibujado con
/// `Path`, sin recursos externos y sin colores de estado. Solo acompaña al
/// hueco mientras no hay imagen; desaparece en cuanto llega una salida.
private struct IlustracionResultadoVacio: View {
    private let ancho: CGFloat = 172
    private let alto: CGFloat = 124

    var body: some View {
        ZStack {
            Path { p in
                p.addRect(CGRect(x: 124, y: 24, width: 14, height: 14))
            }
            .fill(Estilo.iconoTerciario.opacity(0.55))

            Path { p in
                p.move(to: CGPoint(x: 18, y: 100))
                p.addLine(to: CGPoint(x: 18, y: 88))
                p.addLine(to: CGPoint(x: 30, y: 88))
                p.addLine(to: CGPoint(x: 30, y: 78))
                p.addLine(to: CGPoint(x: 42, y: 78))
                p.addLine(to: CGPoint(x: 42, y: 66))
                p.addLine(to: CGPoint(x: 54, y: 66))
                p.addLine(to: CGPoint(x: 54, y: 78))
                p.addLine(to: CGPoint(x: 66, y: 78))
                p.addLine(to: CGPoint(x: 66, y: 90))
                p.addLine(to: CGPoint(x: 78, y: 90))
                p.addLine(to: CGPoint(x: 78, y: 100))
                p.closeSubpath()
            }
            .fill(Estilo.lineaFuerte.opacity(0.40))

            Path { p in
                p.move(to: CGPoint(x: 68, y: 100))
                p.addLine(to: CGPoint(x: 68, y: 90))
                p.addLine(to: CGPoint(x: 80, y: 90))
                p.addLine(to: CGPoint(x: 80, y: 80))
                p.addLine(to: CGPoint(x: 92, y: 80))
                p.addLine(to: CGPoint(x: 92, y: 68))
                p.addLine(to: CGPoint(x: 104, y: 68))
                p.addLine(to: CGPoint(x: 104, y: 56))
                p.addLine(to: CGPoint(x: 116, y: 56))
                p.addLine(to: CGPoint(x: 116, y: 68))
                p.addLine(to: CGPoint(x: 128, y: 68))
                p.addLine(to: CGPoint(x: 128, y: 82))
                p.addLine(to: CGPoint(x: 140, y: 82))
                p.addLine(to: CGPoint(x: 140, y: 100))
                p.closeSubpath()
            }
            .fill(Estilo.lineaFuerte.opacity(0.65))

            Path { p in
                p.move(to: CGPoint(x: 12, y: 100))
                p.addLine(to: CGPoint(x: 160, y: 100))
            }
            .stroke(Estilo.lineaFuerte, lineWidth: 1)

            Path { p in
                let c: CGFloat = 10
                p.move(to: CGPoint(x: 0, y: c)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: c, y: 0))
                p.move(to: CGPoint(x: ancho - c, y: 0)); p.addLine(to: CGPoint(x: ancho, y: 0)); p.addLine(to: CGPoint(x: ancho, y: c))
                p.move(to: CGPoint(x: 0, y: alto - c)); p.addLine(to: CGPoint(x: 0, y: alto)); p.addLine(to: CGPoint(x: c, y: alto))
                p.move(to: CGPoint(x: ancho - c, y: alto)); p.addLine(to: CGPoint(x: ancho, y: alto)); p.addLine(to: CGPoint(x: ancho, y: alto - c))
            }
            .stroke(Estilo.lineaFuerte, lineWidth: 1)
        }
        .frame(width: ancho, height: alto)
        .accessibilityHidden(true)
    }
}

// MARK: - Receta de una salida

/// Qué se pidió y, plegado, con qué se hizo.
struct DetalleRecetaGeneracion: View {
    let entrada: EntradaGaleria
    @Bindable var almacen: AlmacenEstudio
    /// Lo medido en la generación que acaba de terminar.
    var metricas: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let prompt = entrada.receta.prompt, !prompt.isEmpty {
                Text(verbatim: prompt)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 640, alignment: .leading)
                    .tooltipBrida(prompt.count > 240 ? prompt : nil)
            }
            Text(verbatim: [entrada.fechaTexto, entrada.resolucion].compactMap(\.self).joined(separator: " · "))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            DesplegableBrida(TextosZona02c.t("estudio.como-se-hizo")) {
                Text(verbatim: [resumen, metricas].compactMap(\.self).joined(separator: " · "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var resumen: String {
        let r = entrada.receta
        var partes: [String] = []
        if let id = r.modelo?.id { partes.append(almacen.nombreVisible(id: id)) }
        if let p = r.parametros.pasos { partes.append(TextosZona02b.cantidad(p, uno: "zona02b.galeriageneracionesvistaswift.050", varios: "zona02b.galeriageneracionesvistaswift.051")) }
        if let c = r.parametros.cfg { partes.append("CFG \(PlanEstudio.formatear(c))") }
        if let g = r.parametros.guia { partes.append(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.035", [String(describing: (PlanEstudio.formatear(g)))])) }
        if let s = r.parametros.sampler { partes.append([s, r.parametros.scheduler].compactMap { $0 }.joined(separator: " / ")) }
        if let s = r.parametros.seed { partes.append(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.052", [String(describing: (s))])) }
        if let t = r.metricas?.segundosPorImagen, metricas == nil { partes.append("\(PlanEstudio.formatear(t)) s") }
        return partes.joined(separator: " · ")
    }
}

// MARK: - Galería

struct GaleriaGeneracionesVista: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    /// Búsqueda de imágenes parecidas sobre las generaciones del Estudio.
    @State private var similares: BusquedaSimilares?
    @State private var textoSimilares = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let store = similares {
                PanelSimilares(
                    store: store,
                    texto: $textoSimilares,
                    titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.036"),
                    mostrarBusquedaPorTexto: true,
                    tarjetaDe: tarjetaDeResultados,
                    seleccionar: seleccionarResultado)
            } else {
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                    Text(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.037"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                }
                .padding(.vertical, Estilo.espacioGrupo)
            }
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.galeriaGeneraciones).foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.038")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(almacen.galeria.isEmpty ? "" : "\(almacen.galeria.count) \(almacenamiento.en)")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
            }
            if !almacen.galeriaLeida {
                EstadoCargando(seccion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.039"), forma: .galeriaRejilla)
            } else if almacen.galeria.isEmpty {
                EstadoSinDatos(
                    titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.040"),
                    causa: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.041"),
                    esError: false,
                    icono: .galeriaGeneraciones)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176, maximum: 260), spacing: Estilo.espacioTarjeta)],
                          alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    ForEach(almacen.galeria) { entrada in
                        FilaIgualable(clave: AnyHashable([entrada.id,
                                                          almacen.seleccionGaleria == entrada.id ? "si" : "no"])) {
                            TarjetaGeneracion(entrada: entrada, elegida: almacen.seleccionGaleria == entrada.id,
                                              nombreModelo: nombre(entrada)) {
                                almacen.seleccionGaleria = entrada.id
                            }
                            .menuContextualBrida([
                                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.043")) {
                                    similares?.buscar(consulta: .jobId(entrada.id))
                                },
                                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.032")) { almacen.aplicar(entrada: entrada) },
                                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.034")) { almacen.abrirEnFinder(entrada.imagen.path) },
                            ])
                            // Arrastrar la tarjeta fuera entrega el archivo.
                            .onDrag { GaleriaArrastre.proveedor(para: entrada) }
                            .accessibilityHint(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.044"))
                        }
                        .equatable()
                    }
                }
            }
        }
        .task {
            if similares == nil {
                similares = BusquedaSimilares(cliente: almacen.cliente,
                                              opciones: OpcionesSimilares(ambitos: ["generaciones"]))
            }
            if let store = similares {
#if !BRIDA_SIN_CAPTURAS
                SemillaCapturaSimilares.aplicar(store)
#endif
                if case .texto(let texto) = store.consulta { textoSimilares = texto }
            }
        }
        .estadoS76(MatrizEstados.celda("galeria-imagen") ?? MatrizEstados.pestanasGaleria[0])
    }

    private func nombre(_ e: EntradaGaleria) -> String {
        guard let id = e.receta.modelo?.id else { return TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.045") }
        return almacen.nombreVisible(id: id)
    }

    /// Tarjetas de la rejilla de resultados: misma imagen y nombre que la tarjeta de la galería.
    private var tarjetaDeResultados: (FilaSimilares) -> AnyView {
        { fila in
            let entrada = almacen.galeria.first { $0.id == fila.jobId }
            let nombre = entrada.map { self.nombre($0) } ?? TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.046")
            let similitud = FormatoNumeros.decimal(fila.similitud, fraccion: 2...2)
            return AnyView(
                TarjetaSimilares(nombre: nombre, similitud: similitud,
                                 descripcion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.047", [String(describing: (similitud))]),
                                 imagen: AnyView(
                                     ImagenGeneracion(ruta: fila.ruta, lado: 512, descripcion: nombre)))
            )
        }
    }

    /// Tap en un resultado: la generación elegida pasa al lienzo de la galería.
    private var seleccionarResultado: (FilaSimilares) -> Void {
        { fila in
            guard let jobId = fila.jobId else { return }
            almacen.seleccionGaleria = jobId
        }
    }
}

/// Arrastrar una generación fuera de la app entrega un archivo real o, si ya no
/// existe, la carpeta real del trabajo; nunca copia ni mueve.
enum GaleriaArrastre {
    static func proveedor(para entrada: EntradaGaleria) -> NSItemProvider {
        proveedorArchivo(entrada.imagen) ?? proveedorCarpeta(entrada.carpeta)
    }

    static func proveedor(para elemento: ElementoGaleria) -> NSItemProvider {
        proveedor(para: elemento, raiz: GaleriaGeneraciones.raiz)
    }

    static func proveedor(para elemento: ElementoGaleria, raiz: URL) -> NSItemProvider {
        let salidas = elemento.salidas
            .filter { $0.existe != false }
            .compactMap(\.ruta)
        let rutas = salidas + [elemento.miniatura?.ruta].compactMap { $0 }

        for ruta in rutas where !ruta.isEmpty {
            guard let url = GaleriaGeneraciones.dentro(ruta, raiz: raiz) else { continue }
            if let proveedor = proveedorArchivo(url) {
                return proveedor
            }
        }

        guard let ruta = elemento.carpeta, !ruta.isEmpty,
              let carpeta = GaleriaGeneraciones.dentro(ruta, raiz: raiz) else {
            return NSItemProvider()
        }
        return proveedorCarpeta(carpeta)
    }

    private static func proveedorArchivo(_ url: URL) -> NSItemProvider? {
        var esCarpeta: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esCarpeta),
              !esCarpeta.boolValue else { return nil }
        return NSItemProvider(object: url as NSURL)
    }

    private static func proveedorCarpeta(_ url: URL) -> NSItemProvider {
        var esCarpeta: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esCarpeta),
              esCarpeta.boolValue else { return NSItemProvider() }
        return NSItemProvider(object: url as NSURL)
    }
}

struct TarjetaGeneracion: View {
    let entrada: EntradaGaleria
    let elegida: Bool
    let nombreModelo: String
    let elegir: () -> Void
    @State private var encima = false
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        Button(action: elegir) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { ImagenGeneracion(ruta: entrada.imagen.path, lado: 512, llena: true, descripcion: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.048")) }
                    .clipped()
                ReglaBrida()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: nombreModelo)
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(1).truncationMode(.tail)
                    Text(verbatim: [entrada.fechaTexto, entrada.resolucion].compactMap { $0 }.joined(separator: " · "))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                }
                .padding(Estilo.espacioControl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(encima ? Estilo.rellenoHover : Estilo.superficie)
        .clipShape(Estilo.forma(.panel))
            .overlay {
                Estilo.forma(.panel).strokeBorder(elegida ? Estilo.texto : Estilo.linea, lineWidth: elegida ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { dentro in
            MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducir)) { encima = dentro }
        }
        .tooltipBrida(nombreModelo)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.049", [String(describing: (nombreModelo)), String(describing: (entrada.fechaTexto))]))
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
    }
}

extension EstadoTrabajo {
    /// Estado de una generación para la persona, igual en el Estudio y en la ficha de la Galería.
    var rotulo: String {
        switch self {
        case .aceptado: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.022")
        case .ejecutando: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.023")
        case .cancelando: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.024")
        case .completado: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.025")
        case .cancelado: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.026")
        case .fallido, .error: TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.027")
        }
    }
}
