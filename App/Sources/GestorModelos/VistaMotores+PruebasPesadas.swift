//
//  VistaMotores+PruebasPesadas.swift — estado de las pruebas pesadas en Motores
//
//  Lee en solo lectura el estado local que escribe `pruebas_pesadas.py`
//  (`pruebas-pesadas.json` y el historial `pruebas-pesadas.jsonl`) sin sondeo en
//  reposo ni rutas personales fijas. Presenta caso, estado, hora y resultado en
//  `TablaBrida` con filtros contraíbles (`BarraFiltrosBrida`) y detalle desplegable.
//

import Foundation
import GestorModelosCore
import SwiftUI

// MARK: - Modelo y lectura local segura

nonisolated enum OrigenPruebaPesada: String, CaseIterable, Hashable, Sendable {
    case planFijo
    case comparativa

    var titulo: String {
        switch self {
        case .planFijo: TextosZona02d.t("motores.pruebas.origen-plan-fijo")
        case .comparativa: TextosZona02d.t("motores.pruebas.origen-comparativa")
        }
    }
}

nonisolated enum EstadoPruebaPesada: String, CaseIterable, Hashable, Sendable {
    case enCurso
    case completado
    case medido
    case pendiente
    case aplazado
    case cancelado
    case fallido
    case descartado
    case otro

    static func clasificar(_ bruto: String?) -> Self {
        switch (bruto ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "en_curso", "ejecutando": return .enCurso
        case "completado": return .completado
        case "medido": return .medido
        case "pendiente", "": return .pendiente
        case "aplazado": return .aplazado
        case "cancelado", "cancelando": return .cancelado
        case "fallido", "error", "timeout", "crash", "rechazada", "sin firma",
             "sin componentes", "sin modelo", "sin salida":
            return .fallido
        case "descartado": return .descartado
        default: return .otro
        }
    }

    var titulo: String {
        switch self {
        case .enCurso: TextosZona02d.t("motores.pruebas.en-curso")
        case .completado: TextosZona02d.t("estudio.musica.completado")
        case .medido: TextosZona02d.t("capacidad.medido")
        case .pendiente: TextosZona02d.t("motores.pruebas.estado-pendiente")
        case .aplazado: TextosZona02d.t("motores.pruebas.estado-aplazado")
        case .cancelado: TextosZona02d.t("estudio.musica.cancelado")
        case .fallido: TextosZona02d.t("motores.pruebas.estado-fallido")
        case .descartado: TextosZona02d.t("motores.pruebas.estado-descartado")
        case .otro: TextosZona02d.t("harness.sin-confirmar")
        }
    }

    var tonoInsignia: InsigniaBrida.Tono? {
        switch self {
        case .completado, .medido: return .activo
        case .enCurso: return .trabajando
        case .pendiente, .aplazado: return .pausa
        case .cancelado, .fallido: return .error
        case .otro: return .desconocido
        case .descartado: return nil
        }
    }
}

nonisolated struct VentanaPruebaPesadaEnCurso: Equatable, Sendable {
    let pid: Int?
    let inicio: Date?
    let casos: [String]
    let parados: [String]
}

nonisolated struct CasoPruebaPesada: Identifiable, Equatable, Sendable {
    let id: String
    let nombre: String
    let origen: OrigenPruebaPesada
    let clase: String?
    let estado: EstadoPruebaPesada
    let estadoBruto: String
    let hora: Date?
    let horaDesdeHistorial: Bool
    let intentos: Int
    let duracionS: Double?
    let picoWiredGiB: Double?
    let jobId: String?
    let resumen: String?
    let motivo: String?

    var horaTexto: String {
        hora.map(FormatoNumeros.fecha) ?? TextosZona02d.t("motores.pruebas.sin-ejecutar")
    }

    var duracionTexto: String? {
        guard let duracionS, duracionS.isFinite, duracionS > 0 else { return nil }
        if duracionS >= 60 {
            guard let total = Int(plazo: duracionS.rounded()) else { return nil }
            let minutos = total / 60
            let segundos = total % 60
            return segundos > 0 ? TextosZona02d.t("motores.pruebas.duracion-min-seg", "\(minutos)", "\(segundos)") : TextosZona02d.t("motores.pruebas.duracion-min", "\(minutos)")
        }
        return FormatoNumeros.segundos(duracionS)
    }

    var picoTexto: String? {
        guard let picoWiredGiB, picoWiredGiB.isFinite, picoWiredGiB > 0 else { return nil }
        return TextosZona02d.t("motores.pruebas.pico", "\(FormatoNumeros.gib(picoWiredGiB))")
    }

    var resultadoTexto: String {
        var partes: [String] = []
        if let duracionTexto { partes.append(duracionTexto) }
        if let picoTexto { partes.append(picoTexto) }
        if let nota = notaBreve { partes.append(nota) }
        if !partes.isEmpty { return partes.joined(separator: " · ") }
        switch estado {
        case .completado: return TextosZona02d.t("motores.pruebas.resultado-completado")
        case .medido: return TextosZona02d.t("motores.pruebas.resultado-medido")
        case .enCurso: return TextosZona02d.t("motores.pruebas.resultado-en-curso")
        case .pendiente: return TextosZona02d.t("motores.pruebas.resultado-pendiente")
        case .aplazado: return TextosZona02d.t("motores.pruebas.resultado-aplazado")
        case .descartado: return TextosZona02d.t("motores.pruebas.resultado-descartado")
        case .cancelado, .fallido, .otro: return TextosZona02d.t("motores.pruebas.sin-detalle")
        }
    }

    var notaPrincipal: String? {
        if let resumen, !resumen.isEmpty { return resumen }
        if let motivo, !motivo.isEmpty { return motivo }
        return nil
    }

    /// Versión concisa para la fila de tabla: quita el envoltorio repetitivo
    /// ««Nombre» no se completó tras N intentos (causa); no se reintenta solo…»
    /// cuando el nombre ya aparece en la columna Caso. El texto íntegro sigue en el detalle.
    var notaBreve: String? {
        guard let nota = notaPrincipal else { return nil }
        return Self.resumirNota(nota)
    }

    /// La nota sin restos de programa: las piezas que faltan con su nombre y sin rutas de archivos.
    static func legible(_ texto: String) -> String {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if limpio.hasPrefix("faltan:") {
            // Las notas guardadas de antes traen la lista tal como la imprime el servicio; las de ahora, los nombres.
            let antiguas = limpio.matches(of: /'rol': '([^']+)'/).map { String($0.1) }
            let piezas = (antiguas.isEmpty ? limpio.dropFirst("faltan:".count).split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) } : antiguas).map(pieza)
            return TextosZona02d.t("motores.pruebas.faltan", TextosZona02d.lista(piezas))
        }
        return limpio
            .replacing(/:?\s*File "[^"]*".*$/.dotMatchesNewlines(), with: "")
            .replacing(/(?:\/[\w.\-]+){2,}/, with: "…")
    }

    private static func pieza(_ rol: String) -> String {
        switch rol {
        case "codificador": TextosZona02d.t("motores.pruebas.pieza-codificador")
        case "vae": TextosZona02d.t("motores.pruebas.pieza-vae")
        case "modelo": TextosZona02d.t("motores.pruebas.pieza-modelo")
        default: rol.contains(".") ? rol : rol.replacingOccurrences(of: "_", with: " ")   // un archivo se deja tal cual
        }
    }

    /// La comparativa terminó, pero uno de los motores se cerró a mitad.
    var falloUnMotor: Bool {
        estado == .medido
            && notaPrincipal.flatMap { FrasesServicio.compartidas.valores(de: "el motor salió con {1}: {2}", en: $0) } != nil
    }

    var estadoTitulo: String { falloUnMotor ? TextosZona02d.t("motores.pruebas.estado-fallo-motor") : estado.titulo }
    var estadoTono: InsigniaBrida.Tono? { falloUnMotor ? .aviso : estado.tonoInsignia }

    static func resumirNota(_ texto: String) -> String {
        let limpio = legible(texto)
        let agotada = "«{1}» no se completó tras {2} intentos ({3}); no se reintenta solo. Revisar a mano."
        guard let causa = FrasesServicio.compartidas.valores(de: agotada, en: limpio)?.last, !causa.isEmpty else { return limpio }
        return causa
    }

    @MainActor
    func tituloPresentado(nombres: [String: String]) -> String {
        if id.hasPrefix("comparativa:") {
            let modeloId = String(id.dropFirst("comparativa:".count))
            let modelo = PresentacionEvento.modeloPresentado(modeloId, nombres: nombres)
            return TextosZona02d.t("motores.pruebas.titulo-comparativa", "\(modelo)")
        }
        return nombre
    }

    var claseLegible: String {
        switch (clase ?? "").lowercased() {
        case "benchmark": TextosZona02d.t("motores.pruebas.clase-benchmark")
        case "generacion": TextosZona02d.t("uso.resumen.generacion")
        case "comparativa": TextosZona02d.t("motores.pruebas.clase-comparativa")
        default: origen == .comparativa ? TextosZona02d.t("motores.pruebas.clase-comparativa") : TextosZona02d.t("motores.pruebas.clase-pesada")
        }
    }

    func coincide(origen filtroOrigen: OrigenPruebaPesada?,
                  estado filtroEstado: EstadoPruebaPesada?,
                  consulta: String) -> Bool {
        if let filtroOrigen, origen != filtroOrigen { return false }
        if let filtroEstado, estado != filtroEstado { return false }
        let aguja = consulta.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !aguja.isEmpty else { return true }
        return id.lowercased().contains(aguja)
            || nombre.lowercased().contains(aguja)
            || estadoTitulo.lowercased().contains(aguja)
            || resultadoTexto.lowercased().contains(aguja)
            || (notaPrincipal?.lowercased().contains(aguja) ?? false)
    }
}

nonisolated struct LecturaPruebasPesadas: Equatable, Sendable {
    let casos: [CasoPruebaPesada]
    let enCurso: VentanaPruebaPesadaEnCurso?
    let leidoEn: Date
}

nonisolated enum ErrorLectorPruebasPesadas: LocalizedError, Sendable {
    case rutaDenegada(String)
    case tamanoExcedido(String)
    case formatoInvalido(String)
    case archivoNoLegible(String)

    var errorDescription: String? {
        switch self {
        case let .rutaDenegada(nombre):
            TextosZona02d.t("motores.pruebas.error-ruta", "\(nombre)")
        case let .tamanoExcedido(nombre):
            TextosZona02d.t("motores.pruebas.error-tamano", "\(nombre)")
        case let .formatoInvalido(nombre):
            TextosZona02d.t("motores.pruebas.error-formato", "\(nombre)")
        case let .archivoNoLegible(nombre):
            TextosZona02d.t("motores.pruebas.error-lectura", "\(nombre)")
        }
    }
}

nonisolated enum LectorPruebasPesadas {
    static let maxBytes = 8 * 1024 * 1024
    static let ordenPlanFijo = ["magnitude", "wan14b", "wan5b", "h3video", "idol3d"]

    private static var nombresPlanFijo: [String: (nombre: String, clase: String)] {
        [
            "magnitude": (TextosZona02d.t("motores.pruebas.caso-magnitude"), "benchmark"),
            "wan14b": (TextosZona02d.t("motores.pruebas.caso-wan14b"), "generacion"),
            "wan5b": (TextosZona02d.t("motores.pruebas.caso-wan5b"), "generacion"),
            "h3video": (TextosZona02d.t("motores.pruebas.caso-h3video"), "generacion"),
            "idol3d": (TextosZona02d.t("motores.pruebas.caso-idol3d"), "generacion"),
        ]
    }

    static var directorioPorDefecto: URL {
        // La carpeta que escribe `pruebas_pesadas.py` (la del estado del backend), fijada por proceso.
        RaizEstadoBrida.delProceso
    }

    static func cargar(desde directorio: URL = directorioPorDefecto,
                       ahora: Date = Date()) throws -> LecturaPruebasPesadas {
        let datosEstado = try leerArchivoOpcional("pruebas-pesadas.json", en: directorio)
        let datosHistorial = try? leerArchivoOpcional("pruebas-pesadas.jsonl", en: directorio)

        guard let datosEstado else {
            return LecturaPruebasPesadas(casos: [], enCurso: nil, leidoEn: ahora)
        }

        guard let raiz = try? JSONSerialization.jsonObject(with: datosEstado) as? [String: Any] else {
            throw ErrorLectorPruebasPesadas.formatoInvalido("pruebas-pesadas.json")
        }

        let historial = parsearHistorial(datosHistorial)
        let enCurso = parsearEnCurso(raiz["en_curso"] as? [String: Any])
        let activosEnCurso = Set(enCurso?.casos ?? [])
        let hechos = raiz["hechos"] as? [String: Any] ?? [:]

        var claves: [String] = []
        for clave in ordenPlanFijo where hechos[clave] != nil || activosEnCurso.contains(clave) {
            claves.append(clave)
        }
        let restantes = Set(hechos.keys).union(activosEnCurso).subtracting(claves).sorted()
        claves.append(contentsOf: restantes)

        var casos: [CasoPruebaPesada] = []
        for clave in claves {
            let hecho = hechos[clave] as? [String: Any] ?? [:]
            let entradaHist = historial[clave]
            let fijo = nombresPlanFijo[clave]
            let origen: OrigenPruebaPesada = fijo != nil ? .planFijo : .comparativa
            let nombre = limpiarTexto(hecho["nombre"] as? String)
                ?? entradaHist?.nombre
                ?? fijo?.nombre
                ?? nombreLegibleCaso(clave)
            let clase = limpiarTexto(hecho["clase"] as? String)
                ?? entradaHist?.clase
                ?? fijo?.clase
                ?? (origen == .comparativa ? "comparativa" : nil)

            let estadoBruto = activosEnCurso.contains(clave)
                ? "en_curso"
                : (limpiarTexto(hecho["estado"] as? String) ?? "pendiente")
            let estado = EstadoPruebaPesada.clasificar(estadoBruto)

            let ultimo = numeroDouble(hecho["ultimo"])
            let horaDirecta = (ultimo != nil && ultimo! > 1_000_000_000)
                ? Date(timeIntervalSince1970: ultimo!) : nil
            let hora = horaDirecta ?? entradaHist?.fecha
            let horaDesdeHistorial = horaDirecta == nil && entradaHist?.fecha != nil

            let intentos = numeroInt(hecho["intentos"]) ?? 0
            let duracionS = numeroDouble(hecho["duracion_s"]) ?? entradaHist?.duracionS
            let picoWiredGiB = numeroDouble(hecho["wired_pico_gib"]) ?? entradaHist?.picoWiredGiB
            let jobId = limpiarTexto(hecho["job_id"] as? String)
            let resumen = limpiarTexto(hecho["resumen"] as? String) ?? entradaHist?.resumen
            let motivo = limpiarTexto(hecho["motivo"] as? String) ?? entradaHist?.motivo

            casos.append(CasoPruebaPesada(
                id: clave,
                nombre: nombre,
                origen: origen,
                clase: clase,
                estado: estado,
                estadoBruto: estadoBruto,
                hora: hora,
                horaDesdeHistorial: horaDesdeHistorial,
                intentos: intentos,
                duracionS: duracionS,
                picoWiredGiB: picoWiredGiB,
                jobId: jobId,
                resumen: resumen,
                motivo: motivo
            ))
        }

        let ordenIndice = Dictionary(uniqueKeysWithValues: ordenPlanFijo.enumerated().map { ($1, $0) })
        casos.sort { a, b in
            if (a.estado == .enCurso) != (b.estado == .enCurso) { return a.estado == .enCurso }
            let ia = ordenIndice[a.id]
            let ib = ordenIndice[b.id]
            if let ia, let ib { return ia < ib }
            if ia != nil { return true }
            if ib != nil { return false }
            let ta = a.hora?.timeIntervalSince1970 ?? 0
            let tb = b.hora?.timeIntervalSince1970 ?? 0
            if ta != tb { return ta > tb }
            return a.id < b.id
        }

        return LecturaPruebasPesadas(casos: casos, enCurso: enCurso, leidoEn: ahora)
    }

    private struct EntradaHistorial {
        let fecha: Date?
        let nombre: String?
        let clase: String?
        let duracionS: Double?
        let picoWiredGiB: Double?
        let resumen: String?
        let motivo: String?
    }

    private static func parsearHistorial(_ datos: Data?) -> [String: EntradaHistorial] {
        guard let datos, let texto = String(data: datos, encoding: .utf8) else { return [:] }
        var ultimoPorCaso: [String: EntradaHistorial] = [:]
        for linea in texto.split(whereSeparator: \.isNewline) {
            let recortada = linea.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !recortada.isEmpty,
                  let crudo = recortada.data(using: .utf8),
                  let objeto = try? JSONSerialization.jsonObject(with: crudo) as? [String: Any],
                  let caso = limpiarTexto(objeto["caso"] as? String) else { continue }
            let fecha = FormatoNumeros.parsearFecha(objeto["fecha"] as? String)
            let nombre = limpiarTexto(objeto["nombre"] as? String)
            let clase = limpiarTexto(objeto["clase"] as? String)
            let duracionS = numeroDouble(objeto["duracion_s"])
            let pico = numeroDouble(objeto["wired_pico_gib"])
            let resumen = limpiarTexto(objeto["resumen"] as? String)
            let motivo = limpiarTexto(objeto["motivo"] as? String)
            ultimoPorCaso[caso] = EntradaHistorial(
                fecha: fecha, nombre: nombre, clase: clase,
                duracionS: duracionS, picoWiredGiB: pico,
                resumen: resumen, motivo: motivo
            )
        }
        return ultimoPorCaso
    }

    private static func parsearEnCurso(_ objeto: [String: Any]?) -> VentanaPruebaPesadaEnCurso? {
        guard let objeto, !objeto.isEmpty else { return nil }
        let pid = numeroInt(objeto["pid"])
        let inicioTs = numeroDouble(objeto["inicio"])
        let inicio = (inicioTs != nil && inicioTs! > 1_000_000_000)
            ? Date(timeIntervalSince1970: inicioTs!) : nil
        let casos = (objeto["casos"] as? [String]) ?? []
        let parados = (objeto["parados"] as? [String]) ?? []
        guard pid != nil || !casos.isEmpty else { return nil }
        return VentanaPruebaPesadaEnCurso(pid: pid, inicio: inicio, casos: casos, parados: parados)
    }

    private static func leerArchivoOpcional(_ nombre: String, en directorio: URL) throws -> Data? {
        let fm = FileManager.default
        let raizReal = directorio.resolvingSymlinksInPath()
        let candidato = directorio.appendingPathComponent(nombre)

        // Comprueba existencia sin seguir enlaces (lstat): detecta symlinks rotos o externos.
        guard (try? fm.attributesOfItem(atPath: candidato.path)) != nil else {
            return nil
        }

        let resuelto = candidato.resolvingSymlinksInPath()
        guard resuelto.path.hasPrefix(raizReal.path + "/"),
              resuelto.deletingLastPathComponent().path == raizReal.path else {
            throw ErrorLectorPruebasPesadas.rutaDenegada(nombre)
        }

        guard let atributos = try? fm.attributesOfItem(atPath: resuelto.path),
              (atributos[.type] as? FileAttributeType) == .typeRegular else {
            throw ErrorLectorPruebasPesadas.rutaDenegada(nombre)
        }
        if let tamano = atributos[.size] as? NSNumber, tamano.intValue > maxBytes {
            throw ErrorLectorPruebasPesadas.tamanoExcedido(nombre)
        }
        do {
            return try Data(contentsOf: resuelto)
        } catch {
            throw ErrorLectorPruebasPesadas.archivoNoLegible(nombre)
        }
    }

    private static func nombreLegibleCaso(_ clave: String) -> String {
        if clave.hasPrefix("comparativa:") {
            let modelo = String(clave.dropFirst("comparativa:".count))
            return TextosZona02d.t("motores.pruebas.comparativa-de", "\(modelo)")
        }
        return clave
    }

    private static func limpiarTexto(_ valor: String?) -> String? {
        guard let valor else { return nil }
        let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? nil : limpio
    }

    private static func numeroDouble(_ valor: Any?) -> Double? {
        if let d = valor as? Double, d.isFinite { return d }
        if let n = valor as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }

    private static func numeroInt(_ valor: Any?) -> Int? {
        if let i = valor as? Int { return i }
        if let n = valor as? NSNumber { return n.intValue }
        return nil
    }
}

// MARK: - Almacén observable

@Observable
@MainActor
final class AlmacenPruebasPesadas {
    enum Fase: Equatable {
        case cargando
        case vacio
        case listo
        case error(String)
    }

    var fase: Fase = .cargando
    var casos: [CasoPruebaPesada] = []
    var enCurso: VentanaPruebaPesadaEnCurso?
    var leidoEn: Date?

    var consulta = ""
    var filtroOrigen: OrigenPruebaPesada?
    var filtroEstado: EstadoPruebaPesada?

    private let directorio: URL

    init(directorio: URL = LectorPruebasPesadas.directorioPorDefecto) {
        self.directorio = directorio
    }

    var casosFiltrados: [CasoPruebaPesada] {
        casos.filter { $0.coincide(origen: filtroOrigen, estado: filtroEstado, consulta: consulta) }
    }

    var hayFiltrosActivos: Bool {
        filtroOrigen != nil || filtroEstado != nil
            || !consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var filtrosActivos: [FiltroActivoBrida] {
        var lista: [FiltroActivoBrida] = []
        if let filtroOrigen {
            lista.append(FiltroActivoBrida(id: "origen-\(filtroOrigen.rawValue)", titulo: filtroOrigen.titulo) { [weak self] in
                self?.filtroOrigen = nil
            })
        }
        if let filtroEstado {
            lista.append(FiltroActivoBrida(id: "estado-\(filtroEstado.rawValue)", titulo: filtroEstado.titulo) { [weak self] in
                self?.filtroEstado = nil
            })
        }
        return lista
    }

    var recuentoTexto: String {
        let filtrados = casosFiltrados.count
        let total = casos.count
        let texto = TextosZona02d.cantidad(total, uno: "motores.pruebas.caso-uno", varios: "motores.pruebas.caso-otros")
        if hayFiltrosActivos, filtrados != total {
            return TextosZona02d.t("x.recuento", FormatoNumeros.entero(filtrados), texto)
        }
        return texto
    }

    var resumenCabecera: String {
        let completados = casos.filter { $0.estado == .completado || $0.estado == .medido }.count
        let pendientes = casos.filter { $0.estado == .pendiente || $0.estado == .aplazado || $0.estado == .enCurso }.count
        let incidencias = casos.filter { $0.estado == .cancelado || $0.estado == .fallido }.count
        var partes = [TextosZona02d.cantidad(casos.count, uno: "motores.pruebas.caso-uno", varios: "motores.pruebas.caso-otros")]
        if completados > 0 { partes.append(TextosZona02d.t("motores.pruebas.con-resultado", FormatoNumeros.entero(completados))) }
        if pendientes > 0 {
            partes.append(TextosZona02d.cantidad(pendientes, uno: "estudio.cola.pendiente-uno", varios: "estudio.cola.pendiente-otros"))
        }
        if incidencias > 0 {
            partes.append(TextosZona02d.cantidad(incidencias, uno: "motores.pruebas.incidencia-uno", varios: "motores.pruebas.incidencia-otros"))
        }
        if let leidoEn {
            let fecha = ArgumentosCaptura.congelar() ? ArgumentosCaptura.fechaCongelada : leidoEn
            partes.append(TextosZona02d.t("motores.pruebas.leido", FormatoNumeros.fecha(fecha)))
        }
        return partes.joined(separator: " · ")
    }

    func recuento(origen: OrigenPruebaPesada) -> Int {
        casos.filter { $0.origen == origen }.count
    }

    func recuento(estado: EstadoPruebaPesada) -> Int {
        casos.filter { $0.estado == estado }.count
    }

    func limpiarFiltros() {
        consulta = ""
        filtroOrigen = nil
        filtroEstado = nil
    }

    func cargar() async {
        if casos.isEmpty { fase = .cargando }
        let ruta = directorio
        do {
            let lectura = try await Task.detached(priority: .userInitiated) {
                try LectorPruebasPesadas.cargar(desde: ruta)
            }.value
            casos = lectura.casos
            enCurso = lectura.enCurso
            leidoEn = lectura.leidoEn
            fase = lectura.casos.isEmpty ? .vacio : .listo
        } catch {
            let mensaje = error.localizedDescription
            fase = .error(mensaje.isEmpty ? TextosZona02d.t("motores.pruebas.error-lectura-estado") : mensaje)
        }
    }
}

// MARK: - Barra de filtros contraíble en zona fija

struct BarraFiltrosPruebasPesadas: View {
    @Bindable var almacen: AlmacenPruebasPesadas
    @Binding var plegada: Bool
    @State private var vistaFija: ModoVistaBrida = .lista

    private var estadosPresentes: [EstadoPruebaPesada] {
        EstadoPruebaPesada.allCases.filter { almacen.recuento(estado: $0) > 0 }
    }

    var body: some View {
        BarraFiltrosBrida(
            consulta: $almacen.consulta,
            indicacion: TextosZona02d.t("motores.pruebas.filtrar"),
            seccion: TextosZona02d.t("motores.vista-pruebas-pesadas"),
            activos: almacen.filtrosActivos,
            vista: $vistaFija,
            recuento: almacen.recuentoTexto,
            plegada: $plegada,
            mostrarBusqueda: true,
            mostrarVista: false,
            limpiar: { almacen.limpiarFiltros() },
            orden: { EmptyView() },
            filtros: {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02d.t("comun.origen"))
                    ForEach(OrigenPruebaPesada.allCases, id: \.self) { origen in
                        FiltroOpcionBrida(
                            titulo: origen.titulo,
                            recuento: almacen.recuento(origen: origen),
                            elegida: almacen.filtroOrigen == origen
                        ) {
                            almacen.filtroOrigen = almacen.filtroOrigen == origen ? nil : origen
                        }
                    }
                    if !estadosPresentes.isEmpty {
                        ReglaBrida()
                        EtiquetaBrida(TextosZona02d.t("harness.columna-estado"))
                        ForEach(estadosPresentes, id: \.self) { estado in
                            FiltroOpcionBrida(
                                titulo: estado.titulo,
                                recuento: almacen.recuento(estado: estado),
                                elegida: almacen.filtroEstado == estado
                            ) {
                                almacen.filtroEstado = almacen.filtroEstado == estado ? nil : estado
                            }
                        }
                    }
                }
            }
        )
    }
}

// MARK: - Vista principal de la pestaña

struct VistaPruebasPesadas: View {
    let almacen: AlmacenPruebasPesadas
    var nombres: [String: String] = [:]
    @State private var abiertos: Set<String> = []
    @State private var ancho: CGFloat = 1000

    private nonisolated enum Columna: Hashable, Sendable { case caso, estado, resultado, hora }

    private var columnas: [ColumnaTabla<Columna>] {
        let anchoHora: CGFloat = ancho >= 1000 ? 128 : 116
        return [
            ColumnaTabla(.caso, TextosZona02d.t("motores.pruebas.columna-caso"), ancho: .flexible(minimo: 220), alineacion: .inicio),
            ColumnaTabla(.estado, TextosZona02d.t("harness.columna-estado"), ancho: .fijo(118), alineacion: .inicio),
            ColumnaTabla(.resultado, TextosZona02d.t("comun.resultado"), ancho: .flexible(minimo: 240), alineacion: .inicio),
            ColumnaTabla(.hora, TextosZona02d.t("motores.pruebas.columna-hora"), ancho: .fijo(anchoHora), alineacion: .fin),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            if let enCurso = almacen.enCurso {
                bandaEnCurso(enCurso)
            }
            switch almacen.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02d.t("motores.pruebas.cargando-seccion"))
            case let .error(mensaje):
                EstadoSinDatos(
                    titulo: TextosZona02d.t("motores.pruebas.error-titulo"),
                    causa: ErrorLegible.legible(mensaje),
                    esError: true
                ) {
                    Task { await almacen.cargar() }
                }
            case .vacio:
                EstadoSinDatos(
                    titulo: TextosZona02d.t("motores.pruebas.vacio-titulo"),
                    causa: TextosZona02d.t("motores.pruebas.vacio-causa"),
                    esError: false,
                    accion: TextosZona02d.t("x.navegador.recargar")
                ) {
                    Task { await almacen.cargar() }
                }
            case .listo:
                if almacen.casosFiltrados.isEmpty {
                    EstadoSinDatos(
                        titulo: TextosZona02d.t("motores.pruebas.sin-coincidencias-titulo"),
                        causa: TextosZona02d.t("motores.pruebas.sin-coincidencias-causa"),
                        esError: false,
                        accion: TextosZona02d.t("explorador.quitar-filtros")
                    ) {
                        almacen.limpiarFiltros()
                    }
                } else {
                    tablaCasos
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
    }

    private func bandaEnCurso(_ ventana: VentanaPruebaPesadaEnCurso) -> some View {
        PanelBrida(
            titulo: TextosZona02d.t("motores.pruebas.ventana-titulo"),
            detalle: ventana.inicio.map { TextosZona02d.t("motores.pruebas.ventana-iniciada", "\(FormatoNumeros.fecha($0))") } ?? TextosZona02d.t("motores.pruebas.ventana-segundo-plano")
        ) {
            HStack(spacing: Estilo.espacioGrupo) {
                InsigniaBrida(TextosZona02d.t("motores.pruebas.en-curso"), tono: .trabajando)
                Text(ventana.casos.isEmpty ? TextosZona02d.t("motores.pruebas.preparando-pendientes") : TextosZona02d.t("motores.pruebas.casos", "\(ventana.casos.joined(separator: ", "))"))
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoCuerpo)
                Spacer(minLength: 0)
            }
        }
    }

    private var tablaCasos: some View {
        PanelBrida(
            titulo: TextosZona02d.t("motores.pruebas.titulo-tabla"),
            detalle: almacen.resumenCabecera,
            nota: TextosZona02d.t("motores.pruebas.nota-tabla")
        ) {
            VStack(spacing: 0) {
                CabeceraTablaBrida(tabla: "pruebas-pesadas", columnas: columnas)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ReglaBrida()
                    ForEach(almacen.casosFiltrados) { caso in
                        contenidoFila(caso)
                        ReglaBrida()
                    }
                }
            }
            .espacioTablaBrida("pruebas-pesadas")
        }
    }

    @ViewBuilder
    private func contenidoFila(_ caso: CasoPruebaPesada) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            filaCaso(caso)
            if abiertos.contains(caso.id) {
                detalleCaso(caso)
            }
        }
    }

    private func filaCaso(_ caso: CasoPruebaPesada) -> some View {
        let abierta = abiertos.contains(caso.id)
        let cols = columnas
        let titulo = caso.tituloPresentado(nombres: nombres)
        return Button {
            if abierta { abiertos.remove(caso.id) } else { abiertos.insert(caso.id) }
        } label: {
            FilaTablaBrida(tabla: "pruebas-pesadas", columnas: cols) { columna in
                celda(caso, titulo: titulo, columna: columna.clave, abierta: abierta).medirContenidoTabla()
            }
            .contentShape(Rectangle())
            .environment(\.identidadFilaTabla, caso.id)
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityLabel(TextosZona02d.t("motores.pruebas.fila-accesible", "\(titulo)", caso.estadoTitulo, "\(caso.horaTexto)", "\(caso.resultadoTexto)"))
        .accessibilityHint(abierta ? TextosZona02d.t("motores.inventario.pulsa-ocultar") : TextosZona02d.t("motores.pruebas.pulsa-mostrar"))
    }

    @ViewBuilder
    private func celda(_ caso: CasoPruebaPesada, titulo: String, columna: Columna, abierta: Bool) -> some View {
        switch columna {
        case .caso:
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(abierta ? .desplegableAbierto : .desplegableCerrado)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titulo)
                        .font(Estilo.mono(13))
                        .foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tooltipBrida(titulo)
                    Text(caso.origen.titulo)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tooltipBrida(caso.origen.titulo)
                }
            }
        case .estado:
            if let tono = caso.estadoTono {
                InsigniaBrida(caso.estadoTitulo, tono: tono)
            } else {
                Text(caso.estadoTitulo)
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            }
        case .hora:
            VStack(alignment: .trailing, spacing: 2) {
                Text(caso.horaTexto)
                    .font(Estilo.procedencia)
                    .foregroundStyle(caso.hora == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
                    .monospacedDigit()
                    .lineLimit(1)
                    .tooltipBrida(caso.horaDesdeHistorial ? TextosZona02d.t("motores.pruebas.ultima-en-historial") : caso.horaTexto)
                if caso.horaDesdeHistorial {
                    Text(TextosZona02d.t("motores.pruebas.ultimo-intento"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                        .tooltipBrida(TextosZona02d.t("motores.pruebas.ultimo-intento-tooltip"))
                }
            }
        case .resultado:
            Text(caso.resultadoTexto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2)
                .truncationMode(.tail)
                .tooltipBrida(caso.resultadoTexto)
        }
    }

    private func detalleCaso(_ caso: CasoPruebaPesada) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            FilaClaveValor(TextosZona02d.t("motores.pruebas.clave"), caso.id, anchoClave: Estilo.anchoClaveMedia)
                .tooltipBrida(caso.jobId.map { TextosZona02d.t("historial.referencia", "\($0)") })
            FilaClaveValor(TextosZona02d.t("comun.origen"), "\(caso.origen.titulo) · \(caso.claseLegible)", anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(TextosZona02d.t("harness.columna-estado"), caso.estadoTitulo, anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(TextosZona02d.t("motores.pruebas.columna-hora"), caso.horaTexto, anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(TextosZona02d.t("motores.pruebas.intentos"), FormatoNumeros.entero(caso.intentos), anchoClave: Estilo.anchoClaveMedia)
            if let duracion = caso.duracionTexto {
                FilaClaveValor(TextosZona02d.t("comun.duracion"), duracion, anchoClave: Estilo.anchoClaveMedia)
            }
            if let pico = caso.picoWiredGiB, pico > 0 {
                FilaClaveValor(TextosZona02d.t("motores.pruebas.pico-cableado"), FormatoNumeros.gib(pico), anchoClave: Estilo.anchoClaveMedia)
            }
            if let nota = caso.notaPrincipal.map(CasoPruebaPesada.legible) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    EtiquetaBrida(TextosZona02d.t("motores.pruebas.detalle-resultado"))
                    Text(nota)
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .seleccionBrida()
                        .frame(maxWidth: 640, alignment: .leading)
                }
                .padding(.top, Estilo.espacioMicro)
            }
        }
        .padding(.leading, 20)
        .padding(.bottom, Estilo.espacioGrupo)
    }
}
