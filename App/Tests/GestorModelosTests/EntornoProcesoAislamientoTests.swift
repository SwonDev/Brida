import Foundation
import Testing
@testable import GestorModelosCore

/// El aislamiento de pruebas (`GESTOR_PRUEBA`) llega al backend solo en bundle de pruebas o en
/// render sin pantalla, y solo si la carpeta está dentro de `BRIDA_TMP/pruebas-gestor/`.
@Suite("Aislamiento de pruebas en el entorno del backend", .estadoDePruebaPropio)
struct EntornoProcesoAislamientoTests {
    private let tmp = "/volumen-simulado/DATOS_ANTIGUOS/Brida/tmp"
    private var base: [String: String] {
        ["HOME": "/Users/prueba", "PATH": "/usr/bin", "BRIDA_TMP": tmp,
         "GESTOR_PRUEBA": tmp + "/pruebas-gestor/o5ui.ABC123"]
    }
    private let bundlePruebas = "dev.swon.brida.pruebas"

    @Test("App normal: la variable del usuario no redirige el backend")
    func normalNoReenvia() {
        #expect(EntornoProceso.reenviaPrueba(identificadorBundle: "dev.swon.brida", argumentos: []) == false)
        let entorno = EntornoProceso.construir(desde: base, reenviaPrueba: false)
        #expect(entorno["GESTOR_PRUEBA"] == nil)
        #expect(entorno["BRIDA_TMP"] == nil)
    }

    @Test("Bundle de pruebas: reenvía el aislamiento validado")
    func bundleReenvia() {
        #expect(EntornoProceso.reenviaPrueba(identificadorBundle: bundlePruebas, argumentos: []))
        let entorno = EntornoProceso.construir(desde: base, reenviaPrueba: true)
        #expect(entorno["GESTOR_PRUEBA"] == tmp + "/pruebas-gestor/o5ui.ABC123")
        #expect(entorno["BRIDA_TMP"] == tmp)
    }

    @Test("Render sin pantalla: reenvía el aislamiento validado")
    func renderReenvia() {
        let argumentos = ["--render-sin-pantalla=/tmp/x.png"]
        #expect(EntornoProceso.reenviaPrueba(identificadorBundle: "dev.swon.brida", argumentos: argumentos))
        #expect(EntornoProceso.construir(desde: base, reenviaPrueba: true)["GESTOR_PRUEBA"] != nil)
    }

    @Test("Carpeta fuera del árbol de pruebas, incluso con «..»: no se reenvía")
    func rutaFueraDelArbolNoSeReenvia() {
        var fuera = base
        fuera["GESTOR_PRUEBA"] = tmp + "/pruebas-gestor/../../proyecto"
        #expect(EntornoProceso.aislamientoPrueba(desde: fuera).isEmpty)
        fuera["GESTOR_PRUEBA"] = "/Users/prueba/Library/Application Support/Brida"
        #expect(EntornoProceso.aislamientoPrueba(desde: fuera).isEmpty)
        #expect(EntornoProceso.construir(desde: fuera, reenviaPrueba: true)["GESTOR_PRUEBA"] == nil)
    }

    @Test("La presión de memoria de prueba viaja al backend solo con el aislamiento y un valor válido")
    func presionDePruebaSeReenvia() {
        var conPresion = base
        conPresion["BRIDA_PRESION_PRUEBA"] = "1"
        #expect(EntornoProceso.construir(desde: conPresion, reenviaPrueba: true)["BRIDA_PRESION_PRUEBA"] == "1")
        #expect(EntornoProceso.construir(desde: conPresion, reenviaPrueba: false)["BRIDA_PRESION_PRUEBA"] == nil)
        var critica = conPresion
        critica["BRIDA_PRESION_PRUEBA"] = "4"
        #expect(EntornoProceso.construir(desde: critica, reenviaPrueba: true)["BRIDA_PRESION_PRUEBA"] == "4")
        var invalida = conPresion
        invalida["BRIDA_PRESION_PRUEBA"] = "3"
        #expect(EntornoProceso.construir(desde: invalida, reenviaPrueba: true)["BRIDA_PRESION_PRUEBA"] == nil)
        var fuera = conPresion
        fuera["GESTOR_PRUEBA"] = "/Volumes/DiscoExterno/fuera-de-pruebas"
        #expect(EntornoProceso.construir(desde: fuera, reenviaPrueba: true)["BRIDA_PRESION_PRUEBA"] == nil)
    }

    /// El E2E del motor simulado se ejecuta sin envoltorio porque el runner reenvía su
    /// configuración al hijo. Solo viaja con el aislamiento aceptado y con valores válidos.
    @Test("El motor simulado viaja al backend con el aislamiento")
    func simuladorSeReenvia() throws {
        let temporal = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"], "falta BRIDA_TMP aislado")
        let fixture = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("pruebas-gestor/o5-paquete-\(UUID().uuidString)", isDirectory: true)
        defer {
            let gestor = FileManager.default
            if gestor.fileExists(atPath: fixture.path) {
                do {
                    try gestor.removeItem(at: fixture)
                } catch {
                    if gestor.fileExists(atPath: fixture.path) {
                        Issue.record("No se pudo retirar el fixture temporal: \(error)")
                    }
                }
            }
        }
        let lib = fixture.appendingPathComponent(".local/lib", isDirectory: true)
        try FileManager.default.createDirectory(
            at: lib.appendingPathComponent("gestor_modelos", isDirectory: true), withIntermediateDirectories: true)
        var conSimulador = base
        conSimulador["GESTOR_SIMULADO_PUERTO"] = "8899"
        conSimulador["GESTOR_SIMULADO_EN_VUELO"] = "2"
        conSimulador["GESTOR_SERVIDOR_SIMULADO_BIN"] = "/bin/sh"
        conSimulador["GESTOR_LIB"] = lib.path
        let entorno = EntornoProceso.construir(desde: conSimulador, reenviaPrueba: true)
        #expect(entorno["GESTOR_SIMULADO_PUERTO"] == "8899")
        #expect(entorno["GESTOR_SIMULADO_EN_VUELO"] == "2")
        #expect(entorno["GESTOR_SERVIDOR_SIMULADO_BIN"] == "/bin/sh")
        #expect(entorno["GESTOR_LIB"] == lib.path)
    }

    @Test("Valores del simulador fuera de rango o inexistentes no se reenvían")
    func simuladorInvalidoNoSeReenvia() {
        var raro = base
        raro["GESTOR_SIMULADO_PUERTO"] = "8790"
        raro["GESTOR_SIMULADO_EN_VUELO"] = "dos"
        raro["GESTOR_SERVIDOR_SIMULADO_BIN"] = "/bin/no-existe"
        raro["GESTOR_LIB"] = "/tmp"
        let entorno = EntornoProceso.construir(desde: raro, reenviaPrueba: true)
        #expect(entorno["GESTOR_SIMULADO_PUERTO"] == nil)
        #expect(entorno["GESTOR_SIMULADO_EN_VUELO"] == nil)
        #expect(entorno["GESTOR_SERVIDOR_SIMULADO_BIN"] == nil)
        #expect(entorno["GESTOR_LIB"] == nil)
    }

    @Test("Sin aislamiento aceptado, la configuración del simulador tampoco viaja")
    func simuladorSinAislamientoNoSeReenvia() {
        var conSimulador = base
        conSimulador["GESTOR_SIMULADO_PUERTO"] = "8899"
        conSimulador["GESTOR_SERVIDOR_SIMULADO_BIN"] = "/bin/sh"
        conSimulador["GESTOR_LIB"] = "/Users/prueba/.local/lib"
        conSimulador["GESTOR_PRUEBA"] = "/Users/prueba/Library/Application Support/Brida"
        let entorno = EntornoProceso.construir(desde: conSimulador, reenviaPrueba: true)
        #expect(entorno["GESTOR_SIMULADO_PUERTO"] == nil)
        #expect(entorno["GESTOR_SERVIDOR_SIMULADO_BIN"] == nil)
        #expect(entorno["GESTOR_LIB"] == nil)
    }
}
