//
//  NavegadorLicenciasVista.swift — navegación de las condiciones dentro de Brida.
//

import SwiftUI
import WebKit
import GestorModelosCore

/// Sincroniza el campo con la URL comprometida sin descartar una dirección pendiente
/// al perder el foco. Vive fuera de la vista para probarlo sin depender del FocusState.
final class CampoDireccionNavegador: ObservableObject {
    @Published private(set) var texto: String
    private var comprometida: URL?
    private var enEdicion = false
    private var direccionPendiente = false

    init(texto: String) { self.texto = texto }

    /// El TextField escribe aquí.
    func escribir(_ nuevo: String) {
        guard nuevo != texto else { return }
        texto = nuevo
        direccionPendiente = true
    }

    /// El `FocusState` no descarta el texto escrito antes de que se ejecute «Ir».
    func enfoque(_ activa: Bool) {
        enEdicion = activa
        guard !activa else { return }
        guard !direccionPendiente else { return }
        texto = comprometida?.absoluteString ?? ""
    }

    /// La sesión publica la URL comprometida (`didCommit` y `web.url`).
    func comprometida(_ url: URL?) {
        let cambioDeDestino = comprometida != url
        comprometida = url
        guard !enEdicion else { return }
        guard !direccionPendiente || cambioDeDestino else { return }
        direccionPendiente = false
        texto = url?.absoluteString ?? ""
    }

    /// Usa la misma dirección al pulsar «Ir» o enviar el campo con Enter.
    func navegarSiEsValida(_ navegar: (URL) -> Void) {
        let entrada = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: entrada) else { return }
        navegar(url)
        direccionPendiente = false
    }
}

/// Conserva el destino exacto que se mostró mientras el diálogo permanece abierto.
final class CapturaAvisoAperturaExterna: ObservableObject {
    @Published private(set) var aviso: AvisoAperturaExterna?

    func actualizar(_ nuevo: AvisoAperturaExterna?) {
        guard let nuevo else {
            aviso = nil
            return
        }
        if aviso == nil { aviso = nuevo }
    }
}

struct NavegadorLicenciasVista: View {
    @StateObject private var sesion: SesionNavegadorLicencias
    @StateObject private var campoDireccion: CampoDireccionNavegador
    @StateObject private var capturaAvisoExterno = CapturaAvisoAperturaExterna()
    @State private var confirmarCierreSesion = false
    @FocusState private var direccionEnfocada: Bool
    @Environment(\.dismiss) private var cerrar

    init(url: URL, proveedor: ProveedorNavegadorLicencias) {
        self.init(sesion: SesionNavegadorLicencias(url: url, proveedor: proveedor), direccion: url.absoluteString)
    }

    init(sesion: @autoclosure @escaping () -> SesionNavegadorLicencias, direccion: String) {
        _sesion = StateObject(wrappedValue: sesion())
        _campoDireccion = StateObject(wrappedValue: CampoDireccionNavegador(texto: direccion))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            encabezado
            barra
            if sesion.cargando {
                BarraCapacidad(fraccion: sesion.progreso, tinte: Estilo.acento, altura: 2,
                               etiquetaAccesible: TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.001"))
            }
            if let error = sesion.error {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.002")) { sesion.recargar() }.buttonStyle(.bridaSecundario)
                }
                .margenCaja(Estilo.espacioControl)
                .cajaBrida()
                .accessibilityElement(children: .contain)
            }
            if let aviso = sesion.avisoListas {
                // Las listas son privacidad, no la barrera de seguridad: la página se
                // abre igual y el aviso queda hasta el reintento de la próxima apertura.
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .margenCaja(Estilo.espacioControl)
                .cajaBrida()
                .accessibilityElement(children: .contain)
            }
            WebViewLicencias(web: sesion.web)
                .id(ObjectIdentifier(sesion.web))
                .accessibilityLabel(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.003", [String(describing: (sesion.proveedor.nombre))]))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(Estilo.espacioTarjeta)
        .background(Estilo.fondo)
        .onAppear { capturaAvisoExterno.actualizar(sesion.avisoExterno) }
        .onChange(of: sesion.avisoExterno) { _, aviso in
            capturaAvisoExterno.actualizar(aviso)
        }
        .dialogoBrida(
            TextosBrida.texto("licencia.apertura.titulo",
                              respaldo: "¿Abrir este enlace fuera de Brida?"),
            isPresented: Binding(
                get: { capturaAvisoExterno.aviso != nil },
                set: {
                    if !$0 {
                        capturaAvisoExterno.actualizar(nil)
                        sesion.cancelarAperturaExterna()
                    }
                }
            ),
            mensaje: TextosBrida.texto(
                "licencia.apertura.mensajeExterno",
                respaldo: "Destino: %@\nEste sitio no está en la lista segura de %@. La página se abrirá fuera de Brida, sin parámetros de consulta ni fragmentos de la URL.",
                argumentos: [capturaAvisoExterno.aviso?.texto ?? "", sesion.proveedor.nombre]
            ),
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.006"), destructiva: false,
                                          accion: {
                                              if let url = capturaAvisoExterno.aviso?.url {
                                                  sesion.autorizarAperturaExterna(url)
                                                  capturaAvisoExterno.actualizar(nil)
                                              }
                                          })
        )
        .dialogoBrida(
            TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.007", [String(describing: (sesion.proveedor.nombre))]),
            isPresented: $confirmarCierreSesion,
            mensaje: TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.008"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.009"),
                                          destructiva: true,
                                          accion: { Task { await sesion.cerrarSesion() } })
        )
    }

    private var encabezado: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(sesion.proveedor.nombre)
                .font(Estilo.mono(17))
                .foregroundStyle(Estilo.texto)
            Text(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.010"))
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
            // El host real en solo lectura: no se edita ni se pisa con la carga provisional.
            Text(sesion.urlComprometida?.host ?? "")
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.textoSecundario)
                .seleccionBrida()
            Spacer(minLength: 0)
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.011")) { cerrar() }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    private var barra: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.012")) { sesion.atras() }
                .buttonStyle(.bridaSecundario)
                .disabled(!sesion.puedeVolverAtras)
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.013")) { sesion.adelante() }
                .buttonStyle(.bridaSecundario)
                .disabled(!sesion.puedeAvanzar)
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.014")) { sesion.recargar() }.buttonStyle(.bridaSecundario)
            TextField(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.015", [String(describing: (sesion.proveedor.nombre))]),
                      text: Binding(get: { campoDireccion.texto }, set: { campoDireccion.escribir($0) }))
                .textFieldStyle(.plain)
                .font(Estilo.ayuda)
                .padding(.horizontal, Estilo.espacioControl)
                .frame(minHeight: Estilo.conLetra(32))
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .overlay { Estilo.forma(.control).strokeBorder(direccionEnfocada ? Estilo.acento : Estilo.linea,
                                                   lineWidth: direccionEnfocada ? 2 : 1) }
                .focused($direccionEnfocada)
                .menuEdicionBrida { direccionEnfocada = true }
                .onSubmit { abrirDireccion() }
                .onChange(of: sesion.urlComprometida) { _, comprometida in
                    campoDireccion.comprometida(comprometida)
                }
                .onChange(of: direccionEnfocada) { _, enfocada in
                    campoDireccion.enfoque(enfocada)
                }
                .accessibilityLabel(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.016"))
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.017")) { abrirDireccion() }.buttonStyle(.bridaSecundario)
            Button(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.018"), role: .destructive) { confirmarCierreSesion = true }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.navegadornavegadorlicenciasvista.019", [String(describing: (sesion.proveedor.nombre))]))
        }
    }

    private func abrirDireccion() {
        campoDireccion.navegarSiEsValida { sesion.navegar($0) }
    }
}

private struct WebViewLicencias: NSViewRepresentable {
    let web: WKWebView

    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
