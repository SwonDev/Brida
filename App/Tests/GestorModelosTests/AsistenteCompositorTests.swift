//
//  AsistenteCompositorTests.swift
//
//  «Pedir a Brida» quedaba desactivado con texto escrito y sin decir por qué.
//  La regla del envío y su explicación son una sola función pura: aquí se fija
//  que Ficha y Razonamiento no dependen de un modelo de conversación, que
//  Diagnóstico sí y que todo bloqueo con el botón muerto trae motivo y acción.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Compositor del Asistente: envío y motivo del bloqueo", .estadoDePruebaPropio)
struct CompositorAsistenteTests {
    private let modelos = ["qwen3.5-0.8b", "inkling-2-mini"]

    @Test("Ficha y Razonamiento envían con texto aunque el inventario no declare modelos")
    func fichaSinModelo() {
        for tarea in [TareaAsistencia.muestreoFicha, .mapaRazonamiento] {
            #expect(bloqueoEnvioAsistente(
                texto: "Qwen/Qwen3.5-0.8B", tarea: tarea, ocupado: false,
                modelosConversacion: [], modelo: "", herramientasUsadas: 0) == nil)
        }
    }

    @Test("Sin texto no se envía y no hace falta explicación: lo dice el marcador")
    func sinTexto() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "   \n ", tarea: .muestreoFicha, ocupado: false,
            modelosConversacion: modelos, modelo: modelos[0], herramientasUsadas: 0)
        #expect(bloqueo == .sinTexto)
        #expect(bloqueo?.explicacion == nil)
        #expect(bloqueo?.accion == nil)
    }

    @Test("Con el inventario sin leer no se afirma que falte un modelo: se ofrece leerlo")
    func inventarioSinLeer() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "civitai:28907", tarea: .diagnosticar, ocupado: false, inventarioLeido: false,
            modelosConversacion: [], modelo: "", herramientasUsadas: 0)
        #expect(bloqueo == .inventarioSinLeer)
        #expect(bloqueo?.explicacion?.isEmpty == false)
        #expect(bloqueo?.accion?.titulo == "Cargar inventario")
    }

    @Test("Diagnóstico sin modelos del inventario se explica y ofrece instalar uno")
    func diagnosticoSinModelos() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "civitai:28907", tarea: .diagnosticar, ocupado: false,
            modelosConversacion: [], modelo: "", herramientasUsadas: 0)
        #expect(bloqueo == .sinModeloConversacion)
        #expect(bloqueo?.explicacion?.contains("modelo de conversación") == true)
        #expect(bloqueo?.explicacion?.contains("Ficha y Razonamiento") == true)
        #expect(bloqueo?.accion == .instalarModelo)
        #expect(bloqueo?.accion?.titulo == "Instalar lo que falta")
    }

    @Test("Un modelo elegido que ya no está en el inventario se corrige con una acción")
    func modeloFueraDelInventario() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "civitai:28907", tarea: .diagnosticar, ocupado: false,
            modelosConversacion: modelos, modelo: "modelo-borrado", herramientasUsadas: 0)
        #expect(bloqueo == .modeloFueraDelInventario)
        #expect(bloqueo?.accion == .elegirModelo)
    }

    @Test("Agotadas las cuatro herramientas, el bloqueo ofrece empezar de nuevo")
    func limiteHerramientas() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "civitai:28907", tarea: .diagnosticar, ocupado: false,
            modelosConversacion: modelos, modelo: modelos[0], herramientasUsadas: 4)
        #expect(bloqueo == .limiteHerramientas)
        #expect(bloqueo?.accion == .nuevaConsulta)
    }

    @Test("Diagnóstico con modelo del inventario y menos de cuatro llamadas envía")
    func diagnosticoListo() {
        #expect(bloqueoEnvioAsistente(
            texto: "civitai:28907", tarea: .diagnosticar, ocupado: false,
            modelosConversacion: modelos, modelo: modelos[1], herramientasUsadas: 3) == nil)
    }

    @Test("Consultando no se envía; el resultado ya muestra el progreso")
    func consultando() {
        let bloqueo = bloqueoEnvioAsistente(
            texto: "Qwen/Qwen3.5-0.8B", tarea: .muestreoFicha, ocupado: true,
            modelosConversacion: modelos, modelo: modelos[0], herramientasUsadas: 0)
        #expect(bloqueo == .consultando)
        #expect(bloqueo?.explicacion == nil)
    }

    @Test("Todo bloqueo que deja el botón muerto en reposo trae motivo y acción")
    func bloqueosConSalida() {
        for bloqueo in [BloqueoEnvioAsistente.sinModeloConversacion,
                        .modeloFueraDelInventario, .limiteHerramientas] {
            #expect(bloqueo.explicacion?.isEmpty == false)
            #expect(bloqueo.accion != nil)
        }
    }

    @Test("Lo que Brida está haciendo se anuncia en el resultado, no como «sin análisis»")
    func progresoAutopiloto() {
        #expect(cargaAutopiloto(.diagnosticando) == "lo que puede ir mal")
        #expect(cargaAutopiloto(.preparando) == "cómo arreglarlo")
        #expect(cargaAutopiloto(.aplicando) == "el arreglo")
        #expect(cargaAutopiloto(.inactivo) == nil)
        #expect(cargaAutopiloto(.listo) == nil)
        #expect(cargaAutopiloto(.enCurso) == nil)
        #expect(cargaAutopiloto(.error("x")) == nil)
    }

    @Test("El desenlace del Autopiloto se muestra aunque `fase` siga inactiva")
    func desenlaceVisible() {
        #expect(hayDesenlaceAutopiloto(.listo))
        #expect(hayDesenlaceAutopiloto(.enCurso))
        #expect(hayDesenlaceAutopiloto(.error("El backend no respondió.")))
        #expect(!hayDesenlaceAutopiloto(.inactivo))
        #expect(!hayDesenlaceAutopiloto(.diagnosticando))
        #expect(!hayDesenlaceAutopiloto(.preparando))
        #expect(!hayDesenlaceAutopiloto(.aplicando))
    }
}

@Suite("Modelos de conversación del Asistente", .estadoDePruebaPropio)
struct ModelosConversacionTests {
    @Test("Un modelo de lenguaje sin modalidad declarada sigue siendo interlocutor")
    func lenguajeSinModalidad() {
        #expect(AlmacenApp.esConversacion(id: "qwen2.5-0.5b-instruct", motor: "llama.cpp", modalidades: []))
        #expect(AlmacenApp.esConversacion(id: "qwen3.5-0.8b", motor: "mcode", modalidades: ["texto"]))
        #expect(AlmacenApp.esConversacion(id: "haru-4b", motor: "mlx", modalidades: ["texto", "imagen"]))
    }

    @Test("Un checkpoint de imagen o un servicio de voz no se ofrecen para conversar")
    func multimediaFuera() {
        #expect(!AlmacenApp.esConversacion(
            id: "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors",
            motor: "stable-diffusion", modalidades: ["imagen"]))
        #expect(!AlmacenApp.esConversacion(
            id: "hf:openai/whisper-small@973afd24965f72e36ca33b3055d56a652f456b4d",
            motor: "mlx-audio", modalidades: ["audio_voz"]))
        #expect(!AlmacenApp.esConversacion(id: "wan2.2_ti2v_5B", motor: "diffusion", modalidades: ["video"]))
        #expect(!AlmacenApp.esConversacion(id: "musica-3b", motor: "mlx", modalidades: ["musica"]))
        #expect(!AlmacenApp.esConversacion(id: "pixal3d", motor: "tresd", modalidades: ["3d"]))
    }

    @Test("Embeddings, decisión y filas sin motor nunca son interlocutores")
    func noInterlocutores() {
        #expect(!AlmacenApp.esConversacion(id: "text-embedding-gemma", motor: "mlx", modalidades: ["texto"]))
        #expect(!AlmacenApp.esConversacion(id: "laya-multilingual", motor: "otro", modalidades: []))
        #expect(!AlmacenApp.esConversacion(id: "qwen3.5-0.8b", motor: nil, modalidades: ["texto"]))
        #expect(!AlmacenApp.esConversacion(id: "", motor: "llama.cpp", modalidades: ["texto"]))
    }
}

@Suite("Texto del panel ⌘K", .estadoDePruebaPropio)
struct PanelBusquedaTextoTests {
    @Test("El panel nombra los ámbitos reales en vez de pedir que se elijan donde no hay selector")
    func ambitosReales() {
        let texto = textoInactivoBusqueda(compacto: true, ambitos: ["catalogo", "inventario"])
        #expect(texto.contains("Catálogo"))
        #expect(texto.contains("Inventario"))
        #expect(!texto.contains("elige los ámbitos"))
        #expect(texto.contains("Abrir sección"))
    }

    @Test("Sin ámbitos elegidos el panel lo dice y señala dónde se eligen")
    func sinAmbitos() {
        let texto = textoInactivoBusqueda(compacto: true, ambitos: [])
        #expect(texto.contains("No hay ámbitos elegidos"))
        #expect(texto.contains("Búsqueda semántica"))
    }

    @Test("La sección conserva su instrucción: allí sí hay selector de ámbitos")
    func seccionIntacta() {
        #expect(textoInactivoBusqueda(compacto: false, ambitos: [])
                == "Escribe una consulta, elige los ámbitos y pulsa Intro.")
    }
}
