//
//  VistaXNavegador.swift — navegador de X: barra de navegación, progreso, avisos, errores y visor WebKit
//

import SwiftUI
import WebKit

struct VistaXNavegador: View {
    let sesion: SesionWebX
    let modelo: ModeloX
    let alCerrarSesion: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            barra
            // Permanente: X solo admite su propio inicio de sesión dentro de Brida.
            Text(TextosZona02d.t("x.navegador.solo-usuario"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if sesion.intentoLoginTercero {
                Text(TextosZona02d.t("x.navegador.boton-no-funciona"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if sesion.cargando {
                BarraCapacidad(fraccion: sesion.progreso, tinte: Estilo.acento, altura: 2,
                               etiquetaAccesible: TextosZona02d.t("x.navegador.carga"))
            }
            if sesion.sesionInvalidada {
                avisoSesionCaducada
            }
            if let aviso = modelo.aviso {
                VistaAvisoCapturaX(aviso: aviso)
            }
            if sesion.fallosDetector > 0 {
                InsigniaBrida(TextosZona02d.t("x.navegador.detector-problemas"), tono: .error)
                Text(TextosZona02d.t("x.navegador.script-fallo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
            if let error = sesion.errorCarga {
                EstadoSinDatos(titulo: TextosZona02d.t("x.navegador.error-carga"), causa: error, esError: true) {
                    sesion.recargar()
                }
                .centrado()
            } else {
                XWebView(web: sesion.web)
                    .id(ObjectIdentifier(sesion.web))
                    .accessibilityLabel(TextosZona02d.t("x.navegador.pagina"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: ObjectIdentifier(sesion.web)) { sesion.iniciarSiHaceFalta() }
        // Al salir, la página se vacía: sin red ni audio mientras la sección está cerrada.
        .onDisappear { sesion.reposar() }
    }

    /// X invalidó la sesión: un aviso con salida en un clic. No borra cookies ni guardados.
    private var avisoSesionCaducada: some View {
        HStack(spacing: Estilo.separacion) {
            IconoPixel(.error)
                .foregroundStyle(Estilo.estadoError)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosZona02d.t("x.navegador.sesion-caducada"))
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                Text(TextosZona02d.t("x.navegador.sesion-caducada-ayuda"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoCuerpo)
            }
            Spacer(minLength: 0)
            Button(TextosZona02d.t("x.navegador.volver-a-entrar")) { sesion.volverAEntrar() }
                .buttonStyle(.bridaSecundario)
        }
        .margenCaja(Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .contain)
    }

    private var barra: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02d.t("x.navegador.atras")) { sesion.atras() }
                .buttonStyle(.bridaSecundario)
                .disabled(!sesion.puedeAtras)
            Button(TextosZona02d.t("x.navegador.adelante")) { sesion.adelante() }
                .buttonStyle(.bridaSecundario)
                .disabled(!sesion.puedeAdelante)
            Button(TextosZona02d.t("x.navegador.recargar")) { sesion.recargar() }
                .buttonStyle(.bridaSecundario)
            Button(TextosZona02d.t("x.navegador.inicio")) { sesion.irAInicio() }
                .buttonStyle(.bridaSecundario)
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02d.t("x.cerrar-sesion"), action: alCerrarSesion)
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
        }
    }
}

/// Visor WebKit de la sesión de X. Se rehace cuando cambia la vista (tras cerrar sesión).
struct XWebView: NSViewRepresentable {
    let web: WKWebView

    func makeNSView(context: Context) -> WKWebView { web }

    func updateNSView(_ vista: WKWebView, context: Context) {}
}
