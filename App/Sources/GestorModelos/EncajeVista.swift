//
//  EncajeVista.swift — «Cabe», «No cabe» o qué lo impide, con lo que ocupa
//
//  Una sola forma de decirlo en las filas, las tarjetas y las fichas de los dos exploradores. El veredicto
//  es el del gestor (`EncajeCatalogo`); aquí solo se escribe y se explica.
//

import GestorModelosCore
import SwiftUI

enum PresentacionEncaje {
    /// Sin encaje todavía: el gestor lo está mirando.
    static func veredicto(_ encaje: EncajeCatalogo?) -> String {
        guard let encaje else { return TextosZona02d.t("encaje.comprobando") }
        if encaje.version != nil { return TextosZona02e.t("encaje.cabe") }
        return switch encaje.cabe {
        case true: TextosZona02e.t("encaje.cabe")
        case false: TextosZona02d.t("encaje.no-cabe")
        case nil: TextosZona02d.t(claveSinVeredicto(encaje.razon))
        }
    }

    /// Lo que se sabe cuando no es «cabe» ni «no cabe». Se ha comprobado: lo que falta es otra cosa.
    private static func claveSinVeredicto(_ razon: String) -> String {
        switch razon {
        case "justo": "encaje.corto.justo"
        case "complemento": "encaje.corto.complemento"
        case "piezas_sueltas": "encaje.corto.piezas"
        case "sin_motor", "sin_archivos", "pesos_aparte": "encaje.corto.sin-uso"
        case "varios_modelos": "encaje.corto.varios"
        case "no_descargable": "encaje.corto.bloqueado"
        case "cuenta": "encaje.corto.cuenta"
        case "limite", "sin_respuesta": "encaje.corto.sin-respuesta"
        default: "encaje.corto.sin-medida"
        }
    }

    static func icono(_ encaje: EncajeCatalogo?) -> IconoBrida {
        guard let encaje else { return .enCurso }
        if encaje.version == nil, encaje.cabe == nil {
            return ["limite", "sin_respuesta", "sin_medida"].contains(encaje.razon) ? .cabeDesconocido : .informacion
        }
        return PresentacionCatalogo.simboloCabe(encaje.version == nil ? encaje.cabe : true)
    }

    static func color(_ encaje: EncajeCatalogo?) -> Color {
        switch encaje?.version == nil ? encaje?.cabe : true {
        case true: Estilo.estadoActivo
        case false: Estilo.estadoError
        case nil: Estilo.textoSecundario
        }
    }

    /// Por qué, en una frase y con las cifras de este Mac. Nil si aún no se ha comprobado.
    static func explicacion(_ encaje: EncajeCatalogo?) -> String? {
        guard let encaje else { return nil }
        if let version = encaje.version { return explicacion(version, original: encaje) }
        if encaje.buscaVersion == true { return TextosZona02d.t("encaje.version.buscando") }
        let memoria = encaje.memoriaGib.map { FormatoNumeros.gib($0) }
        let tope = encaje.topeGib.map { FormatoNumeros.gib($0) }
        switch encaje.razon {
        case "cabe", "no_cabe", "justo":
            guard let memoria, let tope else { return nil }
            // «Justo» es una de dos cosas: cabe solo, o faltan por contar las piezas que usa aparte.
            let justo = (encaje.memoriaGib ?? 0) > (encaje.topeGib ?? 0) ? "encaje.razon.justo-solo" : "encaje.razon.justo"
            let clave = ["cabe": "encaje.razon.cabe", "no_cabe": "encaje.razon.no-cabe"][encaje.razon] ?? justo
            return TextosZona02d.t(clave, memoria, tope)
        case "complemento": return TextosZona02d.t("encaje.razon.complemento")
        case "piezas_sueltas": return TextosZona02d.t("encaje.razon.piezas-sueltas")
        case "sin_motor": return TextosZona02d.t("encaje.razon.sin-motor")
        case "sin_archivos": return TextosZona02d.t("encaje.razon.sin-archivos")
        case "pesos_aparte": return TextosZona02d.t("encaje.razon.pesos-aparte")
        case "varios_modelos": return TextosZona02d.t("encaje.razon.varios-modelos")
        case "no_descargable": return TextosZona02d.t("encaje.razon.no-descargable")
        case "cuenta": return TextosZona02d.t("encaje.razon.cuenta")
        case "limite", "sin_respuesta": return TextosZona02d.t("encaje.razon.sin-respuesta")
        default: return TextosZona02d.t("encaje.razon.sin-medida")
        }
    }

    /// De quién es la versión que se descarga y por qué no el original.
    private static func explicacion(_ version: VersionQueCabe, original: EncajeCatalogo) -> String {
        let autor = LecturaResultadoHF.autor(version.repo) ?? version.repo
        guard original.cabe == false, let bytes = original.bytes else { return TextosZona02d.t("encaje.version.sin-uso", autor) }
        return TextosZona02d.t("encaje.version.no-cabe", autor, FormatoNumeros.bytes(bytes))
    }

    /// Lo que se descargaría: la versión que cabe o, sin ella, el original.
    static func bytes(_ encaje: EncajeCatalogo?) -> Int? { encaje?.version?.bytes ?? encaje?.bytes }

    /// «31,2 GB, cabe», para VoiceOver.
    static func etiqueta(_ encaje: EncajeCatalogo?) -> String {
        [bytes(encaje).map { FormatoNumeros.bytes($0) }, veredicto(encaje)].compactMap { $0 }.joined(separator: ", ")
    }
}

extension ItemCatalogo {
    /// Por qué cabe o no: la frase del encaje o, en una respuesta anterior a él, el motivo del gestor.
    var motivoEncajeVisible: String? { PresentacionEncaje.explicacion(encaje) ?? compatibilidadMotivo }
}

struct EncajeVista: View {
    let encaje: EncajeCatalogo?
    /// En columna, los GB encima del veredicto; en línea, a su lado.
    var enLinea = false
    var alineacion: HorizontalAlignment = .trailing

    /// La columna no cambia de ancho al llegar el veredicto: la lista no salta.
    static let anchoColumna: CGFloat = 116

    var body: some View {
        Group {
            if enLinea {
                HStack(spacing: Estilo.espacioControl) { tamano; veredicto }
            } else {
                VStack(alignment: alineacion, spacing: 2) { tamano; veredicto }
                    .frame(minHeight: 32)
            }
        }
        .fixedSize()
        .tooltipBrida(PresentacionEncaje.explicacion(encaje) ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PresentacionEncaje.etiqueta(encaje))
        .accessibilityHint(PresentacionEncaje.explicacion(encaje) ?? "")
    }

    @ViewBuilder
    private var tamano: some View {
        if let bytes = PresentacionEncaje.bytes(encaje) {
            Text(FormatoNumeros.bytes(bytes))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
        }
    }

    private var veredicto: some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(PresentacionEncaje.icono(encaje)).accessibilityHidden(true)
            Text(PresentacionEncaje.veredicto(encaje)).font(Estilo.mono(11)).lineLimit(1)
        }
        .foregroundStyle(PresentacionEncaje.color(encaje))
    }
}

/// Cabecera de una ficha: qué hace el modelo, si cabe y por qué. Lo mismo que decía su fila, explicado.
struct ResumenEncajeFicha: View {
    let item: ItemCatalogo
    let proveedor: ProveedorCatalogo

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(ParaQueSirve.frase(item, proveedor: proveedor))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
            EncajeVista(encaje: item.encaje, enLinea: true)
            if let explicacion = PresentacionEncaje.explicacion(item.encaje) {
                Text(explicacion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
