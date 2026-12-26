//
//  VistaAjustes+Acerca.swift — identidad oficial de la marca Brida
//
//  Se usan el icono y el wordmark de `marca/`, empaquetados por empaquetar.sh.
//  No se sustituyen por un glifo genérico ni por texto dibujado.
//

import SwiftUI

nonisolated enum VersionBrida {
    static var visible: String {
        let info = Bundle.main.infoDictionary
        return etiqueta(
            version: info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String
        )
    }

    static func etiqueta(version: String?, build: String?) -> String {
        func limpia(_ valor: String?) -> String? {
            guard let valor else { return nil }
            let recortado = valor.trimmingCharacters(in: .whitespacesAndNewlines)
            return recortado.isEmpty ? nil : recortado
        }
        let version = limpia(version)
        let build = limpia(build)
        switch (version, build) {
        case let (.some(version), .some(build)):
            return TextosZona02c.t("acerca.version-compilacion", version, build)
        case let (.some(version), .none):
            return version
        case let (.none, .some(build)):
            return TextosZona02c.t("acerca.compilacion", build)
        case (.none, .none):
            return TextosZona02c.t("acerca.desarrollo")
        }
    }
}

struct AcercaBridaVista: View {
    let preferencias: PreferenciasApp
    @State private var licenciasAbiertas = false

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("acerca.titulo"),
                   detalle: TextosZona02c.t("acerca.detalle")) {
            SelloMarcaBrida()
            FilaClaveValor(TextosZona02c.t("acerca.aplicacion"), "Brida", anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("acerca.version"), VersionBrida.visible, anchoClave: 120)
            // Créditos de terceros: logotipos de fabricantes y iconos de interfaz, ambos MIT.
            FilaClaveValor(TextosZona02c.t("acerca.logotipos"), TextosZona02c.t("acerca.logotipos-valor"),
                           anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("acerca.iconos"), TextosZona02c.t("acerca.iconos-valor"), anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("acerca.licencia"), TextosZona02c.t("acerca.licencia-valor"), anchoClave: 120)
            Button(TextosZona02c.t("acerca.licencias.abrir")) { licenciasAbiertas = true }
                .buttonStyle(.bridaSecundario)
        }
        .hojaBrida(isPresented: $licenciasAbiertas, titulo: TextosZona02c.t("acerca.licencias.titulo"), anchoMaximo: 820) {
            HojaLicenciasTerceros()
        }
        .anclaAjuste("acerca.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var acerca: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "acerca", titulo: TextosZona02c.t("acerca.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "acerca.panel", control: TextosZona02c.t("acerca.control"),
                    terminos: ["acerca", "versión", "version", "licencia", "licencias", "terceros",
                               "código abierto", "codigo abierto", "créditos", "creditos", "marca"]),
            ])
    }
}
