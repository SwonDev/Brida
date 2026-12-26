//
//  PresentacionLicenciaCivitai.swift — matriz comercial en lenguaje claro
//
//  Las cuatro filas de Civitai (Any, Image, RentCivit, Sell) se dicen con el
//  valor que declara el backend y `nil` se muestra como «No indicado». La
//  licencia nunca se resume como «libre» si alguna fila lo niega: el resumen
//  solo existe cuando TODAS las filas permiten el uso comercial.
//

import Foundation

public struct FilaLicenciaCivitai: Sendable, Equatable, Identifiable {
    public let clave: String
    public let titulo: String
    public let valor: String
    /// `true` si la fila permite, `false` si lo niega y `nil` si no consta.
    public let permite: Bool?

    public var id: String { clave }
}

public enum PresentacionLicenciaCivitai {
    public static var noIndicado: String { TextosZona02e.t("core.presentacion-licencia-civitai.no-indicado") }
    public static var permitido: String { TextosZona02e.t("core.presentacion-licencia-civitai.permitido") }
    public static var noPermitido: String { TextosZona02e.t("core.presentacion-licencia-civitai.no-permitido") }

    /// Filas de la matriz comercial tal como las presenta Civitai.
    public static func matriz(_ permisos: PermisosCivitai?) -> [FilaLicenciaCivitai] {
        let m = permisos?.matriz
        let comercial = Set((permisos?.allowCommercialUse ?? []).map { $0.lowercased() })
        let sinDato = comercial.isEmpty && m == nil

        func fila(_ clave: String, _ titulo: String, _ permite: Bool?) -> FilaLicenciaCivitai {
            FilaLicenciaCivitai(clave: clave, titulo: titulo,
                                valor: texto(permite), permite: permite)
        }
        func contiene(_ claves: [String]) -> Bool { claves.contains { comercial.contains($0) } }

        let cualquiera: Bool? = sinDato ? nil
            : (m?.alguno ?? (comercial.contains("none") ? false : !comercial.isEmpty))
        let imagenes: Bool? = sinDato ? nil : (m?.venderImagenes ?? contiene(["image"]))
        let alquiler: Bool? = sinDato ? nil
            : (m?.serviciosDePago ?? contiene(["rentcivit", "rent"]))
        let vender: Bool? = sinDato ? nil : (m?.venderModelo ?? contiene(["sell", "sellmerge"]))

        return [
            fila("any", TextosZona02e.t("core.presentacion-licencia-civitai.cualquier-uso-comercial"), cualquiera),
            fila("image", TextosZona02e.t("core.presentacion-licencia-civitai.vender-imagenes"), imagenes),
            fila("rentcivit", TextosZona02e.t("core.presentacion-licencia-civitai.alquiler-civitai"), alquiler),
            fila("sell", TextosZona02e.t("core.presentacion-licencia-civitai.vender-modelo"), vender),
        ]
    }

    /// Resto de condiciones del modelo, en el mismo lenguaje.
    public static func condiciones(_ permisos: PermisosCivitai?) -> [FilaLicenciaCivitai] {
        let m = permisos?.matriz
        func fila(_ clave: String, _ titulo: String, _ valor: Bool?) -> FilaLicenciaCivitai {
            FilaLicenciaCivitai(clave: clave, titulo: titulo, valor: texto(valor), permite: valor)
        }
        return [
            fila("nocredit", TextosZona02e.t("core.presentacion-licencia-civitai.usar-sin-dar-credito"), m?.sinCredito ?? permisos?.allowNoCredit),
            fila("derivados", TextosZona02e.t("core.presentacion-licencia-civitai.crear-derivados"), m?.derivados ?? permisos?.allowDerivatives),
            fila("otra-licencia", TextosZona02e.t("core.presentacion-licencia-civitai.publicar-con-otra-licencia"),
                 m?.licenciaDistinta ?? permisos?.allowDifferentLicense),
            fila("en-civitai", TextosZona02e.t("core.presentacion-licencia-civitai.solo-dentro-civitai"), m?.enCivitai),
        ]
    }

    /// Resumen honesto: solo hay uno cuando toda la matriz permite. Nunca «libre»
    /// si alguna fila lo niega o no consta.
    public static func resumen(_ permisos: PermisosCivitai?) -> String? {
        let filas = matriz(permisos)
        guard filas.allSatisfy({ $0.permite == true }) else { return nil }
        return TextosZona02e.t("core.presentacion-licencia-civitai.uso-comercial-permitido-todos-casos")
    }

    /// `true` si alguna fila de la matriz niega explícitamente un uso.
    public static func algunaNiega(_ permisos: PermisosCivitai?) -> Bool {
        matriz(permisos).contains { $0.permite == false }
    }

    private static func texto(_ valor: Bool?) -> String {
        guard let valor else { return noIndicado }
        return valor ? permitido : noPermitido
    }
}
