import Testing
import GestorModelosCore

/// Inicio: modelos de un mismo fabricante comparten logo; la insignia de versión o
/// variante es lo que los distingue junto al nombre completo.
@Suite("Insignia de versión o variante en Inicio", .estadoDePruebaPropio)
struct InicioInsigniaTests {
    @Test("Inkling y su variante Instruct tienen insignias distintas")
    func inklingInstruct() {
        #expect(NombreModelo.insignia(nombre: "Inkling 2 Mini") == "2 · Mini")
        #expect(NombreModelo.insignia(nombre: "Inkling 2 Mini Instruct") == "2 · Mini · Instruct")
    }

    @Test("Hy3 y Hy4 se distinguen por su versión")
    func hyMt3Hy4() {
        #expect(NombreModelo.insignia(nombre: "Hy Mt3 30B A3b") == "Mt3 · 30B · A3b")
        #expect(NombreModelo.insignia(nombre: "Hy4 Flash") == "Hy4 · Flash")
    }

    @Test("Cada Qwen de la lista tiene insignia propia")
    func qwenDistintos() {
        let qwen = [
            "Qwen2.5 0.5B Instruct", "Qwen2.5 0.5B Instruct 4bit", "Qwen3.5 0.8B", "Qwen3.8 Flash Next",
        ]
        let insignias = qwen.compactMap { NombreModelo.insignia(nombre: $0) }
        #expect(insignias.count == qwen.count)
        #expect(Set(insignias).count == qwen.count)
    }

    @Test("Un nombre sin cifras ni variantes no inventa insignia")
    func sinInsignia() {
        #expect(NombreModelo.insignia(nombre: "Ternary Bonsai") == nil)
        #expect(NombreModelo.insignia(nombre: "DreamShaper") == nil)
    }
}
