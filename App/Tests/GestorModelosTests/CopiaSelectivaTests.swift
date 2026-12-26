//
//  CopiaSelectivaTests.swift — pruebas de comportamiento
//
//  Cubre: exclusión física de secciones, metadatos y tamaños del paquete,
//  validación del contenedor, cuentas solo como referencia y con consentimiento,
//  restauración selectiva, programación diaria/semanal con retención y las
//  comprobaciones de rutas del asistente de migración.
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@Suite("Copia selectiva y migración", .estadoDePruebaPropio)
struct CopiaSelectivaTests {

    // MARK: - Datos de ejemplo

    private func elementoX(id: UUID = UUID()) -> ElementoX {
        let publicacion = PublicacionX(
            usuario: "brida_dev",
            identificador: "1001",
            urlCanonica: "https://x.com/brida_dev/status/1001",
            texto: "Hola X",
            fecha: Date(timeIntervalSince1970: 1_760_000_000),
            medios: [],
            enlaces: []
        )
        return ElementoX(
            id: id,
            clave: publicacion.urlCanonica,
            coleccion: "Guardados",
            raiz: publicacion,
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida,
                capturadaEn: Date(timeIntervalSince1970: 1_760_000_100),
                paginaOrigen: publicacion.urlCanonica,
                versionSelectores: "1"
            )
        )
    }

    private func documentoEjemplo() throws -> DocumentoBrida {
        let carpeta = CarpetaConversacionesRespaldoBrida(
            id: UUID(),
            nombre: "Investigación",
            creada: Date(timeIntervalSince1970: 1_760_000_000),
            actualizada: Date(timeIntervalSince1970: 1_760_000_100)
        )
        let conversacion = ConversacionRespaldoBrida(
            titulo: "Resumen",
            modelo: "qwen3-vl",
            mensajes: [
                MensajeConversacionRespaldo(rol: "usuario", texto: "Analiza esto"),
                MensajeConversacionRespaldo(rol: "modelo", texto: "Se observa un gráfico."),
            ],
            carpetaID: carpeta.id
        )
        return try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-30T10:00:00Z",
            preferencias: PreferenciasExportadas(tema: "coral"),
            ajustesExtendidos: AjustesExtendidosExportados(avisosActivados: true),
            manifiesto: [ModeloManifiesto(origen: "hf", id: "Qwen/Qwen3-VL", revision: "rev1")],
            favoritos: EstadoFavoritos(
                favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3-VL", titulo: "Qwen3 VL")],
                colecciones: [ColeccionBrida(id: "c1", nombre: "Visión")]
            ),
            conversaciones: [conversacion],
            carpetasConversaciones: [carpeta],
            coleccionesX: [elementoX()],
            perfilesInferencia: [PerfilInferenciaRespaldo(modeloId: "qwen3-vl", temperatura: 0.2)],
            recetasModelos: [RecetaModeloRespaldo(id: "qwen3-vl", motorElegido: "mlx-lm")],
            cuentasReferencia: [
                CuentaReferenciaRespaldo(proveedor: "hf", etiqueta: "Hugging Face", vinculada: true, usuario: "usuario-prueba"),
                CuentaReferenciaRespaldo(proveedor: "civitai", etiqueta: "Civitai", vinculada: false, usuario: nil),
            ]
        )
    }

    private func estadoLocal() -> EstadoLocalRespaldoBrida {
        EstadoLocalRespaldoBrida(
            conversaciones: [],
            carpetasConversaciones: [],
            coleccionesX: [],
            perfilesInferencia: [],
            recetasModelos: [],
            favoritos: .vacio,
            manifiesto: [],
            sinOrigen: [],
            cuentasReferencia: []
        )
    }

    // MARK: - Paquete

    @Test("El paquete elimina físicamente lo no elegido y declara bytes y elementos")
    func paqueteEliminaLoNoElegido() throws {
        let documento = try documentoEjemplo()
        let paquete = try ExportadorBrida.construirPaquete(
            desde: documento,
            seleccion: [.ajustes, .conversaciones],
            consentimientoCuentas: false
        )

        #expect(paquete.favoritos == nil)
        #expect(paquete.coleccionesX == nil)
        #expect(paquete.perfilesInferencia == nil)
        #expect(paquete.recetasModelos == nil)
        #expect(paquete.cuentasReferencia == nil)
        #expect(paquete.manifiesto.isEmpty)
        #expect(paquete.conversaciones?.count == 1)

        let metadatos = try #require(paquete.paquete)
        #expect(metadatos.incluidas == [.ajustes, .conversaciones])
        // Sin memoria ni personas en el documento, el paquete declara solo las ocho secciones base.
        #expect(metadatos.secciones.count == SeccionRespaldoBrida.allCases.filter { !$0.esOpcionalTardia }.count)
        #expect(metadatos.secciones.first { $0.seccion == .conversaciones }?.bytes ?? 0 > 0)
        #expect(metadatos.secciones.first { $0.seccion == .favoritos }?.bytes == 0)
        #expect(metadatos.secciones.first { $0.seccion == .favoritos }?.elementos == 0)
        #expect(metadatos.tamanoSecciones == metadatos.bytesIncluidos)

        guard case .success = ExportadorBrida.verificarPaquete(paquete) else {
            Issue.record("El paquete construido debe ser válido")
            return
        }
        let datos = try #require(paquete.codificada())
        guard case .success(let leido) = ExportadorBrida.importar(datos) else {
            Issue.record("El paquete debe importarse y verificar SHA-256")
            return
        }
        #expect(leido.favoritos == nil)
        #expect(leido.conversaciones?.count == 1)
    }

    @Test("Un paquete con una sección no declarada se rechaza aunque recalculen SHA-256")
    func seccionNoDeclaradaRechazada() throws {
        var alterado = try ExportadorBrida.construirPaquete(
            desde: documentoEjemplo(),
            seleccion: [.ajustes, .conversaciones],
            consentimientoCuentas: false
        )
        alterado.favoritos = EstadoFavoritos(
            favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "otro", titulo: "Otro")],
            colecciones: []
        )
        alterado.integridad = try ExportadorBrida.calcularIntegridad(de: alterado)

        guard case .failure = ExportadorBrida.importar(alterado.codificada()) else {
            Issue.record("El contenedor no puede llevar secciones que declara excluidas")
            return
        }
    }

    @Test("Las cuentas solo viajan como referencia y solo con consentimiento explícito")
    func cuentasSoloConConsentimiento() throws {
        let documento = try documentoEjemplo()
        let sinConsentimiento = try ExportadorBrida.construirPaquete(
            desde: documento,
            seleccion: Set(SeccionRespaldoBrida.allCases),
            consentimientoCuentas: false
        )
        #expect(sinConsentimiento.cuentasReferencia == nil)
        #expect(sinConsentimiento.paquete?.incluidas.contains(.cuentasReferencia) == false)

        let conConsentimiento = try ExportadorBrida.construirPaquete(
            desde: documento,
            seleccion: Set(SeccionRespaldoBrida.allCases),
            consentimientoCuentas: true
        )
        #expect(conConsentimiento.cuentasReferencia?.count == 2)
        #expect(conConsentimiento.paquete?.incluidas.contains(.cuentasReferencia) == true)

        let datosJSON = try #require(conConsentimiento.codificada())
        let texto = String(decoding: datosJSON, as: UTF8.self)
        for prohibida in ["\"token\"", "password", "api_key", "bearer", "cookie",
                          "/Users/", ".safetensors", ".gguf", "bookmark", "secret"] {
            #expect(!texto.localizedCaseInsensitiveContains(prohibida))
        }
        guard case .success = ExportadorBrida.verificarPaquete(conConsentimiento) else {
            Issue.record("El paquete con referencias debe ser válido")
            return
        }
    }

    @Test("La vista previa muestra tamaño, delta y las secciones excluidas")
    func vistaPreviaConTamanosYDelta() throws {
        let paquete = try ExportadorBrida.construirPaquete(
            desde: documentoEjemplo(),
            seleccion: [.ajustes, .conversaciones],
            consentimientoCuentas: false
        )
        let previa = RepositorioRespaldoBrida.construirVistaPrevia(
            documento: paquete,
            actual: estadoLocal(),
            modo: .fusionar
        )
        let conversaciones = try #require(previa.first { $0.seccion == .conversaciones })
        #expect(conversaciones.incluida)
        #expect(conversaciones.bytes > 0)
        #expect(conversaciones.enCopia == 1)
        #expect(conversaciones.delta == 1)

        let favoritos = try #require(previa.first { $0.seccion == .favoritos })
        #expect(!favoritos.incluida)
        #expect(favoritos.bytes == 0)
        #expect(favoritos.integridad == "Excluida")
        #expect(favoritos.accion == "No se restaura")
    }

    // MARK: - Restauración selectiva

    @Test("Restaurar solo conversaciones no toca X, perfiles, recetas ni favoritos")
    @MainActor
    func restauracionSelectiva() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-selectiva-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repositorio = RepositorioRespaldoBrida(directorioBase: base)
        let xLocal = elementoX()
        try await repositorio.restaurarColeccionesX([xLocal], modo: .sustituir)
        try repositorio.restaurarPerfiles(
            [PerfilInferenciaRespaldo(modeloId: "local", temperatura: 0.4)], modo: .sustituir
        )
        try repositorio.restaurarRecetas(
            [RecetaModeloRespaldo(id: "local", motorElegido: "mlx-lm")], modo: .sustituir
        )

        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        let favoritos = AlmacenFavoritos(directorio: base)
        let importacion = AlmacenImportacion()

        let paquete = try ExportadorBrida.construirPaquete(
            desde: documentoEjemplo(),
            seleccion: [.conversaciones],
            consentimientoCuentas: false
        )
        try await importacion.confirmar(
            paquete,
            modo: .sustituir,
            preferencias: preferencias,
            restauracion: RestauracionBrida(defaults: defaults),
            favoritos: favoritos,
            almacen: nil,
            seleccion: [.conversaciones],
            repositorio: repositorio
        )

        let coleccionesX = await repositorio.leerColeccionesX()
        #expect(repositorio.leerConversaciones().count == 1)
        #expect(coleccionesX.map(\.clave) == [xLocal.clave])
        #expect(repositorio.leerPerfiles().map(\.modeloId) == ["local"])
        #expect(repositorio.leerRecetasGuardadas().map(\.id) == ["local"])
        #expect(favoritos.estado.favoritos.isEmpty)
        #expect(importacion.cuentasARevincular.isEmpty)
        #expect(importacion.planesPendientes.isEmpty)
    }

    @Test("Un fallo posterior a las recetas las devuelve a su estado anterior")
    @MainActor
    func rollbackDeRecetas() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-rollback-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let repositorio = RepositorioRespaldoBrida(directorioBase: base)
        try repositorio.restaurarRecetas(
            [RecetaModeloRespaldo(id: "local", motorElegido: "mlx-lm")], modo: .sustituir
        )
        // El archivo de perfiles se convierte en carpeta: la restauración de
        // perfiles falla después de haber aplicado las recetas.
        try fm.createDirectory(
            at: base.appendingPathComponent("perfiles-inferencia.json", isDirectory: false),
            withIntermediateDirectories: true
        )

        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        let favoritos = AlmacenFavoritos(directorio: base)
        let importacion = AlmacenImportacion()
        let paquete = try ExportadorBrida.construirPaquete(
            desde: documentoEjemplo(),
            seleccion: [.recetasModelos, .perfilesInferencia],
            consentimientoCuentas: false
        )

        var fallo = false
        do {
            try await importacion.confirmar(
                paquete,
                modo: .sustituir,
                preferencias: preferencias,
                restauracion: RestauracionBrida(defaults: defaults),
                favoritos: favoritos,
                almacen: nil,
                seleccion: [.recetasModelos, .perfilesInferencia],
                repositorio: repositorio
            )
        } catch {
            fallo = true
        }

        #expect(fallo)
        #expect(repositorio.leerRecetasGuardadas().map(\.id) == ["local"])
    }

    // MARK: - Programación

    @Test("La programación diaria y semanal respeta la hora y la última copia")
    func programacionDiariaYSemanal() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let ultima = calendario.date(from: DateComponents(
            year: 2026, month: 11, day: 30, hour: 22, minute: 0
        ))!

        var diaria = AjustesCopiaProgramadaBrida(
            frecuencia: .diaria, hora: 3, minuto: 0, retencion: 7, destino: "/tmp/copias"
        )
        #expect(diaria.debeEjecutar(ahora: ultima.addingTimeInterval(2 * 3_600), ultima: ultima, calendario: calendario) == false)
        #expect(diaria.debeEjecutar(ahora: ultima.addingTimeInterval(7 * 3_600), ultima: ultima, calendario: calendario))
        #expect(diaria.debeEjecutar(ahora: ultima, ultima: nil, calendario: calendario))

        var semanal = diaria
        semanal.frecuencia = .semanal
        #expect(semanal.debeEjecutar(ahora: ultima.addingTimeInterval(3 * 86_400), ultima: ultima, calendario: calendario) == false)
        #expect(semanal.debeEjecutar(ahora: ultima.addingTimeInterval(8 * 86_400), ultima: ultima, calendario: calendario))

        diaria.frecuencia = .manual
        #expect(diaria.debeEjecutar(ahora: ultima.addingTimeInterval(30 * 86_400), ultima: nil, calendario: calendario) == false)
    }

    @Test("La retención conserva solo las copias más recientes")
    func retencionConservaLasMasRecientes() {
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        let archivos = (0..<5).map { indice in
            (url: URL(fileURLWithPath: "/tmp/brida-paquete-\(indice).brida.json"),
             fecha: ahora.addingTimeInterval(Double(-indice)))
        }
        let sobran = AjustesCopiaProgramadaBrida.archivosQueSobran(archivos, retencion: 2)
        #expect(sobran.count == 3)
        #expect(!sobran.contains { $0.lastPathComponent.contains("-0.") || $0.lastPathComponent.contains("-1.") })
        #expect(AjustesCopiaProgramadaBrida.archivosQueSobran(archivos, retencion: 9).isEmpty)
    }

    @Test("El nombre del paquete manual y el de la copia programada son distintos")
    func nombreYFiltroDeArchivos() {
        #expect(ExportadorBrida.nombreArchivoPaquete().hasPrefix("brida-paquete-"))
        #expect(ExportadorBrida.nombreArchivoPaquete().hasSuffix(".brida.json"))
        #expect(ExportadorBrida.nombreArchivoProgramado().hasPrefix("brida-programada-"))
        #expect(ExportadorBrida.nombreArchivoProgramado().hasSuffix(".brida.json"))
        #expect(ExportadorBrida.esArchivoProgramadoBrida("brida-programada-20261130-030000.brida.json"))
        #expect(!ExportadorBrida.esArchivoProgramadoBrida("brida-paquete-20261130-030000.brida.json"))
        #expect(!ExportadorBrida.esArchivoProgramadoBrida("notas.txt"))
        #expect(!ExportadorBrida.esArchivoProgramadoBrida("brida-programada-x.json"))
    }

    @Test("La poda solo borra copias programadas y respeta las exportaciones manuales")
    func podaSoloBorraCopiasProgramadas() throws {
        let fm = FileManager.default
        let carpeta = fm.temporaryDirectory.appendingPathComponent("r6-11-poda-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: carpeta) }

        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        func crear(_ nombre: String, minutos: Int) throws {
            let url = carpeta.appendingPathComponent(nombre)
            try Data("{}".utf8).write(to: url)
            try fm.setAttributes(
                [.modificationDate: ahora.addingTimeInterval(Double(-minutos) * 60)],
                ofItemAtPath: url.path
            )
        }
        for indice in 0..<5 {
            try crear("brida-programada-2026113\(indice)-030000.brida.json", minutos: indice)
            try crear("brida-paquete-2026113\(indice)-030000.brida.json", minutos: indice)
        }
        try crear("notas.txt", minutos: 0)

        let borradas = AjustesCopiaProgramadaBrida.podarProgramadas(en: carpeta, retencion: 2)
        #expect(borradas.count == 3)
        #expect(borradas.allSatisfy { $0.lastPathComponent.hasPrefix("brida-programada-") })

        let nombres = Set(try fm.contentsOfDirectory(atPath: carpeta.path))
        #expect(nombres.filter { $0.hasPrefix("brida-programada-") }.count == 2)
        #expect(nombres.filter { $0.hasPrefix("brida-paquete-") }.count == 5)
        #expect(nombres.contains("notas.txt"))
    }

    // MARK: - Asistente de migración

    @Test("Las comprobaciones del Mac de destino distinguen correcto, aviso y error")
    func comprobacionesDeMigracion() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-migra-\(UUID())", isDirectory: true)
        let datos = base.appendingPathComponent("datos", isDirectory: true)
        try fm.createDirectory(at: datos, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let paquete = base.appendingPathComponent("paquete.brida.json", isDirectory: false)
        let valido = try ExportadorBrida.construirPaquete(
            desde: documentoEjemplo(),
            seleccion: Set(SeccionRespaldoBrida.allCases),
            consentimientoCuentas: false
        )
        let datosValidos = try #require(valido.codificada())
        try datosValidos.write(to: paquete)

        let correctas = ValidadorMigracionBrida.comprobar(
            raizDatos: datos,
            raizModelos: datos,
            paquete: paquete,
            tamanoPaquete: datosValidos.count,
            espacioLibre: 512 * 1024 * 1024
        )
        #expect(correctas.allSatisfy { $0.estado == .correcto })
        #expect(correctas.first { $0.id == "paquete" }?.detalle.contains("secciones") == true)
        #expect(!ValidadorMigracionBrida.bloquea(correctas))

        let conAvisos = ValidadorMigracionBrida.comprobar(
            raizDatos: datos,
            raizModelos: base.appendingPathComponent("sin-volumen", isDirectory: true),
            paquete: paquete,
            tamanoPaquete: datosValidos.count,
            espacioLibre: 1_024
        )
        #expect(conAvisos.first { $0.id == "modelos" }?.estado == .aviso)
        #expect(conAvisos.first { $0.id == "espacio" }?.estado == .aviso)
        #expect(!ValidadorMigracionBrida.bloquea(conAvisos))

        let archivo = base.appendingPathComponent("archivo.txt")
        try Data("x".utf8).write(to: archivo)
        let errores = ValidadorMigracionBrida.comprobar(
            raizDatos: archivo,
            raizModelos: nil,
            paquete: base.appendingPathComponent("no-existe.brida.json"),
            tamanoPaquete: 0,
            espacioLibre: nil
        )
        #expect(errores.first { $0.id == "datos" }?.estado == .error)
        #expect(errores.first { $0.id == "paquete" }?.estado == .error)
        #expect(ValidadorMigracionBrida.bloquea(errores))
    }

    @Test("El paso Paquete rechaza un archivo ilegible y un esquema anterior a v3")
    func paqueteInvalidoSeRechaza() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-paquete-\(UUID())", isDirectory: true)
        let datos = base.appendingPathComponent("datos", isDirectory: true)
        try fm.createDirectory(at: datos, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let basura = base.appendingPathComponent("basura.brida.json")
        try Data("{}".utf8).write(to: basura)
        let conBasura = ValidadorMigracionBrida.comprobar(
            raizDatos: datos,
            raizModelos: nil,
            paquete: basura,
            tamanoPaquete: 2,
            espacioLibre: 512 * 1024 * 1024
        )
        let comprobacionBasura = try #require(conBasura.first { $0.id == "paquete" })
        #expect(comprobacionBasura.estado == .error)
        #expect(comprobacionBasura.detalle.contains("no es válido"))
        #expect(ValidadorMigracionBrida.bloquea(conBasura))

        let viejo = DocumentoBrida(version: DocumentoBrida.version, generado: "2026-11-30T00:00:00Z")
        let datosViejos = try #require(viejo.codificada())
        let paqueteViejo = base.appendingPathComponent("viejo.brida.json")
        try datosViejos.write(to: paqueteViejo)
        let conViejo = ValidadorMigracionBrida.comprobar(
            raizDatos: datos,
            raizModelos: nil,
            paquete: paqueteViejo,
            tamanoPaquete: datosViejos.count,
            espacioLibre: 512 * 1024 * 1024
        )
        let comprobacionViejo = try #require(conViejo.first { $0.id == "paquete" })
        #expect(comprobacionViejo.estado == .error)
        #expect(comprobacionViejo.detalle.contains("versión de copia anterior (1)"))
    }

    @Test("Una raíz que aún no existe se acepta si su padre es escribible")
    func raizNuevaConPadreEscribible() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-raiz-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let nueva = base.appendingPathComponent("Brida", isDirectory: true)
        #expect(ValidadorMigracionBrida.esCarpetaUtilizable(nueva, exigeEscritura: true))
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(URL(fileURLWithPath: "/"), exigeEscritura: true))
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(
            URL(fileURLWithPath: "/tmp/../etc", isDirectory: true), exigeEscritura: false
        ))
    }

    @Test("El validador de migración rechaza enlaces simbólicos, el sistema y ~/Library")
    func validadorMigracionEstricto() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-valida-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let real = base.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        let enlace = base.appendingPathComponent("enlace", isDirectory: true)
        try fm.createSymbolicLink(at: enlace, withDestinationURL: real)
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(enlace, exigeEscritura: true))

        let roto = base.appendingPathComponent("roto", isDirectory: true)
        try fm.createSymbolicLink(at: roto, withDestinationURL: base.appendingPathComponent("no-existe"))
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(roto, exigeEscritura: false))

        let hogar = base.appendingPathComponent("hogar", isDirectory: true)
        let library = hogar.appendingPathComponent("Library/Brida", isDirectory: true)
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(
            library, exigeEscritura: true, homeDirectory: hogar
        ))
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(URL(fileURLWithPath: "/System"), exigeEscritura: false))
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(
            URL(fileURLWithPath: base.path + "/../otra", isDirectory: true), exigeEscritura: true
        ))
    }

    @Test("El contenedor propio de la app se acepta en ~/Library; otra carpeta no")
    func contenedorPropioDeLaApp() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("r6-11-contenedor-\(UUID())", isDirectory: true)
        let hogar = base.appendingPathComponent("hogar", isDirectory: true)
        let soporte = hogar.appendingPathComponent("Library/Application Support", isDirectory: true)
        try fm.createDirectory(at: soporte, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let contenedor = soporte.appendingPathComponent("Brida", isDirectory: true)
        #expect(ValidadorMigracionBrida.esCarpetaUtilizable(
            contenedor, exigeEscritura: true, contenedorPropio: contenedor, homeDirectory: hogar
        ))
        try fm.createDirectory(at: contenedor, withIntermediateDirectories: true)
        let dentro = contenedor.appendingPathComponent("datos", isDirectory: true)
        #expect(ValidadorMigracionBrida.esCarpetaUtilizable(
            dentro, exigeEscritura: true, contenedorPropio: contenedor, homeDirectory: hogar
        ))
        let ajena = soporte.appendingPathComponent("Otra", isDirectory: true)
        #expect(!ValidadorMigracionBrida.esCarpetaUtilizable(
            ajena, exigeEscritura: true, contenedorPropio: contenedor, homeDirectory: hogar
        ))
    }
}
