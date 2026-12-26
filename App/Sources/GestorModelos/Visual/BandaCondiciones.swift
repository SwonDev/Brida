//
//  BandaCondiciones.swift — una sola banda de condiciones globales
//
//  Cuatro condiciones afectan a toda la app: backend ausente, contrato
//  incompatible, disco principal desconectado y sin red. El orden de `CondicionGlobal`
//  es la prioridad: la primera activa manda la banda y las demás se citan en
//  una línea, así que nunca hay dos bandas a la vez. Las acciones afectadas se
//  deshabilitan con su motivo (`.deshabilitadaPorCondicion`).
//
//  Sin sondeo: el backend se deduce de los errores que ya guardan las
//  secciones; el volumen, de los avisos de montaje de NSWorkspace; la red, de
//  NWPathMonitor (por eventos). Nada de esto despierta la app en reposo.
//
//  Montaje en el armazón (ShellView.swift, justo debajo de la `ReglaBrida()` que sigue
//  a `BarraSuperiorBrida`):
//
//      BandaCondiciones()
//

import AppKit
import GestorModelosCore
import Network
import Observation
import SwiftUI

// MARK: - Modelo (puro)

/// Condición que afecta a toda la app. El orden de los casos es la prioridad.
enum CondicionGlobal: String, CaseIterable, Sendable, Equatable {
    case backendAusente
    case contratoIncompatible
    /// Hay estado en la cuenta y en la biblioteca sin declarar cuál vale (`RaizEstadoBrida.errorDelProceso`).
    case estadoPartido
    case almacenamientoDesmontado
    case sinRed
    case temperatura
    case presionMemoria

    var titulo: String {
        switch self {
        case .backendAusente: TextosZona02d.t("banda.el-servicio-local-no-responde")
        case .contratoIncompatible: TextosZona02d.t("banda.version-del-servicio-local-incompatible")
        case .estadoPartido: TextosZona02d.t("banda.brida-no-sabe-que-carpeta-de")
        case .almacenamientoDesmontado: TextosZona02d.t("banda.disco-principal-desconectado-solo-lectura")
        case .sinRed: TextosZona02d.t("banda.sin-conexion-a-internet")
        case .temperatura: TextosZona02d.t("banda.equipo-caliente")
        case .presionMemoria: TextosZona02d.t("banda.memoria-bajo-presion")
        }
    }

    /// Causa y consecuencia en una frase que se entiende sin conocer el sistema.
    var causa: String {
        switch self {
        case .backendAusente:
            TextosZona02d.t("banda.brida-no-encuentra-o-no-puede")
        case .contratoIncompatible:
            TextosZona02d.t("banda.el-servicio-local-responde-con-una")
        case .estadoPartido:
            TextosZona02d.t("banda.hay-datos-de-brida-en-tu", "\(NombreAlmacenamiento.actual.en)")
        case .almacenamientoDesmontado:
            TextosZona02d.t("banda.disco-causa")
        case .sinRed:
            TextosZona02d.t("banda.no-se-puede-buscar-en-hugging")
        case .temperatura:
            TextosZona02d.t("banda.temperatura-seria-o-critica-pausa-el")
        case .presionMemoria:
            TextosZona02d.t("banda.la-memoria-esta-bajo-presion-critica")
        }
    }

    /// Frase corta que acompaña a un control deshabilitado.
    var motivoBloqueo: String {
        switch self {
        case .backendAusente: TextosZona02d.t("banda.el-servicio-local-no-responde-2")
        case .contratoIncompatible: TextosZona02d.t("banda.el-servicio-local-no-es-compatible")
        case .estadoPartido: TextosZona02d.t("banda.brida-no-sabe-que-carpeta-de-2")
        case .almacenamientoDesmontado: TextosZona02d.t("banda.el-disco-principal-esta-desconectado")
        case .sinRed: TextosZona02d.t("banda.no-hay-conexion-a-internet")
        case .temperatura: TextosZona02d.t("banda.el-equipo-esta-caliente-conviene-pausar")
        case .presionMemoria: TextosZona02d.t("banda.la-memoria-esta-bajo-presion-critica-2")
        }
    }

    var rotuloAccion: String {
        switch self {
        case .backendAusente, .contratoIncompatible: TextosZona02d.t("banda.volver-a-comprobar")
        case .estadoPartido: TextosZona02d.t("banda.entendido")
        case .almacenamientoDesmontado: TextosZona02d.t("banda.comprobar-el-disco")
        case .sinRed: TextosZona02d.t("banda.volver-a-comprobar")
        case .temperatura, .presionMemoria: TextosZona02d.t("banda.entendido")
        }
    }

    var icono: IconoBrida {
        switch self {
        case .backendAusente, .contratoIncompatible, .estadoPartido: .error
        case .almacenamientoDesmontado: .bloqueado
        case .sinRed: .aviso
        case .temperatura: .aviso
        case .presionMemoria: .aviso
        }
    }

    /// Error si Brida no puede trabajar; aviso si solo se pierde una parte.
    var esError: Bool { self == .backendAusente || self == .contratoIncompatible || self == .estadoPartido }

    func afecta(a accion: AccionAfectable) -> Bool {
        switch self {
        case .backendAusente, .contratoIncompatible, .estadoPartido:
            // Sin raíz de estado no se lee ni se escribe nada: como un backend ausente, afecta a todo.
            true
        case .almacenamientoDesmontado:
            accion == .descargar || accion == .instalarMotor
        case .sinRed:
            accion != .actuarSobreModelos
        case .temperatura, .presionMemoria:
            // Solo avisan; nunca deshabilitan acciones ni accionan la guardia.
            false
        }
    }

    /// Clasifica el texto técnico que guarda una sección al fallar. `nil` si el
    /// fallo no es una condición global (un error de una sola sección). Con el almacén en este Mac no hay disco que
    /// se desconecte: si falta su carpeta, lo cuenta la sección.
    static func desde(detalle: String?, almacenamiento: NombreAlmacenamiento) -> CondicionGlobal? {
        guard let detalle else { return nil }
        if detalle.contains("procesoNoDisponible") { return .backendAusente }
        if detalle.contains("version_contrato") || detalle.contains("contratoInvalido") {
            return .contratoIncompatible
        }
        if detalle.contains("no_montado"), !almacenamiento.estaEnEsteMac { return .almacenamientoDesmontado }
        return nil
    }
}

/// Acciones de la app que una condición global puede deshabilitar.
enum AccionAfectable: String, CaseIterable, Sendable, Equatable {
    /// Cargar, descargar de memoria o cambiar el motor de un modelo.
    case actuarSobreModelos
    /// Planificar o confirmar una descarga de pesos (necesita el disco y la red).
    case descargar
    case instalarMotor
    /// Buscar en Hugging Face o Civitai.
    case buscarEnLinea
    case refrescarRecomendaciones
}

/// Resultado de evaluar las condiciones: como mucho una banda.
struct EstadoCondiciones: Equatable, Sendable {
    let activas: Set<CondicionGlobal>

    /// La única banda visible: la de mayor prioridad.
    var banda: CondicionGlobal? { CondicionGlobal.allCases.first(where: activas.contains) }

    /// Las demás condiciones activas, que la banda solo cita.
    var otras: [CondicionGlobal] { CondicionGlobal.allCases.filter { activas.contains($0) && $0 != banda } }

    /// Motivo de la primera condición activa que afecta a la acción.
    func motivoBloqueo(para accion: AccionAfectable) -> String? {
        CondicionGlobal.allCases.first { activas.contains($0) && $0.afecta(a: accion) }?.motivoBloqueo
    }
}

// MARK: - Observación (por eventos)

/// Señales propias de la app: red y volumen. Las del backend vienen de las
/// secciones (`AlmacenApp.estadoCondiciones`).
@Observable
@MainActor
final class CondicionesGlobales {
    var redDisponible = true
    var volumenMontado = true
    /// La comprobación del volumen corre fuera del hilo principal; mientras dura no se declara nada.
    private(set) var comprobandoVolumen = false
    /// Térmica y presión por eventos, nunca por sondeo.
    var salud: LecturaSalud
    /// Capturas: `--condicion=…` fija una única condición y desactiva las reales.
    let forzada: CondicionGlobal?
    /// Capturas: `--termica=seria|critica|moderada` fija la lectura térmica.
    let termicaForzada: EstadoTermico?

    @ObservationIgnored private let comprobarVolumen: @Sendable () -> Bool
    @ObservationIgnored private let plazoVolumen: TimeInterval
    @ObservationIgnored private var monitorRed: NWPathMonitor?
    @ObservationIgnored private var monitorPresion: DispatchSourceMemoryPressure?
    @ObservationIgnored private var avisosMontaje: [any NSObjectProtocol] = []
    @ObservationIgnored private var avisosConfig: [any NSObjectProtocol] = []
    @ObservationIgnored private var avisosTermica: [any NSObjectProtocol] = []

    /// `true` si el disco principal elegido está montado con su UUID. Sin disco principal elegido no hay nada
    /// que avisar: la banda no aparece y Brida usa la carpeta de siempre.
    ///
    /// Un montaje de red cuya sonda no está permitida (producción antes de usarlo, o una copia de prueba) queda
    /// «sin comprobar»: no se anuncia como desconectado, porque no se ha tocado el host. El aviso de solo lectura
    /// se reserva a un disco que de verdad no responde.
    nonisolated static func volumenEstaMontado() -> Bool {
        volumenEstaMontado(configuracionURL: AlmacenamientoConfig.urlConfiguracion,
                           detector: DetectorVolumenesSistema())
    }

    /// Igual, con el archivo de configuración y el detector inyectados (las pruebas).
    nonisolated static func volumenEstaMontado(configuracionURL: URL, detector: any DetectorVolumenes,
                                               dispositivoSistema: dev_t? = nil) -> Bool {
        guard let troncal = ConfiguracionAlmacenamiento.cargar(de: configuracionURL).troncal else { return true }
        switch VerificacionMontaje.comprobar(ruta: troncal.ruta, uuidEsperado: troncal.uuid,
                                             detector: detector, dispositivoSistema: dispositivoSistema) {
        case .montado, .sinComprobar: return true
        case .noMontado, .otroVolumen: return false
        }
    }

    init(
        forzada: CondicionGlobal? = ArgumentosEstados.condicionForzada,
        comprobarVolumen: @escaping @Sendable () -> Bool = { CondicionesGlobales.volumenEstaMontado() },
        plazoVolumen: TimeInterval = 5
    ) {
        let simulada = ArgumentosCaptura.valor("termica").map { EstadoTermico(texto: $0) }
        self.termicaForzada = simulada
        self.forzada = forzada
        self.comprobarVolumen = comprobarVolumen
        self.plazoVolumen = plazoVolumen
        // El init no toca el volumen. La primera comprobación la lanza `comenzarObservacion`.
        salud = LecturaSalud(termica: termicaForzada ?? EstadoTermico(ProcessInfo.processInfo.thermalState),
                             presion: .normal)
    }

    /// Condiciones activas: las propias, más las que deduce el almacén del backend.
    /// `estadoPartido`: la raíz del estado no se pudo decidir.
    func estado(backend: Set<CondicionGlobal>, estadoPartido: Bool = RaizEstadoBrida.errorDelProceso != nil)
        -> EstadoCondiciones {
        if let forzada { return EstadoCondiciones(activas: [forzada]) }
        var activas = backend
        if estadoPartido { activas.insert(.estadoPartido) }
        if !volumenMontado { activas.insert(.almacenamientoDesmontado) }
        if !redDisponible { activas.insert(.sinRed) }
        let termica = termicaForzada ?? salud.termica
        if termica.sugierePausarBenchmark { activas.insert(.temperatura) }
        if salud.presion == .critica { activas.insert(.presionMemoria) }
        return EstadoCondiciones(activas: activas)
    }

    /// Vuelve a mirar el montaje (botón de la banda y vuelta a la ventana) sin bloquear: la comprobación
    /// corre fuera del hilo principal y, si ya hay una en curso, no se lanza otra.
    func releerVolumen() {
        guard !comprobandoVolumen else { return }
        comprobandoVolumen = true
        Task { await comprobarAhora() }
    }

    /// Comprueba el volumen fuera del hilo principal, con plazo. Un plazo agotado no prueba que esté
    /// conectado: cuenta como no verificado y la banda pasa a solo lectura.
    func comprobarAhora() async {
        comprobandoVolumen = true
        let comprobar = comprobarVolumen
        let resultado = await conPlazo(plazoVolumen) { comprobar() }
        volumenMontado = resultado ?? false
        comprobandoVolumen = false
    }

    /// Eventos de térmica y presión: sin sondeo y sin tocar ninguna acción.
    func releerSalud() {
        guard termicaForzada == nil else { return }
        salud = LecturaSalud(termica: EstadoTermico(ProcessInfo.processInfo.thermalState),
                             presion: salud.presion)
    }

    /// El nivel que da el servicio con cada lectura de estado: un aviso de macOS que no llegó no deja uno viejo puesto.
    func actualizarPresion(nivel: Int?) {
        guard let leida = nivel.flatMap(PresionMemoria.init(nivel:)), leida != salud.presion else { return }
        salud = LecturaSalud(termica: salud.termica, presion: leida)
    }

    func actualizarPresion(_ eventos: DispatchSource.MemoryPressureEvent) {
        salud = LecturaSalud(termica: salud.termica, presion: PresionMemoria(eventos))
    }

    /// Empieza a escuchar los cambios de red y de montaje. Idempotente y
    /// ligado a la vida de la banda; no hay temporizador.
    func comenzarObservacion() {
        guard monitorRed == nil, forzada == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] camino in
            let disponible = camino.status == .satisfied
            Task { @MainActor in self?.redDisponible = disponible }
        }
        monitor.start(queue: DispatchQueue(label: "brida.red", qos: .utility))
        monitorRed = monitor

        let centro = NSWorkspace.shared.notificationCenter
        for nombre in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            avisosMontaje.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.releerVolumen() }
            })
        }
        releerVolumen()
        // El disco principal puede cambiar en Ajustes sin que se monte ni se desmonte nada.
        avisosConfig.append(NotificationCenter.default.addObserver(
            forName: .almacenamientoConfigActualizada, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.releerVolumen() }
        })
        guard termicaForzada == nil else { return }
        avisosTermica.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.releerSalud() }
        })
        let presion = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .main)
        presion.setEventHandler { [weak self] in
            guard let self else { return }
            // Lo que ha pasado está en `data`; `mask` es lo que se escucha y siempre lleva dentro la crítica.
            let eventos = presion.data
            Task { @MainActor in self.actualizarPresion(eventos) }
        }
        presion.resume()
        monitorPresion = presion
        releerSalud()
    }

    func detenerObservacion() {
        monitorRed?.cancel()
        monitorRed = nil
        monitorPresion?.cancel()
        monitorPresion = nil
        for aviso in avisosMontaje { NSWorkspace.shared.notificationCenter.removeObserver(aviso) }
        avisosMontaje = []
        for aviso in avisosConfig { NotificationCenter.default.removeObserver(aviso) }
        avisosConfig = []
        for aviso in avisosTermica { NotificationCenter.default.removeObserver(aviso) }
        avisosTermica = []
    }

}

/// Argumentos de captura de este módulo: forzar condiciones y estados sin
/// tocar el sistema ni los datos reales.
///   --condicion=backend|contrato|partido|almacenamiento|red
///   --estado=cargando|vacio|error
enum ArgumentosEstados {
    enum EstadoForzado: String, Sendable { case cargando, vacio, error }

    static var condicionForzada: CondicionGlobal? {
        switch ArgumentosCaptura.valor("condicion")?.lowercased() {
        case "backend": .backendAusente
        case "contrato": .contratoIncompatible
        case "partido": .estadoPartido
        case "almacenamiento": .almacenamientoDesmontado
        case "red": .sinRed
        default: nil
        }
    }

    static var estadoForzado: EstadoForzado? {
        ArgumentosCaptura.valor("estado").flatMap { EstadoForzado(rawValue: $0.lowercased()) }
    }

    /// Fase pedida para una sección concreta (solo con `--seccion=<id>` igual).
    static func fase(_ real: FaseSeccion, seccion: String) -> FaseSeccion {
        guard ArgumentosCaptura.valor("seccion") == seccion, let forzado = estadoForzado else { return real }
        switch forzado {
        case .cargando: return .cargando
        case .vacio: return .vacio
        case .error: return .error(TextosZona02d.t("banda.no-se-pudo-leer-el-estado"))
        }
    }
}

// MARK: - Banda

struct BandaCondiciones: View {
    @State private var acciones = AccionesEnVuelo()
    @Environment(AlmacenApp.self) private var almacen
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    var body: some View {
        let estado = almacen.estadoCondiciones
        VStack(spacing: 0) {
            // La bandera de captura (`--sin-condiciones`) deja de dibujar la banda
            // global para que la foto no se contamine con el estado de la máquina.
            if !ArgumentosCaptura.sinCondiciones, let condicion = estado.banda {
                contenido(condicion, otras: estado.otras)
            }
        }
        .animation(MovimientoBrida.fundido(.estandar, reducir: reducirMovimiento), value: estado.banda)
        .task { almacen.condiciones.comenzarObservacion() }
        .onChange(of: estado.banda) { _, nueva in
            guard let nueva else { return }
            AccessibilityNotification.Announcement(TextosZona02d.t("banda.texto", "\(nueva.titulo)", "\(nueva.causa)")).post()
        }
    }

    private func contenido(_ condicion: CondicionGlobal, otras: [CondicionGlobal]) -> some View {
        let tono = condicion.esError ? Estilo.estadoError : Estilo.estadoTrabajando
        return HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            IconoPixel(condicion.icono)
                .foregroundStyle(tono)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(condicion.titulo)
                    .font(Estilo.mono(13)).foregroundStyle(tono)
                Text(condicion.causa)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if !otras.isEmpty {
                    Text(TextosZona02d.t("banda.tambien", "\(otras.map { $0.titulo.lowercasedPrimera }.joined(separator: " · "))"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(condicion.rotuloAccion) { recomprobar() }
                .buttonStyle(.bridaSecundario)
                .disabled(acciones.enVuelo("recomprobar"))
                .tooltipBrida(TextosZona02d.t("banda.vuelve-a-mirar-el-estado-no"))
        }
        .bandaDeVentana()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("banda.condicion-global", "\(condicion.titulo)"))
    }

    private func recomprobar() {
        almacen.condiciones.releerVolumen()
        Task { await acciones.unaVez("recomprobar") { await almacen.refrescarTodo() } }
    }
}

private extension String {
    /// «Sin conexión…» → «sin conexión…» para citarlo a media frase.
    var lowercasedPrimera: String { prefix(1).lowercased() + dropFirst() }
}

// MARK: - Acciones deshabilitadas con su motivo

extension View {
    /// Deshabilita el control si una condición global lo afecta y explica por
    /// qué en su ayuda y en VoiceOver. `ayuda` es la que el control lleva
    /// cuando no está bloqueado; con bloqueo manda el motivo.
    func deshabilitadaPorCondicion(_ accion: AccionAfectable, ayuda: String? = nil) -> some View {
        modifier(DeshabilitadaPorCondicion(accion: accion, ayuda: ayuda))
    }
}

private struct DeshabilitadaPorCondicion: ViewModifier {
    let accion: AccionAfectable
    var ayuda: String?
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    func body(content: Content) -> some View {
        let motivo = almacen?.motivoBloqueo(para: accion)
        content
            .disabled(motivo != nil)
            .tooltipBrida(motivo ?? ayuda)
            .accessibilityHint(motivo ?? "")
            .overlay(alignment: .bottomLeading) {
                // Solo capturas: `--tooltip-forzado=<acción>` dibuja el motivo como lo
                // haría el tooltip al pasar el puntero (que en una captura no puede estar).
                if let motivo, ArgumentosCaptura.valor("tooltip-forzado") == accion.rawValue {
                    VistaTooltipBrida(texto: motivo).offset(y: 30).allowsHitTesting(false)
                }
            }
    }
}
