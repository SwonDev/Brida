//
//  HacerSitio.swift — encender algo que no cabe apagando antes otro modelo
//
//  Lo que se dice y se ofrece es lo mismo en el Inventario, la ficha, el Estudio y la barra de menús: el botón nombra lo que
//  se apaga y, al lado, qué se pierde. Quién se apaga lo decide el servicio.
//

import Foundation

public enum HacerSitio {
    /// «Apagar Qwen4 y cargar», o «Apagar 2 modelos y cargar».
    public static func cargar(apagando nombres: [String]) -> String {
        boton("core.hacer-sitio.cargar", nombres)
    }

    /// «Apagar Qwen4 y seguir», para lo que ya está esperando.
    public static func seguir(apagando nombres: [String]) -> String {
        boton("core.hacer-sitio.seguir", nombres)
    }

    /// Qué se pierde: «Qwen4 dejará de estar encendido y, al volver a usarlo, tendrá que cargarse otra vez.»
    public static func queSePierde(_ nombres: [String]) -> String {
        TextosZona02e.t(nombres.count == 1 ? "core.hacer-sitio.pierde-uno" : "core.hacer-sitio.pierde-varios",
                        nombres.formatted(.list(type: .and).locale(IdiomaApp.localeActiva)))
    }

    private static func boton(_ clave: String, _ nombres: [String]) -> String {
        nombres.count == 1 ? TextosZona02e.t("\(clave)-uno", nombres[0]) : TextosZona02e.t("\(clave)-varios", nombres.count)
    }
}
