//
//  VistaAcompanamiento.swift — motor, pesos y parámetros del acompañamiento con Magenta RealTime
//

import GestorModelosCore
import SwiftUI

/// Qué motor acompaña, qué le falta y con qué licencia. No hay modelo que
/// elegir: la plantilla lo lleva dentro.
struct BloqueMotorAcompanamiento: View {
    let almacen: AlmacenEstudio
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var mostrandoInstalacion = false
    @State private var preparandoInstalacion = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comun.modelo"))
            Text("Magenta RealTime 3").font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
            if almacen.motorAcompanamientoInstalado {
                Text(medida).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                PanelLoteDescarga(almacen: almacen.pesosAcompanamiento)
            } else {
                Text(TextosZona02d.t("estudio.acompanamiento.motor-ausente"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02d.t(preparandoInstalacion ? "voz.preparando" : "voz.instalar-motor")) { preparar() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(preparandoInstalacion)
                    .tooltipBrida(TextosZona02d.t("voz.abre-la-propuesta-de-instalacion-no"))
            }
            Text(TextosZona02d.t("estudio.acompanamiento.atribucion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .hojaBrida(isPresented: $mostrandoInstalacion, titulo: TextosZona02d.t("voz.instalar-motor")) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .onChange(of: mostrandoInstalacion) { _, abierta in
            if !abierta { Task { await almacen.cargar(forzar: true) } }
        }
        .onDisappear { instalacion.detenerObservador() }
    }

    private var medida: String {
        guard let medida = almacen.recursos?.tiempoRealMagenta else {
            return TextosZona02d.t("estudio.acompanamiento.sin-medir")
        }
        return TextosZona02d.t(medida.tiempoReal ? "estudio.acompanamiento.medido-tiempo-real"
                                                 : "estudio.acompanamiento.medido-lento",
                               PlanEstudio.formatear(medida.factor, decimales: 2))
    }

    private func preparar() {
        guard let motor = almacen.plantillaMusica?.motor else { return }
        preparandoInstalacion = true
        Task {
            await instalacion.preparar(motor)
            preparandoInstalacion = false
            mostrandoInstalacion = true
        }
    }
}

struct ParametrosAcompanamiento: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02d.t("comun.parametros"))
            fila(TextosZona02d.t("estudio.acompanamiento.papel"), ayuda: TextosZona02d.t("estudio.acompanamiento.papel-ayuda")) {
                MenuBrida(TextosZona02d.t("estudio.acompanamiento.papel"),
                          opciones: (almacen.plantillaMusica?.parametros["papel"]?.valores ?? [])
                            .map { ($0, Self.nombre(papel: $0)) },
                          seleccion: $almacen.acompanamiento.papel, mostrarEtiqueta: false)
            }
            numero("temperatura", TextosZona02d.t("estudio.acompanamiento.temperatura"),
                   TextosZona02d.t("estudio.acompanamiento.temperatura-ayuda"), $almacen.acompanamiento.temperatura)
            numero("cfg_estilo", TextosZona02d.t("estudio.acompanamiento.fidelidad-estilo"),
                   TextosZona02d.t("estudio.acompanamiento.fidelidad-estilo-ayuda"), $almacen.acompanamiento.cfgEstilo)
            numero("cfg_audio", TextosZona02d.t("estudio.acompanamiento.fidelidad-pista"),
                   TextosZona02d.t("estudio.acompanamiento.fidelidad-pista-ayuda"), $almacen.acompanamiento.cfgAudio)
            numero("cfg_papel", TextosZona02d.t("estudio.acompanamiento.fidelidad-papel"),
                   TextosZona02d.t("estudio.acompanamiento.fidelidad-papel-ayuda"), $almacen.acompanamiento.cfgPapel)
        }
    }

    static func nombre(papel: String) -> String {
        TextosZona02d.lista(papel.split(separator: "+").map { parte in
            switch parte {
            case "bass": TextosZona02d.t("estudio.acompanamiento.papel.bajo")
            case "drums": TextosZona02d.t("estudio.acompanamiento.papel.bateria")
            default: TextosZona02d.t("estudio.acompanamiento.papel.otros")
            }
        })
    }

    private func numero(_ clave: String, _ titulo: String, _ ayuda: String, _ valor: Binding<Double>) -> some View {
        let regla = almacen.plantillaMusica?.parametros[clave]
        return fila(titulo, ayuda: ayuda) {
            CampoNumeroBrida(titulo: titulo, valor: valor.wrappedValue, paso: 0.1,
                             rango: (regla?.min ?? 0)...(regla?.max ?? 4), decimales: 1) {
                valor.wrappedValue = ($0 * 10).rounded() / 10
            }
        }
    }

    private func fila<C: View>(_ titulo: String, ayuda: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Text(titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                .frame(width: 112, alignment: .leading)
                .tooltipBrida(ayuda)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHint(ayuda)
    }
}
