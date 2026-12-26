//
//  AvisosAuto01Tests.swift — los avisos se autorreparan
//
//  Los avisos se reparan solos. El caso: tres avisos del vigilante con botones
//  manuales «Reintentar»/«Descartar»: un benchmark agotado, un modelo vuelto a
//  omlx con 32K y otro vuelto a mtplx con 256K. La persona no es el plan de
//  rescate: los avisos recuperables se reparan solos (reintento automático con
//  plazo; la reversión al motor que respondía ya la aplica el backend) y el
//  usuario solo ve el resultado ya reparado, como aviso informativo. Lo que no
//  es autoreparable se presenta con una acción clara y un motivo, nunca como
//  texto muerto.
//
//  Cada prueba verifica un comportamiento observable del ciclo completo del
//  aviso con dobles: el lector mutable simula el fichero del vigilante y el
//  ejecutor doble simula las órdenes (`avisos reintentar|recargar`).
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing

@testable import GestorModelos

/// Reloj de prueba determinista: las pruebas lo avanzan a mano, sin esperas.
private final class RelojPrueba: @unchecked Sendable {
    private let candado = NSLock()
    // Protegido por candado: acceso desde contextos no aislados (el reloj lo
    // lee el closure @Sendable de reparación automática).
    private nonisolated(unsafe) var actual: TimeInterval

    init(_ inicio: TimeInterval) { actual = inicio }

    nonisolated func ahora() -> TimeInterval {
        candado.lock()
        defer { candado.unlock() }
        return actual
    }

    nonisolated func avanzar(_ segundos: TimeInterval) {
        candado.lock()
        actual += segundos
        candado.unlock()
    }
}

/// Lector del vigilante mutable: la prueba cambia el estado entre llamadas,
/// como haría el backend al resolver (o no) un aviso.
private final class LectorVigilanteMutable: LectorArchivosLocales, @unchecked Sendable {
    private let candado = NSLock()
    // Protegido por candado: lo lee y escribe el closure @Sendable del doble.
    private nonisolated(unsafe) var datos: DatosVigilante

    init(_ datos: DatosVigilante) { self.datos = datos }

    func vigilante() throws -> DatosVigilante {
        candado.lock()
        defer { candado.unlock() }
        return datos
    }

    nonisolated func fijar(_ nuevos: DatosVigilante) {
        candado.lock()
        datos = nuevos
        candado.unlock()
    }

    func disco() throws -> DatosDisco { throw ErrorLocal.archivoNoLegible("disco.json") }
    func pruebas() throws -> [MedicionPrueba] { [] }
    func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente] { [] }
}

private nonisolated final class RegistroOrdenesAuto01: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []

    func anotar(_ orden: OrdenBackend) {
        candado.lock()
        defer { candado.unlock() }
        ordenes.append(orden)
    }

    func todas() -> [OrdenBackend] {
        candado.lock()
        defer { candado.unlock() }
        return ordenes
    }
}

private nonisolated func vigilante(_ avisos: [AvisoVigilante]) -> DatosVigilante {
    DatosVigilante(avisos: avisos.count, servicios: 6, serviciosConFallos: 0,
                   ultima: 1_000, avisosDetallados: avisos)
}

private let agotado = AvisoVigilante(
    id: "pruebas_pesadas:agotado:h3video",
    texto: "El caso h3video agotó sus intentos: el motor no respondió.",
    desde: 900, fuente: "pruebas_pesadas", severidad: .error,
    accion: "reintentar:h3video")

private let recargaChat = AvisoVigilante(
    id: "pruebas_pesadas:recarga:chat-a",
    texto: "El chat chat-a no volvió a responder tras la última recarga.",
    desde: 900, fuente: "pruebas_pesadas", severidad: .error,
    accion: "recargar:chat-a")

private let memoriaPresion = AvisoVigilante(
    id: "memoria:presion", texto: "Presión de memoria alta con tres modelos cargados.",
    desde: 900, fuente: "vigilante", severidad: .aviso)

private let revertido = AvisoVigilante(
    id: "revertido:qwen2.5-0.5b:1701900000",
    texto: "qwen2.5-0.5b-instruct-4bit: vuelta a omlx con 32K (no respondió tras el cambio).",
    desde: 900, fuente: "comparativa_motores", severidad: .aviso)

private let cambioMotor = AvisoVigilante(
    id: "cambio:inkling-2-mini:mtplx:1701900000",
    texto: "inkling-2-mini usa ahora mtplx con 256K de contexto (antes omlx con 32K).",
    desde: 900, fuente: "comparativa_motores", severidad: .aviso)

@Suite("Autorreparación de avisos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AvisosAuto01Tests {
    private func defaults() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    /// Centro de pruebas: reloj, política y registros inyectados. El ejecutor
    /// puede resolver el aviso al ejecutarlo (el backend lo retira del fichero)
    /// o dejarlo persistente (la reparación no funciona).
    private func almacen(defaults: UserDefaults,
                         avisos: [AvisoVigilante],
                         reloj: RelojPrueba,
                         resolveAlEjecutar: @escaping @Sendable (OrdenBackend) -> Bool = { _ in false })
        -> (AlmacenCentroAvisos, LectorVigilanteMutable, RegistroOrdenesAuto01,
            RegistroIntentosReparacion, RegistroReparadosAvisos) {
        let lector = LectorVigilanteMutable(vigilante(avisos))
        let ordenes = RegistroOrdenesAuto01()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.anotar(orden)
            if resolveAlEjecutar(orden) {
                let actuales = (try? lector.vigilante().avisosDetallados) ?? []
                let restantes = actuales.filter { aviso in
                    switch orden {
                    case .avisosReintentar(let caso): return aviso.casoReintento != caso
                    case .avisosRecargar(let chat): return aviso.chatRecarga != chat
                    default: return true
                    }
                }
                lector.fijar(vigilante(Array(restantes)))
            }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                            datos: Data("acción aplicada".utf8)))
        })
        let intentos = RegistroIntentosReparacion(defaults: defaults)
        let reparados = RegistroReparadosAvisos(defaults: defaults)
        let centro = AlmacenCentroAvisos(
            lector: lector,
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: cliente,
            retirarAviso: { _ in },
            intentos: intentos,
            reparados: reparados,
            politica: PoliticaReparacionAutomatica(intentosMaximos: 2, plazoSegundos: 3_600),
            ahora: { reloj.ahora() })
        return (centro, lector, ordenes, intentos, reparados)
    }

    @Test("Un caso agotado se reintenta solo, sin esperar al usuario")
    func reintentoAutomaticoAntesDeAvisar() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, reparados) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj,
            resolveAlEjecutar: { orden in orden == .avisosReintentar("h3video") })
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.esVigilante })
        #expect(fila.clase == .autoreparable)
        await centro.repararAutomaticamente()
        // Reintentó solo, con la orden tipada, y el aviso desapareció del
        // vigilante: el usuario no tuvo que pulsar nada.
        #expect(ordenes.todas() == [.avisosReintentar("h3video")])
        #expect(!centro.filas.contains { $0.avisoVigilante?.casoReintento != nil })
        #expect(centro.pendientes == 0)
        // Queda el resultado ya reparado, como aviso informativo.
        #expect(reparados.entradas().count == 1)
    }

    @Test("Un chat que no respondía se recarga solo")
    func recargaAutomaticaDelChat() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, _) = almacen(
            defaults: defaults, avisos: [recargaChat], reloj: reloj,
            resolveAlEjecutar: { orden in orden == .avisosRecargar("chat-a") })
        await centro.cargar()
        await centro.repararAutomaticamente()
        #expect(ordenes.todas() == [.avisosRecargar("chat-a")])
        #expect(!centro.filas.contains { $0.avisoVigilante?.chatRecarga != nil })
    }

    @Test("El reintento automático tiene plazo y luego deja la tarea al usuario con motivo")
    func plazoAgotadoDejaAccionManual() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        // El aviso persiste: la reparación automática no lo resuelve.
        let (centro, _, ordenes, intentos, _) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj)
        await centro.cargar()
        await centro.repararAutomaticamente()   // intento 1
        await centro.repararAutomaticamente()   // intento 2 (máximo)
        #expect(ordenes.todas() == [.avisosReintentar("h3video"), .avisosReintentar("h3video")])
        await centro.repararAutomaticamente()   // plazo agotado: ya no reintenta solo
        #expect(ordenes.todas().count == 2)
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        #expect(fila.reparacionAgotada)
        #expect(!fila.reparacionEnCurso)
        // La tarea manual sigue disponible con su acción real.
        #expect(fila.reintentable)
        #expect(fila.descartable)
        #expect(intentos.intentosDe(id: agotado.id)?.intentos == 2)

        // Vencido el plazo, una causa nueva vuelve a tener ventana automática.
        reloj.avanzar(3_601)
        await centro.repararAutomaticamente()
        #expect(ordenes.todas().count == 3)
        #expect(intentos.intentosDe(id: agotado.id)?.intentos == 1)
    }

    @Test("Tras reparar, el usuario ve un aviso informativo «reparado», no una tarea")
    func avisoInformativoTrasReparar() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, _, _, _) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj,
            resolveAlEjecutar: { orden in orden == .avisosReintentar("h3video") })
        await centro.cargar()
        await centro.repararAutomaticamente()
        let reparado = try #require(centro.filas.first { $0.esReparado })
        #expect(reparado.severidad == .info)
        #expect(reparado.titulo.contains("Reparado"))
        #expect(reparado.texto.contains("h3video"))
        #expect(!reparado.reintentable)
        #expect(!reparado.recargable)
        #expect(reparado.descartable)
        // Informativo: no suma pendientes ni ocupa «Requieren atención».
        #expect(centro.pendientes == 0)
        centro.filtro = .atencion
        #expect(centro.filasFiltradas.isEmpty)
        centro.filtro = .todos
        // Y se puede descartar como cualquier entrada informativa.
        await centro.descartar(reparado)
        #expect(!centro.visibles.contains { $0.esReparado })
        centro.filtro = .descartados
        #expect(centro.filasFiltradas.contains { $0.esReparado })
    }

    @Test("La reversión al motor que respondía es un resultado informativo, no una tarea")
    func reversionAutomaticaEsResultadoInformativo() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, _) = almacen(
            defaults: defaults, avisos: [revertido, cambioMotor], reloj: reloj)
        await centro.cargar()
        for id in [revertido.id, cambioMotor.id] {
            let fila = try #require(centro.filas.first { $0.avisoVigilante?.id == id })
            #expect(fila.clase == .informeReparado)
            #expect(fila.esInformeReparado)
            #expect(fila.severidad == .info)
            #expect(!fila.reintentable)
            #expect(!fila.descartable)
        }
        // El backend ya revirtió solo: la app no vuelve a tocar nada.
        await centro.repararAutomaticamente()
        #expect(ordenes.todas().isEmpty)
        #expect(centro.pendientes == 0)
    }

    @Test("Lo que no es autoreparable trae acción clara y motivo, nunca texto muerto")
    func noAutoreparableTraeAccionYMotivo() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, _) = almacen(
            defaults: defaults, avisos: [memoriaPresion], reloj: reloj)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.id == memoriaPresion.id })
        #expect(fila.clase == .requiereUsuario)
        // Motivo: el texto del aviso explica qué pasa.
        #expect(!fila.texto.isEmpty)
        // Acción clara: al menos un destino real (Abrir) o reparación asistida.
        #expect(fila.enlace != nil)
        #expect(fila.severidad != .info)
        // No se reintenta a escondidas lo que no es autoreparable.
        await centro.repararAutomaticamente()
        #expect(ordenes.todas().isEmpty)
        // Y sigue visible como tarea, sin desaparecer en silencio.
        #expect(centro.pendientes == 1)
    }

    @Test("El reintento manual sigue funcionando y reinicia el plazo automático")
    func reintentoManualSigueSiendoReal() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let intentos = RegistroIntentosReparacion(defaults: defaults)
        // Un intento automático que no resuelve (el aviso persiste)…
        let (persistente, _, ordenesPersistente, _, _) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj)
        await persistente.cargar()
        await persistente.repararAutomaticamente()
        #expect(ordenesPersistente.todas() == [.avisosReintentar("h3video")])
        #expect(intentos.intentosDe(id: agotado.id) != nil)

        // …y el reintento manual que sí resuelve reinicia el registro automático.
        let (centro, _, ordenes, _, _) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj,
            resolveAlEjecutar: { orden in orden == .avisosReintentar("h3video") })
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        await centro.reintentar(fila)
        #expect(ordenes.todas() == [.avisosReintentar("h3video")])
        // El registro compartidoentre los dos centros quedó reiniciado.
        #expect(intentos.intentosDe(id: agotado.id) == nil)
        // Una causa nueva del mismo caso vuelve a tener ventana automática.
        let (otro, _, ordenesOtro, _, _) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj,
            resolveAlEjecutar: { _ in true })
        await otro.cargar()
        await otro.repararAutomaticamente()
        #expect(ordenesOtro.todas() == [.avisosReintentar("h3video")])
    }

    @Test("En modo captura no se ejecuta ninguna reparación automática")
    func capturaNoRepara() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, _) = almacen(
            defaults: defaults, avisos: [agotado, recargaChat], reloj: reloj,
            resolveAlEjecutar: { _ in true })
        centro.aplicarCaptura(vigilante: vigilante([agotado, recargaChat]), entradas: [])
        await centro.repararAutomaticamente()
        #expect(ordenes.todas().isEmpty)
        #expect(centro.filas.contains { $0.avisoVigilante?.casoReintento != nil })
    }

    @Test("Un rechazo funcional del backend no cuenta como reparación")
    func rechazoFuncionalNoEsReparacion() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        // El proceso responde con código distinto de cero: la acción devuelve
        // `ResultadoAvisoBrida(correcto: false)` sin lanzar error y, además, el
        // aviso desaparece del fichero (otra causa lo retiró). La acción falló:
        // el rechazo se muestra y la desaparición no se convierte en «reparado».
        let lector = LectorVigilanteMutable(vigilante([agotado]))
        let ordenes = RegistroOrdenesAuto01()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.anotar(orden)
            lector.fijar(vigilante([]))
            return .success(RespuestaRunner(orden: orden, codigoSalida: 1,
                                            datos: Data("el motor rechazó la acción".utf8)))
        })
        let intentos = RegistroIntentosReparacion(defaults: defaults)
        let reparados = RegistroReparadosAvisos(defaults: defaults)
        let centro = AlmacenCentroAvisos(
            lector: lector,
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: cliente,
            retirarAviso: { _ in },
            intentos: intentos,
            reparados: reparados,
            politica: PoliticaReparacionAutomatica(intentosMaximos: 2, plazoSegundos: 3_600),
            ahora: { reloj.ahora() })
        await centro.cargar()
        await centro.repararAutomaticamente()
        // La orden se emitió y contó como intento: la política no cambia.
        #expect(ordenes.todas() == [.avisosReintentar("h3video")])
        #expect(intentos.intentosDe(id: agotado.id)?.intentos == 1)
        // El rechazo funcional muestra el mensaje de error previsto.
        #expect(centro.errorAccion ==
                "No se pudo reparar un aviso automáticamente; se reintentará en la próxima lectura.")
        // Una acción fallida nunca marca «reparado» aunque el aviso desaparezca.
        #expect(reparados.entradas().isEmpty)
        #expect(!centro.filas.contains { $0.esReparado })
    }

    @Test("El centro dispara la autorreparación al abrirse: la vista real integra el disparo")
    func elCentroDisparaLaReparacionAlAbrirse() async throws {
        let defaults = try self.defaults()
        let reloj = RelojPrueba(1_000)
        let (centro, _, ordenes, _, reparados) = almacen(
            defaults: defaults, avisos: [agotado], reloj: reloj,
            resolveAlEjecutar: { orden in orden == .avisosReintentar("h3video") })
        // La integración se verifica montando la vista de verdad (el mismo
        // patrón NSHostingView+ventana de las pruebas de vistas del repo): su
        // `.task` es el disparo que se añade al abrir el centro. Retirar esa
        // llamada deja esta prueba en rojo.
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: VistaCentroAvisos(centro: centro))
        ventana.contentView = host
        ventana.orderFrontRegardless()
        defer {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }
        await bombear(host) { !ordenes.todas().isEmpty && !reparados.entradas().isEmpty }
        // El disparo real recorrió toda la vía: la vista montada → el centro →
        // la orden tipada → el aviso resuelto → el registro «reparado».
        #expect(ordenes.todas() == [.avisosReintentar("h3video")])
        #expect(reparados.entradas().count == 1)
        #expect(centro.pendientes == 0)
    }

    /// Bombea el bucle principal hasta que se cumple la condición, con el mismo
    /// patrón y techo de las pruebas de vistas del repo (`NSHostingView` en
    /// ventana + vueltas del run loop); sin esperas fijas.
    private func bombear(_ vista: NSView, hasta condicion: () -> Bool) async {
        let techo = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < techo {
            await darUnaVuelta(vista)
            if condicion() { break }
        }
        for _ in 0..<8 { await darUnaVuelta(vista) }
    }

    /// Una vuelta del bucle principal y un turno para lo que quede en la cola
    /// principal; la vuelta va en función síncrona porque `RunLoop.run(until:)`
    /// no se puede usar desde un contexto asíncrono.
    private func darUnaVuelta(_ vista: NSView) async {
        vuelta(vista)
        await Task.yield()
    }

    private func vuelta(_ vista: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        vista.layoutSubtreeIfNeeded()
    }
}
