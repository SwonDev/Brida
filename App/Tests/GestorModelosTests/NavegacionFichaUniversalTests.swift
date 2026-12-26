import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor EjecutorActualizacionesFicha: EjecutorBackend {
    private let datos: Data
    private var bloqueoInicial = true
    private var solicitudIniciada = false
    private var inicioPendiente: CheckedContinuation<Void, Never>?
    private var respuestaPendiente: CheckedContinuation<RespuestaRunner, any Error>?
    private var llamadas = 0

    init(datos: Data) { self.datos = datos }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        llamadas += 1
        if bloqueoInicial {
            bloqueoInicial = false
            solicitudIniciada = true
            inicioPendiente?.resume()
            inicioPendiente = nil
            return try await withCheckedThrowingContinuation { continuacion in
                respuestaPendiente = continuacion
            }
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func esperarSolicitud() async {
        guard !solicitudIniciada else { return }
        await withCheckedContinuation { inicioPendiente = $0 }
    }

    func completarPrimeraSolicitud() {
        guard let respuestaPendiente else { return }
        self.respuestaPendiente = nil
        respuestaPendiente.resume(returning: RespuestaRunner(
            orden: .actualizacionesElementoElementos, codigoSalida: 0, datos: datos))
    }

    func numeroDeLlamadas() -> Int { llamadas }
}

private actor EjecutorGeneracionesFicha: EjecutorBackend {
    private let paginaInicial: Data
    private let paginaSiguiente: Data
    private var solicitudes: [Data] = []

    init(paginaInicial: Data, paginaSiguiente: Data) {
        self.paginaInicial = paginaInicial
        self.paginaSiguiente = paginaSiguiente
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .generacionesListar, let jsonStdin,
              let solicitud = try JSONSerialization.jsonObject(with: jsonStdin) as? [String: Any] else {
            throw ErrorBackend.datosNoValidos("La ficha debía solicitar generaciones con una consulta JSON")
        }
        solicitudes.append(jsonStdin)
        let datos = solicitud["cursor"] as? String == "pagina-video" ? paginaSiguiente : paginaInicial
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func solicitudesRealizadas() -> [Data] { solicitudes }
}

private struct DatosRelacionesSulphur: Decodable {
    let descargas: [Descarga]
    let generaciones: [ElementoGaleria]
    let actualizaciones: [ElementoActualizable]
}

@Suite("Rutas de ficha universal", .estadoDePruebaPropio)
struct NavegacionFichaUniversalTests {
    private var raizBorrador: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func fuente(_ ruta: String) throws -> String {
        try String(contentsOf: raizBorrador.appendingPathComponent("App/Sources/GestorModelos")
            .appendingPathComponent(ruta), encoding: .utf8)
    }

    private func descargasSulphurDeFixture() throws -> [Descarga] {
        let url = raizBorrador.appendingPathComponent(
            "App/BarraBrida/Tests/BridaBarraTests/Fixtures/descargas.json")
        return try JSONDecoder().decode([Descarga].self, from: Data(contentsOf: url))
    }

    private func relacionesSulphurReales() throws -> DatosRelacionesSulphur {
        let url = raizBorrador.appendingPathComponent(
            "App/Tests/GestorModelosTests/Fixtures/nav-descarga-sulphur-real.json")
        return try JSONDecoder().decode(DatosRelacionesSulphur.self, from: Data(contentsOf: url))
    }

    private func filaModeloReal(_ id: String, nombre: String, motor: String?) -> FilaModelo {
        FilaModelo(modelo: ModeloSnapshot(
            idBackend: id, nombre: nombre, motor: motor, servidorPropio: false,
            activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil,
            vision: false, opcionesContexto: [], razonamiento: nil,
            razonamientoForzar: false, nivelesRazonamiento: [], motores: [],
            motorElegido: nil, tokS: nil), medicion: nil)
    }

    private func lorasDeFixtureReal() throws -> [LoRaGeneracion] {
        let url = raizBorrador.appendingPathComponent(
            "App/Tests/GestorModelosTests/Fixtures/generaciones_listar.json")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let generaciones = try #require(raiz["elementos"] as? [[String: Any]])
        let registros = generaciones.flatMap { $0["loras"] as? [[String: Any]] ?? [] }
        return try registros.map { registro in
            try JSONDecoder().decode(LoRaGeneracion.self,
                                     from: JSONSerialization.data(withJSONObject: registro))
        }
    }

    @Test("Los diez tipos abren su sección propietaria")
    func diezTipos() {
        #expect(TipoEntidadFicha.allCases.count == 10)
        #expect(IdFichaUniversal(tipo: .grafo, referencia: "modelo:modelo-a").seccion == "inventario")
        #expect(IdFichaUniversal(tipo: .modelo, referencia: "modelo-a").seccion == "inventario")
        #expect(IdFichaUniversal(tipo: .motor, referencia: "mlx-lm").seccion == "motores")
        #expect(IdFichaUniversal(tipo: .lora, referencia: "lora-a").seccion == "civitai")
        #expect(IdFichaUniversal(tipo: .generacion, referencia: "job-a").seccion == "galeria")
        #expect(IdFichaUniversal(tipo: .receta, referencia: "job-a").seccion == "galeria")
        #expect(IdFichaUniversal(tipo: .chat, referencia: UUID().uuidString).seccion == "asistente")
        #expect(IdFichaUniversal(tipo: .proyecto, referencia: UUID().uuidString).seccion == "proyectos")
        #expect(IdFichaUniversal(tipo: .descarga, referencia: "descarga-a").seccion == "descargas")
        #expect(IdFichaUniversal(tipo: .actualizacion, referencia: "motor:mlx-lm").seccion == "motores")
        #expect(IdFichaUniversal(tipo: .actualizacion, referencia: "modelo:modelo-a").seccion == "inventario")
    }

    @Test("Una ficha entrega el identificador de registro y la pestaña exactos")
    func filtroPorTipo() {
        let generacion = IdFichaUniversal(
            tipo: .generacion,
            referencia: "job-a",
            pestanaGaleria: PestanaGaleria.video.rawValue)
        #expect(generacion.consultaSeccion == ReferenciaControlGaleria.consulta(jobId: "job-a"))
        #expect(generacion.pestanaSeccion == PestanaGaleria.video.rawValue)

        let motor = IdFichaUniversal(tipo: .actualizacion, referencia: "motor:mlx-lm")
        #expect(motor.consultaSeccion == "mlx-lm")
        #expect(motor.pestanaSeccion == ModoVistaMotores.lista.rawValue)

        let runtime = IdFichaUniversal(tipo: .actualizacion, referencia: "runtime:mlx")
        #expect(runtime.consultaSeccion == "mlx")
        #expect(runtime.pestanaSeccion == ModoVistaMotores.runtimes.rawValue)
    }

    @Test("La identidad de ventana no depende del título ni de la pestaña")
    func identidadEstable() {
        let primero = IdFichaUniversal(tipo: .modelo, referencia: "modelo-a", titulo: "Uno")
        let segundo = IdFichaUniversal(tipo: .modelo, referencia: "modelo-a", titulo: "Dos")
        #expect(primero == segundo)
        #expect(primero.hashValue == segundo.hashValue)
    }

    @Test("Los identificadores persistidos antes del filtro Civitai siguen decodificando")
    func compatibilidadCodableAnterior() throws {
        let datos = Data(#"{"tipo":"modelo","referencia":"modelo-a","titulo":null,"pestanaGaleria":null}"#.utf8)
        let ficha = try JSONDecoder().decode(IdFichaUniversal.self, from: datos)
        #expect(ficha.referencia == "modelo-a")
        #expect(ficha.consultaCivitai == nil)
    }

    @Test("La ficha de modelo conserva todos sus motores y evita duplicarlos")
    func motoresDelModelo() {
        let modelo = ModeloSnapshot(
            idBackend: "modelo-a", nombre: "Modelo A", motor: "llamacpp", servidorPropio: false,
            activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: ["llamacpp", "mlx", "vllm"], motorElegido: "mlx", tokS: nil)
        #expect(RelacionModeloFichaUniversal.motoresDelModelo(modelo) == ["mlx", "llamacpp", "vllm"])
    }

    @Test("Las actualizaciones requieren identidad exacta y categoría modelo")
    func actualizacionesExactas() throws {
        #expect(ResolucionRelacionesFicha.modeloCoincidente(
            conIDActualizacion: "modelo:inkling-2-mini", modeloIDs: ["inkling-2-mini"]) == "inkling-2-mini")
        #expect(ResolucionRelacionesFicha.modeloCoincidente(
            conIDActualizacion: "MODELO:Inkling-2-Mini", modeloIDs: ["inkling-2-mini"]) == "inkling-2-mini")
        #expect(ResolucionRelacionesFicha.modeloCoincidente(
            conIDActualizacion: "modelo:missing-model", modeloIDs: ["inkling-2-mini"]) == nil)
        #expect(ResolucionRelacionesFicha.actualizacionID(
            "modelo:inkling-2-mini", categoria: .modelo, modeloID: "inkling-2-mini"))
        #expect(!ResolucionRelacionesFicha.actualizacionID(
            "modelo:inkling-2-mini-afinado", categoria: .modelo, modeloID: "inkling-2-mini"))
        #expect(!ResolucionRelacionesFicha.actualizacionID(
            "motor:inkling-2-mini", categoria: .motor, modeloID: "inkling-2-mini"))

        let ficha = try fuente("FichaEntidadUniversal.swift")
        #expect(ficha.contains("guard let modeloID = ResolucionRelacionesFicha.modeloCoincidente("))
        #expect(ficha.contains("let coincidencia = modelos.first(where: { $0.id == modeloID }) else { break }"))
        #expect(ficha.contains("item.modelo?.id == coincidencia.id"))
        #expect(!ficha.contains("item.modelo?.id == coincidencia?.id"))
    }

    @Test("La descarga relaciona el repo exacto sin coincidencias parciales")
    func identidadDescarga() {
        #expect(ResolucionRelacionesFicha.descargaCoincide(
            "SulphurAI/Sulphur-3 (componente-comfyui)", modeloID: "sulphurai/sulphur-3",
            nombreModelo: "Sulphur 3"))
        #expect(ResolucionRelacionesFicha.descargaCoincide(
            "hf:SulphurAI/Sulphur-3", modeloID: "sulphurai/sulphur-3", nombreModelo: "Sulphur 3"))
        #expect(!ResolucionRelacionesFicha.descargaCoincide(
            "org/modelo-extra", modeloID: "org/modelo", nombreModelo: "Modelo"))
    }

    @Test("La ficha de LoRA consulta Civitai por nombre y nunca por ruta local")
    func consultaLoRA() {
        let conNombre = IdFichaUniversal(tipo: .lora, referencia: "loras/SD 1.5/add_detail.safetensors",
                                         titulo: "Detail Tweaker")
        let sinNombre = IdFichaUniversal(tipo: .lora, referencia: "loras/SD 1.5/add_detail.safetensors")
        #expect(conNombre.seccion == "civitai")
        #expect(conNombre.consultaSeccion == "Detail Tweaker")
        #expect(sinNombre.consultaSeccion.isEmpty)
        #expect(IdFichaUniversal(tipo: .lora,
                                 referencia: "loras/SD 1.5/add_detail.safetensors",
                                 titulo: "loras/SD 1.5/add_detail.safetensors")
            .consultaSeccion.isEmpty)
        #expect(IdFichaUniversal(tipo: .lora, referencia: "lora-real",
                                 titulo: "https://huggingface.co/SulphurAI/Sulphur-3")
            .consultaSeccion.isEmpty)
        #expect(ResolucionRelacionesFicha.consultaLoRA(
            nombre: "s3_raw_lora.safetensors", sha256: nil,
            referencia: "loras/huggingface/s3_raw_lora.safetensors") == "s3_raw_lora")
        #expect(ResolucionRelacionesFicha.consultaLoRA(
            nombre: "loras/huggingface/s3_raw_lora.safetensors", sha256: nil,
            referencia: "loras/huggingface/s3_raw_lora.safetensors") == nil)
        #expect(ResolucionRelacionesFicha.consultaLoRA(
            nombre: "/Users/modelos/s3_raw_lora.safetensors", sha256: nil,
            referencia: "/Users/modelos/s3_raw_lora.safetensors") == nil)
    }

    @Test("LoRA real usa su nombre o SHA-256, nunca la ruta local")
    func consultaLoRAConFixture() throws {
        let loras = try lorasDeFixtureReal()
        let loraDeArchivo = try #require(loras.first { $0.nombre?.hasSuffix(".safetensors") == true })
        let hash = try #require(loraDeArchivo.sha256)
        let ruta = try #require(loraDeArchivo.id)
        let busquedaHash = ResolucionRelacionesFicha.consultaLoRA(
            nombre: loraDeArchivo.nombre, sha256: hash, referencia: ruta)
        #expect(busquedaHash == hash)
        let relacion = try #require(ResolucionRelacionesFicha.relacionLoRA(loraDeArchivo))
        #expect(relacion.destino.referencia == ruta)
        #expect(relacion.destino.consultaSeccion == hash)
        #expect(!relacion.titulo.contains("loras/"))

        let loraConNombre = try #require(loras.first {
            guard let nombre = $0.nombre else { return false }
            return !nombre.hasSuffix(".safetensors")
        })
        let nombre = try #require(loraConNombre.nombre)
        #expect(ResolucionRelacionesFicha.consultaLoRA(
            nombre: nombre, sha256: loraConNombre.sha256, referencia: loraConNombre.id ?? "") == nombre)
        let relacionPorNombre = try #require(ResolucionRelacionesFicha.relacionLoRA(loraConNombre))
        #expect(relacionPorNombre.destino.consultaSeccion == nombre)

        let ficha = IdFichaUniversal(tipo: .lora, referencia: ruta, titulo: "LoRA",
                                     consultaCivitai: busquedaHash)
        #expect(ficha.consultaSeccion == hash)
        #expect(!ficha.consultaSeccion.contains("loras/"))
        #expect(ResolucionRelacionesFicha.consultaLoRA(
            nombre: nil, sha256: nil, referencia: "loras/SD 1.5/add_detail.safetensors") == nil)
    }

    @Test("La ficha de descarga real resuelve Sulphur-3 por identidad exacta de archivo")
    func modeloDeDescargaSulphurReal() throws {
        func fila(_ id: String, _ nombre: String) -> FilaModelo {
            FilaModelo(modelo: ModeloSnapshot(
                idBackend: id, nombre: nombre, motor: "comfyui", servidorPropio: false,
                activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil,
                vision: false, opcionesContexto: [], razonamiento: nil,
                razonamientoForzar: false, nivelesRazonamiento: [], motores: [],
                motorElegido: nil, tokS: nil), medicion: nil)
        }
        let descarga = try #require(descargasSulphurDeFixture().first { $0.id == "ce4eb203" })
        let idExacto = "checkpoints/huggingface/s3.safetensors"
        let modelos = [fila("fixture-other-id", "Sulphur-3"), fila(idExacto, "Sulphur-3")]
        let resultado = try #require(ResolucionRelacionesFicha.modeloDeDescarga(descarga, modelos: modelos))
        #expect(resultado.id == idExacto)
        #expect(resultado.modelo.nombre == "Sulphur-3")
        #expect(ResolucionRelacionesFicha.modeloDeDescarga(descarga, modelos: [modelos[0]]) == nil)
        let duplicado = fila(idExacto, "Sulphur-3")
        #expect(ResolucionRelacionesFicha.modeloDeDescarga(descarga, modelos: [modelos[1], duplicado]) == nil)
    }

    @Test("Las descargas reales de Sulphur distinguen el LoRA del modelo del mismo repo")
    func recursoDescargadoSulphurReal() throws {
        let fixture = try relacionesSulphurReales()
        let lora = try #require(fixture.descargas.first { $0.id == "b954513a" })
        let modelo = try #require(fixture.descargas.first { $0.id == "ce4eb203" })

        #expect(lora.elementoDescargado?.tipo == .lora)
        #expect(lora.elementoDescargado?.archivo == "s3_raw_lora.safetensors")
        #expect(lora.elementoDescargado?.referenciaComfyUI == "loras/huggingface/s3_raw_lora.safetensors")
        #expect(lora.elementoDescargado?.sha256 == "9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f")
        #expect(modelo.elementoDescargado?.tipo == .modelo)
        #expect(modelo.elementoDescargado?.archivo == "s3.safetensors")
        #expect(modelo.elementoDescargado?.referenciaComfyUI == "checkpoints/huggingface/s3.safetensors")
        #expect(modelo.elementoDescargado?.sha256 == "410bfffc7dd999a56dbabad5c2801bd67bcdc81557abfff513155b332d8c0a64")
        #expect(ResolucionRelacionesFicha.tituloFichaDescarga(lora) == "s3_raw_lora.safetensors · LoRA")
        #expect(ResolucionRelacionesFicha.tituloFichaDescarga(modelo) == "s3.safetensors · Modelo")
        #expect(ResolucionRelacionesFicha.tituloFichaDescarga(lora)
            != ResolucionRelacionesFicha.tituloFichaDescarga(modelo))
    }

    @Test("El cargador dedicado conserva generaciones de imagen y vídeo en páginas distintas")
    @MainActor
    func cargadorGeneracionesPorIdentidadIncluyeImagenYVideo() async throws {
        let fixture = try relacionesSulphurReales()
        let descarga = try #require(fixture.descargas.first { $0.id == "b954513a" })
        let hashLoRA = "9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f"
        let idModelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int4_convrot.safetensors"
        let identidadDescarga = IdFichaUniversal(tipo: .descarga, referencia: descarga.id)
        let identidadModelo = IdFichaUniversal(tipo: .modelo, referencia: idModelo)
        let identidadLoRA = IdFichaUniversal(tipo: .lora, referencia: "loras/huggingface/s3_raw_lora.safetensors",
                                             titulo: "s3_raw_lora.safetensors", consultaCivitai: hashLoRA)

        #expect(ResolucionRelacionesFicha.identidadGeneraciones(
            para: identidadModelo, descargas: []) == .modelo(idModelo))
        #expect(ResolucionRelacionesFicha.identidadGeneraciones(
            para: identidadLoRA, descargas: [descarga]) == .lora(hashLoRA))
        #expect(ResolucionRelacionesFicha.identidadGeneraciones(
            para: identidadDescarga, descargas: [descarga]) == .lora(hashLoRA))

        let rutaFixture = raizBorrador.appendingPathComponent(
            "App/Tests/GestorModelosTests/Fixtures/nav-descarga-sulphur-real.json")
        let raiz = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: rutaFixture)) as? [String: Any])
        let videos = try #require(raiz["generaciones"] as? [[String: Any]])
        let imagen: [String: Any] = [
            "job_id": "imagen-sulphur",
            "tipo": "imagen",
            "estado": "completado",
            "motor_id": "comfyui",
            "modelo": ["id": idModelo, "familia": "h3"],
            "loras": [["id": "loras/huggingface/s3_raw_lora.safetensors",
                       "nombre": "s3_raw_lora.safetensors", "sha256": hashLoRA]]
        ]
        func respuesta(_ elementos: [[String: Any]], cursor: String? = nil) throws -> Data {
            var json: [String: Any] = [
                "version_contrato": 1,
                "ambito": "galeria",
                "elementos": elementos,
                "total": 3
            ]
            if let cursor { json["siguiente_cursor"] = cursor }
            return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        }

        let ejecutor = EjecutorGeneracionesFicha(
            paginaInicial: try respuesta([imagen], cursor: "pagina-video"),
            paginaSiguiente: try respuesta(videos))
        let contexto = ContextoFichasUniversal(clienteGeneracionesFicha: BackendCliente(ejecutor: ejecutor))
        await contexto.cargarGeneracionesRelacionadas(para: identidadDescarga, descargas: [descarga])

        let relacionadas = contexto.generacionesParaFicha(identidadDescarga, descargas: [descarga])
        #expect(relacionadas.map(\.jobId).sorted() == ["616a4c12", "9eb60d69", "imagen-sulphur"])
        #expect(relacionadas.first(where: { $0.jobId == "imagen-sulphur" })?.tipo == "imagen")
        #expect(relacionadas.filter { $0.tipo == "video" }.count == 2)

        let datosSolicitudes = await ejecutor.solicitudesRealizadas()
        var solicitudes: [[String: Any]] = []
        for datos in datosSolicitudes {
            let json = try JSONSerialization.jsonObject(with: datos)
            solicitudes.append(try #require(json as? [String: Any]))
        }
        #expect(solicitudes.count == 2)
        #expect(solicitudes.allSatisfy { $0["ambito"] as? String == "galeria" })
        #expect(solicitudes.allSatisfy { $0["lora"] as? String == hashLoRA })
        #expect(solicitudes.allSatisfy { $0["tipo"] == nil && $0["limite"] == nil && $0["modelo"] == nil })
        #expect(solicitudes[0]["cursor"] == nil)
        #expect(solicitudes[1]["cursor"] as? String == "pagina-video")
    }

    @Test("La descarga real del LoRA enlaza bases, usos, estado y motor, sin receta directa")
    func relacionesLoRASulphurReal() throws {
        let fixture = try relacionesSulphurReales()
        let descarga = try #require(fixture.descargas.first { $0.id == "b954513a" })
        let relaciones = ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: [], generaciones: fixture.generaciones,
            actualizaciones: fixture.actualizaciones)
        let lora = try #require(relaciones.first { $0.destino.tipo == .lora })
        let hash = "9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f"

        #expect(lora.destino.consultaSeccion == hash)
        #expect(lora.destino.consultaSeccion != lora.destino.referencia)
        #expect(relaciones.filter { $0.destino.tipo == .generacion }.map(\.destino.referencia).sorted()
            == ["616a4c12", "9eb60d69"])
        let base = try #require(relaciones.first { $0.destino.tipo == .modelo })
        #expect(base.destino.referencia == "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int4_convrot.safetensors")
        #expect(base.titulo == "MiniMax H3")
        #expect(base.detalle == "Modelo base compatible")
        #expect(!base.navegable)
        #expect(relaciones.contains { $0.destino.tipo == .motor && $0.destino.referencia == "comfyui" })
        let actualizacion = try #require(relaciones.first { $0.destino.tipo == .actualizacion })
        #expect(actualizacion.detalle == "Al día")
        #expect(!relaciones.contains { $0.destino.tipo == .receta })
    }

    @Test("La descarga real del checkpoint enlaza el modelo, su actualización y el motor")
    func relacionesModeloSulphurReal() throws {
        let fixture = try relacionesSulphurReales()
        let descarga = try #require(fixture.descargas.first { $0.id == "ce4eb203" })
        let id = "checkpoints/huggingface/s3.safetensors"
        let fila = filaModeloReal(id, nombre: "Sulphur-3", motor: "comfyui")
        let relaciones = ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: [fila], generaciones: fixture.generaciones,
            actualizaciones: fixture.actualizaciones)

        #expect(relaciones.contains { $0.destino.tipo == .modelo && $0.destino.referencia == id })
        #expect(relaciones.contains { $0.destino.tipo == .actualizacion && $0.detalle == "Al día" })
        #expect(relaciones.contains { $0.destino.tipo == .motor && $0.destino.referencia == "comfyui" })
        #expect(!relaciones.contains { $0.destino.tipo == .lora })
        #expect(!relaciones.contains { $0.destino.tipo == .generacion })
        #expect(!relaciones.contains { $0.destino.tipo == .receta })
    }

    @Test("El estado de actualización de una descarga siempre es determinista")
    func estadoActualizacionDescargaDeterminista() {
        #expect(ResolucionRelacionesFicha.estadoActualizacionDescarga(nil) == "Al día")
        #expect(ResolucionRelacionesFicha.estadoActualizacionDescarga("al_dia") == "Al día")
        #expect(ResolucionRelacionesFicha.estadoActualizacionDescarga("actualizacion") == "Disponible")
    }

    @Test("La actualización disponible se enlaza por la identidad exacta del modelo descargado")
    func actualizacionDisponibleDeDescarga() throws {
        let fixture = try relacionesSulphurReales()
        let descarga = try #require(fixture.descargas.first { $0.id == "ce4eb203" })
        let id = "checkpoints/huggingface/s3.safetensors"
        let modelo = filaModeloReal(id, nombre: "Sulphur-3", motor: "comfyui")
        let datos = Data(#"{"id":"modelo:checkpoints/huggingface/s3.safetensors","categoria":"modelo","nombre":"Sulphur-3","canal":"estable","automatico":false,"estado":"actualizacion","acciones":[]}"#.utf8)
        let actualizacion = try JSONDecoder().decode(ElementoActualizable.self, from: datos)
        let relaciones = ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: [modelo], generaciones: fixture.generaciones,
            actualizaciones: [actualizacion])
        let relacion = try #require(relaciones.first { $0.destino.tipo == .actualizacion })

        #expect(relacion.destino.referencia == "modelo:checkpoints/huggingface/s3.safetensors")
        #expect(relacion.detalle == "Disponible")

        let parcial = Data(#"{"id":"modelo:checkpoints/huggingface/s3.safetensors-extra","categoria":"modelo","nombre":"Sulphur-3","canal":"estable","automatico":false,"estado":"actualizacion","acciones":[]}"#.utf8)
        let actualizacionParcial = try JSONDecoder().decode(ElementoActualizable.self, from: parcial)
        let sinCoincidencia = ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: [modelo], generaciones: fixture.generaciones,
            actualizaciones: [actualizacionParcial])
        let estadoSinCoincidencia = try #require(sinCoincidencia.first { $0.destino.tipo == .actualizacion })
        #expect(estadoSinCoincidencia.destino.referencia == "modelo:descarga/ce4eb203")
        #expect(estadoSinCoincidencia.detalle == "Al día")
    }

    @Test("La ficha de descarga carga las actualizaciones y el catálogo de motores")
    func contextoDescargaCompleto() throws {
        let fuente = try fuente("FichaEntidadUniversal.swift")
        #expect(fuente.contains("else if id.tipo == .modelo || id.tipo == .descarga"))
        #expect(fuente.contains(".generacion, .receta, .descarga].contains(id.tipo)"))
    }

    @Test("La descarga LoRA relaciona la generación compatible y deja la receta en la generación")
    func descargaConRelacionesDeModelo() throws {
        let descarga = try #require(descargasSulphurDeFixture().first { $0.id == "b954513a" })
        let idOpacoDeFixture = "fixture-model-id"
        let modelo = FilaModelo(modelo: ModeloSnapshot(
            idBackend: idOpacoDeFixture, nombre: "Sulphur-3", motor: "comfyui", servidorPropio: false,
            activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil), medicion: nil)
        let lora = LoRaGeneracion(id: "fixture-lora", nombre: "Sulphur-3 LoRA",
                                  sha256: "9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f")
        let receta = try JSONDecoder().decode(RecetaGenerar.self, from: Data("{}".utf8))
        let generacion = ElementoGaleria(jobId: "job-sulphur", tipo: "video", estado: "completado",
                                         modelo: ModeloGeneracion(id: idOpacoDeFixture), loras: [lora], receta: receta)
        let noRelacionada = ElementoGaleria(jobId: "job-other-model", tipo: "video",
                                             modelo: ModeloGeneracion(id: "fixture-model-id-uncensored"))

        let relaciones = ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: [modelo], generaciones: [generacion, noRelacionada])
        let tipos = Set(relaciones.map(\.destino.tipo))
        #expect(tipos.contains(.modelo))
        #expect(tipos.contains(.generacion))
        #expect(tipos.contains(.lora))
        #expect(!tipos.contains(.receta))
        #expect(relaciones.first(where: { $0.destino.tipo == .modelo })?.destino.referencia == idOpacoDeFixture)
        #expect(!relaciones.contains(where: { $0.destino.referencia == "job-other-model" }))
    }

    @Test("La política visual abre la identidad antes de las relaciones plegadas")
    func identidadPrimeroRelacionesPlegadas() throws {
        let ficha = try fuente("FichaModelo.swift")
        let scroll = try #require(ficha.range(of: "ScrollView {"))
        let identidad = try #require(ficha.range(of: "cabecera\n                    ResumenRecomendacionFicha("))
        let grafo = try #require(ficha.range(of: "RelacionesGrafoFicha(id: idGrafo"))
        let relaciones = try #require(ficha.range(of:
            "OtrasRelacionesFicha(relaciones: relacionesFichaUniversal"))
        #expect(scroll.lowerBound < identidad.lowerBound)
        #expect(identidad.lowerBound < grafo.lowerBound)
        #expect(identidad.lowerBound < relaciones.lowerBound)

        let controles = try fuente("Visual/ControlesBrida.swift")
        #expect(controles.contains("abierto: Bool = false"))
        let fichaUniversal = try fuente("FichaEntidadUniversal.swift")
        #expect(fichaUniversal.contains("DesplegableBrida(TextosZona02a.t(\"zona02a.fichaentidaduniversalswift.011\", String(describing: (tipo.titulo)), String(describing: (items.count))))"))
        // La etiqueta «%@ (%@)» ya cubre el título del tipo y el número de elementos.
    }

    @Test("Las ventanas de ficha no se restauran sin presentar la ventana principal")
    func restauracionDeFichasDesactivada() throws {
        let appEntry = try fuente("AppEntry.swift")
        #expect(appEntry.contains(".defaultLaunchBehavior(.presented)"))
        let antigua = try #require(appEntry.range(of: "WindowGroup(id: VentanaFichaScene.id"))
        let universal = try #require(appEntry.range(of: "WindowGroup(id: VentanaFichaUniversalScene.id"))
        let manual = try #require(appEntry.range(of: "Window(ManualBrida.tituloVentana"))
        #expect(antigua.lowerBound < universal.lowerBound)
        #expect(appEntry[antigua.lowerBound..<universal.lowerBound]
            .contains(".restorationBehavior(.disabled)"))
        #expect(appEntry[universal.lowerBound..<manual.lowerBound]
            .contains(".restorationBehavior(.disabled)"))
    }

    @Test("Las secciones relacionadas nombran el origen y permiten volver o limpiar el filtro")
    func contextoYSalidaDeSeccionRelacionada() throws {
        let shell = try fuente("ShellView.swift")
        #expect(shell.contains("BandaRelacion(texto: TextosZona02c.t(\"shell.relacionado-con\", origen.titulo ?? origen.tipo.titulo), alQuitar: estado.limpiarRelacionFicha)"))
        #expect(shell.contains("Button(TextosZona02c.t(\"shell.volver-a-la-ficha\"))"))
        #expect(shell.contains("Button(TextosZona02c.t(\"shell.quitar-filtro\"), action: alQuitar)"))

        let motores = try fuente("VistaMotores.swift")
        #expect(motores.contains("@State private var consultaFicha: String?"))
        #expect(motores.contains("(consultaFicha == nil || $0.id == consultaFicha)"))
        let descargas = try fuente("VistaDescargas.swift")
        #expect(descargas.contains("if let consultaFicha, descarga.id != consultaFicha"))
        #expect(descargas.contains("consultaFicha = pedido.consulta"))
        #expect(descargas.contains("if let consultaFicha"))
        #expect(descargas.contains("self.consultaFicha = nil"))
        #expect(descargas.contains("consultaFicha = nil"))
        let explorador = try fuente("VistaExplorador.swift")
        #expect(explorador.contains("else if proveedor == .civitai"))
        #expect(explorador.contains("self.consulta = \"\""))
    }

    @Test("El panel de modelo inicia la lectura de actualizaciones")
    func panelModeloIniciaCarga() throws {
        let ficha = try fuente("FichaEntidadUniversal.swift")
        let carga = try #require(ficha.range(of: "if actual.tipo == .modelo, actualizacionesModelo.fase == .inicial"))
        let llamada = try #require(ficha.range(of: "await actualizacionesModelo.cargar()",
                                                 range: carga.upperBound..<ficha.endIndex))
        #expect(carga.lowerBound < llamada.lowerBound)
    }

    @Test("Las categorías de actualización sobreviven al cierre y a abrir una ficha de motor")
    @MainActor
    func actualizacionesNoSePierdenAlCerrarFicha() async throws {
        let datos = Data(#"{"version_contrato":1,"estado":"ok","elementos":[{"id":"modelo:sulphur","categoria":"modelo","nombre":"Sulphur-3","canal":"estable","automatico":false,"estado":"actualizacion","acciones":[]},{"id":"motor:comfyui","categoria":"motor","nombre":"ComfyUI","canal":"estable","automatico":false,"estado":"al_dia","acciones":[]}],"error":null}"#.utf8)
        let ejecutor = EjecutorActualizacionesFicha(datos: datos)
        let cliente = BackendCliente(ejecutor: ejecutor)
        let contexto = ContextoFichasUniversal(fabricarAlmacenActualizaciones: { _ in
            AlmacenActualizacionesElemento(cliente: cliente)
        })

        let cargaFichaQueSeCierra = Task { await contexto.cargarActualizaciones(.modelo) }
        await ejecutor.esperarSolicitud()
        cargaFichaQueSeCierra.cancel()
        await ejecutor.completarPrimeraSolicitud()
        await cargaFichaQueSeCierra.value
        #expect(contexto.almacenesActualizaciones[.modelo]?.fase == .listo)

        await contexto.cargarActualizaciones(.motor)
        #expect(contexto.elementosActualizaciones.contains { $0.id == "modelo:sulphur" })
        #expect(contexto.elementosActualizaciones.contains { $0.id == "motor:comfyui" })
        await contexto.cargarActualizaciones(.modelo)
        #expect(await ejecutor.numeroDeLlamadas() == 2)
    }

    @Test("La referencia interna solo aparece dentro de Procedencia y las acciones tienen etiquetas propias")
    func identidadSinIdentificadorCrudo() throws {
        let ficha = try fuente("FichaEntidadUniversal.swift")
        let datos = try #require(ficha.range(of: "private var datosEntidad"))
        let titulo = try #require(ficha.range(of: "private var tituloResuelto"))
        #expect(!ficha[datos.lowerBound..<titulo.lowerBound].contains("actual.referencia"))
        // Una generación conserva prompt y procedencia en un único pliegue
        // «Detalles»; el resto de fichas mantiene «Procedencia».
        #expect(ficha.contains("DesplegableBrida(esGeneracionOreceta ? TextosZona02a.t(\"zona02a.fichaentidaduniversalswift.020\") : TextosZona02a.t(\"zona02a.fichaentidaduniversalswift.069\"))"))
        #expect(ficha.contains(".accessibilityElement(children: .contain)"))
        #expect(ficha.contains(".tooltipBrida(TextosZona02a.t(\"entidad.abrir-ficha\""))
    }

    @Test("La matriz lleva a la sección filtrada y conserva el origen")
    @MainActor
    func matrizSeccionesConOrigen() {
        let origen = IdFichaUniversal(tipo: .modelo, referencia: "modelo-a", titulo: "Modelo A")
        let casos: [(IdFichaUniversal, String)] = [
            (.init(tipo: .modelo, referencia: "modelo-a"), "inventario"),
            (.init(tipo: .motor, referencia: "mlx"), "motores"),
            (.init(tipo: .lora, referencia: "add-detail", titulo: "Add Detail"), "civitai"),
            (.init(tipo: .generacion, referencia: "job-a"), "galeria"),
            (.init(tipo: .receta, referencia: "job-a"), "galeria"),
            (.init(tipo: .chat, referencia: UUID().uuidString), "asistente"),
            (.init(tipo: .proyecto, referencia: UUID().uuidString), "proyectos"),
            (.init(tipo: .descarga, referencia: "download-a"), "descargas"),
            (.init(tipo: .actualizacion, referencia: "motor:mlx"), "motores")
        ]
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        for (ficha, seccion) in casos {
            estado.solicitarFicha(ficha, desde: origen)
            #expect(estado.seccion.id == seccion)
            #expect(estado.origenFichaRelacionada == origen)
            #expect(estado.seccionRelacionada == seccion)
            #expect(estado.solicitudControlUI?.seccion == seccion)
            #expect(estado.solicitudControlUI?.consulta == ficha.consultaSeccion)
            estado.limpiarRelacionFicha()
            #expect(estado.origenFichaRelacionada == nil)
            #expect(estado.solicitudControlUI?.consulta == nil)
        }
        estado.solicitarFicha(origen)
        #expect(estado.seccion.id == "inventario")
        #expect(estado.solicitudControlUI?.consulta == origen.consultaSeccion)
        #expect(estado.origenFichaRelacionada == nil)
    }
}
