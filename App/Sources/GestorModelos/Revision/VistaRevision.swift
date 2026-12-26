//
//  VistaRevision.swift — revisar cambios: los archivos, sus líneas y lo que conviene mirar
//
//  Sirve para la carpeta de la persona y para la copia de una tarea: solo cambia de dónde salen los cambios.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que obliga a repetir la búsqueda.
private struct MotivoBusqueda: Equatable {
    let visible: Bool
    let consulta: ConsultaBusqueda
    let ruta: String?
    let version: Int
}

struct VistaRevision: View {
    let almacen: AlmacenRevision
    /// El rótulo del botón de volver: de dónde se viene.
    let volverA: String
    /// Lo que se sabe de los cambios por otro lado, delante de lo que conviene mirar.
    private let lateral: AnyView?
    let alVolver: () -> Void
    @State private var busqueda: EstadoBusquedaRevision

    @State private var ancho: CGFloat = 0
    @State private var lateralAbierto = false
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    init(almacen: AlmacenRevision, volverA: String, busqueda: EstadoBusquedaRevision = EstadoBusquedaRevision(), alVolver: @escaping () -> Void) {
        (self.almacen, self.volverA, lateral, self.alVolver) = (almacen, volverA, nil, alVolver)
        _busqueda = State(initialValue: busqueda)
    }

    init(almacen: AlmacenRevision, volverA: String, @ViewBuilder lateral: () -> some View, alVolver: @escaping () -> Void) {
        (self.almacen, self.volverA, self.lateral, self.alVolver) = (almacen, volverA, AnyView(lateral()), alVolver)
        _busqueda = State(initialValue: EstadoBusquedaRevision())
    }

    /// Lo que mide cada columna y cuándo cabe la de la derecha.
    private var anchoLista: CGFloat { Estilo.escalado(ancho < 900 ? 200 : 250) }
    private var anchoLateral: CGFloat { Estilo.escalado(270) }
    /// Dos columnas de código que no se puedan leer no ayudan. Los avisos ceden su sitio: quedan en un botón.
    private var cabenDos: Bool { ancho - anchoLista >= Estilo.escalado(700) }
    private var cabeLateral: Bool {
        let codigo = almacen.modo == .ladoALado && cabenDos ? Estilo.escalado(900) : Estilo.escalado(520)
        return ancho - anchoLista - anchoLateral >= codigo && ancho >= Estilo.escalado(1_020)
    }

    var body: some View {
        VStack(spacing: 0) {
            barra
            ReglaBrida()
            contenido.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { nuevo in
            ancho = nuevo
            almacen.ponerSitioParaDos(cabenDos)
        }
        .onChange(of: cabenDos) { _, caben in almacen.ponerSitioParaDos(caben) }
        .task { if almacen.fase == .cargando { await almacen.cargar() } }
        .task(id: motivoBusqueda) { await buscar() }
        // Se vuelve de editar en otro programa: lo que se ve ya puede ser viejo.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await almacen.cargar() }
        }
        .onKeyPress(.escape) {
            guard !esDeOtro else { return .ignored }
            gesto(.salir)
            return .handled
        }
        .onKeyPress(characters: GestoRevision.letras) { pulsada in
            guard !esDeOtro, pulsada.modifiers.subtracting(.shift).isEmpty, let gesto = GestoRevision(letra: pulsada.characters) else {
                return .ignored
            }
            self.gesto(gesto)
            return .handled
        }
        // Al pasar de archivo con el teclado, quien usa VoiceOver no está en la lista: hay que decirle a cuál ha llegado.
        .onChange(of: almacen.elegido) { antes, _ in
            guard antes != nil, !almacen.llegadoLeyendo, let archivo = almacen.archivoElegido else { return }
            AccessibilityNotification.Announcement(leido(archivo)).post()
        }
    }

    private func leido(_ archivo: ArchivoCambiado) -> String {
        let que = PresentacionArchivo.leido(archivo, comentarios: almacen.registro.de(archivo.ruta).count, visto: almacen.visto(archivo))
        guard let posicion = almacen.posicion else { return que }
        return que + ", " + TextosRevision.t("archivo.posicion", FormatoNumeros.entero(posicion), FormatoNumeros.entero(almacen.archivos.count))
    }

    /// SwiftUI ofrece aquí la tecla antes que a quien tiene el teclado. En un campo, las letras son suyas; en el código,
    /// Escape suelta primero lo señalado.
    private var esDeOtro: Bool {
        let responde = NSApp.windows.first(where: \.isKeyWindow)?.firstResponder
        return responde is NSTextView || responde is TablaRevision
    }

    // MARK: Barra

    private var barra: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            Button(action: alVolver) {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.muestraAnterior)
                    Text(volverA).lineLimit(1)
                }
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosRevision.t("volver", volverA))
            resumen.layoutPriority(1)
            Spacer(minLength: Estilo.espacioControl)
            if almacen.fase == .lista, !almacen.archivos.isEmpty {
                if cabenDos {
                    SelectorBrida(opciones: [(.seguido, TextosRevision.t("modo.seguido")), (.ladoALado, TextosRevision.t("modo.lado"))],
                                  seleccion: Binding { almacen.modo } set: { almacen.ponerModo($0) },
                                  etiquetaAccesible: TextosRevision.t("modo"))
                        .fixedSize()
                }
            }
            desde
            if !cabeLateral, almacen.fase == .lista, !almacen.archivos.isEmpty { botonLateral }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .frame(minHeight: 44)
    }

    @ViewBuilder private var resumen: some View {
        if let cambios = almacen.cambios, almacen.fase == .lista, !cambios.archivos.isEmpty {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosRevision.t("resumen.archivos", FormatoNumeros.entero(cambios.archivos.count)))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                CuentaLineas.Cifras(mas: cambios.mas, menos: cambios.menos).font(Estilo.mono(13))
                if almacen.vistos > 0 {
                    Text(TextosRevision.t("resumen.vistos", FormatoNumeros.entero(almacen.vistos)))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                }
                if let fallo = almacen.falloAlActualizar {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                        .tooltipBrida(TextosRevision.t("resumen.no-al-dia", fallo))
                        .accessibilityLabel(TextosRevision.t("resumen.no-al-dia", fallo))
                }
            }
            .lineLimit(1)
        }
    }

    /// Una copia se puede mirar entera o solo desde uno de sus guardados.
    @ViewBuilder private var desde: some View {
        if case .copia(let copia) = almacen.origen, copia.guardados.count > 1 {
            MenuBrida(TextosRevision.t("desde"),
                      opciones: [(nil, TextosRevision.t("desde.todo"))] + copia.guardados.filter { $0.n > 0 }.reversed().map { guardado in
                          // Con el nombre y la hora que tiene en la lista de guardados.
                          (guardado.n, PresentacionTareas.guardado(guardado) + " · " + FormatoNumeros.hora(guardado.cuando))
                      },
                      seleccion: Binding<Int?> { almacen.desde } set: { nuevo in Task { await almacen.cambiarDesde(nuevo) } })
        }
    }

    private var botonLateral: some View {
        let motivos = MotivoRevision.reunir(almacen.conAvisos).count + (almacen.sinUnirFueraDeLaLista.isEmpty ? 0 : 1)
        return Button { lateralAbierto.toggle() } label: {
            HStack(spacing: Estilo.espacioControl) {
                if motivos > 0 { IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando) }
                Text(motivos > 0 ? TextosRevision.t("lista.avisos", FormatoNumeros.entero(motivos)) : TextosRevision.t("lateral.boton"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .popoverBrida(isPresented: $lateralAbierto) {
            ScrollView(.vertical) { LateralRevision(almacen: almacen, delante: lateral) }
                .barrasBrida()
                .frame(width: anchoLateral + 40, height: 420)
        }
    }

    // MARK: Contenido

    @ViewBuilder private var contenido: some View {
        switch almacen.fase {
        case .cargando:
            EstadoCargando(seccion: TextosRevision.t("leyendo.cambios"), forma: .lineas).padding(Estilo.espacioMargen)
        case .fallo(let causa, let detalle):
            EstadoSinDatos(titulo: TextosRevision.t("fallo.titulo"), causa: causa, esError: true,
                           accion: TextosRevision.t("reintentar"), detalle: detalle,
                           refrescar: { Task { await almacen.cargar() } })
                .padding(Estilo.espacioMargen)
        case .sinGit:
            EstadoSinDatos(titulo: TextosRevision.t("sin-git.titulo"), causa: TextosRevision.t("sin-git.causa"), esError: false,
                           icono: .abrirEnFinder)
                .padding(Estilo.espacioMargen)
        case .lista where almacen.archivos.isEmpty && !almacen.sinUnirFueraDeLaLista.isEmpty:
            EstadoSinDatos(titulo: TextosRevision.t("sin-unir.titulo"),
                           causa: TextosRevision.t("sin-unir.causa") + "\n" + almacen.sinUnirFueraDeLaLista.map(PresentacionComentario.nombreVisible).joined(separator: "\n"),
                           esError: false, accion: TextosRevision.t("vacio.accion"),
                           refrescar: { Task { await almacen.cargar() } }, icono: .aviso)
                .padding(Estilo.espacioMargen)
        case .lista where almacen.archivos.isEmpty:
            EstadoSinDatos(titulo: TextosRevision.t(deCopia ? "vacio.copia" : "vacio.titulo"),
                           causa: TextosRevision.t(deCopia ? "vacio.copia-causa" : "vacio.causa"), esError: false,
                           accion: TextosRevision.t("vacio.accion"),
                           refrescar: { Task { await almacen.cargar() } }, icono: .cabe)
                .padding(Estilo.espacioMargen)
        case .lista:
            HStack(spacing: 0) {
                ListaArchivosRevision(almacen: almacen).frame(width: anchoLista)
                regla
                archivo
                if cabeLateral {
                    regla
                    ScrollView(.vertical) { LateralRevision(almacen: almacen, delante: lateral) }.barrasBrida().frame(width: anchoLateral)
                }
            }
        }
    }

    private var deCopia: Bool { if case .copia = almacen.origen { true } else { false } }

    private var regla: some View { Rectangle().fill(Estilo.linea).frame(width: 1) }

    private var archivo: some View {
        VStack(spacing: 0) {
            if almacen.todosSeguidos {
                CabeceraSiempreArriba(almacen: almacen, buscar: abrirBusqueda)
            } else if let elegido = almacen.elegido {
                CabeceraArchivoRevision(almacen: almacen, ruta: elegido, sitio: .sola, buscar: abrirBusqueda)
            }
            if busqueda.visible {
                BarraBusquedaRevision(busqueda: busqueda, leyendo: almacen.leyendoLoQueFalta, fallo: almacen.falloAlLeerLoQueFalta, alMover: moverCoincidencia,
                                      alElegir: { n in
                                          busqueda.elegir(n)
                                          irALaCoincidencia()
                                      },
                                      alLeer: leerLoQueFalta, alCerrar: cerrarBusqueda)
                ReglaBrida()
            }
            detalle.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Estilo.superficie)
    }

    /// La tabla sigue puesta aunque haya otra cosa encima. Si se quitara con cada imagen, el teclado se iría con ella.
    private var detalle: some View {
        let hayLineas = hayLineas
        return ZStack(alignment: .topLeading) {
            TablaCambios(almacen: almacen, version: almacen.version, archivo: almacen.todosSeguidos ? nil : almacen.elegido, conLineas: hayLineas, salto: almacen.salto,
                         vecesAlCodigo: almacen.vecesAlCodigo,
                         reducirMovimiento: reducirMovimiento, letra: Estilo.tamanoActual, busqueda: busqueda.visible ? busqueda : nil,
                         busquedaVersion: busqueda.version, colores: TemaActivo.compartido.colores, alGesto: gesto)
                .accessibilityHidden(!hayLineas)
            if !hayLineas, let elegido = almacen.elegido {
                DetalleSinLineas(almacen: almacen, ruta: elegido)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Estilo.superficie)
            }
        }
    }

    /// Con todos seguidos, lo que no son líneas va también en la tabla.
    private var hayLineas: Bool {
        if almacen.todosSeguidos { return almacen.version >= 0 && !almacen.filas.isEmpty }
        return if case .texto(let filas) = almacen.detalle { !filas.isEmpty } else { false }
    }

    private func gesto(_ gesto: GestoRevision) {
        switch gesto {
        case .comentar: if let elegido = almacen.elegido, almacen.sePuedeComentar(elegido) { almacen.comentar() }
        case .siguienteArchivo: almacen.mover(1)
        case .anteriorArchivo: almacen.mover(-1)
        case .visto: marcarVisto()
        case .seguidos: if almacen.archivos.count > 1 { almacen.ponerTodosSeguidos(!almacen.todosSeguidos) }
        case .buscar: abrirBusqueda()
        case .siguienteCoincidencia: moverCoincidencia(1)
        case .anteriorCoincidencia: moverCoincidencia(-1)
        case .salir:
            // La búsqueda abierta es lo primero que cierra Escape; luego el comentario vacío, y después la revisión.
            if busqueda.visible { cerrarBusqueda() }
            else if almacen.borrador != nil, almacen.borradorVacio { almacen.dejarDeEscribir() }
            else { alVolver() }
        }
    }

    /// Con el teclado, quien usa VoiceOver no oye el botón.
    private func marcarVisto() {
        almacen.alternarVisto()
        guard let archivo = almacen.archivoElegido else { return }
        AccessibilityNotification.Announcement(leido(archivo)).post()
    }

    // MARK: Búsqueda

    private var motivoBusqueda: MotivoBusqueda {
        MotivoBusqueda(visible: busqueda.visible, consulta: busqueda.consulta, ruta: busqueda.consulta.ambito == .archivo ? almacen.elegido : nil,
                       version: almacen.versionLineas)
    }

    private func buscar() async {
        guard busqueda.visible else { return }
        let consulta = busqueda.consulta
        guard !consulta.texto.isEmpty else { return busqueda.vaciar() }
        busqueda.empezar()
        let aviso = Task {
            try await Task.sleep(for: .milliseconds(250))
            busqueda.avisarDeQueTarda()
        }
        defer { aviso.cancel() }
        do {
            // Un respiro mientras se teclea: en todos los archivos, algo más.
            try await Task.sleep(for: .milliseconds(consulta.ambito == .archivo ? 30 : 140))
            let (archivos, sinLeer) = almacen.paraBuscar(consulta.ambito), ruta = almacen.elegido
            let resultado = try await MotorBusquedaRevision.buscar(consulta, en: archivos, desde: almacen.partidaBusqueda)
            try Task.checkCancellation()
            if let suya = busqueda.recibir(resultado, de: consulta, sinLeer: sinLeer, ruta: ruta) { almacen.ir(a: suya) }
        } catch let error as ErrorBusquedaRevision {
            if !Task.isCancelled { busqueda.vaciar(error) }
        } catch {
            // Se ha cortado para empezar otra.
        }
    }

    private func abrirBusqueda() {
        guard almacen.fase == .lista else { return }
        // Se busca en lo que se está leyendo, salvo que ya se haya dicho otra cosa.
        if busqueda.consulta.texto.isEmpty, almacen.todosSeguidos { busqueda.consulta.ambito = .todos }
        busqueda.abrir()
    }

    private func cerrarBusqueda() {
        busqueda.cerrar()
        almacen.volverAlCodigo()
    }

    private func moverCoincidencia(_ paso: Int) {
        guard almacen.fase == .lista else { return }
        if !busqueda.visible { busqueda.abrir() }
        if busqueda.mover(paso) != nil { irALaCoincidencia() }
    }

    private func irALaCoincidencia() {
        guard let actual = busqueda.actual else { return }
        almacen.ir(a: actual)
        // El teclado sigue en el campo: sin esto, VoiceOver no diría que ha pasado nada.
        AccessibilityNotification.Announcement(FragmentoCoincidencia(actual).entero).post()
    }

    private func leerLoQueFalta() {
        if busqueda.consulta.ambito == .todos { Task { await almacen.leerLoQueFalta() } } else { almacen.verEntero() }
    }
}
