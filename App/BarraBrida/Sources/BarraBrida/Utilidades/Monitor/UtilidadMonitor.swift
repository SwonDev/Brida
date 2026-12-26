//
//  UtilidadMonitor.swift — cómo va el Mac, ahora y en la última hora
//
//  Mide cada 2 s solo mientras alguien mira. El resto del tiempo aprovecha la pasada que la barra ya da, para que la gráfica
//  de la última hora tenga puntos sin un temporizador más.
//

import Foundation
import GestorModelosCore
import IOKit.ps
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadMonitor: UtilidadBarra {
    let id = IdUtilidadBarra.monitor
    private(set) var muestra: MuestraMonitor?
    private(set) var horas: [Serie: HoraMonitor] = [:]
    /// `nil` hasta la primera medida.
    private(set) var consumos: [ConsumoPrograma]?
    private(set) var termico = ProcessInfo.processInfo.thermalState
    private(set) var bateria: BateriaMonitor?
    var gasto = GastoMonitor.procesador {
        didSet { if gasto != oldValue { recontar() } }
    }

    enum Serie: CaseIterable, Sendable { case procesador, grafica, memoria, red, disco }

    @ObservationIgnored let encendidoDesde: Date?
    @ObservationIgnored private let fuente: any FuenteMonitor
    @ObservationIgnored private let programas: any FuenteProgramas
    @ObservationIgnored private let leerBateria: @MainActor () -> BateriaMonitor?
    @ObservationIgnored private let ahora: @MainActor () -> Date
    @ObservationIgnored private var ultimos: ContadoresMonitor?
    /// Desde dónde se cuenta el siguiente punto de la última hora.
    @ObservationIgnored private var inicioDelPunto: ContadoresMonitor?
    @ObservationIgnored private var fotos: (antes: FotoProcesos, ahora: FotoProcesos)?
    @ObservationIgnored private var ritmo: Task<Void, Never>?
    @ObservationIgnored private var mirada = MiradaUtilidad.nadie
    static let cadencia: Duration = .seconds(2)
    /// Cada punto de la última hora mide el mismo rato, el de la pasada de la barra. Con los ratos de 2 s de cuando se mira,
    /// abrir el panel dibujaría un pico que no ha existido.
    static let ratoDelPunto: TimeInterval = 14

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(fuente: FuenteMonitorSistema(), programas: FuenteProgramasSistema())
    }

    init(fuente: any FuenteMonitor, programas: any FuenteProgramas, leerBateria: @escaping @MainActor () -> BateriaMonitor? = BateriaMonitor.leer,
         ahora: @escaping @MainActor () -> Date = { Date() }) {
        self.fuente = fuente
        self.programas = programas
        self.leerBateria = leerBateria
        self.ahora = ahora
        encendidoDesde = fuente.encendidoDesde()
    }

    var descripcion: String { TextosMonitor.t("monitor.descripcion") }

    var estado: String {
        muestra?.procesador.map { TextosMonitor.t("monitor.estado", FormatoNumeros.porcentaje($0, decimales: 0...0)) } ?? TextosMonitor.t("monitor.midiendo")
    }

    func arrancar() { medir() }

    func parar() {
        ritmo?.cancel()
        ritmo = nil
        mirada = .nadie
        muestra = nil
        ultimos = nil
        inicioDelPunto = nil
        horas = [:]
        dejarProgramas()
    }

    /// Mirándolo ya se mide cada 2 s: la pasada sobraría.
    func pasada() { if ritmo == nil { medir() } }

    func mirar(_ nueva: MiradaUtilidad) {
        mirada = nueva
        if nueva != .pantalla { dejarProgramas() }
        guard nueva != .nadie else {
            ritmo?.cancel()
            ritmo = nil
            return
        }
        guard ritmo == nil else { return }
        ritmo = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                medir()
                if mirada == .pantalla { await medirProgramas() }
                try? await Task.sleep(for: Self.cadencia, tolerance: .milliseconds(200))
            }
        }
    }

    func filaPropia() -> AnyView? { AnyView(FilaMonitor(monitor: self)) }
    func pantalla() -> AnyView { AnyView(VistaMonitor(monitor: self)) }

    // MARK: Medir

    func medir() {
        let nuevos = fuente.contadores()
        defer { ultimos = nuevos }
        termico = ProcessInfo.processInfo.thermalState
        bateria = leerBateria()
        if let ultimos, let nueva = MuestraMonitor(de: ultimos, a: nuevos) { muestra = nueva }
        apuntarEnLaHora(nuevos)
    }

    private func apuntarEnLaHora(_ nuevos: ContadoresMonitor) {
        guard let inicio = inicioDelPunto else { return inicioDelPunto = nuevos }
        guard nuevos.instante - inicio.instante >= Self.ratoDelPunto, let nueva = MuestraMonitor(de: inicio, a: nuevos) else { return }
        inicioDelPunto = nuevos
        let fecha = ahora()
        anotar(.procesador, nueva.procesador, fecha)
        anotar(.grafica, nueva.grafica, fecha)
        anotar(.memoria, nueva.memoria.map { Double($0.usada) / Double(max(1, $0.total)) }, fecha)
        anotar(.red, nueva.red?.total, fecha)
        anotar(.disco, nueva.disco?.total, fecha)
    }

    private func anotar(_ serie: Serie, _ valor: Double?, _ fecha: Date) {
        if let valor { horas[serie, default: HoraMonitor()].anotar(valor, ahora: fecha) }
    }

    func linea(_ serie: Serie) -> [Double?] {
        let hora = horas[serie] ?? HoraMonitor()
        return serie == .red || serie == .disco ? hora.serieRelativa(ahora: ahora()) : hora.serie(ahora: ahora())
    }

    // MARK: Programas

    private func medirProgramas() async {
        let nueva = await Task.detached(priority: .userInitiated) { [programas] in programas.foto() }.value
        guard mirada == .pantalla else { return }
        if let anterior = fotos?.ahora { fotos = (anterior, nueva) } else { fotos = (nueva, nueva) }
        await contar()
    }

    /// Al cambiar de procesador a energía se usan las fotos que ya hay: no hace falta esperar a la siguiente.
    private func recontar() { Task { await contar() } }

    private func contar() async {
        guard let fotos else { return }
        let pedido = gasto
        // Con una sola foto no se sabe qué ha gastado nadie; la memoria sí.
        guard pedido == .memoria || fotos.antes.instante < fotos.ahora.instante else { return consumos = nil }
        let nuevos = await Task.detached(priority: .userInitiated) { [programas] in
            RepartoGasto.consumos(pedido, de: fotos.antes, a: fotos.ahora, fuente: programas, nucleos: ProcessInfo.processInfo.activeProcessorCount)
        }.value
        if mirada == .pantalla, pedido == gasto { consumos = nuevos }
    }

    private func dejarProgramas() {
        fotos = nil
        consumos = nil
    }
}

struct BateriaMonitor: Equatable, Sendable {
    let nivel: Double
    let enchufada: Bool

    @MainActor
    static func leer() -> BateriaMonitor? {
        guard let interna = EnergiaSistema.interna(), let queda = interna[kIOPSCurrentCapacityKey] as? Int,
              let maxima = interna[kIOPSMaxCapacityKey] as? Int, maxima > 0 else { return nil }
        return BateriaMonitor(nivel: Double(queda) / Double(maxima), enchufada: interna[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
}

enum TextosMonitor: TextosDeUtilidad {
    static let tabla = "UtilidadMonitor"
}
