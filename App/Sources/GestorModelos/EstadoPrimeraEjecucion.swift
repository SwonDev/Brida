import Foundation
import GestorModelosCore
import Observation
import SwiftUI

/// Estado persistente de la comprobación inicial; abrir Ayuda permite repetirla.
@Observable
@MainActor
final class EstadoPrimeraEjecucion {
    static let claveCompletada = "primeraEjecucion.comprobacionesMostradas"

    static let claveOfertaDescartada = "primeraEjecucion.modeloDescartado"
    static let claveOfertaVista = "primeraEjecucion.modeloOfrecido"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var mostrar: Bool
    /// El modelo más capaz del que la persona ya decidió: dijo «Ahora no» o llegó a tenerlo. No se le vuelve a ofrecer.
    private var ofertaDescartada: String?
    private(set) var revision = UUID()
    private(set) var repeticiones = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mostrar = !defaults.bool(forKey: Self.claveCompletada)
        ofertaDescartada = defaults.string(forKey: Self.claveOfertaDescartada)
    }

    func ofrece(_ repo: String) -> Bool { ofertaDescartada != repo }

    /// El modelo más capaz que toca ofrecer, en Inicio o en el resumen de la puesta en marcha.
    func oferta(de almacen: AlmacenApp) -> EstadoPuestaEnMarcha.MasCapaz? {
        almacen.masCapazPorOfrecer.flatMap { ofrece($0.repo) ? $0 : nil }
    }

    /// Recuerda cuál se ofreció y, en cuanto se tiene, lo da por decidido: si luego se borra no se insiste. Una descarga que
    /// falla no cuenta.
    func seguirOferta(de almacen: AlmacenApp) {
        if let repo = almacen.puestaEnMarcha.masCapaz?.repo { defaults.set(repo, forKey: Self.claveOfertaVista) }
        if let vista = defaults.string(forKey: Self.claveOfertaVista), ofrece(vista), almacen.tiene(repo: vista) { descartar(vista) }
    }

    func descartar(_ repo: String) {
        ofertaDescartada = repo
        defaults.set(repo, forKey: Self.claveOfertaDescartada)
    }

    func marcarPrimeraVezPresentada() {
        defaults.set(true, forKey: Self.claveCompletada)
    }

    func repetirDesdeAyuda() {
        mostrar = true
        repeticiones += 1
        revision = UUID()
    }

    func ocultar() {
        mostrar = false
        defaults.set(true, forKey: Self.claveCompletada)
    }
}

enum EstadoComprobacionInicial: Equatable {
    case comprobando
    case correcto(String)
    case aviso(String)
    case error(String)

    var etiqueta: String {
        switch self {
        case .comprobando: TextosZona02a.t("zona02a.estadoprimeraejecucionswift.005")
        case .correcto(let texto), .aviso(let texto), .error(let texto): texto
        }
    }

    /// Lo que ya está bien no necesita que nadie lo diagnostique.
    var pideAyuda: Bool {
        switch self {
        case .comprobando, .correcto: false
        case .aviso, .error: true
        }
    }

    var icono: IconoBrida {
        switch self {
        case .comprobando: .enCurso
        case .correcto: .aplicado
        case .aviso: .aviso
        case .error: .error
        }
    }

    var color: Color {
        switch self {
        case .comprobando: Estilo.estadoDesconocido
        case .correcto: Estilo.estadoActivo
        case .aviso: Estilo.estadoTrabajando
        case .error: Estilo.estadoError
        }
    }

    var valorAccesible: String {
        switch self {
        case .comprobando: TextosZona02a.t("zona02a.estadoprimeraejecucionswift.001")
        case .correcto(let texto): TextosZona02a.t("zona02a.estadoprimeraejecucionswift.002", String(describing: (texto)))
        case .aviso(let texto): TextosZona02a.t("zona02a.estadoprimeraejecucionswift.003", String(describing: (texto)))
        case .error(let texto): TextosZona02a.t("zona02a.estadoprimeraejecucionswift.004", String(describing: (texto)))
        }
    }
}
