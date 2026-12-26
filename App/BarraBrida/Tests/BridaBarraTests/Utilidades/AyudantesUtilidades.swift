import CryptoKit
import Foundation
import Synchronization
import UniformTypeIdentifiers
@testable import BarraBrida

/// Una carpeta propia que se borra al soltarla.
final class CarpetaDePrueba {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("brida-utilidades-\(UUID().uuidString)", isDirectory: true)
    deinit { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class PermisosFalsos: ServicioPermisosUtilidad {
    var estados: [PermisoUtilidad: EstadoPermisoUtilidad] = [:]
    var pedidos: [PermisoUtilidad] = []
    func estado(_ permiso: PermisoUtilidad) -> EstadoPermisoUtilidad { estados[permiso] ?? .concedido }
    var enAjustes: [PermisoUtilidad] = []
    func pedir(_ permiso: PermisoUtilidad) { pedidos.append(permiso) }
    func irAAjustes(_ permiso: PermisoUtilidad) { enAjustes.append(permiso) }
}

@MainActor
final class AtajosFalsos: RegistradorAtajos {
    var alPulsar: ((ClaveAtajo) -> Void)?
    var registrados: [ClaveAtajo: AtajoGlobal] = [:]
    var acepta = true
    func registrar(_ atajo: AtajoGlobal, para clave: ClaveAtajo) -> Bool {
        if acepta { registrados[clave] = atajo }
        return acepta
    }
    func quitar(_ clave: ClaveAtajo) { registrados[clave] = nil }
    subscript(_ id: IdUtilidadBarra) -> AtajoGlobal? { registrados[ClaveAtajo(id)] }
}

@MainActor
final class AjustesEnMemoria: AlmacenAjustesUtilidades {
    var guardados = AjustesUtilidades()
    var falla = false
    var ilegible = false
    func leer() -> AjustesUtilidades? { ilegible ? nil : guardados }
    func guardar(_ ajustes: AjustesUtilidades) throws {
        if falla { throw CocoaError(.fileWriteOutOfSpace) }
        guardados = ajustes
    }
}

final class ClaveFalsa: ClavePortapapeles {
    struct Estado { var clave: SymmetricKey?; var falla = false; var noSeLee = false }
    let estado = Mutex(Estado())

    func leer() throws -> SymmetricKey? {
        try estado.withLock { if $0.falla || $0.noSeLee { throw CocoaError(.fileReadCorruptFile) }; return $0.clave }
    }
    func crear() throws -> SymmetricKey {
        try estado.withLock {
            if $0.falla { throw CocoaError(.featureUnsupported) }
            let nueva = SymmetricKey(size: .bits256)
            $0.clave = nueva
            return nueva
        }
    }
}

/// Un portapapeles que apunta qué se le ha leído: así se ve que no se abre lo que no se debe.
@MainActor
final class TablaFalsa: PortapapelesMac {
    var cuenta = 1
    var contenido: [String: Data] = [:]
    var archivos: [String] = []
    private(set) var leidos: [String] = []
    private(set) var puesto: CopiaPortapapeles?

    private(set) var vecesMirada = 0
    var tipos: [String] {
        vecesMirada += 1
        return Array(contenido.keys) + (archivos.isEmpty ? [] : [UTType.fileURL.identifier])
    }
    func texto(_ tipo: String) -> String? { datos(tipo).map { String(decoding: $0, as: UTF8.self) } }
    func datos(_ tipo: String) -> Data? {
        leidos.append(tipo)
        return contenido[tipo]
    }
    func rutas() -> [String] { archivos }
    func poner(_ copia: CopiaPortapapeles) -> Int? {
        puesto = copia
        cuenta += 1
        return cuenta
    }

    func copiar(_ texto: String, marcas: [String] = [], mas: [String: Data] = [:]) {
        archivos = []
        contenido = [UTType.utf8PlainText.identifier: Data(texto.utf8)].merging(mas) { $1 }
        for marca in marcas { contenido[marca] = Data() }
        leidos = []
        cuenta += 1
    }
}
