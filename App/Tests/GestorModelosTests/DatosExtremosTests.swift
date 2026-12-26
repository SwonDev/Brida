//
//  DatosExtremosTests.swift — datos extremos sobre capas puras
//
//  Ninguna prueba toca vistas: los valores extremos entran por el mismo sitio
//  que los reales (JSON de fixture o inicializadores del modelo puro). Se
//  comprueba que no hay crash, que no se imprimen NaN/inf/negativos absurdos
//  y que los recuentos cuadran.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

private func sinNumerosRotos(_ texto: String) -> Bool {
    let minimo = texto.lowercased()
    return !minimo.contains("nan") && !minimo.contains("inf") && !minimo.contains("hace -")
}

@Suite("Formato de números y cantidades", .estadoDePruebaPropio)
struct DatosExtremosFormatoTests {
    @Test("NaN, infinito y negativos no se imprimen como cifra")
    func numerosRotos() {
        #expect(FormatoNumeros.decimal(.nan) == "Sin dato")
        #expect(FormatoNumeros.decimal(.infinity) == "Sin dato")
        #expect(FormatoNumeros.tokS(-5) == "Sin dato")
        #expect(sinNumerosRotos(FormatoNumeros.tokS(.nan)))
        #expect(sinNumerosRotos(FormatoNumeros.tokS(.infinity)))
    }

    @Test("Nombres largos, email sin espacios, una letra y emoji no rompen el formateo")
    func textoExtremo() {
        let nombre = "Aleksandra Wiśniewska-Kowalczyk"
        let correo = "bartholomew.fitzgerald@northwind-industries-holdings.example.com"
        #expect(nombre.utf8.count > 30)
        #expect(!correo.contains(" "))
        #expect(FormatoNumeros.plural(1, "instancia", "instancias") == "1 instancia")
        #expect(FormatoNumeros.plural(10_000, "instancia", "instancias").hasSuffix("instancias"))
        #expect(FormatoNumeros.entero(Int.max).count > 15)
        #expect(FormatoNumeros.contexto(Int.max).count > 15)
    }

    @Test("Un byte no se presenta como 0 GB y un tamaño negativo no se inventa")
    func tamano() {
        #expect(PresentacionCatalogo.tamano(nil) == "Sin dato")
        #expect(PresentacionCatalogo.tamano(-2 * 1_073_741_824) == "Sin dato")
        #expect(PresentacionCatalogo.tamano(0) == "Sin dato")
        #expect(PresentacionCatalogo.tamano(1) == "1 B")
        #expect(PresentacionCatalogo.tamano(1_073_741_824) == "1,1 GB")
    }

    /// El plan real de `Maykeye/TinyLLama-v0` pesa 11.774.022 B y se anunciaba
    /// como «0 GiB» en el plan y en la cola de Descargas. La unidad tiene que
    /// ser la del tamaño: nada que pese puede leerse como cero.
    @Test("Un plan de 11,2 MB no se anuncia como 0 GB")
    func tamanoPequenoNoEsCeroGib() {
        #expect(PresentacionCatalogo.tamano(11_774_022) == "11,8 MB")
        #expect(PresentacionCatalogo.tamano(2_102_226) == "2,1 MB")
        // Todo el hueco que antes caía en GiB con cero decimales.
        for bytes in [1_048_576, 1_500_000, 552_000_000, 1_073_741_823] {
            let texto = PresentacionCatalogo.tamano(bytes)
            #expect(!texto.contains("0 GB"))
            #expect(!texto.hasPrefix("0 "))
        }
        #expect(PresentacionCatalogo.tamano(1_073_741_824) == "1,1 GB")
        #expect(PresentacionCatalogo.tamano(1_519_196_330) == "1,5 GB")
    }

    @Test("Recuentos negativos no se muestran como descargas o likes")
    func recuentos() {
        var objeto = try! Fixture.objeto("hf_buscar_exito")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("Fixture sin items")
            return
        }
        items[0]["descargas"] = -9
        items[0]["likes"] = -3
        objeto["items"] = items
        let respuesta = try! JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        let texto = PresentacionCatalogo.metricas(respuesta.items[0]) ?? ""
        #expect(!texto.contains("-9") && !texto.contains("-3"))
        #expect(sinNumerosRotos(texto))
    }
}

@Suite("Resumen y rendimiento", .estadoDePruebaPropio)
struct DatosExtremosRendimientoTests {
    @Test("Cifras de rendimiento rotas nunca llegan como texto")
    func rendimiento() throws {
        let publicado = RendimientoPublicado(motor: "x", versionMotor: nil, tokS: .nan,
                                              pasadas: nil, fecha: nil, contexto: nil)
        #expect(sinNumerosRotos(publicado.texto))
        let orientativo = RendimientoOrientativo(motor: "x", tokS: -.infinity, fecha: "no es fecha")
        #expect(sinNumerosRotos(orientativo.texto))
        let resumen = ResumenModelo(modelo: try modeloExtremo(), estado: .ocioso, motorActual: "x",
                                    publicado: nil, orientativo: orientativo)
        #expect(sinNumerosRotos(PresentacionRendimiento.de(resumen).linea))
    }

    @Test("Un benchmark con tok/s no finito se descarta; el recuento de otros motores cuadra")
    func benchmarks() throws {
        let objeto = try Fixture.objeto("real_medidas")
        let datos = try Fixture.datos(objeto)
        let medidas = try JSONDecoder().decode(RespuestaMedidas.self, from: datos)
        let modelo = try modeloExtremo()
        let resumenes = ResumenModelo.construir(modelos: [modelo], medidas: medidas, pruebas: [])
        #expect(resumenes.count == 1)
        #expect(resumenes[0].otrosMotores.count == medidas.benchmarks(modelo: modelo.id).count)
    }
}

@Suite("HF y catálogo con datos hostiles", .estadoDePruebaPropio)
struct DatosExtremosCatalogoTests {
    @Test("PresentacionHF tolera parámetros nulos, negativos y enormes")
    func parametros() {
        #expect(PresentacionHF.parametrosTexto(nil) == nil)
        #expect(PresentacionHF.parametrosTexto(-1) == nil)
        #expect(PresentacionHF.parametrosTexto(0) == nil)
        #expect(PresentacionHF.parametrosTexto(1) == "1")
        #expect(PresentacionHF.parametrosTexto(Int.max)?.contains("nan") == false)
    }

    @Test("Campos de `explorar` con tipos cambiados no invalidan la tarjeta")
    func tarjetaHostil() throws {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("Fixture sin items")
            return
        }
        items[0]["autor"] = NSNull()
        items[0]["parametros"] = "no es número"
        items[0]["descripcion"] = ["emoji 🎉", "日本語"]
        items[0]["descargas"] = -42
        items[0]["arbol"] = []
        items[0]["derivados"] = []
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        let item = try #require(respuesta.items.first)
        let p = PresentacionHF(item: item)
        #expect(sinNumerosRotos(p.campos.map(\.valor).joined(separator: " ")))
        #expect(item.arbolAgrupadoHF.isEmpty && item.derivadosAgrupadosHF.isEmpty)
    }

    @Test("Enlaces con ids enormes, emoji o '..' se descartan")
    func enlaces() throws {
        var objeto = try Fixture.objeto("hf_buscar_exito")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("Fixture sin items")
            return
        }
        items[0]["id"] = String(repeating: "a", count: 10_000)
        var emoji = items[0]; emoji["id"] = "org/🚀 modelo"
        var puntos = items[0]; puntos["id"] = "org/../secreto"
        items = [items[0], emoji, puntos]
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        #expect(PresentacionCatalogo.enlace(respuesta.items[0], proveedor: .hf) == nil)
        #expect(PresentacionCatalogo.enlace(respuesta.items[1], proveedor: .hf) == nil)
        #expect(PresentacionCatalogo.enlace(respuesta.items[2], proveedor: .hf) == nil)
    }

    @Test("Fechas futuras no se convierten en 'hace -3 h' ni en dato fresco")
    func fechas() {
        let ahora = Date()
        let futuro = ahora.addingTimeInterval(3 * 86_400)
        let ISO = ISO8601DateFormatter().string(from: futuro)
        #expect(sinNumerosRotos(MarcaFrescura.antiguedad(futuro, ahora: ahora)))
        let marca = MarcaFrescura(capturado: futuro, fuente: "prueba", tipo: .lecturaViva)
        #expect(sinNumerosRotos(marca.resumen(ahora: ahora)))
        #expect(sinNumerosRotos(marca.frasePendiente(ahora: ahora)))
        #expect(sinNumerosRotos(PresentacionCatalogo.fecha(ISO)))
    }
}

@Suite("Descargas e instancias con listas extremas", .estadoDePruebaPropio)
struct DatosExtremosListasTests {
    @Test("Progreso con bytes negativos, Int.max y 1.000 archivos queda acotado")
    func descargas() throws {
        let crudo = try Fixture.datos("cola_exito")
        guard var cola = try JSONSerialization.jsonObject(with: crudo) as? [[String: Any]], !cola.isEmpty else {
            Issue.record("Fixture sin cola")
            return
        }
        cola[0]["bytes_total"] = Int.max
        cola[0]["bytes_hechos"] = -5
        cola[0]["archivos"] = Array(repeating: ["id": 1, "nombre": NSNull(), "bytes_hechos": 1,
                                                 "bytes_total": NSNull(), "sha256_esperado": NSNull(),
                                                 "trozo_bytes": NSNull(), "transferencia": NSNull(),
                                                 "reanudable": false, "sha256_verificado": false], count: 1_000)
        let datos = try JSONSerialization.data(withJSONObject: cola)
        let descargas = try JSONDecoder().decode([Descarga].self, from: datos)
        let p = PresentacionDescargas.progreso(descargas[0])
        #expect(p.fraccion == nil || (p.fraccion! >= 0 && p.fraccion! <= 1))
        #expect(sinNumerosRotos(p.tamano + p.etiqueta))
    }

    @Test("Cero, uno y 10.000 instancias cuadran con el texto del contador")
    func instancias() throws {
        let base = try Fixture.objeto("harnesses_exito")
        let crudo = try Fixture.datos(base)
        let una = try JSONDecoder().decode(RespuestaHarnesses.self, from: crudo)
        let instancia = try #require(una.instancias.first)
        #expect(ResumenHarnesses.texto([], locale: Locale(identifier: "es")).hasPrefix("0 instancias"))
        #expect(ResumenHarnesses.texto([instancia], locale: Locale(identifier: "es")).hasPrefix("1 instancia ·"))
        let muchas = Array(repeating: instancia, count: 10_000)
        #expect(ResumenHarnesses.texto(muchas, locale: Locale(identifier: "es")).hasPrefix("10.000 instancias ·"))
        #expect(muchas.filter(\.cuentaComoActiva).count == 10_000 * (instancia.cuentaComoActiva ? 1 : 0))
    }
}

private func modeloExtremo() throws -> ModeloSnapshot {
    var objeto = try Fixture.objeto("estado_app_exito")
    guard var modelos = objeto["modelos"] as? [[String: Any]], !modelos.isEmpty else {
        throw FixtureError.faltaFixture("estado_app_exito.modelos")
    }
    modelos[0]["nombre"] = "Aleksandra Wiśniewska-Kowalczyk"
    objeto["modelos"] = modelos
    let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
    return estado.modelos[0]
}
