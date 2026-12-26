//
//  SemanticaYUsoEstudioTests.swift — frescura, cobertura, reindexado y desglose del Estudio
//
//  Todo lo que se afirma aquí sale de fixtures del contrato real: la app no
//  inventa fechas ni coberturas, y el desglose del Estudio nunca pide ni
//  muestra textos. Escribir una consulta no arranca el índice: solo la acción
//  explícita «Actualizar ahora» lo toca.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Ejecutor que además graba el stdin de cada llamada: la privacidad del
/// desglose (`textos: false`) solo se puede comprobar sobre lo que se envía.
private nonisolated final class EjecutorGrabado: @unchecked Sendable, EjecutorBackend {
    private let candado = NSLock()
    private var _llamadas: [(orden: OrdenBackend, stdin: Data?)] = []
    private let respuestas: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>

    init(_ respuestas: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>) {
        self.respuestas = respuestas
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registrar(orden, jsonStdin)
        return try respuestas(orden).get()
    }

    private func registrar(_ orden: OrdenBackend, _ stdin: Data?) {
        candado.lock()
        _llamadas.append((orden, stdin))
        candado.unlock()
    }

    func llamadas() -> [(orden: OrdenBackend, stdin: Data?)] {
        candado.lock()
        defer { candado.unlock() }
        return _llamadas
    }
}

@Suite("Semántica y Desglose del Estudio", .serialized, .estadoDePruebaPropio)
@MainActor
struct SemanticaYUsoEstudioTests {
    /// Marca temporal de la fixture «listo»:
    private let marcaFixture = Date(timeIntervalSince1970: 1_767_225_600)
    /// «Ahora» fijo de las pruebas:
    private let ahoraFijo = Date(timeIntervalSince1970: 1_767_657_600)

    private var calendarioUTC: Calendar {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendario
    }

    private func clienteEstado(registro: RegistroEjecucion, fixture: String = "artefactos_estado_listo") -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            guard case .artefactosEstado = orden else { return nil }
            return respuestaFixture(orden, fixture)
        })
    }

    private func clienteCompleto(registro: RegistroEjecucion) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            switch orden {
            case .buscarSemantico: return respuestaFixture(orden, "buscar_semantico_exito")
            case .artefactosEstado: return respuestaFixture(orden, "artefactos_estado_listo")
            case .artefactosIndexar: return respuestaFixture(orden, "artefactos_indexar_exito")
            default: return nil
            }
        })
    }

    private func clienteEstudio(fixture: String = "generaciones_listar_estudio") -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            guard case .generacionesListar = orden else { return nil }
            return respuestaFixture(orden, fixture)
        })
    }

    // MARK: - Semántica: frescura, cobertura y reindexado

    @Test("La frescura sale de la marca publicada; sin dato no se inventa hora")
    func frescura() throws {
        let listo = try Fixture.decodificar(RespuestaEstadoArtefactos.self, "artefactos_estado_listo")
        let texto = PresentacionIndiceSemantico.frescura(listo, ahora: ahoraFijo)
        #expect(texto.contains("Actualizado"))
        #expect(!texto.contains("Sin dato"))

        let sinIndice = try Fixture.decodificar(RespuestaEstadoArtefactos.self, "artefactos_estado_sin_indice")
        #expect(PresentacionIndiceSemantico.frescura(sinIndice, ahora: ahoraFijo) == "Sin preparar")

        // Sin marca temporal publicada: «Sin dato» pase lo que pase con `ahora`.
        let sinMarca = try Fixture.decodificar(RespuestaEstadoArtefactos.self, "artefactos_estado_sin_marca")
        #expect(sinMarca.actualizado == nil)
        for ahora in [Date(timeIntervalSince1970: 0), ahoraFijo, Date()] {
            #expect(PresentacionIndiceSemantico.frescura(sinMarca, ahora: ahora) == "Sin dato")
        }
    }

    @Test("La marca del estado es la fecha publicada, no la hora local")
    func marcaDelEstado() async throws {
        let registro = RegistroEjecucion()
        let indice = EstadoIndiceSemantico(cliente: clienteEstado(registro: registro))
        await indice.cargar()
        #expect(indice.fase == .listo)
        #expect(indice.marca?.capturado == marcaFixture)
        #expect(registro.snapshot() == [.artefactosEstado])
    }

    @Test("Cada causa va en su frase, y un modelo sin instalar no se enseña como un fallo")
    func coberturaYModelos() throws {
        var objeto = try Fixture.objeto("artefactos_estado_listo")
        let anterior = try JSONDecoder().decode(RespuestaEstadoArtefactos.self, from: Fixture.datos(objeto))
        #expect(PresentacionIndiceSemantico.cobertura(anterior) == "Se pueden buscar 128 de 130 archivos")
        #expect(PresentacionIndiceSemantico.problemas(anterior).frases == ["2 archivos no se pudieron preparar."])
        #expect(PresentacionIndiceSemantico.conQueBusca(anterior)
                == "Se busca con EmbeddingGemma 2. Brida lo pone al día sola cuando el Mac está en reposo.")

        objeto["problemas"] = [["causa": "tamano", "archivos": 2, "reintentable": false, "texto": "2 archivos son demasiado grandes."]]
        objeto["comprobado"] = 1_767_600_000.0
        let ahora = try JSONDecoder().decode(RespuestaEstadoArtefactos.self, from: Fixture.datos(objeto))
        #expect(PresentacionIndiceSemantico.problemas(ahora).frases == ["2 archivos son demasiado grandes."])
        #expect(!PresentacionIndiceSemantico.problemas(ahora).reintentable, "volver a probar no lo arregla: no se ofrece")
        #expect(PresentacionIndiceSemantico.frescura(ahora, ahora: ahoraFijo) != PresentacionIndiceSemantico.frescura(anterior, ahora: ahoraFijo),
                "se dice cuándo se miró por última vez, no cuándo cambió algo")

        var modelos = try #require(objeto["modelos_disponibles"] as? [[String: Any]])
        for indice in modelos.indices { modelos[indice]["disponible"] = false }
        objeto["modelos_disponibles"] = modelos
        let sinModelo = try JSONDecoder().decode(RespuestaEstadoArtefactos.self, from: Fixture.datos(objeto))
        #expect(PresentacionIndiceSemantico.conQueBusca(sinModelo) == "Para buscar así hace falta EmbeddingGemma 2, que ahora no está listo. Míralo en Motores.")
    }

    @Test("Actualizar ahora es la acción explícita: escribe el índice y sigue su estado")
    func reindexar() async throws {
        let registro = RegistroEjecucion()
        let indice = EstadoIndiceSemantico(cliente: clienteCompleto(registro: registro))
        indice.intentosSondeo = 2
        indice.intervaloSondeo = .milliseconds(1)
        await indice.reindexar()
        #expect(indice.mensajeEsError == false)
        #expect(indice.mensaje?.contains("al día") == true)
        let ordenes = registro.snapshot()
        #expect(ordenes.first == .artefactosIndexar)
        #expect(ordenes.contains(.artefactosEstado))
        #expect(indice.reindexando == false)
    }

    @Test("Un fallo del ejecutor deja un mensaje accionable, sin colgarse")
    func reindexarFallo() async throws {
        let indice = EstadoIndiceSemantico(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        indice.intentosSondeo = 1
        indice.intervaloSondeo = .milliseconds(1)
        await indice.reindexar()
        #expect(indice.mensajeEsError == true)
        #expect(indice.mensaje?.contains("búsqueda") == true)
        #expect(indice.reindexando == false)
    }

    @Test("Escribir una consulta no toca el índice; solo la acción explícita")
    func consultaNoIndexa() async throws {
        let registro = RegistroEjecucion()
        let cliente = clienteCompleto(registro: registro)
        let almacen = AlmacenApp(cliente: cliente)
        let indice = EstadoIndiceSemantico(cliente: cliente)
        await almacen.buscarSemantico(consulta: "retrato de mi abuela")
        #expect(registro.snapshot() == [.buscarSemantico])
        await indice.reindexar()
        #expect(registro.snapshot().contains(.artefactosIndexar))
    }

    // MARK: - Desglose del Estudio

    @Test("El rango del desglose es el mismo que lee el resto de Uso")
    func rango() throws {
        let rango = DesgloseEstudioDatos.rango(dias: 7, ahora: ahoraFijo, calendario: calendarioUTC)
        #expect(rango.desde == "2025-12-31")
        #expect(rango.hasta == "2026-01-06")
        let dia = DesgloseEstudioDatos.rango(dias: 1, ahora: ahoraFijo, calendario: calendarioUTC)
        #expect(dia.desde == "2026-01-06")
        #expect(dia.hasta == "2026-01-06")
    }

    @Test("El desglose agrupa por las ocho modalidades, con Audio y Texto, y suma solo lo informado")
    func agrupacion() async throws {
        let carga = DesgloseEstudioCarga(cliente: clienteEstudio())
        await carga.cargar(dias: 7, ahora: ahoraFijo, calendario: calendarioUTC)
        #expect(carga.fase == .listo)
        #expect(carga.elementos.count == 7)

        let filas = DesgloseEstudioDatos.filas(carga.elementos)
        #expect(filas.map(\.titulo) == [
            "Imagen", "Vídeo", "Voz", "Música", "Efectos de sonido", "Ambientes", "Texto", "3D", "Otros",
        ])
        let imagen = try #require(filas.first { $0.modalidad == .imagen })
        #expect(imagen.recuento == 2)
        #expect(imagen.modelos == ["flux-1-schnell", "sdxl-base"])
        #expect(imagen.bytes == 5_242_880)
        #expect(imagen.textoDuración == "Sin dato")
        let video = try #require(filas.first { $0.modalidad == .video })
        #expect(video.recuento == 1)
        #expect(video.duracionS == 5.0)
        #expect(video.textoTamaño == FormatoNumeros.bytes(52_428_800))
        let tresD = try #require(filas.first { $0.modalidad == .tresD })
        #expect(tresD.textoDuración == "Sin dato")
        // «Otros» solo aparece porque el servicio publica ese tipo; sin dato no se rellena.
        let otros = try #require(filas.first { $0.modalidad == nil })
        #expect(otros.recuento == 1)
        #expect(otros.textoModelos == "Sin dato")
        #expect(otros.textoTamaño == "Sin dato")
        // Ningún elemento trae texto: el desglose no ve prompts ni respuestas.
        #expect(carga.elementos.allSatisfy { $0.textos == nil })
    }

    @Test("Los filtros de modelo, motor y modalidad acotan el desglose en la vista")
    func filtros() throws {
        let elementos = try Fixture.decodificar(RespuestaListarGeneraciones.self,
                                                "generaciones_listar_estudio").elementos
        let porModelo = DesgloseEstudioDatos.filas(elementos, modelo: "flux-1-schnell")
        #expect(porModelo.first { $0.modalidad == .imagen }?.recuento == 1)
        #expect(porModelo.first { $0.modalidad == .video }?.recuento == 0)
        let porMotor = DesgloseEstudioDatos.filas(elementos, motor: "comfyui")
        // sdxl-base se generó en lmstudio: el filtro de motor lo deja fuera.
        #expect(porMotor.first { $0.modalidad == .imagen }?.recuento == 1)
        // f5-tts usa el motor llama: la voz tampoco entra.
        #expect(porMotor.first { $0.modalidad == .voz }?.recuento == 0)
        let porModalidad = DesgloseEstudioDatos.filas(elementos, modalidad: .musica)
        #expect(porModalidad.first { $0.modalidad == .musica }?.recuento == 1)
        #expect(porModalidad.first { $0.modalidad == .imagen }?.recuento == 0)
    }

    @Test("Sin actividad del Estudio en el rango el estado es vacío y honesto")
    func vacio() async throws {
        let carga = DesgloseEstudioCarga(cliente: clienteEstudio(fixture: "generaciones_listar_vacio"))
        await carga.cargar(dias: 7, ahora: ahoraFijo, calendario: calendarioUTC)
        #expect(carga.fase == .vacio)
        #expect(carga.elementos.isEmpty)
        #expect(DesgloseEstudioDatos.motivoVacio.contains("Estudio"))
    }

    @Test("El desglose pide siempre textos: false y el rango del selector")
    func privacidad() async throws {
        let grabado = EjecutorGrabado { orden in
            guard case .generacionesListar = orden else { return .failure(.contratoInvalido) }
            return respuestaFixture(orden, "generaciones_listar_estudio")
        }
        let carga = DesgloseEstudioCarga(cliente: BackendCliente(ejecutor: grabado))
        await carga.cargar(dias: 7, ahora: ahoraFijo, calendario: calendarioUTC)
        let llamadas = grabado.llamadas()
        #expect(!llamadas.isEmpty)
        for llamada in llamadas {
            let stdin = try #require(llamada.stdin)
            let objeto = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
            #expect(objeto["textos"] as? Bool == false)
            #expect(objeto["ambito"] as? String == "galeria")
            #expect(objeto["desde"] as? String == "2025-12-31")
            #expect(objeto["hasta"] as? String == "2026-01-06")
        }
    }

    @Test("El tope de páginas corta el bucle y declara el truncado")
    func truncado() async throws {
        let datos = try Fixture.datos(["version_contrato": 1, "ambito": "galeria",
                                       "elementos": [], "total": 0, "siguiente_cursor": "sig"])
        let grabado = EjecutorGrabado { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        }
        let carga = DesgloseEstudioCarga(cliente: BackendCliente(ejecutor: grabado))
        await carga.cargar(dias: 7, ahora: ahoraFijo, calendario: calendarioUTC)
        #expect(carga.truncado == true)
        #expect(grabado.llamadas().count == DesgloseEstudioCarga.maximoPaginas + 1)
    }
}