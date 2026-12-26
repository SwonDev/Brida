//
//  ModelosBarra.swift — estado que consume el panel de la barra
//
//  Todo lo que se dibuja sale de esta instantánea. El lector la construye en
//  proceso con el mismo productor que `estado_menu` (catálogo, puertos,
//  libproc y los archivos de estado) y no conserva nada entre pasadas.
//

import Foundation
import GestorModelosCore

public struct NivelRazonamientoBarra: Identifiable, Sendable, Equatable {
    public let clave: String
    public let etiqueta: String
    public var id: String { clave }
}

public struct ModeloBarra: Identifiable, Sendable, Equatable {
    public let id: String
    /// `NombreModelo.visible` de la app, no el id crudo.
    public let nombre: String
    /// Ayuda emergente con el id completo.
    public let identificadorCompleto: String
    public let motor: String?
    public let motorElegido: String?
    public let servidorPropio: Bool
    public var activo: Bool
    public var trabajando: Bool
    public var ramGib: Double?
    public let usuarios: [String]
    public let contexto: Int?
    public let contextoMax: Int?
    public let vision: Bool
    public var opcionesContexto: [Int]
    public let razonamiento: String
    public let razonamientoForzar: Bool
    public let nivelesRazonamiento: [NivelRazonamientoBarra]
    public let motores: [String]
    public let tokS: Double?
    /// Con cuánto contexto arrancó el que está cargado y desde cuándo, si lo cargó Brida.
    public var contextoCargado: Int? = nil
    public var cargadoDesde: Date? = nil
    /// Si ha soltado sus pesos hasta que se use: lo que ocupa ahora y lo que ocupará al contestar.
    public var reposo: MemoriaEnReposo? = nil
    /// Con qué contexto trabaja de verdad: el cargado si está activo y se conoce; si no, el configurado.
    public var contextoActivo: Int? { (activo ? contextoCargado : nil) ?? contexto }
    /// Con cuánto trabaja o se cargará y, si admite más, cuánto: «512K de 1M».
    public var contextoVisible: String? {
        contextoActivo.map { FormatoNumeros.contexto($0, de: contextoMax) }
    }
    /// Si esa opción de contexto es con la que trabaja ahora el modelo.
    public func contextoEsActivo(_ tokens: Int) -> Bool { tokens == contextoActivo }
    /// Motores con su nombre presentable, en el orden estable del catálogo.
    public var motorActual: String? { motorElegido ?? motor }
    /// `true` si el modelo tiene más de un motor y por tanto el selector aporta.
    public var permiteElegirMotor: Bool { motores.count >= 2 }
    /// `true` si hay un nivel de razonamiento real que elegir.
    public var permiteRazonamiento: Bool { !nivelesRazonamiento.isEmpty }
    public var permiteContexto: Bool { !opcionesContexto.isEmpty }
    public var estadoTexto: String {
        if trabajando { return TextosZona02e.t("barra.modelo.estado.trabajando") }
        if activo { return TextosZona02e.t("barra.modelo.estado.cargado") }
        return TextosZona02e.t("barra.modelo.estado.apagado")
    }
}

public struct SueltoBarra: Identifiable, Sendable, Equatable {
    public let pid: Int32
    /// Nil si el vigilante no pudo medirlo: se dice, no se cuenta como cero.
    public let ramGib: Double?
    public let orden: String
    public let puertos: [Int]
    /// Lo que sí se midió cuando falta alguna parte.
    public var minimoGib: Double? = nil
    public var id: Int32 { pid }
    /// El programa que lo lleva dentro o su motor, como se nombran en la app.
    public var nombre: String { ProgramaAjeno.programa(orden) }

    func con(ramGib: Double?, minimoGib: Double? = nil) -> SueltoBarra {
        SueltoBarra(pid: pid, ramGib: ramGib, orden: orden, puertos: puertos, minimoGib: minimoGib)
    }
}

public struct DescargaBarra: Identifiable, Sendable, Equatable {
    public static let estadosEnCurso: Set<String> = [
        "en cola", "preparando", "descargando", "verificando", "probando",
    ]
    public let id: String
    public let que: String
    /// Lo que se lee: el nombre del modelo, sin su autor ni la etiqueta interna del final.
    public var titulo: String {
        let limpio = que.replacing(/\s\([a-z-]+\)$/, with: "")
        return limpio.contains("/") ? NombreModelo.presentable(limpio) : limpio
    }
    public let mensaje: String?
    public let estado: String
    public let bytesTotal: Int64?
    public let bytesHechos: Int64?
    public let destino: String?
    public let archivo: String?
    public let carpeta: String?
    public let origen: String?
    public let creado: Date?
    public let actualizado: Date?
    public let pausable: Bool
    public let motivoNoPausable: String?

    public var enCurso: Bool { Self.estadosEnCurso.contains(estado) }
    public var pendiente: Bool { estado == "pendiente" }
    public var pausada: Bool { estado == "pausada" }
    public var terminada: Bool { !enCurso && !pendiente && !pausada }
    public var porcentaje: Int? {
        guard let total = bytesTotal, total > 0, let hechos = bytesHechos else { return nil }
        return min(100, max(0, Int((Double(hechos) / Double(total) * 100).rounded())))
    }
    public var fraccion: Double {
        guard let total = bytesTotal, total > 0, let hechos = bytesHechos else { return 0 }
        return min(1, max(0, Double(hechos) / Double(total)))
    }
    public var bytesTexto: String? {
        bytesTexto(locale: IdiomaApp.localeActiva)
    }

    public func bytesTexto(locale: Locale) -> String? {
        guard let total = bytesTotal, total > 0, let hechos = bytesHechos else { return nil }
        return TextosZona02e.t("barra.descarga.bytes", FormatoNumeros.bytes(hechos),
                              FormatoNumeros.bytes(total), locale: locale)
    }
    public var destinoCorto: String? {
        guard let destino, !destino.isEmpty else { return nil }
        var texto = destino
        if texto.hasPrefix("/Volumes/") { texto.removeFirst("/Volumes/".count) }
        if texto.hasSuffix("/hub") { texto.removeLast("/hub".count) }
        if texto.hasPrefix("/") { texto.removeFirst() }
        return texto
    }
    /// Destino por el nombre de su almacenamiento, no por la ruta. Sin inventario, lo de antes
    /// (`destinoCorto`); con inventario y sin coincidencia, el volumen está desconectado.
    public func destinoVisible(en inventario: InventarioAlmacenamientos?,
                               troncal: NombreAlmacenamiento) -> String? {
        guard let destino, !destino.isEmpty else { return nil }
        guard let inventario else { return destinoCorto }
        if let almacenamiento = inventario.almacenamiento(paraRuta: destino) {
            return TextosZona02e.t("barra.destino.almacenamiento", almacenamiento.nombreVisible(troncal: troncal))
        }
        let componentes = destino.split(separator: "/")
        if destino.hasPrefix("/Volumes/"), componentes.count >= 2 {
            return TextosZona02e.t("barra.destino.no-conectado", String(componentes[1]))
        }
        return TextosZona02e.t("barra.destino.sin-conectado")
    }

    public var archivoTexto: String? {
        guard let archivo, !archivo.isEmpty else { return nil }
        return (archivo as NSString).lastPathComponent
    }
}

public struct AvisoBarra: Identifiable, Sendable, Equatable {
    public let id: String
    public let texto: String
    public let severidad: String?
    public let fecha: Date?
    /// La acción que propone el productor: `reintentar:<caso>`, `recargar:<chat>`, `arreglar:<id>` o `reparar-rutas`.
    public let accion: String?
    /// El volumen que nombra el aviso, leído del texto original: el visible puede estar en otro idioma.
    var volumen: String?

    /// El caso de una prueba pesada agotada, validado como lo hace el menú vivo.
    public var casoReintento: String? {
        guard let accion, accion.hasPrefix("reintentar:") else { return nil }
        return AccionBarra.casoPrueba(String(accion.dropFirst("reintentar:".count)))
    }

    /// El chat que no volvió a responder, validado como lo hace el menú vivo.
    public var chatRecarga: String? {
        guard let accion, accion.hasPrefix("recargar:") else { return nil }
        return AccionBarra.chat(String(accion.dropFirst("recargar:".count)))
    }

    /// Dónde se resuelve, si no es reintentar, recargar ni un harness.
    public var destino: DestinoAviso { DestinoAviso(clave: id, accion: accion) }

    /// Clave de un aviso de harness: lo produce la propia barra y se resuelve en «Conectar» o se descarta.
    public var claveHarness: String? {
        guard let accion, accion.hasPrefix(Self.prefijoHarness) else { return nil }
        return String(accion.dropFirst(Self.prefijoHarness.count))
    }

    fileprivate static let prefijoHarness = "harness:"
}

extension AvisoBarra {
    /// Va como `info`: la cifra de avisos sin resolver es la del vigilante, igual aquí que en la app.
    init(_ aviso: AvisoHarness) {
        self.init(id: Self.prefijoHarness + aviso.id, texto: aviso.texto, severidad: "info", fecha: nil,
                  accion: Self.prefijoHarness + aviso.id)
    }
}

public struct DetectadoBarra: Identifiable, Sendable, Equatable {
    public let repo: String
    public let gib: Double
    public let formato: String
    public let vision: Bool
    public var id: String { repo }
    public var meta: String {
        var partes = [FormatoNumeros.bytes(gib: gib), formato == "mlx" ? "MLX" : "Hugging Face"]
        if vision { partes.append(TextosZona02e.t("barra.detectado.vision")) }
        return partes.joined(separator: " · ")
    }
}

public struct CuentaBarra: Identifiable, Sendable, Equatable {
    public let clave: String
    public let nombre: String
    public let vinculada: Bool
    public var id: String { clave }
    public var accion: String { vinculada ? TextosZona02e.t("barra.cuenta.desvincular") : TextosZona02e.t("barra.cuenta.vincular") }
}

public struct ModeloImagenBarra: Identifiable, Sendable, Equatable {
    public let id: String
    public let puerto: Int
    public let activo: Bool
    public let segundosPorImagen: Double?
}

/// Un servidor de motores y su puerto (VISION §4.1): qué instancia sirve, en qué
/// puerto, si responde y a qué modelo. Lo alimenta el lector con los datos que ya
/// recoge la pasada (instancias, /health y libproc), sin consultas nuevas.
public struct ServidorBarra: Identifiable, Sendable, Equatable {
    public let id: String
    /// Clave cruda para las acciones: la instancia del harness («omp») o el id del modelo.
    public let clave: String
    /// Nombre presentable: la instancia del harness o el nombre del modelo.
    public let nombre: String
    /// Motor que sirve (clave del catálogo), si se conoce.
    public let motor: String?
    public let puerto: Int?
    /// Puerto interno de la instancia: el proceso del modelo escucha en él.
    public let backendPuerto: Int?
    /// Si el puerto escucha y responde a /health.
    public let activo: Bool
    /// Id del modelo que sirve, si lo publica su /health.
    public let modelo: String?
    public let enVuelo: Bool
    /// Huella física del proceso que sirve, si se pudo medir.
    public let huellaGib: Double?
    /// Si es un servidor dedicado al modelo (servicio propio del catálogo).
    public let propio: Bool
    /// El puerto lo fijó la persona: Brida no lo cambia.
    public var puertoFijo = false

    public var estadoTexto: String { activo ? TextosZona02e.t("barra.motor.estado.en-marcha") : TextosZona02e.t("barra.motor.estado.parado") }
}

public struct InstantaneaBarra: Sendable, Equatable {
    public var capturado: Date
    public var modelos: [ModeloBarra]
    public var sueltos: [SueltoBarra]
    public let wiredGib: Double
    public let ramTotalGib: Double
    public var descargas: [DescargaBarra]
    public var avisos: [AvisoBarra]
    /// Los `info` del vigilante, en orden del más reciente al más antiguo.
    public var historialAvisos: [AvisoBarra]
    public var detectados: [DetectadoBarra]
    public var modelosImagen: [ModeloImagenBarra]
    public let cuentas: [CuentaBarra]
    public let discoLibreGib: Double?
    public let discoTotalGib: Double?
    public let actualizandoMotores: Bool
    public let vigilanteUltima: Date?
    /// Los motores, como los cuenta el servicio. Los pone quien lleva el panel: leerlos lanza un proceso.
    var motores: LecturaMotoresBarra = .leyendo
    /// Cuándo cambió algo de los motores por última vez.
    var motoresTocados: Date?
    /// Generaciones completadas del registro de trabajos (lectura en proceso, con caché).
    public var generaciones: GeneracionesBarra = .vacias
    /// Nombre del perfil de rendimiento activo. Nil en instantáneas sin lectura del perfil.
    public var perfilRendimiento: String? = nil
    /// Resumen del Autopiloto para la fila de la barra. Vacío si no hay lectura.
    public var autopiloto: ResumenAutopilotoBarra = .vacio
    /// Motores de `motores-descubrir` para la barra (`NovedadesBarra.swift`). Nil si
    /// `motores-descubrir` nunca dio una lectura válida.
    public var candidatosS120: [CandidatoNovedad]? = nil
    /// Almacenamientos conectados y origen de modelos y motores. Nil sin `almacenamientos.json`.
    public var almacenamientos: InventarioAlmacenamientos? = nil
    /// Retención real (`retencion.json`). Nil si no se pudo leer: el pie no cita ninguna cifra.
    public var retencion: RetencionBarra? = nil
    /// Volumen al que pertenecen las cifras de `disco.json` y si está conectado.
    public var discoNombre: String? = nil
    public var discoConectado: Bool? = nil
    /// Techo seguro de memoria para este Mac (perfil de hardware). Nil sin lectura del perfil.
    public var paraModelosGib: Double? = nil
    /// Nivel de presión de memoria del sistema: 1 normal, 2 elevado, 4 crítico. Nil sin dato.
    public var presionMemoria: Int? = nil
    /// Servidores de motores con su puerto y estado (VISION §4.1). Vacío si nada lo declara.
    public var servidores: [ServidorBarra] = []

    /// Ollama y LM Studio abiertos fuera de Brida: ocupan memoria, pero no los gestiona ni los cierra.
    public var externos: [ExternoBarra] = []

    /// Servicios de búsqueda y clasificación en marcha.
    public var servicios: [ServicioBarra] = []

    /// La memoria en uso de todo el Mac. Nil sin lectura.
    public var memoriaUsadaGib: Double? = nil
    /// Los procesos que ya están en la cuenta de los modelos, sin buscar a sus hijos: no son «otros programas».
    public var pidsDeModelos: Set<Int32> = []

    public var modelosCargados: [ModeloBarra] { modelos.filter(\.activo) }
    public var modelosApagados: [ModeloBarra] { modelos.filter { !$0.activo } }
    /// La memoria de cada cosa que ocupa sitio con un modelo: cargados, sueltos, aplicaciones externas y servicios.
    private var medidasDeMemoria: [Double?] {
        (modelosCargados.map(\.ramGib) + sueltos.map(\.ramGib) + externos.map(\.ramGib)).map { medida in
            medida.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        } + servicios.map(\.ramGib)   // en reposo miden casi cero, y es un dato
    }

    /// Lo que suman las medidas que sí hay; con alguna que falte es un mínimo, no el total.
    public var ramConocida: Double {
        (medidasDeMemoria + sueltos.map(\.minimoGib) + externos.map(\.minimoGib)).compactMap(\.self).reduce(0, +)
    }

    /// El total, solo si no falta ninguna medida.
    public var ramEnModelos: Double? {
        medidasDeMemoria.contains(nil) ? nil : ramConocida
    }
    public var descargasEnCurso: [DescargaBarra] { descargas.filter(\.enCurso) }
    public var descargasPausadas: [DescargaBarra] { descargas.filter(\.pausada) }
    public var descargasPendientes: [DescargaBarra] { descargas.filter(\.pendiente) }

    /// Swap usada y total (GiB), leída de `vm.swapusage`. Nil si no se puede leer.
    public var swapUsadaGib: Double? = nil
    public var swapTotalGib: Double? = nil

    /// Tareas que cabecera, franja, resumen de Actividad y apertura por omisión cuentan
    /// lo mismo: generaciones en curso, descargas en curso, pausadas y pendientes.
    public var tareasEnCurso: Int {
        generaciones.enCurso.count + descargasEnCurso.count + descargasPausadas.count + descargasPendientes.count
    }
    public var descargasTerminadas: [DescargaBarra] {
        Array(descargas.filter(\.terminada).prefix(6))
    }
    public var descargaActiva: DescargaBarra? { descargasEnCurso.first }
    public var hayMemoriaEnUso: Bool { !modelosCargados.isEmpty || !sueltos.isEmpty || !externos.isEmpty || servicios.contains(where: \.ocupaMemoria) }
    public var avisosResumen: String? {
        guard let primero = avisos.first else { return nil }
        return primero.texto
    }
    /// Los que contestan ahora con un modelo.
    var motoresEnMarcha: Set<String> {
        Set(modelosCargados.compactMap(\.motorActual) + servidores.filter(\.activo).compactMap(\.motor))
    }
}

public enum OrigenIndicadorMemoriaBarra: Sendable, Equatable {
    case modelos
    case sistema
    case sinModelos
    case sinLectura
}

/// Valor seguro que el icono puede presentar sin confundir modelos con memoria del Mac.
public struct IndicadorMemoriaBarra: Sendable, Equatable {
    public let origen: OrigenIndicadorMemoriaBarra
    public let lecturaGib: Double?
    public let aviso: String?
    public let textoIcono: String?
    public let resumenPanel: String
    public let valorAccesible: String
    /// Techo seguro conocido al resolver; nil si no hay perfil de hardware.
    public let techoGib: Double?

    /// Fracción de la lectura frente al techo seguro; nil sin techo o sin lectura.
    public var fraccionTecho: Double? {
        guard let lecturaGib, let techoGib, techoGib > 0 else { return nil }
        return min(1, max(0, lecturaGib / techoGib))
    }

    public var descripcionAccesible: String { "Brida, \(valorAccesible)" }

    private init(origen: OrigenIndicadorMemoriaBarra, lecturaGib: Double?, aviso: String?,
                 textoIcono: String?, resumenPanel: String, valorAccesible: String,
                 techoGib: Double?) {
        self.origen = origen
        self.lecturaGib = lecturaGib
        self.aviso = aviso
        self.textoIcono = textoIcono
        self.resumenPanel = resumenPanel
        self.valorAccesible = valorAccesible
        self.techoGib = techoGib
    }

    /// Usa la suma por modelo solo si todas las huellas activas están disponibles.
    /// Si el estado falta, es obsoleto o está incompleto, muestra `wired` con una marca.
    public static func resolver(instantanea: InstantaneaBarra?, estadoObsoleto: Bool = false,
                                lecturaDirectaGib: Double? = nil) -> IndicadorMemoriaBarra {
        guard let instantanea else {
            return fallback(lecturaDirectaGib, instantanea: nil,
                            motivo: TextosZona02e.t("barra.indicador.sin-lectura-motivo"),
                            resumenPanel: TextosZona02e.t("barra.indicador.sin-lectura-resumen"))
        }
        if estadoObsoleto {
            return fallback(lecturaDirectaGib, instantanea: instantanea,
                            motivo: TextosZona02e.t("barra.indicador.obsoleto-motivo"),
                            resumenPanel: TextosZona02e.t("barra.indicador.obsoleto-resumen"))
        }

        guard instantanea.hayMemoriaEnUso else {
            return IndicadorMemoriaBarra(
                origen: .sinModelos, lecturaGib: nil, aviso: nil, textoIcono: nil,
                resumenPanel: TextosZona02e.t("barra.formato.sin-modelos"),
                valorAccesible: TextosZona02e.t("barra.indicador.accesible-sin-modelos"),
                techoGib: instantanea.paraModelosGib
            )
        }
        guard let total = instantanea.ramEnModelos else {
            return fallback(nil, instantanea: instantanea,
                            motivo: TextosZona02e.t("barra.indicador.huella-faltante"),
                            resumenPanel: TextosZona02e.t("barra.indicador.huella-incompleta"))
        }
        let cifra = Self.cifraConTecho(total, techo: instantanea.paraModelosGib)
        let resumen = TextosZona02e.t("barra.indicador.accesible-modelos", FormatoNumeros.gib(total))
        return IndicadorMemoriaBarra(
            origen: .modelos, lecturaGib: total, aviso: nil, textoIcono: cifra,
            resumenPanel: resumen, valorAccesible: resumen,
            techoGib: instantanea.paraModelosGib
        )
    }

    private static func fallback(_ directa: Double?, instantanea: InstantaneaBarra?, motivo: String,
                                 resumenPanel: String) -> IndicadorMemoriaBarra {
        // La memoria fija puede quedarse por debajo de lo que ya se midió: nunca se enseña menos que eso.
        let sistema = [directa, instantanea?.wiredGib].compactMap(validar).first
        let lectura = [sistema, validar(instantanea?.ramConocida)].compactMap(\.self).max()
        guard let lectura else {
            let aviso = "\(motivo) " + TextosZona02e.t("barra.indicador.sin-lectura-sistema")
            return IndicadorMemoriaBarra(
                origen: .sinLectura, lecturaGib: nil, aviso: aviso, textoIcono: "?",
                resumenPanel: TextosZona02e.t("barra.indicador.memoria-no-disponible"),
                valorAccesible: TextosZona02e.t("barra.indicador.accesible-no-disponible", aviso),
                techoGib: instantanea?.paraModelosGib
            )
        }
        if let sistema, lectura > sistema {
            // La memoria fija no llega ni a lo ya medido: se enseña esa suma, que es un mínimo.
            let aviso = TextosZona02e.t("barra.modelos-barra.muestra-suma-si-pudo-medir", motivo)
            return IndicadorMemoriaBarra(
                origen: .sistema, lecturaGib: lectura, aviso: aviso,
                textoIcono: "≈\(cifraCompacta(lectura))",
                resumenPanel: TextosZona02e.t("barra.modelos-barra.falta-medir-algun-modelo"),
                valorAccesible: TextosZona02e.t("barra.modelos-barra.menos-modelos", FormatoNumeros.gib(lectura), aviso),
                techoGib: instantanea?.paraModelosGib
            )
        }
        let aviso = TextosZona02e.t("barra.modelos-barra.muestra-memoria-fija-total-mac", motivo)
        return IndicadorMemoriaBarra(
            origen: .sistema, lecturaGib: lectura, aviso: aviso,
            textoIcono: "≈\(cifraCompacta(lectura))",
            resumenPanel: (instantanea?.ramConocida ?? 0) > 0
                ? TextosZona02e.t("barra.modelos-barra.medida-total-mac-falta-algun-modelo")
                : TextosZona02e.t("barra.formato.sin-medida-modelo"),
            valorAccesible: TextosZona02e.t("barra.formato.aproximada", FormatoNumeros.gib(lectura), aviso),
            techoGib: instantanea?.paraModelosGib
        )
    }

    private static func validar(_ valor: Double?) -> Double? {
        guard let valor, esMedible(valor) else { return nil }
        return valor
    }

    private static func esMedible(_ valor: Double) -> Bool {
        valor.isFinite && valor > 0
    }

    private static func cifraCompacta(_ gib: Double) -> String {
        if gib >= 1 { return FormatoNumeros.gib(gib.rounded()) }
        let mib = (gib * 1024).rounded()
        return mib == 0 ? "<1 MB" : FormatoNumeros.memoria(Int64(mib) * 1_048_576)
    }

    /// Cifra del icono frente al techo seguro: «42,3 / 85 GB» cuando hay techo, y
    /// la cifra compacta de siempre cuando no lo hay.
    private static func cifraConTecho(_ gib: Double, techo: Double?) -> String {
        guard let techo, techo > 0 else { return cifraCompacta(gib) }
        return "\(FormatoNumeros.decimal(gib, fraccion: 0...1)) / \(FormatoNumeros.gib(techo.rounded()))"
    }

    /// Lo que la franja y la sección dicen cuando el indicador no trae cifra: el origen decide
    /// el texto, para que ninguna contradiga al icono ni a las secciones (coherencia de estado).
    public var textoSinCifra: String {
        switch origen {
        case .sinModelos: return TextosZona02e.t("barra.formato.sin-modelos")
        case .sinLectura: return TextosZona02e.t("barra.comun.sin-lectura")
        case .modelos, .sistema: return TextosZona02e.t("barra.comun.sin-lectura")
        }
    }
}

/// Color de estado del icono y de la cabecera, con los tokens de `DESIGN.md`.
public enum TonoEstadoBarra: String, Sendable, Equatable, CaseIterable {
    case activo, trabajando, error, desconocido

    /// Cómo se anuncia el tono con VoiceOver, junto a la cifra del icono.
    public var textoAccesible: String {
        switch self {
        case .activo: return TextosZona02e.t("barra.tono.activo")
        case .trabajando: return TextosZona02e.t("barra.tono.trabajando")
        case .error: return TextosZona02e.t("barra.tono.error")
        case .desconocido: return TextosZona02e.t("barra.tono.desconocido")
        }
    }
}

/// Estado global en una frase y su tono. El icono, la franja «De un vistazo» y la
/// cabecera lo comparten, y sale de la misma instantánea que el indicador de
/// memoria: nunca se contradicen entre sí.
public struct EstadoGlobalBarra: Sendable, Equatable {
    public let tono: TonoEstadoBarra
    public let frase: String

    public init(tono: TonoEstadoBarra, frase: String) {
        self.tono = tono
        self.frase = frase
    }

    /// Resuelve el estado global con el mismo indicador que ya resolvió la barra.
    public static func resolver(estado: EstadoBarra, instantanea: InstantaneaBarra?,
                                obsoleta: Bool, indicador: IndicadorMemoriaBarra?) -> EstadoGlobalBarra {
        switch estado {
        case let .error(motivo):
            return EstadoGlobalBarra(tono: .error, frase: motivo)
        case .cargando:
            return EstadoGlobalBarra(tono: .desconocido, frase: TextosZona02e.t("barra.estado-global.leyendo"))
        case .viva, .obsoleta:
            break
        }
        guard let instantanea else {
            return EstadoGlobalBarra(tono: .desconocido, frase: TextosZona02e.t("barra.estado-global.leyendo"))
        }
        if obsoleta {
            return EstadoGlobalBarra(tono: .trabajando,
                                     frase: TextosZona02e.t("barra.estado-global.obsoleto"))
        }
        if let error = instantanea.avisos.first(where: { $0.severidad == "error" }) {
            return EstadoGlobalBarra(tono: .error, frase: FormatoBarra.resumenAviso(error.texto))
        }
        let avisos = ConteoAvisosBrida.pendientes(severidades: instantanea.avisos.compactMap(\.severidad))
        if avisos > 0 {
            return EstadoGlobalBarra(tono: .trabajando,
                                     frase: avisos == 1 ? TextosZona02e.t("barra.estado-global.aviso-uno") : TextosZona02e.t("barra.estado-global.avisos", avisos))
        }
        // Con el Mac al límite, la distancia al techo de los modelos ya no es la noticia.
        let alLimite = instantanea.presionMemoria.map { $0 >= 4 } ?? false
        if !alLimite, let fraccion = indicador?.fraccionTecho, fraccion >= 0.9 {
            return EstadoGlobalBarra(tono: .trabajando, frase: TextosZona02e.t("barra.formato.techo-seguro"))
        }
        if let presion = instantanea.presionMemoria, presion >= 2 {
            return EstadoGlobalBarra(tono: .trabajando, frase: TextosZona02e.t("barra.formato.mac-justo"))
        }
        if let aviso = instantanea.avisos.first(where: { $0.claveHarness != nil }) {
            return EstadoGlobalBarra(tono: .trabajando, frase: aviso.texto)
        }
        // Las tareas se cuentan antes de la guarda de memoria: una descarga en curso o
        // pendiente no exige un modelo cargado, y la cabecera debe contar lo mismo que
        // la franja y la sección de Actividad.
        let tareas = instantanea.tareasEnCurso
        if !instantanea.hayMemoriaEnUso {
            guard tareas > 0 else {
                return EstadoGlobalBarra(tono: .desconocido, frase: TextosZona02e.t("barra.estado-global.sin-modelos"))
            }
            return EstadoGlobalBarra(tono: .trabajando,
                                     frase: TextosZona02e.t(tareas == 1 ? "barra.estado-global.sin-modelos-tarea"
                                                                              : "barra.estado-global.sin-modelos-tareas", tareas))
        }
        if tareas > 0 {
            return EstadoGlobalBarra(tono: .activo,
                                     frase: TextosZona02e.t(tareas == 1 ? "barra.estado-global.estable-tarea"
                                                                              : "barra.estado-global.estable-tareas", tareas))
        }
        return EstadoGlobalBarra(tono: .activo, frase: TextosZona02e.t("barra.estado-global.todo-estable"))
    }
}

public enum EstadoBarra: Sendable, Equatable {
    case cargando
    case viva(InstantaneaBarra)
    /// La última lectura falló pero se conserva una instantánea anterior.
    case obsoleta(InstantaneaBarra, motivo: String)
    case error(String)
}

public struct MensajeBarra: Identifiable, Sendable, Equatable {
    public enum Tono: Sendable, Equatable { case informacion, error }
    public let id = UUID()
    public let texto: String
    public let tono: Tono
}

public enum FormatoBarra {
    /// Una medida que falta se dice con palabras, o con «≈» si se midió una parte: nunca sale como «0».
    public static func memoria(_ valor: Double?, minimo: Double? = nil) -> String {
        valor.map(FormatoNumeros.gib) ?? minimo.map { "≈\(FormatoNumeros.gib($0))" } ?? TextosZona02e.t("barra.modelo.memoria-sin-medir")
    }

    public static func porcentaje(_ fraccion: Double) -> String {
        FormatoNumeros.porCiento("\(Int((min(1, max(0, fraccion)) * 100).rounded()))")
    }

    public static func frescura(_ fecha: Date?, ahora: Date = Date()) -> String {
        guard let fecha else { return TextosZona02e.t("barra.formato.ultima") }
        let segundos = max(0, Int(ahora.timeIntervalSince(fecha)))
        if segundos < 5 { return TextosZona02e.t("barra.formato.hace-segundos", segundos) }
        if segundos < 60 { return TextosZona02e.t("barra.formato.hace-segundos", segundos) }
        let minutos = segundos / 60
        if minutos < 90 { return TextosZona02e.t("barra.formato.hace-minutos", minutos) }
        let horas = Int((Double(minutos) / 60).rounded())
        if horas < 48 { return TextosZona02e.t("barra.formato.hace-horas", horas) }
        return TextosZona02e.t("barra.formato.hace-dias", minutos / (24 * 60))
    }

    /// Resumen legible de un aviso del vigilante: quita los paréntesis
    /// internos y las coletillas de revisión; el texto completo sigue en el
    /// desplegable. Sin inventar contenido: solo se recorta lo que no aporta.
    public static func resumenAviso(_ texto: String) -> String {
        let compacto = texto.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        var limpio = ""
        var nivel = 0
        for caracter in compacto {
            if "(（".contains(caracter) { nivel += 1; continue }
            if ")）".contains(caracter) { nivel = max(0, nivel - 1); continue }
            if nivel == 0 { limpio.append(caracter) }
        }
        for coletilla in ["Revisar a mano.", "No se reintenta solo.", "no se reintenta solo."] {
            limpio = limpio.replacingOccurrences(of: coletilla, with: "", options: .caseInsensitive)
        }
        if let punto = limpio.firstIndex(where: { ";；".contains($0) }) {
            limpio = String(limpio[..<punto])
        }
        limpio = limpio.trimmingCharacters(in: .whitespacesAndNewlines)
        while limpio.contains("  ") { limpio = limpio.replacingOccurrences(of: "  ", with: " ") }
        limpio = limpio.replacing(#/ (?=[.»”。])/#, with: "")
        if let ultimo = limpio.last, !".»”。…".contains(ultimo) {
            limpio += IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva) == "zh-Hans" ? "。" : "."
        }
        if limpio.count > 170 {
            let recorte = limpio.prefix(170)
            // En chino no hay espacios entre palabras: se corta donde toque.
            let ultimo = recorte.suffix(40).lastIndex(of: " ") ?? recorte.endIndex
            limpio = String(recorte[..<ultimo]) + "…"
        }
        return limpio
    }

    public static func horaRelativa(_ fecha: Date?, ahora: Date = Date()) -> String {
        guard let fecha else { return "" }
        let segundos = max(0, Int(ahora.timeIntervalSince(fecha)))
        if segundos < 60 { return TextosZona02e.t("barra.formato.hace-segundos", segundos) }
        let minutos = segundos / 60
        if minutos < 90 { return TextosZona02e.t("barra.formato.hace-minutos", minutos) }
        let horas = Int((Double(minutos) / 60).rounded())
        if horas < 48 { return TextosZona02e.t("barra.formato.hace-horas", horas) }
        return TextosZona02e.t("barra.formato.hace-dias", minutos / (24 * 60))
    }
}

// MARK: - Estados de captura

// Solo para las capturas: transforman una instantánea real en los estados que
// no se pueden provocar sin escribir en el backend (vacío, pausa, datos
// viejos). La interfaz que los usa es exactamente la misma.
public extension InstantaneaBarra {
    /// La misma lectura con algún cambio.
    internal func con(_ cambio: (inout InstantaneaBarra) -> Void) -> InstantaneaBarra {
        var copia = self
        cambio(&copia)
        return copia
    }

    func paraCapturaVacia() -> InstantaneaBarra {
        con {
            $0.capturado = Date()
            $0.modelos = modelos.map { $0.comoApagado() }
            ($0.sueltos, $0.descargas, $0.detectados, $0.modelosImagen) = ([], [], [], [])
            ($0.avisos, $0.historialAvisos, $0.externos, $0.servicios) = ([], [], [], [])
        }
    }

    func reemplazarAvisos(_ avisos: [AvisoBarra], historial: [AvisoBarra]? = nil) -> InstantaneaBarra {
        con {
            $0.avisos = avisos
            if let historial { $0.historialAvisos = historial }
        }
    }

    func paraCapturaObsoleta() -> InstantaneaBarra { con { $0.capturado = Date().addingTimeInterval(-120) } }

    /// Solo captura: acerca la memoria en uso al techo seguro y sube la presión, para
    /// fotografiar el estado de carga máxima sin llenar el Mac de verdad.
    func paraCapturaCargaMaxima() -> InstantaneaBarra {
        guard let techo = paraModelosGib, techo > 0,
              let indice = modelos.firstIndex(where: { $0.activo && ($0.ramGib ?? 0) > 0 }) else { return self }
        let resto = modelos.enumerated().filter { $0.offset != indice }
            .compactMap { $0.element.ramGib }.reduce(0, +)
        return con {
            $0.modelos[indice].ramGib = max(0.1, techo * 0.93 - resto)
            $0.presionMemoria = 2
        }
    }

    func paraCapturaPausada() -> InstantaneaBarra {
        con {
            if !descargas.contains(where: { $0.enCurso || $0.pausada }) { $0.descargas.insert(descargaDeCaptura(), at: 0) }
            $0.descargas = $0.descargas.map { $0.enCurso ? $0.comoPausada() : $0 }
        }
    }

    func paraCapturaDescargando() -> InstantaneaBarra {
        con { if !descargas.contains(where: \.enCurso) { $0.descargas.insert(descargaDeCaptura(), at: 0) } }
    }

    /// Descarga de muestra, tomada de una instantánea real, para los estados
    /// que no se dan solos al capturar (pausa y descarga en curso).
    private func descargaDeCaptura() -> DescargaBarra {
        let ahora = Date()
        return DescargaBarra(
            id: "captura-sulphur", que: "SulphurAI/Sulphur-3",
            mensaje: "descargando SulphurAI/Sulphur-3", estado: "descargando",
            bytesTotal: 40_225_724_328, bytesHechos: 27_118_344_008,
            destino: "/volumen-simulado/AI/huggingface", archivo: "s3.safetensors",
            carpeta: "checkpoints", origen: "hf", creado: ahora.addingTimeInterval(-900),
            actualizado: ahora.addingTimeInterval(-60), pausable: true,
            motivoNoPausable: nil
        )
    }
}

public extension ModeloBarra {
    func comoApagado() -> ModeloBarra {
        var copia = self
        (copia.activo, copia.trabajando, copia.ramGib) = (false, false, nil)
        return copia
    }
}

public extension DescargaBarra {
    func comoPausada() -> DescargaBarra {
        DescargaBarra(
            id: id, que: que, mensaje: mensaje, estado: "pausada", bytesTotal: bytesTotal,
            bytesHechos: bytesHechos, destino: destino, archivo: archivo, carpeta: carpeta,
            origen: origen,
            creado: creado, actualizado: actualizado, pausable: true,
            motivoNoPausable: motivoNoPausable
        )
    }
}
