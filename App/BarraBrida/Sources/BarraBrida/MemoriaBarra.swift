//
//  MemoriaBarra.swift — opciones de contexto con el mismo modelo que
//  `capacidad`
//
//  `estado.opciones_contexto` delega en `memoria.opciones_contexto`: techos del
//  perfil de hardware, margen por presión, modelo medido o estimado del modelo
//  y la escalera de contextos. Se reproduce aquí, sin escribir nada, para que
//  el panel enseñe exactamente las opciones que ofrece el menú actual.
//

import Foundation
import GestorModelosCore

public struct PerfilHardwareBarra: Sendable, Equatable {
    public let ramGib: Double
    public let techoGib: Double
    public let wiredReposoGib: Double

    /// El perfil que escribe el servicio, con el techo que vale ahora: el límite de la gráfica (`iogpu.wired_limit_mb`) se
    /// puede cambiar sin reiniciar. La misma cuenta que `hardware.techos`.
    public static func leer(_ url: URL, ramActual: Double, limiteGraficaGib: Double? = nil) -> PerfilHardwareBarra {
        let datos = JSONBarra.leer(url) as? [String: Any]
        let suyo = JSONBarra.doble(datos?["ram_gib"]).map { abs($0 - ramActual) < 0.01 } ?? false
        let reposo = JSONBarra.doble(datos?["wired_reposo_gib"]) ?? MemoriaBarra.redondear(6 * min(1, ramActual / 32), 1)
        let grafica = limiteGraficaGib ?? (suyo ? JSONBarra.doble(datos?["tope_gpu_gib"]) : nil)
        return PerfilHardwareBarra(
            ramGib: ramActual,
            techoGib: MemoriaBarra.redondear(min(ramActual * 19.5 / 24.0, grafica.map { $0 + reposo } ?? .infinity), 1),
            wiredReposoGib: reposo)
    }

    /// `memoria.margen_sistema_gib`: lo que se deja a las apps según la presión y el perfil de rendimiento.
    public static func margenSistema(presion: Int?, perfil: String? = nil, ramGib: Double) -> Double {
        let base = switch presion {
        case nil, 1: 8.0
        case 4: 20.0
        default: 12.0
        }
        let extra = switch perfil {
        case "economico": 8.0
        case "maximo": -4.0
        default: 0.0
        }
        return (base + extra) * min(1, ramGib / 40)
    }

    /// `memoria.presupuesto_gib`: lo que caben los modelos entre todos, la misma cifra que enseña la app.
    public func paraModelosGib(perfil: String?) -> Double {
        max(0, techoGib - wiredReposoGib - Self.margenSistema(presion: 1, perfil: perfil, ramGib: ramGib))
    }
}

public enum MemoriaBarra {
    public static let escalera: [Int] = [4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576]
    public static let tamanosContexto: [Int] = [131072, 262144, 524288, 1048576]

    struct ModeloMemoria: Sendable, Equatable {
        var baseGib: Double?
        var kvKibPorToken: Double
        var picoGib: Double?
    }

    struct Punto: Sendable, Equatable {
        let contexto: Int
        let huellaGib: Double
        let picoGib: Double?
    }

    /// Opciones reales de contexto para un modelo. Devuelve `[]` si el modelo
    /// no tiene pesos conocidos, como hace el backend.
    public static func opcionesContexto(spec: SpecBarra, perfil: PerfilHardwareBarra, presion: Int?,
                                        rendimiento: String? = nil,
                                        memoria: [String: Any], wiredMedido: [String: Any]) -> [Int] {
        let disponible = perfil.techoGib - perfil.wiredReposoGib
            - PerfilHardwareBarra.margenSistema(presion: presion, perfil: rendimiento, ramGib: perfil.ramGib)
        let modelo = modeloMemoria(spec: spec, memoria: memoria, wiredMedido: wiredMedido)
        guard modelo.baseGib != nil else { return [] }
        let maximo = spec.contextoMax ?? spec.contexto ?? 0
        return tamanosContexto.filter { contexto in
            guard contexto <= maximo else { return false }
            guard let gib = gib(modelo, contexto: contexto) else { return false }
            return gib <= disponible
        }
    }

    /// `memoria.en_reposo` y `memoria.al_usar_gib`: si el modelo ha soltado sus pesos hasta que se use, y lo que ocupará al contestar.
    static func enReposo(spec: SpecBarra, ocupaGib: Double?, trabajando: Bool, reservadoGib: Double?,
                         memoria: [String: Any], wiredMedido: [String: Any]) -> MemoriaEnReposo? {
        guard let ocupaGib, !trabajando, let pesos = spec.pesosGib, pesos > 0, ocupaGib < pesos / 2 else { return nil }
        let conAlgo: (Double?) -> Double? = { $0.flatMap { $0 > 0 ? $0 : nil } }
        let alUsar = conAlgo(reservadoGib) ?? conAlgo(spec.topePropioGib)
            ?? gib(modeloMemoria(spec: spec, memoria: memoria, wiredMedido: wiredMedido), contexto: spec.contexto ?? 32768)
        return MemoriaEnReposo(enReposo: true, ahoraGib: ocupaGib, alUsarGib: alUsar.map { redondear(max($0, ocupaGib), 1) })
    }

    /// `memoria.tope_propio_gib` de la ficha del catálogo.
    static func topePropio(_ spec: [String: Any], ramGib: Double = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824) -> Double? {
        switch JSONBarra.texto(spec["motor"]) {
        case "splash":
            return tamanoGib(JSONBarra.texto(spec["max_memoria"]) ?? "40G")
        case "omlx":
            if let guardia = JSONBarra.doble(spec["guardia_gb"]), guardia > 0 { return guardia.rounded(.towardZero) }
            return max(16, min(ramGib * 0.75, (JSONBarra.doble(spec["pesos_gib"]) ?? 16) * 1.5 + 76)).rounded(.towardZero)
        default: return nil
        }
    }

    /// Los GiB de un tamaño como lo lee Splash («64G», «900M»); nil si es «auto» o no se entiende.
    private static func tamanoGib(_ texto: String) -> Double? {
        guard let m = texto.trimmingCharacters(in: .whitespaces).uppercased().wholeMatch(of: /([0-9]+(?:\.[0-9]+)?)([KMG])(?:I?B)?/),
              let cifra = Double(m.1) else { return nil }
        return cifra * (m.2 == "G" ? 1 : m.2 == "M" ? 1 / 1024 : 1 / 1_048_576)
    }

    static func modeloMemoria(spec: SpecBarra, memoria: [String: Any], wiredMedido: [String: Any]) -> ModeloMemoria {
        let motor = spec.motorActual ?? ""
        let registro = ((memoria[spec.id] as? [String: Any])?[motor] as? [String: Any]) ?? [:]
        let puntos = puntosDe(registro)
        if let medido = ajustar(puntos) { return medido }
        let previa = spec.medir ? JSONBarra.doble(wiredMedido[spec.id]) : nil
        var estimado = estimar(spec: spec, medidaPrevia: previa)
        let validos = puntos.filter { $0.huellaGib > 0 }
        if !validos.isEmpty, estimado.baseGib != nil {
            let kv = estimado.kvKibPorToken
            let base = max(estimado.baseGib ?? 0,
                           validos.map { $0.huellaGib - Double($0.contexto) * kv / 1_048_576 }.max() ?? 0)
            estimado.baseGib = redondear(base, 3)
            estimado.picoGib = redondear(max(estimado.picoGib ?? 0, exceso(validos, base: base, kvKib: kv)), 3)
        }
        return estimado
    }

    static func estimar(spec: SpecBarra, medidaPrevia: Double?) -> ModeloMemoria {
        guard let pesos = spec.pesosGib else {
            return ModeloMemoria(baseGib: nil, kvKibPorToken: spec.kvKibPorToken ?? 32, picoGib: nil)
        }
        let kv = spec.kvKibPorToken ?? 32
        var base = pesos + 1.5 + 0.05 * pesos
        let pico = max(0.5, 0.03 * pesos)
        let contexto = spec.contexto ?? 32768
        if let medidaPrevia, medidaPrevia > base + Double(contexto) * kv / 1_048_576 {
            base = medidaPrevia - Double(contexto) * kv / 1_048_576
        }
        return ModeloMemoria(baseGib: redondear(base, 3), kvKibPorToken: kv, picoGib: redondear(pico, 3))
    }

    static func ajustar(_ puntos: [Punto]) -> ModeloMemoria? {
        let xs = puntos.filter { $0.huellaGib > 0 }.map { (Double($0.contexto), $0.huellaGib) }
        let picos = puntos.compactMap(\.picoGib)
        let contextos = Set(xs.map { $0.0 })
        guard contextos.count >= 2, !picos.isEmpty else { return nil }
        let validos = puntos.filter { $0.huellaGib > 0 }
        let n = Double(xs.count)
        let mx = xs.reduce(0) { $0 + $1.0 } / n
        let my = xs.reduce(0) { $0 + $1.1 } / n
        let sxx = xs.reduce(0) { $0 + pow($1.0 - mx, 2) }
        var pendiente = sxx != 0 ? xs.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / sxx : 0
        pendiente = max(pendiente, 0)
        var base = my - pendiente * mx
        base += max(0, (xs.map { $0.1 - (base + pendiente * $0.0) }.max() ?? 0))
        return ModeloMemoria(baseGib: redondear(base, 3),
                             kvKibPorToken: redondear(pendiente * 1_048_576, 2),
                             picoGib: redondear(exceso(validos, base: base, kvKib: pendiente * 1_048_576), 3))
    }

    /// Lo observado que la base y el contexto no explican. Un motor que reserva el contexto con la primera petición enseña
    /// un pico enorme que es ese mismo contexto: no se cuenta dos veces.
    private static func exceso(_ puntos: [Punto], base: Double, kvKib: Double) -> Double {
        max(0, puntos.map { $0.huellaGib + ($0.picoGib ?? 0) - (base + Double($0.contexto) * kvKib / 1_048_576) }.max() ?? 0)
    }

    static func gib(_ modelo: ModeloMemoria, contexto: Int) -> Double? {
        guard let base = modelo.baseGib else { return nil }
        return redondear(base + Double(contexto) * modelo.kvKibPorToken / 1_048_576 + (modelo.picoGib ?? 0), 2)
    }

    private static func puntosDe(_ registro: [String: Any]) -> [Punto] {
        (registro["puntos"] as? [Any] ?? []).compactMap { valor in
            guard let d = valor as? [String: Any],
                  let contexto = JSONBarra.entero(d["contexto"]),
                  let huella = JSONBarra.doble(d["huella_gib"]) else { return nil }
            return Punto(contexto: contexto, huellaGib: huella, picoGib: JSONBarra.doble(d["pico_gib"]))
        }
    }

    static func redondear(_ valor: Double, _ decimales: Int) -> Double {
        let factor = pow(10.0, Double(decimales))
        return (valor * factor).rounded() / factor
    }
}

private func redondear(_ valor: Double, _ decimales: Int) -> Double {
    MemoriaBarra.redondear(valor, decimales)
}
