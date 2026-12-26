//
//  EstudioEstilosTests.swift — pruebas de los estilos (por modalidad,
//  negativos preestablecidos, relaciones de aspecto, bloqueo/aleatorización de
//  semilla, historial de 50 prompts, exportar/importar, persistencia y vía real)
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import SwiftUI
import Testing

/// Repositorio de estilos que siempre falla al guardar.
private struct RepositorioEstilosQueNoGuarda: RepositorioEstilosEstudioProtocolo {
    let cargado: DocumentoEstilosEstudio?

    func cargar() throws -> DocumentoEstilosEstudio? { cargado }
    func guardar(_ documento: DocumentoEstilosEstudio) throws {
        throw ErrorEstiloEstudio.escrituraFallida("sin sitio para guardar")
    }
    func exportar(_ documento: DocumentoEstilosEstudio, a url: URL) throws {
        throw ErrorEstiloEstudio.archivoInvalido
    }
    func importar(desde url: URL) throws -> DocumentoEstilosEstudio {
        throw ErrorEstiloEstudio.archivoInvalido
    }
}

@Suite("Estilos, negativos, aspecto, semilla e historial del Estudio", .estadoDePruebaPropio)
struct EstudioEstilosTests {

    private func carpetaTemporal() throws -> URL {
        let temporal = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"], "falta BRIDA_TMP aislado")
        let url = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("pruebas-gestor/r618-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func recursosReales() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
    }

    private func guardarScriptCLI(en directorio: URL, archivoCaptura: URL) throws -> URL {
        let script = directorio.appendingPathComponent("modelos-control-r618.py")
        let recursosDatos = try Fixture.datos("generar_recursos_real")
        let archivoRecursos = directorio.appendingPathComponent("recursos.json")
        try recursosDatos.write(to: archivoRecursos)

        let codigo = """
        #!/usr/bin/env python3
        import json, sys, pathlib

        args = sys.argv[1:]
        if args == ["generar-recursos", "--json"]:
            print(pathlib.Path(\(String(reflecting: archivoRecursos.path))).read_text("utf-8"))
            sys.exit(0)
        if len(args) >= 2 and args[0] == "generar" and args[1] == "componentes":
            _ = sys.stdin.read()
            print(json.dumps({
                "version_contrato": 1,
                "estado": "completo",
                "clase": "sdxl",
                "plantillas": ["sdxl-txt2img@v1"],
                "error": None
            }))
            sys.exit(0)
        if args == ["generar", "--json-stdin"]:
            crudo = sys.stdin.read()
            datos = json.loads(crudo)
            if datos.get("version_contrato") != 1:
                print(json.dumps({"version_contrato": 1, "estado": "error", "error": {"codigo": "entrada", "mensaje": "falta version_contrato 1"}}))
                sys.exit(1)
            salida_captura = pathlib.Path(\(String(reflecting: archivoCaptura.path)))
            previo = json.loads(salida_captura.read_text("utf-8")) if salida_captura.exists() else []
            previo.append(datos)
            salida_captura.write_text(json.dumps(previo, ensure_ascii=False), "utf-8")
            print(json.dumps({
                "version_contrato": 1,
                "job_id": f"r618-job-{len(previo)}",
                "estado": "aceptado",
                "cancelable": True,
                "posicion": 1,
                "error": None
            }))
            sys.exit(0)
        if len(args) == 3 and args[0] == "trabajo" and args[1] == "estado":
            print(json.dumps({
                "version_contrato": 1,
                "job_id": args[2],
                "tipo": "generar",
                "estado": "completado",
                "salidas": [],
                "cancelable": False,
                "error": None
            }))
            sys.exit(0)
        print(json.dumps({"version_contrato": 1, "estado": "error", "error": {"codigo": "orden", "mensaje": "orden inesperada"}}))
        sys.exit(2)
        """
        try Data(codigo.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    // MARK: - 1. CRUD de estilos por modalidad y persistencia entre reinicios

    @Test("Crear, aplicar, editar y borrar estilos por modalidad con persistencia entre reinicios")
    @MainActor
    func crudEstilosYPersistencia() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioEstilosEstudio(directorio: dir)
        let almacen = AlmacenEstilosEstudio(repositorio: repo)

        // Crear estilo de imagen y uno con mismo nombre en otra modalidad (permitido).
        let nuevoImagen = EstiloEstudio(
            nombre: "Editorial analógico",
            modalidad: .imagen,
            modificadorPrompt: "película Kodak Portra 400, grano sutil",
            negativo: "borroso, marca de agua",
            relacionAspecto: .tresADos,
            modoSemilla: .fija,
            semilla: 77_777
        )
        let creado = try almacen.crearEstilo(nuevoImagen).get()
        #expect(almacen.estilos(para: .imagen).contains { $0.id == creado.id })

        // Nombre duplicado en la misma modalidad se rechaza.
        let duplicado = almacen.crearEstilo(EstiloEstudio(
            nombre: "editorial analogico",
            modalidad: .imagen,
            modificadorPrompt: "otro"
        ))
        #expect(duplicado == .failure(.nombreDuplicado))

        // Mismo nombre en Vídeo sí se permite.
        let creadoVideo = try almacen.crearEstilo(EstiloEstudio(
            nombre: "Editorial analógico",
            modalidad: .video,
            modificadorPrompt: "cámara en mano 24 fps",
            relacionAspecto: .dieciseisANueve
        )).get()
        #expect(almacen.estilos(para: .video).contains { $0.id == creadoVideo.id })

        // Editar el estilo de imagen.
        var editado = creado
        editado.nombre = "Editorial 50 mm"
        editado.modificadorPrompt = "óptica 50 mm f/1.8, {prompt}, grano fino"
        editado.relacionAspecto = .cuatroACinco
        let actualizado = try almacen.actualizarEstilo(editado, alAbrir: creado).get()
        #expect(actualizado.nombre == "Editorial 50 mm")
        #expect(actualizado.aplicarAlPrompt("retrato en estudio") == "óptica 50 mm f/1.8, retrato en estudio, grano fino")

        // Seleccionar estilo activo y borrar uno predeterminado para comprobar que no reaparece al reiniciar.
        almacen.seleccionarEstilo(id: actualizado.id, para: .imagen)
        let predeterminadoABorrar = try #require(almacen.estilos(para: .imagen).first { $0.id != actualizado.id })
        #expect(almacen.borrarEstilo(id: predeterminadoABorrar.id))
        #expect(!almacen.estilos(para: .imagen).contains { $0.id == predeterminadoABorrar.id })

        // Simular reinicio de la app abriendo un almacén nuevo sobre la misma carpeta.
        let trasReinicio = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        #expect(trasReinicio.estilo(id: actualizado.id)?.nombre == "Editorial 50 mm")
        #expect(trasReinicio.estiloActivo(para: .imagen)?.id == actualizado.id)
        #expect(!trasReinicio.estilos.contains { $0.id == predeterminadoABorrar.id })

        // Borrar el estilo activo deselecciona y persiste.
        #expect(trasReinicio.borrarEstilo(id: actualizado.id))
        #expect(trasReinicio.estiloActivo(para: .imagen) == nil)
        let trasSegundoReinicio = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        #expect(trasSegundoReinicio.estilo(id: actualizado.id) == nil)
        #expect(trasSegundoReinicio.estiloActivo(para: .imagen) == nil)
    }

    @Test("Elegir un estilo tras un error previo no deja el error pegado ni falla en falso")
    @MainActor
    func elegirEstiloTrasErrorBorraElErrorAnterior() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir), anunciar: { _ in })
        let estilo = try #require(almacen.estilos.first(where: { $0.modalidad == .imagen }))
        let duplicado = EstiloEstudio(nombre: estilo.nombre, modalidad: estilo.modalidad, modificadorPrompt: "otra cosa")
        _ = almacen.crearEstilo(duplicado)
        #expect(almacen.ultimoError != nil)

        almacen.seleccionarEstilo(id: estilo.id, para: estilo.modalidad)
        #expect(almacen.estiloActivo(para: estilo.modalidad)?.id == estilo.id)
        #expect(almacen.ultimoError == nil)
    }

    @Test("Si falla el guardado al elegir un estilo, no queda elegido en memoria")
    @MainActor
    func elegirEstiloNoQuedaActivoSiFallaElGuardado() {
        let estilo = EstiloEstudio(nombre: "Retrato", modalidad: .imagen, modificadorPrompt: "retrato")
        let documento = DocumentoEstilosEstudio(estilos: [estilo], historial: [])
        let almacen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosQueNoGuarda(cargado: documento), anunciar: { _ in })
        almacen.seleccionarEstilo(id: estilo.id, para: .imagen)
        #expect(almacen.ultimoError != nil)
        #expect(almacen.estiloActivo(para: .imagen) == nil)
    }

    // MARK: - 2. Negativos preestablecidos y relaciones de aspecto

    @Test("Negativos preestablecidos se combinan sin duplicados y se alternan con limpieza")
    func negativosPreestablecidos() {
        let calidad = NegativoPreestablecidoEstudio.catalogo[0]
        let sinTexto = NegativoPreestablecidoEstudio.catalogo[1]

        var neg = ""
        neg = calidad.alternar(en: neg)
        #expect(calidad.estaAplicado(en: neg))
        #expect(!sinTexto.estaAplicado(en: neg))

        neg = sinTexto.alternar(en: neg)
        #expect(calidad.estaAplicado(en: neg))
        #expect(sinTexto.estaAplicado(en: neg))

        // Quitar calidad conserva sinTexto.
        neg = calidad.alternar(en: neg)
        #expect(!calidad.estaAplicado(en: neg))
        #expect(sinTexto.estaAplicado(en: neg))

        // Combinar duplicados ignora mayúsculas/tildes repetidas.
        let fusionado = NegativoPreestablecidoEstudio.combinar("Borroso, texto", con: "borroso, marca de agua")
        #expect(fusionado == "Borroso, texto, marca de agua")
    }

    @Test("Todas las relaciones de aspecto respetan límites y múltiplo de la plantilla real")
    func relacionesAspectoValidadasContraPlantillas() throws {
        let recursos = try recursosReales()
        let sdxl = try #require(recursos.plantilla("sdxl-txt2img@v1"))
        let reglaAncho = try #require(sdxl.parametros["ancho"])
        let reglaAlto = try #require(sdxl.parametros["alto"])
        let multiploAncho = reglaAncho.multiplo ?? 8
        let multiploAlto = reglaAlto.multiplo ?? 8

        for aspecto in RelacionAspectoEstudio.allCases {
            let dims = aspecto.dimensiones(para: sdxl, esVideo: false)
            #expect(dims.ancho % multiploAncho == 0, "\(aspecto.etiqueta): ancho \(dims.ancho)")
            #expect(dims.alto % multiploAlto == 0, "\(aspecto.etiqueta): alto \(dims.alto)")
            #expect(Double(dims.ancho) >= (reglaAncho.min ?? 0))
            #expect(Double(dims.ancho) <= (reglaAncho.max ?? 9999))
            #expect(Double(dims.alto) >= (reglaAlto.min ?? 0))
            #expect(Double(dims.alto) <= (reglaAlto.max ?? 9999))
            #expect(RelacionAspectoEstudio.detectar(ancho: dims.ancho, alto: dims.alto) == aspecto)
        }

        // Vídeo: múltiplos de 32 en 256...1344.
        for aspecto in RelacionAspectoEstudio.allCases {
            let dims = aspecto.dimensiones(para: nil, esVideo: true)
            #expect(dims.ancho % 32 == 0 && dims.alto % 32 == 0)
            #expect((256...1344).contains(dims.ancho) && (256...1344).contains(dims.alto))
        }
    }

    // MARK: - 3. Vía real: BackendProcessRunner → CLI real

    @Test("Vía real: estilo, negativo, aspecto y semilla bloqueada/aleatoria llegan a generar --json-stdin")
    @MainActor
    func viaRealAplicacionEnOrdenDeGeneracion() async throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let captura = dir.appendingPathComponent("ordenes-capturadas.json")
        let cli = try guardarScriptCLI(en: dir, archivoCaptura: captura)
        let runner = BackendProcessRunner(configuracion: .init(
            binario: cli,
            limiteTiempo: .seconds(15),
            reenviaAislamientoPrueba: true
        ))
        let cliente = BackendCliente(ejecutor: runner)
        let almacenEstilos = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir.appendingPathComponent("estilos")))
        let almacen = AlmacenEstudio(cliente: cliente, raizGaleria: dir, estilos: almacenEstilos)

        await almacen.cargar()
        let comfy = try #require(almacen.modelos.first { $0.motor == "comfyui" })
        almacen.elegirModelo(comfy.id)
        almacen.tareaComponentes?.cancel()
        almacen.resolviendoComponentes = false
        almacen.respuestaComponentes = try JSONDecoder().decode(
            RespuestaComponentes.self,
            from: Data(#"{"version_contrato":1,"estado":"completo","clase":"sdxl","plantillas":["sdxl-txt2img@v1"],"error":null}"#.utf8)
        )

        // 1. Crear y aplicar un estilo con modificador, negativo, aspecto 16:9 y semilla fija.
        let estilo = try almacenEstilos.crearEstilo(EstiloEstudio(
            nombre: "Faro anamórfico",
            modalidad: .imagen,
            modificadorPrompt: "lente anamórfica 35 mm, cielo dramático",
            negativo: "texto, marca de agua",
            relacionAspecto: .dieciseisANueve,
            modoSemilla: .fija,
            semilla: 314_159
        )).get()

        almacen.prompt = "Faro atlántico al atardecer"
        almacen.aplicarEstilo(estilo.id, para: .imagen)
        almacen.alternarNegativoPreestablecido(NegativoPreestablecidoEstudio.catalogo[0], en: .imagen)

        let dimsEsperadas = RelacionAspectoEstudio.dieciseisANueve.dimensiones(para: almacen.plantilla)
        #expect(almacen.parametros.ancho == dimsEsperadas.ancho)
        #expect(almacen.parametros.alto == dimsEsperadas.alto)
        #expect(almacen.semillaFija == true && almacen.semilla == 314_159)

        // Enviar primera orden real a través de BackendProcessRunner → script CLI.
        await almacen.generar()
        almacen.detenerObservador()
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.trabajo?.jobId == "r618-job-1")

        // 2. Desbloquear semilla (aleatoria), cambiar aspecto a 9:16 y enviar segunda orden real.
        almacen.trabajo = nil
        almacen.bloquearSemilla(false, en: .imagen)
        almacen.aplicarRelacionAspecto(.nueveADieciseis, en: .imagen)
        await almacen.generar()
        almacen.detenerObservador()
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.trabajo?.jobId == "r618-job-2")

        // Verificar lo recibido en stdin por el proceso CLI real.
        let datosCapturados = try Data(contentsOf: captura)
        let ordenes = try #require(try JSONSerialization.jsonObject(with: datosCapturados) as? [[String: Any]])
        #expect(ordenes.count == 2)

        let primera = ordenes[0]
        #expect(primera["version_contrato"] as? Int == 1)
        let promptEnviado = try #require(primera["prompt"] as? String)
        #expect(promptEnviado.contains("Faro atlántico al atardecer"))
        #expect(promptEnviado.contains("lente anamórfica 35 mm, cielo dramático"))
        let negativoEnviado = try #require(primera["negativo"] as? String)
        #expect(negativoEnviado.contains("marca de agua"))
        #expect(negativoEnviado.contains("borroso"))
        let params1 = try #require(primera["parametros"] as? [String: Any])
        #expect(params1["ancho"] as? Int == dimsEsperadas.ancho)
        #expect(params1["alto"] as? Int == dimsEsperadas.alto)
        #expect(params1["seed"] as? Int == 314_159)

        let segunda = ordenes[1]
        #expect(segunda["version_contrato"] as? Int == 1)
        let params2 = try #require(segunda["parametros"] as? [String: Any])
        let dimsVertical = RelacionAspectoEstudio.nueveADieciseis.dimensiones(para: almacen.plantilla)
        #expect(params2["ancho"] as? Int == dimsVertical.ancho)
        #expect(params2["alto"] as? Int == dimsVertical.alto)
        #expect(params2["seed"] == nil, "con semilla aleatoria no se fija seed")

        // El historial registró las 2 generaciones con sus parámetros exactos.
        #expect(almacenEstilos.historial.count == 2)
        let entradaPrimera = try #require(almacenEstilos.historial.last)
        #expect(entradaPrimera.estiloId == estilo.id)
        #expect(entradaPrimera.relacionAspecto == .dieciseisANueve)
        #expect(entradaPrimera.semilla == 314_159)
        #expect(entradaPrimera.semillaBloqueada == true)

        // Aleatorizar semilla cambia el valor y lo fija.
        let semillaPrevia = almacen.semilla
        almacen.aleatorizarSemilla(en: .imagen)
        #expect(almacen.semillaFija == true)
        #expect(almacen.semilla != semillaPrevia)

        // Recuperar la primera entrada del historial restaura todo: estilo, negativo, aspecto y semilla.
        almacen.prompt = "otro"
        almacen.negativo = ""
        almacen.aplicarEstilo(nil, para: .imagen)
        almacen.bloquearSemilla(false, en: .imagen)
        almacen.recuperarDelHistorial(entradaPrimera)

        #expect(almacen.prompt == "Faro atlántico al atardecer")
        #expect(almacen.estilos.estiloActivo(para: .imagen)?.id == estilo.id)
        #expect(almacen.negativo.contains("borroso"))
        #expect(almacen.negativo.contains("marca de agua"))
        #expect(almacen.relacionAspectoActual(para: .imagen) == .dieciseisANueve)
        #expect(almacen.parametros.ancho == dimsEsperadas.ancho)
        #expect(almacen.parametros.alto == dimsEsperadas.alto)
        #expect(almacen.semilla == 314_159 && almacen.semillaFija == true)
    }

    @Test("Modelo sin negativo (MFLUX): preestablecido no inyecta negativo y avisa")
    @MainActor
    func modeloSinNegativoAvisaYNoEnviaNegativo() async throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recursos = try Fixture.datos("generar_recursos_real")
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            if orden == .generarRecursos { return RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursos) }
            throw DobleAlmacenError.sinRespuesta(orden)
        })
        let almacen = AlmacenEstudio(
            cliente: cliente,
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        )
        await almacen.cargar()
        let mflux = try #require(almacen.modelos.first { $0.motor == "mflux" })
        almacen.elegirModelo(mflux.id)
        almacen.alternarNegativoPreestablecido(NegativoPreestablecidoEstudio.catalogo[0], en: .imagen)
        #expect(almacen.negativo.isEmpty)
        #expect(almacen.avisoReceta?.contains("no admite decir lo que no debe aparecer") == true)
    }

    // MARK: - 4. Historial de los últimos 50 prompts

    @Test("El historial conserva exactamente los últimos 50 prompts en orden descendente y persiste")
    @MainActor
    func historialLimiteCincuentaYPersistencia() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        let base = Date(timeIntervalSince1970: 1_796_000_000)

        for i in 1...60 {
            almacen.registrarHistorial(EntradaHistorialEstudio(
                fecha: base.addingTimeInterval(Double(i * 60)),
                modalidad: i % 2 == 0 ? .imagen : .video,
                prompt: "Prompt número \(i)",
                negativo: "borroso",
                relacionAspecto: i % 2 == 0 ? .unoAUno : .dieciseisANueve,
                semilla: 1000 + i,
                semillaBloqueada: true
            ))
        }

        #expect(almacen.historial.count == 50)
        #expect(almacen.historial.first?.prompt == "Prompt número 60")
        #expect(almacen.historial.last?.prompt == "Prompt número 11")

        // Persiste entre reinicios.
        let reiniciado = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        #expect(reiniciado.historial.count == 50)
        #expect(reiniciado.historial.first?.prompt == "Prompt número 60")
        #expect(reiniciado.historial.last?.prompt == "Prompt número 11")
    }

    // MARK: - 5. Exportar e importar (ida y vuelta + validación de errores)

    @Test("Exportar e importar en JSON conserva estilos e historial y rechaza archivos corruptos")
    @MainActor
    func exportarEImportarIdaYVuelta() throws {
        let dirOrigen = try carpetaTemporal()
        let dirDestino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: dirOrigen)
            try? FileManager.default.removeItem(at: dirDestino)
        }

        let origen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dirOrigen))
        let personalizado = try origen.crearEstilo(EstiloEstudio(
            nombre: "Acuarela costera",
            modalidad: .imagen,
            modificadorPrompt: "acuarela sobre papel prensado en frío",
            negativo: "texto, borroso",
            relacionAspecto: .cuatroATres,
            modoSemilla: .fija,
            semilla: 90_909
        )).get()
        origen.registrarHistorial(EntradaHistorialEstudio(
            modalidad: .imagen,
            prompt: "Barco de pesca en puerto tranquilo",
            negativo: "texto, borroso",
            estiloId: personalizado.id,
            estiloNombre: personalizado.nombre,
            relacionAspecto: .cuatroATres,
            ancho: 1152,
            alto: 896,
            semilla: 90_909,
            semillaBloqueada: true
        ))

        let paquete = dirOrigen.appendingPathComponent("exportacion-r618.json")
        try origen.exportar(a: paquete)

        // Importar en almacén destino limpio (modo fusionar y modo reemplazar).
        let destino = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dirDestino))
        let resumen = try destino.importar(desde: paquete, modo: .fusionar)
        #expect(resumen.estilosImportados == origen.estilos.count)
        #expect(resumen.entradasHistorialImportadas == 1)
        #expect(destino.estilo(id: personalizado.id)?.nombre == "Acuarela costera")
        #expect(destino.historial.first?.prompt == "Barco de pesca en puerto tranquilo")
        #expect(destino.historial.first?.semilla == 90_909)

        // Un archivo corrupto no altera lo ya guardado.
        let corrupto = dirDestino.appendingPathComponent("corrupto.json")
        try Data("{no-valido".utf8).write(to: corrupto)
        #expect(throws: ErrorEstiloEstudio.self) {
            try destino.importar(desde: corrupto, modo: .reemplazar)
        }
        #expect(destino.estilo(id: personalizado.id)?.nombre == "Acuarela costera")
        #expect(destino.historial.count == 1)
    }

    @Test("Fusionar un estilo importado con el mismo id y la clave de otro no invalida la importación")
    @MainActor
    func fusionarEstiloConCambioDeClaveMantieneEstilosValidos() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir), anunciar: { _ in })
        let alfa = try almacen.crearEstilo(EstiloEstudio(nombre: "Alfa", modalidad: .imagen, modificadorPrompt: "x")).get()
        _ = try almacen.crearEstilo(EstiloEstudio(nombre: "Beta", modalidad: .imagen, modificadorPrompt: "y")).get()

        let importado = DocumentoEstilosEstudio(
            estilos: [EstiloEstudio(id: alfa.id, nombre: "Beta", modalidad: .imagen, modificadorPrompt: "z")],
            historial: [])
        let url = dir.appendingPathComponent("estilos-importado.json")
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        try codificador.encode(importado).write(to: url)

        _ = try almacen.importar(desde: url, modo: .fusionar)
        #expect(Set(almacen.estilos.map(\.id)).count == almacen.estilos.count)
        #expect(Set(almacen.estilos.map(\.claveUnica)).count == almacen.estilos.count)
        #expect(almacen.estilo(id: alfa.id)?.nombre == "Beta")
        #expect(!almacen.estilos.contains { $0.nombre == "Alfa" })
    }

    @Test("Un enlace simbólico colgante en los estilos se rechaza como archivo inválido")
    func symlinkColganteEnEstilosSeRechaza() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("estilos-historial.json"),
            withDestinationURL: dir.appendingPathComponent("no-existe.json"))
        let repo = RepositorioEstilosEstudio(directorio: dir)
        #expect(throws: ErrorEstiloEstudio.archivoInvalido) { try repo.cargar() }
    }

    // MARK: - 6. Cerrar hojas usa cerrarBrida y nunca termina la app

    @Test("Vía real contra generar.validar del repo con un modelo sintético aislado")
    @MainActor
    func viaRealContraValidadorRealDelBackend() async throws {
        let (paqueteRuta, binariosRuta) = try #require(
            EntornoRealServidorMotor.paqueteDelGestor(), "falta el backend del repo o de la fusión")
        let paquete = URL(fileURLWithPath: paqueteRuta, isDirectory: true)
        let cli = URL(fileURLWithPath: binariosRuta, isDirectory: true)
            .appendingPathComponent("modelos-control")
        try #require(FileManager.default.isExecutableFile(atPath: cli.path),
                     "falta backend/bin/modelos-control ejecutable")
        try #require(FileManager.default.fileExists(atPath: paquete.appendingPathComponent("generar.py").path),
                     "falta backend/gestor_modelos/generar.py")

        let dir = try carpetaTemporal()
        defer {
            let gestor = FileManager.default
            if gestor.fileExists(atPath: dir.path) {
                do {
                    try gestor.removeItem(at: dir)
                } catch {
                    if gestor.fileExists(atPath: dir.path) {
                        Issue.record("No se pudo retirar el fixture temporal: \(error)")
                    }
                }
            }
        }

        // El HOME de la prueba recibe una copia del paquete del repo; nunca enlaza la instalación.
        let homeAislado = dir.appendingPathComponent("home-aislado", isDirectory: true)
        let temporal = dir.appendingPathComponent("tmp", isDirectory: true)
        let libAislada = homeAislado.appendingPathComponent(".local/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: libAislada, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: paquete, to: libAislada.appendingPathComponent("gestor_modelos"))
        let bridaTmp = dir.appendingPathComponent("brida-tmp", isDirectory: true)
        let raizPruebas = bridaTmp.appendingPathComponent("pruebas-gestor", isDirectory: true)
        let gestorDir = raizPruebas.appendingPathComponent("r618-real", isDirectory: true)
        try FileManager.default.createDirectory(at: gestorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: gestorDir.appendingPathComponent("AI", isDirectory: true), withIntermediateDirectories: true)
        let entornoAislado = [
            "HOME": homeAislado.path,
            "TMPDIR": temporal.path,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "BRIDA_TMP": bridaTmp.path,
            "GESTOR_PRUEBA": gestorDir.path,
            "GESTOR_LIB": libAislada.path,
        ].merging(ProcessInfo.processInfo.environment.filter { $0.key == "BRIDA_PYTHON_DESARROLLO" }) { $1 }

        // CLI del repo con un peso vacío y un sidecar sintético: ejercita el inventario real sin leer
        // cachés/modelos del usuario ni descargar pesos. La misma marca se vuelve a crear por PID.
        let scriptValidador = dir.appendingPathComponent("modelos-control-r618.py")
        let lanzador = dir.appendingPathComponent("modelos-control-r618")
        let python = paquete.deletingLastPathComponent().appendingPathComponent("python-control")
        try Data("#!/bin/sh\nexec '\(python.path)' '\(scriptValidador.path)' \"$@\"\n".utf8).write(to: lanzador)
        let codigoValidador = """
        import json, os, pathlib, sys

        raiz_imagen = pathlib.Path(os.environ["BRIDA_TMP"]) / "pruebas-gestor" / "aislados" / str(os.getpid()) / "imagen"
        raiz_modelos = raiz_imagen / "diffusion_models"
        raiz_modelos.mkdir(parents=True, exist_ok=True)
        codificadores = raiz_imagen / "text_encoders"
        codificadores.mkdir(parents=True, exist_ok=True)
        vaes = raiz_imagen / "vae"
        vaes.mkdir(parents=True, exist_ok=True)
        _cabecera_st = json.dumps({"peso": {"dtype": "U8", "shape": [1], "data_offsets": [0, 1]}}, separators=(",", ":")).encode("utf-8")
        st_minimo = len(_cabecera_st).to_bytes(8, "little") + _cabecera_st + b"\\x00"
        modelo = raiz_modelos / "qwen-image21-sintetico.safetensors"
        modelo.write_bytes(st_minimo)
        codificador = codificadores / "qwen3vl_8b_int8_convrot.safetensors"
        codificador.write_bytes(st_minimo)
        vae = vaes / "qwen_image_2.1_vae_bf16.safetensors"
        vae.write_bytes(st_minimo)
        modelo.with_suffix(modelo.suffix + ".civitai.json").write_text(
            json.dumps({"sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "baseModel": "Qwen 2.1"}),
            encoding="utf-8"
        )

        args = sys.argv[1:]
        os.environ["GESTOR_PRUEBA_RAIZ"] = str(pathlib.Path(os.environ["GESTOR_PRUEBA"]) / "AI")
        if args == ["generar-recursos", "--json"]:
            os.execv(\(String(reflecting: cli.path)), [\(String(reflecting: cli.path)), *args])
        if len(args) >= 2 and args[0] == "generar" and args[1] == "componentes":
            solicitud = json.loads(sys.stdin.read() or "{}")
            if not all(ruta.is_file() and ruta.stat().st_size == len(st_minimo) for ruta in (modelo, codificador, vae)):
                print(json.dumps({"version_contrato": 1, "estado": "error", "plantillas": [], "error": {"codigo": "recurso", "mensaje": "falta el recurso sintético aislado"}}))
                sys.exit(1)
            print(json.dumps({"version_contrato": 1, "estado": "completo", "modelo": solicitud.get("modelo"), "clase": "qwen_image21", "plantillas": ["qwen-image21-txt2img@v1"], "error": None}))
            sys.exit(0)
        if args == ["generar", "--json-stdin"]:
            sys.path.insert(0, os.environ["GESTOR_LIB"])
            from gestor_modelos import generar
            datos = json.loads(sys.stdin.read())
            try:
                receta, plantilla, _ = generar.validar(datos)
            except Exception as exc:
                print(json.dumps({"version_contrato": 1, "estado": "error", "error": {"codigo": getattr(exc, "codigo", "entrada"), "mensaje": str(exc)}}))
                sys.exit(1)
            pathlib.Path(\(String(reflecting: dir.appendingPathComponent("receta-validada.json").path))).write_text(
                json.dumps(receta, ensure_ascii=False), "utf-8"
            )
            print(json.dumps({"version_contrato": 1, "job_id": "validado-real-1", "estado": "aceptado", "cancelable": True, "posicion": 1, "error": None}))
            sys.exit(0)
        sys.exit(2)
        """
        try Data(codigoValidador.utf8).write(to: scriptValidador)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lanzador.path)

        let runnerReal = BackendProcessRunner(configuracion: .init(
            binario: lanzador,
            entornoBase: entornoAislado,
            limiteTiempo: .seconds(20),
            reenviaAislamientoPrueba: true
        ))
        let respuestaRecursosCruda = try await runnerReal.ejecutar(.generarRecursos, jsonStdin: nil)
        let recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: respuestaRecursosCruda.datos)
        let modeloConNegativo = try #require(
            PlanEstudio.modelos(recursos, modo: .txt2img).first(where: { recurso in
                PlanEstudio.plantilla(para: recurso, en: recursos, modo: .txt2img)?.admiteNegativo == true
            }),
            "El inventario aislado no contiene el recurso sintético con plantilla que admite negativo"
        )
        let plantillaModelo = try #require(
            PlanEstudio.plantilla(para: modeloConNegativo, en: recursos, modo: .txt2img),
            "No se resolvió la plantilla txt2img del modelo seleccionado"
        )
        #expect(plantillaModelo.referencia == "qwen-image21-txt2img@v1")

        // 2. El runner recorre el CLI del repo para recursos y la ruta real generar.validar,
        //    sin iniciar motores, leer pesos ni escribir en los datos del usuario.
        let recetaValidada = dir.appendingPathComponent("receta-validada.json")
        let runner = runnerReal
        let estilos = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir.appendingPathComponent("estilos")))
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: runner), raizGaleria: dir, estilos: estilos)
        await almacen.cargar()
        #expect(almacen.carga == .listo, "carga fallida: \(almacen.carga)")
        almacen.elegirModelo(modeloConNegativo.id)
        almacen.tareaComponentes?.cancel()
        almacen.resolviendoComponentes = false
        almacen.respuestaComponentes = try JSONDecoder().decode(
            RespuestaComponentes.self,
            from: Data(#"{"version_contrato":1,"estado":"completo","clase":"qwen_image21","plantillas":["\#(plantillaModelo.referencia)"],"error":null}"#.utf8)
        )

        let estilo = try estilos.crearEstilo(EstiloEstudio(
            nombre: "Editorial real",
            modalidad: .imagen,
            modificadorPrompt: "luz natural de tarde, película 35 mm",
            negativo: "marca de agua, texto",
            relacionAspecto: .dieciseisANueve,
            modoSemilla: .fija,
            semilla: 808_080
        )).get()

        almacen.prompt = "Biblioteca de madera con ventanas altas"
        almacen.aplicarEstilo(estilo.id, para: .imagen)
        almacen.alternarNegativoPreestablecido(NegativoPreestablecidoEstudio.catalogo[0], en: .imagen)
        let dims = RelacionAspectoEstudio.dieciseisANueve.dimensiones(para: almacen.plantilla)
        #expect(almacen.motivoBloqueo == nil, "bloqueo inesperado: \(almacen.motivoBloqueo ?? "")")

        await almacen.generar()
        almacen.detenerObservador()

        #expect(almacen.errorEnvio == nil, "generar.validar rechazó la orden: \(almacen.errorEnvio ?? "")")
        #expect(almacen.trabajo?.jobId == "validado-real-1")

        let recetaObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: recetaValidada)) as? [String: Any])
        #expect((recetaObj["prompt"] as? String)?.contains("Biblioteca de madera con ventanas altas") == true)
        #expect((recetaObj["prompt"] as? String)?.contains("luz natural de tarde, película 35 mm") == true)
        #expect((recetaObj["negativo"] as? String)?.contains("borroso") == true)
        #expect((recetaObj["negativo"] as? String)?.contains("marca de agua") == true)
        let parametrosReceta = try #require(recetaObj["parametros"] as? [String: Any])
        #expect(parametrosReceta["ancho"] as? Int == dims.ancho)
        #expect(parametrosReceta["alto"] as? Int == dims.alto)
        #expect(parametrosReceta["seed"] as? Int == 808_080)
    }

    @Test("Estilos, aspecto y semilla en Vídeo y Música se aplican y se recuperan desde el historial")
    @MainActor
    func estilosYHistorialEnVideoYMusica() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let estilos = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        let almacen = AlmacenEstudio(raizGaleria: dir, estilos: estilos)

        // Vídeo: relación de aspecto 9:16 y semilla bloqueada.
        almacen.aplicarRelacionAspecto(.nueveADieciseis, en: .video)
        #expect(almacen.parametrosVideo.ancho < almacen.parametrosVideo.alto)
        #expect(almacen.parametrosVideo.ancho % 32 == 0 && almacen.parametrosVideo.alto % 32 == 0)

        let estiloVideo = try estilos.crearEstilo(EstiloEstudio(
            nombre: "Documental 24p",
            modalidad: .video,
            modificadorPrompt: "plano en mano 24 fps, luz natural",
            relacionAspecto: .dieciseisANueve,
            modoSemilla: .fija,
            semilla: 55_555
        )).get()
        almacen.prompt = "Barco cruzando la ría"
        almacen.aplicarEstilo(estiloVideo.id, para: .video)
        #expect(almacen.promptEfectivo(para: .video).contains("plano en mano 24 fps"))
        #expect(almacen.parametrosVideo.ancho > almacen.parametrosVideo.alto)
        #expect(almacen.semilla == 55_555 && almacen.semillaFija == true)

        // Música: estilo y bloqueo/aleatorización de semilla musical independiente.
        let estiloMusica = try estilos.crearEstilo(EstiloEstudio(
            nombre: "Cámara minimalista",
            modalidad: .musica,
            modificadorPrompt: "piano con sordina y cuarteto de cuerda",
            modoSemilla: .fija,
            semilla: 12_345
        )).get()
        almacen.prompt = "Tema lento de otoño"
        almacen.aplicarEstilo(estiloMusica.id, para: .musica)
        #expect(almacen.promptEfectivo(para: .musica).contains("piano con sordina"))
        #expect(almacen.semillaMusica == 12_345 && almacen.semillaMusicaFija == true)

        almacen.registrarHistorialGeneracion(modalidad: .musica, semillaEnviada: 12_345)
        let entradaMusica = try #require(estilos.historial.first { $0.modalidad == .musica })
        almacen.prompt = "otro"
        almacen.bloquearSemilla(false, en: .musica)
        almacen.recuperarDelHistorial(entradaMusica)
        #expect(almacen.modalidad == .musica)
        #expect(almacen.prompt == "Tema lento de otoño")
        #expect(almacen.semillaMusica == 12_345 && almacen.semillaMusicaFija == true)
        #expect(estilos.estiloActivo(para: .musica)?.id == estiloMusica.id)
    }

    @Test("Las hojas de estilos e historial usan cerrarBrida y no dismiss ni terminate")
    @MainActor
    func hojasUsanCerrarBridaYNoTerminanApp() throws {
        // Comprobación en tiempo de ejecución: cerrar una capa retira solo esa capa sin terminar la app.
        let presentador = SuperposicionesBrida()
        let idHoja = UUID()
        var cerroHoja = false
        let capa = SuperposicionesBrida.Capa(
            id: idHoja,
            tipo: .hoja,
            titulo: "Estilos del Estudio",
            contenido: AnyView(EmptyView()),
            cerrar: {
                cerroHoja = true
                presentador.quitar(idHoja)
            }
        )
        presentador.mostrar(capa, en: nil)
        #expect(presentador.capas.count == 1)
        let accionCerrar = CerrarBrida(capa: idHoja)
        accionCerrar()
        #expect(cerroHoja == true)
        #expect(presentador.capas.isEmpty)

        // Comprobación estática sobre el código fuente de las vistas.
        let archivoVista = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Estudio/VistaEstilosEstudio.swift")
        let fuente = try String(contentsOf: archivoVista, encoding: .utf8)
        #expect(fuente.contains(#"\.cerrarBrida"#))
        #expect(!fuente.contains(#"\.dismiss"#))
        #expect(!fuente.contains("NSApp.terminate"))
        #expect(!fuente.contains("exit("))
    }

    // MARK: - 7. Seguridad, resiliencia y consistencia

    @Test("Importar JSON usa su propio icono IconoBrida.importarDatos distinto de descargar, exportar y cualquier otro")
    func iconoImportarDatosEsPropioYUnico() {
        #expect(IconoBrida.importarDatos.archivo == "brida-importar")
        #expect(IconoBrida.importarDatos.archivo != IconoBrida.planificarDescarga.archivo)
        #expect(IconoBrida.importarDatos.archivo != IconoBrida.exportarVideo.archivo)
        let compartidos = IconoBrida.allCases.filter {
            $0 != .importarDatos && $0.archivo == IconoBrida.importarDatos.archivo
        }
        #expect(compartidos.isEmpty)
    }

    @Test("Importar JSON malicioso (tipos, claves, rutas, control, longitudes, versión, duplicados, symlink) se rechaza sin tocar lo guardado")
    @MainActor
    func importacionRechazaJSONMaliciosoSinAlterarLoGuardado() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioEstilosEstudio(directorio: dir.appendingPathComponent("almacen"))
        let almacen = AlmacenEstilosEstudio(repositorio: repo)
        let propio = try almacen.crearEstilo(EstiloEstudio(
            nombre: "Mi estilo intacto",
            modalidad: .imagen,
            modificadorPrompt: "óleo sobre tabla",
            negativo: "borroso",
            relacionAspecto: .tresADos,
            modoSemilla: .fija,
            semilla: 12_345
        )).get()
        almacen.seleccionarEstilo(id: propio.id, para: .imagen)
        almacen.registrarHistorial(EntradaHistorialEstudio(
            modalidad: .imagen,
            prompt: "Prompt previo que no debe perderse",
            negativo: "borroso",
            estiloId: propio.id,
            estiloNombre: propio.nombre,
            relacionAspecto: .tresADos,
            semilla: 12_345,
            semillaBloqueada: true
        ))

        let estilosEsperados = almacen.estilos
        let historialEsperado = almacen.historial
        let activosEsperados = almacen.estiloActivoPorModalidad
        let bytesOriginales = try Data(contentsOf: repo.archivo)

        let idValido = UUID().uuidString
        let casosMaliciosos: [(String, String)] = [
            ("tipo-erroneo-estilos", #"{"version_contrato":1,"estilos":"no-lista","historial":[]}"#),
            ("tipo-erroneo-semilla", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Mal","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"fija","semilla":"42"}],"historial":[]}"#),
            ("clave-inesperada-raiz", #"{"version_contrato":1,"estilos":[],"historial":[],"__proto__":{"admin":true}}"#),
            ("clave-inesperada-estilo", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Mal","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar","cmd":"rm -rf /"}],"historial":[]}"#),
            ("clave-inesperada-historial", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"hola","negativo":"","semilla_bloqueada":false,"exec":true}]}"#),
            ("ruta-traversal-modelo-id", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"hola","negativo":"","semilla_bloqueada":false,"modelo_id":"../../etc/passwd"}]}"#),
            ("ruta-absoluta-modelo-id", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"hola","negativo":"","semilla_bloqueada":false,"modelo_id":"/etc/passwd"}]}"#),
            ("control-en-nombre", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Mal\u0007Nombre","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar"}],"historial":[]}"#),
            ("control-en-prompt", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"hola\u0000mundo","negativo":"","semilla_bloqueada":false}]}"#),
            ("nombre-enorme", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"\#(String(repeating: "A", count: 80))","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar"}],"historial":[]}"#),
            ("modificador-enorme", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Largo","modalidad":"imagen","modificador_prompt":"\#(String(repeating: "x", count: 2200))","negativo":"","modo_semilla":"conservar"}],"historial":[]}"#),
            ("prompt-historial-enorme", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"\#(String(repeating: "p", count: 4200))","negativo":"","semilla_bloqueada":false}]}"#),
            ("version-contrato-2", #"{"version_contrato":2,"estilos":[],"historial":[]}"#),
            ("version-contrato-0", #"{"version_contrato":0,"estilos":[],"historial":[]}"#),
            ("modalidad-desconocida-activos", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Ok","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar"}],"historial":[],"estilos_activos":{"holograma":"\#(idValido)"}}"#),
            ("activo-inexistente", #"{"version_contrato":1,"estilos":[],"historial":[],"estilos_activos":{"imagen":"\#(idValido)"}}"#),
            ("ids-estilos-duplicados", #"{"version_contrato":1,"estilos":[{"id":"\#(idValido)","nombre":"Uno","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar"},{"id":"\#(idValido)","nombre":"Dos","modalidad":"imagen","modificador_prompt":"","negativo":"","modo_semilla":"conservar"}],"historial":[]}"#),
            ("ids-historial-duplicados", #"{"version_contrato":1,"estilos":[],"historial":[{"id":"\#(idValido)","fecha":"2026-12-01T10:00:00Z","modalidad":"imagen","prompt":"uno","negativo":"","semilla_bloqueada":false},{"id":"\#(idValido)","fecha":"2026-12-01T10:01:00Z","modalidad":"imagen","prompt":"dos","negativo":"","semilla_bloqueada":false}]}"#)
        ]

        let carpetaMal = dir.appendingPathComponent("maliciosos", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaMal, withIntermediateDirectories: true)

        for (etiqueta, json) in casosMaliciosos {
            let archivo = carpetaMal.appendingPathComponent("\(etiqueta).json")
            try Data(json.utf8).write(to: archivo)
            for modo in ModoImportacionEstilos.allCases {
                almacen.ultimoError = nil
                #expect(throws: ErrorEstiloEstudio.self, "Debió rechazar el caso \(etiqueta) en modo \(modo.rawValue)") {
                    try almacen.importar(desde: archivo, modo: modo)
                }
                #expect(almacen.ultimoError?.isEmpty == false, "Debió dejar un mensaje claro en \(etiqueta)")
                #expect(almacen.estilos == estilosEsperados, "No debió alterar estilos en \(etiqueta)")
                #expect(almacen.historial == historialEsperado, "No debió alterar historial en \(etiqueta)")
                #expect(almacen.estiloActivoPorModalidad == activosEsperados, "No debió alterar activos en \(etiqueta)")
                #expect(try Data(contentsOf: repo.archivo) == bytesOriginales, "No debió tocar el archivo guardado en \(etiqueta)")
            }
        }

        // Enlace simbólico como origen de importación: rechazado sin tocar lo guardado.
        let validoReal = carpetaMal.appendingPathComponent("valido.json")
        try almacen.exportar(a: validoReal)
        let enlace = carpetaMal.appendingPathComponent("enlace.json")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: validoReal)
        almacen.ultimoError = nil
        #expect(throws: ErrorEstiloEstudio.self) {
            try almacen.importar(desde: enlace, modo: .reemplazar)
        }
        #expect(almacen.ultimoError?.isEmpty == false)
        #expect(try Data(contentsOf: repo.archivo) == bytesOriginales)
    }

    @Test("Importar JSON enorme (> 2 MB, > 200 estilos o > 50 entradas) se rechaza sin alterar lo guardado")
    @MainActor
    func importacionRechazaJSONEnormeSinAlterarLoGuardado() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioEstilosEstudio(directorio: dir.appendingPathComponent("almacen"))
        let almacen = AlmacenEstilosEstudio(repositorio: repo)
        let propio = try almacen.crearEstilo(EstiloEstudio(
            nombre: "Estilo preservado",
            modalidad: .imagen,
            modificadorPrompt: "litografía"
        )).get()
        let bytesOriginales = try Data(contentsOf: repo.archivo)

        let carpetaGrandes = dir.appendingPathComponent("grandes", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaGrandes, withIntermediateDirectories: true)

        // 1. Archivo mayor que el tope de 2 MiB.
        let enormeBytes = carpetaGrandes.appendingPathComponent("mas-de-2mib.json")
        let relleno = String(repeating: " ", count: RepositorioEstilosEstudio.limiteBytes + 1024)
        try Data("{\"version_contrato\":1,\"estilos\":[],\"historial\":[]\(relleno)}".utf8).write(to: enormeBytes)
        almacen.ultimoError = nil
        #expect(throws: ErrorEstiloEstudio.self) {
            try almacen.importar(desde: enormeBytes, modo: .reemplazar)
        }
        #expect(almacen.ultimoError?.isEmpty == false)
        #expect(almacen.estilo(id: propio.id) != nil)
        #expect(try Data(contentsOf: repo.archivo) == bytesOriginales)

        // 2. Más de 200 estilos (201 estilos sintácticamente válidos).
        let muchosEstilos = (0...EstiloEstudio.limiteTotal).map { i in
            EstiloEstudio(nombre: "Estilo \(i)", modalidad: .imagen, modificadorPrompt: "luz \(i)")
        }
        let doc201 = DocumentoEstilosEstudio(
            versionContrato: 1,
            exportadoEn: nil,
            estilos: muchosEstilos,
            historial: [],
            estilosActivos: nil
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let archivo201 = carpetaGrandes.appendingPathComponent("201-estilos.json")
        try encoder.encode(doc201).write(to: archivo201)
        almacen.ultimoError = nil
        #expect(throws: ErrorEstiloEstudio.self) {
            try almacen.importar(desde: archivo201, modo: .fusionar)
        }
        #expect(almacen.ultimoError?.isEmpty == false)
        #expect(almacen.estilo(id: propio.id) != nil)
        #expect(try Data(contentsOf: repo.archivo) == bytesOriginales)

        // 3. Más de 50 entradas de historial (51 entradas sintácticamente válidas en JSON crudo).
        let muchasEntradas = (0...EntradaHistorialEstudio.limite).map { i in
            EntradaHistorialEstudio(modalidad: .imagen, prompt: "Prompt número \(i)")
        }
        let datosEntradas = try encoder.encode(muchasEntradas)
        let jsonEntradas = try #require(String(data: datosEntradas, encoding: .utf8))
        let json51 = #"{"version_contrato":1,"estilos":[],"historial":\#(jsonEntradas)}"#
        let archivo51 = carpetaGrandes.appendingPathComponent("51-historial.json")
        try Data(json51.utf8).write(to: archivo51)
        almacen.ultimoError = nil
        #expect(throws: ErrorEstiloEstudio.self) {
            try almacen.importar(desde: archivo51, modo: .reemplazar)
        }
        #expect(almacen.ultimoError?.isEmpty == false)
        #expect(almacen.estilo(id: propio.id) != nil)
        #expect(try Data(contentsOf: repo.archivo) == bytesOriginales)
    }

    @Test("Archivo de estilos ilegible se aparta a copia .danado con fecha, avisa y no se sobrescribe al guardar")
    @MainActor
    func archivoDanadoSeApartaConFechaYNoSeSobrescribe() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioEstilosEstudio(directorio: dir)
        let bytesCorruptos = Data("{esto-no-es-json-valido-usuario-12345".utf8)
        try bytesCorruptos.write(to: repo.archivo)

        // Leerlo no lo toca: se dice y se ve el catálogo de fábrica.
        let almacen = AlmacenEstilosEstudio(repositorio: repo)
        #expect(almacen.ilegible && almacen.ultimoError?.contains("Sigue intacto") == true)
        #expect(try Data(contentsOf: repo.archivo) == bytesCorruptos)
        #expect(almacen.estilos.count == CatalogoEstilosInicialesEstudio.predeterminados.count)
        #expect(almacen.escrituraBloqueadaPorCorrupcion == false)

        // Al crear un nuevo estilo después, se guarda el nuevo archivo limpio y la copia .danado queda intacta.
        let creado = try almacen.crearEstilo(EstiloEstudio(
            nombre: "Recuperado limpio",
            modalidad: .imagen,
            modificadorPrompt: "tinta china"
        )).get()
        #expect(almacen.estilo(id: creado.id)?.nombre == "Recuperado limpio")
        let copia = try #require(almacen.rutaCopiaDanada, "Debió apartar el archivo dañado")
        #expect(copia.lastPathComponent.hasPrefix("estilos-historial.danado-"))
        #expect(copia.lastPathComponent.hasSuffix(".json"))
        #expect(almacen.ultimoError?.contains(copia.lastPathComponent) == true)
        #expect(try Data(contentsOf: copia) == bytesCorruptos)
        let recargado = AlmacenEstilosEstudio(repositorio: repo)
        #expect(recargado.estilo(id: creado.id)?.nombre == "Recuperado limpio")
    }

    @Test("Si el archivo dañado no se puede apartar, el almacén pasa a solo lectura y nunca sobrescribe")
    @MainActor
    func archivoDanadoSinPoderApartarBloqueaEscritura() {
        final class RepositorioBloqueadoMock: RepositorioEstilosEstudioProtocolo, @unchecked Sendable {
            var guardados = 0
            func cargar() throws -> DocumentoEstilosEstudio? { throw ErrorEstiloEstudio.archivoInvalido }
            func guardar(_ documento: DocumentoEstilosEstudio) throws { guardados += 1 }
            func exportar(_ documento: DocumentoEstilosEstudio, a url: URL) throws {}
            func importar(desde url: URL) throws -> DocumentoEstilosEstudio { throw ErrorEstiloEstudio.archivoInvalido }
            func apartarArchivoDanado(fecha: Date) -> URL? { nil }
        }

        let mock = RepositorioBloqueadoMock()
        let almacen = AlmacenEstilosEstudio(repositorio: mock)
        let resultado = almacen.crearEstilo(EstiloEstudio(nombre: "No debe escribir", modalidad: .imagen))
        if case .success = resultado {
            Issue.record("No debió permitir escribir cuando el archivo dañado no se pudo apartar")
        }
        #expect(almacen.escrituraBloqueadaPorCorrupcion == true)
        #expect(almacen.ultimoError?.contains("se bloquea el guardado") == true)
        #expect(mock.guardados == 0)
    }

    @Test("Al llegar la semilla del backend se actualiza la entrada del jobId y modalidad del trabajo, no la pestaña activa")
    @MainActor
    func semillaAlCompletarUsaJobIdYModalidadDelTrabajo() throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let estilos = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        let almacen = AlmacenEstudio(raizGaleria: dir, estilos: estilos)
        almacen.modalidad = .imagen
        almacen.prompt = "Catedral gótica bajo lluvia"
        almacen.semillaFija = false
        almacen.registrarHistorialGeneracion(modalidad: .imagen, semillaEnviada: nil, jobId: "job-img-1")

        almacen.trabajo = TrabajoEstudio(
            jobId: "job-img-1",
            estado: .ejecutando,
            paso: "muestreando",
            hechos: 1,
            total: 4,
            vistaPrevia: nil,
            salidas: [],
            semilla: nil,
            metricas: nil,
            error: nil,
            cancelable: true,
            modalidad: .imagen
        )

        // También existe una entrada en vídeo sin semilla y el usuario cambia de pestaña a Vídeo.
        almacen.prompt = "Olas rompiendo en acantilado"
        almacen.registrarHistorialGeneracion(modalidad: .video, semillaEnviada: nil, jobId: "job-vid-2")
        almacen.modalidad = .video

        let jsonEstado = """
        {
          "version_contrato": 1,
          "job_id": "job-img-1",
          "estado": "completado",
          "paso": "terminado",
          "salidas": [],
          "receta": {
            "tipo": "imagen",
            "modo": "txt2img",
            "parametros": {"seed": 777888}
          }
        }
        """
        let estado = try JSONDecoder().decode(EstadoGenerar.self, from: Data(jsonEstado.utf8))
        almacen.aplicar(estado)

        let entradaImg = try #require(estilos.historial.first { $0.jobId == "job-img-1" })
        let entradaVid = try #require(estilos.historial.first { $0.jobId == "job-vid-2" })
        #expect(entradaImg.semilla == 777_888)
        #expect(entradaVid.semilla == nil)
    }

    @Test("Aleatorizar semilla en Voz y 3D excluye siempre el valor anterior y fija bloqueo")
    @MainActor
    func aleatorizarSemillaEnVozY3DExcluyeAnterior() {
        let voz = AlmacenEstudioVoz()
        voz.semilla = 12_345
        voz.semillaFija = false
        for _ in 0..<25 {
            let previa = voz.semilla
            voz.aleatorizarSemilla()
            #expect(voz.semilla != previa)
            #expect(voz.semillaFija == true)
        }

        let tresD = AlmacenEstudio3D()
        tresD.semilla = 54_321
        tresD.semillaFija = false
        for _ in 0..<25 {
            let previa = tresD.semilla
            tresD.aleatorizarSemilla()
            #expect(tresD.semilla != previa)
            #expect(tresD.semillaFija == true)
        }
    }

    @Test("Aplicar estilo con relación de aspecto en plantilla sin ancho ni alto avisa de la omisión")
    @MainActor
    func aplicarEstiloEnPlantillaSinDimensionesAvisaOmision() async throws {
        let dir = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let datosBase = try Fixture.datos("generar_recursos_real")
        var raiz = try #require(try JSONSerialization.jsonObject(with: datosBase) as? [String: Any])
        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        for idx in plantillas.indices {
            if var params = plantillas[idx]["parametros"] as? [String: Any] {
                params.removeValue(forKey: "ancho")
                params.removeValue(forKey: "alto")
                plantillas[idx]["parametros"] = params
            }
        }
        raiz["plantillas"] = plantillas
        let datosSinDims = try JSONSerialization.data(withJSONObject: raiz)

        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            if orden == .generarRecursos { return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosSinDims) }
            throw DobleAlmacenError.sinRespuesta(orden)
        })
        let estilos = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(directorio: dir))
        let almacen = AlmacenEstudio(cliente: cliente, raizGaleria: dir, estilos: estilos)
        await almacen.cargar()
        let plantillaActiva = try #require(almacen.plantilla, "Debe haber plantilla activa seleccionada")
        #expect(plantillaActiva.parametros["ancho"] == nil && plantillaActiva.parametros["alto"] == nil)

        let anchoAntes = almacen.parametros.ancho
        let altoAntes = almacen.parametros.alto
        let estilo = try estilos.crearEstilo(EstiloEstudio(
            nombre: "Panorámico",
            modalidad: .imagen,
            relacionAspecto: .dieciseisANueve
        )).get()

        almacen.aplicarEstilo(estilo.id, para: .imagen)
        #expect(almacen.parametros.ancho == anchoAntes)
        #expect(almacen.parametros.alto == altoAntes)
        #expect(almacen.avisoReceta?.contains("omitido") == true)
        #expect(almacen.avisoReceta?.contains("no define ancho ni alto") == true)
    }
}
