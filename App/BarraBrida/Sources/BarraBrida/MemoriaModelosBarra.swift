//
//  MemoriaModelosBarra.swift — la memoria que de verdad ocupan los modelos
//
//  llama.cpp mapea el GGUF desde el disco y Metal fija esas páginas sin cargarlas al proceso: su
//  huella puede decir 0,6 GiB con 5,6 GiB de pesos en la RAM. Aquí se suman las dos partes, los pesos
//  de un mismo archivo una sola vez aunque lo abran varios servidores, y se miran también los programas
//  con un modelo dentro que no abrió Brida.
//

import GestorModelosCore
import Darwin
import Foundation

/// Programa con un modelo dentro que no es un modelo de Brida. Se cuenta, pero no se puede cerrar desde aquí.
public struct ExternoBarra: Identifiable, Sendable, Equatable {
    public enum Aplicacion: Sendable, Hashable {
        case ollama, lmStudio, brida, otra(String)

        public var nombre: String {
            switch self {
            case .ollama: "Ollama"
            case .lmStudio: "LM Studio"
            case .brida: TextosZona02e.t("barra.memoria.creando")
            case let .otra(nombre): nombre
            }
        }

        /// A qué aplicación pertenece un ejecutable, por su ruta. Nil si no es de ninguna.
        static func de(ejecutable ruta: String) -> Aplicacion? {
            let minuscula = ruta.lowercased()
            if minuscula.contains("/ollama.app/") || minuscula.hasSuffix("/ollama")
                || minuscula.contains("/lib/ollama/") { return .ollama }
            if minuscula.contains("/lm studio.app/") || minuscula.contains("/.lmstudio/") { return .lmStudio }
            return nil
        }
    }

    public let aplicacion: Aplicacion
    public let pids: [Int32]
    var ayuda: String {
        aplicacion == .brida ? TextosZona02e.t("barra.memoria.creando-ayuda")
            : TextosZona02e.t("barra.memoria-modelos-barra.cierra-desde", nombre)
    }

    /// La app que lo lleva dentro, su motor o el guion que ejecuta. De la orden no sale nada más: la escribió otro.
    static func nombre(ejecutable: String, motor: String?, argumentos: [String]) -> String {
        let archivo = { (ruta: String) in ruta.split(separator: "/").last.map(String.init) ?? ruta }
        if let app = RepartoProgramasMemoria.app(de: ejecutable) { return archivo(app).replacing(".app", with: "") }
        if let motor { return motor }
        let programa = archivo(ejecutable)
        guard programa.lowercased().hasPrefix("python"), let guion = argumentos.dropFirst().first(where: { $0 != "-m" }),
              !guion.hasPrefix("-") else { return programa }
        return archivo(guion)
    }

    /// Nil si algún proceso con un modelo cargado no se dejó medir.
    public let ramGib: Double?
    /// Lo que sí se midió cuando falta alguna parte.
    public var minimoGib: Double? = nil
    public var id: String { nombre }
    public var nombre: String { aplicacion.nombre }
}

/// Un proceso de uno de esos programas, tal como lo da el sistema.
public struct ProcesoExternoBarra: Sendable, Equatable {
    public let pid: Int32
    public let aplicacion: ExternoBarra.Aplicacion
    /// `ollama runner`: el proceso que lleva el modelo, aunque su memoria no se pueda leer.
    public let llevaModelo: Bool

    public init(pid: Int32, aplicacion: ExternoBarra.Aplicacion, llevaModelo: Bool) {
        self.pid = pid
        self.aplicacion = aplicacion
        self.llevaModelo = llevaModelo
    }
}

/// Suma la memoria de una pasada sin contar dos veces un proceso ni un archivo de pesos.
struct CuentaMemoriaBarra {
    /// Desde aquí un proceso de Ollama o LM Studio cuenta aunque no mapee pesos: los motores MLX los
    /// copian a su propia memoria. Por debajo son la ventana o el servicio en reposo. Es el mismo
    /// mínimo con el que el servicio cuenta un programa ajeno (0,5 GB).
    static let minimoExternoGib = 0.5

    /// Motores de Brida que pueden servir un GGUF mapeado desde un hijo. El catálogo no dice si lo mapean: sin
    /// poder leerlo, falta el dato. El backend usa la misma lista (`MOTORES_MAPEAN_EN_EL_ARBOL`).
    static let mapeanEnElArbol: Set<String> = ["magnitude", "ollama"]

    let procesos: any ProcesosBarra
    private(set) var pidsContados: Set<Int32> = []
    private var pesosContados: Set<String> = []
    /// Lo que ocupa cada servidor, con sus pesos: la fila del servidor dice lo mismo que la del modelo.
    private(set) var porServidor: [Int32: Double] = [:]

    init(procesos: any ProcesosBarra) {
        self.procesos = procesos
    }

    /// Memoria de un modelo servido por `pids`. Nil si falta alguna parte: un dato que no se pudo leer
    /// no se suma como cero.
    mutating func modelo(_ spec: SpecBarra, pids: [Int32?]) -> Double? {
        guard !pids.isEmpty else { return nil }
        var suma = 0.0
        var completa = true
        var pesosDeFicha = false
        for posible in pids {
            guard let pid = posible, let huella = procesos.huellaGib(pid, motor: spec.motorActual) else {
                completa = false
                continue
            }
            let arbol = procesos.arbol(pid)
            pidsContados.formUnion(arbol)
            suma += huella
            let suyos = pesosMapeados(arbol)
            porServidor[pid] = MemoriaBarra.redondear(
                huella + Self.gib(suyos ?? [:]) + (suyos == nil && spec.mapeaPesos ? spec.pesosGib ?? 0 : 0), 1)
            if let suyos {
                suma += contarNuevos(suyos)
            } else if spec.mapeaPesos, !pesosDeFicha {
                // El sistema no deja leer lo que mapea: vale lo que pesa el archivo, una vez por modelo.
                pesosDeFicha = true
                if let declarados = spec.pesosGib { suma += declarados } else { completa = false }
            } else if Self.mapeanEnElArbol.contains(spec.motorActual ?? "") {
                completa = false
            }
        }
        return completa ? MemoriaBarra.redondear(suma, 1) : nil
    }

    /// Procesos que ya se cuentan en otra fila, con todo lo que han arrancado.
    mutating func contar(_ pids: [Int32]) {
        for pid in pids { pidsContados.formUnion(procesos.arbol(pid)) }
    }

    /// Un proceso suelto: su huella de ahora más los pesos que mapea. Si no se dejan leer, la huella es solo un mínimo. La
    /// memoria que anotó el vigilante ya lleva esos pesos dentro: vale solo si ahora no se puede medir, y sin sumarle nada.
    mutating func suelto(_ suelto: SueltoBarra) -> SueltoBarra {
        pidsContados.insert(suelto.pid)
        guard let huella = procesos.huellaPropiaGib(suelto.pid) else { return suelto }
        guard let mapeados = pesosMapeados([suelto.pid]) else {
            return suelto.con(ramGib: nil, minimoGib: huella)
        }
        return suelto.con(ramGib: MemoriaBarra.redondear(huella + contarNuevos(mapeados), 1))
    }

    /// Los programas que no son modelos de Brida, una fila por cada uno. Va al final: lo ya contado como modelo o como suelto
    /// no se repite.
    mutating func externos() -> [ExternoBarra] {
        var filas: [ExternoBarra.Aplicacion: (pids: [Int32], suma: Double, completa: Bool)] = [:]
        let abiertos = procesos.externos().sorted { $0.pid < $1.pid }
        for proceso in abiertos
        where !pidsContados.contains(proceso.pid) {
            let huella = procesos.huellaPropiaGib(proceso.pid)
            let mapeados = pesosMapeados([proceso.pid])
            let pesos = contarNuevos(mapeados ?? [:])
            // LM Studio no dice qué proceso lleva el modelo: si no se deja leer, puede ser ese.
            let puedeLlevarlo = proceso.llevaModelo || proceso.aplicacion == .lmStudio && mapeados == nil
            guard puedeLlevarlo || pesos > 0 || (huella ?? 0) >= Self.minimoExternoGib else { continue }
            pidsContados.insert(proceso.pid)
            var fila = filas[proceso.aplicacion] ?? ([], 0, true)
            fila.pids.append(proceso.pid)
            fila.suma += (huella ?? 0) + pesos
            fila.completa = fila.completa && huella != nil && mapeados != nil
            filas[proceso.aplicacion] = fila
        }
        // La ventana y los auxiliares de una aplicación que ya tiene su fila no son otro programa.
        pidsContados.formUnion(abiertos.filter { filas[$0.aplicacion] != nil }.map(\.pid))
        return filas.map { aplicacion, fila in
            let suma = MemoriaBarra.redondear(fila.suma, 1)
            return ExternoBarra(aplicacion: aplicacion, pids: fila.pids, ramGib: fila.completa ? suma : nil,
                                minimoGib: fila.completa || suma == 0 ? nil : suma)
        }.sorted { ($1.ramGib ?? $1.minimoGib ?? 0, $0.nombre) < ($0.ramGib ?? $0.minimoGib ?? 0, $1.nombre) }
    }

    /// Bytes por archivo de pesos en esos procesos. Nil si no aparece ninguno y alguno no se dejó leer.
    private func pesosMapeados(_ pids: Set<Int32>) -> [String: UInt64]? {
        let mapas = pids.map { procesos.pesosMapeados($0) }
        let pesos = mapas.compactMap(\.self).reduce(into: [:]) { $0.merge($1) { max($0, $1) } }
        return pesos.isEmpty && mapas.contains(nil) ? nil : pesos
    }

    /// GiB de los archivos que nadie había contado en esta pasada, que quedan contados.
    private mutating func contarNuevos(_ porArchivo: [String: UInt64]) -> Double {
        let nuevos = porArchivo.filter { !pesosContados.contains($0.key) }
        pesosContados.formUnion(nuevos.keys)
        return Self.gib(nuevos)
    }

    private static func gib(_ porArchivo: [String: UInt64]) -> Double {
        Double(porArchivo.values.reduce(0, +)) / 1_073_741_824
    }
}

/// Lectura de los archivos de pesos que un proceso tiene mapeados.
enum PesosMapeados {
    /// `PROC_PIDREGIONPATHINFO2`: salta de archivo en archivo sin recorrer las páginas del resto de la
    /// memoria. No está en la cabecera pública; si el sistema no la admite se recorre todo.
    private static let soloArchivos: Int32 = 22

    /// Página del kernel, la unidad en que se cuentan las residentes.
    private static let tamanoPagina: UInt64 = {
        var valor: UInt64 = 0
        var tamano = MemoryLayout<UInt64>.size
        return sysctlbyname("hw.pagesize", &valor, &tamano, nil, 0) == 0 && valor > 0 ? valor : 16_384
    }()

    /// Los GGUF, también sin extensión: los blobs de Ollama y los de la caché de Hugging Face, que se llaman como su
    /// SHA-256 y son lo que el sistema enseña aunque se abra el enlace. MLX copia sus pesos: ya están en la huella.
    static func esArchivoDePesos(_ ruta: String) -> Bool {
        if ruta.lowercased().hasSuffix(".gguf") || ruta.contains("/blobs/sha256-") { return true }
        let nombre = ruta.split(separator: "/").last ?? ""
        return ruta.contains("/blobs/") && nombre.count == 64 && nombre.allSatisfy(\.isHexDigit)
    }

    /// Con una de estas dentro, un proceso está ejecutando un modelo aunque copie sus pesos a su memoria.
    static func esBiblioteca(_ ruta: String) -> Bool {
        let nombre = ruta.split(separator: "/").last.map(String.init) ?? ruta
        return ["libmlx.dylib", "mlx.metallib", "libtorch_cpu.dylib"].contains(nombre)
            || nombre.wholeMatch(of: /(libllama|libwhisper|libonnxruntime).*\.dylib|libggml.*\.(dylib|so)|ggml-metal.*/) != nil
    }

    /// Bytes residentes por archivo de pesos; vacío si no mapea ninguno y nil si el proceso no se deja leer.
    static func leer(_ pid: Int32) -> [String: UInt64]? { leerTodo(pid)?.pesos }

    static func leerTodo(_ pid: Int32) -> (pesos: [String: UInt64], biblioteca: Bool)? {
        guard pid > 0, region(pid, desde: 0, tipo: PROC_PIDREGIONPATHINFO) != nil else { return nil }
        let rapido = region(pid, desde: 0, tipo: soloArchivos) != nil
        var bytes: [String: UInt64] = [:]
        var biblioteca = false
        var direccion: UInt64 = 0
        while let actual = region(pid, desde: direccion, tipo: rapido ? soloArchivos : PROC_PIDREGIONPATHINFO) {
            let inicio = actual.prp_prinfo.pri_address
            let siguiente = inicio &+ actual.prp_prinfo.pri_size
            guard siguiente > direccion else { break }
            direccion = siguiente
            let nombre = ruta(actual)
            guard esArchivoDePesos(nombre) else {
                biblioteca = biblioteca || esBiblioteca(nombre)
                continue
            }
            let medida = rapido ? region(pid, desde: inicio, tipo: PROC_PIDREGIONPATHINFO) : actual
            guard let medida, medida.prp_prinfo.pri_address == inicio else { continue }
            bytes[nombre, default: 0] += UInt64(medida.prp_prinfo.pri_pages_resident) * tamanoPagina
        }
        return (bytes, biblioteca)
    }

    private static func region(_ pid: Int32, desde direccion: UInt64, tipo: Int32) -> proc_regionwithpathinfo? {
        var info = proc_regionwithpathinfo()
        let tamano = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        return proc_pidinfo(pid, tipo, direccion, &info, tamano) == tamano ? info : nil
    }

    private static func ruta(_ info: proc_regionwithpathinfo) -> String {
        withUnsafeBytes(of: info.prp_vip.vip_path) { crudo in
            String(decoding: crudo.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
