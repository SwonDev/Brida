//
//  MotorBrida.swift — el terminal que lleva Brida, detrás de los protocolos de Trabajar
//
//  Cada conversación es una sesión con su mismo identificador: un proceso aparte que sigue vivo sin la app. El motor que
//  dibuja se carga al enseñar la primera; saber cuáles viven o acabar con una no lo necesita.
//

import AppKit
import GestorModelosCore
import MotorTerminal
import os

/// El módulo se llama como el protocolo de Trabajar, así que su `EstadoPrograma` se nombra por quien lo recibe.
typealias EstadoDelMotor = SesionTerminal.Estado
typealias HalladosTerminal = VistaTerminal.Hallados

@MainActor
final class MotorBrida: MotorTerminal {
    let sobreviveAlSalir = true
    /// Líneas que se pueden volver a leer hacia arriba.
    private static let historial = 100_000
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "terminal")

    private let piezas: PiezasTerminal
    private let carpeta: URL

    init(piezas: PiezasTerminal, carpeta: URL = SesionesTerminal.carpeta) {
        self.piezas = piezas
        self.carpeta = carpeta
    }

    private func sesion(_ id: UUID) -> SesionTerminal { SesionTerminal(nombre: id.uuidString.lowercased(), en: carpeta) }

    func vivas() async throws -> [SesionViva] {
        try await SesionTerminal.vivas(en: carpeta, con: piezas.ayudante).compactMap { viva in
            UUID(uuidString: viva.sesion.nombre).map { id in
                SesionViva(id: id, carpeta: viva.carpeta, estado: viva.estado.map { SenalPrograma($0) })
            }
        }
    }

    func enganchar(_ id: UUID) async throws -> any SuperficieTerminal {
        try TerminalBrida(sesion(id), piezas: piezas, historial: Self.historial)
    }

    func abrir(_ orden: OrdenTerminal) async throws -> any SuperficieTerminal {
        let sesion = sesion(orden.sesion)
        let nueva: Bool
        do {
            nueva = try await sesion.arrancar(
                SesionTerminal.Programa(orden: [orden.ejecutable.path] + orden.argumentos, carpeta: orden.carpeta, entorno: orden.entorno,
                                        nativo: orden.nativo),
                historial: Self.historial, aspecto: .brida(NSApplication.shared.effectiveAppearance), con: piezas.ayudante)
        } catch {
            throw Self.explicado(error)
        }
        guard nueva else { throw ProgramaSigueVivo() }
        do {
            return try TerminalBrida(sesion, piezas: piezas, historial: Self.historial)
        } catch {
            // Sin pantalla nadie lo vería trabajar. Si tampoco se puede acabar con él, eso es lo que hay que decir.
            let motivo = error
            try await Self.acabar(sesion, con: piezas.ayudante)
            throw motivo
        }
    }

    func terminar(_ id: UUID, aLaFuerza: Bool) async throws { try await Self.acabar(sesion(id), con: piezas.ayudante, aLaFuerza: aLaFuerza) }

    fileprivate static func acabar(_ sesion: SesionTerminal, con ayudante: URL, aLaFuerza: Bool = false) async throws {
        do {
            try await sesion.terminar(con: ayudante, aLaFuerza: aLaFuerza)
        } catch {
            registro.error("No se acaba: \(String(describing: error), privacy: .public)")
            throw ProgramaSigueVivo()
        }
    }

    /// Con las palabras de Brida. Lo que dice macOS cuando un programa no arranca vale para el registro, no para la persona.
    fileprivate static func explicado(_ error: any Error) -> AperturaPrograma.Fallo {
        registro.error("No se abre: \(String(describing: error), privacy: .public)")
        if case SesionTerminal.Fallo.noArranca = error { return .sinPreparar(TextosZona02c.t("trabajar.fallo.sin-arrancar")) }
        return .sinPreparar(TextosTerminal.fallo(error))
    }
}

/// Un programa abierto en el terminal de Brida.
@MainActor
final class TerminalBrida: SuperficieTerminal, TerminalDelegado {
    var vista: NSView { terminal }
    let eventos: AsyncStream<EventoTerminal>
    private let contar: AsyncStream<EventoTerminal>.Continuation
    private let terminal: VistaTerminal
    private let sesion: SesionTerminal
    private let ayudante: URL

    init(_ sesion: SesionTerminal, piezas: PiezasTerminal, historial: Int) throws {
        self.sesion = sesion
        ayudante = piezas.ayudante
        (eventos, contar) = AsyncStream.makeStream()
        do {
            terminal = try VistaTerminal(
                sesion: sesion, piezas: piezas, historial: historial, idioma: IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva),
                textos: .deBrida, aspecto: AspectoMotor.brida,
                marco: NSRect(x: 0, y: 0, width: 800, height: 500), escala: NSScreen.main?.backingScaleFactor ?? 2, letra: Estilo.escalaLetra)
        } catch {
            throw MotorBrida.explicado(error)
        }
        terminal.delegado = self
    }

    func vestir() { terminal.letra = Estilo.escalaLetra }
    func buscar(_ texto: String, paso: Int) -> HalladosTerminal { terminal.buscar(texto, paso: paso) }

    func enfocar() { terminal.window?.makeFirstResponder(terminal) }

    /// Esc, como si la pulsara la persona: es con lo que OMP deja lo que está haciendo.
    func interrumpir() {
        for tipo in [NSEvent.EventType.keyDown, .keyUp] {
            guard let tecla = NSEvent.keyEvent(
                with: tipo, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: terminal.window?.windowNumber ?? 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53) else { return }
            if tipo == .keyDown { terminal.keyDown(with: tecla) } else { terminal.keyUp(with: tecla) }
        }
    }

    func cerrar() async throws {
        defer { soltar() }
        do {
            try await MotorBrida.acabar(sesion, con: ayudante)
        } catch {
            // Si solo tardaba, al volver en sí se encuentra la petición. No se sabrá: quien cierra lo da por vivo.
            terminal.terminarPrograma()
            throw error
        }
    }

    private func soltar() {
        terminal.cerrar()
        contar.finish()
    }

    // MARK: Lo que cuenta

    func terminal(_: VistaTerminal, titulo _: String) {}
    func terminalLista(_: VistaTerminal) {}

    func terminal(_: VistaTerminal, estado: EstadoDelMotor?, novedad: Bool) {
        guard let estado else { return _ = contar.yield(.sinEstado) }
        contar.yield(.estado(programa: AperturaPrograma.principal, situacion: SenalPrograma(estado), frase: estado.frase, novedad: novedad))
    }

    func terminal(_: VistaTerminal, terminoCon codigo: Int32) { contar.yield(.cerrado(codigo)) }

    func terminalCortada(_: VistaTerminal, por motivo: CorteTerminal) {
        contar.yield(.cortado(TextosTerminal.corte(motivo), paraSiempre: motivo == .otraVersion))
        soltar()
    }

    func terminal(_: VistaTerminal, programaQuiereCopiar texto: String) { contar.yield(.quiereCopiar(texto)) }

    /// Un archivo se enseña en el Finder, sin abrirlo: el enlace lo ha escrito un programa. Lo demás no se sigue.
    func terminal(_: VistaTerminal, noAbre destino: String) {
        guard let url = URL(string: destino), url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return NSSound.beep() }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

private extension SenalPrograma {
    init(_ estado: EstadoDelMotor) {
        self = switch estado.fase {
        case .quieto: .libre
        case .trabajando: .trabajando
        case .terminado: .terminado
        case .fallo: .error
        case .espera(.permiso): .esperaPermiso
        case .espera(.cuenta): .esperaCuenta
        case .espera(.pregunta), .espera(nil): .esperaPregunta
        }
    }
}

extension AlmacenTrabajar {
    /// Por donde se conectan las sesiones. Vive lo que la app.
    private static var herramientas: HerramientasTrabajar?

    /// El de la app. Nil si esta copia de Brida no lleva el terminal: entonces no hay sección ni ninguna de sus entradas.
    static let compartido: AlmacenTrabajar? = PiezasTerminal.deEstaApp.map { piezas in
        var preparador = PreparadorOmp(cliente: BackendCliente())
        herramientas = CatalogoHarnessChat.carpetaPaqueteMCP().flatMap { paquete in
            HerramientasTrabajar(
                programa: URL(filePath: paquete).appending(path: "brida_mcp/herramientas_omp.js"), carpeta: SesionesTerminal.carpeta,
                confirmador: { ConfirmadorAccionAsistente.deEsteMac() })
        }
        preparador.herramientas = herramientas?.enlace
        let almacen = AlmacenTrabajar(
            motor: MotorBrida(piezas: piezas), defaults: .standard,
            preparar: { [preparador] in try await preparador.orden($0, $1) })
        herramientas?.preguntar = { [weak almacen] sesion, confirmacion, confirmador in
            await almacen?.pedirPermiso(a: sesion, confirmacion) { _ = try await confirmador.decidir(confirmacion, aprobada: $0) } ?? .imposible
        }
        // Desde el principio: sin quien lleve las tareas, la sesión de una parecería una cualquiera.
        almacen.tareas = AlmacenTareas(trabajar: almacen)
        almacen.enPrimerPlano = { NSApp.isActive }
        let agentes = AgentesCliente()
        almacen.leerSenales = { try await agentes.senales($0).sesiones }
        almacen.avisar = { aviso in Task { await NotificacionesBrida.compartidas.avisar(aviso) } }
        return almacen
    }
}
