//
//  AlmacenEstudio+Musica.swift — derivados, entrada de audio (cover) y generación de la modalidad Música.
//
//  Troceo estructural de AlmacenEstudio.swift: mismas propiedades, mismas funciones y misma
//  documentación; solo cambia el fichero. Las propiedades almacenadas y el init siguen en
//  AlmacenEstudio.swift.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

extension AlmacenEstudio {

    // MARK: Derivados de Música

    var modosMusicaDisponibles: [ModoGeneracion] {
        guard let recursos else { return [] }
        return [.txt2music, .cover, .acompanamiento].filter { PlanEstudio.modoUtilizable(.musica, modo: $0, en: recursos) }
    }

    var modelosMusica: [RecursoGenerar] {
        guard let recursos else { return [] }
        let familias = Set(recursos.plantillas
            .filter { $0.tipo == .musica && $0.modo == modoMusica }
            .flatMap(\.familias))
        return recursos.recursos.filter { recurso in
            recurso.verificado != false && familias.contains(recurso.familia ?? "")
                && recurso.plantillas.contains(where: { referencia in
                    guard let plantilla = recursos.plantilla(referencia) else { return false }
                    return plantilla.tipo == .musica && plantilla.modo == modoMusica
                })
        }
    }

    var modeloMusica: RecursoGenerar? { modelosMusica.first { $0.id == modeloMusicaId } }

    var plantillaMusica: PlantillaRecursoGenerar? {
        guard let recursos else { return nil }
        guard let modeloMusica else {
            return recursos.plantillas.first { $0.tipo == .musica && $0.modo == modoMusica && !$0.requiereModelo }
        }
        return modeloMusica.plantillas.lazy.compactMap { recursos.plantilla($0) }
            .first { $0.tipo == .musica && $0.modo == modoMusica }
    }

    func elegirModoMusica(_ modo: ModoGeneracion) {
        guard modosMusicaDisponibles.contains(modo) else { return }
        // La canción de un cover puede ser MP3 y la pista de un acompañamiento es WAV: no se heredan.
        if modo != modoMusica || modo == .txt2music { entradaAudioMusica = nil }
        modoMusica = modo
        modeloMusicaId = recursos?.inicial(de: modelosMusica, tipo: .musica, modo: modo)?.id ?? ""
        aplicarDefectosMusica()
    }

    func elegirModeloMusica(_ id: String) {
        modeloMusicaId = id
        aplicarDefectosMusica()
    }

    private func aplicarDefectosMusica() {
        guard let plantillaMusica else { return }
        let p = plantillaMusica.parametros
        duracionMusica = p["duracion"]?.defecto?.numero ?? 30
        pasosMusica = Int((p["pasos"]?.defecto?.numero ?? 30).rounded())
        bpmMusica = Int((p["bpm"]?.defecto?.numero ?? 120).rounded())
        compasMusica = p["compas"]?.defecto?.texto ?? "4"
        idiomaMusica = p["idioma"]?.defecto?.texto ?? "es"
        tonalidadMusica = p["tonalidad"]?.defecto?.texto ?? TextosZona02a.t("zona02a.almacenestudiomusicaswift.011")
        instrumentalMusica = p["instrumental"]?.defecto?.texto ?? "no"
        if modoMusica == .acompanamiento { acompanamiento = AjustesAcompanamiento(reglas: p) }
    }

    var motorAcompanamientoInstalado: Bool {
        plantillaMusica.flatMap { recursos?.motores[$0.motor]?.instalado } == true
    }

    /// Lo que hay en el formulario; al enviar se queda en lo que declara la plantilla.
    func parametrosMusica() -> ParametrosGeneracion {
        if modoMusica == .acompanamiento { return acompanamiento.parametros }
        let reglas = plantillaMusica?.parametros ?? [:]
        return ParametrosGeneracion(
            pasos: pasosMusica, seed: semillaMusicaFija ? semillaMusica : nil, lote: 1, duracion: duracionMusica,
            instrumental: reglas["instrumental"] == nil ? nil : instrumentalMusica,
            bpm: reglas["bpm"] == nil ? nil : bpmMusica, compas: reglas["compas"] == nil ? nil : compasMusica,
            idioma: reglas["idioma"] == nil ? nil : idiomaMusica,
            tonalidad: reglas["tonalidad"] == nil ? nil : tonalidadMusica)
    }

    /// Causa concreta que impide generar música: modelo, estilo o letra.
    var motivoBloqueoMusica: String? {
        guard modeloMusica != nil || plantillaMusica?.requiereModelo == false else {
            return modelosMusica.isEmpty
                ? TextosZona02a.t("zona02a.almacenestudiomusicaswift.003")
                : TextosZona02a.t("zona02a.almacenestudiomusicaswift.004")
        }
        guard let plantillaMusica else {
            return TextosZona02a.t("zona02a.almacenestudiomusicaswift.005")
        }
        if modoMusica == .acompanamiento, let motivo = motivoBloqueoAcompanamiento { return motivo }
        if plantillaMusica.requierePrompt, promptEfectivo(para: .musica).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextosZona02a.t("zona02a.almacenestudiomusicaswift.012")
        }
        if plantillaMusica.requiereLetra, !letraMusicaIgnorada {
            if let motivo = PlanEstudio.motivoLetra(letra) { return motivo }
        }
        // ACE Music: «instrumental: no» con la letra vacía pediría una canción sin letra; se pide
        // la letra o marcar instrumental en vez de enviar una petición contradictoria.
        if plantillaMusica.parametros["instrumental"] != nil, instrumentalMusica == "no",
           letra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextosZona02a.t("zona02a.almacenestudiomusicaswift.006")
        }
        if plantillaMusica.entradasRequeridas.contains("audio"), entradaAudioMusica == nil {
            return TextosZona02a.t("zona02a.almacenestudiomusicaswift.007")
        }
        if plantillaMusica.componentes?["codificador_audio"] != nil {
            let candidatos = PlanEstudio.candidatosComponente("codificador_audio",
                                                              plantilla: plantillaMusica,
                                                              en: recursos!)
            if candidatos.isEmpty { return TextosZona02a.t("zona02a.almacenestudiomusicaswift.008") }
        }
        if !colaEstudioCargada, let trabajo, !trabajo.terminado { return trabajo.mensajeEnCurso }
        if enviando { return TextosZona02a.t("zona02a.almacenestudiomusicaswift.013") }
        return nil
    }

    private var motivoBloqueoAcompanamiento: String? {
        if !motorAcompanamientoInstalado { return TextosZona02d.t("estudio.acompanamiento.motor-ausente") }
        if pesosAcompanamiento.falta { return TextosZona02d.t("estudio.acompanamiento.faltan-pesos") }
        if preparandoPista { return TextosZona02d.t("estudio.acompanamiento.preparando-pista") }
        if entradaAudioMusica == nil { return TextosZona02d.t("estudio.acompanamiento.falta-pista") }
        if promptEfectivo(para: .musica).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextosZona02d.t("estudio.acompanamiento.falta-estilo")
        }
        return nil
    }

    /// En modo instrumental el texto queda conservado en pantalla, pero no se edita ni se envía al motor.
    var letraMusicaIgnorada: Bool {
        plantillaMusica?.parametros["instrumental"] != nil && instrumentalMusica == "sí"
    }

    var letraMusicaEfectiva: String {
        letraMusicaIgnorada || modoMusica == .acompanamiento ? "" : PlanEstudio.sanear(letra)
    }

    /// Copia un audio de entrada (cover YuE2) bajo generaciones/entradas.
    func confirmarArchivoAudioMusica() {
        guard let url = archivoPorConfirmar else { return }
        if modoMusica == .acompanamiento {
            archivoPorConfirmar = nil
            Task { await prepararPista(url) }
            return
        }
        do {
            entradaAudioMusica = try copiarEntradaAudio(url)
            errorEntrada = nil
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
        archivoPorConfirmar = nil
    }

    /// Magenta RealTime solo lee WAV: la pista se guarda ya convertida.
    func prepararPista(_ url: URL) async {
        guard !preparandoPista else { return }
        preparandoPista = true
        defer { preparandoPista = false }
        errorEntrada = nil
        let raiz = raizGaleria
        do {
            let pista = try await Task.detached(priority: .userInitiated) {
                guard FileManager.default.fileExists(atPath: raiz.path) else { throw EntradaEstudioError.sinAlmacenamiento }
                let id = UUID().uuidString
                let carpeta = raiz.appendingPathComponent("entradas/\(id)", isDirectory: true)
                try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
                let destino = carpeta.appendingPathComponent("audio.wav")
                do {
                    try PistaAcompanamiento.convertir(url, en: destino)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
                    let bytes = try destino.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    return EntradaImagenEstudio(id: id, ruta: destino.path, nombre: url.lastPathComponent,
                                                bytes: bytes, mime: "audio/wav", desdeGaleria: false)
                } catch {
                    try? FileManager.default.removeItem(at: carpeta)
                    throw error
                }
            }.value
            if modoMusica == .acompanamiento { entradaAudioMusica = pista }
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
    }

    func copiarEntradaAudio(_ url: URL) throws -> EntradaImagenEstudio {
        guard GaleriaGeneraciones.preparar(raizGaleria) else { throw EntradaEstudioError.sinAlmacenamiento }
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (atributos[.type] as? FileAttributeType) == .typeRegular else {
            throw EntradaEstudioError.archivoNoRegular
        }
        let bytes = (atributos[.size] as? NSNumber)?.intValue ?? 0
        guard bytes > 0 else { throw EntradaEstudioError.archivoNoRegular }
        guard Int64(bytes) <= PlanVoz.maxTamanoAudio else { throw EntradaEstudioError.demasiadoGrande }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cabecera = Data((try? handle.read(upToCount: 12)) ?? Data())
        guard let mime = FirmaImagenEntrada.mimeAudio(cabecera),
              FirmaImagenEntrada.extensionAudioValida(url) else {
            throw EntradaEstudioError.firmaNoReconocida
        }
        let id = UUID().uuidString
        let carpeta = raizGaleria.appendingPathComponent("entradas/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let extensionMime = mime == "audio/flac" ? "flac" : (mime == "audio/mpeg" ? "mp3" : "wav")
        let destino = carpeta.appendingPathComponent("audio.\(extensionMime)")
        try FileManager.default.copyItem(at: url, to: destino)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
        return EntradaImagenEstudio(id: id, ruta: destino.path, nombre: url.lastPathComponent,
                                    bytes: bytes, mime: mime, desdeGaleria: false)
    }

    func generarMusica() async {
        if colaEstudioCargada {
            await encolarGeneracionEstudio(lote: 1)
            return
        }
        guard motivoBloqueoMusica == nil, let plantillaMusica else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        do {
            let parametros = try parametrosMusica().limitados(a: plantillaMusica.parametros)
            var entradas: [EntradaImagenGenerar] = []
            if let audio = entradaAudioMusica {
                entradas.append(EntradaImagenGenerar(rol: "audio", ruta: audio.ruta))
            }
            var componentes: ComponentesGenerar?
            if let exigido = plantillaMusica.componentes?["codificador_audio"],
               let recursos,
               let candidato = PlanEstudio.candidatosComponente("codificador_audio",
                                                                 plantilla: plantillaMusica,
                                                                 en: recursos).first {
                componentes = ComponentesGenerar(codificadorAudio: ComponenteGenerar(
                    id: candidato.id, sha256: candidato.sha256))
                _ = exigido
            }
            let promptFinal = promptEfectivo(para: .musica)
            let semillaEnviada = semillaMusicaFija ? semillaMusica : nil
            let entrada = EntradaGenerar(
                tipo: .musica, modo: modoMusica, motorId: plantillaMusica.motor,
                plantilla: PlantillaGenerar(id: plantillaMusica.id, version: plantillaMusica.version),
                modelo: modeloMusica.map { ModeloGenerar(id: $0.id, sha256: $0.sha256, revision: $0.revision) },
                prompt: promptFinal, letra: letraMusicaEfectiva,
                parametros: parametros, entradas: entradas, componentes: componentes,
                efimero: !guardarSiempreAutomaticamente)
            let r = try await cliente.generar(entrada)
            guard let jobId = r.jobId else { errorEnvio = TextosZona02a.t("zona02a.almacenestudiomusicaswift.002"); return }
            registrarHistorialGeneracion(modalidad: .musica, semillaEnviada: semillaEnviada, jobId: jobId)
            alRegistrarUso?(modeloMusica.flatMap { IdentidadModeloRecomendados.repo(de: $0) }, ModalidadBrida.musica.rawValue)
            var nuevo = TrabajoEstudio(jobId: jobId, estado: r.estado, paso: TextosZona02a.t("zona02a.almacenestudiomusicaswift.010"),
                                     hechos: r.progreso?.hechos, total: r.progreso?.total,
                                     vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                                     error: nil, cancelable: r.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.modalidad = .musica
            if modoMusica == .acompanamiento { nuevo.pista = entradaAudioMusica?.ruta }
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }


}
