//
//  GestosTareas.swift — hacer lo que se ha pulsado, preguntando antes solo cuando se puede perder algo o conviene mirarlo
//

import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class GestosTareas {
    /// Lo que hay que confirmar antes de seguir.
    enum Pregunta: Equatable {
        case descartar(TareaBrida, pierde: [String])
        case llevar(TareaBrida, foto: String, motivos: [String])
        case volver(TareaBrida, GuardadoCopia)
        /// Quitarlas de la lista, con lo que alguna tiene sin llevar.
        case quitar([TareaBrida], pendientes: [HechoTarea.Pendiente])
    }

    let tareas: AlmacenTareas
    let ventana: VentanaTrabajar
    var pregunta: Pregunta?
    /// La que se ha abierto para contestarle: el teclado va a la respuesta.
    var porContestar: UUID?
    /// Se acaban de quitar de la lista desde aquí: se dice, con «Deshacer», hasta que la persona lo cierre.
    var avisarDeQuitadas = false
    /// Se está mirando si sus copias tienen algo sin llevar: con muchas, tarda.
    private(set) var quitando = false
    var falloAlQuitar: String?
    private let pila: PilaDeshacer

    init(tareas: AlmacenTareas, ventana: VentanaTrabajar, pila: PilaDeshacer = .compartida) {
        self.tareas = tareas
        self.ventana = ventana
        self.pila = pila
    }

    func hacer(_ gesto: GestoTarea, _ tarea: TareaBrida) {
        switch gesto {
        case .ver: ventana.mirar(tarea: tarea.id)
        case .revisar: ventana.mirar(tarea: tarea.id, cambios: true)
        case .contestar:
            porContestar = tarea.id
            ventana.mirar(tarea: tarea.id)
        case .irA(let otra): ventana.mirar(tarea: otra, cambios: true)
        case .seguir, .empezar: pedir(.gesto(.seguir, tarea.id), tarea)
        case .parar: pedir(.gesto(.parar, tarea.id), tarea)
        case .darPorBuena: pedir(.gesto(.confirmar, tarea.id), tarea)
        case .repasar: pedir(.gesto(.repasar, tarea.id), tarea)
        case .recuperar, .repetir: pedir(.gesto(.recuperar, tarea.id), tarea)
        case .resolver: pedir(.gesto(.resolver, tarea.id), tarea)
        case .empezarIgual: pedir(.tras(tarea.id, []), tarea)
        case .seguirSola: pedir(.tras(tarea.id, tarea.tras, sola: true), tarea)
        case .esperar: pedir(.tras(tarea.id, tarea.tras), tarea)
        case .subir: Task { await tareas.mover(tarea, -1, en: ventana.conjunto.carpeta) }
        case .bajar: Task { await tareas.mover(tarea, 1, en: ventana.conjunto.carpeta) }
        case .deshacer: Task { await tareas.deshacer(tarea) }
        case .descartar: pregunta = .descartar(tarea, pierde: [])
        case .quitar: quitar([tarea])
        case .llevar: Task { await mirarYLlevar(tarea) }
        }
    }

    /// Lo que se leyó antes puede ser viejo o de solo una parte: se mira todo lo que va a salir de la copia. Si no es lo que la persona
    /// ha visto, se le enseña y no se lleva nada hasta que lo vuelva a pedir.
    func mirarYLlevar(_ tarea: TareaBrida) async {
        let fichas = tareas.fichas
        var mirada: FichasTareas.Mirada?
        await fichas.haciendo(tarea.id) { mirada = await fichas.mirar(tarea) }
        guard let mirada else { return }
        guard mirada.vista == true else {
            fichas.remates[tarea.id] = mirada.vista == nil ? .sinVer : .cambiada
            if ventana.tarea == tarea.id { ventana.enCambios = true }
            return await fichas.ensenarTodo(de: tarea, en: ventana.id)
        }
        let motivos = Self.motivosParaMirar(tareas.tarea(tarea.id) ?? tarea, entre: tareas.tareas, avisos: mirada.avisos)
        if motivos.isEmpty { await tareas.llevar(tarea, foto: mirada.foto) } else { pregunta = .llevar(tarea, foto: mirada.foto, motivos: motivos) }
    }

    private func pedir(_ orden: OrdenTareas, _ tarea: TareaBrida) { Task { await tareas.hacer(orden, con: tarea) } }

    // MARK: Quitar de la lista

    /// Quita de la lista las acabadas que se le digan. Si alguna tiene algo sin llevar, pregunta antes por todas.
    func quitar(_ lista: [TareaBrida], confirmado: Bool = false) {
        guard !lista.isEmpty, !quitando else { return }
        (quitando, falloAlQuitar) = (true, nil)
        Task {
            defer { quitando = false }
            do {
                let pendientes = try await tareas.quitar(lista.map(\.id), confirmado: confirmado)
                guard pendientes.isEmpty else { return pregunta = .quitar(lista, pendientes: pendientes) }
                haQuitado(lista)
            } catch {
                falloAlQuitar = ErrorLegible.causa(error)
            }
        }
    }

    private func haQuitado(_ lista: [TareaBrida]) {
        let ids = lista.map(\.id)
        for id in ids { ventana.dejar(tarea: id) }
        avisarDeQuitadas = true
        AccessibilityNotification.Announcement(Self.dicho(lista.map(\.titulo))).post()
        pila.registrarAccion(titulo: TextosTareas.t("quitar.accion", FormatoNumeros.entero(ids.count)), tipo: .tareas,
                             deshacer: { [weak self] in await self?.devolver(ids) ?? false },
                             rehacer: { [weak self] in
                                 guard let self else { return false }
                                 do { return try await tareas.quitar(ids, confirmado: true).isEmpty } catch { return false }
                             })
    }

    /// Devuelve a la lista lo último que se quitó. Vale también después de cerrar y abrir Brida.
    func devolver() {
        let ids = tareas.quitadas.map(\.id)
        Task { await devolver(ids) }
    }

    @discardableResult
    private func devolver(_ ids: [UUID]) async -> Bool {
        guard !ids.isEmpty, ids.allSatisfy({ tareas.tarea($0) == nil }) else { return false }
        do {
            try await tareas.devolver(ids)
        } catch {
            falloAlQuitar = ErrorLegible.causa(error)
            return false
        }
        (avisarDeQuitadas, falloAlQuitar) = (false, nil)
        AccessibilityNotification.Announcement(TextosTareas.t("quitar.devueltas", FormatoNumeros.entero(ids.count))).post()
        return true
    }

    /// «Has quitado «Pie nuevo» de la lista.»
    static func dicho(_ titulos: [String]) -> String {
        titulos.count == 1 ? TextosTareas.t("quitar.hecho.una", NombreCorto.de(titulos[0], letras: 48))
            : TextosTareas.t("quitar.hecho.varias", FormatoNumeros.entero(titulos.count))
    }

    /// Lo que conviene saber antes de que sus cambios salgan de la copia. Vacío: se lleva sin preguntar, y se puede deshacer.
    /// `avisos`: los archivos que conviene mirar. Nil si no se ha podido saber, que también es un motivo.
    static func motivosParaMirar(_ tarea: TareaBrida, entre todas: [TareaBrida], avisos: Int?) -> [String] {
        var motivos: [String] = []
        let incluidas = GruposTareas.incluidas(en: tarea, entre: todas).map { TextosTareas.entreComillas($0.titulo) }
        if !incluidas.isEmpty { motivos.append(TextosTareas.t("llevar.incluye", incluidas.joined(separator: ", "))) }
        if let pruebas = tarea.repaso?.pruebas {
            if pruebas.estado == .fallan { motivos.append(TextosTareas.t("llevar.pruebas-fallan")) }
            if pruebas.estado == .pasanCambiadas { motivos.append(TextosTareas.t("llevar.pruebas-cambiadas")) }
        }
        let graves = tarea.repaso?.lectura?.pegas.count { $0.grave } ?? 0
        if graves > 0 { motivos.append(TextosTareas.t("llevar.graves", FormatoNumeros.entero(graves))) }
        guard let avisos else { return motivos + [TextosTareas.t("llevar.sin-saber")] }
        if avisos > 0 { motivos.append(TextosTareas.t("llevar.avisos", FormatoNumeros.entero(avisos))) }
        return motivos
    }

    func confirmada(_ pregunta: Pregunta) {
        let fichas = tareas.fichas
        switch pregunta {
        case .descartar(let tarea, let pierde):
            Task {
                await fichas.esperarTurno(tarea.id)
                // Lo que no está guardado en ningún sitio se nombra antes de borrarlo, tenga o no su programa abierto. Con él abierto puede
                // haber aparecido algo más mientras se leía.
                guard let falta = await tareas.descartar(tarea, confirmado: false) else { return }
                if Set(falta).isSubset(of: pierde) { _ = await tareas.descartar(tarea, confirmado: true) } else { self.pregunta = .descartar(tarea, pierde: falta) }
            }
        case .llevar(let tarea, let foto, _):
            Task {
                await fichas.esperarTurno(tarea.id)
                await tareas.llevar(tarea, foto: foto)
            }
        case .volver(let tarea, let guardado):
            Task {
                await fichas.esperarTurno(tarea.id)
                await tareas.hacer(.volver(tarea.id, guardado: guardado.n), con: tarea)
            }
        case .quitar(let lista, _): quitar(lista, confirmado: true)
        }
    }
}

extension GestosTareas.Pregunta {
    var titulo: String {
        switch self {
        case .descartar(let tarea, _): TextosTareas.t("descartar.titulo", NombreCorto.de(tarea.titulo, letras: 48))
        case .llevar(let tarea, _, _): TextosTareas.t("llevar.titulo", NombreCorto.de(tarea.titulo, letras: 48))
        case .volver: TextosTareas.t("volver.titulo")
        case .quitar(let lista, _):
            lista.count == 1 ? TextosTareas.t("quitar.titulo.una", NombreCorto.de(lista[0].titulo, letras: 48))
                : TextosTareas.t("quitar.titulo.varias", FormatoNumeros.entero(lista.count))
        }
    }

    var mensaje: String {
        switch self {
        case .descartar(let tarea, let pierde):
            if !pierde.isEmpty {
                let nombres = pierde.prefix(6).joined(separator: "\n"), resto = pierde.count - 6
                return TextosTareas.t("descartar.pierde") + "\n" + nombres + (resto > 0 ? "\n" + TextosTareas.t("y-mas", FormatoNumeros.entero(resto)) : "")
            }
            return switch tarea.fase {
            case .preparando, .trabajando, .teEspera, .repasando: TextosTareas.t("descartar.abierta")
            default: TextosTareas.t("descartar.mensaje")
            }
        case .llevar(_, _, let motivos): return motivos.joined(separator: "\n")
        case .volver(_, let guardado): return TextosTareas.t("volver.mensaje", PresentacionTareas.guardado(guardado), PresentacionTareas.cuando(guardado.cuando))
        case .quitar(let lista, let pendientes):
            let tope = 5
            var lineas = pendientes.prefix(tope).map { pendiente in
                let suya = lista.first { $0.id == pendiente.tarea }.map { NombreCorto.de($0.titulo, letras: 48) } ?? ""
                guard let archivos = pendiente.archivos else { return TextosTareas.t("quitar.pendiente.sin-saber", suya) }
                let resto = archivos.count - 3, nombres = archivos.prefix(3).map(PresentacionComentario.nombreVisible).joined(separator: ", ")
                return TextosTareas.t("quitar.pendiente", suya, resto > 0 ? nombres + " " + TextosTareas.t("y-mas", FormatoNumeros.entero(resto)) : nombres)
            }
            if pendientes.count > tope { lineas.append(TextosTareas.t("y-mas", FormatoNumeros.entero(pendientes.count - tope))) }
            return ([TextosTareas.t("quitar.mensaje")] + lineas).joined(separator: "\n")
        }
    }

    var boton: String {
        switch self {
        case .descartar: TextosTareas.t("gesto.descartar")
        case .llevar: TextosTareas.t("llevar.confirmar")
        case .volver: TextosTareas.t("ficha.volver-aqui")
        case .quitar: TextosTareas.t("gesto.quitar")
        }
    }

    /// Una tarea se recupera y un guardado también: solo corta de verdad lo que no está guardado en ningún sitio.
    var destructiva: Bool { if case .descartar = self { true } else { false } }
}

extension View {
    /// Las preguntas de las tareas, en un solo sitio para todas sus pantallas.
    func preguntasDeTareas(_ gestos: GestosTareas) -> some View {
        dialogoBrida(gestos.pregunta?.titulo ?? "", isPresented: Binding(get: { gestos.pregunta != nil }, set: { if !$0 { gestos.pregunta = nil } }),
                     mensaje: gestos.pregunta?.mensaje ?? "",
                     confirmar: AccionDialogoBrida(titulo: gestos.pregunta?.boton ?? "", destructiva: gestos.pregunta?.destructiva ?? false) {
                         if let pregunta = gestos.pregunta { gestos.confirmada(pregunta) }
                     })
    }
}
