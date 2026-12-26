//
//  UtilidadCuentagotas.swift — copiar el color de cualquier punto y guardar los últimos
//
//  El muestreo lo pone macOS con NSColorSampler, que no pide permiso. Los colores se guardan en la carpeta de la utilidad,
//  que se borra al apagarla.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

struct GuardadoCuentagotas: Codable, Equatable, Sendable {
    var formato: FormatoColor = .hex
    var historial: [ColorBarra] = []
}

@MainActor
@Observable
final class UtilidadCuentagotas: UtilidadBarra {
    enum Situacion: Equatable, Sendable {
        case lista
        case eligiendo
    }

    let id = IdUtilidadBarra.cuentagotas
    static let maximoHistorial = 12
    private(set) var formato: FormatoColor = .hex
    /// Lo último, primero.
    private(set) var historial: [ColorBarra] = []
    private(set) var elegido: ColorBarra?
    private(set) var situacion: Situacion = .lista
    private(set) var nota: String?
    private(set) var fallo = false

    @ObservationIgnored private let carpeta: URL
    @ObservationIgnored private let muestreador: any MuestreadorColor
    @ObservationIgnored private let salida: any SalidaPortapapeles
    @ObservationIgnored private let acciones: AccionesUtilidades
    @ObservationIgnored private let mostrar: @MainActor () -> Void
    @ObservationIgnored private var ilegible = false
    @ObservationIgnored private var generacion = 0

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, muestreador: MuestreadorColorSistema(), salida: SalidaPortapapelesSistema(),
                  acciones: entorno.acciones, mostrar: entorno.mostrar)
    }

    init(carpeta: URL, muestreador: any MuestreadorColor, salida: any SalidaPortapapeles,
         acciones: AccionesUtilidades = AccionesUtilidades(), mostrar: @escaping @MainActor () -> Void = {}) {
        self.carpeta = carpeta
        self.muestreador = muestreador
        self.salida = salida
        self.acciones = acciones
        self.mostrar = mostrar
    }

    var descripcion: String { TextosCuentagotas.t("color.descripcion") }
    var permiso: PermisoUtilidad? { nil }

    var perdida: String? {
        guard !historial.isEmpty else {
            return ilegible && FileManager.default.fileExists(atPath: archivo.path) ? TextosCuentagotas.t("color.perdida.ilegible") : nil
        }
        return TextosCuentagotas.t("color.perdida", historial.count)
    }

    var estado: String {
        if situacion == .eligiendo { return TextosCuentagotas.t("color.estado.eligiendo") }
        if let nota { return nota }
        if let elegido { return TextosCuentagotas.t("color.estado.ultimo", formato.texto(elegido)) }
        return TextosCuentagotas.t("color.estado.lista")
    }

    /// Lo elegido está en el portapapeles tal como se lee.
    var copiado: Bool { nota != nil && !fallo }

    /// Se copia o se enseña en un formato que solo se le acerca.
    var aproximado: Bool { elegido?.fueraDeSRGB == true && !formato.esExacto }

    var tono: TonoEstadoBarra {
        if situacion == .eligiendo { return .trabajando }
        if fallo { return .error }
        return nota != nil || elegido != nil ? .activo : .desconocido
    }

    private var archivo: URL { carpeta.appendingPathComponent("colores.json") }

    // MARK: Vida

    func arrancar() {
        generacion += 1
        situacion = .lista
        nota = nil
        fallo = false
        ilegible = false
        formato = .hex
        historial = []
        elegido = nil
        guard FileManager.default.fileExists(atPath: archivo.path) else { return }
        do {
            let guardado = try JSONDecoder().decode(GuardadoCuentagotas.self, from: Data(contentsOf: archivo))
            formato = guardado.formato
            historial = Array(guardado.historial.prefix(Self.maximoHistorial))
            elegido = historial.first
        } catch {
            ilegible = true
            nota = TextosCuentagotas.t("color.nota.no-leido")
            fallo = true
        }
    }

    func parar() {
        generacion += 1
        situacion = .lista
        historial = []
        elegido = nil
        formato = .hex
        nota = nil
        fallo = false
        ilegible = false
    }

    func mando() -> AnyView? { AnyView(MandoCuentagotas(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaCuentagotas(utilidad: self)) }

    // MARK: Muestrear

    func empezarMuestreo() {
        guard situacion == .lista else { return }
        generacion += 1
        let turno = generacion
        nota = nil
        fallo = false
        situacion = .eligiendo
        // El panel se aparta: el punto puede estar debajo.
        acciones.cerrar(false)
        muestreador.muestrear { [weak self] color in
            guard let self, self.generacion == turno, self.situacion == .eligiendo else { return }
            self.situacion = .lista
            guard let color else { return }
            self.recibir(color)
            self.mostrar()
        }
    }

    private func recibir(_ color: NSColor) {
        guard let nuevo = ColorBarra(desde: color) else {
            nota = TextosCuentagotas.t("color.nota.no-leido-color")
            fallo = true
            return
        }
        elegido = nuevo
        historial.removeAll { $0 == nuevo }
        historial.insert(nuevo, at: 0)
        if historial.count > Self.maximoHistorial { historial = Array(historial.prefix(Self.maximoHistorial)) }
        ilegible = false
        copiar(nuevo)
        guardar()
    }

    func elegirFormato(_ nuevo: FormatoColor) {
        guard formato != nuevo else { return }
        formato = nuevo
        // Lo que no se ha podido leer no se pisa solo por cambiar de formato.
        guard !ilegible else { return }
        nota = nil
        fallo = false
        guardar()
    }

    func elegir(_ color: ColorBarra) {
        guard historial.contains(color) else { return }
        elegido = color
        nota = nil
        fallo = false
    }

    func copiarActual() {
        guard let elegido else { return }
        copiar(elegido)
    }

    private func copiar(_ color: ColorBarra) {
        let texto = formato.texto(color)
        if salida.copiar(texto) {
            nota = TextosCuentagotas.t("color.estado.copiado", texto)
            fallo = false
        } else {
            nota = TextosCuentagotas.t("color.nota.no-copiado")
            fallo = true
        }
    }

    private func guardar() {
        do {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let codificador = JSONEncoder()
            codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
            try codificador.encode(GuardadoCuentagotas(formato: formato, historial: historial)).write(to: archivo, options: .atomic)
        } catch {
            nota = TextosCuentagotas.t("color.nota.no-guardado")
            fallo = true
        }
    }

    func tecla(_ tecla: TeclaUtilidad) -> Bool {
        guard tecla.clase == .retorno, !tecla.comando, situacion == .lista, elegido != nil else { return false }
        copiarActual()
        return true
    }
}

enum TextosCuentagotas: TextosDeUtilidad {
    static let tabla = "UtilidadCuentagotas"
}
