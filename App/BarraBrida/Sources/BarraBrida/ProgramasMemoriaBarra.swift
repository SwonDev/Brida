//
//  ProgramasMemoriaBarra.swift — los programas que más memoria gastan, aparte de los modelos
//
//  Se suma cada programa con sus auxiliares, como hace la persona al pensar en «Safari» y no en sus veinte procesos.
//  Solo se lee con el panel abierto: recorre todos los procesos y con el panel cerrado no lo ve nadie.
//

import AppKit
import Darwin
import GestorModelosCore
import SwiftUI

public struct ProgramaMemoriaBarra: Identifiable, Sendable, Equatable {
    /// De dónde sale su icono: la app o, si no es una app, el ejecutable que más gasta.
    public let ruta: String
    public let nombre: String
    public let gib: Double
    public var id: String { nombre }

    public init(ruta: String, nombre: String, gib: Double) {
        self.ruta = ruta
        self.nombre = nombre
        self.gib = gib
    }

    /// Los que se enseñan.
    static let cuantos = 3
}

/// Un programa con todos sus auxiliares y lo que suman.
struct ProgramaRepartido: Equatable, Sendable {
    let nombre: String
    /// La app o el ejecutable que más pesa.
    let ruta: String
    let peso: UInt64
}

/// Un proceso tal como lo da el sistema.
struct ProcesoMemoriaBarra: Equatable {
    let pid: Int32
    /// Lo que se reparte: su memoria o, en el monitor, su tiempo de procesador o su energía.
    let bytes: UInt64
    let ejecutable: String
    /// El ejecutable de quien responde por él: Safari por sus páginas, el terminal por lo que se lanza dentro.
    let responsable: String?
    /// Qué programa corre un intérprete como Python. Solo sirve para reconocer un motor: nunca se enseña.
    var argumentos: [String] = []
}

enum RepartoProgramasMemoria {
    /// Agrupa por programa y se queda con los que más gastan, cada nombre una sola vez. Lo de macOS que no se puede cerrar no
    /// sale, y lo que no tiene un nombre que diga algo a la persona va junto: su memoria cuenta, el nombre de su archivo no ayuda.
    static func mayores(_ procesos: [ProcesoMemoriaBarra], nombreDeApp: (String) -> String) -> [ProgramaMemoriaBarra] {
        repartir(procesos, cuantos: ProgramaMemoriaBarra.cuantos, nombreDeApp: nombreDeApp).map {
            ProgramaMemoriaBarra(ruta: $0.ruta, nombre: $0.nombre, gib: Double($0.peso) / 1_073_741_824)
        }
    }

    static func repartir(_ procesos: [ProcesoMemoriaBarra], cuantos: Int, nombreDeApp: (String) -> String) -> [ProgramaRepartido] {
        var porNombre: [String: (bytes: UInt64, rutas: [String: UInt64])] = [:]
        var nombres: [String: String] = [:]
        for proceso in procesos {
            let app = proceso.responsable.flatMap(app(de:)) ?? app(de: proceso.ejecutable)
            guard !esDelSistema(app.map { $0 + "/" } ?? proceso.ejecutable) else { continue }
            let nombre: String
            if let app {
                let visible = nombres[app] ?? nombreDeApp(app)
                nombres[app] = visible
                nombre = esTecnico(visible) ? enSegundoPlano : visible
            } else {
                nombre = motor(proceso) ?? enSegundoPlano
            }
            porNombre[nombre, default: (0, [:])].bytes += proceso.bytes
            porNombre[nombre]?.rutas[app ?? proceso.ejecutable, default: 0] += proceso.bytes
        }
        return porNombre.sorted { ($1.value.bytes, $0.key) < ($0.value.bytes, $1.key) }.prefix(cuantos).map {
            let ruta = $0.value.rutas.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
            return ProgramaRepartido(nombre: $0.key, ruta: ruta, peso: $0.value.bytes)
        }
    }

    static var enSegundoPlano: String { TextosZona02e.t("barra.programas.segundo-plano") }

    /// La app más externa de la ruta: un auxiliar vive dentro de la suya. El Python de Homebrew y el de python.org van en
    /// una `Python.app` que nadie ha abierto.
    static func app(de ejecutable: String) -> String? {
        guard let fin = ejecutable.range(of: ".app/"), !ejecutable.contains("/Python.framework/") else { return nil }
        return String(ejecutable[..<ejecutable.index(before: fin.upperBound)])
    }

    /// Los motores de modelos sí tienen un nombre conocido, aunque corran dentro de Python.
    static func motor(_ proceso: ProcesoMemoriaBarra) -> String? {
        let orden = ([proceso.ejecutable] + proceso.argumentos.dropFirst().prefix(3))
        if let motor = ProgramaAjeno.motor(orden.joined(separator: " ")) { return motor }
        let piezas = orden.flatMap { $0.split(separator: "/") }.map { $0.lowercased().replacing("_", with: "-") }
        return piezas.last { NombreModelo.motoresConocidos[$0] != nil }.flatMap { NombreModelo.motoresConocidos[$0] }
    }

    /// «logioptionsplus_agent», «com.empresa.auxiliar»: un nombre de archivo, no de programa.
    static func esTecnico(_ nombre: String) -> Bool {
        nombre.contains("_") || nombre.wholeMatch(of: /[a-z]+\.[\w-]+(\.[\w-]+)+/) != nil
    }

    /// De macOS solo salen las apps que se abren y se cierran, y el Finder; los servicios y sus ventanas auxiliares, no.
    static func esDelSistema(_ ruta: String) -> Bool {
        guard !ruta.hasPrefix("/usr/local/"), !ruta.hasSuffix("/Finder.app/") else { return false }
        guard ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains(where: ruta.hasPrefix) else { return false }
        return !ruta.contains("/Applications/")
    }
}

extension ProcesosSistemaBarra {
    /// Por debajo de esto un proceso no cambia quién va primero.
    private static let minimoBytes: UInt64 = 8 << 20
    /// Lo que corre programas de otros: su propio nombre no dice cuál.
    private static let interpretes = ["python", "node", "bun", "ruby", "uv"]

    public func programas(sin contados: Set<Int32>) -> [ProgramaMemoriaBarra] {
        let contados = conDescendientes(contados)
        let procesos = todosLosPids().compactMap { pid -> ProcesoMemoriaBarra? in
            guard pid > 0, !contados.contains(pid), let bytes = huellaBytes(pid), bytes >= Self.minimoBytes else { return nil }
            return proceso(pid, pesa: bytes)
        }
        return RepartoProgramasMemoria.mayores(procesos, nombreDeApp: Self.nombreVisible)
    }

    /// Los programas que más suman de cualquier otra cosa medida por proceso.
    func reparto(_ pesos: [Int32: UInt64], cuantos: Int) -> [ProgramaRepartido] {
        RepartoProgramasMemoria.repartir(pesos.compactMap { proceso($0.key, pesa: $0.value) }, cuantos: cuantos,
                                         nombreDeApp: Self.nombreVisible)
    }

    private func proceso(_ pid: Int32, pesa peso: UInt64) -> ProcesoMemoriaBarra? {
        guard let ejecutable = ejecutable(pid) else { return nil }
        let responsable = Self.responsable(de: pid).flatMap { $0 == pid ? nil : self.ejecutable($0) }
        let archivo = ejecutable.split(separator: "/").last?.lowercased() ?? ""
        return ProcesoMemoriaBarra(pid: pid, bytes: peso, ejecutable: ejecutable, responsable: responsable,
                                   argumentos: Self.interpretes.contains(where: archivo.hasPrefix) ? argumentos(pid) : [])
    }

    private static func nombreVisible(_ ruta: String) -> String {
        // El Finder puede tener a la vista las extensiones: el nombre va sin ella.
        let visible = nombreLocalizado(ruta) ?? FileManager.default.displayName(atPath: ruta)
        return visible.hasSuffix(".app") ? String(visible.dropLast(4)) : visible
    }

    /// Nombre de la app en el idioma activo de Brida. Las apps de macOS guardan su
    /// nombre traducido en InfoPlist.loctable y las demás en InfoPlist.strings de cada lproj.
    static func nombreLocalizado(_ ruta: String) -> String? {
        guard ruta.hasSuffix(".app") else { return nil }
        let codigo = IdiomaApp.codigoActivoEnProceso
        let alias: [String] = codigo == "zh-Hans" ? ["zh-Hans", "zh_CN", "zh"] : [codigo]
        let carpeta = (ruta as NSString).appendingPathComponent("Contents")
        for idioma in alias {
            let lproj = (carpeta as NSString).appendingPathComponent("Resources/\(idioma).lproj/InfoPlist.strings")
            if let cadenas = NSDictionary(contentsOfFile: lproj) as? [String: String],
               let nombre = cadenas["CFBundleDisplayName"] ?? cadenas["CFBundleName"] { return nombre }
        }
        let loctable = (carpeta as NSString).appendingPathComponent("Resources/InfoPlist.loctable")
        if let datos = try? Data(contentsOf: URL(fileURLWithPath: loctable)),
           let tabla = try? PropertyListSerialization.propertyList(from: datos, options: [], format: nil) as? [String: [String: String]] {
            for idioma in alias {
                if let nombre = tabla[idioma]?["CFBundleDisplayName"] ?? tabla[idioma]?["CFBundleName"] { return nombre }
            }
        }
        let infoPlist = (carpeta as NSString).appendingPathComponent("Info.plist")
        if let datos = try? Data(contentsOf: URL(fileURLWithPath: infoPlist)),
           let info = try? PropertyListSerialization.propertyList(from: datos, options: [], format: nil) as? [String: Any] {
            return info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
        }
        return nil
    }

    /// El proceso que macOS hace responsable de otro. No está en las cabeceras: si un día falta, cada proceso responde por sí.
    private static let consultaResponsable: (@convention(c) (Int32) -> Int32)? = {
        guard let simbolo = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(simbolo, to: (@convention(c) (Int32) -> Int32).self)
    }()

    static func responsable(de pid: Int32) -> Int32? {
        consultaResponsable.map { $0(pid) }.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// «Otros programas que más ocupan», con el icono de cada uno. Hasta la primera lectura guarda su sitio.
struct ProgramasMemoriaBarraVista: View {
    /// `nil` hasta la primera lectura.
    let programas: [ProgramaMemoriaBarra]?
    private static let altoFila: CGFloat = 22

    var body: some View {
        if programas?.isEmpty != true {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.programas.titulo"))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(programas ?? []) { fila($0) }
                }
                .frame(minHeight: programas == nil ? Self.altoFila * CGFloat(ProgramaMemoriaBarra.cuantos) : 0, alignment: .top)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    private func fila(_ programa: ProgramaMemoriaBarra) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: programa.ruta))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(programa.nombre)
                .font(DisenoBarra.lectura(12))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 8)
            Text(FormatoNumeros.gib(programa.gib))
                .font(DisenoBarra.mono(12))
                .foregroundStyle(DisenoBarra.texto)
                .monospacedDigit()
                .fixedSize()
        }
        .frame(minHeight: Self.altoFila)
        .accessibilityElement(children: .combine)
    }
}
