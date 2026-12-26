//
//  AlmacenEstudio3D.swift — estado de la pestaña 3D del Estudio
//
//  Al abrir solo lee `generar-recursos` y la galería: no carga pesos, no
//  inicia el motor y no descarga nada. La imagen de entrada se copia a
//  la biblioteca con permiso 0600 y se borra al terminar el trabajo.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

nonisolated struct Trabajo3DState: Equatable, Sendable {
    let jobId: String
    var estado: String
    var paso: String?
    var salidas: [String]
    var aplazado: String?
    var error: String?
    var metricas: Metricas3D?
    var camaraRuta: String?
    var cancelable: Bool = false
    var efimero = false
    var guardada = false
    var descartada = false
    var efimeraHuella: String?
    var espera: EsperaGenerar?
    /// Lo construye un modelo de texto por piezas; `construccion` dice cómo va.
    var dePiezas = false
    var construccion: ConstruccionPiezas?

    var terminado: Bool { ["completado", "fallido", "cancelado", "error"].contains(estado) }
}

@Observable
@MainActor
final class AlmacenEstudio3D {
    static let compartido = AlmacenEstudio3D()

    enum Carga: Equatable { case sinLeer, cargando, listo, error(String) }

    private struct InstantaneaFormulario: Equatable {
        let plantillaId: String
        let parametros: Parametros3D
        let semillaFija: Bool
        let semilla: Int
        let preajuste: String
    }

    let cliente: BackendCliente
    @ObservationIgnored @RutaDeBrida var raizGaleria: URL
    let estilos: AlmacenEstilosEstudio
    private let firmador: any FirmadorConfirmacionesBrida

    init(cliente: BackendCliente = BackendCliente(),
         raizGaleria: URL = GaleriaGeneraciones.raiz,
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         estilos: AlmacenEstilosEstudio = .compartido) {
        self.cliente = cliente
        _raizGaleria = RutaDeBrida(raizGaleria)
        self.firmador = firmador
        self.estilos = estilos
    }

    var modo: Modo3D = .imagen
    var piezas = FormularioPiezas()
    var carga: Carga = .sinLeer
    var recursos: RespuestaRecursos3D?
    var plantillaId: String = ""
    var parametros = Parametros3D()
    var semillaFija = false
    var semilla: Int = 0
    var preajuste: String = Plan3D.preajustes.first?.id ?? Plan3D.idPreajustePersonalizado
    var entrada: EntradaImagenEstudio?
    var errorEntrada: String?
    var archivoPorConfirmar: URL?

    var trabajo: Trabajo3DState? {
        didSet {
            // Lo elegido antes no puede tapar lo que se acaba de pedir, ni el error de otra creación salir en esta.
            guard let trabajo, trabajo.jobId != oldValue?.jobId else { return }
            seleccionarGaleriaSinRestaurar(nil)
            errorGestionEfimera = nil
        }
    }
    var enviando = false
    var errorEnvio: String?
    var avisoSeleccionGaleria: String?
    var guardarSiempreAutomaticamente = false
    var gestionEfimeraId: String?
    var errorGestionEfimera: String?
    var galeria: [Entrada3DGaleria] = []
    /// Imágenes generadas en la biblioteca que pueden servir de entrada.
    var galeriaImagenes: [EntradaGaleria] = []
    let medidas = MedidasEstudio()
    /// La entrada pendiente viene de la Galería general y no del disco.
    private var entradaDesdeGaleria = false
    private var idSeleccionGaleria: String?
    var seleccionGaleria: String? {
        get { idSeleccionGaleria }
        set { seleccionarGaleria(newValue) }
    }
    var errorVisor: String?

    private(set) var observador: Task<Void, Never>?
    @ObservationIgnored let presencia = PresenciaDeVista()
    @ObservationIgnored let lectura = LecturaCompartida()
    private var rutasTemporales: Set<String> = []
    private var formularioBase: InstantaneaFormulario?

    private var formularioActual: InstantaneaFormulario {
        InstantaneaFormulario(plantillaId: plantillaId, parametros: parametros,
                             semillaFija: semillaFija, semilla: semilla, preajuste: preajuste)
    }

    private var formularioTieneCambiosSinGuardar: Bool {
        guard let formularioBase else { return false }
        return formularioActual != formularioBase
    }

    private func guardarBaseFormularioSiHaceFalta() {
        guard formularioBase == nil else { return }
        formularioBase = formularioActual
    }

    var plantillas: [Plantilla3D] { recursos.map { Plan3D.plantillas($0) } ?? [] }

    var plantilla: Plantilla3D? {
        plantillas.first { $0.id == plantillaId } ?? recursos.flatMap { Plan3D.dePartida($0) }
    }

    @ObservationIgnored var loteDePlantilla: (Plantilla3D) -> AlmacenLoteDescarga = { .compartido(LoteBrida.plantilla($0)) }

    var pesos: AlmacenLoteDescarga? { plantilla.map(loteDePlantilla) }

    private var pesosListos: Bool? {
        guard let pesos else { return nil }
        return pesos.completo ? true : pesos.falta ? false : nil
    }

    var motorInstalado: Bool {
        guard let plantilla else { return false }
        return recursos?.motores[plantilla.motor]?.instalado ?? false
    }

    /// Con algún 3D que funcione, un motor ausente es una alternativa que se elige; sin ninguno, falta lo que quepa en este Mac.
    var algunMotorInstalado: Bool {
        plantillas.contains { recursos?.motores[$0.motor]?.instalado == true }
    }

    var limiteImagen: Int64 { recursos?.limites?.entradaBytesMax ?? 32 * 1024 * 1024 }

    /// Pesos, formato, motor, licencia y estado de instalación de la plantilla elegida.
    /// Sin motor o formato confirmado no se planifica ninguna instalación.
    var ficha: Plan3D.Ficha3D {
        Plan3D.ficha(plantilla: plantilla, recursos: recursos?.recursos ?? [], motorInstalado: motorInstalado,
                     pesosListos: pesosListos)
    }

    var entradaGaleriaSeleccionada: Entrada3DGaleria? {
        guard let seleccionGaleria else { return nil }
        return galeria.first { $0.id == seleccionGaleria }
    }

    var gaussianos: Int {
        Int(parametros.numero("gaussianos") ?? 262_144)
    }

    var pasos: Int { Int(parametros.numero("pasos") ?? 50) }

    var motivoBloqueo: String? {
        if ModoSeguro.activoGlobal { return ModoSeguro.motivoBloqueo() }
        guard let plantilla else { return TextosZona02c.t("3d.sin-plantilla") }
        if !motorInstalado { return TextosZona02c.t("3d.motor-no-instalado", Plan3D.motorVisible(plantilla.motor)) }
        if pesosListos == false { return TextosZona02c.t("3d.faltan-pesos", Plan3D.modeloVisible(plantilla)) }
        if entrada == nil { return TextosZona02c.t("3d.elige-imagen") }
        if let errorEntrada { return errorEntrada }
        if let trabajo, !trabajo.terminado { return TextosZona02c.t("3d.generacion-en-curso") }
        if enviando { return TextosZona02c.t("3d.enviando") }
        return nil
    }

    func cargar(forzar: Bool = false) async {
        if !forzar, carga == .listo { return }
        if !forzar, carga == .cargando { return await lectura.esperar() }
        carga = .cargando
        await lectura.lanzar { [self] in await leerInventario() }
    }

    private func leerInventario() async {
        do {
            recursos = try await cliente.recursos3D()
            carga = .listo
            if plantillaId.isEmpty {
                empezarPorLaDisponible()
                // Construir con piezas no pide pesos: es lo que se ofrece mientras no haya con qué partir de una imagen.
                if !algunMotorInstalado { modo = .piezas }
            }
            guardarBaseFormularioSiHaceFalta()
        } catch {
            carga = ErrorLegible.esCancelacion(error) ? .sinLeer : .error(Self.texto(error))
        }
        let raiz = raizGaleria
        (galeria, galeriaImagenes) = await Task.detached(priority: .userInitiated) {
            (GaleriaGeneraciones3D.leer(raiz: raiz), GaleriaGeneraciones.leer(raiz: raiz, modalidad: "imagen"))
        }.value
        await medidas.leer(["3d"], raiz: raizGaleria)
    }

    var tiempoPrevisto: String? {
        guard motorInstalado, let plantilla, !plantilla.requiereModelo else { return nil }
        let reglas = plantilla.parametros
        let guia = reglas["cfg"] != nil ? parametros.numero("cfg") : reglas["guia"] != nil ? parametros.numero("guia") : nil
        return medidas.previsto(PeticionMedible(
            plantilla: plantilla.id, modelo: nil, pasos: reglas["pasos"] == nil ? nil : pasos,
            volumen: reglas["gaussianos"] == nil ? nil : Double(gaussianos),
            coste: CostePorPaso(guia: guia, detalle: reglas["pipeline"] == nil ? nil : parametros.texto("pipeline")), medida: plantilla.medida))
    }

    /// Pide una imagen de la Galería general: se confirma antes de copiarla a
    /// la biblioteca, igual que un archivo elegido del disco.
    func pedirImagenDeGaleria(_ entrada: EntradaGaleria) {
        guard GaleriaGeneraciones.dentro(entrada.imagen.path, raiz: raizGaleria) != nil else {
            errorEntrada = TextosZona02c.t("3d.imagen-fuera-raiz")
            return
        }
        entradaDesdeGaleria = true
        archivoPorConfirmar = entrada.imagen
        errorEntrada = nil
    }

    func leerGaleria() {
        galeria = GaleriaGeneraciones3D.leer(raiz: raizGaleria)
    }

    /// Imágenes guardadas de la modalidad Imagen: la misma raíz validada que
    /// usa el Estudio de Imagen, sin rutas fuera de ella.
    func leerGaleriaImagenes() {
        galeriaImagenes = GaleriaGeneraciones.leer(raiz: raizGaleria, modalidad: "imagen")
    }

    /// Reconstruye el formulario desde una generación seleccionada en la
    /// Galería general. El job y la imagen se resuelven desde la raíz local
    /// validada por GaleriaGeneraciones3D; no se acepta una ruta del listado.
    func aplicarRecetaDeGaleria(jobId: String) -> String? {
        leerGaleria()
        guard let entradaG = galeria.first(where: { $0.id == jobId }) else {
            return TextosZona02c.t("3d.receta-no-encontrada")
        }
        guard let idPlantilla = entradaG.receta.plantilla?.id,
              recursos.map({ Plan3D.plantillas($0).contains(where: { $0.id == idPlantilla }) }) == true else {
            return TextosZona02c.t("3d.plantilla-no-disponible")
        }
        modo = .imagen
        plantillaId = idPlantilla
        if let error = restaurarParametrosDeGaleria(entradaG) { return error }
        guard entradaG.preparada != nil else {
            errorEntrada = TextosZona02c.t("3d.generacion-sin-imagen")
            return errorEntrada
        }
        errorEntrada = nil
        usarDeGaleria(entradaG)
        return errorEntrada
    }

    private func seleccionarGaleria(_ id: String?) {
        guard idSeleccionGaleria != id else { return }
        guardarBaseFormularioSiHaceFalta()
        idSeleccionGaleria = id
        avisoSeleccionGaleria = nil
        guard let id, let entrada = galeria.first(where: { $0.id == id }) else { return }
        guard !formularioTieneCambiosSinGuardar else {
            errorEnvio = nil
            avisoSeleccionGaleria = TextosZona02c.t("3d.aviso-cambios-sin-guardar")
            return
        }
        if let aviso = restaurarParametrosDeGaleria(entrada) {
            errorEnvio = aviso
        } else {
            errorEnvio = nil
        }
    }

    /// Las actualizaciones del trabajo y las acciones de galería cambian la
    /// selección visual, pero nunca actúan como una orden para reemplazar el formulario.
    private func seleccionarGaleriaSinRestaurar(_ id: String?) {
        idSeleccionGaleria = id
        avisoSeleccionGaleria = nil
    }

    private func restaurarParametrosDeGaleria(_ entrada: Entrada3DGaleria) -> String? {
        guard !plantillas.isEmpty else { return TextosZona02c.t("3d.restaurar-sin-plantilla") }
        guard let plantilla = plantillas.first(where: { $0.id == entrada.receta.plantilla?.id }),
              entrada.receta.modo == plantilla.modo else {
            return TextosZona02c.t("3d.restaurar-otra-plantilla")
        }

        var restaurados = Plan3D.inicial(plantilla)
        var semillaRestaurada: Int?
        let valoresReceta = entrada.receta.parametros ?? [:]
        for (clave, valor) in valoresReceta {
            guard let regla = plantilla.parametros[clave] else {
                return TextosZona02c.t("3d.restaurar-parametro-no-admitido", clave)
            }
            switch regla.tipo {
            case "lista":
                guard let texto = valor.texto, regla.valores.contains(texto) else {
                    return TextosZona02c.t("3d.restaurar-valor-invalido", clave)
                }
                restaurados.valores[clave] = .texto(texto)
            case "entero":
                guard let numero = valor.numero, numero.isFinite,
                      numero >= (regla.min ?? Double(Int.min)),
                      numero <= (regla.max ?? Double(Int.max)),
                      let entero = Plan3D.entero(numero, regla: regla), numero == Double(entero) else {
                    return TextosZona02c.t("3d.restaurar-valor-invalido", clave)
                }
                restaurados.valores[clave] = .numero(Double(entero))
            case "real":
                guard let numero = valor.numero, numero.isFinite,
                      numero >= (regla.min ?? -Double.greatestFiniteMagnitude),
                      numero <= (regla.max ?? Double.greatestFiniteMagnitude),
                      let real = Plan3D.real(numero, regla: regla) else {
                    return TextosZona02c.t("3d.restaurar-valor-invalido", clave)
                }
                restaurados.valores[clave] = .numero(real)
            case "semilla":
                guard let numero = valor.numero, numero.isFinite,
                      numero.rounded() == numero, numero >= 0, numero <= Double(UInt32.max) else {
                    return TextosZona02c.t("3d.restaurar-semilla-invalida")
                }
                semillaRestaurada = Int(numero)
            default:
                return TextosZona02c.t("3d.restaurar-tipo-desconocido", clave)
            }
        }

        plantillaId = plantilla.id
        parametros = restaurados
        semilla = semillaRestaurada ?? 0
        semillaFija = semillaRestaurada != nil
        preajuste = Plan3D.preajustes.first {
            Double($0.pasos) == parametros.numero("pasos")
                && Double($0.gaussianos) == parametros.numero("gaussianos")
        }?.id ?? Plan3D.idPreajustePersonalizado
        formularioBase = formularioActual
        return nil
    }

    /// Pasa a la plantilla con la que se puede trabajar ahora.
    func empezarPorLaDisponible() {
        guard let partida = recursos.flatMap({ Plan3D.dePartida($0) }) else { return }
        plantillaId = partida.id
        parametros = Plan3D.inicial(partida)
    }

    func elegir(plantilla id: String) {
        guard let recurso = recursos, let nueva = Plan3D.plantillas(recurso).first(where: { $0.id == id }) else { return }
        plantillaId = id
        parametros = Plan3D.inicial(nueva)
        preajuste = Plan3D.preajustes.first?.id ?? Plan3D.idPreajustePersonalizado
    }

    func usar(preajuste identificador: String) {
        guard let plantilla,
              let id = Plan3D.identificadorPreajuste(identificador),
              let elegido = Plan3D.preajustes.first(where: { $0.id == id }) else { return }
        parametros = Plan3D.inicial(plantilla)
        Plan3D.aplicar(elegido, a: &parametros, plantilla: plantilla)
        preajuste = elegido.id
    }

    func poner(_ valor: Double, parametro clave: String) {
        guard let plantilla, let regla = plantilla.parametros[clave] else { return }
        switch regla.tipo {
        case "real": parametros.valores[clave] = .numero(Plan3D.real(valor, regla: regla) ?? valor)
        case "entero":
            if let entero = Plan3D.entero(valor, regla: regla) { parametros.valores[clave] = .numero(Double(entero)) }
        case "lista":
            break
        default: break
        }
        if clave == "pasos" || clave == "gaussianos" { preajuste = TextosZona02c.t("3d.personalizado") }
    }

    func poner(_ valor: String, parametro clave: String) {
        guard let regla = plantilla?.parametros[clave], regla.valores.contains(valor) else { return }
        parametros.valores[clave] = .texto(valor)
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

    func usar(archivo url: URL) {
        entradaDesdeGaleria = false
        archivoPorConfirmar = url
        errorEntrada = nil
    }

    func cancelarArchivo() { archivoPorConfirmar = nil }

    func confirmarArchivo() {
        guard let url = archivoPorConfirmar else { return }
        let desdeGaleria = entradaDesdeGaleria
        do {
            entrada = try copiarImagen(url, desdeGaleria: desdeGaleria)
            errorEntrada = nil
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
        archivoPorConfirmar = nil
        entradaDesdeGaleria = false
    }

    func usarDeGaleria(_ entradaG: Entrada3DGaleria) {
        guard let url = entradaG.preparada else { return }
        guard let formato = Plan3D.FormatoImagen.desdeExtension(url) else {
            errorEntrada = TextosZona02c.t("3d.imagen-formato-no-admitido")
            return
        }
        guard let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              (atributos[.type] as? FileAttributeType) == .typeRegular,
              let tamaño = atributos[.size] as? NSNumber else {
            errorEntrada = TextosZona02c.t("3d.imagen-no-legible")
            return
        }
        let bytes = tamaño.int64Value
        if let motivo = Plan3D.motivoTamañoImagen(bytes: bytes, limite: limiteImagen) {
            errorEntrada = motivo
            return
        }
        seleccionarGaleriaSinRestaurar(entradaG.id)
        entrada = EntradaImagenEstudio(id: entradaG.id, ruta: url.path, nombre: url.lastPathComponent,
                                        bytes: Int(clamping: bytes), mime: "image/\(formato.rawValue)",
                                        desdeGaleria: true)
    }

    func copiarImagen(_ url: URL, desdeGaleria: Bool = false) throws -> EntradaImagenEstudio {
        guard GaleriaGeneraciones.preparar(raizGaleria) else { throw Error3DApp.sinConectar }
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (atributos[.type] as? FileAttributeType) == .typeRegular,
              let tamaño = atributos[.size] as? NSNumber else { throw Error3DApp.noRegular }
        let bytes = tamaño.int64Value
        if let motivo = Plan3D.motivoTamañoImagen(bytes: bytes, limite: limiteImagen) {
            throw Error3DApp.motivo(motivo)
        }
        let maximo = Int(min(limiteImagen, Plan3D.maximoImagen))
        let archivo = try FileHandle(forReadingFrom: url)
        let datos: Data
        do {
            datos = try archivo.read(upToCount: maximo + 1) ?? Data()
            try archivo.close()
        } catch {
            try? archivo.close()
            throw error
        }
        guard datos.count <= maximo else {
            throw Error3DApp.motivo(TextosZona02c.t("3d.imagen-demasiado-grande", FormatoNumeros.bytes(maximo)))
        }
        guard Int64(datos.count) == bytes else {
            throw Error3DApp.motivo(TextosZona02c.t("3d.imagen-cambio-al-leer"))
        }
        guard let formato = Plan3D.FormatoImagen.detectar(datos) else { throw Error3DApp.firma }
        if let motivo = Plan3D.motivoImagen(url, bytes: bytes, firma: formato, limite: limiteImagen) {
            throw Error3DApp.motivo(motivo)
        }
        let id = UUID().uuidString
        let carpeta = raizGaleria.appendingPathComponent("entradas/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let destino = carpeta.appendingPathComponent("entrada.\(formato.rawValue)")
        try datos.write(to: destino)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
        rutasTemporales.insert(destino.path)
        return EntradaImagenEstudio(id: id, ruta: destino.path, nombre: url.lastPathComponent,
                                     bytes: Int(clamping: bytes), mime: formato.rawValue,
                                     desdeGaleria: desdeGaleria)
    }

    private func borrarTemporales() {
        borrarCopias(rutasTemporales.subtracting(piezas.imagenes.map(\.ruta)))
    }

    /// Solo las copias que hizo esta pantalla: nunca un original ni algo de la Galería.
    func borrarCopias(_ rutas: Set<String>) {
        for ruta in rutas.intersection(rutasTemporales) {
            let url = URL(fileURLWithPath: ruta)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        rutasTemporales.subtract(rutas)
    }

    /// Llamado al arrancar un trabajo 3D, con el repo del modelo (nil: 3D no
    /// publica uno) y la clave de la modalidad. Lo inyecta la app.
    var alRegistrarUso: ((String?, String) -> Void)?

    func generar() async {
        guard motivoBloqueo == nil, let plantilla, let entrada,
              let cuerpo = Plan3D.entrada(plantilla: plantilla, parametros: parametros,
                                          rutaImagen: entrada.ruta,
                                          semilla: semillaFija ? semilla : nil,
                                          efimero: !guardarSiempreAutomaticamente) else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        do {
            let respuesta = try await cliente.generar3D(cuerpo)
            guard let jobId = respuesta.jobId else {
                errorEnvio = TextosZona02c.t("3d.trabajo-no-creado")
                return
            }
            registrarHistorial(estilos: estilos)
            alRegistrarUso?(nil, ModalidadBrida.tresD.rawValue)
            var nuevo = Trabajo3DState(jobId: jobId, estado: respuesta.estado, paso: TextosZona02c.t("3d.paso.en-cola"),
                                     salidas: [], aplazado: nil, error: nil, metricas: nil,
                                     cancelable: respuesta.cancelable ?? true)
            nuevo.efimero = cuerpo.efimero
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }

    func cancelar() async {
        guard let previo = trabajo, previo.estado != "cancelando" else { return }
        trabajo?.estado = "cancelando"
        errorEnvio = nil
        do {
            aplicar(try await cliente.cancelar3D(jobId: previo.jobId))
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
            trabajo = t
            recordarPaso(t)
            leerGaleria()
            if accion == .guardar, let id = galeria.first(where: { $0.id == t.jobId })?.id {
                seleccionarGaleriaSinRestaurar(id)
            } else if accion == .descartar {
                seleccionarGaleriaSinRestaurar(nil)
            }
        } catch {
            errorGestionEfimera = Self.texto(error)
        }
    }

    private func aplicarEstadoEfimero(_ estado: EstadoGenerar, en t: inout Trabajo3DState) {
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

    /// Con la pantalla cerrada no se pregunta nada: el trabajo sigue y `alAparecer` lo retoma.
    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    func observar(_ jobId: String) {
        observador?.cancel()
        observador = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled else { return }
                do {
                    let estado = try await self.cliente.estado3D(jobId: jobId)
                    fallos = 0
                    self.aplicar(estado)
                    if self.trabajo?.terminado ?? true { break }
                } catch {
                    guard !Task.isCancelled else { return }
                    fallos += 1
                    self.trabajo?.paso = TextosZona02c.t("3d.paso.actualizando")
                    if fallos >= 8 { break }
                }
            }
            self?.observador = nil
        }
    }

    func aplicar(_ estado: Estado3D) {
        guard var t = trabajo, estado.jobId == nil || estado.jobId == t.jobId else { return }
        // Lo que contesta «cancelar» puede llegar después de saberse que ya acabó.
        guard !(t.terminado && estado.estado == "cancelando") else { return }
        t.estado = estado.estado
        t.paso = estado.paso ?? t.paso
        t.espera = estado.espera
        t.salidas = estado.salidas.compactMap { GaleriaGeneraciones.dentro($0, raiz: raizGaleria)?.path }
        t.aplazado = estado.aplazadoMotivo
        t.cancelable = estado.cancelable ?? false
        t.metricas = estado.metricas ?? t.metricas
        t.efimero = estado.efimero || t.efimero
        t.guardada = estado.guardada != nil
        t.descartada = estado.descartada != nil
        t.efimeraHuella = estado.efimeraHuella
        t.construccion = estado.construccion ?? t.construccion
        if estado.descartada != nil { t.salidas = [] }
        if t.dePiezas {
            t.error = t.estado == "fallido" || t.estado == "error" ? estado.errorMensaje ?? TextosZona02c.t("3d.error-motor") : nil
        } else if let codigo = estado.errorCodigo, !t.terminado {
            t.error = TextosZona02c.t("3d.error-codigo", codigo, estado.errorMensaje ?? TextosZona02c.t("3d.error-motor"))
        }
        let acaba = !(trabajo?.terminado ?? true) && t.terminado
        trabajo = t
        recordarPaso(t)
        if acaba {
            deshacerPasoFallido(t)
            Task { await medidas.leer(["3d"], raiz: raizGaleria) }
            if !t.dePiezas { borrarTemporales() }
            leerGaleria()
            // Sin guardar no está en la Galería: se ve lo recién creado, no lo que hubiera elegido.
            seleccionarGaleriaSinRestaurar(galeria.first { $0.id == t.jobId }?.id)
        }
    }

    /// Copia la salida verificada (PLY o GLB) sin mover ni borrar el original.
    @discardableResult
    func exportar(_ url: URL) -> String? {
        guard let destino = GaleriaGeneraciones.dentro(url.path, raiz: raizGaleria) else { return nil }
        let carpeta = raizGaleria.appendingPathComponent("exportaciones", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let final = carpeta.appendingPathComponent("\(UUID().uuidString)-\(destino.lastPathComponent)")
            try FileManager.default.copyItem(at: destino, to: final)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: final.path)
            return final.path
        } catch {
            errorEnvio = TextosZona02c.t("3d.no-exportar")
            return nil
        }
    }

    func abrirEnFinder(_ ruta: String) {
        guard let url = GaleriaGeneraciones.dentro(ruta, raiz: raizGaleria) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Capturas

    func prepararCaptura(_ escenario: String) async {
        await cargar()
        switch escenario {
        case "3d-real":
            if let ruta = ArgumentosCaptura.plyReal() {
                var t = Trabajo3DState(jobId: "idol-real", estado: "completado", paso: "terminado",
                                       salidas: [ruta], aplazado: nil, error: nil,
                                       metricas: Metricas3D(cargaS: 8.4, generacionS: 202.0,
                                                            gaussianos: 65_536, pasos: 10,
                                                            dispositivo: "mps", memoriaPicoGib: 13.5,
                                                            duracionS: 210.4))
                let camara = (ruta as NSString).deletingLastPathComponent + "/camara.json"
                if FileManager.default.fileExists(atPath: camara) { t.camaraRuta = camara }
                trabajo = t
            }
        case "3d", "3d-img2splat":
            if let url = Bundle.module.url(forResource: "idol_muestra", withExtension: "png"),
               let datos = try? Data(contentsOf: url) {
                entrada = EntradaImagenEstudio(id: "captura", ruta: url.path, nombre: "muestra-sintetica.png",
                                                bytes: datos.count, mime: "image/png", desdeGaleria: true)
            }
            semilla = 424_242
            semillaFija = true
        case "3d-malla":
            // Formulario img2mesh (TRELLIS.2-4B): plantilla y entrada sembradas.
            if let recursos, let malla = Plan3D.plantillas(recursos).first(where: { $0.modo == "img2mesh" }) {
                elegir(plantilla: malla.id)
            }
            if let url = Bundle.module.url(forResource: "idol_muestra", withExtension: "png"),
               let datos = try? Data(contentsOf: url) {
                entrada = EntradaImagenEstudio(id: "captura", ruta: url.path, nombre: "muestra-sintetica.png",
                                                bytes: datos.count, mime: "image/png", desdeGaleria: true)
            }
            semilla = 424_242
            semillaFija = true
        case "3d-malla-resultado":
            sembrarTrabajoMalla()
        case "3d-resultado", "3d-aplazado", "3d-error", "3d-cargando":
            sembrarTrabajo(escenario)
        default:
            break
        }
    }

    /// Estado de resultado con la malla GLB de muestra: trabajo
    /// completado con sus cifras del contrato. Datos de demostración de captura.
    private func sembrarTrabajoMalla() {
        guard let url = Bundle.module.url(forResource: "malla_muestra", withExtension: "glb") else { return }
        trabajo = Trabajo3DState(jobId: "trellis-captura-2026-12-12", estado: "completado", paso: "terminado",
                                 salidas: [url.path], aplazado: nil, error: nil,
                                 metricas: Metricas3D(cargaS: 20.1, generacionS: 101.0, gaussianos: nil, pasos: 12,
                                                      dispositivo: "mps", memoriaPicoGib: 16.3, duracionS: 145.6,
                                                      vertices: 93_412, triangulos: 186_824, backend: "metal"))
    }

    private func sembrarTrabajo(_ escenario: String) {
        let estado = escenario == "3d-aplazado" ? "aplazado"
                     : escenario == "3d-error" ? "fallido"
                     : escenario == "3d-cargando" ? "en_curso" : "completado"
        var t = Trabajo3DState(jobId: "idol-captura-2026-11-25", estado: estado, paso: nil,
                               salidas: [], aplazado: nil, error: nil, metricas: nil)
        switch estado {
        case "aplazado":
            t.aplazado = TextosZona02c.t("3d.aplazado-idol")
            t.paso = TextosZona02c.t("3d.paso.en-cola")
        case "fallido":
            t.paso = "error"
            t.error = TextosZona02c.t("3d.error-sin-memoria")
        case "en_curso":
            t.paso = TextosZona02c.t("3d.paso.generando-gaussianos")
        default:
            t.paso = "terminado"
            t.metricas = Metricas3D(cargaS: 12.4, generacionS: 238.0, gaussianos: 65_536,
                                    pasos: 10, dispositivo: "mps", memoriaPicoGib: 13.5, duracionS: 250.4)
            if let ply = Bundle.module.url(forResource: "idol_muestra", withExtension: "ply") {
                t.salidas = [ply.path]
            }
        }
        trabajo = t
    }
#endif

    static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return mensaje }
        return TextosZona02c.t("3d.error-respuesta")
    }
}

enum Error3DApp: LocalizedError, Sendable {
    case sinConectar, noRegular, firma
    case motivo(String)

    var errorDescription: String? {
        switch self {
        case .sinConectar: TextosZona02c.t("3d.sin-conectar", NombreAlmacenamiento.actual.alInicio)
        case .noRegular: TextosZona02c.t("3d.archivo-no-regular")
        case .firma: TextosZona02c.t("3d.formato-no-admitido")
        case let .motivo(texto): texto
        }
    }
}
