//
//  CambioTroncal.swift — cambio del volumen troncal sobre la API de rutas
//
//  Qué cambia al elegir otro troncal, y todo a la vez (ver `CompromisoAlmacenamiento`):
//    · `almacenamiento.json`  la elección de volúmenes de Brida.
//    · `raices.json`          las raíces que lee `rutas.py`. Se escribe `nvme` y se conservan todas
//                             las demás claves (`estado`, `runtimes`…); `rutas.raices_efectivas` deriva de `nvme`
//                             lo que falte, así que la distribución de carpetas sigue viviendo en rutas.py.
//    · `rutas.env`            las variables que cargan las terminales y los LaunchAgents.
//    · Los catálogos que nombran un modelo o un motor por su ruta (`CatalogosMudados`), si la biblioteca se movió.
//  Los motores no guardan raíces propias: las toman de `rutas.py` al arrancar. Un motor que ya está en
//  marcha sigue con las raíces anteriores hasta que se reinicie.
//
//  Fallo cerrado: nada se escribe si el identificador elegido no coincide con el volumen montado.
//
//  Conexión activa: el cambio de troncal escribe `raices.json` y `rutas.env` junto a `almacenamiento.json` en un
//  único compromiso (`CompromisoAlmacenamiento`). Reparto del estado compartido (`rutas.estado()`), para no
//  partirlo:
//    · Un `estado` EXPLÍCITO en `raices.json` no lo toca: se conserva tal cual, y si cuelga de la carpeta que se
//      mueve se queda fuera del plan y del borrado. Su migración es de `migracion_estado.py`.
//    · Un `estado` derivado de `nvme` viaja dentro del plan verificado (va en «Modelos y cachés»).
//

import Darwin
import Foundation
import os

// MARK: - Destinos

/// Archivos que cambian juntos. En pruebas, ranuras y render nunca son los reales de la persona.
public struct DestinosConfiguracion: Equatable, Sendable {
    public let almacenamiento: URL
    public let raices: URL
    public let rutasEnv: URL
    public let diario: URL
    /// Carpeta personal que sustituye a `~` para el volumen de sistema («/»). En una instancia aislada
    /// vive dentro de su almacén: elegir el disco interno en una prueba no escribe en la casa real.
    public let carpetaPersonal: URL
    /// `true` si viven en el almacén aislado de la instancia.
    public let aislado: Bool

    public init(almacenamiento: URL, raices: URL, rutasEnv: URL, diario: URL,
                carpetaPersonal: URL, aislado: Bool) {
        self.almacenamiento = almacenamiento
        self.raices = raices
        self.rutasEnv = rutasEnv
        self.diario = diario
        self.carpetaPersonal = carpetaPersonal
        self.aislado = aislado
    }

    /// Mismos destinos con otra ruta para `almacenamiento.json` (las pruebas del panel la inyectan).
    public func usando(almacenamiento: URL) -> DestinosConfiguracion {
        DestinosConfiguracion(almacenamiento: almacenamiento, raices: raices, rutasEnv: rutasEnv,
                              diario: diario, carpetaPersonal: carpetaPersonal, aislado: aislado)
    }

    /// Rutas aisladas bajo `base`: la misma forma que las reales, sin tocar el HOME.
    public static func aisladas(en base: URL) -> DestinosConfiguracion {
        DestinosConfiguracion(
            almacenamiento: base.appendingPathComponent("almacenamiento.json"),
            raices: base.appendingPathComponent("config-brida/raices.json"),
            rutasEnv: base.appendingPathComponent("modelos-locales/rutas.env"),
            diario: base.appendingPathComponent("almacenamiento-cambio.diario.json"),
            carpetaPersonal: base.appendingPathComponent("casa", isDirectory: true),
            aislado: true)
    }

    /// Rutas reales de la persona: `~/.config/brida` (donde `rutas.py` busca `raices.json`) y
    /// `~/.config/modelos-locales/rutas.env`.
    public static func reales(carpetaPersonal: URL) -> DestinosConfiguracion {
        let brida = carpetaPersonal.appendingPathComponent(".config/brida", isDirectory: true)
        return DestinosConfiguracion(
            almacenamiento: brida.appendingPathComponent("almacenamiento.json"),
            raices: brida.appendingPathComponent("raices.json"),
            rutasEnv: carpetaPersonal.appendingPathComponent(".config/modelos-locales/rutas.env"),
            diario: brida.appendingPathComponent("almacenamiento-cambio.diario.json"),
            carpetaPersonal: carpetaPersonal,
            aislado: false)
    }
}

// MARK: - Raíces del volumen

extension VolumenMontado {
    /// Carpeta del volumen donde Brida puede escribir (la regla única de `RaizModelos`). El volumen de sistema
    /// («/») no admite escrituras en su raíz: usa la carpeta personal, que está en el mismo disco.
    /// Falla cerrado: si la raíz derivada colgaría del volumen de sistema, devuelve `RaizModelos.inerte`.
    public func raizEscribible(carpetaPersonal: URL) -> URL {
        RaizModelos.raizEscribible(raizVolumen: ruta, carpetaPersonal: carpetaPersonal) ?? RaizModelos.inerte
    }

    /// Raíz de los modelos y cachés (`nvme` en `raices.json`): `<volumen>/AI`, y `<casa>/Brida/AI` en el
    /// volumen de sistema. Es la MISMA que deriva el backend (`almacenamiento_config.raiz_modelos`).
    public func raizModelos(carpetaPersonal: URL) -> URL {
        RaizModelos.modelos(raizVolumen: ruta, carpetaPersonal: carpetaPersonal) ?? RaizModelos.inerte
    }

    /// Datos propios de Brida en este volumen: `<carpeta escribible>/Brida/Datos`.
    public func raizDatos(carpetaPersonal: URL) -> URL {
        RaizModelos.datos(raizVolumen: ruta, carpetaPersonal: carpetaPersonal) ?? RaizModelos.inerte
    }
}

// MARK: - raices.json

public enum RaicesBackend {
    public enum Error: Swift.Error, Equatable {
        /// El archivo existe pero no es un objeto JSON: no se pisa, se avisa.
        case ilegible
    }

    /// Claves que siguen al troncal cuando cuelgan del anterior: las cachés y las generaciones.
    /// `estado` NO está aquí: el estado compartido se conserva siempre tal como está (ver la cabecera).
    /// Con cada una, dónde la busca el backend si no se declara.
    static let derivadas = ["hf_hub": "huggingface/hub", "generaciones": "generaciones"]

    /// Claves explícitas de `raices.json` (solo lectura). Un archivo ausente o ilegible da un diccionario vacío.
    public static func claves(en url: URL) -> [String: String] {
        (try? Data(contentsOf: url)).map(claves(de:)) ?? [:]
    }

    static func claves(de datos: Data) -> [String: String] {
        let objeto = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any]
        return objeto?.compactMapValues { $0 as? String } ?? [:]
    }

    /// Carpeta de motores que usa el backend cuando `raices.json` no declara `runtimes`
    /// (`rutas.runtimes_por_defecto`): dentro del almacén, y en este Mac si el almacén está en red o no hay ninguno.
    static func motoresPorDefecto(raizModelos: String?, enRed: Bool, carpetaPersonal: URL) -> String {
        guard let raizModelos, !enRed else { return carpetaPersonal.appendingPathComponent("AI/runtimes").path }
        return URL(fileURLWithPath: raizModelos).appendingPathComponent("runtimes").path
    }

    /// La carpeta de motores en uso si tiene alguno que falta en la nueva: cambiar de almacén no puede darlos por
    /// ausentes. `nil` si vale la del almacén nuevo (`almacenamiento_config.runtimes_a_conservar`). Los motores se
    /// ejecutan siempre en este Mac: una carpeta en red, o de la que no se sabe dónde está, nunca se fija.
    static func motoresAConservar(enUso: String, nueva: String,
                                  sonda: @Sendable (String) -> Bool? = localidadPorStatfs) -> String? {
        guard esVolumenLocal(enUso, sonda: sonda) else { return nil }
        return instalaciones(en: enUso).isSubset(of: instalaciones(en: nueva)) ? nil : enUso
    }

    private static func instalaciones(en carpeta: String) -> Set<String> {
        let claves: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let entradas = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: carpeta), includingPropertiesForKeys: Array(claves),
            options: .skipsHiddenFiles)) ?? []
        return Set(entradas.filter {
            let valores = try? $0.resourceValues(forKeys: claves)
            return valores?.isDirectory == true || valores?.isSymbolicLink == true
        }.map(\.lastPathComponent))
    }

    /// Contenido nuevo: `nvme` apunta a `raizModelos`. Se conservan TODAS las claves existentes (`estado`,
    /// `runtimes`…) salvo las cachés que colgaban del troncal anterior: esas se quitan para que sigan al nuevo
    /// (si no, el backend seguiría escribiendo en el disco viejo). Con `movida`, la biblioteca anterior viajó entera al
    /// nuevo: una caché en una carpeta propia sigue ahí dentro, y su clave pasa a la misma carpeta del disco nuevo.
    /// `motores` fija la carpeta de motores si no había ninguna declarada.
    public static func contenido(existente: Data?, raizModelos: String, motores: String? = nil,
                                 movida: Bool = false) throws -> Data {
        var objeto: [String: Any] = [:]
        if let existente, !existente.isEmpty {
            guard let lectura = (try? JSONSerialization.jsonObject(with: existente)) as? [String: Any] else {
                throw Error.ilegible
            }
            objeto = lectura
        }
        if let anterior = objeto["nvme"] as? String {
            let mudanza = Mudanzas([Mudanza(de: anterior, a: raizModelos)])
            for (clave, habitual) in derivadas {
                guard let valor = objeto[clave] as? String, let nueva = mudanza.nueva(valor) else { continue }
                objeto[clave] = movida && nueva != raizModelos + "/" + habitual ? nueva : nil
            }
        }
        objeto["nvme"] = raizModelos
        if objeto["runtimes"] == nil { objeto["runtimes"] = motores }
        return try JSONSerialization.data(withJSONObject: objeto,
                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

// MARK: - rutas.env

extension RutasEntorno {
    /// Aplica estos valores sobre un `rutas.env` existente sin perder lo que la persona escribió: solo se
    /// reescribe el valor de las claves conocidas (con su comentario final) y se añaden las que falten.
    /// Sin archivo previo, devuelve el contenido completo con su cabecera.
    public func aplicar(sobre existente: String?) -> String {
        guard let existente, !existente.isEmpty else { return contenidoRutasEnv() }
        let nuevos = Dictionary(valores.map { ($0.clave, $0.ruta) }, uniquingKeysWith: { _, ultimo in ultimo })
        var vistas = Set<String>()
        var lineas = existente.components(separatedBy: "\n").map { linea -> String in
            guard let (clave, resto) = Self.asignacion(en: linea), let ruta = nuevos[clave] else { return linea }
            vistas.insert(clave)
            return "export \(clave)=\"\(ruta)\"\(resto)"
        }
        let faltan = valores.filter { !vistas.contains($0.clave) }
        if !faltan.isEmpty {
            while lineas.last == "" { lineas.removeLast() }
            lineas += faltan.map { "export \($0.clave)=\"\($0.ruta)\"" }
            lineas.append("")
        }
        return lineas.joined(separator: "\n")
    }

    /// `export CLAVE="valor"  # comentario` → (CLAVE, "  # comentario"). Otras líneas no se tocan.
    private static func asignacion(en linea: String) -> (String, String)? {
        guard linea.hasPrefix("export ") else { return nil }
        let cuerpo = linea.dropFirst("export ".count)
        guard let igual = cuerpo.firstIndex(of: "=") else { return nil }
        let clave = String(cuerpo[cuerpo.startIndex..<igual])
        guard !clave.isEmpty, clave.allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "_" }) else { return nil }
        let valor = cuerpo[cuerpo.index(after: igual)...]
        guard valor.first == "\"", let cierre = valor.dropFirst().firstIndex(of: "\"") else { return (clave, "") }
        return (clave, String(valor[valor.index(after: cierre)...]))
    }
}

// MARK: - Plan y ejecución

/// Una carpeta que se copia al troncal nuevo.
public struct ParMigracion: Codable, Equatable, Sendable {
    /// Qué se mueve: decide los avisos. La etiqueta solo se enseña.
    public enum Contenido: String, Codable, Sendable { case datos, modelos }

    public let contenido: Contenido
    public let origen: URL
    public let destino: URL
    public let plan: PlanMigracion
    /// Disco del origen, si no es el del Mac: sin él conectado no se da nada por copiado ni por borrado.
    public let origenUUID: String?
    public let origenNombre: String?

    public init(contenido: Contenido, origen: URL, destino: URL, plan: PlanMigracion, origenUUID: String? = nil,
                origenNombre: String? = nil) {
        self.contenido = contenido
        self.origen = origen
        self.destino = destino
        self.plan = plan
        self.origenUUID = origenUUID
        self.origenNombre = origenNombre
    }

    private enum CodingKeys: String, CodingKey { case contenido, etiqueta, origen, destino, plan, origenUUID, origenNombre }

    /// Una copia a medias de una versión anterior no dice el contenido: solo su etiqueta, siempre en español.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let etiquetaAnterior = try c.decodeIfPresent(String.self, forKey: .etiqueta)
        self.init(contenido: try c.decodeIfPresent(Contenido.self, forKey: .contenido)
                    ?? (etiquetaAnterior == "Modelos y cachés" ? .modelos : .datos),
                  origen: try c.decode(URL.self, forKey: .origen), destino: try c.decode(URL.self, forKey: .destino),
                  plan: try c.decode(PlanMigracion.self, forKey: .plan),
                  origenUUID: try c.decodeIfPresent(String.self, forKey: .origenUUID),
                  origenNombre: try c.decodeIfPresent(String.self, forKey: .origenNombre))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(contenido, forKey: .contenido)
        try c.encode(origen, forKey: .origen)
        try c.encode(destino, forKey: .destino)
        try c.encode(plan, forKey: .plan)
        try c.encodeIfPresent(origenUUID, forKey: .origenUUID)
        try c.encodeIfPresent(origenNombre, forKey: .origenNombre)
    }

    /// El nombre de lo que se mueve, en el idioma de la app.
    public var etiqueta: String {
        switch contenido {
        case .datos: TextosZona02e.t("core.cambio-troncal.datos-brida")
        case .modelos: TextosZona02e.t("core.cambio-troncal.modelos-caches")
        }
    }

    func con(plan: PlanMigracion) -> ParMigracion {
        ParMigracion(contenido: contenido, origen: origen, destino: destino, plan: plan, origenUUID: origenUUID, origenNombre: origenNombre)
    }

    /// Donde se copia hasta que está todo: una carpeta oculta junto al destino. Así una copia a medias nunca pasa por
    /// una biblioteca, ni para Brida ni para el backend.
    var provisional: URL { CambioTroncal.provisional(de: destino) }
}

/// Plan completo del cambio: los datos de Brida y, si el troncal anterior los tiene, los modelos y cachés.
/// Queda atado al volumen para el que se calculó: ejecutar o borrar con otro volumen se rechaza.
public struct PlanTroncal: Codable, Equatable, Sendable {
    public let pares: [ParMigracion]
    public let espacioLibreDestino: Int64
    /// Volumen para el que se calculó el plan (identificador, nombre visible y ruta de montaje).
    public let volumenUUID: String
    public let volumenNombre: String
    public let volumenRuta: String
    /// Nombre del disco del que salen los datos (el troncal anterior); vacío si no había ninguno configurado.
    public let volumenOrigenNombre: String
    /// Raíz escribible del volumen: ningún tramo de ruta entre ella y el destino puede ser un enlace.
    public let raizContencion: URL?
    /// El destino es un disco interno del Mac: hace falta la aceptación explícita para ejecutarlo.
    public let destinoInterno: Bool

    public init(pares: [ParMigracion], espacioLibreDestino: Int64, volumenUUID: String = "",
                volumenNombre: String = "", volumenRuta: String = "", volumenOrigenNombre: String = "",
                raizContencion: URL? = nil, destinoInterno: Bool = false) {
        self.pares = pares
        self.espacioLibreDestino = espacioLibreDestino
        self.volumenUUID = volumenUUID
        self.volumenNombre = volumenNombre
        self.volumenRuta = volumenRuta
        self.volumenOrigenNombre = volumenOrigenNombre
        self.raizContencion = raizContencion
        self.destinoInterno = destinoInterno
    }

    var mudanzas: [Mudanza] { pares.first?.plan.mudanzas ?? [] }

    /// `true` si la biblioteca viaja en este plan.
    func copia(_ biblioteca: URL) -> Bool {
        pares.contains { $0.origen.standardizedFileURL.path == biblioteca.standardizedFileURL.path }
    }

    func con(pares: [ParMigracion]) -> PlanTroncal {
        PlanTroncal(pares: pares, espacioLibreDestino: espacioLibreDestino, volumenUUID: volumenUUID,
                    volumenNombre: volumenNombre, volumenRuta: volumenRuta, volumenOrigenNombre: volumenOrigenNombre,
                    raizContencion: raizContencion, destinoInterno: destinoInterno)
    }

    public var totalBytes: Int64 { pares.reduce(0) { $0 + $1.plan.totalBytes } }
    public var totalArchivos: Int { pares.reduce(0) { $0 + $1.plan.archivos.count } }
    public var totalElementos: Int { pares.reduce(0) { $0 + $1.plan.totalElementos } }
    /// Elementos que no se pueden copiar: se conservan en el origen.
    public var totalOmitidos: Int { pares.reduce(0) { $0 + $1.plan.omitidos.count } }
    /// Lo que falta por copiar: una copia anterior a medias ya cuenta.
    public var bytesPendientes: Int64 { pares.reduce(0) { $0 + $1.plan.bytesPendientes } }
    public var espacioSuficiente: Bool { espacioLibreDestino >= bytesPendientes }
    public var tiempoEstimadoSegundos: Double {
        Double(bytesPendientes) / Double(PlanMigracion.velocidadSupuestaBytesPorSegundo)
    }
}

/// Si el cambio de troncal también actualiza las raíces del backend y las terminales.
public enum ConexionRutas: Sendable {
    /// Solo `almacenamiento.json` (y los datos de Brida al mover). Sin las raíces del backend.
    case pendiente
    /// `almacenamiento.json` + `raices.json` + `rutas.env`, y los modelos y cachés del troncal anterior al mover.
    case activa
}

public enum CambioTroncal {
    /// El cambio de troncal actualiza también `raices.json` y `rutas.env`.
    public static let conexionPorDefecto: ConexionRutas = .activa

    public enum Error: Swift.Error, Equatable {
        case volumenNoMontado
        case otroVolumen
        case discoInternoProtegido
        /// El destino es el disco interno del Mac y la persona no lo aceptó de forma explícita.
        case discoInternoSinConfirmar
        /// El plan se calculó para otro disco que el que se quiere usar ahora.
        case planDeOtroDisco
        /// El origen contiene la carpeta que Brida usa ahora o el destino de la copia: no se borra.
        case origenEnUso(String)
        /// El destino ya tiene datos y no es una copia a medias de este mismo cambio.
        case destinoOcupado(String)
        /// El destino existe pero su contenido no se puede listar: no se supone libre.
        case destinoIlegible(String, String)
        case copiaNoCoincide(String)
        case raicesIlegibles
        case rutasEnvIlegible
        /// La carpeta escribible del disco elegido colgaría del volumen de sistema: no se escribe nada.
        case raizNoEscribible
        /// El disco del que se copió no está conectado: no se sabe qué queda en él.
        case origenNoMontado(String)
        /// En la copia queda algún enlace que lleva al origen: si se borrara, se rompería.
        case enlacesAlOrigen([String])
        /// La persona canceló la copia.
        case cancelada
    }

    /// Calcula qué se copiará. No escribe nada. Si la biblioteca en uso no se puede leer entera, falla: moverla a medias
    /// dejaría a Brida en el disco nuevo sin sus modelos.
    public static func planificar(datosBrida: URL,
                                  troncalActual: AsignacionVolumen?,
                                  nuevo: VolumenMontado,
                                  detector: any DetectorVolumenes,
                                  destinos: DestinosConfiguracion,
                                  conexion: ConexionRutas = CambioTroncal.conexionPorDefecto,
                                  dispositivoSistema: dev_t? = nil) throws -> PlanTroncal {
        let carpetaPersonal = destinos.carpetaPersonal
        try exigirMontado(nuevo, detector: detector, dispositivoSistema: dispositivoSistema)
        let gestor = FileManager.default
        let destinoDatos = nuevo.raizDatos(carpetaPersonal: carpetaPersonal)
        let contencion = nuevo.raizEscribible(carpetaPersonal: carpetaPersonal)
        guard destinoDatos != RaizModelos.inerte, contencion != RaizModelos.inerte else {
            throw Error.raizNoEscribible
        }
        var candidatos: [(ParMigracion.Contenido, URL, URL, [String])] = [
            (.datos, datosBrida, destinoDatos, []),
        ]
        let explicitas = RaicesBackend.claves(en: destinos.raices)
        let antes = ConfiguracionAlmacenamiento(troncal: troncalActual)
        let biblioteca = antes.bibliotecaEnUso(raices: explicitas, carpetaPersonal: carpetaPersonal)
        if conexion == .activa, let modelos = biblioteca {
            guard conectada(modelos, declarada: antes, detector: detector, dispositivoSistema: dispositivoSistema) else {
                throw Error.origenNoMontado(nombreDelDisco(de: modelos, declarada: antes, detector: detector))
            }
            let destinoModelos = nuevo.raizModelos(carpetaPersonal: carpetaPersonal)
            guard modelos != RaizModelos.inerte, destinoModelos != RaizModelos.inerte else {
                throw Error.raizNoEscribible
            }
            // Una dentro de la otra no se puede copiar: se queda donde está y `confirmar` la conserva.
            let separadas = !modelos.path.estaDentro(de: destinoModelos.path)
                && !destinoModelos.path.estaDentro(de: modelos.path)
            var esCarpeta: ObjCBool = false
            if separadas, gestor.fileExists(atPath: modelos.path, isDirectory: &esCarpeta), esCarpeta.boolValue {
                // Lo que otra configuración (`estado` o `runtimes` explícitos en raices.json) sigue usando dentro
                // de esa carpeta no viaja ni se borra: es de `migracion_estado.py` / de la persona.
                var excluir = ["estado", "runtimes"].compactMap { clave -> String? in
                    guard let ruta = explicitas[clave] else { return nil }
                    let normalizada = URL(fileURLWithPath: ruta).standardizedFileURL.path
                    let prefijo = modelos.standardizedFileURL.path + "/"
                    return normalizada.hasPrefix(prefijo) ? String(normalizada.dropFirst(prefijo.count)) : nil
                }
                // Un troncal de red lo controla otra máquina y no recibe ejecutables. Los runtimes dedicados
                // (`AI/runtimes`) se quedan fuera aunque raices.json no declare `runtimes`; el backend los busca
                // en el disco del Mac con troncal de red.
                if nuevo.uuid.lowercased().hasPrefix("red:"), !excluir.contains("runtimes") {
                    excluir.append("runtimes")
                }
                candidatos.append((.modelos, modelos, destinoModelos, excluir))
            }
        }
        let mudanzas = candidatos.map { Mudanza(de: $0.1.path, a: $0.2.path, seQuedan: $0.3) }
        let montados = detector.montados()
        let pares = try candidatos.map { contenido, origen, destino, excluir in
            try exigirDestinoLibre(destino)
            let previa = tieneDiario(destino) ? destino : provisional(de: destino)
            let plan = try MigracionAlmacenamiento.planificar(
                origen: origen, destino: destino, espacioLibreDestino: nuevo.libreBytes, excluir: excluir,
                mudanzas: mudanzas, copiaPrevia: previa)
            let disco = discoExterno(de: origen, montados: montados)
            return ParMigracion(contenido: contenido, origen: origen, destino: destino, plan: plan,
                                origenUUID: disco?.uuid, origenNombre: disco?.nombre)
        }
        return PlanTroncal(pares: pares, espacioLibreDestino: nuevo.libreBytes, volumenUUID: nuevo.uuid,
                           volumenNombre: nuevo.nombre, volumenRuta: nuevo.ruta,
                           volumenOrigenNombre: troncalActual?.nombre
                               ?? biblioteca.map { nombreDelDisco(de: $0, declarada: antes, detector: detector) } ?? "",
                           raizContencion: contencion,
                           destinoInterno: !nuevo.externo)
    }

    /// Comprobación del volumen del PLAN antes de cada escritura: es el disco para el que se calculó, no el que
    /// esté seleccionado ahora. Un disco ausente, o distinto en la misma ruta, detiene la copia.
    ///
    /// Se llama varias veces por archivo y preguntar al sistema por todos los discos cuesta más que copiar uno pequeño:
    /// mientras la raíz del disco siga siendo la misma carpeta, esa pregunta se repite como mucho una vez por segundo.
    public static func comprobacion(de plan: PlanTroncal, detector: any DetectorVolumenes,
                                    dispositivoSistema: dev_t? = nil) -> @Sendable () throws -> Void {
        let ruta = plan.volumenRuta, uuid = plan.volumenUUID
        let ultima = OSAllocatedUnfairLock<(raiz: RaizMontada, instante: ContinuousClock.Instant)?>(initialState: nil)
        return {
            let raiz = RaizMontada(ruta)
            if let raiz, let previa = ultima.withLock({ $0 }), previa.raiz == raiz, .now - previa.instante < .seconds(1) { return }
            switch VerificacionMontaje.comprobar(ruta: ruta, uuidEsperado: uuid, detector: detector,
                                                 dispositivoSistema: dispositivoSistema, autorizar: true) {
            case .montado: ultima.withLock { $0 = raiz.map { ($0, .now) } }
            case .noMontado, .sinComprobar: throw Error.volumenNoMontado
            case .otroVolumen: throw Error.otroVolumen
            }
        }
    }

    /// Comprueba que cada origen se puede leer y es el del plan, no otro disco montado en la misma ruta. Como la del
    /// destino, pregunta al sistema una vez por segundo como mucho mientras la carpeta siga siendo la misma.
    static func comprobacionDelOrigen(de plan: PlanTroncal, detector: any DetectorVolumenes) -> @Sendable () throws -> Void {
        let pares = plan.pares
        let ultima = OSAllocatedUnfairLock<(raices: [RaizMontada?], instante: ContinuousClock.Instant)?>(initialState: nil)
        return {
            let raices = pares.map { RaizMontada($0.origen.path) }
            if !raices.contains(nil), let previa = ultima.withLock({ $0 }), previa.raices == raices,
               .now - previa.instante < .seconds(1) { return }
            for par in pares {
                try exigirOrigen(par, montados: detector.montados())
                guard MigracionAlmacenamiento.tipo(de: par.origen) == .carpeta else {
                    throw MigracionAlmacenamiento.Error.origenNoLegible(par.origen.path)
                }
            }
            ultima.withLock { $0 = (raices, .now) }
        }
    }

    /// El disco del origen está conectado y es el mismo del que se hizo el plan.
    static func exigirOrigen(_ par: ParMigracion, montados: [VolumenMontado]) throws {
        let origen = par.origen.standardizedFileURL.path
        guard UbicacionCarpeta.de(origen, montados: montados) != .discoAusente,
              discoExterno(de: par.origen, montados: montados)?.uuid == par.origenUUID else {
            throw Error.origenNoMontado(par.origenNombre ?? nombreEnVolumes(origen))
        }
    }

    /// Lo que distingue un montaje de otro en la misma ruta sin preguntar por el disco: si se desconecta, la ruta falta
    /// o es una carpeta de otro dispositivo.
    private struct RaizMontada: Equatable {
        let dispositivo: dev_t
        let nodo: UInt64
        let creada: Int

        init?(_ ruta: String) {
            var datos = stat()
            guard stat(ruta, &datos) == 0 else { return nil }
            (dispositivo, nodo, creada) = (datos.st_dev, datos.st_ino, datos.st_birthtimespec.tv_sec)
        }
    }

    /// Copia cada par a su carpeta provisional, verificando cada archivo por hash, y al final pone todas en su sitio.
    /// `progreso` recibe (hechos, total) del plan completo. Rechaza un plan de otro identificador y un disco interno
    /// sin aceptar. Una copia a medias se retoma donde quedó.
    ///
    /// Devuelve el plan de lo que se copió de verdad: lo que Brida descargó o guardó mientras se copiaba entra en una
    /// segunda pasada, y es ese plan el que se confirma y el que se borra después. Si un disco se desconecta, para donde
    /// esté: sin el origen delante no se da nada por copiado.
    @concurrent @discardableResult
    public static func ejecutar(_ plan: PlanTroncal,
                                volumenUUID: String? = nil,
                                detector: any DetectorVolumenes,
                                dispositivoSistema: dev_t? = nil,
                                aceptaDiscoInterno: Bool = false,
                                cancelada: @Sendable @escaping () -> Bool = { false },
                                progreso: @MainActor @Sendable @escaping (Int, Int) -> Void) async throws -> PlanTroncal {
        if let volumenUUID, volumenUUID != plan.volumenUUID { throw Error.planDeOtroDisco }
        if plan.destinoInterno && !aceptaDiscoInterno { throw Error.discoInternoSinConfirmar }
        let montado = comprobacion(de: plan, detector: detector, dispositivoSistema: dispositivoSistema)
        let legible = comprobacionDelOrigen(de: plan, detector: detector)
        let comprobar: @Sendable () throws -> Void = {
            if cancelada() { throw Error.cancelada }
            try montado()
            try legible()
        }
        try comprobar()
        for par in plan.pares { try apartarCopiaAMedias(de: par.destino) }
        let total = plan.totalArchivos
        var previos = 0
        for par in plan.pares {
            let base = previos
            try await MigracionAlmacenamiento.ejecutarAsync(
                par.plan, origen: par.origen, destino: par.provisional, contencion: plan.raizContencion,
                provisional: true, comprobarDestino: comprobar
            ) { hechos in progreso(base + hechos, total) }
            previos += par.plan.archivos.count
        }
        var copiados: [ParMigracion] = []
        for par in plan.pares {
            let ahora = try MigracionAlmacenamiento.planificar(
                origen: par.origen, destino: par.destino, espacioLibreDestino: par.plan.espacioLibreDestino,
                excluir: par.plan.excluidos, mudanzas: par.plan.mudanzas, copiaPrevia: par.provisional)
            let antes = Set(par.plan.archivos.map { "\($0.bytes) \($0.modificado) \($0.ruta)" })
            let iguales = ahora.archivos.filter { antes.contains("\($0.bytes) \($0.modificado) \($0.ruta)") }
            try await MigracionAlmacenamiento.ejecutarAsync(
                ahora, origen: par.origen, destino: par.provisional, contencion: plan.raizContencion,
                provisional: true, comprobados: Set(iguales.map(\.ruta)), comprobarDestino: comprobar) { _ in }
            let hechos = try MigracionAlmacenamiento.cargarProgreso(
                par.provisional.appendingPathComponent(MigracionAlmacenamiento.nombreDiario)).completados
            copiados.append(par.con(plan: ahora.con(archivos: ahora.archivos.map { $0.con(copiado: hechos[$0.ruta]?.sha256) })))
        }
        for par in copiados {
            try comprobar()
            try poner(par.provisional, en: par.destino)
        }
        return plan.con(pares: copiados)
    }

    /// Borra los orígenes copiados, elemento a elemento y solo lo verificado: cada archivo por hash y cada enlace
    /// por su destino. No toca nada si el disco del plan no es el que está montado, si falta el del origen, si un
    /// origen contiene la carpeta que Brida usa ahora (`baseActiva`) o algún destino, ni si en la copia queda un enlace
    /// que lleve al origen. Lo no verificado (omitidos, archivos nuevos desde el plan, lo excluido) se conserva y se
    /// devuelve en `restantes`. Si se corta, se puede repetir.
    ///
    /// Con `enUso`, el cambio ya está confirmado y Brida trabaja en la copia: lo que haya cambiado en ella no es un
    /// fallo, y su original se conserva. Antes de borrar se lleva a ella lo que siguió llegando al origen.
    public static func borrarOrigenes(_ plan: PlanTroncal,
                                      volumenUUID: String? = nil,
                                      detector: any DetectorVolumenes,
                                      dispositivoSistema: dev_t? = nil,
                                      baseActiva: URL? = nil,
                                      enUso: Bool = false) throws -> ResultadoBorrado {
        if let volumenUUID, volumenUUID != plan.volumenUUID { throw Error.planDeOtroDisco }
        try comprobacion(de: plan, detector: detector, dispositivoSistema: dispositivoSistema)()
        let montados = detector.montados()
        for par in plan.pares {
            let origen = par.origen.standardizedFileURL.path
            let protegidos = [baseActiva?.standardizedFileURL.path].compactMap { $0 }
                + plan.pares.map { $0.destino.standardizedFileURL.path }
                + [plan.volumenRuta]
            if protegidos.contains(where: { $0 == origen || $0.hasPrefix(origen + "/") }) {
                throw Error.origenEnUso(par.etiqueta)
            }
            try exigirOrigen(par, montados: montados)
        }
        let plan = enUso ? try llevarLoPosterior(plan, detector: detector, dispositivoSistema: dispositivoSistema) : plan
        let alOrigen = enlacesAlOrigen(plan)
        guard alOrigen.isEmpty else { throw Error.enlacesAlOrigen(alOrigen) }
        // Primero se comprueba todo; solo entonces se borra algo.
        do {
            let borrables = try plan.pares.map {
                try MigracionAlmacenamiento.verificarCopia($0.plan, origen: $0.origen, destino: $0.destino, enUso: enUso)
            }
            var borrados = 0
            var restantes: [String] = []
            for (par, borrable) in zip(plan.pares, borrables) {
                let resultado = try MigracionAlmacenamiento.borrar(borrable, de: par.plan, origen: par.origen)
                borrados += resultado.borrados
                restantes += resultado.restantes.map { par.origen.lastPathComponent + "/" + $0 }
            }
            return ResultadoBorrado(borrados: borrados, restantes: restantes)
        } catch MigracionAlmacenamiento.Error.copiaNoCoincide(let ruta) {
            throw Error.copiaNoCoincide(ruta)
        }
    }

    /// Lleva al disco nuevo, ya en uso, lo que se escribió en el anterior después de copiarlo. Necesita los dos discos.
    static func llevarLoPosterior(_ plan: PlanTroncal, detector: any DetectorVolumenes,
                                  dispositivoSistema: dev_t? = nil) throws -> PlanTroncal {
        let montado = comprobacion(de: plan, detector: detector, dispositivoSistema: dispositivoSistema)
        return plan.con(pares: try plan.pares.map { par in
            par.con(plan: try MigracionAlmacenamiento.llevarLoPosterior(a: par.plan, origen: par.origen, destino: par.destino) {
                try montado()
                try exigirOrigen(par, montados: detector.montados())
            })
        })
    }

    /// Enlaces de la copia que todavía llevan al origen. Mientras haya alguno no se ofrece borrarlo.
    public static func enlacesAlOrigen(_ plan: PlanTroncal) -> [String] {
        plan.pares.flatMap { MigracionAlmacenamiento.enlacesAlOrigen(en: $0.destino, mudanzas: plan.mudanzas) }
    }

    /// Punto de compromiso: configuración, `raices.json` y `rutas.env` cambian juntos o no cambian.
    /// Termina antes cualquier compromiso interrumpido del mismo destino.
    ///
    /// Lo que se queda en su sitio (la biblioteca anterior, si `plan` no la copió, y el disco de los motores) entra
    /// declarado en la configuración, que se devuelve tal como se guardó. Sin `plan` («Empezar vacío»), lo que otra
    /// copia dejó a medias en ese disco se descarta: sus originales siguen en su sitio.
    @discardableResult
    public static func confirmar(configuracion: ConfiguracionAlmacenamiento,
                                 nuevo: VolumenMontado,
                                 destinos: DestinosConfiguracion,
                                 detector: any DetectorVolumenes,
                                 conexion: ConexionRutas = CambioTroncal.conexionPorDefecto,
                                 dispositivoSistema: dev_t? = nil,
                                 aceptaDiscoInterno: Bool = false,
                                 plan: PlanTroncal? = nil) throws -> ConfiguracionAlmacenamiento {
        let carpetaPersonal = destinos.carpetaPersonal
        guard configuracion.puedeSerTroncal(nuevo) else { throw Error.discoInternoProtegido }
        guard nuevo.externo || aceptaDiscoInterno else { throw Error.discoInternoSinConfirmar }
        try exigirMontado(nuevo, detector: detector, dispositivoSistema: dispositivoSistema)
        try CompromisoAlmacenamiento.recuperar(diario: destinos.diario)
        let gestor = FileManager.default
        var configuracion = configuracion
        var cambios: [CambioArchivo] = []
        if conexion == .activa {
            let modelos = nuevo.raizModelos(carpetaPersonal: carpetaPersonal)
            let escribible = nuevo.raizEscribible(carpetaPersonal: carpetaPersonal)
            guard modelos != RaizModelos.inerte, escribible != RaizModelos.inerte else {
                throw Error.raizNoEscribible
            }
            // Un archivo que existe pero no se puede leer no se pisa: se avisa antes de cambiar nada.
            let raices: Data
            let previas: [String: String]
            let antes = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento)
            do {
                let previoRaices: Data? = gestor.fileExists(atPath: destinos.raices.path)
                    ? try Data(contentsOf: destinos.raices) : nil
                previas = previoRaices.map(RaicesBackend.claves(de:)) ?? [:]
                let enUso = RaicesBackend.motoresPorDefecto(
                    raizModelos: previas["nvme"], enRed: antes.troncal?.esDeRed == true,
                    carpetaPersonal: carpetaPersonal)
                let propuestos = RaicesBackend.motoresPorDefecto(
                    raizModelos: modelos.path, enRed: nuevo.esDeRed, carpetaPersonal: carpetaPersonal)
                raices = try RaicesBackend.contenido(
                    existente: previoRaices, raizModelos: modelos.path,
                    motores: RaicesBackend.motoresAConservar(enUso: enUso, nueva: propuestos),
                    movida: antes.bibliotecaEnUso(raices: previas, carpetaPersonal: carpetaPersonal)
                        .map { plan?.copia($0) == true } ?? false)
            } catch { throw Error.raicesIlegibles }
            let nuevas = RaicesBackend.claves(de: raices)
            let montados = detector.montados()
            if let anterior = antes.bibliotecaEnUso(raices: previas, carpetaPersonal: carpetaPersonal) {
                let copiada = plan?.copia(anterior) == true
                configuracion.conservarBiblioteca(anterior, hfHub: previas["hf_hub"], nueva: modelos, copiada: copiada,
                                                  antes: antes, montados: montados)
            }
            configuracion.cubrir(raices: nuevas, antes: antes, montados: montados)
            let entorno = RutasEntorno.derivar(desde: modelos.deletingLastPathComponent().path,
                                               hfHub: nuevas["hf_hub"])
            let previo: String?
            do {
                previo = gestor.fileExists(atPath: destinos.rutasEnv.path)
                    ? try String(contentsOf: destinos.rutasEnv, encoding: .utf8) : nil
            } catch { throw Error.rutasEnvIlegible }
            // `rutas.py` exige que la raíz exista. Se crea tramo a tramo sin seguir enlaces, dentro del volumen validado.
            try MigracionAlmacenamiento.crearCarpetas(modelos, bajo: escribible)
            if plan == nil {
                CopiaPendiente.cargar(destinos)?.descartar(destinos, detector: detector)
                try descartarCopiaAMedias(en: modelos, original: antes.bibliotecaEnUso(raices: previas, carpetaPersonal: carpetaPersonal))
                try descartarCopiaAMedias(en: nuevo.raizDatos(carpetaPersonal: carpetaPersonal), original: nil)
            }
            cambios.append(CambioArchivo(destino: destinos.raices, contenido: raices))
            cambios.append(CambioArchivo(destino: destinos.rutasEnv, contenido: Data(entorno.aplicar(sobre: previo).utf8)))
        }
        cambios.insert(CambioArchivo(destino: destinos.almacenamiento, contenido: try configuracion.codificar()), at: 0)
        try CatalogosMudados.conCerrojo(carpetaPersonal: carpetaPersonal) {
            let catalogos = conexion == .activa
                ? plan.map { CatalogosMudados.cambios($0.mudanzas, carpetaPersonal: carpetaPersonal) } ?? [] : []
            try CompromisoAlmacenamiento.aplicar(cambios + catalogos, diario: destinos.diario)
        }
        if let plan { MudanzasConfirmadas.registrar(plan.mudanzas) }
        if let plan { rematar(plan, configuracion: configuracion, carpetaPersonal: carpetaPersonal) }
        return configuracion
    }

    /// Lo que sigue al compromiso y se puede repetir: la copia deja de ser provisional y los enlaces de fuera de la
    /// biblioteca (los de los motores y los de las bibliotecas anteriores) pasan a la ruta nueva, igual que los que algo
    /// que ya estaba en marcha haya creado después en la copia.
    static func rematar(_ plan: PlanTroncal, configuracion: ConfiguracionAlmacenamiento, carpetaPersonal: URL) {
        for par in plan.pares { unlink(par.destino.appendingPathComponent(MigracionAlmacenamiento.nombreDiario).path) }
        let anteriores = configuracion.adicionales.flatMap(\.bibliotecas).map { URL(fileURLWithPath: $0.raiz, isDirectory: true) }
        CatalogosMudados.rehacerEnlaces(plan.mudanzas, bibliotecas: anteriores + plan.pares.map(\.destino), carpetaPersonal: carpetaPersonal)
    }

    /// La biblioteca se puede leer: está en este Mac o su disco es el declarado (o, sin declarar, el que hay montado).
    private static func conectada(_ biblioteca: URL, declarada antes: ConfiguracionAlmacenamiento,
                                  detector: any DetectorVolumenes, dispositivoSistema: dev_t?) -> Bool {
        let montados = detector.montados()
        let volumen: (ruta: String, uuid: String)
        if let disco = antes.declaracion(de: biblioteca.path, montados: montados) {
            volumen = (disco.ruta, disco.uuid)
        } else {
            switch UbicacionCarpeta.de(biblioteca.path, montados: montados) {
            case .esteMac: return true
            case .volumen(let montado): volumen = (montado.ruta, montado.uuid)
            case .discoAusente: return false
            }
        }
        return VerificacionMontaje.comprobar(ruta: volumen.ruta, uuidEsperado: volumen.uuid, detector: detector,
                                             dispositivoSistema: dispositivoSistema) == .montado
    }

    private static func nombreDelDisco(de biblioteca: URL, declarada antes: ConfiguracionAlmacenamiento,
                                       detector: any DetectorVolumenes) -> String {
        let montados = detector.montados()
        switch UbicacionCarpeta.de(biblioteca.path, montados: montados) {
        case .esteMac: return antes.declaracion(de: biblioteca.path, montados: montados)?.nombre ?? NombreAlmacenamiento.nombreDelDiscoDelMac
        case .volumen(let montado): return montado.nombre
        case .discoAusente:
            return antes.declaracion(de: biblioteca.path, montados: montados)?.nombre ?? nombreEnVolumes(biblioteca.path)
        }
    }

    /// El nombre con el que macOS monta un disco que ahora no está: `/Volumes/<nombre>/…`.
    private static func nombreEnVolumes(_ ruta: String) -> String {
        let tramos = Mudanzas.tramos(ruta)
        return tramos.first == "Volumes" && tramos.count > 1 ? tramos[1] : ruta
    }

    private static func exigirMontado(_ volumen: VolumenMontado, detector: any DetectorVolumenes,
                                      dispositivoSistema: dev_t?) throws {
        switch VerificacionMontaje.comprobar(ruta: volumen.ruta, uuidEsperado: volumen.uuid, detector: detector,
                                             dispositivoSistema: dispositivoSistema, autorizar: true) {
        case .montado: return
        case .noMontado, .sinComprobar: throw Error.volumenNoMontado
        case .otroVolumen: throw Error.otroVolumen
        }
    }

    // MARK: La copia provisional

    static func provisional(de destino: URL) -> URL {
        destino.deletingLastPathComponent().appendingPathComponent(".\(destino.lastPathComponent).brida-copia", isDirectory: true)
    }

    private static func tieneDiario(_ carpeta: URL) -> Bool {
        MigracionAlmacenamiento.tipo(de: carpeta.appendingPathComponent(MigracionAlmacenamiento.nombreDiario)) == .archivo
    }

    /// Una copia que se cortó ya en su sitio definitivo (al poner las carpetas, o con una versión anterior de Brida)
    /// vuelve a ser provisional.
    private static func apartarCopiaAMedias(de destino: URL) throws {
        guard tieneDiario(destino) else { return try exigirSitio(destino) }
        let aparte = provisional(de: destino)
        guard MigracionAlmacenamiento.tipo(de: aparte) == nil else { throw Error.destinoOcupado(destino.path) }
        try MigracionAlmacenamiento.anotarQueEstuvoEnSuSitio(destino)
        guard rename(destino.path, aparte.path) == 0 else { throw MigracionAlmacenamiento.Error.verificacionFallida(destino.lastPathComponent) }
    }

    private static func descartarCopiaAMedias(en destino: URL, original: URL?) throws {
        try? apartarCopiaAMedias(de: destino)
        guard !tieneDiario(destino) else { throw Error.destinoOcupado(destino.path) }
        MigracionAlmacenamiento.descartar(provisional(de: destino), origen: original ?? RaizModelos.inerte)
    }

    static func descartarCopia(de par: ParMigracion) {
        try? descartarCopiaAMedias(en: par.destino, original: par.origen)
    }

    /// `rename` no pisa nada: solo reemplaza una carpeta vacía.
    private static func poner(_ copia: URL, en destino: URL) throws {
        try exigirSitio(destino)
        guard rename(copia.path, destino.path) == 0 else {
            throw MigracionAlmacenamiento.Error.verificacionFallida(destino.lastPathComponent)
        }
    }

    /// Algo que apareció en el destino después del plan no es de esta copia: no se reemplaza ni se sigue.
    private static func exigirSitio(_ destino: URL) throws {
        guard let tipo = MigracionAlmacenamiento.tipo(de: destino) else { return }
        guard tipo == .carpeta else { throw MigracionAlmacenamiento.Error.enlaceEnRuta(destino.path) }
        guard let primero = try listar(destino).min() else { return }
        throw MigracionAlmacenamiento.tipo(de: destino.appendingPathComponent(primero)) == .enlace
            ? MigracionAlmacenamiento.Error.enlaceEnRuta(primero) : .colision(primero)
    }

    private static func discoExterno(de carpeta: URL, montados: [VolumenMontado]) -> VolumenMontado? {
        guard case .volumen(let volumen) = UbicacionCarpeta.de(carpeta.path, montados: montados) else { return nil }
        return volumen
    }

    /// Un destino con contenido solo es válido si es la copia a medias de este mismo cambio (tiene diario).
    private static func exigirDestinoLibre(_ destino: URL) throws {
        guard FileManager.default.fileExists(atPath: destino.path) else { return }
        guard try !listar(destino).isEmpty else { return }
        let otraCopia = MigracionAlmacenamiento.tipo(de: provisional(de: destino)) != nil
        guard tieneDiario(destino), !otraCopia else { throw Error.destinoOcupado(destino.path) }
    }

    /// Falla cerrado: si el listado no se puede leer no se supone vacío; se detiene el plan.
    private static func listar(_ carpeta: URL) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: carpeta.path) }
        catch { throw Error.destinoIlegible(carpeta.path, error.localizedDescription) }
    }
}
