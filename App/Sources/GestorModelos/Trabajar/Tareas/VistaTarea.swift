//
//  VistaTarea.swift — una tarea: su conversación o lo que ha dejado hecho, sus datos y lo que toca hacer
//
//  Una tarea existe aunque su programa no esté abierto: mientras espera, cuando ya ha acabado o si se ha parado. Lo que no necesita
//  el terminal se lee sin él, que es como lo entiende quien no programa.
//

import GestorModelosCore
import SwiftUI

struct VistaTarea: View {
    let trabajar: AlmacenTrabajar
    let tareas: AlmacenTareas
    let ventana: VentanaTrabajar
    let gestos: GestosTareas
    let tarea: TareaBrida
    let modelos: ModelosTrabajar
    let acciones: AccionesTrabajar

    @State private var ancho: CGFloat = 1_100
    @State private var datosAbiertos = false
    /// Se ha pedido ver la conversación en vez de lo que ha dejado hecho.
    @State private var conversacion = false
    @State private var vecesEnfocar = 0
    @State private var pidiendo = false
    @State private var ahora = Date.now
    /// Lo que se lee tiene el teclado: Escape vuelve a la lista. En el terminal, las teclas son del programa.
    @FocusState private var leyendo: Bool

    /// Con la columna al lado, el terminal tiene que conservar sus 80 letras de ancho.
    private var cabeColumna: Bool { ancho >= Estilo.escalado(1_010) }
    private var anchoColumna: CGFloat { Estilo.escalado(300) }
    private var sesion: SesionTrabajar? { trabajar.sesion(tarea.id) }
    private var fichas: FichasTareas { tareas.fichas }

    var body: some View {
        Group {
            if ventana.enCambios, let revision = fichas.revision(de: tarea, en: ventana.id) {
                VStack(spacing: 0) {
                    VistaRevision(almacen: revision, volverA: TextosTareas.t(sesion == nil ? "tarea.volver" : "tarea.conversacion"),
                                  lateral: { RepasoLateral(tarea: tarea, revision: revision, modelos: modelos) }) { ventana.enCambios = false }
                    ReglaBrida()
                    pie(revision)
                }
                .id(ObjectIdentifier(revision))
                .onChange(of: revision.aLaVista, initial: true) { _, vista in if let vista { fichas.seVe(tarea.id, vista) } }
            } else if ventana.enCambios, tarea.copia != nil {
                EstadoCargando(seccion: TextosRevision.t("leyendo.cambios"), forma: .lineas).padding(Estilo.espacioMargen)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                sinCambios
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { ancho = $0 }
        .task(id: Leida(tarea, enCambios: ventana.enCambios)) {
            await fichas.leerCopia(de: tarea)
            await fichas.ensenarLoNuevo(de: tarea)
            // La primera vez se lee sola. Al volver a ella puede ser de hace un rato.
            if ventana.enCambios, let revision = fichas.revision(de: tarea, en: ventana.id), revision.fase != .cargando { await revision.cargar() }
            await fichas.seguirInternet(de: tarea)
        }
        .task(id: tarea.id) { await fichas.leerEncargo(de: tarea) }
        .task(id: tarea.id) { await tareas.cuentas.mirar() }
        .task(id: tarea.fase) { await comprobar() }
        // Se vuelve de otro programa: la carpeta ha podido cambiar.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await comprobar() } }
        .alMinuto($ahora)
        .task(id: tarea.fase) { await contarAtras() }
        .onChange(of: tarea.fase) { conversacion = false }
        .onChange(of: gestos.porContestar, initial: true) { atenderRespuesta() }
        // Quien no ve la franja se entera igual.
        .onChange(of: estado.titulo) { AccessibilityNotification.Announcement(estado.hablado).post() }
        .background { AtajoCambios { ventana.enCambios.toggle() }.disabled(tarea.copia == nil) }
        .hojaBrida(isPresented: $pidiendo, titulo: TextosTareas.t("arreglos.titulo")) {
            HojaArreglos { texto in
                if let revision = fichas.revision(de: tarea, en: ventana.id), await tareas.pedirArreglos(tarea, texto: texto, de: revision) { return nil }
                return if case .fallo(let motivo) = fichas.remates[tarea.id] { motivo } else { TextosTareas.t("remate.fallo") }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tarea.titulo)
    }

    /// Lo que, al cambiar, deja vieja la copia que se leyó.
    private struct Leida: Equatable {
        let id: UUID
        let fase: FaseTarea
        let desde: Date
        let cambios: TareaBrida.Cambios?
        let enCambios: Bool

        init(_ tarea: TareaBrida, enCambios: Bool) { (id, fase, desde, cambios, self.enCambios) = (tarea.id, tarea.fase, tarea.desde, tarea.cambios, enCambios) }
    }

    /// Mientras pide internet, el plazo que se lee es el que queda.
    private func contarAtras() async {
        while tarea.fase == .teEspera(que: "internet"), !Task.isCancelled {
            ahora = .now
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private func comprobar() async { if case .lista = tarea.fase { await fichas.comprobar([tarea.carpeta]) } }

    private var estado: EstadoTarea {
        PresentacionTareas.estado(tarea, entre: tareas.tareas, frase: trabajar.frase(deTarea: tarea.id), noAbre: trabajar.porQueNoAbre(tarea: tarea.id), internet: fichas.internet[tarea.id],
                                  encaja: tarea.copia.flatMap { fichas.encajan[$0] }, ahora: ahora, nombre: modelos.nombre)
    }

    /// Con «Contestar»: a la pregunta de la tarea, si la ha hecho por Brida, o a su programa.
    private func atenderRespuesta() {
        guard gestos.porContestar == tarea.id else { return }
        gestos.porContestar = nil
        if tarea.preguntas.isEmpty, tarea.fase != .teEspera(que: "internet") {
            conversacion = true
            vecesEnfocar += 1
        }
    }

    // MARK: La conversación y sus datos

    private var sinCambios: some View {
        VStack(spacing: 0) {
            contexto
            ReglaBrida()
            HStack(spacing: 0) {
                cuerpo.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if cabeColumna {
                    Rectangle().fill(Estilo.linea).frame(width: Estilo.grosorLinea)
                    ScrollView(.vertical) { columna }.barrasBrida().frame(width: anchoColumna)
                }
            }
            ReglaBrida()
            franja
        }
    }

    private var contexto: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            MenuAccionesBrida(tarea.programa.esDeCuenta ? TextosTareas.t("cuenta.menu", tarea.programa.nombre)
                                  : TextosZona02c.t("trabajar.modelo", NombreCorto.de(modelos.nombre(tarea.modelo))),
                              acciones: ConQuien.acciones(modelos: modelos, cuentas: tareas.cuentas.programas, modelo: tarea.modelo, programa: tarea.programa, elegir: cambiar))
            .disabled(!puedeCambiarModelo)
            Text(PresentacionTareas.dondeTrabaja(tarea))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).lineLimit(2)
                .tooltipBrida(trabajar.carpetas.visible(tarea.carpeta))
            Spacer(minLength: Estilo.espacioControl)
            // Si es lo que toca hacer, ya está al pie.
            if tarea.copia != nil, !avisoAlPie.botones.contains(.verCambios) {
                Button { ventana.enCambios = true } label: {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(TextosTareas.t("tarea.ver-cambios"))
                        if let cambios = tarea.cambios, cambios.archivos > 0 { CuentaLineas.Cifras(mas: cambios.mas, menos: cambios.menos) }
                    }
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .tooltipBrida(TextosTareas.t("tarea.ver-cambios.pista"))
            }
            if !cabeColumna {
                Button(TextosTareas.t("tarea.datos")) { datosAbiertos.toggle() }
                    .buttonStyle(.bridaSecundario).fixedSize()
                    .popoverBrida(isPresented: $datosAbiertos) {
                        ScrollView(.vertical) { columna }.barrasBrida().frame(width: anchoColumna + 20, height: 440)
                    }
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }

    /// Una que ya ha acabado volvería a la cola solo por elegir otro.
    private var puedeCambiarModelo: Bool {
        switch tarea.fase {
        case .lista, .repasando, .enCarpeta, .descartada, .otra: false
        case .enEspera, .preparando, .trabajando, .teEspera, .parada: !modelos.isEmpty || !tareas.cuentas.instalados.isEmpty
        }
    }

    private func cambiar(a programa: ProgramaTrabajo, _ modelo: String) {
        guard programa != tarea.programa || modelo != tarea.modelo else { return }
        Task {
            // Entre dos modelos de OMP, con algo a medias, se cambia al acabar el turno. A otro programa se pasa ya.
            if programa == .omp, tarea.programa == .omp, sesion != nil { await trabajar.cambiarModelo(tarea.id, a: modelo) } else { await tareas.cambiar(tarea.id, a: programa, modelo) }
        }
    }

    private var columna: some View {
        ColumnaTarea(tarea: tarea, tareas: tareas, gestos: gestos, modelos: modelos, conPasos: enElTerminal)
    }

    /// Si hay algo que leer sin entrar en el terminal.
    private var hayQueLeer: Bool {
        switch tarea.fase {
        case .teEspera("pregunta"): !tarea.preguntas.isEmpty
        case .lista, .enCarpeta, .descartada, .parada, .enEspera, .preparando, .otra: true
        case .teEspera("descartada"), .teEspera("empezar"): true
        case .teEspera, .trabajando, .repasando: sesion == nil
        }
    }

    private var enElTerminal: Bool { sesion != nil && (!hayQueLeer || conversacion) }

    @ViewBuilder private var cuerpo: some View {
        if let sesion, enElTerminal {
            VistaSesionTrabajar(almacen: trabajar, ventana: ventana, sesion: sesion, modelos: modelos, acciones: acciones, soloTerminal: true,
                                vecesEnfocar: vecesEnfocar)
                .id(ObjectIdentifier(sesion))
        } else {
            ResumenTarea(tarea: tarea, tareas: tareas, modelos: modelos, encargo: fichas.encargos[tarea.id],
                         verConversacion: sesion == nil ? nil : { conversacion = true }) { gestos.hacer($0, tarea) }
                .focusable()
                .focused($leyendo)
                .focusEffectDisabled()
                .onKeyPress(.escape) {
                    ventana.mirarTareas()
                    return .handled
                }
                // Una pregunta se queda con el teclado para contestarla.
                .onAppear { if tarea.preguntas.isEmpty { leyendo = true } }
        }
    }

    // MARK: Al pie

    private var avisoAlPie: AvisoTarea {
        var aviso = AvisoTarea(tarea, estado: estado, entre: tareas.tareas, remate: fichas.remates[tarea.id],
                               encaja: tarea.copia.flatMap { fichas.encajan[$0] }, internet: fichas.internet[tarea.id], ahora: ahora, enCambios: false,
                               vista: fichas.vistas[tarea.id] != nil, porPedir: 0)
        if conversacion, hayQueLeer, sesion != nil {
            aviso.botones.insert(.salirDeLaConversacion(contestar: !tarea.preguntas.isEmpty), at: 0)
        } else if case .teEspera("pregunta") = tarea.fase, !tarea.preguntas.isEmpty {
            // La pregunta ya se lee entera encima.
            aviso.detalle = TextosTareas.t("pregunta.arriba")
        }
        return aviso
    }

    private var franja: some View { FranjaTarea(aviso: avisoAlPie, ocupada: fichas.ocupadas.contains(tarea.id), hacer: hacer) }

    private func pie(_ revision: AlmacenRevision) -> some View {
        FranjaTarea(aviso: AvisoTarea(tarea, estado: estado, entre: tareas.tareas, remate: fichas.remates[tarea.id],
                                      encaja: revision.prueba ?? tarea.copia.flatMap { fichas.encajan[$0] }, internet: fichas.internet[tarea.id], ahora: ahora, enCambios: true,
                                      vista: true, porPedir: revision.registro.porPedir.count),
                    ocupada: fichas.ocupadas.contains(tarea.id), hacer: hacer)
    }

    private func hacer(_ boton: AvisoTarea.Boton) {
        switch boton {
        case .gesto(let gesto): gestos.hacer(gesto, tarea)
        case .internet(let destino, let permitir, let todoElProyecto):
            Task { await fichas.contestar(tarea, a: destino, permitir: permitir, todoElProyecto: todoElProyecto) }
        case .verCambios: ventana.enCambios = true
        case .salirDeLaConversacion: conversacion = false
        case .interrumpir: sesion?.superficie?.interrumpir()
        case .alTerminal:
            conversacion = true
            vecesEnfocar += 1
        case .pedirArreglos(let cuantos):
            guard cuantos > 0, let revision = fichas.revision(de: tarea, en: ventana.id) else { return pidiendo = true }
            Task { await tareas.pedirArreglos(tarea, de: revision) }
        }
    }
}

/// ⇧⌘D: de la conversación a los cambios, y volver.
private struct AtajoCambios: View {
    let cambiar: () -> Void

    var body: some View {
        Button("", action: cambiar).keyboardShortcut("d", modifiers: [.command, .shift])
            .buttonStyle(EstiloBotonPlanoBrida()).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
}

/// Pedir algo sin haber comentado ninguna línea.
private struct HojaArreglos: View {
    /// Por qué no se ha podido, o nil si se ha mandado.
    let mandar: (String) async -> String?
    @State private var texto = ""
    @State private var fallo: String?
    @State private var mandando = false
    @Environment(\.cerrarBrida) private var cerrar

    private var vacio: Bool { texto.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosTareas.t("arreglos.explicacion")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            CampoMultilineaBrida(TextosTareas.t("arreglos.indicacion"), texto: $texto, maximoLineas: 8, tomaElFoco: true) { enviar() }
                .accessibilityLabel(TextosTareas.t("arreglos.indicacion"))
            if let fallo { Text(fallo).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) { cerrar() }.buttonStyle(.bridaSecundario).keyboardShortcut(.cancelAction)
                Button(TextosTareas.t("arreglos.mandar"), action: enviar).buttonStyle(.bridaPrimario).disabled(vacio || mandando)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 420, idealWidth: 520)
    }

    private func enviar() {
        guard !vacio, !mandando else { return }
        mandando = true
        Task {
            // Si no sale, lo escrito sigue ahí con el motivo debajo.
            fallo = await mandar(texto)
            if fallo == nil { cerrar() }
            mandando = false
        }
    }
}
