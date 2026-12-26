//
//  VistaMedicion.swift — ventana de evidencia, solo con --p3-medicion=
//
//  Muestra una pieza real sobre el fondo congelado de las capturas y escribe la
//  medición del PID de esta ejecución con `MedidorCPUEfectos`. El bucle del
//  revelado es del arnés: la pieza sigue siendo de una sola vez.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaMedicion: View {
    @State private var ciclo = 0
    /// Se marca al cerrar la ventana para que `top` deje de muestrear.
    @State private var cancelacion = Bandera()

    private var modo: ModoMedicion { ModoMedicion.actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02d.t("p3.medicion", "\(modo.rawValue)"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            contenido
            Text(TextosZona02d.t("p3.pid", "\(ProcessInfo.processInfo.processIdentifier)", TextosZona02d.cantidad(ModoMedicion.muestras, uno: "p3.muestra-uno", varios: "p3.muestra-otros")))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
        .padding(Estilo.espacioMargen)
        .frame(width: 560, height: 560, alignment: .topLeading)
        .background(Estilo.fondo)
        .task(id: modo) {
            guard let ruta = ModoMedicion.evidencia else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !cancelacion.valor else { return }
            let resumen = await MedidorCPUEfectos.medir(
                pid: Int(ProcessInfo.processInfo.processIdentifier),
                muestras: ModoMedicion.muestras,
                cancelacion: cancelacion
            )
            EvidenciaCPU.escribir(
                modo: modo,
                resumen: resumen,
                base: ModoMedicion.base?.resumen,
                ruta: ruta
            )
        }
        .onDisappear { cancelacion.marcar() }
        .task(id: modo) {
            guard modo == .imagen else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1100))
                ciclo += 1
            }
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch modo {
        case .reposo:
            Text(TextosZona02d.t("p3.imagen-quieta-sin-bucle-de-dibujo"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        case .imagen, .imagenQuieta:
            if let ruta = ModoMedicion.rutaImagen {
                if modo == .imagen {
                    ReveladoImagen(clave: "\(ruta)-\(ciclo)") { alLeerse in
                        ImagenGeneracion(ruta: ruta, lado: 512, descripcion: TextosZona02d.t("p3.imagen-real-generada"),
                                         alLeerse: alLeerse)
                    }
                    .frame(width: 480, height: 480)
                    .background(Estilo.superficie)
                } else {
                    ImagenGeneracion(ruta: ruta, lado: 512, descripcion: TextosZona02d.t("p3.imagen-real-generada"))
                        .frame(width: 480, height: 480)
                        .background(Estilo.superficie)
                }
            } else {
                Text(TextosZona02d.t("p3.falta-p3-imagen-ruta-real")).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        case .orbes:
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02d.t("p3.asistente-ocupado")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
        case .descargas:
            BarraProgreso(fraccion: 0.65, tinte: Estilo.acento)
        case .inicio:
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                CapacidadPixel(fraccion: 0.7, tinte: Estilo.acento)
                EtiquetaTermica()
            }
        case .grafica:
            Circle().fill(Estilo.acento).frame(width: 12, height: 12)
                .reveladoPuntoP3(clave: "punto-demo", revelar: true)
        case .hover:
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02d.t("p3.fila-hf")).font(Estilo.cuerpo)
                FlechaAbrir(visible: true)
            }
        case .voz:
            VoicePixel(estado: .escuchando, nivel: 0.55)
        case .vozReal:
            VoicePixelReal()
        case .catalogo:
#if !BRIDA_SIN_CAPTURAS
            EscaparateMovimiento()
#endif
        case .ninguno:
            EmptyView()
        }
    }
}
