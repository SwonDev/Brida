//
//  AlmacenConversion.swift — flujo de conversión y cuantización
//
//  El almacén orquesta la hoja `mcode-servidor --conversion`: carga el catálogo,
//  resuelve el origen local del modelo, planifica, firma la confirmación una sola
//  vez, sigue el trabajo hasta su estado terminal y lo cancela. Nunca escribe ni
//  borra el origen: el backend solo lo lee y escribe en un destino nuevo.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

/// Para qué modelos se ofrece «Convertir o cuantizar». La conversibilidad real la
/// decide el backend (arquitectura verificada); la UI no duplica el catálogo de
/// arquitecturas: solo filtra por modalidad, texto o código.
enum ConversionCandidatura {
    static func esCandidata(modalidades: [String]) -> Bool {
        let conjunto = Set(modalidades)
        return conjunto.contains("texto") || conjunto.contains("codigo")
    }
}

/// Origen local del modelo (fichero o carpeta) que exige `planificar`. Protocolo
/// para probar el almacén sin tocar el disco ni el proceso.
protocol ResolutorOrigenConversion: Sendable {
    func origen(_ idModelo: String) async throws -> URL?
}

/// Resolutor real: reconstruye la ruta desde el desglose validado por el backend
/// (`gestion tamano` + raíz de `gestion inventario`), igual que «Mostrar en Finder».
/// Prefiere un `.gguf` suelto (re-cuantizar); si no, los directorios de unidad.
struct ResolutorOrigenBackend: ResolutorOrigenConversion {
    let cliente: BackendCliente

    init(cliente: BackendCliente) { self.cliente = cliente }

    func origen(_ idModelo: String) async throws -> URL? {
        let sobreTamano = try await cliente.gestionTamano(idModelo)
        guard let tamano = sobreTamano.datos, sobreTamano.correcto else { return nil }
        let sobreInventario = try await cliente.gestionInventario()
        guard let inventario = sobreInventario.datos, sobreInventario.correcto else { return nil }
        let raiz = inventario.volumen.ruta

        var ggufs = [String]()
        var directorios = [String]()
        for (indice, unidad) in tamano.unidades.enumerated() {
            var base = URL(fileURLWithPath: unidad.ruta, isDirectory: true)
            if unidad.tipo == "hf" {
                guard let revision = unidad.revision, !revision.isEmpty else { continue }
                base.append(path: "snapshots/\(revision)")
            }
            directorios.append(base.standardizedFileURL.path)
            for archivo in tamano.archivos where archivo.unidad == indice {
                guard !archivo.ruta.hasPrefix("/"),
                      !archivo.ruta.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { continue }
                let url = base.appending(path: archivo.ruta).standardizedFileURL
                guard "." + url.pathExtension.lowercased() == ".gguf",
                      FileManager.default.fileExists(atPath: url.path) else { continue }
                ggufs.append(url.path)
            }
        }
        // Primero un `.gguf` suelto (re-cuantizar); si no, los directorios de unidad.
        for ruta in ggufs + directorios {
            if let urls = ReciclajeGestion.rutasValidas([ruta], raiz: raiz), let url = urls.first {
                return url
            }
        }
        return nil
    }
}

/// Fase en la que está la hoja de conversión. Cada caso es lo que la persona ve.
enum FaseConversionBrida: Equatable {
    /// Elegiendo formato y cuantización.
    case eligiendo
    /// Pidiendo el plan (resolviendo origen + planificar).
    case planeando
    /// Plan listo: RAM, disco, temporal y destino, esperando la confirmación firmada.
    case planListo(RespuestaPlanConversion)
    /// El plan fue rechazado (sin memoria, destino ocupado…): mensaje + detalle + reintentar.
    case planFallido(ConversionError)
    /// Trabajo encolado: siguiendo paso y progreso.
    case enCurso(jobId: String)
    /// Cancelación pedida; esperando a que el backend la confirme.
    case cancelando(jobId: String)
    /// Trabajo completado: manifiesto del resultado y «Abrir».
    case completado(ConversionManifiesto?)
    /// Trabajo fallido: error del backend.
    case fallido(ConversionError?)
    /// Trabajo cancelado.
    case cancelado
}

/// Máquina de estados de la conversión de un modelo. No lanza procesos directamente:
/// habla con `ClienteConversion` (el runner las enruta a `mcode-servidor --conversion`)
/// y firma la confirmación con `FirmadorConfirmacionesBrida`. El origen solo se lee.
@Observable
@MainActor
final class AlmacenConversion {
    typealias Abridor = @MainActor ([URL]) -> Void

    let idModelo: String
    let nombreModelo: String

    private let cliente: any ClienteConversion
    private let firmador: any FirmadorConfirmacionesBrida
    private let resolutorOrigen: any ResolutorOrigenConversion
    private let abrirResultado: Abridor
    private let intervalo: Duration

    // MARK: Estado observable

    private(set) var formatos: RespuestaFormatosConversion?
    private(set) var errorFormatos: String?
    /// Por qué no se pudo cancelar la conversión que sigue en marcha.
    private(set) var errorCancelacion: String?
    let acciones = AccionesEnVuelo()
    private(set) var formato: String?
    private(set) var cuantizacion: String?
    private(set) var fase: FaseConversionBrida = .eligiendo
    private(set) var estado: RespuestaEstadoConversion?
    private(set) var origen: URL?

    @ObservationIgnored private var observador: Task<Void, Never>?

    init(idModelo: String, nombreModelo: String,
         cliente: any ClienteConversion,
         firmador: any FirmadorConfirmacionesBrida,
         resolutorOrigen: any ResolutorOrigenConversion,
         abrirResultado: @escaping Abridor = { NSWorkspace.shared.activateFileViewerSelecting($0) },
         intervalo: Duration = .seconds(1)) {
        self.idModelo = idModelo
        self.nombreModelo = nombreModelo
        self.cliente = cliente
        self.firmador = firmador
        self.resolutorOrigen = resolutorOrigen
        self.abrirResultado = abrirResultado
        self.intervalo = intervalo
    }

    // MARK: Acciones

    /// Carga el catálogo cerrado de formatos y preselecciona el primero.
    func cargarFormatos() async {
        errorFormatos = nil
        do {
            let respuesta = try await cliente.formatos()
            formatos = respuesta
            if formato == nil, let primero = respuesta.ordenados.first {
                formato = primero.clave
                cuantizacion = primero.formato.cuantizaciones?.first
            }
        } catch {
            errorFormatos = ErrorLegible.causa(error)
        }
    }

    func seleccionar(formato: String, cuantizacion: String) {
        self.formato = formato
        self.cuantizacion = cuantizacion
    }

    /// Vuelve a la elección de formato y cuantización; descarta el plan actual.
    func volverAEligir() {
        detenerSondeo()
        estado = nil
        origen = nil
        fase = .eligiendo
    }

    /// Resuelve el origen y pide el plan. La hoja no recalcula RAM ni disco: pinta
    /// tal cual los campos que el backend devuelve en el plan.
    func planificar() async {
        guard let formato, let cuantizacion else { return }
        detenerSondeo()
        estado = nil
        fase = .planeando
        do {
            guard let url = try await resolutorOrigen.origen(idModelo) else {
                fase = .planFallido(ConversionError(
                    codigo: "origen_no_encontrado",
                    mensaje: TextosZona02a.t("zona02a.almacenconversionswift.001")))
                return
            }
            origen = url
            let plan = try await cliente.planificar(
                EntradaPlanConversion(origen: url.path, formato: formato, cuantizacion: cuantizacion))
            if plan.preparada {
                fase = .planListo(plan)
            } else if let error = plan.error {
                fase = .planFallido(error)
            } else {
                fase = .planFallido(ConversionError(
                    codigo: plan.estado,
                    mensaje: TextosZona02a.t("zona02a.almacenconversionswift.002")))
            }
        } catch {
            fase = .planFallido(ConversionError(
                codigo: "fallo",
                mensaje: TextosZona02a.t("zona02a.almacenconversionswift.003"),
                detalle: error.localizedDescription))
        }
    }

    /// Confirma el plan mostrado: valida la marca humana, firma una única vez y
    /// encola el trabajo. Tras ello sigue el estado hasta lo terminal.
    func confirmar(huella: String, humana: ConfirmacionHumana?) async {
        await acciones.unaVez(huella) { await ejecutar(huella: huella, humana: humana) }
    }

    private func ejecutar(huella: String, humana: ConfirmacionHumana?) async {
        guard case .planListo(let plan) = fase, plan.preparada,
              let url = origen,
              let formato, let cuantizacion else {
            fase = .planFallido(ConversionError(
                codigo: "confirmacion",
                mensaje: TextosZona02a.t("zona02a.almacenconversionswift.004")))
            return
        }
        guard humana?.autoriza(accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: huella) == true else {
            fase = .planFallido(ConversionError(
                codigo: "confirmacion",
                mensaje: TextosZona02a.t("zona02a.almacenconversionswift.005")))
            return
        }
        do {
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.conversionEjecutar.rawValue,
                huella: huella, confirmacion: humana)
            let respuesta = try await cliente.ejecutar(EntradaEjecutarConversion(
                origen: url.path, formato: formato, cuantizacion: cuantizacion,
                huella: huella, firma: firma))
            if let jobId = respuesta.jobId, !jobId.isEmpty {
                errorCancelacion = nil
                fase = .enCurso(jobId: jobId)
                iniciarSondeo(jobId: jobId)
            } else if let error = respuesta.error {
                fase = .planFallido(error)
            } else {
                fase = .planFallido(ConversionError(
                    codigo: respuesta.estado,
                    mensaje: TextosZona02a.t("zona02a.almacenconversionswift.006")))
            }
        } catch {
            fase = .planFallido(ConversionError(
                codigo: "fallo",
                mensaje: TextosZona02a.t("zona02a.almacenconversionswift.007"),
                detalle: error.localizedDescription))
        }
    }

    /// Pide la cancelación; el sondeo continúa hasta que el trabajo llega a `cancelado`.
    func cancelar() async {
        guard case .enCurso(let jobId) = fase else { return }
        fase = .cancelando(jobId: jobId)
        errorCancelacion = nil
        do {
            let respuesta = try await cliente.cancelar(jobId)
            estado = respuesta
            if respuesta.terminal {
                detenerSondeo()
                aplicarTerminal(respuesta)
            }
        } catch {
            // El sondeo sigue: el trabajo no se ha parado, y se dice.
            if case .cancelando = fase { fase = .enCurso(jobId: jobId) }
            errorCancelacion = TextosZona02a.t("zona02a.almacenappautopilotoswift.015", ErrorLegible.causaEnFrase(error))
        }
    }

    /// Abre en Finder el destino del resultado.
    func abrir() {
        var ruta: String?
        if case .completado(let manifiesto) = fase { ruta = manifiesto?.destino }
        let destino = ruta ?? estado?.destino
        guard let destino, !destino.isEmpty else { return }
        abrirResultado([URL(fileURLWithPath: destino)])
    }

    /// La hoja lo llama al cerrarse: no queda sondeo en reposo.
    func cerrar() {
        detenerSondeo()
    }

    // MARK: Sondeo

    private func iniciarSondeo(jobId: String) {
        detenerSondeo()
        observador = Task { [weak self] in
            guard let self else { return }
            // Acotado por condiciones, no por tiempo: termina al cancelarse o al
            // llegar a un estado terminal. Sin esperas fijas fuera del intervalo.
            while !Task.isCancelled {
                try? await Task.sleep(for: self.intervalo)
                if Task.isCancelled { return }
                await self.sondear(jobId: jobId)
            }
        }
    }

    private func detenerSondeo() {
        observador?.cancel()
        observador = nil
    }

    private func sondear(jobId: String) async {
        do {
            let respuesta = try await cliente.estado(jobId)
            guard !Task.isCancelled else { return }
            estado = respuesta
            if respuesta.terminal {
                detenerSondeo()
                aplicarTerminal(respuesta)
            }
        } catch {
            // Sondeo silencioso: un fallo de transporte no corta el seguimiento.
        }
    }

    private func aplicarTerminal(_ estado: RespuestaEstadoConversion) {
        switch estado.estado {
        case "completado": fase = .completado(estado.resultado)
        case "fallido": fase = .fallido(estado.error)
        case "cancelado": fase = .cancelado
        default:
            fase = .fallido(estado.error ?? ConversionError(
                codigo: "no_disponible",
                mensaje: TextosZona02a.t("zona02a.almacenconversionswift.008")))
        }
    }
}