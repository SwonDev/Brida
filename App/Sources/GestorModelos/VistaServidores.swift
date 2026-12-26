//
//  VistaServidores.swift — endpoints copiables y registros por motor
//
//  Dos paneles con una sola decisión cada uno: copiar la dirección de un
//  servidor vivo, y leer o seguir su registro sin exponer secretos. Las direcciones
//  salen de la lectura común de lo que está en marcha y los registros, de `logs <servidor>`, nunca de un puerto escrito a
//  mano. La cola se actualiza solo mientras la pestaña está abierta.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

enum FaseServidores: Sendable, Equatable {
    case inicial, cargando, listo, vacio, error
}

/// Regla pura del seguimiento de la cola: la vista solo le pasa la geometría.
/// Se prueba sin SwiftUI ni ventana, porque es lo que decide si se arrastra.
enum SeguimientoCola {
    /// Margen para no soltar el seguimiento con el rebote del trackpad.
    static let umbral: CGFloat = 24

    /// `bordeVisible` es `visibleRect.maxY` en coordenadas del contenido.
    static func enElFinal(bordeVisible: CGFloat, altoContenido: CGFloat) -> Bool {
        bordeVisible >= altoContenido - umbral
    }

    /// Al llegar la primera respuesta también hay que bajar, aunque venga vacía.
    static func debeDesplazarse(seguir: Bool, hayLineas: Bool) -> Bool {
        seguir && hayLineas
    }
}

/// Ancho mínimo de las columnas de endpoints. El límite mantiene visibles las
/// acciones de copiar en la ventana de 1100 pt. El máximo de la columna de
/// modelo evita que en ventanas anchas (1920) el nombre se separe de su estado
/// y de sus acciones con un vacío largo.
nonisolated enum GeometriaEndpoints {
    static let anchoModelo: CGFloat = 154
    static let anchoModeloMaximo: CGFloat = 420
    static let anchoEstado: CGFloat = 98
    static let anchoPuerto: CGFloat = 52
    static let anchoURL: CGFloat = 184
    static let anchoAcciones: CGFloat = 244

    static func anchoMinimo(espacio: CGFloat) -> CGFloat {
        GeometriaTablaBrida.anchoMinimo(
            [.flexible(minimo: anchoModelo), .fijo(anchoEstado), .fijo(anchoPuerto),
             .fijo(anchoURL), .fijo(anchoAcciones)],
            espacio: espacio
        )
    }
}

/// Estado de la pestaña, separado de la vista: la lectura y el seguimiento no
/// viven en el cuerpo de `View` y pueden cancelarse al salir.
@Observable
@MainActor
final class AlmacenServidores {
    private let cliente: BackendCliente
    private weak var app: AlmacenApp?
    private var lectura: FaseServidores = .inicial
    private var sembrados: [EndpointServidor]?
    /// Cambian cuando un modelo se turna con otro: no se guarda ninguna copia.
    var endpoints: [EndpointServidor] { sembrados ?? app?.estadoVigente?.endpointsVivos ?? [] }
    var fase: FaseServidores { lectura == .listo && endpoints.isEmpty ? .vacio : lectura }
    private(set) var errorTexto: String?
    private var marcado: String?
    /// El que se marcó mientras siga en marcha y, si no, el primero que haya: al turnarse los modelos, también él cambia.
    /// Sin ninguno en marcha se conserva el marcado, porque su registro aún se puede leer.
    var servidorSeleccionado: String? {
        let vivos = endpoints.map(\.servidorLogs)
        return marcado.flatMap { vivos.contains($0) ? $0 : nil } ?? vivos.first ?? marcado
    }
    private(set) var registros: [String: RespuestaLogsServidor] = [:]
    private(set) var lineasPorServidor: [String: [LineaRegistro]] = [:]
    private(set) var cargandoRegistro = false
    private(set) var errorRegistro: String?
    private var contadorLineas = 0

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    func cargar(con app: AlmacenApp) async {
        self.app = app
        guard lectura != .cargando else { return }
        // Captura: dos endpoints duplicados sin backend. Solo con --motores=servidores.
#if !BRIDA_SIN_CAPTURAS
        if let semilla = SemillaCapturaConfirmaciones.servidoresDuplicados() {
            sembrados = semilla
            lectura = .listo
            return
        }
#endif
        let primeraCarga = endpoints.isEmpty
        if primeraCarga { lectura = .cargando }
        do {
            _ = try await app.estadoDeAhora()
            errorTexto = nil
            lectura = .listo
        } catch {
            errorTexto = AlmacenServidores.texto(error)
            lectura = primeraCarga ? .error : .listo
        }
    }

    /// Una sola lectura de la cola; el bucle de seguimiento la llama con calma.
    /// El error se borra solo cuando una lectura llega: no parpadea cada 2 s.
    func cargarRegistro(lineas: Int = 80) async {
        guard let servidor = servidorSeleccionado else { return }
        cargandoRegistro = true
        defer { cargandoRegistro = false }
        do {
            let respuesta = try await cliente.logs(servidor: servidor, lineas: lineas)
            registros[servidor] = respuesta
            incorporar(respuesta.lineas, servidor: servidor)
            errorRegistro = nil
        } catch {
            errorRegistro = AlmacenServidores.texto(error)
        }
    }

    /// La cola crece: se buscan las líneas ya vistas y solo se añaden las nuevas.
    /// El id de las antiguas no cambia, así que la vista no reconstruye filas.
    private func incorporar(_ nuevas: [String], servidor: String) {
        var actuales = lineasPorServidor[servidor] ?? []
        var solape = min(actuales.count, nuevas.count)
        while solape > 0 {
            if Array(actuales.suffix(solape)).map(\.texto) == Array(nuevas.prefix(solape)) {
                break
            }
            solape -= 1
        }
        for texto in nuevas.dropFirst(solape) {
            contadorLineas += 1
            actuales.append(LineaRegistro(id: "\(contadorLineas)", texto: texto))
        }
        if actuales.count > 200 {
            actuales.removeFirst(actuales.count - 200)
        }
        lineasPorServidor[servidor] = actuales
    }

    func seleccionar(_ servidor: String) {
        guard servidorSeleccionado != servidor else { return }
        marcado = servidor
        errorRegistro = nil
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02d.t("g5.error-confirmacion")
            }
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02d.t("g5.error-tiempo")
            case .contratoInvalido: return TextosZona02d.t("g5.error-formato")
            default: return TextosZona02d.t("g5.error-lectura")
            }
        }
        return TextosZona02d.t("g5.error-lectura")
    }
}

/// Hace de una fila de endpoints una parada de foco que se selecciona con
/// Retorno, Espacio, clic o la acción accesible «Seleccionar…». El estado se
/// anuncia en VoiceOver con `isButton`/`isSelected`. La fila no decide nada:
/// toda pulsación entra por `AccionFilaEndpoint`, la misma vía que la prueba
/// recorre con el almacén real y sin ventana.
struct FilaSeleccionEndpointsBrida: ViewModifier {
    let seleccionado: Bool
    let etiqueta: String
    let seleccionar: () -> Void
    @FocusState private var enfocada: Bool

    func body(content: Content) -> some View {
        content
            .receptorFocoBrida($enfocada)
            .fondoDeFila(seleccionado)
            .anilloFocoBrida(enfocada)
            .contentShape(Rectangle())
            // Una sola entrada de teclado: cualquier tecla que llega a la fila
            // enfocada pasa por el modelo, que decide si la activa. Retorno y
            // Espacio activan; el resto sigue su curso con `.ignored`.
            .onKeyPress(phases: .down) { pulsacion in
                AccionFilaEndpoint.pulsar(pulsacion.key, seleccionar: seleccionar) == .manejada
                    ? .handled : .ignored
            }
            .onTapGesture { AccionFilaEndpoint.activar(seleccionar: seleccionar) }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(seleccionado ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: etiqueta) {
                AccionFilaEndpoint.activar(seleccionar: seleccionar)
            }
    }
}

/// Teclas que activan una fila de endpoint. Función pura para probarla sin UI.
nonisolated enum TeclaSeleccionEndpoint {
    static func selecciona(_ tecla: TeclaActivacion) -> Bool {
        tecla == .retorno || tecla == .espacio
    }
}

nonisolated enum TeclaActivacion: Sendable, Equatable {
    case retorno, espacio, otra
}

/// Vía única de activación de una fila de endpoints. El clic, la acción
/// accesible y cada tecla llegan aquí y ejecutan la misma selección: el
/// manejador de la fila solo la invoca, así que la prueba que la recorre con el
/// almacén real comprueba el encadenamiento completo tecla → selección.
@MainActor
enum AccionFilaEndpoint {
    /// Qué hizo la fila con la pulsación: la consumió o la dejó pasar.
    enum Resultado: Sendable, Equatable {
        case manejada, ignorada
    }

    /// Traduce la tecla real que llega a la fila enfocada.
    static func tecla(_ equivalente: KeyEquivalent) -> TeclaActivacion {
        switch equivalente {
        case .return: return .retorno
        case .space: return .espacio
        default: return .otra
        }
    }

    /// Pulsación sobre la fila enfocada: solo Retorno y Espacio la activan.
    static func pulsar(_ equivalente: KeyEquivalent, seleccionar: () -> Void) -> Resultado {
        pulsar(tecla(equivalente), seleccionar: seleccionar)
    }

    static func pulsar(_ tecla: TeclaActivacion, seleccionar: () -> Void) -> Resultado {
        guard TeclaSeleccionEndpoint.selecciona(tecla) else { return .ignorada }
        activar(seleccionar: seleccionar)
        return .manejada
    }

    /// Clic y acción accesible: la misma selección que ejecuta el teclado.
    static func activar(seleccionar: () -> Void) {
        seleccionar()
    }
}

struct PanelServidores: View {
    @State private var almacen = AlmacenServidores()
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    private func cargar() async { if let app { await almacen.cargar(con: app) } }

    @State private var consultaEndpoints = ""
    @State private var consultaRegistro = ""
    @State private var enVivo = true
    @State private var seguirCola = true
    @AppStorage("g5.servidores.filtros.plegada") private var plegadaEndpoints = false
    @AppStorage("g5.registros.filtros.plegada") private var plegadaRegistro = false

    private var endpointsFiltrados: [EndpointServidor] {
        FiltroRegistros.endpoints(almacen.endpoints, consulta: consultaEndpoints)
    }

    private var seleccion: EndpointServidor? {
        almacen.endpoints.first { $0.servidorLogs == almacen.servidorSeleccionado }
    }

    private var registro: RespuestaLogsServidor? {
        guard let servidor = almacen.servidorSeleccionado else { return nil }
        return almacen.registros[servidor]
    }

    private var lineasFiltradas: [LineaRegistro] {
        let servidor = almacen.servidorSeleccionado ?? ""
        return FiltroRegistros.lineas(almacen.lineasPorServidor[servidor] ?? [], consulta: consultaRegistro)
    }

    /// Un único punto de arrastre: lo usan la apertura, la primera respuesta,
    /// las líneas nuevas y el botón «Ir al final». Nunca arrastra si el usuario subió.
    private func irAlFinal(_ proxy: ScrollViewProxy) {
        guard SeguimientoCola.debeDesplazarse(
            seguir: seguirCola, hayLineas: !lineasFiltradas.isEmpty
        ), let ultima = lineasFiltradas.last else { return }
        proxy.scrollTo(ultima.id, anchor: .bottom)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            endpointsPanel
            registrosPanel
        }
        .task { await cargar() }
    }

    // MARK: Endpoints

    private var endpointsPanel: some View {
        PanelBrida(titulo: TextosZona02d.t("g5.endpoints-activos"),
                   detalle: TextosZona02d.t("g5.endpoints-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                BarraFiltrosBrida(
                    consulta: $consultaEndpoints,
                    indicacion: TextosZona02d.t("g5.filtrar-endpoints"),
                    seccion: "endpoints",
                    activos: [],
                    vista: .constant(.lista),
                    recuento: recuentoEndpoints,
                    plegada: $plegadaEndpoints,
                    mostrarVista: false,
                    mostrarMenuFiltros: false,
                    orden: { EmptyView() },
                    filtros: { EmptyView() })

                if let aviso = almacen.errorTexto, almacen.fase != .error {
                    HStack(spacing: Estilo.espacioMicro) {
                        Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Spacer(minLength: 0)
                        Button(TextosZona02d.t("comun.reintentar")) { Task { await cargar() } }
                            .buttonStyle(.bridaSecundario)
                    }
                }

                switch almacen.fase {
                case .inicial, .cargando:
                    EstadoCargando(seccion: TextosZona02d.t("g5.cargando-endpoints"), forma: .lineas)
                case .error:
                    EstadoSinDatos(titulo: TextosZona02d.t("g5.error-endpoints-titulo"),
                                   causa: almacen.errorTexto ?? TextosZona02d.t("g5.sin-causa"), esError: true) {
                        Task { await cargar() }
                    }
                case .vacio:
                    EstadoSinDatos(titulo: TextosZona02d.t("g5.sin-servidor"),
                                   causa: TextosZona02d.t("g5.sin-servidor-causa"),
                                   esError: false) {
                        Task { await cargar() }
                    }
                case .listo:
                    if endpointsFiltrados.isEmpty {
                        EstadoSinDatos(titulo: TextosZona02d.t("g5.sin-resultados"),
                                       causa: TextosZona02d.t("g5.sin-resultados-causa"),
                                       esError: false) { consultaEndpoints = "" }
                    } else {
                        TablaBrida(tabla: "g5-endpoints", columnas: columnas,
                                   datos: endpointsFiltrados) { servidor in fila(servidor) }
                        if let activo = endpointEjemplo {
                            ReglaBrida()
                            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                if endpointsFiltrados.count > 1 {
                                    HStack(spacing: Estilo.espacioControl) {
                                        EtiquetaBrida(TextosZona02d.t("g5.servidor-ejemplo"))
                                        MenuBrida(
                                            TextosZona02d.t("g5.servidor"),
                                            opciones: endpointsFiltrados.map {
                                                ($0.servidorLogs, TextosZona02d.t("g5.servidor-puerto", "\(nombreVisible($0))", "\($0.puerto)"))
                                            },
                                            seleccion: Binding(
                                                get: { activo.servidorLogs },
                                                set: { almacen.seleccionar($0) }
                                            ),
                                            ajustaAlAncho: true
                                        )
                                        Spacer(minLength: 0)
                                    }
                                }
                                BloqueEjemploApiLocal(
                                    baseUrl: activo.baseUrl,
                                    puerto: activo.puerto,
                                    modeloId: activo.idModelo,
                                    modeloVisible: nombreVisible(activo),
                                    etiquetaServidor: nombreVisible(activo),
                                    mostrarConfigOpenAI: false
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var endpointEjemplo: EndpointServidor? {
        if let seleccion, endpointsFiltrados.contains(where: { $0.id == seleccion.id }) {
            return seleccion
        }
        return endpointsFiltrados.first
    }

    private var recuentoEndpoints: String {
        guard [.listo, .vacio].contains(almacen.fase) else { return "" }
        return TextosZona02d.cantidad(endpointsFiltrados.count, uno: "g5.servidor-uno", varios: "g5.servidor-otros")
    }

    private nonisolated enum ColumnaEndpoint: Hashable, Sendable { case modelo, estado, puerto, url, acciones }

    private var columnas: [ColumnaTabla<ColumnaEndpoint>] {
        [ColumnaTabla(.modelo, TextosZona02d.t("comun.modelo"), ancho: .flexible(minimo: GeometriaEndpoints.anchoModelo,
                                                         maximo: GeometriaEndpoints.anchoModeloMaximo)),
         ColumnaTabla(.estado, TextosZona02d.t("harness.columna-estado"), ancho: .fijo(GeometriaEndpoints.anchoEstado)),
         ColumnaTabla(.puerto, TextosZona02d.t("harness.columna-puerto"), ancho: .fijo(GeometriaEndpoints.anchoPuerto),
                      alineacion: .fin),
         ColumnaTabla(.url, TextosZona02d.t("g5.url-base"), ancho: .fijo(GeometriaEndpoints.anchoURL)),
         ColumnaTabla(.acciones, TextosZona02d.t("comun.copiar"), ancho: .fijo(GeometriaEndpoints.anchoAcciones))]
    }

    private func fila(_ servidor: EndpointServidor) -> some View {
        let esSeleccionado = endpointEjemplo?.id == servidor.id
        return FilaTablaBrida<ColumnaEndpoint, AnyView>(tabla: "g5-endpoints", columnas: columnas) { columna in
            AnyView(celda(columna, de: servidor, esSeleccionado: esSeleccionado))
        }
        .modifier(FilaSeleccionEndpointsBrida(
            seleccionado: esSeleccionado,
            etiqueta: TextosZona02d.t("g5.seleccionar", "\(nombreVisible(servidor))"),
            seleccionar: { almacen.seleccionar(servidor.servidorLogs) }
        ))
    }

    /// Nombre visible del modelo de un endpoint. El id crudo queda en el tooltip y en lo que se copia.
    private func nombreVisible(_ servidor: EndpointServidor) -> String {
        NombreEndpoint.nombres(almacen.endpoints)[servidor.id] ?? NombreModelo.presentable(servidor.idModelo)
    }

    @ViewBuilder
    private func celda(_ columna: ColumnaTabla<ColumnaEndpoint>, de servidor: EndpointServidor,
                       esSeleccionado: Bool) -> some View {
        switch columna.clave {
        case .modelo:
            let motor = NombreModelo.motorPresentable(servidor.motor) ?? TextosZona02d.t("estudio.motor-local")
            Button { almacen.seleccionar(servidor.servidorLogs) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nombreVisible(servidor)).font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .tooltipBrida(servidor.idModelo)
                    Text(TextosZona02d.t("comun.formato-dos-partes", "\(motor)", "\(servidor.nombreOrigen)")).font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityLabel(TextosZona02d.t("g5.seleccionar-detalle", "\(nombreVisible(servidor))", "\(motor)", "\(servidor.nombreOrigen)"))
            .accessibilityAddTraits(esSeleccionado ? [.isSelected] : [])
        case .estado:
            InsigniaBrida(TextosZona02d.t("motores.ficha.en-marcha"), tono: .activo)
        case .puerto:
            Text("\(servidor.puerto)")
                .font(Estilo.mono(12))
                .monospacedDigit()
                .foregroundStyle(Estilo.texto)
                .lineLimit(1)
        case .url:
            Text(servidor.baseUrl)
                .font(Estilo.mono(12))
                .foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(1)
                .seleccionBrida()
                .tooltipBrida(servidor.baseUrl)
        case .acciones:
            HStack(spacing: Estilo.espacioMicro) {
                BotonCopiarCivitai(texto: servidor.baseUrl, etiqueta: TextosZona02d.t("g5.url-base-de", "\(nombreVisible(servidor))"),
                                   titulo: TextosZona02d.t("g5.url"))
                .tooltipBrida(TextosZona02d.t("g5.copiar-url-ayuda"))
                BotonCopiarCivitai(texto: servidor.ejemploCurl, etiqueta: TextosZona02d.t("g5.ejemplo-curl-de", "\(nombreVisible(servidor))"),
                                   titulo: "curl")
                .tooltipBrida(TextosZona02d.t("g5.copiar-curl-ayuda"))
                BotonCopiarCivitai(texto: servidor.configHarness,
                                   etiqueta: TextosZona02d.t("g5.config-cliente-de", "\(nombreVisible(servidor))"),
                                   titulo: TextosZona02d.t("g5.config"))
                .tooltipBrida(TextosZona02d.t("g5.copiar-config-ayuda"))
            }
        }
    }

    // MARK: Registros

    private var registrosPanel: some View {
        PanelBrida(titulo: TextosZona02d.t("g5.registros-vivo"),
                   detalle: TextosZona02d.t("g5.registros-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                controlesRegistro

                BarraFiltrosBrida(
                    consulta: $consultaRegistro,
                    indicacion: TextosZona02d.t("g5.buscar-registro"),
                    seccion: "registros",
                    activos: [],
                    vista: .constant(.lista),
                    recuento: TextosZona02d.cantidad(lineasFiltradas.count, uno: "g5.linea-uno", varios: "g5.linea-otros"),
                    plegada: $plegadaRegistro,
                    mostrarVista: false,
                    mostrarMenuFiltros: false,
                    orden: { EmptyView() },
                    filtros: { EmptyView() })

                contenidoRegistro
            }
        }
        .onChange(of: almacen.servidorSeleccionado) { _, _ in seguirCola = true }
        .task(id: almacen.servidorSeleccionado) {
            guard almacen.servidorSeleccionado != nil else { return }
            await almacen.cargarRegistro()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                guard enVivo else { continue }
                await almacen.cargarRegistro()
            }
        }
    }

    /// Los controles del registro usan `ViewThatFits` siguiendo el patrón. A ancho
    /// suficiente se ven en línea; a ancho estrecho «Actualizar», «Ir al final» y
    /// «Abrir en Finder» pasan a «Más» para no truncar el selector de servidor.
    private var controlesRegistro: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioControl) {
                selectorServidorRegistro
                botonEnVivoRegistro
                Button(TextosZona02d.t("comun.actualizar")) { Task { await almacen.cargarRegistro() } }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.servidorSeleccionado == nil)
                if !seguirCola {
                    Button(TextosZona02d.t("g5.ir-al-final")) { seguirCola = true }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("g5.volver-seguir-final"))
                }
                Button(TextosZona02d.t("motores.ficha.abrir-finder")) { abrirRegistroEnFinder() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(registro?.ruta.isEmpty ?? true)
                    .accessibilityLabel(TextosZona02d.t("g5.abrir-archivo-finder"))
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: Estilo.espacioControl) {
                selectorServidorRegistro
                botonEnVivoRegistro
                MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: accionesMasRegistro)
                    .accessibilityLabel(TextosZona02d.t("g5.mas-controles"))
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selectorServidorRegistro: some View {
        MenuBrida(TextosZona02d.t("g5.servidor"),
                  opciones: almacen.endpoints.map {
                      ($0.servidorLogs, TextosZona02d.t("comun.formato-dos-partes", "\(nombreVisible($0))", "\($0.nombreOrigen)"))
                  },
                  seleccion: Binding(
                      get: { almacen.servidorSeleccionado ?? "" },
                      set: { almacen.seleccionar($0) }),
                  ajustaAlAncho: true)
    }

    private var botonEnVivoRegistro: some View {
        Button(enVivo ? TextosZona02d.t("estudio.video.pausar") : TextosZona02d.t("motores.ficha.seguir-vivo")) { enVivo.toggle() }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(enVivo ? TextosZona02d.t("g5.pausar-seguimiento") : TextosZona02d.t("motores.ficha.seguir-registro"))
    }

    private var accionesMasRegistro: [AccionMenuBrida] {
        var acciones: [AccionMenuBrida] = [
            AccionMenuBrida(titulo: TextosZona02d.t("comun.actualizar"), habilitada: almacen.servidorSeleccionado != nil) {
                Task { await almacen.cargarRegistro() }
            },
        ]
        if !seguirCola {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("g5.ir-al-final")) { seguirCola = true })
        }
        acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("motores.ficha.abrir-finder"), habilitada: !(registro?.ruta.isEmpty ?? true)) {
            abrirRegistroEnFinder()
        })
        return acciones
    }

    private func abrirRegistroEnFinder() {
        guard let ruta = registro?.ruta, !ruta.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ruta)])
    }

    @ViewBuilder
    private var contenidoRegistro: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02d.t("g5.cargando-registros"), forma: .lineas)
        case .error:
            EstadoSinDatos(titulo: TextosZona02d.t("g5.error-servidores-titulo"),
                           causa: almacen.errorTexto ?? TextosZona02d.t("g5.sin-causa"), esError: true) {
                Task { await cargar() }
            }
        case .vacio:
            EstadoSinDatos(titulo: TextosZona02d.t("g5.sin-registros"),
                           causa: TextosZona02d.t("g5.sin-registros-causa"),
                           esError: false) { Task { await cargar() } }
        case .listo:
            if let error = almacen.errorRegistro {
                EstadoSinDatos(titulo: TextosZona02d.t("g5.error-registro-titulo"), causa: error, esError: true) {
                    Task { await almacen.cargarRegistro() }
                }
            } else if registro == nil {
                EstadoCargando(seccion: TextosZona02d.t("g5.cargando-registro-elegido"), forma: .lineas)
            } else if lineasFiltradas.isEmpty {
                EstadoSinDatos(titulo: registro?.estaVacia == true
                               ? TextosZona02d.t("g5.sin-lineas-servidor")
                               : TextosZona02d.t("g5.sin-lineas-filtro"),
                               causa: registro?.estaVacia == true
                               ? TextosZona02d.t("g5.sin-lineas-servidor-causa")
                               : TextosZona02d.t("g5.sin-lineas-filtro-causa"),
                               esError: false) { consultaRegistro = "" }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lineasFiltradas) { linea in
                                Text(linea.texto)
                                    .font(Estilo.mono(11))
                                    .foregroundStyle(Estilo.textoCuerpo)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(linea.id)
                            }
                        }
                    }
                    // El ancla va en el ScrollView: decide dónde queda el contenido
                    // en la primera composición, antes de que exista la primera línea.
                    .defaultScrollAnchor(.bottom)
                    .barrasEnMargenBrida()
                    .frame(minHeight: 120, maxHeight: 260)
                    .accessibilityIdentifier("g5-registro-lineas")
                    // La rueda y el trackpad de macOS no generan DragGesture: se
                    // observa la geometría del scroll, que sí cambia con ambos.
                    .onScrollGeometryChange(for: Bool.self) { geometria in
                        SeguimientoCola.enElFinal(
                            bordeVisible: geometria.visibleRect.maxY,
                            altoContenido: geometria.contentSize.height
                        )
                    } action: { _, enElFinal in
                        if seguirCola != enElFinal { seguirCola = enElFinal }
                    }
                    .onAppear {
                        irAlFinal(proxy)
                    }
                    .onChange(of: registro != nil) { _, llego in
                        guard llego else { return }
                        irAlFinal(proxy)
                    }
                    .onChange(of: lineasFiltradas.count) { _, _ in
                        irAlFinal(proxy)
                    }
                    .onChange(of: seguirCola) { _, activo in
                        guard activo else { return }
                        irAlFinal(proxy)
                    }
                }
                if let aviso = registro?.avisoLectura {
                    Text(aviso)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                if let copia = registro?.textoCopiable, !copia.isEmpty {
                    let nombreServidor = seleccion.map(nombreVisible) ?? TextosZona02d.t("g5.servidor-fallback")
                    BotonCopiarCivitai(texto: copia,
                                       etiqueta: TextosZona02d.t("g5.registro-redactado-de", nombreServidor))
                }
            }
        }
    }
}
