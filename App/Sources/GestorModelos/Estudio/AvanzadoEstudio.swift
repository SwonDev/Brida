//
//  AvanzadoEstudio.swift — lo que solo hace falta para afinar, plegado e igual en todas las modalidades
//

import GestorModelosCore
import SwiftUI

/// Motor, precisión, piezas y muestreo. Se recuerda abierto o cerrado para todo el Estudio.
struct AvanzadoEstudio<Contenido: View>: View {
    /// Lo de dentro que cambia el resultado aunque esté plegado («2 LoRA · Semilla fija»).
    var resumen: String?
    @ViewBuilder let contenido: Contenido
    @AppStorage(ClavesEstudio.avanzado) private var abierto = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            DesplegableBrida(TextosZona02c.t("estudio.avanzado"), recordado: $abierto, sangria: 0) {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { contenido }
                    .padding(.top, Estilo.espacioControl)
            }
            .accessibilityIdentifier("estudio.avanzado")
            if !abierto, let resumen {
                Text(resumen).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

nonisolated enum ClavesEstudio {
    static let avanzado = "estudio.avanzado"
}

/// Pares de nombre y valor de un modelo. El que no se conoce no se dibuja: «sin dato» no ayuda a decidir nada.
struct DatosEstudio: View {
    let filas: [(clave: String, valor: String?)]

    init(_ filas: [(clave: String, valor: String?)]) {
        self.filas = filas.filter { $0.valor?.isEmpty == false }
    }

    var body: some View {
        if !filas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(filas, id: \.clave) { FilaClaveValor($0.clave, $0.valor ?? "", anchoClave: 96) }
            }
        }
    }
}

/// Lo medido en una generación, en cifras grandes. Una que falta no deja un hueco con «sin dato».
struct CifrasEstudio: View {
    let cifras: [(titulo: String, valor: String?)]

    init(_ cifras: [(titulo: String, valor: String?)]) {
        self.cifras = cifras.filter { $0.valor != nil }
    }

    var body: some View {
        if !cifras.isEmpty {
            FlujoBrida(espacio: Estilo.espacioSeccion) {
                ForEach(cifras, id: \.titulo) { cifra in
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(cifra.valor ?? "").font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).monospacedDigit()
                        Text(cifra.titulo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Lo que cambia el resultado y se decide dentro de «Avanzado»: cuántas LoRA se aplicarán y si se repite la semilla.
/// Con ella fija, «Generar» vuelve a dar la misma imagen: tiene que saberse sin desplegar nada.
enum ResumenAvanzadoEstudio {
    static func texto(_ pila: [LoRAEnPila] = [], semillaFija: Bool) -> String? {
        let activas = pila.filter(\.activo).count
        let partes = [activas == 0 ? nil : TextosZona02c.t("estudio.lora.cuenta", "\(activas)"),
                      semillaFija ? TextosZona02c.t("estudio.semilla-fija") : nil].compactMap(\.self)
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }
}

// MARK: - Lo que costará

/// Un coste de la próxima generación. Lo que no se sabe no se enseña.
enum EstimacionEstudio: Equatable {
    case tiempo(String?)
    case memoria(String?)
    case cabe(Bool?, motivo: String?)
    /// Un hecho ya redactado, sin aproximación («Salida FLAC»).
    case hecho(String)

    var texto: String? {
        switch self {
        case .tiempo(let valor): Self.cifra(valor).map { TextosZona02c.t("estudio.aprox-tiempo", $0) }
        case .memoria(let valor): Self.cifra(valor).map { TextosZona02c.t("estudio.aprox-memoria", $0) }
        case .cabe(let cabe, _): cabe.map { TextosZona02c.t($0 ? "estudio.cabe" : "estudio.no-cabe") }
        case .hecho(let texto): texto.isEmpty ? nil : texto
        }
    }

    /// La cifra sin el «≈» (o «约») que ya pone la frase; `nil` si no hay dato.
    private static func cifra(_ valor: String?) -> String? {
        guard let valor else { return nil }
        let limpia = ["≈ ", "约 "].first(where: valor.hasPrefix).map { String(valor.dropFirst($0.count)) } ?? valor
        return limpia.isEmpty ? nil : limpia
    }
}

struct EstimacionesEstudio: View {
    let estimaciones: [EstimacionEstudio]

    init(_ estimaciones: [EstimacionEstudio]) {
        self.estimaciones = estimaciones.filter { $0.texto != nil }
    }

    var body: some View {
        if !estimaciones.isEmpty {
            FlujoBrida(espacio: Estilo.espacioTarjeta, ajustado: true) {
                ForEach(Array(estimaciones.enumerated()), id: \.offset) { _, estimacion in
                    if case .cabe(let cabe, let motivo) = estimacion {
                        HStack(spacing: Estilo.espacioMicro) {
                            IconoPixel(cabe == false ? .noCabe : .cabe)
                            Text(estimacion.texto ?? "")
                        }
                        .foregroundStyle(cabe == false ? Estilo.estadoError : Estilo.estadoActivo)
                        .tooltipBrida(motivo ?? TextosZona02c.t("estudio.veredicto-tooltip"))
                    } else {
                        Text(estimacion.texto ?? "").tooltipBrida(PlanEstudio.ayudaEstimacion)
                    }
                }
            }
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            .monospacedDigit()
        }
    }
}
