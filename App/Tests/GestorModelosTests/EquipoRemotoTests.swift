// portabilidad: fixture sintético — hogares temporales con alias de equipo inventados
import Foundation
import GestorModelosCore
import Testing

@Suite("El segundo equipo sale de la configuración", .estadoDePruebaPropio)
struct EquipoRemotoTests {
    @Test("Con un alias válido se llama así; sin él, no hay equipo y el nombre es genérico", arguments: [
        ("  taller-1.local \t\nsegunda\n", "taller-1.local"),
        (nil, nil), (" \t \n", nil), ("-oProxyCommand=x\n", nil), ("equipo remoto\n", nil), ("ñu\n", nil),
    ] as [(String?, String?)])
    func nombre(contenido: String?, esperado: String?) throws {
        let hogar = FileManager.default.temporaryDirectory
            .appending(path: "equipo-remoto-\(UUID().uuidString)", directoryHint: .isDirectory)
        let archivo = hogar.appending(path: ".config/modelos-locales/sincronizar-remoto")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: hogar) }
        if let contenido { try Data(contenido.utf8).write(to: archivo) }

        #expect(EquipoRemoto.nombre(hogar: hogar) == esperado)
        let generico = TextosBrida.texto("harness.equipo-remoto", respaldo: "")
        #expect(!generico.isEmpty)
        #expect(EquipoRemoto.nombreVisible(hogar: hogar) == esperado ?? generico)
    }
}
