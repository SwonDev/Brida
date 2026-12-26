//
//  AlmacenPuestaEnMarcha.swift — qué falta, el sí de la persona y cómo va la instalación
//
//  `PropuestaPuestaEnMarcha` es de cada pantalla que ofrece instalar algo. `AlmacenPuestaEnMarcha` es único:
//  la instalación corre en su propio proceso y todas las pantallas miran la misma.
//

import Foundation
import GestorModelosCore
import Observation

// MARK: - Propuesta

/// Lo que hay que instalar para unas capacidades, con las licencias que la persona no quiere.
@Observable
@MainActor
final class PropuestaPuestaEnMarcha {
    enum Fase: Equatable {
        case calculando
        case lista(PlanPuestaEnMarcha)
        case error(String)
    }

    private(set) var capacidades: [CapacidadBrida]
    private(set) var rechazadas: [PlanPuestaEnMarcha.Licencia] = []
    /// Conversar empieza por el modelo ligero: se baja en minutos, y con él ya funcionando se ofrece el más capaz.
    static let ligerasDeEntrada: [CapacidadBrida] = [.chat, .vlm]
    /// Los usos en los que la persona prefiere el modelo que menos ocupa.
    private(set) var ligeras: [CapacidadBrida] = []
    private(set) var fase: Fase = .calculando
    /// Se está calculando otro plan con el anterior a la vista: mientras, no se puede aceptar.
    private(set) var recalculando = false
    @ObservationIgnored private let cliente: BackendCliente
    @ObservationIgnored private var vuelta = 0
    @ObservationIgnored private var aceptadas: [EstadoPuestaEnMarcha.Capacidad]

    init(_ capacidades: [CapacidadBrida], ligeras: [CapacidadBrida] = [], conservando aceptadas: [EstadoPuestaEnMarcha.Capacidad] = [],
         cliente: BackendCliente) {
        self.aceptadas = aceptadas
        self.capacidades = capacidades
        self.ligeras = ligeras
        self.cliente = cliente
    }

    var plan: PlanPuestaEnMarcha? { if case let .lista(plan) = fase { plan } else { nil } }

    /// Licencias que el sí de la persona acepta con este plan.
    var porAceptar: [PlanPuestaEnMarcha.Licencia] { plan?.licencias.filter { !$0.aceptada } ?? [] }

    var sePuedeAceptar: Bool { !recalculando && plan.map { $0.pendiente && $0.cabe } ?? false }

    /// Cambia lo que se pide y vuelve a calcular; lo mismo de antes no se repite.
    func pedir(_ nuevas: [CapacidadBrida]) async {
        guard nuevas != capacidades || plan == nil else { return }
        capacidades = nuevas
        await calcular()
    }

    func calcular() async {
        vuelta += 1
        let mia = vuelta
        guard !capacidades.isEmpty else { return }
        if !recalculando { fase = .calculando }
        let resultado: Fase
        do {
            resultado = .lista(try await cliente.planPuestaEnMarcha(capacidades, rechazadas: rechazadas.map(\.id), ligeras: ligeras))
        } catch {
            resultado = .error(ErrorLegible.presentar(error).causa)
        }
        // Una respuesta que llega tarde no pisa la de lo último que se pidió.
        if mia == vuelta {
            fase = resultado
            recalculando = false
            await conservarLoAceptado()
        }
    }

    /// Donde ya se había aceptado un modelo que sigue entre las opciones, se queda con ese. Solo con el primer plan: después
    /// manda lo que elija la persona.
    private func conservarLoAceptado() async {
        guard let capacidades = plan?.capacidades else { return }
        let aceptadas = aceptadas
        self.aceptadas = []
        for aceptada in aceptadas {
            let opciones = capacidades.first { $0.id == aceptada.id }?.opciones ?? []
            if let suya = opciones.first(where: { $0.modelo == aceptada.modelo }) { await preferir(suya.id, para: aceptada.id) }
        }
    }

    /// Cambia el modelo de un uso entre el más capaz y el más ligero, sin quitar de la vista lo que se compara.
    func preferir(_ preferencia: PlanPuestaEnMarcha.Preferencia, para uso: CapacidadBrida) async {
        guard (preferencia == .ligera) != ligeras.contains(uso) else { return }
        ligeras = CapacidadBrida.allCases.filter { $0 == uso ? preferencia == .ligera : ligeras.contains($0) }
        recalculando = plan != nil
        await calcular()
    }

    /// Calcula el plan de un uso y, si su modelo pide aceptar una licencia y la otra opción no, se queda con la otra.
    func calcularSinCondiciones(para uso: CapacidadBrida) async {
        await calcular()
        guard !porAceptar.isEmpty, plan?.capacidades.first(where: { $0.id == uso })?.opciones.isEmpty == false else { return }
        await preferir(.ligera, para: uso)
        if !porAceptar.isEmpty { await preferir(.capaz, para: uso) }
    }

    /// Sin esa licencia, Brida busca otro modelo que haga lo mismo.
    func rechazar(_ licencia: PlanPuestaEnMarcha.Licencia) async {
        guard !rechazadas.contains(where: { $0.id == licencia.id }) else { return }
        rechazadas.append(licencia)
        await calcular()
    }

    func admitir(_ licencia: PlanPuestaEnMarcha.Licencia) async {
        rechazadas.removeAll { $0.id == licencia.id }
        await calcular()
    }
}

// MARK: - Instalación

@Observable
@MainActor
final class AlmacenPuestaEnMarcha {
    private(set) var estado: EstadoPuestaEnMarcha?
    /// Falso hasta la primera respuesta: sin ella no se puede decir que no hay nada instalado.
    private(set) var comprobado = false
    private(set) var ocupado = false
    private(set) var error: String?

    @ObservationIgnored private let cliente: BackendCliente
    @ObservationIgnored private let firmador: any FirmadorConfirmacionesBrida
    @ObservationIgnored private let pausa: @Sendable () async throws -> Void
    @ObservationIgnored private let alElegirCarpeta: @MainActor () -> Void
    @ObservationIgnored private let alQuedarListas: @MainActor ([CapacidadBrida]) -> Void
    @ObservationIgnored private(set) var seguimiento: Task<Void, Never>?
    @ObservationIgnored private let reloj: () -> Date
    @ObservationIgnored private var muestra: (id: CapacidadBrida, bytes: Int64, fecha: Date)?
    /// Bytes por segundo de lo que se descarga ahora, suavizados: `nil` hasta tener dos lecturas.
    private(set) var velocidad: Double?

    /// Segundos sin un byte nuevo a partir de los que no se dice cuánto falta.
    private static let paradaSinPlazo: TimeInterval = 10

    /// Lecturas fallidas seguidas antes de decir que se ha perdido el contacto.
    private static let fallosTolerados = 3

    init(cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida,
         pausa: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) },
         reloj: @escaping () -> Date = { Date() },
         alElegirCarpeta: @escaping @MainActor () -> Void = {
             NotificationCenter.default.post(name: BaseSegunTroncal.configuracionCambio, object: nil)
         },
         alQuedarListas: @escaping @MainActor ([CapacidadBrida]) -> Void = { _ in }) {
        self.cliente = cliente
        self.firmador = firmador
        self.pausa = pausa
        self.reloj = reloj
        self.alElegirCarpeta = alElegirCarpeta
        self.alQuedarListas = alQuedarListas
    }

    /// La memoria que pide cada uso que no cabe en este Mac, para decirlo antes de elegirlo. Vacía hasta saberlo.
    private(set) var memoriaQueFalta: [UsoBrida: Double] = [:]

    /// Se pregunta por todo a la vez; no usa la red ni descarga nada. Si no se puede saber, no se dice: el paso
    /// siguiente lo explica igual.
    func mirarMemoria() async {
        guard memoriaQueFalta.isEmpty else { return }
        let plan: PlanPuestaEnMarcha
        do { plan = try await cliente.planPuestaEnMarcha(CapacidadBrida.allCases) } catch { return }
        let noCaben = Dictionary(uniqueKeysWithValues: plan.capacidades.filter { $0.estado == .noCabe }
            .map { ($0.id, $0.memoriaMinimaGiB ?? 0) })
        for uso in UsoBrida.allCases {
            memoriaQueFalta[uso] = uso.capacidades.compactMap { noCaben[$0] }.filter { $0 > 0 }.max()
        }
    }

    var enMarcha: Bool { estado?.estado == .enMarcha }

    /// Lo aceptado que aún no funciona.
    var porTerminar: [EstadoPuestaEnMarcha.Capacidad] { estado?.capacidades.filter { $0.fase != .lista } ?? [] }

    /// Algo se quedó sin instalar y volver a intentarlo puede cambiarlo.
    var sePuedeReintentar: Bool { !enMarcha && porTerminar.contains(where: \.sePuedeReintentar) }

    /// Algo espera a que se haga sitio en el disco, y todavía no lo hay.
    var sinSitio: Bool { !enMarcha && porTerminar.contains { ($0.faltanBytes ?? 0) > 0 } }

    /// Ya se conversa con el modelo ligero y hay otro mejor para este Mac.
    var masCapaz: EstadoPuestaEnMarcha.MasCapaz? { estado?.capacidades.lazy.compactMap(\.masCapaz).first }

    /// Si alguna de estas se está instalando ahora.
    func instala(_ capacidades: [CapacidadBrida]) -> Bool {
        enMarcha && porTerminar.contains { capacidades.contains($0.id) }
    }

    /// «2 de 5 listos · Descargando Krea 2 · 3 GB de 19 GB»; `nil` si no queda nada por instalar.
    var lineaAvance: String? {
        guard let todas = estado?.capacidades, let actual = porTerminar.first(where: { !$0.fase.detenida && $0.fase != .enCola })
            ?? porTerminar.first else { return nil }
        return TextosZona02b.texto("zona02b.puestaenmarcha.linea-avance", [
            FormatoNumeros.entero(todas.count - porTerminar.count), FormatoNumeros.entero(todas.count),
            actual.id.uso.titulo, PresentacionAvance.texto(actual, queda: queda(actual))])
    }

    /// Cuánto falta para terminar esa descarga, a la velocidad de ahora; `nil` si no se sabe.
    func queda(_ capacidad: EstadoPuestaEnMarcha.Capacidad) -> String? {
        guard capacidad.fase == .descarga, muestra?.id == capacidad.id, let velocidad, velocidad > 0,
              capacidad.totalBytes > capacidad.hechosBytes else { return nil }
        return PresentacionDescargas.tiempo(segundos: Double(capacidad.totalBytes - capacidad.hechosBytes) / velocidad)
    }

    private func medir() {
        guard let actual = estado?.capacidades.first(where: { $0.fase == .descarga }) else {
            (muestra, velocidad) = (nil, nil)
            return
        }
        let ahora = reloj()
        if let muestra, muestra.id == actual.id, actual.hechosBytes >= muestra.bytes {
            let segundos = ahora.timeIntervalSince(muestra.fecha)
            guard segundos >= 1 else { return }
            if actual.hechosBytes == muestra.bytes {
                // Parada: al principio puede ser una lectura suelta; después ya no hay velocidad que contar.
                guard segundos >= Self.paradaSinPlazo || velocidad == nil else { return }
                velocidad = nil
                self.muestra = (actual.id, actual.hechosBytes, ahora)
                return
            }
            let instantanea = Double(actual.hechosBytes - muestra.bytes) / segundos
            velocidad = velocidad.map { $0 * 0.7 + instantanea * 0.3 } ?? instantanea
        } else {
            velocidad = nil
        }
        muestra = (actual.id, actual.hechosBytes, ahora)
    }

    /// Al abrir la app: mira cómo quedó lo aceptado y sigue con lo que se cortó o esperaba a la red. Lo que
    /// falló por otra causa espera a la persona.
    func reanudar() async {
        await pedir { try await $0.estadoPuestaEnMarcha() }
        if estado?.estado == .pendiente, porTerminar.contains(where: \.fase.sigueSola) {
            await pedir { try await $0.seguirPuestaEnMarcha() }
        }
    }

    /// El sí de la persona a lo que está viendo. `true` si la instalación ha empezado.
    func aceptar(_ propuesta: PropuestaPuestaEnMarcha, confirmacion: ConfirmacionHumana) async -> Bool {
        guard let plan = propuesta.plan, propuesta.sePuedeAceptar else { return false }
        let empezada = await pedir { [firmador] cliente in
            let firma = try await firmador.firmar(accion: AccionFirmableBrida.puestaEnMarcha.rawValue,
                                                  huella: plan.huella, confirmacion: confirmacion)
            return try await cliente.confirmarPuestaEnMarcha(ConfirmacionPuestaEnMarcha(
                capacidades: plan.capacidades.map(\.id), rechazadas: propuesta.rechazadas.map(\.id), ligeras: propuesta.ligeras,
                licencias: propuesta.porAceptar.map(\.id), huella: plan.huella, firma: firma))
        }
        // Con el sí queda elegido dónde se guardan los modelos: las demás pantallas tienen que saberlo.
        if empezada, plan.bibliotecaPorCrear != nil { alElegirCarpeta() }
        return empezada
    }

    func continuar() async {
        await pedir { try await $0.continuarPuestaEnMarcha() }
    }

    /// Mientras algo espera sitio, vuelve a mirar cuánto falta: la persona puede estar borrando cosas en otra parte.
    func seguirElSitio(cada espera: Duration = .seconds(4)) async {
        while sinSitio {
            do { try await Task.sleep(for: espera) } catch { return }
            await mirar()
        }
    }

    /// Relee cómo está todo sin bloquear los botones. Si no contesta, se queda lo que ya se sabía.
    func mirar() async {
        guard !ocupado, let nuevo = try? await cliente.estadoPuestaEnMarcha(), !ocupado else { return }
        recibir(nuevo)
    }

    /// Quita la pausa de esas descargas y sigue. Con otra instalación en marcha, se retoma en esa misma.
    func reanudar(descargas: [String]) async {
        await pedir { cliente in
            for id in descargas { try await cliente.reanudarDescarga(id: id) }
            return try await cliente.seguirPuestaEnMarcha()
        }
    }

    /// Quita lo que no ha terminado; lo que ya funciona se queda.
    func parar() async {
        await pedir { try await $0.pararPuestaEnMarcha() }
    }

    @discardableResult
    private func pedir(_ orden: (BackendCliente) async throws -> EstadoPuestaEnMarcha) async -> Bool {
        guard !ocupado else { return false }
        ocupado = true
        defer { ocupado = false }
        do {
            recibir(try await orden(cliente))
            return true
        } catch {
            fallar(error)
            return false
        }
    }

    private func recibir(_ nuevo: EstadoPuestaEnMarcha) {
        let antes = Set(estado?.capacidades.filter { $0.fase == .lista }.map(\.id) ?? [])
        let primera = estado == nil
        estado = nuevo
        medir()
        comprobado = true
        error = nil
        let recientes = nuevo.capacidades.filter { $0.fase == .lista && !antes.contains($0.id) }.map(\.id)
        if !primera, !recientes.isEmpty { alQuedarListas(recientes) }
        if enMarcha { seguir() }
    }

    private func fallar(_ causa: any Error) {
        comprobado = true
        // El modo seguro rechaza la orden a propósito; ya lo explica su propia banda.
        error = causa as? RunnerError == .modoSeguro ? nil : ErrorLegible.presentar(causa).causa
    }

    private func seguir() {
        guard seguimiento == nil else { return }
        seguimiento = Task { [weak self, cliente, pausa] in
            var fallos = 0
            while !Task.isCancelled {
                do { try await pausa() } catch { break }
                do {
                    let nuevo = try await cliente.estadoPuestaEnMarcha()
                    fallos = 0
                    self?.recibir(nuevo)
                } catch {
                    fallos += 1
                    if fallos >= Self.fallosTolerados { self?.fallar(error) }
                }
                guard let self, self.enMarcha, fallos < Self.fallosTolerados else { break }
            }
            self?.seguimiento = nil
        }
    }
}

extension EstadoPuestaEnMarcha.Fase {
    /// Lo que se cortó a medias, o esperaba algo pasajero, sigue sin preguntar.
    var sigueSola: Bool {
        switch self {
        case let .detenida(motivo): ["red", "descarga", "aplazada", "memoria"].contains(motivo)
        case .lista: false
        case .enCola, .motor, .descarga, .preparacion, .prueba: true
        }
    }

    /// Volver a intentarlo puede cambiar algo: no lo que no cabe en este Mac ni lo que está en pausa, que se reanuda.
    var sePuedeReintentar: Bool {
        if case let .detenida(motivo) = self { !["no_cabe", "pausada"].contains(motivo) } else { true }
    }
}

extension EstadoPuestaEnMarcha.Capacidad {
    /// Sin sitio en el disco volvería a fallar: antes hay que liberarlo.
    var sePuedeReintentar: Bool { fase.sePuedeReintentar && (faltanBytes ?? 0) == 0 }
}

// MARK: - En la app

/// Algo que la persona ha pedido y todavía no tiene con qué hacerse.
struct PeticionInstalacion: Identifiable, Equatable {
    let id = UUID()
    let capacidades: [CapacidadBrida]
    /// Los usos en los que se abre con el modelo que menos ocupa ya elegido.
    var ligeras: [CapacidadBrida] = []
    /// Lo que ya se aceptó y no ha terminado, para no cambiar de modelo sin decirlo.
    var aceptadas: [EstadoPuestaEnMarcha.Capacidad] = []
}

extension AlmacenApp {
    /// El modelo más capaz que se puede ofrecer; `nil` si ya está en el inventario, venga de donde venga.
    var masCapazPorOfrecer: EstadoPuestaEnMarcha.MasCapaz? {
        puestaEnMarcha.masCapaz.flatMap { tiene(repo: $0.repo) ? nil : $0 }
    }

    /// ¿Está en el inventario, sea cual sea su revisión?
    func tiene(repo: String) -> Bool {
        inventario.valor?.contains { $0.estaEntero && $0.repo?.lowercased() == repo.lowercased() } == true
    }

    var preparacion: PreparacionPuestaEnMarcha { PreparacionPuestaEnMarcha(motores: motoresCatalogo, modelos: inventario) }

    /// «Instalar lo que falta»: abre, encima de la pantalla en la que esté, lo que hace falta para eso. Sin decir en qué usos se
    /// quiere el ligero, sigue con lo que ya se aceptó y, si no hay nada, empieza como la puesta en marcha.
    func pedirInstalacion(_ capacidades: [CapacidadBrida], ligeras: [CapacidadBrida]? = nil) {
        instalacionPedida = PeticionInstalacion(capacidades: capacidades, ligeras: ligeras ?? PropuestaPuestaEnMarcha.ligerasDeEntrada,
                                                aceptadas: ligeras == nil ? puestaEnMarcha.porTerminar : [])
    }

    /// Lo recién instalado tiene que aparecer en las pantallas que ya estaban abiertas.
    func refrescarTrasInstalar(_ capacidades: [CapacidadBrida]) {
        NotificationCenter.default.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        if capacidades.contains(.embeddings) {
            // Lo que se eligió en Documentos se añade aunque su pantalla ya no esté.
            Task { await AlmacenDocumentos(cliente: cliente, espera: .compartida).retomarCreacion() }
        }
        Task {
            await cargarInventario()
            await cargarCatalogoMotores()
            if !Set(capacidades).isDisjoint(with: [.imagen, .video, .musica]) {
                await AlmacenEstudio.compartido.cargar(forzar: true)
            }
            if !Set(capacidades).isDisjoint(with: [.tts, .clonacion, .stt]) {
                let voz = AlmacenEstudioVoz.compartido
                await voz.cargar(forzar: true)
                // Estaba elegida una plantilla que no se podía usar: se pasa a la que ya se puede.
                if voz.modelos.isEmpty { voz.elegir(modo: voz.modo) }
            }
            if capacidades.contains(.tresD) {
                let tresD = AlmacenEstudio3D.compartido
                await tresD.cargar(forzar: true)
                if !tresD.motorInstalado { tresD.empezarPorLaDisponible() }
            }
        }
    }
}
