import CoreGraphics
import Testing
@testable import GestorModelos
import GestorModelosCore

@Suite("Geometría de la pila LoRA", .estadoDePruebaPropio)
struct FilaLoRAEstudioLayoutTests {
    @Test("El campo numérico reserva botones y valor sin solaparlos")
    func anchoControlNumerico() {
        #expect(CampoNumeroBrida.anchoMinimo
                == CampoNumeroBrida.anchoBoton * 2 + CampoNumeroBrida.anchoTextoMinimo)
        #expect(GeometriaFilaLoRAEstudio.anchoControlNumerico == CampoNumeroBrida.anchoMinimo)
    }

    @Test("La fila reserva un margen derecho visible para los steppers")
    func margenDerechoDeLaTarjeta() {
        #expect(GeometriaFilaLoRAEstudio.margenDerecho >= 12,
                "el «+» del CLIP debe quedar dentro de la tarjeta, no en su borde")
    }

    @Test("Peso y CLIP caben en la fila antes de cambiar a dos niveles")
    func minimoConClip() {
        #expect(GeometriaFilaLoRAEstudio.anchoControles(muestraClip: true)
                == CampoNumeroBrida.anchoMinimo * 2 + GeometriaFilaLoRAEstudio.separacion)
        #expect(GeometriaFilaLoRAEstudio.anchoMinimoEnLinea(muestraClip: true)
                == GeometriaFilaLoRAEstudio.anchoMetadatos
                    + GeometriaFilaLoRAEstudio.separacion
                    + GeometriaFilaLoRAEstudio.anchoControles(muestraClip: true))
    }

    @MainActor
    @Test("La pila cabe sin solapes en la columna más estrecha a 1100, 1440 y 1920 pt",
          arguments: [1100.0, 1440.0, 1920.0])
    func pilaCabeEnLosAnchosDeVentana(anchoVentana: CGFloat) throws {
        #expect(!DisposicionBrida.para(anchoVentana: anchoVentana).apilarColumnas)

        // 420 pt es el formulario más estrecho en la composición de dos columnas;
        // se usa también a 1100 pt, donde el formulario apilado tiene más espacio.
        let anchoFormulario: CGFloat = 420
        let anchoFila = anchoFormulario - 2 * Estilo.espacioTarjeta
        let anchoInterior = anchoFila - 2 * Estilo.espacioControl
        #expect(GeometriaFilaLoRAEstudio.anchoMinimoEnLinea(muestraClip: true)
                    + GeometriaFilaLoRAEstudio.margenDerecho <= anchoInterior,
                "la fila debe reservar Peso, CLIP, metadatos y margen dentro del formulario")

        let medida = try MedidorBrida.medir(filaDePrueba(), ancho: anchoFila)
        #expect(medida.width <= anchoFila + 1, "la pila no debe salirse del ancho disponible")
        #expect(medida.height > 0)
    }

    @MainActor
    private func filaDePrueba() -> FilaLoRAEstudio {
        let lora = LoRAEnPila(id: "loras/prueba/estilo.safetensors", nombre: "Estilo de prueba",
                              familia: "h3", base: "MiniMaxAI/MiniMax-H3", sha256: nil,
                              palabras: ["cinematic", "wide shot"])
        return FilaLoRAEstudio(
            lora: lora, modelo: nil, posicion: 0, total: 3, muestraPesoClip: true,
            alCambiarPeso: { _ in }, alCambiarPesoClip: { _ in },
            alCambiarActivo: { _ in }, alReordenar: { _ in }, alInsertarTrigger: { _ in },
            alQuitar: {}
        )
    }
}
