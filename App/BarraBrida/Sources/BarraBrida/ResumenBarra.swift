//
//  ResumenBarra.swift — el estado en pocas palabras, para el menú del Dock
//
//  Solo deriva cifras de lo que ya leyó el lector, desde la misma instantánea que usa la barra.
//

import Foundation
import GestorModelosCore

public struct ResumenBarra: Equatable, Sendable {
    public let modelosCargados: Int
    public let descargasEnCurso: Int
    public let descargasPausadas: Int
    public let avisos: Int
    /// Hay al menos un aviso de severidad de error.
    public let hayErrores: Bool
    public let cuentasVinculadas: Int
    public let cuentasTotales: Int
    public let generaciones: GeneracionesBarra
    /// Perfil de rendimiento activo; Equilibrado si la instantánea no lo trae.
    public let perfilRendimiento: String

    public init(_ instantanea: InstantaneaBarra) {
        modelosCargados = instantanea.modelosCargados.count
        descargasEnCurso = instantanea.descargasEnCurso.count
        descargasPausadas = instantanea.descargasPausadas.count
        avisos = ConteoAvisosBrida.pendientes(severidades: instantanea.avisos.compactMap(\.severidad))
        hayErrores = instantanea.avisos.contains { $0.severidad == "error" }
        cuentasVinculadas = instantanea.cuentas.filter(\.vinculada).count
        cuentasTotales = instantanea.cuentas.count
        generaciones = instantanea.generaciones
        perfilRendimiento = instantanea.perfilRendimiento ?? TextosZona02e.t("barra.perfil.equilibrado")
    }

    /// Salud en una palabra: lo que la persona necesita saber sin abrir el panel.
    public var salud: String { Self.textoSalud(avisos: avisos, hayErrores: hayErrores) }

    public static func textoSalud(avisos: Int, hayErrores: Bool) -> String {
        if hayErrores { return TextosZona02e.t("barra.salud.atencion") }
        if avisos > 0 { return avisos == 1 ? TextosZona02e.t("barra.salud.aviso-uno") : TextosZona02e.t("barra.salud.avisos", avisos) }
        return TextosZona02e.t("barra.salud.correcta")
    }
}
