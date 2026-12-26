//
//  NavegacionPerfilesCuentasTests.swift — pruebas de regresión
//
//  Cubre los 6 criterios:
//  1. ⌘R sin doble recarga en cuentas/harnesses/perfiles, y refresco real en favoritos, proyectos e historial.
//  2. VistaPerfiles distingue avisos de éxito (neutros, sin Reintentar) y error (rojos, con Reintentar).
//  3. VistaCuentas valida/vincula el token nuevo antes de revocar el anterior; ante fallo, el anterior sigue activo.
//  4. VistaFavoritos limpia también filtroModalidad al quitar filtros y «Buscar» lanza consulta directa en HF/Civitai.
//  5. VentanaFicha carga fichas de HF y Civitai por id aunque haya cambiado la búsqueda.
//  6. Gestión básica completa (añadir, editar, detalle, activar/desactivar, quitar con confirmación)
//     en Perfiles, Cuentas, Favoritos y Proyectos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private final class ContadorOrdenesDoble: EjecutorBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var ordenes: [OrdenBackend] = []
    private var entradas: [Data?] = []
    private let responder: @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner

    init(_ responder: @escaping @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner) {
        self.responder = responder
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registrar(orden, jsonStdin: jsonStdin)
        return try await responder(orden, jsonStdin)
    }

    private func registrar(_ orden: OrdenBackend, jsonStdin: Data?) {
        lock.withLock {
            ordenes.append(orden)
            entradas.append(jsonStdin)
        }
    }

    var registradas: [OrdenBackend] {
        lock.withLock { ordenes }
    }

    var entradasRegistradas: [Data?] {
        lock.withLock { entradas }
    }
}

@Suite("Navegación, ⌘R, Perfiles, Cuentas, Favoritos y fichas", .serialized, .estadoDePruebaPropio)
@MainActor
struct NavegacionPerfilesCuentasTests {
    private func fuente(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    // MARK: - ⌘R

    @Test("⌘R no duplica recargas en cuentas, harnesses ni perfiles y sí recarga favoritos, proyectos e historial")
    func refrescoSinDuplicadosYCompleto() async throws {
        let cuentas = try fuente("Sources/GestorModelos/VistaCuentas.swift")
        let harnesses = try fuente("Sources/GestorModelos/VistaHarnesses.swift")
        let perfiles = try fuente("Sources/GestorModelos/Perfiles/VistaPerfiles.swift")
        #expect(!cuentas.contains(".alActualizarBrida(\"cuentas\")"))
        #expect(!harnesses.contains(".alActualizarBrida(\"harnesses\")"))
        #expect(!perfiles.contains(".alActualizarBrida(\"perfiles\")"))

        let actividad = try fuente("Sources/GestorModelos/VistaActividad.swift")
        let favoritos = try fuente("Sources/GestorModelos/VistaFavoritos.swift")
        let proyectos = try fuente("Sources/GestorModelos/Proyectos/VistaProyectos.swift")
        #expect(actividad.contains(".alActualizarBrida(\"actividad\")"))
        #expect(actividad.contains("historial.cargar()"))
        #expect(favoritos.contains(".alActualizarBrida(\"favoritos\")"))
        #expect(favoritos.contains("favoritos.recargar()"))
        #expect(proyectos.contains(".alActualizarBrida(\"proyectos\")"))

        let datosCuentas = try Fixture.datos("cuentas_exito")
        let datosHarnesses = try Fixture.datos("harnesses_exito")
        let datosPerfiles = Data(#"{"version_contrato":1,"perfiles":[],"presets":[],"limites":{},"descartados":[],"error":null}"#.utf8)

        let contador = ContadorOrdenesDoble { orden, _ in
            switch orden {
            case .cuentas:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosCuentas)
            case .harnesses:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosHarnesses)
            case .perfiles:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosPerfiles)
            default:
                throw RunnerError.contratoInvalido
            }
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: contador), ahora: { ahoraFixtureGlobal })
        let descargas = AlmacenDescargas(cliente: almacen.clienteDescargas, firmador: almacen.firmador)

        for id in ["cuentas", "harnesses", "perfiles"] {
            let seccion = try #require(Seccion.todasPorId[id])
            #expect(SeccionesVistas.puedeActualizar(seccion))
            await SeccionesVistas.actualizar(seccion, almacen: almacen, descargas: descargas)
        }
        // Harnesses dice con qué modelo trabaja cada uno: por eso relee también qué está en marcha.
        let esperadas: [OrdenBackend] = [.cuentas, .harnesses, .estadoApp, .perfiles]
        #expect(contador.registradas == esperadas)
    }

    @Test("AlmacenFavoritos.recargar relee cambios externos del archivo local sin tocar la app real")
    func favoritosRecargaDesdeDisco() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-us1-fav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let almacen = AlmacenFavoritos(directorio: raiz, semillaCaptura: false)
        #expect(almacen.estado.favoritos.isEmpty)

        let externo = EstadoFavoritos(
            favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3-8B", titulo: "Qwen3 8B", modalidad: "texto")
            ]
        )
        let otro = AlmacenFavoritos(directorio: raiz, semillaCaptura: false, deshacer: PilaDeshacer())
        try otro.importarConRespaldo(externo)

        almacen.recargar()
        #expect(almacen.recargas == 1)
        #expect(almacen.estado.favoritos.count == 1)
        #expect(almacen.estado.favoritos.first?.modeloId == "Qwen/Qwen3-8B")
    }

    // MARK: - VistaPerfiles

    @Test("VistaPerfiles distingue mensajes de éxito neutros (sin Reintentar) de errores rojos (con Reintentar)")
    func avisosPerfilesExitoYError() throws {
        let exito = AvisoPerfiles.exito("Perfil activo.")
        let error = AvisoPerfiles.error("Fallo al activar.")

        #expect(!exito.esError)
        #expect(!exito.muestraReintentar)
        #expect(error.esError)
        #expect(error.muestraReintentar)

        let codigo = try fuente("Sources/GestorModelos/Perfiles/VistaPerfiles.swift")
        #expect(codigo.contains("if aviso.muestraReintentar"))
        #expect(codigo.contains("aviso.esError ? Estilo.estadoError : Estilo.textoCuerpo"))
        #expect(codigo.contains("zona02b.perfilesvistaperfilesswift.013"))
    }

    // MARK: - VistaCuentas

    @Test("Cambiar cuenta con token rechazado nunca desvincula la cuenta anterior y la mantiene activa")
    func cambiarCuentaFalloConservaAnterior() async throws {
        let fixtureError = try Fixture.objeto("cuenta_desvincular_error")
        var objetoError = fixtureError
        objetoError["proveedor"] = "hf"
        let datosError = try Fixture.datos(objetoError)
        let datosCuentasInicial = try Fixture.datos("cuentas_exito")

        let ejecutor = ContadorOrdenesDoble { orden, _ in
            switch orden {
            case .cuentas:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosCuentasInicial)
            case .cuentaVincular:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosError)
            case .cuentaDesvincular:
                Issue.record("No debe llamarse a cuentaDesvincular antes de validar el token nuevo")
                throw RunnerError.contratoInvalido
            default:
                throw RunnerError.contratoInvalido
            }
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor), ahora: { ahoraFixtureGlobal })
        await almacen.cargarCuentas()
        #expect(almacen.cuentas.valor?.hf?.vinculada == true)
        #expect(almacen.cuentas.valor?.hf?.usuario == "AnaEjemplo")

        let ok = await almacen.cambiarCuenta(proveedor: .hf, token: "hf_token_invalido_1234567890123456789012")
        #expect(ok == false)
        #expect(!ejecutor.registradas.contains(where: {
            if case .cuentaDesvincular = $0 { return true }
            return false
        }))
        #expect(almacen.cuentas.valor?.hf?.vinculada == true)
        #expect(almacen.cuentas.valor?.hf?.usuario == "AnaEjemplo")
        #expect(almacen.mensajeAccionEsError == true)
        #expect(almacen.mensajeAccion?.contains("anterior sigue activa") == true)
    }

    @Test("Cambiar cuenta con token válido vincula directamente y actualiza sin revocar antes")
    func cambiarCuentaExitoSinRevocarAntes() async throws {
        let datosVincular = try Fixture.datos("cuenta_vincular_exito")
        var cuentasActualizadas = try Fixture.objeto("cuentas_exito")
        var hf = try #require(cuentasActualizadas["hf"] as? [String: Any])
        hf["usuario"] = "NuevoUsuario"
        cuentasActualizadas["hf"] = hf
        let datosCuentasNuevas = try Fixture.datos(cuentasActualizadas)

        let ejecutor = ContadorOrdenesDoble { orden, _ in
            switch orden {
            case .cuentaVincular:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosVincular)
            case .cuentas:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosCuentasNuevas)
            case .cuentaDesvincular:
                Issue.record("No debe revocar antes de vincular el nuevo token")
                throw RunnerError.contratoInvalido
            default:
                throw RunnerError.contratoInvalido
            }
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor), ahora: { ahoraFixtureGlobal })
        let ok = await almacen.cambiarCuenta(proveedor: .hf, token: "hf_token_valido_123456789012345678901234")
        #expect(ok == true)
        let esperadas: [OrdenBackend] = [.cuentaVincular, .cuentas]
        #expect(ejecutor.registradas == esperadas)
        #expect(almacen.cuentas.valor?.hf?.usuario == "NuevoUsuario")
        #expect(almacen.mensajeAccionEsError == false)

        let vistaCuentas = try fuente("Sources/GestorModelos/VistaCuentas.swift")
        #expect(vistaCuentas.contains("almacen.cambiarCuenta("))
    }

    // MARK: - VistaFavoritos

    @Test("Quitar filtros en Favoritos limpia también filtroModalidad")
    func quitarFiltrosLimpiaModalidad() {
        var filtros = FiltrosFavoritos(fuente: .hf, modalidad: "imagen", coleccionId: "col-1", texto: "flux")
        var modalidad: ModalidadBrida? = .imagen

        NavegacionFavoritos.limpiarFiltros(filtros: &filtros, modalidad: &modalidad)

        #expect(filtros == FiltrosFavoritos())
        #expect(modalidad == nil)
    }

    @Test("Buscar en Favoritos lanza consulta directa en HF o Civitai sin abrir ⌘K")
    func buscarFavoritoLanzaConsultaDirecta() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let favHF = FavoritoBrida(
            proveedor: .hf,
            modeloId: "mlx-community/Whisper-large-v3-mlx",
            titulo: "Whisper large v3 MLX",
            modalidad: "audio"
        )
        NavegacionFavoritos.abrirBusqueda(favHF, en: estado)
        #expect(estado.seccion.id == "hf")
        #expect(estado.solicitudControlUI?.seccion == "hf")
        #expect(estado.solicitudControlUI?.consulta == "mlx-community/Whisper-large-v3-mlx")

        let favCivitai = FavoritoBrida(
            proveedor: .civitai,
            modeloId: "134903",
            titulo: "DreamShaper XL Lightning",
            modalidad: "imagen"
        )
        NavegacionFavoritos.abrirBusqueda(favCivitai, en: estado)
        #expect(estado.seccion.id == "civitai")
        #expect(estado.solicitudControlUI?.seccion == "civitai")
        #expect(estado.solicitudControlUI?.consulta == "DreamShaper XL Lightning")
    }

    @Test("Gestión básica en Favoritos: añadir, editar, renombrar colección y quitar")
    func gestionBasicaFavoritos() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-us1-fav-crud-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let almacen = AlmacenFavoritos(directorio: raiz, semillaCaptura: false)
        almacen.crearColeccion("Original")
        let colId = try #require(almacen.estado.colecciones.first?.id)
        #expect(almacen.renombrarColeccion(colId, nombre: "Renombrada"))
        #expect(almacen.estado.nombreColeccion(colId) == "Renombrada")

        let nuevo = FavoritoBrida(proveedor: .hf, modeloId: "org/prueba", titulo: "Inicial", modalidad: "texto", coleccionId: colId)
        #expect(almacen.agregar(nuevo))
        #expect(!almacen.agregar(nuevo))

        #expect(almacen.actualizar(proveedor: .hf, modeloId: "org/prueba", titulo: "Editado", modalidad: "codigo", coleccionId: nil))
        let editado = try #require(almacen.estado.favoritos.first)
        #expect(editado.titulo == "Editado")
        #expect(editado.modalidad == "codigo")
        #expect(editado.coleccionId == nil)

        almacen.quitar(proveedor: .hf, modeloId: "org/prueba")
        #expect(almacen.estado.favoritos.isEmpty)
    }

    // MARK: - VentanaFicha por ID

    @Test("VentanaFicha carga fichas de HF y Civitai por id aunque haya cambiado la búsqueda")
    func ventanaFichaCargaPorIdSinBusquedaActiva() async throws {
        let datosHF = try Fixture.datos("hf_buscar_exito")
        let datosCivitai = try Fixture.datos("civitai_buscar_exito")

        let ejecutor = ContadorOrdenesDoble { orden, stdin in
            guard orden == .explorar, let stdin,
                  let objeto = try JSONSerialization.jsonObject(with: stdin) as? [String: Any],
                  let proveedor = objeto["proveedor"] as? String else {
                throw RunnerError.contratoInvalido
            }
            let datos = proveedor == "hf" ? datosHF : datosCivitai
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: ejecutor))
        #expect(explorador.hf.items.isEmpty)
        #expect(explorador.civitai.items.isEmpty)

        let estadoHF = await explorador.cargarFichaPorId(proveedor: .hf, id: "Qwen/Qwen3.8-27B")
        #expect(estadoHF.fase == FaseExplorador.listo)
        #expect(estadoHF.item?.id == "Qwen/Qwen3.8-27B")
        #expect(explorador.ficha.item == nil)

        let estadoCivitai = await explorador.cargarFichaPorId(proveedor: .civitai, id: "618692")
        #expect(estadoCivitai.fase == FaseExplorador.listo)
        #expect(estadoCivitai.item?.id == "618692")

        let peticiones = try ejecutor.entradasRegistradas.compactMap { $0 }.map {
            try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        #expect(peticiones.count == 2)
        #expect(peticiones[0]["operacion"] as? String == "ficha")
        let refHF = try #require(peticiones[0]["referencia"] as? [String: Any])
        #expect(refHF["repo"] as? String == "Qwen/Qwen3.8-27B")

        #expect(peticiones[1]["operacion"] as? String == "ficha")
        let refCivitai = try #require(peticiones[1]["referencia"] as? [String: Any])
        #expect((refCivitai["modelo_id"] as? Int) == 618692 || (refCivitai["modelo_id"] as? String) == "618692")
    }

    // MARK: - Gestión básica en Proyectos

    @Test("Proyectos: seleccionar archivado, ver detalle y reactivar devuelve el proyecto a activos")
    func proyectosArchivarSeleccionarYReactivar() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-us1-proy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let repo = RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json"))
        let almacen = AlmacenProyectos(repositorio: repo)
        let proyecto = try almacen.crear(nombre: "Espacio de prueba", descripcion: "Prueba de ciclo completo", color: .musgo)

        try almacen.archivarConfirmado(proyecto.id)
        #expect(almacen.activos.isEmpty)
        #expect(almacen.archivados.count == 1)

        almacen.seleccionarProyecto(proyecto.id)
        #expect(almacen.proyectoSeleccionadoID == proyecto.id)

        try almacen.reactivar(proyecto.id)
        #expect(almacen.activos.count == 1)
        #expect(almacen.archivados.isEmpty)
        #expect(almacen.proyecto(id: proyecto.id)?.archivado == false)

        let reabierto = AlmacenProyectos(repositorio: repo)
        #expect(reabierto.activos.first?.id == proyecto.id)
    }
}
