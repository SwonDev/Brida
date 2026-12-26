import Foundation
import GestorModelosCore
import Testing

/// El lanzador del backend solo se sustituye en bundles de pruebas o en el render fuera
/// de pantalla, y nunca en producción.
@Suite("Override del lanzador del backend solo en pruebas y render", .estadoDePruebaPropio)
struct BinarioControlPruebaTests {
    static let porDefecto = URL(fileURLWithPath: "/Applications/Brida.app/Contents/Resources/backend/bin/modelos-control")
    static let borrador = "/tmp/control-borrador"

    @Test("Un bundle de pruebas usa el lanzador del borrador si se configura")
    func bundlePruebas() {
        let url = BackendProcessRunner.Configuracion.resolverBinarioControl(
            porDefecto: Self.porDefecto,
            entorno: ["BRIDA_BACKEND_CONTROL_PRUEBA": Self.borrador],
            identificadorBundle: "dev.swon.brida.pruebas.2",
            argumentos: ["GestorModelos"])
        #expect(url.path == Self.borrador)
    }

    @Test("El render fuera de pantalla usa el lanzador del borrador si se configura")
    func render() {
        let url = BackendProcessRunner.Configuracion.resolverBinarioControl(
            porDefecto: Self.porDefecto,
            entorno: ["BRIDA_BACKEND_CONTROL_PRUEBA": Self.borrador],
            identificadorBundle: "dev.swon.brida",
            argumentos: ["GestorModelos", "--render-sin-pantalla=/tmp/x.png"])
        #expect(url.path == Self.borrador)
    }

    @Test("El capturador usa su marca para apuntar a su lanzador")
    func capturadorG2() {
        let url = BackendProcessRunner.Configuracion.resolverBinarioControl(
            porDefecto: Self.porDefecto,
            entorno: ["BRIDA_BACKEND_CONTROL_PRUEBA": Self.borrador],
            identificadorBundle: "dev.swon.brida",
            argumentos: ["GestorModelos", "--seccion=perfiles", "--backend-borrador"])
        #expect(url.path == Self.borrador)
        #expect(EntornoProceso.reenviaPrueba(
            identificadorBundle: "dev.swon.brida",
            argumentos: ["GestorModelos", "--backend-borrador"]))
    }

    @Test("Producción ignora la variable y usa el lanzador real")
    func produccionIgnora() {
        let url = BackendProcessRunner.Configuracion.resolverBinarioControl(
            porDefecto: Self.porDefecto,
            entorno: ["BRIDA_BACKEND_CONTROL_PRUEBA": Self.borrador],
            identificadorBundle: "dev.swon.brida",
            argumentos: ["GestorModelos"])
        #expect(url == Self.porDefecto)
    }

    @Test("Sin variable, o con variable vacía, no hay override ni en pruebas")
    func sinVariable() {
        let url = BackendProcessRunner.Configuracion.resolverBinarioControl(
            porDefecto: Self.porDefecto,
            entorno: ["BRIDA_BACKEND_CONTROL_PRUEBA": ""],
            identificadorBundle: "dev.swon.brida.pruebas",
            argumentos: ["GestorModelos"])
        #expect(url == Self.porDefecto)
    }
}
