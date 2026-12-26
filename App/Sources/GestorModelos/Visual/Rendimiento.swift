//
//  Rendimiento.swift — proyecciones visuales sobre la fuente única de Core
//
//  La cifra de rendimiento la decide `ResumenModelo` (GestorModelosCore):
//  benchmark publicado del motor actual; la prueba corta es solo orientativa.
//  Aquí solo se ordena para comparar motores y se proyectan los tiempos de
//  prompt de `modelos-control medidas`; no se calcula ninguna mediana propia.
//

import Foundation
import GestorModelosCore
import SwiftUI

nonisolated struct PromptMetrico: Sendable, Equatable, Identifiable {
    var id: String { "\(motor)|\(tipo)" }
    let motor: String
    let tipo: String
    let fecha: String
    let peticiones: Int?
    let ttftS: Double?
    let prefillP50S: Double?
    let prefillP90S: Double?
    let decodeTokS: Double?
    let promptP50: Int?
    let promptP90: Int?
    let fraccionConCache: Double?
    let origen: String

    nonisolated static func desde(_ registro: MedidaConContexto) -> PromptMetrico {
        let medida = registro.medida
        return PromptMetrico(
            motor: registro.motor, tipo: registro.tipo, fecha: FormatoNumeros.fecha(texto: medida.fecha),
            peticiones: medida.peticiones,
            ttftS: medida.ttftVisibleMedianaS,
            prefillP50S: medida.prefillP50S, prefillP90S: medida.prefillP90S,
            decodeTokS: medida.decodeTokSP50,
            promptP50: medida.promptTokensP50, promptP90: medida.promptTokensP90,
            fraccionConCache: medida.fraccionConCache,
            origen: medida.origen ?? TextosZona02d.t("rendimiento.medidas-publicadas")
        )
    }
}

nonisolated enum Rendimiento {
    /// Métricas de prompt del modelo: uso real derivado primero, benchmark después.
    static func prompt(modeloId: String, medidas: RespuestaMedidas?) -> [PromptMetrico] {
        guard let medidas else { return [] }
        let todas = medidas.medidas(modelo: modeloId)
        let validas = todas.filter { $0.medida.estado == "ok" }
        let derivadas = validas.filter { $0.tipo == "uso-real-derivado" }
        let fuente = derivadas.isEmpty ? validas.filter { $0.tipo == "benchmark" } : derivadas
        return fuente.prefix(2).map(PromptMetrico.desde)
    }

    /// Benchmarks publicados del modelo, del más rápido al más lento. Sale de
    /// `ResumenModelo` (Core), la única fuente de rendimiento de la app.
    static func comparativa(_ resumen: ResumenModelo) -> [RendimientoPublicado] {
        ([resumen.publicado].compactMap { $0 } + resumen.otrosMotores).sorted {
            $0.tokS == $1.tokS ? $0.motor < $1.motor : $0.tokS > $1.tokS
        }
    }

    /// «Más rápido» solo cuando hay al menos dos benchmarks publicados que comparar.
    static func esMasRapido(_ candidato: RendimientoPublicado, en comparativa: [RendimientoPublicado]) -> Bool {
        comparativa.count > 1 && comparativa.first == candidato
    }
}

// MARK: - Presentación única del rendimiento por modelo

/// Regla de rendimiento compartida por Inicio, Inventario y cualquier lista de
/// modelos: benchmark publicado del motor actual; si no hay, lo medido con el uso
/// real; después la prueba corta atenuada y rotulada; si tampoco hay, «Sin dato».
/// Ninguna vista decide esto por su cuenta (lo fija `PresentacionRendimientoTests`).
struct PresentacionRendimiento: Equatable, Sendable {
    enum Origen: Sendable, Equatable { case publicado, usoReal, pruebaCorta, medidasNoLeidas, sinDato }

    let origen: Origen
    /// Cifra o «Sin dato».
    let principal: String
    /// Calificativo bajo la cifra: «prueba corta» cuando no hay benchmark.
    let calificativo: String?
    /// Con qué motor y cuándo se midió, en una línea que cabe bajo la cifra.
    var procedencia: String?

    static var textoSinDato: String { TextosZona02d.t("comun.sin-dato") }
    static var textoPruebaCorta: String { TextosZona02d.t("rendimiento.prueba-corta") }
    static var textoUsoReal: String { TextosZona02d.t("rendimiento.uso-real") }
    static var textoDesactualizado: String { TextosZona02d.t("rendimiento.desactualizado") }

    /// La fila completa: las modalidades sin tok/s traen su propia métrica publicada.
    static func de(_ fila: FilaModelo) -> PresentacionRendimiento {
        guard let publicado = fila.rendimientoPublicado else { return de(fila.resumen) }
        return PresentacionRendimiento(origen: .publicado, principal: publicado.texto, calificativo: nil,
                                       procedencia: publicado.detalle)
    }

    private static func procedencia(_ clave: String, motor: String, fecha: String?) -> String {
        [TextosZona02d.t(clave, PresentacionEvento.motorPresentado(motor) ?? motor), fecha]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func de(_ resumen: ResumenModelo) -> PresentacionRendimiento {
        if let publicado = resumen.publicado {
            // Snapshot previo tras una lectura fallida: se conserva, marcado como desactualizado.
            return PresentacionRendimiento(
                origen: .publicado, principal: publicado.texto,
                calificativo: resumen.lecturaMedidas == .falloConSnapshotPrevio ? textoDesactualizado : nil,
                procedencia: procedencia("rendimiento.procedencia.benchmark", motor: publicado.motor,
                                         fecha: publicado.fechaTexto))
        }
        if let uso = resumen.usoReal {
            return PresentacionRendimiento(
                origen: .usoReal, principal: uso.texto, calificativo: textoUsoReal,
                procedencia: procedencia("rendimiento.procedencia.uso-real", motor: uso.motor, fecha: uso.fechaTexto))
        }
        if let prueba = resumen.orientativo {
            return PresentacionRendimiento(origen: .pruebaCorta, principal: prueba.texto,
                                           calificativo: textoPruebaCorta,
                                           procedencia: procedencia("rendimiento.procedencia.prueba-corta",
                                                                    motor: prueba.motor, fecha: prueba.fechaTexto))
        }
        // Un fallo de lectura no es «sin dato»: se dice que no se pudieron leer.
        if resumen.lecturaMedidas == .falloSinSnapshot {
            return PresentacionRendimiento(origen: .medidasNoLeidas, principal: LecturaMedidas.textoSinMedidas,
                                           calificativo: nil)
        }
        return PresentacionRendimiento(origen: .sinDato, principal: textoSinDato, calificativo: nil)
    }

    /// Una sola línea: «94,5 tok/s», «40,6 tok/s · prueba corta» o «Sin dato».
    var linea: String { [principal, calificativo].compactMap { $0 }.joined(separator: " · ") }
}

/// Celda de rendimiento de dos líneas máximo, alineada a la derecha.
struct CeldaRendimiento: View {
    let resumen: ResumenModelo
    /// Rendimiento real de una modalidad sin tok/s (imagen, vídeo, voz, música, 3D o
    /// servicios); si viene, sustituye a la presentación de benchmarks de lenguaje.
    var publicado: RendimientoInventario? = nil
    static let ancho: CGFloat = 112

    /// Un «/» seguido de letras no es punto de corte: «98,2 elementos/s» se parte
    /// solo en su espacio, nunca con una «s» sola en la línea siguiente.
    static func sinCorteEnUnidad(_ texto: String) -> String {
        texto.replacingOccurrences(of: "/", with: "/\u{2060}")
    }

    var body: some View {
        let presentacion = PresentacionRendimiento.de(resumen)
        Group {
            if let publicado {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Self.sinCorteEnUnidad(publicado.cifra))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2)
                    Text(publicado.pie ?? TextosZona02d.t("rendimiento.benchmark"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .multilineTextAlignment(.trailing).lineLimit(2)
                }
                .lineLimit(1)
            } else {
                switch presentacion.origen {
                case .publicado, .usoReal:
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Self.sinCorteEnUnidad(presentacion.principal))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2)
                        if let calificativo = presentacion.calificativo {
                            Text(calificativo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        }
                    }
                    .lineLimit(1)
                case .pruebaCorta:
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Self.sinCorteEnUnidad(presentacion.principal)).font(Estilo.mono(12)).monospacedDigit()
                            .multilineTextAlignment(.trailing).lineLimit(2)
                        Text(presentacion.calificativo ?? "").font(Estilo.procedencia)
                    }
                    .foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                case .medidasNoLeidas:
                    Text(presentacion.principal).font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                        .multilineTextAlignment(.trailing).lineLimit(2)
                case .sinDato:
                    Text(presentacion.principal).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .medirContenidoTabla()
        .frame(width: Self.ancho, alignment: .trailing)
        .tooltipBrida(publicado.map { TextosZona02d.t("comun.formato-dos-partes", "\($0.texto)", "\($0.detalle)") } ?? resumen.fuente)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(publicado.map { TextosZona02d.t("banda.texto", "\($0.texto)", "\($0.detalle)") } ?? presentacion.linea)
    }
}
