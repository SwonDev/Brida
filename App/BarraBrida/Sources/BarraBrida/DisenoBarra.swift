//
//  DisenoBarra.swift — los tokens del estilo elegido y los iconos de pixelarticons
//
//  El panel no usa los componentes de la app (viven en otro proceso), pero
//  comparte sus temas: los colores, la letra y las formas salen de `AspectoBarra`. Los trazos son
//  los `d` de la maqueta aprobada, dibujados como rectángulos y curvas.
//

import AppKit
import GestorModelosCore
import SwiftUI

public enum DisenoBarra {
    @MainActor static var acento: Color { AspectoBarra.compartido.color(\.acento) }
    @MainActor static var textoSobreAcento: Color { AspectoBarra.compartido.color(\.sobreAcento) }
    @MainActor static var texto: Color { AspectoBarra.compartido.color(\.texto) }
    @MainActor static var textoCuerpo: Color { AspectoBarra.compartido.color(\.cuerpo) }
    @MainActor static var textoEnfasis: Color { AspectoBarra.compartido.color(\.enfasis) }
    @MainActor static var textoSecundario: Color { AspectoBarra.compartido.color(\.secundario) }
    @MainActor static var icono: Color { AspectoBarra.compartido.color(\.icono) }
    @MainActor static var superficie: Color { AspectoBarra.compartido.color(\.superficie) }
    @MainActor static var relleno: Color { AspectoBarra.compartido.color(\.relleno) }
    @MainActor static var rellenoHover: Color { AspectoBarra.compartido.color(\.hover) }
    @MainActor static var linea: Color { AspectoBarra.compartido.regla(\.linea) }
    @MainActor static var lineaFuerte: Color { AspectoBarra.compartido.regla(\.lineaFuerte) }
    @MainActor static var bordeControl: Color { AspectoBarra.compartido.color(\.bordeControl) }
    @MainActor static var activo: Color { AspectoBarra.compartido.color(\.activo) }
    @MainActor static var trabajando: Color { AspectoBarra.compartido.color(\.trabajando) }
    /// Lo que avanza sin pedir nada: una descarga, una creación o un modelo que contesta. El ámbar es para los avisos.
    @MainActor static var enMarcha: Color { acento }
    @MainActor static var error: Color { AspectoBarra.compartido.color(\.error) }
    /// Fondo de un aviso: su color, muy diluido sobre la superficie.
    @MainActor static var tonoAviso: Color { AspectoBarra.compartido.color { $0.superficie.mezclado(con: $0.trabajando, peso: 0.1) } }
    @MainActor static var desconocido: Color { AspectoBarra.compartido.color(\.desconocido) }

    /// Gris neutro de la lectura obsoleta: atenúa el dato sin bajar de 4,5:1.
    @MainActor static func colorFrescura(obsoleta: Bool) -> Color { obsoleta ? textoSecundario : textoCuerpo }

    /// Crece con la letra, la mitad que ella: es un panel que cuelga de la barra de menús.
    @MainActor public static var anchoPanel: CGFloat { (400 * (1 + (escalaLetra - 1) / 2)).rounded() }
    /// Lo que ha crecido la letra pequeña: de 1 a 1,55.
    @MainActor static var escalaLetra: CGFloat { AspectoBarra.compartido.tamano.escala }
    /// Una medida que acompaña a un texto, con lo que pide la letra actual.
    @MainActor static func escalado(_ medida: CGFloat) -> CGFloat { (medida * escalaLetra).rounded() }
    /// El mismo renglón con cualquier letra: cada una trae el suyo y con algunas el panel no cabría entero.
    static let interlineado: CGFloat = 1.21
    /// Con un modelo y cinco avisos el panel no pasa de aquí con ninguna letra: cabe en un MacBook Air de 13″. No es
    /// un tope: el tope es la pantalla.
    public static let altoMaximo: CGFloat = 780
    static let altoScroll: CGFloat = 512
    /// Margen que queda entre el panel y el borde de la pantalla visible.
    public static let margenPanelPantalla: CGFloat = 24

    /// Color SwiftUI de un tono de estado, con su par claro y oscuro de `DESIGN.md`.
    @MainActor static func estadoColor(_ tono: TonoEstadoBarra) -> Color {
        switch tono {
        case .activo: return activo
        case .trabajando: return trabajando
        case .error: return error
        case .desconocido: return desconocido
        }
    }

    /// La letra más pequeña del panel, igual que en la app (`DESIGN.md`).
    static let tamanoMinimo = TamanoTextoBrida.minimo
    @MainActor private static func puntos(_ pedido: CGFloat) -> CGFloat { AspectoBarra.compartido.tamano.puntos(base: pedido) }

    /// Contorno de una pieza según el estilo.
    @MainActor static func forma(_ pieza: PiezaForma) -> FormaTemaPieza {
        FormaTemaPieza(pieza, ficha: AspectoBarra.compartido.ficha)
    }

    /// Cifras y unidades, siempre alineables.
    @MainActor static func mono(_ pedido: CGFloat) -> Font {
        let letra = AspectoBarra.compartido.ficha.letra
        return Font(FuentesBarra.letras.fuente(letra.rotulo(.normal), puntos: puntos(pedido), tabulares: true))
    }

    /// Todo el texto que se lee (títulos, etiquetas, botones, cuerpo y ayuda).
    @MainActor static func lectura(_ pedido: CGFloat) -> Font {
        let letra = AspectoBarra.compartido.ficha.letra
        return Font(FuentesBarra.letras.fuente(pedido >= 13 && letra != .brida ? letra.rotulo(.media) : letra.lectura,
                                               puntos: puntos(pedido)))
    }
}

public enum FuentesBarra {
    static let letras = FabricaLetras { urlFuente($0) }

    /// Registra las letras de la marca; las de cada estilo se registran al usarlas.
    @MainActor
    @discardableResult
    public static func registrar() -> Bool {
        [LetraBrida.brida.rotulo(.normal), LetraBrida.brida.lectura].map(letras.registrar).allSatisfy { $0 }
    }

    private static func urlFuente(_ archivo: String) -> URL? { RecursosAppBarra.url("Fuentes/\(archivo)") }
}

/// Solo sirve para saber junto a qué ejecutable se ha cargado este módulo.
private final class MarcaModuloBarra {}

/// Lo que la barra usa de la app que la contiene: letras de los estilos y juegos de iconos.
enum RecursosAppBarra {
    /// `ruta`: carpeta y archivo dentro de los recursos de la app.
    static func url(_ ruta: String, tipo: String) -> URL? { url(ruta + "." + tipo) }

    static func url(_ ruta: String) -> URL? {
        let archivo = (ruta as NSString).lastPathComponent
        var candidatas: [URL] = []
        // Las letras de los estilos viajan una sola vez, en la app que contiene a la barra.
        if let app = PoliticaAyudanteBarra.appContenedora(deAyudante: Bundle.main.bundleURL) {
            candidatas.append(app.appendingPathComponent("Contents/Resources/" + ruta))
        }
        if let recursos = Bundle.main.resourceURL {
            candidatas.append(recursos.appendingPathComponent(ruta))
            candidatas.append(recursos.appendingPathComponent(archivo))
        }
        let vecinos = [Bundle.main.bundleURL, Bundle.main.bundleURL.deletingLastPathComponent(),
                       Bundle.main.executableURL?.deletingLastPathComponent(),
                       Bundle.main.resourceURL?.deletingLastPathComponent()].compactMap { $0 }
        for vecino in vecinos {
            candidatas.append(vecino.appendingPathComponent(ruta))
            candidatas.append(vecino.appendingPathComponent(archivo))
        }
        // Sin empaquetar (pruebas y `swift run`), los recursos están en el paquete de SwiftPM, junto al ejecutable.
        for paquete in [Bundle.main, Bundle(for: MarcaModuloBarra.self)] {
            let vecino = paquete.bundleURL.deletingLastPathComponent()
                .appendingPathComponent("GestorModelos_GestorModelos.bundle/Contents/Resources")
            candidatas.append(vecino.appendingPathComponent(archivo))
            candidatas.append(vecino.appendingPathComponent(ruta))
        }
        return candidatas.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

// MARK: - Trazos

enum IconoBarra: String, CaseIterable {
    case glifo, refrescar, aviso, descarga, chevronDerecha, chevronIzquierda, masAcciones,
         enlaceExterno, ajustes, anadir, cerrar, mensaje,
         buscar, subir, bajar, visible, oculto, fijado, casilla, casillaMarcada, texto, enlace, imagen, archivos, color,
         deshacer, otraPantalla, microfono, mudo,
         // Uno por utilidad (`IdUtilidadBarra`).
         monitor, portapapeles, mantenerActivo, sonido, brillo, textoPantalla, grabar, ventanas, cerrarUltima, discos,
         limpieza, desinstalar, actualizarApps, cuentagotas, puertos, avisosMac

    var trazos: [String] {
        switch self {
        case .glifo:
            // `marca/logo/simbolo-pequeno.svg`, un trazo por pieza.
            return ["M24 6.54L24 18.09C24 19.06 23.48 19.88 22.6 20.26L21.15 20.88C20.49 21.16 19.85 21.15 19.23 21L16.48 20.35C15.59 20.14 14.99 19.42 14.87 18.51C15.44 18.61 16 18.65 16.55 18.64C17.48 18.63 18.36 18.51 19.2 18.29C20.22 18.03 21.04 17.64 21.66 17.14C21.75 17.07 21.82 16.99 21.89 16.91C21.96 16.82 22.01 16.73 22.06 16.63C22.11 16.53 22.14 16.43 22.17 16.32C22.19 16.22 22.2 16.11 22.2 16L22.2 13.91C22.2 13.44 22.07 12.99 21.81 12.56C21.77 12.5 21.72 12.43 21.67 12.38C21.62 12.32 21.57 12.26 21.51 12.22C21.45 12.17 21.39 12.12 21.32 12.08C21.26 12.04 21.19 12.01 21.12 11.98C21.05 11.95 20.98 11.93 20.9 11.91C20.83 11.89 20.75 11.88 20.68 11.87C20.6 11.87 20.53 11.87 20.45 11.87C20.37 11.88 20.3 11.89 20.23 11.91C19.74 12.02 19.15 12.06 18.47 12.01C17.82 11.97 17.23 11.87 16.69 11.7C16.16 11.54 15.54 11.26 14.85 10.86L14.85 6.23C14.85 4.98 15.33 4.62 16.32 4.08L17.86 3.24C18.57 2.85 19.35 2.87 20.1 3.24L22.58 4.45C23.34 4.82 24 5.59 24 6.54Z",
                    "M0 6.53C0 5.51 0.56 4.86 1.39 4.44L3.88 3.19C4.55 2.86 5.41 2.82 6.11 3.2L7.73 4.06C8.68 4.57 9.09 5.02 9.09 6.2L9.09 7.52C8.22 7.23 7.36 7.08 6.53 7.09C5.49 7.09 4.5 7.38 3.56 7.95C2.59 8.54 1.91 9.28 1.52 10.18C1.44 10.37 1.4 10.56 1.4 10.76L1.4 12.45C1.4 12.63 1.43 12.81 1.5 12.98C1.53 13.07 1.58 13.16 1.63 13.24C1.68 13.32 1.74 13.39 1.81 13.46C1.88 13.53 1.95 13.59 2.03 13.65C2.11 13.7 2.19 13.75 2.28 13.79C2.37 13.83 2.46 13.86 2.55 13.88C2.64 13.9 2.74 13.91 2.84 13.91C2.93 13.91 3.03 13.91 3.12 13.89C3.22 13.87 3.31 13.85 3.4 13.81C3.48 13.78 3.54 13.76 3.59 13.75C3.65 13.75 3.79 13.74 4.01 13.73C4.19 13.72 4.35 13.72 4.46 13.71C5.05 13.68 5.8 13.88 6.7 14.31C7.48 14.67 8.28 15.16 9.09 15.77L9.09 18.21C9.09 19.18 8.48 20.07 7.48 20.31L4.71 20.97C4.12 21.11 3.5 21.08 2.84 20.8L1.41 20.17C0.58 19.81 0 19.01 0 18.09Z",
                    "M2.86 10.76C3.39 9.54 4.99 8.55 6.53 8.55C8.63 8.55 10.52 9.69 12.2 10.89C13.37 11.73 14.81 12.66 16.26 13.1C17.49 13.48 19.25 13.64 20.56 13.33C20.66 13.5 20.74 13.69 20.74 13.91L20.74 16C19.78 16.79 18.03 17.15 16.52 17.18C14.27 17.22 11.92 16.1 10.2 14.77C8.49 13.45 6.19 12.16 4.39 12.25C3.58 12.29 3.37 12.25 2.86 12.45Z"]
        case .refrescar:
            return ["M16 4h2v6h-2zm-2-2h2v2h-2zm0 2h2v8h-2zM4 8H2v5h2z",
                    "M4 6h16v2H4zm4 14H6v-6h2zm2 2H8v-2h2zm0-2H8v-8h2zm10-4h2v-5h-2z",
                    "M20 18H4v-2h16z"]
        case .aviso:
            // `square-alert`, el mismo trazo que `IconoBrida.aviso` en la app:
            // un concepto, un icono, también entre los dos procesos.
            return ["M4 2h16v2H4zm0 18h16v2H4zM20 4h2v16h-2zM2 4h2v16H2zm9 2h2v8h-2zm0 10h2v2h-2z"]
        case .descarga:
            return ["M21 15v4h-2v-4zm-2 4v2H5v-2zM5 15v4H3v-4zm8-12v14h-2V3z",
                    "M7 11v2h10v-2zm2 2v2h2v-2zm4 0v2h2v-2z",
                    "M15 11v2h2v-2z"]
        case .chevronDerecha:
            return ["M16 13v-2h-2v2h2Zm-2-2V9h-2v2h2Zm0 4v-2h-2v2h2Zm-2-6V7h-2v2h2Zm0 8v-2h-2v2h2ZM10 7V5H8v2h2Zm0 12v-2H8v2h2Z"]
        case .chevronIzquierda:
            return ["M8 13v-2h2v2H8Zm2-2V9h2v2h-2Zm0 4v-2h2v2h-2Zm2-6V7h2v2h-2Zm0 8v-2h2v2h-2Zm2-10V5h2v2h-2Zm0 12v-2h2v2h-2Z"]
        case .cerrar:
            return ["M7 19H5V17H7V19ZM19 19H17V17H19V19ZM9 15V17H7V15H9ZM17 17H15V15H17V17ZM11 15H9V13H11V15ZM15 15H13V13H15V15ZM13 13H11V11H13V13ZM11 11H9V9H11V11ZM15 11H13V9H15V11ZM9 9H7V7H9V9ZM17 9H15V7H17V9ZM7 7H5V5H7V7ZM19 7H17V5H19V7Z"]
        case .masAcciones:
            return ["M15 3v2h-2V3zm0 8v2h-2v-2zm0 8v2h-2v-2zM13 1v2h-2V1zm0 8v2h-2V9zm0 8v2h-2v-2zM11 3v2H9V3zm0 8v2H9v-2zm0 8v2H9v-2zm2-14v2h-2V5zm0 8v2h-2v-2zm0 8v2h-2v-2z"]
        case .enlaceExterno:
            return ["M11 5H5v2h6V5ZM5 7H3v12h2V7Zm12 12H5v2h12v-2Zm2-6h-2v6h2v-6Zm-8 0H9v2h2v-2Zm2-2h-2v2h2v-2Zm2-2h-2v2h2V9Zm2-2h-2v2h2V7Zm2-2h-2v2h2V5Zm2-2h-2v8h2V3Z",
                    "M21 3h-8v2h8V3Z"]
        case .ajustes:
            return ["M4 20h3v-2h4v4h2v-4h4v2h-2v4H9v-4H7v2H2v-5h2v3Zm18 2h-5v-2h3v-3h2v5ZM6 11H2v2h4v4H4v-2H0V9h4V7h2v4Zm14-2h4v6h-4v2h-2v-4h4v-2h-4V7h2v2Zm-6 7h-4v-2h4v2Zm-4-2H8v-4h2v4Zm6 0h-2v-4h2v4Zm-2-4h-4V8h4v2ZM7 4H4v3H2V2h5v2Zm8 0h2V2h5v5h-2V4h-3v2h-4V2h-2v4H7V4h2V0h6v4Z"]
        case .anadir:
            return ["M4 2h16v2H4zm0 18h16v2H4zM2 4h2v16H2zm18 0h2v16h-2zM7 11h10v2H7z",
                    "M11 17V7h2v10z"]
        case .mensaje:
            // `message`, el mismo trazo que `IconoBrida.asistente` en la app.
            return ["M20 2H4v2h16zm0 14H6v2h14zm2-12h-2v12h2zM4 4H2v18h2zm2 14H4v2h2z"]
        case .buscar:
            return ["M22 22h-2v-2h2v2Zm-2-2h-2v-2h2v2Zm-6-2H6v-2h8v2Zm4 0h-2v-2h2v2ZM6 16H4v-2h2v2Zm10 0h-2v-2h2v2ZM4 14H2V6h2v8Zm14 0h-2V6h2v8ZM6 6H4V4h2v2Zm10 0h-2V4h2v2Zm-2-2H6V2h8v2Z"]
        case .subir:
            return ["M13 8h-2v2h2V8Zm-2 2H9v2h2v-2Zm4 0h-2v2h2v-2Zm-6 2H7v2h2v-2Zm8 0h-2v2h2v-2ZM7 14H5v2h2v-2Zm12 0h-2v2h2v-2Z"]
        case .bajar:
            return ["M13 16h-2v-2h2v2Zm-2-2H9v-2h2v2Zm4 0h-2v-2h2v2Zm-6-2H7v-2h2v2Zm8 0h-2v-2h2v2ZM7 10H5V8h2v2Zm12 0h-2V8h2v2Z"]
        case .visible:
            return ["M16 20H8v-2h8v2Zm-8-2H4v-2h4v2Zm12 0h-4v-2h4v2ZM4 16H2v-2h2v2Zm10-6h-2v2h2v-2h2v4h-2v2h-4v-2H8v-4h2V8h4v2Zm8 6h-2v-2h2v2ZM2 14H0v-4h2v4Zm22 0h-2v-4h2v4ZM4 10H2V8h2v2Zm18 0h-2V8h2v2ZM8 8H4V6h4v2Zm12 0h-4V6h4v2Zm-4-2H8V4h8v2Z"]
        case .oculto:
            return ["M0 10h2v4H0zm24 0h-2v4h2zm-8 0h-2v2h2zm-6 0H8v4h2zM2 8h2v2H2zm0 8h2v-2H2zm20-8h-2v2h2zm0 8h-2v-2h2zM4 6h4v2H4zm0 12h4v-2H4zM20 6h-4v2h4zM10 4h6v2h-6zM8 20h8v-2H8zm4-12h2v2h-2zm-2 6h4v2h-4zM8 8h2v2H8zm2 2h2v4h-2zm2 2h2v2h-2z",
                    "M6 6h2v2H6zM4 4h2v2H4zM2 2h2v2H2zm12 12h2v2h-2zm2 2h2v2h-2zm2 2h2v2h-2zm2 2h2v2h-2z"]
        case .fijado:
            return ["M6 2h12v2H6zM4 4h2v18H4zm14 0h2v18h-2zm-2 16h2v2h-2zm-2-2h2v2h-2zm-8 2h2v2H6zm2-2h2v2H8zm2-2h4v2h-4z"]
        case .casilla:
            return ["M4 2h16v2H4zm0 18h16v2H4zM2 4h2v16H2zm18 0h2v16h-2z"]
        case .casillaMarcada:
            return ["M4 2h16v2H4zm0 18h16v2H4zM2 4h2v16H2zm18 0h2v16h-2zM7 12h2v2H7zm2 2h2v2H9zm2-2h2v2h-2zm2-2h2v2h-2zm2-2h2v2h-2z"]
        case .texto:
            return ["M2 5h20v2H2zm0 6h12v2H2zm0 6h16v2H2z"]
        case .enlace:
            return ["M4 6h7v2H4zm0 10h7v2H4zM2 8h2v8H2zm18-2h-7v2h7zm0 10h-7v2h7zm2-8h-2v8h2zM7 11h10v2H7z"]
        case .imagen:
            return ["M4 2h16v2H4zm0 18h16v2H4zM2 4h2v16H2zm18 0h2v16h-2zm-4 8h2v2h-2zm-2 2h2v2h-2zm4 0h2v2h-2zm-8 0h2v2h-2zm2 2h2v2h-2zm2 2h2v2h-2z",
                    "M20 16h2v2h-2zM8 16h2v2H8zm-2 2h2v2H6zM8 6h2v2H8zM6 8h2v2H6zm2 2h2v2H8zm2-2h2v2h-2z"]
        case .archivos:
            return ["M9 3H7v14h2zM5 7H3v14h2zm12-6H9v2h8zm4 4h-2v12h2zm-2 12H9v2h10zm-4 4H5v2h10zm2-18h2v2h-2zm-4 0h2v6h-2z",
                    "M13 7h6v2h-6zM5 5h2v2H5zm10 14h2v2h-2z"]
        case .color:
            return ["M14 2h6v2h-6zm0 18h6v2h-6zM4 20h10v2H4zm8-16h2v16h-2zm8 0h2v16h-2zM2 16h2v4H2zm2-2h8v2H4zm12 2h2v2h-2zM6 12h2v2H6zM4 8h2v4H4zm2-2h4v2H6zm4 2h2v2h-2z"]
        case .deshacer:
            return ["M18 20h-6v-2h6v2Zm2-2h-2v-8h2v8Zm-10-4H8v-2H6v-2H4V8h2V6h2V4h2v4h8v2h-8v4Z"]
        case .otraPantalla:
            return ["M4 11v2h16v-2zm12 2v2h2v-2zm-2 2v2h2v-2zm-2 2v2h2v-2zm4-6V9h2v2z",
                    "M14 15V7h2v8zm-2 2V5h2v12z"]
        case .microfono:
            return ["M10 2h4v2h-4zM8 4h2v10H8zm2 10h4v2h-4zm4-10h2v10h-2zM4 10h2v6H4zm2 6h2v2H6zm2 2h8v2H8zm8-2h2v2h-2zm2-6h2v6h-2zm-7 10h2v2h-2z"]
        case .mudo:
            return ["M17 22h-2v-2h-2v-2h2V6h-2V4h2V2h2v20Zm-4-4h-2v-2h2v2ZM11 8v2H9v4h2v2H7V8h4Zm2 0h-2V6h2v2Z"]
        case .monitor:
            return ["M4 2h16v2H4zm0 18h16v2H4zM2 4h2v16H2zm18 0h2v16h-2zM7 11h2v6H7zm4-4h2v10h-2zm4 6h2v4h-2z"]
        case .portapapeles:
            return ["M4 6h2v14H4zm2 14h12v2H6zM18 6h2v14h-2zM6 4h2v2H6zm10 0h2v2h-2zm-6-2h4v2h-4zm0 4h4v2h-4zM8 2h2v6H8zm6 0h2v6h-2z"]
        case .mantenerActivo:
            return ["M4 4h16v2H4zm0 2h2v8H4zm2 8h10v2H6zm14-8h2v4h-2zm-2 4h2v2h-2zm-2-4h2v8h-2zM2 18h18v2H2z"]
        case .sonido:
            return ["M13 22h-2v-2H9v-2h2V6H9V4h2V2h2v20Zm-4-4H7v-2h2v2Zm10 0h-4v-2h4v2ZM7 10H5v4h2v2H3V8h4v2Zm14 6h-2V8h2v8Zm-4-2h-2v-4h2v4ZM9 8H7V6h2v2Zm10 0h-4V6h4v2Z"]
        case .brillo:
            return ["M13 22h-2v-3h2v3Zm-6-3H5v-2h2v2Zm12 0h-2v-2h2v2Zm-4-2H9v-2h6v2Zm-6-2H7V9h2v6Zm8 0h-2V9h2v6ZM5 13H2v-2h3v2Zm17 0h-3v-2h3v2Zm-7-4H9V7h6v2ZM7 7H5V5h2v2Zm12 0h-2V5h2v2Zm-6-2h-2V2h2v3Z"]
        case .textoPantalla:
            return ["M12 6h10v2H12zm0 4h10v2H12zM2 14h20v2H2zm0 4h20v2H2zM2 4h8v2H2zm3 2h2v6H5z",
                    "M3 10h6v2H3zM2 6h2v2H2zm6 0h2v2H8z"]
        case .grabar:
            return ["M20 17V7h2v10zm-2-2V9h2v6zM2 7h2v10H2zm14 0h2v10h-2zM4 5h12v2H4zm0 12h12v2H4z"]
        case .ventanas:
            return ["M4 3h16v2H4zm0 16h16v2H4zM2 5h2v14H2zm18 0h2v14h-2zM4 7h16v2H4zm8-2h2v2h-2zm4 0h2v2h-2z"]
        case .cerrarUltima:
            return ["M3 19h18v2H3zM5 5h2v14H5zm2-2h10v2H7zm10 2h2v14h-2zm-8 6h2v2H9z"]
        case .discos:
            return ["M6 7h4v2H6zm0 8h4v2H6zM2 5h2v14H2zm18 0h2v14h-2zM4 19h16v2H4zM4 3h16v2H4zm0 8h16v2H4z"]
        case .limpieza:
            return ["M18 22H6V20H18V22ZM9 6H15V4H17V6H22V8H20V20H18V8H6V20H4V8H2V6H7V4H9V6ZM15 4H9V2H15V4Z"]
        case .desinstalar:
            return ["M15 18h6v2H7v-2h6v-2h2v2Zm-8 0H5v-2h2v2Zm-2-2H3v-2h2v2Zm12 0h-2v-2h2v2ZM7 14H5v-2h2v2Zm8 0h-2v-2h2v2Zm4 0h-2v-2h2v2ZM9 12H7v-2h2v2Zm4 0h-2v-2h2v2Zm8 0h-2v-2h2v2Zm-10-2H9V8h2v2Zm8 0h-2V8h2v2Zm-6-2h-2V6h2v2Zm4 0h-2V6h2v2Zm-2-2h-2V4h2v2Z"]
        case .actualizarApps:
            return ["M10 20h4v2h-4zm0-16h4V2h-4zm0 6h4v2h-4zm4 8h4v2h-4zm0-12h4V4h-4zm0 2h4v2h-4zm4 8h4v2h-4zm0-8h4V6h-4zM6 18h4v2H6zM6 6h4V4H6zm0 2h4v2H6zm-4 8h4v2H2zm0-8h4V6H2z",
                    "M2 6h2v12H2zm18 0h2v12h-2zm-8 6h2v8h-2zm-2-6h4v2h-4z"]
        case .cuentagotas:
            return ["M3 15h2v4H3zm2 4h4v2H5zm0-6h2v2H5zm4 4h2v2H9zm-2-6h2v2H7zm4 4h2v2h-2zM9 9h2v2H9zm4 4h2v2h-2zm-2-6h2v2h-2zM9 5h2v2H9zm2-2h2v2h-2zm2 2h2v2h-2zm2-2h2v2h-2zm2-2h2v2h-2zm2 2h2v2h-2zm2 2h2v2h-2zm-2 2h2v2h-2zm-2 2h2v2h-2zm2 2h2v2h-2zm-2 2h2v2h-2zm-4-4h2v2h-2zm2 2h2v2h-2zM1 19h2v4H1z",
                    "M1 21h4v2H1z"]
        case .puertos:
            return ["M16 18h-3v4h-2v-4H8v-2h8v2Zm-8-2H6v-2h2v2Zm10 0h-2v-2h2v2Zm-8-9h4V2h2v5h5v2h-1v5h-2V9H6v5H4V9H3V7h5V2h2v5Z"]
        case .avisosMac:
            return ["M9 2h6v2H9zM7 4h2v2H7zm8 0h2v2h-2zM5 6h2v7H5zm12 0h2v7h-2zM3 13h2v4H3zm16 0h2v4h-2z",
                    "M3 15h18v2H3zm5 3h2v2H8zm6 0h2v2h-2zm-4 2h4v2h-4z"]
        }
    }

    /// El mismo dibujo en los juegos de trazo de la app. El de la marca es uno solo en todos los estilos.
    var archivo: String? {
        switch self {
        case .glifo: nil
        case .refrescar: "reload"
        case .aviso: "square-alert"
        case .descarga: "download"
        case .chevronDerecha: "chevron-right"
        case .chevronIzquierda: "chevron-left"
        case .masAcciones: "more-vertical"
        case .enlaceExterno: "external-link"
        case .ajustes: "settings-cog"
        case .anadir: "plus-box"
        case .cerrar: "close"
        case .mensaje: "message"
        case .deshacer: "undo"
        case .otraPantalla: "arrow-right"
        case .microfono: "mic"
        case .mudo: "volume"
        case .buscar: "search"
        case .subir: "chevron-up"
        case .bajar: "chevron-down"
        case .visible: "eye"
        case .oculto: "eye-off"
        case .fijado: "bookmark"
        case .casilla: "checkbox"
        case .casillaMarcada: "checkbox-on"
        case .texto:
            "text-align-left"
        case .enlace: "link"
        case .imagen: "image"
        case .archivos: "files"
        case .color: "colors-swatch"
        case .monitor: "chart"
        case .portapapeles: "clipboard"
        case .mantenerActivo: "coffee"
        case .sonido: "volume-2"
        case .brillo: "sun"
        case .textoPantalla: "text-start-t"
        case .grabar: "video"
        case .ventanas: "app-windows"
        case .cerrarUltima: "door-closed"
        case .discos: "server"
        case .limpieza: "trash"
        case .desinstalar: "eraser"
        case .actualizarApps: "package"
        case .cuentagotas: "pipette"
        case .puertos: "plug"
        case .avisosMac: "bell"
        }
    }
}

/// Icono del panel con el juego del estilo elegido, como en la app: píxel, línea, sólido, duotono o a mano. `lado` es el
/// hueco; el dibujo mide lo que en la app, 12 puntos los de píxel (ahí cada cuadro cae entero) y 16 los de trazo.
struct VistaIconoBarra: View {
    let icono: IconoBarra
    var lado: CGFloat = 14
    var color: Color = DisenoBarra.texto
    /// Sin él, el del estilo que lleva la barra.
    var juego: EstiloIconos?

    var body: some View {
        let juego = juego ?? AspectoBarra.compartido.ficha.iconos
        Group {
            if let imagen = JuegoIconosBarra.imagen(icono, juego) {
                Image(nsImage: imagen).renderingMode(.template).foregroundStyle(color)
            } else {
                let cuerpo = icono == .glifo ? lado : JuegoIconosBarra.ladoPixel
                RutaIcono(icono: icono, lado: cuerpo).fill(color).frame(width: cuerpo, height: cuerpo)
            }
        }
        .frame(width: lado, height: lado)
        // Junto a un texto, centrado con sus mayúsculas y no apoyado en la línea base.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        .accessibilityHidden(true)
    }
}

/// El icono de una utilidad fuera de la barra: la app lo pinta en su buscador con su propio estilo.
public struct IconoUtilidadBarra: View {
    let id: IdUtilidadBarra
    let juego: EstiloIconos
    let color: Color

    public init(id: IdUtilidadBarra, juego: EstiloIconos, color: Color) { (self.id, self.juego, self.color) = (id, juego, color) }

    public var body: some View { VistaIconoBarra(icono: id.icono, lado: 16, color: color, juego: juego) }
}

/// Los juegos de trazo viajan una sola vez, en la app que contiene a la barra (`Iconos/iconos-<juego>.json`). Si no se
/// encuentran, queda el de píxel, que va en el código: nunca un hueco.
@MainActor
enum JuegoIconosBarra {
    static let ladoPixel: CGFloat = 12
    static let ladoTrazo: CGFloat = 16

    private static var leidos: [EstiloIconos: [String: String]] = [:]
    private static var imagenes: [String: NSImage] = [:]

    static func imagen(_ icono: IconoBarra, _ juego: EstiloIconos) -> NSImage? {
        guard juego != .pixel, let archivo = icono.archivo else { return nil }
        let clave = "\(juego.rawValue)/\(archivo)"
        if let guardada = imagenes[clave] { return guardada }
        guard let svg = todos(juego)[archivo], let imagen = NSImage(data: Data(svg.utf8)) else { return nil }
        imagen.size = NSSize(width: ladoTrazo, height: ladoTrazo)
        imagen.isTemplate = true
        imagenes[clave] = imagen
        return imagen
    }

    static func todos(_ juego: EstiloIconos) -> [String: String] {
        if let leido = leidos[juego] { return leido }
        let leido = RecursosAppBarra.url("Iconos/iconos-\(juego.rawValue)", tipo: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        leidos[juego] = leido
        return leido
    }
}

/// El mismo icono como imagen de AppKit, para las etiquetas de un `Menu`, que no pinta los trazos hechos con `Shape`:
/// el disparador quedaba en blanco. Se entrega como plantilla, así hereda el color del menú.
struct ImagenIconoBarra: View {
    let icono: IconoBarra
    var lado: CGFloat = 14
    var color: Color = DisenoBarra.texto

    var body: some View {
        Image(nsImage: JuegoIconosBarra.imagen(icono, AspectoBarra.compartido.ficha.iconos)
            ?? ImagenesIconoBarra.imagen(icono: icono, lado: JuegoIconosBarra.ladoPixel))
            .renderingMode(.template)
            .frame(width: lado, height: lado)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

@MainActor
enum ImagenesIconoBarra {
    private static var cache: [String: NSImage] = [:]

    static func imagen(icono: IconoBarra, lado: CGFloat) -> NSImage {
        let clave = "\(icono.rawValue)-\(Int((lado * 2).rounded()))"
        if let guardada = cache[clave] { return guardada }
        let px = max(2, Int((lado * 2).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            return NSImage(size: NSSize(width: lado, height: lado))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.black.setFill()
        // El lienzo de AppKit crece hacia arriba y el de los trazos hacia abajo.
        let trazo = RutaSVGBarra.path(icono.trazos, lado: CGFloat(px))
            .applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(px)))
        NSBezierPath(cgPath: trazo.cgPath).fill()
        NSGraphicsContext.restoreGraphicsState()
        let imagen = NSImage(size: NSSize(width: lado, height: lado))
        imagen.addRepresentation(rep)
        imagen.isTemplate = true
        cache[clave] = imagen
        return imagen
    }
}

private struct RutaIcono: Shape {
    let icono: IconoBarra
    let lado: CGFloat

    func path(in rect: CGRect) -> Path {
        RutaSVGBarra.path(icono.trazos, lado: lado)
    }
}

enum RutaSVGBarra {
    /// Subconjunto de SVG que usan los iconos: M, m, L, l, H, h, V, v, C, c y Z.
    /// Las rutas de pixelarticons son rectángulos alineados a la rejilla de 24;
    /// el símbolo de Brida añade curvas.
    static func path(_ trazos: [String], lado: CGFloat) -> Path {
        var resultado = Path()
        for trazo in trazos { resultado.addPath(interpretar(trazo)) }
        return resultado.applying(CGAffineTransform(scaleX: lado / 24, y: lado / 24))
    }

    private static func interpretar(_ texto: String) -> Path {
        var camino = Path()
        var indice = texto.startIndex
        var comando: Character = "M"
        var actual = CGPoint.zero
        var inicio = CGPoint.zero
        var controlPrevio: CGPoint?

        func numero() -> CGFloat? {
            while indice < texto.endIndex, texto[indice] == " " || texto[indice] == "," {
                indice = texto.index(after: indice)
            }
            guard indice < texto.endIndex else { return nil }
            let comienzo = indice
            if texto[indice] == "-" || texto[indice] == "+" { indice = texto.index(after: indice) }
            var punto = false
            while indice < texto.endIndex {
                let caracter = texto[indice]
                if caracter.isNumber {
                    indice = texto.index(after: indice)
                } else if caracter == "." && !punto {
                    punto = true
                    indice = texto.index(after: indice)
                } else if caracter == "e" || caracter == "E" {
                    indice = texto.index(after: indice)
                    if indice < texto.endIndex, texto[indice] == "-" || texto[indice] == "+" {
                        indice = texto.index(after: indice)
                    }
                } else {
                    break
                }
            }
            guard comienzo < indice else { return nil }
            return CGFloat(Double(texto[comienzo..<indice]) ?? 0)
        }

        while indice < texto.endIndex {
            while indice < texto.endIndex, texto[indice] == " " || texto[indice] == "," {
                indice = texto.index(after: indice)
            }
            guard indice < texto.endIndex else { break }
            let caracter = texto[indice]
            if caracter.isLetter {
                comando = caracter
                indice = texto.index(after: indice)
                if comando == "Z" || comando == "z" {
                    camino.closeSubpath()
                    actual = inicio
                    controlPrevio = nil
                    continue
                }
            }
            switch comando {
            case "M", "m":
                guard let x = numero(), let y = numero() else { return camino }
                actual = comando == "m" ? CGPoint(x: actual.x + x, y: actual.y + y) : CGPoint(x: x, y: y)
                camino.move(to: actual)
                inicio = actual
                controlPrevio = nil
                comando = comando == "m" ? "l" : "L"
            case "L", "l":
                guard let x = numero(), let y = numero() else { return camino }
                actual = comando == "l" ? CGPoint(x: actual.x + x, y: actual.y + y) : CGPoint(x: x, y: y)
                camino.addLine(to: actual)
                controlPrevio = nil
            case "H", "h":
                guard let x = numero() else { return camino }
                actual.x = comando == "h" ? actual.x + x : x
                camino.addLine(to: actual)
                controlPrevio = nil
            case "V", "v":
                guard let y = numero() else { return camino }
                actual.y = comando == "v" ? actual.y + y : y
                camino.addLine(to: actual)
                controlPrevio = nil
            case "C", "c":
                guard let x1 = numero(), let y1 = numero(), let x2 = numero(), let y2 = numero(),
                      let x = numero(), let y = numero() else { return camino }
                let relativo = comando == "c"
                let c1 = relativo ? CGPoint(x: actual.x + x1, y: actual.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = relativo ? CGPoint(x: actual.x + x2, y: actual.y + y2) : CGPoint(x: x2, y: y2)
                let destino = relativo ? CGPoint(x: actual.x + x, y: actual.y + y) : CGPoint(x: x, y: y)
                camino.addCurve(to: destino, control1: c1, control2: c2)
                controlPrevio = c2
                actual = destino
            default:
                return camino
            }
        }
        _ = controlPrevio
        return camino
    }
}
