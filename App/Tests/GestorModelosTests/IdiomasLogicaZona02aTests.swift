//
//  IdiomasLogicaZona02aTests.swift — textos traducidos usados en la lógica de la zona 02a
//
//  Comprueba en es, en y zh-Hans que las decisiones de la zona se toman con
//  datos crudos y que el texto se traduce solo al pintar: nada se decide
//  comparando mensajes, etiquetas o valores traducidos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Lógica con textos traducidos", .estadoDePruebaPropio)
@MainActor
struct IdiomasLogicaZona02aTests {
    private let idiomas: [SeleccionIdiomaApp] = [.espanol, .ingles, .chinoSimplificado]
    private let sdxlId = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
    private let h3Id = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
    private let vaeAudioId = "vae/huggingface/minimax_h3_audio_vae_fp32.safetensors"

    @discardableResult
    private func activar(_ seleccion: SeleccionIdiomaApp) -> IdiomaApp {
        IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
    }

    // MARK: Autocomprobación

    @Test("La autocomprobación del núcleo no acusa el catálogo en es, en ni zh-Hans")
    func autocomprobacionNucleo() {
        for seleccion in idiomas {
            activar(seleccion)
            #expect(FormatoNumeros.archivos(2) == TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.007"))
            let fallos = AutocomprobacionInstalacion.comprobarNucleo()
            #expect(!fallos.contains(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.008")),
                    "el catálogo del núcleo se acusa como roto en \(seleccion.rawValue)")
        }
    }

    // MARK: Exportación de benchmarks

    @Test("El aviso de exportación conserva su tono y se traduce al cambiar de idioma")
    func exportacionTono() {
        activar(.ingles)
        let error = ResultadoVisibleExportacion.errorEscritura
        #expect(error.esError)
        #expect(error.texto == "Write error: the file couldn’t be saved.")
        activar(.chinoSimplificado)
        #expect(error.esError)
        #expect(error.texto == "写入错误：无法保存文件。")
        #expect(ResultadoVisibleExportacion.errorPreparar.esError)
        #expect(ResultadoVisibleExportacion.errorPreparar.texto == "准备导出时出错。")
        #expect(!ResultadoVisibleExportacion.cancelada.esError)
        #expect(ResultadoVisibleExportacion.guardado(archivo: "a.json").texto == "已保存到 a.json。")
    }

    // MARK: Comparación y tarjeta de benchmarks

    private func ejecucionesSinHardware() throws -> [EjecucionBenchmark] {
        let json = SemillaCapturaBarra.comparacionBenchmark
            .replacingOccurrences(of: "\"chip\"", with: "\"chip_retirado\"")
            .replacingOccurrences(of: "\"ram_gib\"", with: "\"ram_retirado\"")
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: Data(json.utf8))
        return Array(historial.ejecuciones.prefix(2))
    }

    @Test("La comparación no toma «Sin dato» por un valor al cambiar de idioma")
    func comparacionDatosCrudos() throws {
        let dos = try ejecucionesSinHardware()
        for (primero, segundo) in [(SeleccionIdiomaApp.ingles, SeleccionIdiomaApp.chinoSimplificado),
                                   (.chinoSimplificado, .ingles), (.espanol, .ingles)] {
            activar(primero)
            let resultado = ResultadoComparacion.evaluar(dos)
            let ram = try #require(resultado.campos.first { $0.id == "RAM" })
            #expect(ram.faltaAlguno, "sin RAM en las dos ejecuciones falta dato")
            #expect(!ram.coincide, "dos ausencias no coinciden como valor")
            activar(segundo)
            #expect(ram.faltaAlguno)
            #expect(!ram.coincide)
            #expect(ram.valores.allSatisfy { $0 == TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.019") })
        }
    }

    @Test("La tarjeta de benchmark no marca «Hardware» sin dato aunque cambie el idioma")
    func tarjetaSeleccionInicial() throws {
        let ejecucion = try #require(try ejecucionesSinHardware().first)
        activar(.ingles)
        let datos = DatosTarjetaCompartible(ejecucion: ejecucion, hardwareLocal: { nil })
        let hardware = try #require(datos.campos.first { $0.id == "hardware" })
        #expect(hardware.valor == "No data")
        #expect(!hardware.tieneDato)
        #expect(!CompositorTarjetaBenchmark.seleccionInicial(datos).contains("hardware"))
        activar(.chinoSimplificado)
        #expect(!CompositorTarjetaBenchmark.seleccionInicial(datos).contains("hardware"))
        let local = HardwareLocal(chip: "Apple M4 Max", ramGib: 128, nucleosRendimiento: 12, nucleosEficiencia: 4)
        let conDato = DatosTarjetaCompartible(ejecucion: ejecucion, hardwareLocal: { local })
        #expect(conDato.campos.first { $0.id == "hardware" }?.tieneDato == true)
        #expect(CompositorTarjetaBenchmark.seleccionInicial(conDato).contains("hardware"))
    }

    // MARK: Comparador de modelos

    @Test("El comparador no cuenta «sin dato» como diferencia en ningún idioma")
    func comparadorDiferencias() {
        for seleccion in idiomas {
            activar(seleccion)
            let a = ComparadorModelo(id: "a", nombre: "A", origen: .inventario,
                                     modalidad: "Texto", memoriaEstimadaGib: 10)
            let b = ComparadorModelo(id: "b", nombre: "B", origen: .hf,
                                     modalidad: "Imagen", memoriaEstimadaGib: 10)
            let c = ComparadorModelo(id: "c", nombre: "C", origen: .civitai,
                                     modalidad: "Texto", memoriaEstimadaGib: nil)
            let distintos = ComparadorDatos.diferencias([a, b, c])
            #expect(distintos.contains(.modalidad))
            #expect(!distintos.contains(.memoria))
            #expect(!distintos.contains(.licencia))
            #expect(a.tieneDato(.memoria))
            #expect(!c.tieneDato(.memoria))
            #expect(!c.tieneDato(.licencia))
        }
    }

    // MARK: Chat VLM

    @Test("La insignia de Chat VLM decide «no cargado» con el estado y se traduce en los tres idiomas")
    func chatVLMInsignia() {
        for seleccion in idiomas {
            activar(seleccion)
            #expect(InsigniaServicioChatVLM.esNoCargado(modelo: "a", estadoServicio: "parado", servido: nil, interaccion: .listo, cargados: []))
            #expect(!InsigniaServicioChatVLM.esNoCargado(modelo: nil, estadoServicio: "parado", servido: nil, interaccion: .listo, cargados: []))
            #expect(!InsigniaServicioChatVLM.esNoCargado(modelo: "a", estadoServicio: "activo", servido: "a", interaccion: .listo, cargados: []))
            #expect(!InsigniaServicioChatVLM.esNoCargado(modelo: "a", estadoServicio: "parado", servido: nil, interaccion: .aplazado("sin memoria"), cargados: []))
            #expect(!InsigniaServicioChatVLM.esNoCargado(modelo: "a", estadoServicio: "parado", servido: nil, interaccion: .error("fallo"), cargados: []))
            let texto = InsigniaServicioChatVLM.texto(estadoServicio: "parado", interaccion: .listo, modeloElegido: true)
            #expect(texto == TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.002"))
        }
    }

    @Test("Las métricas del chat separan medidas y ausentes sin comparar el texto «sin dato»")
    func metricasChatVLM() {
        for seleccion in idiomas {
            activar(seleccion)
            let metricas = MetricasRespuestaVLM(decodeTokS: 38.2, decodeTokSCalculado: true)
            let filas = FilasMetricasChatVLM.filas(metricas)
            #expect(filas.map(\.tieneDato) == [false, false, true, false, false, false, false])
            #expect(FilasMetricasChatVLM.medidas(metricas).map(\.etiqueta)
                    == [TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.004")])
            #expect(FilasMetricasChatVLM.sinMedir(metricas).count == 6)
            #expect(FilasMetricasChatVLM.medidas(nil).isEmpty)
            #expect(FilasMetricasChatVLM.sinMedir(nil).count == 7)
            let sinRazonamiento = MetricasRespuestaVLM(primerTokenS: 0.42, decodeTokS: 38.2)
            #expect(sinRazonamiento.textoTTFTComparacion == FormatoNumeros.segundos(0.42))
            let conRazonamiento = MetricasRespuestaVLM(primerTokenS: 0.42, decodeTokS: 38.2,
                                                       primerTokenRazonamientoS: 0.5, tokensRazonamiento: 12)
            #expect(conRazonamiento.textoTTFTComparacion == FilasMetricasChatVLM.sinDato)
        }
    }

    // MARK: Estudio · motivo visible al generar

    private func seguimiento(_ id: String, archivo: String, estado: String) -> SeguimientoComponenteEstudio {
        SeguimientoComponenteEstudio(
            id: id, archivo: archivo, carpeta: "vae", repo: "Com-Org/prueba",
            estado: estado, bytesHechos: estado == "completado" ? 10 : 4,
            bytesTotal: 10, sha256Esperado: nil,
            sha256Verificado: estado == "completado", error: nil)
    }

    private func recursosVideoSinVaeAudio() throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        inventario.removeAll { $0["id"] as? String == vaeAudioId }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    private func almacenImagenConDescarga() throws -> (AlmacenEstudio, URL) {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("idiomas-logica-imagen-\(UUID().uuidString)")
        let almacen = AlmacenEstudio(raizGaleria: carpeta, firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        almacen.carga = .listo
        almacen.modeloId = sdxlId
        almacen.prompt = "Un faro sobre un acantilado al atardecer"
        almacen.respuestaComponentes = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_preparado_real")
        almacen.trabajosComponentes = [
            seguimiento("b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
            seguimiento("b29-job-2", archivo: "sdxl_vae.safetensors", estado: "descargando"),
        ]
        almacen.enviando = true
        return (almacen, carpeta)
    }

    private func almacenVideoConDescarga() throws -> (AlmacenEstudio, URL) {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("idiomas-logica-video-\(UUID().uuidString)")
        let almacen = AlmacenEstudio(raizGaleria: carpeta, firmador: FirmadorFalsoBrida())
        almacen.recursos = try recursosVideoSinVaeAudio()
        almacen.carga = .listo
        almacen.modoVideo = .txt2vid
        almacen.modeloVideoId = h3Id
        almacen.prompt = "Un faro con audio al amanecer"
        almacen.estadoComponentesVideo.respuesta = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_aceptado_real")
        almacen.estadoComponentesVideo.trabajos = [
            seguimiento("b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
            seguimiento("b29-job-2", archivo: "sdxl_vae.safetensors", estado: "descargando"),
        ]
        almacen.enviando = true
        return (almacen, carpeta)
    }

    @Test("Estudio muestra el avance de componentes al generar y lo oculta si no es ese motivo, en los tres idiomas")
    func estudioMotivoVisibleAlGenerar() throws {
        for seleccion in idiomas {
            activar(seleccion)
            let avance = TextosZona02a.t("estudio.imagen.descargando-componentes", "1", "2")
            let (imagen, carpetaImagen) = try almacenImagenConDescarga()
            defer {
                imagen.detenerObservador()
                try? FileManager.default.removeItem(at: carpetaImagen)
            }
            #expect(imagen.motivoBloqueo == avance)
            #expect(imagen.motivoBloqueoDetalle.esAvanceComponentes)
            #expect(imagen.motivoVisibleAlGenerar == avance)
            imagen.trabajosComponentes = [
                seguimiento("b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
                seguimiento("b29-job-2", archivo: "sdxl_vae.safetensors", estado: "completado"),
            ]
            #expect(!imagen.motivoBloqueoDetalle.esAvanceComponentes)
            #expect(imagen.motivoBloqueo != nil)
            #expect(imagen.motivoVisibleAlGenerar == nil)

            let (video, carpetaVideo) = try almacenVideoConDescarga()
            defer {
                video.detenerObservador()
                try? FileManager.default.removeItem(at: carpetaVideo)
            }
            #expect(video.motivoBloqueoVideo == avance)
            #expect(video.motivoBloqueoVideoDetalle.esAvanceComponentes)
            #expect(video.motivoVisibleAlGenerarVideo == avance)
            video.estadoComponentesVideo.trabajos = [
                seguimiento("b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
                seguimiento("b29-job-2", archivo: "sdxl_vae.safetensors", estado: "completado"),
            ]
            #expect(!video.motivoBloqueoVideoDetalle.esAvanceComponentes)
            #expect(video.motivoBloqueoVideo != nil)
            #expect(video.motivoVisibleAlGenerarVideo == nil)
        }
    }

    // MARK: Documentos

    @Test("La salud de una colección se decide con datos crudos y se traduce en los tres idiomas")
    func saludDocumentos() {
        func coleccion(_ estado: String) -> ColeccionDocumentos {
            ColeccionDocumentos(id: "col-idiomas", nombre: "Idiomas", estado: estado,
                                archivos: ConteoArchivosDocumentos(total: 0, indexados: 0, conError: 0, fragmentos: 0))
        }
        func fuente(_ estado: FuenteColeccionEstado.Estado) -> FuenteColeccionEstado {
            FuenteColeccionEstado(ruta: "fuente", esWeb: false, estado: estado)
        }
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("listo"), fuentes: [fuente(.lista)]) == .lista)
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("listo"),
                                                  fuentes: [fuente(.lista), fuente(.falta), fuente(.falta)]) == .parcial(vivas: 1, total: 3))
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("listo"), fuentes: [fuente(.inaccesible)]) == .inaccesible)
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("listo"), fuentes: [fuente(.falta)]) == .origenAusente)
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("indexando"), fuentes: [fuente(.lista)]) == .indexando)
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("fallido"), fuentes: [fuente(.lista)]) == .error)
        #expect(EvaluadorFuentesDocumentos.estado(coleccion: coleccion("listo"), fuentes: []) == .sinComprobar)
        for seleccion in idiomas {
            activar(seleccion)
            let locale = IdiomaApp.localeActiva
            #expect(EvaluadorFuentesDocumentos.salud(.lista, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.002", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.indexando, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.081", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.error, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.001", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.parcial(vivas: 1, total: 3), locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.016", "1", "3", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.inaccesible, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.074", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.origenAusente, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.075", locale: locale))
            #expect(EvaluadorFuentesDocumentos.salud(.sinComprobar, locale: locale)
                    == TextosZona02a.t("zona02a.documentosalmacendocumentosswift.015", locale: locale))
        }
    }
}
