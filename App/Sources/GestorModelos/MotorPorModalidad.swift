//
//  MotorPorModalidad.swift — motor y memoria del artefacto
//
//  El plan de `planificar` trae el motor que el backend eligió y, para voz y
//  embeddings, su veredicto de encaje (`clasificacion.encaje`). Esta proyección
//  solo lee lo declarado: si no hay motor, si hay motor pero no está instalado,
//  o si el catálogo no publica ninguna modalidad que sirva la del artefacto, se
//  dice tal cual y se ofrece el camino de instalación. Nunca se deduce
//  compatibilidad del nombre del modelo ni se afirma «cabe» por el tipo de
//  archivo: sin motor instalado, «cabe» no se puede afirmar.
//
//  Un modelo de voz o de embeddings no tiene la KV de chat: su memoria es el
//  peso del modelo más el andamiaje que declara el catálogo o el plan. El
//  veredicto se calcula con esos números y el techo que publica `capacidad`; la
//  app no inventa techos, KV ni huellas.
//

import GestorModelosCore
import SwiftUI

/// Lo que el backend declara del motor que sirve el artefacto: del catálogo o
/// del plan. No se infiere por el nombre del modelo.
struct MotorDeclarado: Equatable, Sendable {
    let id: String
    let version: String?
    /// `tts`, `stt`, `clonacion`, `conversion` o `nil`; solo en voz.
    let subtipo: String?
    let instalado: Bool?
    let instalable: Bool?
    let motivo: String?
    /// Memoria que `motores` publica para este modelo con este motor; `nil` si no
    /// consta.
    let memoriaPrevistaGib: Double?

    var presentado: String { PresentacionEvento.motorPresentado(id) ?? id }

    var subtipoPresentado: String? {
        switch subtipo?.lowercased() {
        case "tts": TextosZona02b.texto("zona02b.motorpormodalidadswift.001")
        case "stt": TextosZona02b.texto("zona02b.motorpormodalidadswift.002")
        case "clonacion": TextosZona02b.texto("zona02b.motorpormodalidadswift.003")
        case "conversion": TextosZona02b.texto("zona02b.motorpormodalidadswift.004")
        default: nil
        }
    }

    /// Versión compacta para la línea del motor: «MLX-Audio · TTS».
    var subtipoCorto: String? {
        switch subtipo?.lowercased() {
        case "tts": "TTS"
        case "stt": "STT"
        case "clonacion": TextosZona02b.texto("zona02b.motorpormodalidadswift.003")
        case "conversion": TextosZona02b.texto("zona02b.motorpormodalidadswift.004")
        default: nil
        }
    }
}

/// Estado del motor que el plan necesita, ya resuelto para presentarse.
enum EstadoMotorPlan: Equatable, Sendable {
    /// El backend eligió un motor y está instalado.
    case instalado(MotorDeclarado)
    /// El backend eligió un motor (o el catálogo declara uno para la modalidad)
    /// y no está instalado: hay que proponer la instalación antes de descargar.
    case porInstalar(MotorDeclarado)
    /// El motor no está instalado y el gestor no puede instalarlo: se explica
    /// por qué y se ofrece su sección para activarlo o revisarlo.
    case noInstalable(MotorDeclarado)
    /// El plan no nombra motor y ningún motor del catálogo sirve esa modalidad.
    case sinMotorParaModalidad(modalidad: String?)
    /// El plan no trae motor y no hay catálogo con el que cotejarlo.
    case sinDato

    var texto: String {
        switch self {
        case let .instalado(motor):
            return Self.linea(motor, estado: TextosZona02b.texto("zona02b.motorpormodalidadswift.005"))
        case let .porInstalar(motor):
            return Self.linea(motor, estado: TextosZona02b.texto("zona02b.motorpormodalidadswift.006"))
        case let .noInstalable(motor):
            return Self.linea(motor, estado: TextosZona02b.texto("zona02b.motorpormodalidadswift.007"))
        case let .sinMotorParaModalidad(modalidad):
            return modalidad.map { TextosZona02b.texto("zona02b.motorpormodalidadswift.008", [String(describing: (PresentacionModalidad.titulo($0).lowercased()))]) }
                ?? TextosZona02b.texto("zona02b.motorpormodalidadswift.009")
        case .sinDato:
            return TextosZona02b.texto("zona02b.motorpormodalidadswift.010")
        }
    }

    private static func linea(_ motor: MotorDeclarado, estado: String) -> String {
        [motor.presentado, motor.version, motor.subtipoPresentado, estado]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// Línea principal del bloque: motor y subtipo, sin la versión ni el estado.
    /// El estado va en una insignia y la versión, en la etiqueta accesible.
    var presentacionCorta: String? {
        switch self {
        case let .instalado(motor), let .porInstalar(motor), let .noInstalable(motor):
            return [motor.presentado, motor.subtipoCorto]
                .compactMap { $0 }
                .joined(separator: " · ")
        case .sinMotorParaModalidad, .sinDato:
            return nil
        }
    }

    /// Estado con palabra e icono, nunca solo color.
    var insignia: (texto: String, tono: InsigniaBrida.Tono)? {
        switch self {
        case .instalado: return (TextosZona02b.texto("zona02b.motorpormodalidadswift.011"), .activo)
        case .porInstalar: return (TextosZona02b.texto("zona02b.motorpormodalidadswift.012"), .aviso)
        case .noInstalable: return (TextosZona02b.texto("zona02b.motorpormodalidadswift.013"), .error)
        case .sinMotorParaModalidad, .sinDato: return nil
        }
    }

    /// Cabeza de sección: lo que hay que hacer, no una etiqueta de campo.
    var rotulo: String {
        switch self {
        case .instalado: TextosZona02b.texto("zona02b.motorpormodalidadswift.014")
        case .porInstalar: TextosZona02b.texto("zona02b.motorpormodalidadswift.015")
        case .noInstalable: TextosZona02b.texto("zona02b.motorpormodalidadswift.016")
        case .sinMotorParaModalidad: TextosZona02b.texto("zona02b.motorpormodalidadswift.017")
        case .sinDato: TextosZona02b.texto("zona02b.motorpormodalidadswift.018")
        }
    }

    /// Causa que el backend declara: motor no instalable, rechazo del modelo o
    /// instalación pendiente. Nunca una frase inventada.
    var motivo: String? {
        switch self {
        case let .instalado(motor), let .porInstalar(motor), let .noInstalable(motor):
            return textoLimpio(motor.motivo)
        case .sinMotorParaModalidad, .sinDato:
            return nil
        }
    }

    var requiereInstalacion: Bool {
        switch self {
        case .porInstalar, .sinMotorParaModalidad: return true
        case .instalado, .noInstalable, .sinDato: return false
        }
    }

    /// Identificador con el que se pide la propuesta de `motor instalar`; `nil`
    /// sin motor concreto o cuando el gestor no puede instalarlo.
    var motorParaInstalar: String? {
        guard case let .porInstalar(motor) = self, motor.instalable != false else { return nil }
        return motor.id.isEmpty ? nil : motor.id
    }

    var motorDeclarado: MotorDeclarado? {
        switch self {
        case let .instalado(motor), let .porInstalar(motor), let .noInstalable(motor): return motor
        case .sinMotorParaModalidad, .sinDato: return nil
        }
    }
}

/// Veredicto de memoria ya resuelto para la superficie. `cabe == nil` es
/// desconocido, nunca «no cabe».
struct VeredictoMemoria: Equatable, Sendable {
    enum Origen: Equatable, Sendable {
        /// Lo publica el plan (KV de chat o encaje).
        case backend
        /// Pesos o memoria del catálogo frente al techo de `capacidad`: sin KV
        /// de chat.
        case modalidad
        /// Falta un dato del backend para calcularlo.
        case pendiente
    }

    let cabe: Bool?
    let necesitaGib: Double?
    let techoGib: Double?
    let disponibleGib: Double?
    let origen: Origen
    let rotulo: String
    let causa: String?
    /// Cómo lo dice la lista cuando el gestor lo ha juzgado y no asegura que quepa.
    var dichoEnLista: String?

    var texto: String {
        guard let cabe else {
            return dichoEnLista ?? TextosZona02b.texto("zona02b.motorpormodalidadswift.019")
        }
        return PresentacionCatalogo.cabe(cabe)
    }
}

enum MotorPorModalidad {
    /// Modalidades que no usan la KV de chat: su memoria es pesos + andamiaje.
    static func esModalidadSinKV(_ clave: String?) -> Bool {
        guard let clave = clave?.lowercased() else { return false }
        return clave == "audio_voz" || clave == "musica" || clave == "embeddings"
    }

    /// Se planifica todo lo que Brida puede bajar entero, también lo que cabe justo: lo mismo que ofrece su fila. En una
    /// respuesta sin encaje, la puerta es el veredicto publicado, salvo en voz y embeddings, que no lo traían.
    static func permitePlanificar(_ item: ItemCatalogo) -> Bool {
        item.encaje?.admiteDescarga ?? (item.cabeAhora != nil || esModalidadSinKV(item.modalidad))
    }

    /// Resuelve el estado del motor con lo que declaran el plan y el catálogo.
    /// - `motor`: el que el plan nombra.
    /// - `modalidadClave`: la modalidad del artefacto, sin inventarla.
    /// - `catalogo`: motores con sus modalidades declaradas; vacío si no se leyó.
    /// - `encaje`: veredicto; manda sobre `motor.instalado`, que en los planes de
    ///   voz y embeddings llega nulo.
    static func estado(
        motor: MotorPlan,
        modalidadClave: String?,
        catalogo: [MotorCatalogo],
        encaje: EncajePlan? = nil
    ) -> EstadoMotorPlan {
        estado(
            declarado: declarado(motor: motor, modalidadClave: modalidadClave,
                                 catalogo: catalogo, encaje: encaje),
            modalidadClave: modalidadClave,
            catalogo: catalogo
        )
    }

    /// Como `estado(motor:)`, pero resuelve el motor del propio elemento del
    /// catálogo: el modelo que `motores` lista bajo un motor o la librería que
    /// declara `explorar`. Sin coincidencia y sin motor único para la
    /// modalidad, no inventa.
    static func estado(
        item: ItemCatalogo,
        catalogo: [MotorCatalogo],
        encaje: EncajePlan? = nil,
        motor: MotorPlan? = nil
    ) -> EstadoMotorPlan {
        estado(
            declarado: declarado(item: item, catalogo: catalogo, encaje: encaje, motor: motor),
            modalidadClave: item.modalidad,
            catalogo: catalogo
        )
    }

    /// Veredicto de memoria. El del gestor (`juicio`) manda siempre: es el que enseñan la lista y la ficha. Lo demás solo
    /// cuenta en una respuesta que no lo trae. Para voz y embeddings usa los pesos o la memoria que publica el backend y
    /// el techo de `capacidad`, nunca la KV de chat.
    static func memoria(
        modalidadClave: String?,
        juicio: EncajeCatalogo?,
        encaje: EncajePlan? = nil,
        compatibilidad: CompatibilidadPlan? = nil,
        memoria: MemoriaCapacidad? = nil,
        previstaGib: Double? = nil,
        publicado: Bool? = nil,
        publicadoMotivo: String? = nil
    ) -> VeredictoMemoria {
        let sinKV = esModalidadSinKV(modalidadClave)
        let rotulo = sinKV ? TextosZona02b.texto("zona02b.motorpormodalidadswift.020") : TextosZona02b.texto("zona02b.motorpormodalidadswift.021")

        if let juicio {
            return VeredictoMemoria(
                cabe: juicio.cabe, necesitaGib: juicio.memoriaGib, techoGib: juicio.topeGib, disponibleGib: nil,
                origen: .backend, rotulo: rotulo,
                causa: juicio.cabe == true ? nil : PresentacionEncaje.explicacion(juicio),
                dichoEnLista: PresentacionEncaje.veredicto(juicio))
        }
        // 1. El encaje lo publica tal cual el backend.
        if let cabe = encaje?.cabeAhora {
            return VeredictoMemoria(
                cabe: cabe, necesitaGib: encaje?.necesitaGib, techoGib: nil, disponibleGib: nil,
                origen: .backend, rotulo: rotulo,
                causa: cabe ? nil : textoLimpio(encaje?.motivo))
        }
        // 2. El veredicto que publica `explorar` al abrir la ficha. Solo vale
        //    para modelos con KV de chat (texto e imagen); en voz, música y
        //    embeddings `cabe_ahora` mide la KV de chat, no su memoria.
        if !sinKV, let cabe = publicado {
            return VeredictoMemoria(
                cabe: cabe, necesitaGib: nil, techoGib: nil, disponibleGib: nil,
                origen: .backend, rotulo: rotulo,
                causa: cabe ? nil : textoLimpio(publicadoMotivo))
        }
        // 3. El veredicto de KV del plan (embeddings y chat).
        if let cabe = compatibilidad?.cabeAhora {
            let motivo = textoLimpio(compatibilidad?.motivo)
            return VeredictoMemoria(
                cabe: cabe, necesitaGib: compatibilidad?.memoriaGib, techoGib: nil, disponibleGib: nil,
                origen: .backend, rotulo: rotulo, causa: cabe ? nil : motivo)
        }
        guard sinKV else {
            return VeredictoMemoria(
                cabe: nil, necesitaGib: compatibilidad?.memoriaGib, techoGib: nil, disponibleGib: nil,
                origen: .pendiente, rotulo: rotulo,
                causa: TextosZona02b.texto("zona02b.motorpormodalidadswift.022"))
        }
        // 4. Voz y embeddings sin KV de chat: pesos + andamiaje frente al techo.
        let necesita = encaje?.necesitaGib ?? compatibilidad?.memoriaGib ?? previstaGib
        guard let necesita, let memoria else {
            let causa = necesita != nil
                ? TextosZona02b.texto("zona02b.motorpormodalidadswift.023")
                : TextosZona02b.texto("zona02b.motorpormodalidadswift.024")
            return VeredictoMemoria(
                cabe: nil, necesitaGib: necesita, techoGib: memoria?.paraModelosGib,
                disponibleGib: nil, origen: .pendiente, rotulo: rotulo, causa: causa)
        }
        return veredictoModalidad(necesita: necesita, memoria: memoria, rotulo: rotulo)
    }

    /// Fila de capacidad compartida por la ficha y el plan. Sin motor instalado
    /// no se afirma «cabe»: se explica que falta el motor y que el veredicto no
    /// aplica todavía.
    static func permiteAfirmarCabe(_ estado: EstadoMotorPlan, cabeAhora: Bool?) -> Bool {
        guard cabeAhora != nil else { return false }
        if case .instalado = estado { return true }
        return false
    }

    /// Texto de la fila de capacidad. Una negativa se dice siempre; una
    /// afirmación solo con el motor instalado (el estado `.instalado`).
    static func textoCabe(_ estado: EstadoMotorPlan, cabeAhora: Bool?) -> String {
        // Sin motor para la modalidad no hay nada que instalar: no se promete
        // una instalación que no existe.
        if cabeAhora != false, case .sinMotorParaModalidad = estado {
            return TextosZona02b.texto("zona02b.motorpormodalidadswift.025")
        }
        if estado.requiereInstalacion, cabeAhora != false {
            return TextosZona02b.texto("zona02b.motorpormodalidadswift.026")
        }
        if cabeAhora == true, !permiteAfirmarCabe(estado, cabeAhora: cabeAhora) {
            if case .noInstalable = estado { return TextosZona02b.texto("zona02b.motorpormodalidadswift.027") }
            return TextosZona02b.texto("zona02b.motorpormodalidadswift.019")
        }
        return PresentacionCatalogo.cabe(cabeAhora)
    }

    /// Texto de la fila de memoria del bloque: el veredicto numérico se muestra
    /// tal cual, pero «cabe» no se afirma sin el motor instalado.
    static func textoMemoria(_ estado: EstadoMotorPlan, _ memoria: VeredictoMemoria) -> String {
        guard let cabe = memoria.cabe else { return memoria.texto }
        return textoCabe(estado, cabeAhora: cabe)
    }

    /// Motivo visible al ofrecer la instalación: nunca jerga interna.
    static func ayudaInstalacion(_ estado: EstadoMotorPlan) -> String? {
        switch estado {
        case let .porInstalar(motor):
            return motor.motivo ?? TextosZona02b.texto("zona02b.motorpormodalidadswift.028", [String(describing: (motor.presentado))])
        case let .noInstalable(motor):
            return motor.motivo ?? TextosZona02b.texto("zona02b.motorpormodalidadswift.029", [String(describing: (motor.presentado))])
        case let .instalado(motor):
            // Un servicio instalado que el gestor no instala: se explica, sin acción.
            return motor.instalable == false ? motor.motivo : nil
        case .sinMotorParaModalidad:
            return TextosZona02b.texto("zona02b.motorpormodalidadswift.030")
        case .sinDato:
            return nil
        }
    }

    // MARK: - Declaración y veredicto

    private static func estado(
        declarado: MotorDeclarado?,
        modalidadClave: String?,
        catalogo: [MotorCatalogo]
    ) -> EstadoMotorPlan {
        if let declarado, !declarado.id.isEmpty {
            switch declarado.instalado {
            case true:
                return .instalado(declarado)
            case false where declarado.instalable == false:
                return .noInstalable(declarado)
            case false:
                return .porInstalar(declarado)
            case nil where declarado.instalable == false:
                return .noInstalable(declarado)
            case nil:
                return .porInstalar(declarado)
            }
        }
        // Sin motor en el plan: se busca uno que declare la modalidad.
        guard let modalidad = ModalidadBrida.desdeClave(modalidadClave) else { return .sinDato }
        let sirven = catalogo.filter {
            $0.modalidadesDeclaradas.contains { ModalidadBrida.desdeClave($0) == modalidad }
        }
        if let instalado = sirven.first(where: { instalado($0) }) {
            return .instalado(Self.declarado(de: instalado))
        }
        if let candidato = sirven.first {
            return .porInstalar(Self.declarado(de: candidato))
        }
        // Con catálogo leído y sin ninguno que sirva: no hay motor para la modalidad.
        guard !catalogo.isEmpty else { return .sinDato }
        return .sinMotorParaModalidad(modalidad: modalidadClave)
    }

    private static func declarado(
        motor: MotorPlan,
        modalidadClave: String?,
        catalogo: [MotorCatalogo],
        encaje: EncajePlan?
    ) -> MotorDeclarado? {
        let id = textoLimpio(encaje?.motor)
            ?? textoLimpio(motor.id)
        guard let id else { return nil }
        let entrada = catalogo.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
        return declarado(
            id: id,
            version: motor.version ?? entrada?.versionInstalada,
            subtipo: encaje?.subtipo,
            instalado: encaje?.instalado ?? motor.instalado ?? entrada.map(instalado),
            instalable: encaje?.instalable ?? motor.instalable ?? entrada?.instalable,
            motivo: encaje?.motivo ?? motor.motivo ?? motivoNoInstalable(entrada),
            memoriaPrevistaGib: nil
        )
    }

    private static func declarado(
        item: ItemCatalogo,
        catalogo: [MotorCatalogo],
        encaje: EncajePlan?,
        motor: MotorPlan?
    ) -> MotorDeclarado? {
        if let id = textoLimpio(encaje?.motor) {
            let entrada = catalogo.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
            return declarado(
                id: id,
                version: motor?.version ?? entrada?.versionInstalada,
                subtipo: encaje?.subtipo,
                instalado: encaje?.instalado ?? motor?.instalado ?? entrada.map(instalado),
                instalable: encaje?.instalable ?? motor?.instalable ?? entrada?.instalable,
                motivo: encaje?.motivo ?? motor?.motivo ?? motivoNoInstalable(entrada),
                memoriaPrevistaGib: nil
            )
        }
        // El modelo que `motores` lista bajo un motor: la coincidencia más
        // precisa.
        if let entrada = catalogo.first(where: { modelo(item, en: $0) != nil }) {
            let modelo = modelo(item, en: entrada)
            return declarado(
                id: entrada.id,
                version: entrada.versionInstalada,
                subtipo: item.subtipoHF,
                instalado: instalado(entrada),
                instalable: entrada.instalable,
                motivo: motivoNoInstalable(entrada),
                memoriaPrevistaGib: modelo?.memoriaGib
            )
        }
        // La librería que declara `explorar`, resuelta por id o alias del
        // catálogo.
        if let libreria = textoLimpio(item.libreriaHF) {
            let id = MotorCatalogo.resolverAlias(libreria, en: catalogo)
            if let entrada = catalogo.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
               entrada.modalidadesDeclaradas.contains(where: {
                   ModalidadBrida.desdeClave($0) == ModalidadBrida.desdeClave(item.modalidad)
               }) {
                return declarado(
                    id: entrada.id,
                    version: entrada.versionInstalada,
                    subtipo: item.subtipoHF,
                    instalado: instalado(entrada),
                    instalable: entrada.instalable,
                    motivo: motivoNoInstalable(entrada),
                    memoriaPrevistaGib: nil
                )
            }
        }
        // Un único motor para la modalidad: no hay ambigüedad que resolver.
        if let modalidad = ModalidadBrida.desdeClave(item.modalidad) {
            let sirven = catalogo.filter {
                $0.modalidadesDeclaradas.contains { ModalidadBrida.desdeClave($0) == modalidad }
            }
            if sirven.count == 1, let entrada = sirven.first {
                return declarado(
                    id: entrada.id,
                    version: entrada.versionInstalada,
                    subtipo: item.subtipoHF,
                    instalado: instalado(entrada),
                    instalable: entrada.instalable,
                    motivo: motivoNoInstalable(entrada),
                    memoriaPrevistaGib: nil
                )
            }
        }
        // El plan, si ya se preparó, manda sobre el catálogo.
        if let motor, let id = textoLimpio(motor.id) {
            let entrada = catalogo.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
            return declarado(
                id: id,
                version: motor.version ?? entrada?.versionInstalada,
                subtipo: nil,
                instalado: motor.instalado ?? entrada.map(instalado),
                instalable: motor.instalable ?? entrada?.instalable,
                motivo: motor.motivo ?? motivoNoInstalable(entrada),
                memoriaPrevistaGib: nil
            )
        }
        return nil
    }

    private static func declarado(de entrada: MotorCatalogo) -> MotorDeclarado {
        declarado(
            id: entrada.id,
            version: entrada.versionInstalada,
            subtipo: nil,
            instalado: instalado(entrada),
            instalable: entrada.instalable,
            motivo: motivoNoInstalable(entrada),
            memoriaPrevistaGib: nil
        )
    }

    private static func declarado(
        id: String, version: String?, subtipo: String?, instalado: Bool?,
        instalable: Bool?, motivo: String?, memoriaPrevistaGib: Double?
    ) -> MotorDeclarado {
        MotorDeclarado(
            id: id, version: textoLimpio(version), subtipo: textoLimpio(subtipo),
            instalado: instalado, instalable: instalable,
            motivo: textoLimpio(motivo),
            memoriaPrevistaGib: memoriaPrevistaGib
        )
    }

    private static func veredictoModalidad(
        necesita: Double, memoria: MemoriaCapacidad, rotulo: String
    ) -> VeredictoMemoria {
        guard let paraModelos = memoria.paraModelosGib else {
            return VeredictoMemoria(
                cabe: nil, necesitaGib: necesita, techoGib: nil, disponibleGib: nil,
                origen: .pendiente, rotulo: rotulo,
                causa: TextosZona02b.texto("zona02b.motorpormodalidadswift.031"))
        }
        guard let disponible = memoria.quedanParaModelosGib else {
            return VeredictoMemoria(
                cabe: nil, necesitaGib: necesita, techoGib: paraModelos, disponibleGib: nil,
                origen: .pendiente, rotulo: rotulo,
                causa: TextosZona02b.texto("zona02b.motorpormodalidadswift.032"))
        }
        let cabe = necesita <= disponible
        let causa: String?
        if cabe {
            causa = nil
        } else if disponible <= 0 {
            causa = TextosZona02b.texto("zona02b.motorpormodalidadswift.033", [FormatoNumeros.gib(paraModelos)])
        } else {
            causa = TextosZona02b.texto("zona02b.motorpormodalidadswift.034", [FormatoNumeros.gib(necesita), FormatoNumeros.gib(disponible)])
        }
        return VeredictoMemoria(
            cabe: cabe, necesitaGib: necesita, techoGib: paraModelos, disponibleGib: disponible,
            origen: .modalidad, rotulo: rotulo, causa: causa)
    }

    // MARK: - Catálogo

    static func instalado(_ motor: MotorCatalogo) -> Bool {
        motor.versionInstalada != nil || EstadoServicio.instalado(motor.estado)
    }

    private static func motivoNoInstalable(_ motor: MotorCatalogo?) -> String? {
        guard let motor, motor.instalable == false else { return nil }
        return motor.motivoNoInstalable
    }

    /// Modelo de `motores` que corresponde al repo de la ficha: por nombre, por
    /// id con el prefijo `hf:` y la revisión, o por el campo `repo`.
    private static func modelo(_ item: ItemCatalogo, en motor: MotorCatalogo) -> ModeloMotor? {
        let repo = item.id.lowercased()
        return (motor.modelosInstaladosB23 + motor.modelosConocidosB23).first { modelo in
            if modelo.nombre?.lowercased() == repo { return true }
            if modelo.repo?.lowercased() == repo { return true }
            var id = modelo.idModelo.lowercased()
            if id.hasPrefix("hf:") { id = String(id.dropFirst(3)) }
            let sinRevision = id.split(separator: "@").first.map(String.init) ?? id
            return sinRevision == repo
        }
    }
}

/// Bloque de motor por modalidad del plan de `planificar`. Muestra el motor, el
/// veredicto de memoria y, cuando falta, la instalación o la sección Motores
/// con su causa.
struct BloqueMotorPlan: View {
    let estado: EstadoMotorPlan
    let memoria: VeredictoMemoria
    /// Rótulo con el que se presenta un motor ya instalado (por defecto el del estado).
    var rotuloElegido: String? = nil
    /// Prepara la propuesta de `motor instalar` del motor; `nil` deja la sección
    /// Motores como salida.
    var prepararInstalacion: ((String) -> Void)? = nil
    /// Abre Motores cuando el gestor no puede instalar el motor.
    var verMotores: (() -> Void)? = nil
    /// En un plan sin motor, el motivo ya viaja como causa del error.
    var muestraMotivo = true
    /// En un plan sin motor, la memoria no aplica: no hay modelo que descargar.
    var muestraMemoria = true
    var anchoClave: CGFloat = 156

    private var rotulo: String {
        if case .instalado = estado, let rotuloElegido { return rotuloElegido }
        return estado.rotulo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(rotulo)
                Text(estado.presentacionCorta ?? estado.texto)
                    .font(Estilo.mono(13))
                    .foregroundStyle(estado.requiereInstalacion ? Estilo.estadoTrabajando : Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                if let insignia = estado.insignia {
                    InsigniaBrida(insignia.texto, tono: insignia.tono).fixedSize()
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(rotulo): \(estado.texto)")

            if muestraMemoria {
                FilaClaveValor(
                    memoria.rotulo, MotorPorModalidad.textoMemoria(estado, memoria), anchoClave: anchoClave,
                    ausente: memoria.causa.map { DatoAusente(causa: $0) }
                )
            }

            if let ayuda = ayudaVisible {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    if let accion { Button(accion.titulo, action: accion.ejecutar) }
                    Text(ayuda)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let accion {
                Button(accion.titulo, action: accion.ejecutar)
            }
        }
    }

    /// Acción útil: instalar el motor si el gestor puede, o abrir Motores si no.
    private var accion: (titulo: String, ejecutar: () -> Void)? {
        switch estado {
        case let .porInstalar(motor):
            if let prepararInstalacion, motor.instalable != false {
                return (titulo: TextosZona02b.texto("zona02b.motorpormodalidadswift.035"), ejecutar: { prepararInstalacion(motor.id) })
            }
            if let verMotores { return (titulo: TextosZona02b.texto("zona02b.motorpormodalidadswift.036"), ejecutar: verMotores) }
            return nil
        case .noInstalable, .sinMotorParaModalidad:
            guard let verMotores else { return nil }
            return (titulo: TextosZona02b.texto("zona02b.motorpormodalidadswift.036"), ejecutar: verMotores)
        case let .instalado(motor):
            // Un servicio instalado que el gestor no instala se explica en Motores.
            guard muestraMotivo, motor.instalable == false, motor.motivo != nil,
                  let verMotores else { return nil }
            return (titulo: TextosZona02b.texto("zona02b.motorpormodalidadswift.036"), ejecutar: verMotores)
        case .sinDato:
            return nil
        }
    }

    /// La ayuda y el motivo no se repiten: la fila de memoria ya lleva su causa.
    private var ayudaVisible: String? {
        guard muestraMotivo else { return nil }
        let ayuda = estado.motivo ?? MotorPorModalidad.ayudaInstalacion(estado)
        guard let ayuda, ayuda != memoria.causa else { return nil }
        return ayuda
    }
}

private func textoLimpio(_ texto: String?) -> String? {
    guard let limpio = texto?.trimmingCharacters(in: .whitespacesAndNewlines), !limpio.isEmpty else {
        return nil
    }
    return limpio
}
