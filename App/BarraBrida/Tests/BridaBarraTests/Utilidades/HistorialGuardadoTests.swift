import Foundation
import Testing
@testable import BarraBrida

@Suite("Historial del portapapeles: borrarlo al desinstalar Brida", .estadoDePruebaPropio)
struct HistorialGuardadoTests {
    @Test("Se va solo lo del portapapeles, con su clave; lo de otras utilidades se queda")
    func borrar() throws {
        let casa = CarpetaDePrueba(), rutas = RutasBarra(home: casa.url, entorno: [:], appContenedora: nil), historial = HistorialGuardado(rutas: rutas)
        #expect(!historial.hay && historial.borrar(), "sin nada guardado no hay nada que borrar")
        for nombre in ["portapapeles/clave", "portapapeles/imagenes/a", "sonido/volumenes.json"] {
            let archivo = rutas.utilidades.appendingPathComponent(nombre)
            try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: archivo)
        }
        #expect(historial.hay && historial.borrar() && !historial.hay)
        #expect(FileManager.default.fileExists(atPath: rutas.utilidades.appendingPathComponent("sonido/volumenes.json").path))
    }
}
