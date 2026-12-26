//
//  RestauracionBrida.swift — instantánea persistible de la sesión
//
//  Estado Codable y acotado de lo que la persona vuelve a ver al relanzar:
//  sección, filtros de HF/Civitai/Inventario y marco de la ventana. Sin
//  UserDefaults ni SwiftUI: aquí solo se codifica, se valida y se decodifica.
//

import Foundation

/// Filtros de los exploradores reducidos a tipos planos y verificables.
public struct FiltrosGuardados: Codable, Sendable, Equatable {
    public var tarea: String?
    public var formato: String?
    public var cuantizacion: String?
    public var tamano: String?
    public var licencia: String?
    public var cabeAhora: Bool?
    public var tipoCivitai: String?
    public var checkpoint: String?
    public var baseModel: String?
    public var permisosComerciales: [String]
    public var contenidoAdultos: Bool
    public var libreria: String?
    public var apps: [String]
    public var ordenHF: String?
    public var contenidoAdultosHF: Bool
    public var ordenCivitai: String?
    public var periodoCivitai: String?
    public var idiomasHF: [String]

    /// La persona eligió el periodo. Las sesiones anteriores traen «Todo el tiempo» sin que nadie lo pidiera, y con él
    /// Civitai seguiría abriendo con lo antiguo. Nil no se escribe: las copias ya guardadas conservan su huella.
    public var periodoCivitaiElegido: Bool?

    public init(
        tarea: String? = nil, formato: String? = nil, cuantizacion: String? = nil,
        tamano: String? = nil, licencia: String? = nil, cabeAhora: Bool? = nil,
        tipoCivitai: String? = nil, checkpoint: String? = nil, baseModel: String? = nil,
        permisosComerciales: [String] = [], contenidoAdultos: Bool = false,
        libreria: String? = nil, apps: [String] = [], ordenHF: String? = nil,
        contenidoAdultosHF: Bool = true,
        ordenCivitai: String? = OrdenCivitai.mostDownloaded.rawValue,
        periodoCivitai: String? = nil,
        idiomasHF: [String] = []
    ) {
        self.tarea = tarea
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.tamano = tamano
        self.licencia = licencia
        self.cabeAhora = cabeAhora
        self.tipoCivitai = tipoCivitai
        self.checkpoint = checkpoint
        self.baseModel = baseModel
        self.permisosComerciales = permisosComerciales
        self.contenidoAdultos = contenidoAdultos
        self.libreria = libreria
        self.apps = apps
        self.ordenHF = ordenHF
        self.contenidoAdultosHF = contenidoAdultosHF
        self.ordenCivitai = ordenCivitai
        self.periodoCivitai = periodoCivitai
        self.idiomasHF = idiomasHF
    }

    public init(filtros: FiltrosExplorador) {
        self.init(
            tarea: filtros.tarea,
            formato: filtros.formato,
            cuantizacion: filtros.cuantizacion,
            tamano: filtros.tamano?.rawValue,
            licencia: filtros.licencia,
            cabeAhora: filtros.cabeAhora,
            tipoCivitai: filtros.tipoCivitai,
            checkpoint: filtros.checkpoint?.rawValue,
            baseModel: filtros.baseModel,
            permisosComerciales: filtros.permisosComerciales,
            contenidoAdultos: filtros.contenidoAdultos,
            libreria: filtros.libreria,
            apps: filtros.apps,
            ordenHF: filtros.ordenHF?.rawValue,
            contenidoAdultosHF: filtros.contenidoAdultosHF,
            ordenCivitai: filtros.ordenCivitai?.rawValue,
            periodoCivitai: filtros.periodoCivitai?.rawValue,
            idiomasHF: filtros.idiomasHF
        )
        periodoCivitaiElegido = filtros.periodoCivitai == nil ? nil : true
    }

    public var aplicados: FiltrosExplorador {
        var resultado = FiltrosExplorador()
        resultado.tarea = tarea
        resultado.formato = formato
        resultado.cuantizacion = cuantizacion
        resultado.tamano = tamano.flatMap(TamanoFiltro.init(rawValue:))
        resultado.licencia = licencia
        resultado.cabeAhora = cabeAhora
        resultado.tipoCivitai = tipoCivitai
        resultado.checkpoint = checkpoint.flatMap(TipoCheckpoint.init(rawValue:))
        resultado.baseModel = baseModel
        resultado.permisosComerciales = permisosComerciales
        resultado.contenidoAdultos = contenidoAdultos
        resultado.libreria = libreria
        resultado.apps = apps
        resultado.ordenHF = ordenHF.flatMap(OrdenHF.init(rawValue:))
        resultado.contenidoAdultosHF = contenidoAdultosHF
        resultado.ordenCivitai = ordenCivitai.flatMap(OrdenCivitai.init(rawValue:))
        let periodo = periodoCivitai.flatMap(PeriodoCivitai.init(rawValue:))
        resultado.periodoCivitai = periodo == .allTime && periodoCivitaiElegido != true ? nil : periodo
        resultado.idiomasHF = SolicitudesCatalogo.idiomasValidos(idiomasHF) ?? []
        return resultado
    }

    public func saneados() -> FiltrosGuardados {
        var copia = self
        copia.tarea = Self.texto(tarea)
        copia.formato = Self.texto(formato)
        copia.cuantizacion = Self.texto(cuantizacion)
        copia.licencia = Self.texto(licencia)
        copia.tipoCivitai = Self.texto(tipoCivitai)
        copia.baseModel = Self.texto(baseModel)
        copia.libreria = Self.texto(libreria)
        copia.tamano = Self.texto(tamano).flatMap { TamanoFiltro(rawValue: $0) == nil ? nil : $0 }
        copia.checkpoint = Self.texto(checkpoint).flatMap { TipoCheckpoint(rawValue: $0) == nil ? nil : $0 }
        copia.ordenHF = Self.texto(ordenHF).flatMap { OrdenHF(rawValue: $0) == nil ? nil : $0 }
        copia.ordenCivitai = Self.texto(ordenCivitai).flatMap { OrdenCivitai(rawValue: $0) == nil ? nil : $0 }
        copia.periodoCivitai = Self.texto(periodoCivitai).flatMap { PeriodoCivitai(rawValue: $0) == nil ? nil : $0 }
        copia.permisosComerciales = Self.lista(permisosComerciales)
        copia.apps = Self.lista(apps)
        copia.idiomasHF = SolicitudesCatalogo.idiomasValidos(idiomasHF) ?? []
        return copia
    }

    fileprivate static func texto(_ valor: String?, maximo: Int = 160) -> String? {
        guard let valor else { return nil }
        let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty, !limpio.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        return String(limpio.prefix(maximo))
    }

    fileprivate static func lista(_ valores: [String]) -> [String] {
        valores.prefix(24).compactMap { Self.texto($0, maximo: 64) }
    }
}

/// Instantánea completa de la restauración.
public struct EstadoRestauracion: Codable, Sendable, Equatable {
    public static let clave = "brida.restauracion.v1"

    public var seccion: String
    public var consultaInventario: String
    public var ordenInventario: String
    public var ascendenteInventario: Bool
    public var filtrosHF: FiltrosGuardados
    public var filtrosCivitai: FiltrosGuardados
    /// Fichas abiertas en ventanas separadas, restauradas con la sesión.
    public var fichas: [IdFichaModelo]
    /// Chat, Galería, Comparador y Estudio en ventanas propias. Ausente en
    /// instantáneas anteriores: `nil` y lista vacía se tratan igual.
    public var trabajo: [IdVentanaTrabajo]?
    /// Conversación que muestra cada ventana de Chat, por instancia. Se recupera al restaurar la sesión.
    public var conversacionesChat: [String: UUID]?
    /// Estado de la Galería en la ventana de trabajo: filtros, selección, elegido,
    /// desplazamiento y la pareja del comparador A/B.
    public var galeria: EstadoGaleriaGuardado?

    public init(
        seccion: String = Seccion.inicio.id,
        consultaInventario: String = "",
        ordenInventario: String = "Nombre",
        ascendenteInventario: Bool = true,
        filtrosHF: FiltrosGuardados = FiltrosGuardados(),
        filtrosCivitai: FiltrosGuardados = FiltrosGuardados(),
        fichas: [IdFichaModelo] = [],
        trabajo: [IdVentanaTrabajo]? = nil,
        conversacionesChat: [String: UUID]? = nil,
        galeria: EstadoGaleriaGuardado? = nil
    ) {
        self.seccion = seccion
        self.consultaInventario = consultaInventario
        self.ordenInventario = ordenInventario
        self.ascendenteInventario = ascendenteInventario
        self.filtrosHF = filtrosHF
        self.filtrosCivitai = filtrosCivitai
        var vistas: Set<String> = []
        self.fichas = fichas.compactMap { ficha in
            guard ficha.valido, !vistas.contains(ficha.claveVentana) else { return nil }
            vistas.insert(ficha.claveVentana)
            return ficha
        }.prefix(8).map { $0 }
        self.trabajo = trabajo.map(IdVentanaTrabajo.saneadas)
        self.conversacionesChat = Self.conversacionesSaneadas(conversacionesChat, trabajo: self.trabajo)
        self.galeria = galeria?.saneados()
    }

    /// Solo se conservan las conversaciones de ventanas de Chat abiertas en la sesión.
    fileprivate static func conversacionesSaneadas(_ mapa: [String: UUID]?, trabajo: [IdVentanaTrabajo]?) -> [String: UUID]? {
        let chats = Set((trabajo ?? []).filter { $0.superficie == .chat }.map(\.instancia))
        let vigentes = (mapa ?? [:]).filter { chats.contains($0.key) }
        return vigentes.isEmpty ? nil : vigentes
    }

    public static let porOmision = EstadoRestauracion()

    public func codificada() -> Data? { try? JSONEncoder().encode(self) }

    public static func decodificar(_ datos: Data?) -> EstadoRestauracion {
        guard let datos, let crudo = try? JSONDecoder().decode(EstadoRestauracion.self, from: datos) else {
            return porOmision
        }
        var estado = porOmision
        if Seccion.todasPorId[crudo.seccion] != nil { estado.seccion = crudo.seccion }
        estado.consultaInventario = FiltrosGuardados.texto(crudo.consultaInventario, maximo: 160) ?? ""
        estado.ordenInventario = FiltrosGuardados.texto(crudo.ordenInventario, maximo: 32) ?? "Nombre"
        estado.ascendenteInventario = crudo.ascendenteInventario
        estado.filtrosHF = crudo.filtrosHF.saneados()
        estado.filtrosCivitai = crudo.filtrosCivitai.saneados()
        var vistas: Set<String> = []
        estado.fichas = crudo.fichas.compactMap { ficha in
            guard ficha.valido, !vistas.contains(ficha.claveVentana) else { return nil }
            vistas.insert(ficha.claveVentana)
            return ficha
        }.prefix(8).map { $0 }
        estado.trabajo = crudo.trabajo.map(IdVentanaTrabajo.saneadas)
        estado.conversacionesChat = EstadoRestauracion.conversacionesSaneadas(crudo.conversacionesChat, trabajo: estado.trabajo)
        estado.galeria = crudo.galeria?.saneados()
        return estado
    }
}

/// Estado de la Galería que la sesión conserva. Los elementos viajan por identidad (`jobId`), nunca
/// por posición: un elemento que ya no existe se descarta al restaurar.
public struct EstadoGaleriaGuardado: Codable, Sendable, Equatable {
    public var pestana: String?
    public var filtroTexto: String
    public var filtroModelo: String?
    public var filtroLoRa: String?
    public var orden: String
    public var seleccion: [String]
    public var elegidoId: String?
    public var desplazamiento: String?
    /// Pareja del comparador A/B: exactamente dos ids distintos, o nada.
    public var comparacion: [String]?

    public init(
        pestana: String? = nil, filtroTexto: String = "", filtroModelo: String? = nil,
        filtroLoRa: String? = nil, orden: String = "reciente", seleccion: [String] = [],
        elegidoId: String? = nil, desplazamiento: String? = nil, comparacion: [String]? = nil
    ) {
        self.pestana = pestana
        self.filtroTexto = filtroTexto
        self.filtroModelo = filtroModelo
        self.filtroLoRa = filtroLoRa
        self.orden = orden
        self.seleccion = seleccion
        self.elegidoId = elegidoId
        self.desplazamiento = desplazamiento
        self.comparacion = comparacion
    }

    /// Texto e ids acotados: sin caracteres de control, sin duplicados y con tope de tamaño.
    public func saneados() -> EstadoGaleriaGuardado {
        var copia = self
        copia.pestana = FiltrosGuardados.texto(pestana, maximo: 32)
        copia.filtroTexto = FiltrosGuardados.texto(filtroTexto) ?? ""
        copia.filtroModelo = FiltrosGuardados.texto(filtroModelo)
        copia.filtroLoRa = FiltrosGuardados.texto(filtroLoRa)
        copia.orden = FiltrosGuardados.texto(orden, maximo: 32) ?? "reciente"
        copia.seleccion = Self.ids(seleccion, maximo: 200)
        copia.elegidoId = Self.id(elegidoId)
        copia.desplazamiento = Self.id(desplazamiento)
        copia.comparacion = comparacion.map { Self.ids($0, maximo: 2) }.flatMap { $0.count == 2 ? $0 : nil }
        return copia
    }

    private static func id(_ valor: String?) -> String? {
        FiltrosGuardados.texto(valor, maximo: 80)
    }

    private static func ids(_ valores: [String], maximo: Int) -> [String] {
        var vistos: Set<String> = []
        return valores.compactMap { valor in
            guard let limpio = id(valor), !vistos.contains(limpio) else { return nil }
            vistos.insert(limpio)
            return limpio
        }.prefix(maximo).map { $0 }
    }
}
