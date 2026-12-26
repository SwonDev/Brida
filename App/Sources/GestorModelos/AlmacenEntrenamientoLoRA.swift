//
//  AlmacenEntrenamientoLoRA.swift — estado del panel «Entrenar LoRA»
//
//  Entrenamiento LoRA de difusión (mflux 0.24.0 + Krea 2 Raw) y ciclo entrenar→usar. El estado
//  vivo lo da `entrenamiento-lora estado`; el entrenamiento pesado corre en un worker aparte del
//  backend, así que la orden lanza y devuelve el trabajo sin esperar. La pausa deja el último
//  checkpoint válido como punto de reprise y la reanudación continúa desde él.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseEntrenamientoLoRA: Sendable, Equatable {
    case inicial, cargando, listo, error(String)
}

/// Lo que la persona escribe para entrenar. Los topes son los del catálogo del backend, así que la app no
/// deja pedir un entrenamiento que después se rechazaría.
nonisolated struct FormularioEntrenamientoLoRA: Equatable, Sendable {
    var carpeta = ""
    var pasos = "200"
    var epocas = "4"

    static let limitePasos = limite("steps")
    static let limiteEpocas = limite("epochs")

    var errorPasos: String? { Self.error(pasos, en: Self.limitePasos) }
    var errorEpocas: String? { Self.error(epocas, en: Self.limiteEpocas) }

    /// La petición para el backend; nil mientras falte la carpeta o un número no sea válido.
    func entrada(receta: String) -> EntradaEntrenamientoLoRA? {
        let ruta = carpeta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ruta.isEmpty,
              let pasos = Self.entero(pasos, en: Self.limitePasos),
              let epocas = Self.entero(epocas, en: Self.limiteEpocas) else { return nil }
        return EntradaEntrenamientoLoRA(receta: receta, carpeta: ruta, steps: pasos, epochs: epocas)
    }

    private static func limite(_ argumento: String) -> ClosedRange<Int> {
        CatalogoHerramientasBrida.herramienta("entrenamiento_lora_lanzar")?.limite(de: argumento) ?? 1...Int.max
    }

    private static func entero(_ texto: String, en limite: ClosedRange<Int>) -> Int? {
        Int(texto.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { limite.contains($0) ? $0 : nil }
    }

    private static func error(_ texto: String, en limite: ClosedRange<Int>) -> String? {
        guard entero(texto, en: limite) == nil else { return nil }
        return TextosZona02c.t("estudio.lora.error-entero", FormatoNumeros.entero(limite.lowerBound),
                               FormatoNumeros.entero(limite.upperBound))
    }
}

@Observable
@MainActor
final class AlmacenEntrenamientoLoRA {
    private let cliente: any ClienteEntrenamientoLoRA
    private(set) var fase: FaseEntrenamientoLoRA = .inicial
    private(set) var estado: RespuestaEstadoEntrenamientoLoRA?
    private(set) var plan: RespuestaPlanEntrenamientoLoRA?
    private(set) var entradaPlanificada: EntradaEntrenamientoLoRA?
    private(set) var aviso: String?
    private(set) var avisoEsError = false
    private(set) var trabajando = false

    init(cliente: any ClienteEntrenamientoLoRA = BackendCliente()) {
        self.cliente = cliente
    }

    /// El entrenamiento en curso (o pausado, que se puede reanudar); nil si no hay ninguno.
    var trabajoActivo: TrabajoEntrenamientoLoRA? {
        estado?.trabajos.first {
            ["preparado", "en_curso", "descargando", "pausando", "cancelando", "pausado"].contains($0.estado)
        }
    }

    func textoTrabajo(_ trabajo: TrabajoEntrenamientoLoRA) -> String {
        TextosZona02a.t("zona02a.almacenentrenamientoloraswift.001", String(describing: (Self.nombreTrabajo(trabajo, recetas: estado?.recetas ?? []))), String(describing: (Self.estadoLegible(trabajo.estado))))
    }

    var estaPausado: Bool { trabajoActivo?.estado == "pausado" }
    var puedeEntrenar: Bool { trabajoActivo == nil && !trabajando }

    func puedeLanzar(_ entrada: EntradaEntrenamientoLoRA) -> Bool {
        puedeEntrenar && plan?.listo == true && entradaPlanificada == entrada
    }

    /// La última ejecución puede estar publicada aunque falle la medición; ese caso se muestra como aviso.
    var avisoMedicion: String? {
        estado?.trabajos.first(where: { $0.aviso?.isEmpty == false })?.aviso
    }

    /// Aviso de espacio antes de descargar la base gated (~36 GB).
    var avisoEspacio: String? {
        guard let espacio = estado?.espacio else { return nil }
        if espacio.suficiente { return nil }
        return espacio.motivo ?? TextosZona02a.t("zona02a.almacenentrenamientoloraswift.002")
    }

    /// «sin dato en este Mac» hasta la primera medición real; después, lo medido con su duración,
    /// pico de memoria, versión de mflux y fecha (la nota vacía de un dato medido no se muestra).
    var textoMemoria: String {
        guard let memoria = estado?.memoria else { return TextosZona02a.t("zona02a.almacenentrenamientoloraswift.003") }
        if memoria.estado == "medido", let med = memoria.medicion {
            var partes: [String] = []
            if let duracion = med.duracionSegundos { partes.append(String(format: TextosZona02a.t("zona02a.almacenentrenamientoloraswift.009"), duracion)) }
            if let pico = med.picoGiB { partes.append(TextosZona02a.t("zona02a.almacenentrenamientoloraswift.010", FormatoNumeros.gib(pico))) }
            if let version = med.mfluxVersion { partes.append(TextosZona02a.t("zona02a.almacenentrenamientoloraswift.011", String(describing: (version)))) }
            if let fecha = med.medidoEn { partes.append(FormatoNumeros.fecha(texto: fecha)) }
            if !partes.isEmpty { return TextosZona02e.t("app.almacen-entrenamiento-lora.medido", partes.joined(separator: " · ")) }
        }
        return memoria.nota ?? TextosZona02a.t("zona02a.almacenentrenamientoloraswift.003")
    }

    func cargar() async {
        fase = .cargando
        do {
            let respuesta = try await cliente.estadoEntrenamientoLoRA()
            estado = respuesta
            if respuesta.fallo {
                aviso = respuesta.mensajeError
                avisoEsError = true
                fase = .listo
            } else {
                fase = .listo
            }
        } catch {
            fase = .error(Self.texto(error))
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    func releer() async { await cargar() }

    /// Refresco en segundo plano para el observador del panel: actualiza el estado visto sin
    /// esqueleto ni avisos (los eventos de fin, pausa y fallo llegan así). Un fallo no pisa lo visto.
    func refrescar() async {
        do {
            estado = try await cliente.estadoEntrenamientoLoRA()
        } catch {
            // El siguiente refresco reintenta; lo ya visto se conserva.
        }
    }

    /// Ensayo del entrenamiento (solo lectura) con la receta, el dataset y los pasos elegidos.
    func planificar(_ entrada: EntradaEntrenamientoLoRA) async {
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await cliente.planificarEntrenamientoLoRA(entrada)
            plan = respuesta
            entradaPlanificada = respuesta.listo == true && respuesta.error == nil ? entrada : nil
            if respuesta.error != nil {
                aviso = respuesta.mensajeError
                avisoEsError = true
            } else {
                aviso = nil
                avisoEsError = false
            }
        } catch {
            plan = nil
            entradaPlanificada = nil
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    /// Lanza el entrenamiento; el worker corre aparte y la UI releé el estado.
    func lanzar(_ entrada: EntradaEntrenamientoLoRA) async {
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await cliente.lanzarEntrenamientoLoRA(entrada)
            if respuesta.error != nil {
                aviso = respuesta.mensajeError
                avisoEsError = true
            } else {
                aviso = nil
                avisoEsError = false
                plan = nil
                entradaPlanificada = nil
                await cargar()
            }
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    func pausar(_ id: String) async { await actuar(id, { try await self.cliente.pausarEntrenamientoLoRA($0) }) }
    func reanudar(_ id: String) async { await actuar(id, { try await self.cliente.reanudarEntrenamientoLoRA($0) }) }
    func cancelar(_ id: String) async { await actuar(id, { try await self.cliente.cancelarEntrenamientoLoRA($0) }) }

    private func actuar(_ id: String, _ accion: (String) async throws -> RespuestaTrabajoEntrenamientoLoRA) async {
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await accion(id)
            if respuesta.error != nil {
                aviso = respuesta.mensajeError
                avisoEsError = true
            } else {
                aviso = nil
                avisoEsError = false
                await cargar()
            }
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje):
                return mensaje
            case .confirmacionInvalida:
                return TextosZona02a.t("zona02a.almacenentrenamientoloraswift.004")
            }
        }
        return TextosZona02a.t("zona02a.almacenentrenamientoloraswift.005")
    }

    private static func estadoLegible(_ estado: String) -> String {
        switch estado {
        case "preparado": return TextosZona02a.t("lora.estado.preparado")
        case "en_curso": return TextosZona02a.t("zona02a.almacenentrenamientoloraswift.006")
        case "descargando": return TextosZona02a.t("zona02a.almacenentrenamientoloraswift.007")
        case "pausando": return TextosZona02a.t("lora.estado.pausando")
        case "pausado": return TextosZona02a.t("lora.estado.pausado")
        case "cancelando": return TextosZona02a.t("lora.estado.cancelando")
        case "completado": return TextosZona02a.t("lora.estado.completado")
        case "cancelado": return TextosZona02a.t("lora.estado.cancelado")
        case "fallido": return TextosZona02a.t("lora.estado.fallido")
        default: return estado
        }
    }

    private static func nombreTrabajo(_ trabajo: TrabajoEntrenamientoLoRA,
                                      recetas: [RecetaEntrenamientoLoRA]) -> String {
        if let datasetId = trabajo.datasetId, !datasetId.isEmpty {
            let nombre = datasetId.replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
            return nombre.prefix(1).uppercased() + nombre.dropFirst()
        }
        return recetas.first(where: { $0.id == trabajo.receta })?.nombre ?? TextosZona02a.t("zona02a.almacenentrenamientoloraswift.008")
    }
}
