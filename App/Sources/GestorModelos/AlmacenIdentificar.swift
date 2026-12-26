//
//  AlmacenIdentificar.swift — estado de «identificar un archivo local»
//
//  Un solo trabajo activo a la vez: el sha256 se calcula y publica en el
//  backend (`trabajo` tipo «identificar»). Nada se escribe a disco por abrir la
//  sección. La importación es una puerta separada, con la huella del plan y la
//  confirmación visibles: nunca se lanza sin huella ni sin confirmación.
//
import Foundation
import GestorModelosCore
import Observation

/// Trabajo de identificación o importación, proyectado para la vista.
struct TrabajoIdentificacion: Equatable {
    var jobId: String
    var tipo: String
    var estado: EstadoIdentificacion
    var paso: String?
    var hechos: Int?
    var total: Int?
    var cancelable: Bool
    var error: String?
    /// Solo importar: destino y acción publicados al completar.
    var destinoImportar: String?
    var accionImportar: String?

    var terminado: Bool { estado.terminal }

    /// Progreso del sha256: fracción 0–1 o nil si no hay dato.
    var progresoFraccion: Double? {
        guard let hechos, let total, total > 0 else { return nil }
        return min(1, Double(max(0, hechos)) / Double(total))
    }
}

enum FaseIdentificacion: Equatable {
    case inactivo
    case identificando
    case importando
    case listo
    case error(String)
}

enum EstadoImportar: Equatable {
    case inactivo
    case enCurso
    case aceptado
    case completado
    case error(String)
    case obsoleto(String)
}

@Observable
@MainActor
final class AlmacenIdentificar {
    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida
    private var observador: Task<Void, Never>?
    private var observadorImportar: Task<Void, Never>?
    private var generacion = 0
    private var importarGeneracion = 0

    var fase: FaseIdentificacion = .inactivo
    var trabajo: TrabajoIdentificacion?
    var resultado: ResultadoIdentificacion?
    var mensaje: String?
    var ruta: String = ""
    var trabajoImportar: TrabajoIdentificacion?
    var estadoImportar: EstadoImportar = .inactivo
    var importarMotivo: String?
    /// Solo importación completada: destino y acción del trabajo de importación.
    var resultadoImportar: ResultadoImportar?

    /// Acciones del plan que tiene este store visibles ahora mismo.
    var plan: PlanImportacion? { resultado?.plan }

    /// El identificador de la tarea actual (para la vista, nunca para lógica).
    var identificandoJobId: String? { trabajo?.jobId }

    init(
        cliente: BackendCliente = BackendCliente(),
        firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida
    ) {
        self.cliente = cliente
        self.firmador = firmador
    }

    // MARK: - Identificación

    /// Lanza el trabajo de identificación. Cancelable por la persona.
    func iniciar(ruta: String, sha256: String? = nil) async {
        guard fase != .identificando else { return }
        self.ruta = ruta
        generacion += 1
        let generacion = self.generacion
        detenerObservador()
        fase = .identificando
        resultado = nil
        mensaje = nil
        trabajo = nil
        trabajoImportar = nil
        resultadoImportar = nil
        estadoImportar = .inactivo
        importarMotivo = nil
        do {
            let respuesta = try await cliente.identificar(ruta: ruta, sha256: sha256)
            guard generacion == self.generacion else { return }
            guard respuesta.aceptado, let jobId = respuesta.jobId, !jobId.isEmpty else {
                guard generacion == self.generacion else { return }
                fase = .error(self.motivo(respuesta.error))
                return
            }
            trabajo = TrabajoIdentificacion(jobId: jobId, tipo: respuesta.tipo ?? "identificar",
                                            estado: respuesta.estado, paso: TextosZona02a.t("zona02a.almacenidentificarswift.009"),
                                            hechos: nil, total: nil,
                                            cancelable: respuesta.cancelable ?? true,
                                            error: nil)
            iniciarObservador(jobId: jobId)
        } catch {
            guard generacion == self.generacion else { return }
            fase = .error(Self.texto(error))
        }
    }

    /// Cancela solo el trabajo de identificación actual.
    func cancelar() async {
        guard let trabajo, trabajo.cancelable, !trabajo.terminado else { return }
        do {
            let respuesta = try await cliente.cancelarIdentificar(jobId: trabajo.jobId)
            aplicar(respuesta, a: trabajo)
        } catch {
            self.trabajo?.error = Self.texto(error)
        }
    }

    /// Al volver a la sección, concilia si hay trabajo activo.
    func alAparecer() {
        if let trabajo, !trabajo.terminado, observador == nil {
            iniciarObservador(jobId: trabajo.jobId)
        }
        if let trabajoImportar, estadoImportar != .completado, !trabajoImportar.terminado, observadorImportar == nil {
            iniciarObservadorImportar(jobId: trabajoImportar.jobId)
        }
    }

    // MARK: - Importación

    /// Lanza el trabajo de importación. Exige:
    ///  - un plan con la huella de ESA acción visible (`huellas_por_accion`),
    ///  - la confirmación ligada a esa huella,
    ///  - una acción del plan (`enlazar`/`mover`/`copiar`).
    /// La app nunca construye la ruta ni el destino por sí misma.
    func importar(accion: String, confirmacion humana: ConfirmacionHumana?) async {
        guard estadoImportar != .enCurso, estadoImportar != .aceptado else { return }
        guard let plan,
              plan.acciones.contains(accion),
              let huella = plan.huellasPorAccion[accion], !huella.isEmpty else {
            estadoImportar = .error(TextosZona02a.t("zona02a.almacenidentificarswift.001"))
            return
        }
        guard let jobId = trabajo?.jobId else {
            estadoImportar = .error(TextosZona02a.t("zona02a.almacenidentificarswift.002"))
            return
        }
        importarGeneracion += 1
        let importarGeneracion = self.importarGeneracion
        detenerObservadorImportar()
        estadoImportar = .enCurso
        importarMotivo = nil
        do {
            guard let accionFirmable = AccionFirmableBrida.identificacionImportar(accion) else {
                estadoImportar = .error(TextosZona02a.t("zona02a.almacenidentificarswift.003"))
                return
            }
            let firma = try await firmador.firmar(
                accion: accionFirmable, huella: huella, confirmacion: humana
            )
            guard importarGeneracion == self.importarGeneracion,
                  self.plan == plan, trabajo?.jobId == jobId else { return }
            let respuesta = try await cliente.importar(jobId: jobId, accion: accion, huella: huella,
                                                       firma: firma)
            guard importarGeneracion == self.importarGeneracion else { return }
            switch respuesta.estado {
            case .aceptado:
                estadoImportar = .aceptado
                if let jobIdNueva = respuesta.jobId, !jobIdNueva.isEmpty {
                    trabajoImportar = TrabajoIdentificacion(
                        jobId: jobIdNueva, tipo: respuesta.tipo ?? "importar",
                        estado: respuesta.estado, paso: "en cola",
                        hechos: nil, total: nil,
                        cancelable: respuesta.cancelable ?? true, error: nil)
                    iniciarObservadorImportar(jobId: jobIdNueva)
                } else {
                    estadoImportar = .error(TextosZona02a.t("zona02a.almacenidentificarswift.004"))
                }
            case .obsoleto:
                estadoImportar = .obsoleto(self.motivo(respuesta.error))
                importarMotivo = self.motivo(respuesta.error)
            default:
                estadoImportar = .error(self.motivo(respuesta.error))
                importarMotivo = self.motivo(respuesta.error)
            }
        } catch {
            guard importarGeneracion == self.importarGeneracion else { return }
            estadoImportar = .error(Self.texto(error))
            importarMotivo = Self.texto(error)
        }
    }

    /// Cancela el trabajo de importación actual (si lo permite).
    func cancelarImportacion() async {
        guard let trabajo = trabajoImportar, trabajo.cancelable, !trabajo.terminado else { return }
        do {
            let respuesta = try await cliente.cancelarIdentificar(jobId: trabajo.jobId)
            let gen = self.importarGeneracion
            aplicarImportar(respuesta, a: trabajo)
            // La generación se comprueba al aplicar: cancelar no puede pisar una importación nueva.
            guard gen == self.importarGeneracion else { return }
        } catch {
            importarMotivo = Self.texto(error)
        }
    }

    // MARK: - Observación

    private func iniciarObservador(jobId: String) {
        observador?.cancel()
        observador = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                // La primera lectura es inmediata: el trabajo ya está registrado.
                // Las siguientes esperan 800 ms para no sondear de más.
                guard let self, !Task.isCancelled else { return }
                do {
                    let respuesta = try await self.cliente.estadoIdentificar(jobId: jobId)
                    fallos = 0
                    self.aplicar(respuesta, a: self.trabajo)
                    if self.fase != .identificando && self.trabajo?.terminado == true { break }
                } catch {
                    fallos += 1
                    self.trabajo?.paso = TextosZona02a.t("zona02a.almacenidentificarswift.010")
                    if fallos >= 8 { break }
                }
                try? await Task.sleep(for: .milliseconds(800))
            }
            self?.observador = nil
        }
    }

    private func iniciarObservadorImportar(jobId: String) {
        observadorImportar?.cancel()
        observadorImportar = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                // Igual que la identificación: primera lectura inmediata.
                guard let self, !Task.isCancelled else { return }
                do {
                    let respuesta = try await self.cliente.estadoIdentificar(jobId: jobId)
                    fallos = 0
                    self.aplicarImportar(respuesta, a: self.trabajoImportar)
                    if self.trabajoImportar?.terminado == true { break }
                } catch {
                    fallos += 1
                    self.trabajoImportar?.paso = TextosZona02a.t("zona02a.almacenidentificarswift.011")
                    if fallos >= 8 { break }
                }
                try? await Task.sleep(for: .milliseconds(800))
            }
            self?.observadorImportar = nil
        }
    }

    private func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    private func detenerObservadorImportar() {
        observadorImportar?.cancel()
        observadorImportar = nil
    }

    private func aplicar(_ respuesta: EstadoIdentificar, a trabajoActual: TrabajoIdentificacion?) {
        guard var t = trabajoActual else { return }
        if let jobId = respuesta.jobId, jobId != t.jobId { return }
        t.estado = respuesta.estado
        t.paso = respuesta.paso ?? t.paso
        t.hechos = respuesta.progreso?.hechos ?? t.hechos
        t.total = respuesta.progreso?.total ?? t.total
        t.cancelable = respuesta.cancelable ?? t.cancelable
        if case let .fallo(_, mensaje) = respuesta.error {
            t.error = mensaje
        }
        self.trabajo = t
        if let resultado = respuesta.resultado {
            self.resultado = resultado
            self.fase = .listo
            detenerObservador()
            return
        }
        switch respuesta.estado {
        case .completado:
            // Aceptado pero sin resultado: no se inventa uno.
            fase = .listo
            detenerObservador()
        case .fallido, .cancelado, .error, .desconocido, .obsoleto:
            let detalle = t.error ?? self.motivo(respuesta.error)
            self.mensaje = detalle
            fase = .error(detalle == "" ? TextosZona02a.t("zona02a.almacenidentificarswift.005") : detalle)
            detenerObservador()
        case .aceptado, .identificando, .ejecutando:
            fase = .identificando
        }
    }

    private func aplicarImportar(_ respuesta: EstadoIdentificar, a trabajo: TrabajoIdentificacion?) {
        guard var t = trabajo else { return }
        if let jobId = respuesta.jobId, jobId != t.jobId { return }
        t.estado = respuesta.estado
        t.paso = respuesta.paso ?? t.paso
        t.hechos = respuesta.progreso?.hechos ?? t.hechos
        t.total = respuesta.progreso?.total ?? t.total
        t.cancelable = respuesta.cancelable ?? t.cancelable
        if case let .fallo(_, mensaje) = respuesta.error {
            t.error = mensaje
        }
        self.trabajoImportar = t
        switch respuesta.estado {
        case .completado:
            self.resultadoImportar = respuesta.resultadoImportar
            t.destinoImportar = respuesta.resultadoImportar?.destino
            t.accionImportar = respuesta.resultadoImportar?.accion
            self.trabajoImportar = t
            estadoImportar = .completado
            detenerObservadorImportar()
        case .fallido, .cancelado, .error, .desconocido:
            estadoImportar = .error(t.error ?? TextosZona02a.t("zona02a.almacenidentificarswift.012"))
            importarMotivo = t.error
            detenerObservadorImportar()
        case .aceptado, .identificando, .ejecutando:
            estadoImportar = .enCurso
        case .obsoleto:
            estadoImportar = .obsoleto(t.error ?? TextosZona02a.t("zona02a.almacenidentificarswift.006"))
            importarMotivo = t.error
            detenerObservadorImportar()
        }
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Capturas (solo siembra memoria, nunca red)

    /// Escenarios de captura: nada se lanza al abrir; son datos de muestra.
    func prepararCaptura(_ escenario: String) async {
        switch escenario {
        case "identificando":
            ruta = "/volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf"
            trabajo = TrabajoIdentificacion(
                jobId: "0b8209c2", tipo: "identificar", estado: .ejecutando,
                paso: TextosZona02a.t("zona02a.almacenidentificarswift.013"),
                hechos: 1_240_000, total: 3_652_392,
                cancelable: true, error: nil)
            fase = .identificando
            resultado = nil
            mensaje = nil
        case "coincidencia", "sin-coincidencia", "plan":
            ruta = "/volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf"
            resultado = RecetaDatosCaptura.resultado(escenario: escenario)
            trabajo = TrabajoIdentificacion(
                jobId: "0b8209c2", tipo: "identificar", estado: .completado,
                paso: "identificado",
                hechos: 272, total: 272, cancelable: false, error: nil)
            fase = .listo
            mensaje = nil
        default:
            break
        }
    }
#endif

    // MARK: - Utilidades

    static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return ErrorLegible.legible(mensaje) }
        if case let ErrorBackend.datosNoValidos(texto) = error {
            return ErrorLegible.legible(texto, respaldo: ErrorLegible.causaFormato)
        }
        return TextosZona02a.t("zona02a.almacenidentificarswift.007")
    }

    private func motivo(_ error: ErrorContrato) -> String {
        if case let .fallo(_, mensaje) = error { return mensaje }
        return TextosZona02a.t("zona02a.almacenidentificarswift.008")
    }
}

#if !BRIDA_SIN_CAPTURAS
/// Datos de muestra de captura (fixture hf/sin coincidencia de captura).
/// No provienen del backend ni tocan disco: solo sirven la vista.
enum RecetaDatosCaptura {
    static func resultado(escenario: String) -> ResultadoIdentificacion {
        let exacta = escenario != "sin-coincidencia"
        let descripcion = DescripcionIdentificacion(
            formato: "gguf",
            arquitectura: "qwen3",
            familia: "qwen3",
            cuantizacion: "Q4_K_M",
            nombre: nil,
            tamano: nil,
            contexto: 32768,
            pistasRepo: ["org/repo-GGUF"])
        let referencia = exacta ? ReferenciaIdentificacion(
            proveedor: "hf",
            repo: "org/repo-GGUF",
            revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            archivo: "q.gguf",
            gated: nil) : nil
        let plan = PlanImportacion(
            destino: "/volumen-simulado/AI/pruebas-gestor/hub/models--org--repo-GGUF/blobs/e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
            acciones: ["enlazar", "mover"],
            destinoExiste: false,
            efectos: exacta ? [
                "enlazar: /volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf → /volumen-simulado/AI/pruebas-gestor/hub/models--org--repo-GGUF/blobs/e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
                "mover: /volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf → /volumen-simulado/AI/pruebas-gestor/hub/models--org--repo-GGUF/blobs/e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
            ] : [
                "copiar: /volumen-simulado/AI/pruebas-gestor/b22-fixture/otro.gguf → /volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/otro.gguf",
            ],
            siguiente: exacta ? SiguienteIdentificacion(planificar: PlanificacionReferencia(
                origen: "hf", repo: "org/repo-GGUF", revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")) : nil,
            huella: "sha256:13e763097b0eaed5994026093e0609721adddaa7f10c8d5d7fc3566cd1270409",
            huellasPorAccion: ["enlazar": "sha256:aa0001", "mover": "sha256:aa0002"],
            requiereConfirmacion: true)
        if escenario == "sin-coincidencia" {
            return ResultadoIdentificacion(
                sha256: "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
                sha256PorArchivo: ["otro.gguf": "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670"],
                bytes: 272,
                clase: "archivo",
                descripcion: descripcion,
                referencia: nil,
                coincidencia: "ninguna",
                plan: PlanImportacion(
                    destino: "/volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/otro.gguf",
                    acciones: ["enlazar", "mover"],
                    destinoExiste: false,
                    efectos: [
                        "enlazar: /volumen-simulado/AI/pruebas-gestor/b22-fixture/otro.gguf → /volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/otro.gguf",
                        "mover: /volumen-simulado/AI/pruebas-gestor/b22-fixture/otro.gguf → /volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/otro.gguf",
                    ],
                    siguiente: nil,
                    huella: "sha256:13e763097b0eaed5994026093e0609721adddaa7f10c8d5d7fc3566cd1270409",
                    huellasPorAccion: ["enlazar": "sha256:aa0001", "mover": "sha256:aa0002"],
                    requiereConfirmacion: true))
        }
        return ResultadoIdentificacion(
            sha256: "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
            sha256PorArchivo: ["q.gguf": "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670"],
            bytes: 272,
            clase: "archivo",
            descripcion: descripcion,
            referencia: referencia,
            coincidencia: "exacta",
            plan: plan)
    }
}
#endif
