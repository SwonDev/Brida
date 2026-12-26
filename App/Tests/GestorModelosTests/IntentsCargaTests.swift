//
//  IntentsCargaTests.swift — App Intents, Spotlight y atajos sin abrir Atajos
//
//  Recorre la guardia de memoria, la traducción del veredicto, las entidades
//  y sus atributos de Spotlight, los destinos brida:// y la fuente inyectable.
//  No lanza Brida, no consulta el backend y no abre Atajos.
//

import AppIntents
import CoreSpotlight
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("App Intents, Spotlight y atajos", .serialized, .estadoDePruebaPropio)
@MainActor
struct IntentsCargaTests {

    @MainActor
    final class FuenteDoble: FuenteIntentsBrida {
        var secciones: [SeccionIntentsBrida] = [
            SeccionIntentsBrida(id: "inventario", titulo: "Inventario", atajo: "⌘2"),
            SeccionIntentsBrida(id: "motores", titulo: "Motores", atajo: "⌘9"),
        ]
        var modelos: [ModeloIntentsBrida] = [
            ModeloIntentsBrida(id: "qwen3-8b", nombre: "Qwen3 8B", motor: "mlx-serve", estado: "Ocioso"),
            ModeloIntentsBrida(id: "inkling-2-mini", nombre: "Inkling 2 Mini", motor: nil, estado: "Activo"),
        ]
        var veredicto: VeredictoIntentsBrida = .noCabe(motivo: "necesita 24 GB y hay 16")
        var estadoDevuelto = EstadoIntentsBrida(
            resumen: "Brida está abierta con 2 modelos en el inventario.",
            modeloCargado: "Inkling 2 Mini",
            memoriaTexto: "en uso 55,9 GB de 128 GB",
            alertas: 1)
        var benchmarkDevuelto = ResultadoBenchmarkIntentsBrida(resumen: "Qwen3 8B: 89,4 tok/s.")
        var cargasEjecutadas = 0
        var abiertos: [DestinoIntentsBrida] = []

        func estado() -> EstadoIntentsBrida { estadoDevuelto }

        func estadoMemoria() async -> EstadoMemoriaIntentsBrida {
            EstadoMemoriaIntentsBrida(modelosCargados: ["Qwen3 8B"], memoriaEnUsoGib: 10,
                                      ramTotalGib: 128, libresGib: 118, alertas: 0)
        }

        func pausarDescargas() async -> ResultadoDescargasIntentsBrida {
            .sinApp(.pausar)
        }

        func reanudarDescargas() async -> ResultadoDescargasIntentsBrida {
            .sinApp(.reanudar)
        }

        func nuevoChat() async -> ResultadoChatIntentsBrida { .listo }

        func generar(prompt: String) async -> ResultadoGeneracionIntentsBrida {
            .iniciada(jobId: "job-1", modelo: "Flux")
        }

        func guardia(modeloID: String, contexto: Int?) async -> VeredictoIntentsBrida {
            veredicto
        }

        func benchmark(modeloID: String) async -> ResultadoBenchmarkIntentsBrida {
            benchmarkDevuelto
        }

        func abrir(_ destino: DestinoIntentsBrida) {
            abiertos.append(destino)
        }
    }

    private func conFuente(
        _ cuerpo: (FuenteDoble) async throws -> Void
    ) async rethrows {
        let fuente = FuenteDoble()
        EntornoIntentsBrida.usarFuente(fuente)
        defer { EntornoIntentsBrida.usarFuente(nil) }
        try await cuerpo(fuente)
    }

    // MARK: - Criterio de aceptación

    @Test("Un modelo que no cabe devuelve el motivo y no ejecuta ninguna carga")
    func noCabe() async {
        await conFuente { fuente in
            fuente.veredicto = .noCabe(motivo: "necesita 24 GB y hay 16 GB disponibles")
            let veredicto = await CargarModeloIntents.resolver(modeloID: "qwen3-8b")

            #expect(veredicto == .noCabe(motivo: "necesita 24 GB y hay 16 GB disponibles"))
            #expect(!veredicto.permiteCarga)
            #expect(veredicto.dialogo.contains("necesita 24 GB"))
            #expect(veredicto.dialogo.contains("no ha cargado nada"))
            #expect(fuente.cargasEjecutadas == 0)
            #expect(fuente.abiertos.isEmpty)
        }
    }

    @Test("Un modelo que cabe lo dice y tampoco carga por su cuenta")
    func cabe() async {
        await conFuente { fuente in
            fuente.veredicto = .cabe(detalle: "Contexto de 32768 tokens. Pedirá 2,5 GB.")
            let veredicto = await CargarModeloIntents.resolver(modeloID: "inkling-2-mini")

            #expect(veredicto.permiteCarga)
            #expect(veredicto.dialogo.contains("Contexto de 32768 tokens"))
            #expect(veredicto.dialogo.contains("Brida no ha cargado nada"))
            #expect(fuente.cargasEjecutadas == 0)
        }
    }

    // MARK: - Guardia pura

    @Test("La guardia traduce el veredicto del gestor con la fixture real")
    func guardiaReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaPreverMemoria.self, "prever-memoria")
        let veredicto = GuardiaIntentsBrida.veredicto(respuesta)
        #expect(veredicto.permiteCarga)
        guard case .cabe(let detalle) = veredicto else {
            Issue.record("se esperaba «cabe»")
            return
        }
        #expect(detalle.contains("Contexto de 32K"))
        #expect(detalle.contains("GB"))
    }

    @Test("La guardia devuelve el motivo cuando el contexto configurado no cabe")
    func guardiaNoCabe() throws {
        var objeto = try Fixture.objeto("prever-memoria")
        var evaluaciones = try #require(objeto["evaluaciones"] as? [[String: Any]])
        let indiceConfigurado = try #require(evaluaciones.firstIndex { $0["configurado"] as? Bool == true })
        evaluaciones[indiceConfigurado]["puede_cargar"] = false
        evaluaciones[indiceConfigurado]["cabe_ahora"] = false
        evaluaciones[indiceConfigurado]["motivo"] = "faltan 8 GB para el contexto configurado"
        objeto["evaluaciones"] = evaluaciones

        let respuesta = try JSONDecoder().decode(
            RespuestaPreverMemoria.self, from: Fixture.datos(objeto))
        let veredicto = GuardiaIntentsBrida.veredicto(respuesta)
        #expect(veredicto == .noCabe(motivo: "faltan 8 GB para el contexto configurado"))
        #expect(!veredicto.permiteCarga)
    }

    @Test("Un arranque bloqueado impide la carga aunque las evaluaciones quepan")
    func guardiaBloqueada() throws {
        var objeto = try Fixture.objeto("prever-memoria")
        objeto["arranque_bloqueado"] = ["bloqueado": true, "motivo": "hay un motor ocupado"]
        let respuesta = try JSONDecoder().decode(
            RespuestaPreverMemoria.self, from: Fixture.datos(objeto))
        let veredicto = GuardiaIntentsBrida.veredicto(respuesta)
        #expect(veredicto == .noCabe(motivo: "hay un motor ocupado"))
    }

    @Test("Sin evaluaciones no se inventa un veredicto")
    func guardiaSinDatos() throws {
        var objeto = try Fixture.objeto("prever-memoria")
        objeto["evaluaciones"] = []
        let respuesta = try JSONDecoder().decode(
            RespuestaPreverMemoria.self, from: Fixture.datos(objeto))
        guard case .sinVeredicto(let motivo) = GuardiaIntentsBrida.veredicto(respuesta) else {
            Issue.record("se esperaba «sinVeredicto»")
            return
        }
        #expect(motivo.contains("no devolvió evaluaciones"))
    }

    @Test("Una respuesta que no evaluó el contexto configurado no da la carga por buena")
    func guardiaSinContextoConfigurado() throws {
        let respuesta = try Fixture.decodificar(RespuestaPreverMemoria.self, "prever_memoria_exito")
        let veredicto = GuardiaIntentsBrida.veredicto(respuesta)
        guard case .sinVeredicto(let motivo) = veredicto else {
            Issue.record("se esperaba «sinVeredicto» y llegó \(veredicto)")
            return
        }
        #expect(motivo.contains("256K"))
        #expect(!veredicto.permiteCarga)
    }

    @Test("Un contexto pedido que el servicio no evaluó tampoco se inventa")
    func guardiaContextoPedidoSinEvaluar() throws {
        let respuesta = try Fixture.decodificar(RespuestaPreverMemoria.self, "prever-memoria")
        let veredicto = GuardiaIntentsBrida.veredicto(respuesta, contexto: 131_072)
        guard case .sinVeredicto(let motivo) = veredicto else {
            Issue.record("se esperaba «sinVeredicto» y llegó \(veredicto)")
            return
        }
        #expect(motivo.contains("128K"))
    }

    @Test("La guardia de intenciones deja que el servicio evalúe el contexto configurado")
    func guardiaPideElContextoConfigurado() {
        let sinContexto = FuenteAppIntentsBrida.entradaGuardia(modeloID: "hy4-flash", contexto: nil)
        #expect(sinContexto.contextos == nil)
        let conContexto = FuenteAppIntentsBrida.entradaGuardia(modeloID: "hy4-flash", contexto: 65_536)
        #expect(conContexto.contextos == [65_536])
        let cero = FuenteAppIntentsBrida.entradaGuardia(modeloID: "hy4-flash", contexto: 0)
        #expect(cero.contextos == nil)
    }

    // MARK: - Entidades y Spotlight

    @Test("El modelo se expone como AppEntity y aporta atributos de Spotlight")
    func entidadModelo() async throws {
        try await conFuente { fuente in
            let entidad = ModeloAppEntity(fuente.modelos[0])
            #expect(entidad.id == "qwen3-8b")
            #expect(entidad.nombre == "Qwen3 8B")
            #expect(entidad.detalle == "Ocioso · motor MLX-Serve")

            let atributos = entidad.attributeSet
            #expect(atributos.title == "Qwen3 8B")
            #expect(atributos.contentDescription == "Ocioso · motor MLX-Serve")
            #expect(atributos.identifier == "qwen3-8b")
            #expect(atributos.keywords?.contains("Brida") == true)
            #expect(atributos.keywords?.contains("Qwen3 8B") == true)
            #expect(!(atributos.contentDescription ?? "").contains("/Users/"))

            let consulta = ModeloEntidadConsulta()
            let porId = try await consulta.entities(for: ["qwen3-8b"])
            #expect(porId.map(\.id) == ["qwen3-8b"])
            let sugeridos = try await consulta.suggestedEntities()
            #expect(sugeridos.map(\.id) == fuente.modelos.map(\.id))
        }
    }

    @Test("Las secciones se resuelven por id y por sugerencia sin duplicados")
    func entidadSeccion() async throws {
        try await conFuente { fuente in
            let consulta = SeccionEntidadConsulta()
            let porId = try await consulta.entities(for: ["motores"])
            #expect(porId.map(\.id) == ["motores"])
            #expect(porId.first?.titulo == "Motores")
            fuente.secciones.append(SeccionIntentsBrida(id: "almacenamiento", titulo: "Almacenamiento", atajo: nil))
            let antigua = SeccionEntidadConsulta(anteriores: NombresAnteriores(almacenamiento: "disco-antiguo"))
            #expect(try await antigua.entities(for: ["disco-antiguo"]).map(\.id) == ["almacenamiento"])
            let sugeridas = try await consulta.suggestedEntities()
            #expect(sugeridas.count == 3)
            #expect(Set(sugeridas.map(\.id)).count == 3)
        }
    }

    // MARK: - Destinos cerrados

    @Test("Abrir sección solo usa rutas brida:// que el parser acepta")
    func destinosSeccion() {
        for seccion in Seccion.todas {
            guard let url = DestinoIntentsBrida.seccion(seccion.id).url else {
                Issue.record("sección sin enlace: \(seccion.id)")
                continue
            }
            #expect(url.absoluteString == "brida://seccion/\(seccion.id)")
            #expect(EnlaceBrida.parsear(url.absoluteString) == .success(.seccion(seccion)))
        }
        #expect(DestinoIntentsBrida.seccion("no-existe").url == nil)
        #expect(DestinoIntentsBrida.seccion("../ajustes").url == nil)
    }

    @Test("Abrir modelo rechaza ids que el enlace no admite")
    func destinosModelo() {
        for id in ["qwen3-8b", "inkling-2-mini", "a.b"] {
            let url = DestinoIntentsBrida.modelo(id).url
            #expect(url?.absoluteString == "brida://modelo/\(id)")
            #expect(EnlaceBrida.parsear(url?.absoluteString ?? "") == .success(.modelo(id: id)))
        }
        for id in ["", "Qwen3", "../x", "con espacio", "guion-"] {
            #expect(DestinoIntentsBrida.modelo(id).url == nil, "id admitido: \(id)")
        }
    }

    @Test("Abrir un modelo delega el enlace y no lo abre dos veces")
    func abrirModelo() async {
        await conFuente { fuente in
            EntornoIntentsBrida.abrir(.modelo("qwen3-8b"))
            #expect(fuente.abiertos == [.modelo("qwen3-8b")])
            EntornoIntentsBrida.abrir(.seccion("motores"))
            #expect(fuente.abiertos == [.modelo("qwen3-8b"), .seccion("motores")])
        }
    }

    // MARK: - Estado y benchmark

    @Test("Estado de Brida resume solo lo publicado y no inventa memoria")
    func estado() async {
        await conFuente { _ in
            let estado = EntornoIntentsBrida.estado()
            #expect(estado.dialogo.contains("Modelo cargado: Inkling 2 Mini"))
            #expect(estado.dialogo.contains("en uso 55,9 GB de 128 GB"))
            #expect(estado.dialogo.contains("1 aviso pendiente"))
            #expect(EstadoIntentsBrida.sinLectura.dialogo.contains("no ha leído el estado"))
            #expect(!EstadoIntentsBrida.sinLectura.dialogo.contains("Modelo cargado:"))
        }
    }

    @Test("El benchmark pide confirmación con el resumen real y sin ejecutar")
    func benchmark() async {
        await conFuente { fuente in
            let resultado = await EntornoIntentsBrida.benchmark(modeloID: "qwen3-8b")
            #expect(resultado == fuente.benchmarkDevuelto)
            #expect(resultado.resumen.contains("89,4 tok/s"))
        }
    }

    // MARK: - Atajos

    #if !BRIDA_PRUEBAS
    @Test("Los diez atajos declaran frases en español")
    func atajos() {
        #expect(AtajosBridaAppShortcuts.appShortcuts.count == 10)
        #expect(String(reflecting: AtajosBridaAppShortcuts.appShortcuts).contains("applicationName"))
        let titulos = [
            String(localized: EstadoDeBridaIntents.title),
            String(localized: CargarModeloIntents.title),
            String(localized: EjecutarBenchmarkIntents.title),
            String(localized: AbrirSeccionIntents.title),
            String(localized: AbrirModeloIntents.title),
            String(localized: NuevoChatIntents.title),
            String(localized: GenerarImagenIntents.title),
            String(localized: PausarDescargasIntents.title),
            String(localized: ReanudarDescargasIntents.title),
            String(localized: EstadoMemoriaIntents.title),
        ]
        #expect(titulos.allSatisfy { !$0.isEmpty })
        #expect(titulos.contains("Cargar un modelo o quitarlo de la memoria"))
        #expect(titulos.contains("Estado de Brida"))
    }
    #endif

    @Test("Sin fuente registrada, las intenciones no inventan datos")
    func sinFuente() async {
        EntornoIntentsBrida.usarFuente(nil)
        let modelos = EntornoIntentsBrida.modelos
        #expect(modelos.isEmpty)
        #expect(EntornoIntentsBrida.estado() == .sinLectura)
        let secciones = EntornoIntentsBrida.secciones
        #expect(secciones.count == Seccion.todas.count)
    }
}
