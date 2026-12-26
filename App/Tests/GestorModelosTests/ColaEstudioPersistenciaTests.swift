//
//  ColaEstudioPersistenciaTests.swift — pruebas de aceptación de la cola que sobrevive al cierre
//
//  Modelo tipado de borradores por modalidad, cola (encolar, reordenar, cancelar, lote 1–8) y su
//  repositorio persistente. Todo en directorios temporales propios; sin `UserDefaults.standard`.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Borradores y cola del Estudio: modelo y persistencia", .estadoDePruebaPropio)
struct ColaEstudioPersistenciaTests {

    // MARK: Utilidades

    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("r404a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func repositorio(_ base: URL, limite: Int = RepositorioColaEstudio.limiteBytesPorDefecto,
                             reemplazar: (@Sendable (URL, URL) throws -> Void)? = nil,
                             preservar: (@Sendable (URL, URL, Bool) throws -> Void)? = nil) -> RepositorioColaEstudio {
        let dir = base.appendingPathComponent("estudio", isDirectory: true)
        let fecha = Date(timeIntervalSince1970: 1_800_000_000)
        return RepositorioColaEstudio(
            directorio: dir, limiteBytes: limite,
            reemplazar: reemplazar ?? RepositorioColaEstudio.reemplazarConRename,
            preservar: preservar ?? RepositorioColaEstudio.preservarEnDisco, ahora: { fecha })
    }

    private func permisos(_ url: URL) throws -> Int {
        let valor = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        return (valor?.intValue ?? 0) & 0o777
    }

    private func imagen(_ prompt: String, semilla: Int? = nil, fija: Bool = false) -> ContenidoBorrador {
        var b = BorradorImagen.nuevo()
        b.prompt = prompt
        b.negativo = "borroso"
        b.nucleo.parametros = ParametrosGeneracion(ancho: 1024, alto: 768, pasos: 30, cfg: 6.5, seed: semilla, lote: 4)
        b.nucleo.semillaFija = fija
        b.nucleo.modelo = ModeloGenerar(id: "sdxl-base", sha256: "ab", revision: "r1")
        b.nucleo.plantilla = PlantillaGenerar(id: "sdxl-txt2img", version: 1)
        return .imagen(b)
    }

    private func video(_ prompt: String, entradas: [EntradaArchivoEstudio] = []) -> ContenidoBorrador {
        var b = BorradorVideo.nuevo()
        b.prompt = prompt
        b.nucleo.entradas = entradas
        b.nucleo.parametros = ParametrosGeneracion(segundos: 5, fps: 24)
        return .video(b)
    }

    private func musica(_ descripcion: String, letra: String = "") -> ContenidoBorrador {
        var b = BorradorMusica.nuevo()
        b.descripcion = descripcion
        b.letra = letra
        b.nucleo.parametros = ParametrosGeneracion(duracion: 30, bpm: 120)
        return .musica(b)
    }

    private func entrada(_ rol: String, _ ruta: String, huella: String? = nil) throws -> EntradaArchivoEstudio {
        try #require(EntradaArchivoEstudio(rol: rol, referencia: .resultado(ruta), huella: huella))
    }

    private func archivosDanados(_ repo: RepositorioColaEstudio) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: repo.directorio, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".danado-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Borradores y colas persistidos

    @Test("Guarda y abre los tres borradores y dos colas con orden distinto")
    func guardaYAbreBorradoresYColas() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let a = repositorio(base.appendingPathComponent("a")), b = repositorio(base.appendingPathComponent("b"))

        var colaA = ColaEstudio()
        try colaA.actualizarBorrador(imagen("un faro"))
        try colaA.actualizarBorrador(video("olas"))
        try colaA.actualizarBorrador(musica("jazz suave", letra: "la la la"))
        try colaA.encolar(imagen("uno"), lote: 1)
        try colaA.encolar(video("dos"), lote: 1)
        try colaA.encolar(musica("tres"), lote: 1)
        var colaB = colaA
        let ultimo = try #require(colaB.elementos.last)
        try colaB.reordenar(ultimo.id, aIndicePendiente: 0)

        try a.guardar(colaA)
        try b.guardar(colaB)
        let leidaA = a.cargar(), leidaB = b.cargar()

        #expect(leidaA.aviso == nil && leidaB.aviso == nil)
        #expect(leidaA.cola.borradorImagen == colaA.borradorImagen)
        #expect(leidaA.cola.borradorVideo == colaA.borradorVideo)
        #expect(leidaA.cola.borradorMusica == colaA.borradorMusica)
        #expect(leidaA.cola.elementos.map(\.id) == colaA.elementos.map(\.id))
        #expect(leidaB.cola.elementos.map(\.id) == colaB.elementos.map(\.id))
        #expect(leidaA.cola.elementos.map(\.id) != leidaB.cola.elementos.map(\.id))
        #expect(leidaA.cola.elementos.map(\.modalidad) == [.imagen, .video, .musica])
        #expect(leidaB.cola.elementos.map(\.modalidad) == [.musica, .imagen, .video])
    }

    @Test("Cambiar el prompt de Vídeo no modifica Imagen ni Música, tampoco al persistir")
    func borradoresIndependientes() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var cola = ColaEstudio()
        try cola.actualizarBorrador(imagen("faro"))
        try cola.actualizarBorrador(musica("jazz"))
        let imagenAntes = cola.borradorImagen, musicaAntes = cola.borradorMusica

        try cola.actualizarBorrador(video("tormenta"))
        #expect(cola.borradorImagen == imagenAntes)
        #expect(cola.borradorMusica == musicaAntes)
        #expect(cola.borradorVideo.prompt == "tormenta")

        try repo.guardar(cola)
        var leida = repo.cola()
        try leida.actualizarBorrador(video("calma"))
        #expect(leida.borradorImagen == imagenAntes)
        #expect(leida.borradorMusica == musicaAntes)
        #expect(leida.borradorVideo.prompt == "calma")
    }

    @Test("Un elemento encolado conserva su borrador congelado aunque se edite el borrador")
    func borradorCongelado() throws {
        var cola = ColaEstudio()
        try cola.actualizarBorrador(imagen("original"))
        try cola.encolarBorrador(.imagen, lote: 1)
        try cola.actualizarBorrador(imagen("editado después"))
        guard case .imagen(let congelado) = try #require(cola.elementos.first).contenido else {
            Issue.record("modalidad inesperada"); return
        }
        #expect(congelado.prompt == "original")
    }

    // MARK: Lote 1–8

    @Test("Lote 1 y 8 crean N hijos independientes con id estable; 0 y 9 se rechazan sin escrituras parciales")
    func lotes() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var cola = ColaEstudio()
        let g1 = try cola.encolar(imagen("a"), lote: 1)
        let g8 = try cola.encolar(imagen("b"), lote: 8)
        #expect(cola.elementos.count == 9)
        let hijos8 = cola.elementos.filter { $0.grupo == g8.id }
        #expect(hijos8.map(\.indiceEnGrupo) == Array(0..<8))
        #expect(Set(cola.elementos.map(\.id)).count == 9)
        #expect(hijos8.allSatisfy { $0.contenido.nucleo.parametros.lote == 1 })
        #expect(cola.elementos.filter { $0.grupo == g1.id }.count == 1)

        try repo.guardar(cola)
        let enDisco = try Data(contentsOf: repo.archivo)
        let copia = cola
        for invalido in [0, 9, -1] {
            #expect(throws: ErrorColaEstudio.loteFueraDeRango(invalido)) { try cola.encolar(imagen("x"), lote: invalido) }
        }
        #expect(cola == copia)
        #expect(try Data(contentsOf: repo.archivo) == enDisco)
        // El id de cada hijo es estable tras persistir.
        #expect(repo.cola().elementos.map(\.id) == copia.elementos.map(\.id))
    }

    @Test("Semilla fija: base + índice; el desborde rechaza el lote entero; sin semilla fija no se repite la misma")
    func semillas() throws {
        var cola = ColaEstudio()
        try cola.encolar(imagen("a", semilla: 100, fija: true), lote: 3)
        #expect(cola.elementos.map { $0.contenido.nucleo.parametros.seed } == [100, 101, 102])

        let copia = cola
        let tope = ColaEstudio.maximoSemilla
        #expect(throws: ErrorColaEstudio.semillaFueraDeRango) { try cola.encolar(imagen("b", semilla: tope - 1, fija: true), lote: 3) }
        #expect(throws: ErrorColaEstudio.semillaFueraDeRango) { try cola.encolar(imagen("b", semilla: -5, fija: true), lote: 1) }
        #expect(throws: ErrorColaEstudio.semillaFijaSinValor) { try cola.encolar(imagen("b", semilla: nil, fija: true), lote: 2) }
        #expect(cola == copia)

        try cola.encolar(imagen("c", semilla: tope - 2, fija: true), lote: 3)   // justo en el borde: cabe
        #expect(cola.elementos.suffix(3).map { $0.contenido.nucleo.parametros.seed } == [tope - 2, tope - 1, tope])

        try cola.encolar(imagen("d", semilla: 7, fija: false), lote: 2)
        #expect(cola.elementos.suffix(2).allSatisfy { $0.contenido.nucleo.parametros.seed == nil })
    }

    private func parametrosCompletos() -> ParametrosGeneracion {
        ParametrosGeneracion(ancho: 1, alto: 2, pasos: 3, cfg: 4.5, guia: 5.5, seed: 6, lote: 7, segundos: 8.5, fps: 9,
                             fotogramas: 10, denoise: 11.5, sampler: "s", scheduler: "c", cuantizacion: "q",
                             factor: 12.5, metodo: "m", escalaFinal: 13.5, duracion: 14.5, bpm: 15, compas: "4/4",
                             idioma: "es", tonalidad: "C", voz: "v", velocidad: 16.5, temperatura: 17.5,
                             ajusteLongitud: 18.5, pasosAlto: 19, papel: "p", cfgEstilo: 20.5, cfgAudio: 21.5,
                             cfgPapel: 22.5, redactar: false)
    }

    private func nucleoCompleto() -> NucleoBorrador {
        NucleoBorrador(
            modo: .img2vid, modelo: ModeloGenerar(id: "wan", sha256: "aa", revision: "r2"),
            plantilla: PlantillaGenerar(id: "wan-a14b", version: 3), parametros: parametrosCompletos(), semillaFija: true,
            loras: [LoRAGenerar(id: "l1", sha256: "bb", baseModel: "wan-2.2", pesoModelo: 0.8, pesoClip: 0.5, modelo: "alto")],
            componentes: ComponentesGenerar(
                codificador: ComponenteGenerar(id: "t5", sha256: "c1"), vae: ComponenteGenerar(id: "vae", sha256: "c2"),
                vaeVideo: ComponenteGenerar(id: "vv", sha256: nil), vaeAudio: ComponenteGenerar(id: "va", sha256: "c4"),
                modeloBajo: ComponenteGenerar(id: "bajo", sha256: "c5"), codificadorAudio: ComponenteGenerar(id: "ca", sha256: "c6")),
            entradas: [EntradaArchivoEstudio(rol: "inicio", referencia: .resultado("a/b.png"), huella: String(repeating: "a", count: 64))!],
            efimero: true, recetaOrigen: "receta-1")
    }

    @Test("Todos los parámetros, la LoRA con base_model y los componentes completos sobreviven al repositorio")
    func idaYVueltaSinPerdidas() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        let nucleo = nucleoCompleto()
        // Lo que el encode de contrato descarta: debe vivir en lo persistido.
        #expect(nucleo.parametros.voz != nil && nucleo.parametros.velocidad != nil)
        #expect(nucleo.parametros.temperatura != nil && nucleo.parametros.ajusteLongitud != nil)
        #expect(nucleo.loras[0].baseModel != nil)

        var cola = ColaEstudio()
        try cola.actualizarBorrador(.video(BorradorVideo(nucleo: nucleo, prompt: "p", negativo: "n")))
        try cola.encolarBorrador(.video, lote: 2, ahora: Date(timeIntervalSince1970: 1_800_000_000))
        try repo.guardar(cola)

        let leida = repo.cola()
        #expect(leida.borradorVideo.nucleo == nucleo)
        #expect(leida.borradorVideo == cola.borradorVideo)
        #expect(leida.elementos.map(\.contenido) == cola.elementos.map(\.contenido))
        #expect(leida.elementos[1].contenido.nucleo.parametros.seed == 7)           // base 6 + índice 1
        let congelado = leida.elementos[0].contenido.nucleo
        #expect(congelado.parametros.voz == "v" && congelado.parametros.ajusteLongitud == 18.5)
        #expect(congelado.loras == nucleo.loras && congelado.componentes == nucleo.componentes)
        var esperada = cola
        esperada.colaSuspendida = true                  // al reabrir, la cola queda suspendida
        #expect(leida == esperada)
    }

    @Test("Reemplazar semilla y lote conserva todos los demás parámetros")
    func parametrosSeConservan() {
        let original = parametrosCompletos()
        #expect(original.reemplazando(seed: original.seed, lote: original.lote) == original)
        let copia = original.reemplazando(seed: 99, lote: 1)
        #expect(copia.seed == 99 && copia.lote == 1)
        #expect(copia.reemplazando(seed: original.seed, lote: original.lote) == original)
        #expect(ParametrosPersistidos(original).parametros == original)
    }

    // MARK: Reordenar y cancelar

    @Test("Reordenar solo mueve pendientes y deja fijos los activos y los terminados")
    func reordenar() throws {
        var cola = ColaEstudio()
        for n in 0..<5 { try cola.encolar(imagen("p\(n)"), lote: 1) }
        let ids = cola.elementos.map(\.id)
        try cola.marcar(ids[0], estado: .enviando)           // activo, posición 0
        try cola.marcar(ids[0], estado: .enCurso, jobId: "j1")
        try cola.cancelar(ids[2])                            // terminal, posición 2

        try cola.reordenar(ids[4], aIndicePendiente: 0)      // pendientes: [1, 3, 4] → [4, 1, 3]
        #expect(cola.elementos.map(\.id) == [ids[0], ids[4], ids[2], ids[1], ids[3]])
        #expect(throws: ErrorColaEstudio.soloPendientesSeReordenan) { try cola.reordenar(ids[0], aIndicePendiente: 0) }
        #expect(throws: ErrorColaEstudio.soloPendientesSeReordenan) { try cola.reordenar(ids[2], aIndicePendiente: 0) }
        #expect(throws: ErrorColaEstudio.indiceFueraDeRango) { try cola.reordenar(ids[1], aIndicePendiente: 3) }
        #expect(throws: ErrorColaEstudio.elementoNoEncontrado) { try cola.reordenar(UUID(), aIndicePendiente: 0) }
    }

    @Test("Cancelar: un pendiente se cancela en local; un activo pasa a cancelando y pide cancelar al motor")
    func cancelar() throws {
        var cola = ColaEstudio()
        try cola.encolar(imagen("a"), lote: 2)
        let (uno, dos) = (cola.elementos[0].id, cola.elementos[1].id)
        #expect(try cola.cancelar(uno) == .cancelado)
        #expect(cola.elemento(uno)?.estado == .cancelado)

        try cola.marcar(dos, estado: .enviando)
        try cola.marcar(dos, estado: .enCurso, jobId: "job-7")
        #expect(try cola.cancelar(dos) == .solicitarAlMotor(jobId: "job-7"))
        #expect(cola.elemento(dos)?.estado == .cancelando)
        #expect(throws: ErrorColaEstudio.yaCancelando) { try cola.cancelar(dos) }
        try cola.marcar(dos, estado: .cancelado)
        #expect(throws: ErrorColaEstudio.noCancelable) { try cola.cancelar(dos) }
    }

    @Test("Aplazado no es completado, y un fallo no sale solo del estado fallido")
    func estados() throws {
        var cola = ColaEstudio()
        try cola.encolar(imagen("a"), lote: 2)
        let (uno, dos) = (cola.elementos[0].id, cola.elementos[1].id)
        try cola.marcar(uno, estado: .enviando)
        try cola.marcar(uno, estado: .aplazado, motivo: "memoria")
        #expect(cola.elemento(uno)?.estado == .aplazado)
        #expect(cola.elemento(uno)?.estado != .completado)
        #expect(throws: ErrorColaEstudio.transicionInvalida) { try cola.marcar(uno, estado: .pendiente) }

        try cola.marcar(dos, estado: .enviando)
        try cola.marcar(dos, estado: .fallido, motivo: String(repeating: "x", count: 500))
        #expect(cola.elemento(dos)?.motivo?.count == ColaEstudio.maximoCaracteresMotivo)
        #expect(throws: ErrorColaEstudio.transicionInvalida) { try cola.marcar(dos, estado: .pendiente) }
        #expect(cola.siguienteADespachar == nil)
    }

    @Test("Al reabrir, los pendientes persistidos no se despachan sin «Reanudar cola»")
    func reabrirSuspendida() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var cola = ColaEstudio()
        try cola.encolar(imagen("a"), lote: 2)
        #expect(cola.siguienteADespachar != nil)
        try repo.guardar(cola)

        var leida = repo.cargar()
        #expect(leida.aviso == nil)
        #expect(leida.cola.colaSuspendida)
        #expect(!leida.puedeDespachar)
        #expect(leida.cola.siguienteADespachar == nil)
        leida.cola.reanudar()
        #expect(leida.cola.siguienteADespachar?.id == cola.elementos[0].id)
    }

    // MARK: Permisos y atomicidad

    @Test("El directorio se crea 0700 y el archivo 0600, y no queda ningún temporal")
    func permisosYSinTemporales() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        try repo.guardar(ColaEstudio())
        try repo.guardar(ColaEstudio())
        #expect(try permisos(repo.directorio) == 0o700)
        #expect(try permisos(repo.archivo) == 0o600)
        let nombres = try FileManager.default.contentsOfDirectory(atPath: repo.directorio.path)
        #expect(nombres == [RepositorioColaEstudio.nombreArchivo])
    }

    @Test("Un fallo simulado al reemplazar deja el JSON anterior completo y sin temporales")
    func falloAlReemplazar() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let bueno = repositorio(base)
        var v1 = ColaEstudio(); try v1.encolar(imagen("v1"), lote: 1)
        try bueno.guardar(v1)
        let anterior = try Data(contentsOf: bueno.archivo)

        let averiado = repositorio(base, reemplazar: { temporal, _ in
            // El temporal ya está completo en disco, pero el reemplazo falla.
            #expect(FileManager.default.fileExists(atPath: temporal.path))
            throw ErrorRepositorioCola.reemplazoFallido
        })
        var v2 = v1; try v2.encolar(imagen("v2"), lote: 3)
        #expect(throws: ErrorRepositorioCola.reemplazoFallido) { try averiado.guardar(v2) }

        #expect(try Data(contentsOf: bueno.archivo) == anterior)
        #expect(bueno.cargar().cola.elementos.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bueno.directorio.path) == [RepositorioColaEstudio.nombreArchivo])
        try bueno.guardar(v2)
        #expect(bueno.cargar().cola.elementos.count == 4)
    }

    @Test("Superar el tamaño máximo al guardar falla sin tocar el archivo")
    func guardarDemasiadoGrande() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base, limite: 2_000)
        var cola = ColaEstudio(); try cola.encolar(imagen("a"), lote: 1)
        try repo.guardar(ColaEstudio())
        let antes = try Data(contentsOf: repo.archivo)
        for _ in 0..<5 { try cola.encolar(imagen(String(repeating: "x", count: 500)), lote: 1) }
        #expect(throws: ErrorRepositorioCola.demasiadoGrande) { try repo.guardar(cola) }
        #expect(try Data(contentsOf: repo.archivo) == antes)
    }

    // MARK: Límites de documento: iguales al escribir y al leer

    private struct FalloForzado: Error {}

    @Test("Al escribir se rechazan los mismos límites que al leer: texto, entradas y marcador, sin persistir nada")
    func limitesAlEscribir() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var cola = ColaEstudio()
        try cola.encolar(imagen("base"), lote: 1)
        try repo.guardar(cola)
        let antes = try Data(contentsOf: repo.archivo)
        let antesCola = cola

        // Texto: 100 000 bytes caben; 100 001 no.
        let justo = String(repeating: "a", count: ColaEstudio.maximoBytesTexto)
        let pasado = justo + "a"
        #expect(throws: ErrorColaEstudio.textoDemasiadoLargo) { try cola.actualizarBorrador(imagen(pasado)) }
        #expect(throws: ErrorColaEstudio.textoDemasiadoLargo) { try cola.encolar(imagen(pasado), lote: 1) }
        #expect(throws: ErrorColaEstudio.textoDemasiadoLargo) { try cola.encolar(musica("d", letra: pasado), lote: 1) }
        #expect(cola == antesCola)

        // Entradas: 16 caben; 17 no.
        let diecisiete = try (0..<17).map { try entrada("ref", "r/\($0).png") }
        #expect(throws: ErrorColaEstudio.demasiadasEntradas) { try cola.actualizarBorrador(video("v", entradas: diecisiete)) }
        #expect(throws: ErrorColaEstudio.demasiadasEntradas) { try cola.encolar(video("v", entradas: diecisiete), lote: 2) }
        #expect(cola == antesCola)

        // Marcador: 16 KiB caben; 16 KiB + 1 no se puede ni construir.
        let grande = Data(count: ReferenciaArchivoEstudio.bytesMaximosMarcador + 1)
        #expect(EntradaArchivoEstudio(rol: "ref", referencia: .marcador(grande)) == nil)
        #expect(EntradaArchivoEstudio(rol: "ref", referencia: .marcador(Data())) == nil)
        #expect(EntradaArchivoEstudio(rol: "ref", referencia: .marcador(Data(count: ReferenciaArchivoEstudio.bytesMaximosMarcador))) != nil)

        // Quien se salte los métodos del modelo tampoco lo cuela por el repositorio.
        var trampa = cola
        trampa.borradorImagen.prompt = pasado
        #expect(throws: ErrorColaEstudio.textoDemasiadoLargo) { try repo.guardar(trampa) }
        trampa = cola
        trampa.borradorVideo.nucleo.entradas = diecisiete
        #expect(throws: ErrorColaEstudio.demasiadasEntradas) { try repo.guardar(trampa) }
        trampa = cola
        trampa.borradorVideo.nucleo.entradas = [EntradaArchivoEstudio.conMarcadorDe(bytes: grande.count)]
        #expect(throws: ErrorColaEstudio.entradaInvalida) { try repo.guardar(trampa) }
        trampa = cola
        var elemento = try #require(cola.elementos.first)
        elemento = ElementoColaEstudio(
            id: elemento.id, grupo: elemento.grupo, indiceEnGrupo: 0, contenido: imagen(pasado), estado: .pendiente,
            jobId: nil, motivo: nil, creadoEn: elemento.creadoEn, actualizadoEn: elemento.actualizadoEn)
        trampa.elementos = [elemento]
        #expect(throws: ErrorColaEstudio.textoDemasiadoLargo) { try repo.guardar(trampa) }

        // Nada se persistió y no quedó ningún temporal.
        #expect(try Data(contentsOf: repo.archivo) == antes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: repo.directorio.path) == [RepositorioColaEstudio.nombreArchivo])

        // En el límite exacto sí se guarda, y se vuelve a abrir sin aviso.
        var limite = cola
        try limite.actualizarBorrador(imagen(justo))
        let dieciseis = try (0..<16).map { try entrada("ref", "r/\($0).png") }
        var videoLimite = BorradorVideo.nuevo()
        videoLimite.nucleo.entradas = dieciseis
        videoLimite.prompt = justo
        try limite.actualizarBorrador(.video(videoLimite))
        try repo.guardar(limite)
        let leida = repo.cargar()
        #expect(leida.aviso == nil)
        #expect(leida.cola.borradorImagen.prompt == justo)
        #expect(leida.cola.borradorVideo.nucleo.entradas.count == 16)
    }

    /// Cola con un elemento válido y varias entradas fuera de límite, escrita directamente a disco.
    private func documentoConEntradasFueraDeLimite() throws -> (json: Data, buena: ElementoColaEstudio) {
        var cola = ColaEstudio()
        // Fecha entera: el JSON guarda ISO 8601 a precisión de segundo.
        try cola.encolar(imagen("buena"), lote: 1, ahora: Date(timeIntervalSince1970: 1_800_000_000))
        let buena = try #require(cola.elementos.first)
        let grupo = try #require(cola.grupos.first)
        func elemento(_ contenido: ContenidoBorrador, _ i: Int) -> ElementoColaEstudio {
            ElementoColaEstudio(
                id: UUID(), grupo: grupo.id, indiceEnGrupo: i, contenido: contenido, estado: .pendiente,
                jobId: nil, motivo: nil, creadoEn: buena.creadoEn, actualizadoEn: buena.actualizadoEn)
        }
        let diecisiete = try (0..<17).map { try entrada("ref", "r/\($0).png") }
        let marcador = try #require(EntradaArchivoEstudio(rol: "ref", referencia: .marcador(Data([1, 2, 3, 4]))))
        cola.elementos += [
            elemento(imagen(String(repeating: "p", count: ColaEstudio.maximoBytesTexto + 1)), 1),
            elemento(video("v", entradas: diecisiete), 2),
            elemento(video("m", entradas: [marcador]), 3)
        ]
        cola.borradorVideo.prompt = String(repeating: "v", count: ColaEstudio.maximoBytesTexto + 1)
        var json = String(decoding: try RepositorioColaEstudio.codificador().encode(cola), as: UTF8.self)
        // El marcador solo se puede escribir fuera de límite a mano (el codificador lo rechaza).
        let pequeno = Data([1, 2, 3, 4]).base64EncodedString()
        let enorme = Data(count: ReferenciaArchivoEstudio.bytesMaximosMarcador + 1).base64EncodedString()
        #expect(json.contains(pequeno))
        json = json.replacingOccurrences(of: pequeno, with: enorme)
        return (Data(json.utf8), buena)
    }

    @Test("Al leer, una entrada fuera de límite se aísla sola: el resto de la cola se abre, suspendido y con copia")
    func aislaSoloLaEntradaInvalida() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        let (json, buena) = try documentoConEntradasFueraDeLimite()
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        try json.write(to: repo.archivo)

        let carga = repo.cargar()
        guard case .entradasAisladas(let elementos, let borradores, let copia) = try #require(carga.aviso) else {
            Issue.record("se esperaba .entradasAisladas, llegó \(String(describing: carga.aviso))"); return
        }
        #expect(elementos == 3)
        #expect(borradores == 1)
        #expect(carga.cola.elementos == [buena])
        #expect(carga.cola.borradorImagen == .nuevo())
        #expect(carga.cola.borradorVideo == .nuevo())
        #expect(carga.cola.colaSuspendida)
        #expect(carga.puedeDespachar == false)
        #expect(carga.cola.siguienteADespachar == nil)
        // El original se conserva tal cual (copia byte a byte) y sigue en su sitio hasta el siguiente guardado.
        let copiaURL = try #require(copia)
        #expect(try Data(contentsOf: copiaURL) == json)
        #expect(try Data(contentsOf: repo.archivo) == json)
        #expect(try permisos(copiaURL) == 0o600)

        // Guardar la cola sana reemplaza el original; la copia con las entradas apartadas no se pierde ni se duplica.
        try repo.guardar(carga.cola)
        #expect(try archivosDanados(repo).count == 1)
        #expect(try Data(contentsOf: copiaURL) == json)
        let siguiente = repo.cargar()
        #expect(siguiente.aviso == nil)
        #expect(siguiente.cola.elementos == [buena])
    }

    @Test("Un campo estructuralmente inválido sigue apartando el archivo entero, aunque haya entradas aisladas")
    func estructuraInvalidaApartaTodo() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        let (json, _) = try documentoConEntradasFueraDeLimite()
        let roto = String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\"inicio\"", with: "\"rol con espacios\"")
            .replacingOccurrences(of: "\"ref\"", with: "\"rol con espacios\"")
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        try Data(roto.utf8).write(to: repo.archivo)
        guard case .danado(let motivo, _) = try #require(repo.cargar().aviso) else { Issue.record("sin aviso danado"); return }
        #expect(motivo == .camposInvalidos)
    }

    // MARK: Copia dañada nunca sobrescrita

    @Test("Si no se pudo apartar un archivo dañado, guardar se niega y el original queda intacto")
    func guardarNoPisaLoDanadoSinCopia() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let averiado = repositorio(base, preservar: { _, _, _ in throw FalloForzado() })
        try FileManager.default.createDirectory(at: averiado.directorio, withIntermediateDirectories: true)
        let truncado = Data("{\"version\":1,\"elementos\":[".utf8)
        try truncado.write(to: averiado.archivo)

        let carga = averiado.cargar()
        guard case .danado(_, let copia) = try #require(carga.aviso) else { Issue.record("sin aviso"); return }
        #expect(copia == nil)
        #expect(try Data(contentsOf: averiado.archivo) == truncado)

        var cola = carga.cola
        try cola.encolar(imagen("nuevo"), lote: 1)
        #expect(throws: ErrorRepositorioCola.copiaDanadaNoPreservada) { try averiado.guardar(cola) }
        #expect(try Data(contentsOf: averiado.archivo) == truncado)
        #expect(try FileManager.default.contentsOfDirectory(atPath: averiado.directorio.path) == [RepositorioColaEstudio.nombreArchivo])

        // Con el apartado de nuevo operativo, guardar conserva primero lo dañado y después escribe.
        let sano = repositorio(base)
        try sano.guardar(cola)
        let copias = try archivosDanados(sano)
        #expect(copias.count == 1)
        #expect(try Data(contentsOf: copias[0]) == truncado)
        #expect(sano.cargar().cola.elementos.count == 1)
    }

    @Test("Con entradas aisladas y sin poder copiar el original, guardar se niega; con copia, no la duplica")
    func guardarNoPierdeEntradasAisladas() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let (json, _) = try documentoConEntradasFueraDeLimite()
        let averiado = repositorio(base, preservar: { _, _, _ in throw FalloForzado() })
        try FileManager.default.createDirectory(at: averiado.directorio, withIntermediateDirectories: true)
        try json.write(to: averiado.archivo)
        let carga = averiado.cargar()
        guard case .entradasAisladas(_, _, let copia) = try #require(carga.aviso) else { Issue.record("sin aviso"); return }
        #expect(copia == nil)
        #expect(throws: ErrorRepositorioCola.copiaDanadaNoPreservada) { try averiado.guardar(carga.cola) }
        #expect(try Data(contentsOf: averiado.archivo) == json)
    }

    // MARK: Archivos dañados

    @Test("JSON truncado: no cae, abre una cola vacía suspendida y conserva la copia .danado intacta")
    func jsonTruncado() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var cola = ColaEstudio(); try cola.encolar(imagen("secreto"), lote: 2)
        try repo.guardar(cola)
        let completo = try Data(contentsOf: repo.archivo)
        let truncado = completo.prefix(completo.count / 2)
        try truncado.write(to: repo.archivo)

        let r = repo.cargar()
        guard case .danado(let motivo, let copia?) = try #require(r.aviso) else { Issue.record("sin aviso de daño"); return }
        #expect(motivo == .jsonInvalido)
        #expect(r.cola.elementos.isEmpty && r.cola.colaSuspendida && !r.puedeDespachar)
        #expect(try Data(contentsOf: copia) == Data(truncado))
        #expect(try permisos(copia) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: repo.archivo.path))
        // El aviso no incluye texto del usuario.
        #expect(!String(describing: r.aviso).contains("secreto"))

        // Guardar de nuevo no pisa la copia.
        try repo.guardar(ColaEstudio())
        #expect(try Data(contentsOf: copia) == Data(truncado))
    }

    @Test("Archivo vacío y JSON de otro tipo se apartan como dañados")
    func vacioYOtroTipo() throws {
        for contenido in ["", "[1,2,3]", "no es json", "{\"version\":1,\"elementos\":\"x\"}"] {
            let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
            let repo = repositorio(base)
            try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
            try Data(contenido.utf8).write(to: repo.archivo)
            let r = repo.cargar()
            guard case .danado(_, let copia?) = try #require(r.aviso) else { Issue.record("sin aviso para \(contenido)"); return }
            #expect(r.cola.elementos.isEmpty && !r.puedeDespachar)
            #expect(try Data(contentsOf: copia) == Data(contenido.utf8))
        }
    }

    @Test("Enlace simbólico: no se sigue, el destino queda intacto y el enlace se aparta")
    func enlaceSimbolico() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        let ajeno = base.appendingPathComponent("ajeno.json")
        let contenidoAjeno = Data("{\"version\":1}".utf8)
        try contenidoAjeno.write(to: ajeno)
        try FileManager.default.createSymbolicLink(at: repo.archivo, withDestinationURL: ajeno)

        let r = repo.cargar()
        guard case .danado(let motivo, let copia?) = try #require(r.aviso) else { Issue.record("sin aviso"); return }
        #expect(motivo == .enlaceSimbolico)
        #expect(r.cola.elementos.isEmpty && !r.puedeDespachar)
        #expect(try Data(contentsOf: ajeno) == contenidoAjeno)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: copia.path)) != nil)

        // Y guardar nunca escribe a través de un enlace.
        try FileManager.default.createSymbolicLink(at: repo.archivo, withDestinationURL: ajeno)
        #expect(throws: ErrorRepositorioCola.archivoNoSeguro) { try repo.guardar(ColaEstudio()) }
        #expect(try Data(contentsOf: ajeno) == contenidoAjeno)
    }

    @Test("Directorio que es un enlace simbólico: aviso, nada se lee ni se escribe")
    func directorioEnlace() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        let destino = base.appendingPathComponent("otro", isDirectory: true)
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: repo.directorio, withDestinationURL: destino)
        #expect(repo.cargar().aviso == .directorioInseguro)
        #expect(throws: ErrorRepositorioCola.directorioInseguro) { try repo.guardar(ColaEstudio()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destino.path).isEmpty)
    }

    @Test("Versión futura: se aparta intacta y la cola no se despacha")
    func versionFutura() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        let futuro = Data("{\"version\":\(ColaEstudio.versionActual + 1),\"campoNuevo\":{\"a\":1}}".utf8)
        try futuro.write(to: repo.archivo)
        let r = repo.cargar()
        guard case .danado(let motivo, let copia?) = try #require(r.aviso) else { Issue.record("sin aviso"); return }
        #expect(motivo == .versionFutura)
        #expect(!r.puedeDespachar)
        #expect(try Data(contentsOf: copia) == futuro)
    }

    @Test("Tamaño excesivo: se aparta sin leerlo entero")
    func tamanoExcesivo() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base, limite: 1_000)
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        let grande = Data(repeating: 0x20, count: 5_000)
        try grande.write(to: repo.archivo)
        guard case .danado(let motivo, let copia?) = try #require(repo.cargar().aviso) else { Issue.record("sin aviso"); return }
        #expect(motivo == .demasiadoGrande)
        #expect(try Data(contentsOf: copia) == grande)
    }

    @Test("Campos inválidos (ruta absoluta, rol inválido, grupo inexistente) se apartan")
    func camposInvalidos() throws {
        var cola = ColaEstudio()
        try cola.encolar(video("v", entradas: [try entrada("inicio", "a/b.png")]), lote: 1)
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let valido = String(decoding: try RepositorioColaEstudio.codificador().encode(cola), as: UTF8.self)
        let corrupciones = [
            valido.replacingOccurrences(of: "a/b.png", with: "/Users/alguien/b.png"),
            valido.replacingOccurrences(of: "a/b.png", with: "../b.png"),
            valido.replacingOccurrences(of: "\"inicio\"", with: "\"rol con espacios\""),
            valido.replacingOccurrences(of: "\"modalidad\":\"video\"", with: "\"modalidad\":\"voz\""),
            valido.replacingOccurrences(of: "\"grupo\":\"\(try #require(cola.elementos.first).grupo.uuidString)\"",
                                        with: "\"grupo\":\"\(UUID().uuidString)\"")
        ]
        for json in corrupciones {
            #expect(json != valido)
            let repo = repositorio(base.appendingPathComponent(UUID().uuidString))
            try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: repo.archivo)
            guard case .danado(let motivo, _) = try #require(repo.cargar().aviso) else { Issue.record("sin aviso"); return }
            #expect(motivo == .camposInvalidos)
        }
    }

    @Test("Dos daños en el mismo segundo producen dos copias distintas y ninguna se pierde")
    func copiasNoSeSobrescriben() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        for contenido in ["primero {", "segundo {"] {
            try Data(contenido.utf8).write(to: repo.archivo)
            _ = repo.cargar()
        }
        let copias = try archivosDanados(repo)
        #expect(copias.count == 2)
        #expect(Set(try copias.map { try String(contentsOf: $0, encoding: .utf8) }) == ["primero {", "segundo {"])
    }

    @Test("Versión anterior (sin versión ni campos nuevos): se abre y se reescribe como la actual")
    func versionAnterior() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        try FileManager.default.createDirectory(at: repo.directorio, withIntermediateDirectories: true)
        let viejo = BorradorImagen.nuevo()
        let codificador = RepositorioColaEstudio.codificador()
        let json = "{\"borradorImagen\":\(String(decoding: try codificador.encode(viejo), as: UTF8.self))}"
        try Data(json.utf8).write(to: repo.archivo)

        let r = repo.cargar()
        #expect(r.aviso == nil)
        #expect(r.cola.version == ColaEstudio.versionActual)
        #expect(r.cola.borradorImagen == viejo)
        #expect(r.cola.borradorVideo == .nuevo() && r.cola.elementos.isEmpty)
        try repo.guardar(r.cola)
        let reescrito = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: repo.archivo)) as? [String: Any])
        #expect(reescrito["version"] as? Int == ColaEstudio.versionActual)
    }

    // MARK: Entradas por referencia

    @Test("La ruta absoluta de EntradaImagenGenerar no se serializa: solo un identificador relativo")
    func sinRutasPersonales() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let raiz = base.appendingPathComponent("resultados", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let propia = EntradaImagenGenerar(rol: "inicio", ruta: raiz.appendingPathComponent("2026/a.png").path)
        let ajena = EntradaImagenGenerar(rol: "fin", ruta: "/Users/alguien/Desktop/b.png")

        let convertida = try #require(EntradaArchivoEstudio(entrada: propia, raizResultados: raiz))
        #expect(convertida.referencia == .resultado("2026/a.png"))
        #expect(EntradaArchivoEstudio(entrada: ajena, raizResultados: raiz) == nil)
        #expect(EntradaArchivoEstudio(entrada: EntradaImagenGenerar(rol: "x", ruta: raiz.path + "/../fuera.png"), raizResultados: raiz) == nil)

        var cola = ColaEstudio()
        try cola.encolar(video("v", entradas: [convertida]), lote: 1)
        let repo = repositorio(base)
        try repo.guardar(cola)
        let texto = try String(contentsOf: repo.archivo, encoding: .utf8)
        #expect(texto.contains("2026/a.png"))
        #expect(!texto.contains(raiz.path) && !texto.contains(base.path))
        #expect(!texto.contains("\"ruta\"") && !texto.contains("/Users/") && !texto.contains("/Volumes/"))
    }

    @Test("El vídeo admite varias entradas, también del mismo rol, y conserva su orden")
    func videoConVariasEntradas() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        let entradas = [
            try entrada("inicio", "a/uno.png"), try entrada("fin", "a/dos.png"),
            try entrada("referencia", "b/tres.png"), try entrada("referencia", "b/cuatro.png"),
            try #require(EntradaArchivoEstudio(rol: "audio", referencia: .marcador(Data([1, 2, 3, 4]))))
        ]
        var cola = ColaEstudio()
        try cola.actualizarBorrador(video("v", entradas: entradas))
        try cola.encolarBorrador(.video, lote: 2)
        try repo.guardar(cola)
        let leida = repo.cola()
        #expect(leida.borradorVideo.nucleo.entradas == entradas)
        #expect(leida.elementos.allSatisfy { $0.contenido.nucleo.entradas == entradas })
        #expect(leida.elementos.allSatisfy { $0.contenido.nucleo.entradas.filter { $0.rol == "referencia" }.count == 2 })
    }

    @Test("Resolver una referencia: disponible, ausente, enlace, huella distinta y fuera de acceso")
    func resolverReferencias() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let raiz = base.appendingPathComponent("resultados", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz.appendingPathComponent("a"), withIntermediateDirectories: true)
        let archivo = raiz.appendingPathComponent("a/x.png")
        try Data("pixeles".utf8).write(to: archivo)
        let huella = try #require(EntradaArchivoEstudio.sha256(de: archivo))
        #expect(huella.count == 64)

        let buena = try entrada("inicio", "a/x.png", huella: huella)
        #expect(buena.resolver(raizResultados: raiz) == .disponible(archivo.resolvingSymlinksInPath().standardizedFileURL))
        #expect(try entrada("inicio", "a/no-existe.png").resolver(raizResultados: raiz) == .revisar(.noExiste))
        #expect(try entrada("inicio", "a/x.png", huella: String(repeating: "0", count: 64)).resolver(raizResultados: raiz) == .revisar(.huellaDistinta))

        try FileManager.default.createSymbolicLink(at: raiz.appendingPathComponent("a/enlace.png"), withDestinationURL: archivo)
        #expect(try entrada("inicio", "a/enlace.png").resolver(raizResultados: raiz) == .revisar(.enlaceSimbolico))
        let ajeno = base.appendingPathComponent("ajeno", isDirectory: true)
        try FileManager.default.createDirectory(at: ajeno, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: ajeno.appendingPathComponent("y.png"))
        try FileManager.default.createSymbolicLink(at: raiz.appendingPathComponent("salida"), withDestinationURL: ajeno)
        #expect(try entrada("inicio", "salida/y.png").resolver(raizResultados: raiz) == .revisar(.enlaceSimbolico))
        #expect(try entrada("inicio", "a").resolver(raizResultados: raiz) == .revisar(.noEsArchivoRegular))

        let marcador = try #require(EntradaArchivoEstudio(rol: "audio", referencia: .marcador(Data([9, 9]))))
        #expect(marcador.resolver(raizResultados: raiz) == .revisar(.sinResolutor))
        #expect(marcador.resolver(raizResultados: raiz, resolutorMarcador: { _ in nil }) == .revisar(.marcadorObsoleto))
        #expect(marcador.resolver(raizResultados: raiz, resolutorMarcador: { _ in archivo }) == .disponible(archivo.standardizedFileURL))
    }

    @Test("Rutas relativas peligrosas se rechazan")
    func rutasPeligrosas() {
        for mala in ["", "/abs", "~/x", "a/../b", "..", "a//b", "./a", "a/./b", "a\\b", "a\u{0}b", String(repeating: "a", count: 600)] {
            #expect(!ReferenciaArchivoEstudio.esRutaRelativaValida(mala), "debería rechazar \(mala.debugDescription)")
        }
        for buena in ["a.png", "2026/12/clip-01.mp4", "ñandú/x y.png"] {
            #expect(ReferenciaArchivoEstudio.esRutaRelativaValida(buena))
        }
    }

    @Test("SFX conserva modelo, receta, prompt, parámetros y semilla al guardar la cola")
    func borradorSFXPersistido() throws {
        let base = try carpetaTemporal(); defer { try? FileManager.default.removeItem(at: base) }
        let repo = repositorio(base)
        var borrador = BorradorSFX.nuevo()
        borrador.prompt = "Una campana pequeña con cola breve"
        borrador.nucleo.modelo = ModeloGenerar(id: "stable-audio-sfx", sha256: "ab")
        borrador.nucleo.plantilla = PlantillaGenerar(id: "stable-audio-3-small-sfx", version: 1)
        borrador.nucleo.parametros = ParametrosGeneracion(pasos: 8, seed: 41, lote: 1, duracion: 6)
        borrador.nucleo.semillaFija = true

        var cola = ColaEstudio()
        try cola.actualizarBorrador(.sfx(borrador))
        try cola.encolar(.sfx(borrador), lote: 1, ahora: Date(timeIntervalSince1970: 1_800_000_000))
        try repo.guardar(cola)
        let reabierta = repo.cola()

        #expect(reabierta.borradorSFX == borrador)
        #expect(reabierta.elementos.count == 1)
        #expect(reabierta.elementos[0].modalidad == .sfx)
        #expect(reabierta.elementos[0].contenido.resumen == borrador.prompt)
        #expect(reabierta.elementos[0].contenido.nucleo.modelo == borrador.nucleo.modelo)
        #expect(reabierta.elementos[0].contenido.nucleo.plantilla == borrador.nucleo.plantilla)
        #expect(reabierta.elementos[0].contenido.nucleo.parametros.duracion == 6)
        #expect(reabierta.elementos[0].contenido.nucleo.parametros.pasos == 8)
        #expect(reabierta.elementos[0].contenido.nucleo.parametros.seed == 41)
        #expect(reabierta.elementos[0].contenido.nucleo.semillaFija)
    }

    // MARK: Repositorio por defecto

    @Test("El repositorio por defecto usa el almacén de Brida y no una ruta personal fija")
    func rutaPorDefecto() {
        let repo = RepositorioColaEstudio()
        #expect(repo.directorio.lastPathComponent == "estudio")
        #expect(repo.archivo.lastPathComponent == "cola-generaciones.json")
        #expect(repo.directorio.deletingLastPathComponent().standardizedFileURL == AlmacenBrida.base().standardizedFileURL)
    }
}

private extension RepositorioColaEstudio {
    /// Carga esperando que no haya aviso (atajo de las pruebas que parten de un guardado correcto).
    func cola() -> ColaEstudio {
        let r = cargar()
        #expect(r.aviso == nil)
        return r.cola
    }
}

private extension EntradaArchivoEstudio {
    /// Entrada con un marcador fuera de límite, que el inicializador rechaza: se obtiene con la lectura
    /// tolerante para probar que el repositorio la rechaza igualmente al escribir.
    static func conMarcadorDe(bytes: Int) -> EntradaArchivoEstudio {
        let json = "{\"rol\":\"ref\",\"referencia\":{\"tipo\":\"marcador\",\"valor\":\"\(Data(count: bytes).base64EncodedString())\"}}"
        let decodificador = JSONDecoder()
        decodificador.userInfo[ColaEstudio.claveRegistroAislados] = RegistroAisladosCola()
        return try! decodificador.decode(EntradaArchivoEstudio.self, from: Data(json.utf8))
    }
}
