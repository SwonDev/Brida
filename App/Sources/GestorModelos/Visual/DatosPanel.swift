//
//  DatosPanel.swift — proyección de lecturas reales para los tres paneles
//
//  Función pura: ninguna cifra se inventa. Lo que no viene en la lectura se
//  conserva como "sin dato" y se excluye de los gráficos.
//

import Foundation
import GestorModelosCore

nonisolated struct PuntoMemoria: Identifiable, Sendable {
    let id: String
    let etiqueta: String
    let gib: Double
    let tipo: TipoMemoria
}

nonisolated enum TipoMemoria: String, Sendable {
    case wiring, modelos, margen, disco
}

nonisolated struct PuntoRendimiento: Identifiable, Sendable {
    let id: String
    let hora: String
    let motor: String
    let modelo: String
    let tokS: Double

    @MainActor var etiqueta: String { "\(PresentacionEvento.motorPresentado(motor) ?? motor) · \(hora)" }
}

/// Regla del modelo destacado de Inicio.
nonisolated enum CriterioDestacado: Sendable, Equatable {
    /// Hay un modelo cargado (activo o trabajando).
    case cargado
    /// Ninguno cargado: el de benchmark publicado más reciente de su motor en uso.
    case benchmarkMasReciente
    /// Ninguno cargado ni con benchmark: el primero del inventario.
    case primeroDelInventario
    case ninguno
}

/// Bloque de disco de «Capacidad» ya resuelto para mostrarse.
nonisolated struct PresentacionDisco: Equatable, Sendable {
    let valor: String
    let detalle: String
    /// Lectura anterior a un desmontaje: se atenúa y la barra pasa a `lineaFuerte`.
    let obsoleto: Bool
    /// Marca de frescura; `nil` cuando es obsoleto (la hora ya va en `detalle`).
    let frescura: MarcaFrescura?
}

nonisolated struct ServicioSalud: Identifiable, Sendable {
    let id: String
    let nombre: String
    let estado: String
}

/// Qué se sabe de los modelos de este Mac. Una lista que no ha llegado o no se pudo leer nunca es una lista vacía.
nonisolated enum LecturaModelos: Sendable {
    case leyendo
    case fallida(String)
    case leidos([FilaModelo])

    init(_ inventario: EstadoSeccionDatos<[FilaModelo]>) {
        self = switch (inventario.valor, inventario.fase) {
        // Un fallo de la lectura actual se cuenta aunque antes hubiera una lista vacía; «ninguno» solo
        // vale si lo dice una lectura de ahora: lo guardado puede ser anterior a lo que se descargó.
        case (_, .error(let causa)): .fallida(causa)
        case (let filas?, _) where !filas.isEmpty || !inventario.desdeInstantanea: .leidos(filas)
        default: inventario.errorInstantanea.map(LecturaModelos.fallida) ?? .leyendo
        }
    }

    var filas: [FilaModelo]? { if case .leidos(let filas) = self { filas } else { nil } }
    var pendiente: Bool { if case .leyendo = self { true } else { false } }
    /// Se ha leído y no hay ninguno.
    var ninguno: Bool { filas?.isEmpty == true }
}

nonisolated struct DatosPanel: Sendable {
    let modelos: LecturaModelos
    let ramTotal: Double
    /// La memoria en uso de todo el Mac; nil si no se pudo leer.
    let ramUsada: Double?
    /// El tramo libre del reparto de memoria; nil si no hay lectura de la memoria en uso.
    let libreRam: Double?
    let ramModelos: Double
    let discoLibre: Double
    let discoTotal: Double
    let discoUsado: Double
    let servicios: [ServicioSalud]
    let serviciosTotales: Int
    let serviciosConFallos: Int
    /// `nil` si no hubo lectura del vigilante: no es lo mismo que «ninguno».
    let avisos: Int?

    /// Texto de la fila «Avisos»: sin lectura nunca se presenta como «Ninguno».
    var textoAvisos: String {
        guard let avisos else { return TextosZona02d.t("inicio.sin-lectura") }
        return avisos == 0 ? TextosZona02d.t("datos.ninguno") : FormatoNumeros.entero(avisos)
    }
    let motores: [MotorCatalogo]
    let puntosMemoria: [PuntoMemoria]
    let puntosRendimiento: [PuntoRendimiento]
    /// Solo lo que se puede usar: lo que Brida no reconoce, las piezas y lo que está a medias se explican en el Inventario.
    var filas: [FilaModelo] { Self.utilizables(modelos.filas ?? []) }
    /// Filas de Inicio que no están rotas a medias ni son piezas auxiliares; una encendida sí cuenta.
    nonisolated static func utilizables(_ filas: [FilaModelo]) -> [FilaModelo] {
        filas.filter { $0.utilizable || $0.estado.estaCargado }
    }
    let destacado: FilaModelo?
    /// Benchmarks publicados del destacado por motor (fuente única `ResumenModelo`).
    let comparativaDestacado: [RendimientoPublicado]
    let promptDestacado: [PromptMetrico]
    let destacadoEsActivo: Bool
    /// Por qué se destaca este modelo; el texto del héroe sale de aquí.
    let criterioDestacado: CriterioDestacado
    /// Lo encendido y su memoria; nil si aún no se ha leído.
    let enMarcha: ResumenEnMarcha?
    let activos: Int
    let ociosos: Int
    let procedencia: String
    let posiblePrefill: Bool
    /// Frescura propia de cada grupo de «Capacidad»; nunca la marca general de Inicio.
    let marcaMemoria: MarcaFrescura
    let marcaDisco: MarcaFrescura?
    let marcaServicios: MarcaFrescura?
    /// Almacenamientos conectados (vacío sin `almacenamientos.json`: se usa el bloque de antes).
    var almacenamientos: [AlmacenamientoConectado] = []
    /// `true` si se leyó `almacenamientos.json`: entonces `disco.json` ya no se dibuja aparte.
    var hayInventario = false
    /// Aviso breve si el principal configurado no figura entre los conectados.
    var avisoAlmacenamiento: String?
    /// Volumen al que pertenecen las cifras de `disco.json`; sin él, el principal.
    var nombreDisco: String?

    /// Fracción 0…1 de la memoria del Mac en uso.
    var fraccionRam: Double {
        guard ramTotal > 0, let ramUsada else { return 0 }
        return min(1, max(0, ramUsada / ramTotal))
    }

    /// Parte ocupada del disco: la barra crece con lo usado, como la de memoria.
    var fraccionDiscoOcupada: Double { EspacioDisco.fraccionOcupada(libre: discoLibre, total: discoTotal) }

    /// Cargado primero; si no hay, el modelo cuyo benchmark publicado (del
    /// motor en uso) es el más reciente, y a igualdad el más rápido. Es el
    /// mismo benchmark que muestra la lista, así el héroe no la contradice.
    nonisolated static func elegirDestacado(_ filas: [FilaModelo]) -> (FilaModelo?, CriterioDestacado) {
        if let cargado = filas.first(where: { $0.estado.estaCargado }) { return (cargado, .cargado) }
        func instante(_ fila: FilaModelo) -> Date {
            fila.resumen.publicado?.fecha.flatMap(FormatoNumeros.parsearFecha) ?? .distantPast
        }
        let conBenchmark = filas.filter { $0.resumen.publicado != nil }
        let reciente = conBenchmark.max { a, b in
            let (ia, ib) = (instante(a), instante(b))
            return ia == ib ? (a.tokS ?? 0) < (b.tokS ?? 0) : ia < ib
        }
        if let reciente { return (reciente, .benchmarkMasReciente) }
        if let primero = filas.first { return (primero, .primeroDelInventario) }
        return (nil, .ninguno)
    }

    /// Criterio de selección: ayuda contextual, nunca texto de la pantalla.
    nonisolated static func ayudaCriterio(_ criterio: CriterioDestacado) -> String {
        switch criterio {
        case .cargado: return TextosZona02d.t("datos.modelo-cargado-en-la-ultima-lectura")
        case .benchmarkMasReciente:
            return TextosZona02d.t("datos.sin-modelos-cargados-se-muestra-el")
        case .primeroDelInventario:
            return TextosZona02d.t("datos.sin-modelos-cargados-ni-con-benchmark")
        case .ninguno: return TextosZona02d.t("datos.sin-modelos-en-la-lectura-del")
        }
    }

    /// Estado de carga de Inicio con dos fuentes distintas y rótulos propios.
    /// `capacidad` informa solo de modelos de generación; el inventario incluye
    /// además los servicios. Mezclarlos en un único «N cargado» producía la
    /// contradicción «1 cargado» / «Ningún modelo aparece cargado».
    nonisolated static func resumenCarga(filas: [FilaModelo], idsModelosB28: Set<String>?) -> String {
        let total = TextosZona02d.cantidad(filas.count, uno: "datos.modelo-inventario-uno",
                                          varios: "datos.modelo-inventario-otros")
        let activos = filas.filter { $0.estado.estaCargado }
        guard let idsModelosB28 else {
            guard !activos.isEmpty else { return TextosZona02d.t("datos.ninguno-activo-inventario", total) }
            return TextosZona02d.t("datos.inventario", total,
                                   TextosZona02d.cantidad(activos.count, uno: "datos.activo-uno",
                                                          varios: "datos.activo-otros"))
        }
        let generacion = activos.filter { idsModelosB28.contains($0.id) }.count
        let servicios = activos.count - generacion
        var partes = [total]
        if generacion > 0 {
            partes.append(TextosZona02d.cantidad(generacion, uno: "datos.generacion-activa-uno",
                                                 varios: "datos.generacion-activa-otros"))
        }
        if servicios > 0 {
            partes.append(TextosZona02d.t("datos.servicio-con-inventario",
                                          TextosZona02d.cantidad(servicios, uno: "datos.servicio-activo-uno",
                                                                 varios: "datos.servicio-activo-otros")))
        }
        if partes.count == 1 { partes.append(TextosZona02d.t("datos.ninguno-activo")) }
        return partes.joined(separator: " · ")
    }

    /// Reparto de la RAM en tres tramos que no se solapan y suman exactamente
    /// el total. Los modelos cargados forman parte de la memoria en uso, así
    /// que se descuentan de ella en vez de sumarse otra vez:
    /// modelos + lo demás + libre = RAM. Ningún tramo es negativo.
    nonisolated static func segmentosMemoria(
        ramTotal: Double, usada: Double, modelos: Double
    ) -> (modelos: Double, resto: Double, libre: Double) {
        let total = max(0, ramTotal)
        let deModelos = min(max(0, modelos), total)
        let enUso = min(max(0, usada), total)
        let resto = max(0, enUso - deModelos)
        return (deModelos, resto, total - deModelos - resto)
    }

    /// Texto y tono del bloque de disco de «Capacidad». Con el principal
    /// desconectado la cifra es la de la última lectura: se marca obsoleta con
    /// su hora y no lleva la marca «ahora».
    nonisolated static func presentacionDisco(
        discoLibre: Double, discoTotal: Double, marca: MarcaFrescura?, desmontado: Bool,
        formatoHora: (Date) -> String = DatosPanel.horaCorta
    ) -> PresentacionDisco {
        let hayLectura = discoTotal > 0
        let valor = hayLectura ? FormatoNumeros.bytes(gib: discoLibre) : TextosZona02d.t("comun.sin-dato")
        guard desmontado else {
            return PresentacionDisco(
                valor: valor,
                detalle: hayLectura ? TextosZona02d.t("inicio.libres-de", "\(FormatoNumeros.bytes(gib: discoTotal))") : TextosZona02d.t("datos.el-volumen-no-respondio-en-esta"),
                obsoleto: false, frescura: marca)
        }
        let hora = marca?.capturado.map(formatoHora)
        let detalle = hora.map { TextosZona02d.t("datos.desconectado-ultima-lectura", "\($0)") } ?? TextosZona02d.t("datos.desconectado-sin-lectura-previa")
        return PresentacionDisco(valor: valor, detalle: detalle, obsoleto: true, frescura: nil)
    }

    nonisolated static func horaCorta(_ fecha: Date) -> String {
        FormatoNumeros.hora(fecha)
    }

    nonisolated static func construir(
        salud: SaludInicio, modelos: LecturaModelos, pruebas: [MedicionPrueba],
        medidas: RespuestaMedidas? = nil,
        enMarcha: ModelosEnMarcha? = nil,
        nombreAlmacenamiento: NombreAlmacenamiento = .actual
    ) -> DatosPanel {
        let filas = modelos.filas ?? []
        let ram = salud.ramTotalGib
        // Lo que usan los modelos lo cuenta la misma suma que el Inventario y la barra.
        let resumen = enMarcha.map(ResumenEnMarcha.init)
        let ramModelos = resumen?.memoriaGib ?? filas.compactMap(\.modelo.ramGib).reduce(0, +)
        // Sin la memoria en uso no se reparte: la fijada es solo una parte y hacerla pasar por el total
        // enseñaría como libre memoria que está ocupada.
        let partes = salud.memoriaUsadaGib.map {
            segmentosMemoria(ramTotal: ram, usada: $0, modelos: ramModelos)
        }

        // Sin una de las dos cifras no se sabe cuánto queda: total 0 es «sin lectura».
        let (discoLibre, discoTotal) = if let libre = salud.disco?.libreGib, let total = salud.disco?.totalGib {
            (libre, total)
        } else { (0.0, 0.0) }

        var puntos: [PuntoMemoria] = []
        if let partes {
            puntos += [
                PuntoMemoria(id: "modelos", etiqueta: TextosZona02d.t("datos.modelos"), gib: partes.modelos, tipo: .modelos),
                PuntoMemoria(id: "wired", etiqueta: TextosZona02d.t("datos.resto-reservado"), gib: partes.resto, tipo: .wiring),
                PuntoMemoria(id: "margen", etiqueta: TextosZona02d.t("capacidad.libre"), gib: partes.libre, tipo: .margen),
            ]
        }
        if discoTotal > 0 {
            puntos.append(PuntoMemoria(
                id: "disco", etiqueta: TextosZona02d.t("datos.usado", "\(nombreAlmacenamiento.titulo)"),
                gib: max(0, discoTotal - discoLibre), tipo: .disco
            ))
        }

        let mediciones = pruebas
            .filter { $0.estado == "ok" && $0.tokS != nil }
            .sorted { $0.fecha < $1.fecha }
        let puntosTok = mediciones.compactMap { prueba -> PuntoRendimiento? in
            guard let tok = prueba.tokS else { return nil }
            let hora = FormatoNumeros.parsearFecha(prueba.fecha).map { FormatoNumeros.hora($0) } ?? prueba.fecha
            return PuntoRendimiento(
                id: "\(prueba.fecha)-\(prueba.motor)-\(prueba.modelo)",
                hora: hora, motor: prueba.motor, modelo: prueba.modelo, tokS: tok
            )
        }

        // Estado y rendimiento salen de `ResumenModelo`, igual que en Inventario.
        let activos = filas.filter { $0.estado.estaCargado }
        // Aquí solo lo que se puede usar: lo que Brida no reconoce, las piezas y lo que está a medias se explican en el Inventario.
        let utilizables = Self.utilizables(filas)
        let (destacado, criterio) = elegirDestacado(utilizables)
        let servicios = salud.motores.map { motor in
            ServicioSalud(id: motor.id, nombre: motor.id, estado: motor.estado)
        }

        return DatosPanel(
            modelos: modelos, ramTotal: ram, ramUsada: salud.memoriaUsadaGib, libreRam: partes?.libre, ramModelos: ramModelos,
            discoLibre: discoLibre, discoTotal: discoTotal,
            discoUsado: discoTotal > 0 ? discoTotal - discoLibre : 0,
            servicios: servicios,
            serviciosTotales: salud.vigilante?.servicios ?? 0,
            serviciosConFallos: salud.vigilante?.serviciosConFallos ?? 0,
            avisos: ConteoAvisosBrida.pendientes(salud.vigilante),
            motores: salud.motores,
            puntosMemoria: puntos, puntosRendimiento: puntosTok,
            destacado: destacado,
            comparativaDestacado: destacado.map { Rendimiento.comparativa($0.resumen) } ?? [],
            promptDestacado: Rendimiento.prompt(
                modeloId: destacado?.modelo.id ?? "", medidas: medidas
            ),
            destacadoEsActivo: criterio == .cargado, criterioDestacado: criterio,
            enMarcha: resumen, activos: resumen?.encendidos.count ?? activos.count, ociosos: salud.ociosos,
            procedencia: salud.marcaBackend.resumen(),
            posiblePrefill: salud.posiblePrefill,
            marcaMemoria: salud.marcaBackend, marcaDisco: salud.marcaDisco,
            marcaServicios: salud.marcaVigilante,
            almacenamientos: salud.almacenamientos?.almacenamientos ?? [],
            hayInventario: salud.almacenamientos != nil,
            avisoAlmacenamiento: salud.tarjetas.first { $0.ausencia != nil }?.detalle,
            nombreDisco: salud.disco?.nombre
        )
    }
}
