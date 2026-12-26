//
//  VistaPiezas3D+Resultado.swift — el objeto: cómo crece, sus versiones y qué se hace con él
//
//  Mientras se construye, el lienzo enseña lo que lleva escrito, y lo cambia por cada versión que sale. Al terminar, el visor de
//  mallas de siempre. Debajo, las versiones: un clic enseña una, y con el objeto terminado se queda como el resultado.
//

import AppKit
import GestorModelosCore
import SceneKit
import SwiftUI

struct ResultadoPiezas: View {
    @Bindable var almacen: AlmacenEstudio3D
    let textos: AlmacenTextoEstudio

    var body: some View {
        LienzoCreacion(modalidad: .tresD, avance: avance, fallo: fallo, vacio: vacio,
                       momento: MomentoCreacion(enMarcha: almacen.trabajoPiezas?.terminado == false,
                                                acabada: almacen.trabajoPiezas?.estado == "completado"),
                       parar: { Task { await almacen.cancelar() } },
                       reintentar: { Task { await almacen.construirPiezas(modelos: textos.modelos) } }) {
            VacioLienzoEstudio(icono: .generar3D, texto: TextosZona02c.t("piezas.pregunta"), pregunta: TextosZona02c.t("piezas.pregunta"),
                               ejemplos: EjemplosEstudio.piezas) { almacen.piezas.texto = $0 }
        } resultado: {
            contenido
        }
    }

    private var vacio: Bool {
        guard let t = almacen.trabajoPiezas, !t.descartada else { return true }
        return t.estado == "cancelado" && almacen.versionPiezas == nil
    }

    /// Lo que se manda, hasta que el servicio contesta; después se ve crecer el objeto.
    private var avance: AvanceCreacion? {
        almacen.trabajoPiezas == nil && almacen.enviando ? AvanceCreacion(frase: TextosZona02c.t("estudio.avance.preparando"), puedeParar: false) : nil
    }

    /// Un cambio que no sale deja a la vista el objeto que había: eso se cuenta encima de él, no en su lugar.
    private var fallo: FalloCreacion? {
        if let t = almacen.trabajoPiezas, almacen.versionPiezas != nil || !t.terminado || t.aplazado != nil { return nil }
        if let error = almacen.errorEnvio { return FalloCreacion(causa: error) }
        guard let t = almacen.trabajoPiezas, t.estado != "cancelado", !t.descartada else { return nil }
        return FalloCreacion(causa: t.error ?? TextosZona02c.t("estudio.fallo.sin-causa"))
    }

    @ViewBuilder
    private var contenido: some View {
        if let t = almacen.trabajoPiezas {
            if let motivo = t.aplazado {
                EstadoSinDatos(titulo: TextosZona02c.t("estudio.fallo.aplazado"), causa: motivo, esError: false, refrescar: nil).centrado()
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    if let error = almacen.errorEnvio {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                            Text(ErrorLegible.legible(error)).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if !t.terminado { AvancePiezas(almacen: almacen, trabajo: t) }
                    LienzoPiezas(almacen: almacen, trabajo: t)
                    PiePiezas(almacen: almacen, trabajo: t)
                }
            }
        }
    }
}

/// Qué está haciendo ahora, cuánto lleva y cómo pararlo.
private struct AvancePiezas: View {
    let almacen: AlmacenEstudio3D
    let trabajo: Trabajo3DState
    @State private var parando = false

    private var construccion: ConstruccionPiezas? { trabajo.construccion }

    private var fase: String {
        if trabajo.estado == "cancelando" { return TextosZona02c.t("trabajo.estado-cancelando") }
        guard let c = construccion else { return TextosZona02c.t("piezas.en-espera") }
        return TextosPiezas.fase(c.fase)
    }

    private var detalle: String? {
        guard let c = construccion else { return nil }
        // Una cosa o la otra: con las dos, los botones cambian de línea a mitad de vuelta y el lienzo da un salto.
        if c.vuelta > 0 { return TextosZona02c.t("piezas.vuelta-de", "\(c.vuelta + 1)", "\(c.vueltas + 1)") }
        return c.vivo != nil && c.piezas > 0 ? cuantas(c.piezas) : nil
    }

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                Text(fase).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: Estilo.espacioControl) {
                if let detalle { Text(detalle) }
                if let desde = construccion?.empezada { Text(desde, style: .timer).accessibilityLabel(TextosZona02c.t("piezas.tiempo")) }
            }
            .font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
            HStack(spacing: Estilo.espacioControl) {
                if construccion?.mejor != nil {
                    Button(TextosZona02c.t(parando ? "piezas.terminando" : "piezas.quedarse")) {
                        parando = true
                        Task { parando = await almacen.quedarsePiezas() }
                    }
                    .disabled(parando)
                    .tooltipBrida(TextosZona02c.t("piezas.quedarse-ayuda"))
                    .accessibilityIdentifier("estudio.piezas.quedarse")
                }
                if trabajo.cancelable || trabajo.estado == "cancelando" {
                    BotonPararCreacion(parando: trabajo.estado == "cancelando") { Task { await almacen.cancelar() } }
                        .disabled(trabajo.estado == "cancelando")
                }
            }
            .buttonStyle(.bridaSecundario)
        }
        .onChange(of: trabajo.jobId) { parando = false }
    }
}

@MainActor
private func cuantas(_ n: Int) -> String {
    FormatoNumeros.plural(n, TextosZona02c.t("piezas.pieza-una"), TextosZona02c.t("piezas.pieza-varias"))
}

/// El sitio del objeto, siempre del mismo tamaño: lo que crece mientras se escribe y, si no, el visor que se gira.
private struct LienzoPiezas: View {
    let almacen: AlmacenEstudio3D
    let trabajo: Trabajo3DState
    @State private var escena: SCNScene?
    @State private var cargada: String?
    @State private var error: String?
    @Environment(\.alturaAreaContenido) private var alturaArea
    @Environment(\.reducirMovimientoBrida) private var reducir
    @Environment(\.colorScheme) private var aspecto

    /// El fondo del estilo; en oscuro, aclarado: sobre casi negro, un objeto negro no se distingue.
    private var fondoObjeto: Color { aspecto == .dark ? Estilo.fondo.mix(with: .white, by: 0.24) : Estilo.fondo }

    /// Todo el sitio que dejan el avance o los botones, las cifras y la tira de versiones, que con una sola no sale. En la ventana
    /// mínima se ve entero con lo que lleva encima.
    private var alto: CGFloat {
        let conTira = (trabajo.construccion?.utiles.count ?? 0) > 1
        return max(220, alturaArea - (!trabajo.terminado ? 250 : conTira ? 215 : 125))
    }
    private var malla: String? { almacen.versionPiezas?.malla }
    /// Al elegir una versión anterior con la siguiente en marcha, se ve la elegida.
    private var vivo: String? { almacen.piezas.versionVista == nil ? trabajo.construccion?.vivo : nil }

    var body: some View {
        ZStack {
            Estilo.fondo
            if let vivo {
                ImagenViva(ruta: vivo, piezas: trabajo.construccion?.piezas ?? 0)
            } else if let escena {
                VisorEscenaMalla(escena: escena, fondo: trabajo.terminado ? fondoObjeto : ImagenViva.colorPapel, reinicio: 0)
                    .tooltipBrida(TextosZona02c.t("visor3d.orbitar-tooltip-malla"))
                    .accessibilityLabel(TextosZona02c.t("piezas.visor", descripcion))
                    .accessibilityHint(TextosZona02c.t("visor3d.orbitar-pista-malla"))
            } else if let error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).padding(Estilo.espacioTarjeta)
            } else if let imagen = almacen.versionPiezas?.imagen {
                ImagenGeneracion(ruta: imagen, descripcion: descripcion)
            } else {
                VStack(spacing: Estilo.espacioMicro) {
                    if trabajo.estado != "cancelando", trabajo.construccion != nil { Text(TextosZona02c.t("piezas.pensando")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo) }
                    if trabajo.estado != "cancelando" {
                        Text(TextosZona02c.t(trabajo.construccion == nil ? "piezas.en-espera-ayuda" : "piezas.pensando-ayuda"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .multilineTextAlignment(.center).padding(Estilo.espacioTarjeta)
            }
        }
        .frame(maxWidth: .infinity).frame(height: alto)
        .marcoBrida()
        .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: vivo == nil)
        .task(id: malla) { await cargar() }
    }

    private var descripcion: String {
        [trabajo.construccion.flatMap { _ in almacen.piezas.pasos.first?.texto }, almacen.versionPiezas.map { cuantas($0.piezas) }]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
    }

    private func cargar() async {
        guard let malla, malla != cargada else { return }
        guard let url = GaleriaGeneraciones.dentro(malla, raiz: almacen.raizGaleria) else {
            error = TextosZona02c.t("piezas.no-esta")
            return
        }
        do {
            let nueva = try await CargadorMalla3D.cargar(url: url)
            guard !Task.isCancelled else { return }
            (escena, cargada, error) = (nueva, malla, nil)
        } catch {
            guard !Task.isCancelled else { return }
            (escena, cargada) = (nil, nil)
            self.error = ErrorLegible.causa(error)
        }
    }
}

/// Lo que lleva escrito, dibujado. Cada dibujo sustituye al anterior sin dejar un hueco entre los dos.
private struct ImagenViva: View {
    let ruta: String
    let piezas: Int
    /// El del papel en el que dibuja Sculta. Mientras se construye, el visor lo lleva también: si no, en oscuro el lienzo iría del
    /// blanco al negro en cada vuelta.
    static let colorPapel = Color(red: 0.935, green: 0.94, blue: 0.965)
    @State private var imagen: NSImage?
    @State private var papel: CGImage?

    var body: some View {
        ZStack {
            if let imagen {
                // Sculta dibuja sobre un papel claro. Su borde se estira hasta los del lienzo: son sus mismos colores, sin costura.
                if let papel { Image(decorative: papel, scale: 1).resizable() }
                Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .task(id: piezas) {
            let archivo = ruta
            // Se sustituye de una vez: si justo ahora no está, se queda el dibujo anterior.
            let datos = await Task.detached(priority: .userInitiated) { FileManager.default.contents(atPath: archivo) }.value
            guard let datos, let nueva = NSImage(data: datos), !Task.isCancelled else { return }
            papel = nueva.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { $0.cropping(to: CGRect(x: 0, y: 0, width: 1, height: $0.height)) }
            imagen = nueva
        }
        .accessibilityElement()
        .accessibilityLabel(TextosZona02c.t("piezas.creciendo", cuantas(piezas)))
    }
}

/// Las versiones, las cifras de la que se ve y lo que se puede hacer con ella.
private struct PiePiezas: View {
    let almacen: AlmacenEstudio3D
    let trabajo: Trabajo3DState
    @State private var vistaRapida: ArchivoALaVista?
    @State private var programas: [ProgramaTresD] = []

    private var version: VersionPiezas? { almacen.versionPiezas }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let c = trabajo.construccion, c.utiles.count > 1 { TiraPiezas(almacen: almacen, construccion: c) }
            if let version {
                Text(cifras(version)).font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if trabajo.estado == "completado" { acciones }
                if let error = almacen.piezas.errorObjeto {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !version.cambios.isEmpty { arreglos(version) }
            }
        }
        .task { programas = ProgramaTresD.instalados() }
        .hojaBrida(item: $vistaRapida, titulo: TextosZona02c.t("piezas.vista-rapida")) { archivo in
            HojaVistaRapida(url: archivo.url)
        }
    }

    private func cifras(_ v: VersionPiezas) -> String {
        var partes = [cuantas(v.piezas)]
        partes.append(v.cerradas == v.piezas ? TextosZona02c.t("piezas.todas-cerradas") : TextosZona02c.t("piezas.cerradas", "\(v.cerradas)"))
        partes.append(FormatoNumeros.plural(v.triangulos, TextosZona02c.t("piezas.triangulo-uno"), TextosZona02c.t("piezas.triangulo-varios")))
        if v.faltan > 0 {
            partes.append(FormatoNumeros.plural(v.faltan, TextosZona02c.t("piezas.no-encajo-una"), TextosZona02c.t("piezas.no-encajo-varias")))
        }
        if v.sueltas > 0 {
            partes.append(FormatoNumeros.plural(v.sueltas, TextosZona02c.t("piezas.suelta-una"), TextosZona02c.t("piezas.suelta-varias")))
        }
        if let m = trabajo.construccion?.motivo { partes.append(TextosPiezas.motivo(m)) }
        return partes.joined(separator: " · ")
    }

    private var acciones: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            MenuAccionesBrida(TextosZona02c.t(almacen.piezas.exportando == nil ? "piezas.guardar-como" : "piezas.exportando"),
                              acciones: FormatoPiezas.allCases.map { formato in
                AccionMenuBrida(titulo: TextosPiezas.formato(formato), habilitada: almacen.piezas.exportando == nil) {
                    Task { await guardar(formato) }
                }
            })
            .accessibilityIdentifier("estudio.piezas.guardar-como")
            if !programas.isEmpty {
                MenuAccionesBrida(TextosZona02c.t("piezas.abrir-en"), acciones: programas.map { programa in
                    AccionMenuBrida(titulo: programa.nombre, habilitada: almacen.piezas.exportando == nil) { Task { await abrir(en: programa) } }
                })
            }
            Button(TextosZona02c.t("piezas.vista-rapida")) { Task { vistaRapida = await almacen.exportarPiezas(.usdz).map(ArchivoALaVista.init) } }
                .buttonStyle(.bridaSecundario)
            Button(TextosZona02c.t("visor3d.ver-en-finder")) {
                if let ruta = version?.malla { almacen.abrirEnFinder(ruta) }
            }
            .buttonStyle(.bridaSecundario)
        }
    }

    private func arreglos(_ v: VersionPiezas) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02c.t(v.gana ? "piezas.arreglado" : "piezas.intentado"))
            ForEach(Array(v.cambios.enumerated()), id: \.offset) { _, cambio in
                Text(verbatim: cambio).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .seleccionBrida()
    }

    /// Dónde lo quiere lo dice la persona, en el panel del sistema.
    private func guardar(_ formato: FormatoPiezas) async {
        guard let origen = await almacen.exportarPiezas(formato) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(TextosZona02c.t("piezas.nombre-archivo")).\(formato.rawValue)"
        guard panel.runModal() == .OK, let destino = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destino.path) { _ = try FileManager.default.replaceItemAt(destino, withItemAt: copia(origen)) }
            else { try FileManager.default.copyItem(at: origen, to: destino) }
        } catch {
            almacen.piezas.errorObjeto = ErrorLegible.causa(error)
        }
    }

    private func copia(_ origen: URL) throws -> URL {
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(origen.pathExtension)
        try FileManager.default.copyItem(at: origen, to: temporal)
        return temporal
    }

    private func abrir(en programa: ProgramaTresD) async {
        guard let url = await almacen.exportarPiezas(programa.formato) else { return }
        do { try await programa.abrir(url) } catch { almacen.piezas.errorObjeto = TextosZona02c.t("piezas.no-abre", programa.nombre) }
    }
}

private struct TiraPiezas: View {
    let almacen: AlmacenEstudio3D
    let construccion: ConstruccionPiezas
    static let lado: CGFloat = 72

    var body: some View {
        ScrollViewReader { desplazamiento in
            ScrollView(.horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    ForEach(construccion.utiles) { miniatura($0).id($0.numero) }
                }
                .padding(2)   // el aro de la elegida mide 2 pt
            }
            .barrasBrida()
            .onChange(of: construccion.utiles.last?.numero) { _, n in if let n { desplazamiento.scrollTo(n) } }
        }
        .frame(height: Self.lado + 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("estudio.versiones"))
        .accessibilityIdentifier("estudio.piezas.versiones")
    }

    private func miniatura(_ v: VersionPiezas) -> some View {
        let vista = v.numero == almacen.versionPiezas?.numero
        let mejor = v.numero == construccion.elegida
        return Button { Task { await almacen.verVersion(v) } } label: {
            ImagenGeneracion(ruta: v.imagen ?? "", lado: 256, llena: true, descripcion: "")
                .frame(width: Self.lado, height: Self.lado)
                .overlay(alignment: .topLeading) {
                    Text(verbatim: "\(v.numero + 1)").font(Estilo.procedencia).monospacedDigit().foregroundStyle(mejor ? Estilo.textoElegido() : Estilo.texto)
                        .padding(.horizontal, Estilo.espacioMicro).padding(.vertical, 1)
                        .fondoElegido(mejor, pieza: .insignia)
                        .background(Estilo.superficieOpaca, in: Estilo.forma(.insignia))   // debajo está la miniatura
                        .padding(Estilo.espacioMicro)   // la esquina redonda de algunos estilos cortaría el número
                }
                .clipShape(Estilo.forma(.control))
                .overlay { Estilo.forma(.control).strokeBorder(vista ? Estilo.acento : Estilo.linea, lineWidth: vista ? 2 : 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .tooltipBrida(TextosZona02c.t(mejor ? "piezas.version-elegida" : v.gana ? "piezas.version" : "piezas.version-descartada", "\(v.numero + 1)"))
        .accessibilityLabel(TextosZona02c.t(mejor ? "piezas.version-elegida" : v.gana ? "piezas.version" : "piezas.version-descartada", "\(v.numero + 1)"))
        .accessibilityAddTraits(vista ? .isSelected : [])
    }
}

private struct HojaVistaRapida: View {
    let url: URL
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .trailing, spacing: Estilo.espacioGrupo) {
            VistaQuickLookBrida(url: url).frame(minWidth: 560, idealWidth: 760, minHeight: 420, idealHeight: 560)
            Button(TextosZona02c.t("comun.cerrar")) { cerrar() }.buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
    }
}

private struct ArchivoALaVista: Identifiable {
    let url: URL
    var id: String { url.path }
}
