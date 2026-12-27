//
//  CompletadorX.swift — lee en X lo que falta de una publicación: el texto de un enlace suelto o el resto de un hilo
//
//  Abre la página de la publicación en la ventana apartada del navegador, una detrás de otra y con descansos. Si la persona
//  abre el navegador, se lo deja y sigue en otro momento.
//

import Foundation
import GestorModelosCore
import Observation

/// Lo que el completador necesita del navegador de X. Las pruebas ponen una página inventada.
@MainActor
protocol PaginaPublicacionX: AnyObject {
    var libre: Bool { get }
    /// Sigue en la ventana apartada: nadie la ha abierto.
    var apartada: Bool { get }
    func abrirPublicacion(_ clave: String)
    func apartar()
    func capturar(_ identificador: String) async -> Data?
    func importacionTerminada()
    func irAInicio()
    var turno: Int { get }
}

extension SesionWebX: PaginaPublicacionX {}

@MainActor
@Observable
final class CompletadorX {
    static let compartido = CompletadorX(pagina: SesionWebX.compartida, almacen: AlmacenColeccionesX(archivo: ModeloX.archivoPorOmision),
                                         cupo: .compartido, defaults: .standard, ocupado: { ImportadorMarcadoresX.compartido.enMarcha })

    enum Resultado: Equatable {
        /// Cuántos mensajes nuevos del hilo; con 0, lo que le faltaba a la publicación, si le faltaba algo.
        case leida(nuevos: Int)
        /// X no la enseña: se ha borrado, es de una cuenta protegida o pide entrar.
        case noAparece
        case ocupado
        case fallo(String)
    }

    /// La que se está leyendo.
    private(set) var leyendo: UUID?
    /// Aumenta cada vez que se guarda algo.
    private(set) var cambios = 0

    /// Lee solas las que solo tienen el enlace. Pedirlo en una ficha funciona siempre.
    var activo: Bool { didSet { defaults?.set(activo, forKey: Self.claveActivo) } }
    static let claveActivo = "x.completar.solas"

    /// Lo que deja libre del cupo para lo que pidan la persona o el Asistente.
    private static let reserva = 20
    @ObservationIgnored private let pagina: any PaginaPublicacionX
    @ObservationIgnored private let almacen: AlmacenColeccionesX
    @ObservationIgnored private let cupo: CupoLecturasX
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let ocupado: () -> Bool
    @ObservationIgnored private let pausa: Duration
    @ObservationIgnored private let plazo: Duration
    /// Las que ya se han intentado desde que se abrió Brida: no se insiste con una que X no enseña.
    @ObservationIgnored private var intentadas = Set<String>()
    @ObservationIgnored private var ronda: Task<Void, Never>?
    /// Sin cupo se deja; al rato se sigue con lo que quede.
    @ObservationIgnored private var luego: Task<Void, Never>?
    private static let descanso = Duration.seconds(600)

    init(pagina: any PaginaPublicacionX, almacen: AlmacenColeccionesX, cupo: CupoLecturasX? = nil, defaults: UserDefaults? = nil,
         ocupado: @escaping () -> Bool = { false },
         pausa: Duration = .seconds(6), plazo: Duration = .seconds(15)) {
        self.pagina = pagina
        self.almacen = almacen
        self.cupo = cupo ?? CupoLecturasX()
        self.defaults = defaults
        activo = defaults?.object(forKey: Self.claveActivo) as? Bool ?? true
        self.ocupado = ocupado
        self.pausa = pausa
        self.plazo = plazo
    }

    /// Lee en segundo plano las que solo tienen el enlace.
    @discardableResult
    func completar(_ elementos: [ElementoX]) -> Task<Void, Never>? {
        guard activo else { return nil }
        guard ronda == nil else { return ronda }
        let faltan = elementos.filter { $0.soloEnlace && !intentadas.contains($0.raiz.identificador) }
        guard !faltan.isEmpty else { return nil }
        guard cupo.quedan > Self.reserva else { seguirLuego(); return nil }
        let nueva = Task {
            for elemento in faltan {
                guard activo, cupo.quedan > Self.reserva, await leer(elemento) != .ocupado else { break }
                do { try await Task.sleep(for: pausa) } catch { break }
            }
            ronda = nil
            if cupo.quedan <= Self.reserva { seguirLuego() }
        }
        ronda = nueva
        return nueva
    }

    private func seguirLuego() {
        luego?.cancel()
        luego = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.descanso)
                if let quedan = try await self?.almacen.todos() { self?.completar(quedan) }
            } catch { /* Se cancela al volver a empezar, o la sección ya dice por qué no se lee el archivo. */ }
        }
    }

    /// Lee la página de una publicación y guarda lo que traiga de nuevo.
    func leer(_ elemento: ElementoX) async -> Resultado {
        guard leyendo == nil, pagina.libre, !ocupado() else { return .ocupado }
        leyendo = elemento.id
        defer { leyendo = nil }
        cupo.gastar()
        pagina.abrirPublicacion(elemento.raiz.urlCanonica)
        pagina.apartar()
        let mio = pagina.turno
        let id = elemento.raiz.identificador
        let reloj = ContinuousClock(), empieza = reloj.now
        var captura: CapturaX?
        while captura == nil, empieza.duration(to: reloj.now) < plazo {
            do { try await Task.sleep(for: min(pausa, .milliseconds(700))) } catch { break }
            guard pagina.turno == mio else { return .ocupado }
            guard pagina.apartada else {
                // La persona ha abierto el navegador: se le deja en su inicio y no en esta publicación.
                pagina.irAInicio()
                return .ocupado
            }
            captura = await pagina.capturar(id).flatMap(Self.leida)
        }
        // La primera respuesta puede llegar antes que el resto del hilo.
        if captura != nil {
            do { try await Task.sleep(for: min(pausa, .milliseconds(1_500))) } catch { /* Vale lo ya leído. */ }
            if let segunda = await pagina.capturar(id).flatMap(Self.leida) { captura = segunda }
        }
        guard pagina.turno == mio else { return .ocupado }
        if pagina.apartada { pagina.importacionTerminada() }
        intentadas.insert(id)
        guard let captura else { return .noAparece }
        do {
            let resultado = try await almacen.completar(captura)
            guard case let .actualizado(_, nuevos) = resultado else { return .leida(nuevos: 0) }
            cambios += 1
            return .leida(nuevos: nuevos)
        } catch {
            return .fallo(ModeloX.causa(de: error))
        }
    }

    private static func leida(_ datos: Data) -> CapturaX? {
        do {
            guard case let .success(captura) = ValidadorCapturaX.validar(try JSONSerialization.jsonObject(with: datos)) else { return nil }
            return captura
        } catch {
            return nil
        }
    }
}
