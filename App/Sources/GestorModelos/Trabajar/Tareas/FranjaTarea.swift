//
//  FranjaTarea.swift — al pie de una tarea: cómo va y lo que toca hacer
//
//  Mide siempre lo mismo que la de una sesión: si creciera, el terminal cambiaría de tamaño y se dibujaría entero otra vez.
//

import GestorModelosCore
import SwiftUI

/// Lo que dice la franja y sus botones. El último es el principal.
struct AvisoTarea: Equatable {
    enum Boton: Hashable {
        case gesto(GestoTarea)
        case internet(String, permitir: Bool, todoElProyecto: Bool)
        case verCambios, interrumpir, alTerminal
        /// De la conversación a lo que hay que leer.
        case salirDeLaConversacion(contestar: Bool)
        /// Cuántos comentarios hay por mandar. Con ninguno, se escribe lo que se quiere.
        case pedirArreglos(Int)

        var titulo: String {
            switch self {
            case .gesto(let gesto): gesto.titulo
            case .internet(_, false, _): TextosTareas.t("internet.no")
            case .internet(_, true, false): TextosTareas.t("internet.en-esta")
            case .internet(_, true, true): TextosTareas.t("internet.en-el-proyecto")
            case .verCambios: TextosTareas.t("tarea.ver-cambios")
            case .interrumpir: TextosZona02c.t("trabajar.accion.interrumpir")
            case .salirDeLaConversacion(let contestar): TextosTareas.t(contestar ? "gesto.contestar" : "tarea.ver-resumen")
            case .alTerminal: TextosTareas.t("gesto.contestar")
            case .pedirArreglos(0): TextosTareas.t("arreglos.pedir")
            case .pedirArreglos(let cuantos): TextosTareas.t("arreglos.pedir-n", FormatoNumeros.entero(cuantos))
            }
        }
    }

    var titulo: String
    var detalle: String
    var tono: EstadoTarea.Tono
    var icono: IconoBrida
    var botones: [Boton] = []
    /// El último botón es lo que hace falta para seguir.
    var destacado = false

    init(_ tarea: TareaBrida, estado: EstadoTarea, entre todas: [TareaBrida], remate: FichasTareas.Remate?, encaja: PruebaLlevar?,
         internet: InternetTarea?, ahora: Date = .now, enCambios: Bool, vista: Bool, porPedir: Int) {
        (titulo, detalle, tono, icono) = (estado.titulo, estado.detalle ?? "", estado.tono, estado.icono)
        switch tarea.fase {
        case .teEspera("internet"):
            let preguntas = internet?.preguntas.filter(\.espera) ?? []
            if let primera = preguntas.first {
                botones = [.internet(primera.destino, permitir: false, todoElProyecto: false), .internet(primera.destino, permitir: true, todoElProyecto: true),
                           .internet(primera.destino, permitir: true, todoElProyecto: false)]
                // Son segundos: una hora con minutos no diría si aún hay tiempo.
                detalle += " " + TextosTareas.t("internet.plazo", FormatoNumeros.entero(max(0, Int(primera.vence.timeIntervalSince(ahora).rounded(.up)))))
                if preguntas.count > 1 { detalle += " " + TextosTareas.t("internet.mas", FormatoNumeros.entero(preguntas.count - 1)) }
                destacado = true
            }
        case .teEspera("descartada"): (botones, destacado) = ([.gesto(.descartar), .gesto(.empezarIgual)], true)
        // Lo que pregunta por Brida se contesta donde se lee.
        case .teEspera("pregunta") where !tarea.preguntas.isEmpty && !enCambios: break
        case .teEspera("empezar"): (botones, destacado) = ([.gesto(.empezar)], true)
        case .teEspera("cupo"): (botones, destacado) = ((enCambios ? [] : [.alTerminal]) + [.gesto(.seguir)], true)
        case .teEspera: (botones, destacado) = ([enCambios ? .gesto(.contestar) : .alTerminal], true)
        case .trabajando: botones = enCambios ? [] : [.gesto(.parar), .interrumpir]
        case .lista: lista(tarea, entre: todas, encaja: encaja, enCambios: enCambios, vista: vista, porPedir: porPedir)
        case .parada:
            botones = (enCambios ? [.pedirArreglos(porPedir)] : tarea.copia == nil ? [] : [.verCambios]) + [.gesto(.seguir)]
            destacado = true
        case .enCarpeta: botones = tarea.llevadaCon.map { [.gesto(.irA($0))] } ?? (tarea.copia == nil ? [] : [.gesto(.deshacer)])
        case .descartada: botones = [.gesto(tarea.copia == nil ? .repetir : .recuperar)]
        case .enEspera(motivo: "tras"):
            if !tarea.sigueSola, OpcionesTarea.porQueNoSola(tras: tarea.tras, carpeta: tarea.carpeta, entre: todas) == nil { botones = [.gesto(.seguirSola)] }
            if case .irA(let otra) = PresentacionTareas.gesto(tarea, entre: todas) {
                botones.append(.gesto(.irA(otra)))
                destacado = true
            }
        case .enEspera, .preparando, .repasando, .otra: break
        }
        if let remate { contar(remate, tarea, enCambios: enCambios) }
    }

    private mutating func lista(_ tarea: TareaBrida, entre todas: [TareaBrida], encaja: PruebaLlevar?, enCambios: Bool, vista: Bool, porPedir: Int) {
        guard GruposTareas.siguiente(a: tarea, entre: todas) == nil else { return }
        if encaja?.resultado == .choca {
            (botones, destacado) = ([.gesto(.descartar), .gesto(.resolver)], true)
            return
        }
        if let encaja { detalle = [enCambios ? nil : estadoCorto(tarea), PresentacionLlevar.frase(encaja)].compactMap(\.self).joined(separator: " ") }
        if porPedir > 0 {
            botones = [.gesto(.descartar), .gesto(.llevar), .pedirArreglos(porPedir)]
        } else {
            // Se lleva lo que se ha visto: antes de mirarlo, lo que toca es mirarlo.
            botones = enCambios ? [.gesto(.descartar), .pedirArreglos(0), .gesto(.llevar)] : vista ? [.verCambios, .gesto(.llevar)] : [.verCambios]
        }
        destacado = true
    }

    /// A quién hace esperar: es lo que no se ve en otro sitio de esta pantalla.
    private func estadoCorto(_ tarea: TareaBrida) -> String? { tarea.laEsperan.isEmpty ? nil : detalle }

    private mutating func contar(_ remate: FichasTareas.Remate, _ tarea: TareaBrida, enCambios: Bool) {
        guard let dicho = PresentacionTareas.remate(remate, de: tarea, enCambios: enCambios) else { return }
        (titulo, detalle, tono, icono) = (dicho.titulo, dicho.detalle ?? "", dicho.tono, dicho.icono)
        switch remate {
        case .choca: (botones, destacado) = ([.gesto(.descartar), .gesto(.resolver)], true)
        // No se llevó nada: no hay qué deshacer.
        case .nada: botones = []
        default: break
        }
    }
}

struct FranjaTarea: View {
    let aviso: AvisoTarea
    let ocupada: Bool
    let hacer: (AvisoTarea.Boton) -> Void

    private var color: Color { aviso.tono == .neutro ? Estilo.texto : EstadoTarea(titulo: "", tono: aviso.tono, icono: aviso.icono).color }

    var body: some View {
        // Donde los botones no dejan sitio para leer, van debajo: lo que se corta es siempre el final, que es el plazo.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
                texto(lineas: 3).frame(minWidth: Estilo.escalado(300), idealWidth: Estilo.escalado(300), maxWidth: .infinity, alignment: .leading)
                botones
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                texto(lineas: 2)
                HStack(spacing: Estilo.espacioTarjeta) { botones }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .frame(maxWidth: .infinity, minHeight: FranjaSesion.alto, maxHeight: FranjaSesion.alto)
        .background(aviso.tono == .espera ? Estilo.rellenoHover : Estilo.superficie)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tarea.franja")
    }

    private func texto(lineas: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(aviso.icono).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(aviso.titulo).font(Estilo.mono(13)).foregroundStyle(color).lineLimit(lineas - 1)
                if !aviso.detalle.isEmpty {
                    Text(aviso.detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(lineas).truncationMode(.tail)
                        .tooltipBrida(aviso.detalle)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var botones: some View {
        ForEach(aviso.botones, id: \.self) { boton in
            let ultimo = boton == aviso.botones.last
            Button(boton.titulo) { hacer(boton) }
                .buttonStyle(ultimo && aviso.destacado ? .bridaPrimario : .bridaSecundario)
                .fixedSize()
                .disabled(ocupada)
                .modifier(AtajoPedir(activo: { if case .pedirArreglos = boton { true } else { false } }()))
        }
    }
}

/// ⌘Retorno manda lo comentado.
private struct AtajoPedir: ViewModifier {
    let activo: Bool

    func body(content: Content) -> some View {
        if activo { content.keyboardShortcut(.return, modifiers: .command) } else { content }
    }
}
