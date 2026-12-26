//
//  VistaUtilidadesBarra.swift — la pestaña «Utilidades»
//
//  Todas las filas tienen la misma forma: icono, nombre, cómo está y su mando. Así se lee de un vistazo aunque dentro haya
//  cosas muy distintas.
//

import GestorModelosCore
import SwiftUI

struct VistaUtilidadesBarra: View {
    let vm: BarraVM
    let almacen: AlmacenUtilidades

    var body: some View {
        if let pregunta = almacen.pregunta {
            VistaPreguntaUtilidad(almacen: almacen, pregunta: pregunta)
        } else {
            switch almacen.pantallaVisible {
            case .lista:
                ListaUtilidadesBarra(vm: vm, almacen: almacen)
            case .elegir:
                ElegirUtilidadesBarra(vm: vm, almacen: almacen)
            case let .utilidad(id):
                if let utilidad = almacen.utilidad(id) {
                    PantallaUtilidadBarra(almacen: almacen, utilidad: utilidad)
                }
            }
        }
    }
}

// MARK: Las encendidas

private struct ListaUtilidadesBarra: View {
    let vm: BarraVM
    let almacen: AlmacenUtilidades

    private var ocultas: Int { almacen.encendidas.count - almacen.enElPanel.count }

    var body: some View {
        VStack(spacing: 0) {
            CabeceraBarra(vm: vm)
            ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { vm.alCambiarPanel?() }) {
                ForEach(almacen.enElPanel, id: \.id) { utilidad in
                    if almacen.faltaPermiso(utilidad) == nil, let propia = utilidad.filaPropia() {
                        Button { almacen.ir(a: .utilidad(utilidad.id)) } label: { propia.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .aroFocoBarra(margen: 4)
                            .accessibilityHint(TextosUtilidades.t("utilidades.abrir", utilidad.id.nombre))
                            .overlay(alignment: .top) { ReglaBarra() }
                    } else {
                        FilaUtilidadBarra(almacen: almacen, utilidad: utilidad)
                    }
                }
                if almacen.enElPanel.isEmpty {
                    TextoVacioBarra(texto: TextosUtilidades.t("utilidades.lista.todas-ocultas"),
                                    ayuda: TextosUtilidades.t("utilidades.lista.todas-ocultas-ayuda"))
                }
            }
            HStack(spacing: 8) {
                Button(TextosUtilidades.t("utilidades.elegir")) { almacen.ir(a: .elegir) }
                    .buttonStyle(EstiloBotonBarra())
                    .aroFocoBarra()
                Spacer(minLength: 8)
                if ocultas > 0, !almacen.enElPanel.isEmpty {
                    Text(TextosUtilidades.t("utilidades.lista.ocultas", ocultas))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }
}

private struct FilaUtilidadBarra: View {
    let almacen: AlmacenUtilidades
    let utilidad: any UtilidadBarra
    @State private var encima = false

    var body: some View {
        let falta = almacen.faltaPermiso(utilidad)
        HStack(spacing: 8) {
            Button { almacen.ir(a: .utilidad(utilidad.id)) } label: {
                HStack(spacing: 10) {
                    VistaIconoBarra(icono: utilidad.id.icono, lado: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(utilidad.id.nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto)
                        Text(falta == nil ? utilidad.estado : TextosUtilidades.t("utilidades.permiso.falta"))
                            .font(DisenoBarra.lectura(11))
                            .foregroundStyle(falta == nil ? DisenoBarra.textoSecundario : DisenoBarra.trabajando)
                            .enteroBarra()
                    }
                    Spacer(minLength: 4)
                    if utilidad.mando() == nil, let atajo = almacen.ajustes.atajo(utilidad.id) {
                        Text(atajo.texto).font(DisenoBarra.mono(11)).foregroundStyle(DisenoBarra.textoSecundario).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra()
            .accessibilityElement(children: .combine)
            .accessibilityHint(TextosUtilidades.t("utilidades.abrir", utilidad.id.nombre))
            if falta == nil, let mando = utilidad.mando() { mando }
            VistaIconoBarra(icono: .chevronDerecha, lado: 11, color: DisenoBarra.icono)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(encima ? DisenoBarra.rellenoHover : .clear)
        .onHover { encima = $0 }
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

// MARK: Una utilidad entera

private struct PantallaUtilidadBarra: View {
    let almacen: AlmacenUtilidades
    let utilidad: any UtilidadBarra

    var body: some View {
        VStack(spacing: 0) {
            let dentro = utilidad.dentro
            CabeceraUtilidadBarra(titulo: dentro?.titulo ?? utilidad.id.nombre, volver: dentro?.volver ?? { almacen.ir(a: .lista) })
            if let permiso = almacen.faltaPermiso(utilidad) {
                AvisoPermisoBarra(almacen: almacen, permiso: permiso).padding(.bottom, 12)
            }
            utilidad.pantalla()
            PieUtilidadBarra(almacen: almacen, id: utilidad.id)
        }
    }
}

struct CabeceraUtilidadBarra: View {
    let titulo: String
    let volver: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            BotonIconoBarra(icono: .chevronIzquierda, titulo: TextosZona02e.t("barra.comun.volver"), accion: volver)
            Text(titulo)
                .font(DisenoBarra.lectura(14))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Su atajo y cómo apagarla: al final de cada pantalla, siempre en el mismo sitio.
private struct PieUtilidadBarra: View {
    let almacen: AlmacenUtilidades
    let id: IdUtilidadBarra

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BotonAtajoBarra(almacen: almacen, clave: ClaveAtajo(id))
                if almacen.grabandoAtajo != ClaveAtajo(id) {
                    Spacer(minLength: 4)
                    Button(TextosUtilidades.t("utilidades.apagar")) { almacen.pedirApagar(id) }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                }
            }
            if let fallo = almacen.fallo, fallo.id == id { TextoFalloBarra(texto: fallo.texto) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

struct TextoFalloBarra: View {
    let texto: String

    var body: some View {
        Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.error).enteroBarra()
    }
}

// MARK: Elegir y ordenar

private struct ElegirUtilidadesBarra: View {
    let vm: BarraVM
    let almacen: AlmacenUtilidades

    var body: some View {
        let arriba = almacen.enElegir, ordenables = almacen.ordenables
        VStack(spacing: 0) {
            if arriba.isEmpty {
                CabeceraBarra(vm: vm)
                Text(TextosUtilidades.t("utilidades.elegir.primera-vez"))
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.textoCuerpo)
                    .enteroBarra()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else {
                CabeceraUtilidadBarra(titulo: TextosUtilidades.t("utilidades.elegir")) { almacen.ir(a: .lista) }
            }
            ScrollViewReader { lector in
                ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { vm.alCambiarPanel?() }) {
                    if !arriba.isEmpty {
                        titulo(TextosUtilidades.t("utilidades.elegir.encendidas"))
                        ForEach(arriba.compactMap(almacen.utilidad), id: \.id) { utilidad in
                            if let lugar = ordenables.firstIndex(of: utilidad.id) {
                                ordenable(utilidad, primera: lugar == 0, ultima: lugar == ordenables.count - 1)
                            } else {
                                elegible(utilidad)
                            }
                        }
                    }
                    ForEach(GrupoUtilidades.allCases, id: \.self) { grupo in
                        let suyas = almacen.disponibles.filter { $0.id.grupo == grupo && !arriba.contains($0.id) }
                        if !suyas.isEmpty {
                            titulo(grupo.titulo)
                            ForEach(suyas, id: \.id) { elegible($0) }
                        }
                    }
                    // Aire bajo la última fila: es el borde del panel.
                    Color.clear.frame(height: 8)
                }
                .onChange(of: almacen.senalada, initial: true) { _, id in
                    if let id { lector.scrollTo(id, anchor: .center) }
                }
            }
            // La primera vez no hay flecha para volver: esto lleva a lo elegido.
            if arriba.isEmpty, !almacen.encendidas.isEmpty {
                HStack(spacing: 8) {
                    Text(TextosUtilidades.t("utilidades.elegir.cuantas", almacen.encendidas.count))
                        .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
                    Spacer(minLength: 8)
                    Button(TextosUtilidades.t("utilidades.elegir.listo")) { almacen.ir(a: .lista) }
                        .buttonStyle(EstiloBotonBarra(tipo: .primario))
                        .aroFocoBarra()
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { ReglaBarra() }
            }
        }
    }

    private func titulo(_ texto: String) -> some View {
        EtiquetaBarra(texto: texto)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { ReglaBarra() }
    }

    private func ordenable(_ utilidad: any UtilidadBarra, primera: Bool, ultima: Bool) -> some View {
        let id = utilidad.id
        let oculta = almacen.ajustes.oculta(id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                VistaIconoBarra(icono: id.icono, lado: 14, color: oculta ? DisenoBarra.icono : DisenoBarra.texto)
                    .padding(.trailing, 8)
                Text(id.nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Spacer(minLength: 4)
                BotonIconoBarra(icono: .subir, titulo: TextosUtilidades.t("utilidades.elegir.subir", id.nombre), lado: 12) {
                    almacen.mover(id, haciaArriba: true)
                }
                .disabled(primera)
                BotonIconoBarra(icono: .bajar, titulo: TextosUtilidades.t("utilidades.elegir.bajar", id.nombre), lado: 12) {
                    almacen.mover(id, haciaArriba: false)
                }
                .disabled(ultima)
                BotonIconoBarra(icono: oculta ? .oculto : .visible,
                                titulo: TextosUtilidades.t(oculta ? "utilidades.elegir.mostrar" : "utilidades.elegir.ocultar", id.nombre),
                                color: oculta ? DisenoBarra.textoSecundario : DisenoBarra.texto) {
                    almacen.ocultar(id, !oculta)
                }
                CasillaBarra(titulo: id.nombre, activa: true, conTitulo: false) { almacen.pedirApagar(id) }
            }
            if let fallo = almacen.fallo, fallo.id == id { TextoFalloBarra(texto: fallo.texto) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: TextosUtilidades.t("utilidades.elegir.subir", id.nombre)) { almacen.mover(id, haciaArriba: true) }
        .accessibilityAction(named: TextosUtilidades.t("utilidades.elegir.bajar", id.nombre)) { almacen.mover(id, haciaArriba: false) }
    }

    /// Se enciende o se apaga pulsando en cualquier parte de su fila.
    private func elegible(_ utilidad: any UtilidadBarra) -> some View {
        let id = utilidad.id, activa = almacen.ajustes.encendida(id)
        return Button { activa ? almacen.pedirApagar(id) : almacen.pedirEncender(id) } label: {
            HStack(spacing: 10) {
                VistaIconoBarra(icono: id.icono, lado: 14, color: activa ? DisenoBarra.texto : DisenoBarra.icono)
                VStack(alignment: .leading, spacing: 1) {
                    Text(id.nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto)
                    Text(utilidad.descripcion)
                        .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario)
                        .multilineTextAlignment(.leading)
                        .enteroBarra()
                    if let fallo = almacen.fallo, fallo.id == id { TextoFalloBarra(texto: fallo.texto) }
                }
                Spacer(minLength: 8)
                VistaIconoBarra(icono: activa ? .casillaMarcada : .casilla, lado: 18, color: activa ? DisenoBarra.acento : DisenoBarra.bordeControl)
                    .frame(width: 24, height: 24)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(almacen.senalada == id ? DisenoBarra.rellenoHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .aroFocoBarra(margen: 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(TextosUtilidades.t(activa ? "utilidades.si" : "utilidades.no"))
    }
}

// MARK: Preguntar antes

private struct VistaPreguntaUtilidad: View {
    let almacen: AlmacenUtilidades
    let pregunta: PreguntaUtilidad
    @AccessibilityFocusState private var foco: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(pregunta.titulo)
                .font(DisenoBarra.lectura(14)).foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
                .accessibilityFocused($foco)
                .onAppear { foco = true }
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            // Una lista larga se lee entera sin que los botones se salgan de la pantalla.
            ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen.alCambiar() }) {
                Text(pregunta.texto)
                    .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo)
                    .enteroBarra()
                    .padding([.horizontal, .bottom], 16)
            }
            ReglaBarra()
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(TextosZona02e.t("barra.comun.cancelar")) { almacen.contestar(false) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .keyboardShortcut(.cancelAction)
                boton
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { almacen.contestar(false) }
    }

    /// Retorno acepta, salvo lo que borra algo.
    @ViewBuilder
    private var boton: some View {
        if pregunta.destructiva {
            Button(pregunta.boton) { almacen.contestar(true) }.buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true)).aroFocoBarra()
        } else {
            Button(pregunta.boton) { almacen.contestar(true) }
                .buttonStyle(EstiloBotonBarra(tipo: .primario, mini: true))
                .aroFocoBarra()
                .keyboardShortcut(.defaultAction)
        }
    }
}
