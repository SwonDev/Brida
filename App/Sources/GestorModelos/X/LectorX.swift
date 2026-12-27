//
//  LectorX.swift — busca y lee en X con la sesión de la persona, sin guardar nada ni tocar su cuenta
//
//  Usa el navegador de Brida en su ventana apartada, de una en una y con descansos. Lo piden la sección X y, por
//  `BuzonLecturasX`, el Asistente y las novedades. Si la persona está usando el navegador, se le deja.
//
//  Qué se puede pedir (buscar, un perfil, sus publicaciones, un hilo) está adaptado de Agent-Reach (Agent Eyes, MIT)
//  y de los comandos de X, adaptados de OpenCLI (jackwener, Apache-2.0). Aquí lo hace el navegador de Brida, sin sus programas.
//

import Foundation
import GestorModelosCore
import Observation

/// Lo que el lector necesita del navegador de X. Las pruebas ponen una página inventada.
@MainActor
protocol PaginaLecturaX: AnyObject {
    var libre: Bool { get }
    var apartada: Bool { get }
    var fallo: String? { get }
    func haySesion() async -> Bool
    func abrirLectura(_ peticion: PeticionX)
    func apartar()
    func paso() async -> Data?
    func perfil() async -> Data?
    func pideEntrar() async -> Bool
    func importacionTerminada()
    func irAInicio()
    var turno: Int { get }
}

extension SesionWebX: PaginaLecturaX {}

/// Cuántas páginas de X abre Brida sola por hora, entre el lector y el completador.
@MainActor
final class CupoLecturasX {
    static let compartido = CupoLecturasX()
    static let porHora = 60

    private let ahora: () -> Date
    private var hechas: [Date] = []

    init(ahora: @escaping () -> Date = { .now }) { self.ahora = ahora }

    var quedan: Int {
        hechas.removeAll { ahora().timeIntervalSince($0) > 3_600 }
        return Self.porHora - hechas.count
    }

    func gastar() { hechas.append(ahora()) }
}

@MainActor
@Observable
final class LectorX {
    static let compartido = LectorX(pagina: SesionWebX.compartida, cupo: .compartido)

    enum Fallo: Error, Equatable {
        case sinSesion
        /// La persona tiene abierto el navegador de X, o se están trayendo sus marcadores.
        case ocupado
        /// Se han hecho muchas seguidas: X corta a quien lee demasiado.
        case descanso
        /// X no enseña nada: no hay resultados, la cuenta está protegida o la publicación se ha borrado.
        case vacia
        case estructura
        case sinRespuesta
        case pagina(String)

        var mensaje: String {
            switch self {
            case .sinSesion: TextosZona02e.t("x.lector.sin-sesion")
            case .ocupado: TextosZona02e.t("x.lector.ocupado")
            case .descanso: TextosZona02e.t("x.lector.descanso")
            case .vacia: TextosZona02e.t("x.lector.vacia")
            case .estructura: TextosZona02e.t("x.lector.estructura")
            case .sinRespuesta: TextosZona02e.t("x.lector.sin-respuesta")
            case let .pagina(causa): causa
            }
        }

        /// Cómo se llama en la respuesta del buzón.
        var codigo: String {
            switch self {
            case .sinSesion: "sin_sesion"
            case .ocupado: "ocupado"
            case .descanso: "descanso"
            case .vacia: "vacia"
            case .estructura: "estructura"
            case .sinRespuesta: "sin_respuesta"
            case .pagina: "error"
            }
        }
    }

    static let maximo = 100
    private static let pasosSinNada = 3

    private(set) var leyendo: PeticionX?

    @ObservationIgnored private let pagina: any PaginaLecturaX
    @ObservationIgnored private let pausa: Duration
    @ObservationIgnored private let plazo: Duration
    @ObservationIgnored private let turno: Duration
    @ObservationIgnored private let cupo: CupoLecturasX

    /// `pausa` entre pasos; `plazo`, lo que se espera a que X enseñe algo; `turno`, lo que se espera a que el navegador quede libre.
    init(pagina: any PaginaLecturaX, pausa: Duration = .milliseconds(700), plazo: Duration = .seconds(20),
         turno: Duration = .seconds(25), cupo: CupoLecturasX? = nil) {
        self.pagina = pagina
        self.pausa = pausa
        self.plazo = plazo
        self.turno = turno
        self.cupo = cupo ?? CupoLecturasX()
    }

    func leer(_ peticion: PeticionX, limite: Int = 20) async -> Result<LecturaX, Fallo> {
        guard await esperarTurno() else { return .failure(Task.isCancelled ? .sinRespuesta : .ocupado) }
        leyendo = peticion
        defer { leyendo = nil }
        guard cupo.quedan > 0 else { return .failure(.descanso) }
        if peticion.necesitaSesion, await !pagina.haySesion() { return .failure(.sinSesion) }
        // Mientras se miraba la sesión, la persona puede haber abierto el navegador.
        guard pagina.libre else { return .failure(.ocupado) }
        cupo.gastar()
        pagina.abrirLectura(peticion)
        pagina.apartar()
        let mio = pagina.turno
        let resultado = await recorrer(peticion, limite: min(max(1, limite), Self.maximo), mio)
        guard pagina.turno == mio else { return .failure(.ocupado) }
        if pagina.apartada { pagina.importacionTerminada() } else { pagina.irAInicio() }
        return resultado
    }

    private func esperarTurno() async -> Bool {
        let reloj = ContinuousClock(), empieza = reloj.now
        while leyendo != nil || !pagina.libre {
            guard empieza.duration(to: reloj.now) < turno, await descansar() else { return false }
        }
        return !Task.isCancelled
    }

    private func recorrer(_ peticion: PeticionX, limite: Int, _ mio: Int) async -> Result<LecturaX, Fallo> {
        let reloj = ContinuousClock()
        var ultimaNovedad = reloj.now
        var lectura = LecturaX(), vistas = Set<String>(), sinNada = 0, sinEntender = 0
        let soloPerfil = if case .perfil = peticion { true } else { false }
        let conPerfil = switch peticion { case .perfil, .publicaciones: true; case .buscar, .hilo: false }

        while !Task.isCancelled {
            guard pagina.apartada, pagina.turno == mio else { return .failure(.ocupado) }
            if let causa = pagina.fallo { return .failure(.pagina(causa)) }
            if conPerfil, lectura.perfil == nil, let perfil = await pagina.perfil().flatMap(PerfilX.init(datos:)),
               peticion.es(ruta: "/\(perfil.usuario)") {
                lectura.perfil = perfil
                ultimaNovedad = reloj.now
            }
            if soloPerfil, lectura.perfil != nil { return .success(lectura) }
            if !soloPerfil, let leido = await pagina.paso().flatMap(ValidadorCapturaX.validarPaso), peticion.es(ruta: leido.ruta) {
                sinEntender = leido.estructuraCambiada ? sinEntender + 1 : 0
                if sinEntender >= Self.pasosSinNada { return .failure(.estructura) }
                let nuevas = leido.capturas.map(\.raiz).filter { vistas.insert($0.identificador).inserted }
                lectura.publicaciones += nuevas.map { PublicacionLeidaX(captura: $0, cifras: leido.cifras[$0.identificador] ?? CifrasX()) }
                if !nuevas.isEmpty { ultimaNovedad = reloj.now }
                sinNada = nuevas.isEmpty && !leido.cargando ? sinNada + 1 : 0
                let bastan = lectura.publicaciones.count >= limite
                if bastan || (!lectura.publicaciones.isEmpty && sinNada >= Self.pasosSinNada) {
                    lectura.publicaciones = Array(lectura.publicaciones.prefix(limite))
                    return .success(lectura)
                }
            }
            if ultimaNovedad.duration(to: reloj.now) > plazo {
                if !lectura.publicaciones.isEmpty || lectura.perfil != nil { return .success(lectura) }
                if await pagina.pideEntrar() { return .failure(.sinSesion) }
                return .failure(sinNada > 0 ? .vacia : .sinRespuesta)
            }
            guard await descansar() else { break }
        }
        return .failure(.sinRespuesta)
    }

    private func descansar() async -> Bool {
        do { try await Task.sleep(for: pausa); return true } catch { return false }
    }
}
