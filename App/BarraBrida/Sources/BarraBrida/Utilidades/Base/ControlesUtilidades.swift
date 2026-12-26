//
//  ControlesUtilidades.swift — los controles que comparten las utilidades
//
//  La misma gramática que la app (`DESIGN.md`): elegir es invertir, la casilla es de píxel y nada lleva el aspecto de macOS.
//

import GestorModelosCore
import SwiftUI

/// Opciones en una sola caja, con la elegida invertida.
struct SelectorBarra<Valor: Hashable>: View {
    let etiqueta: String
    let opciones: [(valor: Valor, titulo: String)]
    let elegido: Valor
    var mini = false
    let elegir: (Valor) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(opciones, id: \.valor) { opcion in
                Button { elegir(opcion.valor) } label: {
                    Text(opcion.titulo)
                        .font(DisenoBarra.lectura(mini ? 11 : 12))
                        .foregroundStyle(opcion.valor == elegido ? DisenoBarra.superficie : DisenoBarra.texto)
                        .fixedSize()
                        .padding(.horizontal, mini ? 8 : 10)
                        .frame(height: DisenoBarra.escalado(24))
                        .background(opcion.valor == elegido ? DisenoBarra.texto : .clear, in: DisenoBarra.forma(.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .aroFocoBarra()
                .accessibilityAddTraits(opcion.valor == elegido ? .isSelected : [])
            }
        }
        .background { DisenoBarra.forma(.control).strokeBorder(DisenoBarra.bordeControl, lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiqueta)
    }
}

struct CasillaBarra: View {
    let titulo: String
    let activa: Bool
    /// Sin él, el título solo lo oye VoiceOver: ya se lee al lado.
    var conTitulo = true
    let alternar: () -> Void
    @Environment(\.isEnabled) private var activo

    var body: some View {
        Button(action: alternar) {
            HStack(spacing: 8) {
                VistaIconoBarra(icono: activa ? .casillaMarcada : .casilla, lado: 18,
                                color: !activo ? DisenoBarra.lineaFuerte : activa ? DisenoBarra.acento : DisenoBarra.bordeControl)
                if conTitulo {
                    Text(titulo).font(DisenoBarra.lectura(12)).foregroundStyle(activo ? DisenoBarra.texto : DisenoBarra.textoSecundario).enteroBarra()
                }
            }
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .aroFocoBarra()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(titulo)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(TextosUtilidades.t(activa ? "utilidades.si" : "utilidades.no"))
        .accessibilityAction(.default, alternar)
    }
}

/// Un botón de solo icono, con su nombre para la ayuda y VoiceOver.
struct BotonIconoBarra: View {
    let icono: IconoBarra
    let titulo: String
    var lado: CGFloat = 14
    var color = DisenoBarra.texto
    let accion: () -> Void
    @Environment(\.isEnabled) private var activo
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            VistaIconoBarra(icono: icono, lado: lado, color: activo ? color : DisenoBarra.textoSecundario)
                .frame(width: 24, height: 24)
                .background(encima && activo ? DisenoBarra.rellenoHover : .clear, in: DisenoBarra.forma(.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .aroFocoBarra()
        .onHover { encima = $0 }
        .help(titulo)
        .accessibilityLabel(titulo)
    }
}

struct CampoBusquedaBarra: View {
    let indicacion: String
    @Binding var texto: String
    @FocusState.Binding var enfocado: Bool

    var body: some View {
        HStack(spacing: 8) {
            VistaIconoBarra(icono: .buscar, lado: 14, color: DisenoBarra.icono)
            TextField(text: $texto, prompt: Text(indicacion).foregroundStyle(DisenoBarra.textoSecundario)) { Text(indicacion) }
                .textFieldStyle(.plain)
                .font(DisenoBarra.lectura(13))
                .foregroundStyle(DisenoBarra.texto)
                .focused($enfocado)
            if !texto.isEmpty {
                BotonIconoBarra(icono: .cerrar, titulo: TextosUtilidades.t("utilidades.buscar.borrar"), lado: 11) { texto = "" }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: DisenoBarra.escalado(32))
        .overlay(DisenoBarra.forma(.control).strokeBorder(enfocado ? DisenoBarra.acento : DisenoBarra.bordeControl, lineWidth: enfocado ? 2 : 1))
    }
}

/// Lo que se está haciendo, mientras no hay nada que enseñar.
struct CargandoBarra: View {
    let texto: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        .accessibilityElement(children: .combine)
    }
}

/// Lo que conviene saber y no pide nada, junto y al final de la pantalla.
struct NotasBarra: View {
    let textos: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(textos, id: \.self) {
                Text($0).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

/// Un dato que cambia en una hora, de 0 a 1. Los huecos son ratos sin barra: no se dibujan como ceros.
struct LineaBarra: View {
    let valores: [Double?]
    var alto: CGFloat = 24

    var body: some View {
        GeometryReader { geometria in
            ForEach(Array(Self.tramos(valores, en: geometria.size).enumerated()), id: \.offset) { _, puntos in
                Path { trazo in
                    trazo.move(to: CGPoint(x: puntos[0].x, y: geometria.size.height))
                    puntos.forEach { trazo.addLine(to: $0) }
                    trazo.addLine(to: CGPoint(x: puntos[puntos.count - 1].x, y: geometria.size.height))
                }
                .fill(DisenoBarra.acento.opacity(0.16))
                Path { $0.addLines(puntos) }
                    .stroke(DisenoBarra.acento, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .frame(height: alto)
        .overlay(alignment: .bottom) { ReglaBarra() }
        .accessibilityHidden(true)
    }

    /// Los puntos seguidos. Uno suelto se ve como un trazo corto.
    nonisolated static func tramos(_ valores: [Double?], en tamano: CGSize) -> [[CGPoint]] {
        guard valores.count > 1 else { return [] }
        let paso = tamano.width / CGFloat(valores.count - 1)
        var tramos: [[CGPoint]] = []
        var seguido = false
        for (indice, valor) in valores.enumerated() {
            guard let valor else { seguido = false; continue }
            let punto = CGPoint(x: CGFloat(indice) * paso, y: tamano.height * (1 - min(1, max(0, valor))))
            if seguido { tramos[tramos.count - 1].append(punto) } else { tramos.append([punto]) }
            seguido = true
        }
        return tramos.map { $0.count > 1 ? $0 : [CGPoint(x: max(0, $0[0].x - 2), y: $0[0].y), CGPoint(x: min(tamano.width, $0[0].x + 2), y: $0[0].y)] }
    }
}

/// «Falta un permiso», con el botón que lleva a darlo.
struct AvisoPermisoBarra: View {
    let almacen: AlmacenUtilidades
    let permiso: PermisoUtilidad

    private var sinPedir: Bool { almacen.permisos.estado(permiso) == .sinPedir }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VistaIconoBarra(icono: .aviso, lado: 13, color: DisenoBarra.trabajando)
            Text(TextosUtilidades.t(sinPedir ? "utilidades.permiso.como.sin-pedir" : "utilidades.permiso.como.\(permiso.variante)"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(TextosUtilidades.t(sinPedir ? "utilidades.permiso.dar" : "utilidades.permiso.ajustes")) {
                almacen.resolver(permiso)
            }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DisenoBarra.tonoAviso)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

/// Pone, cambia y quita un atajo. Mientras se elige ocupa toda la fila.
struct BotonAtajoBarra: View {
    let almacen: AlmacenUtilidades
    let clave: ClaveAtajo
    /// En una lista de acciones basta la combinación: su nombre ya está al lado.
    var corto = false

    /// El que abre la utilidad lo dice: en su pantalla puede haber otro para lo que hace.
    private func titulo(_ atajo: AtajoGlobal?) -> String {
        let abre = clave.accion == nil
        guard let atajo else { return TextosUtilidades.t(abre ? "utilidades.atajo.abrir" : "utilidades.atajo.poner") }
        return corto ? atajo.texto : TextosUtilidades.t(abre ? "utilidades.atajo.se-abre" : "utilidades.atajo.es", atajo.texto)
    }

    var body: some View {
        if almacen.grabandoAtajo == clave {
            Text(TextosUtilidades.t("utilidades.atajo.pulsa"))
                .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.texto).enteroBarra()
            Spacer(minLength: 4)
            Button(TextosZona02e.t("barra.comun.cancelar")) { almacen.elegirAtajo(nil) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
        } else {
            let atajo = almacen.ajustes.atajo(clave)
            Button { almacen.elegirAtajo(clave) } label: {
                Text(titulo(atajo))
            }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .help(TextosUtilidades.t(clave.accion == nil ? "utilidades.atajo.ayuda" : "utilidades.atajo.cambiar"))
            if atajo != nil {
                BotonIconoBarra(icono: .cerrar, titulo: TextosUtilidades.t("utilidades.atajo.quitar"), lado: 11) { almacen.quitarAtajo(clave) }
            }
        }
    }
}

/// Un valor de 0 a `maximo` que se arrastra, se pulsa o se mueve con las flechas.
struct DeslizadorBarra: View {
    let titulo: String
    let valor: Float
    let maximo: Float
    /// Un punto de referencia, como el 100 % en un volumen que puede pasar de él.
    var marca: Float? = nil
    /// Lo que se oye del valor, si no es su porcentaje: por ejemplo, «Varias» cuando hay niveles distintos.
    var valorTexto: String? = nil
    let mover: (Float) -> Void
    @FocusState private var enfocado: Bool
    private static let tirador: CGFloat = 8

    private var paso: Float { maximo / 20 }

    var body: some View {
        GeometryReader { geometria in
            let recorrido = max(1, geometria.size.width - Self.tirador)
            let x = CGFloat(min(1, max(0, valor / maximo))) * recorrido
            ZStack(alignment: .leading) {
                DisenoBarra.forma(.medidor).fill(DisenoBarra.linea).frame(height: 5)
                DisenoBarra.forma(.medidor).fill(DisenoBarra.acento).frame(width: x + Self.tirador / 2, height: 5)
                if let marca {
                    Rectangle().fill(DisenoBarra.bordeControl).frame(width: 1, height: 11)
                        .offset(x: CGFloat(marca / maximo) * recorrido + Self.tirador / 2)
                }
                DisenoBarra.forma(.medidor).fill(DisenoBarra.texto).frame(width: Self.tirador, height: 16).offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { mover(Float((min(recorrido, max(0, $0.location.x - Self.tirador / 2))) / recorrido) * maximo) })
        }
        .frame(height: 24)
        .overlay { if enfocado { DisenoBarra.forma(.control).strokeBorder(DisenoBarra.acento, lineWidth: 2) } }
        .focusable()
        .focused($enfocado)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { mover(max(0, valor - paso)); return .handled }
        .onKeyPress(.rightArrow) { mover(min(maximo, valor + paso)); return .handled }
        .accessibilityElement()
        .accessibilityLabel(titulo)
        .accessibilityValue(valorTexto ?? FormatoNumeros.porcentaje(Double(valor), decimales: 0...0))
        .accessibilityAdjustableAction { sentido in
            switch sentido {
            case .increment: mover(min(maximo, valor + paso))
            case .decrement: mover(max(0, valor - paso))
            @unknown default: break
            }
        }
    }
}
