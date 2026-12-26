//
//  ModelosEnMarcha.swift — qué modelo está cargado, dónde, con cuánto y desde cuándo
//
//  Es la única respuesta a esa pregunta en toda la app. Sale de `estado-app`, que pregunta a cada
//  servidor y mide su memoria; ninguna pantalla deduce por su cuenta si un modelo está en marcha.
//  Las demás lecturas (catálogo, instancias, Estudio) traen su propia foto del estado, tomada a otra
//  hora: aquí se les pone encima la de esta. La barra, que es otro proceso, compone la misma respuesta
//  con las mismas fuentes que `estado-app`.
//

import Foundation

public struct ModeloEnMarcha: Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let motor: String?
    /// Lo que ocupa ahora, medido. Nil si no se pudo medir.
    public let memoriaGib: Double?
    /// Con cuánto contexto está cargado de verdad.
    public let contexto: Int?
    public let desde: Date?
    public let trabajando: Bool
    /// Instancias que lo sirven, por su identificador.
    public let instancias: [String]
    public let puerto: Int?
    /// Para qué sirve, si no es un chat: `embeddings`, `decision`…
    public let tipo: String?

    public init(id: String, nombre: String, motor: String?, memoriaGib: Double?, contexto: Int?, desde: Date?,
                trabajando: Bool, instancias: [String], puerto: Int?, tipo: String? = nil) {
        self.id = id
        self.nombre = nombre
        self.motor = motor
        self.memoriaGib = memoriaGib
        self.contexto = contexto
        self.desde = desde
        self.trabajando = trabajando
        self.instancias = instancias
        self.puerto = puerto
        self.tipo = tipo
    }
}

public struct ModelosEnMarcha: Sendable, Equatable {
    public let capturado: Date?
    public let modelos: [ModeloEnMarcha]
    /// Los programas con un modelo dentro que no son modelos de Brida. Ocupan sitio igual.
    public let ajenos: [ProgramaAjeno]

    /// Por debajo de este plazo una lectura es de «ahora mismo»; pasado, la app vuelve a leer.
    public static let vigencia: TimeInterval = 60

    public init(capturado: Date?, modelos: [ModeloEnMarcha], ajenos: [ProgramaAjeno] = []) {
        self.capturado = capturado
        self.modelos = modelos
        self.ajenos = ajenos
    }

    public init(_ estado: RespuestaEstadoApp) {
        capturado = MarcaFrescura.parsear(estado.capturado)
        let porModelo = Dictionary(grouping: estado.endpointsVivos.filter { $0.origen == "compartido" }, by: \.idModelo)
        let puertos = Dictionary(estado.endpointsVivos.map { ($0.idModelo, $0.puerto) }, uniquingKeysWith: { primero, _ in primero })
        let chats = estado.modelos.filter(\.activo).map { modelo in
            ModeloEnMarcha(
                id: modelo.idBackend, nombre: modelo.nombre, motor: modelo.motorElegido ?? modelo.motor,
                memoriaGib: modelo.ramGib, contexto: modelo.contextoEfectivo,
                desde: modelo.cargadoDesde.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                trabajando: modelo.trabajando,
                instancias: (porModelo[modelo.idBackend] ?? []).compactMap(\.instancia).sorted(),
                puerto: modelo.puerto ?? puertos[modelo.idBackend])
        }
        // Los que buscan, clasifican o generan otra cosa los enciende su propio servicio, que no publica desde cuándo.
        let deChat = Set(estado.modelos.map(\.idBackend))
        let servicios = estado.serviciosB21.filter { $0.activoAlLeer == true && !deChat.contains($0.id) }.map { servicio in
            ModeloEnMarcha(id: servicio.id, nombre: servicio.nombre, motor: servicio.motor, memoriaGib: servicio.memoriaGib, contexto: nil,
                           desde: nil, trabajando: false, instancias: [], puerto: puertos[servicio.id],
                           tipo: servicio.modalidad ?? "otro")
        }
        modelos = chats + servicios
        ajenos = (estado.otrosProgramas ?? []).map { ProgramaAjeno($0, modelos: estado.modelos) }
    }

    public func modelo(_ id: String) -> ModeloEnMarcha? { modelos.first { $0.id == id } }

    /// La lectura es de hace menos de `vigencia`.
    public func esDeAhora(_ ahora: Date = Date()) -> Bool {
        guard let capturado else { return false }
        return ahora.timeIntervalSince(capturado) < Self.vigencia
    }

    // MARK: Lo mismo, puesto sobre las demás lecturas

    /// La instancia con el modelo que sirve ahora. El que tenía pasa a ser el último conocido.
    public func aplicado(a instancia: InstanciaHarness) -> InstanciaHarness {
        let servido = modelos.first { $0.instancias.contains(instancia.id) }
        guard servido?.id != instancia.modelo else { return instancia }
        var nueva = instancia
        nueva.ultimoModelo = instancia.modelo ?? instancia.ultimoModelo
        nueva.modelo = servido?.id
        nueva.trabajando = servido?.trabajando ?? false
        return nueva
    }

    /// El modelo del Estudio de texto con su carga y su contexto de ahora.
    public func aplicado(a modelo: ModeloTextoLocal) -> ModeloTextoLocal {
        let cargado = self.modelo(modelo.ident)
        return modelo.con(cargado: cargado != nil, trabajando: cargado?.trabajando ?? false,
                          contexto: cargado?.contexto ?? modelo.contexto)
    }
}

extension ModeloSnapshot {
    /// La única cifra de contexto que se enseña: con cuánto está cargado y, si está parado, con cuánto se cargará.
    public var contextoEfectivo: Int? { activo ? (contextoCargado ?? contexto) : contexto }

    /// La misma cifra escrita, con el máximo del modelo si admite más. Nil si no se conoce.
    public var contextoVisible: String? { contextoEfectivo.map { FormatoNumeros.contexto($0, de: contextoMax) } }

    /// «Cargado desde las 14:05». Nil si está parado o no se sabe.
    public var cargadoDesdeVisible: String? {
        activo ? cargadoDesde.map { FormatoNumeros.cargadoDesde(Date(timeIntervalSince1970: TimeInterval($0))) } : nil
    }
}
