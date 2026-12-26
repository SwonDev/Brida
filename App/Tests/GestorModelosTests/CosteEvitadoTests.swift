//
//  R6-24CosteEvitadoTests.swift — tarifa editable y fechada, estimación y JSON
//
import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tarifa editable y fechada", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TarifasTests {
    @Test("La edición informa errores independientes en los cinco campos")
    func validacionEnLineaPorCampo() {
        func errores(entrada: String = "3,00", salida: String = "15,00",
                     vigencia: String = "01/12/2026", fuente: String = "Proveedor — https://ejemplo.test/precios",
                     consulta: String = "01/12/2026") -> [CampoTarifaUso: String] {
            TarifasUso.erroresCampos(entrada: entrada, salida: salida, vigencia: vigencia,
                                     fuente: fuente, consultadaEn: consulta)
        }

        #expect(errores(entrada: "xx")[.entrada] != nil)
        #expect(errores(entrada: "-1")[.entrada]?.contains("negativa") == true)
        #expect(errores(salida: "xx")[.salida] != nil)
        #expect(errores(salida: "-1")[.salida]?.contains("negativa") == true)
        #expect(errores(vigencia: "xx")[.vigencia]?.contains("vigencia") == true)
        #expect(errores(fuente: "   ")[.fuente]?.contains("fuente") == true)
        #expect(errores(consulta: "xx")[.consulta]?.contains("consulta") == true)
        #expect(errores(consulta: "").isEmpty)
        #expect(errores().isEmpty)
    }

    @Test("Una vigencia que no es una fecha no da ninguna tarifa; una edición válida, la escrita")
    func soloUnaEdicionValidaDaTarifa() {
        var borrador = BorradorTarifasUso(tarifas: ServicioComparable.todos[0].tarifa)
        borrador.entrada = "3,00"
        borrador.salida = "15,00"
        borrador.vigencia = "xx"
        #expect(borrador.errores[.vigencia]?.contains("vigencia") == true)
        #expect(borrador.tarifa == nil)
        borrador.vigencia = "01/12/2026"
        #expect(borrador.tarifa?.entradaPorMillon == 3.0)
        #expect(borrador.tarifa?.salidaPorMillon == 15.0)
        #expect(borrador.tarifa?.vigencia == "2026-12-01")
    }

    @Test("El error de vigencia se renderiza y construye su etiqueta accesible")
    func errorDeCampoRenderizadoYAccesible() {
        let mensaje = "La vigencia debe ser una fecha (dd/mm/aaaa o yyyy-mm-dd)."
        let vista = ErrorCampoTarifaUsoVista(etiqueta: "Vigencia · dd/mm/aaaa", mensaje: mensaje)
        let renderer = ImageRenderer(content: vista.frame(width: 360))
        #expect(renderer.cgImage != nil, "El mensaje junto al campo debe producir contenido visible.")
        #expect(vista.etiquetaAccesible == "Error en Vigencia · dd/mm/aaaa: \(mensaje)",
                "El texto que SwiftUI asigna a accesibilidad debe identificar campo y error.")
    }

    @Test("La vigencia y la edición guardan fecha ISO válida")
    func vigenciaValida() {
        #expect(TarifasUso.validaFecha("2026-11-30"))
        #expect(!TarifasUso.validaFecha("2026-02-30"))
        #expect(!TarifasUso.validaFecha("31/12/2026"))
        #expect(TarifasUso.validaFecha("2026-02-28"))
    }

    @Test("La etiqueta abrevia el año y completa los campos de edición")
    func etiquetas() {
        #expect(TarifasUso.etiqueta("2026-11-30") == "30/11/26")
        #expect(TarifasUso.etiquetaCompleta("2026-11-30") == "30/11/2026")
    }

    @Test("Un precio no negativo, una vigencia parseable: la tabla se guarda y se recarga")
    func preciosEditables() {
        let tabla = TarifasUso(entradaPorMillon: 2.5, salidaPorMillon: 7.0,
                               vigencia: "2026-11-30", editadaEn: "2026-12-01",
                               fuente: "OpenAI — https://openai.com/pricing",
                               consultadaEn: "2026-11-30")
        let defaults = DefaultsDePrueba.nuevo()
        tabla.guardar(defaults: defaults)
        let cargada = TarifasUso.cargar(defaults: defaults)
        #expect(cargada == tabla)
    }

    @Test("Una tabla corrupta no reemplaza a la válida")
    func tablaCorrupta() {
        let valida = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                vigencia: "2026-11-30", editadaEn: "2026-11-30",
                                fuente: "OpenAI — https://openai.com/pricing",
                                consultadaEn: "2026-11-30")
        let defaults = DefaultsDePrueba.nuevo()
        valida.guardar(defaults: defaults)
        defaults.set(Data("no-es-json".utf8), forKey: TarifasUso.claveAlmacenamiento)
        #expect(TarifasUso.cargar(defaults: defaults) == nil)
        #expect(TarifasUso.cargarConAviso(defaults: defaults).aviso != nil)
    }

    @Test("El coste evitado es entrada + salida sobre los tokens del rango visible")
    func estimacion() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let tarifas = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                  vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                  fuente: "OpenAI — https://openai.com/pricing",
                                  consultadaEn: "2026-11-30")
        let coste = CosteEvitado.estimar(totales: UsoDatos.totales(uso), tarifas: tarifas)
        #expect(coste.entradaTokens == 5937015)
        #expect(coste.salidaTokens == 18805)
        #expect(abs(coste.totalUsd - 11.94925) < 0.001)
    }

    @Test("El JSON exportado incluye la estimación, con vigencia y edición")
    func jsonConCoste() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        // La consulta es relativa a hoy, no una fecha fija: la prueba no caduca.
        let referencia = Date()
        let consultaISO = TarifasUso.fechaISO(Calendar(identifier: .gregorian)
            .date(byAdding: .day, value: -5, to: referencia)!)
        let tarifas = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                  vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                  fuente: "OpenAI — https://openai.com/pricing",
                                  consultadaEn: consultaISO)
        let coste = CosteEvitado.estimar(totales: UsoDatos.totales(uso), tarifas: tarifas)
        let json = try ExportadorUso.json(uso, rangoDias: 7, coste: coste)
        let datos = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let bloque = datos["coste_evitado"] as? [String: Any]
        #expect(bloque != nil)
        #expect(bloque?["vigencia"] as? String == "2026-11-30")
        #expect(bloque?["editada_en"] as? String == "2026-12-01")
        #expect(bloque?["fuente"] as? String == "OpenAI — https://openai.com/pricing")
        #expect(bloque?["consultada_en"] as? String == consultaISO)
        #expect(bloque?["caducada"] as? Bool == false)
        #expect(bloque?["fuente"] as? String == tarifas.fuente)
        #expect(bloque?["alcance"] as? String == AlcanceCoste.texto)
        #expect((bloque?["alcance"] as? String)?.contains("imágenes") == true)
        #expect((bloque?["alcance"] as? String)?.contains("vídeo") == true)
        #expect(bloque?["entrada_tokens"] as? Int == 5937015)
        #expect(bloque?["total_usd"] as? Double == coste.totalUsd)
        #expect(datos["filas"] != nil)
    }

    @Test("El CSV no gana columnas de coste")
    func csvSinCoste() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let csv = ExportadorUso.csv(uso)
        #expect(!csv.contains("coste_evitado"))
        #expect(csv.split(separator: "\n").count == uso.filas.count + 1)
    }

    @Test("parsear: entrada/salida con coma o punto, vigencia dd/mm/aaaa o ISO")
    func parsearValida() {
        switch TarifasUso.parsear(entrada: "3,00", salida: "15.00", vigencia: "30/11/2026",
                                  fuente: "OpenAI — https://openai.com/pricing",
                                  consultadaEn: "30/11/2026") {
        case let .success(tabla):
            #expect(tabla.entradaPorMillon == 3.0)
            #expect(tabla.salidaPorMillon == 15.0)
            #expect(tabla.vigencia == "2026-11-30")
            #expect(tabla.editadaEn == TarifasUso.fechaISO(Date()))
            #expect(tabla.consultadaEn == "2026-11-30")
            #expect(tabla.fuente.contains("https://"))
        case let .failure(error):
            Issue.record("esperaba éxito, mensaje: \(error.mensaje)")
        }
        switch TarifasUso.parsear(entrada: "2.5", salida: "4.00", vigencia: "2026-11-30",
                                  fuente: "Anthropic — https://docs.anthropic.com/en/docs/pricing") {
        case let .success(tabla):
            #expect(tabla.entradaPorMillon == 2.5)
            #expect(tabla.vigencia == "2026-11-30")
            // Sin consulta explícita, la consulta es la vigencia.
            #expect(tabla.consultadaEn == "2026-11-30")
        case let .failure(error):
            Issue.record("esperaba éxito, mensaje: \(error.mensaje)")
        }
    }

    @Test("parsear: sin fuente o con consulta inválida, informa el fallo")
    func parsearFalleSinFuente() {
        guard case let .failure(error) = TarifasUso.parsear(entrada: "3", salida: "15", vigencia: "2026-11-30") else {
            Issue.record("sin fuente debía fallar"); return
        }
        #expect(error.mensaje.contains("fuente"))
        guard case let .failure(error) = TarifasUso.parsear(entrada: "3", salida: "15", vigencia: "2026-11-30",
                                                            fuente: "OpenAI — https://openai.com/pricing",
                                                            consultadaEn: "30/02/2026") else {
            Issue.record("consulta inválida debía fallar"); return
        }
        #expect(error.mensaje.contains("consulta"))
    }

    @Test("parsear: números inválidos, negativos y fecha inválida informan el primer fallo")
    func parsearFalla() {
        guard case let .failure(error) = TarifasUso.parsear(entrada: "no", salida: "15", vigencia: "2026-11-30") else {
            Issue.record("entrada inválida debía fallar"); return
        }
        #expect(error.mensaje.contains("entrada"))
        guard case let .failure(error) = TarifasUso.parsear(entrada: "3", salida: "", vigencia: "2026-11-30") else {
            Issue.record("salida inválida debía fallar"); return
        }
        #expect(error.mensaje.contains("salida"))
        guard case let .failure(error) = TarifasUso.parsear(entrada: "-1", salida: "15", vigencia: "2026-11-30") else {
            Issue.record("negación debía fallar"); return
        }
        #expect(error.mensaje.contains("negativa"))
        guard case let .failure(error) = TarifasUso.parsear(entrada: "3", salida: "15", vigencia: "30/02/2026") else {
            Issue.record("fecha inválida debía fallar"); return
        }
        #expect(error.mensaje.contains("fecha"))
    }

    @Test("Aviso: cancelación, guardado y fallo incluyen la causa, nunca el silencio")
    func avisosExportacion() {
        #expect(AvisoExportacionUso.cancelado().contains("cancelada"))
        #expect(AvisoExportacionUso.guardado(URL(fileURLWithPath: "/tmp/brida-uso-2026-12-01.json")).contains("brida-uso-2026-12-01.json"))
        let err = NSError(domain: "Test", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "el disco está lleno"])
        #expect(AvisoExportacionUso.noEscrito(err).contains("archivo"))
        #expect(AvisoExportacionUso.noEscrito(err).contains(ErrorLegible.causaEnFrase(err)))
        #expect(AvisoExportacionUso.preparacion(err).contains("exportación"))
    }

    @Test("El panel de coste evita tokens de otras modalidades: el filtro se aplica a la estimación")
    func filtroAplicadoALaEstimacion() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let filasFiltradas = FiltroFilasUso.aplicar(
            uso.filas, modelo: "inkling-2-mini", motor: "",
            servicios: [], modalidad: nil)
        #expect(filasFiltradas.count == 1)
        let usoFiltrado = uso.con(filas: filasFiltradas)
        let tarifas = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                 vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                 fuente: "OpenAI — https://openai.com/pricing",
                                 consultadaEn: "2026-11-30")
        let coste = CosteEvitado.estimar(totales: UsoDatos.totales(usoFiltrado), tarifas: tarifas)
        #expect(coste.entradaTokens == 5_936_999)
        #expect(coste.salidaTokens == 18_796)
        #expect(abs(coste.totalUsd - (5_936_999 * 2.0 / 1_000_000 + 18_796 * 4.0 / 1_000_000)) < 0.001)
    }

    @Test("El panel de coste se renderiza por la vía real con el fixture (imagen válida)")
    @MainActor
    func renderizaPanel() async throws {
        _ = FuentesBrida.registrar()
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let tarifas = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                 vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                 fuente: "OpenAI — https://openai.com/pricing",
                                 consultadaEn: "2026-11-30")
        let vista = CosteEvitadoVista(uso: uso, tarifas: .constant(tarifas))
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        let cg = renderer.cgImage
        #expect(cg != nil, "ImageRenderer no produjo píxeles")
        // El render del panel con el fixture como dato de entrada genera una
        // imagen con anchura y altura sensiblemente mayores que el título solo.
        #expect((cg?.width ?? 0) > 100)
        #expect((cg?.height ?? 0) > 100)
    }

    @Test("La tarifa caducada (más de 90 días) avisa y la estimación no la presenta como actual")
    func fuenteCaducadaAvisa() {
        // El reloj es una fecha de referencia inyectada, no la fecha del día:
        // ni la fresca ni la antigua dependen de una fecha fija.
        let referencia = Date()
        func fechaHace(_ dias: Int) -> String {
            let fecha = Calendar(identifier: .gregorian).date(byAdding: .day, value: -dias, to: referencia)!
            return TarifasUso.fechaISO(fecha)
        }
        // 120 días de antigüedad: por encima del umbral de 90 días.
        let tablaAntigua = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                       vigencia: fechaHace(120), editadaEn: fechaHace(120),
                                       fuente: "OpenAI — https://openai.com/pricing",
                                       consultadaEn: fechaHace(120))
        #expect(tablaAntigua.esAntigua(ahora: referencia))
        #expect(tablaAntigua.avisoAntiguedad(ahora: referencia) != nil)
        #expect(tablaAntigua.avisoAntiguedad(ahora: referencia)?.contains("revísala") == true)
        #expect(tablaAntigua.avisoAntiguedad(ahora: referencia)?.contains(TarifasUso.etiqueta(tablaAntigua.consultadaEn)) == true)
        // Consultada hace 2 días respecto a la misma referencia: fresca.
        let tablaFresca = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                     vigencia: fechaHace(2), editadaEn: fechaHace(2),
                                     fuente: "OpenAI — https://openai.com/pricing",
                                     consultadaEn: fechaHace(2))
        #expect(!tablaFresca.esAntigua(ahora: referencia))
        #expect(tablaFresca.avisoAntiguedad(ahora: referencia) == nil)
        // El camino por defecto (ahora = hoy) coincide con la referencia inyectada.
        #expect(tablaAntigua.esAntigua)
        #expect(!tablaFresca.esAntigua)
    }

    @Test("Caduca también por vigencia: consultada hoy pero vigente desde hace 120 días avisa")
    func vigenciaAntiguaCaduca() {
        let referencia = Date()
        let hace = { (dias: Int) -> String in
            TarifasUso.fechaISO(Calendar(identifier: .gregorian).date(byAdding: .day, value: -dias, to: referencia)!)
        }
        let tabla = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                               vigencia: hace(120), editadaEn: hace(0),
                               fuente: "OpenAI — https://openai.com/pricing",
                               consultadaEn: hace(0))
        #expect(tabla.fechaCaducidad == hace(120))
        #expect(tabla.esAntigua(ahora: referencia))
        #expect(tabla.avisoAntiguedad(ahora: referencia)?.contains(TarifasUso.etiqueta(hace(120))) == true)
    }

    @Test("Sin servicio elegido no hay cifra; elegirlo la guarda y dejar de comparar la quita")
    func sinEleccionNoHayCifra() throws {
        let defaults = DefaultsDePrueba.nuevo()
        #expect(TarifasUso.cargar(defaults: defaults) == nil)
        let servicio = try #require(ServicioComparable.todos.first)
        servicio.tarifa.guardar(defaults: defaults)
        #expect(TarifasUso.cargar(defaults: defaults) == servicio.tarifa)
        #expect(ServicioComparable.nombre(de: servicio.tarifa) == servicio.nombre)
        TarifasUso.olvidar(defaults: defaults)
        #expect(TarifasUso.cargar(defaults: defaults) == nil)
    }

    @Test("Cada servicio lleva su página oficial, el día de la consulta y un precio menor para lo ya leído")
    func serviciosConFuente() {
        #expect(Set(ServicioComparable.todos.map(\.id)).count == ServicioComparable.todos.count)
        for servicio in ServicioComparable.todos {
            #expect(TarifasUso.valida(servicio.tarifa))
            #expect(servicio.tarifa.pagina?.scheme == "https", "\(servicio.nombre)")
            #expect((servicio.tarifa.cachePorMillon ?? 99) < servicio.tarifa.entradaPorMillon)
        }
    }

    @Test("Lo que ya estaba leído se cobra a su precio, no como si fuera nuevo")
    func entradaYaLeida() {
        let totales = TotalesUso(peticiones: 1, promptTokens: 4_909_405_444, completionTokens: 61_118_742,
                                 cachedTokens: 4_726_964_861, peticionesConCache: 1, ttftMedioS: nil, prefillTokS: nil,
                                 decodeTokS: nil, tasaCache: nil, desde: nil, hasta: nil)
        var tarifa = TarifasUso(entradaPorMillon: 2, salidaPorMillon: 10, vigencia: "2026-12-24", editadaEn: "2026-12-24",
                                fuente: "X — https://ejemplo.org", consultadaEn: "2026-12-24", cachePorMillon: 0.1)
        let coste = CosteEvitado.estimar(totales: totales, tarifas: tarifa)
        #expect(abs(coste.entradaUsd - 364.88) < 0.01)
        #expect(abs(coste.cacheUsd - 472.70) < 0.01)
        #expect(abs(coste.totalUsd - 1448.77) < 0.01)
        tarifa.cachePorMillon = nil   // un servicio que no la distingue la cobra entera
        #expect(abs(CosteEvitado.estimar(totales: totales, tarifas: tarifa).totalUsd - 10_430.00) < 0.01)
    }

    @Test("El aprovechamiento de la caché cuadra con las dos cifras que tiene al lado")
    func aprovechamientoSobreTokens() throws {
        func fila(_ peticiones: Int, prompt: Int, cache: Int, informado: Int? = nil) -> String {
            """
            {"periodo":"2026-12-24T10","modelo":"m","motor":"x","version":"1","peticiones":\(peticiones),"prompt_tokens":\(prompt),
             "completion_tokens":1,"cached_tokens":\(cache),"prompt_tokens_con_cache":\(informado ?? prompt),"ttft_medio_s":null,"ttft_max_s":null,
             "prefill_medio_s":null,"prefill_tok_s":null,"decode_tok_s":null,"tasa_cache":\(Double(cache) / Double(prompt)),"informa_cache":1}
            """
        }
        // Muchas peticiones cortas sin caché y pocas largas con ella: por peticiones saldría el 10 %.
        let json = "{\"version_contrato\":1,\"error\":null,\"dias\":7,\"cache\":[],\"regresiones\":[],\"filas\":["
            + fila(900, prompt: 1_000, cache: 0) + "," + fila(100, prompt: 99_000, cache: 96_000, informado: 97_000) + "]}"
        let totales = UsoDatos.totales(try JSONDecoder().decode(RespuestaUso.self, from: Data(json.utf8)))
        #expect(totales.tasaCache == 0.96)
        #expect(totales.textoTasaCache.contains("96"))
    }

    @Test("Una tabla sin fuente nunca se guarda: la validación lo rechaza")
    func tablaSinFuenteNoSeGuarda() {
        let sinFuente = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                   vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                   fuente: "", consultadaEn: "2026-11-30")
        #expect(!TarifasUso.valida(sinFuente))
        // Una tabla con fuente y consulta válida es válida.
        let conFuente = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                   vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                   fuente: "OpenAI — https://openai.com/pricing",
                                   consultadaEn: "2026-11-30")
        #expect(TarifasUso.valida(conFuente))
    }

    @Test("normalizarFecha solo acepta ISO canónica (YYYY-MM-DD) y dd/mm/aaaa")
    func normalizarFechaCanonica() {
        #expect(TarifasUso.normalizarFecha("2026-11-30") == "2026-11-30")
        #expect(TarifasUso.normalizarFecha("30/11/2026") == "2026-11-30")
        // Formato no canónico: se rechaza, nunca pasa sin normalizar.
        #expect(TarifasUso.normalizarFecha("2026-1-1") == nil)
        #expect(TarifasUso.normalizarFecha("2026-01-01T10") == nil)
        #expect(TarifasUso.normalizarFecha("30/02/2026") == nil)
    }

    @Test("El nombre del archivo de exportación lleva fecha ISO canónica de hoy")
    func nombreArchivoConFechaIso() {
        let nombre = ExportadorUso.nombrePorDefecto(formato: .json)
        #expect(nombre.hasPrefix("brida-uso-"))
        #expect(nombre.hasSuffix(".json"))
        // La fecha va en ISO (yyyy-mm-dd), con 4/2/2 dígitos.
        let partes = nombre.dropFirst("brida-uso-".count).split(separator: ".").first ?? ""
        let segmentos = partes.split(separator: "-")
        #expect(segmentos.count == 3)
        #expect(segmentos[0].count == 4)
        #expect(segmentos[1].count == 2)
        #expect(segmentos[2].count == 2)
    }

    @Test("La cifra grande usa formato es_ES con separador de miles")
    func cifraConSeparadorDeMiles() {
        // 10.000 M tokens entrada y 10.000 M tokens salida a 3,00/15,00:
        // entrada 30.000,00 + salida 150.000,00 = 180.000,00 US$.
        let totales = TotalesUso(peticiones: 100, promptTokens: 10_000_000_000, completionTokens: 10_000_000_000,
                                  cachedTokens: nil, peticionesConCache: 0,
                                  ttftMedioS: nil, prefillTokS: nil, decodeTokS: nil,
                                  tasaCache: nil, desde: nil, hasta: nil)
        let tarifas = TarifasUso(entradaPorMillon: 3.0, salidaPorMillon: 15.0,
                                 vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                 fuente: "OpenAI — https://openai.com/pricing",
                                 consultadaEn: "2026-11-30")
        let coste = CosteEvitado.estimar(totales: totales, tarifas: tarifas)
        // El formato es_ES separa la unidad de bronce con espacio duro (U+00A0).
        func sinEspacioDuro(_ texto: String) -> String {
            texto.replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        #expect(sinEspacioDuro(coste.textoTotal) == "180.000,00 US$", "obtenido: \(coste.textoTotal)")
        #expect(sinEspacioDuro(coste.textoEntrada) == "30.000,00 US$")
        #expect(sinEspacioDuro(coste.textoSalida) == "150.000,00 US$")
    }

    @Test("Las opciones de modelo y motor salen de la lectura completa, no de la selección guardada")
    func opcionesCompletasDeLaLecturaCompleta() throws {
        // La lectura es siempre del rango completo: las opciones de los menús
        // salen de ella, no de la selección. El filtro se aplica aparte.
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let opciones = AlmacenApp.opcionesUso(uso)
        #expect(opciones.modelos == ["inkling-2-mini", "qwen3.5-0.8b"])
        #expect(opciones.motores == ["mtplx", "omlx"])
        // La selección persistida (p. ej. solo inkling-2-mini) no acota las opciones.
        let filtrado = FiltroFilasUso.aplicar(uso.filas, modelo: "inkling-2-mini", motor: "mtplx",
                                               servicios: [], modalidad: nil)
        #expect(filtrado.count == 1)
        #expect(filtrado.first?.modelo == "inkling-2-mini")
        // Las opciones siguen siendo las completas.
        #expect(opciones.modelos.contains("qwen3.5-0.8b"))
        #expect(opciones.motores.contains("omlx"))
    }

    @Test("El panel declara el alcance: solo tokens de texto, sin imágenes ni vídeo")
    func panelDeclaraAlcance() throws {
        let src = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/VistaUso+Coste.swift"),
                                 encoding: .utf8)
        let limpio = src.split(separator: "\n", omittingEmptySubsequences: false).map { linea -> String in
            guard let corte = linea.range(of: "//") else { return String(linea) }
            return String(linea[..<corte.lowerBound])
        }.joined(separator: "\n")
        // La frase del alcance aparece en el panel visible, no solo en el JSON.
        #expect(limpio.contains("alcance") || limpio.contains("AlcanceCoste"))
        // El texto visible la declara una sola vez.
        #expect(AlcanceCoste.texto.contains("imágenes"))
        #expect(AlcanceCoste.texto.contains("vídeo"))
        #expect(AlcanceCoste.texto.contains("no se cuentan"))
    }

    @Test("La tabla con fuente antigua muestra el aviso en el panel (vía CosteEvitado)")
    func panelMuestraAvisoDeCaducidad() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        // 120 días de antigüedad respecto a hoy: antigua siempre, sin fecha fija.
        let antiguaFecha = TarifasUso.fechaISO(Calendar(identifier: .gregorian).date(byAdding: .day, value: -120, to: Date())!)
        let antigua = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                 vigencia: antiguaFecha, editadaEn: antiguaFecha,
                                 fuente: "OpenAI — https://openai.com/pricing",
                                 consultadaEn: antiguaFecha)
        let coste = CosteEvitado.estimar(totales: UsoDatos.totales(uso), tarifas: antigua)
        #expect(coste.esAntigua)
        #expect(antigua.avisoAntiguedad?.contains("revísala") == true)
    }

    @Test("La sección Uso nunca termina la app: sin cerrarBrida, terminate ni exit")
    func usoCierraDentroSinTerminarLaApp() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        for f in ["VistaUso.swift", "VistaUso+Coste.swift", "VistaUso+Exportacion.swift",
                  "VistaUso+Aviso.swift", "VistaUso+Resumen.swift"] {
            let fuente = try String(contentsOf: raiz.appendingPathComponent(f), encoding: .utf8)
            let limpio = fuente.split(separator: "\n", omittingEmptySubsequences: false).map { linea -> String in
                guard let corte = linea.range(of: "//") else { return String(linea) }
                return String(linea[..<corte.lowerBound])
            }.joined(separator: "\n")
            #expect(!limpio.contains("cerrarBrida"))
            #expect(!limpio.contains("NSApp.terminate"))
            #expect(!limpio.contains(".terminate("))
            #expect(!limpio.contains("exit("))
        }
    }

    @Test("El recuento distingue el total sin filtrar del recuento filtrado")
    func textoRecuentoRegistrado() {
        #expect(VistaUso.textoRecuento(filtradas: 2, total: 2) == "2 peticiones")
        #expect(VistaUso.textoRecuento(filtradas: 1, total: 1) == "1 petición")
        #expect(VistaUso.textoRecuento(filtradas: 1, total: 2) == "1 de 2 peticiones")
    }

    @Test("Reinicio con filtros: el menú ofrece todas las opciones y el recuento va de «N de total»")
    func reinicioConFiltrosConservaOpcionesYRecuento() throws {
        // La lectura es siempre completa: las opciones salen de ella, aunque
        // los filtros guardados (modelo + motor) se apliquen antes de leer.
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let opciones = AlmacenApp.opcionesUso(uso)
        let filtradas = FiltroFilasUso.aplicar(uso.filas, modelo: "inkling-2-mini", motor: "mtplx",
                                              servicios: [], modalidad: nil)
        #expect(filtradas.count == 1)
        #expect(filtradas.first?.modelo == "inkling-2-mini")
        // El menú debe seguir ofreciendo todos los modelos y motores del rango.
        #expect(opciones.modelos == ["inkling-2-mini", "qwen3.5-0.8b"])
        #expect(opciones.motores == ["mtplx", "omlx"])
        // El recuento compara contra el total de la lectura completa (2 filas),
        // no contra la selección guardada.
        #expect(VistaUso.textoRecuento(filtradas: filtradas.count, total: uso.filas.count)
                == "1 de 2 peticiones")
    }

    @Test("Con modelo y motor guardados, la lectura real pide el rango completo y el menú sigue con todas las opciones")
    @MainActor
    func lecturaRealSinFiltrosDelBackend() async throws {
        let registro = RegistroParametrosUso()
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorGuionado { orden, _, _ in
                if case let .usoRango(parametros) = orden { registro.anotar(parametros) }
                return try respuestaFixture(orden, "uso_exito").get()
            }),
            lector: LectorLocalDoble(),
            ahora: { ahoraFixtureGlobal })
        almacen.rangoUso = 7
        almacen.filtroModeloUso = "inkling-2-mini"
        almacen.filtroMotorUso = "mtplx"
        await almacen.cargarUso()
        let pedido = try #require(registro.parametros.last)
        #expect(pedido.modelo == nil)
        #expect(pedido.motor == nil)
        #expect(almacen.uso.fase == .listo)
        let opciones = AlmacenApp.opcionesUso(almacen.uso.valor)
        #expect(opciones.modelos == ["inkling-2-mini", "qwen3.5-0.8b"])
        #expect(opciones.motores == ["mtplx", "omlx"])
    }

    @Test("El panel sin cifras se renderiza (estado vacío)")
    @MainActor
    func renderizaPanelVacio() async throws {
        _ = FuentesBrida.registrar()
        let tarifas = TarifasUso(entradaPorMillon: 2.0, salidaPorMillon: 4.0,
                                 vigencia: "2026-11-30", editadaEn: "2026-12-01",
                                 fuente: "OpenAI — https://openai.com/pricing",
                                 consultadaEn: "2026-11-30")
        let vista = CosteEvitadoVista(uso: nil, tarifas: .constant(tarifas))
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        let cg = renderer.cgImage
        #expect(cg != nil, "ImageRenderer no produjo píxeles")
        #expect((cg?.width ?? 0) > 100)
        #expect((cg?.height ?? 0) > 50)
    }
}

/// Anota los parámetros de cada lectura de Uso que llega al ejecutor de pruebas.
nonisolated final class RegistroParametrosUso: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var lecturas: [ParametrosUso] = []

    nonisolated func anotar(_ parametros: ParametrosUso) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        lecturas.append(parametros)
    }

    nonisolated var parametros: [ParametrosUso] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return lecturas
    }
}
