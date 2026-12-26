//
//  VistaAjustes+ControlMac.swift — Ajustes: el control de otras apps por el Asistente
//
//  Reúne lo que hace falta para usarlo (el componente y los dos permisos de macOS) y la sesión abierta, si la hay.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaAjustesControlMac: View {
    var almacen = AlmacenControlMac.compartido
    @State private var pedidos: Set<PermisoBrida> = []

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("control-mac.titulo"), detalle: TextosZona02c.t("control-mac.detalle")) {
            if let presentacion = PresentacionControlMac.situacion(almacen.situacion) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(presentacion.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Estilo.espacioControl)
                    InsigniaBrida(presentacion.insignia, tono: presentacion.tono)
                }
            } else if almacen.error == nil {
                Text(TextosZona02c.t("control-mac.consultando")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
            if let sesion = almacen.sesion {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02c.t("control-mac.manejando", sesion.app.nombre))
                        .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    Spacer(minLength: Estilo.espacioControl)
                    BotonPararControlMac(almacen: almacen)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(AlmacenControlMac.permisosNecesarios) { permiso in
                    FilaPermisoBrida(permiso: permiso, estado: almacen.permisos[permiso], ocupado: almacen.operacion != nil,
                                     pendiente: pedidos.contains(permiso)) {
                        Task {
                            await almacen.pedirPermiso(permiso)
                            pedidos.insert(permiso)
                        }
                    }
                }
            }
            if let error = almacen.error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                if almacen.situacion == .sinInstalar || almacen.situacion == .rota {
                    Button(TextosZona02c.t(textoInstalar)) { Task { await almacen.instalar() } }
                        .buttonStyle(.bridaSecundario)
                }
                Button(TextosZona02c.t("control-mac.revisar")) { Task { await almacen.revisar() } }
                    .buttonStyle(.bridaSecundario)
            }
            .disabled(almacen.operacion != nil)
            Text(TextosZona02c.t("control-mac.limites"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .anclaAjuste("controlMac.panel")
        .task { await almacen.revisar() }
        // Los permisos se dan en Ajustes del Sistema: al volver, la fila ya dice cómo quedaron.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !pedidos.isEmpty { Task { await almacen.revisar() } }
        }
    }

    private var textoInstalar: String {
        if almacen.operacion == .instalando { return "control-mac.instalando" }
        return almacen.situacion == .rota ? "control-mac.reparar" : "control-mac.instalar"
    }
}

extension FichaIndiceAjustes {
    static var controlMac: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "controlMac", titulo: TextosZona02c.t("control-mac.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "controlMac.panel", control: TextosZona02c.t("control-mac.titulo"),
                    terminos: ["asistente", "accesibilidad", "grabacion", "pantalla", "permisos", "manejar apps", "computer use",
                               "raton", "parar"]),
            ])
    }
}
