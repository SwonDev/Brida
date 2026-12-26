//
//  VistaBrillo.swift — atenuar cada pantalla y mover el brillo real de las de Apple
//
//  Cada fila es una pantalla y su luz. El borde de acento marca la que responde a las flechas. El brillo real va aparte y
//  una sola vez: la tecla de macOS no dice a qué pantalla va.
//

import GestorModelosCore
import SwiftUI

/// En la fila de la lista: atenuar todas de golpe o devolverles la luz.
struct MandoBrillo: View {
    let utilidad: UtilidadBrillo

    var body: some View {
        Group {
            if utilidad.estaAtenuada {
                Button(TextosBrillo.t("brillo.mando.restablecer")) { utilidad.restablecerTodas() }
            } else {
                Button(TextosBrillo.t("brillo.mando.atenuar")) { utilidad.atenuarTodas(a: UtilidadBrillo.atenuacionRapida) }
            }
        }
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .fixedSize()
    }
}

struct VistaBrillo: View {
    let utilidad: UtilidadBrillo
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if utilidad.enAtajos, let almacen {
                atajos(almacen)
            } else {
                cabecera
                if let nota = utilidad.nota { aviso(nota) }
                if utilidad.pantallas.isEmpty {
                    texto("brillo.vacio.ayuda", 12, DisenoBarra.textoCuerpo).padding(.horizontal, 16).padding(.bottom, 14)
                } else {
                    filas.help(teclas)
                    brilloReal
                }
            }
        }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
        .onChange(of: utilidad.sinGamma) { almacen?.alCambiar() }
        .onChange(of: utilidad.pantallas) { almacen?.alCambiar() }
        .onChange(of: utilidad.enAtajos) { almacen?.alCambiar() }
    }

    private var cabecera: some View {
        HStack(spacing: 8) {
            PuntoEstadoBarra(tono: utilidad.estaAtenuada ? .activo : .desconocido)
            Text(utilidad.estadoBase)
                .font(DisenoBarra.lectura(13))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 8)
            // Siempre en su sitio: las filas no saltan al mover la luz.
            if !utilidad.pantallas.isEmpty {
                Button(TextosBrillo.t("brillo.mando.restablecer")) { utilidad.restablecerTodas() }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .fixedSize()
                    .disabled(!utilidad.estaAtenuada)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func aviso(_ nota: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VistaIconoBarra(icono: .aviso, lado: 13, color: DisenoBarra.trabajando)
            Text(nota)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DisenoBarra.tonoAviso)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    /// Una sola fila cabe siempre; la zona que se desplaza tiene un alto mínimo y le dejaría un hueco debajo.
    @ViewBuilder
    private var filas: some View {
        if let unica = utilidad.objetivos.first, utilidad.objetivos.count == 1 {
            FilaBrillo(utilidad: utilidad, objetivo: unica)
        } else {
            ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { almacen?.alCambiar() }) {
                ForEach(utilidad.objetivos, id: \.self) { objetivo in
                    FilaBrillo(utilidad: utilidad, objetivo: objetivo)
                }
            }
        }
    }

    private var brilloReal: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                texto("brillo.real.titulo", 13, DisenoBarra.texto)
                texto(utilidad.tieneApple ? "brillo.real.ayuda" : "brillo.real.solo-apple", 11, DisenoBarra.textoSecundario)
            }
            if utilidad.tieneApple {
                HStack(spacing: 6) {
                    Button(TextosBrillo.t("brillo.real.bajar")) { utilidad.pedirBrilloReal(.bajar) }
                        .aroFocoBarra()
                        .accessibilityLabel(TextosBrillo.t("brillo.accion.bajar"))
                    Button(TextosBrillo.t("brillo.real.subir")) { utilidad.pedirBrilloReal(.subir) }
                        .aroFocoBarra()
                        .accessibilityLabel(TextosBrillo.t("brillo.accion.subir"))
                    Spacer(minLength: 8)
                    Button(TextosBrillo.t("brillo.atajos")) { utilidad.enAtajos = true }
                        .aroFocoBarra()
                }
                .buttonStyle(EstiloBotonBarra(mini: true))   // cada botón lleva su .aroFocoBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    /// Lo que hace el teclado con la pantalla abierta, al dejar el puntero encima.
    private var teclas: String {
        let varias = utilidad.pantallas.count > 1
        return ["brillo.teclado.luz", varias ? "brillo.teclado.elegir" : nil, "brillo.teclado.cero", utilidad.tieneApple ? "brillo.teclado.real" : nil]
            .compactMap { $0.map { TextosBrillo.t($0) } }.joined(separator: " · ")
    }

    private func atajos(_ almacen: AlmacenUtilidades) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            texto("brillo.atajos.ayuda", 11, DisenoBarra.textoSecundario)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            ForEach(utilidad.accionesConAtajo, id: \.clave) { accion in
                HStack(spacing: 6) {
                    Text(accion.nombre)
                        .font(DisenoBarra.lectura(12))
                        .foregroundStyle(DisenoBarra.texto)
                        .enteroBarra()
                    if almacen.grabandoAtajo != ClaveAtajo(utilidad.id, accion.clave) { Spacer(minLength: 4) }
                    BotonAtajoBarra(almacen: almacen, clave: ClaveAtajo(utilidad.id, accion.clave), corto: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .overlay(alignment: .top) { ReglaBarra() }
            }
        }
    }

    private func texto(_ clave: String, _ cuerpo: CGFloat, _ color: Color) -> some View {
        Text(TextosBrillo.t(clave)).font(DisenoBarra.lectura(cuerpo)).foregroundStyle(color).enteroBarra()
    }
}

/// Una pantalla, o todas a la vez, y su luz.
private struct FilaBrillo: View {
    let utilidad: UtilidadBrillo
    let objetivo: UtilidadBrillo.Objetivo

    private var elegida: Bool { utilidad.objetivoVisible == objetivo }
    private var sinGamma: Bool {
        switch objetivo {
        case .todas: utilidad.sinGamma.count == utilidad.pantallas.count
        case let .pantalla(id): utilidad.sinGamma.contains(id)
        }
    }
    private var nombre: String {
        switch objetivo {
        case .todas: TextosBrillo.t("brillo.nivel.todas")
        case let .pantalla(id): utilidad.pantallas.first { $0.id == id }?.nombre ?? ""
        }
    }
    private var nivel: Double {
        switch objetivo {
        case .todas: utilidad.nivelComun ?? utilidad.promedio
        case let .pantalla(id): utilidad.nivel(id)
        }
    }
    private var textoNivel: String {
        objetivo == .todas && utilidad.nivelComun == nil ? TextosBrillo.t("brillo.nivel.varias") : UtilidadBrillo.porcentaje(nivel)
    }

    /// La pista va del mínimo al 100 %: todo su recorrido hace algo.
    private var recorrido: Float { Float((nivel - UtilidadBrillo.minimo) / (1 - UtilidadBrillo.minimo)) }

    private func mover(_ recorrido: Float) {
        let nuevo = UtilidadBrillo.minimo + Double(recorrido) * (1 - UtilidadBrillo.minimo)
        switch objetivo {
        case .todas: utilidad.atenuarTodas(a: nuevo)
        case let .pantalla(id): utilidad.atenuar(id, a: nuevo)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { utilidad.seleccionar(objetivo) } label: {
                HStack(spacing: 8) {
                    Text(nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                    Spacer(minLength: 4)
                    Text(textoNivel).font(DisenoBarra.mono(13)).foregroundStyle(DisenoBarra.texto).fixedSize()
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(nombre)
            .accessibilityValue(textoNivel)
            .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(TextosBrillo.t("brillo.seleccionar.ayuda"))
            .accessibilityAction(.default) { utilidad.seleccionar(objetivo) }
            DeslizadorBarra(titulo: TextosBrillo.t("brillo.nivel.pantalla", nombre), valor: recorrido, maximo: 1, valorTexto: textoNivel) {
                utilidad.seleccionar(objetivo)
                mover($0)
            }
            if sinGamma { TextoFalloBarra(texto: TextosBrillo.t("brillo.sin-gamma")) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        .overlay { if elegida, utilidad.objetivos.count > 1 {
            // Por dentro de la fila: pegado al borde del panel se confundía con él y tapaba las reglas.
            DisenoBarra.forma(.control).strokeBorder(DisenoBarra.acento, lineWidth: 2).padding(.horizontal, 8).padding(.vertical, 4).allowsHitTesting(false)
        } }
    }
}
