//
//  MotorDatos.swift — proyección del catálogo de `motores`, medidas de
//  `benchmark-multimedia` y uso `uso`
//
//  Los estados y valores llegan del gestor. Los metadatos ausentes permanecen
//  ausentes; «sin dato» se reserva para campos de presentación sin valor. Los
//  enlaces se construyen solo desde un origen oficial reconocido, nunca desde
//  texto libre.
//

import Foundation
import GestorModelosCore

/// Cada modalidad conserva la métrica que publica `benchmark-multimedia`.
enum ModalidadMedidaMotor: String, Sendable, Equatable {
    case generacion, imagen, video, voz = "audio_voz", musica
    case tresD = "3d", embeddings, decision

    var titulo: String {
        switch self {
        case .generacion: TextosZona02b.texto("zona02b.motordatosswift.001")
        case .imagen: TextosZona02b.texto("zona02b.motordatosswift.002")
        case .video: TextosZona02b.texto("zona02b.motordatosswift.003")
        case .voz: TextosZona02b.texto("zona02b.motordatosswift.004")
        case .musica: TextosZona02b.texto("zona02b.motordatosswift.005")
        case .tresD: "3D"
        case .embeddings: TextosZona02b.texto("zona02b.motordatosswift.006")
        case .decision: TextosZona02b.texto("zona02b.motordatosswift.007")
        }
    }
}

struct MedidaMotor: Sendable, Equatable {
    let modalidad: ModalidadMedidaMotor
    let etiqueta: String
    let unidad: String
    let cifra: String
    /// De qué es la cifra cuando un tiempo a secas no lo dice: «por segundo de vídeo».
    var pie: String?
    let fecha: String?
    let muestra: String?
    let modelo: String?
    let version: String?
    let detalle: String?

    /// La modalidad y la métrica quedan visibles junto a la cifra. Con pie, «por segundo de vídeo» ya dice de qué es.
    var rotulo: String { pie == nil ? "\(modalidad.titulo) · \(etiqueta)" : modalidad.titulo }

    /// Etiqueta accesible de la cifra, con la modalidad, la métrica y, si toca, que es histórica.
    func etiquetaAccesible(historica: Bool) -> String {
        let base = ["\(rotulo): \(cifra)", pie].compactMap(\.self).joined(separator: " ")
        return historica ? TextosZona02b.texto("zona02b.motordatosswift.009", [String(describing: (base))]) : base
    }

    var procedencia: String {
        var partes: [String] = []
        if let modelo { partes.append(modelo) }
        if let version { partes.append(TextoLegible.limpiar(version)) }
        if let fecha { partes.append(FormatoNumeros.fecha(texto: fecha)) }
        if let muestra { partes.append(muestra) }
        if let detalle { partes.append(detalle) }
        return partes.joined(separator: " · ")
    }
}

/// Tono de una celda de estado: la palabra y el icono van siempre juntos; el
/// color acompaña, nunca informa por sí solo.
enum TonoEstadoMotor: Sendable, Equatable {
    case activo, trabajando, error, neutro
}

/// Cómo se pinta la situación de un motor en la tabla.
struct PresentacionEstadoMotor: Sendable, Equatable {
    let texto: String
    let icono: IconoBrida
    let tono: TonoEstadoMotor
    /// Insignia con borde en vez de icono y texto: solo para lo que pide algo a la persona.
    let usaInsignia: Bool
}

struct FilaMotor: Identifiable, Sendable, Equatable {
    let id: String
    let situacion: SituacionMotor
    /// Por qué está así, en una frase. Nil si la palabra ya lo dice todo.
    let porque: String?
    let versionInstalada: String?
    /// La que hay en su carpeta sin estar activa.
    let versionEnDisco: String?
    let versionDisponible: String?
    let origen: String?
    let hash: String?
    let salud: String
    let compatibles: [String]
    /// Solo modalidades explícitas de `motores`, normalizadas y en orden fijo.
    let modalidades: [ModalidadBrida]
    /// Modalidades especializadas o nuevas fuera de la taxonomía general se conservan.
    let modalidadesFueraTaxonomia: [String]
    let benchmark: BenchmarkMotor?
    /// Medida destacada con su modalidad, unidad, fecha y tamaño de muestra.
    let mejorMedida: MedidaMotor?
    let canal: String?
    let canalMotivo: String?
    let motivoFijacion: String?
    let sinServidor: String?
    /// Modelos que conservan la compilación anterior a la que instala Brida.
    let modelosEnVersionAnterior: [String]
    let verificacion: String?
    let comprobado: String?
    let actualizacionPendiente: Bool?
    /// Versión anterior citada en el texto histórico de `estado` como respaldo.
    /// Es procedencia, nunca un indicador de actualización pendiente.
    let versionRespaldo: String?
    // Tipo, alias y modelos instalados/conocidos del motor.
    let tipoB23: TipoMotor?
    let aliasB23: [String]
    let modelosB23: [ModeloMotor]
    let modelosConocidosB23: [ModeloMotor]
    let notasRelease: String?
    /// Lo que declara el backend: solo con  se ofrece instalar.
    let instalable: Bool?
    /// Causa cuando el backend declara que no puede instalarlo.
    let motivoNoInstalable: String?
    /// Aviso de rendimiento por falta de memoria (aditivo): solo si el backend lo publica.
    let avisoMemoria: String?
    let avisosSeguridad: [String]
    let frenos: [FrenoMotor]
    let versionSegura: String?
    let versionPropia: Bool
    let desinstalable: Bool
    let motivoNoDesinstalable: String?
    let desinstalado: DesinstalacionMotor?
    // Motor externo de última prioridad. Ausentes en los demás.
    let externo: Bool
    let prioridadUltima: Bool
    let modelosDir: String?
    let modelosEnTroncal: Bool?
    let appRuta: String?
    let avisoAlmacenamiento: String?
    let avisoAbrir: String?
    let puedeAbrirApp: Bool
    let mensajeExterno: String?

    /// `simulandoActualizacion`: solo capturas (`--actualizacion-motor=<id>`).
    /// Presenta la versión instalada como la anterior a la real para poder mostrar
    /// la insignia y la columna Versión sin tocar el sistema. `simulandoRespaldo`
    /// (`--respaldo-motor=<id>`) reproduce un texto antiguo con
    /// `actualizacion_pendiente = false`: la insignia NO debe aparecer.
    init(_ motor: MotorCatalogo, curvas: RespuestaCurvas? = nil,
         benchmarkMultimedia: RespuestaBenchmarkMultimedia? = nil,
         simulandoActualizacion: Bool = false, simulandoRespaldo: Bool = false) {
        var instalada = VersionMotor.visible(motor.versionInstalada)
        var disponible = motor.versionDisponible
        var estadoCrudo = motor.estado
        var pendiente = motor.actualizacionPendiente
        var situacionServicio = motor.situacion.flatMap(SituacionMotor.init)
        if simulandoActualizacion, let real = instalada,
           let numero = real.firstMatch(of: /^[bB](\d+)$/).flatMap({ Int($0.1) }) {
            instalada = "b\(numero - 1)"
            disponible = "b\(numero)"
            estadoCrudo = "b\(numero - 1) → b\(numero) (la actualización se instala desde la propuesta)"
            pendiente = true
            situacionServicio = .actualizacion
        }
        if simulandoRespaldo, let real = instalada,
           let numero = real.firstMatch(of: /^[bB](\d+)$/).flatMap({ Int($0.1) }) {
            estadoCrudo = "b\(numero - 1) → \(real) (la anterior queda de respaldo)"
        }
        id = motor.id
        let frases = FrasesServicio.compartidas
        versionEnDisco = motor.versionEnDisco.map(VersionMotor.normalizada)
        situacion = situacionServicio ?? .deducida(instalada: instalada, disponible: disponible, pendiente: pendiente,
                                                   externo: motor.externo == true)
        porque = motor.situacionDetalle
        versionInstalada = instalada.map(VersionMotor.normalizada)
        versionDisponible = disponible.map(VersionMotor.normalizada)
        origen = motor.origenOficial
        hash = motor.sha256
        salud = motor.salud.map { frases.t($0) } ?? TextosZona02b.texto("zona02b.motordatosswift.012")
        compatibles = motor.modelosCompatibles
        let clavesModalidad = motor.modalidadesDeclaradas
        let categorias = Set(clavesModalidad.compactMap(ModalidadBrida.desdeClave))
        modalidades = ModalidadBrida.allCases.filter(categorias.contains)
        var clavesFueraTaxonomiaVistas: Set<String> = []
        modalidadesFueraTaxonomia = clavesModalidad.filter { clave in
            guard ModalidadBrida.desdeClave(clave) == nil else { return false }
            return clavesFueraTaxonomiaVistas.insert(clave.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted
        }
        let medidaGeneracion = Self.benchmark(motor: motor, versionInstalada: versionInstalada, curvas: curvas)
        benchmark = medidaGeneracion
        mejorMedida = Self.medidaMultimedia(motor: motor, respuesta: benchmarkMultimedia)
            ?? Self.mejorMedida(motor: motor, versionInstalada: versionInstalada,
                                curvas: curvas, generacion: medidaGeneracion)
        canal = motor.canal
        canalMotivo = motor.canalMotivo.map { frases.t($0) }
        motivoFijacion = motor.motivoFijacion.map { frases.t($0) }
        sinServidor = motor.sinServidor.map { frases.t($0) }
        modelosEnVersionAnterior = motor.modelosEnVersionAnterior ?? []
        verificacion = motor.verificacion
        comprobado = motor.comprobado
        actualizacionPendiente = pendiente
        versionRespaldo = Self.respaldo(en: estadoCrudo)
        tipoB23 = motor.tipoB23
        aliasB23 = motor.aliasB23
        modelosB23 = motor.modelosInstaladosB23
        modelosConocidosB23 = motor.modelosConocidosB23
        notasRelease = motor.textoNotasRelease
        instalable = motor.instalable
        motivoNoInstalable = motor.motivoNoInstalable.map(TextoLegible.limpiar)
        avisoMemoria = motor.avisoMemoria.map(TextoLegible.limpiar)
        avisosSeguridad = motor.avisosSeguridad ?? []
        frenos = motor.frenos ?? []
        versionSegura = motor.versionSegura
        versionPropia = motor.versionPropia == true
        desinstalable = motor.desinstalable == true
        motivoNoDesinstalable = motor.motivoNoDesinstalable.map(TextoLegible.limpiar)
        desinstalado = motor.desinstalado
        externo = motor.externo == true
        prioridadUltima = motor.esExternoUltimaPrioridad
        modelosDir = motor.modelosDir
        modelosEnTroncal = motor.modelosEnTroncal
        appRuta = motor.appRuta
        avisoAlmacenamiento = motor.avisoAlmacenamiento.map(TextoLegible.limpiar)
        avisoAbrir = motor.avisoAbrir.map(TextoLegible.limpiar)
        puedeAbrirApp = motor.abrirApp == true && !(motor.appRuta ?? "").isEmpty
        mensajeExterno = motor.mensaje.map(TextoLegible.limpiar)
    }

    /// Tipo `motores` declarado por el backend; `Sin dato` si el catálogo es
    /// anterior.
    var etiquetaTipoB23: String { tipoB23?.titulo ?? TextosZona02b.texto("zona02b.motordatosswift.013") }

    /// Nombres de los modelos instalados declarados por `motores`.
    var nombresModelosB23: [String] {
        modelosB23.map { PresentacionEvento.nombreDeModelo(nombre: $0.nombre, id: $0.id) }
    }

    /// Etiquetas listas para mostrar, incluidas claves nuevas del backend.
    var etiquetasModalidad: [String] {
        modalidades.map(\.titulo) + modalidadesFueraTaxonomia.map(PresentacionModalidad.titulo)
    }

    /// Primera modalidad declarada, tal como la publica el backend. La tabla
    /// nombra la modalidad con ella y nunca deduce una del nombre del motor.
    var modalidadPrincipal: String? {
        modalidades.first?.rawValue ?? modalidadesFueraTaxonomia.first
    }

    /// Una medida de un motor que hoy no está instalado es histórica: se sigue
    /// mostrando, pero marcada, para no hacerla pasar por el rendimiento actual.
    var medidaEsHistorica: Bool {
        guard mejorMedida != nil else { return false }
        return !instalado
    }

    var actualizacionDisponible: Bool { situacion == .actualizacion }

    /// Hay una versión puesta, funcione o no.
    var instalado: Bool { situacion.hayVersionPuesta(versionInstalada) }

    /// Versión instalada y, solo si hay actualización, la disponible:
    /// «b12680 → b12681». El respaldo histórico nunca se presenta como destino.
    var textoVersion: String? {
        guard let instalada = versionInstalada else { return nil }
        guard actualizacionDisponible, let disponible = versionDisponible else {
            return TextoLegible.limpiar(instalada)
        }
        let destino = Self.versionCorta(disponible)
        guard destino != instalada else { return TextoLegible.limpiar(instalada) }
        return "\(TextoLegible.limpiar(instalada)) → \(destino)"
    }

    /// Texto completo para el tooltip; `nil` si no hay actualización.
    var textoActualizacion: String? {
        guard actualizacionDisponible else { return nil }
        var lineas = [TextosZona02b.texto("zona02b.motordatosswift.014")]
        if let instalada = versionInstalada { lineas.append(TextosZona02b.texto("zona02b.motordatosswift.015", [String(describing: (TextoLegible.limpiar(instalada)))])) }
        if let disponible = versionDisponible { lineas.append(TextosZona02b.texto("zona02b.motordatosswift.016", [String(describing: (TextoLegible.limpiar(disponible)))])) }
        return lineas.joined(separator: "\n")
    }

    /// Primera palabra de la versión: «rama fb69fff (experimental; …)» → «rama fb69fff».
    static func versionCorta(_ version: String) -> String {
        let antes = version.split(separator: "(").first.map(String.init) ?? version
        return VersionMotor.normalizada(TextoLegible.limpiar(antes))
    }

    /// Lee del texto histórico solo la versión de respaldo, y solo cuando el
    /// propio texto dice «anterior» o «respaldo». Nunca se usa para decidir si
    /// hay una actualización pendiente.
    static func respaldo(en estado: String) -> String? {
        guard estado.localizedCaseInsensitiveContains("respaldo")
                || estado.localizedCaseInsensitiveContains("anterior"),
              let coincidencia = estado.firstMatch(of: /^\s*(\S+)\s*→\s*(\S+)/) else { return nil }
        return VersionMotor.normalizada(String(coincidencia.1))
    }

    /// Nunca se ofrece una propuesta que el backend rechazaría: hace falta que `motores` lo declare
    /// instalable. Un catálogo anterior (sin dato) tampoco la ofrece.
    var permitePropuestaInstalacion: Bool { instalable == true && !instalado }

    // MARK: Estado de la tabla

    /// `enMarcha`: ese motor sirve ahora un modelo. Lo sabe la app; el servicio solo lo dice de los suyos.
    func presentacionEstado(enMarcha: Bool = false) -> PresentacionEstadoMotor {
        let situacion = enMarcha && self.situacion == .instalado ? .enUso : self.situacion
        return switch situacion {
        case .enUso, .instalado:
            PresentacionEstadoMotor(texto: situacion.texto, icono: .aplicado, tono: .activo, usaInsignia: false)
        case .actualizacion:
            PresentacionEstadoMotor(texto: situacion.texto, icono: .desactualizado, tono: .trabajando, usaInsignia: true)
        case .noInstalado:
            PresentacionEstadoMotor(texto: situacion.texto, icono: .vacio, tono: .neutro, usaInsignia: false)
        case .problema:
            PresentacionEstadoMotor(texto: situacion.texto, icono: .error, tono: .error, usaInsignia: true)
        }
    }

    private static func benchmark(
        motor: MotorCatalogo,
        versionInstalada: String?,
        curvas: RespuestaCurvas?
    ) -> BenchmarkMotor? {
        guard let versionInstalada, let curvas else { return nil }
        return curvas.porModelo.compactMap { modelo, motores -> BenchmarkMotor? in
            guard let hoja = motores[motor.id]?["benchmark"],
                  hoja.estado?.lowercased() == "ok",
                  hoja.versionMotor == versionInstalada,
                  let tokSMediana = hoja.tokSMediana,
                  tokSMediana.isFinite, tokSMediana > 0 else { return nil }
            return BenchmarkMotor(
                modelo: modelo,
                fecha: hoja.fecha,
                version: versionInstalada,
                pasadas: hoja.pasadas,
                tokSMediana: tokSMediana
            )
        }
        .sorted {
            if $0.fecha != $1.fecha { return ($0.fecha ?? "") > ($1.fecha ?? "") }
            return $0.modelo < $1.modelo
        }
        .first
    }

    /// Generación manda cuando existe: la columna se rotula «Generación ·
    /// tok/s». Si el motor solo publica embeddings o decisión se muestra su
    /// métrica con unidad, fecha y muestra, nunca reconvertida a tok/s.
    private static func mejorMedida(motor: MotorCatalogo, versionInstalada: String?,
                                    curvas: RespuestaCurvas?,
                                    generacion: BenchmarkMotor?) -> MedidaMotor? {
        if let generacion {
            return MedidaMotor(
                modalidad: .generacion, etiqueta: "tok/s", unidad: "tok/s",
                cifra: FormatoNumeros.tokS(generacion.tokSMediana), fecha: generacion.fecha,
                muestra: generacion.pasadas.map {
                    TextosZona02b.cantidad($0, uno: "zona02b.motordatosswift.061", varios: "zona02b.motordatosswift.062")
                },
                modelo: generacion.modelo, version: generacion.version, detalle: nil
            )
        }
        guard let curvas else { return nil }
        // `egemma` publica sus medidas bajo el alias `embeddinggemma`: se
        // acepta el id canónico y cualquiera de sus alias declarados.
        let ids = [motor.id] + motor.aliasB23
        let candidatas: [MedidaMotor] = curvas.porModelo.flatMap { modelo, porMotor in
            guard let idMedido = ids.first(where: { porMotor[$0] != nil }),
                  let hojas = porMotor[idMedido] else { return [] as [MedidaMotor] }
            return hojas.compactMap { tipo, hoja in
                guard hoja.estado?.lowercased() != "error" else { return nil as MedidaMotor? }
                if tipo == "embeddings", let textos = hoja.textosS, textos.isFinite, textos > 0 {
                    var detalle: [String] = []
                    if let p50 = hoja.latenciaP50Ms { detalle.append("p50 \(FormatoNumeros.decimal(p50, fraccion: 1...2)) ms") }
                    if let p95 = hoja.latenciaP95Ms { detalle.append("p95 \(FormatoNumeros.decimal(p95, fraccion: 1...2)) ms") }
                    return MedidaMotor(
                        modalidad: .embeddings, etiqueta: TextosZona02e.t("app.motor-datos.unidad-textos"), unidad: TextosZona02e.t("app.motor-datos.unidad-textos"),
                        cifra: TextosZona02e.t("app.motor-datos.textos-segundo", FormatoNumeros.decimal(textos, fraccion: 1...1)),
                        fecha: hoja.fecha,
                        muestra: hoja.casos.map { TextosZona02b.cantidad($0, uno: "zona02b.motordatosswift.063", varios: "zona02b.motordatosswift.064") },
                        modelo: modelo, version: hoja.versionMotor,
                        detalle: detalle.isEmpty ? nil : detalle.joined(separator: " · ")
                    )
                }
                if tipo == "decision", let acierto = hoja.acierto, acierto.isFinite {
                    var detalle: [String] = []
                    if let cobertura = hoja.cobertura {
                        detalle.append(TextosZona02b.texto("zona02b.motordatosswift.065", [String(describing: (FormatoNumeros.decimal(cobertura * 100, fraccion: 1...1)))]))
                    }
                    if let p50 = hoja.latenciaP50Ms { detalle.append("p50 \(FormatoNumeros.decimal(p50, fraccion: 1...2)) ms") }
                    if let p95 = hoja.latenciaP95Ms { detalle.append("p95 \(FormatoNumeros.decimal(p95, fraccion: 1...2)) ms") }
                    return MedidaMotor(
                        modalidad: .decision, etiqueta: TextosZona02b.texto("zona02b.motordatosswift.050"), unidad: TextosZona02b.texto("zona02b.motordatosswift.050"),
                        cifra: TextosZona02b.texto("zona02b.motordatosswift.066", [String(describing: (FormatoNumeros.decimal(acierto * 100, fraccion: 1...1)))]),
                        fecha: hoja.fecha,
                        muestra: hoja.casos.map { TextosZona02b.cantidad($0, uno: "zona02b.motordatosswift.063", varios: "zona02b.motordatosswift.064") },
                        modelo: modelo, version: hoja.versionMotor,
                        detalle: detalle.isEmpty ? nil : detalle.joined(separator: " · ")
                    )
                }
                return nil
            }
        }
        return candidatas.sorted { ($0.fecha ?? "") > ($1.fecha ?? "") }.first
    }

    /// `benchmark-multimedia` entrega una serie por clave de comparación; se
    /// presenta una sola serie reciente y nunca se promedian condiciones
    /// distintas.
    private static func medidaMultimedia(
        motor: MotorCatalogo,
        respuesta: RespuestaBenchmarkMultimedia?
    ) -> MedidaMotor? {
        let ids = Set(([motor.id] + motor.aliasB23).map { $0.lowercased() })
        let medidas = (respuesta?.series ?? []).compactMap { serie -> MedidaMotor? in
            guard let identificador = serie.condiciones?.motor?.lowercased(),
                  ids.contains(identificador),
                  let modalidadTexto = serie.modalidad,
                  let modalidad = ModalidadMedidaMotor(rawValue: modalidadTexto),
                  let metrica = serie.metrica,
                  let unidad = serie.unidad, !unidad.isEmpty,
                  let mediana = serie.mediana, mediana.isFinite,
                  (serie.nConDato ?? 0) > 0 else { return nil }
            var detalles: [String] = []
            if let mejor = serie.mejor {
                switch mejor {
                case "menor": detalles.append(TextosZona02b.texto("zona02b.motordatosswift.032"))
                case "mayor": detalles.append(TextosZona02b.texto("zona02b.motordatosswift.033"))
                default: break
                }
            }
            let condiciones = serie.condiciones
            if let cuantizacion = condiciones?.cuantizacion, !cuantizacion.isEmpty {
                detalles.append(cuantizacion)
            }
            if let revision = condiciones?.revision, !revision.isEmpty {
                detalles.append(TextosZona02b.texto("zona02b.motordatosswift.034", [String(describing: (revision))]))
            }
            let muestra: String? = {
                guard let n = serie.n else { return nil }
                if let nConDato = serie.nConDato {
                    let clave = n == 1 ? "zona02b.motordatosswift.058" : "zona02b.motordatosswift.059"
                    return TextosZona02b.texto(clave, [String(n), String(nConDato)])
                }
                return TextosZona02b.texto(n == 1 ? "zona02b.motordatosswift.056" : "zona02b.motordatosswift.057", [String(n)])
            }()
            let dicha = MedidaDicha(mediana, metrica: metrica, unidad: unidad)
            return MedidaMotor(
                modalidad: modalidad,
                etiqueta: Self.etiquetaMetrica(metrica),
                unidad: unidad,
                cifra: dicha.cifra,
                pie: dicha.pie,
                fecha: serie.ultima,
                muestra: muestra,
                modelo: condiciones?.modelo,
                version: condiciones?.motorVersion,
                detalle: detalles.isEmpty ? nil : detalles.joined(separator: " · ")
            )
        }
        return medidas.sorted {
            let fechaA = $0.fecha ?? ""
            let fechaB = $1.fecha ?? ""
            if fechaA != fechaB { return fechaA > fechaB }
            return $0.rotulo < $1.rotulo
        }.first
    }

    static func etiquetaMetrica(_ metrica: String) -> String {
        switch metrica {
        case "segundos_por_imagen": TextosZona02b.texto("zona02b.motordatosswift.036")
        case "imagenes_por_s": TextosZona02b.texto("zona02b.motordatosswift.037")
        case "segundos_por_paso": TextosZona02b.texto("zona02b.motordatosswift.038")
        case "carga_s": TextosZona02b.texto("zona02b.motordatosswift.039")
        case "total_s": TextosZona02b.texto("zona02b.motordatosswift.040")
        case "generacion_s": TextosZona02b.texto("zona02b.motordatosswift.041")
        case "fotogramas_por_s": TextosZona02b.texto("zona02b.motordatosswift.042")
        case "segundos_por_segundo_de_video": TextosZona02b.texto("zona02b.motordatosswift.043")
        case "rtf": "RTF"
        case "veces_tiempo_real": TextosZona02b.texto("zona02b.motordatosswift.044")
        case "latencia_s": TextosZona02b.texto("zona02b.motordatosswift.045")
        case "elementos_por_s": TextosZona02b.texto("zona02b.motordatosswift.046")
        case "tokens_por_s": TextosZona02b.texto("zona02b.motordatosswift.047")
        case "latencia_p50_ms": TextosZona02b.texto("zona02b.motordatosswift.048")
        case "latencia_p95_ms": TextosZona02b.texto("zona02b.motordatosswift.049")
        case "acierto": TextosZona02b.texto("zona02b.motordatosswift.050")
        case "memoria_pico_gib": TextosZona02b.texto("zona02b.motordatosswift.051")
        case "artefacto_bytes": TextosZona02b.texto("zona02b.motordatosswift.052")
        case "gaussianos": TextosZona02b.texto("zona02b.motordatosswift.053")
        case "duracion_audio_s": TextosZona02b.texto("zona02b.motordatosswift.054")
        default: metrica.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// Lo que anotó el actualizador cuenta lo que pasó, no lo que hay: sin versión activa, «se conserva la instalación
    /// actual» o «lista, pendiente de prueba» no quieren decir que esté instalado. Un servicio lo dice con su palabra.
}

struct BenchmarkMotor: Sendable, Equatable {
    let modelo: String
    let fecha: String?
    let version: String
    let pasadas: Int?
    let tokSMediana: Double
}

struct AvisoCache: Identifiable, Sendable, Equatable {
    let id: String
    let modelo: String
    /// Cómo se llama el modelo en el Inventario; nil si no está en él.
    var nombre: String?
    let motor: String
    let version: String
    let versionAnterior: String
    /// Segundos hasta la primera palabra, de media, con cada versión.
    let espera: Double
    let esperaAnterior: Double
    /// Qué parte de la conversación no hubo que volver a leer.
    let cache: Double
    let cacheAnterior: Double

    private var nombreVisible: String { nombre ?? NombreModelo.visible(modelo).nombre }
    /// Qué pasa, en una frase.
    var titular: String {
        TextosZona02d.t("motores.mas-lento.titular", nombreVisible, FormatoNumeros.segundos(espera), FormatoNumeros.segundos(esperaAnterior))
    }

    /// Desde cuándo, por qué y qué se puede hacer.
    var resumen: String {
        TextosZona02d.t("motores.mas-lento.detalle", PresentacionEvento.motorPresentado(motor) ?? motor,
                        TextoLegible.limpiar(version), Self.porcentaje(cache), Self.porcentaje(cacheAnterior),
                        TextoLegible.limpiar(versionAnterior))
    }

    static func porcentaje(_ valor: Double) -> String {
        let entero = Int((valor * 100).rounded())
        return FormatoNumeros.porCiento("\(entero)")
    }
}

enum MotorDatos {
    static func filas(_ respuesta: RespuestaMotores?, curvas: RespuestaCurvas? = nil,
                      benchmarkMultimedia: RespuestaBenchmarkMultimedia? = nil) -> [FilaMotor] {
        let simulado = ArgumentosCaptura.valor("actualizacion-motor")
        let respaldo = ArgumentosCaptura.valor("respaldo-motor")
        return (respuesta?.motores ?? [])
            .map { FilaMotor($0, curvas: curvas, benchmarkMultimedia: benchmarkMultimedia,
                             simulandoActualizacion: $0.id == simulado,
                             simulandoRespaldo: $0.id == respaldo) }
            .sorted { $0.id < $1.id }
    }

    /// Modelos que contestan más despacio desde que cambió la versión de su motor. Lo decide el servicio (`mas_lento`): un
    /// cambio normal de modelos o de tareas no cuenta. Solo de los que siguen en este Mac; `instalados` nil: aún no se han
    /// leído, y no se avisa hasta saberlo.
    static func regresiones(_ uso: RespuestaUso?, instalados: Set<String>?, nombres: [String: String] = [:]) -> [AvisoCache] {
        guard let uso, let instalados else { return [] }
        return uso.cache.filter { $0.masLento == true && instalados.contains($0.modelo) }.compactMap { ahora in
            let anteriores = uso.cache.filter {
                $0.modelo == ahora.modelo && $0.motor == ahora.motor && $0.version != ahora.version
                    && $0.tasaCache != nil && $0.ttftMedioS != nil && ($0.hasta ?? "") <= (ahora.hasta ?? "")
            }
            guard let antes = anteriores.max(by: { ($0.hasta ?? "") < ($1.hasta ?? "") }),
                  let version = ahora.version, let versionAnterior = antes.version,
                  let espera = ahora.ttftMedioS, let esperaAnterior = antes.ttftMedioS,
                  let cache = ahora.tasaCache, let cacheAnterior = antes.tasaCache else { return nil }
            return AvisoCache(id: "\(ahora.modelo)|\(ahora.motor)|\(version)", modelo: ahora.modelo, nombre: nombres[ahora.modelo],
                              motor: ahora.motor, version: version, versionAnterior: versionAnterior,
                              espera: espera, esperaAnterior: esperaAnterior, cache: cache, cacheAnterior: cacheAnterior)
        }
        .sorted { $0.espera - $0.esperaAnterior > $1.espera - $1.esperaAnterior }
    }
}
