//
//  ListaArchivosRevision.swift — los archivos que cambian, por carpetas
//

import GestorModelosCore
import SwiftUI

struct ListaArchivosRevision: View {
    let almacen: AlmacenRevision
    @FocusState private var enfocada: Bool
    /// El filtro sobra cuando la lista se ve de un vistazo.
    private static let desdeCuantos = 12

    var body: some View {
        @Bindable var almacen = almacen
        VStack(alignment: .leading, spacing: 0) {
            if almacen.archivos.count > 1 {
                InterruptorBrida(TextosRevision.t("seguidos"), activo: Binding { almacen.todosSeguidos } set: { almacen.ponerTodosSeguidos($0) })
                    .tooltipBrida(TextosRevision.t("seguidos.ayuda"))
                    .padding(.horizontal, Estilo.espacioTarjeta - 4)
                    .frame(minHeight: CabeceraArchivoRevision.alto)
                ReglaBrida()
            }
            if almacen.archivos.count >= Self.desdeCuantos {
                CampoBusquedaBrida(texto: $almacen.filtro, indicacion: TextosRevision.t("lista.buscar"))
                    .padding(.horizontal, Estilo.espacioControl)
                    .frame(minHeight: Estilo.objetivoTactilMin)
                ReglaBrida()
            }
            ScrollViewReader { lector in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let raiz = almacen.raizDeMas {
                            nota(TextosRevision.t("lista.de-toda-la-raiz", PresentacionComentario.nombreVisible(RutaRevision.nombre(raiz))))
                        }
                        ForEach(almacen.gruposFiltrados) { grupo in
                            if !grupo.carpeta.isEmpty { cabecera(grupo.carpeta) }
                            ForEach(grupo.archivos) { archivo in
                                FilaArchivoRevision(archivo: archivo, elegido: archivo.ruta == almacen.elegido, enfocada: enfocada,
                                                    comentarios: almacen.registro.de(archivo.ruta).count, visto: almacen.visto(archivo)) {
                                    almacen.elegir(archivo.ruta)
                                }
                                .id(archivo.ruta)
                            }
                        }
                        if almacen.gruposFiltrados.isEmpty {
                            Text(TextosRevision.t("lista.ninguno"))
                                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                                .padding(Estilo.espacioTarjeta)
                        }
                        notas
                    }
                    .padding(.vertical, Estilo.espacioControl)
                }
                .barrasBrida()
                .onChange(of: almacen.elegido) { _, ruta in
                    if let ruta { lector.scrollTo(ruta) }
                }
            }
            .receptorFocoBrida($enfocada)
            .onKeyPress(.downArrow) { almacen.mover(1); return .handled }
            .onKeyPress(.upArrow) { almacen.mover(-1); return .handled }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosRevision.t("lista.nombre"))
    }

    private func cabecera(_ carpeta: String) -> some View {
        let nombre = PresentacionComentario.nombreVisible(carpeta)
        return Text(nombre)
            .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
            .lineLimit(1).truncationMode(.head)
            .padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.top, Estilo.espacioGrupo).padding(.bottom, Estilo.espacioMicro)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tooltipBrida(nombre)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var notas: some View {
        if let dentro = almacen.cambios?.repositoriosDentro, !dentro.isEmpty {
            nota(TextosRevision.t("lista.repositorios-dentro",
                                  dentro.map { PresentacionComentario.nombreVisible($0.hasSuffix("/") ? String($0.dropLast()) : $0) }
                                      .joined(separator: ", ")))
        }
    }

    private func nota(_ texto: String) -> some View {
        Text(texto)
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
            .padding(Estilo.espacioTarjeta)
    }
}

struct FilaArchivoRevision: View {
    let archivo: ArchivoCambiado
    let elegido: Bool
    let enfocada: Bool
    let comentarios: Int
    let visto: Bool
    let accion: () -> Void
    @State private var encima = false

    private var principal: Color { elegido ? Estilo.textoElegido() : Estilo.texto }
    private func color(_ propio: Color) -> Color { elegido ? Estilo.textoElegido() : propio }

    var body: some View {
        let nombre = PresentacionComentario.nombreVisible(RutaRevision.nombre(archivo.ruta))
        Button(action: accion) {
            HStack(spacing: Estilo.espacioControl) {
                Text(nombre)
                    .font(Estilo.mono(12)).foregroundStyle(principal)
                    .strikethrough(archivo.tipo == .borrado)
                    .lineLimit(1).truncationMode(.middle)
                if visto { IconoPixel(.cabe).foregroundStyle(color(Estilo.estadoActivo)) }
                if !archivo.avisos.isEmpty {
                    IconoPixel(.aviso).foregroundStyle(color(Estilo.estadoTrabajando))
                }
                Spacer(minLength: Estilo.espacioMicro)
                if comentarios > 0 {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.asistente)
                        Text(FormatoNumeros.entero(comentarios)).font(Estilo.mono(11))
                    }
                    .foregroundStyle(color(Estilo.textoSecundario))
                }
                CuentaLineas(archivo: archivo, invertida: elegido)
            }
            .padding(.horizontal, Estilo.espacioTarjeta - Estilo.espacioMicro)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .fondoElegido(elegido, reposo: encima ? Estilo.rellenoHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .focusable(false)
        .anilloFocoBrida(elegido && enfocada)
        // Sin este margen, la marca redondeada se corta contra el borde.
        .padding(.horizontal, Estilo.espacioMicro)
        .onHover { encima = $0 }
        .tooltipBrida(ayuda)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PresentacionArchivo.leido(archivo, comentarios: comentarios, visto: visto))
        .accessibilityAddTraits(elegido ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { accion() }
    }

    private var ayuda: String {
        let ruta = PresentacionComentario.nombreVisible(archivo.ruta)
        guard let antes = archivo.rutaAntes else { return ruta }
        return TextosRevision.t("lista.renombrado", ruta, PresentacionComentario.nombreVisible(antes))
    }
}

/// «+48 −6», o qué es si no son líneas.
struct CuentaLineas: View {
    let archivo: ArchivoCambiado
    var invertida = false

    var body: some View {
        HStack(spacing: Estilo.espacioMicro) {
            if archivo.clase == .binario || archivo.clase == .repositorio {
                Text(PresentacionArchivo.tipo(archivo.tipo)).foregroundStyle(invertida ? Estilo.textoElegido() : Estilo.textoSecundario)
            } else if archivo.mas == 0, archivo.menos == 0 {
                Text(PresentacionArchivo.tipo(archivo.tipo)).foregroundStyle(invertida ? Estilo.textoElegido() : Estilo.textoSecundario)
            } else {
                Cifras(mas: archivo.mas, menos: archivo.menos, invertida: invertida)
            }
        }
        .font(Estilo.mono(11))
        .lineLimit(1)
        .fixedSize()
    }

    struct Cifras: View {
        let mas: Int
        let menos: Int
        var invertida = false

        var body: some View {
            HStack(spacing: Estilo.espacioMicro) {
                if mas > 0 { Text("+\(FormatoNumeros.entero(mas))").foregroundStyle(invertida ? Estilo.textoElegido() : Estilo.estadoActivo) }
                if menos > 0 { Text("\u{2212}\(FormatoNumeros.entero(menos))").foregroundStyle(invertida ? Estilo.textoElegido() : Estilo.estadoError) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TextosRevision.t("lista.leidas", FormatoNumeros.entero(mas), FormatoNumeros.entero(menos)))
        }
    }
}
