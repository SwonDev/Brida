//
//  RespaldoCompletoTests.swift — pruebas de comportamiento de la copia
//  completa
//
//  Cubre: verificación SHA-256 por sección y total, detección de alteraciones,
//  retrocompatibilidad con la copia v1, saneamiento sin
//  rutas/credenciales/pesos, fusión y sustitución de
//  conversaciones/X/perfiles/recetas y escritura segura.
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Almacén de memoria y personas en una carpeta temporal propia de la prueba. Nunca toca la carpeta real.
@MainActor
private func memoriaPersonasTemporal() -> AlmacenMemoriaPersonas {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("G6-memoria-\(UUID().uuidString)", isDirectory: true)
    return AlmacenMemoriaPersonas(repositorio: DirectorioMemoriaPersonasAsistente(directorio: dir))
}

@Suite("Copia de seguridad completa", .estadoDePruebaPropio)
struct RespaldoCompletoTests {

    @Test("Las categorías de X van en la copia, y al fusionar mandan las de aquí")
    func categoriasX() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "categorias-x-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let repo = RepositorioRespaldoBrida(directorioBase: base)
        #expect(await repo.leerCategoriasX() == nil)
        #expect(try documentoCompletoEjemplo().version == DocumentoBrida.versionCompleta)

        var doc = try documentoCompletoEjemplo()
        var ajena = CategoriaX.deSerie[0]
        ajena.incluidas = ["1001"]
        doc.version = DocumentoBrida.versionConCategoriasX
        doc.categoriasX = [ajena, CategoriaX(nombre: "Motores", pistas: ["mlx"])]
        doc.integridad = try ExportadorBrida.calcularIntegridad(de: doc)
        let leido = try ExportadorBrida.importar(try #require(doc.codificado())).get()
        #expect(leido.categoriasX == doc.categoriasX)
        // Un cambio en las categorías rompe la huella.
        var tocado = doc
        tocado.categoriasX = [ajena]
        #expect(throws: ErrorImportacionBrida.self) { try ExportadorBrida.importar(try #require(tocado.codificado())).get() }
        // Quien no lleva la sección de X tampoco lleva las categorías.
        #expect(try ExportadorBrida.construirPaquete(desde: doc, seleccion: [.ajustes], consentimientoCuentas: false).categoriasX == nil)

        try await repo.restaurarCategoriasX([CategoriaX(nombre: "motores", pistas: ["vllm"]), CategoriaX(nombre: "Rust", pistas: ["rust"])], modo: .sustituir)
        let previas = await repo.leerCategoriasX()
        try await repo.restaurarCategoriasX(try #require(leido.categoriasX), modo: .fusionar)
        #expect(await repo.leerCategoriasX()?.map(\.nombre) == ["motores", "Rust", "Blood"])
        try await repo.reponerCategoriasX(previas)
        #expect(await repo.leerCategoriasX() == previas)
        try await repo.reponerCategoriasX(nil)
        #expect(await repo.leerCategoriasX() == nil)

        // Lo que no se entiende se guarda aparte antes de copiar; lo de otra versión no se toca.
        try Data("nada".utf8).write(to: repo.archivoCategoriasX)
        #expect(try await repo.apartarIlegibles([.coleccionesX], deOtraVersion: false).count == 1)
        try Data(#"{"version":9}"#.utf8).write(to: repo.archivoCategoriasX)
        await #expect(throws: ErrorRepositorioRespaldoBrida.otraVersion(repo.archivoCategoriasX)) {
            _ = try await repo.apartarIlegibles([.coleccionesX], deOtraVersion: false)
        }
    }

    private func elementoXEjemplo(id: UUID = UUID(), tweetId: String = "1001", texto: String = "Hola X") -> ElementoX {
        let pub = PublicacionX(
            usuario: "brida_dev",
            identificador: tweetId,
            urlCanonica: "https://x.com/brida_dev/status/\(tweetId)",
            texto: texto,
            fecha: Date(timeIntervalSince1970: 1_760_000_000),
            medios: [],
            enlaces: []
        )
        return ElementoX(
            id: id,
            clave: pub.urlCanonica,
            coleccion: "Guardados",
            raiz: pub,
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida,
                capturadaEn: Date(timeIntervalSince1970: 1_760_000_100),
                paginaOrigen: pub.urlCanonica,
                versionSelectores: "1"
            )
        )
    }

    private func documentoCompletoEjemplo() throws -> DocumentoBrida {
        let carpetaID = UUID()
        let carpeta = CarpetaConversacionesRespaldoBrida(
            id: carpetaID,
            nombre: "Investigación",
            creada: Date(timeIntervalSince1970: 1_760_000_000),
            actualizada: Date(timeIntervalSince1970: 1_760_000_100)
        )
        let conv = ConversacionRespaldoBrida(
            id: UUID(),
            titulo: "Resumen de prueba",
            tituloManual: true,
            creada: Date(timeIntervalSince1970: 1_760_000_000),
            actualizada: Date(timeIntervalSince1970: 1_760_000_500),
            modelo: "qwen3-vl",
            razonamiento: "auto",
            mensajes: [
                MensajeConversacionRespaldo(
                    rol: "usuario",
                    texto: "Analiza la captura",
                    creado: Date(timeIntervalSince1970: 1_760_000_010),
                    imagenes: [ImagenConversacionRespaldo(nombre: "captura.png", mime: "image/png")]
                ),
                MensajeConversacionRespaldo(
                    rol: "modelo",
                    texto: "Se observa un gráfico.",
                    creado: Date(timeIntervalSince1970: 1_760_000_020),
                    metricas: MetricasMensajeRespaldo(ttftMs: 120, tokPorSegundo: 48.5, tokensSalida: 32, memoriaGib: 6.2)
                ),
            ],
            fijada: true,
            carpetaID: carpetaID,
            harness: "omp"
        )
        let perfil = PerfilInferenciaRespaldo(
            modeloId: "qwen3-vl",
            motor: "mlx-lm",
            preset: "preciso",
            temperatura: 0.2,
            topP: 0.9,
            topK: 40,
            penalizacionRepeticion: 1.05,
            contexto: 16_384,
            maxTokens: 2048,
            promptSistema: "Responde en español conciso."
        )
        let receta = RecetaModeloRespaldo(
            id: "qwen3-vl",
            nombre: "Qwen3 VL",
            motorElegido: "mlx-lm",
            motorEfectivo: "mlx-lm",
            contexto: 16_384,
            razonamiento: "auto",
            razonamientoForzar: false,
            vision: true,
            ttlS: 900,
            mantener: true,
            precarga: "siempre",
            origenRetencion: "usuario"
        )
        let cuentas = [
            CuentaReferenciaRespaldo(proveedor: "hf", etiqueta: "Hugging Face", vinculada: true, usuario: "usuario-prueba"),
            CuentaReferenciaRespaldo(proveedor: "civitai", etiqueta: "Civitai", vinculada: false, usuario: nil),
        ]
        return try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T17:00:00Z",
            preferencias: PreferenciasExportadas(tema: "coral", icono: "brida", tamanoTexto: "amplio"),
            ajustesExtendidos: AjustesExtendidosExportados(
                miraNavegacion: false, avisosActivados: true, sonidosInterfaz: true,
                guardarSiempreGeneraciones: true, contenidoAdultos: true,
                difuminarAdultos: true, prometheusArchivo: true
            ),
            manifiesto: [ModeloManifiesto(origen: "hf", id: "Qwen/Qwen3-VL", revision: "rev1", hash: "sha256:abcd", motor: "mlx-lm")],
            favoritos: EstadoFavoritos(
                favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3-VL", titulo: "Qwen3 VL")],
                colecciones: [ColeccionBrida(id: "c1", nombre: "Visión")]
            ),
            conversaciones: [conv],
            carpetasConversaciones: [carpeta],
            coleccionesX: [elementoXEjemplo()],
            perfilesInferencia: [perfil],
            recetasModelos: [receta],
            cuentasReferencia: cuentas
        )
    }

    @Test("La copia de lo guardado de X conserva el tema, el resumen, la LoRA y la colección, y no los pierde al fusionar")
    func guardadosDeXAnalizados() throws {
        let momento = Date(timeIntervalSince1970: 1_760_000_200)
        var analizado = elementoXEjemplo(texto: "La LoRA Lluvia: https://civitai.com/models/42/lluvia")
        analizado.coleccion = "Cine"
        var lora = try #require(ExtractoraX.enlazadas(analizado, ahora: momento).first)
        lora.tipo = .lora
        analizado.marcador = MarcadorBridaX(etiquetas: [], creado: momento, actualizado: momento, investigacion: .completa,
                                            entidades: [lora], tema: .imagen, resumen: "Enseña una LoRA.", sinComprobar: true)
        var doc = try documentoCompletoEjemplo()
        doc.coleccionesX = [analizado]
        doc.integridad = try ExportadorBrida.calcularIntegridad(de: doc)
        let datos = try #require(doc.codificada())
        guard case .success(let importado) = ExportadorBrida.importar(datos) else {
            Issue.record("La copia debía importarse")
            return
        }
        #expect(importado.coleccionesX == [analizado])
        // Sobre lo que hay en un Mac donde todavía no se ha leído ni ordenado.
        var local = analizado
        local.coleccion = ColeccionX.porOmision
        local.marcador = .nuevo(ahora: momento)
        #expect(ExportadorBrida.fusionarColeccionesX(locales: [local], importadas: [analizado]) == [analizado])
        #expect(ExportadorBrida.fusionarColeccionesX(locales: [analizado], importadas: [local]) == [analizado])
    }

    @Test("Ida y vuelta completa conserva carpetas e integra sus metadatos en SHA-256")
    func idaYVueltaVerificable() throws {
        let doc = try documentoCompletoEjemplo()
        let integridad = try #require(doc.integridad)
        #expect(integridad.algoritmo == "sha256")
        #expect(integridad.esquemaVersion == DocumentoBrida.versionCompleta)
        // Las secciones de conocimiento solo cuentan si el documento las trae: sin
        // ellas, ocho.
        #expect(integridad.secciones.count == SeccionRespaldoBrida.allCases.filter { !$0.esOpcionalTardia }.count)
        #expect(integridad.sha256Total.count == 64)

        let datos = try #require(doc.codificada())
        guard case .success(let importado) = ExportadorBrida.importar(datos) else {
            Issue.record("Debería importar un documento v2 íntegro")
            return
        }
        #expect(importado == doc)
        #expect(importado.conversaciones?.count == 1)
        #expect(importado.conversaciones?.first?.carpetaID == doc.carpetasConversaciones?.first?.id)
        #expect(importado.conversaciones?.first?.harness == "omp")
        #expect(importado.carpetasConversaciones?.first?.nombre == "Investigación")
        #expect(importado.coleccionesX?.count == 1)
        #expect(importado.perfilesInferencia?.count == 1)
        #expect(importado.recetasModelos?.count == 1)
        #expect(importado.cuentasReferencia?.first?.vinculada == true)
    }

    @Test("La restauración completa recupera el harness y los metadatos de carpeta")
    func restaurarConversacionConCarpetaYHarness() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("g6-carpetas-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let documento = try documentoCompletoEjemplo()
        let datos = try #require(documento.codificada())
        guard case .success(let importado) = ExportadorBrida.importar(datos) else {
            Issue.record("Debería importar el respaldo completo con carpetas")
            return
        }
        let repositorio = RepositorioRespaldoBrida(directorioBase: base)
        try repositorio.restaurarConversaciones(
            try #require(importado.conversaciones),
            modo: .sustituir,
            carpetasImportadas: importado.carpetasConversaciones
        )

        let conversacion = try #require(repositorio.leerConversacionesOriginales().first)
        let carpetas = try DirectorioConversacionesVLM(directorio: repositorio.directorioConversaciones).cargarCarpetas()
        #expect(conversacion.carpetaID == importado.carpetasConversaciones?.first?.id)
        #expect(conversacion.harness == "omp")
        #expect(carpetas.first?.nombre == "Investigación")
        #expect(carpetas.first?.actualizada == Date(timeIntervalSince1970: 1_760_000_100))
    }

    @Test("Alterar un solo campo tras firmar invalida la verificación SHA-256")
    func alteracionDetectadaPorSHA256() throws {
        var alterado = try documentoCompletoEjemplo()
        alterado.preferencias.tema = "grafito" // sin recalcular integridad
        let datos = try #require(alterado.codificada())
        guard case .failure(let error) = ExportadorBrida.importar(datos) else {
            Issue.record("Debía rechazar el documento alterado")
            return
        }
        #expect(error == .integridadInvalida("ajustes"))
    }

    @Test("Un perfil fuera de rango se rechaza incluso con SHA-256 recalculado")
    func perfilFueraDeRangoRechazado() throws {
        let perfilInvalido = PerfilInferenciaRespaldo(modeloId: "m1", temperatura: 9.5)
        let doc = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T17:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [],
            favoritos: .vacio,
            conversaciones: [],
            coleccionesX: [],
            perfilesInferencia: [perfilInvalido],
            recetasModelos: [],
            cuentasReferencia: []
        )
        let datos = try #require(doc.codificada())
        guard case .failure(let error) = ExportadorBrida.importar(datos) else {
            Issue.record("Debía rechazar temperatura fuera de rango")
            return
        }
        #expect(error == .esquemaInvalido)
    }

    @Test("El respaldo v2 nunca exporta claves secretas ni rutas personales en imágenes")
    func sinSecretosNiRutasPersonales() throws {
        let doc = try documentoCompletoEjemplo()
        let texto = String(decoding: try #require(doc.codificada()), as: UTF8.self)
        #expect(!texto.contains("bookmark"))
        #expect(!texto.contains("/Users/"))
        #expect(!texto.contains("\"token\":"))
        #expect(!texto.contains("api_key"))
        #expect(!texto.contains("secret"))
        #expect(!texto.contains("password"))
        #expect(!texto.contains("cookie"))
        #expect(!texto.contains(".safetensors"))
        #expect(!texto.contains(".gguf"))
    }

    @Test("Fusión de conversaciones conserva locales y actualiza solo si la entrante es más reciente")
    func fusionConversaciones() {
        let idComun = UUID()
        let idLocal = UUID()
        let idNueva = UUID()
        let localComun = ConversacionRespaldoBrida(
            id: idComun, titulo: "Vieja", actualizada: Date(timeIntervalSince1970: 100), modelo: "m1"
        )
        let importadaComun = ConversacionRespaldoBrida(
            id: idComun, titulo: "Actualizada", actualizada: Date(timeIntervalSince1970: 200), modelo: "m1"
        )
        let soloLocal = ConversacionRespaldoBrida(
            id: idLocal, titulo: "Solo local", actualizada: Date(timeIntervalSince1970: 150), modelo: "m1"
        )
        let soloImportada = ConversacionRespaldoBrida(
            id: idNueva, titulo: "Solo importada", actualizada: Date(timeIntervalSince1970: 300), modelo: "m2"
        )
        let resultado = ExportadorBrida.fusionarConversaciones(
            locales: [localComun, soloLocal],
            importadas: [importadaComun, soloImportada]
        )
        #expect(resultado.count == 3)
        #expect(resultado.first(where: { $0.id == idComun })?.titulo == "Actualizada")
        #expect(resultado.contains(where: { $0.id == idLocal }))
        #expect(resultado.contains(where: { $0.id == idNueva }))
    }

    @Test("Fusión de colecciones de X deduplica por URL canónica")
    func fusionColeccionesX() {
        let e1 = elementoXEjemplo(tweetId: "1001", texto: "Primero")
        let e1Duplicado = elementoXEjemplo(tweetId: "1001", texto: "Primero duplicado")
        let e2 = elementoXEjemplo(tweetId: "1002", texto: "Segundo")
        let fusion = ExportadorBrida.fusionarColeccionesX(locales: [e1], importadas: [e1Duplicado, e2])
        #expect(fusion.count == 2)
        #expect(Set(fusion.map(\.clave)) == Set([e1.clave, e2.clave]))
    }

    @Test("Fusión de perfiles y recetas conserva los locales y añade los ausentes")
    func fusionPerfilesYRecetas() {
        let pLocal = PerfilInferenciaRespaldo(modeloId: "m1", temperatura: 0.3)
        let pDup = PerfilInferenciaRespaldo(modeloId: "m1", temperatura: 0.9)
        let pNuevo = PerfilInferenciaRespaldo(modeloId: "m2", temperatura: 0.7)
        let perfiles = ExportadorBrida.fusionarPerfiles(locales: [pLocal], importados: [pDup, pNuevo])
        #expect(perfiles.count == 2)
        #expect(perfiles.first(where: { $0.modeloId == "m1" })?.temperatura == 0.3)

        let rLocal = RecetaModeloRespaldo(id: "m1", motorElegido: "mlx-lm")
        let rDup = RecetaModeloRespaldo(id: "m1", motorElegido: "llama.cpp")
        let rNueva = RecetaModeloRespaldo(id: "m2", motorElegido: "omlx")
        let recetas = ExportadorBrida.fusionarRecetas(locales: [rLocal], importadas: [rDup, rNueva])
        #expect(recetas.count == 2)
        #expect(recetas.first(where: { $0.id == "m1" })?.motorElegido == "mlx-lm")
    }

    @Test("Validación de carpeta destino rechaza sistema, ~/Library y enlaces simbólicos")
    func destinoExportacionSeguro() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-dest-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        if case .success = ExportadorBrida.validarDestinoExportacion(URL(fileURLWithPath: "/System")) {
            Issue.record("No debe permitir /System")
        }
        let fakeHome = base.appendingPathComponent("home", isDirectory: true)
        let fakeLib = fakeHome.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: fakeLib, withIntermediateDirectories: true)
        if case .success = ExportadorBrida.validarDestinoExportacion(fakeLib, homeDirectory: fakeHome) {
            Issue.record("No debe permitir ~/Library")
        }

        let destinoOk = base.appendingPathComponent("respaldos", isDirectory: true)
        try fm.createDirectory(at: destinoOk, withIntermediateDirectories: true)
        let enlace = base.appendingPathComponent("enlace-respaldos")
        try fm.createSymbolicLink(at: enlace, withDestinationURL: destinoOk)
        if case .success = ExportadorBrida.validarDestinoExportacion(enlace, homeDirectory: fakeHome) {
            Issue.record("No debe permitir enlaces simbólicos como destino")
        }

        let doc = try documentoCompletoEjemplo()
        let datos = try #require(doc.codificada())
        let escrito = ExportadorBrida.escribirArchivoSeguro(
            datos, en: destinoOk, nombreArchivo: "prueba.brida.json", homeDirectory: fakeHome
        )
        guard case .success(let urlFinal) = escrito else {
            Issue.record("Debía escribir el archivo en una carpeta válida")
            return
        }
        let attrs = try fm.attributesOfItem(atPath: urlFinal.path)
        let permisos = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(permisos == 0o600)

        guard case .success(let leido) = ExportadorBrida.leerSeguro(de: urlFinal),
              case .success(let restaurado) = ExportadorBrida.importar(leido) else {
            Issue.record("El archivo escrito debe leerse y verificarse sin errores")
            return
        }
        #expect(restaurado == doc)
    }

    @Test("Repositorio restaura con fusión y sustitución, sanea rutas de imágenes y crea copia previa")
    @MainActor
    func repositorioRestauraFusionSustitucionYCopiaPrevia() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-repo-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repo = RepositorioRespaldoBrida(directorioBase: base)

        // Sembrar conversación local con ruta personal y bookmark para comprobar saneamiento.
        let repoConvs = DirectorioConversacionesVLM(directorio: repo.directorioConversaciones)
        let convLocal = ConversacionVLM(
            titulo: "Local con imagen",
            modelo: "qwen3-vl",
            mensajes: [
                MensajeConversacionVLM(
                    rol: .usuario,
                    texto: "Mira esto",
                    imagenes: [
                        ReferenciaImagenConversacionVLM(
                            ruta: "/Users/privado/secreto.png",
                            nombre: "secreto.png",
                            mime: "image/png",
                            bookmark: Data("bm-secreto".utf8)
                        )
                    ]
                )
            ]
        )
        try repoConvs.guardar(convLocal)

        // Al leer para exportar, no debe quedar ruta ni bookmark en el tipo de respaldo.
        let leidas = repo.leerConversaciones()
        #expect(leidas.count == 1)
        #expect(leidas[0].mensajes[0].imagenes == [ImagenConversacionRespaldo(nombre: "secreto.png", mime: "image/png")])

        // Sembrar X, perfiles y recetas locales.
        let xLocal = elementoXEjemplo(tweetId: "2001", texto: "Local X")
        try await repo.restaurarColeccionesX([xLocal], modo: .sustituir)
        try repo.restaurarPerfiles([PerfilInferenciaRespaldo(modeloId: "local-m", temperatura: 0.4)], modo: .sustituir)
        try repo.restaurarRecetas([RecetaModeloRespaldo(id: "local-m", motorElegido: "mlx-lm")], modo: .sustituir)

        // Restaurar en modo FUSIÓN con documento de prueba.
        let doc = try documentoCompletoEjemplo()
        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasApp(defaults: defaults)
        let favs = AlmacenFavoritos(directorio: base)
        let almacenImp = AlmacenImportacion(memoria: memoriaPersonasTemporal())

        try await almacenImp.confirmar(
            doc,
            modo: .fusionar,
            preferencias: prefs,
            restauracion: RestauracionBrida(defaults: defaults),
            favoritos: favs,
            almacen: nil,
            repositorio: repo
        )

        // Comprobar copia automática previa creada en respaldos-previos/.
        let previos = try fm.contentsOfDirectory(at: repo.directorioRespaldosPrevios, includingPropertiesForKeys: nil)
        #expect(previos.count == 1)

        // En fusión deben convivir locales + importados.
        #expect(repo.leerConversaciones().count == 2)
        #expect(await repo.leerColeccionesX().count == 2)
        #expect(repo.leerPerfiles().count == 2)
        #expect(repo.leerRecetasGuardadas().count == 2)
        #expect(almacenImp.cuentasARevincular.map(\.proveedor) == ["hf"])
        #expect(almacenImp.planesPendientes.count == 1)
        #expect(prefs.aspecto.base == .coral)
        #expect(prefs.miraNavegacion == false)

        // Ahora restaurar en modo SUSTITUIR: quedan solo los del documento.
        try await almacenImp.confirmar(
            doc,
            modo: .sustituir,
            preferencias: prefs,
            restauracion: RestauracionBrida(defaults: defaults),
            favoritos: favs,
            almacen: nil,
            repositorio: repo
        )
        #expect(repo.leerConversaciones().count == 1)
        #expect(await repo.leerColeccionesX().count == 1)
        #expect(repo.leerPerfiles().count == 1)
        #expect(repo.leerRecetasGuardadas().count == 1)
    }

    // MARK: - Datos dañados al restaurar y al copiar

    private struct ConDanados {
        let base: URL
        let repo: RepositorioRespaldoBrida
        let sana = ConversacionVLM(titulo: "Sana", creada: Date(timeIntervalSince1970: 1_760_000_000),
                                   actualizada: Date(timeIntervalSince1970: 1_760_000_100), modelo: "qwen3-vl")
        let danados: [String: Data] = [
            "conversaciones/\(UUID().uuidString.lowercased()).json": Data("{no es json".utf8),
            "conversaciones/.metadatos-carpetas.json": Data("[]".utf8),
            "X/guardados.json": Data("no es JSON de colecciones".utf8),
            "perfiles-inferencia.json": Data("{no es json".utf8),
            "recetas-modelos.json": Data(#"{"version":1,"recetas":7}"#.utf8),
        ]
        /// Lo mismo escrito por una Brida posterior, con una forma que esta no conoce.
        static let deOtraVersion = Data(#"{"version":99,"contenido":"nuevo"}"#.utf8)

        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent("g6-danados-\(UUID())", isDirectory: true)
            repo = RepositorioRespaldoBrida(directorioBase: base)
            try conversaciones.guardar(sana)
            for (ruta, datos) in danados {
                let archivo = base.appendingPathComponent(ruta)
                try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
                try datos.write(to: archivo)
            }
        }

        var conversaciones: DirectorioConversacionesVLM { DirectorioConversacionesVLM(directorio: repo.directorioConversaciones) }

        /// Lo que hay guardado aparte, por la ruta que tenía.
        func apartados() throws -> [String: Data] {
            var salida: [String: Data] = [:]
            for ruta in danados.keys {
                for copia in try AlmacenBrida.copiasApartadas(de: base.appendingPathComponent(ruta)) {
                    #expect(salida[ruta] == nil, "\(ruta) se ha apartado dos veces")
                    salida[ruta] = try Data(contentsOf: copia)
                }
            }
            return salida
        }

        func borrar() { try? FileManager.default.removeItem(at: base) }
    }

    @MainActor
    private func confirmar(_ documento: DocumentoBrida, _ modo: ModoRestauracionBrida, en datos: ConDanados,
                           seleccion: Set<SeccionRespaldoBrida> = Set(SeccionRespaldoBrida.allCases)) async throws -> AlmacenImportacion {
        let defaults = DefaultsDePrueba.nuevo(), importacion = AlmacenImportacion(memoria: memoriaPersonasTemporal())
        do {
            try await importacion.confirmar(
                documento, modo: modo, preferencias: PreferenciasApp(defaults: defaults),
                restauracion: RestauracionBrida(defaults: defaults), favoritos: AlmacenFavoritos(directorio: datos.base),
                seleccion: seleccion, repositorio: datos.repo)
        } catch {
            #expect(importacion.esError)
        }
        return importacion
    }

    @Test("Restaurar con datos dañados los guarda aparte, lo dice y sigue con lo que está bien",
          arguments: [ModoRestauracionBrida.fusionar, .sustituir])
    @MainActor
    func restaurarConDatosDanados(modo: ModoRestauracionBrida) async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }

        let importacion = try await confirmar(try documentoCompletoEjemplo(), modo, en: datos)

        #expect(!importacion.esError)
        #expect(importacion.mensaje.contains("conversaciones"), "dice dónde ha quedado: \(importacion.mensaje)")
        #expect(try datos.apartados() == datos.danados)
        let titulos = Set(try datos.conversaciones.cargar().map(\.titulo))
        #expect(titulos == (modo == .fusionar ? ["Sana", "Resumen de prueba"] : ["Resumen de prueba"]))
        #expect(try datos.repo.perfilesGuardados().count == 1)
        #expect(try datos.repo.recetasGuardadas().count == 1)
        #expect(await datos.repo.leerColeccionesX().count == 1)
        // La copia de antes de restaurar lleva la conversación que estaba bien.
        let previa = try #require(try FileManager.default.contentsOfDirectory(
            at: datos.repo.directorioRespaldosPrevios, includingPropertiesForKeys: nil).first)
        let guardadas = try String(contentsOf: previa.appendingPathComponent("conversaciones-locales.json"), encoding: .utf8)
        #expect(guardadas.contains("Sana"))
    }

    @Test("Si falla después de apartar algo, la vuelta atrás conserva las conversaciones que estaban bien")
    @MainActor
    func vueltaAtrasConUnaConversacionDanada() async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        // Las recetas se leen, pero no se pueden escribir: falla cuando las conversaciones ya se han restaurado.
        let recetas = datos.repo.archivoRecetas
        try Data(#"{"version":1,"recetas":[]}"#.utf8).write(to: recetas)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: recetas.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: recetas.path) }

        let importacion = try await confirmar(try documentoCompletoEjemplo(), .sustituir, en: datos)

        #expect(importacion.esError)
        #expect(importacion.mensaje.contains("conversaciones"), "dice dónde ha quedado: \(importacion.mensaje)")
        #expect(try datos.conversaciones.cargar() == [datos.sana])
    }

    @Test("Solo se aparta lo de las secciones que se restauran, y si el disco no deja leer no se toca nada")
    @MainActor
    func apartarSoloLoElegidoYNadaSinPoderLeer() async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        _ = try await confirmar(try documentoCompletoEjemplo(), .fusionar, en: datos, seleccion: [.recetasModelos])
        #expect(try Set(datos.apartados().keys) == ["recetas-modelos.json"])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: datos.repo.archivoPerfiles.path)
        let importacion = try await confirmar(try documentoCompletoEjemplo(), .sustituir, en: datos, seleccion: [.perfilesInferencia])
        #expect(importacion.esError)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: datos.repo.archivoPerfiles.path)
        #expect(try Data(contentsOf: datos.repo.archivoPerfiles) == datos.danados["perfiles-inferencia.json"])
        #expect(try Set(datos.apartados().keys) == ["recetas-modelos.json"])
    }

    @Test("La copia de seguridad lleva las conversaciones buenas aunque haya una dañada, y no se hace si algo no se puede leer")
    @MainActor
    func copiaConUnaConversacionDanada() async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        let defaults = DefaultsDePrueba.nuevo()
        func copiar() async throws -> DocumentoBrida {
            try await ConstructorCopiaBrida.documento(
                almacen: AlmacenApp(cliente: BackendCliente(ejecutor: ServicioDePerfiles())),
                favoritos: AlmacenFavoritos(directorio: datos.base), preferencias: PreferenciasApp(defaults: defaults),
                restauracion: RestauracionBrida(defaults: defaults), repositorio: datos.repo, consultarManifiesto: false)
        }
        #expect(try await copiar().conversaciones?.map(\.titulo) == ["Sana"])
        #expect(try datos.apartados() == datos.danados)

        let carpeta = datos.repo.directorioConversaciones.path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: carpeta)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: carpeta) }
        await #expect(throws: (any Error).self) { _ = try await copiar() }
    }

    @Test("Lo de otra versión de Brida se queda en su sitio al abrir el Asistente o copiar, y se aparta al restaurar encima")
    @MainActor
    func datosDeOtraVersion() async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        for ruta in datos.danados.keys { try ConDanados.deOtraVersion.write(to: datos.base.appendingPathComponent(ruta)) }
        func intactos() throws -> Bool {
            try datos.danados.keys.allSatisfy { try Data(contentsOf: datos.base.appendingPathComponent($0)) == ConDanados.deOtraVersion }
        }
        await AlmacenChatVLM(repositorio: datos.conversaciones, centro: NotificationCenter(), anunciar: { _ in }).cargar()
        #expect(try intactos())
        for seccion in [SeccionRespaldoBrida.conversaciones, .coleccionesX, .recetasModelos, .perfilesInferencia] {
            await #expect(throws: ErrorRepositorioRespaldoBrida.self, "\(seccion)") {
                _ = try await datos.repo.apartarIlegibles([seccion], deOtraVersion: false)
            }
        }
        #expect(try intactos())
        #expect(try datos.apartados().isEmpty)

        let importacion = try await confirmar(try documentoCompletoEjemplo(), .fusionar, en: datos)
        #expect(!importacion.esError)
        #expect(try datos.apartados() == datos.danados.mapValues { _ in ConDanados.deOtraVersion })
        #expect(Set(try datos.conversaciones.cargar().map(\.titulo)) == ["Sana", "Resumen de prueba"])
    }

    @Test("Una copia programada que no se puede hacer espera antes de volver a intentarlo")
    @MainActor
    func copiaProgramadaQueFallaEspera() async throws {
        let programador = ProgramadorCopiaBrida(defaults: DefaultsDePrueba.nuevo())
        programador.actualizar(AjustesCopiaProgramadaBrida(frecuencia: .diaria, destino: NSTemporaryDirectory()))
        try #require(programador.ajustes.segundosHastaProxima(ahora: .now, ultima: nil) == 0)
        var intentos = 0
        let bucle = Task {
            await programador.bucle(esperaTrasFallo: .seconds(60)) {
                intentos += 1
                if intentos > 50 { try await Task.sleep(for: .seconds(60)) }
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let intentado = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(10)) {
            intentos >= 1
        }
        #expect(intentado, "el bucle programado debe haber intentado la copia")
        bucle.cancel()
        await bucle.value
        #expect(intentos == 1)
    }

    @Test("Una conversación dañada no deja sin historial al Asistente")
    @MainActor
    func historialConUnaConversacionDanada() async throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        var avisos: [String] = []
        let chat = AlmacenChatVLM(repositorio: datos.conversaciones, centro: NotificationCenter(),
                                  anunciar: { avisos.append($0) })
        await chat.cargar()
        await chat.cargar(forzar: true)
        #expect(chat.conversaciones.map(\.titulo) == ["Sana"])
        #expect(avisos.count == 1)
        #expect(avisos.first?.contains(".danado-") == true)
        #expect(try datos.apartados().keys.filter { $0.hasPrefix("conversaciones/") }.count == 2)
    }

    @Test("Restaurar una conversación más reciente conserva de la de aquí lo que la copia no lleva")
    func restaurarConservaLoQueLaCopiaNoLleva() throws {
        let datos = try ConDanados()
        defer { datos.borrar() }
        _ = try datos.conversaciones.apartarIlegibles(deOtraVersion: false)
        let mensaje = MensajeConversacionVLM(rol: .usuario, texto: "Hola", interno: true, consultaInternet: "tiempo")
        var local = ConversacionVLM(titulo: "Antes", actualizada: Date(timeIntervalSince1970: 1000), modelo: "qwen3-vl",
                                    mensajes: [mensaje], etiquetas: ["trabajo"], ramaDe: UUID(), personaID: UUID(), memoriaActiva: true)
        try datos.conversaciones.guardar(local)
        var copia = RepositorioRespaldoBrida.sanearConversacion(local)
        copia.titulo = "Después"
        copia.actualizada = Date(timeIntervalSince1970: 2000)

        try datos.repo.restaurarConversaciones([copia], modo: .fusionar)

        local.titulo = "Después"
        local.actualizada = copia.actualizada
        let creadas = local.mensajes[0].creado
        let final = try #require(try datos.conversaciones.cargar().first { $0.id == local.id })
        #expect(abs(final.mensajes[0].creado.timeIntervalSince(creadas)) < 1)
        #expect((final.titulo, final.actualizada) == (local.titulo, local.actualizada))
        #expect((final.etiquetas, final.ramaDe, final.personaID) == (local.etiquetas, local.ramaDe, local.personaID))
        #expect(final.memoriaActiva)
        #expect(final.mensajes[0].interno == true)
        #expect(final.mensajes[0].consultaInternet == "tiempo")
    }

    // MARK: - Pruebas negativas y de blindaje

    @Test("Degradación a v1 con secciones se rechaza en importar(), verificarIntegridad() y confirmar()")
    @MainActor
    func degradacionAV1ConSeccionesG6Rechazada() async throws {
        let docV2 = try documentoCompletoEjemplo()
        let datosV2 = try #require(docV2.codificada())
        var json = try #require(JSONSerialization.jsonObject(with: datosV2) as? [String: Any])
        json["version"] = 1
        let datosDegradadosConIntegridad = try JSONSerialization.data(withJSONObject: json)
        guard case .failure = ExportadorBrida.importar(datosDegradadosConIntegridad) else {
            Issue.record("Debía rechazar un v1 con secciones G6 y bloque integridad")
            return
        }

        json.removeValue(forKey: "integridad")
        let datosDegradadosSinIntegridad = try JSONSerialization.data(withJSONObject: json)
        guard case .failure = ExportadorBrida.importar(datosDegradadosSinIntegridad) else {
            Issue.record("Debía rechazar un v1 con secciones G6 sin integridad")
            return
        }

        var docV1Mutado = docV2
        docV1Mutado.version = 1
        docV1Mutado.integridad = nil
        if case .success = ExportadorBrida.verificarIntegridad(docV1Mutado) {
            Issue.record("verificarIntegridad no puede devolver éxito en v1 con secciones G6")
        }

        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-v1-deg-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let repo = RepositorioRespaldoBrida(directorioBase: base)
        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasApp(defaults: defaults)
        let favs = AlmacenFavoritos(directorio: base)
        let almacenImp = AlmacenImportacion(memoria: memoriaPersonasTemporal())

        var lanzoError = false
        do {
            try await almacenImp.confirmar(
                docV1Mutado,
                modo: .sustituir,
                preferencias: prefs,
                restauracion: RestauracionBrida(defaults: defaults),
                favoritos: favs,
                almacen: nil,
                repositorio: repo
            )
        } catch {
            lanzoError = true
        }
        #expect(lanzoError)
        #expect(repo.leerConversaciones().isEmpty)
        #expect(await repo.leerColeccionesX().isEmpty)
    }

    @Test("Manifiesto manipulado se rechaza al pasar por importar()")
    func manifiestoManipuladoEnImportarRechazado() throws {
        // 1. Sin manifiesto de integridad en v2
        var sinIntegridad = try documentoCompletoEjemplo()
        sinIntegridad.integridad = nil
        guard case .failure(.integridadInvalida) = ExportadorBrida.importar(sinIntegridad.codificada()) else {
            Issue.record("Debía rechazar v2 sin manifiesto de integridad")
            return
        }

        // 2. sha256_total alterado
        var totalAlterado = try documentoCompletoEjemplo()
        totalAlterado.integridad?.sha256Total = String(repeating: "0", count: 64)
        guard case .failure(.integridadInvalida) = ExportadorBrida.importar(totalAlterado.codificada()) else {
            Issue.record("Debía rechazar sha256_total alterado")
            return
        }

        // 3. Algoritmo manipulado
        var algoAlterado = try documentoCompletoEjemplo()
        algoAlterado.integridad?.algoritmo = "md5"
        guard case .failure(.integridadInvalida) = ExportadorBrida.importar(algoAlterado.codificada()) else {
            Issue.record("Debía rechazar algoritmo distinto de sha256")
            return
        }

        // 4. Sección eliminada del manifiesto
        var seccionFaltante = try documentoCompletoEjemplo()
        seccionFaltante.integridad?.secciones.removeLast()
        guard case .failure(.integridadInvalida) = ExportadorBrida.importar(seccionFaltante.codificada()) else {
            Issue.record("Debía rechazar manifiesto con secciones faltantes")
            return
        }
    }

    @Test("Colecciones de X maliciosas (URL fuera de origen o clave falsa) se rechazan en importar()")
    func coleccionesXMaliciosasRechazadasEnImportar() throws {
        func docConX(_ elementos: [ElementoX]) throws -> Data {
            let doc = try ExportadorBrida.construirDocumentoCompleto(
                generado: "2026-11-28T17:00:00Z",
                preferencias: PreferenciasExportadas(),
                ajustesExtendidos: AjustesExtendidosExportados(),
                manifiesto: [],
                favoritos: .vacio,
                conversaciones: [],
                coleccionesX: elementos,
                perfilesInferencia: [],
                recetasModelos: [],
                cuentasReferencia: []
            )
            return doc.codificada()!
        }

        let pubMaliciosaHost = PublicacionX(
            usuario: "attacker",
            identificador: "999",
            urlCanonica: "https://x.com.evil.example/attacker/status/999",
            texto: "phishing",
            fecha: nil,
            medios: [],
            enlaces: []
        )
        let elemHostMalo = ElementoX(
            id: UUID(),
            clave: pubMaliciosaHost.urlCanonica,
            coleccion: "Guardados",
            raiz: pubMaliciosaHost,
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida,
                capturadaEn: Date(timeIntervalSince1970: 1_760_000_100),
                paginaOrigen: "https://x.com",
                versionSelectores: "1"
            )
        )
        guard case .failure(.esquemaInvalido) = ExportadorBrida.importar(try docConX([elemHostMalo])) else {
            Issue.record("Debía rechazar colección de X con host fuera de origen")
            return
        }

        let pubValida = elementoXEjemplo(tweetId: "3001").raiz
        let elemClaveFalsa = ElementoX(
            id: UUID(),
            clave: "https://x.com/otro/status/999999",
            coleccion: "Guardados",
            raiz: pubValida,
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida,
                capturadaEn: Date(timeIntervalSince1970: 1_760_000_100),
                paginaOrigen: pubValida.urlCanonica,
                versionSelectores: "1"
            )
        )
        guard case .failure(.esquemaInvalido) = ExportadorBrida.importar(try docConX([elemClaveFalsa])) else {
            Issue.record("Debía rechazar colección de X con clave falsa")
            return
        }

        let pubHttp = PublicacionX(
            usuario: "brida_dev",
            identificador: "3002",
            urlCanonica: "http://x.com/brida_dev/status/3002",
            texto: "http plano",
            fecha: nil,
            medios: [],
            enlaces: []
        )
        let elemHttp = ElementoX(
            id: UUID(),
            clave: pubHttp.urlCanonica,
            coleccion: "Guardados",
            raiz: pubHttp,
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida,
                capturadaEn: Date(timeIntervalSince1970: 1_760_000_100),
                paginaOrigen: "https://x.com",
                versionSelectores: "1"
            )
        )
        guard case .failure(.esquemaInvalido) = ExportadorBrida.importar(try docConX([elemHttp])) else {
            Issue.record("Debía rechazar colección de X con HTTP plano")
            return
        }
    }

    @Test("Archivo de más de 32 MB se rechaza en importar() y leerSeguro()")
    func archivoMayorDe32MBRechazado() throws {
        let gigante = Data(count: DocumentoBrida.longitudMaxima + 1)
        guard case .failure(.demasiadoGrande) = ExportadorBrida.importar(gigante) else {
            Issue.record("importar() debía rechazar datos de más de 32 MB")
            return
        }

        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-big-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let url = base.appendingPathComponent("gigante.brida.json")
        try gigante.write(to: url)
        guard case .failure(.demasiadoGrande) = ExportadorBrida.leerSeguro(de: url) else {
            Issue.record("leerSeguro() debía rechazar archivos de más de 32 MB")
            return
        }
    }

    @Test("Repositorio revalida colecciones de X importadas y descarta lo inválido")
    func repositorioRevalidaColeccionesX() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-xval-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repo = RepositorioRespaldoBrida(directorioBase: base)
        let valido = elementoXEjemplo(tweetId: "4001", texto: "Válido")
        let pubFuera = PublicacionX(
            usuario: "evil", identificador: "1",
            urlCanonica: "https://evil.example/evil/status/1",
            texto: "Malo", fecha: nil, medios: [], enlaces: []
        )
        let invalidoOrigen = ElementoX(
            id: UUID(), clave: pubFuera.urlCanonica, coleccion: "Guardados",
            raiz: pubFuera, respuestas: [],
            procedencia: ProcedenciaX(origen: .botonBrida, capturadaEn: .now, paginaOrigen: "https://evil.example", versionSelectores: "1")
        )
        let invalidoClave = ElementoX(
            id: UUID(), clave: "https://x.com/falso/status/999", coleccion: "Guardados",
            raiz: valido.raiz, respuestas: [], procedencia: valido.procedencia
        )

        let descartados = try await repo.restaurarColeccionesX([valido, invalidoOrigen, invalidoClave], modo: .sustituir)
        #expect(descartados == 2)
        let guardadas = await repo.leerColeccionesX()
        #expect(guardadas.count == 1)
        #expect(guardadas.first?.clave == valido.clave)
    }

    @Test("Exportación rechaza enlaces simbólicos en la ruta padre")
    func exportacionRechazaSymlinkEnPadre() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-symparent-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let realPadre = base.appendingPathComponent("real", isDirectory: true)
        let sub = realPadre.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)

        let enlacePadre = base.appendingPathComponent("enlace-padre")
        try fm.createSymbolicLink(at: enlacePadre, withDestinationURL: realPadre)
        let destinoATravesDeEnlace = enlacePadre.appendingPathComponent("sub", isDirectory: true)

        let fakeHome = base.appendingPathComponent("home", isDirectory: true)
        if case .success = ExportadorBrida.validarDestinoExportacion(destinoATravesDeEnlace, homeDirectory: fakeHome) {
            Issue.record("No debe permitir exportar cuando un directorio padre es un enlace simbólico")
        }
    }

    @Test("Si falla una sección durante confirmar(), se restaura la copia previa (rollback)")
    @MainActor
    func rollbackSiFallaSeccionAlRestaurar() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-rollback-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repo = RepositorioRespaldoBrida(directorioBase: base)
        let convLocal = ConversacionVLM(titulo: "Original", modelo: "qwen3-vl", mensajes: [])
        try DirectorioConversacionesVLM(directorio: repo.directorioConversaciones).guardar(convLocal)
        let xLocal = elementoXEjemplo(tweetId: "5001", texto: "Original X")
        try await repo.restaurarColeccionesX([xLocal], modo: .sustituir)
        try repo.restaurarPerfiles([PerfilInferenciaRespaldo(modeloId: "orig-m", temperatura: 0.5)], modo: .sustituir)

        // Las recetas se leen, pero no se pueden escribir.
        try repo.restaurarRecetas([], modo: .sustituir)
        try fm.setAttributes([.immutable: true], ofItemAtPath: repo.archivoRecetas.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: repo.archivoRecetas.path) }

        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasApp(defaults: defaults)
        prefs.tema = .brida
        let favs = AlmacenFavoritos(directorio: base)
        let favOriginal = EstadoFavoritos(favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "orig/m", titulo: "Orig")])
        try favs.importarConRespaldo(favOriginal)

        let doc = try documentoCompletoEjemplo()
        let almacenImp = AlmacenImportacion(memoria: memoriaPersonasTemporal())
        var fallo = false
        do {
            try await almacenImp.confirmar(
                doc,
                modo: .sustituir,
                preferencias: prefs,
                restauracion: RestauracionBrida(defaults: defaults),
                favoritos: favs,
                almacen: nil,
                repositorio: repo
            )
        } catch {
            fallo = true
        }

        #expect(fallo)
        #expect(almacenImp.esError)
        #expect(prefs.tema == .brida)
        #expect(favs.estado == favOriginal)
        #expect(repo.leerConversaciones().map(\.titulo) == ["Original"])
        #expect(await repo.leerColeccionesX().map(\.clave) == [xLocal.clave])
        #expect(repo.leerPerfiles().map(\.modeloId) == ["orig-m"])
    }

    // MARK: - Pruebas de regresión

    @Test("Una conversación local con imagen sobrevive intacta (ruta y bookmark) a Fusionar, Sustituir y rollback")
    @MainActor
    func conversacionLocalConImagenSobreviveAFusionarSustituirYRollback() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("g6-img-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repo = RepositorioRespaldoBrida(directorioBase: base)
        let dirConvs = DirectorioConversacionesVLM(directorio: repo.directorioConversaciones)

        let rutaEsperada = "/Users/privado/imagenes/muestra.png"
        let bookmarkEsperado = Data("bookmark-seguro-vlm-123".utf8)
        let msgId = UUID()
        let convLocal = ConversacionVLM(
            titulo: "Local con adjunto",
            creada: Date(timeIntervalSince1970: 1_760_000_000),
            actualizada: Date(timeIntervalSince1970: 1_760_000_100),
            modelo: "qwen3-vl",
            mensajes: [
                MensajeConversacionVLM(
                    id: msgId,
                    rol: .usuario,
                    texto: "Analiza esta foto",
                    creado: Date(timeIntervalSince1970: 1_760_000_050),
                    imagenes: [
                        ReferenciaImagenConversacionVLM(
                            ruta: rutaEsperada,
                            nombre: "muestra.png",
                            mime: "image/png",
                            bookmark: bookmarkEsperado
                        )
                    ]
                )
            ]
        )
        try dirConvs.guardar(convLocal)

        // 1. Fusionar con lista vacía o documento distinto: la local no se toca y conserva ruta y bookmark.
        try repo.restaurarConversaciones([], modo: .fusionar)
        let trasFusionVacia = try dirConvs.cargar().first(where: { $0.id == convLocal.id })
        #expect(trasFusionVacia?.mensajes.first?.imagenes.first?.ruta == rutaEsperada)
        #expect(trasFusionVacia?.mensajes.first?.imagenes.first?.bookmark == bookmarkEsperado)

        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasApp(defaults: defaults)
        let favs = AlmacenFavoritos(directorio: base)
        let almacenImp = AlmacenImportacion(memoria: memoriaPersonasTemporal())

        let docOtro = try documentoCompletoEjemplo()
        try await almacenImp.confirmar(
            docOtro,
            modo: .fusionar,
            preferencias: prefs,
            restauracion: RestauracionBrida(defaults: defaults),
            favoritos: favs,
            almacen: nil,
            repositorio: repo
        )
        let trasFusionConfirmar = try dirConvs.cargar().first(where: { $0.id == convLocal.id })
        #expect(trasFusionConfirmar?.mensajes.first?.imagenes.first?.ruta == rutaEsperada)
        #expect(trasFusionConfirmar?.mensajes.first?.imagenes.first?.bookmark == bookmarkEsperado)

        // 2. Sustituir con un documento que incluye esa conversación saneada: conserva ruta y bookmark locales.
        let convSaneada = try #require(repo.leerConversaciones().first(where: { $0.id == convLocal.id }))
        let docMismaConv = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T18:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [],
            favoritos: .vacio,
            conversaciones: [convSaneada],
            coleccionesX: [],
            perfilesInferencia: [],
            recetasModelos: [],
            cuentasReferencia: []
        )
        try await almacenImp.confirmar(
            docMismaConv,
            modo: .sustituir,
            preferencias: prefs,
            restauracion: RestauracionBrida(defaults: defaults),
            favoritos: favs,
            almacen: nil,
            repositorio: repo
        )
        let trasSustituir = try dirConvs.cargar().first(where: { $0.id == convLocal.id })
        #expect(trasSustituir?.mensajes.first?.imagenes.first?.ruta == rutaEsperada)
        #expect(trasSustituir?.mensajes.first?.imagenes.first?.bookmark == bookmarkEsperado)

        // Comprobar que la copia previa guardada antes de Sustituir también conserva ruta y bookmark.
        let copiasPrevias = try fm.contentsOfDirectory(at: repo.directorioRespaldosPrevios, includingPropertiesForKeys: nil)
        #expect(!copiasPrevias.isEmpty)
        let convsEnCopiaPrevia = copiasPrevias.flatMap { repo.leerConversacionesDeCopiaPrevia(en: $0) }
        let previaLocal = convsEnCopiaPrevia.first(where: { $0.id == convLocal.id })
        #expect(previaLocal?.mensajes.first?.imagenes.first?.ruta == rutaEsperada)
        #expect(previaLocal?.mensajes.first?.imagenes.first?.bookmark == bookmarkEsperado)

        // 3. Rollback tras fallo en recetas durante Sustituir: restaura los ConversacionVLM originales con ruta y bookmark.
        try? fm.removeItem(at: repo.archivoRecetas)
        try fm.createDirectory(at: repo.archivoRecetas, withIntermediateDirectories: true)
        var fallo = false
        do {
            try await almacenImp.confirmar(
                docOtro,
                modo: .sustituir,
                preferencias: prefs,
                restauracion: RestauracionBrida(defaults: defaults),
                favoritos: favs,
                almacen: nil,
                repositorio: repo
            )
        } catch {
            fallo = true
        }
        #expect(fallo)
        let trasRollback = try dirConvs.cargar().first(where: { $0.id == convLocal.id })
        #expect(trasRollback?.mensajes.first?.imagenes.first?.ruta == rutaEsperada)
        #expect(trasRollback?.mensajes.first?.imagenes.first?.bookmark == bookmarkEsperado)
    }

    @Test("Un archivo con perfiles o recetas duplicados y hash recalculado se rechaza en importar() sin cerrar la app")
    func duplicadosEnPerfilesYRecetasRechazados() throws {
        let perfilesDuplicados = [
            PerfilInferenciaRespaldo(modeloId: "m", temperatura: 0.2),
            PerfilInferenciaRespaldo(modeloId: "m", temperatura: 0.8),
        ]
        let docPerfiles = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T18:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [],
            favoritos: .vacio,
            conversaciones: [],
            coleccionesX: [],
            perfilesInferencia: perfilesDuplicados,
            recetasModelos: [],
            cuentasReferencia: []
        )
        let datosPerfiles = try #require(docPerfiles.codificada())
        guard case .failure(let errorPerfiles) = ExportadorBrida.importar(datosPerfiles) else {
            Issue.record("importar() debía rechazar perfiles con modeloId duplicado")
            return
        }
        #expect(errorPerfiles == .duplicadosEnSeccion("perfiles de inferencia"))
        #expect(errorPerfiles.motivo.contains("repetidos"))

        let recetasDuplicadas = [
            RecetaModeloRespaldo(id: "m", motorElegido: "mlx-lm"),
            RecetaModeloRespaldo(id: "m", motorElegido: "llama.cpp"),
        ]
        let docRecetas = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T18:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [],
            favoritos: .vacio,
            conversaciones: [],
            coleccionesX: [],
            perfilesInferencia: [],
            recetasModelos: recetasDuplicadas,
            cuentasReferencia: []
        )
        let datosRecetas = try #require(docRecetas.codificada())
        guard case .failure(let errorRecetas) = ExportadorBrida.importar(datosRecetas) else {
            Issue.record("importar() debía rechazar recetas con id duplicado")
            return
        }
        #expect(errorRecetas == .duplicadosEnSeccion("recetas de modelos"))
        #expect(errorRecetas.motivo.contains("repetidos"))

        // Las fusiones puras tampoco se cierran nunca aunque los datos locales contengan duplicados.
        let fusionPerfiles = ExportadorBrida.fusionarPerfiles(locales: perfilesDuplicados, importados: [
            PerfilInferenciaRespaldo(modeloId: "m2", temperatura: 0.5)
        ])
        #expect(fusionPerfiles.count == 2)
        #expect(fusionPerfiles.first(where: { $0.modeloId == "m" })?.temperatura == 0.2)

        let fusionRecetas = ExportadorBrida.fusionarRecetas(locales: recetasDuplicadas, importadas: [
            RecetaModeloRespaldo(id: "m2", motorElegido: "omlx")
        ])
        #expect(fusionRecetas.count == 2)
        #expect(fusionRecetas.first(where: { $0.id == "m" })?.motorElegido == "mlx-lm")

        let idDup = UUID()
        let c1 = ConversacionRespaldoBrida(id: idDup, titulo: "Vieja", actualizada: Date(timeIntervalSince1970: 10), modelo: "m")
        let c2 = ConversacionRespaldoBrida(id: idDup, titulo: "Nueva", actualizada: Date(timeIntervalSince1970: 20), modelo: "m")
        let fusionConvs = ExportadorBrida.fusionarConversaciones(locales: [c1, c2], importadas: [])
        #expect(fusionConvs.count == 1)
        #expect(fusionConvs.first?.titulo == "Nueva")
    }
}
