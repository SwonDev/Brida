//
//  VistaAjustes+Tareas.swift — Ajustes: tareas en segundo plano y preparar la desinstalación
//

import AppKit
import GestorModelosCore
import ServiceManagement
import SwiftUI

struct TareasAjustesVista: View {
    @State var almacen = AlmacenTareasSegundoPlano()
    @State private var confirmarDesinstalacion = false

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("tareas.titulo"), detalle: TextosZona02c.t("tareas.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                InterruptorBrida(TextosZona02c.t("tareas.interruptor"), activo: Binding(
                    get: { almacen.activas },
                    set: { activas in Task { await almacen.cambiar(activas: activas) } }))
                    .disabled(almacen.trabajando || almacen.situacion == nil)
                    .anclaAjuste("tareas.interruptor")
                Text(mensaje.texto)
                    .font(Estilo.ayuda).foregroundStyle(mensaje.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tareas-estado")
                ReglaBrida()
                InicioBarraVista()
                Text(desinstalacion.texto)
                    .font(Estilo.ayuda).foregroundStyle(desinstalacion.color)
                    .fixedSize(horizontal: false, vertical: true)
                if almacen.hayHistorial {
                    InterruptorBrida(TextosZona02c.t("tareas.desinstalar-historial"), activo: $almacen.conHistorial)
                        .disabled(almacen.trabajando)
                        .anclaAjuste("tareas.desinstalar-historial")
                }
                Button(TextosZona02c.t("tareas.desinstalar")) { confirmarDesinstalacion = true }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.trabajando || almacen.desinstalacion == .lista)
                    .anclaAjuste("tareas.desinstalar")
            }
        }
        .anclaAjuste("tareas.panel")
        .task { await LecturaAlEntrar.leer(almacen) { await almacen.cargar() } }
        .dialogoBrida(
            TextosZona02c.t("tareas.desinstalar"),
            isPresented: $confirmarDesinstalacion,
            mensaje: TextosZona02c.t(almacen.hayHistorial && almacen.conHistorial ? "tareas.desinstalar-ayuda-historial" : "tareas.desinstalar-ayuda"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("tareas.desinstalar-confirmar"), destructiva: true) {
                Task { await almacen.retirar(.todo) }
            }
        )
        .dialogoBrida(
            TextosZona02c.t("tareas.en-uso-titulo"),
            isPresented: Binding(get: { almacen.porConfirmar != nil }, set: { if !$0 { almacen.porConfirmar = nil } }),
            mensaje: TextosZona02c.t("tareas.en-uso-detalle"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("tareas.en-uso-confirmar"), destructiva: true) { [pedida = almacen.porConfirmar] in
                guard let pedida else { return }
                Task { await almacen.retirar(pedida, confirmado: true) }
            }
        )
    }

    private var desinstalacion: (texto: String, color: Color) {
        switch almacen.desinstalacion {
        case .sinPreparar: (TextosZona02c.t("tareas.desinstalar-ayuda"), Estilo.textoSecundario)
        case .lista: (TextosZona02c.t("tareas.desinstalar-hecho"), Estilo.textoSecundario)
        case .faltaElHistorial: (TextosZona02c.t("tareas.desinstalar-falta-historial"), Estilo.estadoError)
        case .faltaLaBarra: (TextosZona02c.t("tareas.desinstalar-falta-barra"), Estilo.estadoError)
        }
    }

    private var mensaje: (texto: String, color: Color) {
        if almacen.trabajando { return (TextosZona02c.t("tareas.comprobando"), Estilo.textoSecundario) }
        switch almacen.situacion {
        case .enMarcha: return (TextosZona02c.t("tareas.en-marcha"), Estilo.estadoActivo)
        case .retiradas: return (TextosZona02c.t("tareas.retiradas"), Estilo.textoSecundario)
        case .pendiente, .enUso: return (TextosZona02c.t("tareas.pendiente"), Estilo.estadoTrabajando)
        case let .ubicacion(motivo): return (motivo, Estilo.estadoTrabajando)
        case let .error(motivo): return (motivo, Estilo.estadoError)
        case nil: return (TextosZona02c.t("tareas.comprobando"), Estilo.textoSecundario)
        }
    }
}

/// Si la barra se abrirá sola al iniciar sesión. El interruptor enseña lo que va a pasar, no lo que se pidió.
struct InicioBarraVista: View {
    @State var situacion = ArranqueBarraBrida.inicio?.situacion
    var leer: () -> InicioBarra.Situacion? = { ArranqueBarraBrida.inicio?.situacion }
    var cambiar: (Bool) async -> InicioBarra.Situacion? = { await ArranqueBarraBrida.abrirAlIniciarSesion($0) }
    @State private var trabajando = false

    var body: some View {
        if let situacion {
            InterruptorBrida(TextosZona02c.t("inicio-barra.interruptor"), activo: Binding(
                get: { situacion == .activo },
                set: { si in
                    trabajando = true
                    Task {
                        self.situacion = await cambiar(si)
                        trabajando = false
                    }
                }))
                .disabled(trabajando)
                .anclaAjuste("inicio-barra.interruptor")
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !trabajando { self.situacion = leer() }
                }
            Text(texto(situacion))
                .font(Estilo.ayuda)
                .foregroundStyle(situacion == .activo || situacion == .apagado ? Estilo.textoSecundario : Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inicio-barra-estado")
            if situacion == .bloqueado {
                Button(TextosZona02c.t("permiso.abrir-ajuste")) { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.bridaSecundario)
            }
            ReglaBrida()
        }
    }

    private func texto(_ situacion: InicioBarra.Situacion) -> String {
        switch situacion {
        case .activo: TextosZona02c.t("inicio-barra.activo")
        case .apagado: TextosZona02c.t("inicio-barra.apagado")
        case .bloqueado: TextosZona02c.t("inicio-barra.bloqueado")
        case .ubicacion: TextosZona02c.t("inicio-barra.ubicacion")
        case .fallo: TextosZona02c.t("inicio-barra.fallo")
        }
    }
}

extension FichaIndiceAjustes {
    static var tareas: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "tareas", titulo: TextosZona02c.t("tareas.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "tareas.interruptor", control: TextosZona02c.t("tareas.interruptor"),
                    terminos: ["segundo plano", "launchd", "inicio de sesión", "background", "后台"], ancla: "tareas.panel"),
                EntradaIndiceAjustes(
                    id: "inicio-barra.interruptor", control: TextosZona02c.t("inicio-barra.interruptor"),
                    terminos: ["barra de menús", "inicio de sesión", "arranque", "login", "menu bar", "菜单栏", "登录"], ancla: "tareas.panel"),
                EntradaIndiceAjustes(
                    id: "tareas.desinstalar", control: TextosZona02c.t("tareas.desinstalar"),
                    terminos: ["desinstalar", "borrar Brida", "uninstall", "卸载"], ancla: "tareas.panel"),
            ])
    }
}
