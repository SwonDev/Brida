//
//  EnviosARealesTests — «Enviar a» por la vía real: matriz, estado de destino y
//  «Deshacer» que revierte de verdad.
//
//  No comprueba solo las reglas puras: llama a `ServicioEnvioA.ejecutar`, que
//  escribe en el almacén inyectado y deja la vuelta atrás en el registro, y
//  después ejecuta la misma vuelta atrás que pulsa el aviso.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Runner doble que devuelve la fixture pedida para cualquier orden: las
/// pruebas de Estudio y Voz solo necesitan su catálogo de recursos.
struct EjecutorRecursosFijos: EjecutorBackend, Sendable {
    let datos: Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Envíos reales", .serialized, .estadoDePruebaPropio)
@MainActor
struct EnviosARealesTests {
    // MARK: - Benchmark: ida, estado y deshacer

    @Test("Benchmark abre la pestaña y el modelo, y Deshacer devuelve lo anterior")
    func benchmarkIdaYVuelta() async throws {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("inicio")
        let motores = EstadoMotoresCompartido()
        motores.pestana = "lista"
        motores.benchmarkModelo = "modelo-anterior"
        motores.consulta = "filtro-previo"
        let almacenBenchmark = AlmacenBenchmarks()
        almacenBenchmark.modelo = "modelo-anterior"

        let modelo = filaModelo("bench-1", nombre: "Bench 1", modalidades: ["texto"])
        let ok = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .benchmark, proyectoID: nil, proyectoNombre: nil),
            modelo: modelo, generacion: nil, entradaVoz: nil,
            estado: estado, motores: motores)
        #expect(ok)
        #expect(estado.seccion.id == "motores")
        #expect(estado.solicitudControlUI?.pestana == "benchmark_texto")
        #expect(estado.solicitudControlUI?.consulta == modelo.id)
        #expect(motores.benchmarkModelo == modelo.id)

        RegistroEnviosA.compartido.ejecutarDeshacer()
        EstadoMotoresCompartido.cambioSeleccionBenchmark(motores.benchmarkModelo, en: almacenBenchmark)

        #expect(estado.seccion.id == "inicio")
        #expect(estado.solicitudControlUI?.pestana == "lista")
        #expect(estado.solicitudControlUI?.consulta == "filtro-previo")
        #expect(motores.benchmarkModelo == "modelo-anterior")
        #expect(almacenBenchmark.modelo == "modelo-anterior")
    }

    // MARK: - Proyecto: asociación real y deshacer real

    @Test("Proyecto asocia el resultado en el almacén y Deshacer lo desasocia")
    func proyectoIdaYVuelta() async throws {
        let (proyectos, limpiar, _) = try almacenDeProyectosDePrueba()
        defer { limpiar() }
        let proyecto = try proyectos.crear(nombre: "Matriz de envíos")
        let generacion = try generacionDeFixture(tipo: "imagen")
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("galeria")
        let referencia = ReglasEnvioA.referenciaEnProyecto(generacion)

        let ok = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .proyecto, proyectoID: proyecto.id,
                         proyectoNombre: proyecto.nombre),
            modelo: nil, generacion: generacion, entradaVoz: nil,
            estado: estado, proyectos: proyectos)
        #expect(ok)
        #expect(proyectos.proyecto(id: proyecto.id)?.trabajos.contains(referencia) == true)
        #expect(proyectos.proyectoSeleccionadoID == proyecto.id)
        #expect(estado.seccion.id == "proyectos")

        RegistroEnviosA.compartido.ejecutarDeshacer()
        #expect(proyectos.proyecto(id: proyecto.id)?.trabajos.contains(referencia) == false)
    }

    @Test("Si falla el deshacer real, el aviso conserva la causa y ofrece un paso útil")
    func deshacerFallidoMuestraErrorAccionable() async throws {
        let (proyectos, limpiar, carpeta) = try almacenDeProyectosDePrueba()
        defer { limpiar() }
        let proyecto = try proyectos.crear(nombre: "Proyecto con escritura bloqueada")
        let generacion = try generacionDeFixture(tipo: "imagen")
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("galeria")

        let enviado = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .proyecto, proyectoID: proyecto.id,
                         proyectoNombre: proyecto.nombre),
            modelo: nil, generacion: generacion, entradaVoz: nil,
            estado: estado, proyectos: proyectos)
        #expect(enviado)
        #expect(proyectos.proyecto(id: proyecto.id)?.trabajos.contains(
            ReglasEnvioA.referenciaEnProyecto(generacion)) == true)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: carpeta.path)
        RegistroEnviosA.compartido.ejecutarDeshacer()

        let aviso = try #require(RegistroEnviosA.compartido.aviso)
        #expect(aviso.esError)
        #expect(aviso.texto.hasPrefix("No se pudo deshacer el envío:"))
        #expect(aviso.texto.contains("vuelve a intentarlo"))
        #expect(aviso.deshacer.map { _ in false } ?? true)
        #expect(proyectos.proyecto(id: proyecto.id)?.trabajos.contains(
            ReglasEnvioA.referenciaEnProyecto(generacion)) == true)
    }

    // MARK: - Retake: el borrador del Estudio vuelve a su estado previo

    @Test("Retake aplica la receta y Deshacer restaura prompt, semilla y aviso")
    func retakeIdaYVuelta() async throws {
        let (carpeta, limpiar) = try carpetaTemporal()
        defer { limpiar() }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: EjecutorRecursosFijos(
                datos: try Fixture.datos("generar_recursos_real"))),
            raizGaleria: carpeta,
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: carpeta.appendingPathComponent("estado-cola", isDirectory: true)))
        estudio.modalidad = .imagen
        estudio.avisoReceta = nil
        estudio.cargarColaEstudio()
        let imagen = EntradaImagenEstudio(id: "anterior", ruta: carpeta.path + "/anterior.png",
                                          nombre: "anterior.png", bytes: 1, mime: "image/png", desdeGaleria: true)
        estudio.prompt = "prompt anterior"
        estudio.negativo = "negativo anterior"
        estudio.semilla = 42
        estudio.semillaFija = true
        estudio.entradaImagen = imagen
        estudio.mascara.pintar(x: 0.5, y: 0.5)
        let mascara = estudio.mascara

        let generacion = try generacionDeFixture(tipo: "imagen")
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("galeria")
        let voz = AlmacenEstudioVoz(raizGaleria: carpeta)

        let ok = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .retake, proyectoID: nil, proyectoNombre: nil),
            modelo: nil, generacion: generacion, entradaVoz: nil,
            estado: estado, estudio: estudio, voz: voz)
        #expect(ok)
        #expect(estado.seccion.id == "estudio")
        #expect(estudio.avisoReceta?.hasPrefix("Retake de") == true)
        #expect(estudio.prompt != "prompt anterior")
        #expect(estudio.entradaImagen == nil)
        #expect(estudio.mascara.estaVacia)

        RegistroEnviosA.compartido.ejecutarDeshacer()
        #expect(estudio.prompt == "prompt anterior")
        #expect(estudio.negativo == "negativo anterior")
        #expect(estudio.semilla == 42)
        #expect(estudio.semillaFija)
        #expect(estudio.avisoReceta == nil)
        #expect(estudio.entradaImagen == imagen)
        #expect(estudio.mascara == mascara)
        estudio.tareaGuardadoCola?.cancel()
    }

    @Test("El retake de un flujo de ComfyUI vuelve a su flujo con otra semilla y no toca Imagen")
    func retakeDeFlujo() async throws {
        let (carpeta, limpiar) = try carpetaTemporal()
        defer { limpiar() }
        let estudio = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorRecursosFijos(
            datos: try Fixture.datos("generar_recursos_real"))), raizGaleria: carpeta)
        estudio.prompt = "prompt anterior"
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("galeria")
        let ok = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .retake, proyectoID: nil, proyectoNombre: nil),
            modelo: nil, generacion: try FlujosComfyUITests.elemento(FlujosComfyUITests.recetaDeFlujo()), entradaVoz: nil,
            estado: estado, estudio: estudio, voz: AlmacenEstudioVoz(raizGaleria: carpeta))
        #expect(ok)
        #expect(estado.seccion.id == "estudio")
        #expect(estudio.recetaDeFlujo?.otraSemilla == true)
        #expect(estudio.prompt == "prompt anterior")
        #expect(estudio.avisoReceta == nil)
    }

    // MARK: - Clonación: la muestra y el modo vuelven atrás

    @Test("Clonación carga la muestra y Deshacer restaura el modo y el archivo")
    func clonacionIdaYVuelta() async throws {
        let (carpeta, limpiar) = try carpetaTemporal()
        defer { limpiar() }
        let muestra = carpeta.appendingPathComponent("muestra.wav")
        let origen = try #require(Bundle.module.url(forResource: "voz_muestra", withExtension: "wav"))
        try Data(contentsOf: origen).write(to: muestra)

        let voz = AlmacenEstudioVoz(
            cliente: BackendCliente(ejecutor: EjecutorRecursosFijos(
                datos: try Fixture.datos("recursos_voz_real"))),
            raizGaleria: carpeta)
        voz.modo = "tts"
        voz.archivo = nil
        voz.seleccionGaleria = nil

        let receta = try JSONDecoder().decode(
            RecetaVozGaleria.self, from: Data(#"{"tipo":"audio_voz","modo":"clonacion"}"#.utf8))
        let entrada = EntradaVozGaleria(id: "voz-1", carpeta: carpeta, receta: receta,
                                        audio: muestra, transcripcion: nil)
        let estudio = AlmacenEstudio(raizGaleria: carpeta)
        estudio.modalidad = .imagen
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try seccion("galeria")

        let ok = await ServicioEnvioA.ejecutar(
            DestinoEnvio(tipo: .clonacionVoz, proyectoID: nil, proyectoNombre: nil),
            modelo: nil, generacion: nil, entradaVoz: entrada,
            estado: estado, estudio: estudio, voz: voz)
        #expect(ok)
        #expect(estado.seccion.id == "estudio")
        #expect(voz.modo == "clonacion")
        #expect(voz.archivo?.id == "voz-1")
        #expect(estudio.modalidad == .voz)

        RegistroEnviosA.compartido.ejecutarDeshacer()
        #expect(voz.modo == "tts")
        #expect(voz.archivo == nil)
        #expect(voz.seleccionGaleria == nil)
        #expect(estudio.modalidad == .imagen)
    }

    // MARK: - Matriz origen → destino

    @Test("Cada origen ofrece exactamente los destinos que puede abrir")
    func matrizDeDestinos() throws {
        let texto = filaModelo("t1", nombre: "Texto", modalidades: ["texto"])
        let imagen = filaModelo("i1", nombre: "Imagen", modalidades: ["imagen"])
        let voz = try generacionDeFixture(tipo: "audio_voz")
        let imagenGenerada = try generacionDeFixture(tipo: "imagen")
        let proyecto = ProyectoLocal(nombre: "Campaña")

        // Modelo de texto: benchmark. Modelo de imagen: ninguno.
        let destinosTexto = ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .modelo, referencia: texto.id),
            modelo: texto, generacion: nil, proyectos: [proyecto], hayMuestraVoz: false
        )
        #expect(destinosTexto.map(\.tipo) == [.benchmark])
        var destinoElegido: DestinoEnvio?
        let accionesMenu = AccionesMenuEnvioA.crear(destinos: destinosTexto) { destinoElegido = $0 }
        #expect(accionesMenu.map(\.titulo) == destinosTexto.map(\.titulo))
        let accionBenchmark = try #require(accionesMenu.first)
        accionBenchmark.accion()
        #expect(destinoElegido?.tipo == .benchmark)
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .modelo, referencia: imagen.id),
            modelo: imagen, generacion: nil, proyectos: [proyecto], hayMuestraVoz: false
        ).isEmpty)

        // Generación de voz con muestra: proyecto, retake y clonación.
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .generacion, referencia: voz.jobId),
            modelo: nil, generacion: voz, proyectos: [proyecto], hayMuestraVoz: true
        ).map(\.tipo) == [.proyecto, .retake, .clonacionVoz])

        // Voz sin muestra: no inventa clonación.
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .generacion, referencia: voz.jobId),
            modelo: nil, generacion: voz, proyectos: [proyecto], hayMuestraVoz: false
        ).map(\.tipo) == [.proyecto, .retake])

        // Imagen: proyecto y retake, nunca clonación.
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .generacion, referencia: imagenGenerada.jobId),
            modelo: nil, generacion: imagenGenerada, proyectos: [proyecto], hayMuestraVoz: true
        ).map(\.tipo) == [.proyecto, .retake])

        // Proyecto que ya tiene la referencia: no se ofrece dos veces.
        let yaAsociado = ProyectoLocal(
            nombre: "Campaña",
            trabajos: [ReglasEnvioA.referenciaEnProyecto(imagenGenerada)])
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .generacion, referencia: imagenGenerada.jobId),
            modelo: nil, generacion: imagenGenerada, proyectos: [yaAsociado], hayMuestraVoz: false
        ).map(\.tipo) == [.retake])

        // Otras entidades no inventan destinos.
        #expect(ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .motor, referencia: "mtplx"),
            modelo: nil, generacion: nil, proyectos: [proyecto], hayMuestraVoz: false
        ).isEmpty)
    }

    // MARK: - Ayudas

    private func seccion(_ id: String) throws -> Seccion {
        try #require(Seccion.todasPorId[id])
    }

    private func filaModelo(_ id: String, nombre: String, modalidades: [String]) -> FilaModelo {
        let snapshot = ModeloSnapshot(
            idBackend: id, nombre: nombre, motor: "mtplx", servidorPropio: false,
            activo: false, trabajando: false, ramGib: nil, usuarios: [],
            contexto: nil, vision: false, opcionesContexto: [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil)
        return FilaModelo(
            resumen: ResumenModelo.construir(modelo: snapshot, medidas: nil, pruebas: []),
            medicion: nil,
            modalidades: modalidades)
    }

    /// Receta real de la fixture de `generaciones`: `reutilizable` exige receta
    /// y tipo válido.
    private func generacionDeFixture(tipo: String) throws -> ElementoGaleria {
        let respuesta = try Fixture.decodificar(RespuestaListarGeneraciones.self, "generaciones_listar")
        return try #require(respuesta.elementos.first { $0.tipo == tipo && $0.receta != nil })
    }

    private func carpetaTemporal() throws -> (URL, () -> Void) {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("ux01e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return (carpeta, { try? FileManager.default.removeItem(at: carpeta) })
    }

    private func almacenDeProyectosDePrueba() throws -> (AlmacenProyectos, () -> Void, URL) {
        let (carpeta, limpiar) = try carpetaTemporal()
        let repositorio = RepositorioProyectosLocal(
            archivo: carpeta.appendingPathComponent("proyectos.json"))
        let restaurarYLimpiar = {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: carpeta.path)
            limpiar()
        }
        return (AlmacenProyectos(repositorio: repositorio), restaurarYLimpiar, carpeta)
    }
}
