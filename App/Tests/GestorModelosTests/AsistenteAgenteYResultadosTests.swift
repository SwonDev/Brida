//
//  AsistenteAgenteYResultadosTests — agente omp aislado y lectura de resultados de herramienta.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Una tras otra: dos miran qué carpetas deja la sesión en el mismo sitio.
@Suite("Asistente · agente omp aislado", .serialized, .estadoDePruebaPropio)
struct AsistenteAgenteOmpTests {

    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("agente-\(UUID().uuidString)")
    }

    private let servidor = ServidorMCPBrida(python: "/usr/bin/python3", carpetaPaquete: "/paquete",
                                            entorno: ["HOME": "/Users/u"])

    private func preparar(_ modelos: [ModeloSesionOmp], _ ajustes: AjustesSesionOmp = AjustesSesionOmp()) throws -> (URL, URL?) {
        let carpeta = carpetaTemporal()
        let instrucciones = try AgenteOmpAislado.preparar(en: carpeta, servidor: servidor, urlModelo: "http://127.0.0.1:8737/v1",
                                                          modelos: modelos, ajustes: ajustes)
        return (carpeta, instrucciones)
    }

    private func objeto(_ carpeta: URL, _ nombre: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: carpeta.appendingPathComponent(nombre))) as? [String: Any])
    }

    private func proveedores(_ carpeta: URL) throws -> [String: [String: Any]] {
        try #require(try objeto(carpeta, "models.yml")["providers"] as? [String: [String: Any]])
    }

    private func modelos(_ proveedor: [String: Any]?) throws -> [[String: Any]] {
        try #require(proveedor?["models"] as? [[String: Any]])
    }

    @Test("mcp.json lleva solo el servidor de Brida, con su comando y su carpeta")
    func mcpSoloBrida() throws {
        let (carpeta, _) = try preparar([ModeloSesionOmp(id: "m1")])
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let servidores = try #require(try objeto(carpeta, "mcp.json")["mcpServers"] as? [String: Any])
        #expect(Set(servidores.keys) == ["brida"])
        let brida = try #require(servidores["brida"] as? [String: Any])
        #expect(brida["command"] as? String == "/usr/bin/python3")
        #expect(brida["args"] as? [String] == ["-B", "-m", "brida_mcp"])
        #expect(brida["cwd"] as? String == "/paquete")
        let entorno = try #require(brida["env"] as? [String: String])
        #expect(entorno == ["HOME": "/Users/u", "BRIDA_MARCAS_SESION": carpeta.appendingPathComponent("marcas").path])
        #expect(try objeto(carpeta, "config.yml") as NSDictionary == [
            "mcp": ["shared": false], "context": ["applyToolChangesImmediately": true]] as NSDictionary,
            "si no, colgaría del omp de la persona, y el modelo no recibiría las herramientas del área que abre")
    }

    /// La sesión aún no se ha lanzado: basta con pedirla.
    @Test("Lo que ha entrado en la conversación llega al servidor de herramientas, también con la sesión ya abierta")
    @MainActor
    func marcasDeLaSesion() async throws {
        let base = AlmacenBrida.base().appendingPathComponent("asistente/agente-omp")
        let antes = Set((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [])
        let sesion = SesionHerramientasChatVLM(.init(aptos: { [.omp] }, endpoint: { "http://127.0.0.1:9/v1" }, servidor: servidor,
                                                     programa: { .init(ruta: "/usr/bin/false", dirBun: nil) }))
        func pide(_ marcas: Set<MarcaSesionAsistente>, empezada: Bool = false) -> PeticionSesionHerramientas {
            .init(conversacion: Self.conversacion, modelo: "m", herramientas: nil, ajustes: .init(), marcas: marcas, empezada: empezada)
        }
        func marcas() throws -> [String] {
            let suya = try #require(try FileManager.default.contentsOfDirectory(atPath: base.path).first { !antes.contains($0) })
            return try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("\(suya)/marcas").path).sorted()
        }
        let primera = try await sesion.transporte(pide([])) as? TransporteSesionHarness
        #expect(try marcas() == [])
        let segunda = try await sesion.transporte(pide([.deFuera], empezada: true)) as? TransporteSesionHarness
        #expect(primera != nil && primera === segunda, "anotarlo no rehace la sesión")
        #expect(try marcas() == ["texto-de-fuera"])
        _ = try await sesion.transporte(pide([.vivaVoz], empezada: true))
        #expect(try marcas() == ["de-viva-voz", "texto-de-fuera"])
        _ = try await sesion.transporte(pide([], empezada: true))
        #expect(try marcas() == ["texto-de-fuera"], "se ha vuelto a escribir: solo esa se quita")
        await sesion.cerrar()
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: base.path)) == antes)
        _ = try await sesion.transporte(pide([], empezada: true))
        #expect(try marcas() == ["algo-privado"], "la conversación se le reenvía entera")
        await sesion.cerrar()
    }

    @Test("Mientras se habla contesta Sherry, con las mismas herramientas; al acabar vuelve el modelo de siempre")
    @MainActor
    func contestaSherry() async throws {
        let base = AlmacenBrida.base().appendingPathComponent("asistente/agente-omp")
        let sesion = SesionHerramientasChatVLM(.init(aptos: { [.omp] }, endpoint: { "http://127.0.0.1:9/v1" }, servidor: servidor,
                                                     programa: { .init(ruta: "/usr/bin/false", dirBun: nil) }))
        func carpetas() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []) }
        /// Si la sesión que se abre va a esa dirección, con ese modelo y con las herramientas de Brida. Otras pruebas abren las suyas a la vez.
        func abre(_ hablada: ModeloDeVoz?, url: String, modelo: String) async throws -> Bool {
            let antes = carpetas()
            _ = try await sesion.transporte(.init(conversacion: Self.conversacion, modelo: modelo, herramientas: nil, ajustes: .init(),
                                                  hablada: hablada))
            return carpetas().subtracting(antes).contains { nombre in
                let suya = base.appendingPathComponent(nombre)
                guard let proveedor = try? proveedores(suya)["brida"], let brida = try? objeto(suya, "mcp.json")["mcpServers"] as? [String: Any]
                else { return false }
                return proveedor["baseUrl"] as? String == url && brida.keys.contains("brida")
                    && (try? modelos(proveedor).compactMap { $0["id"] as? String }) == [modelo]
            }
        }
        let sherry = ModeloDeVoz(url: "http://127.0.0.1:7/clave/v1", id: "sherryomni", contexto: 131_072)
        #expect(try await abre(nil, url: "http://127.0.0.1:9/v1", modelo: "m"))
        #expect(try await abre(sherry, url: sherry.url, modelo: sherry.id))
        #expect(try await abre(nil, url: "http://127.0.0.1:9/v1", modelo: "m"))
        await sesion.cerrar()
    }

    private static let conversacion = UUID()

    @Test("models.yml solo conoce el servidor de Brida y todos los modelos que sirve, para cambiar de uno a otro sin reabrir")
    func modelosDeBrida() throws {
        let (carpeta, _) = try preparar([ModeloSesionOmp(id: "m1"), ModeloSesionOmp(id: "org/m2", vision: true)])
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let todos = try proveedores(carpeta)
        #expect(Set(todos.keys) == ["brida"])
        #expect(todos["brida"]?["baseUrl"] as? String == "http://127.0.0.1:8737/v1")
        #expect(todos["brida"]?["api"] as? String == "openai-completions")
        let suyos = try modelos(todos["brida"])
        #expect(suyos.map { $0["id"] as? String } == ["m1", "org/m2"])
        #expect(suyos.map { $0["input"] as? [String] } == [["text"], ["text", "image"]], "solo al que ve se le dan imágenes")
        #expect(suyos.first?["contextWindow"] as? Int == AgenteOmpAislado.contextoPorOmision)
    }

    /// Sin decirle cuánto pensar, un modelo razona lo que quiere aunque la persona haya elegido «Desactivado».
    @Test("A los modelos que lo entienden se les puede decir cuánto pensar, y de serie no se les dice nada")
    func nivelDeRazonamiento() throws {
        let (carpeta, _) = try preparar([ModeloSesionOmp(id: "piensa", razona: true), ModeloSesionOmp(id: "no")])
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let todos = try proveedores(carpeta)
        #expect(try modelos(todos[AgenteOmpAislado.proveedor]).allSatisfy { $0["reasoning"] as? Bool == false })
        let conNivel = try modelos(todos[AgenteOmpAislado.proveedorConNivel])
        #expect(conNivel.map { $0["id"] as? String } == ["piensa"])
        let compat = try #require(conNivel.first?["compat"] as? [String: Any])
        #expect(compat["reasoningDisableMode"] as? String == "none-effort" && compat["supportsReasoningEffort"] as? Bool == true)
        #expect(compat["supportsDeveloperRole"] as? Bool == false, "ningún motor local entiende el papel «developer»")
    }

    @Test("Lo que la persona pone en la conversación va en un archivo solo suyo, y la temperatura solo si la ha cambiado")
    func ajustesDeLaConversacion() throws {
        let ajustes = AjustesSesionOmp(instrucciones: "Contesta en verso.", maxTokens: 2_000,
                                       muestreo: MuestreoSesionOmp(temperatura: 0.2, topP: 0.9))
        let (carpeta, instrucciones) = try preparar([ModeloSesionOmp(id: "m1", contexto: 65_536)], ajustes)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = try #require(instrucciones)
        #expect(try String(contentsOf: archivo, encoding: .utf8) == "Contesta en verso.")
        #expect(try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int == 0o600)
        let modelo = try #require(try modelos(proveedores(carpeta)["brida"]).first)
        #expect(modelo["maxTokens"] as? Int == 2_000)
        #expect((modelo["compat"] as? [String: Any])?["extraBody"] as? [String: Double] == ["temperature": 0.2, "top_p": 0.9])

        let (otra, sinNada) = try preparar([ModeloSesionOmp(id: "m1")])
        defer { try? FileManager.default.removeItem(at: otra) }
        #expect(sinNada == nil)
        #expect(try (modelos(proveedores(otra)["brida"]).first?["compat"] as? [String: Any])?["extraBody"] == nil)
    }

    @Test("La app lee del catálogo la ventana de cada modelo, si ve y si se le puede decir cuánto pensar")
    func fichaDelCatalogo() throws {
        let casa = carpetaTemporal()
        let carpeta = casa.appendingPathComponent(".minimax")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: casa) }
        try Data(#"{"m1":{"contexto":262144,"ventana_harness":131072,"vision":true,"razonamiento_plantilla":{"clave":"reasoning_effort"}}}"#.utf8)
            .write(to: carpeta.appendingPathComponent("modelos-locales.json"))
        #expect(AlmacenChatVLM.fichaOmp("otro", casa: casa.path) == ModeloSesionOmp(id: "otro"))
        #expect(AlmacenChatVLM.fichaOmp("m1", casa: casa.path)
                == ModeloSesionOmp(id: "m1", contexto: 131_072, vision: true, razona: true))
    }

    @Test("la app instalada usa el servidor común de Brida y la copia de pruebas nunca")
    func servidorDeLaApp() {
        #expect(AlmacenChatVLM.endpointOmp(bundle: "dev.swon.brida", argumentos: [])
                == ServidorGestor.vigente().url.absoluteString)
        #expect(CatalogoHarnessChat.esLoopback(ServidorGestor.vigente().url.absoluteString))
        #expect(AlmacenChatVLM.endpointOmp(bundle: "dev.swon.brida.pruebas.3", argumentos: []) == nil)
    }

    @Test("la carpeta del agente es privada (0700) y los ficheros 0600")
    func permisos() throws {
        let (dir, _) = try preparar([ModeloSesionOmp(id: "m1")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let atributosDir = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((atributosDir[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let atributosMCP = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("mcp.json").path)
        #expect((atributosMCP[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Suite("Asistente · resultado de herramienta de Brida", .estadoDePruebaPropio)
struct AsistenteResultadoHerramientaTests {

    @Test("ejecutada no lleva confirmación")
    func ejecutada() {
        let r = ResultadoHerramientaAsistente.interpretar(#"{"estado":"ejecutada","datos":{"x":1}}"#)
        #expect(r.estado == .ejecutada)
        #expect(r.confirmacion == nil)
    }

    @Test("La tarjeta dice siempre sobre qué actúa, sin repetirlo si el efecto ya lo dice", arguments: [
        ("modelo_borrar", "Modelo «gemma-5-9b»", "Borra 3 archivos y libera 5,4 GB.", true),
        ("internet_buscar", "«mis recetas»", "Envía ese texto, y nada más, a Exa.", true),
        ("actualizacion_automatica_cambiar", "Actualización automática: motores", "Desde ahora Brida podrá instalar sola.", true),
        ("entrenamiento_lora_lanzar", "Receta «retrato» con la carpeta «fotos»", "Entrena con la receta «retrato» y las imágenes de «fotos».", false),
        ("entrenamiento_lora_lanzar", "Receta «retrato» con la carpeta «fotos»", "Entrena con la receta «retrato».", true),
    ])
    func tarjetaConSuObjetivo(herramienta: String, objetivo: String, efecto: String, seDice: Bool) {
        var confirmacion = ConfirmacionPendienteAsistente(id: "c1", impacto: efecto, nivel: "accion", objetivo: objetivo, herramienta: herramienta)
        #expect(PresentacionAsistente.loQueHace(confirmacion) == (seDice ? "\(objetivo)\n\(efecto)" : efecto))
        confirmacion = ConfirmacionPendienteAsistente(id: "c1", impacto: efecto, nivel: "accion", objetivo: nil, herramienta: herramienta)
        #expect(PresentacionAsistente.loQueHace(confirmacion) == efecto)
    }

    @Test("pendiente_confirmacion trae id, impacto, nivel y objetivo")
    func pendiente() {
        let texto = #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"c1","impacto":"Recarga el modelo","nivel":"accion","objetivo":"m1"}}"#
        let r = ResultadoHerramientaAsistente.interpretar(texto)
        #expect(r.estado == .pendienteConfirmacion)
        #expect(r.confirmacion == ConfirmacionPendienteAsistente(id: "c1", impacto: "Recarga el modelo", nivel: "accion", objetivo: "m1"))
    }

    @Test("la confirmación trae la herramienta, la huella y la caducidad que se van a firmar")
    func pendienteConHerramientaYHuella() {
        let huella = String(repeating: "b", count: 64)
        let texto = #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"c1","impacto":"Aplica el filtro «GGUF»","nivel":"accion","herramienta":"ui_filtrar","huella":"\#(huella)","expira_ms":1800000000000}}"#
        let r = ResultadoHerramientaAsistente.interpretar(texto)
        #expect(r.confirmacion?.herramienta == "ui_filtrar")
        #expect(r.confirmacion?.huella == huella)
        #expect(r.confirmacion?.expiraMs == 1_800_000_000_000)
        // Sin ellas, la tarjeta no podría ligar la aprobación a la acción y no se firmaría.
        let sinHuella = ResultadoHerramientaAsistente.interpretar(
            #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"c1","impacto":"x","nivel":"accion","herramienta":"ui_filtrar"}}"#)
        #expect(sinHuella.confirmacion?.huella == nil)
    }

    @Test("denegada conserva el motivo y no se trata como error de red")
    func denegada() {
        let r = ResultadoHerramientaAsistente.interpretar(#"{"estado":"denegada","motivo":"Inkling está en uso"}"#)
        #expect(r.estado == .denegada)
        #expect(r.motivo == "Inkling está en uso")
    }

    @Test("un texto que no es el JSON del servidor no inventa estado")
    func textoLibre() {
        let r = ResultadoHerramientaAsistente.interpretar("3 modelos cargados")
        #expect(r.estado == nil)
        #expect(r.confirmacion == nil)
    }

    @Test("una traza guarda el resultado interpretado")
    func traza() {
        var traza = TrazaHerramientaChat(nombre: "estado", argumentos: "{}")
        #expect(traza.resultado == nil)
        traza.registrarResultado(#"{"estado":"ejecutada"}"#)
        #expect(traza.resultado?.estado == .ejecutada)
        #expect(traza.textoResultado == #"{"estado":"ejecutada"}"#)
    }

    @Test("la respuesta final dice que la acción denegada no se aplicó")
    func denegacionAclaraQueNoSeAplico() {
        var traza = TrazaHerramientaChat(nombre: "ui_comando", argumentos: #"{"comando":"ver.buscar"}"#)
        traza.registrarResultado(#"{"estado":"denegada","motivo":"política de Brida"}"#)

        let respuesta = PresentacionAsistente.respuestaFinal(
            textoModelo: "Brida ha aplicado la acción solicitada.", herramientas: [traza])

        #expect(respuesta.contains("denegó"))
        #expect(respuesta.contains("no se aplicó"))
        #expect(!respuesta.contains("ha aplicado"))
    }

    @Test("el lector de pantalla anuncia el motivo de un límite")
    func limiteSeIncluyeEnEtiquetaAccesible() {
        var traza = TrazaHerramientaChat(nombre: "ui_comando", argumentos: #"{"comando":"ver.buscar"}"#)
        traza.registrarResultado(#"{"estado":"error","motivo":"Límite de seguridad: Brida admite hasta 30 acciones por minuto."}"#)

        #expect(ResumenPasosAsistente.pasos([traza], acabada: true).map(PresentacionAsistente.etiqueta).first?
            .contains("30 acciones por minuto") == true)
    }

}
