//
//  RegistroActividad.swift — motor del registro de Actividad
//
//  Una operación es un hecho con identidad propia: su id explícito si el evento
//  lo trae (`operacion:<id>`), o la cadena del mismo elemento dentro de una
//  ventana. Dos descargas del mismo motor con semanas de diferencia son dos
//  operaciones. Preparar, filtrar y agrupar es puro y se ejecuta fuera del hilo
//  principal; no contiene texto de interfaz.
//

import Foundation
import GestorModelosCore

// MARK: - Fechas

/// Ventana de fechas del filtro. «Todo» no recorta por fecha.
nonisolated enum IntervaloFechasRegistro: String, CaseIterable, Identifiable, Sendable {
    case todo
    case veinticuatroHoras
    case sieteDias
    case treintaDias

    nonisolated var id: String { rawValue }

    /// Horas admitidas; `nil` = sin límite.
    nonisolated var horas: Int? {
        switch self {
        case .todo: nil
        case .veinticuatroHoras: 24
        case .sieteDias: 7 * 24
        case .treintaDias: 30 * 24
        }
    }
}

// MARK: - Etapas

/// Etapas que el texto evidencia. Nunca se inventa una etapa.
nonisolated enum EtapaVidaRegistro: String, CaseIterable, Identifiable, Sendable {
    case descarga
    case instalacion
    case carga
    case generacion

    nonisolated var id: String { rawValue }

    nonisolated static func evidencia(en eventos: [EventoRegistro]) -> [EtapaVidaRegistro] {
        var vistas = Set<EtapaVidaRegistro>()
        for evento in eventos {
            for etapa in evento.etapas { vistas.insert(etapa) }
        }
        return allCases.filter { vistas.contains($0) }
    }
}

// MARK: - Identidad y operación

nonisolated enum ClaseElementoRegistro: String, Sendable, Equatable {
    case motor, harness, fuente
}

nonisolated struct IdentificadoresAutopiloto: Sendable, Equatable {
    var diagnostico: String?
    var plan: String?
    var huella: String?
    var trabajo: String?

    nonisolated var vacio: Bool {
        diagnostico == nil && plan == nil && huella == nil && trabajo == nil
    }
}

nonisolated struct EventoRegistro: Identifiable, Sendable, Equatable {
    let evento: EventoActividad
    let fecha: Date?
    let fechaTexto: String
    let clave: String
    let clase: ClaseElementoRegistro
    let operacionExplicita: String?
    let etapas: [EtapaVidaRegistro]
    let autopiloto: IdentificadoresAutopiloto
    let busqueda: String

    nonisolated var id: String { "\(evento.id)|\(evento.fecha)" }
    nonisolated var detalle: String? {
        guard let texto = evento.detalleRedactado, !texto.isEmpty else { return nil }
        return texto
    }
}

nonisolated struct FilaEventoRegistro: Identifiable, Sendable, Equatable {
    let evento: EventoRegistro
    let repeticiones: Int

    nonisolated var id: String { evento.id }
}

nonisolated enum DesenlaceRegistro: String, Sendable, CaseIterable {
    case bien, avisos, fallo, cancelado, aplazado, enCurso, deshecho

    init?(resultado: String) {
        switch resultado {
        case "completado", "aplicado": self = .bien
        case "fallido": self = .fallo
        case "cancelado": self = .cancelado
        case "aplazado": self = .aplazado
        case "en_curso": self = .enCurso
        case "revertido": self = .deshecho
        default: return nil
        }
    }
}

nonisolated struct OperacionRegistro: Identifiable, Sendable, Equatable {
    let id: String
    let clave: String
    let titulo: String
    let clase: ClaseElementoRegistro
    let eventos: [EventoRegistro]

    nonisolated var veces: Int { eventos.count }
    nonisolated var correlacionInferida: Bool { eventos.allSatisfy { $0.operacionExplicita == nil } }
    nonisolated var reciente: EventoRegistro { eventos[0] }
    /// Lo que cuenta la fila; `nil` si el servicio no lo dice en una frase y hay que componerla con el resumen.
    nonisolated var frase: String? { reciente.evento.frase }
    nonisolated var motor: String? {
        clase == .motor ? clave : nil
    }
    nonisolated var etapas: [EtapaVidaRegistro] {
        EtapaVidaRegistro.evidencia(en: eventos)
    }
    nonisolated var autopiloto: IdentificadoresAutopiloto {
        var unido = IdentificadoresAutopiloto()
        for evento in eventos {
            unido.diagnostico = unido.diagnostico ?? evento.autopiloto.diagnostico
            unido.plan = unido.plan ?? evento.autopiloto.plan
            unido.huella = unido.huella ?? evento.autopiloto.huella
            unido.trabajo = unido.trabajo ?? evento.autopiloto.trabajo
        }
        return unido
    }
    /// Cómo acabó: lo que dice su último evento con resultado o, sin ninguno, el problema que se apuntó.
    /// `nil` si no consta: que no haya errores no significa que acabara bien.
    nonisolated var desenlace: DesenlaceRegistro? {
        if let resultado = eventos.lazy.compactMap(\.evento.resultado).first { return DesenlaceRegistro(resultado: resultado) }
        let vistas = Set(eventos.map(\.evento.severidad))
        return vistas.contains(.error) ? .fallo : vistas.contains(.aviso) ? .avisos : nil
    }
    /// Cuándo pasó: «24/12/26 16:27» o, si fueron varias, de la primera a la última sin repetir el día, y cuántas:
    /// «24/12/26, de 16:26 a 16:27 · 5 veces».
    nonisolated var cuando: String {
        guard veces > 1 else { return reciente.fechaTexto }
        let tramo = RegistroEdicion.tramo(eventos.compactMap(\.fecha)) ?? reciente.fechaTexto
        return "\(tramo) · \(TextosZona02c.t("registro.veces", FormatoNumeros.entero(veces)))"
    }
}

nonisolated struct OpcionRegistro: Identifiable, Sendable, Equatable {
    let id: String
    let titulo: String
    let cuenta: Int
}

nonisolated struct FiltrosRegistro: Sendable, Equatable {
    var busqueda = ""
    var clase: ClaseElementoRegistro?
    var elemento: String?
    var severidad: SeveridadEvento?
    var intervalo: IntervaloFechasRegistro = .todo
    var operacion: String?

    nonisolated var activos: Int {
        [clase != nil, elemento != nil, severidad != nil,
         intervalo != .todo, operacion != nil, !busqueda.isEmpty].filter { $0 }.count
    }
}

nonisolated struct ResultadoRegistro: Sendable, Equatable {
    let total: Int
    let filtrados: Int
    let operaciones: [OperacionRegistro]
    let operacionesDisponibles: [OpcionRegistro]
    let clases: [OpcionRegistro]
    let estados: [OpcionRegistro]
    let elementos: [OpcionRegistro]
    let titulosElemento: [String: String]
    let intervalos: [OpcionRegistro]
    let exportables: [EventoActividad]

    nonisolated static let vacio = ResultadoRegistro(
        total: 0, filtrados: 0, operaciones: [], operacionesDisponibles: [],
        clases: [], estados: [], elementos: [], titulosElemento: [:],
        intervalos: [], exportables: []
    )
}

nonisolated enum RegistroEdicion {
    /// Una cadena de etapas del mismo elemento sin hueco mayor se lee como una operación.
    static let ventanaOperacion: TimeInterval = 6 * 3600

    /// De la primera a la última de unas fechas, en ese orden y sin repetir el día; `nil` sin ninguna.
    static func tramo(_ fechas: [Date]) -> String? {
        guard let primera = fechas.min(), let ultima = fechas.max() else { return nil }
        guard FormatoNumeros.fecha(primera) != FormatoNumeros.fecha(ultima) else { return FormatoNumeros.fecha(ultima) }
        return Calendar.current.isDate(primera, inSameDayAs: ultima)
            ? TextosZona02c.t("registro.tramo-dia", FormatoNumeros.dia(ultima), FormatoNumeros.hora(primera), FormatoNumeros.hora(ultima))
            : TextosZona02c.t("registro.tramo-dias", FormatoNumeros.fecha(primera), FormatoNumeros.fecha(ultima))
    }

    // MARK: Preparación

    /// Parsea y formatea una vez por texto: 10 000 eventos comparten pocas fechas.
    static func preparar(_ eventos: [EventoActividad]) -> [EventoRegistro] {
        var cache: [String: (Date?, String)] = [:]
        var vistos = Set<String>()
        var salida: [EventoRegistro] = []
        salida.reserveCapacity(eventos.count)
        for evento in eventos {
            guard vistos.insert("\(evento.id)|\(evento.fecha)").inserted else { continue }
            let fecha: (Date?, String)
            if let enCache = cache[evento.fecha] {
                fecha = enCache
            } else {
                let valor = parsearFecha(evento.fecha)
                fecha = (valor, valor.map(FormatoNumeros.fecha) ?? evento.fecha)
                cache[evento.fecha] = fecha
            }
            let identificador = identificador(de: evento)
            salida.append(EventoRegistro(
                evento: evento,
                fecha: fecha.0,
                fechaTexto: fecha.1,
                clave: identificador.clave,
                clase: identificador.clase,
                operacionExplicita: operacionExplicita(de: evento),
                etapas: (evento.etapas ?? []).compactMap(EtapaVidaRegistro.init(rawValue:)),
                autopiloto: identificadoresAutopiloto(de: evento),
                busqueda: "\(evento.frase ?? "") \(evento.resumen) \(evento.detalleRedactado ?? "") \(evento.fuente) \(evento.tipo) \(evento.id) \(evento.operacionId ?? "")"
                    .lowercased()
            ))
        }
        return salida
    }

    /// ISO-8601 por la vía rápida; las formas locales caen al analizador existente.
    static func parsearFecha(_ texto: String) -> Date? {
        if let fecha = try? Date(texto, strategy: Date.ISO8601FormatStyle()) { return fecha }
        return FormatoNumeros.parsearFecha(texto)
    }

    static func identificador(de evento: EventoActividad) -> (clave: String, clase: ClaseElementoRegistro) {
        let prefijos: [(String, ClaseElementoRegistro)] = [
            ("motor-", .motor), ("harness-", .harness), ("instancia-", .harness),
            ("modelo-", .fuente), ("job-", .fuente), ("trabajo-", .fuente),
        ]
        for (prefijo, clase) in prefijos where evento.id.hasPrefix(prefijo) {
            let clave = String(evento.id.dropFirst(prefijo.count))
            if !clave.isEmpty { return (clave, clase) }
        }
        if evento.tipo.lowercased().contains("harness") {
            let clave = evento.fuente.trimmingCharacters(in: .whitespaces)
            if !clave.isEmpty { return (clave, .harness) }
        }
        if evento.tipo == "motor" || evento.fuente == "estado.json" {
            let clave = evento.id.trimmingCharacters(in: .whitespaces)
            if !clave.isEmpty { return (clave, .motor) }
        }
        let fuente = evento.fuente.trimmingCharacters(in: .whitespaces)
        return (fuente.isEmpty ? evento.id : fuente, .fuente)
    }

    static func claveElemento(de evento: EventoActividad) -> String { identificador(de: evento).clave }

    /// El evento puede declarar su operación: `operacion:<id>` u `op:<id>`.
    static func operacionExplicita(de evento: EventoActividad) -> String? {
        if let id = evento.operacionId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        for prefijo in ["operacion:", "op:", "trabajo:", "job:"] where evento.id.hasPrefix(prefijo) {
            let valor = String(evento.id.dropFirst(prefijo.count))
            return valor.isEmpty ? nil : valor
        }
        for prefijo in ["trabajo-", "job-"] where evento.id.hasPrefix(prefijo) {
            let valor = String(evento.id.dropFirst(prefijo.count))
            return valor.isEmpty ? nil : valor
        }
        return nil
    }

    /// IDs del autopiloto solo cuando el evento los declara. No se inventa ninguno.
    static func identificadoresAutopiloto(de evento: EventoActividad) -> IdentificadoresAutopiloto {
        let texto = "\(evento.id) \(evento.resumen) \(evento.detalleRedactado ?? "")"
        func valor(_ etiqueta: String) -> String? {
            guard texto.contains(etiqueta) else { return nil }
            let patron = "\\b\(etiqueta)\\s*[-:=]\\s*[A-Za-z0-9._-]+"
            guard let rango = texto.range(of: patron, options: .regularExpression) else { return nil }
            let encontrado = String(texto[rango])
            guard let separador = encontrado.rangeOfCharacter(from: CharacterSet(charactersIn: ":=-")) else { return nil }
            let limpio = encontrado[separador.upperBound...].trimmingCharacters(in: .whitespaces)
            return (2...80).contains(limpio.count) ? limpio : nil
        }
        return IdentificadoresAutopiloto(
            diagnostico: valor("diagnostico") ?? valor("diagnóstico"),
            plan: valor("plan"),
            huella: valor("huella"),
            trabajo: valor("job") ?? valor("trabajo")
        )
    }

    // MARK: Agrupación

    static func tituloElemento(clave: String, clase: ClaseElementoRegistro) -> String {
        if clase == .motor { return PlanEstudio.nombreMotor(clave) }
        switch clave.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "pruebas_pesadas": return TextosZona02c.t("registro.titulo.pruebas-pesadas")
        case "comparativa": return TextosZona02c.t("registro.titulo.comparativa")
        case "trabajo": return TextosZona02c.t("registro.titulo.trabajo")
        case "operador": return TextosZona02c.t("registro.titulo.permisos")
        case SucesosTareas.fuente: return TextosTareas.t("conjunto")
        default: return clave.replacing(/[-_]/, with: " ").capitalized
        }
    }

    /// Agrupa por operación explícita o por una cadena de etapas del mismo elemento.
    /// Cada descarga abre una operación; etapas posteriores y sus reintentos se
    /// adhieren a la cadena compatible más reciente. Se ordena primero, así no
    /// depende del orden de llegada ni mezcla dos descargas concurrentes.
    static func agruparOperaciones(_ eventos: [EventoRegistro],
                                   ventana: TimeInterval = ventanaOperacion) -> [OperacionRegistro] {
        let ordenados = eventos.sorted { izquierda, derecha in
            let f1 = izquierda.fecha ?? .distantPast
            let f2 = derecha.fecha ?? .distantPast
            return f1 == f2 ? izquierda.id < derecha.id : f1 < f2
        }
        var acumuladas: [(id: String, clave: String, clase: ClaseElementoRegistro,
                          eventos: [EventoRegistro], ultima: Date?, etapa: Int?)] = []
        var porOperacion: [String: Int] = [:]
        var porElemento: [String: [Int]] = [:]
        for evento in ordenados {
            if let explicita = evento.operacionExplicita {
                if let indice = porOperacion[explicita] {
                    acumuladas[indice].eventos.append(evento)
                    acumuladas[indice].ultima = evento.fecha ?? acumuladas[indice].ultima
                } else {
                    porOperacion[explicita] = acumuladas.count
                    acumuladas.append((explicita, evento.clave, evento.clase, [evento], evento.fecha,
                                       Self.indiceEtapa(evento)))
                }
                continue
            }

            let etapa = Self.indiceEtapa(evento)
            let fecha = evento.fecha
            let etapaDescarga = EtapaVidaRegistro.allCases.firstIndex(of: .descarga)
            let esDescargaNueva = etapa == etapaDescarga
                && evento.evento.reintento != true
            let candidatos = (esDescargaNueva || etapa == nil ? [] : porElemento[evento.clave, default: []]).filter { indice in
                let operacion = acumuladas[indice]
                guard operacion.clave == evento.clave,
                      let ultima = operacion.ultima, let fecha,
                      fecha >= ultima, fecha.timeIntervalSince(ultima) <= ventana else { return false }
                guard let etapa, let anterior = operacion.etapa else { return true }
                return etapa >= anterior
            }
            let indiceCompatible = candidatos.min { izquierda, derecha in
                let etapaIzquierda = acumuladas[izquierda].etapa
                let etapaDerecha = acumuladas[derecha].etapa
                let progresoIzquierda = etapa.flatMap { actual in
                    etapaIzquierda.map { $0 < actual ? 0 : 1 }
                } ?? 0
                let progresoDerecha = etapa.flatMap { actual in
                    etapaDerecha.map { $0 < actual ? 0 : 1 }
                } ?? 0
                if progresoIzquierda != progresoDerecha {
                    return progresoIzquierda < progresoDerecha
                }
                return (acumuladas[izquierda].ultima ?? .distantPast)
                    < (acumuladas[derecha].ultima ?? .distantPast)
            }
            if let indice = indiceCompatible {
                acumuladas[indice].eventos.append(evento)
                acumuladas[indice].ultima = fecha ?? acumuladas[indice].ultima
                if let etapa { acumuladas[indice].etapa = etapa }
            } else {
                let id = "\(evento.clave)#\(evento.evento.id)#\(evento.evento.fecha)"
                acumuladas.append((id, evento.clave, evento.clase, [evento], fecha, etapa))
                porElemento[evento.clave, default: []].append(acumuladas.count - 1)
            }
        }
        return acumuladas.map { acumulada in
            OperacionRegistro(
                id: acumulada.id,
                clave: acumulada.clave,
                titulo: tituloElemento(clave: acumulada.clave, clase: acumulada.clase),
                clase: acumulada.clase,
                eventos: acumulada.eventos.reversed()
            )
        }.sorted { izquierda, derecha in
            let f1 = izquierda.reciente.fecha ?? .distantPast
            let f2 = derecha.reciente.fecha ?? .distantPast
            return f1 == f2 ? izquierda.id < derecha.id : f1 > f2
        }
    }

    /// Varias operaciones seguidas que cuentan lo mismo son una fila con su número de veces.
    static func juntarIguales(_ operaciones: [OperacionRegistro]) -> [OperacionRegistro] {
        operaciones.reduce(into: []) { juntas, operacion in
            guard let ultima = juntas.last, let frase = operacion.frase, ultima.frase == frase,
                  ultima.clave == operacion.clave, ultima.desenlace == operacion.desenlace else {
                juntas.append(operacion)
                return
            }
            juntas[juntas.count - 1] = OperacionRegistro(
                id: ultima.id, clave: ultima.clave, titulo: ultima.titulo, clase: ultima.clase,
                eventos: ultima.eventos + operacion.eventos)
        }
    }

    private static func indiceEtapa(_ evento: EventoRegistro) -> Int? {
        guard let etapa = evento.etapas.last else { return nil }
        return EtapaVidaRegistro.allCases.firstIndex(of: etapa)
    }

    // MARK: Filtrado y resultado

    static func filtrar(_ eventos: [EventoRegistro], filtros: FiltrosRegistro,
                        ahora: Date) -> [EventoRegistro] {
        let terminos = filtros.busqueda
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        let desde = filtros.intervalo.horas.map { ahora.addingTimeInterval(-Double($0 * 3600)) }
        return eventos.filter { evento in
            if !terminos.isEmpty {
                let palabras = Set(evento.busqueda
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .split { !$0.isLetter && !$0.isNumber }
                    .map(String.init))
                guard terminos.allSatisfy({ termino in
                    palabras.contains { $0.hasPrefix(termino) }
                }) else { return false }
            }
            if let clase = filtros.clase, evento.clase != clase { return false }
            if let elemento = filtros.elemento, evento.clave != elemento { return false }
            if let severidad = filtros.severidad, evento.evento.severidad != severidad { return false }
            if let desde {
                guard let fecha = evento.fecha, fecha >= desde else { return false }
            }
            return true
        }
    }

    static func procesar(eventos: [EventoActividad], filtros: FiltrosRegistro,
                         ahora: Date) -> ResultadoRegistro {
        let preparados = preparar(eventos)
        let base = juntarIguales(agruparOperaciones(preparados))
        let operaciones: [OperacionRegistro] = base.compactMap { operacion in
            guard filtros.operacion == nil || filtros.operacion == operacion.id else { return nil }
            let eventosFiltrados = filtrar(operacion.eventos, filtros: filtros, ahora: ahora)
            guard !eventosFiltrados.isEmpty else { return nil }
            return OperacionRegistro(id: operacion.id, clave: operacion.clave, titulo: operacion.titulo,
                                     clase: operacion.clase, eventos: eventosFiltrados)
        }

        var titulos: [String: String] = [:]
        for operacion in base { titulos[operacion.clave] = operacion.titulo }
        let elementos = Dictionary(grouping: preparados, by: \.clave)
            .map { clave, lista in
                OpcionRegistro(id: clave,
                               titulo: titulos[clave] ?? tituloElemento(clave: clave, clase: lista[0].clase),
                               cuenta: lista.count)
            }
            .sorted { $0.titulo.localizedStandardCompare($1.titulo) == .orderedAscending }
        let clases = Dictionary(grouping: preparados, by: \.clase)
            .map { clase, eventos in
                OpcionRegistro(id: clase.rawValue, titulo: titulo(clase), cuenta: eventos.count)
            }
            .sorted { $0.titulo.localizedStandardCompare($1.titulo) == .orderedAscending }
        let estados = [(SeveridadEvento.info, TextosZona02b.texto("zona02b.registroactividadswift.001")), (.aviso, TextosZona02b.texto("zona02b.registroactividadswift.002")), (.error, TextosZona02b.texto("zona02b.registroactividadswift.003"))]
            .map { severidad, titulo in
                OpcionRegistro(id: severidad.rawValue, titulo: titulo,
                               cuenta: preparados.filter { $0.evento.severidad == severidad }.count)
            }
        let intervalos = IntervaloFechasRegistro.allCases.map { intervalo in
            let cuenta: Int
            if let horas = intervalo.horas {
                let desde = ahora.addingTimeInterval(-Double(horas * 3600))
                cuenta = preparados.filter { $0.fecha.map { $0 >= desde } ?? false }.count
            } else {
                cuenta = preparados.count
            }
            return OpcionRegistro(id: intervalo.rawValue, titulo: intervalo.titulo, cuenta: cuenta)
        }
        return ResultadoRegistro(
            total: preparados.count,
            filtrados: operaciones.reduce(0) { $0 + $1.veces },
            operaciones: operaciones,
            operacionesDisponibles: base.map {
                let marca = $0.reciente.fechaTexto.isEmpty ? "" : " · \($0.reciente.fechaTexto)"
                return OpcionRegistro(id: $0.id, titulo: ($0.frase ?? $0.titulo) + marca, cuenta: $0.veces)
            },
            clases: clases,
            estados: estados,
            elementos: elementos,
            titulosElemento: titulos,
            intervalos: intervalos,
            exportables: operaciones.flatMap { operacion in
                operacion.eventos.map { evento in evento.evento }
            }
        )
    }

    static func cuenta(_ eventos: [EventoRegistro], _ severidad: SeveridadEvento) -> Int {
        eventos.filter { $0.evento.severidad == severidad }.count
    }

    /// Resume repeticiones consecutivas sin perder el total ni los eventos exportables.
    static func colapsarRepetidos(_ eventos: [EventoRegistro]) -> [FilaEventoRegistro] {
        var filas: [FilaEventoRegistro] = []
        for evento in eventos {
            if let ultima = filas.last, Self.mismoContenido(ultima.evento, evento) {
                filas[filas.count - 1] = FilaEventoRegistro(
                    evento: ultima.evento, repeticiones: ultima.repeticiones + 1)
            } else {
                filas.append(FilaEventoRegistro(evento: evento, repeticiones: 1))
            }
        }
        return filas
    }

    private static func mismoContenido(_ izquierda: EventoRegistro, _ derecha: EventoRegistro) -> Bool {
        izquierda.clave == derecha.clave
            && izquierda.evento.fuente == derecha.evento.fuente
            && izquierda.evento.severidad == derecha.evento.severidad
            && izquierda.evento.tipo == derecha.evento.tipo
            && izquierda.evento.resumen == derecha.evento.resumen
            && izquierda.evento.frase == derecha.evento.frase
            && izquierda.evento.detalleRedactado == derecha.evento.detalleRedactado
    }

    private static func titulo(_ clase: ClaseElementoRegistro) -> String {
        switch clase {
        case .motor: TextosZona02b.texto("zona02b.registroactividadswift.004")
        case .harness: TextosZona02b.texto("zona02b.registroactividadswift.005")
        case .fuente: TextosZona02b.texto("zona02b.registroactividadswift.006")
        }
    }
}

// MARK: - Exportación redactada

nonisolated enum ExportacionActividad {
    /// Carpeta del disco troncal donde Brida puede escribir (la del contrato: `<casa>/Brida` con el troncal en
    /// el volumen de sistema). La exportación nunca sale de ahí.
    static var raizPermitida: String {
        AlmacenamientoConfig.raizEscribibleTroncal?.path ?? "/dev/null"
    }
    static var carpetaPorDefecto: String {
        carpetaPorDefecto(raiz: AlmacenamientoConfig.raizEscribibleTroncal)
    }
    /// `Brida/exportaciones`, o la carpeta donde ya las dejaba una versión anterior si sigue ahí.
    static func carpetaPorDefecto(raiz: URL?, anteriores: NombresAnteriores = .deEstaApp) -> String {
        guard let raiz else { return "/dev/null" }
        let anterior = anteriores.carpetaDatos.map { raiz.appendingPathComponent($0 + "/exportaciones", isDirectory: true).path }
        if let anterior, FileManager.default.fileExists(atPath: anterior) { return anterior }
        return raiz.appendingPathComponent("Brida/exportaciones", isDirectory: true).path
    }

    /// Claves, tokens y rutas personales fuera del archivo exportado.
    static func redactar(_ texto: String) -> String {
        let reglas: [(String, String)] = [
            (#"(?i)https?://[^/\s:@]+:[^@\s/]+@"#, "https://[redactado]@"),
            (#"\bhf_[A-Za-z0-9]{8,}"#, "[redactado]"),
            (#"\b(?:sk|pk)-[A-Za-z0-9_-]{8,}\b"#, "[redactado]"),
            (#"\bgh[a-z]_[A-Za-z0-9]{8,}"#, "[redactado]"),
            (#"\bgithub_pat_[A-Za-z0-9_]{8,}"#, "[redactado]"),
            (#"\bglpat-[A-Za-z0-9_-]{8,}"#, "[redactado]"),
            (#"\bxox[baprs]-[A-Za-z0-9-]{8,}"#, "[redactado]"),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "[redactado]"),
            (#"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"#, "Bearer [redactado]"),
            (#"(?i)\b(?:access[_-]?token|refresh[_-]?token|token|api[_-]?key|clave|password|contraseña|secret|authorization)\s*[:=]\s*[\"']?[^\s,;\"']+"#,
             "[redactado]"),
            (#"(?i)[?&](?:access[_-]?token|refresh[_-]?token|token|api[_-]?key|key|secret|password)=[^&\s]+"#, "?[redactado]"),
            (#"(?:file://)?/(?:Users|home|Volumes|private|tmp|var|etc|opt|Applications|System|Library)/[^\s\"'<>]+"#, "[ruta]"),
        ]
        var resultado = texto
        for (patron, reemplazo) in reglas {
            resultado = resultado.replacingOccurrences(
                of: patron, with: reemplazo, options: .regularExpression)
        }
        return resultado
    }

    /// `eventos` llega ya filtrado. De la auditoría del Asistente sale todo lo que dejan el estado y el periodo elegidos, línea a línea:
    /// también los pasos internos y cada petición de permiso, que la pantalla no enseña.
    static func datos(
        _ eventos: [EventoActividad], auditoria: [RegistroAuditoriaAsistente], filtros: FiltrosRegistro = FiltrosRegistro(),
        ahora: Date = Date(), capturado: Date = Date()
    ) throws -> Data {
        let asistente = FiltroAsistenteActividad.visibles(
            auditoria, severidad: filtros.severidad, intervalo: filtros.intervalo, ahora: ahora)
        let documento = Documento(
            version: 1,
            capturado: redactar(FormatoNumeros.fecha(capturado)),
            eventos: eventos.map { evento in
                Documento.Evento(
                    id: redactar(evento.id),
                    fecha: redactar(evento.fecha),
                    fuente: redactar(evento.fuente),
                    severidad: evento.severidad.rawValue,
                    tipo: redactar(evento.tipo),
                    resumen: redactar(evento.resumen),
                    detalle: evento.detalleRedactado.map(redactar),
                    operacionId: evento.operacionId
                )
            },
            asistente: asistente.map { registro in
                Documento.EventoAsistente(
                    fecha: redactar(registro.ts),
                    herramienta: registro.herramienta.map(redactar),
                    nivel: registro.nivel.map(redactar),
                    estado: redactar(registro.estado),
                    causa: registro.causa.map(redactar),
                    frase: redactar(PresentacionAsistente.fraseAuditoria(registro)),
                    detalle: registro.detalle.map(redactar),
                    confirmadoPor: registro.confirmadoPor.map(redactar),
                    confirmacionId: registro.confirmacionId.map(redactar)
                )
            }
        )
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(documento)
    }

    /// La exportación nunca escribe fuera del disco troncal, ni a través de un enlace.
    /// La ruta del punto de montaje no basta: puede ser una carpeta del disco interno.
    static func destinoPermitido(_ url: URL,
                                 volumenMontado: Bool = volumenTroncalMontado(),
                                 raizTroncal: String = raizPermitida) -> Bool {
        guard volumenMontado else { return false }
        let raiz = URL(fileURLWithPath: raizTroncal, isDirectory: true).resolvingSymlinksInPath().path
        let destino = url.standardizedFileURL.resolvingSymlinksInPath().path
        return destino == raiz || destino.hasPrefix(raiz + "/")
    }

    /// ¿Está montado el disco troncal? `AlmacenamientoConfig.raizTroncal` solo devuelve raíz si el UUID del
    /// volumen montado coincide con el configurado; el volumen de sistema siempre lo está.
    static func volumenTroncalMontado() -> Bool {
        AlmacenamientoConfig.raizTroncal != nil
    }

    nonisolated struct Documento: Encodable {
        let version: Int
        let capturado: String
        let eventos: [Evento]
        let asistente: [EventoAsistente]

        nonisolated struct Evento: Encodable {
            let id: String
            let fecha: String
            let fuente: String
            let severidad: String
            let tipo: String
            let resumen: String
            let detalle: String?
            let operacionId: String?

            enum CodingKeys: String, CodingKey {
                case id, fecha, fuente, severidad, tipo, resumen, detalle
                case operacionId = "operacion_id"
            }
        }

        /// Una línea de la auditoría del Asistente. El detalle ya llega sin lo que escribió la persona: lo decide el servidor.
        nonisolated struct EventoAsistente: Encodable {
            let fecha: String
            let herramienta: String?
            let nivel: String?
            let estado: String
            let causa: String?
            let frase: String
            let detalle: String?
            let confirmadoPor: String?
            let confirmacionId: String?

            enum CodingKeys: String, CodingKey {
                case fecha, herramienta, nivel, estado, causa, frase, detalle
                case confirmadoPor = "confirmado_por"
                case confirmacionId = "confirmacion_id"
            }
        }
    }
}

// MARK: - Cadena del autopiloto

/// Diagnóstico, plan y resultado de una acción del autopiloto, con IDs visibles.
nonisolated struct CadenaAutopiloto: Sendable, Equatable {
    let tipoObjetivo: String
    let objetivo: String
    let causa: String?
    let planId: String?
    let huella: String?
    let trabajo: String?

    nonisolated var idDiagnostico: String {
        "\(tipoObjetivo):\(objetivo):\(causa ?? "-")"
    }

    nonisolated var vacia: Bool {
        objetivo.isEmpty && planId == nil && trabajo == nil
    }

    static func desde(_ estado: EstadoAsistente) -> CadenaAutopiloto? {
        let objetivo = estado.objetivoAutopiloto
            ?? estado.planAutopiloto?.objetivo
            ?? estado.diagnostico?.objetivo
        guard let objetivo else { return nil }
        let cadena = CadenaAutopiloto(
            tipoObjetivo: objetivo.tipo,
            objetivo: objetivo.id,
            causa: estado.diagnostico?.causa?.codigo,
            planId: estado.planAutopiloto?.planId,
            huella: estado.planAutopiloto?.huella,
            trabajo: estado.jobAutopiloto
        )
        return cadena.vacia ? nil : cadena
    }
}

// MARK: - Resumen de la selección

/// Texto legible de la selección del Registro: el recuento de la barra y el
/// detalle del estado sin coincidencias. Es puro y no depende de la vista, así
/// que se verifica entero en pruebas unitarias. Nunca deja un número suelto: cada
/// cifra va con su sustantivo y, cuando hay filtros, con el total disponible.
nonisolated struct ResumenSeleccionActividad: Sendable, Equatable {
    /// Recuento de la barra de filtros.
    let recuento: String
    /// Título del estado vacío que corresponde a la selección.
    let titulo: String
    /// Contraste frente al total disponible («0 de 40 registros»).
    let contraste: String
    /// Descripción breve cuando no hay actividad registrada.
    let descripcion: String
    /// Partes legibles de los filtros y la búsqueda activos.
    let partes: [String]
    /// Hay al menos un filtro o una búsqueda activa.
    let hayFiltros: Bool
    /// No hay actividad registrada en absoluto.
    let sinDatos: Bool
    /// La selección no deja ningún registro visible.
    let sinCoincidencias: Bool

    /// Partes unidas para leerlas de una vez.
    nonisolated var detalle: String { partes.joined(separator: " · ") }

    nonisolated static func calcular(filtros: FiltrosRegistro,
                                     resultado: ResultadoRegistro) -> ResumenSeleccionActividad {
        let partes = self.partes(filtros: filtros, resultado: resultado)
        let hayFiltros = !partes.isEmpty
        let total = max(0, resultado.total)
        let filtrados = max(0, resultado.filtrados)
        let contraste = TextosZona02b.texto("zona02b.registroactividadswift.024", [
            FormatoNumeros.entero(filtrados),
            TextosZona02b.cantidad(total, uno: "zona02b.registroactividadswift.022", varios: "zona02b.registroactividadswift.023")])

        if total == 0 {
            return ResumenSeleccionActividad(
                recuento: TextosZona02b.texto("zona02b.registroactividadswift.007"),
                titulo: TextosZona02b.texto("zona02b.registroactividadswift.008"),
                contraste: contraste,
                descripcion: TextosZona02b.texto("zona02b.registroactividadswift.009"),
                partes: partes,
                hayFiltros: hayFiltros,
                sinDatos: true,
                sinCoincidencias: false)
        }
        if filtrados == 0 {
            return ResumenSeleccionActividad(
                recuento: TextosZona02b.texto("zona02b.registroactividadswift.010", [String(describing: (contraste))]),
                titulo: TextosZona02b.texto("zona02b.registroactividadswift.011"),
                contraste: contraste,
                descripcion: "",
                partes: partes,
                hayFiltros: hayFiltros,
                sinDatos: false,
                sinCoincidencias: true)
        }
        let recuento = hayFiltros
            ? TextosZona02b.texto("zona02b.registroactividadswift.024", [
                FormatoNumeros.entero(filtrados),
                TextosZona02b.cantidad(total, uno: "zona02b.registroactividadswift.022", varios: "zona02b.registroactividadswift.023")])
            : TextosZona02b.cantidad(filtrados, uno: "zona02b.registroactividadswift.022", varios: "zona02b.registroactividadswift.023")
        return ResumenSeleccionActividad(
            recuento: recuento,
            titulo: "",
            contraste: contraste,
            descripcion: "",
            partes: partes,
            hayFiltros: hayFiltros,
            sinDatos: false,
            sinCoincidencias: false)
    }

    /// Cada filtro activo en lenguaje de la persona, con el título legible del
    /// elemento o de la operación cuando el resultado lo publica.
    nonisolated static func partes(filtros: FiltrosRegistro,
                                   resultado: ResultadoRegistro) -> [String] {
        var partes: [String] = []
        let busqueda = filtros.busqueda.trimmingCharacters(in: .whitespacesAndNewlines)
        if !busqueda.isEmpty { partes.append(TextosZona02b.texto("zona02b.registroactividadswift.012", [String(describing: (busqueda))])) }
        if let clase = filtros.clase { partes.append(TextosZona02b.texto("zona02b.registroactividadswift.013", [String(describing: (titulo(clase)))])) }
        if let elemento = filtros.elemento {
            let titulo = resultado.titulosElemento[elemento] ?? elemento
            partes.append(TextosZona02b.texto("zona02b.registroactividadswift.014", [String(describing: (titulo))]))
        }
        if let severidad = filtros.severidad { partes.append(TextosZona02b.texto("zona02b.registroactividadswift.015", [String(describing: (titulo(severidad)))])) }
        if filtros.intervalo != .todo { partes.append(TextosZona02b.texto("zona02b.registroactividadswift.016", [String(describing: (titulo(filtros.intervalo)))])) }
        if let operacion = filtros.operacion {
            let titulo = resultado.operacionesDisponibles.first { $0.id == operacion }?.titulo ?? operacion
            partes.append(TextosZona02b.texto("zona02b.registroactividadswift.017", [String(describing: (titulo))]))
        }
        return partes
    }

    nonisolated static func titulo(_ clase: ClaseElementoRegistro) -> String {
        switch clase {
        case .motor: TextosZona02b.texto("zona02b.registroactividadswift.004")
        case .harness: TextosZona02b.texto("zona02b.registroactividadswift.005")
        case .fuente: TextosZona02b.texto("zona02b.registroactividadswift.006")
        }
    }

    nonisolated static func titulo(_ severidad: SeveridadEvento) -> String {
        switch severidad {
        case .info: TextosZona02b.texto("zona02b.registroactividadswift.001")
        case .aviso: TextosZona02b.texto("zona02b.registroactividadswift.002")
        case .error: TextosZona02b.texto("zona02b.registroactividadswift.003")
        }
    }

    nonisolated static func titulo(_ intervalo: IntervaloFechasRegistro) -> String {
        switch intervalo {
        case .todo: TextosZona02b.texto("zona02b.registroactividadswift.018")
        case .veinticuatroHoras: TextosZona02b.texto("zona02b.registroactividadswift.019")
        case .sieteDias: TextosZona02b.texto("zona02b.registroactividadswift.020")
        case .treintaDias: TextosZona02b.texto("zona02b.registroactividadswift.021")
        }
    }
}

// MARK: - Claves de presentación

nonisolated enum ClavesRegistro {
    static let plegada = "actividad.registro.plegada"
    static let clase = "actividad.registro.clase"
    static let elemento = "actividad.registro.elemento"
    static let estado = "actividad.registro.estado"
    static let intervalo = "actividad.registro.intervalo"
    static let operacion = "actividad.registro.operacion"
    static let busqueda = "actividad.registro.busqueda"
    static let detalles = "actividad.registro.detalles"
}
