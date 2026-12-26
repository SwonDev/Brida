//
//  InventarioModelos.swift — filas del Inventario con TODOS los modelos instalados
//
//  Fallo del usuario: el Inventario solo mostraba los modelos de chat y no
//  clasificaba ninguno. Aquí se compone una sola lista con:
//  - los modelos de lenguaje del catálogo (`estado-app`), con su estado y contexto;
//  - los modelos que declara `motores --json` para cada motor: servicios, imagen,
//    vídeo, voz, música, 3D y embeddings;
//  - los descargados que no tienen un motor propio (`modelo-ejecucion listar`).
//
//  La modalidad la declara el backend (`modalidades`/`modalidad`); la app no la
//  deduce del nombre. La memoria prevista sale de `capacidad` (coste al contexto
//  configurado) o de la estimación del Estudio; el rendimiento, de los benchmarks
//  publicados (`medidas`) y de `benchmark-multimedia` para las modalidades sin tok/s.
//  Lo que falta se dice.
//

import Foundation

/// Rendimiento real publicado para una fila: tok/s o la métrica principal de su
/// modalidad (s/imagen, RTF, s de generación…). `tokS` solo existe cuando la cifra
/// es comparable con la velocidad de los modelos de lenguaje.
public struct RendimientoInventario: Sendable, Equatable {
    /// «2 min y 34 s por segundo de vídeo».
    public let texto: String
    /// Lo mismo en dos partes, para una columna estrecha.
    public let cifra: String
    public let pie: String?
    public let detalle: String
    public let tokS: Double?

    public init(texto: String, cifra: String? = nil, pie: String? = nil, detalle: String, tokS: Double? = nil) {
        self.texto = texto
        self.cifra = cifra ?? texto
        self.pie = pie
        self.detalle = detalle
        self.tokS = tokS
    }
}

/// Lecturas de solo lectura con las que se compone el Inventario.
public struct FuentesInventario: Sendable {
    public let estado: RespuestaEstadoApp
    public let motores: [MotorCatalogo]
    public let capacidad: RespuestaCapacidad?
    public let multimedia: RespuestaMedidaMultimedia?
    public let medidas: RespuestaMedidas?
    public let pruebas: [MedicionPrueba]
    public let lectura: LecturaMedidas
    /// Fichas de origen que vinculó la persona: id del modelo → repositorio.
    public let fichasVinculadas: [String: String]
    /// Veredicto de cada modelo descargado: si se puede ejecutar, con qué y por qué no.
    public let ejecutables: [ModeloEjecutable]

    public init(estado: RespuestaEstadoApp, motores: [MotorCatalogo],
                capacidad: RespuestaCapacidad? = nil,
                multimedia: RespuestaMedidaMultimedia? = nil,
                medidas: RespuestaMedidas? = nil, pruebas: [MedicionPrueba] = [],
                lectura: LecturaMedidas = .correcta, ejecutables: [ModeloEjecutable] = [],
                fichasVinculadas: [String: String] = [:]) {
        self.estado = estado
        self.motores = motores
        self.capacidad = capacidad
        self.multimedia = multimedia
        self.medidas = medidas
        self.pruebas = pruebas
        self.lectura = lectura
        self.fichasVinculadas = fichasVinculadas
        self.ejecutables = ejecutables
    }

    /// Las mismas lecturas con el estado de los modelos de ahora.
    public func con(estado: RespuestaEstadoApp) -> FuentesInventario {
        FuentesInventario(estado: estado, motores: motores, capacidad: capacidad, multimedia: multimedia,
                          medidas: medidas, pruebas: pruebas, lectura: lectura, ejecutables: ejecutables,
                          fichasVinculadas: fichasVinculadas)
    }
}

public enum InventarioModelos {
    /// Modelo declarado por un motor, ya unificado entre motores que lo comparten.
    private struct Declarado {
        var nombre: String
        var modalidades: [String] = []
        var motores: [String] = []
        var vision: Bool?
        var memoriaGib: Double?
        var repo: String?
    }

    public static func construir(_ fuentes: FuentesInventario) -> [FilaModelo] {
        let declarados = declaradosPorModelo(fuentes.motores)
        let reposConocidos = repositoriosConocidosPorModelo(fuentes.motores)
        let ultimas = Mediciones.ultimasValidas(fuentes.pruebas)
        let servicios = Dictionary(
            fuentes.estado.serviciosB21.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        var filas: [FilaModelo] = []
        var idsLenguaje = Set<String>()
        var ejecutables = Dictionary(
            fuentes.ejecutables.map { ($0.repo.lowercased(), $0) }, uniquingKeysWith: { primero, _ in primero })
        let origenes = ejecutables.compactMapValues(\.origen)
        func origen(_ repo: String?) -> String? { repo.flatMap { origenes[$0.lowercased()] } }
        // Un modelo con motor en el catálogo se ejecuta con él; lo que diga la caché solo cubre a los demás.
        func ejecucion(motor: String?, repo: String?) -> ModeloEjecutable? {
            let publicado = repo.flatMap { ejecutables.removeValue(forKey: $0.lowercased()) }
            guard let motor, let catalogado = fuentes.motores.first(where: { $0.id == motor }) else { return publicado }
            return conMotor(catalogado, repo: repo)
        }
        // Tener el motor no es tener el modelo: el servicio dice si sus archivos están, si faltan o si no ha podido mirarlos.
        func conSusArchivos(_ ejecucion: ModeloEjecutable?, de id: String) -> ModeloEjecutable? {
            guard let ejecucion, let servicio = servicios[id], servicio.instalado != true, servicio.leido else { return ejecucion }
            let estado: EstadoEjecutable = servicio.instalado == false ? .faltanPesos : .sinComprobar
            return ModeloEjecutable(repo: ejecucion.repo, nombre: ejecucion.nombre, ejecutable: false, estado: estado, motor: ejecucion.motor,
                                    motivo: TextosZona02e.t(estado == .faltanPesos ? "inventario.archivos-faltan" : "inventario.archivos-sin-comprobar"))
        }

        for modelo in fuentes.estado.modelos {
            idsLenguaje.insert(modelo.idBackend)
            let resumen = ResumenModelo.construir(
                modelo: modelo, medidas: fuentes.medidas, pruebas: fuentes.pruebas,
                lectura: fuentes.lectura)
            let repo = declarados[modelo.idBackend]?.repo ?? servicios[modelo.idBackend]?.repo
                ?? reposConocidos[modelo.idBackend] ?? fuentes.fichasVinculadas[modelo.idBackend]
            filas.append(FilaModelo(
                resumen: resumen,
                medicion: Mediciones.resolver(modelo: modelo, en: ultimas),
                modalidades: declarados[modelo.idBackend]?.modalidades ?? [],
                memoriaPrevistaGib: memoriaB28(modelo.idBackend, en: fuentes.capacidad),
                repo: repo, origen: origen(repo),
                ejecucion: modelo.activo ? ejecucion(motor: modelo.motorElegido ?? modelo.motor, repo: repo)
                    : conSusArchivos(ejecucion(motor: modelo.motorElegido ?? modelo.motor, repo: repo), de: modelo.idBackend)))
        }
        let otros = declarados
            .filter { !idsLenguaje.contains($0.key) }
            .sorted { $0.value.nombre.localizedCompare($1.value.nombre) == .orderedAscending }

        for (id, declarado) in otros {
            let servicio = servicios[id]
            let motor = servicio?.motor ?? declarado.motores.first ?? ""
            let sintetico = ModeloSnapshot(
                idBackend: id, nombre: declarado.nombre, motor: motor.isEmpty ? nil : motor,
                servidorPropio: false, activo: servicio?.activoAlLeer ?? false, trabajando: false,
                ramGib: servicio?.activoAlLeer == true ? servicio?.memoriaGib : nil,
                usuarios: [], contexto: nil, vision: declarado.vision ?? false,
                opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
                nivelesRazonamiento: [], motores: declarado.motores.isEmpty ? [motor] : declarado.motores,
                motorElegido: motor.isEmpty ? nil : motor, tokS: nil)
            let resumen = ResumenModelo.construir(
                modelo: sintetico, medidas: fuentes.medidas, pruebas: fuentes.pruebas,
                lectura: fuentes.lectura)
            let repo = declarado.repo ?? servicio?.repo ?? reposConocidos[id] ?? fuentes.fichasVinculadas[id]
            filas.append(FilaModelo(
                resumen: resumen,
                modalidades: declarado.modalidades,
                memoriaPrevistaGib: memoriaB28(id, en: fuentes.capacidad)
                    ?? declarado.memoriaGib
                    ?? memoriaMultimedia(id: id, modalidades: declarado.modalidades,
                                         motor: motor, en: fuentes.multimedia),
                rendimientoPublicado: rendimiento(
                    id: id, modalidades: declarado.modalidades, motor: motor,
                    medidas: fuentes.medidas, multimedia: fuentes.multimedia),
                repo: repo, origen: origen(repo), cargaManual: false, ejecucion: ejecucion(motor: motor, repo: repo)))
        }
        // Lo que queda no lo declara ningún motor. Un repo con motor habitual es un componente suyo (un VAE, un
        // codificador de texto): ya lo representa la fila del modelo que lo usa.
        // Encabeza quien está más cerca de poder usarse, y lleva dentro lo que quede de otras conversiones.
        // El que carga una función de Brida (la voz del Asistente) no lo representa nadie más: dice para qué es y tiene su fila.
        let sinMotor = ejecutables.values.filter { ![.motorHabitual, .pieza].contains($0.estado) || $0.estado == .motorHabitual && $0.motivo != nil }
            .sorted { ($0.estado.lejania, $0.repo) < ($1.estado.lejania, $1.repo) }
        for modelo in sinMotor {
            // Otra conversión de un modelo ya listado, o lo que queda de ella, no es otro modelo salvo que se pueda usar.
            // Lo que está en cuarentena se ve siempre en su propia fila.
            if ![.lista, .cuarentena].contains(modelo.estado),
               let fila = filas.firstIndex(where: { esVersion(modelo, de: $0) && $0.ejecucion?.estado != .cuarentena }) {
                filas[fila].anadir(copia: modelo)
            } else {
                filas.append(sinMotorPropio(modelo, fuentes: fuentes))
            }
        }
        // El borrador o la visión de un modelo se cuentan en su ficha. Si no se sabe de quién es, conserva su propia fila:
        // nada de lo que hay en el disco deja de verse.
        for pieza in ejecutables.values.filter({ $0.estado == .pieza }).sorted(by: { $0.repo < $1.repo }) {
            let suyas = filas.indices.filter { acompana(pieza, a: filas[$0]) }
            for indice in suyas { filas[indice].anadir(copia: pieza) }
            if suyas.isEmpty { filas.append(sinMotorPropio(pieza, fuentes: fuentes)) }
        }
        return filas
    }

    /// Lo dice el catálogo; si no la declara nadie, se llama igual que el modelo, quitando lo que la marca como pieza
    /// («Modelo 9B DFlash2» y «Modelo 9B»). Un nombre parecido no basta: puede ser otro modelo.
    private static func acompana(_ pieza: ModeloEjecutable, a fila: FilaModelo) -> Bool {
        guard fila.ejecucion?.estado != .pieza else { return false }
        if let declarados = pieza.pieza?.de, !declarados.isEmpty { return declarados.contains(fila.modelo.idBackend) }
        let marcas = #"(?i)(^|[-_. ])(mmproj|dflash\d*|dspark\d*|draft|eagle\d*|mtp)(?=$|[-_. ])"#
        let nombre = pieza.nombre.replacingOccurrences(of: marcas, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
        return !nombre.isEmpty && mismoModelo(nombre, fila.modelo.nombre)
    }

    /// El mismo modelo, aunque lo publique otro con otro nombre: lo dice su origen y, si no se conoce, el nombre.
    private static func esVersion(_ modelo: ModeloEjecutable, de fila: FilaModelo) -> Bool {
        if let suyo = modelo.origen, let origen = fila.origen, suyo.caseInsensitiveCompare(origen) == .orderedSame { return true }
        return mismoModelo(fila.modelo.nombre, modelo.nombre)
    }

    /// Dos nombres del mismo modelo: solo cambian el formato, la cuantización o quién lo publica.
    private static func mismoModelo(_ uno: String, _ otro: String) -> Bool {
        NombreModelo.visible(uno).nombre.localizedCaseInsensitiveCompare(NombreModelo.visible(otro).nombre) == .orderedSame
    }

    private static func conMotor(_ motor: MotorCatalogo, repo: String?) -> ModeloEjecutable {
        let instalado = motor.versionInstalada != nil || motor.externo == true
        return ModeloEjecutable(
            repo: repo ?? "", nombre: repo ?? "", ejecutable: instalado,
            estado: instalado ? .motorHabitual : .faltaMotor,
            motor: MotorEjecucion(id: motor.id, nombre: NombreModelo.motorPresentable(motor.id) ?? motor.id,
                                  instalado: instalado))
    }

    private static func sinMotorPropio(_ modelo: ModeloEjecutable, fuentes: FuentesInventario) -> FilaModelo {
        let motor = modelo.motor?.id
        let sintetico = ModeloSnapshot(
            idBackend: modelo.repo, nombre: modelo.nombre, motor: motor, servidorPropio: false, activo: false,
            trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false, opcionesContexto: [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [], motores: motor.map { [$0] } ?? [],
            motorElegido: motor, tokS: nil)
        return FilaModelo(
            resumen: ResumenModelo.construir(modelo: sintetico, medidas: fuentes.medidas, pruebas: fuentes.pruebas,
                                             lectura: fuentes.lectura),
            modalidades: modelo.modalidad.map { [$0] } ?? [], repo: modelo.repo, origen: modelo.origen, cargaManual: false, ejecucion: modelo)
    }

    // MARK: Declaraciones del backend

    private static func declaradosPorModelo(_ motores: [MotorCatalogo]) -> [String: Declarado] {
        var porModelo: [String: Declarado] = [:]
        for motor in motores {
            for fila in motor.modelosInstaladosB23 where !fila.id.isEmpty {
                var declarado = porModelo[fila.id] ?? Declarado(nombre: fila.nombre ?? fila.id)
                if declarado.nombre.isEmpty { declarado.nombre = fila.nombre ?? fila.id }
                for clave in fila.clavesModalidad where !declarado.modalidades.contains(clave) {
                    declarado.modalidades.append(clave)
                }
                if declarado.motores.contains(motor.id) == false { declarado.motores.append(motor.id) }
                if let vision = fila.vision { declarado.vision = vision }
                if let memoria = fila.memoriaGib { declarado.memoriaGib = memoria }
                if let repo = fila.repo, !repo.isEmpty { declarado.repo = repo }
                porModelo[fila.id] = declarado
            }
        }
        return porModelo
    }

    /// Algunos catálogos no repiten el repo en el modelo instalado, pero sí lo publican
    /// en la entrada conocida del mismo ID. Solo se conserva si todas las entradas
    /// coinciden; un ID ambiguo no se asocia a ninguna ficha.
    private static func repositoriosConocidosPorModelo(_ motores: [MotorCatalogo]) -> [String: String] {
        let conocidos = motores.flatMap(\.modelosConocidosB23)
            .filter { !$0.id.isEmpty && !($0.repo ?? "").isEmpty }
        let agrupados = Dictionary(grouping: conocidos, by: \.id)
        return agrupados.compactMapValues { entradas in
            let repos = Set(entradas.compactMap(\.repo))
            guard repos.count == 1 else { return nil }
            return repos.first
        }
    }

    // MARK: Memoria prevista

    static func memoriaB28(_ id: String, en capacidad: RespuestaCapacidad?) -> Double? {
        capacidad?.modelos.first { $0.id == id }?.previstaGib
    }

    /// Pico de memoria medido por `benchmark-multimedia` para la modalidad y el modelo,
    /// cuando `capacidad` no lo tiene.
    static func memoriaMultimedia(id: String, modalidades: [String], motor: String,
                                  en multimedia: RespuestaMedidaMultimedia?) -> Double? {
        guard let multimedia else { return nil }
        for clave in modalidades {
            guard let modalidad = ModalidadBenchmarkMultimedia(rawValue: clave) else { continue }
            let candidatas = multimedia.medidas.filter { $0.modalidad == modalidad }
            let delModelo = candidatas.filter { $0.condiciones.modelo == id }
            let elegidas = delModelo.isEmpty
                ? candidatas.filter { $0.condiciones.modelo == nil && $0.condiciones.motor == motor }
                : delModelo
            if let pico = masReciente(elegidas)?.valor("memoria_pico_gib"), pico > 0 { return pico }
        }
        return nil
    }

    // MARK: Rendimiento publicado

    /// tok/s si hay benchmark con tokens; si no, la métrica principal de la modalidad.
    static func rendimiento(id: String, modalidades: [String], motor: String,
                            medidas: RespuestaMedidas?,
                            multimedia: RespuestaMedidaMultimedia?) -> RendimientoInventario? {
        if let medidas {
            let benchmarks = medidas.benchmarks(modelo: id)
            let elegido = benchmarks.first { $0.motor == motor } ?? benchmarks.first
            if let elegido, let tokS = elegido.medida.tokSMediana, tokS.isFinite, tokS > 0 {
                let version = elegido.medida.versionMotor.map { " \($0)" } ?? ""
                return RendimientoInventario(
                    texto: FormatoNumeros.tokS(tokS),
                    detalle: "\(ResumenModelo.textoPublicado) · \(NombreModelo.motorPresentable(elegido.motor) ?? elegido.motor)\(version) · "
                        + FormatoNumeros.fecha(texto: elegido.medida.fecha),
                    tokS: tokS)
            }
        }
        guard let multimedia else { return nil }
        for clave in modalidades {
            guard let modalidad = ModalidadBenchmarkMultimedia(rawValue: clave),
                  let metrica = multimedia.principal[clave] else { continue }
            let candidatas = multimedia.medidas.filter { $0.modalidad == modalidad }
            let delModelo = candidatas.filter { $0.condiciones.modelo == id }
            let elegidas = delModelo.isEmpty
                ? candidatas.filter { $0.condiciones.modelo == nil && $0.condiciones.motor == motor }
                : delModelo
            guard let medida = masReciente(elegidas), let valor = medida.valor(metrica) else { continue }
            let medidaDicha = MedidaDicha(valor, metrica: metrica, unidad: multimedia.unidades[metrica]?.unidad ?? metrica)
            return RendimientoInventario(
                texto: medidaDicha.texto, cifra: medidaDicha.cifra, pie: medidaDicha.pie,
                detalle: TextosBrida.texto("rendimiento.benchmark-multimedia", respaldo: "Benchmark multimedia")
                    + " · \(modalidad.titulo) · "
                    + FormatoNumeros.fecha(texto: medida.fecha))
        }
        return nil
    }

    /// Medida más reciente por la fecha que publica el backend; el orden de llegada
    /// desempata para las fechas que no se pueden leer.
    static func masReciente(_ medidas: [MedidaBenchmarkMultimedia]) -> MedidaBenchmarkMultimedia? {
        var mejor: (MedidaBenchmarkMultimedia, Date?)?
        for medida in medidas {
            let fecha = FormatoNumeros.parsearFecha(medida.fecha)
            guard let actual = mejor else { mejor = (medida, fecha); continue }
            switch (fecha, actual.1) {
            case let (nueva?, vieja?) where nueva > vieja: mejor = (medida, fecha)
            case (nil, _?): continue
            case (_?, nil): mejor = (medida, fecha)
            default: break   // misma fecha o ambas ilegibles: se conserva la primera publicada
            }
        }
        return mejor?.0
    }
}

/// Una medida del servicio, como se dice. Un tiempo a secas no dice de qué es y «154,19 s/s» no lo entiende nadie:
/// «2 min y 34 s» y «por segundo de vídeo».
public struct MedidaDicha: Equatable, Sendable {
    public let cifra: String
    public let pie: String?
    public let texto: String

    public init(_ valor: Double, metrica: String, unidad: String) {
        let clave: String? = switch metrica {
        case "segundos_por_imagen": "imagen"
        case "segundos_por_paso": "paso"
        case "segundos_por_segundo_de_video": "video"
        case "rtf": "audio"
        case "carga_s": "carga"
        case "total_s", "generacion_s": "generacion"
        case "latencia_s", "latencia_p50_ms", "latencia_p95_ms": "respuesta"
        default: nil
        }
        let segundos = unidad == "ms" || metrica.hasSuffix("_ms") ? valor / 1_000 : valor
        let cifra = if clave != nil {
            // «0,04 s» se queda sin cifras: por debajo de una décima se cuenta en milésimas.
            segundos < 0.1 ? "\(FormatoNumeros.decimal(segundos * 1_000, fraccion: 0...0)) ms" : FormatoNumeros.segundos(segundos)
        } else {
            "\(FormatoNumeros.decimal(valor, fraccion: 0...2)) \(PalabrasServicio.unidad(unidad))"
        }
        self.cifra = cifra
        guard let clave else {
            (pie, texto) = (nil, cifra)
            return
        }
        let plantilla = FormatoNumeros.textoCatalogo("rendimiento.unidad.\(clave)")
        pie = plantilla.replacing("%@", with: "").trimmingCharacters(in: .whitespaces)
        texto = plantilla.replacing("%@", with: cifra)
    }
}

extension FilaModelo {
    /// Se puede usar ahora, sin instalar, descargar ni autorizar nada. Los del catálogo lo son aunque no lleven veredicto.
    public var utilizable: Bool {
        guard let ejecucion else { return true }
        return ejecucion.estado == .motorHabitual || ejecucion.estado == .lista
    }
}

extension EstadoEjecutable {
    /// Cuánto falta para usarlo: nada, un permiso o un motor, descargarlo entero o algo que no tiene arreglo.
    fileprivate var lejania: Int {
        switch self {
        case .motorHabitual, .lista: 0
        case .faltaAutorizacion, .faltaMotor: 1
        case .faltanPesos, .sinComprobar: 2
        case .cuarentena, .noCompatible, .pieza: 3
        }
    }
}
