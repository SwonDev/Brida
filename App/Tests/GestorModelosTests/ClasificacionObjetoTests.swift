import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Clasificación como objeto", .estadoDePruebaPropio)
struct ClasificacionObjetoTests {
    @Test("el objeto real de planificar se decodifica")
    func objeto() throws {
        let json = "{\"formato\":\"hf-safetensors\",\"vision\":true,\"tipo\":\"chat\",\"motivo\":\"m\"}"
        let c = try JSONDecoder().decode(ClasificacionPlan.self, from: Data(json.utf8))
        #expect(c.formato == "hf-safetensors" && c.vision == true && c.tipo == "chat")
    }

    @Test("una cadena antigua también vale")
    func cadena() throws {
        let c = try JSONDecoder().decode(ClasificacionPlan.self, from: Data("\"gguf\"".utf8))
        #expect(c.formato == "gguf")
    }
}
