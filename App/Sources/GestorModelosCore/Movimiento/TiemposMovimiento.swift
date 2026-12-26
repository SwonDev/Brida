//
//  TiemposMovimiento.swift — las duraciones de Brida, comunes a la app y a la barra de menús
//

import Foundation

/// Segundos de cada paso del lenguaje de movimiento de DESIGN.md. La curva la pone cada interfaz.
public enum TiemposMovimiento {
    /// Hover, pulsación y fundidos de contenido.
    public static let rapido = 0.12
    /// Cambios de estado en el sitio y desplazamientos dentro de una vista.
    public static let estandar = 0.20
    /// Algo que aparece o se despliega.
    public static let entrada = 0.28
    /// Algo que se va o se pliega: más corto que la entrada.
    public static let salida = 0.16
}
