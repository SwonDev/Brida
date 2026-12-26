//
//  ComparacionRespuestasTests.swift — pruebas de comportamiento de la comparación con
//  dobles
//
//  Verifica: 2–4 columnas, streaming concurrente, parada independiente de una columna,
//  métricas del motor vs calculadas por Brida, guardia de carga y RAM (confirmación
//  explícita con memoria y aviso de servicios compartidos, bloqueo de varios modelos
//  pesados sin RAM suficiente), votación, notas y guardado en historial con la
//  etiqueta «comparación».
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Comparar respuestas lado a lado", .estadoDePruebaPropio)
struct ComparacionRespuestasTests {

    // MARK: - Dobles de prueba

    final class RepositorioMemoriaComparacion: RepositorioConversacionesVLM, @unchecked Sendable {
        private let bloqueo = NSLock()
        private var guardadas: [UUID: ConversacionVLM] = [:]

        func cargar() throws -> [ConversacionVLM] {
            bloqueo.withLock {
                Array(guardadas.values).sorted { $0.actualizada > $1.actualizada }
            }
        }

        func guardar(_ conversacion: ConversacionVLM) throws {
            bloqueo.withLock {
                guardadas[conversacion.id] = conversacion
            }
        }

        func borrar(id: UUID) throws {
            bloqueo.withLock {
                _ = guardadas.removeValue(forKey: id)
            }
        }
    }

    final class TransporteDobleComparacion: TransporteComparacion, @unchecked Sendable {
        let modelos: [ModeloGatewayComparacion]
        let manejador: @Sendable (SolicitudColumnaComparacion) -> AsyncThrowingStream<EventoChatVLM, Error>

        init(
            modelos: [ModeloGatewayComparacion] = [
                ModeloGatewayComparacion(id: "inkling-2-mini", nombre: "Inkling 2 Mini", servidoPorGateway: true),
            ],
            manejador: @escaping @Sendable (SolicitudColumnaComparacion) -> AsyncThrowingStream<EventoChatVLM, Error>
        ) {
            self.modelos = modelos
            self.manejador = manejador
        }

        func modelosDisponibles() async throws -> [ModeloGatewayComparacion] {
            modelos
        }

        func transmitir(_ solicitud: SolicitudColumnaComparacion) -> AsyncThrowingStream<EventoChatVLM, Error> {
            manejador(solicitud)
        }
    }

    // MARK: - Parser SSE OpenAI -> EventoChatVLM y MedidorRespuestaChatVLM

    @Test("El parser SSE traduce a EventoChatVLM con contenido, razonamiento, métricas del motor y omite keep-alive")
    func parserSSEConTimingsMotor() {
        let parser = ParserSSEOpenAIGateway()
        let flujo = """
        : keep-alive

        data: {"choices":[{"delta":{"reasoning_content":"Pienso..."}}]}

        data: {"choices":[{"delta":{"content":"Hola "}}]}

        data: {"choices":[{"delta":{"content":"mundo"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":8},"timings":{"prompt_per_second":310.0,"predicted_per_second":79.4}}

        data: [DONE]

        """
        let eventos = parser.agregar(Data(flujo.utf8)) + parser.terminar(modelo: "inkling-2-mini")
        #expect(eventos.contains(.razonamiento("Pienso...")))
        #expect(eventos.contains(.texto("Hola ")))
        #expect(eventos.contains(.texto("mundo")))
        #expect(eventos.contains(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini"))))

        let metricas = eventos.compactMap { ev -> MetricasRespuestaVLM? in
            if case let .metricas(m) = ev { return m }
            return nil
        }.first
        #expect(metricas?.tokensEntrada == 12)
        #expect(metricas?.tokensSalida == 8)
        #expect(metricas?.prefillTokS == 310.0)
        #expect(metricas?.decodeTokS == 79.4)
    }

    @Test("MedidorRespuestaChatVLM y MetricasChatVLM distinguen métricas del motor y calculadas por Brida")
    func metricasCalculadasPorBridaSeIndican() {
        var medidorBrida = MedidorRespuestaChatVLM(comienzo: 100.0)
        medidorBrida.registrar(.texto("Hola"), en: 100.25)
        medidorBrida.registrar(.metricas(MetricasRespuestaVLM(tokensEntrada: 15, tokensSalida: 50)), en: 101.25)
        medidorBrida.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "m")), en: 101.25)

        #expect(medidorBrida.metricas.decodeTokSCalculado == true)
        #expect(medidorBrida.metricas.textoDecodeComparacion.contains("(Brida)"))
        #expect(abs((medidorBrida.metricas.decodeTokS ?? 0) - 50.0) < 0.5)
        #expect(abs((medidorBrida.metricas.primerTokenS ?? 0) - 0.25) < 0.01)

        var medidorMotor = MedidorRespuestaChatVLM(comienzo: 100.0)
        medidorMotor.registrar(.texto("Hola"), en: 100.14)
        medidorMotor.registrar(.metricas(MetricasRespuestaVLM(tokensEntrada: 15, tokensSalida: 50, decodeTokS: 79.4)), en: 101.0)
        medidorMotor.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "m")), en: 101.0)

        #expect(medidorMotor.metricas.decodeTokSCalculado == nil)
        #expect(!medidorMotor.metricas.textoDecodeComparacion.contains("(Brida)"))
    }

    @Test("El transporte solo admite URLs locales de loopback")
    func transporteSoloLoopback() {
        #expect(ClienteGatewayComparacion.esURLPermitida("http://127.0.0.1:8792/v1"))
        #expect(ClienteGatewayComparacion.esURLPermitida("http://localhost:8792/v1"))
        #expect(!ClienteGatewayComparacion.esURLPermitida("https://api.openai.com/v1"))
        #expect(!ClienteGatewayComparacion.esURLPermitida("http://192.168.1.20:8792/v1"))
    }

    // MARK: - Guardia de carga y RAM

    @Test("Modelos ya cargados o servidos por el gateway pasan sin confirmación")
    func guardiaModelosListos() {
        let eval = GuardiaCargaComparacion.evaluar(
            modelosSeleccionados: ["inkling-2-mini", "modelo-cargado"],
            modelosGateway: ["inkling-2-mini"],
            inventario: [
                .init(id: "modelo-cargado", nombre: "Modelo Cargado", activo: true, memoriaPrevistaGib: 12, motor: "omlx"),
            ],
            ramDisponibleGib: 16,
            serviciosCompartidos: ["Inkling (:8811)", "Gateway (:8792)"]
        )
        #expect(eval == .listo)
    }

    @Test("Un modelo no cargado exige confirmación explícita con memoria estimada y aviso de servicios compartidos")
    func guardiaPideConfirmacionExplicita() {
        let eval = GuardiaCargaComparacion.evaluar(
            modelosSeleccionados: ["inkling-2-mini", "qwen-7b"],
            modelosGateway: ["inkling-2-mini"],
            inventario: [
                .init(id: "qwen-7b", nombre: "Qwen 7B", activo: false, memoriaPrevistaGib: 5.2, motor: "omlx"),
            ],
            ramDisponibleGib: 24,
            serviciosCompartidos: ["Inkling (:8811)", "Gateway (:8792)"]
        )
        guard case let .requiereConfirmacion(conf) = eval else {
            Issue.record("Se esperaba confirmación explícita, se obtuvo \(eval)")
            return
        }
        #expect(conf.modelos.map(\.id) == ["qwen-7b"])
        #expect(conf.memoriaTotalEstimadaGib == 5.2)
        #expect(conf.avisoServiciosCompartidos.contains("Inkling (:8811)"))
        #expect(conf.avisoServiciosCompartidos.contains("Gateway (:8792)"))
    }

    @Test("Nunca se cargan varios modelos pesados a la vez sin comprobar RAM o si no caben")
    func guardiaBloqueaVariosPesadosSinRAM() {
        let inventario: [GuardiaCargaComparacion.EntradaModelo] = [
            .init(id: "pesado-a", nombre: "Pesado A 32B", activo: false, memoriaPrevistaGib: 22, motor: "omlx"),
            .init(id: "pesado-b", nombre: "Pesado B 27B", activo: false, memoriaPrevistaGib: 18, motor: "llamacpp"),
        ]

        // Sin lectura de RAM disponible -> bloqueado
        let sinRAM = GuardiaCargaComparacion.evaluar(
            modelosSeleccionados: ["pesado-a", "pesado-b"],
            modelosGateway: [],
            inventario: inventario,
            ramDisponibleGib: nil,
            serviciosCompartidos: ["Gateway (:8792)"]
        )
        if case .bloqueadoPorRAM = sinRAM {
            // correcto
        } else {
            Issue.record("Debió bloquear sin RAM conocida, obtuvo \(sinRAM)")
        }

        // Con RAM insuficiente (30 GiB < 40 + 4 GiB) -> bloqueado
        let insuficiente = GuardiaCargaComparacion.evaluar(
            modelosSeleccionados: ["pesado-a", "pesado-b"],
            modelosGateway: [],
            inventario: inventario,
            ramDisponibleGib: 30,
            serviciosCompartidos: ["Gateway (:8792)"]
        )
        if case let .bloqueadoPorRAM(bloqueo) = insuficiente {
            #expect(bloqueo.memoriaNecesariaGib == 40)
            #expect(bloqueo.ramDisponibleGib == 30)
        } else {
            Issue.record("Debió bloquear por RAM insuficiente, obtuvo \(insuficiente)")
        }
    }

    // MARK: - AlmacenComparacion: columnas, streaming, parada independiente, voto, nota e historial

    @Test("Las columnas se acotan siempre entre 2 y 4")
    @MainActor
    func limitesColumnasEntre2Y4() {
        let transporte = TransporteDobleComparacion { _ in
            AsyncThrowingStream { $0.finish() }
        }
        let almacen = AlmacenComparacion(transporte: transporte, repositorio: RepositorioMemoriaComparacion())
        #expect(almacen.columnas.count == 2)
        #expect(!almacen.puedeQuitarColumna)
        #expect(almacen.puedeAnadirColumna)

        almacen.anadirColumna()
        almacen.anadirColumna()
        #expect(almacen.columnas.count == 4)
        #expect(!almacen.puedeAnadirColumna)
        almacen.anadirColumna()
        #expect(almacen.columnas.count == 4)

        almacen.quitarColumna(id: almacen.columnas[3].id)
        almacen.quitarColumna(id: almacen.columnas[2].id)
        #expect(almacen.columnas.count == 2)
        almacen.quitarColumna(id: almacen.columnas[0].id)
        #expect(almacen.columnas.count == 2)
    }

    @Test("Parar una columna detiene solo esa columna mientras la otra completa y se guarda con etiqueta «comparación»")
    @MainActor
    func paradaIndependienteYGuardadoG3() async throws {
        let repo = RepositorioMemoriaComparacion()
        let transporte = TransporteDobleComparacion { solicitud in
            AsyncThrowingStream { continuacion in
                let tarea = Task {
                    if solicitud.parametros.temperatura < 0.5 {
                        // Columna 1 (Preciso): rápida
                        continuacion.yield(.texto("Respuesta precisa"))
                        continuacion.yield(.metricas(MetricasRespuestaVLM(
                            primerTokenS: 0.12, tokensEntrada: 10, tokensSalida: 14, decodeTokS: 82.0
                        )))
                        continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: solicitud.modeloId)))
                        continuacion.finish()
                    } else {
                        // Columna 2 (Creativo): emite un trozo y queda abierta
                        // hasta que la cancelación de la columna la cierre. La
                        // espera es cancelable: no deja continuaciones colgadas.
                        continuacion.yield(.texto("Inicio creativo"))
                        do {
                            try await Task.sleep(for: .seconds(30))
                        } catch {
                            continuacion.finish(throwing: CancellationError())
                        }
                    }
                }
                continuacion.onTermination = { _ in tarea.cancel() }
            }
        }

        let almacen = AlmacenComparacion(transporte: transporte, repositorio: repo)
        await almacen.cargar()
        almacen.prompt = "Resume MLX en una frase"
        almacen.solicitarEnvio()

        // Espera a que columna 1 termine y columna 2 haya recibido el primer trozo.
        for _ in 0..<500 {
            if almacen.columnas[0].estado == .completado && !almacen.columnas[1].texto.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(almacen.columnas[0].estado == .completado)
        #expect(almacen.columnas[0].texto == "Respuesta precisa")
        #expect(almacen.columnas[1].estado == .transmitiendo)

        // Detiene solo la columna 2
        almacen.detener(columnaID: almacen.columnas[1].id)
        #expect(almacen.columnas[1].estado == .detenido)
        #expect(almacen.columnas[1].texto == "Inicio creativo")
        #expect(almacen.columnas[0].estado == .completado)

        // Vota y añade nota
        almacen.votar(columnaID: almacen.columnas[0].id, voto: .positiva)
        almacen.actualizarNota(columnaID: almacen.columnas[0].id, nota: "Más directa")

        // Verifica guardado en historial con etiqueta «comparación»
        let guardadas = try repo.cargar()
        #expect(guardadas.count == 1)
        let conv = try #require(guardadas.first)
        #expect(conv.etiquetas.contains(ConversacionVLM.etiquetaComparacion))
        #expect(conv.comparacion?.columnas.count == 2)
        #expect(conv.comparacion?.columnas[0].voto == .positiva)
        #expect(conv.comparacion?.columnas[0].nota == "Más directa")
        #expect(conv.comparacion?.columnas[1].detenida == true)

        // Verifica la búsqueda por etiqueta y exportación Markdown
        let markdown = ExportadorHistorialChatVLM.markdown(conversaciones: [conv])
        #expect(markdown.contains("Etiquetas: comparación"))
        #expect(markdown.contains("Respuesta precisa"))
    }

    @Test("Persistencia en disco en DirectorioConversacionesVLM conserva etiqueta «comparación», métricas, voto y nota al restaurar")
    @MainActor
    func persistenciaDiscoYRestauracion() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-g8-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = DirectorioConversacionesVLM(directorio: dir)
        let transporte = TransporteDobleComparacion { solicitud in
            AsyncThrowingStream { continuacion in
                continuacion.yield(.texto("Salida para \(solicitud.modeloId)"))
                continuacion.yield(.metricas(MetricasRespuestaVLM(
                    tokensEntrada: 8, tokensSalida: 16
                )))
                continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: solicitud.modeloId)))
                continuacion.finish()
            }
        }

        let almacen = AlmacenComparacion(transporte: transporte, repositorio: repo)
        await almacen.cargar()
        almacen.anadirColumna()
        almacen.anadirColumna()
        #expect(almacen.columnas.count == 4)
        almacen.prompt = "Compara cuatro perfiles"
        almacen.solicitarEnvio()

        for _ in 0..<500 {
            if !almacen.hayStreamingEnCurso && almacen.guardadaEnHistorial { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        almacen.votar(columnaID: almacen.columnas[2].id, voto: .positiva)
        almacen.actualizarNota(columnaID: almacen.columnas[2].id, nota: "Mejor estructura")

        // Recarga desde disco en un almacén nuevo
        let almacen2 = AlmacenComparacion(transporte: transporte, repositorio: repo)
        await almacen2.cargar()
        #expect(almacen2.comparacionesGuardadas.count == 1)
        let guardada = try #require(almacen2.comparacionesGuardadas.first)
        #expect(guardada.etiquetas == [ConversacionVLM.etiquetaComparacion])

        almacen2.restaurar(guardada)
        #expect(almacen2.columnas.count == 4)
        #expect(almacen2.columnas[2].voto == .positiva)
        #expect(almacen2.columnas[2].nota == "Mejor estructura")
        #expect(almacen2.columnas[0].metricas?.tokensSalida == 16)
    }

    @Test("«Confirmar y cargar» llama al cargador confirmado y cancelar nunca lo llama")
    @MainActor
    func confirmarCargaLlamaAlCargadorYCancelarNoLoHace() async throws {
        nonisolated final class RegistroLlamadas: @unchecked Sendable {
            private let bloqueo = NSLock()
            private var cargados: [String] = []
            private var enviados: [String] = []
            func registrarCarga(_ id: String) { bloqueo.withLock { cargados.append(id) } }
            func registrarEnvio(_ id: String) { bloqueo.withLock { enviados.append(id) } }
            var modelosCargados: [String] { bloqueo.withLock { cargados } }
            var solicitudesEnviadas: [String] { bloqueo.withLock { enviados } }
        }
        let registro = RegistroLlamadas()

        let transporte = TransporteDobleComparacion(
            modelos: [ModeloGatewayComparacion(id: "inkling-2-mini", nombre: "Inkling 2 Mini", servidoPorGateway: true)]
        ) { solicitud in
            registro.registrarEnvio(solicitud.modeloId)
            return AsyncThrowingStream { continuacion in
                continuacion.yield(.texto("Respuesta de \(solicitud.modeloId)"))
                continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: solicitud.modeloId)))
                continuacion.finish()
            }
        }

        let almacen = AlmacenComparacion(
            transporte: transporte,
            repositorio: RepositorioMemoriaComparacion(),
            columnasIniciales: [
                ColumnaComparacion(modeloId: "inkling-2-mini", perfil: .preset(.preciso)),
                ColumnaComparacion(modeloId: "qwen-7b-local", perfil: .preset(.creativo)),
            ]
        )
        almacen.cargadorModeloConfirmado = { modeloId in
            registro.registrarCarga(modeloId)
        }
        await almacen.cargar()
        almacen.sincronizarConInventario(
            inventario: [
                .init(id: "qwen-7b-local", nombre: "Qwen 7B Local", activo: false, memoriaPrevistaGib: 5.0, motor: "omlx"),
            ],
            ramDisponibleGib: 32,
            serviciosCompartidos: ["Gateway (:8792)"],
            perfiles: [:]
        )

        almacen.prompt = "Compara ambos modelos"
        almacen.solicitarEnvio()

        // Paso 1: cancelar NO llama al cargador ni transmite.
        #expect(almacen.confirmacionPendiente?.modelos.map(\.id) == ["qwen-7b-local"])
        #expect(almacen.columnas[1].estado == .esperandoConfirmacion)
        almacen.cancelarConfirmacionCarga()
        #expect(almacen.confirmacionPendiente == nil)
        #expect(almacen.columnas[1].estado == .inactivo)
        #expect(registro.modelosCargados.isEmpty)
        #expect(registro.solicitudesEnviadas.isEmpty)

        // Paso 2: volver a pedir y confirmar SÍ llama al cargador y luego transmite.
        almacen.solicitarEnvio()
        #expect(almacen.confirmacionPendiente?.modelos.map(\.id) == ["qwen-7b-local"])
        await almacen.confirmarCargaYEnviar()

        for _ in 0..<500 {
            if !almacen.hayStreamingEnCurso { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(registro.modelosCargados == ["qwen-7b-local"])
        #expect(Set(registro.solicitudesEnviadas) == Set(["inkling-2-mini", "qwen-7b-local"]))
        #expect(almacen.columnas[0].estado == .completado)
        #expect(almacen.columnas[1].estado == .completado)
    }

    @Test("La disposición responsiva acomoda 2 y 4 columnas en 1100, 1440 y 1920 sin desbordar")
    @MainActor
    func disposicionResponsivaAnchos() {
        // 1100 pt de ventana -> ~803 pt útiles
        #expect(VistaComparar.columnasPorFila(total: 2, anchoDisponible: 803) == 2)
        #expect(VistaComparar.columnasPorFila(total: 4, anchoDisponible: 803) == 2)
        // 1440 pt de ventana -> ~1143 pt útiles
        #expect(VistaComparar.columnasPorFila(total: 2, anchoDisponible: 1143) == 2)
        #expect(VistaComparar.columnasPorFila(total: 4, anchoDisponible: 1143) == 4)
        // 1920 pt de ventana -> ~1623 pt útiles
        #expect(VistaComparar.columnasPorFila(total: 4, anchoDisponible: 1623) == 4)
    }
}
