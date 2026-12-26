//
//  VistaTrabajar.swift — trabajar con un modelo sin salir de Brida
//
//  `VistaTrabajar` reúne lo que ya sabe la app (modelos, memoria, programa instalado) y sus acciones. `PanelTrabajar` solo
//  dibuja: con los mismos datos enseña siempre lo mismo.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que esta pantalla pide al resto de la app.
struct AccionesTrabajar {
    var instalar: () -> Void = {}
    /// Volver a mirar qué modelos hay y si OMP está.
    var releer: () -> Void = {}
    /// Enciende el modelo. Si no cabe, antes se pregunta a la persona por los que hay que apagar.
    var encender: (String) -> Void = { _ in }
    /// Va encendiendo el modelo con el que se va a trabajar, si cabe sin apagar nada. Nil si nadie está mirando esta pantalla.
    var precalentar: ((String) -> Void)?
    var verRecomendados: () -> Void = {}
    var irAlAsistente: () -> Void = {}
    var elegirCarpeta: () async -> URL? = { nil }
    var abrirEnFinder: (URL) -> Void = { _ in }
}

/// Se ha pedido encender un modelo y no ha salido.
struct FalloEncendido: Equatable {
    let modelo: String
    let motivo: String
}

struct PanelTrabajar: View {
    let almacen: AlmacenTrabajar
    let ventana: VentanaTrabajar
    let modelos: ModelosTrabajar
    let preferido: String?
    let programa: PasoPrincipal
    var lecturaPrograma = ModelosTrabajar.Lectura.hecha
    var falloEncendido: FalloEncendido?
    /// Lo que ocupan los modelos. Nil si no se ha podido medir.
    var memoria: MemoriaDeModelos?
    let acciones: AccionesTrabajar
    @State private var gestos: GestosTareas?

    /// Un fallo se dice antes que una espera.
    private var lectura: ModelosTrabajar.Lectura {
        for lectura in [modelos.lectura, lecturaPrograma] { if case .fallo = lectura { return lectura } }
        return modelos.lectura == .mirando ? .mirando : lecturaPrograma
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !almacen.destinos(en: ventana).isEmpty {
                PestanasTrabajar(almacen: almacen, ventana: ventana, modelos: modelos)
                ReglaBrida()
            }
            if let mirada = ventana.tareas, let tareas = almacen.enCola, let gestos {
                Group {
                    if case .una(let id) = mirada, let tarea = tareas.tarea(id) {
                        VistaTarea(trabajar: almacen, tareas: tareas, ventana: ventana, gestos: gestos, tarea: tarea, modelos: modelos, acciones: acciones).id(id)
                    } else {
                        VistaConjunto(trabajar: almacen, tareas: tareas, ventana: ventana, gestos: gestos, modelos: modelos, memoria: memoria)
                    }
                }
                .preguntasDeTareas(gestos)
            } else if let sesion = almacen.sesion(de: ventana) {
                VistaSesionTrabajar(almacen: almacen, ventana: ventana, sesion: sesion, modelos: modelos, falloEncendido: falloEncendido,
                                    acciones: acciones)
                    .id(ObjectIdentifier(sesion))
            } else {
                InicioTrabajar(almacen: almacen, ventana: ventana, borrador: ventana.borrador, modelos: modelos, preferido: preferido,
                               programa: programa, lectura: lectura, falloEncendido: falloEncendido, acciones: acciones)
                    .id(ventana.borrador.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            ventana.seVe = true
            if gestos?.ventana !== ventana { gestos = almacen.enCola.map { GestosTareas(tareas: $0, ventana: ventana) } }
        }
        .onDisappear { ventana.seVe = false }
        // Un bloque para Tab: AppKit ordena por altura y mezclaría las pestañas y la carpeta con la barra lateral.
        .focusSection()
        .cabeceraBrida(subtitulo: TextosZona02c.t("trabajar.subtitulo"), enLinea: true)
    }
}

extension EnvironmentValues {
    /// La ventana de Brida en la que está una pantalla.
    @Entry var escenaTrabajar: UUID?
}

/// Va en la raíz de cada ventana de Brida, no en la sección: al cambiar de sección, lo escrito y la pestaña elegida siguen ahí.
struct EscenaTrabajar: ViewModifier {
    /// Nil si esta copia de Brida no lleva el terminal.
    let almacen: AlmacenTrabajar?
    /// Solo enseña Trabajar.
    var aparte = false
    @State private var escena = UUID()
    @Environment(\.controlActiveState) private var actividad

    func body(content: Content) -> some View {
        content.environment(\.escenaTrabajar, escena)
            .onChange(of: actividad, initial: true) { _, nueva in if nueva == .key { almacen?.activar(escena, aparte: aparte) } }
            .onDisappear { almacen?.cerrarVentana(de: escena) }
    }
}

/// Una ventana que solo enseña Trabajar.
struct VentanaSoloTrabajar: View {
    let almacen: AlmacenTrabajar
    @Environment(\.escenaTrabajar) private var escena

    var body: some View {
        VistaTrabajar(almacen: almacen, ventana: escena.map { almacen.ventana(de: $0, aparte: true) })
    }
}

struct VistaTrabajar: View {
    let almacen: AlmacenTrabajar
    /// La suya, si no es una de las de Brida.
    private let propia: VentanaTrabajar?
    @Environment(\.escenaTrabajar) private var escena
    /// Ya se ha preguntado si OMP está.
    @State private var comprobado = false
    @State private var piezas: AlmacenPiezasBase
    @State private var encendido: FlujoAccionesModelo?
    @State private var lectura = UUID()
    /// La persona tiene Trabajar delante. Si no, ni se pregunta al gestor ni se enciende nada.
    @State private var vistaActiva = false
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var secciones

    private var ventana: VentanaTrabajar { propia ?? escena.map { almacen.ventana(de: $0) } ?? almacen.principal }

    init(almacen: AlmacenTrabajar, ventana: VentanaTrabajar? = nil, piezas: AlmacenPiezasBase? = nil) {
        self.almacen = almacen
        propia = ventana
        _piezas = State(initialValue: piezas ?? .compartido)
    }

    var body: some View {
        PanelTrabajar(almacen: almacen, ventana: ventana, modelos: Self.modelos(app), preferido: app.modeloConversacionPreferido,
                      // Dentro de Brida no hace falta otro terminal: solo se instala OMP.
                      programa: PasoPrincipal(piezas, terminal: .brida), lecturaPrograma: lecturaPrograma, falloEncendido: falloEncendido, memoria: memoria, acciones: acciones)
            .task { await mirar() }
            .onDisappear { app.cerrarVistaCapacidad(lectura) }
            // El mismo seguimiento de cargas que el Inventario: sin él, «Cargando» se quedaría quieto.
            .presencia(en: app.presenciaInventario,
                       alAparecer: { app.alMostrarInventario(escenaActiva: app.presenciaInventario.activa) },
                       alCambiarActiva: { app.alCambiarEscenaCargas($0) }, alIrse: { app.alOcultarInventario() })
            .presencia(en: app.presenciaTrabajar, alAparecer: { vistaActiva = app.presenciaTrabajar.activa },
                       alCambiarActiva: { vistaActiva = $0 }, alIrse: { vistaActiva = false; app.seguirPeticionesTrabajar(false) })
            // Al gestor se le pregunta solo mientras alguna sesión espera respuesta y hay quien lo mire.
            .onChange(of: vistaActiva && almacen.sesiones.contains(where: \.esperaRespuesta), initial: true) { _, sigue in
                app.seguirPeticionesTrabajar(sigue)
            }
            // Lo ha encendido el gestor al contestar, y el inventario aún lo da por apagado.
            .onChange(of: encendidoSinSaberlo) { _, hay in if hay { Task { await app.cargarInventario() } } }
            .hojaBrida(item: Binding(get: { encendido?.solicitud }, set: { if $0 == nil { cancelar() } }),
                       titulo: encendido?.solicitud.map { TextosZona02a.t("acciones.confirmar.titulo-con", $0.operacion.titulo) }
                           ?? TextosZona02a.t("acciones.confirmar.titulo")) { solicitud in
                ConfirmacionAccionVista(solicitud: solicitud) { confirmacion in
                    await encendido?.confirmar(confirmacion)
                    if falloEncendido != nil { ventana.borrador.empiezaEnCuantoPueda = false }
                }
            }
    }

    /// Las mismas dos cifras que en Capacidad y en el Inventario.
    private var memoria: MemoriaDeModelos? {
        guard let usada = app.enMarcha.map(ResumenEnMarcha.init)?.memoriaGib, let caben = app.capacidad.valor?.memoria.paraModelosGib, caben > 0 else { return nil }
        return MemoriaDeModelos(usada: usada, caben: caben)
    }

    private func mirar() async {
        // Lo primero: sin una pantalla apuntada, la capacidad no se lee.
        app.abrirVistaCapacidad(lectura)
        await piezas.comprobar()
        comprobado = true
        await app.cargarSiHaceFalta(Seccion.inventario)
        await app.cargarCapacidad()
    }

    /// Una consulta que falla no deja nada apuntado de OMP.
    private var lecturaPrograma: ModelosTrabajar.Lectura {
        if piezas.fases[PiezaBase.omp] != nil { return .hecha }
        return comprobado ? .fallo(TextosZona02c.t("trabajar.programa.sin-lectura")) : .mirando
    }

    /// Lo guardado de la última vez no decide qué modelos se ofrecen, y sin haber leído no se dice que falte ninguno.
    /// Lo que ya se leyó sigue valiendo aunque falle un repaso posterior.
    private static func lectura(_ app: AlmacenApp) -> ModelosTrabajar.Lectura {
        let inventario = app.inventario
        if inventario.valor != nil, !inventario.desdeInstantanea { return .hecha }
        if inventario.refrescando { return .mirando }
        if case let .error(motivo) = inventario.fase { return .fallo(motivo) }
        return inventario.errorInstantanea.map { .fallo($0) } ?? .mirando
    }

    /// Los modelos de chat del Inventario, con lo que él mismo dice de encenderlos y lo que está haciendo el gestor.
    static func modelos(_ app: AlmacenApp) -> ModelosTrabajar {
        let deChat = Set(app.modelosConversacion)
        let sesiones = Set((app.peticiones.valor ?? []).compactMap(\.sesion) + app.esperas.compactMap(\.sesion)).compactMap(UUID.init(uuidString:))
        let avances = sesiones.reduce(into: [UUID: AvancePeticion]()) { todos, sesion in
            todos[sesion] = .de(sesion, peticiones: app.peticiones.valor ?? [], esperas: app.esperas)
        }
        return ModelosTrabajar((app.inventario.valor ?? []).filter { deChat.contains($0.modelo.idBackend) }.map { fila in
            let id = fila.modelo.idBackend
            let trabajo = app.cargas[id]
            var carga = app.estadoDeCarga(fila.modelo)
            // Lo que se adelanta no es un trabajo del gestor: solo lo sabe la app.
            let adelanto = carga == .parado ? app.precalentando[id] : nil
            if adelanto != nil { carga = .cargando }
            // Mientras no se sepa si cabe, no se dice que no: el gestor lo encenderá al primer mensaje.
            let capacidad = app.capacidad.valor?.modelos.first { $0.id == fila.modelo.id }
            let apretado = capacidad.flatMap { $0.cabeAhora == false ? $0 : nil }
            return ModeloTrabajar(
                id: id, nombre: app.nombreVisibleModelo(id) ?? NombreModelo.presentable(id),
                carga: carga, progreso: trabajo?.progreso?.texto, paso: trabajo?.paso.map { PalabrasServicio.texto($0) },
                cargaDesde: adelanto ?? app.inicioDeCarga(id),
                encendido: apretado.map { .de(cargaManual: true, capacidad: $0, fase: app.capacidad.fase, bloqueada: false,
                                               hueco: app.huecoMemoria) } ?? EncendidoModelo(puedeCargar: true),
                cabeAhora: capacidad?.cabeAhora)
        }, lectura: lectura(app), avances: avances)
    }

    private var encendidoSinSaberlo: Bool {
        (app.peticiones.valor ?? []).contains { peticion in
            peticion.sesion != nil && app.inventario.valor?.first { $0.modelo.idBackend == peticion.modelo }.map { app.estadoDeCarga($0.modelo) } == .parado
        }
    }

    private var acciones: AccionesTrabajar {
        AccionesTrabajar(
            instalar: { Task { await piezas.instalar(PiezaBase.omp) } },
            releer: {
                comprobado = false
                Task { await mirar() }
            },
            encender: { encender($0) },
            precalentar: vistaActiva ? { app.precalentarModelo($0) } : nil,
            verRecomendados: { ir("recomendados") },
            irAlAsistente: { ir("asistente") },
            elegirCarpeta: Self.elegirCarpeta,
            abrirEnFinder: { NSWorkspace.shared.open($0) })
    }

    /// El mismo camino que «Cargar» en el Inventario: el servicio dice qué apagaría y la persona lo confirma.
    private func encender(_ id: String) {
        guard let fila = app.inventario.valor?.first(where: { $0.modelo.idBackend == id }) else { return }
        let flujo = FlujoAccionesModelo(almacen: app, modelo: fila.modelo)
        encendido = flujo
        Task {
            await flujo.preparar(.cargar)
            if falloEncendido != nil { ventana.borrador.empiezaEnCuantoPueda = false }
        }
    }

    /// Ha dicho que no: tampoco se empieza. Con la confirmación ya dada, la hoja se cierra sola y no pasa por aquí.
    private func cancelar() {
        guard let encendido, encendido.fase == .inactivo, encendido.solicitud != nil else { return }
        encendido.solicitud = nil
        ventana.borrador.empiezaEnCuantoPueda = false
    }

    private var falloEncendido: FalloEncendido? {
        guard let encendido, let resultado = encendido.resultado, resultado.estado == .fallo else { return nil }
        return FalloEncendido(modelo: encendido.modelo.idBackend, motivo: resultado.detalle)
    }

    private func ir(_ id: String) {
        guard let seccion = Seccion.todasPorId[id] else { return }
        secciones.seleccionar(seccion)
        // Desde una ventana que solo enseña Trabajar, la de Brida puede estar detrás o cerrada.
        if ventana.aparte, let enlace = URL(string: "brida://seccion/\(id)") { Task { await AperturaPrograma.abrirEnEstaBrida(enlace) } }
    }

    private static func elegirCarpeta() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = TextosZona02c.t("trabajar.carpeta.elegir-boton")
        return await panel.begin() == .OK ? panel.url : nil
    }
}
