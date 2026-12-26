//
//  VistaMotores+Comparador.swift — comparador A/B de medidas publicadas
//
//  Cada cifra lleva su versión y fecha. Si un motor no publica el punto, se
//  muestra «Sin dato»: nunca se rellena ni se compara con otra longitud.
//

import GestorModelosCore
import SwiftUI

private struct CeldaComparativa: Identifiable {
    let titulo: String
    let izquierda: String?
    let derecha: String?
    let mejor: Int?
    var id: String { titulo }

    init(_ titulo: String, _ izquierda: String?, _ derecha: String?, mejor: Int? = nil) {
        self.titulo = titulo
        self.izquierda = izquierda
        self.derecha = derecha
        self.mejor = mejor
    }
}

/// Columnas del comparador: la magnitud ocupa el ancho sobrante; las cifras, a la derecha.
private nonisolated enum ColumnaComparativa: Hashable, Sendable { case magnitud, motorA, motorB }

struct ComparadorABVista: View {
    let curvas: RespuestaCurvas
    let modelo: String
    let motorA: String
    let motorB: String

    private func hoja(_ motor: String, _ tipo: String) -> HojaCurva? {
        curvas.hoja(modelo: modelo, motor: motor, tipo: tipo)
    }

    private func punto(_ motor: String, _ tipo: String, _ longitud: Int) -> PuntoCurva? {
        curvas.puntos(modelo: modelo, motor: motor, tipo: tipo)
            .first { $0.longitud == longitud }
    }

    private func numero(_ valor: Double?) -> String? { valor.map { FormatoNumeros.decimal($0, fraccion: 2...2) } }

    private func texto(_ cifra: String?) -> String { cifra ?? TextosZona02d.t("comun.sin-dato") }

    private var celdas: [CeldaComparativa] {
        let preA = punto(motorA, "prefill", 8192)?.detalle
        let preB = punto(motorB, "prefill", 8192)?.detalle
        let decA = punto(motorA, "decode-profundidad", 32768)?.detalle
        let decB = punto(motorB, "decode-profundidad", 32768)?.detalle
        return [
            CeldaComparativa(TextosZona02d.t("motores.comparador.frio-8k"), numero(preA?.ttftFrioS), numero(preB?.ttftFrioS),
                             mejor: Self.menor(preA?.ttftFrioS, preB?.ttftFrioS)),
            CeldaComparativa(TextosZona02d.t("motores.comparador.caliente-8k"), numero(preA?.ttftCalienteS), numero(preB?.ttftCalienteS),
                             mejor: Self.menor(preA?.ttftCalienteS, preB?.ttftCalienteS)),
            CeldaComparativa(TextosZona02d.t("motores.comparador.generacion-32k"), numero(decA?.decodeTokS), numero(decB?.decodeTokS),
                             mejor: Self.mayor(decA?.decodeTokS, decB?.decodeTokS)),
            CeldaComparativa(TextosZona02d.t("motores.comparador.dos-usuarios"),
                             numero(hoja(motorA, "paralelo-2")?.tokSAgregado),
                             numero(hoja(motorB, "paralelo-2")?.tokSAgregado),
                             mejor: Self.mayor(hoja(motorA, "paralelo-2")?.tokSAgregado,
                                               hoja(motorB, "paralelo-2")?.tokSAgregado)),
            CeldaComparativa(TextosZona02d.t("motores.comparador.benchmark"), numero(hoja(motorA, "benchmark")?.tokSMediana),
                             numero(hoja(motorB, "benchmark")?.tokSMediana),
                             mejor: Self.mayor(hoja(motorA, "benchmark")?.tokSMediana,
                                               hoja(motorB, "benchmark")?.tokSMediana)),
        ]
    }

    private static func menor(_ a: Double?, _ b: Double?) -> Int? {
        guard let a, let b else { return nil }
        return a == b ? nil : (a < b ? 0 : 1)
    }

    private static func mayor(_ a: Double?, _ b: Double?) -> Int? {
        guard let a, let b else { return nil }
        return a == b ? nil : (a > b ? 0 : 1)
    }

    private var columnas: [ColumnaTabla<ColumnaComparativa>] {
        [
            ColumnaTabla(.magnitud, TextosZona02d.t("motores.comparador.magnitud"), ancho: .flexible(minimo: 160)),
            ColumnaTabla(.motorA, TextosZona02d.t("motores.comparador.columna-a", "\(motorA)"), ancho: .fijo(96), alineacion: .fin),
            ColumnaTabla(.motorB, TextosZona02d.t("motores.comparador.columna-b", "\(motorB)"), ancho: .fijo(96), alineacion: .fin),
        ]
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.comparador.titulo"), detalle: TextosZona02d.t("motores.comparador.detalle")) {
            TablaBrida(tabla: "comparador-motores", columnas: columnas, datos: celdas) { celda in
                FilaTablaBrida(tabla: "comparador-motores", columnas: columnas) { columna in
                    switch columna.clave {
                    case .magnitud:
                        Text(celda.titulo).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).medirContenidoTabla()
                    case .motorA:
                        valor(celda.izquierda, mejor: celda.mejor == 0).medirContenidoTabla()
                    case .motorB:
                        valor(celda.derecha, mejor: celda.mejor == 1).medirContenidoTabla()
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02d.t("motores.comparador.celda-accesible", celda.titulo, texto(celda.izquierda), texto(celda.derecha)))
            }
            if versionesDistintas {
                Text(TextosZona02d.t("motores.comparador.versiones-distintas"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(TextosZona02d.t("motores.comparador.medido", "\(FormatoNumeros.fecha(texto: hoja(motorA, "benchmark")?.fecha))", "\(FormatoNumeros.fecha(texto: hoja(motorB, "benchmark")?.fecha))"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func valor(_ cifra: String?, mejor: Bool) -> some View {
        Text(texto(cifra)).font(Estilo.mono(12)).monospacedDigit()
            .foregroundStyle(cifra == nil ? Estilo.textoSecundario : (mejor ? Estilo.estadoActivo : Estilo.textoEnfasis))
    }

    private var versionesDistintas: Bool {
        let a = hoja(motorA, "benchmark")?.versionMotor
        let b = hoja(motorB, "benchmark")?.versionMotor
        return a != nil && b != nil && a != b
    }
}
