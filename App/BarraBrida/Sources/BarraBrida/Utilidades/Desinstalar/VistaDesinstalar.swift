//
//  VistaDesinstalar.swift — elegir una app, ver lo que se va con ella y quitarla
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaDesinstalar: View {
    @Bindable var utilidad: UtilidadDesinstalar
    @FocusState private var buscando: Bool
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            aviso
            if utilidad.sinProteger { TextoFalloBarra(texto: TextosEspacio.t("espacio.sin-proteger")).padding(.horizontal, 16).padding(.vertical, 6) }
            if let app = utilidad.elegida { ficha(app) } else { lista }
        }
        .onChange(of: utilidad.fase) { almacen?.alCambiar() }
        .onChange(of: utilidad.fin) { almacen?.alCambiar() }
    }

    @ViewBuilder
    private var aviso: some View {
        switch utilidad.fin {
        case let .hecho(app, bytes, quedadas, homebrew):
            ResultadoEspacioBarra(titulo: TextosDesinstalar.t("desinstalar.hecho", app, FormatoNumeros.bytes(bytes)), quedadas: quedadas,
                                  aviso: homebrew.map { TextosDesinstalar.t("desinstalar.homebrew", "brew uninstall --cask \($0)") })
        case let .noSePudo(app, ruta, veto):
            VStack(alignment: .leading, spacing: 6) {
                Text(TextosDesinstalar.t(veto == .noSePudo ? "desinstalar.no.finder" : "desinstalar.no", app, veto.texto))
                    .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.error).enteroBarra()
                Button(TextosEspacio.t("espacio.finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ruta)]) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        case nil: EmptyView()
        }
    }

    // MARK: Las apps

    private var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            CampoBusquedaBarra(indicacion: TextosDesinstalar.t("desinstalar.buscar"), texto: $utilidad.busqueda, enfocado: $buscando)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen?.alCambiar() }) {
                if utilidad.visibles.isEmpty {
                    TextoVacioBarra(texto: TextosDesinstalar.t(utilidad.cargadas ? "desinstalar.vacio" : "desinstalar.cargando"))
                }
                ForEach(utilidad.visibles) { app in
                    Button { utilidad.elegir(app) } label: {
                        HStack(spacing: 8) {
                            icono(app, 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                                Text(Self.uso(app.ultimoUso))
                                    .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                            }
                            Spacer(minLength: 8)
                            TamanoBarra(bytes: utilidad.tamanos[app.ruta]?.bytes, completa: utilidad.tamanos[app.ruta]?.completa ?? true)
                            VistaIconoBarra(icono: .chevronDerecha, lado: 11, color: DisenoBarra.icono)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .aroFocoBarra(margen: 4)
                    .accessibilityElement(children: .combine)
                    .overlay(alignment: .top) { ReglaBarra() }
                }
            }
        }
    }

    // MARK: Una

    private func ficha(_ app: AppInstalada) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                icono(app, 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.version.map { TextosDesinstalar.t("desinstalar.version", $0) } ?? app.id)
                        .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                    Text(Self.uso(app.ultimoUso)).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                }
                Spacer(minLength: 8)
                TamanoBarra(bytes: utilidad.tamanos[app.ruta]?.bytes, completa: utilidad.tamanos[app.ruta]?.completa ?? true)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            if utilidad.abierta(app) {
                HStack(spacing: 8) {
                    Text(TextosDesinstalar.t("desinstalar.abierta", app.nombre)).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.trabajando).enteroBarra()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(TextosDesinstalar.t("desinstalar.cerrar")) { utilidad.cerrar(app) }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { ReglaBarra() }
            }
            switch utilidad.fase {
            case .mirando: TextoVacioBarra(texto: TextosDesinstalar.t("desinstalar.mirando"))
            case .moviendo: TextoVacioBarra(texto: TextosDesinstalar.t("desinstalar.estado.moviendo", app.nombre))
            default: restos
            }
            PieEleccionBarra(texto: TextosDesinstalar.t("desinstalar.total", FormatoNumeros.bytes(utilidad.bytesElegidos)), boton: TextosEspacio.t("espacio.mover"),
                             activo: utilidad.fase == .elegida) { utilidad.pedirQuitar() }
        }
    }

    private var restos: some View {
        ScrollConIndicadorBarra(altoMaximo: 320, alCambiarAlto: { almacen?.alCambiar() }) {
            if utilidad.restos.isEmpty { TextoVacioBarra(texto: TextosDesinstalar.t("desinstalar.sin-restos")) }
            grupo("desinstalar.suyo", utilidad.restos.filter { $0.duda == nil })
            grupo("desinstalar.con-documentos", utilidad.restos.filter { $0.duda == .documentos })
            grupo("desinstalar.otra-copia", utilidad.restos.filter { $0.duda == .copia })
            grupo("desinstalar.por-nombre", utilidad.restos.filter { $0.duda == .nombre })
            if almacen?.permisos.estado(.discoEntero) == .falta { AccesoTotalBarra(texto: TextosDesinstalar.t("desinstalar.sin-disco")) }
        }
    }

    @ViewBuilder
    private func grupo(_ clave: String, _ suyos: [RestoApp]) -> some View {
        if !suyos.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                EtiquetaBarra(texto: TextosDesinstalar.t(clave)).accessibilityAddTraits(.isHeader)
                ForEach(suyos) { resto in
                    HStack(spacing: 8) {
                        CasillaBarra(titulo: resto.queEs + ", " + rutaCorta(resto.pieza.ruta, casa: utilidad.casa), activa: utilidad.marcados.contains(resto.id), conTitulo: false) {
                            utilidad.marcar(resto, !utilidad.marcados.contains(resto.id))
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(resto.queEs).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                            Text(rutaCorta(resto.pieza.ruta, casa: utilidad.casa)).font(DisenoBarra.mono(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                        }
                        Spacer(minLength: 8)
                        TamanoBarra(bytes: resto.pieza.bytes, completa: resto.completa)
                        // Lo que no va marcado hay que poder mirarlo antes de decidir.
                        if resto.duda != nil {
                            BotonIconoBarra(icono: .enlaceExterno, titulo: TextosEspacio.t("espacio.finder"), lado: 13, color: DisenoBarra.icono) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: resto.pieza.ruta)])
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    /// Hace cuánto se abrió: para decidir si sobra, el día exacto dice menos.
    static func uso(_ ultimo: Date?, ahora: Date = Date(), calendario: Calendar = .current) -> String {
        guard let ultimo else { return TextosDesinstalar.t("desinstalar.uso.nunca") }
        let dias = calendario.dateComponents([.day], from: calendario.startOfDay(for: ultimo), to: calendario.startOfDay(for: ahora)).day ?? 0
        return switch dias {
        case ...0: TextosDesinstalar.t("desinstalar.uso.hoy")
        case 1: TextosDesinstalar.t("desinstalar.uso.ayer")
        case 2...60: TextosDesinstalar.t("desinstalar.uso.dias", dias)
        default: TextosDesinstalar.t("desinstalar.uso", FormatoNumeros.dia(ultimo))
        }
    }

    private func icono(_ app: AppInstalada, _ lado: CGFloat) -> some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.ruta)).resizable().frame(width: lado, height: lado).accessibilityHidden(true)
    }
}

extension RestoApp {
    /// Qué es, por la carpeta de la Biblioteca en la que está. La ruta se enseña debajo.
    var queEs: String {
        let partes = pieza.ruta.split(separator: "/").map(String.init)
        guard let biblioteca = partes.lastIndex(of: "Library"), biblioteca + 1 < partes.count else { return (pieza.ruta as NSString).lastPathComponent }
        let clave: String? = switch partes[biblioteca + 1] {
        case "Caches": "caches"
        case "Logs": "logs"
        case "Application Support": "datos"
        case "Preferences": "ajustes"
        case "Saved Application State": "ventanas"
        case "HTTPStorages", "WebKit", "Cookies": "web"
        case "Application Scripts": "guiones"
        case "Containers": "aparte"
        case "Group Containers": "grupo"
        case "LaunchAgents": "arranque"
        default: nil
        }
        return clave.map { TextosDesinstalar.t("desinstalar.pieza.\($0)") } ?? (pieza.ruta as NSString).lastPathComponent
    }
}
