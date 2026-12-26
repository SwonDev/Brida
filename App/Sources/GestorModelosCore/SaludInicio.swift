//
//  SaludInicio.swift — modelo de la pantalla Inicio construido solo con lecturas
//
//  Cada cifra viaja con su procedencia. Ningún valor se fija como constante:
//  lo que no viene del backend o de un archivo permitido se muestra como
//  «sin dato», nunca como un número inventado.
//

import Foundation

/// Tarjeta de salud: valor ya formateado y procedencia adjunta.
public struct TarjetaSalud: Identifiable, Sendable, Equatable {
    public let id: String
    public let titulo: String
    public let valor: String
    public let detalle: String
    public let marca: MarcaFrescura
    /// Por qué faltan los datos del almacén; `nil` si están. Quien decide mira esto, nunca el texto.
    public let ausencia: AusenciaAlmacen?

    public init(id: String, titulo: String, valor: String, detalle: String, marca: MarcaFrescura,
                ausencia: AusenciaAlmacen? = nil) {
        self.id = id
        self.titulo = titulo
        self.valor = valor
        self.detalle = detalle
        self.marca = marca
        self.ausencia = ausencia
    }
}

/// Qué le pasa al almacén que no se puede leer: su disco no está o, en el disco del Mac, falta su carpeta.
public enum AusenciaAlmacen: Sendable, Equatable {
    case discoNoConectado
    case faltaLaCarpeta

    var valor: String {
        switch self {
        case .discoNoConectado:
            TextosBrida.texto("core.almacen.valor.no-conectado", respaldo: "No conectado")
        case .faltaLaCarpeta:
            TextosBrida.texto("core.almacen.valor.falta-carpeta", respaldo: "Falta la carpeta")
        }
    }
}

/// Snapshot agregado de Inicio. Cada tarjeta conserva su procedencia.
public struct SaludInicio: Sendable, Equatable {
    public let tarjetas: [TarjetaSalud]
    public let activo: ModeloSnapshot?
    /// Todos los que están en la memoria; `activo` es el primero.
    public var cargados: [ModeloSnapshot] {
        let todos = resumenes.filter(\.estado.estaCargado).map(\.modelo)
        return todos.isEmpty ? [activo].compactMap(\.self) : todos
    }
    public let ociosos: Int
    /// Rendimiento y estado de cada modelo: la misma fuente que usa Inventario.
    public let resumenes: [ResumenModelo]
    public let alertas: [EventoActividad]
    public let motores: [MotorCatalogo]
    public let posiblePrefill: Bool
    public let marcaBackend: MarcaFrescura

    /// Procedencia propia de cada grupo de cifras de «Capacidad»: la memoria es lectura viva
    /// (`marcaBackend`); disco y vigilante son archivos con su propia hora.
    public var marcaDisco: MarcaFrescura? { tarjetas.first { $0.id == "almacenamiento" }?.marca }
    public var marcaVigilante: MarcaFrescura? { tarjetas.first { $0.id == "vigilante" }?.marca }

    /// Cifras crudas de la misma lectura, para gráficos sin volver a parsear texto.
    public let ramTotalGib: Double
    public let wiredGib: Double
    /// La memoria en uso de todo el Mac; nil si no se pudo leer. `wiredGib` es solo la parte que no se puede mover.
    public var memoriaUsadaGib: Double?
    public let disco: DatosDisco?
    public let vigilante: DatosVigilante?
    /// Almacenamientos conectados (`almacenamientos.json`); `nil` si el backend aún no lo escribe.
    public let almacenamientos: InventarioAlmacenamientos?

    public init(
        tarjetas: [TarjetaSalud], activo: ModeloSnapshot?, ociosos: Int,
        alertas: [EventoActividad], motores: [MotorCatalogo],
        posiblePrefill: Bool, marcaBackend: MarcaFrescura,
        ramTotalGib: Double, wiredGib: Double,
        disco: DatosDisco?, vigilante: DatosVigilante?,
        resumenes: [ResumenModelo] = [],
        almacenamientos: InventarioAlmacenamientos? = nil
    ) {
        self.almacenamientos = almacenamientos
        self.resumenes = resumenes
        self.tarjetas = tarjetas
        self.activo = activo
        self.ociosos = ociosos
        self.alertas = alertas
        self.motores = motores
        self.posiblePrefill = posiblePrefill
        self.marcaBackend = marcaBackend
        self.ramTotalGib = ramTotalGib
        self.wiredGib = wiredGib
        self.disco = disco
        self.vigilante = vigilante
    }
}

/// `estado == .desconocido` con slots > 0 sugiere prefill, no caída.
public func detectarPosiblePrefill(_ instancias: [InstanciaHarness]) -> Bool {
    instancias.contains { $0.estado == .desconocido && ($0.slotsActivos ?? 0) > 0 }
}

/// Texto exacto cuando falla la comprobación de salud.
public var textoPosiblePrefill: String { TextosZona02e.t("core.salud-inicio.sin-respuesta-posible-prefill") }

/// Ensambla la salud solo con lecturas (función pura).
public enum EnsambladorSalud {
    public static func construir(
        estado: RespuestaEstadoApp,
        motores: RespuestaMotores,
        harnesses: RespuestaHarnesses,
        actividad: RespuestaActividad,
        disco: DatosDisco?,
        vigilante: DatosVigilante?,
        medidas: RespuestaMedidas? = nil,
        pruebas: [MedicionPrueba] = [],
        lecturaMedidas: LecturaMedidas = .correcta,
        nombreAlmacenamiento: NombreAlmacenamiento = .actual,
        almacenamientos: InventarioAlmacenamientos? = nil
    ) -> SaludInicio {
        let marcaB1 = MarcaFrescura.desde(
            texto: estado.capturado, fuente: TextosZona02e.t("core.salud-inicio.servicio-local", estado.fuente), tipo: .lecturaViva)
        let resumenes = ResumenModelo.construir(
            modelos: estado.modelos, medidas: medidas, pruebas: pruebas, lectura: lecturaMedidas)
        let activos = resumenes.filter { $0.estado.estaCargado }.map(\.modelo)
        let activo = activos.first
        let ociosos = resumenes.count - activos.count
        var tarjetas: [TarjetaSalud] = [
            TarjetaSalud(id: "ram", titulo: TextosZona02e.t("core.salud-inicio.memoria-mac"),
                         valor: FormatoNumeros.gib(estado.ramTotalGib),
                         detalle: TextosZona02e.t("core.salud-inicio.total-detectado-lectura-vivo"), marca: marcaB1),
            TarjetaSalud(id: "wired", titulo: TextosZona02e.t("core.salud-inicio.memoria-wired"),
                         valor: FormatoNumeros.gib(estado.wiredGib),
                         detalle: detalleWired(activo: activos.first), marca: marcaB1),
            TarjetaSalud(id: "modelos", titulo: TextosZona02e.t("core.salud-inicio.modelos-activos"),
                         valor: TextosZona02e.t("barra.descarga.bytes", activos.count, estado.modelos.count),
                         detalle: activo.map { TextosZona02e.t("core.salud-inicio.activo", NombreModelo.presentable($0.nombre)) } ?? TextosZona02e.t("core.salud-inicio.ningun-modelo-activo-lectura"),
                         marca: marcaB1),
        ]
        // `disco.json` solo vale si está conectado y, con `almacenamientos.json`, si el principal figura
        // entre los conectados; lo desconectado no aparece con cifras de otra lectura.
        let troncalAusente = almacenamientos.map {
            nombreAlmacenamiento.tieneTroncal && !$0.troncalConectado(nombreAlmacenamiento)
        } ?? false
        let discoVigente = disco.flatMap { $0.vigente && !troncalAusente ? $0 : nil }
        if disco?.vigente == false || troncalAusente {
            let titulo = disco?.nombre ?? nombreAlmacenamiento.titulo
            let ausencia: AusenciaAlmacen = nombreAlmacenamiento.estaEnEsteMac ? .faltaLaCarpeta : .discoNoConectado
            let detalle = if ausencia == .faltaLaCarpeta {
                TextosBrida.texto(
                    "core.almacen.aviso.sin-carpeta",
                    respaldo: "No encuentro la carpeta de modelos en este Mac: sus cifras aparecerán cuando vuelva a su sitio.")
            } else if let almacenamientos {
                VisibilidadDatosVolumen.avisoDesconectado(inventario: almacenamientos, troncal: nombreAlmacenamiento)
            } else {
                TextosZona02e.t("core.salud-inicio.no-esta-conectado-sus-cifras-aparecen", titulo)
            }
            let fecha = almacenamientos?.fecha ?? disco.map { Date(timeIntervalSince1970: $0.fecha) }
            tarjetas.append(TarjetaSalud(
                id: "almacenamiento", titulo: titulo, valor: ausencia.valor, detalle: detalle,
                marca: MarcaFrescura(capturado: fecha, fuente: TextosZona02e.t("core.salud-inicio.almacenamientos-conectados"), tipo: .archivoGuardado),
                ausencia: ausencia))
        }
        if let disco = discoVigente {
            tarjetas.append(TarjetaSalud(
                id: "almacenamiento", titulo: disco.nombre ?? nombreAlmacenamiento.titulo,
                valor: TextosZona02e.t("barra.almacenamiento.libres", FormatoNumeros.bytes(gib: disco.libreGib)),
                detalle: TextosZona02e.t("core.salud-inicio.totales", FormatoNumeros.bytes(gib: disco.totalGib)),
                marca: MarcaFrescura(capturado: Date(timeIntervalSince1970: disco.fecha),
                                     fuente: TextosZona02e.t("core.salud-inicio.estado-disco"), tipo: .archivoGuardado)))
        }
        // Cada almacenamiento conectado con su espacio. El principal ya lo cuenta `disco.json`.
        if let almacenamientos {
            let marca = MarcaFrescura(capturado: almacenamientos.fecha,
                                      fuente: TextosZona02e.t("core.salud-inicio.almacenamientos-conectados"), tipo: .archivoGuardado)
            for almacenamiento in almacenamientos.almacenamientos where !(discoVigente != nil && almacenamiento.esTroncal(de: nombreAlmacenamiento)) {
                var detalle = TextosZona02e.t("core.salud-inicio.de", FormatoNumeros.bytes(almacenamiento.totalBytes), almacenamiento.tipoLegible)
                if let papeles = almacenamiento.papelesTexto { detalle += " · \(papeles)" }
                tarjetas.append(TarjetaSalud(
                    id: "almacenamiento:\(almacenamiento.id)",
                    titulo: almacenamiento.nombreVisible(troncal: nombreAlmacenamiento),
                    valor: TextosZona02e.t("barra.almacenamiento.libres", FormatoNumeros.bytes(almacenamiento.libreBytes)),
                    detalle: detalle + ".", marca: marca))
            }
        }
        if let vigilante {
            tarjetas.append(TarjetaSalud(
                id: "vigilante", titulo: TextosZona02e.t("core.salud-inicio.vigilante"),
                valor: TextosZona02e.t(vigilante.serviciosConFallos == 1 ? "core.salud-inicio.fallo" : "core.salud-inicio.fallos",
                                       FormatoNumeros.entero(vigilante.serviciosConFallos)),
                detalle: TextosZona02e.t("core.salud-inicio.servicios-avisos-registrados", vigilante.servicios, ConteoAvisosBrida.pendientes(vigilante.avisosDetallados)),
                marca: MarcaFrescura(capturado: Date(timeIntervalSince1970: vigilante.ultima),
                                     fuente: TextosZona02e.t("core.salud-inicio.estado-vigilante"), tipo: .archivoGuardado)))
        }

        let prefill = detectarPosiblePrefill(harnesses.instancias)
        let alertas = actividad.eventos.filter { $0.severidad != .info }
            .sorted { $0.fecha > $1.fecha }
        var salud = SaludInicio(
            tarjetas: tarjetas, activo: activo, ociosos: ociosos,
            alertas: alertas, motores: motores.motores,
            posiblePrefill: prefill, marcaBackend: marcaB1,
            ramTotalGib: estado.ramTotalGib, wiredGib: estado.wiredGib,
            disco: discoVigente, vigilante: vigilante, resumenes: resumenes,
            almacenamientos: almacenamientos
        )
        salud.memoriaUsadaGib = estado.memoriaUsadaGib
        return salud
    }

    /// Wired y RAM de modelo son lecturas distintas: se explican juntas.
    private static func detalleWired(activo: ModeloSnapshot?) -> String {
        guard let activo, let ram = activo.ramGib else {
            return TextosZona02e.t("core.salud-inicio.memoria-wired-actual-no-techo-sin")
        }
        return TextosZona02e.t("core.salud-inicio.memoria-wired-actual-usa-ram", NombreModelo.presentable(activo.nombre), activo.memoriaEnReposo?.corta() ?? FormatoNumeros.gib(ram))
    }
}
