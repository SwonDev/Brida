//
//  SeleccionModeloHarnessTests — preselección de chat, programas instalados y cableado del endpoint diferido.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Programas · preselección de chat, situación y cableado del endpoint", .estadoDePruebaPropio)
struct SeleccionModeloHarnessTests {

    private func modelo(_ id: String, activo: Bool, trabajando: Bool = false, contexto: Int? = nil,
                        motor: String? = "llama.cpp") -> ModeloSnapshot {
        ModeloSnapshot(
            idBackend: id, nombre: id, motor: motor, servidorPropio: true,
            activo: activo, trabajando: trabajando, ramGib: nil, usuarios: [],
            contexto: contexto, vision: false, opcionesContexto: contexto.map { [$0] } ?? [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil
        )
    }

    // MARK: Selector de modelo

    @Test("el selector muestra el nombre visible de cada modelo, con el id como valor")
    func selectorConNombreVisible() {
        let filas = [
            modelo("ternary-bonsai-2.5-27b", activo: true),
            modelo("inkling-2-mini", activo: true),
        ]
        let opciones = SeleccionModeloHarness.opciones(filas)
        #expect(opciones.map(\.id) == ["ternary-bonsai-2.5-27b", "inkling-2-mini"])
        #expect(opciones.map(\.etiqueta) == ["Ternary Bonsai 2.5 27B", "Inkling 2 Mini"])
    }

    @Test("dos modelos con el mismo nombre visible se separan por su insignia de precisión")
    func selectorSeparaDuplicados() {
        let filas = [
            modelo("qwen2.5-0.5b-instruct-4bit", activo: true),
            modelo("qwen2.5-0.5b-instruct", activo: true),
        ]
        #expect(SeleccionModeloHarness.opciones(filas).map(\.etiqueta)
            == ["Qwen2.5 0.5B Instruct · 4 bits", "Qwen2.5 0.5B Instruct"])
    }

    // MARK: Preselección

    @Test("con EmbeddingGemma y un chat activos, preselecciona el chat")
    func noPreseleccionaEmbeddings() {
        let filas: [(modelo: ModeloSnapshot, modalidades: [String])] = [
            (modelo: modelo("embeddinggemma-2", activo: true), modalidades: ["embeddings"]),
            (modelo: modelo("qwen-chat", activo: true, contexto: 32_768), modalidades: ["texto"]),
        ]
        #expect(SeleccionModeloHarness.inicial(entre: filas) == "qwen-chat")
    }

    @Test("solo embeddings activos: no hay preselección")
    func soloEmbeddingsSinPreseleccion() {
        let filas: [(modelo: ModeloSnapshot, modalidades: [String])] = [
            (modelo: modelo("embeddinggemma-2", activo: true), modalidades: ["embeddings"]),
        ]
        #expect(SeleccionModeloHarness.inicial(entre: filas) == nil)
    }

    @Test("un chat apagado también se ofrece y se preselecciona si no hay ninguno cargado")
    func chatApagado() {
        let apagado = (modelo: modelo("qwen-chat", activo: false, contexto: 32_768), modalidades: ["texto"])
        let embeddings = (modelo: modelo("embeddinggemma-2", activo: true), modalidades: ["embeddings"])
        let ocupado = (modelo: modelo("ocupado", activo: true, trabajando: true, contexto: 8_192), modalidades: ["texto"])
        #expect(SeleccionModeloHarness.chats(entre: [embeddings, apagado]).map(\.idBackend) == ["qwen-chat"])
        #expect(SeleccionModeloHarness.inicial(entre: [embeddings, apagado]) == "qwen-chat")
        #expect(SeleccionModeloHarness.inicial(entre: [apagado, ocupado]) == "ocupado")
    }

    @Test("sin instancia que lo sirva, un chat se conecta por el servidor de Brida")
    func endpointDelServidor() {
        let apagado = modelo("qwen-chat", activo: false, contexto: 32_768)
        #expect(SeleccionModeloHarness.endpoint(de: apagado, instancias: [])
            == ServidorGestor.vigente().url.absoluteString)
        #expect(SeleccionModeloHarness.endpoint(de: nil, instancias: []).isEmpty)
    }

    // MARK: Programas instalados

    private func modeloPerfil(_ id: String) -> ModeloPerfilHarness {
        ModeloPerfilHarness(idBackend: id, nombre: id, contexto: 8_192, vision: false)
    }

    private func programa(_ id: String, conectado: String? = nil, impedimento: String? = nil, propio: String? = nil,
                          falta: Bool = false) -> EstadoConexionPersona {
        EstadoConexionPersona(harness: id, nombre: id, instalado: true, conectado: conectado != nil,
                              modelo: conectado.map(modeloPerfil), elegidoPorBrida: true, impedimento: impedimento,
                              inicio: conectado == nil ? nil : ConstructorPerfilHarness.inicios[id],
                              modeloPropio: propio.map(modeloPerfil), faltaModelo: falta)
    }

    @Test("Cada programa sale en un solo sitio, y el número de «Más programas» es el de su lista")
    func reparto() {
        let quitado = EstadoConexionPersona(harness: "codex", nombre: "Codex", instalado: false, conectado: true, modelo: nil,
                                            elegidoPorBrida: true, impedimento: nil)
        let ausente = EstadoConexionPersona(harness: "goose", nombre: "Goose", instalado: false, conectado: false, modelo: nil,
                                            elegidoPorBrida: false, impedimento: nil)
        let reparto = RepartoProgramas([quitado, programa("claude-code"), ausente])
        #expect(reparto.arriba.map(\.harness) == ["codex", "claude-code"], "el que ya no está también se desconecta desde aquí")
        #expect(reparto.otros == ["goose"])
    }

    @Test("OMP es siempre el primero, esté o no instalado")
    func ompElPrimero() {
        let falta = EstadoConexionPersona(harness: "omp", nombre: "OMP", instalado: false, conectado: false, modelo: nil,
                                          elegidoPorBrida: false, impedimento: "No está instalado")
        let reparto = RepartoProgramas([programa("codex", conectado: "a"), falta])
        #expect(reparto.arriba.map(\.harness) == ["omp", "codex"])
        #expect(reparto.otros.isEmpty)
    }

    @Test("Cada programa instalado dice en qué punto está, y solo tiene botón lo que se puede hacer")
    func situaciones() {
        #expect(SituacionPrograma(programa("codex"), modeloElegido: "a") == .porConectar(propio: nil))
        #expect(SituacionPrograma(programa("omp", impedimento: "Ya los tiene"), modeloElegido: "a") == .sinBoton("Ya los tiene"))
        #expect(SituacionPrograma(programa("codex", conectado: "qwen-chat"), modeloElegido: "qwen-chat")
            == .aparte(modelo: "Qwen Chat", propio: nil, otroModelo: false, seAbre: true))
        #expect(SituacionPrograma(programa("codex", conectado: "qwen-chat"), modeloElegido: "otro")
            == .aparte(modelo: "Qwen Chat", propio: nil, otroModelo: true, seAbre: true), "se puede pasar al que está elegido arriba")
        #expect(SituacionPrograma(programa("codex", conectado: "qwen-chat"), modeloElegido: nil)
            == .aparte(modelo: "Qwen Chat", propio: nil, otroModelo: false, seAbre: true))
        #expect(SituacionPrograma(programa("openclaw", conectado: "qwen-chat"), modeloElegido: nil)
            == .aparte(modelo: "Qwen Chat", propio: nil, otroModelo: false, seAbre: false), "su orden lleva ya un encargo escrito")
        #expect(SituacionPrograma(programa("gentle-ai", conectado: "qwen-chat"), modeloElegido: nil)
            == .enSuLista(modelo: "Qwen Chat", otroModelo: false))
        #expect(SituacionPrograma(programa("codex", conectado: "qwen-chat", falta: true), modeloElegido: nil) == .sinSuModelo)
        let cambiado = EstadoConexionPersona(harness: "hermes", nombre: "Hermes", instalado: true, conectado: true, modelo: nil,
                                             elegidoPorBrida: true, impedimento: nil, perfilCambiado: true)
        #expect(SituacionPrograma(cambiado, modeloElegido: "a") == .perfilCambiado)
    }

    @Test("Un perfil aparte no se cuenta como si el programa hubiera cambiado, y lo que ya usa por su cuenta se dice")
    func textosDePrograma() {
        let codex = SituacionPrograma(programa("codex", conectado: "muse-glimmer-1.5-30b"), modeloElegido: nil)
        #expect(codex.texto("Codex") == "Listo para abrir con Muse Glimmer 1.5 30B. Tu Codex de siempre sigue igual.")
        let hermes = SituacionPrograma(programa("hermes", conectado: "muse-glimmer-1.5-30b", propio: "qwen4-35b-a3b"), modeloElegido: nil)
        #expect(hermes.texto("Hermes Agent")
            == "Listo para abrir con Muse Glimmer 1.5 30B. Tu Hermes Agent de siempre sigue igual.", "la misma frase que los demás")
        #expect(SituacionPrograma(programa("hermes", propio: "qwen4-35b-a3b"), modeloElegido: nil).texto("Hermes Agent")
            == "Hermes Agent ya usa Qwen4 35B-A3B por su cuenta.")
        #expect(SituacionPrograma(programa("gentle-ai", conectado: "muse-glimmer-1.5-30b"), modeloElegido: nil).texto("Gentle AI")
            == "Muse Glimmer 1.5 30B está en su lista de modelos: se elige dentro de Gentle AI.")
    }

    @Test("El botón es siempre «Desconectar»; «Detalles» dice qué borra en cada programa y qué usa el de siempre")
    func detalleDeDesconectar() throws {
        func detalle(_ estado: EstadoConexionPersona) -> String? { SituacionPrograma(estado, modeloElegido: nil).detalle(estado) }
        let aparte = "«Desconectar» borra la carpeta aparte que le preparó Brida, con las conversaciones que tuviste en ella. "
        #expect(detalle(programa("codex", conectado: "a")) == aparte + "Tu codex de siempre no cambia.")
        #expect(detalle(programa("hermes", conectado: "a", propio: "qwen4-35b-a3b"))
            == aparte + "Tu hermes de siempre usa Qwen4 35B-A3B y no cambia.")
        #expect(detalle(programa("gentle-ai", conectado: "a"))
            == "«Desconectar» quita de los ajustes de gentle-ai lo que añadió Brida y deja lo demás como estaba.")
        // Sin su modelo también se puede desconectar, así que también se explica.
        #expect(detalle(programa("codex", conectado: "a", falta: true)) == aparte + "Tu codex de siempre no cambia.")
        #expect(detalle(programa("codex")) == nil, "sin conectar no hay nada que quitar")
    }

    @Test("entre chats servidos, uno libre antes que uno ocupado")
    func libreAntesQueOcupado() {
        let filas: [(modelo: ModeloSnapshot, modalidades: [String])] = [
            (modelo: modelo("ocupado", activo: true, trabajando: true, contexto: 8_192), modalidades: ["texto"]),
            (modelo: modelo("libre", activo: true, contexto: 8_192), modalidades: ["texto"]),
        ]
        #expect(SeleccionModeloHarness.inicial(entre: filas) == "libre")
    }

    @Test("sin modalidad declarada, solo cuenta como chat el modelo con ventana de contexto")
    func sinModalidadDeclaradaPorContexto() {
        #expect(SeleccionModeloHarness.esChat(modelo("lenguaje", activo: true, contexto: 4_096), []))
        #expect(!SeleccionModeloHarness.esChat(modelo("sin-datos", activo: true), []))
    }

    @Test("una modalidad declarada de imagen o embeddings nunca es chat")
    func modalidadDeclaradaNoChat() {
        let sinContexto = modelo("imagen", activo: true)
        #expect(!SeleccionModeloHarness.esChat(sinContexto, ["imagen"]))
        #expect(!SeleccionModeloHarness.esChat(sinContexto, ["embeddings"]))
        #expect(SeleccionModeloHarness.esChat(sinContexto, ["multimodal"]))
    }

    @Test("la regla de chat de Harnesses es la de AlmacenApp.esConversacion, no una copia")
    func reutilizaLaReglaDelAsistente() {
        let mismoCaso = modelo("qwen-chat", activo: true, contexto: 8_192)
        #expect(SeleccionModeloHarness.esChat(mismoCaso, ["texto"])
            == AlmacenApp.esConversacion(id: "qwen-chat", motor: "llama.cpp", modalidades: ["texto"]))
        #expect(!SeleccionModeloHarness.esChat(modelo("sin-motor", activo: true, contexto: 8_192, motor: nil), ["texto"]))
    }

    // MARK: Cableado del endpoint diferido

    @Test("escribir en el campo activa el aviso")
    func escribirActivaElAviso() {
        var estado = EstadoEndpointHarness()
        estado.escribir("http://127.0.0.1:8080")
        #expect(estado.debeAvisar(endpointValido: false))
    }

    @Test("un rellenado automático con endpoint inválido no activa el aviso")
    func rellenadoAutomaticoNoAvisa() {
        var estado = EstadoEndpointHarness()
        estado.rellenar("")
        estado.rellenar("https://ejemplo.com")
        #expect(!estado.debeAvisar(endpointValido: false))
    }

    @Test("pulsar «Probar» activa el aviso y no envía con endpoint inválido")
    func pulsarProbarAvisaSinEnviar() {
        var estado = EstadoEndpointHarness()
        let envia = estado.pulsarProbar(endpointValido: false)
        #expect(!envia)
        #expect(estado.debeAvisar(endpointValido: false))
    }

    @Test("pulsar «Probar» con endpoint válido sí envía")
    func pulsarProbarEnviaConEndpointValido() {
        var estado = EstadoEndpointHarness()
        let envia = estado.pulsarProbar(endpointValido: true)
        #expect(envia)
    }

    @Test("al cambiar de modelo el aviso vuelve a reposo aunque antes se hubiera escrito")
    func cambiarModeloReinicia() {
        var estado = EstadoEndpointHarness()
        estado.escribir("http://localhost:9")
        estado.cambiarModelo(endpointNuevo: "")
        #expect(!estado.debeAvisar(endpointValido: false))
        #expect(estado.endpoint == "")
    }

    @Test("escribir el mismo valor que ya hay no cuenta como interacción")
    func mismoValorNoEsInteraccion() {
        var estado = EstadoEndpointHarness(endpoint: "http://127.0.0.1:1/v1")
        estado.escribir("http://127.0.0.1:1/v1")
        #expect(!estado.debeAvisar(endpointValido: false))
    }
}
