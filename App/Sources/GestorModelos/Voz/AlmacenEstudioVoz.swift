//
//  AlmacenEstudioVoz.swift — estado de la pestaña Voz del Estudio
//
//  La pestaña no lanza nada al abrirse: solo lee `generar-recursos` y la
//  galería local. El micrófono se pide SOLO al pulsar «Grabar»; si macOS lo
//  deniega se explica cómo activarlo y no se captura audio. Los archivos de
//  entrada se copian bajo la biblioteca con permiso 0600 y se borran al terminar.
//

import AVFoundation
import AppKit
import Foundation
import GestorModelosCore
import Observation

nonisolated struct ArchivoAudioVozState: Equatable, Sendable {
    let id: String
    let ruta: String
    let nombre: String
    let bytes: Int64
    let formato: PlanVoz.FormatoAudio
    let desdeGaleria: Bool
    /// Ruta efímera creada por la app; se borra al terminar el trabajo.
    let temporal: Bool
}

nonisolated struct TrabajoVozState: Equatable, Sendable {
    let jobId: String
    var estado: String
    var paso: String?
    var hechos: Int?
    var total: Int?
    var salidas: [String]
    var aplazado: String?
    var error: String?
    var cancelable: Bool = false
    var metricas: MetricasVoz?
    var efimero = false
    var guardada = false
    var descartada = false
    var efimeraHuella: String?
    var espera: EsperaGenerar?

    var terminado: Bool { esEstadoTerminal(estado) }
}

@Observable
@MainActor
final class AlmacenEstudioVoz {
    static let compartido = AlmacenEstudioVoz()
    private static var mensajeErrorBorradoTemporal: String {
        TextosZona02d.t("voz.almacen.brida-no-pudo-eliminar-una-entrada")
    }

    enum Carga: Equatable { case sinLeer, cargando, listo, error(String) }

    let cliente: BackendCliente
    @ObservationIgnored @RutaDeBrida var raizGaleria: URL
    let estilos: AlmacenEstilosEstudio
    private let firmador: any FirmadorConfirmacionesBrida
    /// Pausa entre lecturas del sondeo. Las pruebas la sustituyen para avanzar
    /// el observador por evento en lugar de por reloj.
    private let pausaSondeo: @Sendable () async -> Void
    private let leerVocesDelMac: @Sendable () async -> [VozDelMac.Voz]
    private let sintetizarVozDelMac: VozDelMac.Sintetizar

    init(cliente: BackendCliente = BackendCliente(),
         raizGaleria: URL = GaleriaGeneraciones.raiz,
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         estilos: AlmacenEstilosEstudio = .compartido,
         pausaSondeo: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(800)) },
         leerVocesDelMac: @escaping @Sendable () async -> [VozDelMac.Voz] = { await VozDelMac.instaladas() },
         sintetizarVozDelMac: @escaping VozDelMac.Sintetizar = { try await VozDelMac.sintetizar($0, voz: $1, en: $2) }) {
        self.cliente = cliente
        _raizGaleria = RutaDeBrida(raizGaleria)
        self.firmador = firmador
        self.estilos = estilos
        self.pausaSondeo = pausaSondeo
        self.leerVocesDelMac = leerVocesDelMac
        self.sintetizarVozDelMac = sintetizarVozDelMac
    }

    var carga: Carga = .sinLeer
    var recursos: RespuestaRecursosVoz?
    private var vocesDelMac: [VozDelMac.Voz] = []
    /// La última voz del Mac sin guardar. Guardar y descartar los hace la app: el servicio
    /// local no conoce este motor.
    private var efimeraDelMac: VozDelMac.Generacion?
    var modo: String = "tts"
    var plantillaId: String = ""
    var modeloId: String = ""
    var prompt: String = ""
    var instrucciones: String = ""
    var parametros = ParametrosVoz()
    var semillaFija = false
    var semilla: Int = 0
    var consentimiento: ConsentimientoVoz?
    var textoReferencia: String = ""
    var archivo: ArchivoAudioVozState?
    var errorArchivo: String?
    var archivoPorConfirmar: URL?
    /// Conversión: voz de origen y referencia son dos entradas distintas.
    var archivoReferencia: ArchivoAudioVozState?
    var errorArchivoReferencia: String?
    var archivoPorConfirmarReferencia: URL?

    /// Grabación de micrófono: permiso y captura solo bajo demanda.
    var grabando = false
    /// macOS está preguntando por el micrófono: un segundo clic no abre otra grabación.
    private(set) var pidiendoMicrofono = false
    @ObservationIgnored var hayMicrofono: @MainActor () -> Bool = { MicrofonoDelMac.hay }
    @ObservationIgnored var pedirMicrofono: @MainActor () async -> Bool = {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
        }
    }
    var permisoMicDenegado = false
    var avisoMic: String?
    var duracionGrabacion: Double = 0

    var trabajo: TrabajoVozState? {
        didSet {
            // Lo elegido antes no puede tapar lo que se acaba de pedir, ni el error de otra creación salir en esta.
            guard let trabajo, trabajo.jobId != oldValue?.jobId else { return }
            seleccionGaleria = nil
            errorGestionEfimera = nil
        }
    }
    var enviando = false
    var errorEnvio: String?
    var guardarSiempreAutomaticamente = false
    var gestionEfimeraId: String?
    var errorGestionEfimera: String?
    var galeria: [EntradaVozGaleria] = []
    var seleccionGaleria: String?
    var transcripcionMostrada: String?

    private(set) var observador: Task<Void, Never>?
    @ObservationIgnored let presencia = PresenciaDeVista()
    @ObservationIgnored let lectura = LecturaCompartida()
    private var grabadora: AVAudioRecorder?
    private var tareaGrabacion: Task<Void, Never>?
    /// Acceso security-scoped de los archivos elegidos con `fileImporter`.
    private var accesoArchivoActivo = false
    private var accesoReferenciaActivo = false
    private var rutasTemporales: Set<String> = []
    private var limpiezaTemporalesPendiente = false
    private var escenarioCaptura: String?

    // MARK: - Derivados

    var modos: [String] { recursos.map { PlanVoz.modos($0) } ?? [] }
    var plantillas: [PlantillaVoz] {
        guard let recursos else { return [] }
        return PlanVoz.plantillas(recursos, modo: modo)
    }
    var plantilla: PlantillaVoz? { plantillas.first { $0.id == plantillaId } ?? plantillaInicial }
    private var plantillaInicial: PlantillaVoz? {
        recursos.flatMap { PlanVoz.plantillaInicial($0, modo: modo) }
    }
    var modelos: [RecursoVoz] {
        guard let recursos, let plantilla else { return [] }
        return PlanVoz.modelos(recursos, plantilla: plantilla)
    }
    var modelo: RecursoVoz? { modelos.first { $0.id == modeloId } ?? modeloInicial }
    private var modeloInicial: RecursoVoz? {
        recursos.flatMap { PlanVoz.modeloInicial($0, modo: modo, de: modelos) }
    }
    var voces: [String] {
        guard let plantilla else { return [] }
        if usaVozDelMac {
            return VozDelMac.voces(vocesDelMac, idioma: parametros.texto("idioma") ?? "").map(\.id)
        }
        return PlanVoz.voces(plantilla: plantilla, modelo: modelo)
    }
    var usaVozDelMac: Bool { plantilla?.motor == VozDelMac.motorId }

    /// Nombre de una voz en el menú. Los modelos ya publican el suyo; las de macOS llegan con un
    /// identificador interno.
    func tituloVoz(_ id: String) -> String {
        guard let voz = vocesDelMac.first(where: { $0.id == id }) else { return id }
        return switch voz.calidad {
        case .normal: voz.nombre
        case .mejorada: TextosZona02d.t("voz.mac.mejorada", voz.nombre)
        case .premium: TextosZona02d.t("voz.mac.premium", voz.nombre)
        }
    }
    var idiomas: [String] {
        guard let plantilla else { return [] }
        return PlanVoz.idiomas(plantilla: plantilla, modelo: modelo)
    }
    var limiteAudio: Int64 { recursos?.limites?.entradaBytesMax ?? PlanVoz.maxTamanoAudio }

    /// Publicar una plantilla no significa poder ejecutarla: el motor tiene que
    /// estar instalado y, si la plantilla lo pide, el modelo tiene que existir.
    var motivoMotor: String? {
        guard let plantilla, let recursos else { return TextosZona02d.t("voz.almacen.esperando-al-inventario-de-generacion") }
        let instalado = recursos.motores[plantilla.motor]?.instalado ?? false
        if !instalado {
            return TextosZona02d.t("voz.almacen.el-servicio-local-publica-esta-plantilla", "\(nombreMotor(plantilla))")
        }
        if plantilla.requiereModelo, modelo == nil {
            return TextosZona02d.t("voz.almacen.falta-el-modelo-de-esta-plantilla", "\(NombreAlmacenamiento.actual.en)")
        }
        return nil
    }

    /// Lo que instala la puesta en marcha para el modo elegido, si ninguna de sus plantillas puede usarse todavía.
    /// Con otra que sí funciona, lo que falta es el motor de esta y se instala aparte.
    var capacidadPorInstalar: CapacidadBrida? {
        guard let recursos, let capacidad = CapacidadBrida(rawValue: modo) else { return nil }
        let algunaSirve = PlanVoz.plantillas(recursos, modo: modo).contains {
            recursos.motores[$0.motor]?.instalado == true && !PlanVoz.modelos(recursos, plantilla: $0).isEmpty
        }
        return algunaSirve ? nil : capacidad
    }

    /// Identificador del motor que la plantilla necesita y no está instalado; `nil` si ya está (o no hay plantilla).
    /// La vista lo usa para ofrecer «Instalar» con el flujo de `motor instalar` existente, sin crear otra pantalla.
    var motorFaltante: String? {
        guard let plantilla, let recursos else { return nil }
        return (recursos.motores[plantilla.motor]?.instalado ?? false) ? nil : plantilla.motor
    }

    /// Comparación medida de STT. Solo se pinta si el backend la dio como «medido».
    var comparativa: ComparativaSTTVoz? { recursos?.comparativaStt }

    /// Comparación legible, una línea por dato; `nil` si no hay medidas (nunca se inventan cifras). Una
    /// medición «historica» empieza diciendo que no es vigente y qué cambió.
    var textoComparativa: String? {
        guard let c = comparativa, c.medido || c.historica,
              let p = c.motores["parakeet"], let w = c.motores["whisper"],
              let werP = p.wer, let werW = w.wer else { return nil }
        func linea(_ nombre: String, _ medida: MedidaSTTVoz, _ wer: Double) -> String {
            let version = medida.version.map { " \($0)" } ?? ""
            let error = FormatoNumeros.decimal(wer * 100, fraccion: 1...1)
            let rtf = medida.factorTiempoReal.map { FormatoNumeros.decimal($0, fraccion: 0...2) + "×" } ?? TextosZona02d.t("comun.sin-dato-minuscula")
            return TextosZona02d.t("voz.almacen.tasa-de-error-wer-tiempo-real", "\(nombre)", "\(version)", "\(error)", "\(rtf)")
        }
        let cifras = [linea("Parakeet MLX", p, werP), linea("Whisper MLX", w, werW)]
        let fecha = FormatoNumeros.fecha(texto: c.fecha)
        guard c.historica else { return (cifras + [TextosZona02d.t("voz.almacen.medido", "\(fecha)")]).joined(separator: "\n") }
        let cambios = c.cambios.isEmpty ? TextosZona02d.t("voz.almacen.los-motores-instalados-ya-no-coinciden") : c.cambios.joined(separator: "; ")
        return ([TextosZona02d.t("voz.almacen.medicion-historica-no-vigente", "\(fecha)"), TextosZona02d.t("voz.almacen.texto", "\(cambios)")] + cifras).joined(separator: "\n")
    }

    /// El selector «Motor» aparece donde hay más de una forma de hacer lo mismo.
    var muestraSelectorMotor: Bool { ["stt", "tts"].contains(modo) && plantillas.count > 1 }

    /// Cómo se llama el modelo de la plantilla, igual que al instalarlo.
    func tituloPlantilla(_ p: PlantillaVoz) -> String {
        p.modeloOficial?.nombre ?? p.nombre.flatMap { $0.isEmpty ? nil : $0 }
            ?? NombreModelo.motorPresentable(p.motor) ?? TextosZona02d.t("voz.almacen.otro-motor-de-voz")
    }

    func nombreMotor(_ p: PlantillaVoz) -> String {
        if let nombre = p.nombre, !nombre.isEmpty { return nombre }
        switch p.motor {
        case "seed-vc": return TextosZona02d.t("voz.almacen.motor-conversion")
        case "mlx-audio": return TextosZona02d.t("voz.almacen.motor-audio")
        case "parakeet-mlx": return TextosZona02d.t("voz.almacen.motor-transcripcion-parakeet")
        default: return TextosZona02d.t("voz.almacen.el-motor-correspondiente")
        }
    }

    var esTiempoReal: Bool { modo == "realtime" }

    /// Estado, acción y métrica por subtipo. La métrica sale del último trabajo
    /// terminado de ese mismo modo; sin medida propia se dice «sin dato».
    var resumenSubtipos: [EstadoSubtipoVoz] {
        guard let recursos else { return [] }
        var metricas: [String: MetricasVoz] = [:]
        if let trabajo, trabajo.estado == "completado", let medida = trabajo.metricas {
            metricas[modo] = medida
        }
        return PlanVoz.resumenSubtipos(recursos, metricasPorModo: metricas)
    }

    /// El tiempo real se inicia desde su propio panel.
    var motivoTiempoReal: String {
        TextosZona02d.t("voz.almacen.usa-iniciar-en-el-panel-de")
    }

    var motivoConversion: String? {
        guard modo == "conversion" else { return nil }
        return motivoMotor ?? TextosZona02d.t("voz.almacen.conversion-disponible-prepara-la-voz-de")
    }

    /// Texto visible de la barra de «Generar». La forma corta solo aparece cuando el
    /// inventario está listo y lo que falta es el motor o el modelo; carga, tiempo real
    /// y el resto de causas se muestran tal cual.
    var textoBarraBloqueo: String? {
        guard let motivo = motivoBloqueo else { return nil }
        let faltaMotorOModelo = carga == .listo && modelos.isEmpty && motivo == motivoMotor
        return faltaMotorOModelo ? TextosZona02d.t("voz.almacen.falta-el-motor-o-el-modelo") : motivo
    }

    /// Motivo concreto por el que «Generar» está desactivado; `nil` si se puede.
    var motivoBloqueo: String? {
        if ModoSeguro.activoGlobal { return ModoSeguro.motivoBloqueo() }
        if esTiempoReal { return motivoTiempoReal }
        if let m = motivoMotor { return m }
        guard let plantilla else { return TextosZona02d.t("voz.almacen.elige-un-modo-y-una-plantilla") }
        if plantilla.requierePrompt && PlanVoz.sanear(prompt).isEmpty { return TextosZona02d.t("voz.almacen.escribe-el-texto-que-debe-decir") }
        let unaSolaEntrada = plantilla.entradasRequeridas.count == 1
        for rol in plantilla.entradasRequeridas {
            let usaReferencia = rol == "referencia" && !unaSolaEntrada
            let falta = usaReferencia ? archivoReferencia == nil : archivo == nil
            if falta {
                return rol == "referencia"
                    ? TextosZona02d.t("voz.almacen.elige-referencia-tres-segundos")
                    : TextosZona02d.t("voz.almacen.elige-el-audio-que-quieres-transcribir")
            }
        }
        if let errorArchivoReferencia { return errorArchivoReferencia }
        if plantilla.requiereTextoReferencia && PlanVoz.sanear(textoReferencia).isEmpty {
            return TextosZona02d.t("voz.almacen.escribe-la-transcripcion-exacta-de-la")
        }
        if plantilla.requiereConsentimiento && consentimiento == nil {
            return TextosZona02d.t("voz.almacen.confirma-que-la-voz-es-tuya")
        }
        if let errorArchivo { return errorArchivo }
        if let trabajo, !trabajo.terminado { return TextosZona02d.t("voz.almacen.ya-hay-una-generacion-en-curso") }
        if enviando { return TextosZona02d.t("estudio.musica.enviando") }
        return nil
    }

    var entradaGaleriaSeleccionada: EntradaVozGaleria? {
        guard let seleccionGaleria else { return nil }
        return galeria.first { $0.id == seleccionGaleria }
    }

    // MARK: - Lecturas

    func cargar(forzar: Bool = false) async {
        if !forzar, carga == .listo { return }
        if !forzar, carga == .cargando { return await lectura.esperar() }
        carga = .cargando
        await lectura.lanzar { [self] in await leerInventario() }
    }

    private func leerInventario() async {
        do {
#if !BRIDA_SIN_CAPTURAS
            if let semilla = SemillaCapturaVoz.recursos() {
                if SemillaCapturaVoz.demoraCarga() { try await Task.sleep(for: .seconds(60)) }
                recursos = semilla
            } else {
                recursos = try await cliente.recursosVoz()
            }
#else
            recursos = try await cliente.recursosVoz()
#endif
            vocesDelMac = VozDelMac.ordenadas(await leerVocesDelMac(), idioma: VozDelMac.idiomaPreferido(
                app: TextosBrida.idiomaVigente))
            recursos = recursos.map { VozDelMac.añadir(vocesDelMac, a: $0) }
            carga = .listo
            if plantillaId.isEmpty, let inicial = plantillaInicial { plantillaId = inicial.id }
            if modeloId.isEmpty, let primero = modeloInicial { modeloId = primero.id }
            sincronizarParametros()
        } catch {
            carga = .error(Self.texto(error))
        }
        leerGaleria()
        await VozDelMac.retirarCaducadas(raiz: raizGaleria)
        await medidas.leer(["audio_voz"], raiz: raizGaleria)
    }

    /// Cuánto tardará en leer lo escrito. Transcribir y convertir dependen de lo que dura el audio: no se dice.
    var tiempoPrevisto: String? {
        let caracteres = prompt.trimmingCharacters(in: .whitespacesAndNewlines).count
        guard caracteres > 0, ["tts", "clonacion"].contains(modo), let plantilla, let modelo else { return nil }
        return medidas.previsto(PeticionMedible(plantilla: plantilla.id, modelo: modelo.id, pasos: nil,
                                                volumen: Double(caracteres), medida: nil))
    }

    func leerGaleria() {
        galeria = GaleriaGeneracionesVoz.leer(raiz: raizGaleria)
        galeriaLeida = true
    }

    private var galeriaLeida = false
    let medidas = MedidasEstudio()

    // MARK: - Edición

    func elegir(modo nuevo: String) {
        guard modos.contains(nuevo) || nuevo == "realtime" || nuevo == "conversion" else { return }
        modo = nuevo
        plantillaId = plantillaInicial?.id ?? ""
        modeloId = modeloInicial?.id ?? ""
        errorArchivo = nil
        archivoPorConfirmar = nil
        errorArchivoReferencia = nil
        archivoPorConfirmarReferencia = nil
        if nuevo == "conversion" {
            archivoReferencia = nil
        }
        if nuevo == "stt" || nuevo == "conversion" { textoReferencia = "" }
        if nuevo != "clonacion" { consentimiento = nil }
        sincronizarParametros()
    }

    func elegir(plantilla id: String) {
        plantillaId = id
        modeloId = modeloInicial?.id ?? ""
        if plantilla?.requiereConsentimiento != true { consentimiento = nil }
        sincronizarParametros()
    }

    func elegir(modelo id: String) {
        modeloId = id
        sincronizarParametros()
    }

    /// Los controles arrancan siempre en los `defecto` de la plantilla y en los
    /// valores publicados por el modelo. Solo se conserva la semilla que la
    /// persona fijó explícitamente.
    func sincronizarParametros() {
        guard let plantilla else { return }
        parametros = PlanVoz.inicial(plantilla: plantilla, modelo: modelo)
        if plantilla.parametros["seed"] == nil { semillaFija = false }
    }

    /// Genera una nueva semilla distinta de la anterior y la fija para poder repetirla.
    func aleatorizarSemilla() {
        var candidata = Int.random(in: 0..<Int(UInt32.max))
        if candidata == semilla {
            candidata = (semilla + 1) % Int(UInt32.max)
        }
        semilla = candidata
        semillaFija = true
    }

    func tirarDado() {
        aleatorizarSemilla()
    }

    func poner(_ valor: Double, parametro clave: String) {
        guard let regla = plantilla?.parametros[clave], let ajustado = PlanVoz.ajustar(valor, regla) else { return }
        parametros.valores[clave] = .numero(ajustado)
    }

    func poner(_ valor: String, parametro clave: String) {
        guard let regla = plantilla?.parametros[clave] else { return }
        let permitidos = clave == "voz" ? voces : clave == "idioma" ? idiomas : regla.valores
        guard permitidos.isEmpty || permitidos.contains(valor) else { return }
        parametros.valores[clave] = .texto(valor)
        // Cada voz del Mac habla un solo idioma: al cambiarlo se elige la mejor de ese.
        if usaVozDelMac, clave == "idioma", let primera = voces.first,
           !voces.contains(parametros.texto("voz") ?? "") {
            parametros.valores["voz"] = .texto(primera)
        }
    }

    func usar(archivo url: URL, referencia: Bool = false) {
        // El URL devuelto por `fileImporter` es security-scoped: hay que abrirlo
        // aquí y cerrarlo cuando se copie, se cancele o se salga de la vista.
        let activo = url.startAccessingSecurityScopedResource()
        if referencia {
            liberarAcceso(referencia: true)
            accesoReferenciaActivo = activo
            archivoPorConfirmarReferencia = url
            errorArchivoReferencia = nil
        } else {
            liberarAcceso(referencia: false)
            accesoArchivoActivo = activo
            archivoPorConfirmar = url
            errorArchivo = nil
        }
    }

    func cancelarArchivo(referencia: Bool = false) {
        liberarAcceso(referencia: referencia)
        if referencia { archivoPorConfirmarReferencia = nil }
        else { archivoPorConfirmar = nil }
    }

    private func liberarAcceso(referencia: Bool) {
        let url = referencia ? archivoPorConfirmarReferencia : archivoPorConfirmar
        let activo = referencia ? accesoReferenciaActivo : accesoArchivoActivo
        if activo, let url { url.stopAccessingSecurityScopedResource() }
        if referencia { accesoReferenciaActivo = false } else { accesoArchivoActivo = false }
    }

    /// Copia bajo `generaciones/entradas/<id>/` con 0600. Comprueba extensión,
    /// firma real y tamaño antes de copiar; nunca sigue enlaces simbólicos.
    func confirmarArchivo(referencia: Bool = false) {
        let url = referencia ? archivoPorConfirmarReferencia : archivoPorConfirmar
        guard let url else { return }
        defer { liberarAcceso(referencia: referencia) }
        do {
            let copiado = try copiarEntrada(url)
            if referencia {
                archivoReferencia = copiado
                errorArchivoReferencia = nil
            } else {
                archivo = copiado
                errorArchivo = nil
                transcripcionMostrada = nil
            }
        } catch {
            if referencia { errorArchivoReferencia = ErrorLegible.causa(error) }
            else { errorArchivo = ErrorLegible.causa(error) }
        }
        if referencia { archivoPorConfirmarReferencia = nil }
        else { archivoPorConfirmar = nil }
    }

    func usarDeGaleria(_ entrada: EntradaVozGaleria) {
        guard let url = entrada.audio ?? entrada.transcripcion else { return }
        guard let formato = PlanVoz.FormatoAudio.desdeExtension(url),
              let bytes = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return }
        archivo = ArchivoAudioVozState(id: entrada.id, ruta: url.path, nombre: url.lastPathComponent,
                                       bytes: bytes.int64Value, formato: formato, desdeGaleria: true, temporal: false)
        errorArchivo = nil
        if let transcripcion = entrada.transcripcion {
            transcripcionMostrada = PlanVoz.textoTranscripcion(transcripcion)
        }
        seleccionGaleria = entrada.id
    }

    /// Valida tamaño, tipo real por firma y enlaces simbólicos **antes** de leer
    /// el archivo. Solo abre los primeros 12 bytes con `FileHandle`.
    nonisolated static func validarAudio(_ url: URL, limite: Int64) throws ->
        (bytes: Int64, firma: PlanVoz.FormatoAudio) {
        let valores = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .fileResourceTypeKey])
        guard valores.isSymbolicLink != true, valores.fileResourceType == .regular else {
            throw EntradaVozError.noRegular
        }
        let bytes = Int64(valores.fileSize ?? 0)
        guard bytes > 0 else { throw EntradaVozError.noRegular }
        guard bytes <= limite else { throw EntradaVozError.motivo(TextosZona02d.t("voz.almacen.supera-el-limite-de-bytes", "\(limite)")) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cabecera = try handle.read(upToCount: 12) ?? Data()
        guard let firma = PlanVoz.FormatoAudio.detectar(cabecera) else { throw EntradaVozError.firma }
        if let motivo = PlanVoz.motivoArchivo(url, bytes: bytes, firma: firma, limite: limite) {
            throw EntradaVozError.motivo(motivo)
        }
        return (bytes, firma)
    }

    private func copiarEntrada(_ url: URL) throws -> ArchivoAudioVozState {
        guard GaleriaGeneraciones.preparar(raizGaleria) else { throw EntradaVozError.sinAlmacenamiento }
        let validado = try Self.validarAudio(url, limite: limiteAudio)
        let bytes = validado.bytes
        let firma = validado.firma
        let id = UUID().uuidString
        let carpeta = raizGaleria.appendingPathComponent("entradas/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let destino = carpeta.appendingPathComponent("entrada.\(firma.sufijo)")
        // Escritura por trozos y renombrado final: nunca se carga el archivo
        // entero en memoria ni queda un fichero a medias con el nombre final.
        let temporal = destino.appendingPathExtension("parcial")
        let entrada = try FileHandle(forReadingFrom: url)
        FileManager.default.createFile(atPath: temporal.path, contents: nil)
        let salida = try FileHandle(forWritingTo: temporal)
        defer { try? entrada.close(); try? salida.close() }
        var restante = bytes
        let trozoMaximo: Int64 = 64 * 1024
        while restante > 0 {
            let pedido = Int(min(restante, trozoMaximo))
            guard let trozo = try entrada.read(upToCount: pedido), !trozo.isEmpty else {
                try? FileManager.default.removeItem(at: temporal)
                throw EntradaVozError.noRegular
            }
            try salida.write(contentsOf: trozo)
            restante -= Int64(trozo.count)
        }
        try salida.synchronize()
        try? entrada.close()
        try? salida.close()
        try FileManager.default.moveItem(at: temporal, to: destino)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
        rutasTemporales.insert(destino.path)
        return ArchivoAudioVozState(id: id, ruta: destino.path, nombre: url.lastPathComponent,
                                    bytes: bytes, formato: firma, desdeGaleria: false, temporal: true)
    }

    func borrarTemporales() {
        var fallidas = Set<String>()
        for ruta in rutasTemporales {
            let url = URL(fileURLWithPath: ruta)
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                if FileManager.default.fileExists(atPath: url.path) {
                    fallidas.insert(ruta)
                    continue
                }
            } catch {
                fallidas.insert(ruta)
                continue
            }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        let borradas = rutasTemporales.subtracting(fallidas)
        rutasTemporales = fallidas
        limpiezaTemporalesPendiente = !fallidas.isEmpty
        if let archivo, archivo.temporal, borradas.contains(archivo.ruta) {
            self.archivo = nil
            errorArchivo = nil
            transcripcionMostrada = nil
        }
        if let archivoReferencia, archivoReferencia.temporal, borradas.contains(archivoReferencia.ruta) {
            self.archivoReferencia = nil
            errorArchivoReferencia = nil
        }
        if !fallidas.isEmpty {
            errorArchivo = Self.mensajeErrorBorradoTemporal
            if let archivoReferencia, archivoReferencia.temporal,
               fallidas.contains(archivoReferencia.ruta) {
                errorArchivoReferencia = Self.mensajeErrorBorradoTemporal
            }
        } else {
            if errorArchivo == Self.mensajeErrorBorradoTemporal { errorArchivo = nil }
            if errorArchivoReferencia == Self.mensajeErrorBorradoTemporal {
                errorArchivoReferencia = nil
            }
        }
    }

    // MARK: - Micrófono (solo al pulsar Grabar)

    /// `requestAccess` dispara el aviso del sistema con `NSMicrophoneUsageDescription`.
    /// Ninguna llamada a esta función ocurre al abrir la pestaña.
    func grabar() async {
        guard !grabando, !pidiendoMicrofono else { return }
        pidiendoMicrofono = true
        defer { pidiendoMicrofono = false }
        guard hayMicrofono() else {
            avisoMic = MicrofonoDelMac.aviso
            return
        }
        let concedido = await pedirMicrofono()
        guard concedido else {
            permisoMicDenegado = true
            avisoMic = TextosZona02d.t("voz.almacen.el-microfono-esta-denegado-activalo-en")
            return
        }
        permisoMicDenegado = false
        avisoMic = nil
        do {
            let id = UUID().uuidString
            let carpeta = raizGaleria.appendingPathComponent("entradas/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let url = carpeta.appendingPathComponent("grabacion.wav")
            let ajustes: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: ajustes)
            recorder.isMeteringEnabled = true
            recorder.record()
            grabadora = recorder
            grabando = true
            duracionGrabacion = 0
            rutasTemporales.insert(url.path)
            let inicio = Date()
            tareaGrabacion = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, !Task.isCancelled, let recorder = self.grabadora else { return }
                    let transcurrido = Date().timeIntervalSince(inicio)
                    await MainActor.run { self.duracionGrabacion = transcurrido }
                    if !recorder.isRecording || transcurrido >= 120 { break }
                }
                await self?.finalizarGrabacion()
            }
        } catch {
            avisoMic = TextosZona02d.t("voz.almacen.no-se-pudo-iniciar-la-grabacion", "\(ErrorLegible.causaEnFrase(error))")
        }
    }

    /// Volumen del micrófono ahora mismo, de 0 a 1; `nil` si no se está grabando.
    func nivelGrabacion() -> Double? {
        guard let grabadora, grabadora.isRecording else { return nil }
        grabadora.updateMeters()
        return Self.nivel(decibelios: grabadora.averagePower(forChannel: 0))
    }

    /// Entre −50 dB, una sala en silencio, y −8 dB, hablar cerca.
    static func nivel(decibelios: Float) -> Double {
        guard decibelios.isFinite else { return 0 }
        return Double(min(1, max(0, (decibelios + 50) / 42)))
    }

    func detenerGrabacion() async {
        tareaGrabacion?.cancel()
        tareaGrabacion = nil
        await finalizarGrabacion()
    }

    @MainActor
    private func finalizarGrabacion() async {
        guard grabando else { return }
        let url = grabadora?.url
        grabadora?.stop()
        grabadora = nil
        grabando = false
        tareaGrabacion = nil
        if let url { adoptarGrabacion(url) }
    }

    /// Lo que se acaba de grabar es la entrada, aunque ya hubiera otro archivo elegido u otra grabación.
    func adoptarGrabacion(_ url: URL) {
        guard let bytes = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return }
        PermisosBrida.restringir(url, a: 0o600, motivo: "grabación temporal de voz")
        archivo = ArchivoAudioVozState(id: UUID().uuidString, ruta: url.path, nombre: "grabacion.wav",
                                       bytes: bytes.int64Value, formato: .wav, desdeGaleria: false, temporal: true)
    }

    // MARK: - Generar y observar

    /// Llamado al arrancar un trabajo de voz, con el repo del modelo (nil si no
    /// lo tiene) y la clave de la modalidad. Lo inyecta la app.
    var alRegistrarUso: ((String?, String) -> Void)?

    func generar() async {
        guard motivoBloqueo == nil, plantilla != nil,
              let entrada = entradaActual(efimero: !guardarSiempreAutomaticamente) else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        if usaVozDelMac {
            await generarConVozDelMac(entrada)
            return
        }
        do {
            let r = try await cliente.generarVoz(entrada)
            guard let jobId = r.jobId else {
                errorEnvio = TextosZona02d.t("voz.almacen.el-trabajo-no-se-pudo-crear")
                if limpiezaTemporalesPendiente { borrarTemporales() }
                return
            }
            registrarHistorial(estilos: estilos)
            alRegistrarUso?(modelo?.id, ModalidadBrida.audioVoz.rawValue)
            var nuevo = TrabajoVozState(jobId: jobId, estado: r.estado, paso: TextosZona02d.t("voz.en-cola"),
                                      hechos: nil, total: nil, salidas: [], aplazado: nil,
                                      error: nil, metricas: nil)
            nuevo.efimero = entrada.efimero
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
            if limpiezaTemporalesPendiente { borrarTemporales() }
        }
    }

    /// La voz del Mac tarda unos segundos: no pasa por la cola. Respeta «Guardar siempre» como
    /// los demás motores: sin él, la salida queda efímera hasta que la persona la guarde.
    private func generarConVozDelMac(_ entrada: EntradaVozGenerar) async {
        do {
            let generacion = try await VozDelMac.generar(entrada, raiz: raizGaleria,
                                                         sintetizar: sintetizarVozDelMac)
            registrarHistorial(estilos: estilos)
            alRegistrarUso?(nil, ModalidadBrida.audioVoz.rawValue)
            trabajo = TrabajoVozState(jobId: generacion.jobId, estado: "completado", paso: nil,
                                      hechos: nil, total: nil, salidas: [generacion.audio.path],
                                      aplazado: nil, error: nil, metricas: generacion.metricas,
                                      efimero: entrada.efimero, guardada: !entrada.efimero,
                                      efimeraHuella: entrada.efimero ? generacion.huella : nil)
            efimeraDelMac = entrada.efimero ? generacion : nil
            leerGaleria()
            seleccionGaleria = galeria.first { $0.id == generacion.jobId }?.id
            await VozDelMac.retirarCaducadas(raiz: raizGaleria)
        } catch {
            errorEnvio = GaleriaGeneraciones.accesible(raizGaleria)
                ? ErrorLegible.causa(error) : ErrorLegible.causa(EntradaVozError.sinAlmacenamiento)
        }
    }

    /// Construye la entrada con las claves exactas de la plantilla. La casilla
    /// no basta: se envía el valor `propia`/`autorizada` que exige el backend.
    func entradaActual(efimero: Bool = true) -> EntradaVozGenerar? {
        guard let plantilla else { return nil }
        var archivos: [(rol: String, ruta: String)] = []
        let unaSolaEntrada = plantilla.entradasRequeridas.count == 1
        for rol in plantilla.entradasRequeridas {
            let usaReferencia = rol == "referencia" && !unaSolaEntrada
            let elegido = usaReferencia ? archivoReferencia : archivo
            guard let elegido else { return nil }
            archivos.append((rol: rol, ruta: elegido.ruta))
        }
        return PlanVoz.entrada(
            plantilla: plantilla, modelo: modelo, prompt: prompt,
            parametros: parametros, archivos: archivos,
            // Vacío significa «sin texto de referencia»: la plantilla lo rechaza si se envía
            // aunque no lo admita, y el campo arranca en "" (sin esto, Voz no generaba).
            textoReferencia: textoReferencia.isEmpty ? nil : textoReferencia,
            instrucciones: instrucciones,
            consentimiento: consentimiento, efimero: efimero
        )
    }

    func cancelar() async {
        guard let previo = trabajo, previo.estado != "cancelando" else { return }
        trabajo?.estado = "cancelando"
        errorEnvio = nil
        do {
            aplicar(try await cliente.cancelarVoz(jobId: previo.jobId))
        } catch {
            if trabajo?.jobId == previo.jobId { trabajo?.estado = previo.estado }
            errorEnvio = Self.texto(error)
        }
    }

    func gestionarEfimera(_ accion: AccionGeneracionEfimera,
                          confirmacion humana: ConfirmacionHumana) async {
        guard var t = trabajo, t.efimero, !t.guardada, !t.descartada,
              t.estado == "completado", let huella = t.efimeraHuella, !huella.isEmpty,
              !t.salidas.isEmpty,
              humana.autoriza(accion: accion.verboFirmable, huella: huella),
              gestionEfimeraId == nil else { return }
        gestionEfimeraId = t.jobId
        errorGestionEfimera = nil
        defer { gestionEfimeraId = nil }
        do {
            if let delMac = efimeraDelMac, delMac.jobId == t.jobId {
                switch accion {
                case .guardar:
                    t.salidas = [try VozDelMac.guardar(delMac, raiz: raizGaleria).path]
                    t.guardada = true
                case .descartar:
                    try VozDelMac.descartar(delMac, raiz: raizGaleria)
                    t.salidas = []
                    t.descartada = true
                }
                efimeraDelMac = nil
            } else {
                let firma = try await firmador.firmar(
                    accion: accion.verboFirmable, huella: huella, confirmacion: humana)
                let estado: EstadoGenerar
                switch accion {
                case .guardar:
                    estado = try await cliente.guardarGeneracionEfimera(jobId: t.jobId, huella: huella, firma: firma)
                case .descartar:
                    estado = try await cliente.descartarGeneracionEfimera(jobId: t.jobId, huella: huella, firma: firma)
                }
                aplicarEstadoEfimero(estado, en: &t)
            }
            trabajo = t
            leerGaleria()
            if accion == .guardar, let id = galeria.first(where: { $0.id == t.jobId })?.id {
                seleccionGaleria = id
            } else if accion == .descartar {
                seleccionGaleria = nil
            }
        } catch {
            errorGestionEfimera = Self.texto(error)
        }
    }

    private func aplicarEstadoEfimero(_ estado: EstadoGenerar, en t: inout TrabajoVozState) {
        t.estado = estado.estado.rawValue
        t.paso = estado.paso ?? t.paso
        t.espera = estado.espera
        t.salidas = estado.salidas.compactMap(\.ruta)
            .compactMap { GaleriaGeneraciones.dentro($0, raiz: raizGaleria)?.path }
        t.efimero = estado.efimero || t.efimero
        t.guardada = estado.guardada != nil
        t.descartada = estado.descartada != nil
        t.efimeraHuella = estado.efimeraHuella
        if estado.descartada != nil { t.salidas = [] }
    }

    func alAparecer() {
        guard let trabajo, !trabajo.terminado, observador == nil else { return }
        observar(trabajo.jobId)
    }

    /// Al abandonar la sección se sueltan micrófono, sondeo y permisos de
    /// archivos. Si un trabajo activo puede leer una entrada temporal, la
    /// conserva hasta el estado terminal y la elimina entonces.
    func alSalir() async {
        await detenerGrabacion()
        // Ha vuelto mientras se soltaba el micrófono: lo que hay abierto ya es suyo.
        guard !presencia.hay else { return }
        cancelarArchivo()
        cancelarArchivo(referencia: true)
        let trabajoActivo = enviando || (trabajo.map { !$0.terminado } ?? false)
        guard trabajoActivo, !rutasTemporales.isEmpty else {
            detenerObservador()
            borrarTemporales()
            return
        }
        limpiezaTemporalesPendiente = true
        if let trabajo, !trabajo.terminado {
            observar(trabajo.jobId)
        }
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    private func observar(_ jobId: String) {
        observador?.cancel()
        let pausa = pausaSondeo
        observador = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                await pausa()
                guard let self, !Task.isCancelled else { return }
                do {
                    let estado = try await self.cliente.estadoVoz(jobId: jobId)
                    fallos = 0
                    self.aplicar(estado)
                    if self.trabajo?.terminado ?? true { break }
                } catch {
                    fallos += 1
                    self.trabajo?.paso = TextosZona02d.t("voz.almacen.actualizando-estado")
                    if fallos >= 8 { break }
                }
            }
            self?.observador = nil
        }
    }

    func aplicar(_ estado: EstadoVoz) {
        guard var t = trabajo, estado.jobId == nil || estado.jobId == t.jobId else { return }
        t.estado = estado.estado
        t.paso = estado.paso ?? t.paso
        t.espera = estado.espera
        t.hechos = estado.progresoHechos
        t.total = estado.progresoTotal
        t.salidas = estado.salidas.compactMap { GaleriaGeneraciones.dentro($0, raiz: raizGaleria)?.path }
        t.aplazado = estado.aplazadoMotivo
        t.cancelable = estado.cancelable ?? false
        t.metricas = estado.metricas ?? t.metricas
        t.efimero = estado.efimero || t.efimero
        t.guardada = estado.guardada != nil
        t.descartada = estado.descartada != nil
        t.efimeraHuella = estado.efimeraHuella
        if estado.descartada != nil { t.salidas = [] }
        if let codigo = estado.errorCodigo, !t.terminado {
            t.error = TextosZona02d.t("voz.texto-2", "\(codigo)", "\(estado.errorMensaje ?? TextosZona02e.t("app.almacen-estudio-voz.error-motor"))")
        }
        let acabaDeTerminar = !(trabajo?.terminado ?? true) && t.terminado
        trabajo = t
        if acabaDeTerminar {
            Task { await medidas.leer(["audio_voz"], raiz: raizGaleria) }
            borrarTemporales()
            leerGaleria()
            // Sin guardar no está en la Galería: se ve lo recién creado, no lo que hubiera elegido.
            let guardada = galeria.first { $0.id == t.jobId }
            seleccionGaleria = guardada?.id
            if let url = guardada?.transcripcion { transcripcionMostrada = PlanVoz.textoTranscripcion(url) }
        }
    }

    func abrirEnFinder(_ ruta: String) {
        guard let url = GaleriaGeneraciones.dentro(ruta, raiz: raizGaleria) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Capturas (`--estudio=voz-*`)

    func prepararCaptura(_ escenario: String) async {
        await cargar()
        escenarioCaptura = escenario
        switch escenario {
        case "voz-tts", "voz":
            elegir(modo: "tts")
            prompt = "Buenas tardes. El informe del modelo está listo para revisar."
            if plantilla?.admiteInstrucciones == true { instrucciones = "Tono calmado y claro" }
        case "voz-clonacion":
            elegir(modo: "clonacion")
            prompt = "Esta es una grabación de prueba con una voz autorizada."
            sembrarArchivoCaptura()
            textoReferencia = "Esta es una grabación de prueba con una voz autorizada."
            consentimiento = .autorizada
        case "voz-stt":
            elegir(modo: "stt")
            sembrarArchivoCaptura()
        case "voz-realtime", "voz-tiempo-real-dictado", "voz-tiempo-real-conversacion",
             "voz-tiempo-real-aplazado", "voz-tiempo-real-manos-libres",
             "voz-tiempo-real-escuchando", "voz-tiempo-real-procesando",
             "voz-tiempo-real-interrumpido", "voz-tiempo-real-aplazado-manos-libres",
             "voz-tiempo-real-error-manos-libres",
             "voz-tiempo-real-midiendo", "voz-tiempo-real-sin-voces":
            elegir(modo: "realtime")
        case let medida where medida.hasPrefix("voz-tiempo-real-medida-") || medida.hasPrefix("voz-tiempo-real-conversacion-"):
            elegir(modo: "realtime")
        case "voz-conversion":
            elegir(modo: "conversion")
            sembrarArchivoCaptura()
            sembrarArchivoCaptura(referencia: true)
        case "voz-denegado":
            elegir(modo: "stt")
            permisoMicDenegado = true
            avisoMic = TextosZona02d.t("voz.almacen.el-microfono-esta-denegado-activalo-en")
            sembrarArchivoCaptura()
        case "voz-resultado", "voz-aplazado", "voz-error":
            elegir(modo: "tts")
            prompt = "Buenas tardes. El informe del modelo está listo para revisar."
            sembrarTrabajoCaptura(escenario)
        default:
            break
        }
    }

    private func sembrarArchivoCaptura(referencia: Bool = false) {
        guard let url = Bundle.module.url(forResource: "voz_muestra", withExtension: "wav") else { return }
        if let datos = try? Data(contentsOf: url) {
            let sembrado = ArchivoAudioVozState(id: "captura", ruta: url.path, nombre: "muestra-sintetica.wav",
                                                bytes: Int64(datos.count), formato: .wav,
                                                desdeGaleria: true, temporal: false)
            if referencia {
                archivoReferencia = sembrado
                errorArchivoReferencia = nil
            } else {
                archivo = sembrado
                errorArchivo = nil
            }
        }
    }

    private func sembrarTrabajoCaptura(_ escenario: String) {
        let estado = escenario == "voz-aplazado" ? "aplazado" : escenario == "voz-error" ? "fallido" : "completado"
        var trabajo = TrabajoVozState(jobId: "voz-captura-2026-11-25", estado: estado, paso: nil,
                                      hechos: nil, total: nil, salidas: [], aplazado: nil,
                                      error: nil, metricas: nil)
        if estado == "aplazado" {
            trabajo.aplazado = TextosZona02d.t("voz.almacen.esperando-memoria-libre-el-modelo-no")
            trabajo.paso = TextosZona02d.t("voz.en-cola")
        } else if estado == "fallido" {
            trabajo.paso = "error"
            trabajo.error = TextosZona02d.t("voz.almacen.memoria-no-hay-suficiente-memoria-libre")
        } else {
            trabajo.paso = "terminado"
            trabajo.metricas = MetricasVoz(duracionAudioS: 1.0, factorTiempoReal: 9.1,
                                           muestreoHz: 24_000, memoriaPicoGib: 2.1, duracionS: 0.11)
            if let url = Bundle.module.url(forResource: "voz_muestra", withExtension: "wav") {
                trabajo.salidas = [url.path]
            }
        }
        self.trabajo = trabajo
    }
#endif

    static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return mensaje }
        return TextosZona02d.t("voz.almacen.no-se-pudo-leer-la-respuesta")
    }
}

enum EntradaVozError: LocalizedError, Sendable {
    case sinAlmacenamiento, noRegular, firma
    case motivo(String)

    var errorDescription: String? {
        switch self {
        case .sinAlmacenamiento: TextosZona02d.t("voz.almacen.no-esta-conectado-no-se-puede", "\(NombreAlmacenamiento.actual.alInicio)")
        case .noRegular: TextosZona02d.t("voz.almacen.el-archivo-no-es-regular-o")
        case .firma: TextosZona02d.t("voz.almacen.formato-no-admitido-solo-wav-flac")
        case let .motivo(texto): texto
        }
    }
}
