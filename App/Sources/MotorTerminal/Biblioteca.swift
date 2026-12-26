//
//  Biblioteca.swift — carga el motor del terminal la primera vez que hace falta
//

import CBridaTerminal
import Foundation

/// El motor que lleva esta Brida no se puede usar.
public enum FalloDelMotor: Error, Equatable {
    case noCarga(String), falta(String)
}

/// Las funciones del motor, resueltas una sola vez. Con la app firmada, macOS exige que la biblioteca lleve su mismo equipo.
@MainActor
struct Biblioteca {
    let abrir: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, BridaTerminalMedida, UnsafePointer<CChar>,
                                BridaTerminalApp) -> OpaquePointer?
    let idioma: @convention(c) (UnsafePointer<CChar>) -> Void
    let cerrar: @convention(c) (OpaquePointer?) -> Void
    let terminar: @convention(c) (OpaquePointer) -> Void
    let fotograma: @convention(c) (OpaquePointer) -> Double
    let medir: @convention(c) (OpaquePointer, Double, Double, Double, Double, Bool) -> Void
    let apariencia: @convention(c) (OpaquePointer, Bool, Bool) -> Void
    let aspecto: @convention(c) (OpaquePointer, UnsafePointer<CChar>) -> Bool
    let foco: @convention(c) (OpaquePointer, Bool) -> Void
    let visible: @convention(c) (OpaquePointer, Bool) -> Void
    let tecla: @convention(c) (OpaquePointer, UInt16, UnsafePointer<CChar>, UnsafePointer<CChar>, UInt32, Bool, Bool) -> Bool
    let texto: @convention(c) (OpaquePointer, UnsafePointer<CChar>) -> Void
    let marcado: @convention(c) (OpaquePointer, UnsafePointer<CChar>, Int, Int) -> Void
    let pegar: @convention(c) (OpaquePointer, UnsafePointer<CChar>) -> Void
    let pegarComo: @convention(c) (OpaquePointer, UnsafePointer<CChar>, UnsafePointer<UInt8>, Int) -> Bool
    let buscar: @convention(c) (OpaquePointer, UnsafePointer<CChar>, Int32) -> BridaTerminalHallados
    let copiar: @convention(c) (OpaquePointer) -> Bool
    let seleccionarTodo: @convention(c) (OpaquePointer) -> Void
    let limpiar: @convention(c) (OpaquePointer) -> Void
    let raton: @convention(c) (OpaquePointer, Int32, Double, Double, Int32, UInt32, UInt32) -> Void
    let rueda: @convention(c) (OpaquePointer, Double, Double, Double, Double, Bool, Int32, Int32, UInt32) -> Void
    let cursor: @convention(c) (OpaquePointer, UnsafeMutablePointer<Double>) -> Bool
    let puntero: @convention(c) (OpaquePointer) -> Int32
    let accesibilidad: @convention(c) (OpaquePointer, UnsafeMutableRawPointer) -> Void
    let medidas: @convention(c) (OpaquePointer, Bool) -> BridaTerminalMedidas

    private static var cargada: Biblioteca?

    static func cargar(_ ruta: URL) throws(FalloDelMotor) -> Biblioteca {
        if let cargada { return cargada }
        guard let asa = dlopen(ruta.path, RTLD_NOW | RTLD_LOCAL) else {
            throw .noCarga(dlerror().map { String(cString: $0) } ?? ruta.lastPathComponent)
        }
        let nueva = try Biblioteca(asa)
        cargada = nueva
        return nueva
    }
}

// Aparte, para que las pruebas puedan poner un motor de mentira función a función.
private extension Biblioteca {
    init(_ asa: UnsafeMutableRawPointer) throws(FalloDelMotor) {
        func funcion<F>(_ nombre: String) throws(FalloDelMotor) -> F {
            guard let simbolo = dlsym(asa, "brida_terminal_\(nombre)") else { throw .falta(nombre) }
            return unsafeBitCast(simbolo, to: F.self)
        }
        abrir = try funcion("abrir")
        idioma = try funcion("idioma")
        cerrar = try funcion("cerrar")
        terminar = try funcion("terminar")
        fotograma = try funcion("fotograma")
        medir = try funcion("medir")
        apariencia = try funcion("apariencia")
        aspecto = try funcion("aspecto")
        foco = try funcion("foco")
        visible = try funcion("visible")
        tecla = try funcion("tecla")
        texto = try funcion("texto")
        marcado = try funcion("marcado")
        pegar = try funcion("pegar")
        pegarComo = try funcion("pegar_como")
        buscar = try funcion("buscar")
        copiar = try funcion("copiar")
        seleccionarTodo = try funcion("seleccionar_todo")
        limpiar = try funcion("limpiar")
        raton = try funcion("raton")
        rueda = try funcion("rueda")
        cursor = try funcion("cursor")
        puntero = try funcion("puntero")
        accesibilidad = try funcion("accesibilidad")
        medidas = try funcion("medidas")
    }
}
