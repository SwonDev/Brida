//
//  VistaSemanticaFacetas.swift — facetas de la búsqueda semántica
//
//  Textos de las facetas y del modo de búsqueda, para la barra de filtros (BarraFiltrosBrida),
//  más los avisos de términos no reconocidos. Todo viene del contrato del backend; la vista
//  no interpreta la consulta por su cuenta.
//

import GestorModelosCore
import SwiftUI

enum PresentacionFaceta {
    /// Nombre de la faceta en la interfaz.
    static func nombre(_ clave: String) -> String {
        switch clave {
        case "fabricante": return TextosZona02d.t("semantica.fabricante")
        case "formato": return TextosZona02d.t("voz.formato")
        case "cuantizacion": return TextosZona02d.t("comun.cuantizacion")
        case "moe": return TextosZona02d.t("semantica.arquitectura")
        case "modalidad": return TextosZona02d.t("modalidad.modalidad")
        case "motor": return TextosZona02d.t("comun.motor")
        case "licencia": return TextosZona02d.t("comun.licencia")
        case "cabe": return TextosZona02d.t("semantica.cabe")
        case "tamano_gib": return TextosZona02d.t("x.ficha.tamano")
        default: return clave
        }
    }

    /// Texto de un valor para mostrar; «true»/«false» en las facetas booleanas.
    static func valor(_ clave: String, _ valor: String) -> String {
        switch (clave, valor) {
        case ("moe", "true"): return TextosZona02d.t("semantica.moe")
        case ("moe", "false"): return TextosZona02d.t("semantica.denso-minuscula")
        case ("cabe", "true"): return TextosZona02d.t("semantica.en-este-mac")
        case ("cabe", "false"): return TextosZona02d.t("semantica.no-cabe")
        case ("formato", _), ("cuantizacion", _): return valor.uppercased()
        default: return valor
        }
    }

    /// Texto de una faceta activa: «Formato: MLX», «MoE», «Cabe: en este Mac».
    static func texto(_ clave: String, _ filtros: FiltrosFacetas) -> String? {
        switch clave {
        case "fabricante": return filtros.fabricante.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0.capitalized)") }
        case "formato": return filtros.formato.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0.uppercased())") }
        case "cuantizacion": return filtros.cuantizacion.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0.uppercased())") }
        case "moe": return filtros.moe.map { $0 ? TextosZona02d.t("semantica.moe") : TextosZona02d.t("semantica.denso") }
        case "modalidad": return filtros.modalidad.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0)") }
        case "motor": return filtros.motor.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0)") }
        case "licencia": return filtros.licencia.map { TextosZona02d.t("voz.texto-2", "\(nombre(clave))", "\($0)") }
        case "cabe": return filtros.cabe == true ? TextosZona02d.t("semantica.cabe-en-este-mac") : nil
        case "tamano_gib":
            guard let r = filtros.tamanoGib else { return nil }
            let mín = r.min.map { FormatoNumeros.bytes(gib: $0) }
            let máx = r.max.map { FormatoNumeros.bytes(gib: $0) }
            switch (mín, máx) {
            case let (a?, b?): return TextosZona02d.t("semantica.rango-gib", "\(a)", "\(b)")
            case let (a?, nil): return TextosZona02d.t("semantica.minimo-gib", "\(a)")
            case let (nil, b?): return TextosZona02d.t("semantica.maximo-gib", "\(b)")
            default: return nil
            }
        default: return nil
        }
    }

    /// Modo de la línea de estado. Sin texto libre la búsqueda es solo por facetas.
    static func modo(modo: String, textoLibre: String) -> String {
        if textoLibre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return TextosZona02d.t("semantica.por-facetas") }
        return modo == "semantico" ? TextosZona02d.t("semantica.por-significado") : TextosZona02d.t("semantica.por-palabras-exactas")
    }

    /// Texto de un cabe de resultado con su fuente: «cabe (medido)» o «cabe (estimado)».
    static func cabe(_ facetas: FacetasDocumento?) -> String? {
        guard facetas?.cabe == true else { return nil }
        return facetas?.cabeFuente == "estimado" ? TextosZona02d.t("semantica.cabe-estimado") : TextosZona02d.t("semantica.cabe-medido")
    }
}

/// Avisos del backend: términos de la consulta que no se reconocen como faceta.
struct AvisosBusquedaVista: View {
    @Environment(AlmacenApp.self) private var almacen

    var body: some View {
        let avisos = almacen.busqueda.respuesta?.avisos ?? []
        ForEach(avisos, id: \.self) { aviso in
            Text(aviso)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
        }
    }
}
