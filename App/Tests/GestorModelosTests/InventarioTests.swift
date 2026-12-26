//
//  InventarioTests.swift — insignias de formato, cuantización y MoE; marca de
//  captura sin reloj (1970) tratada como antigüedad desconocida.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Insignias de modelo y frescura sin reloj", .estadoDePruebaPropio)
struct InventarioTests {

    private func insignias(_ id: String?, _ nombre: String? = nil) -> InsigniasModelo {
        InsigniasModelo.desde(id: id, nombre: nombre)
    }

    @Test("Formato MLX y cuantización de 4 bits del nombre del repositorio")
    func mlxCuatroBits() {
        let i = insignias("rapid-mlx/Ling-3.0-tiny-MLX-4bit")
        #expect(i.formato == .mlx)
        #expect(i.cuantizacion == "4 bits")
        #expect(i.moe == nil)
        #expect(i.insignias.map(\.tipo) == [.formato, .cuantizacion])
        #expect(i.insignias.first?.accesible == "Formato MLX")
        #expect(i.insignias.last?.accesible == "Cuantización de 4 bits")
    }

    @Test("MoE con activos: 30B·A3B y frase accesible completa")
    func moeConActivos() throws {
        let i = insignias("mlx-community/Qwen3-30B-A3B-4bit")
        let moe = try #require(i.moe)
        #expect(moe.texto == "30B·A3B")
        #expect(moe.accesible.contains("30 mil millones de parámetros"))
        #expect(moe.accesible.contains("3 mil millones activos"))
        #expect(i.insignias.last?.tipo == .moe)
    }

    @Test("MoE con total decimal y activos en mayúsculas dentro del nombre")
    func moeEdge() throws {
        let i = insignias("Edge0/Edge0-8B-A1B-preview")
        #expect(try #require(i.moe).texto == "8B·A1B")
        #expect(i.formato == nil)
        #expect(i.cuantizacion == nil)
    }

    @Test("Cuantización GGUF Q4_K_M con el guion bajo intacto")
    func ggufQ4KM() {
        let i = insignias("unsloth/Qwen3.6-27B-GGUF", "Qwen3.6-27B-Q4_K_M.gguf")
        #expect(i.formato == .gguf)
        #expect(i.cuantizacion == "Q4_K_M")
        #expect(i.cuantizacionAccesible == "Cuantización Q4_K_M")
    }

    @Test("FP8 y safetensors sin MLX; el guion bajo no rompe el token")
    func fp8Safetensors() {
        let i = insignias("Comfy-Org/flux1-krea-dev_fp8_scaled.safetensors")
        #expect(i.formato == .safetensors)
        #expect(i.cuantizacion == "FP8")
    }

    @Test("INT8 con sufijo de variante: int8_convrot")
    func int8ConVariante() {
        let i = insignias("minimax_h3_fl2va_pruned_int8_convrot.safetensors")
        #expect(i.cuantizacion == "INT8")
        #expect(i.formato == .safetensors)
    }

    @Test("Nombre sin pistas: ninguna insignia de formato, cuantización ni MoE")
    func sinPistas() {
        let i = insignias("OBLITERATUS/Qwen3.8-27B-OBLITERATED")
        #expect(i.insignias.isEmpty)
        #expect(insignias(nil, nil).insignias.isEmpty)
    }

    @Test("Los parámetros densos (27B, 4B) no se confunden con MoE ni con cuantización")
    func densoNoEsMoE() {
        let i = insignias("ccore/CCORE-Web-Coder-4B")
        #expect(i.moe == nil)
        #expect(i.cuantizacion == nil)
    }

    @Test("Formatos de Core ML y ONNX")
    func coreMLYOnnx() {
        #expect(insignias("apple/FastViT.mlpackage").formato == .coreML)
        #expect(insignias("onnx-community/whisper-small-onnx").formato == .onnx)
    }

    @Test("Prioridad de formato: MLX gana a safetensors cuando ambos aparecen")
    func prioridadMLX() {
        #expect(insignias("mlx-community/Kokoro-82M-bf16", "Kokoro-82M-bf16.safetensors").formato == .mlx)
        #expect(insignias("mlx-community/Kokoro-82M-bf16").cuantizacion == "BF16")
    }

    // MARK: Frescura

    @Test("Una marca de 1970 (productor sin reloj) es antigüedad desconocida, no «hace 20782 días»")
    func marcaSinRelojNoEsFecha() {
        #expect(MarcaFrescura.parsear("1970-01-01T00:00:00Z") == nil)
        #expect(MarcaFrescura.parsear("1970-01-01T00:00:00.000Z") == nil)
        let marca = MarcaFrescura.desde(texto: "1970-01-01T00:00:00Z", fuente: "inventario", tipo: .lecturaViva)
        #expect(marca.resumen() == "Antigüedad desconocida")
        #expect(marca.esObsoleta())
    }

    @Test("Una marca real sigue dando su antigüedad")
    func marcaRealAntigua() throws {
        let capturado = try #require(MarcaFrescura.parsear("2026-11-27T10:00:00Z"))
        let ahora = capturado.addingTimeInterval(6 * 60)
        #expect(MarcaFrescura.antiguedad(capturado, ahora: ahora) == "hace 6 min")
    }
}

/// Regresión del bug 1: con «Rejilla» elegida, «Modelos de servicio» y el resto
/// de secciones no pueden volver a dibujarse en lista.
@Suite("El Inventario respeta la forma elegida", .estadoDePruebaPropio)
struct FormaInventarioTests {

    private func fuente(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    @Test("El panel de servicios recibe la forma y la rejilla dibuja tarjetas")
    func panelServiciosRespetaRejilla() throws {
        let inventario = try fuente("VistaInventario.swift")
        #expect(inventario.contains("PanelServiciosInventario(modo: modo)"))
        let servicios = try fuente("VistaServicios.swift")
        #expect(servicios.contains("if modo == .rejilla"))
        #expect(servicios.contains("RejillaFilasIguales(minimo: 260"))
        #expect(servicios.contains("TarjetaServicio(servicio: servicio, enMarcha: enMarcha(servicio))"))
    }

    @Test("La barra de filtros es la única zona fija del Inventario y de Recomendados")
    func barraUnica() throws {
        for relativa in ["VistaInventario.swift", "VistaRecomendados.swift"] {
            let codigo = try fuente(relativa)
            #expect(codigo.contains("BarraFiltrosBrida("), "\(relativa) no usa la barra compacta")
        }
        let barra = try fuente("Visual/BarraFiltrosBrida.swift")
        // Sin relleno de acento ni color de aviso: el estado lo dicen el texto y el recuento.
        #expect(!barra.contains("estadoTrabajando"))
        #expect(!barra.contains("Estilo.acento"))
    }
}

@Suite("Nombres presentables y monograma del fabricante", .estadoDePruebaPropio)
struct NombresTests {

    @Test("El nombre visible quita la organización, la extensión y los guiones bajos")
    func presentable() {
        #expect(NombreModelo.presentable("ace_step_1.5_turbo_aio.safetensors") == "ACE-Step 1.5 Turbo AIO")
        #expect(NombreModelo.presentable("mlx-community/Qwen3-4B-4bit") == "Qwen3 4B")
        #expect(NombreModelo.presentable("OsaurusAI/Inkling-2-Mini-JANGH2") == "Inkling 2 Mini JANGH2")
        #expect(NombreModelo.presentable("Qwen3.6-27B-Q4_K_M.gguf") == "Qwen3.6 27B")
    }

    @Test("Monograma con las iniciales del fabricante, sin genéricos")
    func monograma() {
        #expect(NombreModelo.iniciales(de: "OsaurusAI/Inkling-2-Mini") == "OA")
        #expect(NombreModelo.iniciales(de: "Qwen/Qwen3.8-27B") == "QW")
        #expect(NombreModelo.iniciales(de: "mlx-community/Kokoro-82M") == nil)
        #expect(NombreModelo.iniciales(de: "ace_step_1.5.safetensors") == nil)
    }
}
