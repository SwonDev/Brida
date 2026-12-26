//
//  TiempoPrevisto.swift — cuánto tardará una creación, según otra ya medida
//
//  Solo hay cifra si el mismo modelo ya se ha medido con la misma plantilla: primero, en este Mac; si no, la medida que
//  trae la plantilla, con los núcleos de GPU de este Mac. Sin ninguna de las dos no se supone nada.
//

import Foundation
import IOKit

/// El chip y los núcleos de GPU de los que depende el tiempo.
public struct EquipoGrafico: Equatable, Sendable {
    public let chip: String?
    public let nucleosGPU: Int?

    public init(chip: String?, nucleosGPU: Int?) {
        self.chip = chip
        self.nucleosGPU = nucleosGPU
    }

    /// Se lee una vez: no cambia con la app abierta.
    public static let actual = EquipoGrafico(chip: SysctlSistema().cadena("machdep.cpu.brand_string"), nucleosGPU: leerNucleosGPU())

    /// «Apple M5 Max» → 5. Entre generaciones cambia la GPU, no solo cuántos núcleos tiene.
    var generacion: Int? {
        guard let chip, let marca = chip.firstMatch(of: /\bM(\d+)\b/) else { return nil }
        return Int(marca.1)
    }

    private static func leerNucleosGPU() -> Int? {
        let servicio = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard servicio != 0 else { return nil }
        defer { IOObjectRelease(servicio) }
        return IORegistryEntryCreateCFProperty(servicio, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }
}

/// Los ajustes que cambian lo que cuesta cada paso, además del tamaño. Con otros, una medida no dice nada.
public struct CostePorPaso: Equatable, Sendable {
    /// Con guía distinta de 1, el modelo se evalúa dos veces: con el texto y sin él.
    let conGuia: Bool
    let muestreoDoble: Bool
    let redactar: Bool
    /// La resolución de la malla en TRELLIS.2.
    let detalle: String?

    public init(guia: Double? = nil, sampler: String? = nil, redactar: Bool? = nil, detalle: String? = nil) {
        conGuia = guia.map { $0 != 1 } ?? false
        muestreoDoble = sampler.map(["heun", "dpm_2", "dpmpp_sde"].contains) ?? false
        self.redactar = redactar ?? false
        self.detalle = detalle
    }

    public init(_ p: ParametrosGeneracion) {
        self.init(guia: p.cfg ?? p.guia, sampler: p.sampler, redactar: p.redactar, detalle: p.pipeline)
    }
}

/// Lo que tardó una creación terminada. La espera de turno no cuenta: no depende de lo que se pide.
public struct MedidaCreacion: Equatable, Sendable {
    public let id: String
    public let plantilla: String
    /// `nil` en las plantillas que llevan el modelo dentro.
    public let modelo: String?
    public let equipo: EquipoGrafico
    public let cargaS: Double
    public let generacionS: Double
    public let pasos: Int?
    /// Lo que crece con lo pedido: píxeles por fotograma, segundos de audio, gaussianos o caracteres.
    public let volumen: Double?
    public let coste: CostePorPaso

    public init(id: String, plantilla: String, modelo: String?, equipo: EquipoGrafico, cargaS: Double, generacionS: Double,
                pasos: Int?, volumen: Double?, coste: CostePorPaso = CostePorPaso()) {
        self.id = id
        self.plantilla = plantilla
        self.modelo = modelo
        self.equipo = equipo
        self.cargaS = cargaS
        self.generacionS = generacionS
        self.pasos = pasos
        self.volumen = volumen
        self.coste = coste
    }

    /// `nil` si el motor no dijo cuánto tardó en generar.
    public init?(id: String, receta: RecetaGenerar) {
        guard let plantilla = receta.plantilla?.id, let m = receta.metricas, let generacion = m.generacionS, generacion > 0,
              (receta.parametros.lote ?? 1) == 1 else { return nil }
        let volumen: Double? = switch receta.tipo {
        case .imagen, .video:
            Self.pixeles(m.resolucion).map { $0 * Double(m.fotogramas ?? receta.parametros.fotogramas ?? 1) }
        // La duración que se pidió: el modelo puede acabar antes, y lo que se compara es lo pedido.
        case .musica, .sfx, .audio: receta.parametros.duracion ?? m.duracionAudioS
        // Transcribir depende de lo que dura el audio, y no se sabe hasta que acaba.
        case .voz, .audioVoz: receta.modo == .stt ? nil : m.caracteres.map(Double.init)
        case .tresD: m.gaussianos.map(Double.init)
        case .desconocido: nil
        }
        self.init(id: id, plantilla: plantilla, modelo: receta.modelo?.id,
                  equipo: EquipoGrafico(chip: m.chip, nucleosGPU: m.nucleosGPU), cargaS: max(0, m.cargaS ?? 0), generacionS: generacion,
                  pasos: m.pasos ?? receta.parametros.pasos, volumen: volumen, coste: CostePorPaso(receta.parametros))
    }

    private static func pixeles(_ resolucion: String?) -> Double? {
        let lados = (resolucion ?? "").split(separator: "x").compactMap { Double($0) }
        return lados.count == 2 && lados[0] > 0 && lados[1] > 0 ? lados[0] * lados[1] : nil
    }
}

/// La medida que trae una plantilla: un modelo concreto, en un chip concreto y con unos ajustes concretos.
public struct MedidaPlantilla: Codable, Sendable, Equatable {
    /// Archivo o carpeta del modelo medido; falta si la plantilla lo lleva dentro.
    public let modelo: String?
    public let chip: String
    public let nucleosGPU: Int
    public let cargaS: Double
    public let generacionS: Double
    public let pasos: Int?
    public let ancho: Double?
    public let alto: Double?
    public let fotogramas: Double?
    /// La duración que se pidió, no la que salió.
    public let duracionS: Double?
    public let gaussianos: Double?
    /// Solo si la plantilla deja elegirla.
    public let guia: Double?

    public enum CodingKeys: String, CodingKey {
        case modelo, chip, pasos, ancho, alto, fotogramas, gaussianos, guia
        case nucleosGPU = "nucleos_gpu"
        case cargaS = "carga_s"
        case generacionS = "generacion_s"
        case duracionS = "duracion_s"
    }

    var volumen: Double? {
        if let ancho, let alto { return ancho * alto * (fotogramas ?? 1) }
        return duracionS ?? gaussianos
    }
}

/// Lo que se va a pedir, con las mismas unidades que las medidas.
public struct PeticionMedible: Equatable, Sendable {
    public let plantilla: String
    /// `nil` si la plantilla lleva el modelo dentro y no hay cuál elegir.
    public let modelo: String?
    /// `nil` si la plantilla no tiene pasos.
    public let pasos: Int?
    /// `nil` si no se sabe hasta que acaba: solo vale con otra medida que tampoco lo tenga.
    public let volumen: Double?
    public let coste: CostePorPaso
    /// La que trae la plantilla.
    public let medida: MedidaPlantilla?

    public init(plantilla: String, modelo: String?, pasos: Int?, volumen: Double?, coste: CostePorPaso = CostePorPaso(),
                medida: MedidaPlantilla?) {
        self.plantilla = plantilla
        self.modelo = modelo
        self.pasos = pasos
        self.volumen = volumen
        self.coste = coste
        self.medida = medida
    }

    /// `nil` si falta elegir el modelo: el tiempo de otro no sirve.
    public init?(_ plantilla: PlantillaRecursoGenerar, modelo: RecursoGenerar?, parametros: ParametrosGeneracion, volumen: Double?) {
        guard modelo != nil || !plantilla.requiereModelo else { return nil }
        self.init(plantilla: plantilla.id, modelo: modelo?.id, pasos: plantilla.parametros["pasos"] == nil ? nil : parametros.pasos,
                  volumen: volumen, coste: CostePorPaso(parametros), medida: plantilla.medida)
    }
}

public enum TiempoPrevisto {
    /// Con un tamaño muy distinto del medido, el tiempo deja de ser proporcional.
    static let margenVolumen = 0.25...4.0

    /// Segundos que tardará, sin contar la espera de turno, o `nil` si nadie lo ha medido.
    /// `medidas`: las de este Mac, de la más reciente a la más antigua.
    public static func segundos(_ peticion: PeticionMedible, medidas: [MedidaCreacion], equipo: EquipoGrafico) -> Double? {
        let propias = medidas.filter {
            $0.plantilla == peticion.plantilla && (peticion.modelo == nil || $0.modelo == peticion.modelo)
                // Sin chip o con otro, no consta que sea de este Mac: la biblioteca puede venir en el disco de otro.
                && $0.equipo.chip != nil && $0.equipo.chip == equipo.chip
                && ($0.equipo.nucleosGPU == nil || $0.equipo.nucleosGPU == equipo.nucleosGPU)
                && $0.coste == peticion.coste
        }
        // Primero, la que más se parece; una de otro tamaño solo sirve si está dentro del margen.
        let porParecido = propias.filter { $0.volumen == peticion.volumen && $0.pasos == peticion.pasos }
            + propias.filter { $0.volumen == peticion.volumen } + propias
        for medida in porParecido {
            if let segundos = escalar(medida.cargaS, medida.generacionS, pasos: medida.pasos, volumen: medida.volumen, a: peticion) { return segundos }
        }
        guard let catalogo = peticion.medida, esElMedido(peticion.modelo, catalogo.modelo), CostePorPaso(guia: catalogo.guia) == peticion.coste,
              let ajuste = ajuste(de: EquipoGrafico(chip: catalogo.chip, nucleosGPU: catalogo.nucleosGPU), a: equipo) else { return nil }
        return escalar(catalogo.cargaS, catalogo.generacionS * ajuste, pasos: catalogo.pasos, volumen: catalogo.volumen, a: peticion)
    }

    /// Dentro de una generación, la GPU rinde según sus núcleos. Con otra no se sabe hasta crear algo.
    static func ajuste(de medido: EquipoGrafico, a este: EquipoGrafico) -> Double? {
        guard let generacion = medido.generacion, generacion == este.generacion,
              let suyos = medido.nucleosGPU, let nuestros = este.nucleosGPU, suyos > 0, nuestros > 0 else { return nil }
        return Double(suyos) / Double(nuestros)
    }

    private static func escalar(_ carga: Double, _ generacion: Double, pasos: Int?, volumen: Double?, a peticion: PeticionMedible) -> Double? {
        var segundos = generacion
        if let pedidos = peticion.pasos {
            guard let pasos, pasos > 0 else { return nil }
            segundos *= Double(pedidos) / Double(pasos)
        }
        if let pedido = peticion.volumen {
            guard let volumen, volumen > 0, margenVolumen.contains(pedido / volumen) else { return nil }
            segundos *= pedido / volumen
        } else if volumen != nil {
            return nil
        }
        return carga + segundos
    }

    private static func esElMedido(_ modelo: String?, _ medido: String?) -> Bool {
        guard let modelo else { return true }
        return medido.map { NombreModelo.esArchivo(modelo, $0) } ?? false
    }
}

extension NombreModelo {
    /// `true` si el identificador es ese archivo o ese repositorio, esté en la carpeta que esté y sea cual sea su revisión.
    public static func esArchivo(_ id: String, _ archivo: String) -> Bool {
        let sinRevision = id.split(separator: "@", maxSplits: 1).first ?? ""
        return sinRevision.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) == archivo
    }
}
