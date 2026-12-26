//
//  VistaPortapapeles.swift — buscar, elegir y volver a copiar
//
//  Se maneja sin ratón: se escribe para buscar, las flechas eligen, Retorno copia y ⌘1 a ⌘9 copian las primeras. Lo copiado
//  es de la persona y puede ser enorme: es lo único de la barra que se enseña recortado, a dos líneas.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaPortapapeles: View {
    @Bindable var utilidad: UtilidadPortapapeles
    @FocusState private var buscando: Bool
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch utilidad.situacion {
            case .abriendo: TextoVacioBarra(texto: TextosPortapapeles.t("copiado.estado.abriendo"))
            case .ilegible: cerrado(TextosPortapapeles.t("copiado.ilegible.texto"))
            case .sinClave: cerrado(TextosPortapapeles.t("copiado.sin-clave.texto"))
            case .lista where utilidad.enAjustes: AjustesPortapapelesVista(utilidad: utilidad)
            case .lista: lista
            }
            if utilidad.ajustesPerdidos {
                TextoFalloBarra(texto: TextosPortapapeles.t("copiado.nota.ajustes")).padding(.horizontal, 16).padding(.vertical, 6)
            }
            if let nota = utilidad.nota {
                TextoFalloBarra(texto: nota).padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
        .onChange(of: utilidad.enAjustes) { almacen?.alCambiar() }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
        .onChange(of: utilidad.ajustes.excluidas) { almacen?.alCambiar() }
    }

    private func cerrado(_ texto: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(texto).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
            if utilidad.situacion == .ilegible {
                Button(TextosPortapapeles.t("copiado.de-nuevo")) { utilidad.pedirEmpezarDeNuevo() }
                    .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                    .aroFocoBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var lista: some View {
        let visibles = utilidad.visibles
        VStack(alignment: .leading, spacing: 8) {
            CampoBusquedaBarra(indicacion: TextosPortapapeles.t("copiado.buscar"), texto: $utilidad.busqueda, enfocado: $buscando)
                .onAppear { buscando = true }
            SelectorBarra(etiqueta: TextosPortapapeles.t("copiado.filtro"),
                          opciones: FiltroPortapapeles.allCases.map { ($0, TextosPortapapeles.t("copiado.filtro.\($0.rawValue)")) },
                          elegido: utilidad.filtro, mini: true) { utilidad.filtro = $0 }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        if visibles.isEmpty {
            vacio.overlay(alignment: .top) { ReglaBarra() }
        } else {
            ScrollViewReader { desplazador in
                ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen?.alCambiar() }) {
                    ForEach(Array(visibles.prefix(UtilidadPortapapeles.aLaVista).enumerated()), id: \.element.id) { lugar, entrada in
                        FilaPortapapeles(utilidad: utilidad, entrada: entrada, numero: lugar < 9 ? lugar + 1 : nil,
                                         elegida: entrada.id == utilidad.elegida)
                            .id(entrada.id)
                    }
                    if visibles.count > UtilidadPortapapeles.aLaVista {
                        TextoVacioBarra(texto: TextosPortapapeles.t("copiado.hay-mas", visibles.count - UtilidadPortapapeles.aLaVista))
                    }
                }
                .onChange(of: utilidad.elegida) { _, nueva in
                    if let nueva { desplazador.scrollTo(nueva) }
                }
            }
        }
        pie
    }

    @ViewBuilder
    private var vacio: some View {
        if !utilidad.entradas.isEmpty {
            TextoVacioBarra(texto: TextosPortapapeles.t("copiado.sin-resultados"))
        } else if utilidad.ajustes.pausado {
            TextoVacioBarra(texto: TextosPortapapeles.t("copiado.estado.pausado"), ayuda: TextosPortapapeles.t("copiado.pausado.ayuda"))
        } else {
            TextoVacioBarra(texto: TextosPortapapeles.t("copiado.estado.vacio"), ayuda: TextosPortapapeles.t("copiado.vacio.ayuda"))
        }
    }

    private var pie: some View {
        HStack(spacing: 6) {
            Text(utilidad.ajustes.pausado ? TextosPortapapeles.t("copiado.estado.pausado")
                 : utilidad.entradas.isEmpty ? "" : TextosPortapapeles.t("copiado.pie", utilidad.entradas.count, FormatoNumeros.bytes(utilidad.bytes)))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(utilidad.ajustes.pausado ? DisenoBarra.trabajando : DisenoBarra.textoSecundario)
                .monospacedDigit()
                .enteroBarra()
            Spacer(minLength: 4)
            Button(TextosPortapapeles.t(utilidad.ajustes.pausado ? "copiado.seguir" : "copiado.pausar")) { utilidad.pausar(!utilidad.ajustes.pausado) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
            Button(TextosPortapapeles.t("copiado.ajustes")) { utilidad.enAjustes = true }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

struct FilaPortapapeles: View {
    let utilidad: UtilidadPortapapeles
    let entrada: EntradaPortapapeles
    let numero: Int?
    let elegida: Bool
    @State private var encima = false

    private var color: Color { elegida ? DisenoBarra.superficie : DisenoBarra.texto }
    private var colorApoyo: Color { elegida ? DisenoBarra.superficie : DisenoBarra.textoSecundario }

    var body: some View {
        HStack(spacing: 8) {
            Button { utilidad.usar(entrada, sinFormato: NSEvent.modifierFlags.contains(.shift)) } label: {
                HStack(spacing: 10) {
                    muestra.frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.titulo(entrada))
                            .font(DisenoBarra.lectura(13)).foregroundStyle(color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(Self.procedencia(entrada))
                            .font(DisenoBarra.lectura(11)).foregroundStyle(colorApoyo)
                    }
                    Spacer(minLength: 4)
                    if entrada.fijada { VistaIconoBarra(icono: .fijado, lado: 12, color: color) }
                    if let numero { Text("⌘\(numero)").font(DisenoBarra.mono(11)).foregroundStyle(colorApoyo).accessibilityHidden(true) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([Self.titulo(entrada), Self.procedencia(entrada)].joined(separator: ", "))
            .accessibilityValue(entrada.fijada ? TextosPortapapeles.t("copiado.fijada") : "")
            .accessibilityHint(TextosPortapapeles.t("copiado.usar"))
            .accessibilityAddTraits(elegida ? .isSelected : [])
            .accessibilityActions { acciones }
            // Guarda su sitio aunque no se vea: la fila no cambia al pasar por encima.
            Menu { acciones } label: { ImagenIconoBarra(icono: .masAcciones, lado: 14, color: color).frame(width: 24, height: 24) }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .aroFocoBarra()
                .fixedSize()
                .opacity(encima || elegida ? 1 : 0)
                .disabled(!encima && !elegida)
                .accessibilityHidden(true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(elegida ? DisenoBarra.texto : encima ? DisenoBarra.rellenoHover : .clear)
        .onHover { encima = $0 }
        .overlay(alignment: .top) { ReglaBarra() }
    }

    @ViewBuilder
    private var acciones: some View {
        if entrada.clase == .texto, entrada.piezas.contains(where: { $0.tipo.contains("rtf") }) {
            Button(TextosPortapapeles.t("copiado.sin-formato")) { utilidad.usar(entrada, sinFormato: true) }
        }
        Button(TextosPortapapeles.t(entrada.fijada ? "copiado.soltar" : "copiado.fijar")) { utilidad.fijar(entrada.id) }
        if let nombre = entrada.nombreApp, let app = entrada.app {
            Button(TextosPortapapeles.t("copiado.excluir", nombre)) { utilidad.excluir(app) }
        }
        Button(TextosPortapapeles.t("copiado.borrar")) { utilidad.borrar(entrada.id) }
    }

    @ViewBuilder
    private var muestra: some View {
        switch entrada.clase {
        case .imagen:
            if let datos = entrada.miniatura, let imagen = NSImage(data: datos) {
                Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit).frame(width: 28, height: 24)
            } else {
                VistaIconoBarra(icono: .imagen, color: color)
            }
        case .color:
            DisenoBarra.forma(.control).fill(Self.color(entrada.texto) ?? .clear).frame(width: 16, height: 16)
                .overlay(DisenoBarra.forma(.control).strokeBorder(DisenoBarra.bordeControl, lineWidth: 1))
        case .enlace: VistaIconoBarra(icono: .enlace, color: color)
        case .archivos: VistaIconoBarra(icono: .archivos, color: color)
        case .texto: VistaIconoBarra(icono: .texto, color: color)
        }
    }

    static func titulo(_ entrada: EntradaPortapapeles) -> String {
        if entrada.clase == .imagen {
            return TextosPortapapeles.t("copiado.imagen", FormatoNumeros.entero(entrada.ancho ?? 0), FormatoNumeros.entero(entrada.alto ?? 0))
        }
        if entrada.clase == .archivos, entrada.rutas.count > 1 { return TextosPortapapeles.t("copiado.archivos", entrada.rutas.count, entrada.texto) }
        // El principio, en una sola tirada: los saltos de línea dejarían ver solo la primera palabra.
        return entrada.texto.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func procedencia(_ entrada: EntradaPortapapeles, ahora: Date = Date()) -> String {
        [entrada.nombreApp, FormatoBarra.horaRelativa(entrada.fecha, ahora: ahora)].compactMap { $0 }.joined(separator: " · ")
    }

    static func color(_ texto: String) -> Color? {
        var cifras = texto.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().map(String.init)
        if cifras.count == 3 { cifras = cifras.flatMap { [$0, $0] } }
        guard cifras.count >= 6, let valor = UInt32(cifras.prefix(6).joined(), radix: 16) else { return nil }
        return Color(.sRGB, red: Double(valor >> 16 & 0xFF) / 255, green: Double(valor >> 8 & 0xFF) / 255, blue: Double(valor & 0xFF) / 255)
    }
}

struct AjustesPortapapelesVista: View {
    let utilidad: UtilidadPortapapeles

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            opcion("copiado.ajustes.cuantas") {
                SelectorBarra(etiqueta: TextosPortapapeles.t("copiado.ajustes.cuantas"),
                              opciones: AjustesPortapapeles.maximos.map { ($0, FormatoNumeros.entero($0)) },
                              elegido: utilidad.ajustes.maximo, mini: true) { nuevo in utilidad.cambiarAjustes { $0.maximo = nuevo } }
            }
            opcion("copiado.ajustes.tiempo") {
                SelectorBarra(etiqueta: TextosPortapapeles.t("copiado.ajustes.tiempo"),
                              opciones: AjustesPortapapeles.plazos.map { ($0, TextosPortapapeles.t("copiado.ajustes.dias", $0)) },
                              elegido: utilidad.ajustes.dias, mini: true) { nuevo in utilidad.cambiarAjustes { $0.dias = nuevo } }
            }
            VStack(alignment: .leading, spacing: 2) {
                CasillaBarra(titulo: TextosPortapapeles.t("copiado.ajustes.pegar"), activa: utilidad.ajustes.pegarDirecto) {
                    utilidad.cambiarAjustes { $0.pegarDirecto.toggle() }
                }
                ayuda("copiado.ajustes.pegar-ayuda").padding(.leading, 26)
            }
            VStack(alignment: .leading, spacing: 4) {
                titulo("copiado.ajustes.excluidas")
                ayuda("copiado.ajustes.excluidas-ayuda")
                ForEach(utilidad.ajustes.excluidas, id: \.self) { app in
                    HStack(spacing: 8) {
                        Text(Self.nombre(app)).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 4)
                        BotonIconoBarra(icono: .cerrar, titulo: TextosPortapapeles.t("copiado.ajustes.volver-a-guardar", Self.nombre(app)), lado: 11) {
                            utilidad.cambiarAjustes { $0.excluidas.removeAll { $0 == app } }
                        }
                    }
                }
                anadirExcluida.padding(.top, 2)
            }
            HStack(spacing: 6) {
                Button(TextosPortapapeles.t("copiado.vaciar")) { utilidad.pedirVaciar() }
                    .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                    .aroFocoBarra()
                    .disabled(!utilidad.entradas.contains { !$0.fijada })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    /// Para excluir una app antes de copiar nada de ella.
    private var anadirExcluida: some View {
        Menu {
            ForEach(AppAbierta.todas().filter { !utilidad.ajustes.excluidas.contains($0.id) && !LectorPortapapeles.esGestor($0.id) }) { app in
                Button(app.nombre) { utilidad.excluir(app.id) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(TextosPortapapeles.t("copiado.ajustes.excluir-abierta"))
                ImagenIconoBarra(icono: .bajar, lado: 11)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .fixedSize()
    }

    private func opcion(_ clave: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            titulo(clave)
            control()
        }
    }

    private func titulo(_ clave: String) -> some View {
        Text(TextosPortapapeles.t(clave)).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
    }

    private func ayuda(_ clave: String) -> some View {
        Text(TextosPortapapeles.t(clave)).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
    }

    /// El nombre de la app si sigue instalada; si no, su identificador.
    static func nombre(_ app: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return app }
        let visible = FileManager.default.displayName(atPath: url.path)
        return visible.hasSuffix(".app") ? String(visible.dropLast(4)) : visible
    }
}
