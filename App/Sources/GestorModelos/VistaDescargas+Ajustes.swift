//
//  VistaDescargas+Ajustes.swift — espejo de Hugging Face, proxy, credencial, límite de caudal y reparación de modelos
//
//  Cada control envía un único cambio al backend y muestra su error en la misma
//  fila. La credencial se escribe en un campo seguro y no vuelve a mostrarse: la
//  pantalla solo dice que está guardada en el Llavero, con Cambiar y Quitar.
//

import GestorModelosCore
import SwiftUI

struct VistaAjustesDescargas: View {
    let almacen: AlmacenAjustesDescargas

    @State private var espejo = ""
    @State private var pedirConfianza = false
    @State private var credencialPorQuitar: CampoAjusteDescarga?
    @State private var proxyHttp = ""
    @State private var proxyHttps = ""
    @State private var limite = ""
#if BRIDA_SIN_CAPTURAS
    @State private var editandoCredencial: CampoAjusteDescarga? = nil
    @State private var usuario = ""
    @State private var clave = ""
#else
    @State private var editandoCredencial: CampoAjusteDescarga? = SemillaCapturaAjustesDescargas.campoCredencialEnEdicion()
    @State private var usuario = SemillaCapturaAjustesDescargas.credencialDeMuestra().usuario
    @State private var clave = SemillaCapturaAjustesDescargas.credencialDeMuestra().clave
#endif
    @FocusState private var campoEnfocado: CampoAjusteDescarga?

    var body: some View {
        Group {
            switch almacen.fase {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("descargas.ajustes-cargando"), forma: TextosZona02c.formaCarga("descargas.ajustes-cargando"))
            case let .error(mensaje):
                EstadoSinDatos(
                    titulo: TextosZona02c.t("descargas.ajustes-error"),
                    causa: mensaje,
                    esError: true,
                    accion: TextosZona02c.t("comun.reintentar"),
                    refrescar: { Task { await almacen.cargar() } })
            case .listo:
                formulario
            }
        }
        .task {
            if almacen.fase == .inicial { await almacen.cargar() }
        }
        .onChange(of: almacen.ajustes) { _, nuevos in
            guard let nuevos else { return }
            espejo = nuevos.hfEndpoint
            proxyHttp = nuevos.proxyHttp
            proxyHttps = nuevos.proxyHttps
            limite = String(nuevos.limiteMiBs)
        }
        .dialogoBrida(TextosZona02c.t("descargas.confiar-titulo"), isPresented: $pedirConfianza,
                      mensaje: TextosZona02c.t("descargas.confiar-mensaje"),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("descargas.confiar-confirmar"), destructiva: true) {
                          Task { await almacen.confiarEnEspejo(true) }
                      },
                      cancelar: TextosZona02c.t("comun.cancelar"))
        .dialogoBrida(TextosZona02c.t("descargas.quitar-credencial-titulo"),
                      isPresented: Binding(
                        get: { credencialPorQuitar != nil },
                        set: { if !$0 { credencialPorQuitar = nil } }),
                      mensaje: TextosZona02c.t("descargas.quitar-credencial-mensaje"),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("descargas.quitar-credencial-confirmar"), destructiva: true) {
                          guard let campo = credencialPorQuitar else { return }
                          Task { await almacen.quitarCredencial(campo) }
                      },
                      cancelar: TextosZona02c.t("comun.cancelar"))
    }

    private var formulario: some View {
        VStack(alignment: .leading, spacing: 0) {
            filaAjuste(TextosZona02c.t("descargas.espejo-titulo"),
                       TextosZona02c.t("descargas.espejo-ayuda"),
                       error: almacen.errores[.espejo]) {
                HStack(spacing: Estilo.espacioControl) {
                    campo("https://huggingface.co", texto: $espejo, id: .espejo) {
                        Task { await almacen.aplicarEspejo(espejo) }
                    }
                    Button(TextosZona02c.t("descargas.aplicar")) { Task { await almacen.aplicarEspejo(espejo) } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.guardando.contains(.espejo))
                        .tooltipBrida(TextosZona02c.t("descargas.espejo-tooltip"))
                    Button(TextosZona02c.t("descargas.usar-oficial")) {
                        espejo = AjustesDescargas.oficial.hfEndpoint
                        Task { await almacen.aplicarEspejo(espejo) }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.esOficial)
                    .tooltipBrida(TextosZona02c.t("descargas.usar-oficial-tooltip"))
                }
            }
            Divider()
            filaAjuste(TextosZona02c.t("descargas.envio-token-titulo"),
                       TextosZona02c.t("descargas.envio-token-ayuda"),
                       error: almacen.errores[.confianza]) {
                HStack(spacing: Estilo.espacioGrupo) {
                    InterruptorBrida(TextosZona02c.t("descargas.confiar-interruptor"), activo: Binding(
                        get: { almacen.ajustes?.espejoConfiable ?? false },
                        set: { nuevo in
                            if nuevo { pedirConfianza = true } else { Task { await almacen.confiarEnEspejo(false) } }
                        }))
                    .disabled(almacen.esOficial || almacen.guardando.contains(.confianza))
                    .accessibilityHint(almacen.esOficial ? TextosZona02c.t("descargas.no-aplica-ayuda") : "")
                    Text(almacen.esOficial ? TextosZona02c.t("descargas.no-aplica-oficial") : TextosZona02c.t("descargas.riesgo-espejo"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            Divider()
            filaAjuste(TextosZona02c.t("descargas.proxy-http"),
                       TextosZona02c.t("descargas.proxy-http-ayuda"),
                       error: almacen.errores[.proxyHttp]) {
                proxyControles(.proxyHttp, texto: $proxyHttp)
            }
            if !(almacen.ajustes?.proxyHttp ?? "").isEmpty {
                credencial(.proxyHttp)
            }
            Divider()
            filaAjuste(TextosZona02c.t("descargas.proxy-https"),
                       TextosZona02c.t("descargas.proxy-https-ayuda"),
                       error: almacen.errores[.proxyHttps]) {
                proxyControles(.proxyHttps, texto: $proxyHttps)
            }
            if !(almacen.ajustes?.proxyHttps ?? "").isEmpty {
                credencial(.proxyHttps)
            }
            Divider()
            filaAjuste(TextosZona02c.t("descargas.limite-titulo"),
                       TextosZona02c.t("descargas.limite-ayuda"),
                       error: almacen.errores[.limite]) {
                HStack(spacing: Estilo.espacioControl) {
                    campo("0", texto: $limite, id: .limite) {
                        Task { await almacen.aplicarLimite(limite) }
                    }
                    .frame(width: Estilo.escalado(120))
                    Text("MB/s").font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    Button(TextosZona02c.t("descargas.aplicar")) { Task { await almacen.aplicarLimite(limite) } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.guardando.contains(.limite))
                }
            }
            if let reparar = almacen.ajustes?.repararModelosSolo {
                Divider()
                filaAjuste(TextosZona02c.t("descargas.reparar-titulo"),
                           TextosZona02c.t("descargas.reparar-ayuda"),
                           error: almacen.errores[.reparacion]) {
                    InterruptorBrida(TextosZona02c.t("descargas.reparar-interruptor"), activo: Binding(
                        get: { reparar },
                        set: { nuevo in Task { await almacen.repararModelosSolo(nuevo) } }))
                    .disabled(almacen.guardando.contains(.reparacion))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("descargas.ajustes-etiqueta"))
    }

    /// Fila de ajuste: título y ayuda a la izquierda; control y error a la derecha.
    private func filaAjuste<Control: View>(
        _ titulo: String, _ ayuda: String, error: String?,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                Text(ayuda).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: Estilo.escalado(280), alignment: .leading)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                control()
                if let error {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                        Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02c.t("descargas.error-accesible", error))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Estilo.espacioGrupo)
    }

    private func proxyControles(_ campoProxy: CampoAjusteDescarga, texto: Binding<String>) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            campo(TextosZona02c.t("descargas.proxy-placeholder"), texto: texto, id: campoProxy) {
                Task { await almacen.aplicarProxy(campoProxy, texto: texto.wrappedValue) }
            }
            .tooltipBrida(TextosZona02c.t("descargas.proxy-cambiar-tooltip"))
            Button(TextosZona02c.t("comun.guardar")) { Task { await almacen.aplicarProxy(campoProxy, texto: texto.wrappedValue) } }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.guardando.contains(campoProxy))
                .tooltipBrida(TextosZona02c.t("descargas.proxy-guardar-tooltip"))
        }
    }

    /// Credencial del proxy: solo se muestra su estado. El valor se escribe en un campo seguro.
    @ViewBuilder
    private func credencial(_ campoProxy: CampoAjusteDescarga) -> some View {
        let id = almacen.credencialDe(campoProxy)
        let estado = almacen.credencialGuardada(campoProxy)
        let guardada = estado ?? almacen.credencialesEnviadas.contains(id)
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                Text(estadoCredencial(estado, enviadaEnSesion: almacen.credencialesEnviadas.contains(id)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Button(guardada ? TextosZona02c.t("cuentas.cambiar") : TextosZona02c.t("descargas.anadir-credencial")) {
                    editandoCredencial = campoProxy
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                if almacen.puedeQuitarCredencial(campoProxy) {
                    Button(TextosZona02c.t("comun.quitar")) { credencialPorQuitar = campoProxy }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.guardando.contains(id))
                        .tooltipBrida(TextosZona02c.t("descargas.quitar-credencial-tooltip"))
                }
            }
            if editandoCredencial == campoProxy {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    campo(TextosZona02c.t("cuentas.usuario"), texto: $usuario, id: id) {}
                    SecureField(TextosZona02c.t("descargas.clave"), text: $clave)
                        .textFieldStyle(.plain)
                        .font(Estilo.mono(13))
                        .frame(maxWidth: .infinity, minHeight: Estilo.altoControl, maxHeight: Estilo.altoControl)
                        .padding(.horizontal, Estilo.espacioControl)
                        .background(Estilo.relleno, in: Estilo.forma(.control))
                        .menuEdicionBrida(seguro: true) {}
                        .accessibilityLabel(TextosZona02c.t("descargas.clave-proxy-accesible"))
                    HStack(spacing: Estilo.espacioControl) {
                        Button(TextosZona02c.t("descargas.guardar-credencial")) {
                            let (usuarioEnviado, claveEnviada) = (usuario, clave)
                            clave = ""
                            Task {
                                if await almacen.guardarCredencial(campoProxy, usuario: usuarioEnviado, clave: claveEnviada) {
                                    usuario = ""
                                    editandoCredencial = nil
                                }
                            }
                        }
                        .buttonStyle(.bridaPrimario)
                        .disabled(usuario.isEmpty || clave.isEmpty)
                        .fixedSize()
                        .layoutPriority(1)
                        Button(TextosZona02c.t("comun.cancelar")) {
                            usuario = ""
                            clave = ""
                            editandoCredencial = nil
                        }
                        .buttonStyle(.bridaSecundario)
                        .fixedSize()
                        .layoutPriority(1)
                    }
                }
            }
            if let error = almacen.errores[id] {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
        .padding(.leading, 280 + Estilo.espacioSeccion)
        .padding(.bottom, Estilo.espacioGrupo)
    }

    /// `estado` viene del backend. Sin él (versión anterior) solo vale lo enviado en esta sesión.
    private func estadoCredencial(_ estado: Bool?, enviadaEnSesion: Bool) -> String {
        switch estado {
        case true?: return TextosZona02c.t("descargas.credencial-en-llavero")
        case false?: return TextosZona02c.t("descargas.sin-credencial")
        case nil: return enviadaEnSesion
            ? TextosZona02c.t("descargas.credencial-en-llavero")
            : TextosZona02c.t("descargas.credencial-sin-comprobar")
        }
    }

    private func campo(_ marcador: String, texto: Binding<String>, id: CampoAjusteDescarga,
                       alEnviar: @escaping () -> Void) -> some View {
        TextField(marcador, text: texto)
            .textFieldStyle(.plain)
            .font(Estilo.mono(13))
            .foregroundStyle(Estilo.texto)
            .tint(Estilo.acento)
            .focused($campoEnfocado, equals: id)
            .menuEdicionBrida { campoEnfocado = id }
            .onSubmit(alEnviar)
            .padding(.horizontal, Estilo.espacioControl)
            // Mínimo y no alto fijo: con texto grande el campo crece en vez de cortar el texto.
            .frame(minHeight: Estilo.altoControl)
            .background(Estilo.relleno, in: Estilo.forma(.control))
            .accessibilityLabel(marcador)
            .frame(maxWidth: .infinity)
    }
}
