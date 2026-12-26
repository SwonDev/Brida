//
//  EquivalenciaRutasTemporalesTests.swift — tabla de equivalencia de rutas sustituidas.
//
//  Para cada ruta sustituida se compara el valor antiguo (el literal /tmp/…) con lo que resuelve
//  ahora el código bajo el directorio temporal del proceso: la subruta se conserva exactamente y
//  la raíz pasa del literal /tmp al temporal gestionado por el sistema (NSTemporaryDirectory()).
//  Estas pruebas son de semilla pura: no tocan el almacén real, el HOME ni la red.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite(.estadoDePruebaPropio)
@MainActor
struct EquivalenciaRutasTemporalesTests {

    /// El valor antiguo (literal /tmp/…) resuelto bajo el temporal del proceso: la subruta se
    /// conserva y la raíz es NSTemporaryDirectory() (el literal viejo era /tmp).
    private static func bajoTemporal(_ vieja: String) -> String {
        precondition(vieja.hasPrefix("/tmp/"), "la ruta vieja debe ser un literal /tmp/")
        return (NSTemporaryDirectory() as NSString).appendingPathComponent(String(vieja.dropFirst("/tmp/".count)))
    }

    @Test("Documentos: la semilla de capturas resuelve las rutas viejas bajo el temporal del proceso")
    func equivalenciaDocumentos() throws {
        let almacen = AlmacenDocumentos(
            cliente: BackendCliente(ejecutor: EjecutorDocumentosFalso()),
            transporte: TransporteDocumentosFalso(respuesta: "ok"),
            abridorArchivo: { _ in true },
            reveladorFinder: { _ in },
            intervaloSondeo: .milliseconds(5)
        )

        // "/tmp/brida-prueba/manuales" y el error "/tmp/brida-prueba/manuales/escaneo.pdf".
        almacen.aplicarSemillaCaptura("indexando")
        #expect(almacen.colecciones.first?.rutas == [Self.bajoTemporal("/tmp/brida-prueba/manuales")])
        #expect(almacen.erroresPorColeccion["col-idx1"]?.first?.ruta
                == Self.bajoTemporal("/tmp/brida-prueba/manuales/escaneo.pdf"))

        // "/tmp/brida-prueba/notas".
        almacen.aplicarSemillaCaptura("sin_embedding")
        #expect(almacen.colecciones.first?.rutas == [Self.bajoTemporal("/tmp/brida-prueba/notas")])

        // "/tmp/brida-documentos/guia-almacen.md" (cita 1) y "/tmp/brida-documentos-ajeno/fuera-coleccion.txt"
        // (cita ajena rechazada: queda fuera de la colección y no se abre nada).
        almacen.aplicarSemillaCaptura("cita-rechazada")
        let citas = try #require(almacen.mensajes.last?.citas)
        #expect(citas.first?.ruta == Self.bajoTemporal("/tmp/brida-documentos/guia-almacen.md"))
        #expect(citas.last?.ruta == Self.bajoTemporal("/tmp/brida-documentos-ajeno/fuera-coleccion.txt"))
    }

    @Test("Comparar: la captura real lee el JSON resuelto bajo el temporal del proceso")
    func equivalenciaComparacion() throws {
        // BRIDA_CAPTURA_COMPARAR_JSON (solo del arnés de capturas) tiene precedencia sobre la ruta
        // predeterminada; en las pruebas de este objetivo no está definida, así se evalúa la ruta
        // predeterminada resuelta bajo el temporal del proceso.
        let transporte = ComparacionRespuestasTests.TransporteDobleComparacion { _ in AsyncThrowingStream { $0.finish() } }
        let almacen = AlmacenComparacion(transporte: transporte, repositorio: ComparacionRespuestasTests.RepositorioMemoriaComparacion())

        let ruta = Self.bajoTemporal("/tmp/brida-g8-aceptacion-real.json")
        let json = """
        {"prompt":"equivalencia-ruta","columnas":[
        {"id":"11111111-1111-1111-1111-111111111111","modeloId":"inkling-2-mini","perfilClave":"preciso","perfilTitulo":"Preciso","texto":"a","razonamiento":null,"detenida":false,"truncada":false,"error":null,"metricas":null,"voto":"ninguno","nota":""},
        {"id":"22222222-2222-2222-2222-222222222222","modeloId":"qwen3.5-0.8b","perfilClave":"creativo","perfilTitulo":"Creativo","texto":"b","razonamiento":null,"detenida":false,"truncada":false,"error":null,"metricas":null,"voto":"ninguno","nota":""}]}
        """
        try json.write(to: URL(fileURLWithPath: ruta), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: ruta) }

        almacen.prepararCaptura(escenario: "real")
        // Lee el JSON de la ruta resuelta (no el literal viejo /tmp/…): el prompt del fixture.
        #expect(almacen.prompt == "equivalencia-ruta")
        #expect(almacen.columnas.count == 2)
    }

    @Test("Artefactos: la semilla resuelve la raíz fixture bajo el temporal del proceso")
    func equivalenciaArtefactos() throws {
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: EjecutorArtefactosFalso()))
        almacen.aplicarSemillaCaptura("indexando")
        let raices = almacen.raices
        #expect(raices.first?.ruta == Self.bajoTemporal("/tmp/brida-r3p1b-fixture"))
        #expect(raices.last?.ruta == Self.bajoTemporal("/tmp/brida-r3p1b-fixture") + "/extra")
    }
}