//
//  UtilidadAvisosMac.swift — disco casi lleno, memoria apurada, calor y batería baja
//
//  No hay temporizador propio: se mide al encenderla, al abrir la barra y en la pasada que la barra ya da. Lo que va mal se
//  dice con dos palabras en la barra de menús, una vez: al verlo se quita, y no vuelve salvo que empeore o pase una hora bien.
//

import Foundation
import Observation
import SwiftUI

enum AvisoMac: String, CaseIterable, Sendable {
    case disco, memoria, calor, bateria
}

enum GravedadAviso: Int, Sendable, Comparable {
    case aviso = 1
    case critico = 2

    static func < (izquierda: GravedadAviso, derecha: GravedadAviso) -> Bool { izquierda.rawValue < derecha.rawValue }
    var tono: TonoEstadoBarra { self == .critico ? .error : .trabajando }
}

struct AvisoActivo: Equatable, Sendable, Identifiable {
    let tipo: AvisoMac
    let gravedad: GravedadAviso
    var id: AvisoMac { tipo }
}

enum UmbralesAvisos {
    /// La memoria elevada tiene que durar esto para avisar.
    static let memoriaSostenida: TimeInterval = 300
    /// Con más tiempo entre dos medidas, el Mac ha dormido: no se sabe qué pasó en medio.
    static let huecoEntreMedidas: TimeInterval = 120
    static let bateriaAviso = 0.20
    static let bateriaCritico = 0.10
    /// Lo que un aviso ya visto tiene que pasar sin darse para volver a salir.
    static let descanso: TimeInterval = 3600

    /// Un 10 % del disco, con un tope: en uno de 8 TB serían 800 GB, y ahí no falta sitio.
    static func disco(_ gravedad: GravedadAviso, total: Int64) -> Int64 {
        gravedad == .critico ? min(total / 20, 15_000_000_000) : min(total / 10, 50_000_000_000)
    }
}

/// Lo que se enseña en la barra de menús. `nil` lo quita.
@MainActor
protocol AvisoEnBarra: AnyObject {
    var alPulsar: (() -> Void)? { get set }
    func poner(_ avisos: [AvisoActivo])
}

@MainActor
final class AvisoEnBarraSistema: AvisoEnBarra {
    private let elemento = ElementoAvisoBarra()
    private var puestos: [AvisoActivo] = []
    var alPulsar: (() -> Void)? {
        get { elemento.alPulsar }
        set { elemento.alPulsar = newValue }
    }

    func poner(_ avisos: [AvisoActivo]) {
        guard avisos != puestos else { return }
        puestos = avisos
        guard let mayor = avisos.map(\.gravedad).max() else { return elemento.quitar() }
        let frases = avisos.map(UtilidadAvisosMac.textoCorto).joined(separator: "\n")
        elemento.poner(avisos.count == 1 ? TextosAvisosMac.t("avisos.\(avisos[0].tipo.rawValue).titulo") : TextosAvisosMac.t("avisos.estado.varios", avisos.count),
                       color: mayor == .critico ? .systemRed : .systemOrange, ayuda: frases, voz: frases)
    }
}

@MainActor
@Observable
final class UtilidadAvisosMac: UtilidadBarra {
    let id = IdUtilidadBarra.avisosMac
    private(set) var medida: MedidaAvisos?
    private(set) var avisos: [AvisoActivo] = []
    /// Cuánto lleva la memoria apurada, hasta la última medida.
    private(set) var memoriaApurada: TimeInterval?

    /// Un aviso desde que sale hasta que se olvida.
    private struct Episodio { var gravedad: GravedadAviso; var ultimaVez: Date; var visto = false }
    @ObservationIgnored private var episodios: [AvisoMac: Episodio] = [:]
    @ObservationIgnored private var apuradaDesde: Date?
    @ObservationIgnored private var ultimaMedida: Date?
    @ObservationIgnored private var mirada = MiradaUtilidad.nadie
    @ObservationIgnored private let fuente: any FuenteAvisos
    @ObservationIgnored private let enBarra: any AvisoEnBarra
    @ObservationIgnored private let ahora: @MainActor () -> Date
    @ObservationIgnored private var enMarcha = false

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(fuente: FuenteAvisosSistema(), enBarra: AvisoEnBarraSistema(), abrir: entorno.mostrar)
    }

    init(fuente: any FuenteAvisos, enBarra: any AvisoEnBarra, abrir: @escaping @MainActor () -> Void = {}, ahora: @escaping @MainActor () -> Date = { Date() }) {
        self.fuente = fuente
        self.enBarra = enBarra
        self.ahora = ahora
        enBarra.alPulsar = { [weak self] in
            self?.darPorVistos()
            abrir()
        }
    }

    var descripcion: String { TextosAvisosMac.t("avisos.descripcion") }

    var tono: TonoEstadoBarra {
        guard let mayor = avisos.map(\.gravedad).max() else { return medida == nil ? .desconocido : .activo }
        return mayor.tono
    }

    var estado: String {
        guard medida != nil else { return TextosAvisosMac.t("avisos.midiendo") }
        guard !avisos.isEmpty else { return TextosAvisosMac.t("avisos.estado.sin-avisos") }
        if avisos.count == 1, let unico = avisos.first { return Self.textoCorto(unico) }
        return TextosAvisosMac.t("avisos.estado.varios", avisos.count)
    }

    func aviso(_ tipo: AvisoMac) -> AvisoActivo? { avisos.first { $0.tipo == tipo } }

    static func textoCorto(_ aviso: AvisoActivo) -> String {
        TextosAvisosMac.t("avisos.corto.\(aviso.tipo.rawValue).\(aviso.gravedad == .critico ? "critico" : "aviso")")
    }

    // MARK: Vida

    func arrancar() {
        enMarcha = true
        medir()
    }

    func parar() {
        enMarcha = false
        medida = nil
        avisos = []
        memoriaApurada = nil
        apuradaDesde = nil
        ultimaMedida = nil
        episodios = [:]
        enBarra.poner([])
    }

    func pasada() {
        guard enMarcha else { return }
        medir()
    }

    func mirar(_ mirada: MiradaUtilidad) {
        self.mirada = mirada
        guard enMarcha, mirada != .nadie else { return }
        medir()
    }

    func pantalla() -> AnyView { AnyView(VistaAvisosMac(utilidad: self)) }

    // MARK: Medir

    private func medir() {
        let nueva = fuente.medir(), fecha = ahora()
        if let ultima = ultimaMedida, fecha.timeIntervalSince(ultima) > UmbralesAvisos.huecoEntreMedidas { apuradaDesde = nil }
        ultimaMedida = fecha
        apuradaDesde = (nueva.memoria?.presion ?? 1) >= 2 ? apuradaDesde ?? fecha : nil
        memoriaApurada = apuradaDesde.map(fecha.timeIntervalSince)
        medida = nueva
        avisos = Self.calcular(nueva, memoriaApurada: memoriaApurada ?? 0)
        anunciar(fecha)
    }

    private func anunciar(_ fecha: Date) {
        episodios = episodios.filter { fecha.timeIntervalSince($0.value.ultimaVez) < UmbralesAvisos.descanso }
        for aviso in avisos {
            var episodio = episodios[aviso.tipo] ?? Episodio(gravedad: aviso.gravedad, ultimaVez: fecha)
            if aviso.gravedad > episodio.gravedad { episodio = Episodio(gravedad: aviso.gravedad, ultimaVez: fecha) }
            episodio.ultimaVez = fecha
            episodios[aviso.tipo] = episodio
        }
        if mirada != .nadie { return darPorVistos() }
        enBarra.poner(avisos.filter { episodios[$0.tipo]?.visto == false })
    }

    private func darPorVistos() {
        for aviso in avisos { episodios[aviso.tipo]?.visto = true }
        enBarra.poner([])
    }

    static func calcular(_ medida: MedidaAvisos, memoriaApurada: TimeInterval) -> [AvisoActivo] {
        func gravedad(critico: Bool, aviso: Bool) -> GravedadAviso? { critico ? .critico : aviso ? .aviso : nil }
        let deCadaUno: [(AvisoMac, GravedadAviso?)] = [
            (.disco, medida.disco.flatMap { disco in
                func menos(_ gravedad: GravedadAviso) -> Bool { disco.libreBytes < UmbralesAvisos.disco(gravedad, total: disco.totalBytes) }
                return gravedad(critico: menos(.critico), aviso: menos(.aviso))
            }),
            (.memoria, medida.memoria.flatMap {
                gravedad(critico: $0.presion >= 4, aviso: $0.presion >= 2 && memoriaApurada >= UmbralesAvisos.memoriaSostenida)
            }),
            (.calor, gravedad(critico: medida.termico == .critical, aviso: medida.termico == .serious)),
            (.bateria, medida.bateria.flatMap {
                $0.enchufada ? nil : gravedad(critico: $0.nivel <= UmbralesAvisos.bateriaCritico, aviso: $0.nivel <= UmbralesAvisos.bateriaAviso)
            }),
        ]
        return deCadaUno.compactMap { tipo, gravedad in gravedad.map { AvisoActivo(tipo: tipo, gravedad: $0) } }
    }
}

enum TextosAvisosMac: TextosDeUtilidad {
    static let tabla = "UtilidadAvisosMac"
}
