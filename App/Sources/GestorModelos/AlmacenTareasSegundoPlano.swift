//
//  AlmacenTareasSegundoPlano.swift — qué hace Brida con la ventana cerrada, y cómo quitarlo
//

import BarraBrida
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenTareasSegundoPlano {
    /// Lo que la persona quería quitar cuando se vio que un modelo estaba respondiendo.
    enum Retirada { case tareas, todo }

    enum Desinstalacion {
        case sinPreparar
        /// Ya no queda nada de Brida en marcha: se puede tirar la app.
        case lista
        /// macOS no dejó quitar la barra de los ítems de inicio: las tareas ya no están, ella sí.
        case faltaLaBarra
        /// Se pidió borrar el historial del portapapeles y sigue ahí.
        case faltaElHistorial
    }

    private let cliente: BackendCliente
    /// Da de baja el ítem de inicio y cierra la barra; devuelve si macOS lo dejó hecho.
    private let quitarBarra: @MainActor () -> Bool
    /// Acaba con los programas del terminal que siguen en marcha.
    private let acabarSesiones: @MainActor () async -> Void
    /// Devuelve la barra a quien se arrepiente de desinstalar.
    private let ponerBarra: @MainActor () -> Void
    /// Borra el historial con la barra ya cerrada; devuelve si no queda nada.
    private let borrarHistorial: @MainActor () async -> Bool
    private let mirarHistorial: @MainActor () -> Bool
    /// Si el portapapeles de la barra tiene algo guardado.
    private(set) var hayHistorial = false
    /// Al desinstalar, borrar también ese historial. Lo decide la persona: de fábrica se conserva.
    var conHistorial = false
    private(set) var situacion: RespuestaAgentesBrida.Situacion?
    private(set) var trabajando = false
    @ObservationIgnored private var ordenes = 0
    private(set) var desinstalacion = Desinstalacion.sinPreparar
    var porConfirmar: Retirada?

    init(cliente: BackendCliente? = nil,
         quitarBarra: @escaping @MainActor () -> Bool = { ArranqueBarraBrida.quitarAlDesinstalar() },
         acabarSesiones: @escaping @MainActor () async -> Void = { await SesionesTerminal.acabar() },
         ponerBarra: @escaping @MainActor () -> Void = { ArranqueBarraBrida.poner() },
         mirarHistorial: @escaping @MainActor () -> Bool = { HistorialGuardado().hay },
         borrarHistorial: @escaping @MainActor () async -> Bool = { await ArranqueBarraBrida.esperarCierre() && HistorialGuardado().borrar() }) {
        if let cliente {
            self.cliente = cliente
        } else {
#if BRIDA_SIN_CAPTURAS
            self.cliente = BackendCliente()
#else
            self.cliente = ArgumentosCaptura.valor("tareas-segundo-plano")
                .map { BackendCliente(ejecutor: SemillaTareasSegundoPlano(modo: $0)) } ?? BackendCliente()
#endif
        }
        self.quitarBarra = quitarBarra
        self.acabarSesiones = acabarSesiones
        self.ponerBarra = ponerBarra
        self.mirarHistorial = mirarHistorial
        self.borrarHistorial = borrarHistorial
    }

    /// Encendido solo si las tareas están o van a estar. Con un fallo, encenderlo otra vez lo reintenta.
    var activas: Bool {
        switch situacion {
        case .enMarcha, .pendiente, .enUso: true
        case .retiradas, .ubicacion, .error, nil: false
        }
    }

    /// La primera vez dice que está comprobando; después se relee detrás de lo que ya se ve.
    func cargar() async {
        hayHistorial = mirarHistorial()
        guard situacion != nil else {
            await pedir { try await $0.estadoAgentes() }
            return
        }
        guard !trabajando else { return }
        desinstalacion = .sinPreparar
        let vez = ordenes
        let nueva: RespuestaAgentesBrida.Situacion
        do { nueva = try await cliente.estadoAgentes().situacion } catch is CancellationError { return } catch {
            nueva = .error(TextosZona02c.t("tareas.sin-respuesta"))
        }
        // Si mientras tanto se ha pedido un cambio, esto ya es de antes.
        if vez == ordenes { situacion = nueva }
    }

    func cambiar(activas: Bool) async {
        guard activas else { return await retirar(.tareas) }
        let respuesta = await pedir { try await $0.activarAgentes() }
        if respuesta != nil { ponerBarra() }
    }

    func retirar(_ retirada: Retirada, confirmado: Bool = false) async {
        let respuesta = await pedir(retirada) {
            retirada == .todo ? try await $0.desinstalarAgentes(confirmado: confirmado)
                : try await $0.retirarAgentes(confirmado: confirmado)
        }
        guard retirada == .todo, respuesta == .retiradas else { return }
        await acabarSesiones()
        // Con la barra abierta no se borra: volvería a guardar lo siguiente que se copie.
        guard quitarBarra() else { return desinstalacion = .faltaLaBarra }
        let borrado = conHistorial ? await borrarHistorial() : true
        hayHistorial = mirarHistorial()
        if borrado { conHistorial = false }
        desinstalacion = borrado ? .lista : .faltaElHistorial
    }

    /// Lo que contestó el backend; nil si no se llegó a pedir o no contestó.
    @discardableResult
    private func pedir(_ retirada: Retirada = .tareas, _ orden: (BackendCliente) async throws -> RespuestaAgentesBrida)
        async -> RespuestaAgentesBrida.Situacion? {
        guard !trabajando else { return nil }
        trabajando = true
        ordenes += 1
        desinstalacion = .sinPreparar
        defer { trabajando = false }
        do {
            let respuesta = try await orden(cliente).situacion
            if respuesta == .enUso {   // no se ha tocado nada: lo que se enseña sigue siendo cierto
                porConfirmar = retirada
            } else {
                situacion = respuesta
            }
            return respuesta
        } catch is CancellationError {
            return nil
        } catch {
            situacion = .error(TextosZona02c.t("tareas.sin-respuesta"))
            return nil
        }
    }
}
