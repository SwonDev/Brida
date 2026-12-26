//
//  AlmacenBenchmarksMultimedia.swift — historial y medida estándar
//  `benchmark-multimedia`.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseBenchmarkMultimedia: Sendable, Equatable {
    case inicial, cargando, listo, preparando, esperandoConfirmacion, ejecutando, error
}

struct TrabajoHijoBenchmarkMultimedia: Sendable, Equatable, Identifiable {
    let id: String
    var estado: EstadoTrabajo
    var paso: String?
    var cancelable: Bool
}

struct TrabajoBenchmarkMultimedia: Sendable, Equatable {
    let jobId: String
    var estado: EstadoTrabajo
    var paso: String?
    var progreso: ProgresoTrabajo?
    var cancelable: Bool
    var hijos: [TrabajoHijoBenchmarkMultimedia]
}

@Observable
@MainActor
final class AlmacenBenchmarksMultimedia {
    let acciones = AccionesEnVuelo()
    /// Tras un fallo se puede cambiar lo que haga falta y volver a medir, sin tener que releerlo todo.
    /// Con una medición todavía viva, no.
    var admiteMedir: Bool {
        fase == .listo || (fase == .error && respuesta != nil
            && trabajo.map { Self.esTerminal($0.estado) } ?? true)
    }
    private let ejecutor: any EjecutorBackend
    private let firmador: any FirmadorConfirmacionesBrida

    var respuesta: RespuestaMedidaMultimedia?
    var recursos: RespuestaRecursosGenerar?
    var preparacion: RespuestaPrepararBenchmarkMultimedia?
    var trabajo: TrabajoBenchmarkMultimedia?
    var fase: FaseBenchmarkMultimedia = .inicial
    var modalidad: ModalidadBenchmarkMultimedia = .imagen
    var modelo = ""
    /// Filtro de las series del historial.
    var motor = ""
    var repeticiones = 2
    /// Motor efectivo de la medida estándar y sus parámetros aplicables.
    var motorMedicion = ""
    var pasos: Int?
    var resolucion: String?
    var concurrencia = 1
    var errorTexto: String?

    private var observador: Task<Void, Never>?
    private var generacion = 0
    private var lanzando = false

    init(ejecutor: any EjecutorBackend = BackendProcessRunner(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.ejecutor = ejecutor
        self.firmador = firmador
    }

    var modelosDisponibles: [String] {
        guard let respuesta else { return [] }
        let registrados = respuesta.medidas(modalidad: modalidad).compactMap(\.condiciones.modelo)
        return Array(Set(registrados + modelosMedibles(modalidad))).sorted()
    }

    var modeloPuedeMedirse: Bool {
        modalidad.admiteMedicionEstandar && modelosMedibles(modalidad).contains(modelo)
    }

    var motoresDisponibles: [String] {
        guard let respuesta else { return [] }
        return Array(Set(respuesta.medidas(modalidad: modalidad, modelo: modelo.isEmpty ? nil : modelo)
            .compactMap(\.condiciones.motor))).sorted()
    }

    private var tipoGeneracion: TipoGeneracion? {
        switch modalidad {
        case .imagen: .imagen
        case .video: .video
        case .musica: .musica
        case .audioVoz: .audioVoz
        case .tresD: .tresD
        case .embeddings, .decision: nil
        }
    }

    private var recursoActual: RecursoGenerar? {
        recursos?.recursos.first { $0.id == modelo }
    }

    /// Plantillas que sirven a este modelo y modalidad, con su motor y versión.
    private var plantillasMedibles: [PlantillaRecursoGenerar] {
        guard let recursoActual, let recursos, let tipoGeneracion else { return [] }
        let referencias = Set(recursoActual.plantillas)
        return recursos.plantillas.filter { plantilla in
            referencias.contains(plantilla.referencia) && plantilla.tipo == tipoGeneracion
        }
    }

    var motoresMedicion: [(String, String)] {
        var porMotor: [String: String] = [:]
        for plantilla in plantillasMedibles {
            let version = recursos?.motores[plantilla.motor]?.version
            porMotor[plantilla.motor] = version.map { "\(plantilla.motor) · \($0)" } ?? plantilla.motor
        }
        return porMotor.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var plantillaMedicion: PlantillaRecursoGenerar? {
        plantillasMedibles.first { motorMedicion.isEmpty || $0.motor == motorMedicion }
    }

    var versionMedicion: String? {
        guard let plantilla = plantillaMedicion else { return nil }
        return recursos?.motores[plantilla.motor]?.version
    }

    var pasosDisponibles: [Int] {
        guard let regla = plantillaMedicion?.parametros["pasos"], regla.tipo == .entero else { return [] }
        let minimo = Int(regla.min ?? 1), maximo = Int(regla.max ?? 60)
        let candidatos = [4, 8, 10, 12, 16, 20, 25, 30, 40, 50, 60, 75, 100]
        return candidatos.filter { $0 >= minimo && $0 <= maximo }
    }

    var resolucionesDisponibles: [String] {
        guard let ancho = plantillaMedicion?.parametros["ancho"],
              let alto = plantillaMedicion?.parametros["alto"] else { return [] }
        let lados = [512, 640, 768, 832, 1024, 1216, 1280, 1536, 2048]
        let validos = lados.filter { lado in
            Self.cabe(lado, en: ancho) && Self.cabe(lado, en: alto)
        }
        return validos.map { "\($0)x\($0)" }
    }

    var seriesFiltradas: [SerieMedidaMultimedia] {
        guard let respuesta else { return [] }
        return respuesta.series(modalidad: modalidad, modelo: modelo.isEmpty ? nil : modelo)
            .filter { motor.isEmpty || $0.condiciones.motor == motor }
    }

    var metricaPrincipal: String? { respuesta?.principal[modalidad.rawValue] }

    func medidas(para serie: SerieMedidaMultimedia) -> [MedidaBenchmarkMultimedia] {
        guard let respuesta else { return [] }
        let ids = Set(serie.medidas)
        var medidasPorId: [String: [MedidaBenchmarkMultimedia]] = [:]
        for medida in respuesta.medidas where ids.contains(medida.id) {
            medidasPorId[medida.id, default: []].append(medida)
        }

        var idsVisitados = Set<String>()
        return serie.medidas.compactMap { id in
            guard idsVisitados.insert(id).inserted,
                  let coincidencias = medidasPorId[id], coincidencias.count == 1,
                  let medida = coincidencias.first,
                  medida.modalidad == serie.modalidad,
                  medida.claveComparacion == serie.claveComparacion else { return nil }
            return medida
        }
    }

    func seleccionar(modalidad nueva: ModalidadBenchmarkMultimedia, modeloFijado: String?) {
        guard modalidad != nueva else { return }
        modalidad = nueva
        motor = ""
        motorMedicion = ""
        pasos = nil
        resolucion = nil
        fase = .listo
        preparacion = nil
        trabajo = nil
        ajustarModelo(modeloFijado)
        ajustarMedicion()
    }

    func cargar(modeloFijado: String? = nil) async {
        generacion += 1
        let id = generacion
        fase = .cargando
        errorTexto = nil
        do {
            let r = try await ejecutor.ejecutar(.benchmarkMultimedia, jsonStdin: nil)
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.001", String(describing: (r.codigoSalida))))
            }
            let historial = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: r.datos)
            if case .fallo(let codigo, let mensaje) = historial.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            guard id == generacion else { return }
            respuesta = historial
            ajustarModelo(modeloFijado)
        } catch {
            guard id == generacion else { return }
            errorTexto = Self.texto(error)
        }

        do {
            let r = try await ejecutor.ejecutar(.generarRecursos, jsonStdin: nil)
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.002", String(describing: (r.codigoSalida))))
            }
            let inventario = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: r.datos)
            if case .fallo(let codigo, let mensaje) = inventario.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            guard id == generacion else { return }
            recursos = inventario
        } catch {
            guard id == generacion else { return }
            if errorTexto == nil { errorTexto = Self.texto(error) }
        }
        guard id == generacion else { return }
        ajustarModelo(modeloFijado)
        ajustarMedicion()
        fase = respuesta == nil ? .error : .listo
    }

    func preparar() async {
        let motorElegido = motorMedicion.isEmpty ? nil : motorMedicion
        guard !lanzando, modalidad.admiteMedicionEstandar,
              !modelo.isEmpty, modelosMedibles(modalidad).contains(modelo),
              (1...5).contains(repeticiones), (1...4).contains(concurrencia),
              motorElegido == nil || motoresMedicion.contains(where: { $0.0 == motorElegido }) else { return }
        generacion += 1
        let id = generacion
        fase = .preparando
        errorTexto = nil
        preparacion = nil
        trabajo = nil
        detenerObservador()
        let modalidadPreparada = modalidad
        let modeloPreparado = modelo
        let repeticionesPreparadas = repeticiones
        let motorPreparado = motorMedicion
        let versionPreparada = versionMedicion
        let pasosPreparados = pasos
        let resolucionPreparada = resolucion
        let concurrenciaPreparada = concurrencia
        do {
            let entrada = EntradaBenchmarkMultimedia(
                modalidad: modalidadPreparada, modelo: modeloPreparado,
                repeticiones: repeticionesPreparadas,
                motor: motorElegido, motorVersion: versionPreparada,
                pasos: pasosPreparados, resolucion: resolucionPreparada,
                concurrencia: concurrenciaPreparada
            )
            let r = try await ejecutor.ejecutar(.benchmarkMultimediaEjecutar, jsonStdin: try entrada.datosJSON())
            guard id == generacion else { return }
            guard modalidad == modalidadPreparada, modelo == modeloPreparado,
                  repeticiones == repeticionesPreparadas, motorMedicion == motorPreparado,
                  pasos == pasosPreparados, resolucion == resolucionPreparada,
                  concurrencia == concurrenciaPreparada else {
                errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.003")
                fase = .error
                return
            }
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.001", String(describing: (r.codigoSalida))))
            }
            let valor = try JSONDecoder().decode(RespuestaPrepararBenchmarkMultimedia.self, from: r.datos)
            if case .fallo(let codigo, let mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            preparacion = valor
            guard valor.estado == "preparado", let confirmacion = valor.confirmacion,
                  confirmacion.requerida, !confirmacion.huella.isEmpty,
                  confirmacion.confirmado == false else {
                throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.004"))
            }
            fase = .esperandoConfirmacion
        } catch {
            guard id == generacion else { return }
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    func confirmar(confirmacion humana: ConfirmacionHumana?) async {
        guard !lanzando, fase == .esperandoConfirmacion,
              let preparacion,
              let confirmacion = preparacion.confirmacion,
              confirmacion.confirmado == false,
              !confirmacion.huella.isEmpty else { return }
        let modalidadConfirmada = modalidad
        let modeloConfirmado = modelo
        let repeticionesConfirmadas = repeticiones
        let motorConfirmado = motorMedicion
        let versionConfirmada = versionMedicion
        let pasosConfirmados = pasos
        let resolucionConfirmada = resolucion
        let concurrenciaConfirmada = concurrencia
        let huella = confirmacion.huella
        lanzando = true
        defer { lanzando = false }
        errorTexto = nil

        guard let firma = try? await firmador.firmar(
            accion: AccionFirmableBrida.benchmarkMultimediaEjecutar.rawValue,
            huella: huella,
            confirmacion: humana
        ) else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.005")
            fase = .error
            return
        }
        guard fase == .esperandoConfirmacion,
              self.preparacion?.confirmacion?.huella == huella,
              modalidad == modalidadConfirmada, modelo == modeloConfirmado,
              repeticiones == repeticionesConfirmadas, motorMedicion == motorConfirmado,
              pasos == pasosConfirmados, resolucion == resolucionConfirmada,
              concurrencia == concurrenciaConfirmada else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.006")
            fase = .error
            return
        }

        do {
            let confirmada = DatosConfirmacionHuella(huella: huella, confirmado: true, firma: firma)
            let entrada = EntradaBenchmarkMultimedia(
                modalidad: modalidadConfirmada, modelo: modeloConfirmado,
                repeticiones: repeticionesConfirmadas,
                motor: motorConfirmado.isEmpty ? nil : motorConfirmado,
                motorVersion: versionConfirmada, pasos: pasosConfirmados,
                resolucion: resolucionConfirmada, concurrencia: concurrenciaConfirmada,
                confirmacion: confirmada
            )
            let r = try await ejecutor.ejecutar(.benchmarkMultimediaEjecutar,
                                                jsonStdin: try entrada.datosJSON())
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.001", String(describing: (r.codigoSalida))))
            }
            let aceptada = try JSONDecoder().decode(RespuestaPrepararBenchmarkMultimedia.self, from: r.datos)
            if case .fallo(let codigo, let mensaje) = aceptada.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            guard aceptada.estado == "aceptado", let jobId = aceptada.jobId, !jobId.isEmpty else {
                throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.007"))
            }
            self.preparacion = aceptada
            trabajo = TrabajoBenchmarkMultimedia(jobId: jobId, estado: .aceptado,
                                                 paso: nil, progreso: nil, cancelable: false, hijos: [])
            fase = .ejecutando
            iniciarObservador()
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    func consultar() async {
        guard let trabajo else { return }
        do {
            let r = try await ejecutor.ejecutar(.trabajoEstado(trabajo.jobId), jsonStdin: nil)
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.008", String(describing: (r.codigoSalida))))
            }
            let padre = try JSONDecoder().decode(EstadoTrabajoBenchmarkMultimedia.self, from: r.datos)
            guard padre.jobId == trabajo.jobId, padre.tipo == "benchmark_multimedia" else {
                throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.009"))
            }
            var hijos: [TrabajoHijoBenchmarkMultimedia] = []
            for hijoId in padre.hijos.prefix(5) {
                do {
                    let estadoHijo = try await ejecutor.ejecutar(.trabajoEstado(hijoId), jsonStdin: nil)
                    let hijo = try JSONDecoder().decode(EstadoGenerar.self, from: estadoHijo.datos)
                    hijos.append(TrabajoHijoBenchmarkMultimedia(id: hijoId, estado: hijo.estado,
                                                                 paso: hijo.paso,
                                                                 cancelable: hijo.cancelable ?? false))
                } catch {
                    hijos.append(TrabajoHijoBenchmarkMultimedia(id: hijoId, estado: .error,
                                                                 paso: TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.010"), cancelable: false))
                }
            }
            self.trabajo = TrabajoBenchmarkMultimedia(jobId: padre.jobId, estado: padre.estado,
                                                      paso: padre.paso, progreso: padre.progreso,
                                                      cancelable: padre.cancelable,
                                                      hijos: hijos)
            if Self.esTerminal(padre.estado) {
                observador = nil   // acaba solo: cancelarlo cortaría la lectura que viene ahora, que es suya
                fase = padre.estado == .completado ? .listo : .error
                await cargarHistorial()
            }
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
            detenerObservador()
        }
    }

    func cancelarHijo(_ id: String) async {
        guard trabajo?.hijos.contains(where: { $0.id == id && $0.cancelable }) == true else { return }
        await acciones.unaVez(id) { await cancelarEnServicio(id) }
    }

    private func cancelarEnServicio(_ id: String) async {
        do {
            let r = try await ejecutor.ejecutar(.trabajoCancelar(id), jsonStdin: nil)
            guard r.codigoSalida == 0 else {
                throw r.motivo ?? ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.011", String(describing: (r.codigoSalida))))
            }
            let estado = try JSONDecoder().decode(EstadoGenerar.self, from: r.datos)
            if let indice = trabajo?.hijos.firstIndex(where: { $0.id == id }) {
                trabajo?.hijos[indice].estado = estado.estado
                trabajo?.hijos[indice].paso = estado.paso
                trabajo?.hijos[indice].cancelable = estado.cancelable ?? false
            }
        } catch {
            errorTexto = Self.texto(error)
        }
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    static func esTerminal(_ estado: EstadoTrabajo) -> Bool {
        [.completado, .fallido, .cancelado, .error].contains(estado)
    }

    static func texto(_ error: Error) -> String {
        if let error = error as? ErrorBackend {
            switch error {
            case .fallo(_, let mensaje), .datosNoValidos(let mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacenbenchmarksmultimediaswift.012")
            }
        }
        return ErrorLegible.causa(error)
    }

    private func cargarHistorial() async {
        do {
            let r = try await ejecutor.ejecutar(.benchmarkMultimedia, jsonStdin: nil)
            guard r.codigoSalida == 0 else { return }
            let valor = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: r.datos)
            guard valor.error == .ninguno else { return }
            respuesta = valor
            ajustarMedicion()
        } catch {
            errorTexto = Self.texto(error)
        }
    }

    private func ajustarModelo(_ fijado: String?) {
        if let fijado {
            modelo = fijado
        } else if !modelosDisponibles.contains(modelo) {
            modelo = modelosDisponibles.first ?? ""
        }
        if !motoresDisponibles.contains(motor) { motor = "" }
        ajustarMedicion()
    }

    /// El motor y los parámetros de la medida se recalculan cuando cambian el
    /// modelo, la modalidad o los recursos: nunca queda una pareja imposible.
    private func ajustarMedicion() {
        let opciones = motoresMedicion
        if opciones.isEmpty {
            motorMedicion = ""
        } else if !opciones.contains(where: { $0.0 == motorMedicion }) {
            motorMedicion = opciones[0].0
        }
        if let regla = plantillaMedicion?.parametros["pasos"], regla.tipo == .entero,
           !pasosDisponibles.isEmpty {
            if let actual = pasos, pasosDisponibles.contains(actual) {
                // Se conserva la elección si sigue siendo válida.
            } else {
                let defecto = Int(regla.defecto?.numero ?? 0)
                pasos = pasosDisponibles.contains(defecto) ? defecto : pasosDisponibles[0]
            }
        } else {
            pasos = nil
        }
        let resoluciones = resolucionesDisponibles
        if !resoluciones.isEmpty {
            if let actual = resolucion, resoluciones.contains(actual) {
                // Se conserva la elección si sigue siendo válida.
            } else {
                resolucion = Self.resolucionPreferida(plantillaMedicion, disponibles: resoluciones)
            }
        } else {
            resolucion = nil
        }
        concurrencia = min(max(concurrencia, 1), 4)
    }

    private static func resolucionPreferida(_ plantilla: PlantillaRecursoGenerar?,
                                            disponibles: [String]) -> String {
        if let ancho = plantilla?.parametros["ancho"]?.defecto?.numero,
           let alto = plantilla?.parametros["alto"]?.defecto?.numero {
            let cuadrado = "\(Int(ancho))x\(Int(alto))"
            if disponibles.contains(cuadrado) { return cuadrado }
        }
        return disponibles[0]
    }

    private static func cabe(_ lado: Int, en regla: ReglaParametroGenerar) -> Bool {
        let minimo = Int(regla.min ?? 0)
        let maximo = Int(regla.max ?? 99_999)
        let multiplo = max(regla.multiplo ?? 1, 1)
        return lado >= minimo && lado <= maximo && lado % multiplo == 0
    }

    private func modelosMedibles(_ modalidad: ModalidadBenchmarkMultimedia) -> [String] {
        guard let recursos else { return [] }
        let tipo: TipoGeneracion
        switch modalidad {
        case .imagen: tipo = .imagen
        case .video: tipo = .video
        case .musica: tipo = .musica
        // Las plantillas de voz publican `audio_voz`; `voz` es la clave de la galería.
        case .audioVoz: tipo = .audioVoz
        case .tresD: tipo = .tresD
        case .embeddings, .decision: return []
        }
        let referencias = Set(recursos.plantillas.filter { plantilla in
            plantilla.tipo == tipo && !Self.plantillaExcluida(plantilla.id)
        }.map(\.referencia))
        return Array(Set(recursos.recursos.filter { recurso in
            !recurso.esLoRA && recurso.verificado != false
                && recurso.plantillas.contains(where: referencias.contains)
        }.map(\.id))).sorted()
    }

    private static func plantillaExcluida(_ id: String) -> Bool {
        let valor = id.lowercased()
        return ["img2img", "inpaint", "cover", "clonacion", "conversion", "stt", "upscale"]
            .contains { valor.contains($0) }
    }

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                await self.consultar()
                if self.trabajo.map({ Self.esTerminal($0.estado) }) ?? true { return }
            }
        }
    }
}
