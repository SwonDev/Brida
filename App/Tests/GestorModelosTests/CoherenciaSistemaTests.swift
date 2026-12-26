//
//  CoherenciaSistemaTests.swift — regresiones de las secciones de sistema:
//  historial agrupado y buscable, filas de descarga que se distinguen, ayuda
//  de la búsqueda semántica, caché con nombre y estimaciones del Estudio con
//  su procedencia.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Coherencia de las secciones de sistema", .estadoDePruebaPropio)
struct CoherenciaSistemaTests {
    // MARK: Historial (Actividad)

    private func entrada(_ id: String, _ fecha: String, tipo: String = "otro",
                         titulo: String = "almacenamiento", resultado: String = "completado",
                         detalle: String? = nil, objeto: String? = nil) -> EntradaHistorialOperaciones {
        EntradaHistorialOperaciones(id: id, fecha: fecha, tipo: tipo, titulo: titulo,
                                    objeto: objeto, resultado: resultado, fuente: "trabajo",
                                    detalle: detalle)
    }

    @Test("Las entradas idénticas seguidas se agrupan y conservan su recuento")
    func historialAgrupaRepetidas() {
        let entradas = [
            entrada("trabajo:1", "2026-11-27 04:00:00"),
            entrada("trabajo:2", "2026-11-27 03:00:00"),
            entrada("trabajo:3", "2026-11-27 02:00:00"),
            entrada("trabajo:4", "2026-11-27 01:00:00", tipo: "generacion",
                    titulo: "Generación imagen txt2img"),
        ]
        let grupos = HistorialEdicion.agruparRepetidas(entradas)
        #expect(grupos.count == 2)
        #expect(grupos[0].veces == 3)
        #expect(grupos[0].reciente.id == "trabajo:1")
        #expect(grupos[0].antigua.id == "trabajo:3")
        #expect(grupos[1].veces == 1)
        // El grupo nunca pierde entradas.
        #expect(grupos.flatMap(\.entradas).map(\.id) == entradas.map(\.id))
    }

    @Test("Una entrada distinta corta el grupo")
    func historialNoFundeNoContiguas() {
        let entradas = [
            entrada("a", "2026-11-27 04:00:00"),
            entrada("b", "2026-11-27 03:00:00", titulo: "verificación"),
            entrada("c", "2026-11-27 02:00:00"),
        ]
        #expect(HistorialEdicion.agruparRepetidas(entradas).map(\.veces) == [1, 1, 1])
    }

    @Test("La búsqueda del historial mira asunto, detalle, objeto y fuente")
    func historialBuscaPorTexto() {
        let generacion = entrada("g", "2026-11-27 04:00:00", tipo: "generacion",
                                 titulo: "Generación imagen txt2img",
                                 detalle: "comfyui, sd15-txt2img, 15,27 s, 1 salidas",
                                 objeto: "checkpoints/SD 1.5/DreamShaper8.safetensors")
        #expect(HistorialEdicion.coincide(generacion, texto: "dreamshaper"))
        #expect(HistorialEdicion.coincide(generacion, texto: "comfyui"))
        #expect(HistorialEdicion.coincide(generacion, texto: "generación"))
        #expect(HistorialEdicion.coincide(generacion, texto: "trabajo"))
        #expect(!HistorialEdicion.coincide(generacion, texto: "voz"))
        #expect(HistorialEdicion.coincide(generacion, texto: "   "))
    }

    @Test("El almacén filtra por búsqueda y pagina sin releer")
    func historialAlmacenFiltraYPagina() {
        let almacen = AlmacenHistorial()
        almacen.entradas = (0..<50).map { indice in
            entrada("trabajo:\(indice)", "2026-11-27 04:00:0\(indice % 10)",
                    detalle: indice.isMultiple(of: 2) ? "comfyui" : "hf")
        }
        #expect(almacen.entradasFiltradas.count == 50)
        almacen.busqueda = "comfyui"
        #expect(almacen.entradasFiltradas.count == 25)
        #expect(almacen.hayFiltrosActivos)
        almacen.busqueda = ""
        #expect(almacen.limiteVisibles == 40)
        almacen.mostrarMas()
        #expect(almacen.limiteVisibles == 80)
        almacen.limpiarFiltros()
        #expect(almacen.limiteVisibles == 40)
        #expect(!almacen.hayFiltrosActivos)
    }

    // MARK: Descargas

    @Test("La fila de descarga distingue fecha y archivo, no solo el resumen")
    func descargaContexto() {
        let descarga = Descarga(
            id: "job-1", resumen: "Comfy-Org/Z-Image-Turbo", estado: "hecho",
            creado: "2026-11-27 04:27:30",
            archivos: [ArchivoDescarga(nombre: "z_image_turbo_fp8.safetensors",
                                       bytesTotal: 1_000, bytesHechos: 1_000,
                                       sha256Esperado: nil, sha256Verificado: false)])
        let contexto = PresentacionDescargas.contexto(descarga)
        #expect(contexto.contains("z_image_turbo_fp8.safetensors"))
        #expect(contexto.contains("iniciada el"))
        #expect(PresentacionDescargas.nombreArchivo(descarga) == "z_image_turbo_fp8.safetensors")
    }

    @Test("Sin nombre de archivo se usa la ruta de destino")
    func descargaNombreDesdeDestino() {
        let descarga = Descarga(
            id: "job-2", resumen: "35960", estado: "hecho",
            archivoDestino: "/volumen-simulado/AI/imagen/loras/SD 1.5/animeoutline.safetensors")
        #expect(PresentacionDescargas.nombreArchivo(descarga) == "animeoutline.safetensors")
    }

    @Test("Sin archivo ni ruta, la fila se describe sin id interno")
    func descargaSinArchivoUsaTrabajo() {
        let descarga = Descarga(
            id: "7c16bf04", resumen: "Comfy-Org/Z-Image-Turbo", estado: "hecho",
            creado: "2026-11-27 04:27:30")
        let contexto = PresentacionDescargas.contexto(descarga)
        #expect(!contexto.contains("sin nombre"))
        #expect(!contexto.contains("7c16bf04"))
        #expect(contexto.contains("iniciada el"))
    }

    // MARK: Búsqueda semántica

    @Test("La ayuda de cada ámbito explica qué entra en él")
    func semanticaAyudaAmbitos() {
        #expect(PresentacionAmbito.ayuda("catalogo").contains("catálogo"))
        #expect(PresentacionAmbito.ayuda("detectados").contains("Mac"))
        #expect(PresentacionAmbito.ayuda("fichas").contains("fichas"))
        #expect(PresentacionAmbito.ayuda("inventario").contains("inventario"))
        #expect(PresentacionAmbito.ayuda("descargas").contains("descargas"))
        #expect(PresentacionAmbito.ayuda("actividad").contains("registro"))
        #expect(!PresentacionAmbito.ayuda("inventario").contains("datos locales del ámbito"))
        #expect(!PresentacionAmbito.ejemplos.isEmpty)
        #expect(PresentacionAmbito.ejemplos.allSatisfy { !$0.isEmpty })
    }

    @Test("Búsqueda semántica tiene «Actualizar» en la barra")
    func semanticaPuedeActualizar() throws {
        let seccion = try #require(Seccion.todasPorId["semantica"])
        #expect(SeccionesVistas.puedeActualizar(seccion))
    }

    // MARK: Motores

    // MARK: Estudio

    @Test("La memoria estimada usa la cifra declarada por el backend")
    func estudioDosMemorias() throws {
        let ayuda = PlanEstudio.ayudaEstimacion
        #expect(ayuda.contains("Memoria estimada"))
        #expect(ayuda.contains("la que declara el servicio local"))
        #expect(ayuda.contains("LoRAs activas"))

        let json = """
        {"id":"recurso","carpeta":"checkpoints","motor":"comfyui","nombre":"modelo",
         "bytes":4000000000,"requisitos":{"memoria_estimada_bytes":12884901888}}
        """
        let recurso = try JSONDecoder().decode(RecursoGenerar.self, from: Data(json.utf8))
        let declarada = try #require(PlanEstudio.memoriaDeclaradaBackend(recurso))
        #expect(declarada.contains("12"))
        // Con la cifra declarada, la barra y la ficha del modelo coinciden; la
        // fórmula local solo se usa cuando el backend no la declara.
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: recurso.bytes, declarada: 12_884_901_888)?.contains("12") == true)
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: recurso.bytes) != declarada)
    }

    @Test("El tamaño de componentes se dice en GB, como en la barra")
    func componentesEnGiB() {
        let texto = FormatoNumeros.bytes(1_700_000_000)
        #expect(texto.contains("GB"))
        #expect(!texto.contains("iB"))
    }
}
