//
//  AlmacenComparacion.swift — estado y orquestación de la comparación lado a lado
//
//  Gestiona 2–4 columnas con modelo y perfil propios, transmisión simultánea por
//  columna con parada independiente, guardia de carga y RAM, copia, votación, notas y
//  persistencia en el historial con la etiqueta «comparación».
//

import Foundation
import Observation
import GestorModelosCore

@Observable
@MainActor
final class AlmacenComparacion {
    static let minimoColumnas = 2
    static let maximoColumnas = 4

    var prompt = ""
    private(set) var ultimoPromptEnviado = ""
    var columnas: [ColumnaComparacion]
    private(set) var modelosGateway: [ModeloGatewayComparacion] = []
    private(set) var cargandoModelos = false
    private(set) var errorGateway: String?
    private(set) var conversacionID: UUID?
    private(set) var guardadaEnHistorial = false
    private(set) var avisoHistorial: String?
    private(set) var confirmacionPendiente: ConfirmacionCargaComparacion?
    private(set) var bloqueoRAM: BloqueoRAMComparacion?
    private(set) var comparacionesGuardadas: [ConversacionVLM] = []

    /// Entradas de inventario y memoria inyectadas desde `AlmacenApp` para la guardia de carga.
    var inventarioModelos: [GuardiaCargaComparacion.EntradaModelo] = []
    var ramDisponibleGib: Double?
    var serviciosCompartidosActivos: [String] = []
    var perfilesPorModelo: [String: ParametrosChatPerfil] = [:]

    /// Acción para ejecutar la carga real de un modelo tras confirmación explícita.
    var cargadorModeloConfirmado: ((String) async throws -> Void)?

    private let transporte: any TransporteComparacion
    private let repositorio: any RepositorioConversacionesVLM
    private var tareasPorColumna: [UUID: Task<Void, Never>] = [:]
    private var medidoresPorColumna: [UUID: MedidorRespuestaChatVLM] = [:]
    private var cargadoInicial = false

    init(
        transporte: any TransporteComparacion = ClienteGatewayComparacion(),
        repositorio: any RepositorioConversacionesVLM = DirectorioConversacionesVLM(),
        columnasIniciales: [ColumnaComparacion]? = nil
    ) {
        self.transporte = transporte
        self.repositorio = repositorio
        defer { OcupacionBrida.compartida.registrar(self) { $0.hayStreamingEnCurso ? .respuesta : nil } }
        if let columnasIniciales, columnasIniciales.count >= Self.minimoColumnas {
            self.columnas = Array(columnasIniciales.prefix(Self.maximoColumnas))
        } else {
            self.columnas = [
                ColumnaComparacion(modeloId: "", perfil: .preset(.preciso)),
                ColumnaComparacion(modeloId: "", perfil: .preset(.creativo)),
            ]
        }
    }

    var hayStreamingEnCurso: Bool {
        columnas.contains { $0.estado.enCurso }
    }

    var puedeAnadirColumna: Bool {
        columnas.count < Self.maximoColumnas && !hayStreamingEnCurso
    }

    var puedeQuitarColumna: Bool {
        columnas.count > Self.minimoColumnas && !hayStreamingEnCurso
    }

    var modelosParaSelector: [ModeloGatewayComparacion] {
        var resultado: [ModeloGatewayComparacion] = []
        var vistos = Set<String>()
        for m in modelosGateway where vistos.insert(m.id).inserted {
            resultado.append(m)
        }
        for entrada in inventarioModelos where vistos.insert(entrada.id).inserted {
            resultado.append(ModeloGatewayComparacion(
                id: entrada.id,
                nombre: entrada.nombre,
                servidoPorGateway: false
            ))
        }
        return resultado
    }

    var puedeEnviar: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !hayStreamingEnCurso
            && columnas.count >= Self.minimoColumnas
            && columnas.allSatisfy { !$0.modeloId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: - Carga inicial

    func cargar(forzar: Bool = false) async {
        if cargadoInicial && !forzar { return }
        cargadoInicial = true
        await refrescarModelosGateway()
        cargarComparacionesDelHistorial()
    }

    func refrescarModelosGateway() async {
        cargandoModelos = true
        errorGateway = nil
        defer { cargandoModelos = false }
        do {
            modelosGateway = try await transporte.modelosDisponibles()
            asignarModeloPorDefectoSiFalta()
        } catch {
            modelosGateway = []
            errorGateway = error.localizedDescription
            asignarModeloPorDefectoSiFalta()
        }
    }

    func sincronizarConInventario(
        inventario: [GuardiaCargaComparacion.EntradaModelo],
        ramDisponibleGib: Double?,
        serviciosCompartidos: [String],
        perfiles: [String: ParametrosChatPerfil]
    ) {
        self.inventarioModelos = inventario
        self.ramDisponibleGib = ramDisponibleGib
        self.serviciosCompartidosActivos = serviciosCompartidos
        self.perfilesPorModelo = perfiles
        asignarModeloPorDefectoSiFalta()
    }

    private func asignarModeloPorDefectoSiFalta() {
        let preferido = modelosGateway.first?.id
            ?? inventarioModelos.first(where: \.activo)?.id
            ?? inventarioModelos.first?.id
        guard let preferido else { return }
        for indice in columnas.indices where columnas[indice].modeloId.isEmpty {
            columnas[indice].modeloId = preferido
        }
    }

    // MARK: - Gestión de columnas (2–4)

    func anadirColumna() {
        guard puedeAnadirColumna else { return }
        let modeloBase = columnas.last?.modeloId
            ?? modelosGateway.first?.id
            ?? inventarioModelos.first?.id
            ?? ""
        let perfilesUsados = Set(columnas.map(\.perfil))
        let siguientePerfil: PerfilColumnaComparacion = [
            PerfilColumnaComparacion.preset(.equilibrado),
            .preset(.codigo),
            .preset(.preciso),
            .preset(.creativo),
            .activo,
        ].first(where: { !perfilesUsados.contains($0) }) ?? .preset(.equilibrado)
        columnas.append(ColumnaComparacion(modeloId: modeloBase, perfil: siguientePerfil))
    }

    func quitarColumna(id: UUID) {
        guard puedeQuitarColumna else { return }
        tareasPorColumna[id]?.cancel()
        tareasPorColumna.removeValue(forKey: id)
        columnas.removeAll { $0.id == id }
    }

    func nuevaComparacion() {
        detenerTodas()
        conversacionID = nil
        guardadaEnHistorial = false
        avisoHistorial = nil
        ultimoPromptEnviado = ""
        bloqueoRAM = nil
        confirmacionPendiente = nil
        for i in columnas.indices {
            columnas[i].estado = .inactivo
            columnas[i].texto = ""
            columnas[i].razonamiento = ""
            columnas[i].truncado = false
            columnas[i].metricas = nil
            columnas[i].voto = .ninguno
            columnas[i].nota = ""
        }
    }

    // MARK: - Envío con guardia de carga y RAM

    func solicitarEnvio() {
        let limpio = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty, !hayStreamingEnCurso else { return }
        bloqueoRAM = nil
        confirmacionPendiente = nil

        let evaluacion = GuardiaCargaComparacion.evaluar(
            modelosSeleccionados: columnas.map(\.modeloId),
            modelosGateway: Set(modelosGateway.map(\.id)),
            inventario: inventarioModelos,
            ramDisponibleGib: ramDisponibleGib,
            serviciosCompartidos: serviciosCompartidosActivos
        )

        switch evaluacion {
        case .listo:
            iniciarTransmision(prompt: limpio)
        case .requiereConfirmacion(let confirmacion):
            confirmacionPendiente = confirmacion
            let idsPendientes = Set(confirmacion.modelos.map(\.id))
            for i in columnas.indices where idsPendientes.contains(columnas[i].modeloId) {
                columnas[i].estado = .esperandoConfirmacion
            }
        case .bloqueadoPorRAM(let bloqueo):
            bloqueoRAM = bloqueo
        }
    }

    func cancelarConfirmacionCarga() {
        confirmacionPendiente = nil
        for i in columnas.indices where columnas[i].estado == .esperandoConfirmacion {
            columnas[i].estado = .inactivo
        }
    }

    func confirmarCargaYEnviar() async {
        guard let confirmacion = confirmacionPendiente else { return }
        confirmacionPendiente = nil
        let limpio = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }

        if !confirmacion.modelos.isEmpty {
            guard let cargador = cargadorModeloConfirmado else {
                for modelo in confirmacion.modelos {
                    for i in columnas.indices where columnas[i].modeloId == modelo.id {
                        columnas[i].estado = .error(TextosZona02a.t("zona02a.compararalmacencomparacionswift.001"))
                    }
                }
                return
            }
            for modelo in confirmacion.modelos {
                do {
                    try await cargador(modelo.id)
                } catch {
                    for i in columnas.indices where columnas[i].modeloId == modelo.id {
                        columnas[i].estado = .error(TextosZona02a.t("zona02a.compararalmacencomparacionswift.002", String(describing: (error.localizedDescription))))
                    }
                    return
                }
            }
            await refrescarModelosGateway()
        }
        iniciarTransmision(prompt: limpio)
    }

    private func iniciarTransmision(prompt textoPrompt: String) {
        ultimoPromptEnviado = textoPrompt
        conversacionID = UUID()
        guardadaEnHistorial = false
        avisoHistorial = nil
        medidoresPorColumna.removeAll()

        for i in columnas.indices {
            columnas[i].estado = .transmitiendo
            columnas[i].texto = ""
            columnas[i].razonamiento = ""
            columnas[i].truncado = false
            columnas[i].metricas = nil
            columnas[i].voto = .ninguno
            columnas[i].nota = ""
        }

        let snapshot = columnas
        for columna in snapshot {
            let perfilActivo = perfilesPorModelo[columna.modeloId]
            let params = columna.perfil.parametrosEfectivos(perfilActivo: perfilActivo)
            let solicitud = SolicitudColumnaComparacion(
                modeloId: columna.modeloId,
                prompt: textoPrompt,
                parametros: params
            )
            let idColumna = columna.id
            medidoresPorColumna[idColumna] = MedidorRespuestaChatVLM(comienzo: Date.timeIntervalSinceReferenceDate)
            let flujo = transporte.transmitir(solicitud)
            let tarea = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    for try await evento in flujo {
                        if Task.isCancelled { break }
                        self.aplicarEvento(evento, en: idColumna)
                    }
                    if !Task.isCancelled {
                        self.finalizarColumnaSiTransmitiendo(idColumna)
                    }
                } catch is CancellationError {
                    self.marcarColumnaDetenida(idColumna)
                } catch {
                    if Task.isCancelled {
                        self.marcarColumnaDetenida(idColumna)
                    } else {
                        self.marcarColumnaError(idColumna, mensaje: error.localizedDescription)
                    }
                }
                self.tareasPorColumna.removeValue(forKey: idColumna)
                self.medidoresPorColumna.removeValue(forKey: idColumna)
                if !self.hayStreamingEnCurso {
                    self.guardarEnHistorial()
                }
            }
            tareasPorColumna[idColumna] = tarea
        }
    }

    private func aplicarEvento(_ evento: EventoChatVLM, en idColumna: UUID) {
        guard let i = columnas.firstIndex(where: { $0.id == idColumna }) else { return }
        let ahora = Date.timeIntervalSinceReferenceDate
        medidoresPorColumna[idColumna]?.registrar(evento, en: ahora)
        switch evento {
        case .texto(let delta):
            columnas[i].texto += delta
        case .razonamiento(let delta):
            columnas[i].razonamiento += delta
        case .metricas:
            if let medidor = medidoresPorColumna[idColumna] {
                columnas[i].metricas = medidor.metricas
            }
        case .fin(let fin):
            if let textoCompleto = fin.texto, columnas[i].texto.isEmpty {
                columnas[i].texto = textoCompleto
            }
            if let razonamientoCompleto = fin.razonamiento, columnas[i].razonamiento.isEmpty {
                columnas[i].razonamiento = razonamientoCompleto
            }
            columnas[i].truncado = fin.truncado
            if let medidor = medidoresPorColumna[idColumna] {
                columnas[i].metricas = medidor.metricas
            }
            if columnas[i].estado == .transmitiendo {
                columnas[i].estado = .completado
            }
        case .error(let mensaje):
            columnas[i].estado = .error(mensaje)
        case .llamadaHerramienta, .resultadoHerramienta:
            break
        }
    }

    private func finalizarColumnaSiTransmitiendo(_ idColumna: UUID) {
        guard let i = columnas.firstIndex(where: { $0.id == idColumna }) else { return }
        if columnas[i].estado == .transmitiendo {
            columnas[i].estado = .completado
        }
    }

    private func marcarColumnaDetenida(_ idColumna: UUID) {
        guard let i = columnas.firstIndex(where: { $0.id == idColumna }) else { return }
        if columnas[i].estado == .transmitiendo {
            columnas[i].estado = .detenido
        }
    }

    private func marcarColumnaError(_ idColumna: UUID, mensaje: String) {
        guard let i = columnas.firstIndex(where: { $0.id == idColumna }) else { return }
        columnas[i].estado = .error(mensaje)
    }

    // MARK: - Parada independiente por columna

    func detener(columnaID: UUID) {
        tareasPorColumna[columnaID]?.cancel()
        tareasPorColumna.removeValue(forKey: columnaID)
        marcarColumnaDetenida(columnaID)
        if !hayStreamingEnCurso && !ultimoPromptEnviado.isEmpty {
            guardarEnHistorial()
        }
    }

    func detenerTodas() {
        let ids = Array(tareasPorColumna.keys)
        for id in ids {
            tareasPorColumna[id]?.cancel()
            marcarColumnaDetenida(id)
        }
        tareasPorColumna.removeAll()
        if !ultimoPromptEnviado.isEmpty {
            guardarEnHistorial()
        }
    }

    // MARK: - Votación y notas

    func votar(columnaID: UUID, voto: VotoColumnaComparacion) {
        guard let i = columnas.firstIndex(where: { $0.id == columnaID }) else { return }
        columnas[i].voto = (columnas[i].voto == voto) ? .ninguno : voto
        if !ultimoPromptEnviado.isEmpty && !hayStreamingEnCurso {
            guardarEnHistorial()
        }
    }

    func actualizarNota(columnaID: UUID, nota: String) {
        guard let i = columnas.firstIndex(where: { $0.id == columnaID }) else { return }
        columnas[i].nota = nota
        if !ultimoPromptEnviado.isEmpty && !hayStreamingEnCurso {
            guardarEnHistorial()
        }
    }

    // MARK: - Persistencia en historial con etiqueta «comparación»

    @discardableResult
    func guardarEnHistorial() -> ConversacionVLM? {
        guard !ultimoPromptEnviado.isEmpty else { return nil }
        let id = conversacionID ?? UUID()
        conversacionID = id

        let registros = columnas.map { col -> RegistroColumnaComparacionVLM in
            let mensajeError: String?
            if case let .error(msg) = col.estado { mensajeError = msg } else { mensajeError = nil }
            return RegistroColumnaComparacionVLM(
                id: col.id,
                modeloId: col.modeloId,
                perfilClave: col.perfil.clave,
                perfilTitulo: col.perfil.titulo,
                texto: col.texto,
                razonamiento: col.razonamiento.isEmpty ? nil : col.razonamiento,
                detenida: col.estado == .detenido,
                truncada: col.truncado,
                error: mensajeError,
                metricas: col.metricas,
                voto: col.voto,
                nota: col.nota
            )
        }

        let resumenMarkdown = Self.construirResumenMarkdown(columnas: registros)
        let ahora = ArgumentosCaptura.ahora()
        var conversacion = ConversacionVLM(
            id: id,
            titulo: Self.tituloParaPrompt(ultimoPromptEnviado),
            tituloManual: false,
            creada: ahora,
            actualizada: ahora,
            modelo: columnas.first?.modeloId ?? "",
            razonamiento: .off,
            mensajes: [
                MensajeConversacionVLM(rol: .usuario, texto: ultimoPromptEnviado, creado: ahora),
                MensajeConversacionVLM(rol: .modelo, texto: resumenMarkdown, creado: ahora),
            ],
            fijada: false,
            carpetaID: nil,
            harness: nil,
            etiquetas: [ConversacionVLM.etiquetaComparacion],
            comparacion: RegistroComparacionVLM(prompt: ultimoPromptEnviado, columnas: registros)
        )
        conversacion.actualizada = ahora

        do {
            try repositorio.guardar(conversacion)
            guardadaEnHistorial = true
            avisoHistorial = TextosZona02a.t("zona02a.compararalmacencomparacionswift.003")
            cargarComparacionesDelHistorial()
            return conversacion
        } catch {
            guardadaEnHistorial = false
            avisoHistorial = TextosZona02a.t("zona02a.compararalmacencomparacionswift.004")
            return nil
        }
    }

    func cargarComparacionesDelHistorial() {
        guard let todas = try? repositorio.cargar() else { return }
        comparacionesGuardadas = todas.filter {
            $0.etiquetas.contains(ConversacionVLM.etiquetaComparacion) || $0.comparacion != nil
        }
    }

    func restaurar(_ conversacion: ConversacionVLM) {
        guard let registro = conversacion.comparacion,
              registro.columnas.count >= Self.minimoColumnas else { return }
        detenerTodas()
        conversacionID = conversacion.id
        prompt = registro.prompt
        ultimoPromptEnviado = registro.prompt
        columnas = Array(registro.columnas.prefix(Self.maximoColumnas)).map { col in
            let estado: EstadoColumnaComparacion
            if let error = col.error {
                estado = .error(error)
            } else if col.detenida {
                estado = .detenido
            } else if !col.texto.isEmpty {
                estado = .completado
            } else {
                estado = .inactivo
            }
            return ColumnaComparacion(
                id: col.id,
                modeloId: col.modeloId,
                perfil: PerfilColumnaComparacion(clave: col.perfilClave),
                estado: estado,
                texto: col.texto,
                razonamiento: col.razonamiento ?? "",
                truncado: col.truncada,
                metricas: col.metricas,
                voto: col.voto,
                nota: col.nota
            )
        }
        guardadaEnHistorial = true
        avisoHistorial = TextosZona02a.t("zona02a.compararalmacencomparacionswift.005")
    }

    static func tituloParaPrompt(_ prompt: String) -> String {
        let limpio = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return TextosZona02a.t("zona02a.compararalmacencomparacionswift.006") }
        let prefijo = TextosZona02a.t("zona02a.compararalmacencomparacionswift.007")
        let limiteTexto = max(12, 56 - prefijo.count)
        if limpio.count > limiteTexto {
            return prefijo + String(limpio.prefix(limiteTexto)) + "…"
        }
        return prefijo + limpio
    }

    static func construirResumenMarkdown(columnas: [RegistroColumnaComparacionVLM]) -> String {
        columnas.enumerated().map { indice, col in
            var lineas: [String] = []
            lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.024", String(describing: (indice + 1)), String(describing: (NombreModelo.presentable(col.modeloId))), String(describing: (col.perfilTitulo))))
            if let m = col.metricas, m.tieneAlgunaMetricaComparacion {
                lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.008", String(describing: (m.textoTTFTComparacion)), String(describing: (m.textoDecodeComparacion))))
            }
            if col.voto != .ninguno {
                lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.019", String(describing: (col.voto.etiqueta))))
            }
            if !col.nota.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.020", String(describing: (col.nota.trimmingCharacters(in: .whitespacesAndNewlines)))))
            }
            if let error = col.error {
                lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.009", String(describing: (error))))
            } else if col.detenida {
                lineas.append(TextosZona02a.t("zona02a.compararalmacencomparacionswift.010"))
            }
            if !col.texto.isEmpty {
                lineas.append("")
                lineas.append(col.texto)
            }
            return lineas.joined(separator: "\n")
        }.joined(separator: "\n\n---\n\n")
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Semilla y carga de capturas (solo --captura-comparar=...)

    func prepararCaptura(escenario: String) {
        cargadoInicial = true
        modelosGateway = [
            ModeloGatewayComparacion(id: "inkling-2-mini", nombre: "Inkling 2 Mini", servidoPorGateway: true),
            ModeloGatewayComparacion(id: "qwen3.5-0.8b", nombre: "Qwen3.5 0.8B", servidoPorGateway: true),
        ]

        let rutaJSON: String? = if escenario.hasPrefix("/") {
            escenario
        } else if escenario == "real" {
            ProcessInfo.processInfo.environment["BRIDA_CAPTURA_COMPARAR_JSON"]
                ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("brida-g8-aceptacion-real.json")
        } else {
            nil
        }

        if let rutaJSON,
           let datos = try? Data(contentsOf: URL(fileURLWithPath: rutaJSON)),
           let registro = try? JSONDecoder().decode(RegistroComparacionVLM.self, from: datos),
           registro.columnas.count >= Self.minimoColumnas {
            prompt = registro.prompt
            ultimoPromptEnviado = registro.prompt
            guardadaEnHistorial = true
            avisoHistorial = TextosZona02a.t("zona02a.compararalmacencomparacionswift.021")
            columnas = Array(registro.columnas.prefix(Self.maximoColumnas)).map { col in
                ColumnaComparacion(
                    id: col.id,
                    modeloId: col.modeloId,
                    perfil: PerfilColumnaComparacion(clave: col.perfilClave),
                    estado: col.error.map { .error($0) } ?? (col.detenida ? .detenido : .completado),
                    texto: col.texto,
                    razonamiento: col.razonamiento ?? "",
                    truncado: col.truncada,
                    metricas: col.metricas,
                    voto: col.voto,
                    nota: col.nota
                )
            }
            return
        }

        prompt = TextosZona02a.t("zona02a.compararalmacencomparacionswift.011")
        ultimoPromptEnviado = prompt
        guardadaEnHistorial = true
        avisoHistorial = TextosZona02a.t("zona02a.compararalmacencomparacionswift.021")

        let col1 = ColumnaComparacion(
            modeloId: "inkling-2-mini",
            perfil: .preset(.preciso),
            estado: .completado,
            texto: TextosZona02a.t("zona02a.almacencomparacion.demo_lista"),
            metricas: MetricasRespuestaVLM(
                primerTokenS: 0.14,
                tokensEntrada: 28,
                tokensSalida: 68,
                prefillTokS: 342.0,
                decodeTokS: 79.4,
                decodeTokSCalculado: nil
            ),
            voto: .positiva,
            nota: TextosZona02a.t("zona02a.compararalmacencomparacionswift.012")
        )

        let col2 = ColumnaComparacion(
            modeloId: "inkling-2-mini",
            perfil: .preset(.creativo),
            estado: .completado,
            texto: TextosZona02a.t("zona02a.almacencomparacion.demo_amplia"),
            metricas: MetricasRespuestaVLM(
                primerTokenS: 0.21,
                tokensEntrada: 28,
                tokensSalida: 74,
                decodeTokS: 74.8,
                decodeTokSCalculado: true
            ),
            voto: .ninguno,
            nota: ""
        )

        if escenario == "4col" {
            let col3 = ColumnaComparacion(
                modeloId: "inkling-2-mini",
                perfil: .preset(.codigo),
                estado: .completado,
                texto: TextosZona02a.t("zona02a.almacencomparacion.demo_codigo"),
                metricas: MetricasRespuestaVLM(
                    primerTokenS: 0.16,
                    tokensEntrada: 32,
                    tokensSalida: 52,
                    prefillTokS: 318.0,
                    decodeTokS: 81.2,
                    decodeTokSCalculado: nil
                ),
                voto: .ninguno,
                nota: TextosZona02a.t("zona02a.compararalmacencomparacionswift.013")
            )
            let col4 = ColumnaComparacion(
                modeloId: "inkling-2-mini",
                perfil: .preset(.equilibrado),
                estado: .detenido,
                texto: TextosZona02a.t("zona02a.compararalmacencomparacionswift.014"),
                metricas: MetricasRespuestaVLM(
                    primerTokenS: 0.19,
                    tokensEntrada: 28,
                    tokensSalida: 24,
                    decodeTokS: 68.5,
                    decodeTokSCalculado: true
                ),
                voto: .negativa,
                nota: TextosZona02a.t("zona02a.compararalmacencomparacionswift.022")
            )
            columnas = [col1, col2, col3, col4]
        } else {
            columnas = [col1, col2]
        }
    }
#endif
}

// MARK: - Adaptador SSE OpenAI hacia `EventoChatVLM` y `MetricasRespuestaVLM`

nonisolated struct SolicitudColumnaComparacion: Sendable, Equatable {
    let modeloId: String
    let prompt: String
    let parametros: ParametrosEfectivosComparacion
    /// Sin pensar antes, en los modelos que lo permiten.
    var sinRazonar = false
}

nonisolated enum ErrorComparacion: Error, LocalizedError, Equatable, Sendable {
    case urlNoPermitida
    case estadoHTTP(Int, String?)
    case respuestaNoValida
    case transporte(String)

    var errorDescription: String? {
        switch self {
        case .urlNoPermitida:
            return TextosZona02a.t("zona02a.compararalmacencomparacionswift.023")
        case let .estadoHTTP(codigo, detalle):
            if let detalle, !detalle.isEmpty {
                return TextosZona02a.t("zona02a.compararalmacencomparacionswift.015", String(describing: (codigo)), String(describing: (detalle)))
            }
            return TextosZona02a.t("zona02a.compararalmacencomparacionswift.016", String(describing: (codigo)))
        case .respuestaNoValida:
            return TextosZona02a.t("zona02a.compararalmacencomparacionswift.017")
        case .transporte(let mensaje):
            return mensaje
        }
    }
}

protocol TransporteComparacion: Sendable {
    func modelosDisponibles() async throws -> [ModeloGatewayComparacion]
    func transmitir(_ solicitud: SolicitudColumnaComparacion) -> AsyncThrowingStream<EventoChatVLM, Error>
}

/// Traduce bloques SSE OpenAI (`/v1/chat/completions`) directamente a `EventoChatVLM`.
final class ParserSSEOpenAIGateway: @unchecked Sendable {
    private var buffer = ""
    private var truncado = false
    private var terminado = false
    private var acumulado = MetricasRespuestaVLM()
    private var tieneMetricas = false

    var llegoFin: Bool { terminado }

    func agregar(_ datos: Data) -> [EventoChatVLM] {
        buffer.append(String(decoding: datos, as: UTF8.self))
        buffer = buffer.replacingOccurrences(of: "\r\n", with: "\n")
        var eventos: [EventoChatVLM] = []
        while let corte = buffer.range(of: "\n\n") {
            let bloque = String(buffer[buffer.startIndex..<corte.lowerBound])
            buffer.removeSubrange(buffer.startIndex..<corte.upperBound)
            eventos.append(contentsOf: procesarBloque(bloque))
        }
        return eventos
    }

    func terminar(modelo: String) -> [EventoChatVLM] {
        var eventos: [EventoChatVLM] = []
        if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let resto = buffer
            buffer = ""
            eventos.append(contentsOf: procesarBloque(resto))
        }
        if tieneMetricas {
            eventos.append(.metricas(acumulado))
        }
        eventos.append(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: truncado, modelo: modelo)))
        return eventos
    }

    private func procesarBloque(_ bloque: String) -> [EventoChatVLM] {
        var lineasData: [String] = []
        for lineaRaw in bloque.split(separator: "\n", omittingEmptySubsequences: false) {
            let linea = lineaRaw.trimmingCharacters(in: .whitespaces)
            if linea.isEmpty || linea.hasPrefix(":") { continue }
            if linea.hasPrefix("data:") {
                lineasData.append(String(linea.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces))
            }
        }
        guard !lineasData.isEmpty else { return [] }
        let payload = lineasData.joined(separator: "\n")
        if payload == "[DONE]" {
            terminado = true
            return []
        }
        guard let datos = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            return []
        }

        var eventos: [EventoChatVLM] = []
        if let choices = json["choices"] as? [[String: Any]], let primera = choices.first {
            if let delta = primera["delta"] as? [String: Any] {
                if let razon = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
                   !razon.isEmpty {
                    eventos.append(.razonamiento(razon))
                }
                if let contenido = delta["content"] as? String, !contenido.isEmpty {
                    eventos.append(.texto(contenido))
                }
            }
            if let finish = primera["finish_reason"] as? String, finish == "length" {
                truncado = true
            }
        }

        if let usage = json["usage"] as? [String: Any] {
            if let prompt = usage["prompt_tokens"] as? Int {
                acumulado.tokensEntrada = prompt
                tieneMetricas = true
            }
            if let completion = usage["completion_tokens"] as? Int {
                acumulado.tokensSalida = completion
                tieneMetricas = true
            }
        }
        if let timings = json["timings"] as? [String: Any] {
            if let pps = timings["prompt_per_second"] as? Double, pps > 0 {
                acumulado.prefillTokS = pps
                tieneMetricas = true
            }
            if let tps = timings["predicted_per_second"] as? Double, tps > 0 {
                acumulado.decodeTokS = tps
                tieneMetricas = true
            }
            if acumulado.tokensSalida == nil, let n = timings["predicted_n"] as? Int {
                acumulado.tokensSalida = n
                tieneMetricas = true
            }
            if acumulado.tokensEntrada == nil, let n = timings["prompt_n"] as? Int {
                acumulado.tokensEntrada = n
                tieneMetricas = true
            }
        }
        if let mtplx = json["mtplx_stats"] as? [String: Any] {
            if acumulado.decodeTokS == nil, let tokS = mtplx["tok_s"] as? Double, tokS > 0 {
                acumulado.decodeTokS = tokS
                tieneMetricas = true
            }
        }
        return eventos
    }
}

/// Cliente loopback hacia el gateway local OpenAI-compatible, el gestor de OMP.
final class ClienteGatewayComparacion: TransporteComparacion, @unchecked Sendable {
    static var urlGatewayPorDefecto: String { ServidorGestor.vigente("omp").url.absoluteString }

    let baseURL: String
    private let sesion: URLSession

    init(baseURL: String = ClienteGatewayComparacion.urlGatewayPorDefecto, sesion: URLSession? = nil) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        if let sesion {
            self.sesion = sesion
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.httpCookieStorage = nil
            cfg.httpShouldSetCookies = false
            cfg.httpCookieAcceptPolicy = .never
            cfg.urlCache = nil
            cfg.urlCredentialStorage = nil
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.sesion = URLSession(configuration: cfg)
        }
    }

    static func esURLPermitida(_ valor: String) -> Bool {
        CatalogoHarnessChat.esLoopback(valor)
    }

    func modelosDisponibles() async throws -> [ModeloGatewayComparacion] {
        guard Self.esURLPermitida(baseURL), let url = URL(string: "\(baseURL)/models") else {
            throw ErrorComparacion.urlNoPermitida
        }
        var peticion = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        peticion.httpMethod = "GET"
        let (datos, respuesta) = try await sesion.data(for: peticion)
        guard let http = respuesta as? HTTPURLResponse else { throw ErrorComparacion.respuestaNoValida }
        guard http.statusCode == 200 else { throw ErrorComparacion.estadoHTTP(http.statusCode, nil) }
        guard let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let lista = objeto["data"] as? [[String: Any]] else {
            throw ErrorComparacion.respuestaNoValida
        }
        return lista.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            let nombre = (item["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ModeloGatewayComparacion(id: id, nombre: nombre, servidoPorGateway: true)
        }
    }

    /// Lo que explica el servidor en una respuesta de error, en el idioma de la persona; si no es suya, el texto tal cual.
    static func explicacion(_ cuerpo: Data) -> String? {
        let textoTalCual = String(data: cuerpo, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let objeto = try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any]
            let mensaje = (objeto?["error"] as? [String: Any])?["message"] as? String
            return mensaje.map { FrasesServicio.compartidas.t($0) } ?? textoTalCual
        } catch {
            return textoTalCual
        }
    }

    func transmitir(_ solicitud: SolicitudColumnaComparacion) -> AsyncThrowingStream<EventoChatVLM, Error> {
        let baseURL = self.baseURL
        let sesion = self.sesion
        return AsyncThrowingStream { continuacion in
            let tarea = Task {
                do {
                    try await Self.ejecutarFlujo(
                        baseURL: baseURL,
                        sesion: sesion,
                        solicitud: solicitud,
                        emitir: { continuacion.yield($0) }
                    )
                    continuacion.finish()
                } catch is CancellationError {
                    continuacion.finish(throwing: CancellationError())
                } catch {
                    continuacion.finish(throwing: error)
                }
            }
            continuacion.onTermination = { _ in tarea.cancel() }
        }
    }

    private static func ejecutarFlujo(
        baseURL: String,
        sesion: URLSession,
        solicitud: SolicitudColumnaComparacion,
        emitir: @Sendable (EventoChatVLM) -> Void
    ) async throws {
        guard esURLPermitida(baseURL), let url = URL(string: "\(baseURL)/chat/completions") else {
            throw ErrorComparacion.urlNoPermitida
        }
        var mensajes: [[String: String]] = []
        let sistema = solicitud.parametros.sistema.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sistema.isEmpty { mensajes.append(["role": "system", "content": sistema]) }
        mensajes.append(["role": "user", "content": solicitud.prompt])

        var campos: [String: Any] = [
            "model": solicitud.modeloId,
            "messages": mensajes,
            "temperature": solicitud.parametros.temperatura,
            "top_p": solicitud.parametros.topP,
            "max_tokens": solicitud.parametros.maxTokens,
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        if solicitud.sinRazonar { campos["chat_template_kwargs"] = ["enable_thinking": false] }
        let cuerpo = try JSONSerialization.data(withJSONObject: campos)

        var peticion = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 600)
        peticion.httpMethod = "POST"
        peticion.httpBody = cuerpo
        peticion.setValue("application/json", forHTTPHeaderField: "Content-Type")
        peticion.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (eventosRed, contRed) = AsyncStream<EventoRedGateway>.makeStream()
        let delegado = DelegadoRedGateway(continuacion: contRed)
        let tareaHTTP = sesion.dataTask(with: peticion)
        tareaHTTP.delegate = delegado
        tareaHTTP.resume()
        defer { tareaHTTP.cancel(); contRed.finish() }

        var respuestaHTTP: HTTPURLResponse?
        var cuerpoError = Data()
        let parser = ParserSSEOpenAIGateway()

        for await evento in eventosRed {
            if Task.isCancelled {
                tareaHTTP.cancel()
                throw CancellationError()
            }
            switch evento {
            case .respuesta(let r):
                respuestaHTTP = r as? HTTPURLResponse
            case .datos(let datos):
                guard let http = respuestaHTTP else { continue }
                if http.statusCode != 200 {
                    if cuerpoError.count < 4096 { cuerpoError.append(datos) }
                    continue
                }
                for ev in parser.agregar(datos) { emitir(ev) }
                if parser.llegoFin { break }
            case .fin(let error):
                if let error {
                    if let urlErr = error as? URLError, urlErr.code == .cancelled { throw CancellationError() }
                    throw ErrorComparacion.transporte(TextosZona02a.t("zona02a.compararalmacencomparacionswift.018", String(describing: (error.localizedDescription))))
                }
            }
            if parser.llegoFin { break }
        }

        if Task.isCancelled { throw CancellationError() }
        guard let http = respuestaHTTP else { throw ErrorComparacion.respuestaNoValida }
        guard http.statusCode == 200 else {
            let detalle = Self.explicacion(cuerpoError)
            throw ErrorComparacion.estadoHTTP(http.statusCode, detalle.map { String($0.prefix(160)) })
        }
        for ev in parser.terminar(modelo: solicitud.modeloId) { emitir(ev) }
    }
}

private enum EventoRedGateway: Sendable {
    case respuesta(URLResponse)
    case datos(Data)
    case fin(Error?)
}

private final class DelegadoRedGateway: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuacion: AsyncStream<EventoRedGateway>.Continuation
    init(continuacion: AsyncStream<EventoRedGateway>.Continuation) { self.continuacion = continuacion }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        continuacion.yield(.respuesta(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuacion.yield(.datos(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuacion.yield(.fin(error))
        continuacion.finish()
    }
}
