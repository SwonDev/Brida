//
//  VistaActividad+Peticiones.swift — fila de petición y aborto confirmado
//

import GestorModelosCore
import SwiftUI

/// Textos de una petición en lenguaje claro: el id interno solo va en `.tooltipBrida()`.
enum PresentacionPeticion {
    /// «OMP · Inkling 2 Mini»; sin dato de ambos, un texto neutro.
    static func titulo(_ peticion: PeticionActiva, nombreModelo: String?) -> String {
        let instancia = peticion.instancia.map(FilaInstanciaHarness.nombre)
        let partes = [instancia, nombreModelo ?? peticion.modelo].compactMap { $0 }
        return partes.isEmpty ? TextosZona02c.t("peticion.titulo-vacio") : partes.joined(separator: " · ")
    }

    /// Ayuda con el identificador interno (visible solo al pasar el puntero).
    static func ayuda(_ peticion: PeticionActiva) -> String { TextosZona02c.t("peticion.ayuda") }

    /// Origen de la estimación sin jerga («barrido de prefill en frío…»).
    static func origenProgreso(_ fuente: String) -> String {
        if FrasesServicio.compartidas.empieza(fuente, por: "barrido de prefill") {
            return TextosZona02c.t("peticion.origen-sin-cache")
        }
        return TextoLegible.limpiar(fuente)
    }
}

struct FilaPeticionActiva: View {
    let peticion: PeticionActiva
    var nombreModelo: String?
    let abortar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                Text(titulo)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(PresentacionPeticion.ayuda(peticion))
                InsigniaBrida(faseTexto, tono: tonoFase)
                Spacer(minLength: Estilo.espacioControl)
                Button(peticion.fase == .cancelando ? TextosZona02c.t("peticion.cancelando") : TextosZona02c.t("peticion.abortar-puntos"), action: abortar)
                    .disabled(peticion.fase == .cancelando)
            }
            Text(datos)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            progreso
        }
        .accessibilityElement(children: .contain)
    }

    private var titulo: String {
        PresentacionPeticion.titulo(peticion, nombreModelo: nombreModelo)
    }

    private var datos: String {
        [
            peticion.modelo == nil ? TextosZona02c.t("peticion.sin-modelo") : nil,
            PresentacionEvento.motorPresentado(peticion.motor) ?? TextosZona02c.t("peticion.sin-motor"),
            peticion.transcurridoS.map { TextosZona02c.t("peticion.lleva", FormatoNumeros.segundos($0)) },
            peticion.ttftS.map { TextosZona02c.t("peticion.primer-token", FormatoNumeros.segundos($0)) },
            peticion.promptTokensEstimados.map { TextosZona02c.t("peticion.tokens-estimados", FormatoNumeros.entero($0)) },
        ].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var progreso: some View {
        if let pct = peticion.prefillPctEstimado {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02c.t("peticion.contexto-leido", String(pct)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                BarraCapacidad(fraccion: Double(pct) / 100, tinte: Estilo.acento, altura: 4)
                if let fuente = peticion.prefillFuente {
                    Text(PresentacionPeticion.origenProgreso(fuente))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if let p50 = peticion.prefillP50SUsoReal {
            Text(TextosZona02c.t("peticion.habitual", FormatoNumeros.segundos(p50)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else {
            Text("—")
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private var faseTexto: String {
        switch peticion.fase {
        case .prefill: return TextosZona02c.t("peticion.fase-prefill")
        case .generando: return TextosZona02c.t("peticion.fase-generando")
        case .cancelando: return TextosZona02c.t("peticion.fase-cancelando")
        }
    }

    private var tonoFase: InsigniaBrida.Tono {
        switch peticion.fase {
        case .prefill: return .trabajando
        case .generando: return .activo
        case .cancelando: return .trabajando
        }
    }
}

struct ConfirmacionAbortoVista: View {
    @Environment(\.cerrarBrida) private var dismiss
    let peticion: PeticionActiva
    var nombreModelo: String?
    let confirmar: () async -> Void

    /// Nombre visible del modelo de la petición; si no hay, el id se humaniza (nunca se muestra crudo).
    static func nombreDelModelo(nombreModelo: String?, modeloId: String?) -> String {
        if let nombreModelo { return nombreModelo }
        guard let modeloId else { return TextosZona02c.t("comun.sin-dato") }
        return NombreModelo.etiqueta(modeloId).titulo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("peticion.instancia-modelo", peticion.instancia.map(FilaInstanciaHarness.nombre) ?? TextosZona02c.t("comun.sin-dato"), Self.nombreDelModelo(nombreModelo: nombreModelo, modeloId: peticion.modelo)))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            Text(TextosZona02c.t("peticion.solo-esta"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02c.t("peticion.conservar")) { dismiss() }
                Spacer(minLength: 8)
                Button(TextosZona02c.t("peticion.abortar")) {
                    Task { await confirmar(); dismiss() }
                }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 460)
    }
}
