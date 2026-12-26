//
//  InicioTrabajar.swift — empezar: qué quieres, en qué carpeta y con qué modelo
//
//  Es lo que ve quien no sabe qué es un terminal: una pregunta y un cuadro. Lo que falte (el programa, un modelo o sitio en la
//  memoria) se dice debajo y lo resuelve el mismo botón, sin perder lo escrito.
//

import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Lo que hace el botón principal y lo que se explica debajo.
enum PasoEmpezar: Equatable {
    case empezar
    /// Hay algo a medias en esa carpeta: en una copia no se estorban.
    case ocupada(String)
    /// Empieza sola cuando acabe eso.
    case esperando(String)
    /// Aún no se sabe qué hay en este Mac.
    case mirando
    /// No se ha podido mirar: volver a hacerlo.
    case releer(String)
    case instalar(Int64?)
    case instalando(PasoPrincipal)
    case reintentar(String)
    case sinModelo
    /// Apaga estos y empieza.
    case hacerSitio([String])
    /// No se puede, y por qué.
    case imposible(String)

    /// `lectura`: si ya se ha podido mirar qué modelos hay y si OMP está. `enCopia`: es una tarea, y el sitio se lo busca la cola.
    /// `ocupante`: la sesión que está cambiando esa carpeta. `deCuenta`: no hace falta OMP ni ningún modelo.
    init(programa: PasoPrincipal, lectura: ModelosTrabajar.Lectura = .hecha, modelo: ModeloTrabajar?, carpeta: CarpetasTrabajar.Problema?,
         encargo: String = "", deCuenta: Bool = false, enCopia: Bool = false, ocupante: String? = nil, espera: Bool = false) {
        if let carpeta {
            self = .imposible(carpeta.texto)
        } else if encargo.utf8.count > OrdenTerminal.maximoEncargo {
            self = .imposible(TextosZona02c.t("trabajar.encargo.demasiado"))
        } else if deCuenta {
            self = enCopia || ocupante == nil ? .empezar : .ocupada(ocupante ?? "")
        } else if case .instalando = programa {
            self = .instalando(programa)
        } else if case let .fallo(motivo) = lectura {
            self = .releer(motivo)
        } else if lectura == .mirando {
            self = .mirando
        } else if let modelo {
            switch programa {
            case let .falta(tamano, _): self = .instalar(tamano)
            case let .error(motivo): self = .reintentar(motivo)
            case .listo where enCopia: self = .empezar
            case .listo where ocupante != nil: self = espera ? .esperando(ocupante ?? "") : .ocupada(ocupante ?? "")
            case .instalando, .listo:
                self = !modelo.sinSitio ? .empezar
                    : modelo.encendido.apaga.isEmpty ? .imposible(modelo.encendido.motivo ?? "") : .hacerSitio(modelo.encendido.apaga)
            }
        } else {
            self = .sinModelo
        }
    }
}

struct InicioTrabajar: View {
    let almacen: AlmacenTrabajar
    let ventana: VentanaTrabajar
    @Bindable var borrador: BorradorTrabajar
    let modelos: ModelosTrabajar
    /// El que sale elegido si la persona no dice otro.
    let preferido: String?
    let programa: PasoPrincipal
    /// De los modelos y del programa a la vez.
    let lectura: ModelosTrabajar.Lectura
    var falloEncendido: FalloEncendido?
    let acciones: AccionesTrabajar
    @State private var escribiendo = false
    @State private var soltando = false
    /// Si empezaría ya en una copia y, si no, qué esperaría.
    @State private var prevision: PrevisionTarea?
    /// Por qué no se ha podido crear la tarea.
    @State private var falloCopia: String?
    @State private var creando = false
    @State private var reparto: RepartoEncargo?
    /// Los que ya se han pedido encender por adelantado en esta visita: si alguien los apaga, no se vuelven a encender.
    @State private var adelantados: Set<String> = []

    private var modelo: ModeloTrabajar? {
        modelos.con(borrador.modelo) ?? modelos.con(preferido) ?? modelos.first
    }
    private var cuentas: AlmacenCuentas? { almacen.enCola?.cuentas }
    /// El programa con cuenta que se ha elegido, si aún se puede usar.
    private var deCuenta: ProgramaTrabajo? { borrador.programa.flatMap { cuentas?.con($0)?.disponible == true ? $0 : nil } }
    private var carpeta: URL { almacen.carpeta(de: borrador).standardizedFileURL }
    private var pregunta: Bool { almacen.pregunta(de: borrador) }
    private var enCopia: Bool { almacen.enCopia(borrador) }
    /// Las que tienen que acabar antes de que empiece.
    private var antes: [TareaBrida] { almacen.enCola?.tareas.filter { borrador.tarea.tras.contains($0.id) && !$0.fase.acabada } ?? [] }
    private var vaALaCola: Bool { enCopia && (!antes.isEmpty || prevision?.empieza == false) }
    private var cuandoEmpieza: String {
        guard let primera = antes.first else { return prevision?.frase ?? TextosTareas.t("nueva.empieza-ya") }
        return antes.count == 1 ? TextosTareas.t("nueva.detras", NombreCorto.de(primera.titulo, letras: 48))
            : TextosTareas.t("nueva.detras.varias", FormatoNumeros.entero(antes.count))
    }
    private var paso: PasoEmpezar {
        PasoEmpezar(programa: programa, lectura: lectura, modelo: modelo, carpeta: almacen.carpetas.problema(carpeta), encargo: borrador.encargo, deCuenta: deCuenta != nil, enCopia: enCopia,
                    ocupante: almacen.enCola == nil ? nil : almacen.ocupante(de: carpeta).map { almacen.titulo($0.datos) }, espera: borrador.esperaLaCarpeta)
    }
    /// El modelo elegido, si se puede empezar ya con él: mientras se escribe se va encendiendo, y el primer mensaje no lo espera. Lo que
    /// llega de un enlace o de otra app no enciende nada por su cuenta.
    private var porAdelantar: String? {
        guard acciones.precalentar != nil, deCuenta == nil, !enCopia, !borrador.deFuera, lectura == .hecha, paso == .empezar,
              let id = modelos.paraAdelantar(modelo?.id), !adelantados.contains(id) else { return nil }
        return id
    }

    var body: some View {
        DesplazableBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02c.t("trabajar.pregunta")).font(Estilo.tituloVista).foregroundStyle(Estilo.texto)
                        .accessibilityAddTraits(.isHeader)
                    Text(TextosZona02c.t("trabajar.explicacion")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .frame(maxWidth: 560, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    cuadro
                    if case .ocupada = paso, borrador.deFuera { advertencia(TextosTareas.t("nueva.de-fuera")) }
                    if let deCuenta { AvisoDeCuenta(programa: deCuenta) }
                    if !pregunta, !enCopia { advertencia(deCuenta.map { TextosTareas.t("cuenta.sin-preguntar", $0.nombre) } ?? TextosZona02c.t("trabajar.preguntar.sin")) }
                    // De una que no vale ya se dice por qué.
                    if almacen.carpetas.problema(carpeta) == nil, almacen.carpetas.soloSeLee(carpeta) { advertencia(TextosZona02c.t("trabajar.carpeta.solo-leer")) }
                    nota
                    if let falloCopia { sinCopia(falloCopia) }
                }
                Group { if almacen.paraSeguir.isEmpty { ejemplos } else { seguirCon } }.planoDeLectura()
                asistente
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.vertical, Estilo.espacioSeccion)
            .frame(maxWidth: .infinity)
        }
        // Lo escrito se guarda en cuanto se deja de teclear.
        .task(id: borrador.datos) {
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            almacen.guardarBorradores()
        }
        .task(id: Previsto(carpeta: carpeta.path, modelo: modelo?.id, programa: deCuenta, enCopia: enCopia, tareas: almacen.enCola?.tareas.map(\.fase) ?? [])) { await prever() }
        .task(id: porAdelantar) {
            guard let porAdelantar else { return }
            adelantados.insert(porAdelantar)
            acciones.precalentar?(porAdelantar)
        }
        .onChange(of: carpeta) { falloCopia = nil }
        .task { await cuentas?.mirar() }
        .hojaBrida(item: $reparto, titulo: TextosTareas.t("reparto.titulo")) { reparto in
            if let tareas = almacen.enCola {
                PlanRepartoVista(reparto: reparto, modelos: modelos, cuentas: tareas.cuentas,
                                 repartir: { try await tareas.cliente.repartir(carpeta: $0, encargo: $1, modelo: $2) }) { plan, comun in
                    try await tareas.crear(plan, comun: comun)
                    borrador.gastar(modelo: comun.modelo)
                    almacen.guardarBorradores()
                    ventana.mirarTareas()
                }
            }
        }
        // También al montarse: la instalación puede acabar mientras se mira otra sección.
        .onChange(of: paso, initial: true) { _, nuevo in
            guard borrador.empiezaEnCuantoPueda else { return }
            switch nuevo {
            case .empezar: empezar()
            case .reintentar, .imposible, .sinModelo: borrador.empiezaEnCuantoPueda = false
            case .instalar, .instalando, .hacerSitio, .mirando, .releer, .ocupada, .esperando: break
            }
        }
    }

    private func advertencia(_ texto: String) -> some View {
        Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: El cuadro

    private var cuadro: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            CampoMultilineaBrida(TextosZona02c.t("trabajar.encargo"), texto: $borrador.encargo, focoDelCuadro: $escribiendo,
                                 maximoLineas: 8, tomaElFoco: true) { pulsar() }
                .accessibilityLabel(TextosZona02c.t("trabajar.encargo.accesible"))
            if enCopia, let tareas = almacen.enCola {
                Text(TextosTareas.t("nueva.en-copia", carpeta.lastPathComponent)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if borrador.deFuera { advertencia(TextosTareas.t("nueva.de-fuera")) }
                if let deCuenta { PermisoDeCuenta(cuentas: tareas.cuentas, programa: deCuenta) }
                OpcionesTareaVista(opciones: $borrador.tarea, carpeta: carpeta.path, tareas: tareas, modelos: modelos, conOmp: deCuenta == nil)
            } else {
                InterruptorBrida(TextosZona02c.t("trabajar.preguntar"),
                                 activo: Binding(get: { pregunta }, set: { borrador.pregunta = $0 }))
                    .tooltipBrida(TextosZona02c.t("trabajar.preguntar.pista"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    menuCarpeta
                    menuModelo
                    Spacer(minLength: 0)
                    boton
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        menuCarpeta
                        menuModelo
                    }
                    boton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(Estilo.espacioGrupo)
        .background(soltando ? Estilo.rellenoHover : .clear, in: Estilo.forma(.panel))
        .cajaBrida(borde: escribiendo || soltando ? Estilo.acento : Estilo.bordeControl,
                   grosor: escribiendo || soltando ? Estilo.grosorFoco : Estilo.grosorLinea)
        // Soltar una carpeta la elige.
        .dropDestination(for: URL.self) { urls, _ in
            guard let carpeta = urls.first(where: \.hasDirectoryPath) else { return false }
            borrador.elegir(carpeta: carpeta)
            return true
        } isTargeted: { soltando = $0 }
    }

    private var menuCarpeta: some View {
        let elegida = carpeta.path
        let propia = almacen.carpetas.propia.path
        let recientes = almacen.carpetasRecientes.prefix(6)
        // La recién elegida también sale, aunque todavía no se haya usado.
        let rutas = [propia] + (elegida == propia || recientes.contains(elegida) ? [] : [elegida]) + recientes
        return MenuAccionesBrida(TextosZona02c.t("trabajar.carpeta", NombreCorto.de(almacen.carpetas.visible(elegida), letras: 32)), acciones: rutas.map { ruta in
            AccionMenuBrida(titulo: almacen.carpetas.visible(ruta), marcada: ruta == elegida) {
                borrador.elegir(carpeta: URL(filePath: ruta, directoryHint: .isDirectory))
            }
        } + [AccionMenuBrida(titulo: TextosZona02c.t("trabajar.carpeta.elegir")) {
            Task { if let carpeta = await acciones.elegirCarpeta() { borrador.elegir(carpeta: carpeta) } }
        }] + (almacen.enCola == nil ? [] : [AccionMenuBrida(titulo: TextosTareas.t("nueva.en-una-copia"), marcada: enCopia) { borrador.enCopia = !enCopia }]))
        .tooltipBrida(elegida)
    }

    private var menuModelo: some View {
        let suyo = modelo.map { NombreCorto.de($0.nombre) } ?? TextosZona02c.t(lectura == .hecha ? "trabajar.modelo.ninguno" : "trabajar.modelo.no-se-sabe")
        return MenuAccionesBrida(deCuenta.map { TextosTareas.t("cuenta.menu", $0.nombre) } ?? TextosZona02c.t("trabajar.modelo", suyo),
                                 acciones: ConQuien.acciones(modelos: modelos, cuentas: cuentas?.programas ?? [], modelo: modelo?.id, programa: deCuenta ?? .omp) { programa, modelo in
            borrador.programa = programa.esDeCuenta ? programa : nil
            if !modelo.isEmpty { borrador.modelo = modelo }
        })
        .disabled(modelos.isEmpty && cuentas?.instalados.isEmpty != false)
    }

    /// Con quién se hace: el programa y, si es OMP, su modelo. Nil si aún no hay con quién.
    private var conQuien: (programa: ProgramaTrabajo, modelo: String)? {
        if let deCuenta { return (deCuenta, "") }
        return modelo.map { (.omp, $0.id) }
    }

    /// Lo parte un modelo de este Mac, haga quien haga después cada parte.
    @ViewBuilder private var repartir: some View {
        if let modelo, case .listo = programa, enCopia {
            Button(TextosTareas.t("reparto.boton")) {
                guard let nueva = tareaNueva else { return }
                reparto = RepartoEncargo(encargo: borrador.encargo, modelo: modelo.id, comun: nueva)
            }
            .buttonStyle(.bridaSecundario).fixedSize()
            .disabled(creando || !borrador.escrito)
            .tooltipBrida(TextosTareas.t("reparto.boton.pista"))
        }
    }

    // MARK: El botón y lo que falta

    @ViewBuilder
    private var boton: some View {
        switch paso {
        case .instalando:
            BarraPieza(fraccion: programa.fraccion).frame(minHeight: Estilo.altoControl)
        case let .instalar(tamano):
            principal(tamano.map { TextosZona02c.t("trabajar.instalar", FormatoNumeros.bytes($0)) } ?? TextosZona02c.t("trabajar.instalar.sin-tamano"))
                .deshabilitadaPorCondicion(.buscarEnLinea)
        case .reintentar:
            principal(TextosZona02d.t("piezas.reintentar")).deshabilitadaPorCondicion(.buscarEnLinea)
        case .sinModelo: principal(TextosZona02c.t("trabajar.sin-modelo.accion"))
        case let .hacerSitio(nombres): principal(AccionSesion.hacerSitio(nombres).titulo)
        case .releer: principal(TextosZona02d.t("piezas.reintentar"))
        case .empezar where enCopia:
            HStack(spacing: Estilo.espacioControl) {
                repartir
                principal(vaALaCola ? TextosTareas.t("nueva.a-la-cola") : TextosZona02c.t("trabajar.empezar")).disabled(creando || !borrador.escrito)
            }
        case .empezar: principal(vaALaCola ? TextosTareas.t("nueva.a-la-cola") : TextosZona02c.t("trabajar.empezar")).disabled(creando || (enCopia && !borrador.escrito))
        case .ocupada:
            HStack(spacing: Estilo.espacioControl) {
                // Empezar luego por su cuenta gastaría el plan sin que la persona lo diga entonces.
                if deCuenta == nil { Button(TextosTareas.t("nueva.esperar")) { esperar() }.buttonStyle(.bridaSecundario).fixedSize().disabled(!borrador.escrito) }
                principal(TextosTareas.t("nueva.hacer-en-copia")).disabled(creando || !borrador.escrito)
            }
        case .esperando: Button(TextosTareas.t("nueva.no-esperar")) { borrador.esperaLaCarpeta = false }.buttonStyle(.bridaSecundario).fixedSize()
        case .imposible, .mirando: principal(TextosZona02c.t("trabajar.empezar")).disabled(true)
        }
    }

    private func principal(_ titulo: String) -> some View {
        Button(titulo) { pulsar() }.buttonStyle(.bridaPrimario).fixedSize()
    }

    private var nota: some View {
        let (texto, color): (String, Color) = switch paso {
        case .empezar where enCopia: (cuandoEmpieza, Estilo.textoSecundario)
        case .empezar: (TextosZona02c.t("trabajar.empezar.pista"), Estilo.textoSecundario)
        case let .ocupada(titulo): (TextosTareas.t("nueva.ocupada", NombreCorto.de(titulo)), Estilo.textoCuerpo)
        case let .esperando(titulo): (TextosTareas.t("nueva.esperando", NombreCorto.de(titulo)), Estilo.estadoTrabajando)
        case .mirando: (TextosZona02c.t("trabajar.mirando"), Estilo.textoSecundario)
        case let .releer(motivo): (motivo, Estilo.estadoError)
        case .instalar: (TextosZona02c.t("trabajar.instalar.para-que"), Estilo.textoCuerpo)
        case let .instalando(.instalando(pieza, bajados, total)):
            ([PasoPrincipal.avance(pieza, bajados, total),
              borrador.empiezaEnCuantoPueda ? TextosZona02c.t("trabajar.instalar.empieza-solo") : nil].compactMap(\.self).joined(separator: " · "), Estilo.textoCuerpo)
        case .instalando: ("", Estilo.textoCuerpo)
        case let .reintentar(motivo): (motivo, Estilo.estadoError)
        case .sinModelo: (TextosZona02c.t("trabajar.sin-modelo"), Estilo.textoCuerpo)
        case let .hacerSitio(nombres):
            falloEncendido.flatMap { $0.modelo == modelo?.id ? ($0.motivo, Estilo.estadoError) : nil }
                ?? (HacerSitio.queSePierde(nombres), Estilo.textoCuerpo)
        case let .imposible(motivo): (motivo, Estilo.estadoError)
        }
        return Text(texto).font(Estilo.descripcion).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("trabajar.nota")
    }

    private func pulsar() {
        switch paso {
        case .empezar where enCopia: crear()
        case .empezar: empezar()
        case .ocupada:
            borrador.enCopia = true
            crear()
        case .hacerSitio:
            guard let modelo else { return }
            // Empieza cuando haya sitio, no antes: la persona aún puede decir que no.
            borrador.empiezaEnCuantoPueda = true
            acciones.encender(modelo.id)
        case .instalar, .reintentar:
            borrador.empiezaEnCuantoPueda = true
            acciones.instalar()
        case .sinModelo: acciones.verRecomendados()
        case .releer: acciones.releer()
        case .instalando, .imposible, .mirando, .esperando: break
        }
    }

    // MARK: En una copia

    private struct Previsto: Equatable {
        let carpeta: String
        let modelo: String?
        let programa: ProgramaTrabajo?
        let enCopia: Bool
        let tareas: [FaseTarea]
    }

    private func prever() async {
        guard enCopia, let conQuien, let tareas = almacen.enCola else { return prevision = nil }
        do { prevision = try await tareas.prever(carpeta: carpeta.path, modelo: conQuien.modelo, programa: conQuien.programa) } catch { prevision = nil }
    }

    /// Como la tiene puesta la persona.
    private var tareaNueva: TareaNueva? {
        guard let conQuien else { return nil }
        var nueva = TareaNueva(carpeta: carpeta.path, encargo: borrador.encargo, modelo: conQuien.modelo, programa: conQuien.programa)
        let opciones = borrador.tarea
        (nueva.tras, nueva.seguirSola, nueva.conRepaso, nueva.repasa) = (opciones.tras, opciones.sigueSola, opciones.conRepaso, opciones.repasa)
        (nueva.minutos, nueva.instrucciones) = (opciones.minutos, opciones.instrucciones && !conQuien.programa.esDeCuenta)
        return nueva
    }

    /// La pone en la cola y la enseña. Lo escrito solo se gasta si ha salido.
    private func crear() {
        guard !creando, borrador.escrito, let nueva = tareaNueva, let tareas = almacen.enCola else { return }
        borrador.empiezaEnCuantoPueda = false
        falloCopia = nil
        creando = true
        let borrador = borrador
        Task {
            defer { creando = false }
            do {
                let id = try await tareas.crear(nueva)
                let seMira = ventana.enBlanco && ventana.borrador === borrador
                borrador.gastar(modelo: nueva.modelo)
                almacen.guardarBorradores()
                if seMira, let id { ventana.mirar(tarea: id) }
            } catch {
                falloCopia = ErrorLegible.causa(error)
            }
        }
    }

    /// Se queda con lo escrito y empieza en la carpeta cuando acabe lo que hay.
    private func esperar() {
        borrador.modelo = modelo?.id
        borrador.esperaLaCarpeta = true
    }

    /// Hay carpetas en las que no puede haber copias. En ellas se puede trabajar como siempre.
    private func sinCopia(_ motivo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(motivo).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            Button(TextosTareas.t("nueva.en-la-carpeta")) {
                borrador.enCopia = false
                falloCopia = nil
            }
            .buttonStyle(.bridaSecundario)
        }
    }

    private func empezar() {
        // Se gasta aquí y no dentro de la tarea: hasta que corra podría volver a decidirse lo mismo.
        borrador.empiezaEnCuantoPueda = false
        guard let conQuien else { return }
        borrador.programa = conQuien.programa.esDeCuenta ? conQuien.programa : nil
        Task { await almacen.empezar(modelo: conQuien.modelo, en: ventana) }
    }

    // MARK: Ejemplos y sesiones de antes

    /// En una carpeta de la persona se trabaja con lo que hay; en la de Brida, que empieza vacía, se crea algo.
    private var textosEjemplo: [String] {
        carpeta == almacen.carpetas.propia
            ? [TextosZona02c.t("trabajar.ejemplo.crear-1"), TextosZona02c.t("trabajar.ejemplo.crear-2"), TextosZona02c.t("trabajar.ejemplo.crear-3")]
            : [TextosZona02c.t("trabajar.ejemplo.carpeta-1"), TextosZona02c.t("trabajar.ejemplo.carpeta-2"), TextosZona02c.t("trabajar.ejemplo.carpeta-3")]
    }

    private var ejemplos: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(textosEjemplo, id: \.self) { ejemplo in
                if ejemplo != textosEjemplo.first { ReglaBrida() }
                FilaPlanaChatVLM(texto: ejemplo) { borrador.encargo = ejemplo }
                    .accessibilityHint(TextosZona02c.t("trabajar.ejemplo.pista"))
            }
        }
    }

    private var seguirCon: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02c.t("trabajar.seguir-con")).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(almacen.paraSeguir) { datos in
                    if datos.id != almacen.paraSeguir.first?.id { ReglaBrida() }
                    FilaSeguir(titulo: almacen.titulo(datos), carpeta: almacen.carpetas.visible(datos.carpeta), modelo: ConQuien.nombre(datos.con, datos.modelo, modelos),
                               fecha: FormatoNumeros.fechaAbreviada(datos.usada),
                               seguir: { Task { await almacen.seguir(datos, en: ventana) } }, olvidar: { almacen.olvidar(datos.id) })
                }
            }
        }
    }

    private var asistente: some View {
        FlujoBrida(espacio: Estilo.espacioGrupo) {
            Text(TextosZona02c.t("trabajar.asistente")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02c.t("trabajar.asistente.ir"), action: acciones.irAlAsistente).buttonStyle(.bridaSecundario).fixedSize()
        }
    }
}

struct FilaSeguir: View {
    let titulo: String
    let carpeta: String
    let modelo: String
    let fecha: String
    let seguir: () -> Void
    let olvidar: () -> Void
    @State private var encima = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: seguir) {
                HStack(spacing: Estilo.espacioGrupo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
                        Text(carpeta).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).lineLimit(1).truncationMode(.middle)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: Estilo.espacioControl)
                    Text(NombreCorto.de(modelo)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize()
                    Text(fecha).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).fixedSize()
                }
                .padding(.horizontal, Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, minHeight: Estilo.escalado(44))
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(TextosZona02c.t("trabajar.seguir-con.fila", "\(titulo), \(carpeta)", modelo, fecha))
            Button(action: olvidar) {
                IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario)
                    .frame(width: Estilo.altoControl, height: Estilo.altoControl).contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .tooltipBrida(TextosZona02c.t("trabajar.seguir-con.olvidar"))
            .accessibilityLabel("\(TextosZona02c.t("trabajar.seguir-con.olvidar")): \(titulo)")
        }
        .background(encima ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
        .onHover { encima = $0 }
    }
}
