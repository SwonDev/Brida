//
//  VistaActualizarApps.swift — qué hay nuevo, cuánto baja y qué se actualiza
//

import GestorModelosCore
import SwiftUI

struct VistaActualizarApps: View {
    let utilidad: UtilidadActualizarApps
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    private var textoBoton: String {
        switch utilidad.fase {
        case .sinBuscar: TextosActualizarApps.t("apps.buscar")
        case .buscando: TextosActualizarApps.t("apps.estado.buscando")
        case .preparando: TextosActualizarApps.t("apps.estado.preparando")
        case .actualizando: TextosActualizarApps.t("apps.estado.actualizando")
        default: TextosActualizarApps.t("apps.buscar.otra")
        }
    }

    private var faseEditable: Bool {
        if case .pendientes = utilidad.fase { return true }
        if case .terminado = utilidad.fase { return true }
        return false
    }

    var body: some View {
        ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { almacen?.alCambiar() }) {
            cabecera
            contenido
            if let nota = utilidad.nota {
                mensaje(nota, color: DisenoBarra.textoSecundario)
            }
            if let fallo = utilidad.falloDelPlan { mensaje(fallo, color: DisenoBarra.error) }
            if faseEditable, !utilidad.apps.isEmpty {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(utilidad.elegidas.isEmpty ? TextosActualizarApps.t("apps.actualizar.ninguna")
                           : TextosActualizarApps.t("apps.actualizar", utilidad.elegidas.count)) {
                        utilidad.pedirActualizar()
                    }
                    .buttonStyle(EstiloBotonBarra(tipo: .primario))
                    .aroFocoBarra()
                    .disabled(utilidad.elegidas.isEmpty || utilidad.enCurso)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { ReglaBarra() }
            }
            NotasBarra(textos: salvedades + [TextosActualizarApps.t("apps.pie")])
        }
    }

    /// Lo que la lista no cuenta por sí sola.
    private var salvedades: [String] {
        let busqueda = utilidad.busqueda
        return [busqueda.fijadas.isEmpty ? nil : TextosActualizarApps.t("apps.fijadas", busqueda.fijadas.joined(separator: ", ")),
                busqueda.tomas.isEmpty ? nil : TextosActualizarApps.t("apps.tomas", busqueda.tomas.joined(separator: ", "))].compactMap(\.self)
    }

    private var cabecera: some View {
        HStack(spacing: 8) {
            PuntoEstadoBarra(tono: tono)
            Text(utilidad.estado)
                .font(DisenoBarra.lectura(14))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 8)
            Button(textoBoton) { utilidad.buscar() }
                .buttonStyle(EstiloBotonBarra(tipo: utilidad.fase == .sinBuscar ? .primario : .secundario, mini: true))
                .aroFocoBarra()
                .disabled(utilidad.enCurso)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
    }

    private var tono: TonoEstadoBarra {
        switch utilidad.fase {
        case .buscando, .preparando, .actualizando: .trabajando
        case .fallo: .error
        case .sinBuscar: .desconocido
        case .alDia: .activo
        case .pendientes, .terminado: !utilidad.fallos.isEmpty ? .error : utilidad.apps.isEmpty ? .activo : .trabajando
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch utilidad.fase {
        case .sinBuscar:
            TextoVacioBarra(texto: TextosActualizarApps.t("apps.sin-buscar.ayuda")).overlay(alignment: .top) { ReglaBarra() }
        case .buscando:
            CargandoBarra(texto: TextosActualizarApps.t("apps.buscando"))
        case .alDia:
            EmptyView()   // la cabecera ya lo dice
        case let .fallo(mensaje):
            TextoFalloBarra(texto: mensaje)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { ReglaBarra() }
        case .pendientes, .preparando, .terminado, .actualizando:
            if utilidad.apps.isEmpty {
                TextoVacioBarra(texto: TextosActualizarApps.t("apps.nada-mas"), ayuda: TextosActualizarApps.t("apps.nada-mas.ayuda"))
            } else {
                VStack(spacing: 0) {
                    if case let .actualizando(turno, total, cual) = utilidad.fase {
                        CargandoBarra(texto: TextosActualizarApps.t("apps.actualizando", cual, turno, total))
                    }
                    ForEach(utilidad.apps) { app in
                        FilaApp(utilidad: utilidad, app: app)
                    }
                }
            }
        }
    }

    private func mensaje(_ texto: String, color: Color) -> some View {
        Text(texto)
            .font(DisenoBarra.lectura(11))
            .foregroundStyle(color)
            .enteroBarra()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { ReglaBarra() }
    }
}

struct FilaApp: View {
    let utilidad: UtilidadActualizarApps
    let app: AppPendiente

    private var fallo: String? { utilidad.fallos[app.id] }
    private var descargandoInstalador: Bool { utilidad.instaladorEnCurso == app.id }

    private var detalle: String {
        let clase = TextosActualizarApps.t("apps.clase.\(app.clase.rawValue)")
        if let tamano = app.tamanoDescarga {
            return TextosActualizarApps.t("apps.detalle", clase, FormatoNumeros.bytes(tamano))
        }
        return TextosActualizarApps.t("apps.detalle.sin-medir", clase)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            CasillaBarra(titulo: app.titulo, activa: utilidad.seleccion.contains(app.id), conTitulo: false) { utilidad.alternar(app) }
                .disabled(utilidad.enCurso || !app.seElige)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(app.titulo)
                        .font(DisenoBarra.lectura(13))
                        .foregroundStyle(DisenoBarra.texto)
                        .enteroBarra()
                    Spacer(minLength: 4)
                    Text(TextosActualizarApps.t("apps.version", Self.legible(app.versionInstalada), Self.legible(app.versionNueva)))
                        .font(DisenoBarra.mono(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .multilineTextAlignment(.trailing)
                        .enteroBarra()
                }
                .frame(minHeight: 24)
                texto(detalle, DisenoBarra.textoSecundario)
                if app.requiereAdministrador {
                    HStack(spacing: 6) {
                        InsigniaBarra(texto: TextosActualizarApps.t("apps.admin.insignia"), tono: .aviso)
                        Button(TextosActualizarApps.t(descargandoInstalador ? "apps.instalador.descargando" : "apps.instalador")) { utilidad.abrirInstalador(app) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .disabled(utilidad.enCurso)
                        Spacer(minLength: 0)
                    }
                    texto(TextosActualizarApps.t("apps.admin.ayuda"), DisenoBarra.textoSecundario)
                } else if app.sinDetalles {
                    texto(TextosActualizarApps.t("apps.sin-detalles"), DisenoBarra.textoSecundario)
                }
                if let fallo { TextoFalloBarra(texto: fallo) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        // Homebrew solo la da en inglés: a la vista no iría en el idioma de la persona.
        .help(app.descripcion)
        .accessibilityElement(children: .contain)
    }

    /// Homebrew añade tras una coma el número interno de algunas apps: «4.40.0,187762».
    static func legible(_ version: String) -> String { String(version.prefix { $0 != "," }) }

    private func texto(_ texto: String, _ color: Color) -> some View {
        Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(color).monospacedDigit().enteroBarra()
    }
}
