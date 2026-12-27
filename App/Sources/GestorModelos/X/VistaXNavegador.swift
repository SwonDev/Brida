//
//  VistaXNavegador.swift — navegador de X: barra de navegación, progreso, avisos, errores y visor WebKit
//

import GestorModelosCore
import SwiftUI
import WebKit

/// Una sola fila de mandos y, debajo, la página de X de borde a borde. Lo demás solo sale cuando hace falta.
struct VistaXNavegador<Modos: View>: View {
    let sesion: SesionWebX
    let modelo: ModeloX
    let importador: ImportadorMarcadoresX
    let alTraerMarcadores: () -> Void
    let alVerGuardados: () -> Void
    /// Abre la ficha de lo que se acaba de guardar.
    var alVer: (UUID) -> Void = { _ in }
    var captura = CapturaAlVueloX.compartida
    let alCerrarSesion: () -> Void
    /// El selector de la sección, en la misma fila que los mandos.
    @ViewBuilder let modos: Modos
    @State private var sinSesion = false

    private var hayAvisos: Bool {
        importador.estado != .inactivo || sinSesion || sesion.intentoLoginTercero || sesion.sesionInvalidada || sesion.fallosDetector > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    modos.fixedSize()
                    navegacion.padding(.leading, Estilo.espacioControl)
                    Spacer(minLength: Estilo.espacioControl)
                    acciones
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    modos
                    HStack(spacing: Estilo.espacioControl) {
                        navegacion
                        Spacer(minLength: Estilo.espacioControl)
                        acciones
                    }
                }
            }
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.vertical, Estilo.espacioControl)
            if hayAvisos {
                avisos
                    .padding(.horizontal, Estilo.espacioMargen)
                    .padding(.bottom, Estilo.espacioControl)
            }
            ReglaBrida()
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
                    // Encima de la página y no en su propia fila: al cargar, nada se mueve.
                    .overlay(alignment: .top) {
                        if sesion.cargando {
                            BarraCapacidad(fraccion: sesion.progreso, tinte: Estilo.acento, altura: 2,
                                           etiquetaAccesible: TextosZona02d.t("x.navegador.carga"))
                        }
                    }
                    .avisoFlotanteX(modelo.aviso, alVer: modelo.ultimaGuardada.map { id in { alVer(id) } })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: ObjectIdentifier(sesion.web)) { sesion.iniciarSiHaceFalta() }
        // Cómo se entra en X solo importa a quien aún no ha entrado.
        .task(id: sesion.cargando) { sinSesion = await !sesion.haySesion() }
        .onAppear { sesion.recuperar() }
        .task { await captura.vigilar(sesion, en: modelo) { AnalizadorGuardadosX.compartido.solicitar() } }
        // Al salir, la página se vacía: sin red ni audio mientras la sección está cerrada. Una importación sigue aparte.
        .onDisappear {
            if importador.enMarcha { sesion.apartar() } else { sesion.reposar() }
        }
    }

    private var avisos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            VistaImportacionX(importador: importador, alVerGuardados: alVerGuardados)
            if sesion.intentoLoginTercero {
                Text(TextosZona02d.t("x.navegador.boton-no-funciona"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .accessibilityAddTraits(.updatesFrequently)
            } else if sinSesion {
                Text(TextosZona02d.t("x.navegador.solo-usuario"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if sesion.sesionInvalidada {
                avisoSesionCaducada
            }
            if sesion.fallosDetector > 0 {
                InsigniaBrida(TextosZona02d.t("x.navegador.detector-problemas"), tono: .error)
                Text(TextosZona02d.t("x.navegador.script-fallo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
        }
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

    private var navegacion: some View {
        HStack(spacing: Estilo.espacioMicro) {
            mando(.muestraAnterior, "x.navegador.atras") { sesion.atras() }.disabled(!sesion.puedeAtras)
            mando(.muestraSiguiente, "x.navegador.adelante") { sesion.adelante() }.disabled(!sesion.puedeAdelante)
            mando(.usarReceta, "x.navegador.recargar") { sesion.recargar() }
        }
    }

    private func mando(_ icono: IconoBrida, _ clave: String, accion: @escaping () -> Void) -> some View {
        Button(action: accion) { IconoPixel(icono) }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(TextosZona02d.t(clave))
            .accessibilityLabel(TextosZona02d.t(clave))
    }

    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02e.t("x.marcadores.traer"), action: alTraerMarcadores)
                .buttonStyle(.bridaPrimario)
                .tooltipBrida(TextosZona02e.t("x.marcadores.ayuda"))
                .disabled(importador.enMarcha)
            MenuAccionesBrida(TextosZona02e.t("x.mas"), acciones: [
                AccionMenuBrida(titulo: TextosZona02d.t("x.navegador.inicio")) { sesion.irAInicio() },
                AccionMenuBrida(titulo: TextosZona02e.t("x.al-vuelo"), marcada: captura.activa, abreGrupo: true) { captura.activa.toggle() },
                AccionMenuBrida(titulo: TextosZona02d.t("x.cerrar-sesion"), destructiva: true, abreGrupo: true, accion: alCerrarSesion),
            ], icono: .masAcciones)
        }
        .fixedSize()
    }
}

/// Visor WebKit de la sesión de X. Se rehace cuando cambia la vista (tras cerrar sesión).
struct XWebView: NSViewRepresentable {
    let web: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        web.removeFromSuperview()
        return web
    }

    func updateNSView(_ vista: WKWebView, context: Context) {}
}
