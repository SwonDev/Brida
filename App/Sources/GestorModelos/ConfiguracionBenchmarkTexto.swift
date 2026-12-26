import SwiftUI

/// Cómo se mide: opciones con un valor de partida que sirve, para quien quiera otra medida. Al
/// confirmar quedan ligadas a la huella.
struct ConfiguracionBenchmarkTexto: View {
    @Bindable var almacen: AlmacenBenchmarks

    private var opcionesPerfil: [(String, String)] {
        [("rapido", TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.003")), ("completo", TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.004"))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                perfil
                contexto
                concurrencia
            }
            .disabled(almacen.fase == .preparando || almacen.fase == .ejecutando)

            ContenedorBloque(titulo: TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.022")) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Estilo.espacioGrupo) { selectoresMedida }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) { selectoresMedida }
                }
                Text(TextosZona02a.t("benchmark.config.mide"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(almacen.fase == .preparando || almacen.fase == .ejecutando)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                    parametrosPrompt
                    parametrosGeneracion
                }
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    parametrosPrompt
                    parametrosGeneracion
                }
            }
            .disabled(almacen.fase == .preparando || almacen.fase == .ejecutando)

            if almacen.configuracionPendiente {
                Text(TextosZona02a.t("benchmark.config.cambio"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var perfil: some View {
        MenuBrida(TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.002"), opciones: opcionesPerfil, seleccion: $almacen.perfil,
                  ajustaAlAncho: true)
    }

    private var contexto: some View {
        MenuBrida(TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.007"),
                  opciones: [("", TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.008"))]
                    + AlmacenBenchmarks.contextosPermitidos.map {
                        (String($0), VistaBenchmarks.etiquetaLongitud($0))
                    },
                  seleccion: Binding(
                    get: { almacen.contexto.map(String.init) ?? "" },
                    set: { almacen.contexto = Int($0) }
                  ),
                  ajustaAlAncho: true)
            .tooltipBrida(TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.009"))
    }

    private var concurrencia: some View {
        MenuBrida(TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.010"), opciones: [("no", TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.021")), ("si", TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.011"))],
                  seleccion: Binding(
                    get: { almacen.concurrente ? "si" : "no" },
                    set: { almacen.concurrente = $0 == "si" }
                  ),
                  ajustaAlAncho: true)
            .tooltipBrida(TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.012"))
    }

    private var selectoresMedida: some View {
        ForEach(AlmacenBenchmarks.medidasDisponibles, id: \.id) { medida in
            InterruptorBrida(medida.titulo, activo: Binding(
                get: { almacen.medidas.contains(medida.id) },
                set: { _ in almacen.alternarMedida(medida.id) }
            ))
            .disabled(almacen.medidas.count == 1 && almacen.medidas.contains(medida.id))
            .tooltipBrida(almacen.medidas.count == 1 && almacen.medidas.contains(medida.id)
                          ? TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.013") : TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.019", String(describing: (medida.titulo.lowercased()))))
        }
    }

    private var parametrosPrompt: some View {
        ContenedorBloque(titulo: TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.020")) {
            HStack(spacing: Estilo.espacioGrupo) {
                ForEach(AlmacenBenchmarks.longitudesPromptPermitidas, id: \.self) { tokens in
                    InterruptorBrida(VistaBenchmarks.etiquetaLongitud(tokens), activo: Binding(
                        get: { almacen.longitudesPrompt.contains(tokens) },
                        set: { _ in almacen.alternarLongitudPrompt(tokens) }
                    ))
                    .disabled(almacen.longitudesPrompt.count == 1 && almacen.longitudesPrompt.contains(tokens))
                    .tooltipBrida(almacen.longitudesPrompt.count == 1 && almacen.longitudesPrompt.contains(tokens)
                                  ? TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.014") : TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.015", String(describing: (tokens))))
                }
            }
        }
    }

    private var parametrosGeneracion: some View {
        ContenedorBloque(titulo: TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.016")) {
            HStack(spacing: Estilo.espacioGrupo) {
                ForEach(AlmacenBenchmarks.profundidadesGeneracionPermitidas, id: \.self) { tokens in
                    InterruptorBrida(tokens == 0 ? TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.023") : VistaBenchmarks.etiquetaLongitud(tokens), activo: Binding(
                        get: { almacen.profundidadesGeneracion.contains(tokens) },
                        set: { _ in almacen.alternarProfundidadGeneracion(tokens) }
                    ))
                    .disabled(almacen.profundidadesGeneracion.count == 1
                              && almacen.profundidadesGeneracion.contains(tokens))
                    .tooltipBrida(almacen.profundidadesGeneracion.count == 1
                                  && almacen.profundidadesGeneracion.contains(tokens)
                                  ? TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.017")
                                  : TextosZona02a.t("zona02a.configuracionbenchmarktextoswift.018", String(describing: (tokens))))
                }
            }
            .disabled(!almacen.medidas.contains("decode"))
            if !almacen.medidas.contains("decode") {
                Text(TextosZona02a.t("benchmark.config.activa-generacion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }
}
