//
//  VistaEstudio3D+Resultado.swift — resultado, visor y galería 3D
//
//  La nube se lee del `.ply` local; la malla del `.glb` se
//  valida con LectorGLB y se dibuja con el visor de la Galería. Si el archivo
//  no es válido se muestra el error legible y se conservan sus metadatos. El
//  visor solo dibuja cuando está visible y hay interacción.
//

import AppKit
import GestorModelosCore
import SceneKit
import SwiftUI

/// Qué enseña el lienzo. Lo aplazado gana a lo que está en marcha: el trabajo sigue sin terminar, pero lo que hay que ver
/// es por qué espera.
nonisolated enum EstadoResultado3D: Equatable {
    case enMarcha
    case aplazado(String)
    case fallo(String)
    case guardado
    case trabajoCompletado
    case vacio

    static func elegido(enviando: Bool, trabajo: Trabajo3DState?, haySalidaDeGaleria: Bool, errorEnvio: String? = nil) -> EstadoResultado3D {
        if enviando { return .enMarcha }
        if let trabajo, let motivo = trabajo.aplazado { return .aplazado(motivo) }
        if let trabajo, !trabajo.terminado { return .enMarcha }
        if let errorEnvio, !errorEnvio.isEmpty { return .fallo(errorEnvio) }
        if haySalidaDeGaleria { return .guardado }
        if let trabajo, let error = trabajo.error { return .fallo(error) }
        if let trabajo, trabajo.estado == "completado",
           trabajo.salidas.contains(where: { $0.hasSuffix(".ply") || $0.hasSuffix(".glb") }) {
            return .trabajoCompletado
        }
        return .vacio
    }
}

struct Resultado3D: View {
    @Bindable var almacen: AlmacenEstudio3D

    var body: some View {
        LienzoCreacion(modalidad: .tresD, avance: avance, fallo: fallo, vacio: estado == .vacio,
                       momento: MomentoCreacion(enMarcha: almacen.trabajo?.terminado == false,
                                                acabada: almacen.trabajo?.estado == "completado"),
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.generar() } }) {
            VacioLienzoEstudio(icono: .generar3D, texto: TextosZona02c.t("estudio.3d-vacio"), pregunta: TextosZona02c.t("estudio.pregunta.3d"))
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { contenido }
        }
    }

    private var estado: EstadoResultado3D {
        EstadoResultado3D.elegido(enviando: almacen.enviando, trabajo: almacen.trabajo?.dePiezas == true ? nil : almacen.trabajo,
                                  haySalidaDeGaleria: almacen.entradaGaleriaSeleccionada?.ply != nil
                                      || almacen.entradaGaleriaSeleccionada?.glb != nil,
                                  errorEnvio: almacen.errorEnvio)
    }

    private var fallo: FalloCreacion? { if case .fallo(let causa) = estado { FalloCreacion(causa: causa) } else { nil } }

    private var avance: AvanceCreacion? {
        guard estado == .enMarcha else { return nil }
        guard let t = almacen.trabajo, !t.terminado, !almacen.enviando else {
            return AvanceCreacion(frase: TextosZona02c.t("estudio.avance.preparando"), puedeParar: false)
        }
        return AvanceCreacion(frase: AvanceCreacion.frase(hechos: nil, total: nil, paso: t.paso), parando: t.estado == "cancelando",
                              puedeParar: t.cancelable, nota: almacen.errorEnvio)
    }

    private func metricasMalla(_ metricas: Metricas3D?) -> String {
        guard let metricas else { return TextosZona02d.t("voz.terminado") }
        var partes: [String] = []
        if let v = metricas.vertices, let t = metricas.triangulos {
            partes.append(TextosZona02c.t("3d-resultado.vertices-triangulos", FormatoNumeros.entero(v), FormatoNumeros.entero(t)))
        }
        if let backend = metricas.backend, !backend.isEmpty { partes.append(TextosZona02c.t("3d-resultado.horneado", backend)) }
        if let paso = metricas.pasos { partes.append(FormatoNumeros.plural(paso, TextosZona02c.t("3d-resultado.paso-uno"), TextosZona02c.t("3d-resultado.paso-varios"))) }
        return partes.isEmpty ? (metricas.dispositivo ?? "mps") : partes.joined(separator: " · ")
    }

    @ViewBuilder
    private var contenido: some View {
        switch estado {
        case let .aplazado(motivo):
            EstadoSinDatos(titulo: TextosZona02c.t("estudio.fallo.aplazado"), causa: motivo, esError: false,
                           accion: TextosZona02c.t("estudio.fallo.reintentar")) {
                Task { await almacen.generar() }
            }
            .centrado()
        case .guardado:
            if let entrada = almacen.entradaGaleriaSeleccionada {
                if almacen.trabajo?.jobId != entrada.id {
                    InsigniaBrida(TextosZona02c.t("3d-resultado.guardada"), tono: .activo)
                }
                if let ply = entrada.ply {
                    VisorResultado3D(ply: ply, camara: entrada.camara, preparada: entrada.preparada,
                                     almacen: almacen, jobId: entrada.id,
                                     metricas: TextosZona02c.t("3d-resultado.resultado-guardado"))
                } else if let glb = entrada.glb {
                    VisorResultadoGLB3D(glb: glb, almacen: almacen, metricas: TextosZona02c.t("3d-resultado.resultado-guardado"))
                }
            }
        case .trabajoCompletado:
            if let trabajo = almacen.trabajo {
                if let ply = trabajo.salidas.first(where: { $0.hasSuffix(".ply") }) {
                    VisorResultado3D(ply: URL(fileURLWithPath: ply),
                                     camara: trabajo.camaraRuta.map(URL.init(fileURLWithPath:)),
                                     preparada: nil,
                                     almacen: almacen, jobId: trabajo.jobId,
                                     metricas: trabajo.metricas.map {
                                         FormatoNumeros.plural($0.pasos ?? 0, TextosZona02c.t("3d-resultado.paso-uno"), TextosZona02c.t("3d-resultado.paso-varios")) + " · \($0.dispositivo ?? "mps")"
                                     } ?? TextosZona02d.t("voz.terminado"))
                } else if let glb = trabajo.salidas.first(where: { $0.hasSuffix(".glb") }) {
                    VisorResultadoGLB3D(glb: URL(fileURLWithPath: glb), almacen: almacen,
                                        metricas: metricasMalla(trabajo.metricas))
                }
            }
        case .vacio, .enMarcha, .fallo: EmptyView()
        }
    }
}

struct EstadoCargando3D: View {
    let titulo: String
    let detalle: String

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            EstadoCargando(seccion: TextosZona02c.t("3d-resultado.cargando-generacion"), forma: TextosZona02c.formaCarga("3d-resultado.cargando-generacion"))
            Text(detalle).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02c.t("visor3d.titulo-detalle", titulo, detalle))
    }
}

struct VisorResultado3D: View {
    let ply: URL
    let camara: URL?
    let preparada: URL?
    @Bindable var almacen: AlmacenEstudio3D
    let jobId: String
    let metricas: String
    @Environment(\.reducirMovimientoBrida) private var reduceMotion
    @Environment(\.colorScheme) private var esquema

    /// Leer el esquema aquí fuerza una actualización del representable al
    /// cambiar de apariencia: el color del lienzo se vuelve a aplicar.
    private var fondoLienzo: Color { esquema == .dark ? Estilo.fondo : Estilo.fondo }

    @State private var cargador = CargadorVisorSplat()
    @State private var camaraInicial: Camara3D?
    @State private var errorVisor: String?
    @State private var mostrandoCargaLentaSplat = false
    @State private var visible = false
    @State private var idCargaPLY = UUID()
    @State private var ancho: CGFloat = 900
    /// Orden puntual del visor: cada pulsación crea una orden nueva.
    @State private var orden: OrdenVisorSplat?

    /// A 900 pt el resultado va apilado y el lienzo conserva 300 pt; con el
    /// contenido de 1440 pt en dos columnas crece a 360 pt sin dejar franja.
    private var altoVisor: CGFloat {
        max(ancho >= 980 ? 360 : 300, alturaAreaContenido - 240)
    }
    @Environment(\.alturaAreaContenido) private var alturaAreaContenido

    private func textoConteo(_ nube: NubeSplat) -> String {
        let válidos = FormatoNumeros.entero(nube.cantidad)
        let total = FormatoNumeros.entero(nube.cantidadArchivo)
        guard nube.gaussianosOcultos > 0 else { return TextosZona02c.t("visor3d.splat-gaussianos", válidos) }
        return TextosZona02c.t("visor3d.splat-gaussianos-outliers", válidos, total, FormatoNumeros.entero(nube.gaussianosOcultos))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                Text(TextosZona02c.t("visor3d.gaussian-splat")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Spacer(minLength: 0)
                if case .listo(let nube) = cargador.estado {
                    Text(textoConteo(nube))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                        .tooltipBrida(TextosZona02c.t("visor3d.gaussianos-tooltip"))
                        .accessibilityLabel(textoConteo(nube))
                }
            }
            Text(metricas).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if let errorVisor {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(errorVisor)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02c.t("visor3d.archivo-conservado"))
                            .tooltipBrida(ply.lastPathComponent)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: altoVisor, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if case .error(let mensaje) = cargador.estado {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(mensaje)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02c.t("visor3d.archivo-conservado"))
                            .tooltipBrida(ply.lastPathComponent)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02c.t("visor3d.volver-a-intentar")) { Task { await cargar() } }
                            .buttonStyle(.bridaSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: altoVisor, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if case .listo(let nube) = cargador.estado {
                    VisorSplatMetal(nube: nube, camara: camaraInicial, error: $errorVisor,
                                    mostrandoCargaLenta: $mostrandoCargaLentaSplat,
                                    fondo: fondoLienzo, orden: orden)
                        .frame(height: altoVisor)
                        .background(Estilo.fondo, in: Estilo.forma(.panel))
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                        .overlay(alignment: .bottomLeading) {
                            if mostrandoCargaLentaSplat {
                                IndicadorCargaCompletaSplat().padding(Estilo.espacioControl)
                            }
                        }
                        .tooltipBrida(TextosZona02c.t("visor3d.orbitar-tooltip"))
                        .accessibilityLabel(TextosZona02c.t("visor3d.visor-splat"))
                        .accessibilityHint(TextosZona02c.t("visor3d.orbitar-pista"))
                } else {
                    if let preparada, let imagen = NSImage(contentsOf: preparada) {
                        Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit)
                            .frame(height: altoVisor - 40)
                    }
                    IndicadorProgresoSplat(progreso: progresoCarga)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if case .listo = cargador.estado {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    Button {
                        orden = OrdenVisorSplat(tipo: .reencuadrar)
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.acercar)
                            Text(TextosZona02c.t("visor3d.reencuadrar"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("visor3d.reencuadrar-accesible"))
                    .tooltipBrida(TextosZona02c.t("visor3d.reencuadrar-tooltip"))
                    Button {
                        orden = OrdenVisorSplat(tipo: .acercar)
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.acercar)
                            Text(TextosZona02c.t("visor3d.acercar"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("visor3d.acercar-accesible"))
                    Button {
                        orden = OrdenVisorSplat(tipo: .alejar)
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.alejar)
                            Text(TextosZona02c.t("visor3d.alejar"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("visor3d.alejar-accesible"))
                    Button {
                        orden = OrdenVisorSplat(tipo: .reiniciar)
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.usarReceta)
                            Text(TextosZona02c.t("visor3d.reiniciar-camara"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("visor3d.reiniciar-camara-accesible"))
                    .tooltipBrida(TextosZona02c.t("visor3d.reiniciar-tooltip"))
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("visor3d.exportar-ply")) {
                    if let copia = almacen.exportar(ply) { almacen.abrirEnFinder(copia) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("visor3d.exportar-ply-accesible"))
                Button(TextosZona02c.t("visor3d.ver-en-finder")) { almacen.abrirEnFinder(ply.path) }
                    .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .task {
            visible = true
            await cargar()
        }
        .onChange(of: ply) { _, _ in Task { await cargar() } }
        .onDisappear {
            visible = false
            idCargaPLY = UUID()
            cargador.cancelar()
        }
    }

    private var progresoCarga: LectorPLY.Progreso? {
        guard case .leyendo(let progreso) = cargador.estado else { return nil }
        return progreso
    }

    private func cargar() async {
        let id = UUID()
        idCargaPLY = id
        errorVisor = nil
        camaraInicial = nil
        let archivo = ply
        await cargador.cargar(url: archivo)
        guard visible, idCargaPLY == id, archivo == ply,
              case .listo = cargador.estado else { return }
        if let camara, let datosCamara = try? Data(contentsOf: camara) {
            camaraInicial = try? JSONDecoder().decode(Camara3D.self, from: datosCamara).convertidaDeOpenCV()
        }
    }
}

struct Galeria3DVista: View {
    @Bindable var almacen: AlmacenEstudio3D
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("visor3d.galeria-3d"))
                if !almacen.galeria.isEmpty {
                    Text(TextoGeneraciones.conteo(almacen.galeria.count))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: 0)
            }
            if almacen.galeria.isEmpty {
                Text(TextosZona02c.t("visor3d.sin-salidas"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .accessibilityLabel(TextosZona02c.t("visor3d.sin-salidas-en", almacenamiento.en))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeria) { entrada in
                            Button {
                                if entrada.dePiezas { Task { almacen.errorEnvio = await almacen.abrirPiezas(jobId: entrada.id) } }
                                else { almacen.modo = .imagen; almacen.seleccionGaleria = entrada.id }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    IconoPixel(.generar3D).foregroundStyle(Estilo.acento)
                                    Text(entrada.tituloTexto)
                                        .font(Estilo.mono(11)).foregroundStyle(Estilo.texto)
                                    Text(entrada.fechaTexto)
                                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                }
                                .frame(width: 150, alignment: .leading)
                                .padding(Estilo.espacioControl)
                                .background(almacen.seleccionGaleria == entrada.id ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
                                .overlay {
                                    Estilo.forma(.control).strokeBorder(
                                        almacen.seleccionGaleria == entrada.id ? Estilo.acento : Estilo.linea,
                                        lineWidth: almacen.seleccionGaleria == entrada.id ? 2 : 1)
                                }
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            .accessibilityLabel(TextosZona02c.t("visor3d.salida-de", entrada.fechaTexto))
                        }
                    }
                }
                .barrasBrida()
            }
        }
    }
}

/// Visor de la malla GLB del resultado: el contenedor se valida
/// con LectorGLB y la escena se dibuja con el visor de la Galería. Si el GLB no
/// se puede abrir, el archivo se conserva y se ofrecen Finder y reintento.
struct VisorResultadoGLB3D: View {
    let glb: URL
    @Bindable var almacen: AlmacenEstudio3D
    let metricas: String
    @Environment(\.colorScheme) private var esquema

    /// Leer el esquema aquí fuerza una actualización del representable al
    /// cambiar de apariencia: el color del lienzo se vuelve a aplicar.
    private var fondoLienzo: Color { Estilo.fondo }

    @State private var escena: SCNScene?
    @State private var resumen: ResumenGLB?
    @State private var error: String?
    @State private var visible = false
    @State private var idCarga = UUID()
    @State private var ancho: CGFloat = 900

    /// A 900 pt el resultado va apilado y el lienzo conserva 300 pt; con el
    /// contenido de 1440 pt en dos columnas crece a 360 pt sin dejar franja.
    private var altoVisor: CGFloat {
        max(ancho >= 980 ? 360 : 300, alturaAreaContenido - 240)
    }
    @Environment(\.alturaAreaContenido) private var alturaAreaContenido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                Text(TextosZona02c.t("visor3d.malla-glb")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Spacer(minLength: 0)
                if let resumen {
                    Text(resumen.descripcion)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                        .tooltipBrida(TextosZona02c.t("visor3d.malla-tooltip"))
                        .accessibilityLabel(resumen.descripcion)
                }
            }
            Text(metricas).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if let error {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02c.t("visor3d.archivo-conservado"))
                            .tooltipBrida(glb.lastPathComponent)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02c.t("visor3d.volver-a-intentar")) { Task { await cargar() } }
                            .buttonStyle(.bridaSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: altoVisor, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if let escena {
                    VisorEscenaMalla(escena: escena, fondo: fondoLienzo, reinicio: 0)
                        .frame(height: altoVisor)
                        .background(Estilo.fondo, in: Estilo.forma(.panel))
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                        .tooltipBrida(TextosZona02c.t("visor3d.orbitar-tooltip-malla"))
                        .accessibilityLabel(TextosZona02c.t("visor3d.visor-malla"))
                        .accessibilityHint(TextosZona02c.t("visor3d.orbitar-pista-malla"))
                } else {
                    EstadoCargando3D(titulo: TextosZona02c.t("visor3d.cargando-malla"), detalle: "")
                        .frame(maxWidth: .infinity, minHeight: altoVisor, alignment: .topLeading)
                        .padding(Estilo.espacioControl)
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("visor3d.exportar-glb")) {
                    if let copia = almacen.exportar(glb) { almacen.abrirEnFinder(copia) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("visor3d.exportar-glb-accesible"))
                Button(TextosZona02c.t("visor3d.ver-en-finder")) { almacen.abrirEnFinder(glb.path) }
                    .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .task {
            visible = true
            await cargar()
        }
        .onChange(of: glb) { _, _ in Task { await cargar() } }
        .onDisappear { visible = false }
    }

    private func cargar() async {
        let id = UUID()
        idCarga = id
        error = nil
        escena = nil
        resumen = nil
        let archivo = glb
        do {
            let leido = try await Task.detached { try LectorGLB.leer(archivo) }.value
            guard visible, idCarga == id, archivo == glb else { return }
            resumen = leido
            let cargada = try await CargadorMalla3D.cargar(url: archivo)
            guard visible, idCarga == id, archivo == glb else { return }
            escena = cargada
        } catch let fallo {
            guard visible, idCarga == id, archivo == glb else { return }
            error = (fallo as? LocalizedError)?.errorDescription ?? fallo.localizedDescription
        }
    }
}
