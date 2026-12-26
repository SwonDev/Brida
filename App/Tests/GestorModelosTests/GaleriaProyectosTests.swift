import Foundation
import Testing
@testable import GestorModelos
import GestorModelosCore

// MARK: - Cortinilla A/B

@Suite("Cortinilla A/B de la Galería", .estadoDePruebaPropio)
struct ComparadorABGaleriaTests {
    @Test("La cortinilla nunca tapa del todo una imagen y conserva la manija visible")
    func limitesDeLaCortina() {
        #expect(CortinaAB.limitar(-3) == CortinaAB.minimo)
        #expect(CortinaAB.limitar(2) == 1 - CortinaAB.minimo)
        #expect(CortinaAB.limitar(0.42) == 0.42)
        #expect(CortinaAB.limitar(.nan) == CortinaAB.fraccionInicial)
        #expect(CortinaAB.limitar(.infinity) == CortinaAB.fraccionInicial)
    }

    @Test("El puntero se convierte en fracción con el ancho real y sin ancho no inventa")
    func fraccionDelPuntero() {
        #expect(CortinaAB.fraccion(x: 250, ancho: 1000) == 0.25)
        #expect(CortinaAB.fraccion(x: 0, ancho: 0) == CortinaAB.fraccionInicial)
        #expect(CortinaAB.fraccion(x: -20, ancho: 1000) == CortinaAB.minimo)
        #expect(CortinaAB.fraccion(x: 1200, ancho: 1000) == 1 - CortinaAB.minimo)
    }

    @Test("Las flechas mueven un paso y Mayús un paso amplio, sin salir del límite")
    func pasosDeTeclado() {
        #expect(abs(CortinaAB.ajustar(0.5, pasos: 5) - 0.6) < 0.0001)
        #expect(abs(CortinaAB.ajustar(0.5, pasos: -2) - 0.46) < 0.0001)
        #expect(abs(CortinaAB.ajustar(0.5, pasos: 1, amplio: true) - 0.6) < 0.0001)
        #expect(CortinaAB.ajustar(0.02, pasos: -5) == CortinaAB.minimo)
        #expect(CortinaAB.ajustar(0.98, pasos: 5) == 1 - CortinaAB.minimo)
    }

    @Test("El lienzo usa la proporción mayor y la acota para no dejar franjas inútiles")
    func proporcionDelLienzo() {
        #expect(CortinaAB.proporcion(anchoA: 100, altoA: 100, anchoB: 300, altoB: 100) == 3)
        #expect(CortinaAB.proporcion(anchoA: 100, altoA: 200, anchoB: 400, altoB: 200) == 2)
        #expect(CortinaAB.proporcion(anchoA: 0, altoA: 0, anchoB: 0, altoB: 0) == 1.5)
        #expect(CortinaAB.proporcion(anchoA: 1, altoA: 10_000, anchoB: 10_000, altoB: 1) == 3)
    }

    @Test("La petición de una ficha viaja con prefijo propio y no se confunde con una búsqueda")
    func referenciaDeFicha() {
        let consulta = ReferenciaControlGaleria.consulta(jobId: "abc-123")
        #expect(consulta == "ficha:abc-123")
        #expect(ReferenciaControlGaleria.jobId(consulta) == "abc-123")
        #expect(ReferenciaControlGaleria.jobId("ficha:  ") == nil)
        #expect(ReferenciaControlGaleria.jobId("zorro") == nil)
        #expect(ReferenciaControlGaleria.jobId(nil) == nil)
    }

    @Test("Las referencias antiguas de voz se abren en la pestaña de audio y voz")
    func tipoDeReferenciaVoz() {
        #expect(PestanaGaleria.deTipoDeReferencia("voz") == .voz)
        #expect(PestanaGaleria.deTipoDeReferencia("audio_voz") == .voz)
        #expect(PestanaGaleria.deTipoDeReferencia("imagen") == .imagen)
        #expect(PestanaGaleria.deTipoDeReferencia("desconocido") == nil)
    }

    @Test("El porcentaje de la cortina se lee entero y en el mismo límite")
    func porcentajeLegible() {
        #expect(CortinaAB.porcentaje(0.5) == 50)
        #expect(CortinaAB.porcentaje(-1) == 2)
        #expect(CortinaAB.porcentaje(2) == 98)
    }
}

// MARK: - Resultados de la Galería en Proyectos

@Suite("Resultados de la Galería en Proyectos", .estadoDePruebaPropio)
struct ResultadosGaleriaProyectoTests {
    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("r4-23-resultados-\(UUID().uuidString)", isDirectory: true)
    }

    private func escribir(_ objeto: [String: Any], en carpeta: URL) throws {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let datos = try JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])
        try datos.write(to: carpeta.appendingPathComponent("receta.json"))
    }

    private func salida(_ raiz: URL, _ modalidad: String, _ fecha: String, _ job: String,
                        extension_: String) throws -> URL {
        let carpeta = raiz
            .appendingPathComponent(modalidad, isDirectory: true)
            .appendingPathComponent(fecha, isDirectory: true)
            .appendingPathComponent(job, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let archivo = carpeta.appendingPathComponent("salida.\(extension_)")
        try Data("contenido de prueba".utf8).write(to: archivo)
        return archivo
    }

    private func receta(imagen: URL, tipo: String, fecha: String, modelo: String) -> [String: Any] {
        [
            "tipo": tipo,
            "modo": tipo == "video" ? "txt2vid" : "txt2img",
            "modelo": ["id": modelo],
            "parametros": ["ancho": 1024, "alto": 1024],
            "salidas": [["ruta": imagen.path, "mime": "image/png"]],
            "terminada": fecha,
        ]
    }

    private func sembrar(raiz: URL) throws {
        for indice in 1...14 {
            let fecha = String(format: "2026-11-%02d", indice)
            let job = String(format: "job-%02d", indice)
            let archivo = try salida(raiz, "imagen", fecha, job, extension_: "png")
            try escribir(receta(imagen: archivo, tipo: "imagen",
                                fecha: "\(fecha) 10:00:00", modelo: "zorro-termico.safetensors"),
                         en: archivo.deletingLastPathComponent())
        }
        let video = try salida(raiz, "video", "2026-11-20", "video-uno", extension_: "mp4")
        try escribir(receta(imagen: video, tipo: "video", fecha: "2026-11-20 11:00:00",
                            modelo: "wan-2.2.safetensors"),
                     en: video.deletingLastPathComponent())
        let voz = try salida(raiz, "audio_voz", "2026-11-21", "voz-uno", extension_: "wav")
        try escribir([
            "tipo": "audio_voz", "modo": "tts", "terminada": "2026-11-21 12:00:00",
            "salidas": [["ruta": voz.path]],
        ], en: voz.deletingLastPathComponent())
        let tresD = try salida(raiz, "3d", "2026-11-22", "tresd-uno", extension_: "ply")
        try escribir([
            "tipo": "3d", "modo": "image_to_gaussian_splat",
            "plantilla": ["id": "idol", "version": 1],
            "terminada": "2026-11-22 13:00:00",
            "salidas": [["ruta": tresD.path]],
        ], en: tresD.deletingLastPathComponent())

        // Una carpeta sin salida legible no entra en Proyectos.
        let vacia = raiz.appendingPathComponent("imagen/2026-11-23/job-sin-salida", isDirectory: true)
        try FileManager.default.createDirectory(at: vacia, withIntermediateDirectories: true)
        try escribir(["tipo": "imagen", "modo": "txt2img", "salidas": [],
                      "parametros": ["ancho": 512, "alto": 512]],
                     en: vacia)
    }

    @Test("Se leen las cinco modalidades completas, sin recortar a doce")
    @MainActor
    func lecturaSinLimiteNiPrefijo() throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        try sembrar(raiz: raiz)

        let resultados = ResultadosGaleriaProyectos.leer(raiz: raiz)

        #expect(resultados.count == 17)
        #expect(resultados.filter { $0.tipo == "imagen" }.count == 14)
        #expect(Set(resultados.map(\.tipo)) == ["imagen", "video", "voz", "3d"])
        #expect(resultados.contains { $0.referencia == "imagen/job-14" })
        #expect(resultados.contains { $0.referencia == "3d/tresd-uno" })
        #expect(!resultados.contains { $0.jobId == "job-sin-salida" })
        #expect(resultados.first?.fecha == "2026-11-22 13:00:00")
    }

    @Test("La búsqueda pliega tildes y mayúsculas, exige todos los términos y no recorta")
    @MainActor
    func filtroPorSignificadoLiteral() throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        try sembrar(raiz: raiz)
        let resultados = ResultadosGaleriaProyectos.leer(raiz: raiz)

        #expect(ResultadosGaleriaProyectos.filtrar(resultados, consulta: "ZORRO TÉRMICO").count == 14)
        #expect(ResultadosGaleriaProyectos.filtrar(resultados, consulta: "termico 2026").count == 14)
        #expect(ResultadosGaleriaProyectos.filtrar(resultados, consulta: "video").count == 1)
        #expect(ResultadosGaleriaProyectos.filtrar(resultados, consulta: "   ").count == 17)
        #expect(ResultadosGaleriaProyectos.filtrar(resultados, consulta: "no-existe").isEmpty)
    }

    @Test("El nombre del catálogo entra en la búsqueda sin cambiar el nombre de archivo")
    @MainActor
    func filtroConNombreDeCatalogo() throws {
        let modelo = "flux2.safetensors"
        let resultado = ResultadoGaleriaProyecto(
            tipo: "imagen", jobId: "job-uno", modeloId: modelo,
            fecha: "2026-11-20 10:00:00", fechaTexto: "20/11/26 10:00")

        #expect(ResultadosGaleriaProyectos.filtrar([resultado], consulta: "pro",
                                                   nombresCatalogo: [modelo: "Flux 2 Pro"]).count == 1)
        #expect(ResultadosGaleriaProyectos.filtrar([resultado], consulta: "otro",
                                                   nombresCatalogo: [modelo: "Flux 2 Pro"]).isEmpty)
    }

    @Test("El título prioriza el nombre del catálogo, luego la receta propia y nunca el tipo interno")
    @MainActor
    func titulosLegibles() throws {
        let modelo = "flux2.safetensors"
        let conModelo = ResultadoGaleriaProyecto(
            tipo: "imagen", jobId: "job-uno", modeloId: modelo,
            fecha: nil, fechaTexto: nil)
        #expect(ResultadosGaleriaProyectos.titulo(conModelo, nombresCatalogo: [modelo: "Flux 2 Pro"])
                == "Flux 2 Pro")

        let voz = ResultadoGaleriaProyecto(
            tipo: "voz", jobId: "voz-uno", modeloId: nil,
            fecha: nil, fechaTexto: nil, nombreReceta: "Texto a voz")
        #expect(ResultadosGaleriaProyectos.titulo(voz, nombresCatalogo: [:]) == "Texto a voz")

        let sinDatos = ResultadoGaleriaProyecto(
            tipo: "imagen", jobId: "job-dos", modeloId: nil,
            fecha: nil, fechaTexto: nil)
        #expect(ResultadosGaleriaProyectos.titulo(sinDatos, nombresCatalogo: [:]) == "Imagen sin modelo")
    }

    @Test("El almacén lee fuera del hilo principal y aplica la consulta vigente al terminar")
    @MainActor
    func cargaYConsultaVigente() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        try sembrar(raiz: raiz)

        let almacen = AlmacenResultadosProyecto(raiz: raiz)
        almacen.actualizarConsulta("ZORRO TÉRMICO")
        await almacen.cargar()

        #expect(almacen.cargando == false)
        #expect(almacen.total == 17)
        #expect(almacen.filtrados.count == 14)

        almacen.limpiarConsulta()
        #expect(almacen.filtrados.count == 17)

        almacen.actualizarConsulta("video")
        await almacen.aplicarConsultaAhora("video")
        #expect(almacen.filtrados.count == 1)
        #expect(almacen.filtrados.first?.tipo == "video")
    }

    @Test("Una salida fuera de la página cargada se pide por identificador y abre su ficha")
    @MainActor
    func abrirFueraDeLaPagina() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let elemento: [String: Any] = [
            "job_id": "foraneo", "tipo": "video", "estado": "completado",
            "terminada": "2026-11-30 11:16:11",
            "modelo": ["id": "diffusion_models/minimax_h3_fl2va_pruned_int4_convrot.safetensors"],
            "salidas": [],
        ]
        let vacia = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "ambito": "galeria", "elementos": [], "total": 0,
        ])
        let conForaneo = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "ambito": "galeria", "elementos": [elemento], "total": 1,
        ])
        let ejecutor = EjecutorGaleriaForanea(vacia: vacia, conForaneo: conForaneo)
        let almacen = AlmacenGaleria(
            cliente: BackendCliente(ejecutor: ejecutor),
            instantanea: AlmacenInstantaneaSeccion<InstantaneaGaleria>(
                url: carpeta.appendingPathComponent("galeria.json"), activa: false))

        await almacen.abrirDesdeFuera(jobId: "foraneo", en: .video)

        #expect(almacen.pestana == .video)
        #expect(almacen.elementos.isEmpty)
        #expect(almacen.elegidoId == "foraneo")
        #expect(almacen.elementoElegido?.jobId == "foraneo")
        #expect(almacen.elementoElegido?.tipo == "video")
    }

    @Test("Una raíz ausente no bloquea: lista vacía y causa explícita")
    @MainActor
    func raizAusente() async {
        let raiz = carpetaTemporal().appendingPathComponent("no-existe", isDirectory: true)
        let almacen = AlmacenResultadosProyecto(raiz: raiz)

        await almacen.cargar()

        #expect(almacen.cargando == false)
        #expect(almacen.resultados.isEmpty)
        #expect(almacen.errorTexto == "No se encontró la carpeta de generaciones de la Galería.")
    }
}

/// Devuelve la lista vacía al leer la página y la ficha pedida cuando llega un
/// `job_id`: así se prueba el camino de una salida que no está en esa página.
private struct EjecutorGaleriaForanea: EjecutorBackend {
    let vacia: Data
    let conForaneo: Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let pideJob = jsonStdin
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .map { $0["job_id"] != nil } ?? false
        return RespuestaRunner(orden: orden, codigoSalida: 0,
                               datos: pideJob ? conForaneo : vacia)
    }
}
