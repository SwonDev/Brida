//
//  DeshacerBrida.swift — deshacer/rehacer universal
//
//  Pila tipada de acciones no destructivas. Cada entrada guarda el estado
//  anterior y el posterior como valores concretos y comprueba que el estado
//  actual es el esperado antes de revertirlo o reaplicarlo: si algo cambió
//  después sin registrarse, no se pisa y se avisa.
//
//  Las acciones irreversibles (borrar del disco, vaciar una papelera) no se
//  registran: pasan por la papelera del sistema y quedan fuera de la pila.
//
//  Un diálogo modal abierto bloquea la pila: ⌘Z no actúa detrás de una hoja.
//  Con el foco en un campo de texto, ⌘Z deshace la escritura de ese campo.
//

import AppKit
import Foundation
import Observation
import SwiftUI

/// Familias de acción que entran en la pila. El nombre que ve la persona sale
/// de `titulo` (por ejemplo «mover modelo»); el tipo sirve para agrupar,
/// filtrar y verificar por acción en las pruebas.
public enum TipoAccionDeshacer: String, Sendable, CaseIterable {
    case mover
    case renombrar
    case favoritos
    case loras
    case perfiles
    case ajustes
    case recetas
    case colecciones
    case comentarios
    case tareas
}

/// Una entrada de la pila. Cada paso devuelve si de verdad se aplicó: solo
/// entonces la acción cambia de pila.
@MainActor
struct EntradaDeshacer {
    let id: UUID
    let titulo: String
    let tipo: TipoAccionDeshacer
    let deshacer: @MainActor () async -> Bool
    let rehacer: @MainActor () async -> Bool

    var nombreDeshacer: String { TextosZona02a.t("zona02a.deshacerbridaswift.003", String(describing: (titulo))) }
    var nombreRehacer: String { TextosZona02a.t("zona02a.deshacerbridaswift.004", String(describing: (titulo))) }
}

/// Historial de una vista abierta que edita algo que aún no se ha guardado.
@MainActor
struct DeshacerLocal {
    let id: UUID
    let puedeDeshacer: Bool
    let puedeRehacer: Bool
    let deshacer: @MainActor () -> Void
    let rehacer: @MainActor () -> Void
}

/// Pila de deshacer/rehacer. Es la única fuente de verdad del menú Edición:
/// el menú lee `tituloDeshacer`/`tituloRehacer` y `puedeDeshacer`/`puedeRehacer`.
@Observable
@MainActor
public final class PilaDeshacer {
    /// Instancia compartida de la app. Las pruebas crean la suya con `init`.
    public static let compartida = PilaDeshacer()

    /// Máximo de acciones conservadas. Al superarlo cae la más antigua.
    public let limite: Int

    private var pilaDeshacer: [EntradaDeshacer] = []
    private var pilaRehacer: [EntradaDeshacer] = []
    /// Recuento de hojas abiertas: varias hojas pueden estar presentes a la vez.
    private var bloqueosDialogo = 0
    /// Un paso en curso (p. ej. mover en el disco): no se acepta otro encima.
    private var ocupada = false
    /// Motivo del último paso rechazado, para mostrarlo a la persona.
    public private(set) var avisoRechazo: String?

    public init(limite: Int = 50) {
        self.limite = max(1, limite)
    }

    // MARK: Historial de la vista que edita

    /// Historial propio de lo que se está editando (la máscara del Estudio). Va antes que la pila común.
    private(set) var local: DeshacerLocal?

    func publicarLocal(_ nuevo: DeshacerLocal) { local = nuevo }

    /// Solo lo retira quien lo puso: al cambiar de vista, la nueva puede publicarlo antes de que la vieja se vaya.
    func retirarLocal(_ id: UUID) { if local?.id == id { local = nil } }

    /// Ejecuta el paso en la vista que edita. `false` si no hay ninguna o no tiene nada que hacer.
    func ejecutarLocal(_ undo: Bool) -> Bool {
        guard bloqueosDialogo == 0, let local, undo ? local.puedeDeshacer : local.puedeRehacer else { return false }
        if undo { local.deshacer() } else { local.rehacer() }
        return true
    }

    // MARK: Estado observado por el menú

    public var puedeDeshacer: Bool { bloqueosDialogo == 0 && !ocupada && !pilaDeshacer.isEmpty }
    public var puedeRehacer: Bool { bloqueosDialogo == 0 && !ocupada && !pilaRehacer.isEmpty }
    public var tituloDeshacer: String? { pilaDeshacer.last?.nombreDeshacer }
    public var tituloRehacer: String? { pilaRehacer.last?.nombreRehacer }
    /// Familia de la última acción, para pruebas y para el menú por acción.
    public var tipoDeshacer: TipoAccionDeshacer? { pilaDeshacer.last?.tipo }
    public var tipoRehacer: TipoAccionDeshacer? { pilaRehacer.last?.tipo }
    public var conteoDeshacer: Int { pilaDeshacer.count }
    public var conteoRehacer: Int { pilaRehacer.count }
    public var hayDialogoAbierto: Bool { bloqueosDialogo > 0 }

    /// Nombres de la pila, de la más antigua a la más reciente. Solo diagnóstico.
    public var historial: [String] { pilaDeshacer.map(\.titulo) }

    // MARK: Registro

    /// Registra una acción ya aplicada con restauración síncrona. `actual` lee el
    /// estado vigente: deshacer solo repone `antes` si el estado sigue en `despues`.
    @discardableResult
    public func registrar<T: Equatable>(
        titulo: String,
        tipo: TipoAccionDeshacer,
        antes: T,
        despues: T,
        actual: @escaping @MainActor () -> T?,
        aplicar: @escaping @MainActor (T) -> Void
    ) -> Bool {
        registrarVerificado(titulo: titulo, tipo: tipo, antes: antes, despues: despues, actual: actual) { valor in
            aplicar(valor)
            return true
        }
    }

    /// Igual que `registrar`, pero la restauración es asíncrona y devuelve si
    /// se completó (p. ej. una escritura en el backend).
    @discardableResult
    public func registrarVerificado<T: Equatable>(
        titulo: String,
        tipo: TipoAccionDeshacer,
        antes: T,
        despues: T,
        actual: @escaping @MainActor () -> T?,
        aplicar: @escaping @MainActor (T) async -> Bool
    ) -> Bool {
        guard antes != despues else { return false }
        return insertar(EntradaDeshacer(
            id: UUID(), titulo: titulo, tipo: tipo,
            deshacer: {
                guard actual() == despues else { return false }
                return await aplicar(antes)
            },
            rehacer: {
                guard actual() == antes else { return false }
                return await aplicar(despues)
            }))
    }

    /// Registro con pasos propios, para acciones cuyo estado vive fuera del
    /// almacén (p. ej. el disco, comprobado por el backend antes de cada paso).
    @discardableResult
    public func registrarAccion(
        titulo: String,
        tipo: TipoAccionDeshacer,
        deshacer: @escaping @MainActor () async -> Bool,
        rehacer: @escaping @MainActor () async -> Bool
    ) -> Bool {
        insertar(EntradaDeshacer(id: UUID(), titulo: titulo, tipo: tipo,
                                 deshacer: deshacer, rehacer: rehacer))
    }

    /// Igual que `registrarAccion`, pero devuelve la entrada para poder retirarla si la acción se deshace por otro camino.
    func registrarRetirable(titulo: String, tipo: TipoAccionDeshacer, deshacer: @escaping @MainActor () async -> Bool,
                            rehacer: @escaping @MainActor () async -> Bool) -> UUID {
        let entrada = EntradaDeshacer(id: UUID(), titulo: titulo, tipo: tipo, deshacer: deshacer, rehacer: rehacer)
        _ = insertar(entrada)
        return entrada.id
    }

    /// Ya no hay nada que deshacer ahí: se hizo desde su propio aviso.
    func retirar(_ id: UUID) { pilaDeshacer.removeAll { $0.id == id } }

    private func insertar(_ entrada: EntradaDeshacer) -> Bool {
        pilaDeshacer.append(entrada)
        if pilaDeshacer.count > limite {
            pilaDeshacer.removeFirst(pilaDeshacer.count - limite)
        }
        // Una acción nueva invalida el camino de rehacer anterior.
        pilaRehacer.removeAll()
        avisoRechazo = nil
        return true
    }

    // MARK: Ejecución

    @discardableResult
    public func deshacer() async -> Bool {
        guard bloqueosDialogo == 0, !ocupada, let entrada = pilaDeshacer.last else { return false }
        ocupada = true
        defer { ocupada = false }
        guard await entrada.deshacer() else {
            avisoRechazo = TextosZona02a.t("zona02a.deshacerbridaswift.001", String(describing: (entrada.titulo)))
            return false
        }
        trasladar(entrada.id, de: \.pilaDeshacer, a: \.pilaRehacer)
        return true
    }

    @discardableResult
    public func rehacer() async -> Bool {
        guard bloqueosDialogo == 0, !ocupada, let entrada = pilaRehacer.last else { return false }
        ocupada = true
        defer { ocupada = false }
        guard await entrada.rehacer() else {
            avisoRechazo = TextosZona02a.t("zona02a.deshacerbridaswift.002", String(describing: (entrada.titulo)))
            return false
        }
        trasladar(entrada.id, de: \.pilaRehacer, a: \.pilaDeshacer)
        return true
    }

    /// Mueve la entrada por id: durante un paso asíncrono la pila pudo cambiar.
    private func trasladar(_ id: UUID, de origen: ReferenceWritableKeyPath<PilaDeshacer, [EntradaDeshacer]>,
                           a destino: ReferenceWritableKeyPath<PilaDeshacer, [EntradaDeshacer]>) {
        guard let indice = self[keyPath: origen].lastIndex(where: { $0.id == id }) else { return }
        let entrada = self[keyPath: origen].remove(at: indice)
        self[keyPath: destino].append(entrada)
        avisoRechazo = nil
    }

    /// Retira el aviso mostrado, salvo que ya lo haya sustituido otro.
    public func descartarAviso(_ aviso: String) {
        if avisoRechazo == aviso { avisoRechazo = nil }
    }

    /// Publica fallos de guardado de las acciones registradas en esta pila.
    /// La misma franja global que explica un rechazo de deshacer los muestra
    /// sin dejar una segunda copia del estado en memoria.
    public func mostrarAviso(_ mensaje: String) {
        avisoRechazo = mensaje
    }

    /// Vacía la pila: la historia no sobrevive al proceso (no se persiste entre arranques).
    public func vaciar() {
        pilaDeshacer.removeAll()
        pilaRehacer.removeAll()
        avisoRechazo = nil
    }

    // MARK: Convivencia con diálogos

    public func abrirDialogo() {
        bloqueosDialogo += 1
    }

    public func cerrarDialogo() {
        bloqueosDialogo = max(0, bloqueosDialogo - 1)
    }
}

// MARK: - Ejecución global (teclado y menú del sistema)

/// Deshacer/rehacer con el mismo criterio desde ⌘Z y desde el menú Edición:
/// si un campo de texto tiene el foco, deshace su escritura; si no, el paso es de la vista que edita
/// (la máscara) y, sin ella, de la pila. Un rechazo queda en `avisoRechazo` y se muestra en pantalla.
@MainActor
func ejecutarDeshacerUniversal(_ undo: Bool) {
    guard contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow,
                                         mainWindow: NSApp.mainWindow,
                                         modalWindow: NSApp.modalWindow) else { return }
    if delegarATextoUniversal(undo) || PilaDeshacer.compartida.ejecutarLocal(undo) { return }
    Task { @MainActor in
        if undo { await PilaDeshacer.compartida.deshacer() } else { await PilaDeshacer.compartida.rehacer() }
    }
}

/// Brida solo procesa su pila mientras su ventana principal conserva el foco.
/// Paneles del sistema y hojas nativas deben conservar ⌘Z para sus controles.
@MainActor
func contextoVentanaPermiteDeshacer(keyWindow: NSWindow?, mainWindow: NSWindow?, modalWindow: NSWindow?) -> Bool {
    guard modalWindow == nil, let keyWindow, let mainWindow else { return false }
    return keyWindow === mainWindow && !(keyWindow is NSPanel)
}

/// Franja discreta que explica por qué no se pudo deshacer o rehacer. Desaparece
/// sola; nunca bloquea la interfaz ni usa un control nativo.
struct AvisoDeshacerBrida: View {
    let pila: PilaDeshacer
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        ZStack { contenido }
            .animation(MovimientoBrida.fundido(pila.avisoRechazo == nil ? .salida : .estandar, reducir: reducir),
                       value: pila.avisoRechazo)
    }

    @ViewBuilder
    private var contenido: some View {
        if let aviso = pila.avisoRechazo {
            Text(aviso)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.texto)
                .padding(.horizontal, Estilo.espacioTarjeta)
                .padding(.vertical, Estilo.espacioControl)
                .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
                .padding(.bottom, Estilo.espacioTarjeta)
                .transition(.aviso(reducir: reducir))
                .task(id: aviso) {
                    try? await Task.sleep(for: .seconds(6))
                    pila.descartarAviso(aviso)
                }
                .accessibilityLabel(aviso)
        }
    }
}

/// Con el foco en un campo de texto (su editor es un `NSTextView`) y algo que
/// deshacer en él, ⌘Z y ⌘⇧Z son del campo. Si el campo no tiene nada que
/// deshacer, la acción va a la pila: un campo vacío no tapa las acciones.
@MainActor
private func delegarATextoUniversal(_ undo: Bool) -> Bool {
    guard contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow,
                                         mainWindow: NSApp.mainWindow,
                                         modalWindow: NSApp.modalWindow) else { return false }
    guard let texto = NSApp.keyWindow?.firstResponder as? NSTextView,
          let manager = texto.undoManager else { return false }
    guard undo ? manager.canUndo : manager.canRedo else { return false }
    if undo { manager.undo() } else { manager.redo() }
    return true
}

/// Monitor local de teclado. El elemento Undo/Redo de AppKit reenvía `undo:` a
/// la cadena de respondedores y nunca llega a la pila; por eso ⌘Z/⌘⇧Z se
/// interceptan aquí, antes de que el menú los procese.
@MainActor
final class AtajosDeshacerBrida {
    static let compartido = AtajosDeshacerBrida()
    private var monitor: Any?

    func instalar() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { evento in
            guard evento.modifierFlags.contains(.command),
                  evento.modifierFlags.intersection([.option, .control]).isEmpty,
                  evento.charactersIgnoringModifiers?.lowercased() == "z" else { return evento }
            guard contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow,
                                                 mainWindow: NSApp.mainWindow,
                                                 modalWindow: NSApp.modalWindow) else { return evento }
            let rehacer = evento.modifierFlags.contains(.shift)
            MainActor.assumeIsolated { ejecutarDeshacerUniversal(!rehacer) }
            return nil
        }
    }
}

/// Elementos Deshacer/Rehacer del menú Edición. SwiftUI los construye desde
/// esta vista: como lee `PilaDeshacer` (@Observable), el título cambia con la
/// pila («Deshacer mover modelo») y vuelve a «Deshacer» cuando está vacía.
struct BotonesDeshacerBrida: View {
    let pila: PilaDeshacer

    /// Con el foco en un campo de texto, ⌘Z va a su `undoManager` (la cadena de
    /// respondedores): el botón solo se deshabilita si ni la pila ni el campo pueden.
    private var textoPuedeDeshacer: Bool {
        guard contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow,
                                             mainWindow: NSApp.mainWindow,
                                             modalWindow: NSApp.modalWindow) else { return false }
        return NSApp.keyWindow?.firstResponder.flatMap { ($0 as? NSTextView)?.undoManager?.canUndo } ?? false
    }

    private var textoPuedeRehacer: Bool {
        guard contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow,
                                             mainWindow: NSApp.mainWindow,
                                             modalWindow: NSApp.modalWindow) else { return false }
        return NSApp.keyWindow?.firstResponder.flatMap { ($0 as? NSTextView)?.undoManager?.canRedo } ?? false
    }

    var deshacerDeshabilitado: Bool {
        pila.hayDialogoAbierto || !contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow, mainWindow: NSApp.mainWindow, modalWindow: NSApp.modalWindow) || (!pila.puedeDeshacer && !textoPuedeDeshacer && pila.local?.puedeDeshacer != true)
    }

    var rehacerDeshabilitado: Bool {
        pila.hayDialogoAbierto || !contextoVentanaPermiteDeshacer(keyWindow: NSApp.keyWindow, mainWindow: NSApp.mainWindow, modalWindow: NSApp.modalWindow) || (!pila.puedeRehacer && !textoPuedeRehacer && pila.local?.puedeRehacer != true)
    }

    var body: some View {
        Button((pila.local?.puedeDeshacer == true ? nil : pila.tituloDeshacer) ?? TextosZona02a.t("zona02a.deshacerbridaswift.005")) { ejecutarDeshacerUniversal(true) }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(deshacerDeshabilitado)
        Button((pila.local?.puedeRehacer == true ? nil : pila.tituloRehacer) ?? TextosZona02a.t("zona02a.deshacerbridaswift.006")) { ejecutarDeshacerUniversal(false) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(rehacerDeshabilitado)
    }
}

// MARK: - Entorno

private struct ClavePilaDeshacer: EnvironmentKey {
    static let defaultValue: PilaDeshacer = .compartida
}

extension EnvironmentValues {
    public var pilaDeshacer: PilaDeshacer {
        get { self[ClavePilaDeshacer.self] }
        set { self[ClavePilaDeshacer.self] = newValue }
    }
}

/// Bloquea la pila mientras una hoja está abierta. Cada modificador cuenta una
/// sola vez: aunque SwiftUI repita `onAppear`/`onChange`, no se desbalancea.
struct BloqueoDeshacerPorDialogo: ViewModifier {
    @Binding var abierto: Bool
    let pila: PilaDeshacer
    @State private var contado = false

    func body(content: Content) -> some View {
        content
            .onAppear { sincronizar(abierto) }
            .onChange(of: abierto) { _, nueva in sincronizar(nueva) }
            .onDisappear { sincronizar(false) }
    }

    private func sincronizar(_ abiertoAhora: Bool) {
        if abiertoAhora, !contado {
            pila.abrirDialogo()
            contado = true
        } else if !abiertoAhora, contado {
            pila.cerrarDialogo()
            contado = false
        }
    }
}

extension View {
    func bloquearDeshacer(con abierto: Binding<Bool>, pila: PilaDeshacer) -> some View {
        modifier(BloqueoDeshacerPorDialogo(abierto: abierto, pila: pila))
    }
}
