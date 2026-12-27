import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Lo que la app decide no depende del idioma: mira códigos, o el texto del servicio con sus tres formas.
@Suite("Las decisiones son las mismas en los tres idiomas", .estadoDePruebaPropio)
struct DecisionesPorIdiomaTests {
    nonisolated private static let idiomas: [SeleccionIdiomaApp] = [.espanol, .ingles, .chinoSimplificado]

    /// Ejecuta `cuerpo` con ese idioma y con las frases del servicio de este repositorio.
    private static func en<R>(_ idioma: SeleccionIdiomaApp, _ cuerpo: (FrasesServicio) throws -> R) rethrows -> R {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        let raiz = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in ruta.deletingLastPathComponent() }
        let frases = FrasesServicio(carpeta: raiz.appendingPathComponent("backend/gestor_modelos/frases"))
        return try RegistroIdiomaActivo.$compartido.withValue(registro) {
            try FrasesServicio.$compartidas.withValue(frases) { try cuerpo(frases) }
        }
    }

    private static func motor(_ estado: String, version: String? = nil) throws -> MotorCatalogo {
        let objeto: [String: Any] = [
            "id": "motor", "version_instalada": version ?? NSNull(), "version_disponible": NSNull(), "origen_oficial": NSNull(),
            "sha256": NSNull(), "estado": estado, "salud": NSNull(), "modelos_compatibles": [String](), "modalidades": ["texto"],
        ]
        return try JSONDecoder().decode(MotorCatalogo.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    @Test("Un motor sin instalar no cuenta como listo ni como instalado", arguments: idiomas)
    func motorListo(idioma: SeleccionIdiomaApp) throws {
        try Self.en(idioma) { _ in
            for (estado, version, listo, instalado) in [
                ("no instalado", nil, false, false),
                ("no instalado (falta el programa)", nil, false, false),
                ("instalado, parado", nil, true, true),
                ("al día", "1.2", true, true),
                ("la prueba no pasó", "1.2", false, true),
                ("bloqueado: #735 abierto; instalado sin ejecutar", nil, false, true),
            ] as [(String, String?, Bool, Bool)] {
                let motor = try Self.motor(estado, version: version)
                #expect(motor.listoParaTrabajar == listo, "\(estado)")
                #expect(MotorPorModalidad.instalado(motor) == instalado, "\(estado)")
            }
            #expect(EstadoServicio.codigoReparacion("no instalado") == nil)
            #expect(EstadoServicio.codigoReparacion("instalado, parado") == "motor_caido")
        }
    }

    @Test("El panel de servicios nombra el estado en el idioma de la app", arguments: [
        (SeleccionIdiomaApp.espanol, ["Sin instalar", "Instalado, parado", "Instalado", "Al día"]),
        (.ingles, ["Not installed", "Installed, stopped", "Installed", "Up to date"]),
        (.chinoSimplificado, ["未安装", "已安装，已停止", "已安装", "已是最新"]),
    ])
    func estadoDelServicio(idioma: SeleccionIdiomaApp, dichos: [String]) {
        Self.en(idioma) { _ in
            let estados = ["no instalado", "instalado, parado", "instalado (se arranca bajo demanda)", "al día"]
            #expect(estados.map { PanelMotoresServicio.estadoCorto($0) } == dichos)
        }
    }

    @Test("Mover la biblioteca avisa de los motores, también con una copia a medias de antes", arguments: idiomas)
    func contenidoDeLaCopia(idioma: SeleccionIdiomaApp) throws {
        try Self.en(idioma) { _ in
            let carpeta = URL(fileURLWithPath: "/tmp/origen")
            let par = ParMigracion(contenido: .modelos, origen: carpeta, destino: carpeta,
                                   plan: PlanMigracion(archivos: [], totalBytes: 0, espacioLibreDestino: 1))
            let datos = try JSONEncoder().encode(par)
            #expect(try JSONDecoder().decode(ParMigracion.self, from: datos).contenido == .modelos)
            for (etiqueta, contenido) in [("Modelos y cachés", ParMigracion.Contenido.modelos), ("Datos de Brida", .datos)] {
                var objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
                objeto["contenido"] = nil
                objeto["etiqueta"] = etiqueta
                let anterior = try JSONSerialization.data(withJSONObject: objeto)
                #expect(try JSONDecoder().decode(ParMigracion.self, from: anterior).contenido == contenido)
            }
        }
    }

    @Test("La cabecera de un perfil dice de dónde salen sus valores", arguments: [
        (SeleccionIdiomaApp.espanol, ["valores de partida", "valores medidos", "valores editados", "valores del preajuste Preciso"]),
        (.ingles, ["starting values", "measured values", "edited values", "values of the Precise preset"]),
        (.chinoSimplificado, ["初始值", "测量值", "编辑值", "“精确”预设的值"]),
    ])
    func origenDelPerfil(idioma: SeleccionIdiomaApp, dichos: [String]) throws {
        try Self.en(idioma) { _ in
            let origenes = ["recomendado", "medido", "manual", "preset:preciso"]
            let reales = try origenes.map { origen in
                let perfil = try JSONDecoder().decode(PerfilInferenciaBrida.self, from: Data(#"{"origen": "\#(origen)"}"#.utf8))
                return PresentacionPerfiles.valores(origen: perfil.claveOrigen)
            }
            #expect(reales == dichos)
        }
    }

    @Test("Una columna sin dato no se marca como distinta", arguments: idiomas)
    func comparador(idioma: SeleccionIdiomaApp) {
        Self.en(idioma) { _ in
            let a = ComparadorModelo(id: "a", nombre: "A", origen: .inventario, licencia: "MIT")
            let b = ComparadorModelo(id: "b", nombre: "B", origen: .hf, licencia: "Apache-2.0")
            let c = ComparadorModelo(id: "c", nombre: "C", origen: .civitai)
            let marcas = [a, b, c].map { ComparadorDatos.esDistinto($0, .licencia, entre: ComparadorDatos.diferencias([a, b, c])) }
            #expect(marcas == [true, true, false])
        }
    }

    @Test("Un aviso del servicio se reconoce en el idioma en que llegue", arguments: idiomas)
    func avisosDelServicio(idioma: SeleccionIdiomaApp) {
        Self.en(idioma) { frases in
            let efecto = "se aplaza si hay modelos en uso, si no cabe sin desplazar a otro o (Ollama, Atomic, megakernel) si hay algo cargado"
            #expect(VistaBenchmarks.efectosLegibles([frases.t(efecto)]) == [TextosZona02d.t("motores.benchmarks.efecto-aplaza")])
            let nota = "cache «mixta»: el prefill mide en frío (nonce nuevo), en caliente y en incremental; el detalle por fila está en la entrada «prefill» de medidas"
            #expect(VistaBenchmarks.notaCacheLegible(frases.t(nota)) == TextosZona02d.t("motores.benchmarks.cache-mixta-nota"))
            #expect(PresentacionPeticion.origenProgreso(frases.t("barrido de prefill en frío (sin caché: cota baja)"))
                == TextosZona02c.t("peticion.origen-sin-cache"))
            let origen = VistaBenchmarks.origenLegible(frases.t("medida del 2026-12-01 14:50:30"))
            #expect(!origen.contains("2026-11-24"), "\(origen)")
            #expect(origen != frases.t("medida del 2026-12-01 14:50:30"))
            let agotada = "«Vídeo de prueba» no se completó tras 2 intentos (el servidor local no responde); no se reintenta solo. Revisar a mano."
            #expect(!CasoPruebaPesada.resumirNota(frases.t(agotada)).contains("2"))
        }
    }

    /// El almacén del chat es uno para toda la app: su aviso sigue en pantalla cuando se cambia de idioma.
    @Test("Un aviso del chat que ya está en pantalla cambia con el idioma")
    func avisoDelChat() async {
        struct DiscoLleno: RepositorioConversacionesVLM {
            func cargar() throws -> [ConversacionVLM] { [] }
            func guardar(_ conversacion: ConversacionVLM) throws {}
            func borrar(id: UUID) throws { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let registro = RegistroIdiomaActivo()
        await RegistroIdiomaActivo.$compartido.withValue(registro) {
            registro.poner(.ingles)
            let chat = AlmacenChatVLM(transporte: TransporteModeloDirectoVLM(), repositorio: DiscoLleno())
            let guardada = ConversacionVLM(titulo: "Chat", modelo: "m")
            chat.aplicarConversacionesCapturaProyectos([guardada], modeloActivo: "m")
            chat.modelo = nil
            chat.conversacionParaBorrar = guardada.id
            chat.borrarConfirmado()
            chat.texto = "Hola"
            await chat.enviar()
            for idioma in Self.idiomas {
                registro.poner(idioma)
                #expect(chat.mensajeHistorial == TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.106"))
                guard case let .error(aviso) = chat.estado else {
                    Issue.record("Se esperaba el aviso de que falta el modelo; estado: \(chat.estado)")
                    return
                }
                #expect(aviso.texto == TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.035"))
            }
        }
    }
}
