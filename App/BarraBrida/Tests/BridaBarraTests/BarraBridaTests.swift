import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Formato y frescura", .estadoDePruebaPropio)
struct FormatoBarraTests {
    @Test func gigabytesDelMenu() {
        #expect(FormatoNumeros.bytes(55_600_000_000) == "55,6 GB")
        #expect(FormatoNumeros.bytes(40_225_724_328) == "40,2 GB")
        #expect(FormatoNumeros.bytes(4_400_000_000) == "4,4 GB")
        #expect(FormatoNumeros.bytes(512 * 1_048_576) == "536,9 MB")
    }

    @Test func porcentajeYFrescura() {
        #expect(FormatoBarra.porcentaje(0.674) == "67 %")
        #expect(FormatoBarra.porcentaje(1.2) == "100 %")
        #expect(FormatoBarra.porcentaje(-0.1) == "0 %")
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(FormatoBarra.frescura(ahora.addingTimeInterval(-4), ahora: ahora) == "hace 4 s")
        #expect(FormatoBarra.frescura(ahora.addingTimeInterval(-180), ahora: ahora) == "hace 3 min")
        #expect(FormatoBarra.frescura(ahora.addingTimeInterval(-7200), ahora: ahora) == "hace 2 h")
        #expect(FormatoBarra.frescura(ahora.addingTimeInterval(-2 * 86400), ahora: ahora) == "hace 2 días")
        #expect(FormatoBarra.frescura(nil) == "sin datos")
    }

    @Test func resumenDeAvisosSinJergaInterna() {
        let texto = "«Comparativa de motores de inkling-2-mini» no se completó tras 2 intentos "
            + "(aplazada: un chat volvió a cargarse (inkling-2-mini)); no se reintenta solo. Revisar a mano."
        #expect(FormatoBarra.resumenAviso(texto) == "«Comparativa de motores de inkling-2-mini» no se completó tras 2 intentos.")
        let programada = "Comparativa programada para hy4-flash, inkling-2-mini: llamacpp b12855. "
            + "Se ejecutará en la próxima ventana ociosa."
        #expect(FormatoBarra.resumenAviso(programada).hasPrefix("Comparativa programada"))
        #expect(!FormatoBarra.resumenAviso(programada).contains("Revisar a mano"))
    }

    @Test func textoDeDescarga() {
        let descarga = DescargaBarra(
            id: "x", que: "SulphurAI/Sulphur-3", mensaje: "descargando", estado: "descargando",
            bytesTotal: 40_225_724_328, bytesHechos: 27_118_344_008,
            destino: "/Volumes/DiscoTrabajo/AI/huggingface/hub", archivo: "s3.safetensors",
            carpeta: "checkpoints", origen: "hf", creado: nil, actualizado: nil, pausable: true,
            motivoNoPausable: nil
        )
        #expect(descarga.porcentaje == 67)
        #expect(descarga.bytesTexto == "27,1 GB de 40,2 GB")
        #expect(descarga.destinoCorto == "DiscoTrabajo/AI/huggingface")
        #expect(descarga.archivoTexto == "s3.safetensors")
        #expect(descarga.titulo == "Sulphur 3")
        #expect(descarga.enCurso)
        #expect(!descarga.pausada)
        #expect(descarga.comoPausada().pausada)
        #expect(descarga.comoPausada().porcentaje == 67)
    }
}
