import Testing
@testable import GestorModelos

@Suite("Contador de frames solo en ranura de pruebas y captura", .estadoDePruebaPropio)
struct FPSPerfilTests {
    private static let ranura = "dev.swon.brida.pruebas"

    @Test("Solo vale en captura, en el bundle de pruebas, con ruta absoluta sin ..")
    func validacionDeLaRuta() {
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--fps-log=/tmp/r.log"],
            bundle: Self.ranura) == nil,
            "sin --seccion no hay captura")
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--seccion=galeria", "--fps-log=/tmp/r.log"],
            bundle: "dev.swon.brida") == nil,
            "la app canónica nunca escribe el log")
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--seccion=galeria", "--fps-log=relativo.log"],
            bundle: Self.ranura) == nil,
            "la ruta debe ser absoluta")
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--seccion=galeria", "--fps-log=/tmp/../etc/r.log"],
            bundle: Self.ranura) == nil,
            "sin rutas con ..")
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--seccion=galeria", "--fps-log=/tmp/r.log"],
            bundle: Self.ranura) == "/tmp/r.log")
        #expect(ArgumentosCaptura.fpsLogRuta(
            en: ["--seccion=inventario", "--fps-log=/tmp/inventario/r.log"],
            bundle: "dev.swon.brida.pruebas.3") == "/tmp/inventario/r.log")
    }
}
