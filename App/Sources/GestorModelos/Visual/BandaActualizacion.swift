//
//  BandaActualizacion.swift — una línea que cuenta lo que ha pasado con la versión de Brida
//
//  Sale una vez: tras actualizarse, tras volver a la versión anterior o antes de instalar una versión
//  con la que macOS volverá a pedir permisos. No tapa nada ni pide decidir; se cierra y no vuelve.
//

import GestorModelosCore
import SwiftUI

struct BandaActualizacion: View {
    enum Contenido: Equatable {
        case actualizada(version: String, permisos: [PermisoBrida])
        case volvio(version: String, sigue: String)
        case perdera(version: String, permisos: [PermisoBrida])
    }

    @State private var almacen: AlmacenActualizacionBrida
    @State private var novedades = false
    @State private var renovando = false
    @Environment(\.scenePhase) private var faseEscena

    init(almacen: AlmacenActualizacionBrida = .compartido) { _almacen = State(initialValue: almacen) }

    static func contenido(_ almacen: AlmacenActualizacionBrida) -> Contenido? {
        if let ultima = almacen.ultima {
            return ultima.desenlace == .instalada
                ? .actualizada(version: ultima.version, permisos: almacen.permisosPerdidos)
                : .volvio(version: ultima.version, sigue: ultima.desde)
        }
        guard almacen.espera == .permisos, case .preparada(let preparacion) = almacen.fase else { return nil }
        return .perdera(version: preparacion.release.version?.description ?? preparacion.release.etiqueta,
                        permisos: almacen.permisosPorPerder)
    }

    var body: some View {
        if let contenido = Self.contenido(almacen) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                IconoPixel(Self.icono(contenido))
                    .foregroundStyle(Self.esAviso(contenido) ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                Text(Self.texto(contenido))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                acciones(contenido)
            }
            .bandaDeVentana()
            .accessibilityElement(children: .contain)
            .onAppear { if case .perdera = contenido { almacen.avisoDePermisosALaVista() } }
            .onChange(of: faseEscena) { _, nueva in
                if nueva == .active { Task { await almacen.releerPermisos() } }
            }
            .hojaBrida(isPresented: $novedades, titulo: TextosZona02a.t("actualizacion.novedades.titulo", versionVisible)) {
                NovedadesBridaVista()
            }
        }
    }

    private var versionVisible: String { almacen.ultima?.version ?? almacen.versionInstalada }

    @ViewBuilder
    private func acciones(_ contenido: Contenido) -> some View {
        switch contenido {
        case let .actualizada(_, permisos):
            if !permisos.isEmpty {
                Button(TextosZona02a.t("actualizacion.banda.renovar")) {
                    renovando = true
                    Task {
                        await almacen.renovarPermisos()
                        renovando = false
                    }
                }
                .buttonStyle(.bridaPrimario).disabled(renovando)
            }
            Button(TextosZona02a.t("actualizacion.banda.novedades")) { novedades = true }.buttonStyle(.bridaSecundario)
            cerrar
        case .volvio:
            cerrar
        case .perdera:
            Button(TextosZona02a.t("actualizacion.banda.de-acuerdo")) { Task { await almacen.aceptarPerderPermisos() } }
                .buttonStyle(.bridaSecundario)
        }
    }

    private var cerrar: some View {
        Button { almacen.cerrarLoUltimo() } label: { IconoPixel(.cerrar) }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("actualizacion.banda.cerrar"))
            .tooltipBrida(TextosZona02a.t("actualizacion.banda.cerrar"))
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Estilo.espacioMicro }
    }

    static func texto(_ contenido: Contenido) -> String {
        switch contenido {
        case let .actualizada(version, permisos):
            let frase = TextosZona02a.t("actualizacion.banda.actualizada", version)
            guard !permisos.isEmpty else { return frase }
            return FormatoNumeros.unirFrases([frase, TextosZona02a.t("actualizacion.banda.permisos-perdidos", lista(permisos))])
        case let .volvio(version, sigue):
            return TextosZona02a.t("actualizacion.banda.volvio", version, sigue)
        case let .perdera(version, permisos):
            return TextosZona02a.t("actualizacion.banda.perdera", version, lista(permisos))
        }
    }

    private static func lista(_ permisos: [PermisoBrida]) -> String {
        permisos.map(\.titulo).formatted(.list(type: .and).locale(IdiomaApp.localeActiva))
    }

    private static func icono(_ contenido: Contenido) -> IconoBrida {
        switch contenido {
        case let .actualizada(_, permisos): permisos.isEmpty ? .aplicado : .aviso
        case .volvio, .perdera: .aviso
        }
    }

    private static func esAviso(_ contenido: Contenido) -> Bool { icono(contenido) == .aviso }
}

/// Las novedades de esta versión, que viajan dentro de la app en los tres idiomas.
struct NovedadesBridaVista: View {
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            TextoMarkdownSaneadoVista(texto: Self.texto(idioma: IdiomaApp.codigoCatalogo(for: locale))
                                      ?? TextosZona02a.t("actualizacion.novedades.sin-notas"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .barrasEnMargenBrida()
        .frame(maxHeight: 420)
    }

    /// Sin la primera línea, que es el número de versión y ya está en el título.
    nonisolated static func texto(idioma: String, recursos: URL? = Bundle.main.resourceURL) -> String? {
        guard let ruta = recursos?.appendingPathComponent("Novedades/\(idioma).md"),
              let datos = FileManager.default.contents(atPath: ruta.path) else { return nil }
        let texto = String(decoding: datos, as: UTF8.self)
        return texto.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init)
    }
}
