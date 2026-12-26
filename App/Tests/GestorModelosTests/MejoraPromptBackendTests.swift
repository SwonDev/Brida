//
//  MejoraPromptBackendTests.swift — costura: sobre de error con código ≠ 0 y plan de `planificar`
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Ejecutor falso: devuelve la salida fijada y guarda el stdin que recibe.
private final class EjecutorMejoraFalso: EjecutorBackend, @unchecked Sendable {
    let codigo: Int32
    let datos: Data
    let progreso: ProgresoBackend?
    private(set) var stdinRecibido: Data?

    init(codigo: Int32, datos: String, progreso: ProgresoBackend? = nil) {
        self.codigo = codigo
        self.datos = Data(datos.utf8)
        self.progreso = progreso
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        stdinRecibido = jsonStdin
        return RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos, errorEstandar: Data())
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        if let progreso { alProgreso?(progreso) }
        return try await ejecutar(orden, jsonStdin: jsonStdin)
    }
}

@Suite("Costura mejora-prompt", .estadoDePruebaPropio)
struct MejoraPromptBackendTests {
    @Test("NLLanguageRecognizer clasifica prompts cortos, mezclas y nombres propios")
    func tablaPromptsDeIdioma() {
        // Tabla de aceptación del reconocedor de Apple: los casos mixtos admiten el idioma dominante.
        let casos: [(String, Set<String>)] = [
            ("barco pirata", ["es"]), ("castillo antiguo", ["es"]), ("nave espacial", ["es"]),
            ("flor marchita", ["es"]), ("ciudad futurista", ["es"]), ("gato rojo", ["es"]),
            ("paisaje nevado", ["es"]), ("luz cálida", ["es"]), ("bosque oscuro", ["es"]),
            ("mar tormentoso", ["es"]), ("retrato natural", ["es"]), ("cielo violeta", ["es"]),
            ("tren nocturno", ["es"]), ("montaña lejana", ["es"]), ("lluvia intensa", ["es"]),
            ("red fox", ["en"]), ("ancient castle", ["en"]), ("spaceship", ["en"]),
            ("stormy sea", ["en"]), ("soft warm light", ["en"]), ("white flowers", ["en"]),
            ("night city", ["en"]), ("old wooden boat", ["en"]), ("snowy landscape", ["en"]),
            ("dramatic clouds", ["en"]), ("barco pirata at sunset", ["es", "en"]),
            ("red fox en el bosque", ["es", "en"]), ("luz cálida, soft shadows", ["es", "en"]),
            ("Ana en Madrid", ["es"]), ("Marcos y Lucía", ["es"]), ("París al amanecer", ["es"]),
            ("Tokyo street at night", ["en"]), ("New York skyline", ["en"]),
            ("Mona Lisa con luz suave", ["es"]), ("Sherlock Holmes in London", ["en"]),
            ("Gaudí architecture, cielo azul", ["es", "en"])
        ]
        for (texto, permitidos) in casos {
            let resultado = DetectorIdiomaPrompt.detectar(texto)
            #expect(resultado.map { permitidos.contains($0.codigo) && $0.confianza >= DetectorIdiomaPrompt.umbral } == true,
                    "\(texto): \(String(describing: resultado))")
        }
    }

    @Test("un fallo tipado con código 1 se lee como sobre, no como error opaco")
    func ocupadoSeDecodificaConCodigoUno() async throws {
        let json = """
        {"version_contrato":1,"operacion":"mejorar","estado":"error","texto_original":"un tren",
         "texto_resultado":null,"protegidos_conservados":0,"modelo":null,"accion_sugerida":null,
         "plan_descarga":null,"motivo":null,"error":{"codigo":"ocupado","mensaje":"ya hay una mejora en curso"}}
        """
        let cliente = BackendCliente(ejecutor: EjecutorMejoraFalso(codigo: 1, datos: json))
        let respuesta = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .mejorar,
                                                                            modalidad: .video,
                                                                            texto: "un tren"))
        #expect(respuesta.estado == "error")
        #expect(respuesta.error?.codigo == "ocupado")
        #expect(respuesta.error?.mensaje == "ya hay una mejora en curso")
    }

    @Test("requiere_confirmacion trae el plan de `planificar` completo para pedir la confirmación")
    func planB2SeDecodifica() async throws {
        let json = """
        {"version_contrato":1,"operacion":"preparar_modelo","estado":"requiere_confirmacion",
         "plan_descarga":{"ident":"qwen3-1.7b-4bit","repo":"mlx-community/Qwen3-1.7B-4bit",
          "revision":"3b1b1768f8f8cf8351c712464f906e86c2b8269e","tam_gib":0.92,"licencia":"Apache-2.0",
          "destino":"DiscoTrabajo (caché de Hugging Face)","huella":"abc123"},"error":null}
        """
        let cliente = BackendCliente(ejecutor: EjecutorMejoraFalso(codigo: 0, datos: json))
        let respuesta = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .prepararModelo))
        #expect(respuesta.estado == "requiere_confirmacion")
        #expect(respuesta.planDescarga?.ident == "qwen3-1.7b-4bit")
        #expect(respuesta.planDescarga?.tamGib == 0.92)
        #expect(respuesta.planDescarga?.huella == "abc123")
    }

    @Test("una salida que no es JSON sigue siendo un error de datos")
    func salidaNoJSONLanza() async {
        let cliente = BackendCliente(ejecutor: EjecutorMejoraFalso(codigo: 1, datos: "no es json"))
        await #expect(throws: ErrorBackend.self) {
            _ = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .traducirIngles, texto: "hola"))
        }
    }

    @Test("la traducción vacía, idéntica o fuera del inglés se rechaza")
    func respuestaTraduccionSeValidaConReconocedor() async throws {
        for estado in ["ok", "en_cache"] {
            for salida in ["", "barco pirata", "the", "red"] {
                let salidaJSON = String(decoding: try JSONEncoder().encode(salida), as: UTF8.self)
                let json = """
                {"version_contrato":1,"operacion":"traducir_ingles","estado":\(estado),
                 "texto_original":"barco pirata","texto_resultado":\(salidaJSON),"error":null}
                """
                let cliente = BackendCliente(ejecutor: EjecutorMejoraFalso(codigo: 0, datos: json))
                await #expect(throws: ErrorBackend.self) {
                    _ = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .traducirIngles,
                                                                             texto: "barco pirata"))
                }
            }
        }
    }

    @Test("la entrada viaja como contrato v1 y omite los campos vacíos")
    func entradaSeCodifica() async throws {
        let ejecutor = EjecutorMejoraFalso(codigo: 0, datos: """
        {"version_contrato":1,"operacion":"traducir_ingles","estado":"sin_cambios","error":null}
        """)
        let cliente = BackendCliente(ejecutor: ejecutor)
        _ = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .traducirIngles, texto: "barco pirata"))
        let enviado = try #require(ejecutor.stdinRecibido)
        let texto = String(decoding: enviado, as: UTF8.self)
        #expect(texto.contains("\"version_contrato\":1"))
        #expect(texto.contains("\"operacion\":\"traducir_ingles\""))
        #expect(texto.contains("\"idioma\":\"es\""))
        #expect(!texto.contains("modalidad"))
        #expect(OrdenBackend.mejoraPrompt.argumentos == ["mejora-prompt", "--json-stdin"])
    }

    @Test("describir modelo comparte la orden protegida y decodifica el resultado")
    func descripcionModeloSeDecodifica() async throws {
        let ejecutor = EjecutorMejoraFalso(codigo: 0, datos: #"{"version_contrato":1,"estado":"ok","descripcion":{"resumen":"Modelo de texto","uso":"Completar código","puntos_fuertes":[],"limites":[],"arquitectura":"Llama","licencia":"Apache-2.0","memoria":"4 GB"}}"#)
        let cliente = BackendCliente(ejecutor: ejecutor)
        let resultado = try await cliente.describirModelo(id: "hf:grupo/atlas", nombre: "Atlas",
                                                          tarjeta: ["model_card_markdown": "Modelo de texto"])
        let stdin = try #require(ejecutor.stdinRecibido)
        let json = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(json["operacion"] as? String == "describir_modelo")
        #expect((json["tarjeta"] as? [String: String])?["model_card_markdown"] == "Modelo de texto")
        #expect(resultado.descripcion.licencia == "Apache-2.0")
        #expect(resultado.descripcion.resumen == "Modelo de texto")
    }

    @Test("las relaciones de la ficha se publican aunque el CLI de descripción falle")
    func relacionesSePublicanAntesDeGenerar() async throws {
        struct ErrorGeneracion: Error {}
        var relacionesPublicadas: RelacionesPublicadasDescripcion?

        await #expect(throws: ErrorGeneracion.self) {
            try await FlujoDescripcionModelo.generar(
                relaciones: RelacionesPublicadasDescripcion(bases: ["base/texto"], derivados: []),
                alPublicar: { relacionesPublicadas = $0 },
                generar: { () async throws -> String in
                    #expect(relacionesPublicadas?.bases == ["base/texto"])
                    throw ErrorGeneracion()
                }
            )
        }
        #expect(relacionesPublicadas?.bases == ["base/texto"])
    }

    @Test("un modelo con decenas de derivados enseña seis, los instalados primero, y cuenta el resto")
    func derivadosVisiblesPrimeroInstaladosYContado() throws {
        let filas = (0..<50).map { #"{"repo":"org/derivado-\#($0)","relacion":"quantized"}"# }
        let derivados = try JSONDecoder().decode([DerivadoHF].self, from: Data("[\(filas.joined(separator: ","))]".utf8))
        let relaciones = RelacionesPublicadasDescripcion(bases: [], derivados: derivados)

        let recorte = relaciones.derivadosVisibles { $0.repo == "org/derivado-30" }

        #expect(recorte.visibles.count == RelacionesPublicadasDescripcion.maximoDerivadosVisibles)
        #expect(recorte.visibles.first?.repo == "org/derivado-30")
        #expect(recorte.visibles.dropFirst().first?.repo == "org/derivado-0")
        #expect(recorte.ocultos == 44)
    }

    @Test("«Descargar…» dice en pantalla que abre la ficha y que la descarga empieza al confirmar")
    func ayudaDescargarExplicaElRecorrido() {
        #expect(DescripcionModeloVista.ayudaDescargar.contains("ficha"))
        #expect(DescripcionModeloVista.ayudaDescargar.contains("confirmar"))
        #expect(DescripcionModeloVista.etiquetaDescargar("org/derivado-1")
                == "Abrir la ficha de org/derivado-1 para descargarlo")
    }

    @Test("cada «Descargar…» de «Otras versiones» lleva ayuda emergente y voz con el nombre del modelo")
    func botonesDescargarConAyudaEmergente() throws {
        let fuente = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/DescripcionModeloVista.swift"), encoding: .utf8)

        #expect(fuente.components(separatedBy: "BotonDescargarRelacion(modelo:").count - 1 == 1)
        #expect(fuente.contains(".tooltipBrida(DescripcionModeloVista.ayudaDescargar)"))
        #expect(fuente.contains(".accessibilityLabel(DescripcionModeloVista.etiquetaDescargar(modelo))"))
    }

    @Test("la tarjeta de la ficha lleva la memoria con el formato local de la app (coma decimal)")
    func tarjetaUsaElFormatoLocalDeMemoria() {
        let fila = FilaModelo(
            resumen: ResumenModelo.construir(modelo: ModeloSnapshot(
                idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini", motor: "mtplx", servidorPropio: false,
                activo: false, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false,
                opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
                motores: [], motorElegido: nil, tokS: nil), medidas: nil, pruebas: []),
            medicion: nil, memoriaPrevistaGib: 21.9)
        let ficha = FichaOrigenDescripcion(modelCardMarkdown: "Modelo de texto", descripcionCivitai: nil,
                                           arquitectura: "Llama", uso: "text-generation", licencia: "apache-2.0",
                                           baseModels: ["org/base"])

        let tarjeta = DescripcionModeloVista.tarjeta(fila: fila, ficha: ficha)

        #expect(tarjeta["memoria"] == "21,9 GB")
        #expect(tarjeta["arquitectura"] == "Llama")
        #expect(tarjeta["base_models"] == "org/base")
        #expect(tarjeta["descripcion_civitai"] == nil)
    }

    @Test("el progreso tipado del runner llega al cliente de mejora")
    func progresoLlegaAlCliente() async throws {
        let evento = ProgresoBackend(fase: "descargando", bytes: 128, total: 512)
        let cliente = BackendCliente(ejecutor: EjecutorMejoraFalso(codigo: 0, datos: #"{"version_contrato":1,"operacion":"mejorar","estado":"ok","error":null}"#, progreso: evento))
        let eventos = CapturaProgresoMejora()
        _ = try await cliente.mejorarPrompt(EntradaMejoraPrompt(operacion: .mejorar, modalidad: .imagen,
                                                                 texto: "un gato")) { valor in
            eventos.agregar(valor)
        }
        #expect(eventos.valores == [evento])
    }
}

private final class CapturaProgresoMejora: @unchecked Sendable {
    nonisolated(unsafe) private let lock = NSLock()
    nonisolated(unsafe) private var eventos: [ProgresoBackend] = []
    nonisolated var valores: [ProgresoBackend] {
        lock.lock()
        defer { lock.unlock() }
        return eventos
    }
    nonisolated func agregar(_ evento: ProgresoBackend) {
        lock.lock()
        eventos.append(evento)
        lock.unlock()
    }
}
