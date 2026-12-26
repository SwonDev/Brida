//
//  InventarioAlmacenamientos.swift — almacenamientos conectados y origen de modelos y motores
//
//  Lee `almacenamientos.json`, que escribe el vigilante en cada pasada. Lo usan la barra y la app.
//  La lectura es tolerante: una entrada incompleta, un tipo o un papel desconocidos se omiten sin
//  tumbar el resto. Solo el archivo entero ilegible es un error. Sin archivo, quien lo consume se
//  comporta como antes.
//

import Foundation

/// Un almacenamiento conectado ahora mismo (lo desconectado no figura en el archivo).
public struct AlmacenamientoConectado: Sendable, Equatable, Identifiable {
    public enum Tipo: String, Sendable, Equatable {
        case interno, externo, red
    }

    public enum Papel: Sendable, Hashable {
        case troncal
        case biblioteca(TipoBiblioteca)
        case modelosMac
        case sistema
        /// Montado, pero su identidad no se pudo verificar: se ve, no se usa.
        case sinVerificar

        init?(_ texto: String) {
            switch texto {
            case "troncal": self = .troncal
            case "modelos_mac": self = .modelosMac
            case "sistema": self = .sistema
            case "sin_verificar": self = .sinVerificar
            default:
                guard texto.hasPrefix("biblioteca:"),
                      let tipo = TipoBiblioteca(rawValue: String(texto.dropFirst("biblioteca:".count)))
                else { return nil }
                self = .biblioteca(tipo)
            }
        }

        /// Papel visible: «principal», «modelos del Mac», el tipo de biblioteca o «sistema».
        public var texto: String {
            switch self {
            case .troncal: TextosBrida.texto("core.almacen.papel.principal", respaldo: "principal")
            case .modelosMac: TextosBrida.texto("core.almacen.papel.modelos-mac", respaldo: "modelos del Mac")
            case .sistema: TextosBrida.texto("core.almacen.papel.sistema", respaldo: "sistema")
            case .sinVerificar: TextosBrida.texto("core.almacen.papel.sin-verificar", respaldo: "conectado · sin verificar")
            case .biblioteca(let tipo): tipo.nombreVisible.lowercased()
            }
        }
    }

    public let id: String
    public let nombre: String
    public let tipo: Tipo
    public let detalle: String?
    public let ruta: String
    public let papeles: [Papel]
    public let libreBytes: Int64
    public let totalBytes: Int64

    public init(id: String, nombre: String, tipo: Tipo, detalle: String?, ruta: String,
                papeles: [Papel], libreBytes: Int64, totalBytes: Int64) {
        self.id = id
        self.nombre = nombre
        self.tipo = tipo
        self.detalle = detalle
        self.ruta = ruta
        self.papeles = papeles
        self.libreBytes = libreBytes
        self.totalBytes = totalBytes
    }

    public var esTroncal: Bool { papeles.contains(.troncal) }
    public var sinVerificar: Bool { papeles.contains(.sinVerificar) }

    /// `true` si es el troncal configurado: por papel o, sin él, por identificador o ruta.
    public func esTroncal(de troncal: NombreAlmacenamiento) -> Bool {
        if esTroncal { return true }
        if let id = troncal.idTroncal, IdentificadorVolumen.mismo(self.id, id) { return true }
        if let ruta = troncal.rutaTroncal, ruta == self.ruta { return true }
        return false
    }

    /// «interno», «externo», «red · 192.0.2.2» o «red». No se inventa el dueño del equipo remoto.
    public var tipoLegible: String {
        switch tipo {
        case .interno: return TextosBrida.texto("core.almacen.tipo.interno", respaldo: "interno")
        case .externo: return TextosBrida.texto("core.almacen.tipo.externo", respaldo: "externo")
        case .red:
            let red = TextosBrida.texto("core.almacen.tipo.red", respaldo: "red")
            guard let detalle, !detalle.isEmpty else { return red }
            return "\(red) · \(detalle)"
        }
    }

    /// Papeles visibles unidos con « · », o `nil` si no tiene ninguno conocido.
    public var papelesTexto: String? {
        let textos = papeles.map(\.texto)
        return textos.isEmpty ? nil : textos.joined(separator: " · ")
    }

    /// Fracción 0…1 ocupada. Sin total no hay fracción.
    public var fraccionOcupada: Double {
        EspacioDisco.fraccionOcupada(libre: Double(libreBytes), total: Double(totalBytes))
    }

    /// Nombre visible. El troncal sale de `NombreAlmacenamiento`, la fuente única de su nombre.
    public func nombreVisible(troncal: NombreAlmacenamiento) -> String {
        if esTroncal(de: troncal), let nombre = troncal.nombreTroncal { return nombre }
        return nombre
    }
}

/// De qué almacenamiento sale un modelo o un motor.
public struct OrigenAlmacenamiento: Sendable, Equatable {
    public let almacenamiento: String
    public let ruta: String?
}

public struct InventarioAlmacenamientos: Sendable, Equatable {
    public static let nombreArchivo = "almacenamientos.json"

    public enum ErrorLectura: Error, Equatable {
        case formatoNoValido
        /// El archivo está en un volumen de red cuyo host no responde: no se abre.
        case inaccesible
    }

    public let fecha: Date?
    public let almacenamientos: [AlmacenamientoConectado]
    public let modelos: [String: OrigenAlmacenamiento]
    public let motores: [String: OrigenAlmacenamiento]

    public init(fecha: Date? = nil, almacenamientos: [AlmacenamientoConectado],
                modelos: [String: OrigenAlmacenamiento] = [:],
                motores: [String: OrigenAlmacenamiento] = [:]) {
        self.fecha = fecha
        self.almacenamientos = almacenamientos
        self.modelos = modelos
        self.motores = motores
    }

    /// Los mismos discos con el espacio que tienen ahora: el archivo guarda el de la última vuelta del vigilante.
    public func alDia(montajes: [EntradaMontaje] = AccesoMontajes.compartido.entradas()) -> InventarioAlmacenamientos {
        InventarioAlmacenamientos(fecha: fecha, almacenamientos: almacenamientos.map { disco in
            guard let espacio = EspacioDisco.ahora(en: disco.ruta, montajes: montajes) else { return disco }
            return AlmacenamientoConectado(
                id: disco.id, nombre: disco.nombre, tipo: disco.tipo, detalle: disco.detalle, ruta: disco.ruta,
                papeles: disco.papeles, libreBytes: espacio.libreBytes, totalBytes: espacio.totalBytes)
        }, modelos: modelos, motores: motores)
    }

    /// Decodifica el contrato. Lanza solo si el archivo no es un objeto JSON con la lista.
    public static func decodificar(_ datos: Data) throws -> InventarioAlmacenamientos {
        guard let raiz = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
              let lista = raiz["almacenamientos"] as? [Any] else { throw ErrorLectura.formatoNoValido }
        var vistos = Set<String>()
        let almacenamientos = lista.compactMap { valor -> AlmacenamientoConectado? in
            guard let d = valor as? [String: Any],
                  let id = texto(d["id"]), !id.isEmpty, vistos.insert(claveUnica(id)).inserted,
                  let nombre = texto(d["nombre"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !nombre.isEmpty,
                  let tipo = texto(d["tipo"]).flatMap(AlmacenamientoConectado.Tipo.init(rawValue:)),
                  let ruta = texto(d["ruta"]), ruta.hasPrefix("/"),
                  let libre = entero(d["libre_bytes"]), let total = entero(d["total_bytes"]),
                  libre >= 0, total >= 0
            else { return nil }
            var papeles: [AlmacenamientoConectado.Papel] = []
            for papel in (d["papeles"] as? [Any] ?? []).compactMap({ texto($0) })
            .compactMap(AlmacenamientoConectado.Papel.init) where !papeles.contains(papel) {
                papeles.append(papel)
            }
            return AlmacenamientoConectado(
                id: id, nombre: nombre, tipo: tipo,
                detalle: texto(d["detalle"]).flatMap { $0.isEmpty ? nil : $0 },
                ruta: URL(fileURLWithPath: ruta).standardizedFileURL.path,
                papeles: papeles, libreBytes: min(libre, total > 0 ? total : libre), totalBytes: total)
        }
        return InventarioAlmacenamientos(
            fecha: texto(raiz["fecha"]).flatMap(FormatoNumeros.parsearFecha),
            almacenamientos: almacenamientos,
            modelos: origenes(raiz["modelos"]),
            motores: origenes(raiz["motores"]))
    }

    /// Lectura desde disco. `nil` si el archivo no existe (el backend aún no lo escribe).
    public static func leer(_ url: URL) throws -> InventarioAlmacenamientos? {
        // Leer el inventario es un uso real del almacenamiento: autoriza su destino de red (solo en producción;
        // una copia de prueba sin opt-in sigue bloqueada y aquí falla cerrada).
        AccesoMontajes.compartido.autorizar(ruta: url.path)
        guard AccesoMontajes.compartido.rutaAccesible(url.path) else { throw ErrorLectura.inaccesible }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decodificar(Data(contentsOf: url))
    }

    /// El almacenamiento con ese identificador (los `red:` se comparan en su forma canónica).
    public func almacenamiento(id: String) -> AlmacenamientoConectado? {
        almacenamientos.first { $0.id == id } ?? almacenamientos.first { IdentificadorVolumen.mismo($0.id, id) }
    }

    /// El almacenamiento que contiene `ruta`: el de punto de montaje más largo que la contiene entera
    /// (por componentes: un montaje no contiene rutas de montaje con nombre parecido).
    public func almacenamiento(paraRuta ruta: String) -> AlmacenamientoConectado? {
        guard ruta.hasPrefix("/") else { return nil }
        let destino = URL(fileURLWithPath: ruta).standardizedFileURL.path
        return almacenamientos
            .filter { almacenamiento in
                almacenamiento.ruta == "/" || destino == almacenamiento.ruta
                    || destino.hasPrefix(almacenamiento.ruta + "/")
            }
            .max { $0.ruta.count < $1.ruta.count }
    }

    /// «Desde Disco del Mac · motor en Disco del Mac». Omite lo que no se sabe; `nil` si no sabe nada.
    public func lineaOrigen(modelo: String, motor: String?, troncal: NombreAlmacenamiento) -> String? {
        var partes: [String] = []
        if let origen = modelos[modelo], let almacenamiento = almacenamiento(id: origen.almacenamiento) {
            partes.append(TextosBrida.texto("core.almacen.origen.modelo", respaldo: "Desde %@",
                                            argumentos: [almacenamiento.nombreVisible(troncal: troncal)]))
        }
        if let motor, let origen = motores[motor], let almacenamiento = almacenamiento(id: origen.almacenamiento) {
            let nombre = almacenamiento.nombreVisible(troncal: troncal)
            partes.append(partes.isEmpty
                ? TextosBrida.texto("core.almacen.origen.solo-motor", respaldo: "Motor en %@", argumentos: [nombre])
                : TextosBrida.texto("core.almacen.origen.motor", respaldo: "motor en %@", argumentos: [nombre]))
        }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    /// El almacenamiento conectado que corresponde a `ruta`. En `/Volumes` exige su punto de montaje exacto: el
    /// disco interno («/») no cubre un `/Volumes/<x>` desconectado. Cualquier otra ruta es del disco de este Mac.
    public func almacenamiento(montadoEn ruta: String) -> AlmacenamientoConectado? {
        guard ruta.hasPrefix("/") else { return nil }
        var destino = URL(fileURLWithPath: ruta).standardizedFileURL.path
        if !destino.hasPrefix("/Volumes/") { destino = "/" }
        return almacenamientos.first { $0.ruta == destino }
    }

    /// `true` si el principal configurado figura entre los conectados (también montado sin verificar) o es el disco
    /// de este Mac, que nunca se desconecta aunque la lista guardada sea anterior a elegirlo.
    public func troncalConectado(_ troncal: NombreAlmacenamiento) -> Bool {
        troncal.estaEnEsteMac || almacenamientos.contains { $0.esTroncal(de: troncal) }
    }

    /// `false` si `ruta` está bajo `/Volumes` y ningún almacenamiento conectado distinto del disco
    /// interno la contiene. Solo texto: no toca la ruta.
    public func rutaConectada(_ ruta: String) -> Bool {
        let destino = URL(fileURLWithPath: ruta).standardizedFileURL.path
        guard destino.hasPrefix("/Volumes/") else { return true }
        return almacenamientos.contains {
            $0.ruta != "/" && (destino == $0.ruta || destino.hasPrefix($0.ruta + "/"))
        }
    }

    /// «1 conectado» o «N conectados».
    public var conteoTexto: String {
        almacenamientos.count == 1
            ? TextosBrida.texto("core.almacen.conteo.uno", respaldo: "1 conectado")
            : TextosBrida.texto("core.almacen.conteo.varios", respaldo: "%@ conectados",
                                argumentos: [FormatoNumeros.entero(almacenamientos.count)])
    }

    private static func origenes(_ valor: Any?) -> [String: OrigenAlmacenamiento] {
        guard let d = valor as? [String: Any] else { return [:] }
        var resultado: [String: OrigenAlmacenamiento] = [:]
        for (clave, valor) in d {
            guard let entrada = valor as? [String: Any],
                  let almacenamiento = texto(entrada["almacenamiento"]), !almacenamiento.isEmpty else { continue }
            resultado[clave] = OrigenAlmacenamiento(almacenamiento: almacenamiento, ruta: texto(entrada["ruta"]))
        }
        return resultado
    }

    private static func texto(_ valor: Any?) -> String? { valor as? String }

    /// Clave de deduplicación: un `red:` en su forma canónica (el backend puede emitir la literal) y un
    /// UUID sin distinguir mayúsculas. Se conserva la primera entrada.
    private static func claveUnica(_ id: String) -> String {
        id.hasPrefix("red:") ? (IdentificadorVolumen.canonico(id) ?? id) : id.uppercased()
    }

    private static func entero(_ valor: Any?) -> Int64? {
        guard let numero = valor as? NSNumber, CFGetTypeID(numero) != CFBooleanGetTypeID() else { return nil }
        let doble = numero.doubleValue
        guard doble.isFinite, doble >= 0, doble < 9.2e18 else { return nil }
        return Int64(doble)
    }
}

/// Estado de la lectura de `almacenamientos.json` en la app.
public enum LecturaAlmacenamientos: Sendable, Equatable {
    /// Todavía no se ha leído: la vista muestra la carga.
    case cargando
    /// El backend aún no escribe el archivo: se muestra lo de antes, sin aviso.
    case ausente
    case error(String)
    case lista(InventarioAlmacenamientos)

    /// Resultado de una lectura con el lector local.
    public static func leer(con lector: any LectorArchivosLocales) -> LecturaAlmacenamientos {
        do {
            guard let inventario = try lector.almacenamientos() else { return .ausente }
            return .lista(inventario.alDia())
        } catch {
            return .error(TextosBrida.texto("core.almacen.error-lista",
                                            respaldo: "No se pudo leer la lista de almacenamientos conectados."))
        }
    }

    /// El inventario si se leyó bien.
    public var inventario: InventarioAlmacenamientos? {
        if case let .lista(inventario) = self { return inventario }
        return nil
    }
}

/// Si se dibujan los datos guardados de un volumen (desglose, mapa, carpetas, cifras de disco).
/// Lo desconectado no aparece: con `almacenamientos.json` leído, los datos de un volumen que no
/// figura entre los conectados se sustituyen por un aviso. Sin el archivo, todo sigue como antes.
public enum VisibilidadDatosVolumen: Sendable, Equatable {
    case mostrar(nombre: String?)
    /// Montado, pero su identidad no se pudo verificar: los datos se ven y no se ofrece limpiar.
    case sinVerificar(nombre: String)
    case desconectado(aviso: String)

    public static func decidir(
        rutaVolumen: String?, inventario: InventarioAlmacenamientos?, troncal: NombreAlmacenamiento
    ) -> VisibilidadDatosVolumen {
        guard let inventario else { return .mostrar(nombre: nil) }
        if let rutaVolumen, let conectado = inventario.almacenamiento(montadoEn: rutaVolumen) {
            let nombre = conectado.nombreVisible(troncal: troncal)
            return conectado.sinVerificar ? .sinVerificar(nombre: nombre) : .mostrar(nombre: nombre)
        }
        // El disco de este Mac solo figura en la lista si guarda modelos: recién elegido no falta, está vacío.
        if let rutaVolumen, rutaVolumen.hasPrefix("/"), inventario.rutaConectada(rutaVolumen) {
            return .mostrar(nombre: nil)
        }
        return .desconectado(aviso: avisoDesconectado(inventario: inventario, troncal: troncal))
    }

    /// Texto del aviso cuando lo guardado es de un volumen ausente. Solo nombra al principal si
    /// está configurado y desconectado; si está conectado, no se dice que falte.
    public static func avisoDesconectado(inventario: InventarioAlmacenamientos, troncal: NombreAlmacenamiento) -> String {
        if let nombre = troncal.nombreTroncal, !inventario.troncalConectado(troncal) {
            return TextosBrida.texto("core.almacen.aviso.principal-ausente",
                                     respaldo: "%@ no está conectado: su inventario aparece al conectarlo.",
                                     argumentos: [nombre])
        }
        if let nombre = troncal.nombreTroncal {
            return TextosBrida.texto(
                "core.almacen.aviso.otro-ausente-con-principal",
                respaldo: "Lo guardado es de un disco que no está conectado. Los modelos de %@ aparecerán en un momento.",
                argumentos: [nombre])
        }
        return TextosBrida.texto("core.almacen.aviso.otro-ausente",
                                 respaldo: "Lo guardado es de un disco que no está conectado.")
    }

    public var seMuestra: Bool {
        if case .desconectado = self { return false }
        return true
    }

    /// La limpieza (destructiva) solo se ofrece sobre un volumen conectado y verificado.
    public var permiteLimpieza: Bool {
        if case .mostrar = self { return true }
        return false
    }
}
