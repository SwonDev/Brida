//
//  SaludPresentacionTests.swift — los siete estados del Centro de salud
//
//  Pruebas del modelo de presentación, que es donde vive la regla: cada estado se
//  deriva de la instantánea de `centro_salud` (`salud estado`/`salud comprobar`),
//  la causa y la fecha son visibles, el color nunca es la única señal (el tono
//  viaja junto a una palabra) y lo que falta se lee como «sin dato», nunca como
//  un cero.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Centro de salud y estados", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct SaludPresentacionTests {
    private static let ahora = Date(timeIntervalSince1970: 1_791_000_000)
    private static let localePrueba = Locale(identifier: "es")

    /// Instantánea con la forma que emite `salud`. `estadoGlobal`, `cobertura`
    /// y la antigüedad de `capturado` deciden el estado de la tarjeta.
    private func instantanea(
        estado: String = "ok",
        puntuacion: Int? = 100,
        cobertura: Double = 1.0,
        antiguedadMin: Double = 2,
        comprobaciones: [[String: Any]] = []
    ) throws -> InstantaneaSalud {
        let capturado = Self.ahora.addingTimeInterval(-antiguedadMin * 60)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let objeto: [String: Any] = [
            "version_contrato": 1, "estado": estado, "error": NSNull(),
            "capturado": iso.string(from: capturado),
            "proxima_comprobacion": iso.string(from: capturado.addingTimeInterval(900)),
            "puntuacion": puntuacion ?? NSNull(), "cobertura": cobertura,
            "comprobaciones": comprobaciones,
        ]
        return try JSONDecoder().decode(InstantaneaSalud.self,
                                        from: JSONSerialization.data(withJSONObject: objeto))
    }

    private func comprobacion(_ estado: String, causa: String? = nil,
                              reparable: Bool? = nil) -> [String: Any] {
        var fila: [String: Any] = ["id": "x:\(estado)", "categoria": "modelos", "estado": estado]
        if let causa { fila["causa"] = ["codigo": causa, "resumen": "Causa en plantilla."] }
        if let reparable { fila["reparable"] = reparable }
        return fila
    }

    private func presentacion(_ doc: InstantaneaSalud?,
                              cargando: Bool = false, error: String? = nil) -> PresentacionCentroSalud {
        PresentacionCentroSalud.desde(doc, cargando: cargando, error: error,
                                      ahora: Self.ahora, locale: Self.localePrueba)
    }

    @Test("La fila dice qué modelo es y lleva a su arreglo; sin arreglo de un clic, no hay botón")
    func arregloDesdeLaFila() throws {
        func fila(_ evidencias: [[String: String]], reparable: Bool) throws -> FilaCentroSalud {
            var datos = comprobacion("critico", causa: "modelo_corrupto", reparable: reparable)
            datos["evidencias"] = evidencias
            return try #require(presentacion(try instantanea(estado: "critico", comprobaciones: [datos])).filas.first)
        }
        let modelo = ["tipo": "modelo", "valor": "Qwen3-TTS 1.7B"], averia = ["tipo": "diagnostico", "valor": "modelo_corrupto:voz"]
        let danado = try fila([modelo, averia], reparable: true)
        #expect(danado.causa.contains("Qwen3 TTS 1.7B") && danado.averia == "modelo_corrupto:voz")
        #expect(try fila([modelo], reparable: true).averia == nil)
        #expect(try fila([modelo, averia], reparable: false).averia == nil)
    }

    @Test("Del programa que falta se dice para qué hace falta, en el idioma de la app")
    func paraQueSirveElPrograma() throws {
        func causa(_ usos: String?, _ idioma: String) throws -> String {
            var datos = comprobacion("critico", causa: "motor_ausente", reparable: true)
            datos["evidencias"] = [["tipo": "motor", "valor": "ComfyUI"]] + (usos.map { [["tipo": "usos", "valor": $0]] } ?? [])
            return try #require(PresentacionCentroSalud.desde(try instantanea(estado: "critico", comprobaciones: [datos]), ahora: Self.ahora,
                                                              locale: Locale(identifier: idioma)).filas.first).causa
        }
        #expect(try causa("imagen,musica", "es") == "Causa en plantilla: ComfyUI. Hace falta para imagen, música.")
        #expect(try causa("imagen,musica", "en") == "A program that was installed is missing: ComfyUI. It is needed for images, music.")
        #expect(try causa("imagen", "zh-Hans").hasSuffix("ComfyUI。以下用途需要它：图像。"))
        #expect(try causa("algo_nuevo", "es") == "Causa en plantilla: ComfyUI.", "un uso desconocido no enseña su código")
        #expect(try causa(nil, "es") == "Causa en plantilla: ComfyUI.")
    }

    // MARK: - Los siete estados

    @Test("Vacío: sin instantánea no hay puntuación ficticia")
    func estadoVacio() {
        let p = presentacion(nil)
        #expect(p.estado == .vacio)
        #expect(p.puntuacion == nil)
        #expect(p.textoPuntuacion == "Sin puntuación")
        #expect(p.filas.isEmpty)
    }

    @Test("Vacío: la respuesta real de `salud` sin revisión previa no se pinta como salud")
    func estadoVacioDeB3() throws {
        let sinRevision = try Fixture.decodificar(InstantaneaSalud.self, "salud_estado_sin_revision")
        #expect(sinRevision.estado == "parcial", "responde parcial, nunca ok")
        let p = presentacion(sinRevision)
        #expect(p.estado == .vacio)
        #expect(p.puntuacion == nil)
        #expect(p.filas.isEmpty)
    }

    @Test("Carga: el estado es explícito y no se confunde con vacío")
    func estadoCargando() {
        let p = presentacion(nil, cargando: true)
        #expect(p.estado == .cargando)
        #expect(p.textoPuntuacion == "Sin puntuación")
    }

    @Test("Error: muestra la causa recibida, nunca un código o una ruta")
    func estadoError() throws {
        let p = presentacion(try instantanea(), error: "El servicio no respondió a la última comprobación.")
        #expect(p.estado == .error("El servicio no respondió a la última comprobación."))
        #expect(p.filas.isEmpty)
    }

    @Test("Correcto: solo con cobertura suficiente, sin avisos ni críticas")
    func estadoCorrecto() throws {
        let doc = try instantanea(estado: "ok", cobertura: 1.0,
                                comprobaciones: [comprobacion("correcto")])
        let p = presentacion(doc)
        #expect(p.estado == .correcto)
        #expect(p.puntuacion == 100)
        #expect(p.textoConteo == "1 correcta · 0 avisos · 0 críticas")
    }

    @Test("Problemas: un crítico no se oculta por una puntuación alta")
    func estadoProblemas() throws {
        let doc = try instantanea(estado: "critico", puntuacion: 96, cobertura: 0.99,
                                comprobaciones: [comprobacion("critico", causa: "espacio_critico")])
        let p = presentacion(doc)
        #expect(p.estado == .problemas)
        #expect(p.criticas == 1)
        #expect(p.puntuacion == 96, "la puntuación se copia, no se recalcula")
        #expect(p.filas.first?.tono == .error)
        #expect(p.filas.first?.causa == "Causa en plantilla.")
    }

    @Test("Parcial: cobertura por debajo del 80 % aunque no haya fallos")
    func estadoParcial() throws {
        let doc = try instantanea(estado: "aviso", cobertura: 0.62,
                                comprobaciones: [comprobacion("correcto")])
        let p = presentacion(doc)
        #expect(p.estado == .parcial)
        #expect(p.cobertura == 0.62)
    }

    @Test("El disco y su sitio libre son una sola fila, con lo peor de los dos y lo que les pasa a ambos", arguments: [
        ("correcto", nil, "correcto", nil, "Correcto", "Todo bien.", "1 correcta · 0 avisos · 0 críticas", false),
        ("correcto", nil, "critico", "espacio_critico", "Crítico", "Causa en plantilla.", "0 correctas · 0 avisos · 1 crítica", true),
        ("critico", "volumen_no_conectado", "aviso", "espacio_bajo", "Crítico", "Causa en plantilla. Causa en plantilla.",
         "0 correctas · 0 avisos · 1 crítica", true),
    ] as [(String, String?, String, String?, String, String, String, Bool)])
    func almacenamientoEnUnaFila(disco: String, causaDisco: String?, espacio: String, causaEspacio: String?,
                                 detalle: String, causa: String, conteo: String, faltaSitio: Bool) throws {
        var raiz = comprobacion(disco, causa: causaDisco), libre = comprobacion(espacio, causa: causaEspacio)
        raiz["id"] = "almacenamiento:raiz"
        raiz["categoria"] = "almacenamiento"
        libre["id"] = "espacio:volumenes"
        libre["categoria"] = "espacio"
        let p = presentacion(try instantanea(estado: "aviso", comprobaciones: [libre, raiz]))
        #expect(p.filas.map(\.categoria) == ["Almacenamiento"])
        #expect(p.filas.map(\.detalle) == [detalle] && p.filas.map(\.causa) == [causa])
        #expect(p.textoConteo == conteo)
        #expect(p.filas.first?.faltaSitio == faltaSitio)
    }

    @Test("Sin sitio, la fila lleva a liberarlo, y la cobertura no se enseña ni se lee")
    func saludLlevaALiberar() async throws {
        let navegacion = EstadoSecciones()
        var fila = comprobacion("critico", causa: "espacio_critico")
        fila["id"] = "espacio:volumenes"
        fila["categoria"] = "espacio"
        let sinSitio = try #require(presentacion(try instantanea(estado: "critico", comprobaciones: [fila])).filas.first)
        let escena = EscenaArbol(SiluetaFilaCentro(fila: sinSitio, navegacion: navegacion), ancho: 700, alto: 80)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.pulsar("Liberar espacio") } && navegacion.seccion.id == "almacenamiento")
        for idioma in ["es", "en", "zh-Hans"] {
            #expect(FormatoNumeros.textoCatalogo("salud.cobertura", respaldo: "ausente", locale: Locale(identifier: idioma)) == "ausente")
        }
    }

    @Test("Parcial: el estado global `parcial` de `centro_salud` (comprobación desconocida) nunca se pinta verde")
    func estadoParcialPorDesconocida() throws {
        let doc = try instantanea(estado: "parcial", puntuacion: 88, cobertura: 0.9,
                                  comprobaciones: [comprobacion("correcto"),
                                                   comprobacion("desconocido", causa: "modelo_sin_verificar")])
        let p = presentacion(doc)
        #expect(p.estado == .parcial)
        #expect(!p.esVerde)
        #expect(p.filas.map(\.tono) == [.activo, .desconocido])
        #expect(p.textoPuntuacion == "Falta comprobar 1 de 2", "sin comprobarlo todo no hay «88/100»")
    }

    @Test("Una comprobación dice de qué modelo habla")
    func nombraElModelo() throws {
        var fila = comprobacion("desconocido", causa: "modelo_sin_verificar")
        fila["evidencias"] = [["tipo": "modelo", "valor": "org/Muse-Glimmer-1.5-30B-4bit"]]
        let p = presentacion(try instantanea(estado: "parcial", comprobaciones: [fila]))
        #expect(p.filas.first?.causa == "Causa en plantilla: Muse Glimmer 1.5 30B.")
    }

    @Test("Correcto exige el estado global `ok`: un aviso global sin filas tampoco es verde")
    func correctoExigeOk() throws {
        let p = presentacion(try instantanea(estado: "aviso", cobertura: 1.0,
                                             comprobaciones: [comprobacion("correcto")]))
        #expect(p.estado == .problemas)
        #expect(!p.esVerde)
    }

    @Test("La salida real de `salud` con revisión se presenta con sus causas y categorías legibles")
    func instantaneaRealDeB3() throws {
        let real = try Fixture.decodificar(InstantaneaSalud.self, "salud_estado")
        let capturado = try #require(ISO8601DateFormatter().date(from: real.capturado))
        let p = PresentacionCentroSalud.desde(real, ahora: capturado.addingTimeInterval(120),
                                              locale: Self.localePrueba)
        #expect(p.estado == .problemas)
        #expect(p.puntuacion == 66)
        #expect(p.textoConteo == "2 correctas · 0 avisos · 1 crítica", "el disco y su sitio cuentan una vez")
        #expect(p.filas.first?.causa == "El espacio libre no cubre la próxima operación. El almacenamiento no responde.")
        #expect(p.filas.contains { $0.categoria == "Servicio y vigilancia" })
        #expect(!p.filas.contains { $0.categoria == "Otros" }, "toda categoría de salud tiene nombre")
        #expect(p.filas.filter(\.reparable).count == 1)
    }

    @Test("Obsoleto: con más de 15 minutos la lectura es anterior y lleva su antigüedad")
    func estadoObsoleto() throws {
        let doc = try instantanea(cobertura: 1.0, antiguedadMin: 60,
                                comprobaciones: [comprobacion("correcto", reparable: true)])
        let p = presentacion(doc)
        guard case let .obsoleto(antiguedad) = p.estado else {
            Issue.record("se esperaba obsoleto"); return
        }
        #expect(antiguedad == "hace 60 min")
        #expect(!p.esVerde, "con datos vencidos nunca se pinta verde")
        #expect(p.capturado != nil)
        #expect(p.filas.first?.reparable == true)
    }

    // MARK: - Reglas transversales

    @Test("El color nunca va solo: cada fila trae una palabra y un tono")
    func colorNuncaSolo() throws {
        let doc = try instantanea(estado: "critico",
                                comprobaciones: [comprobacion("correcto"), comprobacion("aviso"),
                                                 comprobacion("critico"), comprobacion("raro")])
        let p = presentacion(doc)
        #expect(p.filas.map(\.detalle) == ["Correcto", "Aviso", "Crítico", "Desconocido"])
        #expect(p.filas.map(\.tono) == [.activo, .trabajando, .error, .desconocido])
        for fila in p.filas { #expect(!fila.causa.isEmpty) }
    }

    @Test("La fecha de captura y la próxima revisión se conservan visibles")
    func fechasVisibles() throws {
        let p = presentacion(try instantanea())
        #expect(p.capturado?.isEmpty == false)
        #expect(p.proximaComprobacion?.isEmpty == false)
    }

    @Test("Sin puntuación en la instantánea no se inventan cifras")
    func sinNumerosInventados() throws {
        let doc = try instantanea(estado: "parcial", puntuacion: nil, cobertura: 0,
                                  comprobaciones: [comprobacion("desconocido", causa: "modelo_sin_verificar")])
        let p = presentacion(doc)
        #expect(p.puntuacion == nil)
        #expect(p.textoPuntuacion == "Falta comprobar 1 de 1")
        #expect(p.estado == .parcial)
        #expect(!p.filas.isEmpty)
    }

    @Test("Un dato con antigüedad ilegible cuenta como vencido, no como ahora")
    func fechaIlegibleEsVencida() {
        #expect(PresentacionCentroSalud.esObsoleto(nil, ahora: Self.ahora))
        #expect(PresentacionCentroSalud.esObsoleto("no-es-fecha", ahora: Self.ahora))
        #expect(!PresentacionCentroSalud.esObsoleto(
            ISO8601DateFormatter().string(from: Self.ahora), ahora: Self.ahora))
    }

    @Test("Las categorías de `centro_salud` se traducen sin jerga técnica")
    func categoriasLegibles() {
        #expect(PresentacionCentroSalud.textoCategoria("almacenamiento", locale: Self.localePrueba) == "Almacenamiento")
        #expect(PresentacionCentroSalud.textoCategoria("backend", locale: Self.localePrueba) == "Servicio y vigilancia")
        #expect(PresentacionCentroSalud.textoCategoria("contrato", locale: Self.localePrueba) == "Otros", "no es una categoría de salud")
        #expect(PresentacionCentroSalud.textoCategoria("desconocida", locale: Self.localePrueba) == "Otros")
    }

    @Test("El Centro se lee entero en el idioma elegido", arguments: [
        ("en", "0 OK · 1 warning · 0 critical", "Storage", "Warning", "Free space is running low.", "2 h ago", "Brida’s health"),
        ("zh-Hans", "0 项正常 · 1 项警告 · 0 项严重", "存储", "警告", "可用空间不足。", "2 小时前", "Brida 的健康状况"),
    ])
    func idiomas(_ codigo: String, conteo: String, categoria: String,
                 detalle: String, causa: String, antiguedad: String, titulo: String) throws {
        let locale = Locale(identifier: codigo)
        let doc = try instantanea(estado: "aviso", comprobaciones: [
            comprobacion("aviso", causa: "espacio_bajo").merging(["categoria": "espacio"]) { $1 },
            comprobacion("desconocido", causa: "codigo_nuevo"),
        ])
        let p = PresentacionCentroSalud.desde(doc, ahora: Self.ahora.addingTimeInterval(7_500), locale: locale)
        #expect(p.textoConteo == conteo)
        #expect(p.filas.first?.categoria == categoria)
        #expect(p.filas.first?.detalle == detalle)
        #expect(p.filas.map(\.causa) == [causa, "Causa en plantilla."], "un código nuevo conserva el texto recibido")
        #expect(p.estado == .obsoleto(antiguedad: antiguedad))
        #expect(TextosZona02d.t("salud.centro-de-salud", locale: locale) == titulo)
    }

    @Test("La semilla de capturas cubre los siete estados sin consultar el backend")
    func semillaCubreEstados() throws {
        for escenario in ["correcto", "problemas", "parcial", "obsoleto"] {
            let sembrada = try #require(SemillaCapturaCentroSalud.instantanea(escenario: escenario),
                                        "falta \(escenario)")
            let p = presentacion(sembrada)
            #expect(p.filas.isEmpty == false, "\(escenario) sin filas")
            #expect(!p.filas.contains { $0.causa.contains("/") || $0.categoria == "Otros" },
                    "\(escenario) filtró una ruta o una categoría sin nombre")
        }
        #expect(SemillaCapturaCentroSalud.instantanea(escenario: "vacio") == nil)
        #expect(SemillaCapturaCentroSalud.instantanea(escenario: "carga") == nil)
    }
}
