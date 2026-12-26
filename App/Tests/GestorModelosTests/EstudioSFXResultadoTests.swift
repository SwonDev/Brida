import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Estudio SFX — resultados terminales", .estadoDePruebaPropio)
struct EstudioSFXResultadoTests {
    @MainActor
    @Test("El panel muestra fallos del trabajo y errores del despachador")
    func muestraErroresTerminales() {
        let almacen = AlmacenEstudio()
        for estado in [EstadoTrabajo.fallido, .error] {
            almacen.trabajo = TrabajoEstudio(
                jobId: "sfx-error", estado: estado, paso: nil,
                hechos: nil, total: nil, vistaPrevia: nil, salidas: [], semilla: nil,
                metricas: nil, error: "No se pudo generar el efecto", cancelable: false,
                modalidad: .sfx)

            #expect(almacen.fallo(en: .sfx)?.causa == "No se pudo generar el efecto")
        }
    }
}
