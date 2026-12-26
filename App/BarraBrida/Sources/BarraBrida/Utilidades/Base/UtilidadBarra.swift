//
//  UtilidadBarra.swift — lo que cumple cada utilidad
//
//  Encendida quiere decir disponible: su fila está en el panel y su atajo funciona. Si está en uso (el Mac despierto, una
//  grabación en marcha) lo dice su `estado`.
//

import AppKit
import SwiftUI

@MainActor
public protocol UtilidadBarra: AnyObject {
    var id: IdUtilidadBarra { get }
    /// Qué hace, en una frase, para quien aún no la tiene.
    var descripcion: String { get }
    /// El permiso de macOS sin el que no sirve, y para qué lo quiere.
    var permiso: PermisoUtilidad? { get }
    var motivoPermiso: String? { get }
    var atajoDeFabrica: AtajoGlobal? { get }
    /// Lo que hace con un atajo propio, además de abrirse.
    var accionesConAtajo: [AccionConAtajo] { get }
    /// Cómo está ahora, en una línea.
    var estado: String { get }
    /// Lo guardado que se pierde al apagarla, ya contado. `nil` si no se pierde nada.
    var perdida: String? { get }

    /// Se pone en marcha: al encenderla y cada vez que se abre la barra.
    func arrancar()
    /// Suelta todo lo que tenga en marcha: observadores, temporizadores y avisos a macOS. No borra nada:
    /// al apagarla, su carpeta la borra `AlmacenUtilidades`.
    func parar()
    /// Alguien la mira o ha dejado de mirarla. Lo que gaste de más se hace solo mientras se mira.
    func mirar(_ mirada: MiradaUtilidad)
    /// La pasada de la barra, cada 15 s y con cualquier cambio de los modelos. Evita un temporizador propio.
    func pasada()
    /// Una tecla con su pantalla abierta. `true` si la ha usado.
    func tecla(_ tecla: TeclaUtilidad) -> Bool

    /// Se ha pulsado el atajo de una de sus acciones.
    func hacer(_ accion: String)

    /// Su mando en la fila: un botón, una cifra. Vacío si la fila solo abre su pantalla.
    func mando() -> AnyView?
    /// La fila entera, solo para quien necesite más que el icono, el estado y el mando.
    func filaPropia() -> AnyView?
    func pantalla() -> AnyView
    /// Lo que hay abierto dentro de su pantalla: la cabecera lleva su nombre y su flecha vuelve un paso. `nil` si no hay nada.
    var dentro: PantallaInterior? { get }
}

/// Unos ajustes, una carpeta, una app: se sale siempre con la misma flecha, la de la cabecera.
@MainActor
public struct PantallaInterior {
    let titulo: String
    let volver: () -> Void
}

public extension UtilidadBarra {
    var permiso: PermisoUtilidad? { nil }
    var motivoPermiso: String? { nil }
    var atajoDeFabrica: AtajoGlobal? { nil }
    var accionesConAtajo: [AccionConAtajo] { [] }
    var perdida: String? { nil }
    var dentro: PantallaInterior? { nil }
    func mirar(_ mirada: MiradaUtilidad) {}
    func pasada() {}
    func tecla(_ tecla: TeclaUtilidad) -> Bool { false }
    func hacer(_ accion: String) {}
    func mando() -> AnyView? { nil }
    func filaPropia() -> AnyView? { nil }
}

public enum MiradaUtilidad: Sendable, Equatable {
    case nadie
    /// Su fila está a la vista.
    case fila
    case pantalla
}

/// Una pulsación, sin AppKit: así las utilidades se prueban sin eventos.
public struct TeclaUtilidad: Sendable, Equatable {
    public enum Clase: Sendable, Equatable { case arriba, abajo, retorno, borrar, letra(String), otra }

    public let clase: Clase
    public var comando = false
    public var mayusculas = false

    public init(_ clase: Clase, comando: Bool = false, mayusculas: Bool = false) {
        self.clase = clase
        self.comando = comando
        self.mayusculas = mayusculas
    }

    public init(_ evento: NSEvent) {
        switch evento.keyCode {
        case 126: clase = .arriba
        case 125: clase = .abajo
        case 36, 76: clase = .retorno
        case 51, 117: clase = .borrar
        default:
            let letra = evento.charactersIgnoringModifiers?.lowercased() ?? ""
            clase = letra.isEmpty ? .otra : .letra(letra)
        }
        comando = evento.modifierFlags.contains(.command)
        mayusculas = evento.modifierFlags.contains(.shift)
    }
}

/// Lo que una utilidad puede pedir a la barra.
@MainActor
public struct AccionesUtilidades {
    /// Cierra el panel y devuelve el foco a la app de antes; con `pegando`, además, pega lo que haya en el portapapeles.
    public var cerrar: (_ pegando: Bool) -> Void
    /// Su contenido ha cambiado de alto.
    public var cambioDeAlto: () -> Void
    /// La app con la que se está trabajando: la de delante o, con el panel abierto, la que lo estaba antes.
    public var appDelante: () -> pid_t?

    public init(cerrar: @escaping (_ pegando: Bool) -> Void = { _ in }, cambioDeAlto: @escaping () -> Void = {},
                appDelante: @escaping () -> pid_t? = { nil }) {
        self.cerrar = cerrar
        self.cambioDeAlto = cambioDeAlto
        self.appDelante = appDelante
    }
}

/// Lo que recibe una utilidad al crearse.
@MainActor
public struct EntornoUtilidad {
    /// Suya entera: ahí guarda lo que guarde, y se borra al apagarla.
    public let carpeta: URL
    public let permisos: any ServicioPermisosUtilidad
    public let acciones: AccionesUtilidades
    /// Abre el panel en su pantalla: lo que ha pasado con él cerrado, si hay que verlo.
    var mostrar: @MainActor () -> Void = {}
    /// Pregunta en el panel antes de borrar algo.
    let preguntar: @MainActor (PreguntaUtilidad) -> Void
}
