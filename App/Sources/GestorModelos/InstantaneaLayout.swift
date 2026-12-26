//
//  InstantaneaLayout.swift — instantánea persistente con lista blanca POR CAMPO
//
//  No se codifican tipos del contrato del backend: cada bloque tiene un DTO con
//  solo los campos que consume una vista. Así no tienen dónde entrar las rutas
//  (`log`, `socket`, `pid_archivo`), las líneas de comando (`SueltoSnapshot.orden`),
//  `baseUrl` ni los textos libres `sistema` y `plantilla` de los perfiles.
//
//  Formato: un único JSON versionado, con tope de tamaño, descartado si cambia
//  el formato o la versión del contrato, o si está corrupto. Todas las escrituras
//  y los borrados pasan por `EscritorInstantanea` (actor, con generaciones).
//

import Foundation
import GestorModelosCore

// MARK: - Envoltorio

nonisolated struct InstantaneaLayout: Codable, Equatable, Sendable {
    let formato: Int
    let versionContrato: Int
    /// Momento de la lectura viva que produjo estos datos.
    var guardada: Date

    var estado: EstadoAppSeguroDTO?
    var motores: MotoresSeguroDTO?
    var actividad: ActividadSeguroDTO?
    var medidas: RespuestaMedidas?
    var pruebas: [MedicionPrueba]?
    var capacidad: RespuestaCapacidad?
    var multimedia: RespuestaMedidaMultimedia?
    var ejecutables: [ModeloEjecutable]?
    var harnesses: HarnessesSeguroDTO?
    var perfiles: PerfilesSeguroDTO?

    init(
        guardada: Date,
        estado: EstadoAppSeguroDTO? = nil,
        motores: MotoresSeguroDTO? = nil,
        actividad: ActividadSeguroDTO? = nil,
        medidas: RespuestaMedidas? = nil,
        pruebas: [MedicionPrueba]? = nil,
        capacidad: RespuestaCapacidad? = nil,
        multimedia: RespuestaMedidaMultimedia? = nil,
        ejecutables: [ModeloEjecutable]? = nil,
        harnesses: HarnessesSeguroDTO? = nil,
        perfiles: PerfilesSeguroDTO? = nil
    ) {
        self.formato = InstantaneaLayoutAlmacen.formatoActual
        self.versionContrato = VersionContrato().valor
        self.guardada = guardada
        self.estado = estado
        self.motores = motores
        self.actividad = actividad
        self.medidas = medidas
        self.pruebas = pruebas
        self.capacidad = capacidad
        self.multimedia = multimedia
        self.ejecutables = ejecutables
        self.harnesses = harnesses
        self.perfiles = perfiles
    }
}

// MARK: - Proyecciones por campo

/// `estado-app` sin `sueltos` (líneas de comando), sin `endpoints` (`base_url`)
/// y sin `modelos_servicio` (texto libre adicional).
nonisolated struct EstadoAppSeguroDTO: Codable, Equatable, Sendable {
    let versionContrato: Int
    let capturado: String
    let sueltosCapturado: String?
    let fuente: String
    let wiredGib: Double
    let ramTotalGib: Double
    let modelos: [ModeloSeguroDTO]
    let error: ErrorContrato

    init(_ respuesta: RespuestaEstadoApp) {
        versionContrato = respuesta.versionContrato.valor
        capturado = respuesta.capturado
        sueltosCapturado = respuesta.sueltosCapturado
        fuente = respuesta.fuente
        wiredGib = respuesta.wiredGib
        ramTotalGib = respuesta.ramTotalGib
        modelos = respuesta.modelos.map(ModeloSeguroDTO.init)
        error = respuesta.error
    }

    func respuesta() -> RespuestaEstadoApp? {
        let json: [String: Any] = [
            "version_contrato": versionContrato,
            "capturado": capturado,
            "sueltos_capturado": sueltosCapturado ?? NSNull(),
            "fuente": fuente,
            "wired_gib": wiredGib,
            "ram_total_gib": ramTotalGib,
            "modelos": modelos.map(\.json),
            // Los procesos sueltos (con su línea de comando) no se guardan: la reconstrucción no tiene ninguno.
            "sueltos": [] as [Any],
            "error": NSNull(),
        ]
        guard let datos = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(RespuestaEstadoApp.self, from: datos)
    }
}

/// Modelo de `estado-app` con los campos que pinta Inicio/Inventario. Sin rutas ni
/// comandos.
nonisolated struct ModeloSeguroDTO: Codable, Equatable, Sendable {
    let idBackend: String
    let nombre: String
    let motor: String?
    let servidorPropio: Bool
    let activo: Bool
    let trabajando: Bool
    let ramGib: Double?
    let usuarios: [String]
    let contexto: Int?
    let vision: Bool
    let opcionesContexto: [Int]
    let razonamiento: String?
    let razonamientoForzar: Bool
    let nivelesRazonamiento: [[String]]
    let motores: [String]
    let motorElegido: String?
    let tokS: Double?
    let contextoMax: Int?
    let contextoCargado: Int?
    let cargadoDesde: Int?

    init(_ modelo: ModeloSnapshot) {
        idBackend = modelo.idBackend
        nombre = modelo.nombre
        motor = modelo.motor
        servidorPropio = modelo.servidorPropio
        activo = modelo.activo
        trabajando = modelo.trabajando
        ramGib = modelo.ramGib
        usuarios = modelo.usuarios
        contexto = modelo.contexto
        vision = modelo.vision
        opcionesContexto = modelo.opcionesContexto
        razonamiento = modelo.razonamiento
        razonamientoForzar = modelo.razonamientoForzar
        nivelesRazonamiento = modelo.nivelesRazonamiento
        motores = modelo.motores
        motorElegido = modelo.motorElegido
        tokS = modelo.tokS
        contextoMax = modelo.contextoMax
        contextoCargado = modelo.contextoCargado
        cargadoDesde = modelo.cargadoDesde
    }

    var json: [String: Any] {
        [
            "id": idBackend, "nombre": nombre, "motor": motor ?? NSNull(),
            "servidor_propio": servidorPropio, "activo": activo, "trabajando": trabajando,
            "ram_gib": ramGib ?? NSNull(), "usuarios": usuarios, "contexto": contexto ?? NSNull(),
            "vision": vision, "opciones_contexto": opcionesContexto,
            "razonamiento": razonamiento ?? NSNull(), "razonamiento_forzar": razonamientoForzar,
            "niveles_razonamiento": nivelesRazonamiento, "motores": motores,
            "motor_elegido": motorElegido ?? NSNull(), "tok_s": tokS ?? NSNull(),
            "contexto_max": contextoMax ?? NSNull(), "contexto_cargado": contextoCargado ?? NSNull(),
            "cargado_desde": cargadoDesde ?? NSNull(),
        ]
    }

    func modelo() -> ModeloSnapshot {
        ModeloSnapshot(
            idBackend: idBackend, nombre: nombre, motor: motor, servidorPropio: servidorPropio,
            activo: activo, trabajando: trabajando, ramGib: ramGib, usuarios: usuarios,
            contexto: contexto, vision: vision, opcionesContexto: opcionesContexto,
            razonamiento: razonamiento, razonamientoForzar: razonamientoForzar,
            nivelesRazonamiento: nivelesRazonamiento, motores: motores,
            motorElegido: motorElegido, tokS: tokS,
            contextoMax: contextoMax, contextoCargado: contextoCargado, cargadoDesde: cargadoDesde)
    }
}

/// `motores` Motores: el catálogo no contiene rutas ni comandos. Se guarda tal
/// cual.
nonisolated struct MotoresSeguroDTO: Codable, Equatable, Sendable {
    let versionContrato: Int
    let capturado: String
    let motores: [MotorCatalogo]
    let error: ErrorContrato

    init(_ respuesta: RespuestaMotores) {
        versionContrato = respuesta.versionContrato.valor
        capturado = respuesta.capturado
        motores = respuesta.motores
        error = respuesta.error
    }

    func respuesta() -> RespuestaMotores? {
        let json: [String: Any] = [
            "version_contrato": versionContrato, "capturado": capturado,
            "motores": motores.compactMap { dto -> [String: Any]? in
                guard let datos = try? JSONEncoder().encode(dto),
                      let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
                else { return nil }
                return objeto
            },
            "error": NSNull(),
        ]
        guard let datos = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(RespuestaMotores.self, from: datos)
    }
}

/// `motores` Harnesses: solo campos de la fila. Sin `log`, `socket` ni
/// `pid_archivo`.
nonisolated struct HarnessesSeguroDTO: Codable, Equatable, Sendable {
    let versionContrato: Int
    let capturado: String
    let instancias: [InstantaneaHarnessDTO]
    let error: ErrorContrato

    init(_ respuesta: RespuestaHarnesses) {
        versionContrato = respuesta.versionContrato.valor
        capturado = respuesta.capturado
        instancias = respuesta.instancias.map(InstantaneaHarnessDTO.init)
        error = respuesta.error
    }

    func respuesta() -> RespuestaHarnesses? {
        let json: [String: Any] = [
            "version_contrato": versionContrato, "capturado": capturado,
            "instancias": instancias.map(\.json), "error": NSNull(),
        ]
        guard let datos = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(RespuestaHarnesses.self, from: datos)
    }
}

/// `motores` Actividad: `detalle_redactado` ya llega redactado del productor.
nonisolated struct ActividadSeguroDTO: Codable, Equatable, Sendable {
    let versionContrato: Int
    let capturado: String
    let eventos: [EventoActividad]
    let error: ErrorContrato

    init(_ respuesta: RespuestaActividad) {
        versionContrato = respuesta.versionContrato.valor
        capturado = respuesta.capturado
        eventos = respuesta.eventos
        error = respuesta.error
    }

    func respuesta() -> RespuestaActividad? {
        let json: [String: Any] = [
            "version_contrato": versionContrato, "capturado": capturado,
            "eventos": eventos.compactMap { evento -> [String: Any]? in
                guard let datos = try? JSONEncoder().encode(evento),
                      let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
                else { return nil }
                return objeto
            },
            "error": NSNull(),
        ]
        guard let datos = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(RespuestaActividad.self, from: datos)
    }
}

/// Perfiles: ni `sistema` ni `plantilla`. El perfil se reconstruye con los valores
/// del motor (texto vacío) porque la instantánea nunca debe contener prompts.
nonisolated struct PerfilesSeguroDTO: Codable, Equatable, Sendable {
    let versionContrato: Int
    let estado: String
    let error: DetalleErrorPerfil?
    let filas: [FilaPerfilSeguraDTO]
    let presets: [PresetInferencia]
    let limites: [String: LimitesMotorPerfil]
    let descartados: [String]

    init(_ respuesta: RespuestaPerfilesBrida) {
        versionContrato = respuesta.versionContrato
        estado = respuesta.estado
        error = respuesta.error
        filas = respuesta.perfiles.map(FilaPerfilSeguraDTO.init)
        presets = respuesta.presets
        limites = respuesta.limites
        descartados = respuesta.descartados
    }

    private struct PayloadRespuesta: Encodable {
        let versionContrato: Int
        let estado: String
        let error: DetalleErrorPerfil?
        let perfiles: [FilaPerfilInferencia]
        let presets: [PresetInferencia]
        let limites: [String: LimitesMotorPerfil]
        let descartados: [String]

        enum CodingKeys: String, CodingKey {
            case estado, error, perfiles, presets, limites, descartados
            case versionContrato = "version_contrato"
        }
    }

    func respuesta() -> RespuestaPerfilesBrida? {
        let payload = PayloadRespuesta(
            versionContrato: versionContrato,
            estado: estado,
            error: error,
            perfiles: filas.map(\.fila),
            presets: presets,
            limites: limites,
            descartados: descartados
        )
        guard let datos = try? JSONEncoder().encode(payload) else { return nil }
        return try? JSONDecoder().decode(RespuestaPerfilesBrida.self, from: datos)
    }
}

nonisolated struct FilaPerfilSeguraDTO: Codable, Equatable, Sendable {
    let id: String
    let nombre: String
    let motor: String
    let modalidad: String
    let perfil: PerfilSeguroDTO
    let personalizado: Bool
    let activo: Bool

    init(_ fila: FilaPerfilInferencia) {
        id = fila.id
        nombre = fila.nombre
        motor = fila.motor
        modalidad = fila.modalidad
        perfil = PerfilSeguroDTO(fila.perfil)
        personalizado = fila.personalizado
        activo = fila.activo
    }

    var fila: FilaPerfilInferencia {
        FilaPerfilInferencia(id: id, nombre: nombre, motor: motor, modalidad: modalidad,
                             perfil: perfil.perfil, personalizado: personalizado, activo: activo)
    }

    var json: [String: Any] {
        [
            "id": id, "nombre": nombre, "motor": motor, "modalidad": modalidad,
            "perfil": perfil.json, "personalizado": personalizado, "activo": activo,
        ]
    }
}

/// Parámetros numéricos y procedencia; `sistema` y `plantilla` se dejan vacíos.
nonisolated struct PerfilSeguroDTO: Codable, Equatable, Sendable {
    let temperatura: Double
    let topP: Double
    let topK: Int
    let repeticion: Double
    let minP: Double
    let semilla: Int
    let presencia: Double
    let frecuencia: Double
    let contexto: Int
    let maxTokens: Int
    let origenPlantilla: String
    let origen: String
    let origenContexto: String
    let motor: String
    let contextoModelo: Int

    init(_ perfil: PerfilInferenciaBrida) {
        temperatura = perfil.temperatura
        topP = perfil.topP
        topK = perfil.topK
        repeticion = perfil.repeticion
        minP = perfil.minP
        semilla = perfil.semilla
        presencia = perfil.presencia
        frecuencia = perfil.frecuencia
        contexto = perfil.contexto
        maxTokens = perfil.maxTokens
        origenPlantilla = perfil.origenPlantilla
        origen = perfil.origen
        origenContexto = perfil.origenContexto
        motor = perfil.motor
        contextoModelo = perfil.contextoModelo
    }

    var perfil: PerfilInferenciaBrida {
        PerfilInferenciaBrida(
            temperatura: temperatura, topP: topP, topK: topK, repeticion: repeticion,
            minP: minP, semilla: semilla, presencia: presencia, frecuencia: frecuencia,
            contexto: contexto, maxTokens: maxTokens, sistema: "", plantilla: "",
            origenPlantilla: origenPlantilla, origen: origen, origenContexto: origenContexto,
            motor: motor, contextoModelo: contextoModelo)
    }

    var json: [String: Any] {
        [
            "temperatura": temperatura, "top_p": topP, "top_k": topK,
            "repeticion": repeticion, "min_p": minP, "semilla": semilla,
            "presencia": presencia, "frecuencia": frecuencia, "contexto": contexto,
            "max_tokens": maxTokens, "origen_plantilla": origenPlantilla,
            "origen": origen, "origen_contexto": origenContexto,
            "motor": motor, "contexto_modelo": contextoModelo,
        ]
    }
}

// MARK: - Almacén

/// Operaciones de lectura sin hilo principal y escritura serializada por el actor.
nonisolated struct InstantaneaLayoutAlmacen: Sendable {
    static let formatoActual = 1
    static let limiteBytesPorOmision = 2 * 1024 * 1024

    @RutaDeBrida var url: URL
    let limiteBytes: Int
    let activa: Bool
    /// Único escritor: serializa y ordena por generación.
    let escritor: EscritorInstantanea

    init(
        url: URL,
        limiteBytes: Int = Self.limiteBytesPorOmision,
        activa: Bool = true,
        escritor: EscritorInstantanea? = nil
    ) {
        _url = RutaDeBrida(url)
        self.limiteBytes = limiteBytes
        self.activa = activa
        self.escritor = escritor ?? EscritorInstantanea(
            directorio: url.deletingLastPathComponent())
    }

    static func porOmision(
        resolverRaiz: () -> URL? = { RaizCacheInstantaneas.porOmision() },
        esProcesoDePruebas: Bool = AlmacenBrida.esProcesoDePruebas(),
        directorioSinRaiz: URL? = nil,
        almacenBrida: String? = AlmacenBrida.valor()
    ) -> InstantaneaLayoutAlmacen {
        let raiz: URL?
        if let valor = almacenBrida {
            if let almacen = AlmacenBrida.rutaValida(valor) {
                // Una ranura conserva su aislamiento y vive bajo BRIDA_BUILDS.
                let resuelto = almacen.resolvingSymlinksInPath().standardizedFileURL
                raiz = AlmacenBrida.esRutaDeRanuras(resuelto.path) ? resuelto : nil
            } else {
                // `--almacen` inválido: el resto de la app también lo ignora y usa
                // su almacén normal. La caché sigue la misma política en vez de
                // quedarse inactiva en silencio.
                raiz = resolverRaiz()
            }
        } else {
            raiz = resolverRaiz()
        }
        let directorio = raiz?.appendingPathComponent("instantanea", isDirectory: true)
            ?? (directorioSinRaiz ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("brida-cache-sin-raiz", isDirectory: true))
        return InstantaneaLayoutAlmacen(
            url: directorio.appendingPathComponent("layout-v1.json"),
            activa: !esProcesoDePruebas && raiz != nil)
    }

    /// Lectura de bytes: se llama fuera del hilo principal. Nunca escribe en SQLite;
    /// el uso para el LRU se anota en memoria y viaja en la siguiente escritura.
    func leerDatos() -> Data? {
        guard activa else { return nil }
        if let datos = AlmacenInstantaneasSQLite.leer(
            url.lastPathComponent, en: url.deletingLastPathComponent(), limite: limiteBytes
        ) {
            return datos
        }
        // Compatibilidad de lectura con las instantáneas JSON.
        guard let datos = try? Data(contentsOf: url), datos.count <= limiteBytes else { return nil }
        return datos
    }

    /// Decodificación validada: se llama fuera del hilo principal.
    func decodificar(_ datos: Data) -> InstantaneaLayout? {
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .iso8601
        guard let instantanea = try? decodificador.decode(InstantaneaLayout.self, from: datos),
              instantanea.formato == Self.formatoActual,
              instantanea.versionContrato == VersionContrato().valor
        else { return nil }
        return instantanea
    }

    /// Codificación y envío al actor. Nunca escribe directamente en el disco.
    func escribir(_ instantanea: InstantaneaLayout, generacion: Int) async throws {
        guard activa else { return }
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        codificador.outputFormatting = [.sortedKeys]
        guard let datos = try? codificador.encode(instantanea), datos.count <= limiteBytes else { return }
        try await escritor.escribir(
            datos, en: url.lastPathComponent, generacion: generacion, fecha: instantanea.guardada)
    }

    /// Borra la instantánea y bloquea las escrituras de generación anterior.
    func borrarTodo(generacion: Int) async throws {
        guard activa else { return }
        try await escritor.borrarTodo(generacion: generacion)
    }
}
