//
//  AsistentePrimeraEjecucion.swift — la puesta en marcha: pasos, usos y progreso reanudable
//
//  La persona dice para qué quiere Brida, ve qué se descarga y qué licencias acepta, y decide los
//  permisos. El avance se guarda antes de cambiar de paso; cerrar la hoja no ejecuta nada.
//

import Foundation
import GestorModelosCore
import Observation

// MARK: - Pasos

enum PasoAsistentePrimeraEjecucion: String, CaseIterable, Codable, Sendable {
    case uso
    case descarga
    case permisos

    /// Los pasos que ya no existen (almacenamiento, motor y modelo) se deciden ahora en la descarga.
    init(from decoder: Decoder) throws {
        let guardado = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: guardado) ?? .descarga
    }

    var numero: Int { Self.allCases.firstIndex(of: self)! + 1 }

    var titulo: String {
        switch self {
        case .uso: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.001")
        case .descarga: TextosZona02b.texto("zona02b.puestaenmarcha.paso-descarga")
        case .permisos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.005")
        }
    }

    /// Pregunta que encabeza el paso.
    var pregunta: String {
        switch self {
        case .uso: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.006")
        case .descarga: TextosZona02b.texto("zona02b.puestaenmarcha.descarga-pregunta")
        case .permisos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.010")
        }
    }

    var detalle: String {
        switch self {
        case .uso: TextosZona02b.texto("zona02b.puestaenmarcha.uso-detalle")
        case .descarga: TextosZona02b.texto("zona02b.puestaenmarcha.descarga-detalle")
        case .permisos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.015")
        }
    }

    var anterior: PasoAsistentePrimeraEjecucion? { Self.allCases.last { $0.numero < numero } }
    var siguiente: PasoAsistentePrimeraEjecucion? { Self.allCases.first { $0.numero > numero } }
}

// MARK: - Usos

/// Lo que la persona quiere hacer con Brida. Elegirlo no descarga ni instala nada.
enum UsoBrida: String, CaseIterable, Codable, Sendable {
    case conversar
    case entenderImagenes
    case documentos
    case imagenes
    case video
    case voz
    case clonarVoz
    case transcribir
    case musica
    case tresD

    var titulo: String {
        switch self {
        case .conversar: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.016")
        case .entenderImagenes: TextosZona02b.texto("zona02b.puestaenmarcha.uso-entender-imagenes")
        case .documentos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.022")
        case .imagenes: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.017")
        case .video: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.018")
        case .voz: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.019")
        case .clonarVoz: TextosZona02b.texto("zona02b.puestaenmarcha.uso-clonar-voz")
        case .transcribir: TextosZona02b.texto("zona02b.puestaenmarcha.uso-transcribir")
        case .musica: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.020")
        case .tresD: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.021")
        }
    }

    var detalle: String {
        switch self {
        case .conversar: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.023")
        case .entenderImagenes: TextosZona02b.texto("zona02b.puestaenmarcha.uso-entender-imagenes-detalle")
        case .documentos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.029")
        case .imagenes: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.024")
        case .video: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.025")
        case .voz: TextosZona02b.texto("zona02b.puestaenmarcha.uso-voz-detalle")
        case .clonarVoz: TextosZona02b.texto("zona02b.puestaenmarcha.uso-clonar-voz-detalle")
        case .transcribir: TextosZona02b.texto("zona02b.puestaenmarcha.uso-transcribir-detalle")
        case .musica: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.027")
        case .tresD: TextosZona02b.texto("zona02b.puestaenmarcha.uso-3d-detalle")
        }
    }

    var icono: IconoBrida {
        switch self {
        case .conversar: .modalidadTexto
        case .entenderImagenes: .describirImagen
        case .documentos: .modalidadMultimodal
        case .imagenes: .generarImagen
        case .video: .generarVideo
        case .voz: .generarVoz
        case .clonarVoz: .creador
        case .transcribir: .modalidadAudio
        case .musica: .generarMusica
        case .tresD: .generar3D
        }
    }

    /// Lo que hay que tener instalado para este uso.
    var capacidades: [CapacidadBrida] {
        switch self {
        case .conversar: [.chat]
        case .entenderImagenes: [.vlm]
        case .documentos: [.chat, .embeddings]
        case .imagenes: [.imagen]
        case .video: [.video]
        case .voz: [.tts]
        case .clonarVoz: [.clonacion]
        case .transcribir: [.stt]
        case .musica: [.musica]
        case .tresD: [.tresD]
        }
    }
}

extension CapacidadBrida {
    /// El uso que le da nombre e icono delante de la persona.
    var uso: UsoBrida {
        switch self {
        case .chat: .conversar
        case .vlm: .entenderImagenes
        case .embeddings: .documentos
        case .imagen: .imagenes
        case .video: .video
        case .tts: .voz
        case .clonacion: .clonarVoz
        case .stt: .transcribir
        case .musica: .musica
        case .tresD: .tresD
        }
    }
}

// MARK: - Permisos

enum PermisoBrida: String, CaseIterable, Codable, Sendable, Identifiable {
    case microfono
    case accesibilidad
    case grabacion
    case avisos

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .microfono: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.030")
        case .accesibilidad: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.031")
        case .grabacion: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.032")
        case .avisos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.033")
        }
    }

    /// Cómo llama macOS al permiso de controlar otras apps.
    static func nombreControlar(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        TextosZona02c.t(PermisosMacOS.separados(version) ? "permiso.controlar.nombre-27-3" : "permiso.controlar.nombre")
    }

    /// Qué hacer en Ajustes del Sistema cuando pedirlo no basta.
    func pasos(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        guard self == .accesibilidad else { return nil }
        return TextosZona02c.t(PermisosMacOS.separados(version) ? "permiso.controlar.pasos-27-3" : "permiso.controlar.pasos",
                               Self.nombreControlar(version))
    }

    func paraQue(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        switch self {
        case .microfono: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.034")
        case .accesibilidad: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.035", [Self.nombreControlar(version)])
        case .grabacion: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.036")
        case .avisos: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.037")
        }
    }
}

enum EstadoPermisoBrida: String, Codable, Sendable, Equatable {
    case concedido
    case denegado
    case noSolicitado
    case desconocido

    var etiqueta: String {
        switch self {
        case .concedido: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.038")
        case .denegado: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.039")
        case .noSolicitado: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.040")
        case .desconocido: TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.041")
        }
    }

    var tono: InsigniaBrida.Tono {
        switch self {
        case .concedido: .activo
        case .denegado: .bloqueado
        case .noSolicitado: .neutro
        case .desconocido: .desconocido
        }
    }
}

// MARK: - Progreso reanudable

struct ProgresoAsistentePrimeraEjecucion: Codable, Equatable, Sendable {
    /// Cambia solo si el formato deja de ser compatible; un archivo de otra
    /// versión se ignora y el asistente empieza de cero.
    static let versionActual = 1

    var version = versionActual
    var paso: PasoAsistentePrimeraEjecucion = .uso
    var completado = false
    /// «No volver a mostrar»: deja de abrirse solo, pero sigue disponible desde Inicio y Ajustes.
    var silenciado = false
    var usos: Set<UsoBrida> = []
    var omitidos: Set<PasoAsistentePrimeraEjecucion> = []
    /// Pasos cerrados con «Continuar». Un paso visto por la barra no cuenta como hecho.
    var completados: Set<PasoAsistentePrimeraEjecucion> = []
    var actualizado: Date?

    init(version: Int = versionActual,
         paso: PasoAsistentePrimeraEjecucion = .uso,
         completado: Bool = false,
         silenciado: Bool = false,
         usos: Set<UsoBrida> = [],
         omitidos: Set<PasoAsistentePrimeraEjecucion> = [],
         completados: Set<PasoAsistentePrimeraEjecucion> = [],
         actualizado: Date? = nil) {
        self.version = version
        self.paso = paso
        self.completado = completado
        self.silenciado = silenciado
        self.usos = usos
        self.omitidos = omitidos
        self.completados = completados
        self.actualizado = actualizado
    }

    /// Tolerante con el progreso guardado por una versión anterior del asistente:
    /// lo que falta se completa con su valor por omisión, sin perder lo demás.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.versionActual
        paso = try c.decodeIfPresent(PasoAsistentePrimeraEjecucion.self, forKey: .paso) ?? .uso
        completado = try c.decodeIfPresent(Bool.self, forKey: .completado) ?? false
        silenciado = try c.decodeIfPresent(Bool.self, forKey: .silenciado) ?? false
        usos = try c.decodeIfPresent(Set<UsoBrida>.self, forKey: .usos) ?? []
        omitidos = try c.decodeIfPresent(Set<PasoAsistentePrimeraEjecucion>.self, forKey: .omitidos) ?? []
        completados = try c.decodeIfPresent(Set<PasoAsistentePrimeraEjecucion>.self, forKey: .completados) ?? []
        actualizado = try c.decodeIfPresent(Date.self, forKey: .actualizado)
    }

    /// Un archivo de una versión distinta no se interpreta a medias.
    var esCompatible: Bool { version == Self.versionActual }

    /// Lo que hay que instalar para lo elegido, sin repetir y en el orden en que se instala.
    var capacidades: [CapacidadBrida] {
        let pedidas = Set(usos.flatMap(\.capacidades))
        return CapacidadBrida.allCases.filter(pedidas.contains)
    }
}

/// Guarda el progreso en el contenedor de datos de esta instancia. Es el único
/// archivo propio del asistente: sin `.build`, sin cachés y sin rutas de usuario.
struct RepositorioProgresoAsistente: Sendable {
    static let nombreArchivo = "primera-ejecucion.json"

    @RutaDeBrida var archivo: URL

    init(directorio: URL = AlmacenBrida.base()) {
        self.init(archivo: directorio.appendingPathComponent(Self.nombreArchivo, isDirectory: false))
    }

    init(archivo: URL) {
        _archivo = RutaDeBrida(archivo)
    }

    /// `nil` si no existe, no se puede leer o no es compatible. Nunca inventa estado.
    func cargar() -> ProgresoAsistentePrimeraEjecucion? {
        guard let datos = try? Data(contentsOf: archivo),
              let progreso = try? JSONDecoder().decode(ProgresoAsistentePrimeraEjecucion.self, from: datos),
              progreso.esCompatible
        else { return nil }
        return progreso
    }

    func guardar(_ progreso: ProgresoAsistentePrimeraEjecucion) throws {
        let carpeta = archivo.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let datos = try codificador.encode(progreso)
        try datos.write(to: archivo, options: .atomic)
        // El progreso no es un secreto, pero sí un dato propio: solo esta cuenta lo lee.
        PermisosBrida.restringir(archivo, a: 0o600, motivo: "progreso del asistente de primera ejecución")
    }
}

// MARK: - Reglas puras

/// Si Brida ya puede trabajar en este Mac sin instalar nada más.
enum PreparacionPuestaEnMarcha: Equatable, Sendable {
    /// Aún no se ha leído, o no se pudo leer: no se afirma nada.
    case sinComprobar
    case lista
    case incompleta

    /// `lista` vale también con la lectura guardada de la última vez. Para decir que falta algo hace falta
    /// una lectura de ahora: una guardada puede ser anterior a lo que se instaló. La falta de motor no cuenta hasta
    /// saber qué modelos hay: uno encendido la desmiente.
    init(motores: EstadoSeccionDatos<RespuestaMotores>, modelos: EstadoSeccionDatos<[FilaModelo]>) {
        let hayMotor = motores.valor?.motores.contains(where: \.listoParaTrabajar)
        let hayModelo = modelos.valor.map { !$0.isEmpty }
        // Un modelo encendido lo demuestra, diga lo que diga de su motor la última pasada del actualizador.
        let hayEncendido = modelos.valor?.contains { $0.modelo.activo || $0.modelo.trabajando } == true
        self = if hayEncendido || (hayMotor == true && hayModelo == true) {
            .lista
        } else if (hayMotor == false && Self.esDeAhora(motores) && hayModelo != nil) || (hayModelo == false && Self.esDeAhora(modelos)) {
            .incompleta
        } else {
            .sinComprobar
        }
    }

    private static func esDeAhora<Valor>(_ lectura: EstadoSeccionDatos<Valor>) -> Bool {
        switch lectura.fase {
        case .cargando, .error: false
        case .vacio, .listo, .obsoleto: !lectura.desdeInstantanea
        }
    }
}

extension MotorCatalogo {
    /// Instalado y sin un fallo declarado por el gestor. Un motor parado se arranca solo cuando hace falta.
    var listoParaTrabajar: Bool {
        let publicado = estado.lowercased()
        let fallos = ["no instalado", "sin salud", "no pasó", "no respondió", "fallido", "error", "bloqueado"]
        guard !fallos.contains(where: publicado.contains) else { return false }
        return publicado.contains("instalado") || versionInstalada?.isEmpty == false
    }
}

enum ReglasAsistentePrimeraEjecucion {
    /// Lo que de verdad está hecho, no los pasos por los que se ha pasado.
    static func hechos(usos: some Collection<UsoBrida>, instalado: Bool,
                       permisos: [EstadoPermisoBrida?]) -> Set<PasoAsistentePrimeraEjecucion> {
        var hechos: Set<PasoAsistentePrimeraEjecucion> = []
        if !usos.isEmpty { hechos.insert(.uso) }
        if instalado { hechos.insert(.descarga) }
        if !permisos.isEmpty, permisos.allSatisfy({ $0 == .concedido }) { hechos.insert(.permisos) }
        return hechos
    }

    /// `true` cuando el paso puede cerrarse con «Continuar». Saltar siempre es posible.
    static func puedeContinuar(desde paso: PasoAsistentePrimeraEjecucion,
                               progreso: ProgresoAsistentePrimeraEjecucion, planResuelto: Bool) -> Bool {
        switch paso {
        case .uso: !progreso.usos.isEmpty
        case .descarga: planResuelto
        case .permisos: true
        }
    }

    /// Si la persona todavía no ha terminado ni silenciado la puesta en marcha.
    static func quedaPendiente(_ progreso: ProgresoAsistentePrimeraEjecucion?) -> Bool {
        guard let progreso else { return true }
        return !progreso.completado && !progreso.silenciado
    }

    /// Se abre sola solo donde falta algo de verdad: con un motor y un modelo que ya sirven no hay nada que
    /// poner en marcha, y mientras no se sabe se espera.
    static func debeAbrirseSolo(_ progreso: ProgresoAsistentePrimeraEjecucion?, preparacion: PreparacionPuestaEnMarcha) -> Bool {
        quedaPendiente(progreso) && preparacion == .incompleta
    }
}

// MARK: - Almacén observable

@Observable
@MainActor
final class AlmacenAsistentePrimeraEjecucion {
    enum Pantalla: Equatable, Sendable {
        case pasos
        case resumen
    }

    private(set) var progreso: ProgresoAsistentePrimeraEjecucion
    private(set) var pantalla: Pantalla = .pasos
    private(set) var errorGuardado: String?
    private(set) var permisos: [PermisoBrida: EstadoPermisoBrida] = [:]
    private(set) var permisosPedidos: Set<PermisoBrida> = []
    private(set) var avisoPermiso: String?
    private(set) var leyendoPermisos = false
    private(set) var pidiendoPermiso: PermisoBrida?

    @ObservationIgnored private let repositorio: RepositorioProgresoAsistente
    @ObservationIgnored private let servicioPermisos: any ServicioPermisosBrida

    init(repositorio: RepositorioProgresoAsistente = RepositorioProgresoAsistente(),
         servicioPermisos: any ServicioPermisosBrida = ServicioPermisosSistema(),
         pasoInicial: PasoAsistentePrimeraEjecucion? = nil) {
        self.repositorio = repositorio
        self.servicioPermisos = servicioPermisos
        progreso = repositorio.cargar() ?? ProgresoAsistentePrimeraEjecucion()
        if let pasoInicial { progreso.paso = pasoInicial }
    }

    var paso: PasoAsistentePrimeraEjecucion { progreso.paso }

    var quedaPendiente: Bool { ReglasAsistentePrimeraEjecucion.quedaPendiente(progreso) }

    var estaSilenciado: Bool { progreso.silenciado }

    var totalPasos: Int { PasoAsistentePrimeraEjecucion.allCases.count }

    private func cambiar(_ cambio: (inout ProgresoAsistentePrimeraEjecucion) -> Void) {
        cambio(&progreso)
        progreso.actualizado = Date()
        guardar()
    }

    func alternarUso(_ uso: UsoBrida) {
        cambiar { $0.usos.formSymmetricDifference([uso]) }
    }

    func marcarSilenciado(_ silenciado: Bool) {
        cambiar { $0.silenciado = silenciado }
    }

    /// «Continuar»: solo avanza si la puerta del paso está abierta.
    func continuar(planResuelto: Bool) {
        guard ReglasAsistentePrimeraEjecucion.puedeContinuar(
            desde: paso, progreso: progreso, planResuelto: planResuelto) else { return }
        avanzar(hecho: true)
    }

    /// «Saltar» no marca nada como hecho.
    func saltar() { avanzar(hecho: false) }

    private func avanzar(hecho: Bool) {
        let actual = paso
        pantalla = actual.siguiente == nil ? .resumen : .pasos
        cambiar {
            if hecho {
                $0.omitidos.remove(actual)
                $0.completados.insert(actual)
            } else {
                $0.omitidos.insert(actual)
                $0.completados.remove(actual)
            }
            $0.paso = actual.siguiente ?? actual
        }
    }

    func volver() {
        if pantalla == .resumen {
            pantalla = .pasos
        } else if let anterior = paso.anterior {
            cambiar { $0.paso = anterior }
        }
    }

    func verResumen() {
        pantalla = .resumen
    }

    func irAPaso(_ destino: PasoAsistentePrimeraEjecucion) {
        pantalla = .pasos
        cambiar { $0.paso = destino }
    }

    func completar() {
        pantalla = .resumen
        cambiar {
            $0.completado = true
            $0.paso = .permisos
        }
    }

    /// Donde Brida ya funciona se da por hecha, aunque nadie la haya recorrido.
    func darPorHechaSiYaFunciona(_ preparacion: PreparacionPuestaEnMarcha) {
        guard preparacion == .lista, quedaPendiente else { return }
        cambiar { $0.completado = true }
    }

    func leerPermisos() async {
        guard !leyendoPermisos else { return }
        leyendoPermisos = true
        defer { leyendoPermisos = false }
        for permiso in PermisoBrida.allCases {
            permisos[permiso] = await servicioPermisos.estado(permiso)
        }
        avisoPermiso = nil
    }

    /// Solo se ejecuta desde el botón de una persona. Nunca al aparecer la vista.
    func pedirPermiso(_ permiso: PermisoBrida) async {
        guard pidiendoPermiso == nil else { return }
        pidiendoPermiso = permiso
        defer { pidiendoPermiso = nil }
        let estado = await servicioPermisos.pedir(permiso)
        permisos[permiso] = estado
        permisosPedidos.insert(permiso)
        avisoPermiso = estado == .noSolicitado
            ? TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.073",
                                  [String(describing: (permiso.titulo.lowercased()))])
            : nil
    }

    func estadoPermiso(_ permiso: PermisoBrida) -> EstadoPermisoBrida? {
        permisos[permiso]
    }

    /// `true` si ya se pidió, macOS aún no lo confirma y hay un ajuste que abrir: el aviso del sistema solo sale una vez.
    func debeOfrecerAjuste(_ permiso: PermisoBrida) -> Bool {
        permisos[permiso] == .noSolicitado && permisosPedidos.contains(permiso) && permiso.ajusteDelSistema != nil
    }

    @discardableResult
    func guardar() -> Bool {
        do {
            try repositorio.guardar(progreso)
            errorGuardado = nil
            return true
        } catch {
            errorGuardado = TextosZona02b.texto("zona02b.primeraejecucionasistenteprimera.067")
            return false
        }
    }
}
