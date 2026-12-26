//
//  VistaConjunto.swift — todas las tareas, repartidas por lo que toca hacer con ellas
//
//  Primero las que esperan a la persona. Cada una dice en una frase qué pasa y lleva un solo botón, el que toca.
//

import GestorModelosCore
import SwiftUI

/// Lo que ocupan ahora los modelos y lo que caben entre todos, en GiB.
struct MemoriaDeModelos: Equatable {
    let usada: Double
    let caben: Double
}

struct VistaConjunto: View {
    let trabajar: AlmacenTrabajar
    let tareas: AlmacenTareas
    let ventana: VentanaTrabajar
    let gestos: GestosTareas
    let modelos: ModelosTrabajar
    let memoria: MemoriaDeModelos?

    @State private var ancho: CGFloat = 1_000
    @State private var ahora = Date.now
    @FocusState private var foco: String?

    /// Con menos sitio, el modelo pasa debajo del título.
    private var compacta: Bool { ancho < Estilo.escalado(860) }
    private var carpeta: String? { ventana.conjunto.carpeta }
    private var acabadasAbiertas: Bool { ventana.conjunto.acabadasAbiertas }
    private var carpetas: [String] { tareas.tareas.reduce(into: []) { if !$0.contains($1.carpeta) { $0.append($1.carpeta) } } }
    private var visibles: [TareaBrida] { carpeta.map { una in tareas.tareas.filter { $0.carpeta == una } } ?? tareas.tareas }

    var body: some View {
        let grupos = GruposTareas(visibles)
        VStack(alignment: .leading, spacing: 0) {
            if visibles.isEmpty {
                // La última se puede haber quitado de la lista ahora mismo.
                loQuitado.padding([.horizontal, .top], Estilo.espacioMargen)
                vacio
            } else {
                ScrollViewReader { lector in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                            resumen(grupos)
                            avisos
                            grupo(.esperan, grupos)
                            grupo(.marcha, grupos)
                            grupo(.despues, grupos)
                            acabadas(grupos)
                        }
                        .padding(.horizontal, Estilo.espacioMargen)
                        .padding(.vertical, Estilo.espacioSeccion)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .barrasBrida()
                    .task {
                        // La pantalla de la que se viene suelta el teclado después de aparecer esta: si se coge antes, se pierde.
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        // Al entrar se ve desde arriba. Al volver de una se va hasta ella: fuera de la vista no coge las teclas.
                        if let elegida = ventana.conjunto.elegida {
                            lector.scrollTo(elegida)
                            do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        }
                        if let id = primera(GruposTareas(visibles)) { enfocar(id) }
                    }
                }
            }
            ReglaBrida()
            PieDeTeclas(teclas: [(TextosTareas.t("teclas.flechas"), "teclas.elegir"), ("⏎", "teclas.abrir"), ("⌥↑ ⌥↓", "teclas.mover"), ("⌫", "teclas.descartar"),
                                 ("⇧⌘U", "teclas.espera"), ("⌘T", "teclas.nueva")])
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { ancho = $0 }
        .task(id: porComprobar) { await tareas.fichas.comprobar(Set(porComprobar.map(\.carpeta))) }
        .task(id: grupos.marcha.map(\.id)) { await tareas.fichas.leerCabida() }
        // Se vuelve de otro programa: la carpeta ha podido cambiar.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await tareas.fichas.comprobar(Set(porComprobar.map(\.carpeta))) }
        }
        .alMinuto($ahora)
        // La que tenía el teclado ya no está en su sitio: sigue la de al lado.
        .onChange(of: orden(grupos).map(\.id)) { antes, despues in seguir(antes, despues) }
        // Al cerrarse un diálogo, las teclas vuelven a la fila de la que salió.
        .onChange(of: gestos.pregunta == nil) { _, cerrado in if cerrado, let id = primera(grupos) { enfocar(id) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosTareas.t("conjunto"))
    }

    private struct Lista: Hashable {
        let id: UUID
        let carpeta: String
    }

    /// Las que están listas: si cambian, se vuelve a mirar si encajan.
    private var porComprobar: [Lista] {
        visibles.compactMap { if case .lista = $0.fase { Lista(id: $0.id, carpeta: $0.carpeta) } else { nil } }
    }

    /// Las que se ven, de arriba abajo.
    private func orden(_ grupos: GruposTareas) -> [TareaBrida] { grupos.esperan + grupos.marcha + grupos.despues + (acabadasAbiertas ? acabadasALaVista(grupos) : []) }

    /// De hace meses puede haber cientos.
    private func acabadasALaVista(_ grupos: GruposTareas) -> [TareaBrida] { ventana.conjunto.todasLasAcabadas ? grupos.acabadas : Array(grupos.acabadas.prefix(50)) }

    private func primera(_ grupos: GruposTareas) -> UUID? {
        let ids = orden(grupos).map(\.id)
        return ventana.conjunto.elegida.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
    }

    private func seguir(_ antes: [UUID], _ despues: [UUID]) {
        guard let elegida = foco.flatMap(UUID.init) ?? ventana.conjunto.elegida, !despues.contains(elegida), let sitio = antes.firstIndex(of: elegida),
              !despues.isEmpty else { return }
        enfocar(despues[min(sitio, despues.count - 1)])
    }

    /// Insiste hasta que la fila esté: al aparecer la lista todavía no coge el teclado.
    private func enfocar(_ id: UUID) {
        var activa: String?
        NavegacionFilasBrida.enfocar(id.uuidString, foco: $foco, activa: &activa, desplazador: nil)
        ventana.conjunto.elegida = id
    }

    // MARK: Arriba

    /// Con una sola carpeta no hay nada que elegir.
    @ViewBuilder private var menuCarpeta: some View {
        if carpetas.count > 1 || carpeta != nil {
            MenuAccionesBrida(TextosTareas.t("conjunto.carpeta", carpeta.map(nombreCarpeta) ?? TextosTareas.t("conjunto.carpeta.todas")), acciones:
                [AccionMenuBrida(titulo: TextosTareas.t("conjunto.carpeta.todas"), marcada: carpeta == nil) { ventana.conjunto.carpeta = nil }]
                + carpetas.map { una in AccionMenuBrida(titulo: trabajar.carpetas.visible(una), marcada: una == carpeta) { ventana.conjunto.carpeta = una } })
        }
    }

    private func nombreCarpeta(_ ruta: String) -> String { NombreCorto.de(URL(filePath: ruta).lastPathComponent) }

    private func resumen(_ grupos: GruposTareas) -> some View {
        let hoy = PresentacionTareas.gastoDeHoy(tareas.tareas)
        return HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(PresentacionTareas.resumen(grupos)).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                // Quien acaba de empezar no tiene gasto que ver, y sí algo que saber.
                Text(hoy ?? TextosTareas.t("conjunto.explicacion")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
                menuCarpeta.padding(.top, Estilo.espacioMicro)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let memoria, !compacta { memoriaVista(memoria).frame(width: Estilo.escalado(300), alignment: .leading) }
        }
    }

    private func memoriaVista(_ memoria: MemoriaDeModelos) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosTareas.t("conjunto.memoria", FormatoNumeros.bytes(gib: memoria.usada), FormatoNumeros.bytes(gib: memoria.caben)))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
            BarraCapacidad(fraccion: memoria.usada / max(memoria.caben, 1), tinte: Estilo.acento)
            ForEach(tareas.fichas.cabida?.modelos.prefix(2).map(\.self) ?? []) { modelo in
                Text(CabidaTareasVista.frase(modelo, nombre: NombreCorto.de(modelos.nombre(modelo.modelo))))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Lo que conviene saber ya

    @ViewBuilder private var avisos: some View {
        let paradas = CadenaParada.buscar(en: visibles).filter { !$0.ya }
        if !paradas.isEmpty { AvisoCadenas(cadenas: paradas) { Task { await tareas.seguirSolas(paradas) } } }
        if let id = tareas.gastaMas, let tarea = tareas.tarea(id) {
            FranjaAviso(texto: TextosTareas.t("conjunto.memoria-justa", tarea.titulo, FormatoNumeros.bytes(gib: tarea.gasto?.memoriaGib ?? 0)),
                        accion: TextosTareas.t("conjunto.memoria-justa.parar")) { gestos.hacer(.parar, tarea) }
        }
        if let fallo = tareas.fallo {
            FranjaAviso(texto: TextosTareas.t("conjunto.sin-poner-al-dia", fallo), accion: TextosTareas.t("reintentar")) { Task { await tareas.conciliar() } }
        }
        loQuitado
    }

    @ViewBuilder private var loQuitado: some View {
        if let fallo = gestos.falloAlQuitar {
            FranjaAviso(texto: TextosTareas.t("quitar.fallo"), detalle: fallo, cerrar: { gestos.falloAlQuitar = nil })
        }
        if !tareas.quitadas.isEmpty, gestos.avisarDeQuitadas || visibles.isEmpty {
            FranjaAviso(texto: GestosTareas.dicho(tareas.quitadas.map(\.titulo)), detalle: TextosTareas.t("quitar.hecho.detalle"), accion: TextosTareas.t("gesto.deshacer"),
                        hacer: gestos.devolver, cerrar: visibles.isEmpty ? nil : { gestos.avisarDeQuitadas = false })
        }
    }

    // MARK: Los grupos

    @ViewBuilder private func grupo(_ cual: GruposTareas.Grupo, _ grupos: GruposTareas) -> some View {
        let suyas = grupos[cual]
        if !suyas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(TextosTareas.t("grupo.\(cual.rawValue)")).font(Estilo.tituloPanel).foregroundStyle(Estilo.textoEnfasis)
                    Text(FormatoNumeros.entero(suyas.count)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                // Quien deja la cola puesta y cierra Brida tiene que saber que no avanzará.
                if cual == .despues, !grupos.enCola.isEmpty {
                    Text(TextosTareas.t("grupo.despues.pista")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
                }
                filas(suyas, todas: orden(grupos))
            }
        }
    }

    @ViewBuilder private func acabadas(_ grupos: GruposTareas) -> some View {
        if !grupos.acabadas.isEmpty {
            DesplegableBrida(TextosTareas.t("grupo.acabadas", FormatoNumeros.entero(grupos.acabadas.count)), recordado: Binding { acabadasAbiertas } set: { ventana.conjunto.acabadasAbiertas = $0 }) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    filas(acabadasALaVista(grupos), todas: orden(grupos))
                    if acabadasALaVista(grupos).count < grupos.acabadas.count {
                        Button(TextosTareas.t("ficha.guardados.todos", FormatoNumeros.entero(grupos.acabadas.count))) { ventana.conjunto.todasLasAcabadas = true }
                            .buttonStyle(EnlaceRevision())
                    }
                    FlujoBrida(espacio: Estilo.espacioTarjeta) {
                        Button(TextosTareas.t(gestos.quitando ? "quitar.mirando" : "quitar.todas")) { gestos.quitar(grupos.acabadas) }
                            .buttonStyle(EnlaceRevision()).disabled(gestos.quitando)
                        botonDevolver
                    }
                }
            }
        } else if !visibles.isEmpty {
            botonDevolver
        }
    }

    /// Cerrar el aviso, o Brida, no quita la vuelta atrás.
    @ViewBuilder private var botonDevolver: some View {
        if !tareas.quitadas.isEmpty, !gestos.avisarDeQuitadas {
            Button(tareas.quitadas.count == 1 ? TextosTareas.t("quitar.devolver.una", NombreCorto.de(tareas.quitadas[0].titulo, letras: 48))
                : TextosTareas.t("quitar.devolver.varias", FormatoNumeros.entero(tareas.quitadas.count)), action: gestos.devolver)
                .buttonStyle(EnlaceRevision())
        }
    }

    private func filas(_ suyas: [TareaBrida], todas orden: [TareaBrida]) -> some View {
        // No es perezosa: con el teclado se tiene que poder llegar a la última, y una fila sin dibujar no coge el foco.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suyas) { tarea in
                if tarea.id != suyas.first?.id { ReglaBrida() }
                FilaTarea(tarea: tarea, estado: estado(tarea), modelo: tarea.quien(modelos), carpeta: carpeta == nil && carpetas.count > 1 ? nombreCarpeta(tarea.carpeta) : nil,
                          gesto: PresentacionTareas.gesto(tarea, entre: tareas.tareas), menu: PresentacionTareas.menu(tarea, entre: tareas.tareas),
                          ocupada: tareas.fichas.ocupadas.contains(tarea.id), ahora: ahora, compacta: compacta) { gestos.hacer($0, tarea) }
                    .id(tarea.id)
                    .filaNavegableBrida(foco: $foco, id: tarea.id.uuidString, abrir: { gestos.hacer(.ver, tarea) }, volver: {},
                                        mover: { mover($0, desde: tarea, en: orden) })
                    .anilloFocoFilaBrida(id: tarea.id.uuidString, foco: $foco)
                    // La tecla ⌫ llega como U+007F, que no es `.delete`.
                    .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7F}")]) { _ in
                        gestos.hacer(tarea.fase.acabada ? .quitar : .descartar, tarea)
                        return .handled
                    }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { tecla in
                        let sube = tecla.key == .upArrow
                        guard tecla.modifiers.contains(.option) else {
                            _ = mover(sube ? .arriba : .abajo, desde: tarea, en: orden)
                            return .handled
                        }
                        guard case .enEspera = tarea.fase else { return .ignored }
                        gestos.hacer(sube ? .subir : .bajar, tarea)
                        return .handled
                    }
            }
        }
        .planoDeLectura()
    }

    /// Lo que ha pasado con lo último que se pidió va delante de cómo está.
    private func estado(_ tarea: TareaBrida) -> EstadoTarea {
        if let remate = tareas.fichas.remates[tarea.id].flatMap({ PresentacionTareas.remate($0, de: tarea) }) { return remate }
        return PresentacionTareas.estado(tarea, entre: tareas.tareas, frase: trabajar.frase(deTarea: tarea.id), noAbre: trabajar.porQueNoAbre(tarea: tarea.id), internet: tareas.fichas.internet[tarea.id],
                                  encaja: tarea.copia.flatMap { tareas.fichas.encajan[$0] }, ahora: ahora, nombre: modelos.nombre)
    }

    private func mover(_ direccion: DireccionNavegacionFilas, desde tarea: TareaBrida, en orden: [TareaBrida]) -> Bool {
        guard let posicion = orden.firstIndex(where: { $0.id == tarea.id }) else { return false }
        let otra = switch direccion {
        case .arriba: posicion - 1
        case .abajo: posicion + 1
        case .izquierda, .derecha: -1
        }
        guard orden.indices.contains(otra) else { return false }
        foco = orden[otra].id.uuidString
        ventana.conjunto.elegida = orden[otra].id
        return true
    }

    private var vacio: some View {
        EstadoSinDatos(titulo: TextosTareas.t("conjunto.vacio"), causa: TextosTareas.t("conjunto.vacio.detalle"), esError: false,
                       accion: TextosTareas.t("conjunto.vacio.accion"), refrescar: { ventana.nueva() }, icono: .trabajar)
            .centrado()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Pone `ahora` al día cada minuto mientras se ve: lo que dice cuánto lleva algo no se queda parado.
    func alMinuto(_ ahora: Binding<Date>) -> some View {
        background {
            TimelineView(.everyMinute) { instante in
                Color.clear.onChange(of: instante.date) { ahora.wrappedValue = .now }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Una tarea en la lista. Todas las de un grupo miden lo mismo, así que nada se mueve cuando llegan datos.
struct FilaTarea: View {
    let tarea: TareaBrida
    let estado: EstadoTarea
    let modelo: String
    /// Su nombre, si se ven las de varias.
    let carpeta: String?
    let gesto: GestoTarea
    let menu: [GestoTarea]
    let ocupada: Bool
    let ahora: Date
    let compacta: Bool
    let hacer: (GestoTarea) -> Void
    @State private var encima = false

    private var donde: String { [NombreCorto.de(modelo), carpeta, hace].compactMap(\.self).joined(separator: " · ") }

    /// Cuánto lleva así. De una acabada ya se dice cuándo fue.
    private var hace: String? { tarea.fase.acabada ? nil : MarcaFrescura.antiguedad(tarea.desde, ahora: ahora) }

    /// Lo último que cuenta su programa. De una acabada ya no hace falta, y la que no ha empezado no tiene.
    private var paso: String? { tarea.fase.acabada ? nil : tarea.pasos.map(PresentacionPasos.ultimo) }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            IconoPixel(estado.icono).foregroundStyle(estado.color).accessibilityHidden(true).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(tarea.titulo).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(tarea.titulo)
                frase.font(Estilo.descripcion).lineLimit(2, reservesSpace: false).truncationMode(.tail)
                    .tooltipBrida(estado.hablado)
                if let paso {
                    Text(paso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1).truncationMode(.middle).tooltipBrida(paso)
                }
                if compacta { Text(donde).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            if !compacta {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NombreCorto.de(modelo)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).lineLimit(1).truncationMode(.middle).tooltipBrida(modelo)
                    Text(carpeta ?? TextosTareas.t(tarea.programa.esDeCuenta ? "con-tu-cuenta" : "en-este-mac")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1).truncationMode(.middle)
                }
                .frame(width: Estilo.escalado(170), alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let cambios = tarea.cambios, cambios.archivos > 0 {
                    CuentaLineas.Cifras(mas: cambios.mas, menos: cambios.menos).font(Estilo.mono(12))
                } else {
                    Text(verbatim: "–").font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                }
                if !compacta, let hace { Text(hace).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1) }
            }
            .frame(width: Estilo.escalado(108), alignment: .leading)
            Button(gesto.titulo) { hacer(gesto) }
                .buttonStyle(.bridaSecundario)
                .disabled(ocupada)
                .fixedSize()
                .frame(width: Estilo.escalado(126), alignment: .trailing)
                .accessibilityLabel(TextosTareas.t("fila.boton", gesto.titulo, tarea.titulo))
            MenuAccionesBrida(TextosTareas.t("fila.mas", tarea.titulo), acciones: acciones, estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true)
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .frame(maxWidth: .infinity, minHeight: Estilo.escalado((compacta ? 78 : 60) + (tarea.fase.acabada ? 0 : 16)))
        .background(encima ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
        .contentShape(Rectangle())
        .onTapGesture { hacer(.ver) }
        .onHover { encima = $0 }
        .menuContextualBrida(acciones)
        .accessibilityElement(children: .contain)
        .accessibilityLabel([tarea.titulo, estado.hablado, paso, donde].compactMap(\.self).joined(separator: ". "))
        .accessibilityAction(named: gesto.titulo) { hacer(gesto) }
    }

    /// Las del menú y las del botón derecho. Con algo pedido, hasta que conteste no se le puede pedir otra cosa.
    private var acciones: [AccionMenuBrida] {
        menu.map { otro in AccionMenuBrida(titulo: otro.titulo, destructiva: otro.destructivo, habilitada: !ocupada) { hacer(otro) } }
    }

    /// Lo que pasa, en su color; el porqué, en el de la lectura.
    private var frase: Text {
        let titulo = Text(estado.titulo).foregroundStyle(estado.colorEnLista)
        guard let detalle = estado.detalle else { return titulo }
        return Text("\(titulo) \(Text(verbatim: "· " + detalle).foregroundStyle(Estilo.textoCuerpo))")
    }
}

/// Las tareas que se quedarán paradas hasta que la persona lleve otra a su carpeta, dicho antes de que pase.
struct AvisoCadenas: View {
    let cadenas: [CadenaParada]
    let seguirSolas: () -> Void

    private var puede: Bool { cadenas.contains(where: \.puedeSeguirSola) }

    var body: some View {
        FranjaAviso(texto: cadenas.count == 1 ? TextosTareas.t("cadena.una", cadenas[0].segunda.titulo, cadenas[0].primera.titulo)
                        : TextosTareas.t("cadena.varias", FormatoNumeros.entero(cadenas.count)),
                    detalle: puede ? TextosTareas.t(cadenas.count == 1 ? "cadena.sola.una" : "cadena.sola.varias") : nil,
                    accion: puede ? TextosTareas.t(cadenas.count == 1 ? "cadena.boton.una" : "cadena.boton.varias") : nil, hacer: seguirSolas)
    }
}

/// Algo que conviene saber, con lo que se puede hacer al lado.
struct FranjaAviso: View {
    let texto: String
    var detalle: String?
    var accion: String?
    var hacer: () -> Void = {}
    /// Nil: se va solo cuando deja de hacer falta.
    var cerrar: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.informacion).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    if let detalle { Text(detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let accion { Button(accion, action: hacer).buttonStyle(.bridaSecundario).fixedSize() }
            if let cerrar {
                Button(action: cerrar) { IconoPixel(.cerrar) }.buttonStyle(.bridaSecundario).fixedSize()
                    .tooltipBrida(TextosTareas.t("aviso.cerrar")).accessibilityLabel(TextosTareas.t("aviso.cerrar"))
            }
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida()
    }
}

/// Las teclas de una pantalla, al pie.
struct PieDeTeclas: View {
    let teclas: [(String, String)]

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioTarjeta) {
            ForEach(teclas, id: \.0) { tecla, clave in
                HStack(spacing: Estilo.espacioMicro) {
                    Text(tecla).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    Text(TextosTareas.t(clave)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
