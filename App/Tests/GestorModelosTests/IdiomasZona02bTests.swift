//
//  IdiomasZona02bTests.swift — catálogo propio y textos de la zona 02b
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Idiomas zona 02b", .estadoDePruebaPropio)
struct IdiomasZona02bTests {
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let catalogo: [String: Any] = {
        // La variable permite apuntar a una copia mutada en las pruebas de mutación.
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = ProcessInfo.processInfo.environment["BRIDA_CATALOGO_ZONA02B"]
            .map { URL(fileURLWithPath: $0) }
            ?? raiz.appendingPathComponent("Sources/GestorModelos/Resources/IdiomasZona02b.xcstrings")
        guard let datos = try? Data(contentsOf: url),
              let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            return [:]
        }
        return raiz
    }()

    private static func cadenas() -> [String: [String: Any]] {
        catalogo["strings"] as? [String: [String: Any]] ?? [:]
    }

    private static func localizacion(_ cadena: [String: Any], idioma: String) -> [String: Any] {
        let localizaciones = cadena["localizations"] as? [String: Any] ?? [:]
        return localizaciones[idioma] as? [String: Any] ?? [:]
    }

    private static func unidades(_ localizacion: [String: Any]) -> [[String: Any]] {
        var encontradas: [[String: Any]] = []
        if let unidad = localizacion["stringUnit"] as? [String: Any] {
            encontradas.append(unidad)
        }
        if let variaciones = localizacion["variations"] as? [String: Any],
           let plurales = variaciones["plural"] as? [String: Any] {
            for plural in plurales.values {
                if let variacion = plural as? [String: Any],
                   let unidad = variacion["stringUnit"] as? [String: Any] {
                    encontradas.append(unidad)
                }
            }
        }
        return encontradas
    }

    private static func valores(_ cadena: [String: Any], idioma: String) -> [String] {
        unidades(localizacion(cadena, idioma: idioma)).compactMap { $0["value"] as? String }
    }

    private static let patronMarcador = try! NSRegularExpression(
        pattern: "%(?:\\d+\\$)?[-+0#']*(?:\\d+|\\*)?(?:\\.\\d+|\\.\\*)?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaAF]"
    )

    private static func marcadores(_ texto: String) -> [String] {
        let rango = NSRange(texto.startIndex..., in: texto)
        return patronMarcador.matches(in: texto, range: rango).compactMap {
            Range($0.range, in: texto).map { String(texto[$0]) }
        }.sorted()
    }

    @Test("El catálogo de la zona está traducido en es, en y zh-Hans")
    func catalogoTraducidoEnLosTresIdiomas() {
        let raiz = Self.catalogo
        #expect(raiz["sourceLanguage"] as? String == "es")
        let cadenas = Self.cadenas()
        #expect(cadenas.count > 2000)

        var problemas: [String] = []
        for (clave, cadena) in cadenas {
            if !clave.hasPrefix("zona02b.") {
                problemas.append("\(clave): clave fuera de la zona")
            }
            var marcadoresES: [String] = []
            for idioma in ["es", "en", "zh-Hans"] {
                let localizaciones = cadena["localizations"] as? [String: Any] ?? [:]
                guard let localizacion = localizaciones[idioma] as? [String: Any] else {
                    problemas.append("\(clave): falta \(idioma)")
                    continue
                }
                let unidades = Self.unidades(localizacion)
                if unidades.isEmpty {
                    problemas.append("\(clave): \(idioma) sin cadena")
                    continue
                }
                for unidad in unidades {
                    if unidad["state"] as? String != "translated" {
                        problemas.append("\(clave): \(idioma) no está translated")
                    }
                    let valor = (unidad["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if valor.isEmpty {
                        problemas.append("\(clave): \(idioma) vacío")
                    }
                }
                let valores = Self.valores(cadena, idioma: idioma)
                let marcadores = valores.flatMap(Self.marcadores).sorted()
                if idioma == "es" {
                    marcadoresES = marcadores
                } else if marcadores != marcadoresES {
                    problemas.append("\(clave): marcadores de \(idioma) \(marcadores) no coinciden con es \(marcadoresES)")
                }
            }
        }
        #expect(problemas.isEmpty, "\(problemas.prefix(8))")
    }

    @Test("Todas las claves usadas por la zona existen en el catálogo")
    func clavesUsadasExistenEnElCatalogo() throws {
        let claves = Set(Self.cadenas().keys)
        let raiz = Self.raizApp.appendingPathComponent("Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
        let patron = try NSRegularExpression(pattern: "(?<=\")zona02b\\.[A-Za-z0-9]+\\.[A-Za-z0-9-]+(?=\")")
        var usadas = Set<String>()
        for case let archivo as URL in enumerador where archivo.pathExtension == "swift" {
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            let rango = NSRange(texto.startIndex..., in: texto)
            for coincidencia in patron.matches(in: texto, range: rango) {
                if let r = Range(coincidencia.range, in: texto) {
                    usadas.insert(String(texto[r]))
                }
            }
        }
        #expect(usadas.count > 2000)
        let faltan = usadas.subtracting(claves).sorted()
        #expect(faltan.isEmpty, "claves sin traducción: \(faltan.prefix(8))")
    }

    @Test("El helper lee el catálogo de la zona en los tres idiomas y sustituye argumentos")
    func helperLeeCatalogoYSustituye() throws {
        let cadenas = Self.cadenas()
        let casos: [(String, Locale, String)] = [
            ("zona02b.filtroasistenteactividadswift.001", Locale(identifier: "es"),
             "El Asistente solo se filtra por estado y periodo."),
            ("zona02b.filtroasistenteactividadswift.001", Locale(identifier: "en"),
             "The Assistant is only filtered by status and period."),
            ("zona02b.filtroasistenteactividadswift.001", Locale(identifier: "zh-Hans"),
             "助手仅按状态和时间段筛选。"),
        ]
        for (clave, locale, esperado) in casos {
            #expect(TextosZona02b.texto(clave, locale: locale) == esperado)
        }

        let conArgumentos = "zona02b.inventariovistaloteinventarioswi.023"
        let argumentos = ["Antiguo", "2", "5", "queda 1"]
        let cadena = try #require(cadenas[conArgumentos])
        for idioma in ["es", "en", "zh-Hans"] {
            let valor = Self.valores(cadena, idioma: idioma).first ?? ""
            #expect(valor.components(separatedBy: "%@").count == 5)
            var esperado = valor
            for argumento in argumentos {
                if let rango = esperado.range(of: "%@") {
                    esperado.replaceSubrange(rango, with: argumento)
                }
            }
            let obtenido = TextosZona02b.texto(conArgumentos, argumentos, locale: Locale(identifier: idioma))
            #expect(obtenido == esperado)
            #expect(!obtenido.contains("%@"))
        }
    }

    @Test("cantidad elige singular y plural en el idioma indicado")
    func cantidadEligeSingularYPlural() throws {
        let cadenas = Self.cadenas()
        let uno = "zona02b.rejillasimilaresswift.018"
        let varios = "zona02b.rejillasimilaresswift.019"
        let cadenaUno = try #require(cadenas[uno])
        let cadenaVarios = try #require(cadenas[varios])
        for idioma in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: idioma)
            let valorUno = Self.valores(cadenaUno, idioma: idioma).first ?? ""
            let valorVarios = Self.valores(cadenaVarios, idioma: idioma).first ?? ""
            let esperadoUno = valorUno.replacingOccurrences(of: "%@", with: "1")
            let esperadoVarios = valorVarios.replacingOccurrences(of: "%@", with: "4")
            #expect(TextosZona02b.cantidad(1, uno: uno, varios: varios, locale: locale) == esperadoUno)
            #expect(TextosZona02b.cantidad(4, uno: uno, varios: varios, locale: locale) == esperadoVarios)
        }
    }

    // MARK: - Decisiones con dato crudo

    @Suite("Idiomas zona 02b · lógica", .estadoDePruebaPropio)
    struct IdiomasZona02bLogicaTests {
        private static let raizApp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        private static func activar(_ codigo: String) {
            _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        }

        private static func motor(estado: String, versionInstalada: String? = nil,
                                  versionDisponible: String? = nil,
                                  actualizacionPendiente: Bool? = nil) throws -> MotorCatalogo {
            let objeto: [String: Any] = [
                "id": "llamacpp",
                "version_instalada": versionInstalada.map { $0 as Any } ?? NSNull(),
                "version_disponible": versionDisponible.map { $0 as Any } ?? NSNull(),
                "origen_oficial": NSNull(),
                "sha256": NSNull(),
                "estado": estado,
                "salud": NSNull(),
                "modelos_compatibles": [String](),
                "actualizacion_pendiente": actualizacionPendiente.map { $0 as Any } ?? NSNull(),
            ]
            let datos = try JSONSerialization.data(withJSONObject: objeto)
            return try JSONDecoder().decode(MotorCatalogo.self, from: datos)
        }

        @Test("Cada situación tiene su palabra en los tres idiomas, y no depende del texto del servicio")
        func situacionEnCadaIdioma() throws {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            var palabras: Set<String> = []
            for codigo in ["es", "en", "zh-Hans"] {
                Self.activar(codigo)
                for situacion in [SituacionMotor.enUso, .instalado, .actualizacion, .noInstalado, .problema] {
                    palabras.insert(situacion.texto)
                }
            }
            #expect(palabras.count == 15)
        }

        @Test("La medida se dice entera en en y zh-Hans")
        func medidaDichaEnCadaIdioma() {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for (codigo, audio, video) in [("en", "0.5 s per second of audio", "1.2 s per second of video"),
                                           ("zh-Hans", "每秒音频 0.5 s", "每秒视频 1.2 s")] {
                Self.activar(codigo)
                #expect(MedidaDicha(0.5, metrica: "rtf", unidad: "s de cálculo por s de audio").texto == audio)
                #expect(MedidaDicha(1.2, metrica: "segundos_por_segundo_de_video", unidad: "s/s").texto == video)
            }
        }

        @Test("etiquetaMetrica e instalado comparan la clave cruda en en y zh-Hans")
        func etiquetaMetricaEInstalado() throws {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for codigo in ["en", "zh-Hans"] {
                Self.activar(codigo)
                let esIngles = codigo == "en"
                #expect(FilaMotor.etiquetaMetrica("acierto") == (esIngles ? "hit rate" : "命中率"))
                #expect(FilaMotor.etiquetaMetrica("gaussianos") == (esIngles ? "Gaussians" : "高斯点"))
                let instalado = try Self.motor(estado: "instalado")
                let noInstalado = try Self.motor(estado: "sin instalar")
                let alDia = try Self.motor(estado: "al día")
                #expect(MotorPorModalidad.instalado(instalado))
                #expect(!MotorPorModalidad.instalado(noInstalado))
                #expect(MotorPorModalidad.instalado(alDia))
            }
        }

        @Test("Perfiles presenta el origen y los presets en el idioma activo")
        func perfilesOrigenYPreset() {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for codigo in ["en", "zh-Hans"] {
                Self.activar(codigo)
                let esIngles = codigo == "en"
                #expect(PresentacionPerfiles.valores(origen: "recomendado") == (esIngles ? "starting values" : "初始值"))
                #expect(PresentacionPerfiles.valores(origen: "medido") == (esIngles ? "measured values" : "测量值"))
                #expect(PresentacionPerfiles.valores(origen: "editado") == (esIngles ? "edited values" : "编辑值"))
                #expect(PresentacionPerfiles.preset("preciso") == (esIngles ? "Precise" : "精确"))
                #expect(PresentacionPerfiles.valores(origen: "preciso") == (esIngles ? "values of the Precise preset" : "“精确”预设的值"))
                #expect(PresentacionPerfiles.preset("Recomendado") == (esIngles ? "Starting values" : "初始值"))
            }
        }

        @Test("La ficha y el catálogo dicen «sin dato» una sola vez y en el idioma activo")
        func licenciaSinDatoYCatalogo() throws {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for codigo in ["en", "zh-Hans"] {
                Self.activar(codigo)
                let esIngles = codigo == "en"
                let sinDato = esIngles ? "No data" : "无数据"
                for valor in ["No informado", "Sin dato", ""] {
                    let ficha = PresentacionMetadatosFicha.licencia(valor, fuente: "Permisos Civitai")
                    #expect(ficha.texto == sinDato)
                    #expect(ficha.procedencia == nil)
                }
                let conLicencia = PresentacionMetadatosFicha.licencia("MIT", fuente: "Hugging Face")
                #expect(conLicencia.texto == "MIT")
                #expect(conLicencia.procedencia == "Hugging Face")

                let respuestaHF = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
                let itemHF = try #require(respuestaHF.items.first)
                #expect(PresentacionCatalogo.licenciaOpcional(itemHF) == "apache-2.0")
                #expect(PresentacionCatalogo.licencia(itemHF) == "apache-2.0")

                var objeto = try Fixture.objeto("hf_buscar_exito")
                var items = try #require(objeto["items"] as? [[String: Any]])
                items[0]["licencia_hf"] = NSNull()
                items[0]["permisos_civitai"] = NSNull()
                objeto["items"] = items
                let datos = try Fixture.datos(objeto)
                let sinLicencia = try #require(
                    JSONDecoder().decode(RespuestaExplorar.self, from: datos).items.first)
                #expect(PresentacionCatalogo.licenciaOpcional(sinLicencia) == nil)
                #expect(PresentacionCatalogo.licencia(sinLicencia) == sinDato)
                let detalleSinLicencia = FilaCatalogo.detalleCompleto(sinLicencia, proveedor: .civitai)
                #expect(!detalleSinLicencia.contains(sinDato))

                let respuestaCivitai = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar_exito")
                let civitai = try #require(respuestaCivitai.items.first)
                let permisos = esIngles ? "Commercial use: Image, RentCivit, Rent, Sell, SellMerge"
                                        : "商业用途：Image, RentCivit, Rent, Sell, SellMerge"
                #expect(PresentacionCatalogo.licenciaOpcional(civitai) == permisos)
                #expect(PresentacionCatalogo.licencia(civitai) == permisos)
                let detalleCivitai = FilaCatalogo.detalleCompleto(civitai, proveedor: .civitai)
                #expect(detalleCivitai.contains(esIngles ? "Commercial use: Image" : "商业用途：Image"))
            }
        }

        @Test("La tabla de Motores compara datos crudos y no duplica el estado en el tooltip")
        func tablaMotoresConDatosCrudos() throws {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for codigo in ["en", "zh-Hans"] {
                Self.activar(codigo)
                let esIngles = codigo == "en"

                let motorActualizacion = try Self.motor(estado: "al día", versionInstalada: "b13050", versionDisponible: "b13050")
                let filaActualizacion = FilaMotor(motorActualizacion, simulandoActualizacion: true)
                let presentacionActualizacion = filaActualizacion.presentacionEstado()
                #expect(presentacionActualizacion.usaInsignia)
                let ayudaActualizacion = ListaMotores.ayudaEstado(filaActualizacion, presentacionActualizacion)
                let textoActualizacion = try #require(filaActualizacion.textoActualizacion)
                #expect(ayudaActualizacion.contains(textoActualizacion))

                let motorInstalado = try Self.motor(estado: "instalado", versionInstalada: "b13050")
                let filaInstalada = FilaMotor(motorInstalado)
                let presentacionInstalada = filaInstalada.presentacionEstado()
                #expect(presentacionInstalada.texto == (esIngles ? "Installed" : "已安装"))
                #expect(ListaMotores.ayudaEstado(filaInstalada, presentacionInstalada) == presentacionInstalada.texto)

                let motorRespaldo = try Self.motor(estado: "al día", versionInstalada: "b13051", versionDisponible: "b13051")
                let filaRespaldo = FilaMotor(motorRespaldo, simulandoRespaldo: true)
                #expect(filaRespaldo.versionRespaldo == "b13050")
                let presentacionRespaldo = filaRespaldo.presentacionEstado()
                #expect(presentacionRespaldo.texto == (esIngles ? "Installed" : "已安装"))
                #expect(presentacionRespaldo.tono == .activo)
                #expect(presentacionRespaldo.icono == .aplicado)
            }
        }

        @Test("Las cargas de la zona 02b fijan su forma de esqueleto y no dependen del texto localizado")
        func esqueletosConFormaExplicita() throws {
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            for codigo in ["en", "zh-Hans"] {
                Self.activar(codigo)
                let esIngles = codigo == "en"
                let titulo = TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.026")
                #expect(titulo == (esIngles ? "the model profiles" : "模型配置档"))
            }
            let raiz = Self.raizApp.appendingPathComponent("Sources/GestorModelos")
            let enumerador = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
            var llamadas = 0
            var sinForma: [String] = []
            for case let archivo as URL in enumerador where archivo.pathExtension == "swift" {
                let texto = try String(contentsOf: archivo, encoding: .utf8)
                var resto = texto[...]
                while let inicio = resto.range(of: "EstadoCargando(") {
                    var cursor = inicio.upperBound
                    var nivel = 1
                    while cursor < resto.endIndex, nivel > 0 {
                        let caracter = resto[cursor]
                        if caracter == "(" { nivel += 1 }
                        else if caracter == ")" { nivel -= 1 }
                        cursor = resto.index(after: cursor)
                    }
                    let llamada = String(resto[inicio.lowerBound..<cursor])
                    if llamada.contains("TextosZona02b") {
                        llamadas += 1
                        if !llamada.contains("forma:") {
                            sinForma.append("\(archivo.lastPathComponent): \(llamada.replacingOccurrences(of: "\n", with: " "))")
                        }
                    }
                    resto = resto[cursor...]
                }
            }
            #expect(llamadas >= 10)
            #expect(sinForma.isEmpty, "\(sinForma.prefix(4))")
        }
    }
}
